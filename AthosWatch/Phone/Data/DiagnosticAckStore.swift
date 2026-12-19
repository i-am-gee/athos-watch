import Combine
import Foundation

/// 日志类告警的已读集合（持久化到 UserDefaults）。
/// 只保存 `DiagnosticAckPolicy.key(for:)` 生成的短键，不保存日志正文、原话或任何业务内容。
@MainActor
final class DiagnosticAckStore: ObservableObject {

    static let shared = DiagnosticAckStore()

    static let defaultsKey = "athos.diagnostic.ack.v1"

    @Published private(set) var keys: Set<String>

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.keys = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    /// 这条问题是否已被查看日志后消警（非日志类问题永远返回 false）。
    func isAcknowledged(_ issue: ActiveIssue) -> Bool {
        guard DiagnosticAckPolicy.isLogBound(issue) else { return false }
        return keys.contains(DiagnosticAckPolicy.key(for: issue))
    }

    /// 查看或清空日志后调用：把当前日志类问题记为已读并落盘。
    func acknowledge(_ issues: [ActiveIssue]) {
        let next = DiagnosticAckPolicy.acknowledgedKeys(afterViewing: issues, existing: keys)
        guard next != keys else { return }
        keys = next
        defaults.set(Array(next).sorted(), forKey: Self.defaultsKey)
    }
}
