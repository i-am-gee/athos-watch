import Foundation

/// 首页时间线的纯数据计算：一周哪几天、每个小时的活动量、当天有哪些承诺、
/// 卡片上的时间范围文案。放在 Shared 里是为了让 `make promises` 能直接断言，
/// 界面只负责画。
enum Timeline {

    /// 时间线上的一段录音：从 `start` 起持续 `seconds` 秒。
    struct Span: Equatable {
        let start: Date
        let seconds: Double

        init(start: Date, seconds: Double) {
            self.start = start
            self.seconds = seconds
        }
    }

    /// 包含 `day` 的那一周，周一开头，共 7 天。周条与「上一周 / 下一周」都靠它。
    static func weekDays(containing day: Date, calendar: Calendar) -> [Date] {
        let startOfDay = calendar.startOfDay(for: day)
        let weekday = calendar.component(.weekday, from: startOfDay) // 1 = 周日 … 7 = 周六
        let daysFromMonday = (weekday + 5) % 7                      // 周一 → 0，周日 → 6
        guard let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfDay) else {
            return [startOfDay]
        }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: monday) }
    }

    /// 一天的 24 个小时桶：每桶是该小时里发生的录音秒数。
    ///
    /// 跨小时的片段按整点切开分别计入（10:55 开始录 10 分钟 → 10 点记 5 分钟、11 点记 5 分钟）；
    /// 跨午夜的片段只算落在 `day` 当天的部分；时长 ≤ 0 的片段不计。
    static func hourlySeconds(spans: [Span], on day: Date, calendar: Calendar) -> [Double] {
        var buckets = [Double](repeating: 0, count: 24)
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return buckets }

        for span in spans where span.seconds > 0 {
            let end = min(span.start.addingTimeInterval(span.seconds), dayEnd)
            var cursor = max(span.start, dayStart)
            while cursor < end {
                guard let hourEnd = calendar.dateInterval(of: .hour, for: cursor)?.end, hourEnd > cursor else { break }
                let boundary = min(hourEnd, end)
                let hour = calendar.component(.hour, from: cursor)
                if hour >= 0, hour < 24 {
                    buckets[hour] += boundary.timeIntervalSince(cursor)
                }
                cursor = boundary
            }
        }
        return buckets
    }

    /// 某天记下的承诺：`createdAt` 落在这一天，按时间正序。
    static func commitments(on day: Date, from commitments: [Commitment], calendar: Calendar) -> [Commitment] {
        commitments
            .filter { calendar.isDate($0.createdAt, inSameDayAs: day) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// 记忆范围：只保留落在 [startHour, endHour) 内的事；0 点到 24 点表示全天。
    /// 允许跨夜（如 22:00-06:00：hour ≥ 22 或 hour < 6）。
    static func withinMemoryRange(_ date: Date, startHour: Int, endHour: Int, calendar: Calendar) -> Bool {
        if startHour <= 0, endHour >= 24 { return true }
        let hour = calendar.component(.hour, from: date)
        if startHour <= endHour {
            return hour >= startHour && hour < endHour
        }
        return hour >= startHour || hour < endHour
    }

    /// 卡片顶部的时间小字：「05:20-06:45」。起止在同一分钟（比如只有一句话）时只写一个时刻。
    static func rangeLabel(from start: Date, to end: Date, calendar: Calendar) -> String {
        let a = clock(start, calendar: calendar)
        let b = clock(end, calendar: calendar)
        return a == b ? a : "\(a)-\(b)"
    }

    private static func clock(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
