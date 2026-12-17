import SwiftUI

/// 手表端统一导航路径。所有页面跳转都走这里，方便「返回录音控制」一键回到首页。
enum WatchRoute: Hashable {
    case promises
    case review
    case sync
    case library
    case promiseDetail(UUID)
    case segmentDetail(URL)
}

@MainActor
final class WatchRouter: ObservableObject {
    @Published var path: [WatchRoute]

    init(initial: [WatchRoute] = []) {
        path = initial
    }

    func push(_ route: WatchRoute) {
        path.append(route)
    }

    func pop() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    func popToRoot() {
        guard !path.isEmpty else { return }
        path.removeAll()
    }
}
