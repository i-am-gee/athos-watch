import Foundation

public extension Notification.Name {
    /// 运行日志被用户清空（删除）后广播，供问题中心同步消警。
    static let diagnosticLogDidClear = Notification.Name("athos.diagnostic.log.didClear")
}

/// 面向用户的运行日志与活跃问题模型。
///
/// 历史日志（`LinkLog` 的持久内容）只说明发生过什么；当前是否有待处理问题由
/// 业务状态实时推导（`ActiveIssueList`），两者不混用，也不通过历史日志推断故障是否仍在。

public enum DiagnosticLevel: String, Codable, CaseIterable, Comparable {
    case info
    case warning
    case error

    public var label: String {
        switch self {
        case .info: return "信息"
        case .warning: return "提醒"
        case .error: return "错误"
        }
    }

    private var rank: Int {
        switch self {
        case .info: return 0
        case .warning: return 1
        case .error: return 2
        }
    }

    public static func < (lhs: DiagnosticLevel, rhs: DiagnosticLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum DiagnosticCategory: String, Codable, CaseIterable {
    case recording
    case sync
    case transcription
    case topic
    case commitment
    case model
    case audioClip
    case comic
    case storage
    case other

    public var label: String {
        switch self {
        case .recording: return "录音"
        case .sync: return "同步"
        case .transcription: return "转写"
        case .topic: return "话题"
        case .commitment: return "承诺"
        case .model: return "模型"
        case .audioClip: return "语音切片"
        case .comic: return "漫画"
        case .storage: return "存储"
        case .other: return "其他"
        }
    }
}

public struct DiagnosticLogEntry: Identifiable, Equatable {
    public let id: String
    public let timestamp: Date
    public let level: DiagnosticLevel
    public let category: DiagnosticCategory
    public let message: String

    public init(
        id: String? = nil,
        timestamp: Date,
        level: DiagnosticLevel,
        category: DiagnosticCategory,
        message: String
    ) {
        self.id = id ?? "\(Int(timestamp.timeIntervalSince1970 * 1000))-\(message)"
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

public enum DiagnosticLogParser {

    /// 解析 `LinkLog` 文本行（ISO8601 时间 + 两个空格 + 消息），并做展示前脱敏与分级。
    private static let stampedFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// 解析一行日志前缀的 ISO8601 时间（带或不带毫秒）；解析失败返回 nil。
    public static func timestamp(inLine line: String) -> Date? {
        guard let separator = line.range(of: "  ") else { return nil }
        let stamp = String(line[..<separator.lowerBound])
        return stampedFormatter.date(from: stamp) ?? plainFormatter.date(from: stamp)
    }

    public static func parse(_ text: String, now: Date = Date()) -> [DiagnosticLogEntry] {
        var entries: [DiagnosticLogEntry] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let separator = line.range(of: "  ") else { continue }
            let message = String(line[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !message.isEmpty else { continue }
            guard let timestamp = timestamp(inLine: line) else { continue }
            let redacted = redact(message)
            entries.append(DiagnosticLogEntry(
                timestamp: timestamp,
                level: level(for: redacted),
                category: category(for: redacted),
                message: redacted
            ))
        }
        return entries.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
            return lhs.id < rhs.id
        }
    }

    public static func level(for message: String) -> DiagnosticLevel {
        let errors = ["失败", "错误", "损坏", "只读", "无法", "未能", "拒绝", "冲突", "异常", "丢失"]
        if errors.contains(where: { message.contains($0) }) { return .error }
        let warnings = ["缺片", "缺口", "过期", "重试", "降级", "等待", "未完成", "不可用", "部分"]
        if warnings.contains(where: { message.contains($0) }) { return .warning }
        return .info
    }

    public static func category(for message: String) -> DiagnosticCategory {
        if message.contains("话题") { return .topic }
        if message.contains("语义模型") || message.contains("模型") { return .model }
        if message.contains("Whisper") || message.contains("转写") || message.contains("语言") { return .transcription }
        if message.contains("承诺") || message.contains("outbox") || message.contains("Outbox") { return .commitment }
        if message.contains("漫画") || message.contains("Comic") { return .comic }
        if message.contains("切片") || message.contains("裁剪") || message.contains("导出") { return .audioClip }
        if message.contains("录音") || message.contains("音频") { return .recording }
        if message.contains("同步") || message.contains("账本") || message.contains("手表") || message.contains("链路") {
            return .sync
        }
        if message.contains("存储") || message.contains("写盘") || message.contains("备份") || message.contains("文件") {
            return .storage
        }
        return .other
    }

    /// 展示前脱敏：移除本地路径、UUID、联系电话、邮箱、身份证号、过长的标识与中英文真实文件名，
    /// 保留可理解的错误原因。业务正文（姓名、会议内容、待办原文）不依赖此兜底，调用方只记录事件代码/数量。
    /// 错误分类代码（domain + code），用于日志只记录错误类型而不写入可能含路径/正文的描述。
    public static func errorCode(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain)#\(ns.code)"
    }

    public static func redact(_ message: String) -> String {
        var result = message
        let patterns: [(String, String)] = [
            (#"file://[^\s，。；、]+"#, "[本地路径]"),
            (#"/Users/[^\s，。；、]+"#, "[本地路径]"),
            (#"/var/mobile/[^\s，。；、]+"#, "[本地路径]"),
            (#"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#, "[标识]"),
            (#"\b[0-9A-Fa-f]{24,}\b"#, "[标识]"),
            // 真实文件名（模型/音频/记录等扩展名，含中文文件名）不进入日志
            (#"(?<![A-Za-z0-9_/\u4E00-\u9FFF\-])[A-Za-z0-9_\-\u4E00-\u9FFF]{1,80}\.(?:json|m4a|wav|mp3|log|txt|plist|bin|safetensors|mlmodelc|dat|db|sqlite|jpg|jpeg|png)"#, "[文件]"),
            // 手机号 / 座机号 / 身份证号 / 邮箱
            (#"(?<!\d)1[3-9]\d{9}(?!\d)"#, "[号码]"),
            (#"(?<!\d)0\d{2,3}-\d{7,8}(?!\d)"#, "[号码]"),
            (#"(?<!\d)\d{17}[\dXx](?!\d)"#, "[号码]"),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "[邮箱]"),
            // 带字段标签的中文姓名与引号内的会议/对话内容
            (#"(?:说话人|发言人|姓名|联系人|受访人|负责人)[：:]\s*[\u4E00-\u9FFF·]{2,8}"#, "[姓名]"),
            (#"[「“][^」”]{1,200}[」”]"#, "[内容]")
        ]
        for (pattern, replacement) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: replacement)
        }
        return result
    }
}

/// 运行日志保留策略：最近 7 天、最多 2000 条、总量不超过 2 MiB，先达到者为准。
/// 纯函数只做文本裁剪，不触碰业务数据、活跃问题或待同步命令。
public enum DiagnosticLogRetention {
    public static let maxAge: TimeInterval = 7 * 24 * 3600
    public static let maxEntries = 2000
    public static let maxBytes = 2 * 1024 * 1024

    public static func prune(
        _ text: String,
        now: Date = Date(),
        maxAge: TimeInterval = maxAge,
        maxEntries: Int = maxEntries,
        maxBytes: Int = maxBytes
    ) -> String {
        guard !text.isEmpty else { return "" }
        let cutoff = now.addingTimeInterval(-maxAge)
        var lines: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard !line.isEmpty else { continue }
            if let timestamp = DiagnosticLogParser.timestamp(inLine: line), timestamp < cutoff { continue }
            lines.append(line)
        }
        if maxEntries > 0, lines.count > maxEntries {
            lines = Array(lines.suffix(maxEntries))
        }
        // 按 UTF-8 字节预算从最旧的条目开始淘汰
        var total = lines.reduce(0) { $0 + $1.utf8.count + 1 }
        var drop = 0
        while total > maxBytes, drop < lines.count {
            total -= lines[drop].utf8.count + 1
            drop += 1
        }
        if drop > 0 { lines.removeFirst(drop) }
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + "\n"
    }
}

public enum IssueSeverity: Int, Comparable {
    case warning = 1
    case critical = 2

    public var label: String {
        switch self {
        case .warning: return "提醒"
        case .critical: return "需要处理"
        }
    }

    public static func < (lhs: IssueSeverity, rhs: IssueSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum IssueActionKind: String, Equatable {
    case organize
    case openAudio
    case openSettings
    case recoverStorage
    case openPromises
    case openLog
}

public struct ActiveIssue: Identifiable, Equatable {
    public let id: String
    public let severity: IssueSeverity
    public let title: String
    public let detail: String
    public let category: DiagnosticCategory
    public let actionTitle: String?
    public let actionKind: IssueActionKind?
    public let occurredAt: Date?

    public init(
        id: String,
        severity: IssueSeverity,
        title: String,
        detail: String,
        category: DiagnosticCategory,
        actionTitle: String? = nil,
        actionKind: IssueActionKind? = nil,
        occurredAt: Date? = nil
    ) {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.category = category
        self.actionTitle = actionTitle
        self.actionKind = actionKind
        self.occurredAt = occurredAt
    }
}

public enum ActiveIssueList {

    /// 去重、按严重程度与最近发生时间排序；收起后仍能展开看到所有待处理问题。
    public static func normalize(_ issues: [ActiveIssue]) -> [ActiveIssue] {
        var byID: [String: ActiveIssue] = [:]
        for issue in issues {
            if let existing = byID[issue.id] {
                if issue.severity > existing.severity
                    || (issue.occurredAt ?? .distantPast) > (existing.occurredAt ?? .distantPast) {
                    byID[issue.id] = issue
                }
            } else {
                byID[issue.id] = issue
            }
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            let lDate = lhs.occurredAt ?? .distantPast
            let rDate = rhs.occurredAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.id < rhs.id
        }
    }

    public static func highestSeverity(_ issues: [ActiveIssue]) -> IssueSeverity? {
        issues.map(\.severity).max()
    }
}
