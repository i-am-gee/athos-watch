import AVFoundation
import SwiftUI

/// 手表首页（v2.4.0）：一个明确的录音按钮 + 三个可发现的入口。
///
/// 录音状态与结果只由 `RecordingController` 派生，这里只保存展示所需的本轮临时信息
/// （是否启动中、本轮是否听到过人声、停止后的短暂反馈），不保存第二份权威数据。
struct RootView: View {

    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var router: WatchRouter

    @StateObject private var ledger = WatchLedger.shared
    @StateObject private var link = WatchLink.shared
    @StateObject private var library = SegmentStore()

    /// 手腕放下、屏幕进入低亮度（Always-On）后 SwiftUI 自动置真。
    @Environment(\.isLuminanceReduced) private var luminanceReduced

    @AppStorage("athos.watch.recordingIntroSeen") private var introSeen = false
    @AppStorage("athos.watch.hasListenedOnce") private var hasListenedOnce = false

    @State private var isStarting = false
    @State private var hasDetectedSpeech = false
    /// 本轮出现过任何错误（权限、启动、写入、中断）后，停止时不再展示「录音已保存」。
    @State private var hadErrorThisSession = false
    @State private var notice: RecordingNotice = .none
    @State private var showIntro = false
    @State private var noticeTask: Task<Void, Never>?

    private var livePhase: RecordingPhase {
        WatchPresentation.livePhase(controller)
    }

    private var viewState: RecordingViewState {
        WatchPresentation.recordingState(
            controller: controller,
            isStarting: isStarting,
            hasDetectedSpeech: hasDetectedSpeech,
            notice: notice,
            hasListenedOnce: hasListenedOnce
        )
    }

    private var cards: [PromiseCardModel] {
        WatchPresentation.split(ledger)
    }

    private var errorTitle: String {
        // 保存结算问题使用结构化标题（P1-R4-01）：标题与正文结论一致，
        // 不再靠中文关键词推断；过程提示（中断/权限/启动）仍走下面的兜底映射。
        if let structured = controller.errorTitle { return structured }
        let message = controller.errorMessage ?? ""
        if message.contains("权限") || message.contains("麦克风") { return WatchCopy.errorMicTitle }
        if message.contains("中断") { return WatchCopy.errorInterruptedTitle }
        if message.contains("部分录音") { return WatchCopy.errorPartialSaveTitle }
        if message.contains("文件") || message.contains("保存") || message.contains("写入") { return WatchCopy.errorSaveTitle }
        return WatchCopy.errorStartTitle
    }

    var body: some View {
        let activeCards = cards
        HomeContent(
            state: viewState,
            showsFirstRunTagline: !introSeen,
            activeCount: activeCards.count,
            syncPendingCount: link.pendingCount,
            onStart: requestStart,
            onStop: stopRecording,
            onOpenPromises: { router.push(.promises) },
            onOpenReview: { router.push(.review) },
            onOpenSync: { router.push(.sync) }
        )
        .background(AthosTheme.background)
        .onAppear {
            library.reload()
            // 蓝牙通道在这里激活：主屏是唯一必然被创建过的视图，
            // 放这里能保证「录完就发」不需要用户额外点任何东西。
            WatchLink.shared.activate()
            // 已经授权过的老用户升级后不重复弹出首次说明。
            if !introSeen && AVAudioApplication.shared.recordPermission == .granted {
                introSeen = true
            }
        }
        .onDisappear {
            // 离开首页（进入子页或页面销毁）时同时清掉临时保存提示，
            // 避免返回首页仍看到上一次的「录音已保存」（P2-01）。
            noticeTask?.cancel()
            notice = .none
        }
        .onChange(of: luminanceReduced) { _, reduced in
            // 进入低亮度（AOD）时收起系统弹层（首次说明 sheet / 错误弹窗）；
            // 隐私替换由 LiveWatchRoot 在全导航层统一处理。
            if reduced {
                // 只收起弹层，不清空错误本身：抬腕恢复后用户仍需看到刚才的失败原因。
                showIntro = false
            }
        }
        .onChange(of: controller.gateState) { _, newValue in
            if newValue == .recording {
                hasDetectedSpeech = true
            }
        }
        .onChange(of: controller.errorMessage) { _, newValue in
            if newValue != nil {
                hadErrorThisSession = true
            }
        }
        .onChange(of: controller.isRunning) { wasRunning, isRunning in
            if isRunning {
                hasDetectedSpeech = false
                notice = .none
            } else if wasRunning {
                hasListenedOnce = true
                handleStopped()
            }
        }
        .onChange(of: controller.segmentCount) { _, _ in
            library.reload()
            // 只有切片收尾（满 10 分钟 / 手动停止）才会计数变化，所以这里
            // 天然就是「每 10 分钟发一次」。静默不再触发收片，见 SonicGate。
            WatchLink.shared.syncPending()
        }
        .sheet(isPresented: $showIntro) {
            RecordingIntroView(
                onContinue: {
                    showIntro = false
                    introSeen = true
                    beginRecording()
                },
                onCancel: {
                    showIntro = false
                    introSeen = true
                }
            )
        }
        .alert(errorTitle, isPresented: errorBinding) {
            Button(WatchCopy.errorAcknowledge, role: .cancel) {
                controller.errorMessage = nil
            }
        } message: {
            Text(controller.errorMessage ?? "")
        }
    }

    // MARK: - 录音控制

    private func requestStart() {
        guard !isStarting, !controller.isRunning else { return }
        noticeTask?.cancel()
        notice = .none
        if !introSeen {
            if AVAudioApplication.shared.recordPermission == .granted {
                introSeen = true
            } else {
                showIntro = true
                return
            }
        }
        beginRecording()
    }

    private func beginRecording() {
        guard !isStarting, !controller.isRunning else { return }
        isStarting = true
        hasDetectedSpeech = false
        hadErrorThisSession = false
        notice = .none
        Task {
            await controller.start()
            isStarting = false
        }
    }

    private func stopRecording() {
        controller.stop()
    }

    /// 停止后的反馈：有片段且无错误 → 「录音已保存」约 3 秒；
    /// 无片段 → 「没有录到人声」；有写入/中断错误时不展示保存成功。
    private func handleStopped() {
        guard controller.errorMessage == nil,
              !hadErrorThisSession,
              !controller.lastSessionSaveFailed else { return }
        if controller.lastSessionProducedSegments {
            let seconds = controller.lastSessionSeconds
            notice = .saved(seconds: seconds)
            noticeTask?.cancel()
            noticeTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                if case .saved = notice {
                    notice = .none
                }
            }
        } else {
            notice = .noSpeech
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { controller.errorMessage != nil && !luminanceReduced },
            set: { if !$0 && !luminanceReduced { controller.errorMessage = nil } }
        )
    }
}
