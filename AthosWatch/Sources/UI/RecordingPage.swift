import SwiftUI

/// 子页面统一容器（P1-08）：录音期间在顶部显示状态条，一点回到首页录音控制；
/// 详情页、空态与列表页共用同一实现，避免遗漏。
struct RecordingPage<Content: View>: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var router: WatchRouter
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            if controller.isRunning {
                RecordingBanner(
                    phase: WatchPresentation.livePhase(controller),
                    seconds: controller.sessionSeconds
                ) {
                    router.popToRoot()
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .padding(.bottom, 4)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(AthosTheme.background)
    }
}
