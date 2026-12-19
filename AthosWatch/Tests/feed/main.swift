import Foundation

// 信息流分页与话题排序回归：录音页/承诺页共用的按天分组、默认 7 天、每次 +7 天、跳转补齐。
var failures = 0
var total = 0

func check(_ condition: Bool, _ label: String) {
    total += 1
    if !condition {
        failures += 1
        print("FAIL: \(label)")
    }
}

var calendar = Calendar(identifier: .gregorian)
calendar.locale = Locale(identifier: "zh_CN")
calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

func day(_ value: String) -> Date {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.date(from: value)!
}

let items: [(name: String, at: Date)] = (0..<20).map { index in
    // 20 条分布在 10 天，每天 2 条
    let offset = index / 2
    let base = calendar.date(byAdding: .day, value: -offset, to: day("2026-12-19 12:00"))!
    let time = calendar.date(byAdding: .minute, value: (index % 2) * 30, to: base)!
    return ("记录\(index)", time)
}

let grouped = DayFeedPaging.group(
    items,
    calendar: calendar,
    date: { $0.at },
    sorted: { $0.at > $1.at }
)
check(grouped.totalDays == 10, "按自然日分成 10 天")
check(grouped.days.first?.day == calendar.startOfDay(for: day("2026-12-19 12:00")), "最新一天排第一")
check(grouped.days.last?.day == calendar.startOfDay(for: day("2026-12-10 12:00")), "最早一天排最后")
check(grouped.days.first?.items.first?.at ?? .distantPast > grouped.days.first?.items.last?.at ?? .distantFuture,
      "天内按给定排序（最新到最早）")
check(grouped.visibleDays(limit: DayFeedPaging.defaultPageSize).count == 7, "默认只展示 7 天")
check(grouped.visibleDays(limit: 0).isEmpty, "limit 0 不展示")
check(grouped.visibleDays(limit: 99).count == 10, "limit 超过总天数时全部展示")
check(grouped.hasMore(after: 7), "还有更早日期时 hasMore 为真")
check(!grouped.hasMore(after: 10), "全部展示后 hasMore 为假")

check(DayFeedPaging.nextLimit(current: 7, totalDays: 10) == 10, "第二次加载追加到总天数（7+7 截断到 10）")
check(DayFeedPaging.nextLimit(current: 7, totalDays: 20) == 14, "每次追加 7 天")
check(DayFeedPaging.nextLimit(current: 0, totalDays: 3) == 3, "总数小于一页时只到总数")
check(DayFeedPaging.nextLimit(current: 14, totalDays: 14) == 14, "到底后不再增加")

let days = grouped.days.map(\.day)
check(DayFeedPaging.limitToInclude(day: day("2026-12-16 08:00"), in: days, calendar: calendar, minimum: 7) == 7,
      "跳转目标在第 1 页内保持 7 天")
check(DayFeedPaging.limitToInclude(day: day("2026-12-12 08:00"), in: days, calendar: calendar, minimum: 7) == 14,
      "跳转到第 8 天时按页补齐到 14 天")
check(DayFeedPaging.limitToInclude(day: day("2026-12-01 08:00"), in: days, calendar: calendar, minimum: 7) == nil,
      "不存在的日期不补齐")
check(DayFeedPaging.limitToInclude(day: day("2026-12-16 08:00"), in: days, calendar: calendar, minimum: 14) == 14,
      "minimum 更大时保留已加载天数")

// 天数不足 7 天时，limitToInclude 仍返回最小 7 天，界面据此安全截断。
let small = grouped.visibleDays(limit: 3)
check(small.count == 3, "visibleDays 尊重传入上限")

// 话题页展示排序：最新话题在前，不改快照内时间线。
func topic(id: String, start: String) -> TopicDisplayItem {
    let startDate = day(start)
    return TopicDisplayItem(
        id: id,
        order: 0,
        title: id,
        summary: "",
        startAt: startDate,
        endAt: startDate.addingTimeInterval(60),
        sentences: [],
        actionItems: [],
        speakers: []
    )
}
let topics = [
    topic(id: "morning", start: "2026-12-19 09:00"),
    topic(id: "noon", start: "2026-12-19 12:00"),
    topic(id: "night", start: "2026-12-19 21:00")
]
let ordered = TopicTimelineOrder.newestFirst(topics)
check(ordered.map(\.id) == ["night", "noon", "morning"], "话题展示按最新到最早排列")
check(TopicTimelineOrder.newestFirst([]).isEmpty, "空话题数组安全")

// 22 个有数据日期：按 7、14、21、22 连续追加（review R11）。
let many = (0..<22).map { offset in
    ("d\(offset)", calendar.date(byAdding: .day, value: -offset, to: day("2026-12-19 10:00"))!)
}
let manyGrouped = DayFeedPaging.group(many, calendar: calendar, date: { $0.1 }, sorted: { $0.1 > $1.1 })
var limit = DayFeedPaging.defaultPageSize
var steps: [Int] = [limit]
for _ in 0..<4 {
    limit = DayFeedPaging.nextLimit(current: limit, totalDays: manyGrouped.totalDays)
    steps.append(limit)
}
check(manyGrouped.totalDays == 22, "22 个有数据日期按天分组")
check(steps == [7, 14, 21, 22, 22], "连续追加 7→14→21→22 并停在 22")
check(manyGrouped.visibleDays(limit: 21).count == 21 && manyGrouped.hasMore(after: 21), "21 天时仍可追加最后一页")
check(manyGrouped.visibleDays(limit: 22).count == 22 && !manyGrouped.hasMore(after: 22), "22 天后到底")

print("feedcheck: \(total - failures)/\(total) passed")
if failures > 0 { exit(1) }
