import Foundation

/// 日志类告警（动作是「查看运行日志」的问题）的消警规则。
///
/// 这类告警来自运行过程中的诊断补充提示（整理降级说明、存储异常记录等），
/// 用户无法直接「处理」它们，只是查看日志确认发生了什么。因此：
///   - 用户打开过运行日志（或清空了日志）后，当前这批日志类告警视为已读，不再告警；
///   - 消警按「问题 id + 正文」持久化：内容不变就不重复告警，出现新的正文仍会重新提醒；
///   - 只影响动作是 `.openLog` 的问题；存储只读（`.recoverStorage`）、整理失败（`.organize`）
///     等可操作告警永远不消警，业务状态恢复后由 `ActiveIssueCoordinator` 自然清出。
public enum DiagnosticAckPolicy {

    /// 最多保留的已读键数量（仅日志类提示，数量很少；防止极端情况下无限增长）。
    public static let maxStoredKeys = 200

    /// 是否属于「日志类告警」：只有动作入口是查看运行日志的问题才允许查看后消警。
    public static func isLogBound(_ issue: ActiveIssue) -> Bool {
        issue.actionKind == .openLog
    }

    /// 稳定的已读键：同一问题 id 且正文相同视为同一条提示；正文变化视为新提示。
    public static func key(for issue: ActiveIssue) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        func feed(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
        }
        feed(issue.id)
        feed("\n")
        feed(issue.title)
        feed("\n")
        feed(issue.detail)
        return "\(issue.id)-\(String(format: "%016llx", hash))"
    }

    /// 查看日志/清空日志后更新已读集合：把当前所有日志类告警记为已读，忽略其他类型。
    public static func acknowledgedKeys(afterViewing issues: [ActiveIssue], existing: Set<String>) -> Set<String> {
        var next = existing
        for issue in issues where isLogBound(issue) {
            next.insert(key(for: issue))
        }
        if next.count > maxStoredKeys {
            let sorted = next.sorted()
            next = Set(sorted.suffix(maxStoredKeys))
        }
        return next
    }

    /// 界面与问题中心实际展示的问题：过滤掉已读的日志类告警；其余问题原样保留。
    public static func visible(_ issues: [ActiveIssue], acknowledged: Set<String>) -> [ActiveIssue] {
        issues.filter { issue in
            guard isLogBound(issue) else { return true }
            return !acknowledged.contains(key(for: issue))
        }
    }
}
