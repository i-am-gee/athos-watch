import Foundation

// 承诺引擎的命令行验证。不依赖 Xcode、不依赖模拟器：
//   swiftc -O Shared/Domain/*.swift Tests/promises.swift -o build-tools/promisecheck

var checks = 0
var failures = 0

func check(_ label: String, _ passed: Bool, _ detail: String = "") {
    checks += 1
    if !passed { failures += 1 }
    let mark = passed ? "PASS" : "FAIL"
    print("  \(mark)  \(label)\(detail.isEmpty ? "" : "   ← \(detail)")")
}

let tz = TimeZone(identifier: "Asia/Shanghai")!
var cal = Calendar(identifier: .gregorian)
cal.timeZone = tz
cal.firstWeekday = 2

func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

let fmt: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.timeZone = tz
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f
}()

func show(_ date: Date?) -> String {
    guard let date else { return "nil" }
    return fmt.string(from: date)
}

let parser = ChineseDueParser(timeZone: tz)
let tuesday = makeDate(2026, 11, 17, 9, 30)
let saturday = makeDate(2026, 11, 21, 9, 30)

print("---------------------------------------------")
print("时间解析（基准 2026-11-17 周二 09:30）")

let dueCases: [(String, String)] = [
    ("我周五前把报价发给小李", "2026-11-20 23:59"),
    ("改到下周一吧", "2026-11-23 23:59"),
    ("明天下午三点发你", "2026-11-18 15:00"),
    ("这个月底给你", "2026-11-30 23:59"),
    ("下周一上午十点前", "2026-11-23 10:00"),
    ("后天中午十二点半", "2026-11-19 12:30"),
    ("11月25号之前", "2026-11-25 23:59"),
    ("我尽量处理一下", "nil"),
    ("你有空帮我看一下吗？", "nil"),
    ("我来看看这个", "nil"),
]

for (text, expected) in dueCases {
    let got = show(parser.parse(text, reference: tuesday)?.date)
    check(text, got == expected, "得到 \(got)，期望 \(expected)")
}

print()
print("时间解析（基准 2026-11-21 周六 09:30）")
let weekendCases: [(String, String)] = [
    ("周五", "2026-11-27 23:59"),
    ("这周五", "2026-11-20 23:59"),
    ("下周一", "2026-11-23 23:59"),
]
for (text, expected) in weekendCases {
    let got = show(parser.parse(text, reference: saturday)?.date)
    check(text, got == expected, "得到 \(got)，期望 \(expected)")
}

// MARK: - 合并语义

print()
print("---------------------------------------------")
print("合并语义：改期不新建")

func utterance(_ text: String, at date: Date, speaker: Speaker = .me, file: String = "seg-0001.m4a") -> Utterance {
    Utterance(
        segmentFile: file,
        offsetInSegment: 0,
        duration: 3,
        recordedAt: date,
        speaker: speaker,
        text: text
    )
}

var ledger = CommitmentLedger()
let first = utterance("我周五前把报价发给小李", at: makeDate(2026, 11, 17, 9, 30))
let outcome1 = ledger.ingest(first)
check("第一句应新建承诺", {
    if case .created = outcome1 { return true }
    return false
}())

let second = utterance("改到下周一吧", at: makeDate(2026, 11, 17, 9, 35), file: "seg-0002.m4a")
let outcome2 = ledger.ingest(second)
check("第二句应合并为改期", {
    if case .dueUpdated = outcome2 { return true }
    return false
}())
check("承诺条数仍为 1（没有新建）", ledger.commitments.count == 1, "实际 \(ledger.commitments.count)")

if let merged = ledger.commitments.first {
    check("截止时间更新为 11-23", show(merged.due) == "2026-11-23 23:59", "得到 \(show(merged.due))")
    check("承诺对象是小李", merged.promisee == "小李", "得到 \(merged.promisee ?? "nil")")
    check("动作里不含时间词", !merged.action.contains("周一") && !merged.action.contains("周五"), merged.action)
    check("两条原话都能回听", ledger.utterances(for: merged).count == 2,
          "实际 \(ledger.utterances(for: merged).count)")
    check("改期次数记为 1", merged.rescheduleCount == 1, "实际 \(merged.rescheduleCount)")
    check("答应的原始时间保留在历史里", merged.originDue != nil)
}

print()
print("合并语义：征询不创建、纯确认不激活")

var askLedger = CommitmentLedger()
let ask = utterance("要不周五发报价给小李？", at: makeDate(2026, 11, 17, 10, 0))
let askOutcome = askLedger.ingest(ask)
check("「要不…？」征询不创建承诺", askLedger.commitments.isEmpty, "实际 \(askLedger.commitments.count) 条")
check("征询原话仍保留", askLedger.utterances.count == 1, "实际 \(askLedger.utterances.count) 句")
if case .ignored = askOutcome {} else { check("征询结果应为忽略", false, "\(askOutcome)") }

let confirm = utterance("好", at: makeDate(2026, 11, 17, 10, 2))
let confirmOutcome = askLedger.ingest(confirm)
check("一句「好」不创建也不激活任何条目", askLedger.commitments.isEmpty, "实际 \(askLedger.commitments.count) 条")
if case .ignored = confirmOutcome {} else { check("纯确认结果应为忽略", false, "\(confirmOutcome)") }

print()
print("合并语义：请求他人不算我答应的")

var requestLedger = CommitmentLedger()
let requestOutcome = requestLedger.ingest(utterance("你有空帮我看一下吗？", at: makeDate(2026, 11, 17, 11, 0), speaker: .me))
check("请求他人不创建承诺", requestLedger.commitments.isEmpty, "实际 \(requestLedger.commitments.count) 条")
check("请求原话仍保留", requestLedger.utterances.count == 1, "实际 \(requestLedger.utterances.count) 句")
if case .ignored = requestOutcome {} else { check("请求结果应为忽略", false, "\(requestOutcome)") }

var otherSpeakerLedger = CommitmentLedger()
otherSpeakerLedger.ingest(utterance("我明天整理报价", at: makeDate(2026, 11, 17, 11, 0), speaker: .other(name: "小李")))
check("已知说话人是他人时不记成我的承诺", otherSpeakerLedger.commitments.isEmpty)

print()
print("合并语义：重复的话不叠加")

var dupLedger = CommitmentLedger()
dupLedger.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 11, 17, 9, 30)))
let dupOutcome = dupLedger.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 11, 17, 9, 40), file: "seg-0002.m4a"))
check("同一件事同一时间不重复记", {
    if case .supported(let id) = dupOutcome, id == dupLedger.commitments.first?.id { return true }
    return false
}(), "实际 \(dupOutcome)")
check("重复承诺只有一条", dupLedger.commitments.count == 1, "实际 \(dupLedger.commitments.count) 条")
check("两条原话都保留", dupLedger.utterances.count == 2, "实际 \(dupLedger.utterances.count) 句")

// MARK: - 周复盘

print()
print("---------------------------------------------")
print("周复盘：有效承诺口径与真实改期")

var reviewLedger = CommitmentLedger()
reviewLedger.ingest(utterance("我把合同整理一下", at: makeDate(2026, 11, 17, 10, 0), file: "s1.m4a"))
reviewLedger.ingest(utterance("我给王总回个电话", at: makeDate(2026, 11, 17, 11, 0), file: "s2.m4a"))
reviewLedger.ingest(utterance("我把方案初稿写出来", at: makeDate(2026, 11, 17, 12, 0), file: "s3.m4a"))

let noDueCount = reviewLedger.commitments.filter { !$0.hadDueAtCreation }.count
check("三条都没有当场定时间", noDueCount == 3, "实际 \(noDueCount)")

reviewLedger.ingest(utterance("合同整理改到周四吧", at: makeDate(2026, 11, 18, 10, 0), file: "s4.m4a"))
let reschedule = reviewLedger.ingest(utterance("给王总回电话改到周五吧", at: makeDate(2026, 11, 18, 11, 0), file: "s5.m4a"))
check("第二句应命中改期", {
    if case .dueUpdated = reschedule { return true }
    return false
}(), "实际 \(reschedule)")
check("改期后条数没有增加", reviewLedger.commitments.count == 3, "实际 \(reviewLedger.commitments.count)")

// 旧待确认、对方请求、已移除/被取代都不应进入复盘
func legacyCommitment(_ action: String, status: CommitmentStatus, promisor: Speaker = .me,
                      at date: Date, updated: Date? = nil, due: Date? = nil) -> Commitment {
    Commitment(
        action: action,
        promisor: promisor,
        promisee: nil,
        due: due,
        strength: status == .needsConfirmation ? .offer : .firm,
        status: status,
        revisions: [Revision(at: date, utteranceID: nil, change: .created(due: due, strength: .firm))],
        createdAt: date,
        updatedAt: updated ?? date
    )
}
let legacyPending = legacyCommitment("要不周五发报价", status: .needsConfirmation, at: makeDate(2026, 11, 17, 9, 0))
let legacyOther = legacyCommitment("帮我看一下", status: .needsConfirmation, promisor: .other(name: "小李"), at: makeDate(2026, 11, 17, 9, 5))
let legacyDropped = legacyCommitment("已放弃的事", status: .dropped, at: makeDate(2026, 11, 17, 9, 10))
// 无截止时间但在本周完成的有效承诺（旧实现会被 `let due` 漏计）；上周答应、本周完成
let doneWithoutDue = legacyCommitment("没定时间但做完了", status: .done, at: makeDate(2026, 11, 10, 9, 0),
                                               updated: makeDate(2026, 11, 17, 18, 0))
let review = WeeklyReview.compute(
    commitments: reviewLedger.commitments + [legacyPending, legacyOther, legacyDropped, doneWithoutDue],
    weekOf: tuesday,
    calendar: cal
)
print("  结论：\(review.headline)")
if let advice = review.advice { print("  建议：\(advice)") }

check("本周答应只算本人有效承诺 3 条", review.metrics.created == 3, "实际 \(review.metrics.created)")
check("其中 3 条没定时间", review.metrics.createdWithoutDue == 3, "实际 \(review.metrics.createdWithoutDue)")
check("2 条后来改期", review.metrics.rescheduledFromNoDue == 2, "实际 \(review.metrics.rescheduledFromNoDue)")
check("无截止时间的完成也计入完成数", review.metrics.done == 1, "实际 \(review.metrics.done)")
check("旧待确认、对方请求、已移除不计入复盘", review.metrics.created == 3 && review.metrics.done == 1)
check("结论句包含关键数字", review.headline.contains("3 件") && review.headline.contains("2 件"), review.headline)

print()
print("---------------------------------------------")
print("段落聚段（ParagraphGrouper）：")

// 三条规则各自单独验一遍。它们决定「待办从多大一段话里抽」，
// 一旦被改回去，待办就会退回「一句一条、上下文全丢」的老样子。
let grouper = ParagraphGrouper()

func sentences(_ items: [(String, Double, Double)]) -> [ParagraphGrouper.Sentence] {
    items.map { ParagraphGrouper.Sentence(text: $0.0, start: $0.1, duration: $0.2) }
}

// 1. 停顿 < 2.0 秒 → 同一段
let tight = grouper.group(sentences([
    ("我周五前把报价发给小李。", 0, 2),
    ("顺便跟他说下周二开会。", 2.5, 2),
]))
check("小停顿并成一段", tight.count == 1, "实际 \(tight.count) 段")
check("并段后文本首尾相连", tight.first?.text == "我周五前把报价发给小李。顺便跟他说下周二开会。",
      tight.first?.text ?? "-")

// 2. 停顿 ≥ 2.0 秒 → 换段
let loose = grouper.group(sentences([
    ("我周五前把报价发给小李。", 0, 2),
    ("另外市政府的演讲你准备一下。", 6, 3),
]))
check("大停顿切成两段", loose.count == 2, "实际 \(loose.count) 段")

// 3. 一段最多 3 句：连着说五句、中间没有停顿也要切
let runOn = grouper.group(sentences([
    ("第一句。", 0, 1), ("第二句。", 1.2, 1), ("第三句。", 2.4, 1),
    ("第四句。", 3.6, 1), ("第五句。", 4.8, 1),
]))
check("连续五句必须切开", runOn.count >= 2, "实际 \(runOn.count) 段")
check("每段不超过 3 句", runOn.allSatisfy { $0.text.reduce(into: 0) { n, c in if "。".contains(c) { n += 1 } } <= 3 },
      runOn.map(\.text).joined(separator: " | "))

// 4. 未说完的话要接上：上一句没有句末标点，即使隔了 2 秒也算同一句
let unfinished = grouper.mergeUnfinished(sentences([
    ("提醒我一下要", 0, 1.5),
    ("参加市政府的演讲。", 3.5, 2),
]))
check("没标点的句子接上下一句", unfinished.count == 1, "实际 \(unfinished.count) 句")
check("接上后整句完整", unfinished.first?.text == "提醒我一下要参加市政府的演讲。",
      unfinished.first?.text ?? "-")

// 5. 英文之间要留空格，中文不加
check("英文单词间加空格", ParagraphGrouper.needsSpace("send the", "quote"))
check("中文之间不加空格", !ParagraphGrouper.needsSpace("发给", "小李"))

// 6. 新版端侧识别的一个 result 常常是整段话，要按句末标点拆开再进聚段
let split = ParagraphGrouper.splitSentences("我周五前把报价发给小李。你方便的时候看一下可以吗？另外他说“下周一之前完成。”就这样吧")
check("按句末标点切成 4 句", split.count == 4, "实际 \(split.count) 句：\(split)")
check("句末标点留在句尾", split.first == "我周五前把报价发给小李。", split.first ?? "-")
check("收尾引号跟在本句后面", split.count >= 3 && split[2].hasSuffix("。”"),
      split.count >= 3 ? split[2] : "-")
check("无标点的整句原样保留", ParagraphGrouper.splitSentences("没有标点的一句话") == ["没有标点的一句话"])

// 7. 原话聚合（2026-12-20）：碎片吸收、桥接未识别空洞、重复幻觉拒识、孤立极短丢弃
let bridged = grouper.utterances(sentences([
    ("第一段完整的发言内容。", 0, 3),
    ("中间隔了三秒半的另一句话。", 6.5, 3),
    ("隔了十秒才说的下一段。", 19.5, 3),
]))
check("4 秒内间隔桥接成一条原话", bridged.utterances.count == 2, "实际 \(bridged.utterances.count) 条：\(bridged.utterances.map(\.text))")
check("桥接后文本按时间顺序相连",
      bridged.utterances.first?.text == "第一段完整的发言内容。中间隔了三秒半的另一句话。",
      bridged.utterances.first?.text ?? "-")

let absorbedFragment = grouper.utterances(sentences([
    ("今日安排就是这样。", 0, 2),
    ("嗯", 2.5, 0.5),
]))
check("碎片吸收进最近邻", absorbedFragment.utterances.count == 1 && absorbedFragment.absorbedFragments == 1,
      "\(absorbedFragment.utterances.count) 条 / 吸收 \(absorbedFragment.absorbedFragments)")
check("吸收后文本保留碎片内容", absorbedFragment.utterances.first?.text == "今日安排就是这样。嗯",
      absorbedFragment.utterances.first?.text ?? "-")

let isolatedFragment = grouper.utterances(sentences([
    ("他在说今天的安排。", 0, 2),
    ("二", 100, 2.2),
]))
check("孤立单字碎片不单独成原话", isolatedFragment.utterances.count == 1 && isolatedFragment.droppedIsolatedFragments == 1,
      "\(isolatedFragment.utterances.count) 条 / 丢弃 \(isolatedFragment.droppedIsolatedFragments)")

let hallucinated = grouper.utterances(sentences([
    ("哦哦哦哦哦哦", 10, 3),
    ("正常的一句话内容。", 20, 2),
    ("好好好好好好", 30, 1),
]))
check("重复串被拒识为幻觉", hallucinated.rejectedHallucinations == 2 && hallucinated.utterances.map(\.text) == ["正常的一句话内容。"],
      "拒识 \(hallucinated.rejectedHallucinations) · \(hallucinated.utterances.map(\.text))")
check("正常英文句子不因去重占比被误判为重复幻觉",
      !ParagraphGrouper.isRepetitionHallucination("I think that the thing is that there is the thing that they think"))
check("中文去重占比低仍拒识", ParagraphGrouper.isRepetitionHallucination("谢谢谢谢"))

let runOnUtterance = grouper.utterances(sentences([
    ("第一句。", 0, 1), ("第二句。", 1.2, 1), ("第三句。", 2.4, 1),
    ("第四句。", 3.6, 1), ("第五句。", 4.8, 1),
]))
check("连续短句合并成一条原话（不再一句一条）", runOnUtterance.utterances.count == 1,
      "实际 \(runOnUtterance.utterances.count) 条：\(runOnUtterance.utterances.map(\.text))")
check("连续短句被碎片吸收后文本不断裂", runOnUtterance.utterances.first?.text == "第一句。第二句。第三句。第四句。第五句。",
      runOnUtterance.utterances.first?.text ?? "-")

// 真机 2026-12-20 落盘实证：碎片各自正常，拼接后出现「哥哥哥哥嘿Siri」「买买买买那…」→ 成条后整条拒识
let joinedRun = grouper.utterances(sentences([
    ("哥哥", 10, 2), ("哥哥", 12, 2), ("嘿Siri", 14.5, 2),
]))
check("拼接后才出现的连续重复串整条拒识", joinedRun.utterances.isEmpty && joinedRun.rejectedHallucinations == 1,
      "\(joinedRun.utterances.map(\.text)) / 拒识 \(joinedRun.rejectedHallucinations)")
let joinedRun2 = grouper.utterances(sentences([
    ("买买", 20, 2), ("买买那", 22, 2), ("课本的课都了", 24, 2),
]))
check("碎片拼接出的四连字整条拒识", joinedRun2.utterances.isEmpty && joinedRun2.rejectedHallucinations == 1,
      "\(joinedRun2.utterances.map(\.text)) / 拒识 \(joinedRun2.rejectedHallucinations)")

print()
print("---------------------------------------------")
print("时间线（周条、小时活动、当天承诺）：")

let dayFmt: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.timeZone = tz
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

let tuesdayDec15 = makeDate(2026, 12, 15, 10, 0)
let week = Timeline.weekDays(containing: tuesdayDec15, calendar: cal)
check("周二所在的一周是周一到周日",
      week.count == 7 && dayFmt.string(from: week[0]) == "2026-12-14" && dayFmt.string(from: week[6]) == "2026-12-20",
      week.map(dayFmt.string).joined(separator: " "))

let sundayWeek = Timeline.weekDays(containing: makeDate(2026, 12, 20, 23, 30), calendar: cal)
check("周日归到同一周（周一开头）",
      sundayWeek.first.map(dayFmt.string) == "2026-12-14" && sundayWeek.last.map(dayFmt.string) == "2026-12-20",
      sundayWeek.map(dayFmt.string).joined(separator: " "))

let mondayWeek = Timeline.weekDays(containing: makeDate(2026, 12, 14, 0, 0), calendar: cal)
check("周一是一周第一天", mondayWeek.first.map(dayFmt.string) == "2026-12-14",
      mondayWeek.first.map(dayFmt.string) ?? "-")

let spans = [
    Timeline.Span(start: makeDate(2026, 12, 15, 10, 55), seconds: 600),   // 10:55 → 11:05
    Timeline.Span(start: makeDate(2026, 12, 15, 23, 50), seconds: 1200),  // 跨午夜，当天只算 10 分钟
    Timeline.Span(start: makeDate(2026, 12, 14, 23, 50), seconds: 1200),  // 前一天跨进当天 0 点，当天算 10 分钟
    Timeline.Span(start: makeDate(2026, 12, 15, 9, 0), seconds: -5),      // 负数时长不计
]
let buckets = Timeline.hourlySeconds(spans: spans, on: tuesdayDec15, calendar: cal)
check("小时桶正好 24 个", buckets.count == 24, "实际 \(buckets.count)")
check("跨整点的片段按边界切开", buckets[10] == 300 && buckets[11] == 300, "10 点 \(buckets[10])s，11 点 \(buckets[11])s")
check("跨午夜的片段只算当天部分", buckets[23] == 600, "23 点 \(buckets[23])s")
check("前一天跨入当天的片段计入 0 点", buckets[0] == 600, "0 点 \(buckets[0])s")
check("负数时长不计入", buckets[9] == 0, "9 点 \(buckets[9])s")

func makeCommitment(_ action: String, at date: Date) -> Commitment {
    Commitment(
        action: action,
        promisor: .me,
        promisee: nil,
        due: nil,
        strength: .firm,
        status: .active,
        revisions: [Revision(at: date, utteranceID: nil, change: .created(due: nil, strength: .firm))],
        createdAt: date,
        updatedAt: date
    )
}

let timelineCommitments = [
    makeCommitment("下午的事", at: makeDate(2026, 12, 15, 15, 0)),
    makeCommitment("早上的事", at: makeDate(2026, 12, 15, 9, 12)),
    makeCommitment("昨天深夜的事", at: makeDate(2026, 12, 14, 23, 59)),
    makeCommitment("次日零点的事", at: makeDate(2026, 12, 16, 0, 0)),
]
let onDay = Timeline.commitments(on: tuesdayDec15, from: timelineCommitments, calendar: cal)
check("只取当天的承诺并按时间正序", onDay.map(\.action) == ["早上的事", "下午的事"], "\(onDay.map(\.action))")

let sameMinute = Timeline.rangeLabel(
    from: makeDate(2026, 12, 15, 9, 12),
    to: makeDate(2026, 12, 15, 9, 12).addingTimeInterval(5),
    calendar: cal
)
check("同一分钟内只写一个时刻", sameMinute == "09:12", sameMinute)
let acrossMinutes = Timeline.rangeLabel(
    from: makeDate(2026, 12, 15, 5, 20),
    to: makeDate(2026, 12, 15, 6, 45),
    calendar: cal
)
check("跨分钟写成起止范围", acrossMinutes == "05:20-06:45", acrossMinutes)

print("  —— 事件分类与记忆范围 ——")
check("运营发版本归工作", EventCategory.classify("把运营发版本") == .work, EventCategory.classify("把运营发版本").label)
check("报价合同归工作", EventCategory.classify("我周五前把报价发给小李 合同整理") == .work, EventCategory.classify("我周五前把报价发给小李 合同整理").label)
check("英语课笔记归学习", EventCategory.classify("把英语课笔记整理") == .study, EventCategory.classify("把英语课笔记整理").label)
check("体检预约归生活", EventCategory.classify("把体检预约") == .life, EventCategory.classify("把体检预约").label)
check("没命中关键词归其他", EventCategory.classify("随手记一句") == .other, EventCategory.classify("随手记一句").label)

let memoryDay = makeDate(2026, 12, 15, 8, 0)
let memoryNight = makeDate(2026, 12, 15, 23, 30)
let memoryNoon = makeDate(2026, 12, 15, 12, 0)
let memoryEvening = makeDate(2026, 12, 15, 18, 0)
check("08:00 落在 08-18 内", Timeline.withinMemoryRange(memoryDay, startHour: 8, endHour: 18, calendar: cal))
check("17:59 落在 08-18 内", Timeline.withinMemoryRange(makeDate(2026, 12, 15, 17, 59), startHour: 8, endHour: 18, calendar: cal))
check("18:00 整不算 08-18", !Timeline.withinMemoryRange(memoryEvening, startHour: 8, endHour: 18, calendar: cal))
check("全天范围任何时刻都算", Timeline.withinMemoryRange(memoryNight, startHour: 0, endHour: 24, calendar: cal))
check("跨夜范围算 23:30", Timeline.withinMemoryRange(memoryNight, startHour: 22, endHour: 6, calendar: cal))
check("跨夜范围不算 12:00", !Timeline.withinMemoryRange(memoryNoon, startHour: 22, endHour: 6, calendar: cal))

print()
print("---------------------------------------------")
print("完整转写审计与合并（TranscriptAudit）：")

// 聚段：嵌套时间戳合并后取外包范围，乱序输入按时间排好
let nested = grouper.mergeUnfinished(sentences([
    ("提醒我一下要", 10, 10),          // 10–20s
    ("参加市政府的演讲。", 15, 3),       // 15–18s，嵌套在前一句内
]))
check("嵌套时间戳合并后结束时间不被缩短", nested.first?.end == 20, "end=\(nested.first?.end ?? -1)")
let unsorted = grouper.group(sentences([
    ("后面一句。", 30, 2),
    ("前面一句。", 1, 2),
]))
check("乱序句子按时间排序", unsorted.map(\.text) == ["前面一句。", "后面一句。"], unsorted.map(\.text).joined(separator: " | "))

// 区间集合运算
let spanA = TranscriptSpan(start: 10, end: 20)
let spanB = TranscriptSpan(start: 15, end: 18)
check("合并重叠区间保留外包范围", TranscriptSpans.merged([spanA, spanB]) == [TranscriptSpan(start: 10, end: 20)])
let subtracted = TranscriptSpans.subtract(
    [TranscriptSpan(start: 0, end: 100)],
    minus: [TranscriptSpan(start: 10, end: 30), TranscriptSpan(start: 70, end: 100)]
)
check("区间相减得到中间缺口", subtracted == [TranscriptSpan(start: 0, end: 10), TranscriptSpan(start: 30, end: 70)], "\(subtracted)")
check("区间交集不重复计数",
      abs(TranscriptSpans.intersectionDuration([spanA, spanA], [spanB]) - 3) < 0.001)
check("非法区间（NaN / 倒序）被丢弃",
      TranscriptSpans.merged([TranscriptSpan(start: .nan, end: 5), TranscriptSpan(start: 8, end: 3), TranscriptSpan(start: 1, end: 2)]) == [TranscriptSpan(start: 1, end: 2)])

// 审计：尾部静默不是缺口
let quietTail = TranscriptAuditor.audit(
    audioDuration: 600,
    activity: [TranscriptSpan(start: 1.4, end: 386.8)],
    recognized: [TranscriptSpan(start: 1.4, end: 386.8)]
)
check("尾部静默不算缺失", quietTail.completeness == .complete && quietTail.gaps.isEmpty, "\(quietTail.completeness) gaps=\(quietTail.gaps.count)")
// 审计：只识别开头几秒 → 后半段是缺口
let truncated = TranscriptAuditor.audit(
    audioDuration: 600,
    activity: [TranscriptSpan(start: 0, end: 500)],
    recognized: [TranscriptSpan(start: 0, end: 3)]
)
check("只识别开头能检出大面积缺口", truncated.completeness == .partial && truncated.gaps.count == 1 && truncated.gaps[0].end > 499, "\(truncated.gaps)")
check("缺口起点扣除识别容差", truncated.gaps.first.map { abs($0.start - 3.35) < 0.001 } ?? false, "\(truncated.gaps)")
// 审计：中间缺口
let middleGap = TranscriptAuditor.audit(
    audioDuration: 120,
    activity: [TranscriptSpan(start: 0, end: 100)],
    recognized: [TranscriptSpan(start: 0, end: 30), TranscriptSpan(start: 70, end: 100)]
)
check("中间漏段可被定位", middleGap.completeness == .partial && middleGap.gaps.count == 1 && middleGap.gaps[0].start > 30 && middleGap.gaps[0].end < 70, "\(middleGap.gaps)")
// 审计：全静默
let silentAudit = TranscriptAuditor.audit(audioDuration: 60, activity: [], recognized: [])
check("全静默判为无声且无需补转", silentAudit.completeness == .silent && silentAudit.isComplete && silentAudit.gaps.isEmpty)
// 审计：很短的气口不报缺口
let blip = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [TranscriptSpan(start: 0, end: 10), TranscriptSpan(start: 10.4, end: 20)],
    recognized: [TranscriptSpan(start: 0, end: 10), TranscriptSpan(start: 10.4, end: 20)]
)
check("短气口不误报缺口", blip.completeness == .complete, "\(blip.gaps)")
let noisy = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [TranscriptSpan(start: 0, end: 30)],
    recognized: [TranscriptSpan(start: 0, end: 30), TranscriptSpan(start: 0, end: 30)]
)
check("重复识别区间覆盖率不超过 100%", noisy.speechCoverage <= 1.0 && abs(noisy.speechCoverage - 1.0) < 0.001, "\(noisy.speechCoverage)")

// 语音活动：全零静音无活动；中段 1 秒语音可检出
let zeros = [Float](repeating: 0, count: 16_000 * 3)
check("全零样本没有语音活动", SpeechActivity.spans(samples: zeros, sampleRate: 16_000).isEmpty)
var mixed = [Float](repeating: 0, count: 16_000 * 5)
let sineStart = 16_000 * 2
for i in 0..<16_000 {
    mixed[sineStart + i] = Float(sin(Double(i) * 2 * .pi * 440 / 16_000)) * 0.2
}
let detectedActivity = SpeechActivity.spans(samples: mixed, sampleRate: 16_000)
check("中段语音可检出一段活动", detectedActivity.count == 1, "\(detectedActivity)")
check("语音活动边界落在 2 秒附近",
      detectedActivity.first.map { $0.start >= 1.5 && $0.start <= 2.1 && $0.end >= 2.9 && $0.end <= 3.5 } ?? false,
      "\(detectedActivity.first.map { "[\($0.start), \($0.end)]" } ?? "-")")
check("语音活动精确边界（1s 正弦 @2s：2.0-0.2 → 3.0+0.2）",
      detectedActivity.first.map { abs($0.start - 1.8) <= 0.05 && abs($0.end - 3.2) <= 0.05 } ?? false,
      "\(detectedActivity.first.map { "[\($0.start), \($0.end)]" } ?? "-")")

// 合并主识别与补转
let mergedOverlap = TranscriptMerge.merge(
    primary: sentences([("我周五前把报价发给小李。", 10, 2)]),
    supplement: sentences([("我周五前把报价发给小李。", 10.1, 2)])
)
check("重叠时间相同文本去重", mergedOverlap.count == 1, "\(mergedOverlap.count) 句")
let mergedRepeated = TranscriptMerge.merge(
    primary: sentences([("好的。", 10, 1)]),
    supplement: sentences([("好的。", 15, 1)])
)
check("不同时间的真实重复发言保留", mergedRepeated.count == 2, "\(mergedRepeated.count) 句")
let mergedGapFill = TranscriptMerge.merge(
    primary: sentences([("第一句。", 0, 2), ("第三句。", 20, 2)]),
    supplement: sentences([("第二句。", 10, 2)])
)
check("补转句按时间插入到正确位置", mergedGapFill.map(\.text) == ["第一句。", "第二句。", "第三句。"], mergedGapFill.map(\.text).joined(separator: " | "))
let mergedLonger = TranscriptMerge.merge(
    primary: sentences([("把报价发给小李。", 10, 2)]),
    supplement: sentences([("我周五前把报价发给小李。", 10, 2)])
)
check("重叠但文本不同时两条都保留（不猜哪句更完整）",
      mergedLonger.count == 2 && mergedLonger.contains { $0.text == "我周五前把报价发给小李。" },
      mergedLonger.map(\.text).joined(separator: " | "))

// 协议兼容：旧版 JSON 没有 revision/complete/gaps 也能解码
let legacyEnvelope = """
{"segmentID":"seg-20261215-100000-000.m4a","startedAt":1797300000000,"chunks":[{"start":0,"duration":2,"text":"我周五前把报价发给小李。"}],"engine":"speech-analyzer","finishedAt":1797300010000}
"""
let decodedLegacy = try? LinkPayload.decoder.decode(TranscriptEnvelope.self, from: Data(legacyEnvelope.utf8))
check("旧版 TranscriptEnvelope 可解码", decodedLegacy?.segmentID == "seg-20261215-100000-000.m4a" && decodedLegacy?.revision == nil && decodedLegacy?.complete == nil)
let newEnvelope = TranscriptEnvelope(
    segmentID: "seg-x.m4a",
    startedAt: Date(timeIntervalSince1970: 100),
    chunks: [TranscriptChunk(start: 1, duration: 2, text: "补转出来的一句。")],
    engine: "speech-analyzer",
    finishedAt: Date(timeIntervalSince1970: 200),
    revision: 2,
    complete: false,
    gaps: [TranscriptGap(start: 3.35, end: 9)]
)
let roundtrip = LinkPayload.pack(newEnvelope).flatMap { LinkPayload.unpack($0, as: TranscriptEnvelope.self) }
check("新版字段可往返编解码", roundtrip?.revision == 2 && roundtrip?.complete == false && roundtrip?.gaps?.first?.start == 3.35)
check("修订文本规范化忽略标点空白", TranscriptMerge.normalized("我 明天，把报价发给你。") == TranscriptMerge.normalized("我明天把报价发给你"))

// MARK: 第一轮审查整改回归（纯逻辑）
print()
print("审查整改回归（第一轮）：")

// 同开始时间的稳定排序（ordered 不得交换原顺序）
let sameStart = ParagraphGrouper.ordered(sentences([("先说这一句。", 5, 2), ("再说这一句。", 5, 2)]))
check("同开始时间保持原顺序", sameStart.map(\.text) == ["先说这一句。", "再说这一句。"], sameStart.map(\.text).joined(separator: " | "))

// 合法 0.05s 句不被抬到 0.2s：识别 [0,0.05] 活动 [0,1.10] → 容差后 0.40，缺口 0.70 ≥ 0.60 必须报 partial
let shortSpanAudit = TranscriptAuditor.audit(
    audioDuration: 2,
    activity: [TranscriptSpan(start: 0, end: 1.10)],
    recognized: [TranscriptSpan(start: 0, end: 0.05)]
)
check("0.05s 合法短句不会被抬成 0.2s 掩盖缺口", shortSpanAudit.completeness == .partial && shortSpanAudit.gaps.count == 1, "\(shortSpanAudit.completeness) gaps=\(shortSpanAudit.gaps)")
let mergedShort = TranscriptMerge.merge(
    primary: [ParagraphGrouper.Sentence(text: "好。", start: 0, duration: 0.05)],
    supplement: []
)
check("合并保持 0.05s 合法时长", abs((mergedShort.first?.duration ?? 0) - 0.05) < 0.001, "\(mergedShort.first?.duration ?? -1)")

// 长识别区间（跨 50 秒的一句）只信首尾：中间的活动必须被审出来
let cappedEdges = TranscriptSpans.cappedEdges([TranscriptSpan(start: 0, end: 52)], maxDuration: 20)
check("长单句只保留首尾可信段", cappedEdges == [TranscriptSpan(start: 0, end: 10), TranscriptSpan(start: 42, end: 52)], "\(cappedEdges)")
let longSentence = TranscriptAuditor.audit(
    audioDuration: 60,
    activity: [TranscriptSpan(start: 0, end: 52)],
    recognized: cappedEdges
)
check("跨 50 秒单句不整段当成已覆盖", longSentence.completeness == .partial && (longSentence.gaps.contains { $0.start > 10 && $0.end < 42 }), "\(longSentence.gaps)")

// 识别失败窗口：即使 RMS 没检出活动也算强制缺口（H01）
let failedWindow = TranscriptAuditor.audit(
    audioDuration: 100,
    activity: [TranscriptSpan(start: 0, end: 10)],
    recognized: [TranscriptSpan(start: 0, end: 10)],
    failedRanges: [TranscriptSpan(start: 40, end: 90)]
)
check("失败窗口在无语活动处仍被标为缺口", failedWindow.completeness == .partial && failedWindow.gaps.contains { abs($0.start - 40) < 0.001 && abs($0.end - 90) < 0.001 }, "\(failedWindow.gaps)")

// 活动为空但识别出文字：不能宣称完整，覆盖率不是 100%
let contradiction = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [],
    recognized: [TranscriptSpan(start: 1, end: 3)]
)
check("无语活动却识别出文字判为未核对", contradiction.completeness == .unverified && !contradiction.isComplete && contradiction.speechCoverage == 0, "\(contradiction.completeness) coverage=\(contradiction.speechCoverage)")
let silentCoverage = TranscriptAuditor.audit(audioDuration: 30, activity: [], recognized: [])
check("静默时覆盖率不是 100%", silentCoverage.completeness == .silent && silentCoverage.speechCoverage == 0, "\(silentCoverage.completeness) coverage=\(silentCoverage.speechCoverage)")

// 存储门卫：读不出/部分救回时写入策略
check("正常/不存在 → 直接写", TranscriptStorePolicy.decide(.absent) == .write && TranscriptStorePolicy.decide(.clean) == .write)
check("部分救回 → 先备份再写", TranscriptStorePolicy.decide(.recovered(kept: 3, dropped: 1)) == .writeAfterBackup)
check("完全读不出 → 拒绝覆盖", TranscriptStorePolicy.decide(.unreadable) == .refuse)

// 降级保护（B03）：旧版无 complete（nil）的 15 字残稿不能拒绝 1500 字的新部分稿
let legacyOld = TranscriptDowngradePolicy.Snapshot(complete: nil, characters: 15, gapSeconds: 0)
let repairedNew = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 1500, gapSeconds: 2)
check("旧版残稿不挡明显更完整的新稿", !TranscriptDowngradePolicy.shouldKeep(old: legacyOld, new: repairedNew))
let completeOld = TranscriptDowngradePolicy.Snapshot(complete: true, characters: 500, gapSeconds: 0)
let partialNew = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 900, gapSeconds: 1)
check("明确完整旧稿不被部分新稿覆盖", TranscriptDowngradePolicy.shouldKeep(old: completeOld, new: partialNew))
let textOld = TranscriptDowngradePolicy.Snapshot(complete: nil, characters: 40, gapSeconds: 0)
let emptyNew = TranscriptDowngradePolicy.Snapshot(complete: true, characters: 0, gapSeconds: 0)
check("新稿 0 字永远保留旧稿", TranscriptDowngradePolicy.shouldKeep(old: textOld, new: emptyNew))
let halfOld = TranscriptDowngradePolicy.Snapshot(complete: nil, characters: 100, gapSeconds: 0)
let halfNew = TranscriptDowngradePolicy.Snapshot(complete: true, characters: 20, gapSeconds: 0)
check("新稿不足旧稿一半保留旧稿", TranscriptDowngradePolicy.shouldKeep(old: halfOld, new: halfNew))
// 新管线（utterance 聚合 + 质量门控）替换旧管线碎片稿：真机实例旧 154 字/缺口 293.4s → 新 141 字/缺口 312.9s
let fragmentedOld = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 154, gapSeconds: 293.4, pipelineVersion: 0)
let gatedNew = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 141, gapSeconds: 312.9, pipelineVersion: 2)
check("新管线稿可替换字数略少、缺口略大的旧管线碎片稿", !TranscriptDowngradePolicy.shouldKeep(old: fragmentedOld, new: gatedNew))
let gateBroken = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 50, gapSeconds: 312.9, pipelineVersion: 2)
check("新管线文字不足旧稿六成仍保留旧稿", TranscriptDowngradePolicy.shouldKeep(old: fragmentedOld, new: gateBroken))
let gateHugeGap = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 150, gapSeconds: 400, pipelineVersion: 2)
check("新管线缺口显著扩大仍保留旧稿", TranscriptDowngradePolicy.shouldKeep(old: fragmentedOld, new: gateHugeGap))
let samePipelineOld = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 154, gapSeconds: 293.4, pipelineVersion: 2)
check("同管线仍按原口径保留字数少且缺口大的旧稿", TranscriptDowngradePolicy.shouldKeep(old: samePipelineOld, new: gatedNew))
let emptyGateNew = TranscriptDowngradePolicy.Snapshot(complete: false, characters: 0, gapSeconds: 312.9, pipelineVersion: 2)
check("新管线 0 字仍保留旧稿", TranscriptDowngradePolicy.shouldKeep(old: fragmentedOld, new: emptyGateNew))

// 修订版本门控（H04）：旧协议不占用第 1 版
check("旧协议处理过后，手机升级 rev1 可作修订进入",
      TranscriptRevisionGate.decide(incoming: 1, recorded: 0, processed: true) == .applyRevision)
check("旧协议重复到达仍跳过",
      TranscriptRevisionGate.decide(incoming: nil, recorded: 0, processed: true) == .skipLegacyProcessed)
check("新协议 rev1 首次应用为新建",
      TranscriptRevisionGate.decide(incoming: 1, recorded: 0, processed: false) == .applyNew)
check("新协议同版/低版跳过",
      TranscriptRevisionGate.decide(incoming: 2, recorded: 2, processed: true) == .skipSameOrOlder
        && TranscriptRevisionGate.decide(incoming: 1, recorded: 2, processed: true) == .skipSameOrOlder)
check("已应用新协议后旧协议消息不回退",
      TranscriptRevisionGate.decide(incoming: nil, recorded: 2, processed: true) == .skipStaleLegacy)
check("更高版本在新稿到达时作为修订",
      TranscriptRevisionGate.decide(incoming: 3, recorded: 2, processed: true) == .applyRevision)

// 历史补转的改期语句不得改动更晚才创建的承诺，也不得回退最近更新（H06）
var historyLedger = CommitmentLedger()
_ = historyLedger.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 12, 15, 11, 0)))
let historicalReschedule = utterance("改到下周一吧", at: makeDate(2026, 12, 15, 9, 0), file: "seg-20261215-090000-000.m4a")
let historyOutcome = historyLedger.ingest(historicalReschedule)
if case .ignored = historyOutcome {
    check("09:00 改期不改 11:00 才创建的承诺", true)
} else {
    check("09:00 改期不改 11:00 才创建的承诺", false, "\(historyOutcome)")
}
var rollbackLedger = CommitmentLedger()
_ = rollbackLedger.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 12, 15, 9, 0)))
_ = rollbackLedger.ingest(utterance("改到下周一吧", at: makeDate(2026, 12, 15, 9, 10), file: "seg-2.m4a"))
let dueAfterLaterUpdate = rollbackLedger.commitments.first?.due
_ = rollbackLedger.ingest(utterance("改到下周三吧", at: makeDate(2026, 12, 15, 9, 5), file: "seg-3.m4a"))
check("更早的历史改期不回退已生效的新日期",
      rollbackLedger.commitments.first?.due == dueAfterLaterUpdate && dueAfterLaterUpdate != nil,
      "\(show(rollbackLedger.commitments.first?.due))")

// 第二轮审查整改回归
print()
print("第二轮审查整改回归：")

// N03：原始 60 秒 result 被拆成四句 15 秒，审计仍按原始 result 截断，中间不能被全部视为已覆盖
let rawResultEdges = TranscriptSpans.cappedEdges([TranscriptSpan(start: 0, end: 60)], maxDuration: 20)
check("60 秒 result 在拆句前截断为首尾", rawResultEdges == [TranscriptSpan(start: 0, end: 10), TranscriptSpan(start: 50, end: 60)], "\(rawResultEdges)")
let rawResultAudit = TranscriptAuditor.audit(
    audioDuration: 60,
    activity: [TranscriptSpan(start: 0, end: 60)],
    recognized: rawResultEdges
)
check("60 秒 result 拆四句前截断能检出中间缺口", rawResultAudit.completeness == .partial && (rawResultAudit.gaps.contains { $0.start > 10 && $0.end < 50 }), "\(rawResultAudit.gaps)")

// N04：活动为空但出字 → unverified；若同时有失败窗口则优先 partial 并保留缺口
let unverifiedWithFailed = TranscriptAuditor.audit(
    audioDuration: 100,
    activity: [],
    recognized: [TranscriptSpan(start: 0, end: 5)],
    failedRanges: [TranscriptSpan(start: 30, end: 60)]
)
check("无活动出字且有失败窗 → 部分并保留缺口", unverifiedWithFailed.completeness == .partial && unverifiedWithFailed.gaps.count == 1, "\(unverifiedWithFailed.completeness) gaps=\(unverifiedWithFailed.gaps)")
let unverifiedNoFailed = TranscriptAuditor.audit(
    audioDuration: 100,
    activity: [],
    recognized: [TranscriptSpan(start: 0, end: 5)]
)
check("无活动出字且无失败窗 → 未核对", unverifiedNoFailed.completeness == .unverified, "\(unverifiedNoFailed.completeness)")

// N05：历史补转的确认语句不得激活旧待确认事项，也不得回退它的 updatedAt
let historicalPending = legacyCommitment("要不周五发报价给小李", status: .needsConfirmation, at: makeDate(2026, 12, 15, 11, 0))
let pendingSnapshot = LedgerSnapshot(
    commitments: [historicalPending],
    utterances: [Utterance(segmentFile: "seg-old-pending.m4a", offsetInSegment: 0, duration: 2,
                           recordedAt: makeDate(2026, 12, 15, 11, 0), speaker: .me,
                           text: "要不周五发报价给小李？")],
    generatedAt: makeDate(2026, 12, 15, 11, 0)
)
var confirmLedger = CommitmentLedger(snapshot: pendingSnapshot)
let pendingBeforeConfirm = confirmLedger.commitments.first
_ = confirmLedger.ingest(utterance("好", at: makeDate(2026, 12, 15, 9, 0), file: "seg-past-confirm.m4a"))
check("09:00 的「好」不激活旧待确认条目",
      confirmLedger.commitments.first?.status == .needsConfirmation
        && confirmLedger.commitments.first?.updatedAt == pendingBeforeConfirm?.updatedAt,
      "status=\(confirmLedger.commitments.first?.status.rawValue ?? "nil")")
check("旧待确认不进入活动列表", confirmLedger.myOpen.isEmpty)
check("旧待确认只留在历史归档里", confirmLedger.historicalPending.count == 1)

// 第三轮审查整改回归
print()
print("第三轮审查整改回归：")

// R06：有文字但没有任何有效时间区间 → 未核对，不能判静默
let textWithoutSpans = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [],
    recognized: [],
    hasRecognizedText: true
)
check("有文字但没有有效时间区间 → 未核对而非静默",
      textWithoutSpans.completeness == .unverified && !textWithoutSpans.isComplete,
      "\(textWithoutSpans.completeness)")
let textNoSpanWithFailure = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [],
    recognized: [],
    failedRanges: [TranscriptSpan(start: 10, end: 20)],
    hasRecognizedText: true
)
check("有文字无有效时间且有失败窗 → 部分并保留缺口",
      textNoSpanWithFailure.completeness == .partial && textNoSpanWithFailure.gaps.count == 1,
      "\(textNoSpanWithFailure.completeness) gaps=\(textNoSpanWithFailure.gaps)")
// R06：空文字的时间区间不能算已识别覆盖
let emptyTextWithSpan = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [],
    recognized: [TranscriptSpan(start: 0, end: 10)],
    hasRecognizedText: false
)
check("空文字的时间区间不算覆盖 → 静默",
      emptyTextWithSpan.completeness == .silent && emptyTextWithSpan.speechCoverage == 0,
      "\(emptyTextWithSpan.completeness) coverage=\(emptyTextWithSpan.speechCoverage)")
let emptyTextWithActive = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [TranscriptSpan(start: 0, end: 10)],
    recognized: [TranscriptSpan(start: 0, end: 10)],
    hasRecognizedText: false
)
check("空文字有活动有区间 → 不能声称完整",
      emptyTextWithActive.completeness == .partial && emptyTextWithActive.gaps.contains { $0.duration >= 9 },
      "\(emptyTextWithActive.completeness) gaps=\(emptyTextWithActive.gaps)")

// R02：一句多任务拆出的派生子句按字数分摊时间，不再整段继承
var clauseLedger = CommitmentLedger()
let dualUtterance = Utterance(
    segmentFile: "seg-dual.m4a",
    offsetInSegment: 5,
    duration: 10,
    recordedAt: makeDate(2026, 12, 15, 9, 0),
    speaker: .me,
    text: "我把报价发给你，然后准备会议。"
)
_ = clauseLedger.ingest(dualUtterance)
let derivedClauses = clauseLedger.utterances.filter { $0.id != dualUtterance.id }
if derivedClauses.count == 2 {
    let firstClause = derivedClauses[0]
    let secondClause = derivedClauses[1]
    check("派生子句按字数分摊时长（不继承整段）",
          firstClause.duration < 10 && secondClause.duration < 10,
          "\(firstClause.duration) / \(secondClause.duration)")
    check("第二条派生子句落在整段的后半段",
          secondClause.offsetInSegment > firstClause.offsetInSegment + firstClause.duration - 0.01,
          "\(firstClause.offsetInSegment)+\(firstClause.duration) vs \(secondClause.offsetInSegment)")
} else {
    check("一句两件事拆出两条派生子句", false, "实际 \(derivedClauses.count) 条")
}

// R02：旧账本里同段同偏移的派生子句，读盘时按字数分摊回真实区间
let legacyParent = Utterance(
    segmentFile: "seg-old.m4a",
    offsetInSegment: 0,
    duration: 60,
    recordedAt: makeDate(2026, 12, 15, 9, 0),
    speaker: .me,
    text: "发报价。准备会议。"
)
let legacyChild = Utterance(
    segmentFile: "seg-old.m4a",
    offsetInSegment: 0,
    duration: 60,
    recordedAt: makeDate(2026, 12, 15, 9, 0),
    speaker: .me,
    text: "准备会议。"
)
let legacyLedgerSnapshot = LedgerSnapshot(
    commitments: [],
    utterances: [legacyParent, legacyChild],
    generatedAt: makeDate(2026, 12, 15, 9, 0)
)
let migratedLedger = CommitmentLedger(snapshot: legacyLedgerSnapshot)
let migratedChild = migratedLedger.utterances.first { $0.id == legacyChild.id }
check("旧账本派生子句读盘后不再占据整段 60 秒",
      migratedChild.map { $0.offsetInSegment > 1 && $0.duration < 60 } ?? false,
      migratedChild.map { "offset=\($0.offsetInSegment) duration=\($0.duration)" } ?? "nil")

// R08：容差内更早的修订原话不能把 updatedAt 写回更早时间
var monotonicLedger = CommitmentLedger()
let baseTime = makeDate(2026, 12, 15, 9, 0)
_ = monotonicLedger.ingest(utterance("我周五前把报价发给小李", at: baseTime))
_ = monotonicLedger.ingest(utterance("改到下周一吧", at: baseTime.addingTimeInterval(10), file: "seg-m2.m4a"))
_ = monotonicLedger.ingest(utterance("改到下周三吧", at: baseTime.addingTimeInterval(9.8), file: "seg-m3.m4a"))
check("容差内更早原话不让 updatedAt 回退",
      monotonicLedger.commitments.first?.updatedAt == baseTime.addingTimeInterval(10)
        && monotonicLedger.commitments.first?.rescheduleCount == 2,
      "updatedAt=\(monotonicLedger.commitments.first?.updatedAt.timeIntervalSince1970 ?? 0) reschedules=\(monotonicLedger.commitments.first?.rescheduleCount ?? -1)")

// R03：修订里新增否定词不能被当成包含重复丢掉
let negatedMerge = TranscriptMerge.merge(
    primary: sentences([("参加会议。", 10, 2)]),
    supplement: sentences([("我不参加会议。", 10, 2)])
)
check("合并保留带否定词的新稿",
      negatedMerge.contains { $0.text == "我不参加会议。" },
      negatedMerge.map(\.text).joined(separator: " | "))
// 反向：主稿是否定、补转是较短肯定句时，也不能丢掉较短的新修订
let reverseNegationMerge = TranscriptMerge.merge(
    primary: sentences([("我不参加会议。", 10, 2)]),
    supplement: sentences([("参加会议。", 10, 2)])
)
check("包含关系反向也保留两条修订",
      reverseNegationMerge.count == 2 && reverseNegationMerge.contains { $0.text == "参加会议。" },
      reverseNegationMerge.map(\.text).joined(separator: " | "))

// F04：有文字但有效识别区间为零，活动只有 0.5s（小于 minGap 0.60）也不能判完整
let shortZeroCoverage = TranscriptAuditor.audit(
    audioDuration: 30,
    activity: [TranscriptSpan(start: 1.0, end: 1.5)],
    recognized: [],
    hasRecognizedText: true
)
check("短活动零覆盖不得判完整",
      shortZeroCoverage.completeness == .partial && shortZeroCoverage.gaps.count == 1,
      "\(shortZeroCoverage.completeness) gaps=\(shortZeroCoverage.gaps)")

// F06：规范化不能吞掉小数点、正负号、百分号
check("规范化保留数字语义", TranscriptMerge.normalized("报价1.5万元") != TranscriptMerge.normalized("报价15万元")
      && TranscriptMerge.normalized("温度-5度") != TranscriptMerge.normalized("温度5度")
      && TranscriptMerge.normalized("增长10%") != TranscriptMerge.normalized("增长10"))

// R02：连接词占用的时间不能被丢掉，两段子句应按原文位置覆盖整段
var connectorLedger = CommitmentLedger()
let connectorUtterance = Utterance(
    segmentFile: "seg-conn.m4a",
    offsetInSegment: 0,
    duration: 10,
    recordedAt: makeDate(2026, 12, 15, 9, 0),
    speaker: .me,
    text: "我把报价发给你，然后准备会议。"
)
_ = connectorLedger.ingest(connectorUtterance)
let connectorClauses = connectorLedger.utterances.filter { $0.id != connectorUtterance.id }
if let firstC = connectorClauses.first, let lastC = connectorClauses.last {
    check("子句按原文位置分摊、连接词时间不丢失",
          abs((lastC.offsetInSegment + lastC.duration) - 10) < 0.05
            && lastC.offsetInSegment > firstC.offsetInSegment + firstC.duration,
          "first=\(firstC.offsetInSegment)+\(firstC.duration) last=\(lastC.offsetInSegment)+\(lastC.duration)")
} else {
    check("子句按原文位置分摊、连接词时间不丢失", false, "子句数 \(connectorClauses.count)")
}

print()
print("---------------------------------------------")
print("「只记答应的事」验收（P / N / M / R-A / C / U）：")

// 独立用例：每条从空账本开始
func freshLedger() -> CommitmentLedger { CommitmentLedger() }

// MARK: P 正例
let positiveCases: [(String, String, Int)] = [
    ("P01", "我周五前把报价发给小李", 1),
    ("P02", "我把合同整理一下", 1),
    ("P03", "好，我明天把方案发给你", 1),
    ("P04", "行，这件事我来处理", 1),
    ("P05", "放心，报价我负责", 1),
    ("P06", "我明天帮你整理报价", 1),
    ("P07", "提醒我明天下午三点开会", 1),
    ("P08", "记得周五交预算", 1),
    ("P09", "别忘了明天给王总回电话", 1),
    ("P10", "我明天整理合同，然后周五发报价", 2),
    ("P11", "我明天整理合同然后周五发报价", 2),
    ("P12", "我明天整理合同，另外你帮我问客户", 1),
    ("P13", "没问题，我明天交报告", 1),
    ("P14", "我把报价发给你，然后准备会议", 2)
]
for (id, text, expectedCount) in positiveCases {
    var ledger = freshLedger()
    ledger.ingest(utterance(text, at: tuesday))
    let ok = ledger.commitments.count == expectedCount
        && ledger.commitments.allSatisfy {
            $0.promisor.isMe && $0.status == .active && $0.strength == .firm
                && $0.revisions.allSatisfy { rev in rev.utteranceID.flatMap { ledger.utterance(id: $0) } != nil }
        }
        && !ledger.commitments.contains { $0.status == .needsConfirmation }
    check("\(id) \(text) → \(expectedCount) 条 active/firm", ok,
          "实际 \(ledger.commitments.count) 条：\(ledger.commitments.map { "\($0.action)|\($0.status.rawValue)|\($0.strength.rawValue)" })")
}

var p01 = freshLedger()
p01.ingest(utterance("我周五前把报价发给小李", at: tuesday))
check("P01 相关人是小李且有日期", p01.commitments.first?.promisee == "小李" && p01.commitments.first?.due != nil,
      "\(p01.commitments.first?.promisee ?? "nil") / \(show(p01.commitments.first?.due))")
check("P01 能通过 utteranceID 找回原话",
      p01.commitments.first?.revisions.first?.utteranceID.flatMap { p01.utterance(id: $0) }?.text == "我周五前把报价发给小李")
var p07 = freshLedger()
p07.ingest(utterance("提醒我明天下午三点开会", at: tuesday))
check("P07 自我提醒时间正确", show(p07.commitments.first?.due) == "2026-11-18 15:00", show(p07.commitments.first?.due))
var p10 = freshLedger()
p10.ingest(utterance("我明天整理合同，然后周五发报价", at: tuesday))
check("P10 两条子句各自落到不同日期",
      p10.commitments.count == 2 && p10.commitments[0].due != p10.commitments[1].due,
      p10.commitments.map { "\($0.action)@\(show($0.due))" }.joined(separator: " / "))

// MARK: N 反例
let negativeCases: [(String, String)] = [
    ("N01", "哈喽，你能听到我吗？"),
    ("N02", "今天的天气真不错"),
    ("N03", "要不周五发？"),
    ("N04", "要不周五发"),
    ("N05", "我明天发报价可以吗"),
    ("N06", "你什么时候发合同"),
    ("N07", "我可以帮你整理方案"),
    ("N08", "我尽量明天发"),
    ("N09", "看情况我周五交"),
    ("N10", "我没说周五发"),
    ("N11", "我不答应这件事"),
    ("N12", "如果我明天发报价"),
    ("N13", "小李说他明天交合同"),
    ("N14", "他说我明天发报价"),
    ("N15", "老板让我周五交报告"),
    ("N16", "你有空帮我看一下吗？"),
    ("N17", "你明天把报价发给我"),
    ("N18", "麻烦你整理一下合同"),
    ("N19", "报价我已经发了"),
    ("N20", "好"),
    ("N21", "收到"),
    ("N22", "提醒我一下要"),
    ("N23", "我明天"),
    ("N24", "明天发报价"),
    ("N25", "要不改到下周一？"),
    ("N26", "我明天整理报价")
]
for (id, text) in negativeCases {
    var ledger = freshLedger()
    // N26 用真实路径对应的 .me 再测一次（不依赖对方身份）
    ledger.ingest(utterance(text, at: tuesday, speaker: id == "N26" ? .other(name: "小李") : .me))
    check("\(id) \(text) → 不创建承诺、保留原话",
          ledger.commitments.isEmpty && !ledger.utterances.isEmpty,
          "承诺 \(ledger.commitments.count) 条：\(ledger.commitments.map(\.action))")
}
var n16me = freshLedger()
n16me.ingest(utterance("你有空帮我看一下吗？", at: tuesday, speaker: .me))
check("N16 以 .me 再测仍不创建", n16me.commitments.isEmpty && n16me.utterances.count == 1)

// MARK: M 合并与改期
var m01 = freshLedger()
let m01First = utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0), file: "m01a.m4a")
m01.ingest(m01First)
let m01ID = m01.commitments.first?.id
let m01Second = utterance("改到下周一吧", at: makeDate(2026, 11, 17, 9, 5), file: "m01b.m4a")
let m01Outcome = m01.ingest(m01Second)
if case .dueUpdated(let id, _, let to) = m01Outcome {
    check("M01 同 UUID、5 分钟后改期生效", id == m01ID && m01.commitments.first?.due == to && m01.commitments.first?.rescheduleCount == 1
          && m01.commitments.count == 1, "\(m01Outcome)")
} else {
    check("M01 5 分钟后改期生效", false, "\(m01Outcome)")
}

var m02 = freshLedger()
m02.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0)))
let m02Before = m02.commitments.first?.due
let m02Outcome = m02.ingest(utterance("要不改到下周一", at: makeDate(2026, 11, 17, 9, 5), file: "m02b.m4a"))
if case .ignored = m02Outcome {
    check("M02「要不改到下周一」不改期", m02.commitments.first?.due == m02Before && m02.commitments.count == 1)
} else {
    check("M02「要不改到下周一」不改期", false, "\(m02Outcome)")
}

var m03 = freshLedger()
let m03Outcome = m03.ingest(utterance("改到周一", at: makeDate(2026, 11, 17, 9, 0)))
if case .ignored = m03Outcome {
    check("M03 空账本「改到周一」不创建", m03.commitments.isEmpty)
} else { check("M03 空账本不创建", false, "\(m03Outcome)") }

var m04 = freshLedger()
m04.ingest(utterance("我把合同整理一下", at: makeDate(2026, 11, 17, 9, 0), file: "m04a.m4a"))
m04.ingest(utterance("我给王总回个电话", at: makeDate(2026, 11, 17, 9, 2), file: "m04b.m4a"))
let m04Before = m04.commitments.map(\.due)
m04.ingest(utterance("改到周一", at: makeDate(2026, 11, 17, 9, 3), file: "m04c.m4a"))
check("M04 两个近期事项「改到周一」不猜测目标",
      m04.commitments.map(\.due) == m04Before && m04.commitments.count == 2,
      m04.commitments.map { "\($0.action)@\(show($0.due))" }.joined(separator: " / "))

var m05 = freshLedger()
m05.ingest(utterance("我把合同整理一下", at: makeDate(2026, 11, 17, 9, 0), file: "m05a.m4a"))
m05.ingest(utterance("我把报价发给小李", at: makeDate(2026, 11, 17, 9, 1), file: "m05b.m4a"))
let m05QuoteDue = m05.commitments.last?.due
m05.ingest(utterance("合同整理改到周四吧", at: makeDate(2026, 11, 17, 9, 2), file: "m05c.m4a"))
check("M05 合同/报价两事项只更新合同",
      m05.commitments.count == 2
        && m05.commitments.first?.due != nil
        && m05.commitments.last?.due == m05QuoteDue,
      m05.commitments.map { "\($0.action)@\(show($0.due))" }.joined(separator: " / "))

var m06 = freshLedger()
m06.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 11, 17, 9, 0)))
m06.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 11, 17, 9, 1), file: "m06b.m4a"))
check("M06 连续重复同一承诺只 1 条、原话 2 句", m06.commitments.count == 1 && m06.utterances.count == 2,
      "\(m06.commitments.count) 条 / \(m06.utterances.count) 句")

var m07 = freshLedger()
m07.ingest(utterance("要不周五发", at: makeDate(2026, 11, 17, 9, 0)))
m07.ingest(utterance("好", at: makeDate(2026, 11, 17, 9, 1), file: "m07b.m4a"))
check("M07 要不周五发 → 好 = 0 条", m07.commitments.isEmpty, "实际 \(m07.commitments.count)")

var m08 = freshLedger()
m08.ingest(utterance("你帮我发报价吗", at: makeDate(2026, 11, 17, 9, 0)))
m08.ingest(utterance("好，我周五发报价", at: makeDate(2026, 11, 17, 9, 1), file: "m08b.m4a"))
check("M08 对方请求后明确承担创建 1 条", m08.commitments.count == 1 && m08.commitments.first?.status == .active,
      "实际 \(m08.commitments.map(\.action))")

var m09SnapshotCommitments = [legacyCommitment("把报价发给小李", status: .needsConfirmation, at: makeDate(2026, 11, 16, 9, 0))]
var m09 = CommitmentLedger(snapshot: LedgerSnapshot(commitments: m09SnapshotCommitments, utterances: [], generatedAt: makeDate(2026, 11, 16, 9, 0)))
let m09Outcome = m09.ingest(utterance("我明天把报价发给小李", at: makeDate(2026, 11, 17, 9, 0)))
if case .created = m09Outcome {
    check("M09 旧本人待确认不阻挡明确答应，新建有效承诺",
          m09.commitments.filter { $0.status == .active }.count == 1
            && m09.commitments.filter { $0.status == .needsConfirmation }.count == 1)
} else { check("M09 新建有效承诺", false, "\(m09Outcome)") }

var m10 = freshLedger()
m10.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0)))
if let firstID = m10.commitments.first?.id {
    m10.setStatus(firstID, to: .done, at: makeDate(2026, 11, 17, 9, 30))
}
let m10Outcome = m10.ingest(utterance("我明天发报价", at: makeDate(2026, 11, 17, 10, 0), file: "m10b.m4a"))
if case .created = m10Outcome {
    check("M10 已完成事项可再次明确承担", m10.commitments.count == 2 && m10.myOpen.count == 1)
} else { check("M10 已完成事项可再次承担", false, "\(m10Outcome)") }

var m11 = freshLedger()
m11.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0)))
m11.ingest(utterance("改到下周一吧", at: makeDate(2026, 11, 17, 9, 5), file: "m11b.m4a"))
let m11Due = m11.commitments.first?.due
m11.ingest(utterance("改到下周一吧", at: makeDate(2026, 11, 17, 9, 10), file: "m11c.m4a"))
check("M11 同一日期再次改到原日期不增加改期次数",
      m11.commitments.first?.due == m11Due && m11.commitments.first?.rescheduleCount == 1,
      "due=\(show(m11.commitments.first?.due)) count=\(m11.commitments.first?.rescheduleCount ?? -1)")

// MARK: R-A 修订与历史乱序（共享层可验部分）
var ra01 = freshLedger()
let ra01Chat = ra01.ingest(utterance("今天的天气真不错", at: makeDate(2026, 11, 17, 9, 0), file: "ra01.m4a"))
let ra01Promise = ra01.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 11, 17, 9, 1), file: "ra01.m4a"))
check("R-A01 闲聊后新增明确承诺只建一条",
      ra01.commitments.count == 1 && { if case .ignored = ra01Chat { return true }; return false }()
        && { if case .created = ra01Promise { return true }; return false }())

var ra02 = freshLedger()
ra02.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0), file: "ra02.m4a"))
ra02.ingest(utterance("我没说周五发", at: makeDate(2026, 11, 17, 9, 1), file: "ra02.m4a"))
check("R-A02 否定修订不新增承诺，旧结论保留待完整稿对账",
      ra02.commitments.count == 1 && ra02.commitments.first?.status == .active)

check("R-A03 语义键保留问号，问句与陈述不同",
      ExtractionRecord.semanticKey(for: "我明天发报价？") == "我明天发报价？"
        && ExtractionRecord.semanticKey(for: "我明天发报价") == "我明天发报价")

check("R-A04 缺句的部分稿不作为撤销依据（门控与对账只接受完整稿）",
      TranscriptRevisionGate.decide(incoming: 2, recorded: 1, processed: true) == .applyRevision)

var ra05 = freshLedger()
ra05.ingest(utterance("我明天发报价", at: makeDate(2026, 11, 17, 9, 0), file: "ra05.m4a"))
let ra05OriginalID = ra05.commitments.first!.id
let ra05Wrong = utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 5), file: "ra05.m4a")
ra05.ingest(ra05Wrong)
let ra05WrongID = ra05.commitments.last!.id
let ra05CorrectDue = ra05.commitments.last!.due
let fixed = ra05.correctDue(of: ra05OriginalID, to: ra05CorrectDue, at: makeDate(2026, 11, 17, 9, 6),
                            utteranceID: ra05.utterances.last!.id, replacing: ra05WrongID)
check("R-A05 完整稿纠正日期：保留原 UUID、更新日期且删除误建条目",
      fixed && ra05.commitments.count == 1 && ra05.commitments.first?.id == ra05OriginalID
        && ra05.commitments.first?.due == ra05CorrectDue && ra05.commitments.first?.rescheduleCount == 0)

check("R-A06 rev2 已应用后再收到 rev1 跳过",
      TranscriptRevisionGate.decide(incoming: 1, recorded: 2, processed: true) == .skipSameOrOlder)
check("R-A07 同版本重复发送跳过",
      TranscriptRevisionGate.decide(incoming: 2, recorded: 2, processed: true) == .skipSameOrOlder)

// 用户移除后（dropped）来源不再恢复：drop 后再次收到同一来源的明确原话不自动重开
var ra08 = freshLedger()
ra08.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0), file: "ra08.m4a"))
let ra08ID = ra08.commitments.first!.id
ra08.setStatus(ra08ID, to: .dropped)
ra08.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 1), file: "ra08.m4a"))
check("R-A08 用户移除后同来源重转不恢复旧条目",
      ra08.commitments.first?.status == .dropped && ra08.commitments.count == 1)

var ra09 = freshLedger()
ra09.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0), file: "ra09.m4a"))
let ra09ID = ra09.commitments.first!.id
ra09.setStatus(ra09ID, to: .done)
ra09.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 1), file: "ra09.m4a"))
check("R-A09 用户完成后历史修订不重新打开", ra09.commitments.first?.status == .done)

// H06：09:00 改期不改 11:00 才创建的承诺（保留）
check("R-A10 历史改期早于创建时间不生效", {
    var l = freshLedger()
    _ = l.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 12, 15, 11, 0)))
    let o = l.ingest(utterance("改到下周一吧", at: makeDate(2026, 12, 15, 9, 0), file: "ra10.m4a"))
    if case .ignored = o { return l.commitments.count == 1 }
    return false
}())

var ra11 = freshLedger()
ra11.ingest(utterance("我周五发报价", at: makeDate(2026, 12, 15, 9, 0)))
ra11.ingest(utterance("改到下周一吧", at: makeDate(2026, 12, 15, 9, 10), file: "ra11b.m4a"))
let ra11Due = ra11.commitments.first?.due
ra11.ingest(utterance("改到下周三吧", at: makeDate(2026, 12, 15, 9, 5), file: "ra11c.m4a"))
check("R-A11 更早的历史改期不回退已生效的新日期",
      ra11.commitments.first?.due == ra11Due && ra11Due != nil)

var ra12 = freshLedger()
ra12.ingest(utterance("我把报价发给你，然后准备会议", at: makeDate(2026, 12, 15, 9, 0)))
check("R-A12 多事项原话拆出 2 条且各有时间区间",
      ra12.commitments.count == 2
        && ra12.commitments.allSatisfy { c in
            c.revisions.first?.utteranceID.flatMap { ra12.utterance(id: $0) }?.duration ?? 0 < 10
        },
      ra12.commitments.map { "\($0.action)" }.joined(separator: " / "))

var ra13 = freshLedger()
ra13.ingest(utterance("我周五发报价", at: makeDate(2026, 12, 15, 9, 0), file: "ra13a.m4a"))
let ra13ID = ra13.commitments.first?.id
ra13.ingest(utterance("我周五发报价", at: makeDate(2026, 12, 15, 9, 1), file: "ra13b.m4a"))
check("R-A13 多条证据去重后仅 1 条承诺", ra13.commitments.count == 1 && ra13.commitments.first?.id == ra13ID)

// R-A14（写盘失败整体回滚、零推送）与 R-A15（静音稿落盘后重启重发幂等）
// 已在 `Tests/watch/main.swift` 用真实 WatchLedger + 注入目录/链路验证（FIX10 / FIX11）。

// MARK: C 旧数据与协议兼容
let oldSnapshotJSON = """
{"commitments":[],"utterances":[],"generatedAt":1797300000000,"pendingSegments":2}
"""
let decodedOldSnapshot = try? LinkPayload.decoder.decode(LedgerSnapshot.self, from: Data(oldSnapshotJSON.utf8))
check("C01/C09 旧快照缺新字段可正常解码",
      decodedOldSnapshot?.pendingSegments == 2 && decodedOldSnapshot?.extractionPolicyVersion == nil
        && decodedOldSnapshot?.ledgerSequence == nil)
let newSnapshot = LedgerSnapshot(commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: 100),
                                pendingSegments: 1, extractionPolicyVersion: 1, ledgerSequence: 7)
let roundtripSnapshot = LinkPayload.pack(newSnapshot).flatMap { LinkPayload.unpack($0, as: LedgerSnapshot.self) }
check("C09 新快照字段可往返编解码",
      roundtripSnapshot?.extractionPolicyVersion == 1 && roundtripSnapshot?.ledgerSequence == 7
        && roundtripSnapshot?.pendingSegments == 1)

let legacyPendingSnapshot = LedgerSnapshot(
    commitments: [
        legacyCommitment("待确认的本人事项", status: .needsConfirmation, at: makeDate(2026, 11, 17, 9, 0)),
        legacyCommitment("对方请求事项", status: .needsConfirmation, promisor: .other(name: "小李"), at: makeDate(2026, 11, 17, 9, 1)),
        legacyCommitment("旧人工确认的有效事项", status: .active, at: makeDate(2026, 11, 17, 9, 2)),
        legacyCommitment("已移除事项", status: .dropped, at: makeDate(2026, 11, 17, 9, 3))
    ],
    utterances: [],
    generatedAt: makeDate(2026, 11, 17, 10, 0)
)
let migrated = CommitmentLedger(snapshot: legacyPendingSnapshot)
check("C03 旧本人待确认不进入活动列表", !migrated.myOpen.contains { $0.status == .needsConfirmation })
check("C04 旧对方请求不进入活动列表", !migrated.myOpen.contains { !$0.promisor.isMe })
check("C05 旧人工确认的有效承诺不丢失", migrated.myOpen.contains { $0.action == "旧人工确认的有效事项" })
let legacyReview = WeeklyReview.compute(commitments: legacyPendingSnapshot.commitments, weekOf: tuesday, calendar: cal)
check("C06 旧待确认不计入周复盘", legacyReview.metrics.created == 1, "实际 \(legacyReview.metrics.created)")

let confirmCommandJSON = """
{"action":"confirm","commitmentID":"11111111-1111-1111-1111-111111111111","at":1797300000000}
"""
let decodedConfirm = try? LinkPayload.decoder.decode(LinkCommand.self, from: Data(confirmCommandJSON.utf8))
check("C07 旧 .confirm 指令可以解码（手表端拒绝执行）",
      decodedConfirm?.action == .confirm && decodedConfirm?.expectedUpdatedAt == nil)
let dropCommandJSON = """
{"action":"drop","commitmentID":"11111111-1111-1111-1111-111111111111","at":1797300000000,"expectedUpdatedAt":1797300001000}
"""
let decodedDrop = try? LinkPayload.decoder.decode(LinkCommand.self, from: Data(dropCommandJSON.utf8))
check("C09 新指令可选字段缺失/存在都能解码",
      decodedDrop?.action == .drop && decodedDrop?.expectedUpdatedAt != nil && decodedDrop?.commandID == nil)

var c08 = freshLedger()
c08.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0)))
let c08ID = c08.commitments.first!.id
c08.setStatus(c08ID, to: .done)
check("C08 已完成不被旧 .complete 再次改写", !c08.setStatus(c08ID, to: .done) && c08.commitments.first?.status == .done)
var c08b = freshLedger()
c08b.ingest(utterance("我周五发报价", at: makeDate(2026, 11, 17, 9, 0)))
let c08bID = c08b.commitments.first!.id
c08b.setStatus(c08bID, to: .dropped)
check("C08 已移除不被旧 .drop/.complete 改写",
      !c08b.setStatus(c08bID, to: .done) && !c08b.setStatus(c08bID, to: .dropped)
        && c08b.commitments.first?.status == .dropped)

let baselineInput = ReminderSyncInput(status: .active, promisorIsMe: true, hasMapping: false, userDeleted: false,
                                      baseline: true, isHistoricalBaseline: false, lastFingerprint: nil,
                                      newFingerprint: "fp")
check("C10 恢复旧账本/首次快照只建基线，不批量导出历史提醒", ReminderSyncPolicy.plan(baselineInput) == .none)

check("C12 重复/乱序快照不倒退手机状态",
      SnapshotSequencePolicy.shouldApply(incomingSequence: 2, incomingGeneratedAt: Date(timeIntervalSince1970: 20),
                                         lastSequence: 1, lastGeneratedAt: Date(timeIntervalSince1970: 10))
        && !SnapshotSequencePolicy.shouldApply(incomingSequence: 1, incomingGeneratedAt: Date(timeIntervalSince1970: 30),
                                               lastSequence: 2, lastGeneratedAt: Date(timeIntervalSince1970: 20))
        && !SnapshotSequencePolicy.shouldApply(incomingSequence: 2, incomingGeneratedAt: Date(timeIntervalSince1970: 20),
                                               lastSequence: 2, lastGeneratedAt: Date(timeIntervalSince1970: 20))
        && !SnapshotSequencePolicy.shouldApply(incomingSequence: nil, incomingGeneratedAt: Date(timeIntervalSince1970: 10),
                                               lastSequence: nil, lastGeneratedAt: Date(timeIntervalSince1970: 10)))

// MARK: U 提醒事项自动同步规则
let dueA = makeDate(2026, 11, 20, 18, 0)
let dueB = makeDate(2026, 11, 23, 18, 0)
let fpA = ReminderSyncPolicy.fingerprint(title: "把报价发给小李", due: dueA)
let fpB = ReminderSyncPolicy.fingerprint(title: "把报价发给小李", due: dueB)
var syncInput = ReminderSyncInput(status: .active, promisorIsMe: true, hasMapping: false, userDeleted: false,
                                  baseline: false, isHistoricalBaseline: false, lastFingerprint: nil,
                                  newFingerprint: fpA)
check("U12 开启后新增本人 active 创建一次", ReminderSyncPolicy.plan(syncInput) == .create)
syncInput.hasMapping = true
syncInput.lastFingerprint = fpA
let repeatedPlans = (0..<10).map { _ in ReminderSyncPolicy.plan(syncInput) }
check("U13 同快照重复应用十次不再写入", repeatedPlans.allSatisfy { $0 == .none })
syncInput.newFingerprint = fpB
check("U14 改期只更新原提醒", ReminderSyncPolicy.plan(syncInput) == .update)
syncInput.status = .done
check("U16 用户完成后把原提醒标记完成（不新建）", ReminderSyncPolicy.plan(syncInput) == .complete)
syncInput.status = .dropped
check("U06 移除时撤销原提醒（仅本人已有映射）", ReminderSyncPolicy.plan(syncInput) == .remove)
syncInput.hasMapping = false
check("U06 没有映射的移除不操作系统提醒", ReminderSyncPolicy.plan(syncInput) == .none)
syncInput.status = .active
syncInput.hasMapping = false
syncInput.userDeleted = true
check("U16 用户已自行删除系统提醒后不再自动重建", ReminderSyncPolicy.plan(syncInput) == .none)
syncInput.userDeleted = false
syncInput.isHistoricalBaseline = true
check("U12 基线条目永久不自动写入", ReminderSyncPolicy.plan(syncInput) == .none)
syncInput.isHistoricalBaseline = false
syncInput.status = .needsConfirmation
check("U07 归档待确认永不同步提醒事项", ReminderSyncPolicy.plan(syncInput) == .none)


// MARK: FIX19 / FIX20 语义边界与空态策略

let additionalNegativeCases: [(String, String)] = [
    ("FIX19-1", "我喜欢看电影"),
    ("FIX19-2", "我想你了"),
    ("FIX19-3", "我看过合同了"),
    ("FIX19-4", "我发了报价"),
    ("FIX19-5", "王总说：我明天发报价"),
    ("FIX19-6", "老板提醒我明天交报告"),
    ("FIX19-7", "我让你明天交报告")
]
for (id, text) in additionalNegativeCases {
    var ledger = freshLedger()
    ledger.ingest(utterance(text, at: tuesday))
    check("\(id) \(text) → 普通陈述/转述/他人提醒不误记", ledger.commitments.isEmpty,
          "实际 \(ledger.commitments.map(\.action))")
}
var fix19Rewrite = freshLedger()
fix19Rewrite.ingest(utterance("我明天改一下合同", at: tuesday))
check("FIX19-8 我明天改一下合同 → 新建修改合同事项（不是改期）",
      fix19Rewrite.commitments.count == 1 && fix19Rewrite.commitments.first?.due != nil
        && fix19Rewrite.commitments.first?.action.contains("合同") == true,
      "\(fix19Rewrite.commitments.map { "\($0.action)@\(show($0.due))" })")

// 跨句主语不继承；假设/征询作用域覆盖同句所有子句（P1-02）
var scopeLedger = freshLedger()
scopeLedger.ingest(utterance("我明天整理合同。周五发报价", at: tuesday))
check("FIX19-9 跨独立句不继承主语：第二句无我 → 不新建",
      scopeLedger.commitments.count == 1 && scopeLedger.commitments.first?.action.contains("整理") == true,
      scopeLedger.commitments.map(\.action).joined(separator: " / "))
var assumeLedger = freshLedger()
assumeLedger.ingest(utterance("如果我明天有空，就把合同整理完", at: tuesday))
check("FIX19-10 假设句整个作用域忽略", assumeLedger.commitments.isEmpty,
      assumeLedger.commitments.map(\.action).joined(separator: " / "))
var askScopeLedger = freshLedger()
askScopeLedger.ingest(utterance("我明天整理合同，要不要周五发报价？", at: tuesday))
check("FIX19-11 疑问作用域不把同句另一子句当成答应", askScopeLedger.commitments.isEmpty,
      askScopeLedger.commitments.map(\.action).joined(separator: " / "))

// FIX20：不同相关人、相似事项与时间阈值边界
var partyLedger = freshLedger()
let longReport = "我周五把全国门店营业数据汇总报告发给"
partyLedger.ingest(utterance(longReport + "小李", at: tuesday))
partyLedger.ingest(utterance(longReport + "小王", at: tuesday.addingTimeInterval(30), file: "party2.m4a"))
check("FIX20-1 不同相关人不被相似动作吞掉",
      partyLedger.commitments.count == 2
        && Set(partyLedger.commitments.compactMap(\.promisee)) == Set(["小李", "小王"]),
      "\(partyLedger.commitments.map { "\($0.action)|\($0.promisee ?? "-")" })")

var boundaryLedger = freshLedger()
boundaryLedger.ingest(utterance("我周五发报价", at: makeDate(2026, 12, 15, 9, 0)))
let boundaryOriginalDue = boundaryLedger.commitments.first?.due
let boundaryOutcome = boundaryLedger.ingest(Utterance(segmentFile: "b.m4a", offsetInSegment: 0, duration: 3,
                                                      recordedAt: makeDate(2026, 12, 15, 9, 0).addingTimeInterval(599),
                                                      speaker: .me, text: "改到下周一吧"))
if case .dueUpdated = boundaryOutcome {
    check("FIX20-2 无名改期 600 秒内仍可匹配", true)
} else {
    check("FIX20-2 无名改期 600 秒内仍可匹配", false, "\(boundaryOutcome)")
}
var tooLateLedger = freshLedger()
tooLateLedger.ingest(utterance("我周五发报价", at: makeDate(2026, 12, 15, 9, 0)))
let tooLateOriginalDue = tooLateLedger.commitments.first?.due
let tooLateOutcome = tooLateLedger.ingest(Utterance(segmentFile: "b.m4a", offsetInSegment: 0, duration: 3,
                                                    recordedAt: makeDate(2026, 12, 15, 9, 0).addingTimeInterval(601),
                                                    speaker: .me, text: "改到下周一吧"))
check("FIX20-3 无名改期超过 600 秒不猜测", {
    if case .ignored = tooLateOutcome { return tooLateLedger.commitments.count == 1 && tooLateLedger.commitments.first?.due == tooLateOriginalDue }
    return false
}(), "\(tooLateOutcome)")

// 修订语义键：问号/否定/日期不被相似度掩盖（P1-03）
check("FIX20-4 语义键保留问号且区分否定与日期",
      ExtractionRecord.semanticKey(for: "我周五发报价？") == "我周五发报价？"
        && ExtractionRecord.semanticConflict("我周五发报价", "我没说周五发报价")
        && ExtractionRecord.semanticConflict("我明天发报价", "我周五发报价")
        && !ExtractionRecord.semanticConflict("我周五发报价", "我周五发报价"))

// 手机空态策略（P2-02）
check("P2-02 等待转写空态", PromiseDayEmptyStatePolicy.kind(for: PromiseDayEmptyInput(
    filterLabel: nil, memoryRangeRestricted: false, pendingAudio: 1, partialAudio: 0, completeAudio: 0, failedAudio: 0)) == .waitingTranscript)
check("P2-02 部分转写空态", PromiseDayEmptyStatePolicy.kind(for: PromiseDayEmptyInput(
    filterLabel: nil, memoryRangeRestricted: false, pendingAudio: 0, partialAudio: 1, completeAudio: 0, failedAudio: 0)) == .partialTranscript)
check("P2-02 完整转写无承诺空态", PromiseDayEmptyStatePolicy.kind(for: PromiseDayEmptyInput(
    filterLabel: nil, memoryRangeRestricted: false, pendingAudio: 0, partialAudio: 0, completeAudio: 1, failedAudio: 0)) == .noPromiseFound)
check("P2-02 从未录音空态", PromiseDayEmptyStatePolicy.kind(for: PromiseDayEmptyInput(
    filterLabel: nil, memoryRangeRestricted: false, pendingAudio: 0, partialAudio: 0, completeAudio: 0, failedAudio: 0)) == .noRecording)
check("P2-02 文案区分", PromiseDayEmptyStatePolicy.title(for: .waitingTranscript) == "等待转写"
      && PromiseDayEmptyStatePolicy.title(for: .partialTranscript) == "已收到部分转写"
      && PromiseDayEmptyStatePolicy.title(for: .noPromiseFound) == "这段没有发现明确承诺"
      && PromiseDayEmptyStatePolicy.detail(for: .noPromiseFound) == "录音和原话已保留。")

// 手机快照入口纯决策（P1-07：持久化游标、换表重置、指令回执）
let gateLedgerID = UUID()
let gateOtherLedgerID = UUID()
let gatePendingID = UUID()
let gateCmdID = UUID()
let gatePending = SnapshotApplyGate.PendingCommand(
    commandID: gateCmdID, commitmentID: UUID(),
    expectedUpdatedAt: Date(timeIntervalSince1970: 100), sentAt: Date(timeIntervalSince1970: 100)
)
let gateBaseSnapshot = LedgerSnapshot(
    commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: 200),
    pendingSegments: 0, extractionPolicyVersion: 1, ledgerSequence: 5, ledgerID: gateLedgerID
)
let gateCursor = SnapshotCursor(lastSequence: 4, lastGeneratedAt: Date(timeIntervalSince1970: 150), lastLedgerID: gateLedgerID)
check("P1-07 高序号快照可应用",
      SnapshotApplyGate.decide(snapshot: gateBaseSnapshot, cursor: gateCursor, pending: [gatePending]) == .applyBusiness(ledgerChanged: false))
check("P1-07 同序号重复快照被忽略",
      SnapshotApplyGate.decide(snapshot: gateBaseSnapshot, cursor: SnapshotCursor(lastSequence: 5, lastGeneratedAt: Date(timeIntervalSince1970: 200), lastLedgerID: gateLedgerID), pending: []) == .ignore)
check("P1-07 重启后持久化的旧序号仍拒绝乱序回退",
      SnapshotApplyGate.decide(snapshot: gateBaseSnapshot, cursor: SnapshotCursor(lastSequence: 6, lastGeneratedAt: Date(timeIntervalSince1970: 300), lastLedgerID: gateLedgerID), pending: []) == .ignore)
let ackSnapshot = LedgerSnapshot(
    commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: 200),
    pendingSegments: 0, extractionPolicyVersion: 1, ledgerSequence: 5, ledgerID: gateLedgerID,
    acknowledgedCommandID: gateCmdID
)
check("P1-07 同序号指令回执只消费回执且不重置普通游标",
      SnapshotApplyGate.decide(snapshot: ackSnapshot, cursor: SnapshotCursor(lastSequence: 5, lastGeneratedAt: Date(timeIntervalSince1970: 200), lastLedgerID: gateLedgerID), pending: [gatePending]) == .applyReceiptOnly)
let unrelatedAck = LedgerSnapshot(
    commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: 200),
    pendingSegments: 0, extractionPolicyVersion: 1, ledgerSequence: 5, ledgerID: gateLedgerID,
    acknowledgedCommandID: UUID()
)
check("P1-07 无关回执不绕过序号保护",
      SnapshotApplyGate.decide(snapshot: unrelatedAck, cursor: SnapshotCursor(lastSequence: 5, lastGeneratedAt: Date(timeIntervalSince1970: 200), lastLedgerID: gateLedgerID), pending: [gatePending]) == .ignore)
let changedLedgerSnapshot = LedgerSnapshot(
    commitments: [], utterances: [], generatedAt: Date(timeIntervalSince1970: 100),
    pendingSegments: 0, extractionPolicyVersion: 1, ledgerSequence: 1, ledgerID: gateOtherLedgerID
)
check("P1-07 换表/另一本账本允许低序号应用并重置序号",
      SnapshotApplyGate.decide(snapshot: changedLedgerSnapshot, cursor: gateCursor, pending: []) == .applyBusiness(ledgerChanged: true))
let changedCursor = SnapshotApplyGate.nextCursor(after: changedLedgerSnapshot, previous: gateCursor, ledgerChanged: true)
check("P1-07 换表后新游标记录新账本与序号",
      changedCursor.lastSequence == 1 && changedCursor.lastLedgerID == gateOtherLedgerID)
let sameLedgerCursor = SnapshotApplyGate.nextCursor(after: gateBaseSnapshot, previous: gateCursor, ledgerChanged: false)
check("P1-07 同账本游标前进", sameLedgerCursor.lastSequence == 5 && sameLedgerCursor.lastGeneratedAt == gateBaseSnapshot.generatedAt)

// MARK: FIX13–FIX18 提醒事项引擎（注入替身）

@MainActor
final class FakeReminderRemote: ReminderSyncRemote {
    var authorization: ReminderSyncAuthorization = .fullAccess
    var items: [String: ReminderSyncRemoteItem] = [:]
    var createCount = 0
    var updateCount = 0
    var completeCount = 0
    var removeCount = 0
    var queryCount = 0
    var createFailure: ReminderSyncRemoteError?
    var queryFailure: ReminderSyncRemoteError?
    var onFindByMarker: (() -> Void)?
    private var nextID = 0

    func authorizationStatus() -> ReminderSyncAuthorization { authorization }

    func findByMarker(_ promiseID: UUID) async throws -> ReminderSyncRemoteItem? {
        queryCount += 1
        onFindByMarker?()
        if let queryFailure { throw queryFailure }
        return items.values.first { $0.markerID == promiseID }
    }

    func item(identifier: String) throws -> ReminderSyncRemoteItem? { items[identifier] }

    func create(promiseID: UUID, title: String, due: Date?) throws -> String {
        createCount += 1
        if let createFailure { throw createFailure }
        nextID += 1
        let id = "rem-\(nextID)"
        items[id] = ReminderSyncRemoteItem(
            identifier: id, title: title, due: due, notes: nil, isCompleted: false,
            url: ReminderSyncPolicy.markerURL(for: promiseID), markerID: promiseID, alarmSummary: ""
        )
        return id
    }

    func update(identifier: String, title: String, due: Date?) throws {
        updateCount += 1
        guard let old = items[identifier] else { throw ReminderSyncRemoteError.notFound }
        items[identifier] = ReminderSyncRemoteItem(
            identifier: identifier, title: title, due: due, notes: old.notes, isCompleted: old.isCompleted,
            url: old.url, markerID: old.markerID, alarmSummary: old.alarmSummary
        )
    }

    func markCompleted(identifier: String) throws {
        completeCount += 1
        guard let old = items[identifier] else { throw ReminderSyncRemoteError.notFound }
        items[identifier] = ReminderSyncRemoteItem(
            identifier: identifier, title: old.title, due: old.due, notes: old.notes, isCompleted: true,
            url: old.url, markerID: old.markerID, alarmSummary: old.alarmSummary
        )
    }

    func remove(identifier: String) throws {
        removeCount += 1
        guard items[identifier] != nil else { throw ReminderSyncRemoteError.notFound }
        items.removeValue(forKey: identifier)
    }
}

@MainActor
final class MemoryReminderStateStore: ReminderSyncStateStoring {
    var mappingData: Data?
    var needsBaseline: Bool?
    var ledgerID: String?
    var dropSavesRemaining = 0
    var saveCount = 0

    func load() -> ReminderSyncPersistedState {
        ReminderSyncPersistedState(mappingData: mappingData, needsBaseline: needsBaseline, ledgerID: ledgerID)
    }

    func save(mapping: [String: ReminderSyncEntry], needsBaseline: Bool, ledgerID: UUID?) {
        saveCount += 1
        if dropSavesRemaining > 0 {
            dropSavesRemaining -= 1
            return
        }
        mappingData = try? JSONEncoder().encode(mapping)
        self.needsBaseline = needsBaseline
        self.ledgerID = ledgerID?.uuidString
    }
}

final class BoolBox {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

final class CounterBox {
    var value = 0
}

@MainActor
func makeReminderEngine(
    _ remote: FakeReminderRemote,
    _ store: MemoryReminderStateStore,
    enabled: BoolBox = BoolBox(true),
    disabled: CounterBox = CounterBox()
) -> ReminderSyncEngine {
    ReminderSyncEngine(
        remote: remote,
        stateStore: store,
        isEnabled: { enabled.value },
        setDisabled: {
            enabled.value = false
            disabled.value += 1
        }
    )
}

func reminderSnapshot(_ ledger: CommitmentLedger, ledgerID: UUID?, sequence: Int = 1,
                      policy: Int? = 1, generatedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> LedgerSnapshot {
    LedgerSnapshot(
        commitments: ledger.commitments,
        utterances: ledger.utterances,
        generatedAt: generatedAt,
        pendingSegments: 0,
        extractionPolicyVersion: policy,
        ledgerSequence: sequence,
        ledgerID: ledgerID
    )
}

@MainActor
func runReminderEngineTests() async {
    let ledgerA = UUID()
    let tuesdayBase = makeDate(2026, 12, 15, 9, 0)

    func baselineLedger() -> CommitmentLedger {
        var ledger = freshLedger()
        ledger.ingest(utterance("我周五发报价", at: tuesdayBase))
        return ledger
    }

    func nextLedger(_ base: CommitmentLedger) -> (CommitmentLedger, UUID) {
        var ledger = base
        ledger.ingest(utterance("我周六交报告", at: tuesdayBase.addingTimeInterval(60), file: "next.m4a"))
        return (ledger, ledger.commitments.first { $0.action.contains("报告") }!.id)
    }

    // FIX13：换表/账本重建重启/乱序快照/旧规则手表
    do {
        let base = baselineLedger()
        let (next, newID) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let engine = makeReminderEngine(remote, store)
        let first = reminderSnapshot(base, ledgerID: ledgerA)
        _ = await engine.runPass(snapshot: first)
        check("FIX13-1 首次快照只建基线，历史承诺不导出", remote.createCount == 0 && remote.items.isEmpty)
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX13-2 基线后的新承诺创建一次", remote.createCount == 1 && remote.items.count == 1)

        // 换表/另一份账本：重置基线，不导出历史、不删旧提醒
        let otherLedgerID = UUID()
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: otherLedgerID, sequence: 1))
        check("FIX13-3 账本实例变化 → 重建基线，不批量导出也不删除",
              remote.createCount == 1 && remote.items.count == 1 && remote.removeCount == 0)

        // 模拟手机重启：同一存储重新加载引擎，不重复写入
        let restarted = makeReminderEngine(remote, store)
        let beforeCreates = remote.createCount
        _ = await restarted.runPass(snapshot: reminderSnapshot(next, ledgerID: otherLedgerID, sequence: 1))
        check("FIX13-4 重启后相同快照不重复写入", remote.createCount == beforeCreates)
        check("FIX13-5 新账本条目状态为基线、不显示待同步", restarted.status(for: newID) == nil)

        // 旧规则手表（无提取策略版本）永远不写入
        let legacyRemote = FakeReminderRemote()
        let legacyStore = MemoryReminderStateStore()
        let legacyEngine = makeReminderEngine(legacyRemote, legacyStore)
        _ = await legacyEngine.runPass(snapshot: reminderSnapshot(next, ledgerID: UUID(), sequence: 1, policy: nil))
        check("FIX13-6 旧规则手表快照零创建", legacyRemote.createCount == 0 && legacyRemote.items.isEmpty)

        // 缺 ledgerID 的旧快照零创建
        let noInstanceRemote = FakeReminderRemote()
        let noInstanceEngine = makeReminderEngine(noInstanceRemote, MemoryReminderStateStore())
        _ = await noInstanceEngine.runPass(snapshot: reminderSnapshot(next, ledgerID: nil, sequence: 1))
        check("FIX13-7 缺少账本实例的快照零创建", noInstanceRemote.createCount == 0)
    }

    // FIX14：映射丢失/解码失败/旧规则手表零创建
    do {
        let base = baselineLedger()
        let (next, _) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        let created = remote.createCount
        check("FIX14-0 对照：正常新增创建 1 条", created == 1)

        // 映射解码失败且基线标志为 false：必须退回基线，不批量导出
        store.mappingData = Data("not-json".utf8)
        store.needsBaseline = false
        store.ledgerID = ledgerA.uuidString
        let corruptedRemote = FakeReminderRemote()
        let corruptedEngine = makeReminderEngine(corruptedRemote, store)
        _ = await corruptedEngine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 3))
        check("FIX14-1 映射损坏恢复只建基线，零创建", corruptedRemote.createCount == 0)

        // 映射存在但缺少 ledgerID：无法证明属于同一账本 → 基线
        let lostStore = MemoryReminderStateStore()
        lostStore.mappingData = try? JSONEncoder().encode(["x": ReminderSyncEntry(identifier: "rem-x", lastFingerprint: "fp", state: .synced)])
        lostStore.needsBaseline = false
        lostStore.ledgerID = nil
        let lostRemote = FakeReminderRemote()
        let lostEngine = makeReminderEngine(lostRemote, lostStore)
        _ = await lostEngine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 3))
        check("FIX14-2 缺失账本实例的旧映射 → 基线，零创建", lostRemote.createCount == 0)
    }

    // FIX15：相同快照十次 + 保存后崩溃恢复只一条
    do {
        let base = baselineLedger()
        let (next, newID) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        // 模拟「系统提醒已创建、映射保存前崩溃」：下一次 save 被丢弃
        store.dropSavesRemaining = 1
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX15-1 模拟崩溃前已创建唯一系统提醒", remote.items.count == 1 && remote.createCount == 1)
        let restarted = makeReminderEngine(remote, store)
        for _ in 0..<10 {
            _ = await restarted.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        }
        check("FIX15-2 十次重复/重启后系统提醒仍只有一条且不重复创建",
              remote.items.count == 1 && remote.createCount == 1
                && restarted.status(for: newID) == "已同步",
              "items=\(remote.items.count) creates=\(remote.createCount)")
    }

    // FIX16：用户修改备注/闹钟/URL/完成状态 → 不覆盖也不删除
    func syncedSetup() async -> (FakeReminderRemote, MemoryReminderStateStore, CommitmentLedger, UUID, String) {
        let base = baselineLedger()
        let (next, newID) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        let identifier = remote.items.values.first { $0.markerID == newID }?.identifier ?? ""
        return (remote, store, next, newID, identifier)
    }

    do {
        // 备注
        let (remote, store, next, newID, id) = await syncedSetup()
        let old = remote.items[id]!
        remote.items[id] = ReminderSyncRemoteItem(identifier: id, title: old.title, due: old.due, notes: "客户电话 138xxxx",
                                                  isCompleted: false, url: old.url, markerID: old.markerID, alarmSummary: old.alarmSummary)
        var dropped = next
        dropped.setStatus(newID, to: .dropped)
        let engine = makeReminderEngine(remote, store)
        let outcome = await engine.runPass(snapshot: reminderSnapshot(dropped, ledgerID: ledgerA, sequence: 3))
        check("FIX16-1 用户加备注后不自动删除系统提醒",
              remote.items[id]?.notes == "客户电话 138xxxx" && remote.removeCount == 0
                && engine.status(for: newID) == "提醒已修改"
                && outcome.noticeUpdate?.text == "系统提醒已修改，未自动移除",
              "items=\(remote.items.count) notice=\(outcome.noticeUpdate?.text ?? "-")")
    }
    do {
        // 闹钟
        let (remote, store, next, newID, id) = await syncedSetup()
        let old = remote.items[id]!
        remote.items[id] = ReminderSyncRemoteItem(identifier: id, title: old.title, due: old.due, notes: old.notes,
                                                  isCompleted: false, url: old.url, markerID: old.markerID, alarmSummary: "rel:-900")
        var dropped = next
        dropped.setStatus(newID, to: .dropped)
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(dropped, ledgerID: ledgerA, sequence: 3))
        check("FIX16-2 用户加闹钟后不自动删除", remote.items[id] != nil && remote.removeCount == 0)
    }
    do {
        // 来源 URL
        let (remote, store, next, newID, id) = await syncedSetup()
        let old = remote.items[id]!
        remote.items[id] = ReminderSyncRemoteItem(identifier: id, title: old.title, due: old.due, notes: old.notes,
                                                  isCompleted: false, url: URL(string: "https://example.com/changed"),
                                                  markerID: old.markerID, alarmSummary: old.alarmSummary)
        var dropped = next
        dropped.setStatus(newID, to: .dropped)
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(dropped, ledgerID: ledgerA, sequence: 3))
        check("FIX16-3 用户修改来源 URL 后不自动删除", remote.items[id] != nil && remote.removeCount == 0)
    }
    do {
        // 用户自行完成 + 承诺仍 active 需改期：不覆盖用户已完成状态
        let (remote, store, next, newID, id) = await syncedSetup()
        let old = remote.items[id]!
        remote.items[id] = ReminderSyncRemoteItem(identifier: id, title: old.title, due: old.due, notes: old.notes,
                                                  isCompleted: true, url: old.url, markerID: old.markerID, alarmSummary: old.alarmSummary)
        var changed = next
        if let otherID = changed.commitments.first(where: { !$0.action.contains("报告") })?.id {
            changed.setStatus(otherID, to: .dropped)
        }
        changed.ingest(utterance("改到下周一吧", at: tuesdayBase.addingTimeInterval(120), file: "move.m4a"))
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(changed, ledgerID: ledgerA, sequence: 3))
        check("FIX16-4 用户手动完成后不覆盖、不改期覆盖系统提醒",
              remote.items[id]?.isCompleted == true && remote.updateCount == 0
                && engine.status(for: newID) == "提醒已修改",
              "status=\(engine.status(for: newID) ?? "nil") updated=\(remote.updateCount) items=\(remote.items.count) target=\(changed.commitments.map { "\($0.action)@\(show($0.due))" })")
    }

    // FIX17：异步查询期间关闭开关 → 关闭后零新增写入
    do {
        let base = baselineLedger()
        let (next, _) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let enabled = BoolBox(true)
        let engine = makeReminderEngine(remote, store, enabled: enabled)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        enabled.value = false
        remote.onFindByMarker = { enabled.value = false }
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX17-1 关闭开关后不发起创建", remote.createCount == 0 && remote.items.isEmpty)
        remote.onFindByMarker = nil
        enabled.value = true
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX17-2 重新开启后恢复同步", remote.createCount == 1 && remote.items.count == 1)
    }
    do {
        let base = baselineLedger()
        let (next, _) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let enabled = BoolBox(true)
        let engine = makeReminderEngine(remote, store, enabled: enabled)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        remote.onFindByMarker = { enabled.value = false }
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX17-3 查询返回前关闭开关 → 不再创建", remote.createCount == 0 && remote.items.isEmpty)
    }

    // FIX18：权限拒绝 / 无默认列表 / 保存失败 / 查询失败与重试
    do {
        let base = baselineLedger()
        let (next, _) = nextLedger(base)
        let remote = FakeReminderRemote()
        remote.authorization = .notFullAccess
        let store = MemoryReminderStateStore()
        let enabled = BoolBox(true)
        let disabled = CounterBox()
        let engine = makeReminderEngine(remote, store, enabled: enabled, disabled: disabled)
        let outcome = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA))
        check("FIX18-1 权限拒绝：关闭开关、不写入且给出设置引导",
              remote.createCount == 0 && !enabled.value && disabled.value == 1
                && outcome.noticeUpdate?.text == ReminderSyncEngine.Notice.permission
                && outcome.noticeUpdate?.needsSettingsShortcut == true)
    }
    do {
        // 无默认列表 → 重试成功且幂等
        let base = baselineLedger()
        let (next, _) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        remote.createFailure = .noCalendar
        let failed = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX18-2 无默认列表：不入账影响账本，提示设置列表",
              remote.items.isEmpty && failed.noticeUpdate?.text == ReminderSyncEngine.Notice.noCalendar)
        remote.createFailure = nil
        engine.prepareRetry()
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX18-3 设置后重试创建一次", remote.items.count == 1 && remote.createCount == 2)
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX18-4 重试成功后再次运行不重复创建", remote.items.count == 1 && remote.createCount == 2)
    }
    do {
        // 保存失败 → 可重试
        let base = baselineLedger()
        let (next, _) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        remote.createFailure = .saveFailed("disk full")
        let failed = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX18-5 保存失败：提示并可重试",
              remote.items.isEmpty && failed.noticeUpdate?.canRetry == true
                && failed.noticeUpdate?.text == ReminderSyncEngine.Notice.failed)
        remote.createFailure = nil
        engine.prepareRetry()
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX18-6 保存失败重试成功且仅一条", remote.items.count == 1)
    }
    do {
        // 查询失败不当作不存在：不创建，可重试
        let base = baselineLedger()
        let (next, _) = nextLedger(base)
        let remote = FakeReminderRemote()
        let store = MemoryReminderStateStore()
        let engine = makeReminderEngine(remote, store)
        _ = await engine.runPass(snapshot: reminderSnapshot(base, ledgerID: ledgerA))
        remote.queryFailure = .queryFailed
        let failed = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX18-7 查询失败不当作无提醒：零创建并提示失败",
              remote.createCount == 0 && remote.items.isEmpty
                && failed.noticeUpdate?.text == ReminderSyncEngine.Notice.failed)
        remote.queryFailure = nil
        engine.prepareRetry()
        _ = await engine.runPass(snapshot: reminderSnapshot(next, ledgerID: ledgerA, sequence: 2))
        check("FIX18-8 查询恢复后重试创建一次", remote.items.count == 1 && remote.createCount == 1)
    }

    // 补充：未开启开关时访问 EventKit 的次数为零（不会调用引擎）
    let disabledRemote = FakeReminderRemote()
    let disabledEngine = makeReminderEngine(disabledRemote, MemoryReminderStateStore(), enabled: BoolBox(false))
    _ = await disabledEngine.runPass(snapshot: reminderSnapshot(nextLedger(baselineLedger()).0, ledgerID: ledgerA))
    check("FIX18-9 关闭开关时引擎零访问", disabledRemote.queryCount == 0 && disabledRemote.createCount == 0)
}

let reminderDone = BoolBox(false)
Task { @MainActor in
    await runReminderEngineTests()
    reminderDone.value = true
}
while !reminderDone.value {
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
}

print()
print("---------------------------------------------")
print("版本号（AppVersion）：")

// 界面展示只认 Shared 里的 AppVersion.current；project.yml 的 MARKETING_VERSION
// 进 Info.plist，是系统层面读到的同一个版本。两处不一致就是「界面上写着 v2.2.4，
// 系统设置里却是 2.2.3」这种查起来很烦的问题，所以在这里锁死。
let versionCandidates = [
    URL(fileURLWithPath: "project.yml"),
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("project.yml")
]
let versionYAMLURL = versionCandidates.first { FileManager.default.fileExists(atPath: $0.path) }
if let versionYAMLURL, let yaml = try? String(contentsOf: versionYAMLURL, encoding: .utf8) {
    let marketingVersions = yaml.components(separatedBy: .newlines).compactMap { line -> String? in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("MARKETING_VERSION:") else { return nil }
        return trimmed.components(separatedBy: "\"").dropFirst().first
    }
    check("project.yml 只定义一处 MARKETING_VERSION", marketingVersions.count == 1, "实际 \(marketingVersions)")
    check("版本号与 AppVersion.current 一致",
          marketingVersions.first == AppVersion.current,
          "yml=\(marketingVersions.first ?? "-") 代码=\(AppVersion.current)")
    check("界面展示带 v 前缀", AppVersion.display == "v\(AppVersion.current)", AppVersion.display)
} else {
    check("能读到 project.yml", false, "在 \(versionCandidates.map(\.path).joined(separator: " 或 ")) 都没找到")
}

// 版本号规则（HHssyyMMdd）：示例 0900261217 = 26 年 12 月 17 日 09 时首版。
var versionCalendar = Calendar(identifier: .gregorian)
versionCalendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
func versionDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    versionCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0))!
}
do {
    let example = VersionStamp(value: "0900261217")
    check("版本号解析示例 0900261217", example?.hour == 9 && example?.sequence == 0
          && example?.year == 26 && example?.month == 12 && example?.day == 17,
          "实际 \(String(describing: example))")

    let first = try VersionStampGenerator.next(at: versionDate(2026, 12, 17, 9, 5), calendar: versionCalendar)
    check("该小时首版生成 0900261217", first.value == "0900261217", first.value)

    let second = try VersionStampGenerator.next(at: versionDate(2026, 12, 17, 9, 20), issued: ["0900261217"], calendar: versionCalendar)
    check("同小时第二版生成 0901261217", second.value == "0901261217", second.value)

    let third = try VersionStampGenerator.next(at: versionDate(2026, 12, 17, 9, 40), issued: ["0901261217", "0900261217"], calendar: versionCalendar)
    check("同小时第三版生成 0902261217（乱序历史取最大序号 +1）", third.value == "0902261217", third.value)

    let crossHour = try VersionStampGenerator.next(at: versionDate(2026, 12, 17, 10, 1), issued: ["0900261217", "0901261217"], calendar: versionCalendar)
    check("跨小时序号重新从 00 开始", crossHour.value == "1000261217", crossHour.value)

    let crossDay = try VersionStampGenerator.next(at: versionDate(2026, 12, 18, 9, 1), issued: ["0900261217"], calendar: versionCalendar)
    check("跨天序号重新从 00 开始", crossDay.value == "0900261218", crossDay.value)

    let nextFromPrevious = try VersionStampGenerator.next(at: versionDate(2026, 12, 17, 9, 45), previous: "0900261217", calendar: versionCalendar)
    check("next(previous:) 同小时递增", nextFromPrevious.value == "0901261217", nextFromPrevious.value)

    let nextFromOtherHour = try VersionStampGenerator.next(at: versionDate(2026, 12, 17, 9, 45), previous: "1700261216", calendar: versionCalendar)
    check("next(previous:) 不同小时从 00 开始", nextFromOtherHour.value == "0900261217", nextFromOtherHour.value)

    var exhausted = false
    do {
        _ = try VersionStampGenerator.next(at: versionDate(2026, 12, 17, 9, 55), issued: ["0999261217"], calendar: versionCalendar)
    } catch let error as VersionStampError {
        exhausted = error == .hourlySequenceExhausted(hourSlot: "26121709")
    }
    check("同小时 00–99 用尽后抛错不回绕", exhausted, "应抛出 hourlySequenceExhausted(26121709)")

    check("版本号解析拒绝非法值",
          VersionStamp(value: "090026121") == nil
          && VersionStamp(value: "2400261217") == nil
          && VersionStamp(value: "0900261317") == nil
          && VersionStamp(value: "090026121x") == nil
          && VersionStamp(value: "09002612170") == nil,
          "非法值必须返回 nil")
    check("版本号展示带 v 前缀", VersionStampGenerator.display(first) == "v0900261217",
          VersionStampGenerator.display(first))
    check("AppVersion.current 是合法版本号", VersionStamp(value: AppVersion.current) != nil, AppVersion.current)
}

do {
    // 转写术语表解析：分隔符 / 去空白引号 / 去重（忽略大小写）/ 限长 / 限数
    let parsed = TranscriptionGlossary.parse(" CD，MAU\ncd、SLA;\t\"H5\" ; 堂食 , 这个术语特别特别特别特别特别特别特别特别长超过上限的词条 , 外卖 ")
    check("术语表按换行/逗号/顿号/分号切分、去重忽略大小写并保留首次写法",
          parsed == ["CD", "MAU", "SLA", "H5", "堂食", "外卖"], "\(parsed)")
    check("术语表默认文本可解析且条数等于默认词条",
          TranscriptionGlossary.parse(TranscriptionGlossary.defaultText) == TranscriptionGlossary.defaultTerms,
          "\(TranscriptionGlossary.parse(TranscriptionGlossary.defaultText))")
    let many = (0..<150).map { "术语\($0)" }.joined(separator: "\n")
    check("术语表最多生效 100 个",
          TranscriptionGlossary.parse(many).count == TranscriptionGlossary.maxTerms,
          "\(TranscriptionGlossary.parse(many).count)")
    check("空文本解析为空数组", TranscriptionGlossary.parse(" \n , ， ").isEmpty, "")
    check("超长词条被丢弃", TranscriptionGlossary.parse(String(repeating: "字", count: 25)).isEmpty, "")
}

do {
    // WhisperKit 词级时间过滤（R09 细化）：无效/零时长/乱序三类剔除与 5% 阈值
    var filter = WordTimingFilter()
    let upper = 20.25
    var accepted = 0
    for i in 0..<20 {
        let probability = i == 1 ? 0.2 : 0.9
        if filter.append(token: "词\(i)", start: Double(i), end: Double(i) + 1.0,
                         probability: probability, upperBound: upper) == nil {
            accepted += 1
        }
    }
    let rEmpty = filter.append(token: " ", start: 19.0, end: 20.0, probability: 0.9, upperBound: upper)
    let rZero = filter.append(token: "零", start: 20.0, end: 20.0, probability: 1.0, upperBound: upper)
    let rOrder = filter.append(token: "乱", start: 19.5, end: 20.2, probability: 0.9, upperBound: upper)
    let rOver = filter.append(token: "越", start: 20.5, end: 21.0, probability: 0.9, upperBound: upper)
    let rFlip = filter.append(token: "倒", start: 21.0, end: 20.9, probability: 0.9, upperBound: upper)
    let rNeg = filter.append(token: "负", start: -0.1, end: 1.0, probability: 0.9, upperBound: upper)
    let rNaN = filter.append(token: "空", start: .nan, end: 1.0, probability: 0.9, upperBound: upper)
    let s1 = filter.summary()
    check("词时间过滤：有效词进入区间、低置信度计数、空词忽略",
          accepted == 20 && rEmpty == nil && s1.spans.count == 20
          && s1.spans.last == TranscriptSpan(start: 19.0, end: 20.0)
          && s1.lowConfidence == 1 && s1.consideredWords == 26,
          "\(s1)")
    check("词时间过滤：零时长词剔除不证明覆盖，占非空词 1/26≤5% 时容忍",
          rZero == .zeroDuration && s1.zeroDuration == 1 && s1.zeroDurationTolerated
          && s1.spans.contains(TranscriptSpan(start: 20.0, end: 20.0)) == false,
          "\(s1)")
    check("词时间过滤：乱序词以最后有效词为基准剔除且不作为后续基准",
          rOrder == .outOfOrder && s1.outOfOrder == 1 && s1.spans.last?.end == 20.0,
          "\(s1)")
    check("词时间过滤：越界/倒置/负起点/非有限算无效",
          rOver == .invalid("end>20.25") && rFlip == .invalid("end<start")
          && rNeg == .invalid("start<0") && rNaN == .invalid("非有限") && s1.invalid == 4,
          "\(rOver) \(rFlip) \(rNeg) \(rNaN) \(s1.invalid)")

    var exceeded = WordTimingFilter()
    _ = exceeded.append(token: "一", start: 0.0, end: 1.0, probability: 0.9, upperBound: 10)
    _ = exceeded.append(token: "二", start: 1.0, end: 2.0, probability: 0.9, upperBound: 10)
    _ = exceeded.append(token: "三", start: 3.0, end: 3.0, probability: 0.9, upperBound: 10)
    let s2 = exceeded.summary()
    check("词时间过滤：零时长词占比超过 5% 时全部计入无效",
          s2.zeroDuration == 1 && !s2.zeroDurationTolerated && s2.invalid == 1 && s2.spans.count == 2,
          "\(s2)")
    check("词时间过滤：无零时长词时视为容忍", WordTimingFilter().summary().zeroDurationTolerated, "")

    // 段边界首词与前词轻微重叠（0.125s ≤ 0.2s）：裁掉重叠开头后计入覆盖，不扩大原区间
    var boundary = WordTimingFilter()
    _ = boundary.append(token: "前", start: 0.0, end: 1.0, probability: 0.9, upperBound: 10)
    let b1 = boundary.append(token: "上", start: 0.875, end: 1.5, probability: 0.2, upperBound: 10)
    let sb1 = boundary.summary()
    let b2 = boundary.append(token: "整", start: 1.25, end: 1.4, probability: 0.9, upperBound: 10)
    let sb2 = boundary.summary()
    check("词时间过滤：≤0.2s 的边界重叠裁掉开头后计入覆盖并按有效词计低置信度",
          b1 == .boundaryOverlapTrimmed(0.125) && sb1.trimmedOverlaps == 1
          && sb1.spans.count == 2 && sb1.spans.last == TranscriptSpan(start: 1.0, end: 1.5)
          && sb1.lowConfidence == 1 && sb1.outOfOrder == 0 && sb1.invalid == 0,
          "\(sb1)")
    check("词时间过滤：完全落在前词区间内的词仍按乱序剔除",
          b2 == .outOfOrder && sb2.outOfOrder == 1 && sb2.spans.count == 2,
          "\(sb2)")
}

print()
print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(checks) 项）")
} else {
    print("\(failures)/\(checks) 项不符")
    exit(1)
}

