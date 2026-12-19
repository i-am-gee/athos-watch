import Combine
import Foundation

/// 跨 Tab 的轻量导航路由（review F11）：
/// 用持久在当前会话的 `route` 状态而不是一次性 Notification，
/// 目标视图首次加载/切 Tab 过程中也不会丢失跳转意图；由消费方调用 `consume` 清除。
@MainActor
final class AppNavigation: ObservableObject {

    static let shared = AppNavigation()

    struct Route: Identifiable, Equatable {
        let id = UUID()
        let tab: Int
        let day: Date?
        let commitmentID: UUID?
        let sourceActionID: UUID?
        let topicID: String?
        let opensSettings: Bool
        /// 进入承诺页后直接展开右上角本机加入/待处理弹层（review R13：问题中心「查看承诺」）。
        let opensLocalCommitments: Bool

        init(
            tab: Int,
            day: Date? = nil,
            commitmentID: UUID? = nil,
            sourceActionID: UUID? = nil,
            topicID: String? = nil,
            opensSettings: Bool = false,
            opensLocalCommitments: Bool = false
        ) {
            self.tab = tab
            self.day = day
            self.commitmentID = commitmentID
            self.sourceActionID = sourceActionID
            self.topicID = topicID
            self.opensSettings = opensSettings
            self.opensLocalCommitments = opensLocalCommitments
        }
    }

    @Published var route: Route?

    func openPromises(
        commitmentID: UUID? = nil,
        day: Date? = nil,
        sourceActionID: UUID? = nil,
        showsLocalSheet: Bool = false
    ) {
        route = Route(
            tab: 1,
            day: day.map { Calendar.current.startOfDay(for: $0) },
            commitmentID: commitmentID,
            sourceActionID: sourceActionID,
            opensLocalCommitments: showsLocalSheet
        )
    }

    func openTopics(day: Date, topicID: String? = nil) {
        route = Route(tab: 0, day: Calendar.current.startOfDay(for: day), topicID: topicID)
    }

    func openAudio(day: Date? = nil) {
        route = Route(tab: 2, day: day.map { Calendar.current.startOfDay(for: $0) })
    }

    func openReview(day: Date) {
        route = Route(tab: 3, day: Calendar.current.startOfDay(for: day))
    }

    func openSettings() {
        route = Route(tab: 2, opensSettings: true)
    }

    /// 目标视图处理完跳转后清除，避免重复触发。
    func consume(_ id: UUID) {
        if route?.id == id { route = nil }
    }
}
