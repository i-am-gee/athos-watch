import Foundation

var passed = 0
var failed = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("  FAIL  \(name) \(detail())")
    }
}

let now = Date(timeIntervalSince1970: 1_800_000_000)
let day = Date(timeIntervalSince1970: 1_799_990_000)
func makeSnapshot(
    commandID: UUID = UUID(),
    sourceActionID: UUID? = UUID(),
    proposed: UUID = UUID(),
    resolved: UUID? = nil,
    action: String = "把预算表发给小王",
    due: Date? = nil,
    createdAt: Date = now,
    sourceDay: Date = day,
    state: LocalCommitmentRawState = .waiting,
    bound: Bool = true
) -> LocalCommitmentSnapshot {
    LocalCommitmentSnapshot(
        commandID: commandID, sourceActionID: sourceActionID,
        proposedCommitmentID: proposed, resolvedCommitmentID: resolved,
        action: action, due: due, createdAt: createdAt, sourceDay: sourceDay,
        state: state, targetLedgerBound: bound
    )
}

// 1. 本机加入了即展示，不出现「等待连接手表」阻塞文案
do {
    let record = makeSnapshot(bound: true)
    let result = LocalCommitmentProjectionBuilder.make(records: [record], officialCommitmentIDs: [])
    check("本机加入后立即出现在活动投影", result.active.count == 1)
    let item = result.active.first
    check("正常路径状态为已加入·待同步", item?.syncState == .queued)
    check("状态文案不出现等待连接/等待手表",
          item?.statusText == "已加入 · 待同步"
          && !(item?.statusText.contains("等待连接") ?? true)
          && !(item?.statusText.contains("等待手表") ?? true))
    check("待同步需要用户可手动重试", item?.needsManualSyncAction == true)
    check("未同步完成不冒充已同步", item?.isSyncedToWatch == false)
    check("展示身份优先来源待办", item?.id == record.sourceActionID)
    check("内容与期限保留", item?.action == record.action && item?.due == nil)
}

// 2. 各原始状态到投影状态的映射
do {
    let unbound = LocalCommitmentProjectionBuilder.make(
        records: [makeSnapshot(bound: false)], officialCommitmentIDs: []
    ).active.first
    check("未绑定账本显示仅本机", unbound?.syncState == .needsBinding && unbound?.statusText == "已加入 · 仅本机")

    let pending = LocalCommitmentProjectionBuilder.make(
        records: [makeSnapshot(state: .pending, bound: true)], officialCommitmentIDs: []
    ).active.first
    check("已发送同步中显示同步中", pending?.syncState == .syncing && pending?.statusText == "已加入 · 同步中")
    check("同步中视为已到手表", pending?.isSyncedToWatch == true)

    let retry = LocalCommitmentProjectionBuilder.make(
        records: [makeSnapshot(state: .needsRetry, bound: true)], officialCommitmentIDs: []
    ).active.first
    check("重试中不阻塞", retry?.syncState == .retrying && retry?.statusText == "已加入 · 同步暂未完成")

    let failed = LocalCommitmentProjectionBuilder.make(
        records: [makeSnapshot(state: .failed, bound: true)], officialCommitmentIDs: []
    )
    check("失败不进入正式活动区", failed.active.isEmpty)
    check("失败归入需要处理区", failed.attention.count == 1 && failed.attention.first?.syncState == .failed)
    check("失败文案明确需要处理", failed.attention.first?.statusText == "同步未完成，需要处理")
    check("失败不再需要自动重试标记", failed.attention.first?.needsManualSyncAction == true)

    let needsLink = LocalCommitmentProjectionBuilder.make(
        records: [makeSnapshot(resolved: UUID(), state: .needsLink, bound: true)], officialCommitmentIDs: []
    )
    check("待修复关联仍保留展示", needsLink.active.count == 1)
    check("待修复关联不冒充未同步", needsLink.active.first?.isSyncedToWatch == true)
}

// 3. 权威承诺到达后由正式记录接替，不重复展示
do {
    let officialID = UUID()
    let replaced = makeSnapshot(proposed: officialID, resolved: officialID, state: .needsLink)
    let result = LocalCommitmentProjectionBuilder.make(records: [replaced], officialCommitmentIDs: [officialID])
    check("正式承诺到达后投影让位", result.active.isEmpty && result.attention.isEmpty)

    // 只有 proposed 在官方列表、needsLink 且无 resolved：已落账不再展示
    let linkedByProposed = makeSnapshot(proposed: officialID, resolved: nil, state: .needsLink)
    let second = LocalCommitmentProjectionBuilder.make(records: [linkedByProposed], officialCommitmentIDs: [officialID])
    check("按 proposed 匹配官方记录时不再展示", second.active.isEmpty && second.attention.isEmpty)
}

// 4. 去重、空内容与排序
do {
    let commandID = UUID()
    let first = makeSnapshot(commandID: commandID, createdAt: now.addingTimeInterval(-10))
    let duplicate = makeSnapshot(commandID: commandID, action: "重复命令不应覆盖", createdAt: now)
    let second = makeSnapshot(action: "第二条", createdAt: now.addingTimeInterval(20))
    let blank = makeSnapshot(action: "   ")
    let result = LocalCommitmentProjectionBuilder.make(records: [first, duplicate, second, blank], officialCommitmentIDs: [])
    check("同命令去重取首次、空白跳过", result.active.count == 2)
    check("按创建时间倒序", result.active.first?.action == "第二条")
    check("重复命令保留首次内容", result.active.contains { $0.action == first.action })
}

// 5. 重复点击与同来源残留命令的展示去重（验收 P04 / P15）
do {
    let actionID = UUID()
    let commandID = UUID()
    let tenTaps = (0..<10).map { index in
        makeSnapshot(commandID: commandID, sourceActionID: actionID,
                     createdAt: now.addingTimeInterval(Double(index)))
    }
    let one = LocalCommitmentProjectionBuilder.make(records: tenTaps, officialCommitmentIDs: [])
    check("重复点击 10 次只有一个有效命令与一条本地展示", one.active.count == 1 && one.attention.isEmpty)
    check("重复展示身份使用来源待办 ID", one.active.first?.id == actionID)

    // 异常残留：同一来源出现多条不同 commandID 的记录，仍只展示一条（最新有效）
    let stale = (0..<10).map { index in
        makeSnapshot(sourceActionID: actionID, action: "第 \(index) 次",
                     createdAt: now.addingTimeInterval(Double(index)))
    }
    let deduped = LocalCommitmentProjectionBuilder.make(records: stale, officialCommitmentIDs: [])
    check("同来源多条不同命令只保留一条有效展示", deduped.active.count == 1)
    check("同来源多条命令保留最新一条", deduped.active.first?.action == "第 9 次")

    // 旧失败记录不得与新的有效记录同时出现
    let failedOld = makeSnapshot(sourceActionID: actionID, action: "旧失败",
                                 createdAt: now.addingTimeInterval(-100), state: .failed)
    let activeNew = makeSnapshot(sourceActionID: actionID, action: "新有效",
                                 createdAt: now, state: .waiting)
    let mixed = LocalCommitmentProjectionBuilder.make(records: [failedOld, activeNew], officialCommitmentIDs: [])
    check("同来源有效记录存在时失败记录不重复出现", mixed.active.count == 1 && mixed.attention.isEmpty
          && mixed.active.first?.action == "新有效")

    // resolvedCommitmentID 与预分配 proposed 不同：以 resolved 是否在官方列表决定让位
    let proposed = UUID()
    let resolved = UUID()
    let linked = makeSnapshot(sourceActionID: actionID, proposed: proposed, resolved: resolved, state: .needsLink)
    let hidden = LocalCommitmentProjectionBuilder.make(records: [linked], officialCommitmentIDs: [resolved])
    check("resolvedCommitmentID 不同于预分配 ID 时按 resolved 让位不重复展示",
          hidden.active.isEmpty && hidden.attention.isEmpty)
    let stillShown = LocalCommitmentProjectionBuilder.make(records: [linked], officialCommitmentIDs: [proposed])
    check("resolved 尚未落账时不误让位", stillShown.active.count == 1
          && stillShown.active.first?.resolvedCommitmentID == resolved
          && stillShown.active.first?.syncState == .needsLocalLink)

    // review R13 复核：被正式账本去重隐藏的 needsLink 记录必须由修复列表补回，不留告警空弹层
    let hiddenVisible = Set((hidden.active + hidden.attention).map(\.commandID))
    let repairs = LocalCommitmentProjectionBuilder.pendingLinkRepairs(
        records: [linked], visibleCommandIDs: hiddenVisible
    )
    check("被去重隐藏的 needsLink 进入待修复列表",
          hidden.active.isEmpty && repairs.count == 1
          && repairs.first?.commandID == linked.commandID
          && repairs.first?.action == linked.action)
    let shownVisible = Set((stillShown.active + stillShown.attention).map(\.commandID))
    check("已在本机列表展示的 needsLink 不重复出现在待修复列表",
          LocalCommitmentProjectionBuilder.pendingLinkRepairs(
              records: [linked], visibleCommandIDs: shownVisible
          ).isEmpty)
    let failedRecord = makeSnapshot(sourceActionID: actionID, state: .failed)
    let waitingRecord = makeSnapshot(sourceActionID: actionID, state: .waiting)
    check("待修复列表只包含 needsLink 记录",
          LocalCommitmentProjectionBuilder.pendingLinkRepairs(
              records: [failedRecord, waitingRecord], visibleCommandIDs: []
          ).isEmpty)
    let duplicate = makeSnapshot(commandID: linked.commandID, sourceActionID: actionID, state: .needsLink)
    check("待修复列表按命令 ID 去重",
          LocalCommitmentProjectionBuilder.pendingLinkRepairs(
              records: [linked, duplicate], visibleCommandIDs: []
          ).count == 1)

    // R13 复核：顶栏徽标 / 问题中心 / 弹层统一使用 display 口径
    let hiddenDisplay = LocalCommitmentProjectionBuilder.display(
        records: [linked], officialCommitmentIDs: [resolved]
    )
    check("统一口径：被隐藏的 needsLink 补入待修复且三处计数一致",
          hiddenDisplay.active.isEmpty && hiddenDisplay.attention.isEmpty
          && hiddenDisplay.repairs.count == 1 && hiddenDisplay.totalCount == 1
          && hiddenDisplay.linkRepairCount == 1)
    let shownDisplay = LocalCommitmentProjectionBuilder.display(
        records: [linked], officialCommitmentIDs: [proposed]
    )
    check("统一口径：已展示的 needsLink 计入修复数且不重复补回",
          shownDisplay.active.count == 1 && shownDisplay.repairs.isEmpty
          && shownDisplay.totalCount == 1 && shownDisplay.linkRepairCount == 1)
    let failedDisplay = LocalCommitmentProjectionBuilder.display(
        records: [failedRecord], officialCommitmentIDs: []
    )
    check("统一口径：仅失败记录不计入待修复数",
          failedDisplay.repairs.isEmpty && failedDisplay.linkRepairCount == 0
          && failedDisplay.totalCount == 1)
    let emptyAction = makeSnapshot(sourceActionID: actionID, action: "  ", state: .needsLink)
    let emptyDisplay = LocalCommitmentProjectionBuilder.display(
        records: [emptyAction], officialCommitmentIDs: []
    )
    check("统一口径：空正文 needsLink 不展示也不计入告警",
          emptyDisplay.totalCount == 0 && emptyDisplay.linkRepairCount == 0
          && emptyDisplay.repairs.isEmpty)
}

check("状态标签集合不包含等待连接手表", {
    for state in [LocalCommitmentSyncState.queued, .syncing, .needsBinding, .retrying, .needsLocalLink, .failed] {
        if state.label.contains("等待连接") || state.label.contains("等待手表") || state.label.contains("等待确认") { return false }
    }
    return true
}())

print("---------------------------------------------")
print(failed == 0 ? "全部通过（\(passed) 项）" : "失败 \(failed) / \(passed + failed) 项")
exit(failed == 0 ? 0 : 1)
