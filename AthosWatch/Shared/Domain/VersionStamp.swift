import Foundation

/// 按「日期 + 当前时间戳」规则生成的项目版本号。
///
/// 格式固定 10 位数字：`HHssyyMMdd`
/// - `HH`：24 小时制的小时（00–23），表示版本产生的小时；
/// - `ss`：该小时内的版本序号（00–99）：当小时第一版为 `00`，同一小时再发版依次 `01`、`02`……；
/// - `yyMMdd`：日期（两位年 + 两位月 + 两位日）。
///
/// 示例：`0900261217` = 09 时第 00 版，2026 年 12 月 17 日。
/// 同一小时第二版：`0901261217`；第三版：`0902261217`。
///
/// 注意：格式遵循示例顺序——时间戳（`HHss`）在前、日期（`yyMMdd`）在后。
struct VersionStamp: Equatable, CustomStringConvertible {

    /// 10 位数字字符串，如 `0900261217`
    let value: String
    let hour: Int
    /// 同一小时内的序号（0 表示第一版）
    let sequence: Int
    let year: Int
    let month: Int
    let day: Int

    var description: String { value }

    init?(value: String) {
        let chars = Array(value)
        guard chars.count == 10, chars.allSatisfy({ $0.isNumber && $0.isASCII }),
              let hour = Int(String(chars[0...1])),
              let sequence = Int(String(chars[2...3])),
              let year = Int(String(chars[4...5])),
              let month = Int(String(chars[6...7])),
              let day = Int(String(chars[8...9])),
              (0...23).contains(hour), (0...99).contains(sequence),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        self.value = value
        self.hour = hour
        self.sequence = sequence
        self.year = year
        self.month = month
        self.day = day
    }

    /// 该版本所属的「日期 + 小时」槽位（`yyMMddHH`），同槽位内序号递增。
    var hourSlot: String { String(format: "%02d%02d%02d%02d", year, month, day, hour) }
}

enum VersionStampError: Error, Equatable {
    /// 当前小时 00–99 共 100 个序号已全部用完，需等到下一小时再生成，避免重复或进位污染小时位。
    case hourlySequenceExhausted(hourSlot: String)
    /// 传入的日期无法在当前日历中解析出年月日时分。
    case invalidDate(Date)
}

enum VersionStampGenerator {

    /// 生成下一个版本号。`issued` 为已经发布过的版本号（顺序无关，非法值忽略）。
    ///
    /// 规则：
    /// 1. 取 `date` 所在小时的 `HH` 与 `yyMMdd`；
    /// 2. 在 `issued` 中筛出同一「日期 + 小时」槽位的版本，取最大序号 + 1；
    /// 3. 该小时尚未发过版则从 `00` 开始；
    /// 4. 序号超过 `99`（即每小时最多 100 个版本）时抛 `hourlySequenceExhausted`，不自动回绕。
    static func next(
        at date: Date = Date(),
        issued: [String] = [],
        calendar: Calendar = .current
    ) throws -> VersionStamp {
        let components = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        guard let fullYear = components.year,
              let month = components.month,
              let day = components.day,
              let hour = components.hour else {
            throw VersionStampError.invalidDate(date)
        }
        let year = ((fullYear % 100) + 100) % 100
        let slot = String(format: "%02d%02d%02d", year, month, day)

        let usedSequences = issued.compactMap { raw -> Int? in
            guard let stamp = VersionStamp(value: raw),
                  stamp.year == year, stamp.month == month, stamp.day == day,
                  stamp.hour == hour else { return nil }
            return stamp.sequence
        }
        let nextSequence = (usedSequences.max() ?? -1) + 1
        guard nextSequence <= 99 else {
            throw VersionStampError.hourlySequenceExhausted(hourSlot: "\(slot)\(String(format: "%02d", hour))")
        }
        let value = String(format: "%02d%02d%@", hour, nextSequence, slot)
        return VersionStamp(value: value)!
    }

    /// 便捷入口：只传上一个版本号。同一小时则序号 +1，否则从 `00` 开始。
    static func next(
        at date: Date = Date(),
        previous: String?,
        calendar: Calendar = .current
    ) throws -> VersionStamp {
        try next(at: date, issued: previous.map { [$0] } ?? [], calendar: calendar)
    }

    /// 界面/Info.plist 展示文本：保持 `v` 前缀风格，如 `v0900261217`。
    static func display(_ stamp: VersionStamp) -> String {
        "v\(stamp.value)"
    }
}
