import Foundation

// 手表端纯逻辑回归（不依赖模拟器）：
//   swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/UI/WatchCopy.swift Sources/UI/WatchPolicy.swift Tests/watch/main.swift -o build-tools/watchcheck

var checks = 0
var failures = 0

func check(_ label: String, _ passed: Bool, _ detail: String = "") {
    checks += 1
    if !passed { failures += 1 }
    let mark = passed ? "PASS" : "FAIL"
    print("  \(mark)  \(label)\(detail.isEmpty ? "" : "   ← \(detail)")")
}

let cal = WatchCopy.shanghaiCalendar

func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

func makeCommitment(promisor: Speaker, status: CommitmentStatus) -> Commitment {
    Commitment(
        id: UUID(),
        action: "把报价发给小李",
        promisor: promisor,
        promisee: nil,
        due: nil,
        strength: .firm,
        status: status,
        revisions: [],
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: 0)
    )
}

// MARK: - 截止时间文案（P2-02 / C13）

print("---------------------------------------------")
print("截止时间文案（上海时区，基准 2026-12-16 周三 10:00）")

let now = date(2026, 12, 16, 10, 0)
let pureTomorrow = date(2026, 12, 17, 23, 59, 59)
let explicit2359 = date(2026, 12, 17, 23, 59, 0)
let tomorrowEarly = date(2026, 12, 17, 0, 30, 0)
let todayEnd = date(2026, 12, 16, 23, 59, 59)
let todayEvening = date(2026, 12, 16, 18, 0, 0)
let mondayEnd = date(2026, 12, 21, 23, 59, 59)
let nextWeekExplicit = date(2026, 12, 24, 23, 59, 0)

check("纯日期 23:59:59 → 明天前", WatchCopy.dueText(pureTomorrow, now: now) == "明天前", WatchCopy.dueText(pureTomorrow, now: now))
check("明确 23:59 → 保留时刻", WatchCopy.dueText(explicit2359, now: now) == "明天 23:59", WatchCopy.dueText(explicit2359, now: now))
check("跨零点 00:30 → 明天 00:30", WatchCopy.dueText(tomorrowEarly, now: now) == "明天 00:30", WatchCopy.dueText(tomorrowEarly, now: now))
check("今天纯日期 → 今天", WatchCopy.dueText(todayEnd, now: now) == "今天", WatchCopy.dueText(todayEnd, now: now))
check("今天明确时刻 → 今天 18:00", WatchCopy.dueText(todayEvening, now: now) == "今天 18:00", WatchCopy.dueText(todayEvening, now: now))
check("周一纯日期 → 星期一前", WatchCopy.dueText(mondayEnd, now: now) == "星期一前", WatchCopy.dueText(mondayEnd, now: now))
check("下周明确 23:59 → 12月24日 23:59", WatchCopy.dueText(nextWeekExplicit, now: now) == "12月24日 23:59", WatchCopy.dueText(nextWeekExplicit, now: now))
check("nil → 没定时间", WatchCopy.dueText(nil, now: now) == "没定时间", WatchCopy.dueText(nil, now: now))

// 解析器与展示层口径一致：纯日期是 23:59:59，明确 23:59 是 23:59:00
let parser = ChineseDueParser(timeZone: WatchCopy.shanghaiTimeZone)
let reference = date(2026, 12, 16, 10, 0)
let parsedPure = parser.parse("我明天前把报价发给小李", reference: reference)
let parsedClock = parser.parse("明天 23 点 59 分之前发", reference: reference)
check("解析器纯日期 hasClockTime=false", parsedPure?.hasClockTime == false)
check("解析器纯日期展示为「明天前」", parsedPure.map { WatchCopy.dueText($0.date, now: now) } == "明天前")
check("解析器明确 23:59 hasClockTime=true", parsedClock?.hasClockTime == true, String(describing: parsedClock))
check("解析器明确 23:59 展示保留时刻", parsedClock.map { WatchCopy.dueText($0.date, now: now) } == "明天 23:59", parsedClock.map { WatchCopy.dueText($0.date, now: now) } ?? "nil")

print("---------------------------------------------")
print("计时与 AOD 分钟级时长")

check("跨日计时 25:01:01", WatchCopy.clock(90061) == "25:01:01", WatchCopy.clock(90061))
check("1:12:05", WatchCopy.clock(4325) == "1:12:05", WatchCopy.clock(4325))
check("00:59 向下取整", WatchCopy.clock(59.9) == "00:59", WatchCopy.clock(59.9))
check("AOD < 1 分钟", WatchCopy.aodDuration(0) == "不到 1 分钟", WatchCopy.aodDuration(0))
check("AOD 59.9 秒", WatchCopy.aodDuration(59.9) == "不到 1 分钟", WatchCopy.aodDuration(59.9))
check("AOD 60 秒", WatchCopy.aodDuration(60) == "1 分钟", WatchCopy.aodDuration(60))
check("AOD 3660 秒", WatchCopy.aodDuration(3660) == "1 小时 1 分钟", WatchCopy.aodDuration(3660))
check("AOD 7200 秒", WatchCopy.aodDuration(7200) == "2 小时", WatchCopy.aodDuration(7200))

// MARK: - 承诺操作校验（P1-02）

print("---------------------------------------------")
print("承诺操作校验（P1-02）")

let mePending = makeCommitment(promisor: .me, status: .needsConfirmation)
let meActive = makeCommitment(promisor: .me, status: .active)
let meDone = makeCommitment(promisor: .me, status: .done)
let meDropped = makeCommitment(promisor: .me, status: .dropped)
let meSuperseded = makeCommitment(promisor: .me, status: .superseded)
let otherPending = makeCommitment(promisor: .other(name: "小李"), status: .needsConfirmation)
let otherActive = makeCommitment(promisor: .other(name: "小李"), status: .active)

// 旧审批入口已取消：协议仍能解码旧 .confirm（兼容旧手机），但界面与策略不再提供确认动作。
let legacyConfirm = LinkCommand(action: .confirm, commitmentID: mePending.id, at: now)
if let data = LinkPayload.pack(legacyConfirm), let decoded = LinkPayload.unpack(data, as: LinkCommand.self) {
    check("旧 .confirm 指令可解码（仅兼容，不执行）",
          decoded.action == .confirm && decoded.commitmentID == mePending.id)
} else {
    check("旧 .confirm 指令可解码（仅兼容，不执行）", false)
}
check("确认入口已取消：本人待确认不再允许完成或移除",
      !PromiseActionPolicy.allows(.complete, on: mePending)
        && !PromiseActionPolicy.allows(.dismiss, on: mePending))

check("完成：本人进行中允许", PromiseActionPolicy.allows(.complete, on: meActive))
check("完成：本人待确认归档拒绝", !PromiseActionPolicy.allows(.complete, on: mePending))
check("完成：已完成拒绝", !PromiseActionPolicy.allows(.complete, on: meDone))
check("完成：对方事项拒绝", !PromiseActionPolicy.allows(.complete, on: otherActive))

check("不是我答应的：仅本人进行中允许", PromiseActionPolicy.allows(.dismiss, on: meActive))
check("不是我答应的：本人待确认归档拒绝", !PromiseActionPolicy.allows(.dismiss, on: mePending))
check("不是我答应的：对方待确认拒绝", !PromiseActionPolicy.allows(.dismiss, on: otherPending))
check("不是我答应的：对方进行中拒绝", !PromiseActionPolicy.allows(.dismiss, on: otherActive))
check("不是我答应的：已完成拒绝", !PromiseActionPolicy.allows(.dismiss, on: meDone))
check("不是我答应的：已移除拒绝", !PromiseActionPolicy.allows(.dismiss, on: meDropped))
check("不是我答应的：已被取代拒绝", !PromiseActionPolicy.allows(.dismiss, on: meSuperseded))

check("已处理：完成/移除/取代/旧待确认/对方事项均为已处理",
      PromiseActionPolicy.isHandled(meDone) && PromiseActionPolicy.isHandled(meDropped)
        && PromiseActionPolicy.isHandled(meSuperseded) && PromiseActionPolicy.isHandled(mePending)
        && PromiseActionPolicy.isHandled(otherActive))
check("已处理：仅本人进行中未处理",
      !PromiseActionPolicy.isHandled(meActive))

// 过期操作回归：状态推进后旧操作必须被拒绝
var ledger = CommitmentLedger()
ledger.ingest(Utterance(segmentFile: "s1", offsetInSegment: 0, duration: 2, recordedAt: now, speaker: .me, text: "我周五前把报价发给小李"))
let firstID = ledger.commitments[0].id
let firstAnchor = PromiseAnchor(ledger.commitments[0])
check("明确答应直接进入 active（不再有待确认审批）", ledger.commitments[0].status == .active)
check("旧待确认条目 setStatus 拒绝任何流转", {
    var historical = CommitmentLedger(snapshot: LedgerSnapshot(
        commitments: [makeCommitment(promisor: .me, status: .needsConfirmation)],
        utterances: [], generatedAt: now))
    let id = historical.commitments[0].id
    return !historical.setStatus(id, to: .done) && !historical.setStatus(id, to: .dropped)
        && historical.commitments[0].status == .needsConfirmation
}())

// 隔离交互回归（P1-02 / P1-R2-02）：用真实 CommitmentLedger 状态机验证
// 「带预期状态的操作上下文 → 应用 / 拒绝过期动作」。
let now2 = date(2026, 12, 21, 9, 0)
let anchorPendingMe = PromiseAnchor(status: .needsConfirmation, promisorIsMe: true)
let anchorPendingOther = PromiseAnchor(status: .needsConfirmation, promisorIsMe: false)
let anchorActiveMe = PromiseAnchor(status: .active, promisorIsMe: true)
let anchorDoneMe = PromiseAnchor(status: .done, promisorIsMe: true)

func actionContext(_ action: PromiseAction, _ id: UUID, _ anchor: PromiseAnchor) -> PromiseActionContext {
    PromiseActionContext(id: id, action: action, anchor: anchor)
}

var activeLedger = CommitmentLedger()
activeLedger.ingest(Utterance(segmentFile: "s3", offsetInSegment: 0, duration: 2, recordedAt: now2, speaker: .me, text: "我周五前把报价发给小李"))
let activeID = activeLedger.commitments[0].id
let activeAnchor = PromiseAnchor(activeLedger.commitments[0])
check("引擎：锚点状态过期（active 事项带待确认锚点）的完成被拒绝",
      PromiseActionEngine.apply(actionContext(.complete, activeID, anchorPendingMe), to: activeLedger, at: now2) == nil)
check("引擎：主体锚点不一致被拒绝",
      PromiseActionEngine.apply(actionContext(.complete, activeID, anchorPendingOther), to: activeLedger, at: now2) == nil)
let completed = PromiseActionEngine.apply(actionContext(.complete, activeID, activeAnchor), to: activeLedger, at: now2.addingTimeInterval(10))
check("引擎：active → done 成功且仅追加状态变更",
      completed?.commitment(id: activeID)?.status == .done
      && completed?.commitments[0].revisions.count == activeLedger.commitments[0].revisions.count + 1)
if let done = completed {
    check("引擎：done 之后旧锚点完成/移除被拒绝且状态不被改写",
          PromiseActionEngine.apply(actionContext(.dismiss, activeID, activeAnchor), to: done, at: now2.addingTimeInterval(20)) == nil
            && PromiseActionEngine.apply(actionContext(.complete, activeID, activeAnchor), to: done, at: now2.addingTimeInterval(20)) == nil
            && done.commitments[0].status == .done)
    check("引擎：done 之后新锚点操作仍被拒绝",
          PromiseActionEngine.apply(actionContext(.dismiss, activeID, anchorDoneMe), to: done, at: now2.addingTimeInterval(20)) == nil)
}
check("引擎：不存在 UUID 被拒绝",
      PromiseActionEngine.apply(actionContext(.dismiss, UUID(), anchorActiveMe), to: activeLedger, at: now2) == nil)
let dropped = PromiseActionEngine.apply(actionContext(.dismiss, activeID, activeAnchor), to: activeLedger, at: now2.addingTimeInterval(10))
check("引擎：本人 active 可主动移除（最新详情锚点一致）",
      dropped?.commitment(id: activeID)?.status == .dropped)
if let dropped {
    check("引擎：dropped 之后旧锚点完成/移除均被拒绝",
          PromiseActionEngine.apply(actionContext(.complete, activeID, activeAnchor), to: dropped, at: now2.addingTimeInterval(20)) == nil
            && PromiseActionEngine.apply(actionContext(.dismiss, activeID, activeAnchor), to: dropped, at: now2.addingTimeInterval(20)) == nil)
}

// 场景 7：详情页打开后，手机把同一事项完成，旧详情页里的移除/完成不得生效。
var raceLedger = CommitmentLedger()
raceLedger.ingest(Utterance(segmentFile: "s4", offsetInSegment: 0, duration: 2, recordedAt: now2, speaker: .me, text: "我周五前把报价发给小李"))
let raceID = raceLedger.commitments[0].id
let staleContext = actionContext(.dismiss, raceID, PromiseAnchor(raceLedger.commitments[0]))
raceLedger.setStatus(raceID, to: .done, at: now2.addingTimeInterval(1))   // 模拟手机已先完成
let afterStale = PromiseActionEngine.apply(staleContext, to: raceLedger, at: now2.addingTimeInterval(3))
check("场景7：手机先完成后，旧详情页的移除提交被拒绝，不会覆盖 done",
      afterStale == nil && raceLedger.commitments[0].status == .done)
check("场景7：对已完成事项用最新锚点重新发起也拒绝",
      PromiseActionEngine.apply(actionContext(.complete, raceID, PromiseAnchor(raceLedger.commitments[0])),
                                to: raceLedger, at: now2.addingTimeInterval(4)) == nil)

// 场景 8：已完成、已移除、已被取代后的旧页面操作。
var handledLedger = CommitmentLedger()
handledLedger.ingest(Utterance(segmentFile: "s5", offsetInSegment: 0, duration: 2, recordedAt: now2, speaker: .me, text: "我周五前把报价发给小李"))
let handledID = handledLedger.commitments[0].id
let pageAnchor = PromiseAnchor(handledLedger.commitments[0])
var doneLedger = handledLedger
doneLedger.setStatus(handledID, to: .done, at: now2)
check("场景8a：已完成后旧页面移除/完成均被拒绝",
      PromiseActionEngine.apply(actionContext(.dismiss, handledID, pageAnchor), to: doneLedger, at: now2) == nil
      && PromiseActionEngine.apply(actionContext(.complete, handledID, pageAnchor), to: doneLedger, at: now2) == nil)
var droppedLedger = handledLedger
droppedLedger.setStatus(handledID, to: .dropped, at: now2)
check("场景8b：已移除后旧页面操作被拒绝",
      PromiseActionEngine.apply(actionContext(.dismiss, handledID, pageAnchor), to: droppedLedger, at: now2) == nil
      && PromiseActionEngine.apply(actionContext(.complete, handledID, pageAnchor), to: droppedLedger, at: now2) == nil)
var supersededLedger = handledLedger
supersededLedger.setStatus(handledID, to: .superseded, at: now2)
let supersededAnchor = PromiseAnchor(supersededLedger.commitments[0])
check("场景8c：已被取代后旧/新锚点操作均被拒绝",
      PromiseActionEngine.apply(actionContext(.dismiss, handledID, pageAnchor), to: supersededLedger, at: now2) == nil
      && PromiseActionEngine.apply(actionContext(.dismiss, handledID, supersededAnchor), to: supersededLedger, at: now2) == nil)

// 主体锚点校验：对方待回应的旧锚点不能用于本人事项。
var otherLedger = CommitmentLedger()
otherLedger.ingest(Utterance(segmentFile: "s6", offsetInSegment: 0, duration: 2, recordedAt: now2, speaker: .me, text: "我周五前把报价发给小李"))
let otherID = otherLedger.commitments[0].id
check("主体锚点不一致被拒绝",
      PromiseActionEngine.apply(actionContext(.dismiss, otherID, anchorPendingOther), to: otherLedger, at: now2) == nil)

// 锚点等价性
check("PromiseAnchor(commitment) 捕获状态与主体",
      PromiseAnchor(activeLedger.commitments[0]).status == .active && PromiseAnchor(activeLedger.commitments[0]).promisorIsMe)

// MARK: - 承诺页空态优先级（P1-05）

print("---------------------------------------------")
print("承诺页空态优先级（P1-05）")

let baseEmpty = PromisesEmptyInput(
    hasHistory: false,
    pendingCount: 0,
    lastTranscriptComplete: nil,
    hasTranscriptEvent: false,
    hasAnyUtterance: false,
    lastReceiptLandedOrKept: false,
    activated: false,
    reachable: false
)

var input = baseEmpty
input.hasHistory = true
input.pendingCount = 3
check("有历史且有积压 → 先提示待发送 3 段", PromisesEmptyStatePolicy.kind(for: input) == .pending(3))

input = baseEmpty
input.hasHistory = true
check("仅有历史 → 暂时没有待办", PromisesEmptyStatePolicy.kind(for: input) == .allDone)

input = baseEmpty
input.hasTranscriptEvent = true
input.lastTranscriptComplete = false
check("部分转写空态", PromisesEmptyStatePolicy.kind(for: input) == .partialTranscript)

input = baseEmpty
input.hasTranscriptEvent = true
input.lastTranscriptComplete = true
check("收到完整转写但未发现承诺", PromisesEmptyStatePolicy.kind(for: input) == .noFound)

input = baseEmpty
input.hasAnyUtterance = true
check("已有原话但无承诺", PromisesEmptyStatePolicy.kind(for: input) == .noFound)

input = baseEmpty
input.lastReceiptLandedOrKept = true
check("已接收待转写", PromisesEmptyStatePolicy.kind(for: input) == .waitingTranscript)

input = baseEmpty
input.activated = true
input.reachable = false
check("已激活但不可达 → 离线空态", PromisesEmptyStatePolicy.kind(for: input) == .offline)

check("全新状态 → 还没有承诺", PromisesEmptyStatePolicy.kind(for: baseEmpty) == .noPromise)

input = baseEmpty
input.activated = true
input.reachable = true
check("已连接且无积压 → 还没有承诺", PromisesEmptyStatePolicy.kind(for: input) == .noPromise)

// P2-01：旧转写事件不得压过新录音等待；空态只认本人已完成历史
var staleEvent = PromisesEmptyInput(hasHistory: false, pendingCount: 0, lastTranscriptComplete: true,
                                    hasTranscriptEvent: true, hasAnyUtterance: true,
                                    lastReceiptLandedOrKept: true, activated: true, reachable: true)
check("P2-01 同一批回执的完整转写仍判完整无承诺", PromisesEmptyStatePolicy.kind(for: staleEvent) == .noFound)
staleEvent.lastReceiptNewerThanTranscript = true
check("P2-01 旧转写事件 + 新回执 → 等待转写", PromisesEmptyStatePolicy.kind(for: staleEvent) == .waitingTranscript)

// MARK: - 手动同步反馈（P1-05）

print("---------------------------------------------")
print("手动同步反馈（P1-05）")

check("有提交 → 已提交 N 段",
      SyncFeedbackPolicy.manualSyncMessage(queued: 3, pendingCount: 2, activated: true) == "已提交 3 段，等待手机接收")
check("未激活且有积压 → 通道未就绪与积压数量",
      SyncFeedbackPolicy.manualSyncMessage(queued: 0, pendingCount: 3, activated: false) == "同步通道尚未就绪，仍有 3 段待发送")
check("未激活且无积压 → 通道未就绪、暂无待发送",
      SyncFeedbackPolicy.manualSyncMessage(queued: 0, pendingCount: 0, activated: false) == "同步通道尚未就绪，暂无待发送录音")
check("已激活但仍有积压 → 如实说明未交给手机",
      SyncFeedbackPolicy.manualSyncMessage(queued: 0, pendingCount: 2, activated: true) == "仍有 2 段待发送，尚未交给手机")
check("已激活且确实没有 → 已检查，暂无新的待发送录音",
      SyncFeedbackPolicy.manualSyncMessage(queued: 0, pendingCount: 0, activated: true) == "已检查，暂无新的待发送录音")

// MARK: - 写入中的录音文件保护（P0-01）

print("---------------------------------------------")
print("写入中的录音文件保护（P0-01）")

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("athos-watchcheck-\(UUID().uuidString)", isDirectory: true)
try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }

let active = dir.appendingPathComponent("seg-active.m4a")
let finished = dir.appendingPathComponent("seg-finished.m4a")
fm.createFile(atPath: active.path, contents: Data([0, 1, 2]))
fm.createFile(atPath: active.path + ".writing", contents: Data())
fm.createFile(atPath: finished.path, contents: Data([0, 1, 2]))

check("带 .writing 占位的文件判定为写入中", SegmentFilePolicy.isActivelyWriting(active))
check("已收尾文件不判定为写入中", !SegmentFilePolicy.isActivelyWriting(finished))
let visible = SegmentFilePolicy.visibleAudioFiles([active, finished])
check("可见列表排除写入中的切片", visible == [finished], "\(visible.map(\.lastPathComponent))")
check("自定义 fileExists 判定一致",
      SegmentFilePolicy.isActivelyWriting(active) { $0 == active.path + ".writing" })

try? fm.removeItem(atPath: active.path + ".writing")
check("占位移除后不再视为写入中", !SegmentFilePolicy.isActivelyWriting(active))
check("占位移除后进入可见列表", SegmentFilePolicy.visibleAudioFiles([active, finished]).count == 2)

// MARK: - 转写提示去重（P1-R2-04）

print("---------------------------------------------")
print("转写提示优先级与去重（P1-R2-04）")

let t1 = Date(timeIntervalSince1970: 1_000)
let t2 = Date(timeIntervalSince1970: 2_000)
let kindPartialThenFail = TranscriptNoticePolicy.kind(failureAt: t2, acceptedAt: t1, acceptedComplete: false)
check("部分转写成功 → 新转写落账失败：类型为保存失败", kindPartialThenFail == .saveFailure)
check("部分转写成功 → 新转写落账失败：空态去重不得隐藏错误",
      TranscriptNoticePolicy.shouldShow(kind: kindPartialThenFail, listIsEmpty: true, emptyKind: .partialTranscript))
let kindFullThenFail = TranscriptNoticePolicy.kind(failureAt: t2, acceptedAt: t1, acceptedComplete: true)
check("完整转写成功 → 新转写落账失败：显示保存失败",
      kindFullThenFail == .saveFailure
      && TranscriptNoticePolicy.shouldShow(kind: kindFullThenFail, listIsEmpty: true, emptyKind: .noFound))
check("仅失败无成功事件：显示保存失败",
      TranscriptNoticePolicy.kind(failureAt: t2, acceptedAt: nil, acceptedComplete: nil) == .saveFailure)
let kindFailThenSuccess = TranscriptNoticePolicy.kind(failureAt: t1, acceptedAt: t2, acceptedComplete: false)
check("失败后再次成功：按最新成功事件显示部分转写", kindFailThenSuccess == .partial)
let kindPartial = TranscriptNoticePolicy.kind(failureAt: nil, acceptedAt: t1, acceptedComplete: false)
check("仅部分转写：空列表且空态为部分转写时去重（不重复显示）",
      !TranscriptNoticePolicy.shouldShow(kind: kindPartial, listIsEmpty: true, emptyKind: .partialTranscript))
check("仅部分转写：有列表/非该空态时正常显示",
      TranscriptNoticePolicy.shouldShow(kind: kindPartial, listIsEmpty: false, emptyKind: .pending(1)))
check("存在积压同时落账失败：保存失败仍然显示",
      TranscriptNoticePolicy.shouldShow(kind: .saveFailure, listIsEmpty: true, emptyKind: .pending(2)))
check("完整转写/旧版转写类型", TranscriptNoticePolicy.kind(failureAt: nil, acceptedAt: t1, acceptedComplete: true) == .full
      && TranscriptNoticePolicy.kind(failureAt: nil, acceptedAt: t1, acceptedComplete: nil) == .legacy)
check("无事件 → 无提示", TranscriptNoticePolicy.kind(failureAt: nil, acceptedAt: nil, acceptedComplete: nil) == nil)

// MARK: - 同步提示与保存文案（P2-02-R2 / P0-R2-01）

print("---------------------------------------------")
print("同步提示与保存问题文案")

check("已连接且积压：等待发送，可立即同步", SyncHintPolicy.pendingHint(activated: true, reachable: true) == "正在等待发送，可立即同步")
check("已连接提示不再声称恢复连接", !SyncHintPolicy.pendingHint(activated: true, reachable: true).contains("恢复连接"))
check("不可达：恢复连接后自动发送", SyncHintPolicy.pendingHint(activated: true, reachable: false) == "恢复连接后自动发送")
check("未激活：同步通道正在准备", SyncHintPolicy.pendingHint(activated: false, reachable: false) == "同步通道正在准备")

check("首次写入即失败、无片段：录音保存失败",
      SegmentSaveIssuePolicy.message(.nothingWritten, producedCount: 0) == "录音保存失败：未能写入录音文件。")
check("首次写入即失败、其它片段已保存：部分录音未能保存",
      SegmentSaveIssuePolicy.message(.nothingWritten, producedCount: 2) == "部分录音未能保存。")
check("部分写入后失败：保留可恢复内容文案",
      SegmentSaveIssuePolicy.message(.partialWritePreserved) == "部分录音未能保存，已保留可恢复内容。")
check("收尾失败与属性读取失败同样保留原件文案",
      SegmentSaveIssuePolicy.message(.finalizePreserved) == "部分录音未能保存，已保留可恢复内容。"
      && SegmentSaveIssuePolicy.message(.fileInfoUnavailable) == "部分录音未能保存，已保留可恢复内容。")
check("保留类问题标记 isPreserved", SegmentSaveIssue.partialWritePreserved.isPreserved
      && SegmentSaveIssue.finalizePreserved.isPreserved
      && SegmentSaveIssue.fileInfoUnavailable.isPreserved
      && !SegmentSaveIssue.nothingWritten.isPreserved)

// MARK: - 整轮会话结算（P1-R2-01 / 场景 4、5、6）

print("---------------------------------------------")
print("整轮会话结算（轮换后停止 / 前成后败 / 新一轮复位）")

var settle4 = SegmentSessionSettlement()
settle4.recordSaved(duration: 600)   // 之前已轮换成功的切片
settle4.recordSaved(duration: 3.2)   // 停止时同步收尾的最后一片
check("场景4：轮换完成后停止，整轮包含已轮换片段与最后一片",
      settle4.producedCount == 2 && settle4.durations == [600, 3.2] && settle4.issue == nil)

var settle5 = SegmentSessionSettlement()
settle5.recordSaved(duration: 600)   // 第一片成功
let firstIssue5 = settle5.recordFailure(.nothingWritten)  // 后续切片失败
check("场景5：第一片成功、后续失败：保存问题为首个且被记录",
      firstIssue5 && settle5.producedCount == 1 && settle5.issue == .nothingWritten)
check("场景5：有片段已保存时不再误报「未能写入录音文件」，而是部分未保存",
      SegmentSaveIssuePolicy.message(settle5.issue ?? .nothingWritten, producedCount: settle5.producedCount) == "部分录音未能保存。")

var settle5b = SegmentSessionSettlement()
let firstA = settle5b.recordFailure(.nothingWritten)
let firstB = settle5b.recordFailure(.partialWritePreserved)
check("场景5：后续保留类问题更严重，返回 true 并升级为 partialWritePreserved",
      firstA && firstB && settle5b.issue == .partialWritePreserved)
let firstC = settle5b.recordFailure(.fileInfoUnavailable)
check("场景5：同级且同为保留类的问题不重复升级", !firstC && settle5b.issue == .partialWritePreserved)

var settle6 = SegmentSessionSettlement()
settle6.recordSaved(duration: 120)
settle6.recordFailure(.partialWritePreserved)
settle6.reset()   // 停止后立即开始新会话：结算复位
check("场景6：新会话复位后不残留上一轮片段或保存问题",
      settle6.producedCount == 0 && settle6.durations.isEmpty && settle6.issue == nil)
settle6.recordSaved(duration: 2)
check("场景6：新会话只累计自己的片段", settle6.producedCount == 1 && settle6.durations == [2] && settle6.issue == nil)

// MARK: - 录音删除真实文件回归（P0-01 / 场景 12）

print("---------------------------------------------")
print("录音删除真实文件回归（取消 / 失败 / 成功 / JSON 保留）")

let delRoot = fm.temporaryDirectory.appendingPathComponent("athos-deletecheck-\(UUID().uuidString)", isDirectory: true)
try? fm.createDirectory(at: delRoot, withIntermediateDirectories: true)
defer {
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: delRoot.path)
    try? fm.removeItem(at: delRoot)
}

func makeAudioAndSidecar(_ name: String, in parent: URL) -> (URL, URL) {
    let audio = parent.appendingPathComponent("\(name).m4a")
    let json = parent.appendingPathComponent("\(name).json")
    fm.createFile(atPath: audio.path, contents: Data([1, 2, 3, 4]))
    fm.createFile(atPath: json.path, contents: Data("{}".utf8))
    return (audio, json)
}

// 写入中的文件：受拦截，原文件与 sidecar 都不动
let (delActive, delActiveJSON) = makeAudioAndSidecar("active", in: delRoot)
fm.createFile(atPath: delActive.path + ".writing", contents: Data())
let activeOutcome = SegmentFileDeletion.delete(audioURL: delActive)
check("场景12：写入中删除被拦截", activeOutcome == .blockedWhileWriting)
check("场景12：拦截后原文件与 JSON 均保留", fm.fileExists(atPath: delActive.path) && fm.fileExists(atPath: delActiveJSON.path))
try? fm.removeItem(atPath: delActive.path + ".writing")

// 成功：音频与 sidecar 一起删除
let (delOK, delOKJSON) = makeAudioAndSidecar("ok", in: delRoot)
let okOutcome = SegmentFileDeletion.delete(audioURL: delOK)
check("场景12：正常删除成功", okOutcome == .deleted)
check("场景12：成功后音频与 sidecar 均已删除", !fm.fileExists(atPath: delOK.path) && !fm.fileExists(atPath: delOKJSON.path))

// 取消：未调用删除时文件保持原样
let (delCancel, delCancelJSON) = makeAudioAndSidecar("cancel", in: delRoot)
check("场景12：取消删除（未调用）文件保持完整", fm.fileExists(atPath: delCancel.path) && fm.fileExists(atPath: delCancelJSON.path))

// 已不存在：视为已删除并清理残留 sidecar
let (delGone, delGoneJSON) = makeAudioAndSidecar("gone", in: delRoot)
try? fm.removeItem(at: delGone)
let goneOutcome = SegmentFileDeletion.delete(audioURL: delGone)
check("场景12：音频已缺失视为已删除并清理 sidecar", goneOutcome == .alreadyMissing && !fm.fileExists(atPath: delGoneJSON.path))

// 失败：只读目录里无法删除音频，返回失败且保留 sidecar
let roDir = delRoot.appendingPathComponent("readonly", isDirectory: true)
try? fm.createDirectory(at: roDir, withIntermediateDirectories: true)
let (delFail, delFailJSON) = makeAudioAndSidecar("locked", in: roDir)
try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
let failOutcome = SegmentFileDeletion.delete(audioURL: delFail)
try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
check("场景12：删除失败返回 failed", failOutcome == .failed, "\(failOutcome)")
check("场景12：删除失败时原件与 sidecar 均保留", fm.fileExists(atPath: delFail.path) && fm.fileExists(atPath: delFailJSON.path))

// MARK: - 第三轮回归：会话身份序列 / 保存反馈优先级 / 发送与清理资格 / 交互模型

print("---------------------------------------------")
print("会话身份序列（P1-R3-01 / 场景 5、6、7、8）")

var seq = SessionTokenSequence()
let tok1 = seq.begin()
check("第 1 轮会话拿到非零 token", tok1 != 0 && seq.isCurrent(tok1))
check("停止会话：endCurrent 返回原 token，当前会话清空", seq.endCurrent() == tok1 && !seq.isCurrent(tok1))
check("重复停止不产生新 token（endCurrent 返回 nil）", seq.endCurrent() == nil)
let tok2 = seq.begin()
let tok3AfterStop = { () -> UInt64 in _ = seq.endCurrent(); return seq.begin() }()
check("连续三轮会话 token 均不同（1 ≠ 2 ≠ 3）",
      tok1 != tok2 && tok2 != tok3AfterStop && tok1 != tok3AfterStop,
      "\(tok1) \(tok2) \(tok3AfterStop)")
check("新会话中旧 token 全部被拒绝（isCurrent 仅当前为真）",
      !seq.isCurrent(tok1) && !seq.isCurrent(tok2) && seq.isCurrent(tok3AfterStop) && !seq.isCurrent(0))

// 场景 6/7：旧事件的 token 在停止后与新会话开始后均不能通过校验
var seqDelivery = SessionTokenSequence()
let oldSession = seqDelivery.begin()
_ = seqDelivery.endCurrent()
let newSession = seqDelivery.begin()
check("场景 6：新会话启动后，上一轮的 onSegment/onError/onEvent 投递 token 被拒绝",
      !seqDelivery.isCurrent(oldSession) && seqDelivery.isCurrent(newSession))
check("场景 7：新会话启动后，上一轮排队写盘闭包持有的 token 被拒绝",
      !seqDelivery.isCurrent(oldSession))
// 场景 8：轮换片段已入队、主线程回调尚未执行时停止 → 结算仍含该片段，旧回调被拒绝
var seqRotate = SessionTokenSequence()
let rotateToken = seqRotate.begin()
var rotateSettlement = SegmentSessionSettlement()
rotateSettlement.recordSaved(duration: 600)      // 轮换切片在 writerQueue 上已并入结算
_ = seqRotate.endCurrent()                        // 主线程回调未执行即停止
let rotateResult = (count: rotateSettlement.producedCount, issue: rotateSettlement.issue)
check("场景 8：停止结算包含已轮换片段，不依赖主线程待执行回调",
      rotateResult.count == 1 && rotateResult.issue == nil)
check("场景 8：停止后旧轮换回调的投递 token 被拒绝", !seqRotate.isCurrent(rotateToken))

print("---------------------------------------------")
print("保存反馈优先级与新增收尾分类（P1-R3-02 / P1-R3-03 / 场景 9、10）")

check("metadataWriteFailed 文案", SegmentSaveIssuePolicy.message(.metadataWriteFailed) == "录音已保留，但保存记录失败，暂未同步。")
check("markerReleaseFailed 文案不承诺重新打开即可查看",
      SegmentSaveIssuePolicy.message(.markerReleaseFailed) == "录音已写入，但暂时无法在列表中显示。"
      && !SegmentSaveIssuePolicy.message(.markerReleaseFailed).contains("重新打开"))
check("新增两类均标记 isPreserved", SegmentSaveIssue.metadataWriteFailed.isPreserved && SegmentSaveIssue.markerReleaseFailed.isPreserved)

check("场景 9：首片成功 + 后片保留类失败 + 中断提示同时存在时，停止最终反馈为保存问题",
      SessionFeedbackPolicy.finalMessage(
        issue: .partialWritePreserved, producedCount: 1,
        existing: "录音被来电或其他应用中断，已保留中断前的内容。"
      ) == "部分录音未能保存，已保留可恢复内容。")
var settle9 = SegmentSessionSettlement()
settle9.recordSaved(duration: 12)
settle9.recordFailure(.partialWritePreserved)
check("场景 9：整轮结算包含成功片段且问题升级为保留类",
      settle9.producedCount == 1 && settle9.issue == .partialWritePreserved)
check("场景 9：中断提示存在时，最终保存反馈仍覆盖它（不被遮蔽）",
      SessionFeedbackPolicy.finalMessage(
        issue: settle9.issue, producedCount: settle9.producedCount,
        existing: "录音未能自动恢复，请停止后重新开始。"
      ) == SegmentSaveIssuePolicy.message(.partialWritePreserved, producedCount: 1))
check("场景 9：前片创建失败（已有错误文案）+ 后片全成功时，最终反馈为部分未保存",
      SessionFeedbackPolicy.finalMessage(
        issue: .nothingWritten, producedCount: 1,
        existing: "无法创建录音文件：无法建立写入保护标记，已停止本次写入。"
      ) == "部分录音未能保存。")
check("整轮无保存问题时保留过程提示（中断提示不被清掉）",
      SessionFeedbackPolicy.finalMessage(issue: nil, producedCount: 2,
        existing: "录音被来电或其他应用中断，已保留中断前的内容。") == "录音被来电或其他应用中断，已保留中断前的内容。")
check("整轮无保存问题且无过程提示时返回 nil", SessionFeedbackPolicy.finalMessage(issue: nil, producedCount: 0, existing: nil) == nil)
check("整轮无任何片段且保存失败：录音保存失败",
      SessionFeedbackPolicy.finalMessage(issue: .nothingWritten, producedCount: 0, existing: "录音被来电或其他应用中断，已保留中断前的内容。")
        == "录音保存失败：未能写入录音文件。")

print("---------------------------------------------")
print("多片段多异常排列与结构化标题（P1-R4-01 / P1-R4-02）")

// 轻度异常先发生、后续更严重问题必须升级并留下多维统计
var multi1 = SegmentSessionSettlement()
multi1.recordSaved(duration: 10)                       // 第一片：完整保存但暂时不可见
let m1a = multi1.recordFailure(.markerReleaseFailed)
multi1.recordSaved(duration: 5)
let m1b = multi1.recordFailure(.partialWritePreserved) // 第二片：实际内容损失
check("多异常：先 markerReleaseFailed 后 partialWritePreserved 升级为内容损失",
      m1a && m1b && multi1.issue == .partialWritePreserved && multi1.hasContentLoss && multi1.hasInvisibleSavedAudio)
check("多异常：失败片段计数为 2、成功片段计数为 2", multi1.failureCount == 2 && multi1.producedCount == 2)
check("多异常：最终文案为保留内容损失而非「暂时无法显示」",
      SessionFeedbackPolicy.finalMessage(issue: multi1.issue, producedCount: multi1.producedCount, existing: nil)
        == "部分录音未能保存，已保留可恢复内容。")

var multi2 = SegmentSessionSettlement()
let m2a = multi2.recordFailure(.metadataWriteFailed)
let m2b = multi2.recordFailure(.nothingWritten)
check("多异常：先 metadataWriteFailed 后 nothingWritten 升级为内容损失",
      m2a && m2b && multi2.issue == .nothingWritten && multi2.hasContentLoss && multi2.hasMetadataIssue)
check("多异常：无成功片段时最终文案为录音保存失败",
      SessionFeedbackPolicy.finalMessage(issue: multi2.issue, producedCount: multi2.producedCount, existing: "中断")
        == "录音保存失败：未能写入录音文件。")

var multi3 = SegmentSessionSettlement()
let m3a = multi3.recordFailure(.markerReleaseFailed)
let m3b = multi3.recordFailure(.nothingWritten)
check("多异常：先 markerReleaseFailed 后 nothingWritten 升级",
      m3a && m3b && multi3.issue == .nothingWritten && multi3.hasContentLoss && multi3.hasInvisibleSavedAudio)

var multi4 = SegmentSessionSettlement()
let m4a = multi4.recordFailure(.metadataWriteFailed)
let m4b = multi4.recordFailure(.finalizePreserved)
check("多异常：先 metadataWriteFailed 后 finalizePreserved 升级",
      m4a && m4b && multi4.issue == .finalizePreserved && multi4.hasRecoverableOriginal && multi4.hasMetadataIssue)

var multi5 = SegmentSessionSettlement()
let m5a = multi5.recordFailure(.partialWritePreserved)
let m5b = multi5.recordFailure(.metadataWriteFailed)
check("多异常：内容损失不被较轻的元数据异常降级",
      m5a && !m5b && multi5.issue == .partialWritePreserved && multi5.hasContentLoss && multi5.hasMetadataIssue)

var multi6 = SegmentSessionSettlement()
multi6.recordFailure(.nothingWritten)
let m6 = multi6.recordFailure(.partialWritePreserved)
check("多异常：同级问题中保留类（有可恢复原件）优先于彻底失败",
      m6 && multi6.issue == .partialWritePreserved && multi6.hasRecoverableOriginal)
multi6.reset()
check("多异常：reset 同时清空全部多维统计",
      multi6.failureCount == 0 && !multi6.hasContentLoss && !multi6.hasRecoverableOriginal
      && !multi6.hasMetadataIssue && !multi6.hasInvisibleSavedAudio && multi6.issue == nil && multi6.producedCount == 0)

// 结构化标题与正文一致（P1-R4-01）
check("结构化标题：markerReleaseFailed → 录音暂时无法显示",
      SegmentSaveIssuePolicy.title(.markerReleaseFailed) == "录音暂时无法显示"
      && SegmentSaveIssuePolicy.markerReleaseFailedTitle == "录音暂时无法显示")
check("结构化标题：metadataWriteFailed → 录音保存异常",
      SegmentSaveIssuePolicy.title(.metadataWriteFailed) == "录音保存异常"
      && SegmentSaveIssuePolicy.metadataWriteFailedTitle == "录音保存异常")
check("结构化标题：部分保留类 → 部分录音未保存",
      SegmentSaveIssuePolicy.title(.partialWritePreserved) == "部分录音未保存"
      && SegmentSaveIssuePolicy.title(.finalizePreserved) == "部分录音未保存"
      && SegmentSaveIssuePolicy.title(.fileInfoUnavailable) == "部分录音未保存")
check("结构化标题：nothingWritten 无片段为录音保存失败，有片段为部分录音未保存",
      SegmentSaveIssuePolicy.title(.nothingWritten, producedCount: 0) == "录音保存失败"
      && SegmentSaveIssuePolicy.title(.nothingWritten, producedCount: 1) == "部分录音未保存")
check("严重度排序：内容损失 > 元数据异常 > 暂时不可见",
      SegmentSaveIssue.nothingWritten.severity > SegmentSaveIssue.metadataWriteFailed.severity
      && SegmentSaveIssue.metadataWriteFailed.severity > SegmentSaveIssue.markerReleaseFailed.severity
      && SegmentSaveIssue.partialWritePreserved.severity == SegmentSaveIssue.nothingWritten.severity)

print("---------------------------------------------")
print("发送 / 清理资格与交互模型（P0-R3-01 / 场景 1–4、11、12）")

check("发送资格：正常文件可发送", SegmentSendPolicy.isEligible(isWriting: false, isRecovery: false))
check("发送资格：写入中排除", !SegmentSendPolicy.isEligible(isWriting: true, isRecovery: false))
check("发送资格：待恢复排除", !SegmentSendPolicy.isEligible(isWriting: false, isRecovery: true))
check("发送资格：写入中且待恢复排除", !SegmentSendPolicy.isEligible(isWriting: true, isRecovery: true))
check("自动清理：写入中/待恢复一律不清理",
      SegmentSendPolicy.canAutoPurge(isWriting: false, isRecovery: false)
      && !SegmentSendPolicy.canAutoPurge(isWriting: true, isRecovery: false)
      && !SegmentSendPolicy.canAutoPurge(isWriting: false, isRecovery: true))
check("历史强杀残留：无 JSON 且无保护标记、闲置 301 秒仍补发", SegmentSendPolicy.shouldOfferLegacyResidue(idleSeconds: 301))
check("历史强杀残留：闲置 299 秒不补发（等够 300 秒）", !SegmentSendPolicy.shouldOfferLegacyResidue(idleSeconds: 299))
check("历史强杀残留：修改时间读取失败仍按原策略补发", SegmentSendPolicy.shouldOfferLegacyResidue(idleSeconds: nil))

// 场景 11：两个正式详情页 → 返回首页 → 首页停止（使用正式 WatchRouter）
@MainActor
func runDetailRouterScenarioTests() {
    var routeDepth = 0
    let router = WatchRouter()
    let promiseID = UUID()
    let segmentURL = URL(fileURLWithPath: "/tmp/seg.m4a")
    // 承诺详情路径：首页 → 答应了什么 → 承诺详情
    router.push(.promises)
    router.push(.promiseDetail(promiseID))
    routeDepth = router.path.count
    var detailReturn = DetailReturnInteraction(isRecording: true, seconds: 120, routeDepth: routeDepth)
    check("场景 11：承诺详情路径位于二级路由", router.path == [.promises, .promiseDetail(promiseID)])
    detailReturn.tick(seconds: 125)                    // 录音继续走时（返回前）
    detailReturn.returnToRoot(router: router)          // 状态条使用正式 WatchRouter.popToRoot()
    detailReturn.tick(seconds: 130)                    // 返回首页后计时仍继续推进
    check("场景 11（承诺详情）：正式 WatchRouter 清空路由，录音未停止且返回后计时继续",
          router.path.isEmpty && detailReturn.isRecording && detailReturn.seconds == 130 && detailReturn.routeDepth == 0)
    check("场景 11（承诺详情）：返回首页后停止成功且只停止一次",
          detailReturn.stopFromHome() && !detailReturn.isRecording && detailReturn.stopCount == 1)
    check("场景 11（承诺详情）：停止后再次点击停止不重复执行", !detailReturn.stopFromHome() && detailReturn.stopCount == 1)

    // 录音详情路径：首页 → 同步与录音 → 手表上的录音 → 录音详情
    router.push(.sync)
    router.push(.library)
    router.push(.segmentDetail(segmentURL))
    var segmentReturn = DetailReturnInteraction(isRecording: true, seconds: 300, routeDepth: router.path.count)
    check("场景 11：录音详情路径位于三级路由", router.path.count == 3 && router.path.last == .segmentDetail(segmentURL))
    let beforeStop = segmentReturn.seconds
    segmentReturn.returnToRoot(router: router)
    segmentReturn.tick(seconds: beforeStop + 4)
    check("场景 11（录音详情）：正式 WatchRouter 回到首页，计时在返回后继续",
          router.path.isEmpty && segmentReturn.isRecording && segmentReturn.seconds == beforeStop + 4)
    check("场景 11（录音详情）：首页停止仅执行一次", segmentReturn.stopFromHome() && !segmentReturn.stopFromHome() && segmentReturn.stopCount == 1)

    // 未返回首页时首页停止不可达
    router.push(.promises)
    router.push(.promiseDetail(promiseID))
    var onPage = DetailReturnInteraction(isRecording: true, seconds: 30, routeDepth: router.path.count)
    check("场景 11：仍在子页（未返回首页）时首页停止不可达", !onPage.stopFromHome() && onPage.isRecording)
}
MainActor.assumeIsolated { runDetailRouterScenarioTests() }

// 场景 12：删除确认框取消与失败后重试（文件状态在 segmentcheck 用真实文件验证）
var deleteFlow = DeleteConfirmationFlow()
deleteFlow.request()
check("场景 12：点删除先弹确认框", deleteFlow.isPresented)
var deletePerformed = false
deleteFlow.cancel()
check("场景 12：取消确认框不执行删除，确认框关闭", !deleteFlow.isPresented && !deletePerformed)
deleteFlow.request()
var attempts = 0
let firstDeleteFailed = deleteFlow.confirm { attempts += 1; return false }
check("场景 12：确认后执行一次且失败时如实返回 false，确认框关闭",
      attempts == 1 && !firstDeleteFailed && !deleteFlow.isPresented)
deleteFlow.request()
let retrySucceeded = deleteFlow.confirm { attempts += 1; return true }
check("场景 12：失败后可重新发起确认并重试成功", attempts == 2 && retrySucceeded && !deleteFlow.isPresented)
deleteFlow.request()
deleteFlow.dismissForLowLuminance()
check("场景 12：AOD 降亮度只收起确认框，不执行删除", !deleteFlow.isPresented && attempts == 2)

// 场景 13：录音中标记呼吸与「减少动态效果」运行时切换（Logo 审查 R02）
// 复用 AthosMarkView 的同一套策略：应呼吸 = breathes && !reduceMotion；
// 条件变化时先无动画复位到 1.0，允许时再从 1.0 开始新周期。
final class MarkBreathingHarness {
    var breathes = false
    var reduceMotion = false
    private(set) var isAnimating = false
    private(set) var phase = 1.0
    private(set) var animationStarts = 0
    private(set) var resets = 0
    private var lastEffective = false

    private func apply(now: Bool) {
        let transition = AthosMarkMotionPolicy.transition(nowShouldBreathe: now)
        if transition.resetToFullOpacity { phase = 1.0; resets += 1 }
        if transition.startAnimation {
            animationStarts += 1
            isAnimating = true
            phase = 0.86
        } else {
            isAnimating = false
        }
        lastEffective = now
    }

    /// 对应 AthosMarkView.onAppear
    func appear() {
        apply(now: AthosMarkMotionPolicy.shouldBreathe(breathes: breathes, reduceMotion: reduceMotion))
    }

    /// 对应 AthosMarkView 的 onAppear 之后、条件变化（onChange(of: shouldBreathe)）时的重新计算
    func refreshAfterChange() {
        let now = AthosMarkMotionPolicy.shouldBreathe(breathes: breathes, reduceMotion: reduceMotion)
        guard now != lastEffective else { return }
        apply(now: now)
    }
}

print("---------------------------------------------")
print("标记呼吸与减少动态效果运行时切换（Logo R02）")
do {
    check("策略真值表：仅 breathes 且未开启减少动态效果时才呼吸",
          !AthosMarkMotionPolicy.shouldBreathe(breathes: false, reduceMotion: false)
          && AthosMarkMotionPolicy.shouldBreathe(breathes: true, reduceMotion: false)
          && !AthosMarkMotionPolicy.shouldBreathe(breathes: false, reduceMotion: true)
          && !AthosMarkMotionPolicy.shouldBreathe(breathes: true, reduceMotion: true))

    let harness = MarkBreathingHarness()
    harness.appear()
    check("待机出现：不呼吸、停在 1.0、无动画启动", !harness.isAnimating && harness.phase == 1.0 && harness.animationStarts == 0)

    harness.breathes = true
    harness.refreshAfterChange()
    check("开始录音：从 1.0 开始新周期（0.86 暗相位，启动 1 次）",
          harness.isAnimating && harness.phase == 0.86 && harness.animationStarts == 1)

    let resetsBeforeReduce = harness.resets
    harness.reduceMotion = true
    harness.refreshAfterChange()
    check("录音中打开减少动态效果：立即无动画复位 1.0、不重启动画",
          !harness.isAnimating && harness.phase == 1.0 && harness.resets == resetsBeforeReduce + 1 && harness.animationStarts == 1)

    let resetsWhileReduce = harness.resets
    harness.refreshAfterChange()
    check("减少动态效果保持开启：再次刷新不重复复位、不启动动画",
          !harness.isAnimating && harness.phase == 1.0 && harness.resets == resetsWhileReduce && harness.animationStarts == 1)

    harness.reduceMotion = false
    harness.refreshAfterChange()
    check("录音中关闭减少动态效果：从 1.0 重新开始呼吸（启动第 2 次）",
          harness.isAnimating && harness.phase == 0.86 && harness.animationStarts == 2)

    harness.breathes = false
    harness.refreshAfterChange()
    check("停止录音：无动画复位 1.0、不启动第 3 次", !harness.isAnimating && harness.phase == 1.0 && harness.animationStarts == 2)

    let idleAppear = MarkBreathingHarness()
    idleAppear.breathes = true
    idleAppear.reduceMotion = true
    idleAppear.appear()
    check("先开减少动态效果再进入录音：出现时不呼吸、停在 1.0",
          !idleAppear.isAnimating && idleAppear.phase == 1.0 && idleAppear.animationStarts == 0)
}

// MARK: - 真实 WatchLedger 事务 / 修订对账 / 锚点（FIX01–FIX12、R-A01–R-A15）

print("---------------------------------------------")
print("真实手表账本：写盘、修订对账与跨端保护")

@MainActor
final class LedgerStubLink: WatchLinkTransport {
    var onTranscript: ((TranscriptEnvelope) -> Bool)?
    var onCommand: ((LinkCommand) -> Void)?

    struct PushRecord {
        let sequence: Int
        let ledgerID: UUID?
        let acknowledgedCommandID: UUID?
        let acknowledgedCommandIDs: [UUID]
        let commandReceipts: [CommandReceipt]
        let snapshot: LedgerSnapshot
    }

    private(set) var pushes: [PushRecord] = []

    func push(
        _ ledger: CommitmentLedger,
        sequence: Int,
        ledgerID: UUID?,
        acknowledgedCommandID: UUID?,
        acknowledgedCommandIDs: [UUID],
        commandReceipts: [CommandReceipt]
    ) {
        pushes.append(PushRecord(sequence: sequence, ledgerID: ledgerID,
                                 acknowledgedCommandID: acknowledgedCommandID,
                                 acknowledgedCommandIDs: acknowledgedCommandIDs,
                                 commandReceipts: commandReceipts,
                                 snapshot: ledger.snapshot))
    }
}

func makeLedgerDirectory(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-ledger-\(name)-\(UUID().uuidString.prefix(6))", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func transcriptEnvelope(
    _ segmentID: String,
    _ text: String,
    start: Date,
    revision: Int = 1,
    complete: Bool? = true,
    gaps: [TranscriptGap]? = [],
    chunkStart: Double = 0,
    duration: Double = 3
) -> TranscriptEnvelope {
    TranscriptEnvelope(
        segmentID: segmentID,
        startedAt: start,
        chunks: text.isEmpty ? [] : [TranscriptChunk(start: chunkStart, duration: duration, text: text)],
        engine: "test",
        finishedAt: start.addingTimeInterval(duration),
        revision: revision,
        complete: complete,
        gaps: gaps
    )
}

@MainActor
func runLedgerRevisionTests() {
    let t0 = date(2026, 12, 15, 9, 0)

    // R-A02：完整修订推翻明确承诺 → superseded
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("ra02"), link: link)
        _ = ledger.ingest(transcriptEnvelope("ra02.m4a", "我周五发报价", start: t0, revision: 1))
        check("R-A02 rev1 明确承诺创建 active", ledger.ledger.commitments.count == 1 && ledger.ledger.commitments.first?.status == .active)
        _ = ledger.ingest(transcriptEnvelope("ra02.m4a", "我没说周五发报价", start: t0, revision: 2))
        check("R-A02 完整修订否定原话 → 原承诺 superseded",
              ledger.ledger.commitments.count == 1 && ledger.ledger.commitments.first?.status == .superseded,
              "\(ledger.ledger.commitments.map(\.status.rawValue))")
    }

    // R-A01：完整新稿仍是同一句 → 保留原结论与 UUID
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("ra01"), link: link)
        _ = ledger.ingest(transcriptEnvelope("ra01.m4a", "我周五发报价", start: t0, revision: 1))
        let originalID = ledger.ledger.commitments.first?.id
        _ = ledger.ingest(transcriptEnvelope("ra01.m4a", "我周五发报价", start: t0, revision: 2))
        check("R-A01 完整新稿同句保留原承诺、UUID 不变",
              ledger.ledger.commitments.count == 1
                && ledger.ledger.commitments.first?.id == originalID
                && ledger.ledger.commitments.first?.status == .active)
    }

    // R-A04：不完整修订（complete=false）即使语义相反也不撤销
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("ra04"), link: link)
        _ = ledger.ingest(transcriptEnvelope("ra04.m4a", "我周五发报价", start: t0, revision: 1))
        _ = ledger.ingest(transcriptEnvelope("ra04.m4a", "我没说周五发报价", start: t0, revision: 2, complete: false))
        check("R-A04 部分修订稿不撤销有效承诺",
              ledger.ledger.commitments.first?.status == .active)
    }

    // R-A12：多事项修订只撤销确实消失的那一条
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("ra12"), link: link)
        _ = ledger.ingest(transcriptEnvelope("ra12.m4a", "我把报价发给你，然后准备会议", start: t0, revision: 1))
        check("R-A12 首稿拆出两条承诺", ledger.ledger.commitments.count == 2,
              ledger.ledger.commitments.map(\.action).joined(separator: " / "))
        _ = ledger.ingest(transcriptEnvelope("ra12.m4a", "我把报价发给你", start: t0, revision: 2))
        let activeActions = ledger.ledger.commitments.filter { $0.status == .active }.map(\.action)
        let closedActions = ledger.ledger.commitments.filter { $0.status == .superseded }.map(\.action)
        check("R-A12 修订保留仍在的原话对应承诺，只撤销消失的那条",
              ledger.ledger.commitments.count == 2
                && activeActions.count == 1 && activeActions.first?.contains("报价") == true
                && closedActions.count == 1 && closedActions.first?.contains("会议") == true,
              "active=\(activeActions) closed=\(closedActions)")
    }

    // FIX01：完整空稿只推进版本，不撤销
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix01"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix01.m4a", "我周六交报告", start: t0, revision: 1))
        _ = ledger.ingest(transcriptEnvelope("fix01.m4a", "", start: t0, revision: 2, complete: true))
        check("FIX01 rev2 完整空稿不撤销有效承诺且版本推进",
              ledger.ledger.commitments.first?.status == .active && ledger.lastTranscriptAccepted?.revision == 2,
              "status=\(ledger.ledger.commitments.first?.status.rawValue ?? "-") rev=\(String(describing: ledger.lastTranscriptAccepted?.revision))")
    }

    // FIX02：完整标志为真但存在 gaps 不撤销
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix02"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix02.m4a", "我周五发报价", start: t0, revision: 1))
        _ = ledger.ingest(transcriptEnvelope("fix02.m4a", "我没说周五发报价", start: t0, revision: 2,
                                             complete: true, gaps: [TranscriptGap(start: 0, end: 1)]))
        check("FIX02 有缺口的新稿不撤销有效承诺",
              ledger.ledger.commitments.first?.status == .active)
    }

    // FIX03：新稿只有不重叠时间段的无关内容 → 保留原承诺
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix03"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix03.m4a", "我周五发报价", start: t0, revision: 1, duration: 2))
        let originalID = ledger.ledger.commitments.first?.id
        _ = ledger.ingest(transcriptEnvelope("fix03.m4a", "我周六交报告", start: t0, revision: 2,
                                             complete: true, chunkStart: 10, duration: 2))
        let original = ledger.ledger.commitments.first { $0.id == originalID }
        check("FIX03 无法覆盖旧原话时间的新稿不撤销原承诺",
              original?.status == .active, "status=\(original?.status.rawValue ?? "-")")
    }

    // R-A13 / FIX04：两段独立支持，A 被否定仍保留同一 UUID
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("ra13"), link: link)
        _ = ledger.ingest(transcriptEnvelope("segA.m4a", "我周五发报价", start: t0, revision: 1))
        let firstID = ledger.ledger.commitments.first?.id
        _ = ledger.ingest(transcriptEnvelope("segB.m4a", "我周五发报价", start: t0.addingTimeInterval(60), revision: 1))
        check("R-A13 重复独立支持不新建（仍 1 条）", ledger.ledger.commitments.count == 1 && ledger.ledger.commitments.first?.id == firstID)
        _ = ledger.ingest(transcriptEnvelope("segA.m4a", "我没说周五发报价", start: t0, revision: 2))
        check("FIX04 A 段被否定但 B 段仍支持 → 同 UUID 保持 active",
              ledger.ledger.commitments.count == 1
                && ledger.ledger.commitments.first?.id == firstID
                && ledger.ledger.commitments.first?.status == .active,
              "\(ledger.ledger.commitments.map { "\($0.id.uuidString.prefix(4)):\($0.status.rawValue)" })")
    }

    // FIX05：陈述 → 问句 → 陈述
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix05"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix05.m4a", "我周五发报价", start: t0, revision: 1))
        let originalID = ledger.ledger.commitments.first?.id
        _ = ledger.ingest(transcriptEnvelope("fix05.m4a", "我周五发报价？", start: t0, revision: 2))
        check("FIX05 rev2 问句撤销原承诺并保留问号原话",
              ledger.ledger.commitments.first?.status == .superseded
                && ledger.ledger.utterances.contains { $0.text.contains("？") },
              "status=\(ledger.ledger.commitments.first?.status.rawValue ?? "-") u=\(ledger.ledger.utterances.map(\.text))")
        _ = ledger.ingest(transcriptEnvelope("fix05.m4a", "我周五发报价", start: t0, revision: 3))
        check("FIX05 rev3 改回陈述恢复同一 UUID 的 active 承诺",
              ledger.ledger.commitments.count == 1
                && ledger.ledger.commitments.first?.id == originalID
                && ledger.ledger.commitments.first?.status == .active,
              "\(ledger.ledger.commitments.map { "\($0.id.uuidString.prefix(4)):\($0.status.rawValue)" })")
    }

    // FIX06：已完成后的同来源改写不重新创建
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix06"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix06.m4a", "我周五发报价", start: t0, revision: 1))
        let original = ledger.ledger.commitments.first!
        let result = ledger.perform(PromiseActionContext(id: original.id, action: .complete, anchor: PromiseAnchor(original)))
        check("FIX06 完成操作成功", result == .performed && ledger.ledger.commitment(id: original.id)?.status == .done)
        _ = ledger.ingest(transcriptEnvelope("fix06.m4a", "我周五把报价发出去", start: t0, revision: 2))
        check("FIX06 完成后同源修订改写不产生新 active",
              ledger.ledger.commitments.count == 1
                && ledger.ledger.commitments.first?.status == .done
                && !ledger.ledger.commitments.contains { $0.status == .active },
              "\(ledger.ledger.commitments.map(\.status.rawValue))")
    }

    // FIX07：已移除后同源修订不恢复；新录音可重新承担
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix07"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix07a.m4a", "我周五发报价", start: t0, revision: 1))
        let original = ledger.ledger.commitments.first!
        _ = ledger.perform(PromiseActionContext(id: original.id, action: .dismiss, anchor: PromiseAnchor(original)))
        check("FIX07 先移除原承诺", ledger.ledger.commitment(id: original.id)?.status == .dropped)
        _ = ledger.ingest(transcriptEnvelope("fix07a.m4a", "我周五把报价发出去", start: t0, revision: 2))
        check("FIX07 已移除后同段修订不恢复",
              ledger.ledger.commitments.count == 1
                && ledger.ledger.commitment(id: original.id)?.status == .dropped
                && !ledger.ledger.commitments.contains { $0.status == .active },
              "\(ledger.ledger.commitments.map(\.status.rawValue))")
        _ = ledger.ingest(transcriptEnvelope("fix07b.m4a", "我周五发报价", start: t0.addingTimeInterval(120), revision: 1))
        check("FIX07 新录音再次明确承诺可创建新的 active",
              ledger.ledger.commitments.count == 2
                && ledger.ledger.commitments.filter { $0.status == .active }.count == 1
                && ledger.ledger.commitment(id: original.id)?.status == .dropped)
    }

    // FIX08：连续三版日期纠正 → 否定（UUID、来源链、改期次数）
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix08"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix08.m4a", "我明天发报价", start: t0, revision: 1))
        let originalID = ledger.ledger.commitments.first?.id
        let firstDue = ledger.ledger.commitments.first?.due
        _ = ledger.ingest(transcriptEnvelope("fix08.m4a", "我周五发报价", start: t0, revision: 2))
        let corrected = ledger.ledger.commitments.first
        check("FIX08 rev2 日期纠正：同 UUID、改到周五、仅 1 条、改期次数 0",
              ledger.ledger.commitments.count == 1
                && corrected?.id == originalID
                && corrected?.due != firstDue
                && corrected?.due != nil
                && corrected?.rescheduleCount == 0,
              "count=\(ledger.ledger.commitments.count) due=\(String(describing: corrected?.due)) rs=\(corrected?.rescheduleCount ?? -1)")
        _ = ledger.ingest(transcriptEnvelope("fix08.m4a", "我没说周五发报价", start: t0, revision: 3))
        check("FIX08 rev3 明确否定 → 同 UUID superseded 且改期次数仍 0",
              ledger.ledger.commitments.count == 1
                && ledger.ledger.commitments.first?.id == originalID
                && ledger.ledger.commitments.first?.status == .superseded
                && ledger.ledger.commitments.first?.rescheduleCount == 0,
              "\(ledger.ledger.commitments.map { "\($0.status.rawValue)/rs\($0.rescheduleCount)" })")
    }

    // FIX09：真实改期证据被修订推翻 → 安全恢复原日期
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix09"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix09a.m4a", "我周五发报价", start: t0, revision: 1))
        let original = ledger.ledger.commitments.first!
        let originalDue = original.due
        _ = ledger.ingest(transcriptEnvelope("fix09b.m4a", "改到下周一吧", start: t0.addingTimeInterval(60), revision: 1))
        let rescheduled = ledger.ledger.commitment(id: original.id)
        check("FIX09 真实改期生效（due 改变且改期次数 1）",
              rescheduled?.due != originalDue && rescheduled?.rescheduleCount == 1,
              "due=\(String(describing: rescheduled?.due)) rs=\(rescheduled?.rescheduleCount ?? -1)")
        _ = ledger.ingest(transcriptEnvelope("fix09b.m4a", "我没说改到下周一", start: t0.addingTimeInterval(60), revision: 2))
        let restored = ledger.ledger.commitment(id: original.id)
        check("FIX09 改期证据被推翻后恢复原日期且仍 active",
              restored?.status == .active && restored?.due == originalDue,
              "status=\(restored?.status.rawValue ?? "-") due=\(String(describing: restored?.due))")
    }

    // FIX10：写盘失败整体回滚且零推送
    do {
        let dir = makeLedgerDirectory("fix10")
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: dir, link: link)
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        let ok = ledger.ingest(transcriptEnvelope("fix10.m4a", "我周五发报价", start: t0, revision: 1))
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        check("FIX10 写盘失败：返回 false、账本回滚、推送 0 次、版本不推进",
              !ok && ledger.ledger.commitments.isEmpty && link.pushes.isEmpty
                && ledger.lastTranscriptAccepted == nil,
              "ok=\(ok) c=\(ledger.ledger.commitments.count) push=\(link.pushes.count)")
        let retried = ledger.ingest(transcriptEnvelope("fix10.m4a", "我周五发报价", start: t0, revision: 1))
        check("FIX10 恢复可写后重发同一修订成功且仅 1 条",
              retried && ledger.ledger.commitments.count == 1 && link.pushes.count == 1)
    }

    // FIX11：完整静音稿落盘，重启重发幂等
    do {
        let dir = makeLedgerDirectory("fix11")
        let link1 = LedgerStubLink()
        let ledger1 = WatchLedger(directory: dir, link: link1)
        let silent = transcriptEnvelope("fix11.m4a", "", start: t0, revision: 1, complete: true)
        let first = ledger1.ingest(silent)
        check("FIX11 静音完整稿首次保存成功且不产生承诺", first && ledger1.ledger.commitments.isEmpty && link1.pushes.count == 1)
        let link2 = LedgerStubLink()
        let ledger2 = WatchLedger(directory: dir, link: link2)
        let again = ledger2.ingest(silent)
        check("FIX11 重启重发同版本静音稿：幂等、无额外推送、无改动",
              again && link2.pushes.isEmpty && ledger2.ledger.commitments.isEmpty,
              "again=\(again) pushes=\(link2.pushes.count)")
    }

    // FIX12：旧指令缺时间、过期 expectedUpdatedAt、详情锚点期间改期
    do {
        let link = LedgerStubLink()
        let ledger = WatchLedger(directory: makeLedgerDirectory("fix12"), link: link)
        _ = ledger.ingest(transcriptEnvelope("fix12a.m4a", "我周五发报价", start: t0, revision: 1))
        let original = ledger.ledger.commitments.first!
        let oldAnchor = PromiseAnchor(original)
        _ = ledger.ingest(transcriptEnvelope("fix12b.m4a", "改到下周一吧", start: t0.addingTimeInterval(60), revision: 1))
        let rescheduled = ledger.ledger.commitment(id: original.id)!
        check("FIX12 锚点捕获 updatedAt", oldAnchor.updatedAt != nil && oldAnchor.updatedAt != rescheduled.updatedAt)
        let staleAnchorResult = ledger.perform(PromiseActionContext(id: original.id, action: .dismiss, anchor: oldAnchor))
        check("FIX12 确认框期间改期：旧锚点移除被拒绝且仍 active",
              staleAnchorResult == .alreadyHandled && ledger.ledger.commitment(id: original.id)?.status == .active)

        let staleExpectedCMD = LinkCommand(action: .drop, commitmentID: original.id,
                                           at: t0.addingTimeInterval(70),
                                           expectedUpdatedAt: original.updatedAt, commandID: UUID())
        ledger.apply(staleExpectedCMD)
        check("FIX12 expectedUpdatedAt 不匹配的过期指令被拒绝并回推",
              ledger.ledger.commitment(id: original.id)?.status == .active
                && link.pushes.last?.acknowledgedCommandID == staleExpectedCMD.commandID)

        let oldNoExpected = LinkCommand(action: .complete, commitmentID: original.id,
                                        at: t0.addingTimeInterval(30), expectedUpdatedAt: nil, commandID: UUID())
        ledger.apply(oldNoExpected)
        check("FIX12 旧版指令无 expectedUpdatedAt：早于最近更新被拒绝",
              ledger.ledger.commitment(id: original.id)?.status == .active)

        let freshNoExpected = LinkCommand(action: .complete, commitmentID: original.id,
                                          at: t0.addingTimeInterval(200), expectedUpdatedAt: nil, commandID: UUID())
        ledger.apply(freshNoExpected)
        check("FIX12 合法的旧版指令仍可完成，并携带 commandID 回执与账本实例",
              ledger.ledger.commitment(id: original.id)?.status == .done
                && link.pushes.last?.acknowledgedCommandID == freshNoExpected.commandID
                && link.pushes.last?.ledgerID == ledger.ledgerInstanceID)
    }
}

MainActor.assumeIsolated { runLedgerRevisionTests() }

// MARK: - 结果

print("---------------------------------------------")
print("检查 \(checks) 项，失败 \(failures) 项")
if failures > 0 { exit(1) }
