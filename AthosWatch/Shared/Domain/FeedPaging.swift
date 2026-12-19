import Foundation

/// 按天分组的纵向信息流（录音列表、承诺列表共用）。
///
/// 规则：
/// - 天按日期从新到旧排列；
/// - 默认只展示 `defaultPageSize` 天，下滑到末尾时每次再追加 `pageSize` 天更早日期；
/// - 没有更早日期后由界面在底部给出结束提示；
/// - 路由/日历跳转到某一天时，把已加载天数扩展到包含该天。
public struct DayFeedGroups<Item> {

    public struct Day: Identifiable {
        public let day: Date
        public let items: [Item]

        public var id: Date { day }

        public init(day: Date, items: [Item]) {
            self.day = day
            self.items = items
        }
    }

    public let days: [Day]

    public init(days: [Day]) {
        self.days = days
    }

    public var isEmpty: Bool { days.isEmpty }
    public var totalDays: Int { days.count }

    public func visibleDays(limit: Int) -> [Day] {
        Array(days.prefix(max(0, min(limit, days.count))))
    }

    public func hasMore(after limit: Int) -> Bool {
        days.count > max(0, limit)
    }

    /// 某个日期在分组中的下标（按自然日比较），不存在返回 nil。
    public func index(of day: Date, calendar: Calendar) -> Int? {
        days.firstIndex { calendar.isDate($0.day, inSameDayAs: day) }
    }
}

public enum DayFeedPaging {

    /// 每次加载的天数。
    public static let defaultPageSize = 7

    /// 把任意条目按自然日分组：天按新到旧；同一天内保留调用方给定顺序（通过 `sorted` 参数决定）。
    public static func group<T>(
        _ items: [T],
        calendar: Calendar,
        date: (T) -> Date,
        sorted: (T, T) -> Bool
    ) -> DayFeedGroups<T> {
        var buckets: [Date: [T]] = [:]
        for item in items {
            let day = calendar.startOfDay(for: date(item))
            buckets[day, default: []].append(item)
        }
        let days = buckets.keys.sorted(by: >).map { day in
            DayFeedGroups<T>.Day(day: day, items: (buckets[day] ?? []).sorted(by: sorted))
        }
        return DayFeedGroups(days: days)
    }

    /// 追加一页后的可见天数上限；不会超过总天数。
    public static func nextLimit(current: Int, totalDays: Int, pageSize: Int = defaultPageSize) -> Int {
        let step = max(1, pageSize)
        return min(max(0, totalDays), max(0, current) + step)
    }

    /// 要跳到某一天时至少需要加载到第几天（按页向上取整），让跳转目标已经渲染出来。
    public static func limitToInclude(
        day: Date,
        in days: [Date],
        calendar: Calendar,
        minimum: Int = defaultPageSize,
        pageSize: Int = defaultPageSize
    ) -> Int? {
        guard let index = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: day) }) else {
            return nil
        }
        let step = max(1, pageSize)
        let needed = index + 1
        let rounded = ((needed + step - 1) / step) * step
        return max(max(0, minimum), rounded)
    }
}
