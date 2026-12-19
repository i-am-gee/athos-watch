import Foundation
import SwiftUI

/// 手机端的账本容器。除了持有一份 `CommitmentLedger`，只做三件事：
/// 镜像手表快照、把用户动作送回手表、把「展开哪条」这种纯 UI 状态放在这里。
///
/// 真正的判断逻辑一律留在 Shared 层/手表端，这样它能被命令行断言覆盖到，
/// 而不是只能靠点界面来试。手机端的动作不提前改本地账本：
/// 提交后显示「正在同步」，等手表回推权威快照再结束操作状态。
@MainActor
final class PromiseStore: ObservableObject {

    @Published private(set) var ledger = CommitmentLedger()
    @Published var expandedIDs: Set<UUID> = []
    @Published private(set) var lastDecision: MergeOutcome?
    /// 上层链路的一句话状态：连接、同步结果或本次实际新增/更新
    @Published private(set) var syncNote: String = "正在连接手表"
    @Published private(set) var lastSyncAt: Date?
    /// 手表上还没搬过来的录音段数。手机自己算不出来——它只知道收到了什么。
    @Published private(set) var watchPendingSegments: Int?
    /// 已提交给手表、等待回推确认的操作（界面显示「正在同步」并阻止重复提交）。
    @Published private(set) var syncingIDs: Set<UUID> = []

    /// 最近一次收到的权威快照，供提醒事项重试与调试使用。
    private(set) var lastSnapshot: LedgerSnapshot?
    /// 检测到旧版手表（快照不带新的提取策略标识）时为 true，设置页据此提示升级手表。
    @Published private(set) var legacyWatchDetected = false

    /// 演示模式：界面截图和设计评审用，数据是手写的，不接蓝牙。
    private let isDemo: Bool
    var isDemoMode: Bool { isDemo }

    /// 演示用的录音段（时间线的录音列表与每小时活动柱）。
    /// 真机上这块来自 `AudioLibrary`（手机收到的 m4a）；演示模式没有音频文件，只能手写。
    struct DemoRecording: Identifiable {
        let id: String
        let startedAt: Date
        let duration: Double
        let title: String
    }
    private(set) var demoRecordings: [DemoRecording] = []

    private var lastSequence: Int?
    private var lastGeneratedAt: Date?
    private var lastLedgerID: UUID?
    private var retiredLedgerIDs: [UUID] = []
    private var legacyLastSequence: Int?
    private var legacyLastGeneratedAt: Date?
    private var hasReceivedSnapshot = false
    /// 是否已从持久化快照恢复出业务账本（重启后同序号快照仍需能恢复，P0-R05）。
    private var hasRestoredLedger = false

    private enum CursorKey {
        static let sequence = "athos.snapshot.lastSequence"
        static let generatedAt = "athos.snapshot.lastGeneratedAt"
        static let ledgerID = "athos.snapshot.lastLedgerID"
        static let retired = "athos.snapshot.retiredLedgerIDs"
        static let legacySequence = "athos.snapshot.legacySequence"
        static let legacyGeneratedAt = "athos.snapshot.legacyGeneratedAt"
        static let snapshot = "athos.snapshot.ledger.v1"
    }

    private struct PendingCommand {
        let action: LinkCommand.Action
        let expectedUpdatedAt: Date
        let sentAt: Date
        let commandID: UUID
        let expectedBusinessVersion: Int?
    }
    private var pendingCommands: [UUID: PendingCommand] = [:]

    init(seedDemo: Bool = false) {
        let isolatedDemo = ProcessInfo.processInfo.arguments.contains("-isolatedDemo")
        // 隔离演示（review R02）：不恢复正式快照、不连真实手表，也不把正式能力交给隔离队列。
        isDemo = seedDemo
            || ProcessInfo.processInfo.arguments.contains("-seedDemo")
            || isolatedDemo
        CommandOutbox.shared.demoMode = isDemo && !isolatedDemo

        if isDemo {
            seed()
            syncNote = "演示数据"
        } else {
            // 重启后仍能拒绝重复/回退快照（P1-07）：已应用序号、生成时间、账本实例与业务快照一起持久化。
            let defaults = UserDefaults.standard
            if defaults.object(forKey: CursorKey.sequence) != nil {
                lastSequence = defaults.integer(forKey: CursorKey.sequence)
            }
            if let date = defaults.object(forKey: CursorKey.generatedAt) as? Date {
                lastGeneratedAt = date
            }
            if let id = defaults.string(forKey: CursorKey.ledgerID).flatMap(UUID.init(uuidString:)) {
                lastLedgerID = id
            }
            if let data = defaults.data(forKey: CursorKey.retired),
               let decoded = try? JSONDecoder().decode([String].self, from: data) {
                retiredLedgerIDs = decoded.compactMap(UUID.init(uuidString:))
            }
            if defaults.object(forKey: CursorKey.legacySequence) != nil {
                legacyLastSequence = defaults.integer(forKey: CursorKey.legacySequence)
            }
            if let date = defaults.object(forKey: CursorKey.legacyGeneratedAt) as? Date {
                legacyLastGeneratedAt = date
            }
            // 重启恢复业务快照：否则游标已是最新序号、内存账本却是空的，同序号快照会被 Gate 拒绝（P0-R05）。
            if let data = defaults.data(forKey: CursorKey.snapshot),
               let restored = LinkPayload.unpack(data, as: LedgerSnapshot.self) {
                ledger = CommitmentLedger(snapshot: restored)
                lastSnapshot = restored
                hasRestoredLedger = true
                hasReceivedSnapshot = true
                lastSyncAt = restored.generatedAt
                legacyWatchDetected = (restored.extractionPolicyVersion ?? 0) < 1
                watchPendingSegments = restored.pendingSegments
                CommandOutbox.shared.consume(snapshot: restored)
            }
            // 真实模式下，手机首页完全由手表推来的快照驱动。
            // 手机不自己判断——判断的真相在手表，这里只负责显示与提醒事项同步。
            PhoneLink.shared.onSnapshot = { [weak self] snapshot in
                self?.apply(snapshot)
            }
            PhoneLink.shared.activate()
        }

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-reminderProbe") {
            let snapshot = ledger
            Task { await Self.runReminderProbe(snapshot) }
        }
        #endif
    }

    /// 收到手表快照。整体替换而不是合并：
    /// 合并需要一套「谁更新」的规则，而那套规则本身就是判断逻辑，
    /// 判断逻辑只应该有一份，在手表上。
    private func apply(_ snapshot: LedgerSnapshot) {
        guard !isDemo else { return }

        let cursor = SnapshotCursor(
            lastSequence: lastSequence,
            lastGeneratedAt: lastGeneratedAt ?? lastSyncAt,
            lastLedgerID: lastLedgerID,
            retiredLedgerIDs: retiredLedgerIDs,
            legacyLastSequence: legacyLastSequence,
            legacyLastGeneratedAt: legacyLastGeneratedAt
        )
        let pending = pendingCommands.map { id, command in
            SnapshotApplyGate.PendingCommand(
                commandID: command.commandID,
                commitmentID: id,
                expectedUpdatedAt: command.expectedUpdatedAt,
                sentAt: command.sentAt
            )
        }
        let hasLedger = hasRestoredLedger || hasReceivedSnapshot
        // 创建承诺队列中等待回执的命令也纳入门控：拒绝/只读/保存失败/关联已有承诺的回执
        // 不增加账本序号，必须允许同序号快照进入回执消费分支（review P1-01）。
        let outboxCommands = CommandOutbox.shared.awaitingReceiptCommandIDs
        let decision = SnapshotApplyGate.decide(snapshot: snapshot, cursor: cursor, pending: pending,
                                                hasLedger: hasLedger, extraCommandIDs: outboxCommands)
        switch decision {
        case .ignore:
            // 同账本同序号的新快照：不替换账本，但允许刷新能力（只读→可写等，review R2-02）。
            // 禁止换账本；同序号乱序由队内独立能力游标最终拒绝（review R3-05）。
            if SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snapshot, cursor: cursor) {
                CommandOutbox.shared.consume(snapshot: snapshot, updateCapabilities: true, acceptLedgerChange: false)
            }
            return
        case .applyReceiptOnly:
            // 低序号/旧实例快照只消费指令回执，绝不替换业务账本或回退游标（P0-R06）。
            processReceipts(in: snapshot)
            // 旧实例/低序号快照不回退能力；仅同账本同序号的新快照允许刷新能力（review P1-02/R2-02/R3-05）。
            CommandOutbox.shared.consume(
                snapshot: snapshot,
                updateCapabilities: SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snapshot, cursor: cursor),
                acceptLedgerChange: false
            )
            return
        case .restoreInitial, .applyBusiness:
            break
        }

        let ledgerChanged: Bool
        switch decision {
        case .applyBusiness(let changed): ledgerChanged = changed
        default: ledgerChanged = false
        }
        let nextCursor = SnapshotApplyGate.nextCursor(after: snapshot, previous: cursor, ledgerChanged: ledgerChanged)
        lastSequence = nextCursor.lastSequence
        lastGeneratedAt = nextCursor.lastGeneratedAt
        lastLedgerID = nextCursor.lastLedgerID
        retiredLedgerIDs = nextCursor.retiredLedgerIDs
        legacyLastSequence = nextCursor.legacyLastSequence
        legacyLastGeneratedAt = nextCursor.legacyLastGeneratedAt
        persistCursor()

        let previousActive = Dictionary(
            ledger.commitments.filter { $0.promisor.isMe && $0.status == .active }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let wasFirstSnapshot = !hasReceivedSnapshot

        ledger = CommitmentLedger(snapshot: snapshot)
        lastSnapshot = snapshot
        legacyWatchDetected = (snapshot.extractionPolicyVersion ?? 0) < 1
        lastSyncAt = snapshot.generatedAt
        watchPendingSegments = snapshot.pendingSegments
        hasReceivedSnapshot = true
        hasRestoredLedger = true
        if let data = LinkPayload.pack(snapshot) {
            UserDefaults.standard.set(data, forKey: CursorKey.snapshot)
        }

        let active = ledger.commitments.filter { $0.promisor.isMe && $0.status == .active }
        let added = active.filter { previousActive[$0.id] == nil }.count
        let updated = active.filter { current in
            guard let old = previousActive[current.id] else { return false }
            return old.due != current.due
        }.count

        if wasFirstSnapshot {
            // 首次加载整份快照不是「新记下 N 条」。
            syncNote = active.isEmpty ? "已同步" : "已同步 · \(active.count) 条进行中"
        } else if added > 0 {
            syncNote = "新记下 \(added) 条承诺"
        } else if updated > 0 {
            syncNote = "已更新 \(updated) 条承诺"
        } else {
            syncNote = active.isEmpty ? "已同步" : "已同步 · \(active.count) 条进行中"
        }

        processReceipts(in: snapshot)
        // 手动加入承诺的持久命令队列：消费创建回执、更新手表能力并补发等待项
        CommandOutbox.shared.consume(snapshot: snapshot)

        // 旧规则手表或缺少账本实例的快照不进入自动导出（P0-03；协调器内部再次校验）。
        if !legacyWatchDetected {
            ReminderSyncCoordinator.shared.process(snapshot: snapshot)
        }
    }

    /// 按明确回执/确认集合结束「正在同步」，旧手表无回执时仅在状态或更新时间确实变化后结束（P2-04）。
    private func processReceipts(in snapshot: LedgerSnapshot) {
        let pendingIDs = pendingCommands.map { id, command in
            SnapshotApplyGate.PendingCommand(
                commandID: command.commandID,
                commitmentID: id,
                expectedUpdatedAt: command.expectedUpdatedAt,
                sentAt: command.sentAt
            )
        }
        let acknowledged = SnapshotApplyGate.acknowledgedPendingIDs(snapshot: snapshot, pending: pendingIDs)
        for (id, command) in pendingCommands {
            if let receipt = SnapshotApplyGate.receipt(for: command.commandID, in: snapshot) {
                finishReceipt(receipt, id: id)
            } else if acknowledged.contains(command.commandID) {
                finishLegacyAcknowledgement(command, id: id, snapshot: snapshot)
            } else if snapshot.acknowledgedCommandID == nil, snapshot.acknowledgedCommandIDs == nil,
                      snapshot.generatedAt >= command.sentAt.addingTimeInterval(-1.0),
                      let current = ledger.commitment(id: id),
                      current.status != .active
                        || abs(current.updatedAt.timeIntervalSince(command.expectedUpdatedAt)) >= 0.0015 {
                pendingCommands.removeValue(forKey: id)
                syncingIDs.remove(id)
                syncNote = current.status == .done ? "已同步完成"
                    : (current.status == .dropped || current.status == .superseded ? "已同步移除" : "已同步最新状态")
            }
        }
    }

    private func finishReceipt(_ receipt: CommandReceipt, id: UUID) {
        let action = pendingCommands[id]?.action
        pendingCommands.removeValue(forKey: id)
        syncingIDs.remove(id)
        let current = ledger.commitment(id: id)
        switch receipt.outcome {
        case .success:
            switch action {
            case .complete: syncNote = "已完成"
            case .drop: syncNote = "已移除"
            case .confirm, .create, .none:
                switch current?.status {
                case .done: syncNote = "已完成"
                case .dropped, .superseded: syncNote = "已移除"
                default: syncNote = "这条承诺已处理"
                }
            }
        case .expired:
            syncNote = "操作未生效：这条承诺已被更新"
        case .alreadyHandled, .notFound, .rejected:
            syncNote = "操作未生效：这条承诺已处理"
        case .readOnly:
            syncNote = "操作未生效：手表账本只读"
        case .saveFailed:
            syncNote = "同步失败，请重试"
        }
    }

    private func finishLegacyAcknowledgement(_ command: PendingCommand, id: UUID, snapshot: LedgerSnapshot) {
        pendingCommands.removeValue(forKey: id)
        syncingIDs.remove(id)
        if let current = ledger.commitment(id: id) {
            let unchanged = abs(current.updatedAt.timeIntervalSince(command.expectedUpdatedAt)) < 0.0015
            switch command.action {
            case .complete where current.status == .done:
                syncNote = "已完成"
            case .drop where current.status == .dropped || current.status == .superseded:
                syncNote = "已移除"
            case .confirm, .create:
                syncNote = "这条承诺已处理"
            default:
                syncNote = current.status == .active && unchanged
                    ? "这条承诺已处理"
                    : "操作未生效：手表上的状态已更新"
            }
        }
    }

    private func persistCursor() {
        let defaults = UserDefaults.standard
        if let lastSequence { defaults.set(lastSequence, forKey: CursorKey.sequence) } else { defaults.removeObject(forKey: CursorKey.sequence) }
        if let lastGeneratedAt { defaults.set(lastGeneratedAt, forKey: CursorKey.generatedAt) } else { defaults.removeObject(forKey: CursorKey.generatedAt) }
        if let lastLedgerID { defaults.set(lastLedgerID.uuidString, forKey: CursorKey.ledgerID) } else { defaults.removeObject(forKey: CursorKey.ledgerID) }
        defaults.set(try? JSONEncoder().encode(retiredLedgerIDs.map(\.uuidString)), forKey: CursorKey.retired)
        if let legacyLastSequence { defaults.set(legacyLastSequence, forKey: CursorKey.legacySequence) } else { defaults.removeObject(forKey: CursorKey.legacySequence) }
        if let legacyLastGeneratedAt { defaults.set(legacyLastGeneratedAt, forKey: CursorKey.legacyGeneratedAt) } else { defaults.removeObject(forKey: CursorKey.legacyGeneratedAt) }
    }

    // MARK: 读取

    /// 本人进行中的承诺
    var mine: [Commitment] { ledger.myOpen }

    /// 有效承诺（本人 active / done）：长期记忆与复盘共用同一口径。
    var validCommitments: [Commitment] {
        ledger.commitments.filter { $0.promisor.isMe && ($0.status == .active || $0.status == .done) }
    }

    /// 只属于有效承诺的原话（按 utteranceID 计数，不含纯状态修订）。
    var validUtterances: [Utterance] {
        let ids = Set(validCommitments.flatMap { $0.revisions.compactMap(\.utteranceID) })
        var seen = Set<UUID>()
        return ledger.utterances.filter { ids.contains($0.id) && seen.insert($0.id).inserted }
    }

    /// 本人已完成的承诺（按完成时间倒序）
    var finished: [Commitment] {
        ledger.completed.sorted { $0.updatedAt > $1.updatedAt }
    }

    var review: WeeklyReview {
        WeeklyReview.compute(commitments: ledger.commitments, weekOf: Date())
    }

    func utterances(for commitment: Commitment) -> [Utterance] {
        ledger.utterances(for: commitment)
    }

    /// 卡片标题。动作太短时直接用原话，因为此时精简过的动作短语反而更难懂。
    func title(for commitment: Commitment) -> String {
        if commitment.action.count >= 4 { return commitment.action }
        if let first = utterances(for: commitment).first { return first.text }
        return commitment.action
    }

    /// 该承诺是否正在等待手表确认本次操作。
    func isSyncing(_ id: UUID) -> Bool {
        syncingIDs.contains(id)
    }

    // MARK: 动作

    /// 把动作送回手表。手表是账本的真相，不提前改本地账本；
    /// 携带发起时看到的 `updatedAt`，过期或已处理的指令由手表拒绝并回推最新快照。
    private func relay(_ action: LinkCommand.Action, _ commitment: Commitment) {
        guard !isDemo, commitment.promisor.isMe, commitment.status == .active else { return }
        guard !syncingIDs.contains(commitment.id) else { return }
        syncingIDs.insert(commitment.id)
        let now = Date()
        let commandID = UUID()
        pendingCommands[commitment.id] = PendingCommand(
            action: action,
            expectedUpdatedAt: commitment.updatedAt,
            sentAt: now,
            commandID: commandID,
            expectedBusinessVersion: commitment.businessVersion
        )
        PhoneLink.shared.send(
            LinkCommand(
                action: action,
                commitmentID: commitment.id,
                at: now,
                expectedUpdatedAt: commitment.updatedAt,
                expectedBusinessVersion: commitment.businessVersion,
                commandID: commandID
            )
        )
        // 超时兜底：手表长时间没有回执时结束「正在同步」，并明确告知可重试。
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self else { return }
            if self.pendingCommands[commitment.id]?.commandID == commandID {
                self.pendingCommands.removeValue(forKey: commitment.id)
                self.syncingIDs.remove(commitment.id)
                self.syncNote = "同步超时，请重试"
            }
        }
    }

    /// 「不是我答应的」——不删除原话，只把结论撤掉；由手表落账后回推。
    func dismiss(_ commitment: Commitment) {
        relay(.drop, commitment)
    }

    func complete(_ commitment: Commitment) {
        relay(.complete, commitment)
    }

    func toggleExpanded(_ id: UUID) {
        if expandedIDs.contains(id) { expandedIDs.remove(id) } else { expandedIDs.insert(id) }
    }

    // MARK: 自检

    /// `-reminderProbe` 启动时跑一次：申请权限 → 写一条 → 读回来。
    /// 只打印结果，不改界面，用 `simctl launch --console-pty` 看输出。
    static func runReminderProbe(_ ledger: CommitmentLedger) async {
        probeLog("开始")
        defer { probeLog("结束") }
        do {
            let store = try await ReminderWriter.requestStore()
            probeLog("权限 OK")
            guard let target = ledger.commitments.first(where: { $0.promisor.isMe && $0.status == .active }) else {
                probeLog("没有可写的承诺")
                return
            }
            let identifier = try await ReminderWriter.write(
                title: target.action,
                notes: "来自 Athos 自检",
                due: target.due,
                store: store
            )
            probeLog("写入 OK id=\(identifier)")
            let found = await ReminderWriter.find(title: target.action, store: store)
            probeLog("读回 \(found.count) 条：\(found.map(\.title))")
        } catch {
            probeLog("失败：\(error.localizedDescription)")
        }
    }

    /// 模拟器里 `print` 抓不到（--console 只回放系统日志），
    /// 所以自检结果写进 App 容器的文件，用 simctl get_app_container 取。
    static func probeLog(_ message: String) {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = directory.appendingPathComponent("reminder-probe.log")
        let line = ISO8601DateFormatter().string(from: Date()) + "  " + message + "\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    // MARK: 演示数据

    /// 演示用的对话，按用户的真实场景编排：
    /// 答应 → 改期（同一条）、征询（被忽略，保留原话）、对方请求（被忽略）、
    /// 明确承诺与改期，撑起周复盘那句话。
    private func seed() {
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        calendar.timeZone = .current

        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: now)
        let daysFromMonday = (weekday == 1) ? 6 : weekday - 2
        let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: today) ?? today

        func slot(_ dayOffset: Int, _ hour: Int, _ minute: Int) -> Date {
            var day = calendar.date(byAdding: .day, value: dayOffset, to: monday) ?? monday
            if day > today { day = today }
            var date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            if date > now { date = now.addingTimeInterval(-120) }
            return date
        }

        let me: Speaker = .me
        let xiaoli: Speaker = .other(name: "小李")

        var index = 0
        func feed(_ text: String, at date: Date, speaker: Speaker = .me) {
            index += 1
            let utterance = Utterance(
                segmentFile: String(format: "seg-demo-%02d.m4a", index),
                offsetInSegment: 0,
                duration: 3.4,
                recordedAt: date,
                speaker: speaker,
                text: text
            )
            lastDecision = ledger.ingest(utterance)
        }

        // 周一上午：先答应，两分钟后改期——同一条承诺，两句原话都留着
        feed("我周五前把报价发给小李", at: slot(0, 9, 12), speaker: me)
        feed("改到下周一吧", at: slot(0, 9, 14), speaker: me)

        // 周一：一句征询（保留原话，不生成承诺）
        feed("要不周五发？", at: slot(0, 10, 5), speaker: me)

        // 周一：对方在请求我（保留原话，不生成承诺）
        feed("你有空帮我看一下吗？", at: slot(0, 11, 30), speaker: xiaoli)

        // 周二：三件当场没说时间的活，其中两件后来改期
        feed("我把合同整理一下", at: slot(1, 9, 0), speaker: me)
        feed("我给王总回个电话", at: slot(1, 9, 2), speaker: me)
        // 生活 / 学习各一条，让当日事件的分类标签不止「工作」一种
        feed("我周六把体检预约一下", at: slot(1, 10, 20), speaker: me)
        feed("我明天把英语课笔记整理一下", at: slot(1, 11, 10), speaker: me)
        feed("合同整理改到周四吧", at: slot(1, 12, 40), speaker: me)
        feed("我给运营发个版本", at: slot(2, 10, 20), speaker: me)
        feed("给运营发版本改到周五", at: slot(2, 11, 0), speaker: me)

        // 一条上周的历史承诺，用来演示「已完成」区块；不在本周，不进周复盘
        if let lastWeek = calendar.date(byAdding: .day, value: -7, to: slot(0, 9, 0)) {
            feed("我把周报发给张总", at: lastWeek, speaker: me)
            if let done = ledger.commitments.last {
                ledger.setStatus(done.id, to: .done, at: now.addingTimeInterval(-3600))
            }
        }

        // 与上面的原话时间对齐：每段 10 分钟，摘出了下面这几句。
        var recordingIndex = 0
        func recording(dayOffset: Int, hour: Int, minute: Int, title: String) {
            recordingIndex += 1
            demoRecordings.append(DemoRecording(
                id: String(format: "demo-rec-%02d", recordingIndex),
                startedAt: slot(dayOffset, hour, minute),
                duration: 600,
                title: title
            ))
        }
        recording(dayOffset: 0, hour: 9, minute: 8, title: "周五前把报价发给小李")
        recording(dayOffset: 0, hour: 10, minute: 0, title: "要不周五发？")
        recording(dayOffset: 0, hour: 11, minute: 25, title: "你有空帮我看一下吗？")
        recording(dayOffset: 1, hour: 9, minute: 0, title: "合同整理，给王总回个电话")
        recording(dayOffset: 1, hour: 12, minute: 35, title: "合同整理改到周四")
        recording(dayOffset: 1, hour: 10, minute: 15, title: "把体检预约一下")
        recording(dayOffset: 1, hour: 11, minute: 5, title: "英语课笔记整理一下")
        recording(dayOffset: 2, hour: 10, minute: 15, title: "给运营发个版本")
        recording(dayOffset: 2, hour: 11, minute: 0, title: "发版本改到周五")
        recording(dayOffset: -7, hour: 9, minute: 0, title: "把周报发给张总")
    }
}
