import Foundation

// 创建承诺命令：协议编解码 / 能力字段兼容 / 账本手动创建 / 持久去重 / 换表失效 / 只读回执

var checks = 0
var failures = 0

func check(_ label: String, _ passed: Bool, _ detail: String = "") {
    checks += 1
    if !passed { failures += 1 }
    let mark = passed ? "PASS" : "FAIL"
    print("  \(mark)  \(label)\(detail.isEmpty ? "" : "   ← \(detail)")")
}

@MainActor
final class CommandStubLink: WatchLinkTransport {
    var onTranscript: ((TranscriptEnvelope) -> Bool)?
    var onCommand: ((LinkCommand) -> Void)?

    struct Push {
        let sequence: Int
        let ledgerID: UUID?
        let receipts: [CommandReceipt]
        let commitments: [Commitment]
    }

    private(set) var pushes: [Push] = []

    func push(
        _ ledger: CommitmentLedger,
        sequence: Int,
        ledgerID: UUID?,
        acknowledgedCommandID: UUID?,
        acknowledgedCommandIDs: [UUID],
        commandReceipts: [CommandReceipt]
    ) {
        pushes.append(Push(sequence: sequence, ledgerID: ledgerID,
                           receipts: commandReceipts, commitments: ledger.commitments))
    }
}

func makeDirectory(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-command-\(name)-\(UUID().uuidString.prefix(6))", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func payload(
    source: UUID = UUID(),
    action: String = "把报价发给小李",
    due: Date? = nil,
    day: Date = Date(timeIntervalSince1970: 1_800_000_000),
    editVersion: Int = 1
) -> CreateCommitmentPayload {
    CreateCommitmentPayload(
        sourceActionID: source, action: action, due: due, sourceDay: day,
        sourceEditVersion: editVersion, evidence: nil
    )
}

func createCommand(
    payload: CreateCommitmentPayload,
    commitmentID: UUID = UUID(),
    commandID: UUID = UUID(),
    target: UUID? = nil,
    protocolVersion: Int? = 2
) -> LinkCommand {
    LinkCommand(
        action: .create, commitmentID: commitmentID,
        at: Date(timeIntervalSince1970: 1_800_000_100),
        commandID: commandID, targetLedgerID: target,
        createPayload: payload, protocolVersion: protocolVersion
    )
}

@MainActor
func runTests() {
print("创建承诺协议与手表账本落账")

// 1. 协议编解码与旧端兼容
do {
    let evidence = CreateCommitmentPayload.Evidence(
        segmentID: "seg-a.m4a", revision: 2, mediaStart: 1.0, mediaDuration: 2.5, textFingerprint: "abc"
    )
    let original = CreateCommitmentPayload(
        sourceActionID: UUID(), action: "把最终报价发给小李",
        due: Date(timeIntervalSince1970: 1_800_500_000),
        sourceDay: Date(timeIntervalSince1970: 1_800_000_000), sourceEditVersion: 3,
        evidence: [evidence]
    )
    let encoded = try! JSONEncoder().encode(original)
    let decoded = try! JSONDecoder().decode(CreateCommitmentPayload.self, from: encoded)
    check("CreateCommitmentPayload 编解码保真", decoded == original)

    let target = UUID()
    let command = createCommand(payload: original, target: target)
    let commandData = try! JSONEncoder().encode(command)
    let decodedCommand = try! JSONDecoder().decode(LinkCommand.self, from: commandData)
    check("LinkCommand.create 编解码保留载荷/目标账本/协议版本",
          decodedCommand.action == .create && decodedCommand.createPayload == original
          && decodedCommand.targetLedgerID == target && decodedCommand.protocolVersion == 2)

    let legacyCommand = #"{"action":"complete","commitmentID":"\#(UUID().uuidString)","at":0}"# .data(using: .utf8)!
    let decodedLegacy = try? JSONDecoder().decode(LinkCommand.self, from: legacyCommand)
    check("旧版无 create 字段的命令仍可解码", decodedLegacy?.action == .complete
          && decodedLegacy?.createPayload == nil && decodedLegacy?.targetLedgerID == nil)

    let snapshot = LedgerSnapshot(
        commitments: [], utterances: [], generatedAt: Date(),
        ledgerSequence: 4, ledgerID: UUID(), commandReceipts: [],
        supportedCommandActions: ["drop", "complete", "create"],
        commandProtocolVersion: 2, ledgerWritable: false
    )
    let snapshotData = try! JSONEncoder().encode(snapshot)
    let snapshotDecoded = try! JSONDecoder().decode(LedgerSnapshot.self, from: snapshotData)
    check("LedgerSnapshot 能力字段往返保留",
          snapshotDecoded.supportedCommandActions == ["drop", "complete", "create"]
          && snapshotDecoded.commandProtocolVersion == 2 && snapshotDecoded.ledgerWritable == false)
    let oldSnapshot = LedgerSnapshot(commitments: [], utterances: [], generatedAt: Date())
    let oldDecoded = try! JSONDecoder().decode(LedgerSnapshot.self, from: JSONEncoder().encode(oldSnapshot))
    check("旧端快照缺能力字段解码为未知（须谨慎协商）",
          oldDecoded.supportedCommandActions == nil && oldDecoded.ledgerWritable == nil)

    let receipt = CommandReceipt(commandID: UUID(), commitmentID: UUID(), outcome: .alreadyHandled,
                                 resolvedCommitmentID: UUID(), reasonCode: "similarExisting")
    let receiptDecoded = try! JSONDecoder().decode(CommandReceipt.self, from: JSONEncoder().encode(receipt))
    check("CommandReceipt 编解码保留解决 ID 与原因码",
          receiptDecoded == receipt && receiptDecoded.resolvedCommitmentID == receipt.resolvedCommitmentID)

    check("能力声明：手表支持 create 且协议版本为 2",
          LinkCapability.watchSupportedActions.contains(LinkCapability.create)
          && LinkCapability.watchSupportedActions.contains(LinkCapability.drop)
          && LinkCapability.watchSupportedActions.contains(LinkCapability.complete)
          && LinkCapability.currentProtocolVersion == 2)
}

// 2. 纯领域：手动创建与相似匹配
do {
    var ledger = CommitmentLedger()
    let id = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let created = ledger.createManual(id: id, action: "  把报价发给小李  ", due: nil, at: now)
    check("createManual 生成手动来源的本人进行中承诺",
          created?.id == id && created?.isManual == true && created?.origin == .manual
          && created?.promisor == .me && created?.status == .active && created?.action == "把报价发给小李")
    check("createManual 文本为空或 ID 重复时拒绝",
          ledger.createManual(id: UUID(), action: "   ", due: nil, at: now) == nil
          && ledger.createManual(id: id, action: "另一条", due: nil, at: now) == nil
          && ledger.commitments.count == 1)
    check("matchingOpenMine 规范化后识别相似已有承诺",
          ledger.matchingOpenMine(action: "把 报价发给小李！")?.id == id
          && ledger.matchingOpenMine(action: "完全不同的事") == nil)
    let dueDay = Date(timeIntervalSince1970: 1_800_100_000)
    let dueID = UUID()
    _ = ledger.createManual(id: dueID, action: "周六交报告", due: dueDay, at: now)
    check("matchingOpenMine 区分同名不同截止时间",
          ledger.matchingOpenMine(action: "周六交报告", due: dueDay)?.id == dueID
          && ledger.matchingOpenMine(action: "周六交报告", due: nil) == nil
          && ledger.matchingOpenMine(action: "周六交报告", due: dueDay.addingTimeInterval(60)) == nil)
}

// 3. 手表账本创建承诺：成功落账与回执
do {
    let dir = makeDirectory("create")
    let link = CommandStubLink()
    let ledger = WatchLedger(directory: dir, link: link)
    let due = Date(timeIntervalSince1970: 1_800_500_000)
    let source = UUID()
    let p = payload(source: source, action: "  把最终报价发给小李 ", due: due)
    let cmd = createCommand(payload: p, target: ledger.ledgerInstanceID)
    ledger.apply(cmd)

    let created = ledger.ledger.commitments.first
    check("创建命令落账为一条手动承诺",
          ledger.ledger.commitments.count == 1 && created?.id == cmd.commitmentID
          && created?.action == "把最终报价发给小李" && created?.due == due && created?.isManual == true)
    let receipt = link.pushes.last?.receipts.last
    check("成功回执指向新承诺 ID",
          receipt?.commandID == cmd.commandID && receipt?.outcome == .success
          && receipt?.resolvedCommitmentID == cmd.commitmentID)
    check("成功落账推进账本序号并推送快照",
          ledger.ledgerSequence == 1 && link.pushes.count >= 1)
    check("标题对短手动正文也能回退到 action 本身",
          ledger.title(for: created!) == "把最终报价发给小李")
    check("手动承诺没有伪造原话", ledger.utteranceTexts(for: created!).isEmpty)

    // 同来源同载荷重放（新命令 ID）→ 幂等成功，不重复创建
    let replay = createCommand(payload: p, target: ledger.ledgerInstanceID)
    ledger.apply(replay)
    let replayReceipt = link.pushes.last?.receipts.last
    check("同来源同载荷重放不重复创建",
          ledger.ledger.commitments.count == 1 && ledger.ledgerSequence == 1)
    check("重放回执指回原承诺", replayReceipt?.outcome == .success
          && replayReceipt?.resolvedCommitmentID == cmd.commitmentID)

    // 同来源不同正文 → sourceConflict
    let conflicting = createCommand(payload: payload(source: source, action: "换一件事"), target: ledger.ledgerInstanceID)
    ledger.apply(conflicting)
    let conflictReceipt = link.pushes.last?.receipts.last
    check("同来源不同载荷被拒绝且不新建",
          ledger.ledger.commitments.count == 1 && conflictReceipt?.outcome == .rejected
          && conflictReceipt?.reasonCode == "sourceConflict")

    // 不同来源但动作、截止时间相同 → alreadyHandled 指向已有承诺，且持久化来源映射
    let similarSource = UUID()
    let similarPayload = payload(source: similarSource, action: "把最终报价发给小李！", due: due)
    let similar = createCommand(payload: similarPayload, target: ledger.ledgerInstanceID)
    ledger.apply(similar)
    let similarReceipt = link.pushes.last?.receipts.last
    check("相似已有承诺不重复创建并回执 alreadyHandled",
          ledger.ledger.commitments.count == 1 && similarReceipt?.outcome == .alreadyHandled
          && similarReceipt?.resolvedCommitmentID == cmd.commitmentID
          && similarReceipt?.reasonCode == "similarExisting")

    // 已关联承诺完成后重放同一命令：来源映射已持久化，不再新建（review P1-04）
    ledger.apply(LinkCommand(action: .complete, commitmentID: cmd.commitmentID, at: Date(timeIntervalSince1970: 1_800_000_200), commandID: UUID()))
    ledger.apply(similar)
    let replayAfterDone = link.pushes.last?.receipts.last
    check("关联到已有承诺后完成再重放不新建",
          ledger.ledger.commitments.count == 1 && replayAfterDone?.outcome == .success
          && replayAfterDone?.resolvedCommitmentID == cmd.commitmentID
          && ledger.ledger.commitments.first?.status == .done,
          "cnt=\(ledger.ledger.commitments.count) outcome=\(String(describing: replayAfterDone?.outcome)) resolved=\(String(describing: replayAfterDone?.resolvedCommitmentID)) status=\(String(describing: ledger.ledger.commitments.first?.status))")

    // 同名但不同截止时间：是独立任务，应创建新承诺（review P1-04）
    let separate = createCommand(payload: payload(source: UUID(), action: "把最终报价发给小李", due: nil),
                                 target: ledger.ledgerInstanceID)
    ledger.apply(separate)
    let separateReceipt = link.pushes.last?.receipts.last
    check("同名不同截止时间创建独立承诺",
          ledger.ledger.commitments.count == 2 && separateReceipt?.outcome == .success
          && separateReceipt?.resolvedCommitmentID == separate.commitmentID)

    // 同承诺 ID 但不同手动正文 → identityConflict（此时已有一条进行中手动承诺）
    let activeCount = ledger.ledger.commitments.filter { $0.status == .active }.count
    let identity = createCommand(payload: payload(action: "完全不同"), commitmentID: cmd.commitmentID,
                                 target: ledger.ledgerInstanceID)
    ledger.apply(identity)
    check("同承诺 ID 不同内容被拒绝", link.pushes.last?.receipts.last?.reasonCode == "identityConflict"
          && ledger.ledger.commitments.filter { $0.status == .active }.count == activeCount)
}

// 4. 校验：逻辑换表 / 缺少载荷 / 非法载荷
do {
    let dir = makeDirectory("validation")
    let link = CommandStubLink()
    let ledger = WatchLedger(directory: dir, link: link)

    let wrongLedger = createCommand(payload: payload(), target: UUID())
    ledger.apply(wrongLedger)
    check("目标账本不匹配回执 expired / ledgerChanged",
          link.pushes.last?.receipts.last?.outcome == .expired
          && link.pushes.last?.receipts.last?.reasonCode == "ledgerChanged"
          && ledger.ledger.commitments.isEmpty)

    let noCommandID = LinkCommand(action: .create, commitmentID: UUID(), at: Date(), commandID: nil,
                                  targetLedgerID: ledger.ledgerInstanceID, createPayload: payload(),
                                  protocolVersion: 2)
    ledger.apply(noCommandID)
    check("缺少命令 ID 忽略且不落账", ledger.ledger.commitments.isEmpty)

    // 新版 create 强制要求目标账本与协议版本（review P1-02）
    let noTarget = createCommand(payload: payload(), target: nil)
    ledger.apply(noTarget)
    check("缺少目标账本回执 rejected / missingTargetLedger",
          link.pushes.last?.receipts.last?.reasonCode == "missingTargetLedger"
          && ledger.ledger.commitments.isEmpty)
    let wrongProtocol = createCommand(payload: payload(), target: ledger.ledgerInstanceID, protocolVersion: 1)
    ledger.apply(wrongProtocol)
    check("协议版本不匹配回执 rejected / protocolUnsupported",
          link.pushes.last?.receipts.last?.reasonCode == "protocolUnsupported"
          && ledger.ledger.commitments.isEmpty)

    let missingPayload = LinkCommand(action: .create, commitmentID: UUID(), at: Date(), commandID: UUID(),
                                     targetLedgerID: ledger.ledgerInstanceID, createPayload: nil)
    ledger.apply(missingPayload)
    check("缺少载荷忽略且不落账", ledger.ledger.commitments.isEmpty)

    let emptyPayload = createCommand(payload: payload(action: "   "), target: ledger.ledgerInstanceID)
    ledger.apply(emptyPayload)
    check("空正文回执 rejected / invalidPayload",
          link.pushes.last?.receipts.last?.outcome == .rejected
          && link.pushes.last?.receipts.last?.reasonCode == "invalidPayload")

    let longPayload = createCommand(payload: payload(action: String(repeating: "长", count: 201)),
                                    target: ledger.ledgerInstanceID)
    ledger.apply(longPayload)
    check("超长正文回执 rejected / invalidPayload",
          link.pushes.last?.receipts.last?.outcome == .rejected
          && link.pushes.last?.receipts.last?.reasonCode == "invalidPayload"
          && ledger.ledger.commitments.isEmpty)
}

// 5. 重启恢复：持久来源索引让重放仍然幂等
do {
    let dir = makeDirectory("restore")
    let source = UUID()
    let p = payload(source: source, action: "周末整理发票")
    let firstLink = CommandStubLink()
    let first = WatchLedger(directory: dir, link: firstLink)
    let firstCmd = createCommand(payload: p, target: first.ledgerInstanceID)
    first.apply(firstCmd)
    check("首次创建写入持久来源索引", first.ledger.commitments.count == 1)

    let secondLink = CommandStubLink()
    let second = WatchLedger(directory: dir, link: secondLink)
    check("重启后账本恢复手动承诺", second.ledger.commitments.count == 1
          && second.ledger.commitments.first?.id == firstCmd.commitmentID
          && second.ledger.commitments.first?.isManual == true)

    check("重启后账本实例标识保持一致", second.ledgerInstanceID == first.ledgerInstanceID)

    // 同一账本重启后重放旧命令：持久来源索引去重，不重复创建
    second.apply(firstCmd)
    check("持久来源索引在重启后仍去重",
          second.ledger.commitments.count == 1
          && secondLink.pushes.last?.receipts.last?.outcome == .success
          && secondLink.pushes.last?.receipts.last?.resolvedCommitmentID == firstCmd.commitmentID)

    // 换表/换账本后旧目标失效：必须显式拒绝，不能把旧命令写进新账本
    let otherDir = makeDirectory("restore-new-ledger")
    let otherLink = CommandStubLink()
    let other = WatchLedger(directory: otherDir, link: otherLink)
    other.apply(firstCmd)
    check("换表后旧目标账本命令不得自动写入",
          otherLink.pushes.last?.receipts.last?.outcome == .expired
          && otherLink.pushes.last?.receipts.last?.reasonCode == "ledgerChanged"
          && other.ledger.commitments.isEmpty)
}

// 6. 只读保护：写入被拒绝并回执 readOnly
do {
    let dir = makeDirectory("readonly")
    let ledgerURL = dir.appendingPathComponent("ledger.json")
    try? Data("not-json".utf8).write(to: ledgerURL)
    try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }

    let link = CommandStubLink()
    let ledger = WatchLedger(directory: dir, link: link)
    check("账本损坏且无法备份时进入只读保护", ledger.isReadOnly && ledger.ledger.commitments.isEmpty)
    let cmd = createCommand(payload: payload(), target: ledger.ledgerInstanceID)
    ledger.apply(cmd)
    check("只读账本拒绝创建并回执 readOnly",
          ledger.ledger.commitments.isEmpty && link.pushes.last?.receipts.last?.outcome == .readOnly)
}

// 7. 快照门控：持久创建队列等待中的同序号回执不得被丢弃（review P1-01）
do {
    let ledgerID = UUID()
    let cursor = SnapshotCursor(lastSequence: 5, lastGeneratedAt: Date(timeIntervalSince1970: 200),
                                lastLedgerID: ledgerID)
    let commandID = UUID()
    let makeSnapshot: (CommandReceipt.Outcome) -> LedgerSnapshot = { outcome in
        LedgerSnapshot(
            commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: 300),
            ledgerSequence: 5, ledgerID: ledgerID,
            commandReceipts: [CommandReceipt(commandID: commandID, commitmentID: UUID(), outcome: outcome)],
            supportedCommandActions: ["drop", "complete", "create"],
            commandProtocolVersion: 2, ledgerWritable: true
        )
    }
    for outcome in [CommandReceipt.Outcome.success, .alreadyHandled, .readOnly, .saveFailed,
                    .rejected, .expired] {
        let snapshot = makeSnapshot(outcome)
        let withoutOutbox = SnapshotApplyGate.decide(snapshot: snapshot, cursor: cursor, pending: [])
        let withOutbox = SnapshotApplyGate.decide(snapshot: snapshot, cursor: cursor, pending: [],
                                                  extraCommandIDs: [commandID])
        check("同序号 \(outcome.rawValue) 回执纳入创建队列后进入回执消费",
              withoutOutbox == .ignore && withOutbox == .applyReceiptOnly,
              "without=\(withoutOutbox) with=\(withOutbox)")
    }
    let unrelated = SnapshotApplyGate.decide(snapshot: makeSnapshot(.success), cursor: cursor, pending: [],
                                             extraCommandIDs: [UUID()])
    check("无匹配命令的同序号快照仍忽略", unrelated == .ignore)
}


// 8. 同账本同序号能力刷新判断（review R2-02）
do {
    let ledgerID = UUID()
    let retired = UUID()
    let cursor = SnapshotCursor(lastSequence: 5, lastGeneratedAt: Date(timeIntervalSince1970: 200),
                                lastLedgerID: ledgerID, retiredLedgerIDs: [retired])
    func snap(ledger: UUID?, sequence: Int?, generated: TimeInterval, writable: Bool) -> LedgerSnapshot {
        LedgerSnapshot(commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: generated),
                       ledgerSequence: sequence, ledgerID: ledger, supportedCommandActions: ["drop", "complete", "create"],
                       commandProtocolVersion: 2, ledgerWritable: writable)
    }
    check("同账本同序号较新快照允许刷新能力（只读恢复可写）",
          SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snap(ledger: ledgerID, sequence: 5, generated: 300, writable: true), cursor: cursor))
    check("同账本同序号同时间快照允许刷新能力",
          SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snap(ledger: ledgerID, sequence: 5, generated: 200, writable: true), cursor: cursor))
    check("同账本同序号更旧快照不允许刷新能力",
          !SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snap(ledger: ledgerID, sequence: 5, generated: 100, writable: true), cursor: cursor))
    check("低序号快照不允许刷新能力（不回退）",
          !SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snap(ledger: ledgerID, sequence: 4, generated: 400, writable: false), cursor: cursor))
    check("已退役账本不允许刷新能力",
          !SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snap(ledger: retired, sequence: 5, generated: 400, writable: true), cursor: cursor))
    check("未知/旧协议快照不允许刷新能力",
          !SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snap(ledger: nil, sequence: nil, generated: 400, writable: true), cursor: cursor)
          && !SnapshotApplyGate.allowsCapabilityRefresh(snapshot: snap(ledger: UUID(), sequence: 5, generated: 400, writable: true), cursor: cursor))
}

// 9. 能力刷新独立游标（review R3-05）：同序号多次刷新乱序不回退
do {
    let ledgerID = UUID()
    let otherLedger = UUID()
    let retired = UUID()
    func capSnap(ledger: UUID?, sequence: Int?, generated: TimeInterval) -> LedgerSnapshot {
        LedgerSnapshot(commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: generated),
                       ledgerSequence: sequence, ledgerID: ledger,
                       supportedCommandActions: ["drop", "complete", "create"],
                       commandProtocolVersion: 2, ledgerWritable: true)
    }
    let cursor = CapabilityCursor(ledgerID: ledgerID, sequence: 20, generatedAt: Date(timeIntervalSince1970: 300))
    check("能力游标：同序号更新快照接受",
          CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: ledgerID, sequence: 20, generated: 400), cursor: cursor))
    check("能力游标：同序号更旧快照拒绝（乱序回退）",
          !CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: ledgerID, sequence: 20, generated: 200), cursor: cursor))
    check("能力游标：更高序号接受",
          CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: ledgerID, sequence: 21, generated: 200), cursor: cursor))
    check("能力游标：低序号即使更新时间更晚也拒绝",
          !CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: ledgerID, sequence: 19, generated: 900), cursor: cursor))
    check("能力游标：不同账本实例拒绝（换表走业务门控显式重置）",
          !CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: otherLedger, sequence: 30, generated: 900), cursor: cursor))
    check("能力游标：已退役账本拒绝",
          !CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: retired, sequence: 30, generated: 900),
                                         cursor: cursor, retiredLedgerIDs: [retired]))
    check("能力游标：已建立序号后无序号旧协议快照拒绝",
          !CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: ledgerID, sequence: nil, generated: 900), cursor: cursor))
    check("能力游标：初始无游标接受现代快照，无账本标识拒绝",
          CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: ledgerID, sequence: 1, generated: 0), cursor: nil)
          && !CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: nil, sequence: nil, generated: 0), cursor: nil))
    let first = CapabilityRefreshGate.accepts(snapshot: capSnap(ledger: ledgerID, sequence: 20, generated: 400), cursor: cursor)
    let advanced = CapabilityCursor(ledgerID: ledgerID, sequence: 20, generatedAt: Date(timeIntervalSince1970: 400))
    let staleAfterAdvance = CapabilityRefreshGate.accepts(
        snapshot: capSnap(ledger: ledgerID, sequence: 20, generated: 350), cursor: advanced
    )
    check("能力游标：按 10:05→10:03 连续到达顺序推进后拒绝迟到旧快照",
          first && !staleAfterAdvance)
}
}

MainActor.assumeIsolated { runTests() }

print("---------------------------------------------")
print("检查 \(checks) 项，失败 \(failures) 项")
if failures > 0 { exit(1) }
