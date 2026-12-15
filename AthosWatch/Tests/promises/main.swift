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
print("合并语义：征询先等确认")

var askLedger = CommitmentLedger()
let ask = utterance("要不周五发报价给小李？", at: makeDate(2026, 11, 17, 10, 0))
askLedger.ingest(ask)
if let pending = askLedger.commitments.first {
    check("「要不…」只进待确认", pending.status == .needsConfirmation, "实际 \(pending.status.rawValue)")
    check("语气判为提议", pending.strength == .offer, "实际 \(pending.strength.rawValue)")
    check("不进「我答应了什么」的活动列表", askLedger.myOpen.isEmpty, "实际 \(askLedger.myOpen.count) 条")
}

let confirm = utterance("好", at: makeDate(2026, 11, 17, 10, 2))
askLedger.ingest(confirm)
check("一句「好」把它转正", askLedger.commitments.first?.status == .active,
      "实际 \(askLedger.commitments.first?.status.rawValue ?? "nil")")
check("转正后出现在活动列表", askLedger.myOpen.count == 1, "实际 \(askLedger.myOpen.count)")

print()
print("合并语义：对方提的不算我答应的")

var requestLedger = CommitmentLedger()
requestLedger.ingest(utterance("你有空帮我看一下吗？", at: makeDate(2026, 11, 17, 11, 0), speaker: .other(name: "小李")))
if let request = requestLedger.commitments.first {
    check("承诺人是对方", !request.promisor.isMe, "实际 \(request.promisor.displayName)")
    check("挂在待我回应里", requestLedger.awaitingMyReply.count == 1)
    check("不计入我的活动承诺", requestLedger.myOpen.isEmpty)
}

print()
print("合并语义：重复的话不叠加")

var dupLedger = CommitmentLedger()
dupLedger.ingest(utterance("我周五前把报价发给小李", at: makeDate(2026, 11, 17, 9, 30)))
let dupOutcome = dupLedger.ingest(utterance("周五之前把报价发给小李", at: makeDate(2026, 11, 17, 9, 40), file: "seg-0002.m4a"))
check("同一件事同一时间不重复记", {
    if case .ignored = dupOutcome { return true }
    return false
}(), "实际 \(dupOutcome)")

// MARK: - 周复盘

print()
print("---------------------------------------------")
print("周复盘：答应的强度决定返工量")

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

let review = WeeklyReview.compute(commitments: reviewLedger.commitments, weekOf: tuesday, calendar: cal)
print("  结论：\(review.headline)")
if let advice = review.advice { print("  建议：\(advice)") }

check("本周承诺 3 条", review.metrics.created == 3, "实际 \(review.metrics.created)")
check("其中 3 条没定时间", review.metrics.createdWithoutDue == 3, "实际 \(review.metrics.createdWithoutDue)")
check("2 条后来改期", review.metrics.rescheduledFromNoDue == 2, "实际 \(review.metrics.rescheduledFromNoDue)")
check("结论句包含关键数字", review.headline.contains("3 条") && review.headline.contains("2 条"), review.headline)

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

print()
print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(checks) 项）")
} else {
    print("\(failures)/\(checks) 项不符")
    exit(1)
}

