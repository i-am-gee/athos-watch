import Foundation

/// 话题页日期密度展示的纯逻辑规则。
///
/// 密度数量只来自当前有效的 `TopicDaySnapshot.topicCount`；没有有效快照（待整理、
/// 整理失败、旧摘要过期）时不得制造虚假的零话题，也不得用录音数量/句子数量代替。

public enum TopicDayContentState: String, Equatable {
    case empty
    case ready
    case organizing
    case failed
    case stale
    case partial
}

public struct TopicDayDensity: Identifiable, Equatable {
    public let day: Date
    public let topicCount: Int?
    public let level: Int
    public let state: TopicDayContentState

    public var id: Date { day }

    public var countText: String {
        guard let topicCount else { return "—" }
        return topicCount > 99 ? "99+" : "\(topicCount)"
    }

    public var isKnownCount: Bool { topicCount != nil }
}

public enum TopicDensityRules {

    public static let levelThresholds: [(min: Int, level: Int)] = [
        (16, 5), (10, 4), (6, 3), (3, 2), (1, 1)
    ]

    /// 固定分级：同一天的数量在任何日期/周视图下强度一致。
    public static func level(for topicCount: Int?) -> Int {
        guard let topicCount, topicCount > 0 else { return 0 }
        for threshold in levelThresholds where topicCount >= threshold.min {
            return threshold.level
        }
        return 0
    }

    public static func density(
        day: Date,
        topicCount: Int?,
        state: TopicDayContentState
    ) -> TopicDayDensity {
        let count = state == .ready || state == .partial ? topicCount : nil
        return TopicDayDensity(day: day, topicCount: count, level: level(for: count), state: state)
    }

    /// 连续自然日（按日历推进，避免夏令时/月末用 86400 秒直接相加）。
    public static func dayRange(
        from start: Date,
        through end: Date,
        calendar: Calendar
    ) -> [Date] {
        let first = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        guard first <= last else { return [] }
        var result: [Date] = []
        var cursor = first
        while cursor <= last && result.count < 3700 {
            result.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = calendar.startOfDay(for: next)
        }
        return result
    }

    /// 包含指定日期的周（周一开始）。
    public static func weekDays(containing day: Date, calendar: Calendar) -> [Date] {
        var cal = calendar
        cal.firstWeekday = 2
        let startOfDay = cal.startOfDay(for: day)
        let weekday = cal.component(.weekday, from: startOfDay)
        let offset = (weekday - 2 + 7) % 7
        guard let monday = cal.date(byAdding: .day, value: -offset, to: startOfDay) else {
            return [startOfDay]
        }
        return (0..<7).compactMap { offset in
            cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: monday))
                .map { cal.startOfDay(for: $0) }
        }
    }

    /// 以选中日期所在周为中心展示 7 天（可水平滚动时扩大范围用）。
    public static func centeredDays(
        around day: Date,
        before: Int = 14,
        after: Int = 14,
        calendar: Calendar
    ) -> [Date] {
        let center = calendar.startOfDay(for: day)
        guard let start = calendar.date(byAdding: .day, value: -max(0, before), to: center),
              let end = calendar.date(byAdding: .day, value: max(0, after), to: center) else {
            return [center]
        }
        return dayRange(from: start, through: end, calendar: calendar)
    }
}

/// 话题页日期选择的初始化规则（review R11）。
///
/// 仅首次初始化时把选择对齐到可用日期；完成初始化后始终保留用户选择（包括没有话题的空日）
/// 与导航指定日期，不再因为重新出现/切 Tab 把选择重置为最新可用日期。
public enum TopicDaySelectionPolicy {

    public static func initialSelection(
        current: Date,
        availableDays: [Date],
        hasInitialized: Bool,
        calendar: Calendar
    ) -> Date? {
        guard !hasInitialized else { return nil }
        let currentDay = calendar.startOfDay(for: current)
        let days = availableDays.map { calendar.startOfDay(for: $0) }
        if days.contains(where: { calendar.isDate($0, inSameDayAs: currentDay) }) {
            return currentDay
        }
        return days.first
    }
}
