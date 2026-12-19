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

var calendar = Calendar(identifier: .gregorian)
calendar.locale = Locale(identifier: "zh_CN")
calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
calendar.firstWeekday = 2
func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
    calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}

// 1. 分级阈值固定
do {
    check("0 无强度", TopicDensityRules.level(for: 0) == 0 && TopicDensityRules.level(for: nil) == 0)
    check("1-2 → 1", TopicDensityRules.level(for: 1) == 1 && TopicDensityRules.level(for: 2) == 1)
    check("3-5 → 2", TopicDensityRules.level(for: 3) == 2 && TopicDensityRules.level(for: 5) == 2)
    check("6-9 → 3", TopicDensityRules.level(for: 6) == 3 && TopicDensityRules.level(for: 9) == 3)
    check("10-15 → 4", TopicDensityRules.level(for: 10) == 4 && TopicDensityRules.level(for: 15) == 4)
    check("16+ → 5", TopicDensityRules.level(for: 16) == 5 && TopicDensityRules.level(for: 100) == 5)
    check("阈值边界完整", TopicDensityRules.levelThresholds.map(\.min) == [16, 10, 6, 3, 1])
}

// 2. 状态与数量文案
do {
    let ready = TopicDensityRules.density(day: date(2026, 12, 18), topicCount: 4, state: .ready)
    check("有效快照展示数量与等级", ready.isKnownCount && ready.countText == "4" && ready.level == 2)

    let many = TopicDensityRules.density(day: date(2026, 12, 18), topicCount: 120, state: .ready)
    check("超过 99 显示 99+", many.countText == "99+" && many.level == 5)

    let zero = TopicDensityRules.density(day: date(2026, 12, 18), topicCount: 0, state: .ready)
    check("明确 0 个话题显示 0", zero.isKnownCount && zero.countText == "0" && zero.level == 0)

    let partial = TopicDensityRules.density(day: date(2026, 12, 18), topicCount: 7, state: .partial)
    check("部分转写仍展示真实数量", partial.isKnownCount && partial.countText == "7" && partial.level == 3)

    for state in [TopicDayContentState.organizing, .failed, .stale, .empty] {
        let item = TopicDensityRules.density(day: date(2026, 12, 18), topicCount: 12, state: state)
        check("\(state.rawValue) 不制造虚假数量", !item.isKnownCount && item.topicCount == nil
              && item.level == 0 && item.countText == "—")
    }
}

// 3. 周视图（周一开始）与连续日期
do {
    // 2026-12-18 是周五
    let friday = date(2026, 12, 18)
    let week = TopicDensityRules.weekDays(containing: friday, calendar: calendar)
    check("周视图固定 7 天", week.count == 7)
    check("周一开始", calendar.component(.weekday, from: week[0]) == 2 && calendar.component(.day, from: week[0]) == 14)
    check("周日结束", calendar.component(.weekday, from: week[6]) == 1 && calendar.component(.day, from: week[6]) == 20)
    check("包含选中日", week.contains { calendar.isDate($0, inSameDayAs: friday) })
    // 周日当天属于同一周
    let sunday = date(2026, 12, 20)
    let sundayWeek = TopicDensityRules.weekDays(containing: sunday, calendar: calendar)
    check("周日的周从周一 14 日开始", calendar.component(.day, from: sundayWeek[0]) == 14)
}

// 4. 自然日推进（跨月 / 闰年 / 顺序）
do {
    let range = TopicDensityRules.dayRange(from: date(2026, 12, 30), through: date(2027, 1, 2), calendar: calendar)
    check("跨月连续日期", range.count == 4)
    check("跨月日期正确", calendar.component(.day, from: range[2]) == 1 && calendar.component(.month, from: range[2]) == 1)
    let leap = TopicDensityRules.dayRange(from: date(2028, 2, 28), through: date(2028, 3, 1), calendar: calendar)
    check("闰年 2 月 29 日存在", leap.count == 3 && calendar.component(.day, from: leap[1]) == 29)
    let reversed = TopicDensityRules.dayRange(from: date(2026, 12, 20), through: date(2026, 12, 18), calendar: calendar)
    check("倒序范围不返回日期", reversed.isEmpty)
    let centered = TopicDensityRules.centeredDays(around: date(2026, 12, 18), before: 2, after: 2, calendar: calendar)
    check("居中范围包含前后各 2 天", centered.count == 5
          && calendar.component(.day, from: centered.first!) == 16
          && calendar.component(.day, from: centered.last!) == 20)
    let same = TopicDensityRules.centeredDays(around: date(2026, 12, 18), before: 0, after: 0, calendar: calendar)
    check("零范围仅当天", same.count == 1)
}

// 5. 时区一致性：同一时间戳在不同时区落在不同自然日
do {
    let instant = Date(timeIntervalSince1970: 1_800_000_000)
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    var la = Calendar(identifier: .gregorian)
    la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let utcDay = utc.startOfDay(for: instant)
    let laDay = la.startOfDay(for: instant)
    check("不同时区的自然日边界不同", utcDay != laDay)
    check("日期键按日历时区生成", TopicClipRules.dayKey(for: instant, calendar: utc) == "2027-01-15"
          || TopicClipRules.dayKey(for: instant, calendar: utc).hasPrefix("2027-01"))
}

// 6. 日期选择初始化策略（review R11）
do {
    let d18 = date(2026, 12, 18)
    let d17 = date(2026, 12, 17)
    let emptyDay = date(2026, 12, 10)
    let keep = TopicDaySelectionPolicy.initialSelection(
        current: d18, availableDays: [d18, d17], hasInitialized: false, calendar: calendar
    )
    check("首次初始化保留在可用日期中的当前选择",
          keep.map { calendar.isDate($0, inSameDayAs: d18) } == true)
    let fallback = TopicDaySelectionPolicy.initialSelection(
        current: emptyDay, availableDays: [d18, d17], hasInitialized: false, calendar: calendar
    )
    check("首次初始化当前不在可用日期时选最新可用日期",
          fallback.map { calendar.isDate($0, inSameDayAs: d18) } == true)
    check("已完成初始化后保留用户选择的空日期",
          TopicDaySelectionPolicy.initialSelection(
            current: emptyDay, availableDays: [d18, d17], hasInitialized: true, calendar: calendar
          ) == nil)
    check("无可用日期时首次初始化不覆盖选择",
          TopicDaySelectionPolicy.initialSelection(
            current: d18, availableDays: [], hasInitialized: false, calendar: calendar
          ) == nil)
}

print("---------------------------------------------")
print(failed == 0 ? "全部通过（\(passed) 项）" : "失败 \(failed) / \(passed + failed) 项")
exit(failed == 0 ? 0 : 1)
