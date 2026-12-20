import Foundation

/// 话题日期条连续滑动所需的日期窗口（纯值逻辑，macOS 可回归）。
///
/// 窗口是一段升序的连续自然日；界面在滚动靠近边缘时向前/向后追加，
/// 过长时按当前锚点裁剪，避免无限增长。日期计算统一使用传入的 `Calendar`，
/// 覆盖跨月、跨年与夏令时（按自然日加减而不是固定 86400 秒）。
public struct TopicDayWindow: Equatable, Sendable {

    /// 升序、去重后的自然日起点。
    public let days: [Date]

    public init(days: [Date]) {
        var seen = Set<Date>()
        self.days = days.filter { seen.insert($0).inserted }.sorted()
    }

    public var isEmpty: Bool { days.isEmpty }

    public var count: Int { days.count }

    public func covers(_ day: Date, calendar: Calendar) -> Bool {
        index(of: day, calendar: calendar) != nil
    }

    public func index(of day: Date, calendar: Calendar) -> Int? {
        days.firstIndex { calendar.isDate($0, inSameDayAs: day) }
    }

    /// 以某天为中心，向前后各展开 `radius` 天（含中心日，共 2 * radius + 1 天）。
    public static func initial(center: Date, calendar: Calendar, radius: Int = 60) -> TopicDayWindow {
        let anchor = calendar.startOfDay(for: center)
        let r = max(0, radius)
        var days: [Date] = []
        for offset in stride(from: -r, through: r, by: 1) {
            if let date = calendar.date(byAdding: .day, value: offset, to: anchor) {
                days.append(calendar.startOfDay(for: date))
            }
        }
        return TopicDayWindow(days: days)
    }

    /// 当 `focus` 靠近窗口边缘（`trigger` 天内）时，在对应一侧追加 `chunk` 天；
    /// 不需要扩展时返回 nil。
    public func extended(
        near focus: Date,
        calendar: Calendar,
        chunk: Int = 30,
        trigger: Int = 10
    ) -> TopicDayWindow? {
        guard !days.isEmpty, chunk > 0,
              let index = index(of: focus, calendar: calendar),
              let first = days.first, let last = days.last else { return nil }
        var extra: [Date] = []
        if index <= trigger {
            for offset in stride(from: -chunk, through: -1, by: 1) {
                if let date = calendar.date(byAdding: .day, value: offset, to: first) {
                    extra.append(calendar.startOfDay(for: date))
                }
            }
        }
        if index >= days.count - 1 - trigger {
            for offset in 1...chunk {
                if let date = calendar.date(byAdding: .day, value: offset, to: last) {
                    extra.append(calendar.startOfDay(for: date))
                }
            }
        }
        guard !extra.isEmpty else { return nil }
        return TopicDayWindow(days: days + extra)
    }

    /// 当窗口超过 `2 * radius + 1` 天时，以 `anchor` 为中心裁掉远端；
    /// 无需裁剪时返回 nil。
    public func trimmed(around anchor: Date, calendar: Calendar, radius: Int = 120) -> TopicDayWindow? {
        let r = max(1, radius)
        guard days.count > 2 * r + 1,
              let index = index(of: anchor, calendar: calendar) else { return nil }
        let lower = max(0, index - r)
        let upper = min(days.count - 1, index + r)
        return TopicDayWindow(days: Array(days[lower...upper]))
    }
}
