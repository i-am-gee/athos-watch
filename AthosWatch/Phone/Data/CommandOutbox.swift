import Combine
import Foundation

/// 手机端创建承诺的持久命令队列。
///
/// 为什么不能沿用「8 秒内存等待」：手动加入的待办是用户主动创建的数据，
/// 手表离线、锁屏或暂时不可达时命令必须保留，重启后继续核对权威快照；
/// 同一待办的重复点击复用同一个 `commandID` / `commitmentID`，命令载荷提交后冻结。
///
/// 可靠性约束（codex review 第二轮、第三轮整改）：
/// - 队列必须先落盘成功才能发送；业务状态迁移经 `commit` 事务化，写盘失败回滚内存；
///   仅 `needsLink` 在本地关联成功但队列落盘失败时保留内存降级（重启由核对恢复/终止，见 ARCHITECTURE）；
/// - 目标账本在入队时绑定，未绑定命令不得自动发送到首个见到的账本；关联确认（`confirm`）统一校验
///   目标账本 == 当前账本，换表后旧关联失效并以 `ledgerChanged` 终止，绝不写入旧账本承诺 ID（R3-01）；
/// - 手机发送前校验手表协议版本与能力，服务端仍做最终校验；
/// - 回执必须来自命令目标账本、且等于当前有效账本才可应用；终态 `failed` 不再接受回执；
///   已确认成功的 `needsLink` 是业务成功吸收态，只接受同承诺成功确认，迟到失败/只读回执不再回退（R3-01）；
/// - 能力刷新由独立 `CapabilityCursor` 按（账本、序号、生成时间）单调推进并持久化，乱序旧快照不回退（R3-05）；
/// - 已交给手表（`lastSentAt != nil`）的命令永不再进入可取消等待态；`canCancel` 统一决定取消资格（R3-02/R3-08）；
/// - 只读/保存失败进入 `needsRetry` 时保持待办等待保护，不解除编辑/删除限制；从未发送的只读等待保持 `waiting`；
/// - 8 秒超时重发有独立可取消调度（不依赖新快照到达），并响应前台恢复与能力刷新；
/// - 已收到成功回执但本地待办关联写盘失败时进入 `needsLink`，可重试而不重发命令；
/// - 启动核对只终止「等待标记确实未登记」的 waiting，已正确登记的正常等待保留（R3-03）；
/// - 队列文件损坏且无法备份时进入只读保护，绝不用空队列覆盖历史。
@MainActor
final class CommandOutbox: ObservableObject {

    static let shared = CommandOutbox()

    struct Record: Codable, Equatable, Identifiable {
        enum State: String, Codable {
            /// 尚未发出（等待连接/能力确认/账本确认）
            case waiting
            /// 已交给手表，等待权威快照回执
            case pending
            /// 手表只读/保存失败等可重试状态
            case needsRetry
            /// 手表已确认创建，但本地待办关联尚未写入成功
            case needsLink
            /// 失效（账本更换、被拒绝等），终态，需要用户重新加入
            case failed
        }

        var id: UUID { commandID }
        var commandID: UUID
        /// 预分配的承诺 ID（创建成功时手表使用同一 UUID）
        var commitmentID: UUID
        var actionRaw: String
        var sourceActionID: UUID?
        var payload: CreateCommitmentPayload?
        var targetLedgerID: UUID?
        var createdAt: Date
        var state: State
        var lastSentAt: Date?
        var lastOutcome: String?
        var reasonCode: String?
        var note: String?
        var resolvedCommitmentID: UUID?
    }

    @Published private(set) var records: [Record] = []
    @Published private(set) var lastError: String?
    /// 队列文件读取/备份失败时只读，拒绝覆盖
    @Published private(set) var storeReadOnly = false

    /// 演示模式（截图）不发真实命令
    var demoMode = false

    /// 超时重发阈值（测试可调小以验证独立计时触发）
    var pendingResendTimeout: TimeInterval = 8.0
    /// 只读/保存失败后的重试冷却
    var retryCooldown: TimeInterval = 3.0

    private var storeURL: URL
    private let defaults = UserDefaults.standard
    private static let capabilityLedgerKey = "athos.outbox.capabilityLedgerID"
    private static let capabilityStateKey = "athos.outbox.capabilityState.v2"

    /// 持久化的手表能力状态（含独立游标）：冷启动恢复时不能把只读误当可写（review R3-05）。
    private struct CapabilityState: Codable {
        var ledgerID: UUID
        var sequence: Int?
        var generatedAt: Date
        var hasCapability: Bool
        var supportedActions: [String]
        var protocolVersion: Int?
        var writable: Bool
    }

    private(set) var actionStore: ActionEditStore

    private var supportedActions: Set<String> = []
    private var capabilityProtocolVersion: Int?
    private var currentLedgerID: UUID?
    /// 隔离可写演示（仅 DEBUG）：不读写真实队列文件、手表能力与账本绑定记录。
    private var isolatedDemo = false
    private var ledgerWritable = true
    private var hasCapability = false
    /// 能力刷新独立游标（review R3-05）
    private var capabilityCursor: CapabilityCursor?
    /// 条件不满足时的内存退避时间（review R3-02）：避免独立调度紧凑空转，
    /// 又不需要把已发送记录降级；能力成功刷新后清空立即重试。
    private var retryNotBefore: [UUID: Date] = [:]
    /// 测试故障注入：返回 false 时模拟本次队列写盘失败（正常运行不设置）。
    var testWillFailPersist: (() -> Bool)?
    private var retryTask: Task<Void, Never>?

    init(storeURL: URL? = nil, actionStore: ActionEditStore? = nil) {
        // 隔离演示（review R01）：必须在构造阶段就切换目录与状态，绝不能先读写正式队列/能力游标。
        let isolatedRequested: Bool
        #if DEBUG
        isolatedRequested = ProcessInfo.processInfo.arguments.contains("-isolatedDemo")
        #else
        isolatedRequested = false
        #endif
        if let storeURL {
            self.storeURL = storeURL
        } else if isolatedRequested {
            // 与 IsolatedDemoAudio.prepareRoot() 同一目录：Caches/AthosIsolatedDemo。
            self.storeURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("AthosIsolatedDemo", isDirectory: true)
                .appendingPathComponent("command-outbox-v1.json")
        } else {
            self.storeURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("command-outbox-v1.json")
        }
        let store = actionStore ?? ActionEditStore.shared
        self.actionStore = store
        if isolatedRequested {
            // 不读取正式用户能力/账本绑定记录；隔离队列只从隔离目录加载。
            isolatedDemo = true
            demoMode = false
            currentLedgerID = nil
            supportedActions = []
            capabilityProtocolVersion = nil
            ledgerWritable = true
            hasCapability = false
            capabilityCursor = nil
            retryNotBefore = [:]
        } else if let data = defaults.data(forKey: Self.capabilityStateKey),
           let state = try? JSONDecoder().decode(CapabilityState.self, from: data) {
            currentLedgerID = state.ledgerID
            capabilityCursor = CapabilityCursor(ledgerID: state.ledgerID,
                                                sequence: state.sequence,
                                                generatedAt: state.generatedAt)
            hasCapability = state.hasCapability
            supportedActions = Set(state.supportedActions)
            capabilityProtocolVersion = state.protocolVersion
            ledgerWritable = state.writable
        } else if let ledger = defaults.string(forKey: Self.capabilityLedgerKey).flatMap(UUID.init(uuidString:)) {
            currentLedgerID = ledger
        }
        load()
        store.commandBlocker = { [weak self] id in
            self?.blocksSourceAction(id) ?? false
        }
        // 隔离模式不在 init 里对正式待办做核对（此时 ActionEditStore 可能尚未切换）；
        // 由 activateIsolatedDemo 在两边都切到隔离目录后统一核对一次。
        if !isolatedRequested {
            reconcileOnLoad()
            scheduleRetry()
        }
    }

    private func persistCapabilityState() {
        guard !isolatedDemo, let cursor = capabilityCursor else { return }
        let state = CapabilityState(
            ledgerID: cursor.ledgerID,
            sequence: cursor.sequence,
            generatedAt: cursor.generatedAt,
            hasCapability: hasCapability,
            supportedActions: Array(supportedActions).sorted(),
            protocolVersion: capabilityProtocolVersion,
            writable: ledgerWritable
        )
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.capabilityStateKey)
        }
        defaults.set(cursor.ledgerID.uuidString, forKey: Self.capabilityLedgerKey)
    }

    #if DEBUG
    /// 隔离可写演示：队列只读写隔离目录，清空内存中的真实能力/绑定状态，
    /// 不写真实队列文件与 UserDefaults 能力记录；未连接手表时加入会停在本机已加入状态。
    func activateIsolatedDemo(root: URL) {
        storeURL = root.appendingPathComponent("command-outbox-v1.json")
        isolatedDemo = true
        demoMode = false
        records = []
        storeReadOnly = false
        lastError = nil
        currentLedgerID = nil
        supportedActions = []
        capabilityProtocolVersion = nil
        ledgerWritable = true
        hasCapability = false
        capabilityCursor = nil
        retryNotBefore = [:]
        load()
        reconcileOnLoad()
        scheduleRetry()
    }
    #endif

    // MARK: 查询

    func activeRecord(forSourceAction id: UUID) -> Record? {
        records.first { $0.sourceActionID == id && $0.state != .failed }
            ?? records.first { $0.sourceActionID == id }
    }

    /// 仍等待/可重试/待关联回执的命令 ID：用于快照门控判断同序号回执（review P1-01）。
    var awaitingReceiptCommandIDs: [UUID] {
        records.filter { $0.actionRaw == LinkCommand.Action.create.rawValue && $0.state != .failed }
            .map(\.commandID)
    }

    /// 该来源待办是否仍被未终结的创建命令保护（编辑/删除必须被阻止，review R2-04）。
    func blocksSourceAction(_ id: UUID) -> Bool {
        records.contains { record in
            guard record.sourceActionID == id,
                  record.actionRaw == LinkCommand.Action.create.rawValue else { return false }
            switch record.state {
            case .waiting, .pending, .needsRetry, .needsLink:
                return true
            case .failed:
                return false
            }
        }
    }

    /// 该待办当前的界面状态说明（无记录返回 nil）。
    /// 正常路径使用非阻塞的「已加入…」文案，不把内部队列状态暴露成等待手表连接。
    func statusText(forSourceAction id: UUID) -> String? {
        guard let record = activeRecord(forSourceAction: id) else { return nil }
        switch record.state {
        case .pending: return "已加入 · 同步中"
        case .waiting: return record.targetLedgerID == nil
            ? "已加入 · 仅本机" : "已加入 · 待同步"
        case .needsRetry: return "已加入 · 同步暂未完成"
        case .needsLink: return "已同步 · 本机记录待修复"
        case .failed: return record.note ?? "同步未完成，请重新加入"
        }
    }

    /// 反馈文案由队列真实状态生成（review R06）：未绑定账本时绝不承诺「连接后自动同步」。
    struct JoinFeedback: Equatable {
        let message: String
        let isFailure: Bool
    }

    static func joinFeedback(for record: Record) -> JoinFeedback {
        switch record.state {
        case .pending:
            return JoinFeedback(message: "已加入承诺，正在同步", isFailure: false)
        case .waiting:
            if record.targetLedgerID == nil {
                return JoinFeedback(message: "已加入承诺，仅保存在本机", isFailure: false)
            }
            return JoinFeedback(message: "已加入承诺，连接后自动同步", isFailure: false)
        case .needsRetry:
            return JoinFeedback(message: "已加入承诺，正在等待重试", isFailure: false)
        case .needsLink:
            return JoinFeedback(message: "已加入承诺，正在修复本机记录", isFailure: false)
        case .failed:
            return JoinFeedback(message: record.note ?? "已保存在本机，需处理同步问题", isFailure: true)
        }
    }

    func joinFeedback(forSourceAction id: UUID) -> JoinFeedback? {
        guard let record = activeRecord(forSourceAction: id) else { return nil }
        return Self.joinFeedback(for: record)
    }

    /// 投影层只读快照：复用已持久化的创建命令，不建立第二份本地承诺账本。
    func projectionSnapshots() -> [LocalCommitmentSnapshot] {
        records.compactMap { record in
            guard record.actionRaw == LinkCommand.Action.create.rawValue,
                  let payload = record.payload else { return nil }
            let rawState = LocalCommitmentRawState(rawValue: record.state.rawValue) ?? .failed
            return LocalCommitmentSnapshot(
                commandID: record.commandID,
                sourceActionID: record.sourceActionID,
                proposedCommitmentID: record.commitmentID,
                resolvedCommitmentID: record.resolvedCommitmentID,
                action: payload.action,
                due: payload.due,
                createdAt: record.createdAt,
                sourceDay: payload.sourceDay,
                state: rawState,
                targetLedgerBound: record.targetLedgerID != nil
            )
        }
    }

    /// 当前已确认的手表账本实例（仅用于展示投影与绑定判断，不对外写入）。
    var knownLedgerID: UUID? { currentLedgerID }


    // MARK: 提交

    /// 点击「加入承诺」：先落盘记录再发命令；同一待办重复点击复用原命令。
    @discardableResult
    func submitCreate(
        sourceActionID: UUID,
        text: String,
        due: Date?,
        dayKey: Date,
        editVersion: Int
    ) -> Record? {
        guard !demoMode else { return nil }
        guard !storeReadOnly else {
            lastError = "加入承诺队列当前只读（读取失败保护），未保存"
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var failedToReplace: Record?
        if let existing = activeRecord(forSourceAction: sourceActionID) {
            // 幂等：复用同一命令身份；已是 pending 只重发同一命令，不换载荷
            switch existing.state {
            case .pending, .waiting, .needsRetry:
                attemptSend(commandID: existing.commandID, manual: true)
                scheduleRetry()
                return records.first { $0.commandID == existing.commandID }
            case .needsLink:
                _ = confirm(commandID: existing.commandID,
                           commitmentID: existing.resolvedCommitmentID ?? existing.commitmentID,
                           lastOutcome: CommandReceipt.Outcome.success.rawValue,
                           reasonCode: existing.reasonCode)
                scheduleRetry()
                return records.first { $0.commandID == existing.commandID }
            case .failed:
                // review R07：旧失败记录与新命令在同一事务里替换；写盘失败则旧记录保留。
                failedToReplace = existing
            }
        }
        let commandID = UUID()
        let commitmentID = UUID()
        let payload = CreateCommitmentPayload(
            sourceActionID: sourceActionID,
            action: trimmed,
            due: due,
            sourceDay: calendarStartOfDay(dayKey),
            sourceEditVersion: editVersion,
            evidence: nil
        )
        let record = Record(
            commandID: commandID,
            commitmentID: commitmentID,
            actionRaw: LinkCommand.Action.create.rawValue,
            sourceActionID: sourceActionID,
            payload: payload,
            // 入队即绑定已知账本；未知时留 nil，首次发送必须由用户明确动作确认（review P1-02）
            targetLedgerID: currentLedgerID,
            createdAt: Date(),
            state: .waiting,
            lastSentAt: nil,
            lastOutcome: nil,
            reasonCode: nil,
            note: nil,
            resolvedCommitmentID: nil
        )
        guard commit({ list in
            if let failed = failedToReplace {
                list.removeAll { $0.commandID == failed.commandID }
            }
            list.append(record)
        }) else {
            lastError = lastError ?? "加入承诺队列保存失败，未发送"
            return nil
        }
        guard actionStore.setPending(localID: sourceActionID, commandID: commandID) else {
            let failure = actionStore.lastError ?? "待办记录保存失败，未加入承诺"
            let rolledBack = commit { list in
                list.removeAll { $0.commandID == commandID }
                if let failed = failedToReplace,
                   !list.contains(where: { $0.commandID == failed.commandID }) {
                    list.append(failed)
                }
            }
            if !rolledBack {
                // 回滚写盘失败：标记终态阻止重启后自动发送（review R2-05）
                let marked = commit { list in
                    if let index = list.firstIndex(where: { $0.commandID == commandID }) {
                        list[index].state = .failed
                        list[index].note = "加入承诺未生效，请重试"
                        list[index].reasonCode = "localPendingFailed"
                    }
                }
                if !marked {
                    // 内存也不能保留可发送状态，避免当场自动补发
                    records.removeAll { $0.commandID == commandID }
                }
            }
            lastError = failure
            scheduleRetry()
            return nil
        }
        attemptSend(commandID: commandID, manual: true)
        scheduleRetry()
        return records.first { $0.commandID == commandID }
    }

    /// 手动重发同一条命令（载荷与命令 ID 不变，手表按来源去重）；已确认待关联时只补写本地关联。
    func retry(commandID: UUID) {
        guard let record = records.first(where: { $0.commandID == commandID }) else { return }
        if record.state == .needsLink {
            _ = confirm(commandID: commandID,
                       commitmentID: record.resolvedCommitmentID ?? record.commitmentID,
                       lastOutcome: CommandReceipt.Outcome.success.rawValue,
                       reasonCode: record.reasonCode)
            scheduleRetry()
            return
        }
        guard record.state != .failed else { return }
        attemptSend(commandID: commandID, manual: true)
        scheduleRetry()
    }

    /// 失败记录「重新加入」（review R07）：清除终态记录后按原冻结载荷重新创建命令。
    /// 不静默丢弃失败来源，仍保留来源待办与错误原因直到重新提交成功。
    @discardableResult
    func rejoin(commandID: UUID) -> Bool {
        guard !demoMode, !storeReadOnly else {
            lastError = "加入承诺队列当前只读，无法重新加入"
            return false
        }
        guard let old = records.first(where: { $0.commandID == commandID }),
              old.state == .failed,
              let payload = old.payload,
              let source = old.sourceActionID else {
            lastError = "这条记录不能重新加入"
            return false
        }
        // review R07：先验证来源存在且未删除；任何一步失败都保留原失败记录。
        guard let sourceRecord = actionStore.activeRecord(forSourceAction: source) else {
            lastError = "来源待办已不存在或已删除，无法重新加入；可清理这条记录。"
            return false
        }
        guard sourceRecord.linkedCommitmentID == nil else {
            lastError = "来源待办已关联承诺，无需重新加入。"
            return false
        }
        let newCommandID = UUID()
        let newRecord = Record(
            commandID: newCommandID,
            commitmentID: UUID(),
            actionRaw: LinkCommand.Action.create.rawValue,
            sourceActionID: source,
            payload: CreateCommitmentPayload(
                sourceActionID: source,
                action: payload.action,
                due: payload.due,
                sourceDay: payload.sourceDay,
                sourceEditVersion: payload.sourceEditVersion,
                evidence: nil
            ),
            targetLedgerID: currentLedgerID,
            createdAt: Date(),
            state: .waiting,
            lastSentAt: nil,
            lastOutcome: nil,
            reasonCode: nil,
            note: nil,
            resolvedCommitmentID: nil
        )
        // 原子替换：新命令落盘成功的同时移除旧失败记录；写盘失败则旧记录原样保留。
        guard commit({ list in
            list.removeAll { $0.commandID == commandID }
            list.append(newRecord)
        }) else {
            lastError = lastError ?? "重新加入失败，原记录已保留"
            return false
        }
        guard actionStore.setPending(localID: source, commandID: newCommandID) else {
            let reason = actionStore.lastError ?? "待办记录保存失败，未重新加入"
            // 回滚：移除新命令并恢复原失败记录；若回滚写盘失败，把新命令标为终态，避免自动发送。
            let restored = commit { list in
                list.removeAll { $0.commandID == newCommandID }
                if !list.contains(where: { $0.commandID == old.commandID }) { list.append(old) }
            }
            if !restored {
                let marked = commit { list in
                    if let i = list.firstIndex(where: { $0.commandID == newCommandID }) {
                        list[i].state = .failed
                        list[i].note = "重新加入未生效，请重试"
                        list[i].reasonCode = "localPendingFailed"
                    }
                }
                if !marked {
                    // review R07：标记终态也写盘失败时，内存同样不得保留可自动发送的 waiting 状态。
                    var forced = records
                    if let i = forced.firstIndex(where: { $0.commandID == newCommandID }) {
                        forced[i].state = .failed
                        forced[i].note = "重新加入未生效，请重试"
                        forced[i].reasonCode = "localPendingFailed"
                    }
                    records = forced
                }
                _ = actionStore.setPending(localID: source, commandID: nil)
            }
            lastError = reason
            return false
        }
        attemptSend(commandID: newCommandID, manual: true)
        scheduleRetry()
        return true
    }

    /// 清理失败记录（review R07）：仅终态失败且可写的队列记录可清理，同时解除本地等待标记。
    @discardableResult
    func dismissFailed(commandID: UUID) -> Bool {
        guard !storeReadOnly else {
            lastError = "加入承诺队列当前只读，无法清理"
            return false
        }
        guard let record = records.first(where: { $0.commandID == commandID }),
              record.state == .failed else {
            lastError = "只有已失败的记录可以清理"
            return false
        }
        guard commit({ list in list.removeAll { $0.commandID == commandID } }) else { return false }
        if let source = record.sourceActionID,
           actionStore.record(localID: source)?.pendingCommandID == commandID {
            _ = actionStore.setPending(localID: source, commandID: nil)
        }
        return true
    }

    /// 取消资格统一判断（review R3-02/R3-08）：只有**从未交给手表**且本地等待标记已正确登记、
    /// 待办仍存在且两个存储都可写的 waiting 命令可取消。UI 与 `cancel` 共用此入口。
    /// 已发送（`lastSentAt != nil`）的命令即使能力降级/超时重试也绝不回到可取消状态。
    func canCancel(commandID: UUID) -> Bool {
        guard !storeReadOnly, !actionStore.storeReadOnly,
              let record = records.first(where: { $0.commandID == commandID }),
              record.actionRaw == LinkCommand.Action.create.rawValue,
              record.state == .waiting,
              record.lastSentAt == nil,
              let source = record.sourceActionID,
              let override = actionStore.record(localID: source),
              !override.isDeleted,
              override.pendingCommandID == commandID else {
            return false
        }
        return true
    }

    /// 用户取消尚未落账的等待项：仅 `canCancel` 为真时执行；任何写盘失败都保持原状并给出原因。
    @discardableResult
    func cancel(commandID: UUID) -> Bool {
        guard let record = records.first(where: { $0.commandID == commandID }) else {
            lastError = "找不到这条等待中的命令"
            return false
        }
        guard record.actionRaw == LinkCommand.Action.create.rawValue else {
            lastError = "这条命令不能取消"
            return false
        }
        guard record.lastSentAt == nil else {
            lastError = "命令已发给手表，不能取消，请等待确认"
            return false
        }
        guard record.state == .waiting else {
            lastError = "命令已进入处理流程，不能取消"
            return false
        }
        if storeReadOnly {
            lastError = "加入承诺队列当前只读，无法取消"
            return false
        }
        if actionStore.storeReadOnly {
            lastError = actionStore.lastError ?? "待办记录当前只读，无法取消"
            return false
        }
        guard let source = record.sourceActionID else {
            return commit({ list in list.removeAll { $0.commandID == commandID } })
        }
        guard let override = actionStore.record(localID: source), !override.isDeleted else {
            lastError = "待办记录不存在或已删除，无法取消"
            return false
        }
        guard override.pendingCommandID == commandID else {
            lastError = "待办等待标记与命令不一致，无法取消"
            return false
        }
        // 先清本地等待标记：失败则保持原状（队列记录仍保护待办）
        guard actionStore.setPending(localID: source, commandID: nil) else {
            lastError = actionStore.lastError ?? "待办记录保存失败，未取消"
            return false
        }
        let removed = commit { list in list.removeAll { $0.commandID == commandID } }
        if !removed {
            _ = actionStore.setPending(localID: source, commandID: commandID)
            return false
        }
        scheduleRetry()
        return true
    }

    /// 前台恢复/连接恢复时主动触发一次补发检查（review R2-02）。
    func resume() {
        scheduleRetry()
        resendEligible()
    }

    // MARK: 握手与回执

    /// 每收到一份权威快照：更新手表能力（由独立能力游标判定，见 `CapabilityRefreshGate`）→ 消费创建回执 → 自动补发。
    /// - Parameters:
    ///   - updateCapabilities: 非业务快照分支为 false 时不刷新能力（旧实例/低序号不能回退能力，review P1-02）。
    ///   - acceptLedgerChange: 只有业务快照正常切换账本时为 true；回执专用/忽略分支必须为 false，防止退休旧账本刷新能力。
    func consume(
        snapshot: LedgerSnapshot,
        updateCapabilities: Bool = true,
        acceptLedgerChange: Bool = true
    ) {
        if updateCapabilities {
            self.updateCapabilities(snapshot, acceptLedgerChange: acceptLedgerChange)
        }
        for record in records where record.actionRaw == LinkCommand.Action.create.rawValue {
            if let receipt = snapshot.commandReceipts?.last(where: { $0.commandID == record.commandID }) {
                // 账本来源校验（review R2-03）：命令目标账本 = 回执来源账本 = 当前有效账本
                guard let target = record.targetLedgerID,
                      let snapshotLedger = snapshot.ledgerID,
                      snapshotLedger == target,
                      currentLedgerID == target else { continue }
                _ = apply(receipt, to: record)
                continue
            }
            // 回执滚动丢失后的核对恢复：同一预分配承诺 ID 已落在权威账本里且为手动承诺。
            if record.state == .pending || record.state == .needsRetry,
               let target = record.targetLedgerID,
               snapshot.ledgerID == target,
               currentLedgerID == target,
               let existing = snapshot.commitments.first(where: { $0.id == record.commitmentID }),
               existing.isManual,
               CommitmentLedger.normalizedManualAction(existing.action)
                 == CommitmentLedger.normalizedManualAction(record.payload?.action ?? "") {
                let synthetic = CommandReceipt(
                    commandID: record.commandID,
                    commitmentID: record.commitmentID,
                    outcome: .success,
                    resolvedCommitmentID: existing.id,
                    reasonCode: "reconciled"
                )
                _ = apply(synthetic, to: record)
            }
        }
        resendEligible()
    }

    /// 能力状态只按独立游标单调推进（review R3-05）：同账本同序号较旧快照一律忽略；
    /// 换账本仅在业务门控允许时重置游标并接受新账本能力。
    private func updateCapabilities(_ snapshot: LedgerSnapshot, acceptLedgerChange: Bool) {
        guard let ledger = snapshot.ledgerID else { return }
        if let existing = capabilityCursor?.ledgerID, existing != ledger {
            guard acceptLedgerChange else { return }
            capabilityCursor = nil
        }
        guard CapabilityRefreshGate.accepts(snapshot: snapshot, cursor: capabilityCursor) else { return }
        hasCapability = snapshot.supportedCommandActions != nil
        supportedActions = Set(snapshot.supportedCommandActions ?? [])
        capabilityProtocolVersion = snapshot.commandProtocolVersion
        currentLedgerID = ledger
        ledgerWritable = snapshot.ledgerWritable ?? true
        capabilityCursor = CapabilityCursor(
            ledgerID: ledger,
            sequence: snapshot.ledgerSequence,
            generatedAt: snapshot.generatedAt
        )
        // 新能力已生效：清除退避，让待发/在途命令立即按新能力重试（review R3-02）
        retryNotBefore.removeAll()
        persistCapabilityState()
    }

    /// 应用一条回执。终态 `failed` 是吸收态，不因 `lastOutcome` 不同重新生效；
    /// `needsLink` 是已确认成功的业务成功吸收态，迟到/乱序的拒绝、只读、保存失败回执不得回退（review R2-03/R3-01）。
    @discardableResult
    private func apply(_ receipt: CommandReceipt, to record: Record) -> Bool {
        guard let index = records.firstIndex(where: { $0.commandID == record.commandID }) else { return false }
        let current = records[index]
        guard current.state != .failed else { return false }
        if current.state == .needsLink {
            guard receipt.outcome == .success || receipt.outcome == .alreadyHandled,
                  let resolved = receipt.resolvedCommitmentID ?? current.resolvedCommitmentID,
                  resolved == current.resolvedCommitmentID else {
                return false
            }
            return confirm(commandID: current.commandID,
                           commitmentID: resolved,
                           lastOutcome: receipt.outcome.rawValue,
                           reasonCode: receipt.reasonCode)
        }
        guard current.state == .waiting || current.state == .pending
            || current.state == .needsRetry else { return false }
        switch receipt.outcome {
        case .success:
            return confirm(commandID: current.commandID,
                           commitmentID: receipt.resolvedCommitmentID ?? current.commitmentID,
                           lastOutcome: receipt.outcome.rawValue,
                           reasonCode: receipt.reasonCode)
        case .alreadyHandled:
            if let resolved = receipt.resolvedCommitmentID {
                return confirm(commandID: current.commandID,
                               commitmentID: resolved,
                               lastOutcome: receipt.outcome.rawValue,
                               reasonCode: receipt.reasonCode)
            }
            let note = receipt.reasonCode == "sourceConflict"
                ? "这条待办已经加入过，请刷新" : "操作未生效：这条待办已处理"
            return terminate(commandID: current.commandID, lastOutcome: receipt.outcome.rawValue,
                             reasonCode: receipt.reasonCode, note: note, resolvedCommitmentID: nil)
        case .expired:
            let changedLedger = receipt.reasonCode == "ledgerChanged"
                || current.targetLedgerID != currentLedgerID
            let note = changedLedger ? "手表账本已更换，请重新加入" : "加入未生效：请求已过期"
            return terminate(commandID: current.commandID, lastOutcome: receipt.outcome.rawValue,
                             reasonCode: receipt.reasonCode ?? "expired", note: note,
                             resolvedCommitmentID: nil)
        case .readOnly:
            return markNeedsRetry(commandID: current.commandID, lastOutcome: receipt.outcome.rawValue,
                                  reasonCode: receipt.reasonCode, note: "手表账本只读，稍后自动重试")
        case .saveFailed:
            return markNeedsRetry(commandID: current.commandID, lastOutcome: receipt.outcome.rawValue,
                                  reasonCode: receipt.reasonCode, note: "手表保存失败，稍后自动重试")
        case .rejected:
            let note = receipt.reasonCode == "sourceConflict"
                ? "这条待办已经加入过，请刷新" : "加入未生效：请求被手表拒绝"
            return terminate(commandID: current.commandID, lastOutcome: receipt.outcome.rawValue,
                             reasonCode: receipt.reasonCode, note: note, resolvedCommitmentID: nil)
        case .notFound:
            return terminate(commandID: current.commandID, lastOutcome: receipt.outcome.rawValue,
                             reasonCode: receipt.reasonCode, note: "加入未生效：目标不存在",
                             resolvedCommitmentID: nil)
        }
    }

    /// 可重试状态：保持本地待办等待保护，不解除编辑/删除限制（review R2-04）。
    private func markNeedsRetry(
        commandID: UUID,
        lastOutcome: String,
        reasonCode: String?,
        note: String
    ) -> Bool {
        commit { list in
            guard let index = list.firstIndex(where: { $0.commandID == commandID }),
                  list[index].state != .failed else { return }
            list[index].state = .needsRetry
            list[index].lastOutcome = lastOutcome
            list[index].reasonCode = reasonCode
            list[index].note = note
        }
    }

    /// 终态失败：持久化成功后才解除本地待办等待保护。
    private func terminate(
        commandID: UUID,
        lastOutcome: String,
        reasonCode: String?,
        note: String,
        resolvedCommitmentID: UUID?
    ) -> Bool {
        let saved = commit { list in
            guard let index = list.firstIndex(where: { $0.commandID == commandID }),
                  list[index].state != .failed else { return }
            list[index].state = .failed
            list[index].lastOutcome = lastOutcome
            list[index].reasonCode = reasonCode
            list[index].note = note
            list[index].resolvedCommitmentID = resolvedCommitmentID
        }
        if saved, let source = records.first(where: { $0.commandID == commandID })?.sourceActionID {
            if !actionStore.setPending(localID: source, commandID: nil) {
                lastError = actionStore.lastError ?? "待办记录解除等待标记失败"
            }
        }
        return saved
    }

    /// 收到成功/关联确认：先确认账本身份，再写本地待办关联，成功后再移除队列记录；
    /// 任一步写盘失败保留为 `needsLink`，重试只补写本地关联，不重发命令（review P1-05）。
    /// 换表后旧账本命令的关联不得写入当前待办：直接以 `ledgerChanged` 终态并解除等待标记（review R3-01）。
    private func confirm(
        commandID: UUID,
        commitmentID: UUID,
        lastOutcome: String,
        reasonCode: String?
    ) -> Bool {
        guard let index = records.firstIndex(where: { $0.commandID == commandID }) else { return false }
        var updated = records[index]
        guard updated.state != .failed else { return false }
        guard let target = updated.targetLedgerID else {
            lastError = "命令未绑定账本，无法确认关联"
            return false
        }
        guard let current = currentLedgerID else {
            // 当前账本尚未确认：不写关联，保留为 needsLink 等能力恢复后再校验
            updated.resolvedCommitmentID = commitmentID
            updated.lastOutcome = lastOutcome
            updated.reasonCode = reasonCode
            updated.state = .needsLink
            updated.note = "已加入，待确认手表账本后写入本机关联"
            if !commit({ list in
                if let i = list.firstIndex(where: { $0.commandID == commandID }) { list[i] = updated }
            }) {
                if let i = records.firstIndex(where: { $0.commandID == commandID }) { records[i] = updated }
            }
            lastError = "尚未确认当前手表账本，稍后重试"
            return true
        }
        if current != target {
            // 换表/账本实例变化：旧账本的承诺 ID 不属于当前账本，绝不写入本地关联
            let saved = commit { list in
                guard let i = list.firstIndex(where: { $0.commandID == commandID }),
                      list[i].state != .failed else { return }
                list[i].state = .failed
                list[i].lastOutcome = lastOutcome
                list[i].reasonCode = "ledgerChanged"
                list[i].resolvedCommitmentID = commitmentID
                list[i].note = "手表账本已更换，原加入关联已失效，请重新加入"
            }
            if saved, let source = updated.sourceActionID {
                _ = actionStore.setPending(localID: source, commandID: nil)
            }
            return saved
        }
        updated.resolvedCommitmentID = commitmentID
        updated.lastOutcome = lastOutcome
        updated.reasonCode = reasonCode
        guard let source = updated.sourceActionID else {
            return commit { list in list.removeAll { $0.commandID == commandID } }
        }
        guard actionStore.setLinked(localID: source, commitmentID: commitmentID) else {
            updated.state = .needsLink
            updated.note = actionStore.lastError ?? "已加入承诺，待写入本地待办关联"
            if !commit({ list in
                if let i = list.firstIndex(where: { $0.commandID == commandID }) { list[i] = updated }
            }) {
                // 写盘失败也要避免旧状态触发重复发送：内存保持 needsLink
                if let i = records.firstIndex(where: { $0.commandID == commandID }) {
                    records[i] = updated
                }
            }
            return true
        }
        // 本地关联已写入（清除等待标记）：移除队列记录；失败转 needsLink 并保留保护
        if commit({ list in list.removeAll { $0.commandID == commandID } }) {
            return true
        }
        updated.state = .needsLink
        updated.note = "已加入承诺，本地队列保存失败，请重试"
        if !commit({ list in
            if let i = list.firstIndex(where: { $0.commandID == commandID }) { list[i] = updated }
        }) {
            if let i = records.firstIndex(where: { $0.commandID == commandID }) {
                records[i] = updated
            }
        }
        return true
    }

    // MARK: 自动补发

    /// 独立超时/冷却调度（review R2-02）：不依赖新快照到达，到点自动触发同一命令重发。
    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = nil
        guard !demoMode, !storeReadOnly else { return }
        let now = Date()
        var earliest: Date?
        for record in records where record.actionRaw == LinkCommand.Action.create.rawValue {
            let due: Date?
            switch record.state {
            case .pending:
                let base = (record.lastSentAt ?? record.createdAt)
                    .addingTimeInterval(pendingResendTimeout + 0.05)
                due = max(base, retryNotBefore[record.commandID] ?? .distantPast)
            case .needsRetry:
                let backoff = retryNotBefore[record.commandID] ?? .distantPast
                if record.lastOutcome == CommandReceipt.Outcome.readOnly.rawValue {
                    // 只读时等待能力刷新触发；只有可写时才安排冷却重发
                    if ledgerWritable {
                        due = max((record.lastSentAt ?? now).addingTimeInterval(retryCooldown + 0.05), backoff)
                    } else {
                        due = nil
                    }
                } else if record.lastOutcome == CommandReceipt.Outcome.saveFailed.rawValue {
                    due = max((record.lastSentAt ?? record.createdAt).addingTimeInterval(retryCooldown + 0.05), backoff)
                } else {
                    due = nil
                }
            case .waiting, .needsLink, .failed:
                due = nil
            }
            if let due {
                earliest = earliest.map { min($0, due) } ?? due
            }
        }
        guard let target = earliest else { return }
        let delay = max(0.05, target.timeIntervalSince(now))
        retryTask = Task { @MainActor [weak self] in
            let nanoseconds = UInt64(min(delay, 3600) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.resendEligible()
        }
    }

    /// 自动补发：等待中的记录、只读/保存失败恢复、超时的 pending 重发同一命令。
    func resendEligible() {
        defer { scheduleRetry() }
        guard !demoMode, !storeReadOnly else { return }
        let now = Date()
        for record in records where record.actionRaw == LinkCommand.Action.create.rawValue {
            let backoff = retryNotBefore[record.commandID] ?? .distantPast
            switch record.state {
            case .waiting:
                attemptSend(commandID: record.commandID, manual: false)
            case .needsRetry:
                guard now >= backoff else { continue }
                if record.lastOutcome == CommandReceipt.Outcome.readOnly.rawValue {
                    guard ledgerWritable, currentLedgerID != nil else { continue }
                    // 首次发送前账本就只读时 lastSentAt 可能为空：可写后立即补发
                    if let sentAt = record.lastSentAt, now.timeIntervalSince(sentAt) <= retryCooldown { continue }
                    attemptSend(commandID: record.commandID, manual: false)
                } else if record.lastOutcome == CommandReceipt.Outcome.saveFailed.rawValue {
                    guard let sentAt = record.lastSentAt,
                          now.timeIntervalSince(sentAt) > retryCooldown else { continue }
                    attemptSend(commandID: record.commandID, manual: false)
                }
            case .pending:
                // 超时未收到回执：复用原 commandID 与冻结载荷重发，手表幂等去重
                let sentAt = record.lastSentAt ?? record.createdAt
                guard now >= backoff,
                      now.timeIntervalSince(sentAt) > pendingResendTimeout else { continue }
                attemptSend(commandID: record.commandID, manual: false)
            case .needsLink, .failed:
                continue
            }
        }
    }

    private func attemptSend(commandID: UUID, manual: Bool) {
        guard !demoMode, !storeReadOnly else { return }
        guard let index = records.firstIndex(where: { $0.commandID == commandID }) else { return }
        var record = records[index]
        guard record.state != .failed && record.state != .needsLink else { return }
        // review R07 复核：发送前再次核对来源待办仍把本命令登记为等待中；
        // 来源缺失或未登记等待标记的命令一律不发送（不能因 sourceActionID 为空绕过核对）。
        guard let source = record.sourceActionID,
              actionStore.activeRecord(forSourceAction: source)?.pendingCommandID == commandID else {
            record.state = .failed
            record.note = "加入承诺未生效，请重试"
            record.reasonCode = "localPendingFailed"
            let saved = commit { list in
                if let i = list.firstIndex(where: { $0.commandID == commandID }) {
                    list[i] = record
                }
            }
            if !saved {
                // review R07 复核：终态写盘失败也要在内存生效，绝不回滚成可发送状态。
                var forced = records
                if let i = forced.firstIndex(where: { $0.commandID == commandID }) {
                    forced[i].state = .failed
                    forced[i].note = "加入承诺未生效，请重试"
                    forced[i].reasonCode = "localPendingFailed"
                }
                records = forced
            }
            return
        }
        // 隔离演示（review R02）：只留在本机，绝不绑定真实账本或下发到真实手表。
        if isolatedDemo {
            _ = hold(&record, note: "已加入 · 仅本机（隔离演示）")
            return
        }
        // 旧版本遗留的 waiting + 已发送：视为在途 pending，绝不再回到可取消等待态（review R3-02）
        if record.state == .waiting, record.lastSentAt != nil {
            record.state = .pending
        }
        if record.state == .pending, !manual {
            let sentAt = record.lastSentAt ?? record.createdAt
            let backoff = retryNotBefore[commandID] ?? .distantPast
            guard Date() >= backoff,
                  Date().timeIntervalSince(sentAt) > pendingResendTimeout else { return }
        }
        let trimmed = record.payload?.action.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, let payload = record.payload else { return }

        // 未绑定账本：只允许用户明确动作（首次点击/重试）绑定，且必须有当前账本
        if record.targetLedgerID == nil {
            guard manual, let current = currentLedgerID else {
                record.state = .waiting
                record.note = "已加入 · 仅本机"
                commit { list in
                    if let i = list.firstIndex(where: { $0.commandID == commandID }) { list[i] = record }
                }
                return
            }
            record.targetLedgerID = current
            guard commit({ list in
                if let i = list.firstIndex(where: { $0.commandID == commandID }) { list[i] = record }
            }) else { return }
        }

        // 换表/账本变化：旧命令不得自动写入新账本（D10）
        if let current = currentLedgerID, let target = record.targetLedgerID, target != current {
            record.state = .failed
            record.note = "手表账本已更换，请重新加入"
            record.reasonCode = "ledgerChanged"
            let saved = commit { list in
                if let i = list.firstIndex(where: { $0.commandID == commandID }) { list[i] = record }
            }
            if saved {
                if let source = record.sourceActionID {
                    _ = actionStore.setPending(localID: source, commandID: nil)
                }
            }
            return
        }
        guard hasCapability, supportedActions.contains(LinkCapability.create) else {
            _ = hold(&record, note: hasCapability ? "手表需要升级后才支持加入承诺" : "已加入 · 待同步")
            return
        }
        // 协议版本校验（review R2-03）：手机发送前确认手表支持当前创建协议，手表端仍做最终校验
        guard capabilityProtocolVersion == LinkCapability.currentProtocolVersion else {
            _ = hold(&record, note: "手表协议版本过旧，请升级手表后再加入")
            return
        }
        guard ledgerWritable, currentLedgerID != nil else {
            _ = hold(&record, note: ledgerWritable ? "已加入 · 仅本机" : "已加入 · 待同步（手表账本只读）")
            return
        }

        let now = Date()
        record.state = .pending
        record.lastSentAt = now
        record.lastOutcome = nil
        record.reasonCode = nil
        record.note = nil
        // 事务化落盘成功后才真正发送（review P1-05）
        guard commit({ list in
            if let i = list.firstIndex(where: { $0.commandID == commandID }) { list[i] = record }
        }) else { return }
        let command = LinkCommand(
            action: .create,
            commitmentID: record.commitmentID,
            at: now,
            commandID: record.commandID,
            targetLedgerID: record.targetLedgerID,
            createPayload: payload,
            protocolVersion: LinkCapability.currentProtocolVersion
        )
        PhoneLink.shared.send(command)
    }

    /// 发送条件暂不满足时的降级（review R3-02）：
    /// - 从未发送（`lastSentAt == nil`）的保持 waiting，可取消；
    /// - 已发送过的保持 pending 或 needsRetry，绝不回到可取消态；
    ///   用内存退避（`retryNotBefore`）避免独立调度在条件持续不满足时紧凑空转，不改写真实发送时间。
    private func hold(_ record: inout Record, note: String) -> Bool {
        let now = Date()
        if record.lastSentAt != nil {
            if record.state != .needsRetry { record.state = .pending }
            record.note = note
            let wait = record.state == .needsRetry ? retryCooldown : pendingResendTimeout
            retryNotBefore[record.commandID] = now.addingTimeInterval(max(0.05, wait))
        } else {
            record.state = .waiting
            record.note = note
            retryNotBefore.removeValue(forKey: record.commandID)
        }
        let snapshot = record
        return commit { list in
            if let i = list.firstIndex(where: { $0.commandID == snapshot.commandID }) { list[i] = snapshot }
        }
    }

    // MARK: 启动核对（review R2-05）

    private func reconcileOnLoad() {
        let store = actionStore
        var kept: [Record] = []
        var dropped = false
        for var record in records {
            guard let source = record.sourceActionID else {
                // review R07 复核：缺少来源待办的创建记录不可核对等待标记，启动核对直接终止，绝不自动发送。
                if record.state != .failed {
                    record.state = .failed
                    record.note = "待办来源缺失，请重新加入"
                    record.reasonCode = "sourceMissing"
                }
                kept.append(record)
                continue
            }
            guard let override = store.record(localID: source) else {
                if record.state != .failed {
                    record.state = .failed
                    record.note = "待办已不存在，已取消加入"
                    record.reasonCode = "sourceMissing"
                }
                kept.append(record)
                continue
            }
            if override.isDeleted {
                if record.state != .failed {
                    record.state = .failed
                    record.note = "待办已删除，已取消加入"
                    record.reasonCode = "sourceDeleted"
                }
                kept.append(record)
                continue
            }
            if let linked = override.linkedCommitmentID {
                if record.state == .needsLink || linked == record.resolvedCommitmentID {
                    dropped = true
                    if override.pendingCommandID != nil {
                        _ = store.setPending(localID: source, commandID: nil)
                    }
                    continue
                }
                if record.state != .failed {
                    record.state = .failed
                    record.note = "待办已关联承诺，已取消旧命令"
                    record.reasonCode = "alreadyLinked"
                }
                kept.append(record)
                if override.pendingCommandID != nil {
                    _ = store.setPending(localID: source, commandID: nil)
                }
                continue
            }
            if record.state == .failed {
                if override.pendingCommandID == record.commandID {
                    _ = store.setPending(localID: source, commandID: nil)
                }
                kept.append(record)
                continue
            }
            // 已确认成功但本地关联待写（needsLink）时换表：旧账本承诺 ID 不属于当前账本（review R3-01）
            if record.state == .needsLink,
               let target = record.targetLedgerID,
               let current = currentLedgerID,
               target != current {
                record.state = .failed
                record.note = "手表账本已更换，原加入关联已失效，请重新加入"
                record.reasonCode = "ledgerChanged"
                kept.append(record)
                if override.pendingCommandID == record.commandID {
                    _ = store.setPending(localID: source, commandID: nil)
                }
                continue
            }
            // 旧版本遗留的 waiting + 已发送：视为在途 pending
            if record.state == .waiting, record.lastSentAt != nil {
                record.state = .pending
            }
            // 只终止「等待标记确实未登记」的 waiting（提交中断/回滚失败）；已正确登记的正常等待保留（review R3-03）
            if record.state == .waiting, record.lastSentAt == nil,
               override.pendingCommandID != record.commandID {
                record.state = .failed
                record.note = "加入承诺未生效，请重试"
                record.reasonCode = "localPendingFailed"
                kept.append(record)
                continue
            }
            // review R07 复核：核对阶段不得替 pending / needsRetry 等已发送命令补写等待标记；
            // 来源未登记本命令时直接终止，避免校验通过后旧命令被自动补发（needsLink 只待补写关联，不重发）。
            if override.pendingCommandID != record.commandID, record.state != .needsLink {
                record.state = .failed
                record.note = "加入承诺未生效，请重试"
                record.reasonCode = "localPendingFailed"
                kept.append(record)
                continue
            }
            kept.append(record)
        }
        // 清理孤立等待标记（队列无对应非终态命令）
        for override in store.records where override.pendingCommandID != nil && override.linkedCommitmentID == nil {
            let referenced = kept.contains { $0.commandID == override.pendingCommandID && $0.state != .failed }
            if !referenced {
                _ = store.setPending(localID: override.id, commandID: nil)
            }
        }
        if dropped || kept != records {
            let before = records
            records = kept
            if !persist() {
                // review R07 复核：写盘失败回退原队列内容时，已判定终态的命令在内存中仍保持终态，
                // 不得回滚成 pending / needsRetry 等可发送状态。
                var rolledBack = before
                for item in kept where item.state == .failed {
                    if let index = rolledBack.firstIndex(where: { $0.commandID == item.commandID }) {
                        rolledBack[index] = item
                    }
                }
                records = rolledBack
                lastError = "启动核对加入承诺队列失败，已保留原队列"
            }
        }
    }

    // MARK: 持久化

    private func calendarStartOfDay(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = .current
        return calendar.startOfDay(for: date)
    }

    /// 事务化修改：写盘失败回滚内存并保留错误信息（review R2-05）。
    @discardableResult
    private func commit(_ change: (inout [Record]) -> Void) -> Bool {
        guard !storeReadOnly else {
            lastError = "加入承诺队列当前只读（读取失败保护），未保存"
            return false
        }
        let before = records
        var next = records
        change(&next)
        guard next != before else { return true }
        records = next
        guard persist() else {
            records = before
            return false
        }
        return true
    }

    @discardableResult
    private func persist() -> Bool {
        guard !storeReadOnly else {
            lastError = "加入承诺队列当前只读（读取失败保护），未保存"
            return false
        }
        if let testWillFailPersist, !testWillFailPersist() {
            lastError = "加入承诺队列保存失败（测试注入）"
            return false
        }
        guard let data = LinkPayload.pack(records) else {
            lastError = "加入承诺队列编码失败"
            return false
        }
        do {
            try data.write(to: storeURL, options: .atomic)
            lastError = nil
            return true
        } catch {
            lastError = "加入承诺队列保存失败：\(error.localizedDescription)"
            return false
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return }
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = LinkPayload.unpack(data, as: [Record].self) else {
            // 队列文件损坏：先备份，备份成功才从空队列开始；
            // 备份失败时进入只读保护，绝不用空队列覆盖历史（review P1-05）。
            let backup = storeURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            do {
                try FileManager.default.copyItem(at: storeURL, to: backup)
                lastError = "加入承诺队列文件损坏，已备份并从空队列开始"
            } catch {
                storeReadOnly = true
                lastError = "加入承诺队列文件损坏且无法备份，已进入只读保护"
            }
            return
        }
        records = decoded
    }
}
