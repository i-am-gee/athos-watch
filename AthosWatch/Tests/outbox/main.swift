import Foundation

// 真实 CommandOutbox + ActionEditStore 回归（review 第二轮整改）：
// 仅替换网络发送端 PhoneLink 为记录桩，其余队列事务、持久化、回执校验、超时调度、启动核对均为生产代码。

@MainActor
final class PhoneLink {
    static let shared = PhoneLink()
    var sent: [LinkCommand] = []
    func send(_ command: LinkCommand) {
        sent.append(command)
    }
}

var failures = 0
var total = 0

func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if condition {
        print("  PASS  \(name)")
    } else {
        failures += 1
        print("  FAIL  \(name)  \(detail())")
    }
}

let day = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
func makeSnapshot(
    ledger: UUID,
    sequence: Int = 1,
    generatedAt: TimeInterval = 1000,
    writable: Bool = true,
    protocolVersion: Int? = 2,
    supported: [String]? = ["drop", "complete", "create"],
    receipts: [CommandReceipt]? = nil,
    commitments: [Commitment] = []
) -> LedgerSnapshot {
    LedgerSnapshot(
        commitments: commitments,
        utterances: [],
        generatedAt: Date(timeIntervalSince1970: generatedAt),
        ledgerSequence: sequence,
        ledgerID: ledger,
        commandReceipts: receipts,
        supportedCommandActions: supported,
        commandProtocolVersion: protocolVersion,
        ledgerWritable: writable
    )
}

@MainActor
func makeEnvironment(_ name: String) -> (dir: URL, store: ActionEditStore, outbox: CommandOutbox) {
    UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityLedgerID")
    UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityState.v2")
    PhoneLink.shared.sent.removeAll()
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-outbox-\(name)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let store = ActionEditStore(storeURL: dir.appendingPathComponent("overrides.json"))
    let outbox = CommandOutbox(storeURL: dir.appendingPathComponent("outbox.json"), actionStore: store)
    return (dir, store, outbox)
}

@MainActor
func makeAction(_ store: ActionEditStore, text: String = "发报告", actionID: String = "a1") -> UUID {
    let record = store.ensureRecord(
        dayKey: "2026-12-18",
        topicID: "t1",
        action: TopicActionItem(id: actionID, text: text, evidenceSentenceIDs: ["s1"])
    )!
    let edited = text + "给小李"
    _ = store.update(localID: record.id, text: edited, deadlineText: nil, due: nil)
    return record.id
}

@MainActor
func runSyncSuite() async {
    // 1. 提交、协议校验、等待保护、saveFailed 后仍保护、同序号恢复可写补发、成功关联
    do {
        let env = makeEnvironment("basic")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger))
        let submitted = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        check("提交后立即发送一次且进入 pending", submitted?.state == .pending && PhoneLink.shared.sent.count == 1,
              "state=\(String(describing: submitted?.state)) sent=\(PhoneLink.shared.sent.count)")
        guard let command = PhoneLink.shared.sent.first, let commandID = command.commandID else {
            return
        }
        check("命令携带协议版本、目标账本与冻结载荷",
              command.protocolVersion == 2 && command.targetLedgerID == ledger
              && command.createPayload?.action == "发报告给小李")
        check("待办写入等待标记", env.store.record(localID: actionID)?.pendingCommandID == commandID)
        check("等待期间禁止编辑与删除",
              !env.store.update(localID: actionID, text: "篡改", deadlineText: nil, due: nil)
              && !env.store.delete(localID: actionID))

        // saveFailed：进入 needsRetry 但保持保护，旧载荷继续冻结
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledger, generatedAt: 1100,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID, outcome: .saveFailed)]
        ))
        let afterFail = env.outbox.activeRecord(forSourceAction: actionID)
        check("saveFailed 进入 needsRetry 且保留等待保护",
              afterFail?.state == .needsRetry
              && env.store.record(localID: actionID)?.pendingCommandID == commandID
              && !env.store.delete(localID: actionID)
              && !env.store.update(localID: actionID, text: "篡改", deadlineText: nil, due: nil))
        check("saveFailed 不自动立即重发（冷却/能力未变化）", PhoneLink.shared.sent.count == 1)

        // 冷却结束后，同账本同序号快照（可写恢复）：复用同一命令 ID 重发
        env.outbox.retryCooldown = 0.0
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, generatedAt: 1200, writable: true))
        check("同账本同序号可写快照触发同命令重发",
              PhoneLink.shared.sent.count == 2
              && PhoneLink.shared.sent[0].commandID == PhoneLink.shared.sent[1].commandID
              && PhoneLink.shared.sent[0].createPayload == PhoneLink.shared.sent[1].createPayload,
              "sent=\(PhoneLink.shared.sent.count)")

        // 成功回执：写入关联并移除队列
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledger, generatedAt: 1300,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .success, resolvedCommitmentID: command.commitmentID)]
        ))
        check("成功回执写入本地关联并清空等待标记",
              env.store.record(localID: actionID)?.linkedCommitmentID == command.commitmentID
              && env.store.record(localID: actionID)?.pendingCommandID == nil)
        check("关联成功后移除队列记录", env.outbox.records.isEmpty)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 2. 独立超时重发：不依赖任何新快照
    do {
        let env = makeEnvironment("timeout")
        let ledger = UUID()
        env.outbox.pendingResendTimeout = 0.15
        env.outbox.retryCooldown = 0.05
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        let firstCount = PhoneLink.shared.sent.count
        try? await Task.sleep(nanoseconds: 320_000_000)
        let sent = PhoneLink.shared.sent
        check("超时由独立调度触发同命令 ID 重发（无新快照）",
              firstCount == 1 && sent.count >= 2
              && sent.allSatisfy { $0.commandID == sent[0].commandID }
              && sent.allSatisfy { $0.createPayload == sent[0].createPayload },
              "first=\(firstCount) sent=\(sent.count)")
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 3. 手机发送前协议版本校验
    do {
        let env = makeEnvironment("protocol")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, protocolVersion: 1))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        let record = env.outbox.activeRecord(forSourceAction: actionID)
        check("旧协议手表不发送创建命令并停为 waiting",
              PhoneLink.shared.sent.isEmpty && record?.state == .waiting
              && (record?.note?.contains("协议版本") ?? false),
              "sent=\(PhoneLink.shared.sent.count) state=\(String(describing: record?.state))")
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 4. 只读账本：从未发送保持 waiting（保护且可取消）；同账本同序号恢复可写后补发
    do {
        let env = makeEnvironment("readonly")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 5, generatedAt: 1000, writable: false))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        let waiting = env.outbox.activeRecord(forSourceAction: actionID)
        let commandID = waiting?.commandID ?? UUID()
        check("只读账本不发送并保持 waiting（保持保护、可取消）",
              PhoneLink.shared.sent.isEmpty && waiting?.state == .waiting
              && env.store.record(localID: actionID)?.pendingCommandID == commandID
              && env.outbox.canCancel(commandID: commandID))
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 5, generatedAt: 1100, writable: true))
        check("同账本同序号恢复可写后补发同命令",
              PhoneLink.shared.sent.count == 1
              && env.outbox.activeRecord(forSourceAction: actionID)?.state == .pending)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 5. 换表后旧账本成功回执迟到不得建立当前关联；终态 failed 不再接受任何回执
    do {
        let env = makeEnvironment("ledger")
        let ledgerA = UUID()
        let ledgerB = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledgerA))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let command = PhoneLink.shared.sent.first, let commandID = command.commandID else { return }
        // 换表：当前账本变为 B
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledgerB, generatedAt: 1100))
        // 旧账本 A 的成功回执迟到（只能走回执专用快照路径）
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledgerA, generatedAt: 1200,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .success, resolvedCommitmentID: command.commitmentID)]
        ), updateCapabilities: false)
        check("旧账本 A 的成功回执不建立当前关联",
              env.store.record(localID: actionID)?.linkedCommitmentID == nil
              && env.outbox.activeRecord(forSourceAction: actionID)?.state == .pending
              && env.store.record(localID: actionID)?.pendingCommandID == commandID)

        // 当前账本 B 收到同命令 ID 的成功回执：目标账本不匹配也不得应用
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledgerB, generatedAt: 1300,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .success, resolvedCommitmentID: command.commitmentID)]
        ))
        check("目标账本不匹配的成功回执不应用",
              env.store.record(localID: actionID)?.linkedCommitmentID == nil
              && env.outbox.activeRecord(forSourceAction: actionID)?.state == .pending)

        try? FileManager.default.removeItem(at: env.dir)
    }

    // 5b. 终态 failed 吸收性：rejected 后同命令的 success 回执不得生效
    do {
        let env = makeEnvironment("terminal")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let command = PhoneLink.shared.sent.first, let commandID = command.commandID else { return }
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledger, generatedAt: 1100,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .rejected, reasonCode: "rejected")]
        ))
        let rejected = env.outbox.activeRecord(forSourceAction: actionID)
        check("被拒绝进入终态 failed 并解除等待保护",
              rejected?.state == .failed && env.store.record(localID: actionID)?.pendingCommandID == nil
              && env.store.record(localID: actionID)?.linkedCommitmentID == nil)
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledger, generatedAt: 1200,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .success, resolvedCommitmentID: command.commitmentID)]
        ))
        check("终态 failed 不因 lastOutcome 不同再应用成功回执",
              env.outbox.activeRecord(forSourceAction: actionID)?.state == .failed
              && env.store.record(localID: actionID)?.linkedCommitmentID == nil
              && env.store.record(localID: actionID)?.pendingCommandID == nil)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 6. 关联写盘失败：进入 needsLink，不丢队列，恢复后重试只补写关联不重发命令
    do {
        let env = makeEnvironment("needslink")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let command = PhoneLink.shared.sent.first, let commandID = command.commandID else { return }
        let sentBefore = PhoneLink.shared.sent.count
        // 目录设为只读：ActionEditStore 原子写盘失败
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: env.dir.path)
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledger, generatedAt: 1100,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .success, resolvedCommitmentID: command.commitmentID)]
        ))
        let record = env.outbox.activeRecord(forSourceAction: actionID)
        check("关联写盘失败进入 needsLink 且不丢失队列",
              record?.state == .needsLink && record?.resolvedCommitmentID == command.commitmentID
              && env.store.record(localID: actionID)?.linkedCommitmentID == nil)
        check("needsLink 仍阻止编辑/删除",
              !env.store.delete(localID: actionID)
              && !env.store.update(localID: actionID, text: "篡改", deadlineText: nil, due: nil))
        // 恢复可写：重试
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: env.dir.path)
        env.outbox.retry(commandID: commandID)
        check("恢复后重试只补写本地关联、不重发命令",
              env.store.record(localID: actionID)?.linkedCommitmentID == command.commitmentID
              && env.outbox.records.isEmpty && PhoneLink.shared.sent.count == sentBefore)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 7. 启动核对：入队后未登记等待标记的 waiting 命令不自动发送；孤立等待标记被清理
    do {
        UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityLedgerID")
        UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityState.v2")
        PhoneLink.shared.sent.removeAll()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athos-outbox-reconcile-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ActionEditStore(storeURL: dir.appendingPathComponent("overrides.json"))
        let actionID = makeAction(store)
        let ledger = UUID()
        let record = CommandOutbox.Record(
            commandID: UUID(),
            commitmentID: UUID(),
            actionRaw: LinkCommand.Action.create.rawValue,
            sourceActionID: actionID,
            payload: CreateCommitmentPayload(sourceActionID: actionID, action: "发报告给小李", due: nil,
                                             sourceDay: day, sourceEditVersion: 2, evidence: nil),
            targetLedgerID: ledger,
            createdAt: Date(),
            state: .waiting,
            lastSentAt: nil,
            lastOutcome: nil,
            reasonCode: nil,
            note: nil,
            resolvedCommitmentID: nil
        )
        try? LinkPayload.pack([record])?.write(to: dir.appendingPathComponent("outbox.json"))
        let outbox = CommandOutbox(storeURL: dir.appendingPathComponent("outbox.json"), actionStore: store)
        let reconciled = outbox.records.first
        check("启动核对：未登记等待标记的 waiting 命令终止且不发送",
              reconciled?.state == .failed && reconciled?.reasonCode == "localPendingFailed"
              && PhoneLink.shared.sent.isEmpty,
              "state=\(String(describing: reconciled?.state)) reason=\(String(describing: reconciled?.reasonCode)) sent=\(PhoneLink.shared.sent.count)")
        outbox.consume(snapshot: makeSnapshot(ledger: ledger, generatedAt: 2000))
        check("启动核对后事件到达仍不发送", PhoneLink.shared.sent.isEmpty)

        // 孤立等待标记：覆盖层有 pendingCommandID 但队列无记录
        _ = store.setPending(localID: actionID, commandID: UUID())
        let outbox2 = CommandOutbox(storeURL: dir.appendingPathComponent("empty-outbox.json"), actionStore: store)
        check("启动核对清理无对应队列记录的孤立等待标记",
              store.record(localID: actionID)?.pendingCommandID == nil && outbox2.records.isEmpty)
    }

    // 8. 取消 waiting/needsRetry：清除标记并允许再次加入
    do {
        let env = makeEnvironment("cancel")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, writable: false))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let commandID = env.outbox.activeRecord(forSourceAction: actionID)?.commandID else { return }
        check("从未发送的 waiting 可取消", env.outbox.canCancel(commandID: commandID))
        let cancelled = env.outbox.cancel(commandID: commandID)
        check("取消等待项清除队列与本地等待标记",
              cancelled && env.outbox.records.isEmpty
              && env.store.record(localID: actionID)?.pendingCommandID == nil
              && PhoneLink.shared.sent.isEmpty)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, generatedAt: 2000, writable: true))
        check("取消后不补发旧命令", PhoneLink.shared.sent.isEmpty && env.outbox.records.isEmpty)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 9. R3-03：已正确登记等待标记的 waiting 冷启动保留，不误判为失败，能力恢复后补发
    do {
        let env = makeEnvironment("waiting-coldstart")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 1, generatedAt: 1000, writable: false))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        let before = env.outbox.activeRecord(forSourceAction: actionID)
        let restarted = CommandOutbox(
            storeURL: env.dir.appendingPathComponent("outbox.json"),
            actionStore: env.store
        )
        let after = restarted.activeRecord(forSourceAction: actionID)
        check("已登记等待标记的正常 waiting 冷启动保留",
              before?.state == .waiting && after?.state == .waiting
              && after?.commandID == before?.commandID
              && after?.reasonCode != "localPendingFailed"
              && PhoneLink.shared.sent.isEmpty,
              "before=\(String(describing: before?.state)) after=\(String(describing: after?.state)) reason=\(String(describing: after?.reasonCode))")
        restarted.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 2, generatedAt: 2000, writable: true))
        check("正常 waiting 恢复可写后补发同命令",
              PhoneLink.shared.sent.count == 1
              && PhoneLink.shared.sent.first?.commandID == before?.commandID)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 10. R3-01：needsLink 吸收迟到失败回执；换表后重试不得把旧账本承诺写入当前待办
    do {
        let env = makeEnvironment("needslink-ledger")
        let ledgerA = UUID()
        let ledgerB = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledgerA, sequence: 1, generatedAt: 1000))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let command = PhoneLink.shared.sent.first, let commandID = command.commandID else { return }
        let sentBefore = PhoneLink.shared.sent.count
        // 关联写盘失败 → needsLink（本地 linkedCommitmentID 未写入）
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: env.dir.path)
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledgerA, sequence: 2, generatedAt: 1100,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .success, resolvedCommitmentID: command.commitmentID)]
        ))
        let linking = env.outbox.activeRecord(forSourceAction: actionID)
        check("成功回执遇本机待办写盘失败进入 needsLink",
              linking?.state == .needsLink && linking?.resolvedCommitmentID == command.commitmentID
              && env.store.record(localID: actionID)?.linkedCommitmentID == nil)
        // 迟到/乱序的只读与拒绝回执不得把已确认成功回退
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledgerA, sequence: 3, generatedAt: 1200,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID, outcome: .readOnly)]
        ))
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledgerA, sequence: 4, generatedAt: 1300,
            receipts: [CommandReceipt(commandID: commandID, commitmentID: command.commitmentID,
                                      outcome: .rejected, reasonCode: "rejected")]
        ))
        let afterLate = env.outbox.activeRecord(forSourceAction: actionID)
        check("needsLink 吸收迟到的只读/拒绝回执",
              afterLate?.state == .needsLink
              && env.store.record(localID: actionID)?.linkedCommitmentID == nil)
        // 换表 B + 本地恢复可写：重试只应激进终止，绝不能把 A 的承诺 ID 写入待办
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: env.dir.path)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledgerB, sequence: 1, generatedAt: 1400))
        env.outbox.retry(commandID: commandID)
        let afterSwitch = env.outbox.activeRecord(forSourceAction: actionID)
        check("needsLink 换表后重试不写入旧账本关联并终止",
              env.store.record(localID: actionID)?.linkedCommitmentID == nil
              && afterSwitch?.state == .failed && afterSwitch?.reasonCode == "ledgerChanged"
              && env.store.record(localID: actionID)?.pendingCommandID == nil
              && PhoneLink.shared.sent.count == sentBefore,
              "state=\(String(describing: afterSwitch?.state)) reason=\(String(describing: afterSwitch?.reasonCode)) linked=\(String(describing: env.store.record(localID: actionID)?.linkedCommitmentID))")
        // 同一待办可在新账本重新加入（不阻塞）
        check("旧关联失效后允许在新账本重新加入",
              env.outbox.submitCreate(
                sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
              ) != nil)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 11. R3-02：已发送命令在能力降级/超时后仍保持 pending 且不可取消；不可取消的取消调用不丢队列
    do {
        let env = makeEnvironment("sent-protect")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.pendingResendTimeout = 0.05
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 1, generatedAt: 1000))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let command = PhoneLink.shared.sent.first, let commandID = command.commandID else { return }
        check("pending 命令不可取消", !env.outbox.canCancel(commandID: commandID))
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledger, sequence: 2, generatedAt: 2000,
            writable: false, protocolVersion: 1, supported: []
        ))
        try? await Task.sleep(nanoseconds: 120_000_000)
        env.outbox.resendEligible()
        let afterDowngrade = env.outbox.activeRecord(forSourceAction: actionID)
        check("已发送命令能力降级/超时后仍为 pending 且不可取消",
              afterDowngrade?.state == .pending
              && PhoneLink.shared.sent.count == 1
              && !env.outbox.canCancel(commandID: commandID))
        check("不可取消的取消调用被拒绝且保留队列与等待标记",
              !env.outbox.cancel(commandID: commandID)
              && !(env.outbox.lastError ?? "").isEmpty
              && env.outbox.records.contains { $0.commandID == commandID }
              && env.store.record(localID: actionID)?.pendingCommandID == commandID)
        try? await Task.sleep(nanoseconds: 100_000_000)
        env.outbox.consume(snapshot: makeSnapshot(
            ledger: ledger, sequence: 3, generatedAt: 3000,
            writable: true, protocolVersion: 2, supported: ["drop", "complete", "create"]
        ))
        check("能力恢复后已发送命令复用同命令 ID 补发",
              PhoneLink.shared.sent.count >= 2
              && PhoneLink.shared.sent.allSatisfy { $0.commandID == commandID },
              "sent=\(PhoneLink.shared.sent.count) state=\(String(describing: env.outbox.activeRecord(forSourceAction: actionID)?.state)) note=\(String(describing: env.outbox.activeRecord(forSourceAction: actionID)?.note)) err=\(String(describing: env.outbox.lastError))")
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 12. R3-05：能力刷新独立游标，同序号乱序快照不回退；冷启动恢复持久能力状态
    do {
        let env = makeEnvironment("capability-order")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 20, generatedAt: 5000, writable: false))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        check("只读能力快照下不发送", PhoneLink.shared.sent.isEmpty)
        // 同序号更旧的可写快照：业务游标判定仍通过，但独立能力游标必须拒绝
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 20, generatedAt: 4000, writable: true))
        check("同序号更旧可写快照不回退只读能力",
              PhoneLink.shared.sent.isEmpty
              && env.outbox.activeRecord(forSourceAction: actionID)?.state == .waiting)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 20, generatedAt: 6000, writable: true))
        check("同序号更新可写快照恢复能力并补发",
              PhoneLink.shared.sent.count == 1
              && env.outbox.activeRecord(forSourceAction: actionID)?.state == .pending)
        // 可写后收到同序号更旧只读快照：不得回退；新提交仍应立即发送
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 20, generatedAt: 5500, writable: false))
        let secondID = makeAction(env.store, text: "订会议室", actionID: "a2")
        _ = env.outbox.submitCreate(
            sourceActionID: secondID, text: "订会议室", due: nil, dayKey: day, editVersion: 2
        )
        check("同序号更旧只读快照不回退已恢复的可写能力",
              PhoneLink.shared.sent.count == 2)
        try? FileManager.default.removeItem(at: env.dir)
    }
    do {
        let env = makeEnvironment("capability-restore")
        let ledger = UUID()
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 5, generatedAt: 5000, writable: false))
        let restarted = CommandOutbox(
            storeURL: env.dir.appendingPathComponent("outbox.json"),
            actionStore: env.store
        )
        let actionID = makeAction(env.store, text: "写周报", actionID: "a3")
        _ = restarted.submitCreate(
            sourceActionID: actionID, text: "写周报", due: nil, dayKey: day, editVersion: 2
        )
        check("冷启动恢复持久能力：只读账本不被当作可写而发送",
              PhoneLink.shared.sent.isEmpty
              && restarted.activeRecord(forSourceAction: actionID)?.state == .waiting)
        restarted.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 5, generatedAt: 4000, writable: true))
        check("冷启动后同序号更旧快照仍被拒绝", PhoneLink.shared.sent.isEmpty)
        restarted.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 5, generatedAt: 6000, writable: true))
        check("冷启动后同序号更新快照恢复可写并补发", PhoneLink.shared.sent.count == 1)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // 13. R3-08：取消写入失败给出可见原因并保持队列/等待标记，恢复后可取消
    do {
        let env = makeEnvironment("cancel-failure")
        let ledger = UUID()
        let actionID = makeAction(env.store)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 1, generatedAt: 1000, writable: false))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let commandID = env.outbox.activeRecord(forSourceAction: actionID)?.commandID else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: env.dir.path)
        let failed = env.outbox.cancel(commandID: commandID)
        check("取消写入失败返回 false 并保留队列与等待标记",
              !failed && env.outbox.records.contains { $0.commandID == commandID }
              && env.outbox.activeRecord(forSourceAction: actionID)?.state == .waiting
              && env.store.record(localID: actionID)?.pendingCommandID == commandID
              && !(env.outbox.lastError ?? "").isEmpty,
              "err=\(env.outbox.lastError ?? "nil")")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: env.dir.path)
        check("恢复可写后取消成功",
              env.outbox.cancel(commandID: commandID)
              && env.outbox.records.isEmpty
              && env.store.record(localID: actionID)?.pendingCommandID == nil)
        try? FileManager.default.removeItem(at: env.dir)
    }
}

@MainActor
func runJoinFeedbackSuite() async {
    // R06：未绑定账本加入后反馈只说明本机保存，不阻塞、不误报自动同步
    do {
        let env = makeEnvironment("iso-feedback")
        let actionID = makeAction(env.store, text: "整理名单", actionID: "iso1")
        let submitted = env.outbox.submitCreate(
            sourceActionID: actionID, text: "整理名单给小李", due: nil, dayKey: day, editVersion: 2
        )
        let feedback = env.outbox.joinFeedback(forSourceAction: actionID)
        check("未绑定账本时加入明确仅保存在本机",
              submitted?.state == .waiting && feedback?.message == "已加入承诺，仅保存在本机"
              && feedback?.isFailure == false,
              "state=\(String(describing: submitted?.state)) feedback=\(String(describing: feedback))")
        check("未绑定账本不提示连接后自动同步",
              feedback?.message.contains("连接") == false && feedback?.message.contains("同步") == false)
        try? FileManager.default.removeItem(at: env.dir)
    }
    // R06/R07：已绑定账本反馈；换表失败独立进入需要处理，并支持重新加入与清理
    do {
        let env = makeEnvironment("bound-feedback")
        let ledger = UUID()
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger))
        let actionID = makeAction(env.store, text: "发报价", actionID: "b1")
        let submitted = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报价给客户", due: nil, dayKey: day, editVersion: 2
        )
        let feedback = env.outbox.joinFeedback(forSourceAction: actionID)
        check("已绑定且已发送提示正在同步",
              submitted?.state == .pending && feedback?.message == "已加入承诺，正在同步"
              && feedback?.isFailure == false,
              "state=\(String(describing: submitted?.state)) feedback=\(String(describing: feedback))")
        check("加入反馈不包含阻塞式等待连接手表",
              feedback?.message.contains("等待连接手表") == false)

        env.outbox.pendingResendTimeout = 0
        env.outbox.retryCooldown = 0
        env.outbox.consume(snapshot: makeSnapshot(ledger: UUID()))
        env.outbox.resendEligible()
        let failed = env.outbox.records.first { $0.sourceActionID == actionID }
        let failedFeedback = env.outbox.joinFeedback(forSourceAction: actionID)
        check("换表后命令失败且反馈标记需要处理",
              failed?.state == .failed && failedFeedback?.isFailure == true
              && (failedFeedback?.message.isEmpty == false),
              "state=\(String(describing: failed?.state)) feedback=\(String(describing: failedFeedback))")
        if let failedID = failed?.commandID {
            let rejoined = env.outbox.rejoin(commandID: failedID)
            let active = env.outbox.activeRecord(forSourceAction: actionID)
            check("失败记录可重新加入（生成新命令）",
                  rejoined && env.outbox.records.first(where: { $0.commandID == failedID }) == nil
                  && active != nil && active?.state != .failed,
                  "rejoined=\(rejoined) active=\(String(describing: active?.state))")
        } else {
            check("失败记录可重新加入（生成新命令）", false)
        }

        // 再次换表使记录失败，然后清理
        env.outbox.consume(snapshot: makeSnapshot(ledger: UUID()))
        env.outbox.resendEligible()
        if let failedAgain = env.outbox.records.first(where: { $0.sourceActionID == actionID }),
           failedAgain.state == .failed {
            let dismissed = env.outbox.dismissFailed(commandID: failedAgain.commandID)
            check("失败记录可清理并解除待办等待标记",
                  dismissed && !env.outbox.records.contains { $0.commandID == failedAgain.commandID }
                  && env.store.record(localID: actionID)?.pendingCommandID == nil)
        } else {
            check("失败记录可清理并解除待办等待标记", false)
        }
        try? FileManager.default.removeItem(at: env.dir)
    }
}

@MainActor
func runRejoinFailureSuite() async {
    // review R07：来源待办已删除时重新加入必须失败，且原失败记录保持原样。
    let env = makeEnvironment("rejoin-source-missing")
    let ledger = UUID()
    env.outbox.consume(snapshot: makeSnapshot(ledger: ledger))
    let actionID = makeAction(env.store, text: "发报价", actionID: "rj1")
    _ = env.outbox.submitCreate(sourceActionID: actionID, text: "发报价给客户", due: nil, dayKey: day, editVersion: 2)
    env.outbox.pendingResendTimeout = 0
    env.outbox.retryCooldown = 0
    env.outbox.consume(snapshot: makeSnapshot(ledger: UUID()))
    env.outbox.resendEligible()
    guard let failed = env.outbox.records.first(where: { $0.sourceActionID == actionID && $0.state == .failed }) else {
        check("来源已删除时重新加入失败并保留原记录", false, "未生成失败记录")
        return
    }
    _ = env.store.delete(localID: actionID)
    let ok = env.outbox.rejoin(commandID: failed.commandID)
    let kept = env.outbox.records.contains { $0.commandID == failed.commandID && $0.state == .failed }
    check("来源已删除时重新加入失败并保留原记录",
          !ok && kept && (env.outbox.lastError?.isEmpty == false),
          "ok=\(ok) kept=\(kept) err=\(env.outbox.lastError ?? "nil")")
    check("来源已删除时待办等待标记不被错误改写",
          env.store.record(localID: actionID)?.pendingCommandID == nil
          || env.store.record(localID: actionID)?.pendingCommandID == failed.commandID)
    try? FileManager.default.removeItem(at: env.dir)
}

@MainActor
func runR07HardeningSuite() async {
    // R07 复核 A：来源待办未登记等待标记的 waiting 命令，能力恢复后也不得自动补发。
    do {
        let env = makeEnvironment("r07-orphan-waiting")
        let ledger = UUID()
        let actionID = makeAction(env.store, text: "发报告", actionID: "o1")
        // 已有账本但能力暂不支持 create：提交后是已绑定账本的 waiting（非 manual 自动补发候选）
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 1, generatedAt: 1000, supported: []))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        let waiting = env.outbox.activeRecord(forSourceAction: actionID)
        check("能力未就绪时提交停留在 waiting 且未发送",
              waiting?.state == .waiting && PhoneLink.shared.sent.isEmpty,
              "state=\(String(describing: waiting?.state)) sent=\(PhoneLink.shared.sent.count)")
        // 模拟来源等待标记丢失（写盘中断/回滚失败残留）
        _ = env.store.setPending(localID: actionID, commandID: nil)
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 2, generatedAt: 2000, supported: ["create"]))
        let after = env.outbox.activeRecord(forSourceAction: actionID)
        check("等待标记缺失的命令能力恢复后不会自动发送（R07 复核）",
              after?.state == .failed && after?.reasonCode == "localPendingFailed"
              && PhoneLink.shared.sent.isEmpty,
              "state=\(String(describing: after?.state)) reason=\(String(describing: after?.reasonCode)) sent=\(PhoneLink.shared.sent.count)")
        env.outbox.resume()
        check("缺失等待标记的命令前台恢复也不补发（R07 复核）", PhoneLink.shared.sent.isEmpty)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // R07 复核 B：重新加入后 setPending 失败，且回滚/标记终态连续写盘失败时，
    // 新命令不得以 waiting 留在内存或磁盘被后续自动发送。
    do {
        UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityLedgerID")
        UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityState.v2")
        PhoneLink.shared.sent.removeAll()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("athos-outbox-r07-rollback-\(UUID().uuidString)", isDirectory: true)
        let outboxDir = base.appendingPathComponent("outbox", isDirectory: true)
        let overridesDir = base.appendingPathComponent("overrides", isDirectory: true)
        try? FileManager.default.createDirectory(at: outboxDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: overridesDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: overridesDir.path)
            try? FileManager.default.removeItem(at: base)
        }
        let store = ActionEditStore(storeURL: overridesDir.appendingPathComponent("overrides.json"))
        let outbox = CommandOutbox(storeURL: outboxDir.appendingPathComponent("outbox.json"), actionStore: store)
        let ledgerA = UUID()
        outbox.consume(snapshot: makeSnapshot(ledger: ledgerA, sequence: 1, generatedAt: 1000))
        let actionID = makeAction(store, text: "发报价", actionID: "rj2")
        _ = outbox.submitCreate(
            sourceActionID: actionID, text: "发报价给客户", due: nil, dayKey: day, editVersion: 2
        )
        outbox.pendingResendTimeout = 0
        outbox.retryCooldown = 0
        outbox.consume(snapshot: makeSnapshot(ledger: UUID()))
        outbox.resendEligible()
        guard let failed = outbox.records.first(where: { $0.sourceActionID == actionID && $0.state == .failed }) else {
            check("重新加入连续写盘失败不残留可发送命令", false, "未生成失败记录")
            return
        }
        let sentBefore = PhoneLink.shared.sent.count
        // 覆盖层目录只读 → setPending 必失败；队列写盘第 1 次（替换）成功，之后连续失败。
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: overridesDir.path)
        var persistCalls = 0
        outbox.testWillFailPersist = {
            persistCalls += 1
            return persistCalls == 1
        }
        let ok = outbox.rejoin(commandID: failed.commandID)
        outbox.testWillFailPersist = nil
        check("重新加入在待办写盘失败且回滚失败时返回失败",
              !ok && persistCalls >= 2,
              "ok=\(ok) persistCalls=\(persistCalls) err=\(outbox.lastError ?? "nil")")
        let states = outbox.records.filter { $0.sourceActionID == actionID }.map(\.state)
        check("回滚与标记终态均写盘失败时内存不残留 waiting/pending（R07 复核）",
              !states.isEmpty && states.allSatisfy { $0 == .failed },
              "states=\(states)")
        // 恢复可写并触发恢复补发，也不能发送已经告知用户失败的命令
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: overridesDir.path)
        outbox.resume()
        outbox.resendEligible()
        check("回滚失败的命令前台恢复不会自动发送（R07 复核）",
              PhoneLink.shared.sent.count == sentBefore
              && outbox.records.filter { $0.sourceActionID == actionID }.allSatisfy { $0.state == .failed },
              "sentBefore=\(sentBefore) sent=\(PhoneLink.shared.sent.count)")
    }

    // R07 复核 C：sourceActionID 为空的创建记录无法核对等待标记，启动核对必须终止且不发送。
    do {
        UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityLedgerID")
        UserDefaults.standard.removeObject(forKey: "athos.outbox.capabilityState.v2")
        PhoneLink.shared.sent.removeAll()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athos-outbox-r07-nosource-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ActionEditStore(storeURL: dir.appendingPathComponent("overrides.json"))
        let ledger = UUID()
        let record = CommandOutbox.Record(
            commandID: UUID(),
            commitmentID: UUID(),
            actionRaw: LinkCommand.Action.create.rawValue,
            sourceActionID: nil,
            payload: CreateCommitmentPayload(
                sourceActionID: UUID(), action: "发报价给客户", due: nil,
                sourceDay: day, sourceEditVersion: 1, evidence: nil
            ),
            targetLedgerID: ledger,
            createdAt: Date(),
            state: .waiting,
            lastSentAt: nil,
            lastOutcome: nil,
            reasonCode: nil,
            note: nil,
            resolvedCommitmentID: nil
        )
        try? LinkPayload.pack([record])?.write(to: dir.appendingPathComponent("outbox.json"))
        let outbox = CommandOutbox(storeURL: dir.appendingPathComponent("outbox.json"), actionStore: store)
        let reconciled = outbox.records.first
        check("来源缺失的创建记录启动核对直接终止且不发送（R07 复核）",
              reconciled?.state == .failed && reconciled?.reasonCode == "sourceMissing"
              && PhoneLink.shared.sent.isEmpty,
              "state=\(String(describing: reconciled?.state)) reason=\(String(describing: reconciled?.reasonCode)) sent=\(PhoneLink.shared.sent.count)")
        outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 2, generatedAt: 2000))
        outbox.resume()
        check("来源缺失的创建记录能力/前台恢复后仍不发送（R07 复核）", PhoneLink.shared.sent.isEmpty)
    }

    // R07 复核 D：发送前校验失败但终态写盘失败时，内存也必须立即终态且不发送。
    do {
        let env = makeEnvironment("r07-verify-commit-fail")
        let ledger = UUID()
        let actionID = makeAction(env.store, text: "发报告", actionID: "d1")
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 1, generatedAt: 1000, supported: []))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报告给小李", due: nil, dayKey: day, editVersion: 2
        )
        guard let waiting = env.outbox.activeRecord(forSourceAction: actionID), waiting.state == .waiting else {
            check("发送校验失败写盘失败仍内存终态（R07 复核）", false, "未进入 waiting")
            return
        }
        _ = env.store.setPending(localID: actionID, commandID: nil)
        env.outbox.testWillFailPersist = { false }
        env.outbox.retry(commandID: waiting.commandID)
        env.outbox.testWillFailPersist = nil
        let verified = env.outbox.activeRecord(forSourceAction: actionID)
        check("发送校验失败且终态写盘失败时内存立即终态（R07 复核）",
              verified?.state == .failed && verified?.reasonCode == "localPendingFailed"
              && PhoneLink.shared.sent.isEmpty,
              "state=\(String(describing: verified?.state)) reason=\(String(describing: verified?.reasonCode)) sent=\(PhoneLink.shared.sent.count)")
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 2, generatedAt: 2000, supported: ["create"]))
        env.outbox.resume()
        check("发送校验失败的命令能力恢复后不发送（R07 复核）", PhoneLink.shared.sent.isEmpty)
        try? FileManager.default.removeItem(at: env.dir)
    }

    // R07 复核 E：启动核对不得把 pending/needsRetry 不匹配的等待标记补写成自身 ID。
    do {
        let env = makeEnvironment("r07-pending-reconcile")
        let ledger = UUID()
        let actionID = makeAction(env.store, text: "发报价", actionID: "e1")
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 1, generatedAt: 1000))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报价给客户", due: nil, dayKey: day, editVersion: 2
        )
        guard let pending = env.outbox.activeRecord(forSourceAction: actionID), pending.state == .pending else {
            check("启动核对不替旧命令补写等待标记（R07 复核）", false, "未进入 pending")
            return
        }
        let sentBefore = PhoneLink.shared.sent.count
        _ = env.store.setPending(localID: actionID, commandID: nil)
        let restarted = CommandOutbox(
            storeURL: env.dir.appendingPathComponent("outbox.json"),
            actionStore: env.store
        )
        let after = restarted.activeRecord(forSourceAction: actionID)
        check("启动核对终止等待标记不匹配的 pending 记录（R07 复核）",
              after?.state == .failed && after?.reasonCode == "localPendingFailed"
              && env.store.record(localID: actionID)?.pendingCommandID == nil,
              "state=\(String(describing: after?.state)) reason=\(String(describing: after?.reasonCode)) marker=\(String(describing: env.store.record(localID: actionID)?.pendingCommandID))")
        restarted.pendingResendTimeout = 0
        restarted.retryCooldown = 0
        restarted.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 2, generatedAt: 2000))
        restarted.resume()
        check("启动核对终止的旧 pending 命令不会自动补发（R07 复核）",
              PhoneLink.shared.sent.count == sentBefore
              && restarted.activeRecord(forSourceAction: actionID)?.state == .failed,
              "sentBefore=\(sentBefore) sent=\(PhoneLink.shared.sent.count)")
        try? FileManager.default.removeItem(at: env.dir)
    }

    // R07 复核 F：启动核对判定终态后队列写盘失败，内存也不得回退成 pending/needsRetry。
    do {
        let env = makeEnvironment("r07-reconcile-persist-fail")
        let ledger = UUID()
        let actionID = makeAction(env.store, text: "发报价", actionID: "f1")
        env.outbox.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 1, generatedAt: 1000))
        _ = env.outbox.submitCreate(
            sourceActionID: actionID, text: "发报价给客户", due: nil, dayKey: day, editVersion: 2
        )
        guard let pending = env.outbox.activeRecord(forSourceAction: actionID), pending.state == .pending else {
            check("启动核对写盘失败仍保持内存终态（R07 复核）", false, "未进入 pending")
            return
        }
        let sentBefore = PhoneLink.shared.sent.count
        _ = env.store.setPending(localID: actionID, commandID: nil)
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: env.dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: env.dir.path)
            try? FileManager.default.removeItem(at: env.dir)
        }
        let restarted = CommandOutbox(
            storeURL: env.dir.appendingPathComponent("outbox.json"),
            actionStore: env.store
        )
        let after = restarted.activeRecord(forSourceAction: actionID)
        check("启动核对写盘失败时已判定终态的命令内存保持 failed（R07 复核）",
              after?.state == .failed && after?.reasonCode == "localPendingFailed"
              && PhoneLink.shared.sent.count == sentBefore,
              "state=\(String(describing: after?.state)) reason=\(String(describing: after?.reasonCode)) err=\(restarted.lastError ?? "nil")")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: env.dir.path)
        restarted.pendingResendTimeout = 0
        restarted.consume(snapshot: makeSnapshot(ledger: ledger, sequence: 2, generatedAt: 2000))
        restarted.resume()
        check("启动核对写盘失败的旧命令后续也不会自动补发（R07 复核）",
              PhoneLink.shared.sent.count == sentBefore
              && restarted.activeRecord(forSourceAction: actionID)?.state == .failed,
              "sentBefore=\(sentBefore) sent=\(PhoneLink.shared.sent.count)")
    }
}

await runSyncSuite()
await runJoinFeedbackSuite()
await runRejoinFailureSuite()
await runR07HardeningSuite()

print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(total) 项）")
} else {
    print("失败 \(failures) / \(total) 项")
    exit(1)
}
