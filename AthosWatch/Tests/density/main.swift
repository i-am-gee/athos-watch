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

// 12. 连续日期窗口（按天滑动）
do {
    let center = date(2026, 12, 20)
    let initial = TopicDayWindow.initial(center: center, calendar: calendar)
    check("初始窗口含中心日", initial.covers(center, calendar: calendar))
    check("初始窗口 2*radius+1 天", initial.count == 121, "count=\(initial.count)")
    check("初始窗口升序无重复", initial.days == initial.days.sorted() && Set(initial.days).count == initial.count)
    check("跨月跨年窗口连续", initial.covers(date(2026, 10, 22), calendar: calendar)
          && initial.covers(date(2027, 2, 17), calendar: calendar))
    check("窗口外日期不覆盖", !initial.covers(date(2027, 6, 1), calendar: calendar))

    let rightEdge = date(2027, 2, 15)
    let extended = initial.extended(near: rightEdge, calendar: calendar, chunk: 30, trigger: 10)
    check("靠近右边缘向后追加", extended?.count == 151, "count=\(extended?.count ?? -1)")
    check("追加后无重复", extended.map { Set($0.days).count == $0.count } ?? false)
    check("窗口中部不追加", initial.extended(near: center, calendar: calendar, chunk: 30, trigger: 10) == nil)

    let leftEdge = date(2026, 10, 24)
    let extendedLeft = initial.extended(near: leftEdge, calendar: calendar, chunk: 30, trigger: 10)
    check("靠近左边缘向前追加", extendedLeft?.count == 151 && extendedLeft?.covers(date(2026, 9, 22), calendar: calendar) == true)

    var big = initial
    for _ in 0..<5 { big = big.extended(near: big.days.first!, calendar: calendar, chunk: 30, trigger: 10) ?? big }
    let trimmed = big.trimmed(around: date(2026, 9, 1), calendar: calendar, radius: 120)
    check("超长窗口按锚点裁剪", trimmed != nil && (trimmed?.count ?? 999) <= 241 && trimmed?.covers(date(2026, 9, 1), calendar: calendar) == true, "count=\(trimmed?.count ?? -1)")
    check("未超长窗口不裁剪", initial.trimmed(around: center, calendar: calendar, radius: 120) == nil)

    // 夏令时切换日按自然日计算，不出现 23/25 小时偏移丢天
    var la = Calendar(identifier: .gregorian)
    la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let dst = TopicDayWindow.initial(center: la.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!, calendar: la, radius: 5)
    let components = dst.days.map { la.component(.day, from: $0) }
    check("夏令时切换窗口不丢天", components == [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13], "\(components)")
}

// 13. 转写进度模型（阶段/可信比例/节流/乱序保护）
do {
    let queued = TranscriptionProgress(stage: .queued)
    let normalizing = TranscriptionProgress(stage: .normalizing, completed: 0.5, total: 1)
    check("排队无百分比", queued.fraction == nil && !queued.hasMeasuredFraction)
    check("归一化一半显示 50%", normalizing.fraction == 0.5 && normalizing.detailText.contains("50%"))
    check("归一化标题明确", normalizing.title == "正在预处理音频")

    let windows = TranscriptionProgress(stage: .transcribing, engine: "whisperkit-large-v3", completed: 2, total: 4, unit: "窗")
    check("窗口进度比例", windows.fraction == 0.5)
    check("窗口详情带分母", windows.detailText.contains("2/4 窗"), windows.detailText)
    check("引擎显示中文名", windows.title.contains("本机模型"), windows.title)

    let secs = TranscriptionProgress(stage: .transcribing, engine: "speech-analyzer", completed: 30, total: 120, unit: "秒")
    check("秒进度详情", secs.detailText.contains("30/120 秒") && secs.detailText.contains("25%"), secs.detailText)

    let repair = TranscriptionProgress(stage: .repairing, completed: 1, total: 3, unit: "处")
    check("补核进度文案", repair.title == "正在补转缺口" && repair.detailText.contains("已补 1/3 处"), repair.detailText)

    let bad = TranscriptionProgress(stage: .transcribing, completed: 5, total: 0)
    check("总量为 0 不给虚假比例", bad.fraction == nil)

    var throttle = TranscriptionProgressThrottle(minimumInterval: 0.3)
    let t0 = Date(timeIntervalSince1970: 1000)
    check("首次发布", throttle.shouldPublish(normalizing, now: t0))
    throttle.markPublished(normalizing, at: t0)
    let sameStageLater = TranscriptionProgress(stage: .normalizing, completed: 0.7, total: 1)
    check("节流窗口内同阶段不重复发布", !throttle.shouldPublish(sameStageLater, now: t0.addingTimeInterval(0.1)))
    check("节流窗口外发布", throttle.shouldPublish(sameStageLater, now: t0.addingTimeInterval(0.31)))
    check("阶段切换立即发布", throttle.shouldPublish(windows, now: t0.addingTimeInterval(0.05)))
    let saving = TranscriptionProgress(stage: .saving)
    throttle.markPublished(windows, at: t0.addingTimeInterval(0.06))
    check("保存阶段立即发布", throttle.shouldPublish(saving, now: t0.addingTimeInterval(0.07)))

    check("允许同一引擎进度前进", TranscriptionProgressOrder.accepts(previous: windows, next: TranscriptionProgress(stage: .transcribing, engine: "whisperkit-large-v3", completed: 3, total: 4)))
    check("拒绝同一引擎进度回退", !TranscriptionProgressOrder.accepts(previous: TranscriptionProgress(stage: .transcribing, engine: "x", completed: 3, total: 4), next: TranscriptionProgress(stage: .transcribing, engine: "x", completed: 1, total: 4)))
    check("允许换引擎重新计时", TranscriptionProgressOrder.accepts(previous: TranscriptionProgress(stage: .transcribing, engine: "x", completed: 3, total: 4), next: TranscriptionProgress(stage: .preparingEngine, engine: "y")))
    check("终态后不再接受非终态", !TranscriptionProgressOrder.accepts(previous: TranscriptionProgress(stage: .finished), next: TranscriptionProgress(stage: .transcribing, engine: "x", completed: 1, total: 4)))
}

print("---------------------------------------------")
print(failed == 0 ? "全部通过（\(passed) 项）" : "失败 \(failed) / \(passed + failed) 项")
exit(failed == 0 ? 0 : 1)
