import SwiftUI

/// v2.4.0 手表端入口。
///
/// 实时分支由 `LiveWatchRoot` 持有唯一的 `RecordingController` 与 `WatchRouter`；
/// DEBUG 场景分支使用独立的内存演示数据，不创建真实录音控制器，
/// 不写真实账本、不启动麦克风、不向手机发送演示数据。
@main
struct AthosWatchApp: App {

    init() {
        // 先判定启动模式，再初始化任何真实服务（P1-06）：
        // 演示场景只走内存数据，绝不触碰真实账本（load/迁移/备份/隔离）、
        // 真实蓝牙链路或真实文件。
        #if DEBUG
        if WatchPreviewConfig.current != nil {
            return
        }
        #endif

        // 必须在启动时就建起来。转写回调是在 WatchLedger 的 init 里挂到
        // WatchLink 上的——如果它一直没被创建，手机发回来的文本会被静默丢弃。
        _ = WatchLedger.shared

        #if DEBUG
        // 链路自检：不依赖用户点任何东西，启动就把通道拉起来并补发积压的段。
        // 与演示场景互斥（上面已对演示模式提前返回）。
        if ProcessInfo.processInfo.arguments.contains("-linkProbe") {
            Task { @MainActor in
                LinkLog.write("探针：启动")
                WatchLink.shared.activate()
                for round in 1...12 {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    let queued = WatchLink.shared.syncPending()
                    LinkLog.write("探针：第 \(round) 轮 queued=\(queued) pending=\(WatchLink.shared.pendingCount) reachable=\(WatchLink.shared.isReachable)")
                    WatchLedger.shared.push()
                }
            }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            launchContent
        }
    }

    @ViewBuilder
    private var launchContent: some View {
        #if DEBUG
        if let preview = WatchPreviewConfig.current {
            PreviewScenarioRoot(config: preview)
        } else if ProcessInfo.processInfo.arguments.contains("-openPromises") {
            LiveWatchRoot(initialPath: [.promises])
        } else if ProcessInfo.processInfo.arguments.contains("-openSegments") {
            LiveWatchRoot(initialPath: [.library])
        } else {
            LiveWatchRoot()
        }
        #else
        LiveWatchRoot()
        #endif
    }
}

/// 实时分支容器：唯一持有录音控制器与导航路径的视图。
///
/// AOD 隐私保护放在导航容器层（P1-01）：无论当前在首页还是承诺列表 / 详情 /
/// 复盘 / 同步 / 录音页，只要进入低亮度就整屏替换为允许展示的录音状态与分钟级
/// 时长；抬腕后导航栈与页面状态保留，回到原页面。
struct LiveWatchRoot: View {
    @StateObject private var router: WatchRouter
    @StateObject private var controller = RecordingController()

    @Environment(\.isLuminanceReduced) private var luminanceReduced

    init(initialPath: [WatchRoute] = []) {
        _router = StateObject(wrappedValue: WatchRouter(initial: initialPath))
    }

    /// 模拟器里无法手动压腕，用 `-dimmed` 强制进入 AOD（仅 DEBUG）。
    private var forcedDimmed: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-dimmed")
        #else
        false
        #endif
    }

    private var isDimmed: Bool { luminanceReduced || forcedDimmed }

    var body: some View {
        ZStack {
            NavigationStack(path: $router.path) {
                RootView()
                    .navigationDestination(for: WatchRoute.self) { route in
                        switch route {
                        case .promises:
                            PromisesView()
                        case .review:
                            WeeklyReviewView()
                        case .sync:
                            SyncStatusView()
                        case .library:
                            WatchLibraryView()
                        case .promiseDetail(let id):
                            PromiseDetailView(commitmentID: id)
                        case .segmentDetail(let url):
                            SegmentDetailView(url: url)
                        }
                    }
            }
            .environmentObject(controller)
            .environmentObject(router)
            // 保留导航栈与页面状态，但低亮度时完全不可见、不可点、不朗读。
            .opacity(isDimmed ? 0 : 1)
            .allowsHitTesting(!isDimmed)
            .accessibilityHidden(isDimmed)

            if isDimmed {
                DimmedRecordingContent(
                    phase: WatchPresentation.livePhase(controller),
                    seconds: controller.sessionSeconds
                )
                .ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
    }
}
