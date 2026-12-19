import Foundation

/// 蓝牙链路的日志。
///
/// 模拟器上 `print` 抓不到（`simctl launch --console` 只回放系统日志），
/// 所以链路验证的每一步都写进各自容器里的 `Documents/link.log`，
/// 再用 `simctl get_app_container` 取出来对齐看。手表一份、手机一份，
/// 时间戳用的是同一个时钟，能直接拼成一条时间线。
///
/// 隐私与格式约定（review R04/R05）：
/// - 时间统一写成完整 ISO 8601（含日期、毫秒与时区），与 `DiagnosticLogParser` 解析格式一致；
/// - 写入前强制脱敏；调用方只应记录事件代码、数量和耗时等安全字段；
/// - 历史日志在首次写入/每日首次读写时归一化：重新脱敏并把旧版纯时间格式（无日期）行丢弃；
/// - 保留策略 7 天 / 2000 条 / 2 MiB，每日首次读写与超过 64KB 时触发裁剪，不依赖文件大小。
enum LinkLog {

    static var fileURL: URL {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return directory.appendingPathComponent("link.log")
    }

    private static let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds, .withTimeZone]
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static var lastNormalizedDay: [String: String] = [:]

    static func write(_ message: String, to url: URL = fileURL, now: Date = Date()) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        normalizeExistingIfNeeded(at: url, now: now)
        let line = stamp.string(from: now) + "  " + DiagnosticLogParser.redact(message) + "\n"
        guard let data = line.data(using: .utf8) else { return }
        // 写日志失败不得阻断录音/承诺/转写等业务：所有文件操作均为尽力而为。
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
        pruneIfNeeded(at: url, now: now)
    }

    /// 每日首次写入时归一化已有日志：重新脱敏、丢弃旧版无日期时间行并按保留策略裁剪（即使文件小于 64KB）。
    static func normalizeExistingIfNeeded(at url: URL = fileURL, now: Date = Date()) {
        let key = dayFormatter.string(from: now)
        guard lastNormalizedDay[url.path] != key else { return }
        lastNormalizedDay[url.path] = key
        _ = sanitizeExisting(at: url, now: now)
    }

    /// 把已有日志重新脱敏并裁剪；无法解析完整 ISO 时间的旧格式行（含旧版纯时间行）直接丢弃。
    @discardableResult
    static func sanitizeExisting(at url: URL = fileURL, now: Date = Date()) -> Bool {
        guard let current = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let normalized = normalize(current, now: now)
        guard normalized != current else { return false }
        return (try? normalized.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    /// 纯文本归一化：保留完整 ISO 时间前缀，重新脱敏消息正文，再按保留策略裁剪。
    static func normalize(_ text: String, now: Date = Date()) -> String {
        var lines: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let separator = line.range(of: "  "),
                  DiagnosticLogParser.timestamp(inLine: line) != nil else { continue }
            let message = DiagnosticLogParser.redact(
                String(line[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            )
            guard !message.isEmpty else { continue }
            lines.append(String(line[..<separator.lowerBound]) + "  " + message)
        }
        guard !lines.isEmpty else { return "" }
        return DiagnosticLogRetention.prune(lines.joined(separator: "\n") + "\n", now: now)
    }

    /// 超过 64 KB 时再次按保留策略裁剪，避免调试日志无限增长挤占空间。
    static func pruneIfNeeded(at url: URL = fileURL, now: Date = Date()) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, size.intValue > 64_000 else { return }
        _ = sanitizeExisting(at: url, now: now)
    }

    static func read(from url: URL = fileURL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    static func clear(_ url: URL = fileURL) {
        try? FileManager.default.removeItem(at: url)
        lastNormalizedDay.removeValue(forKey: url.path)
    }
}
