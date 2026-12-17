import SwiftUI

/// 首页主体：标记、状态、唯一主操作、三个可发现入口。
/// 纯展示组件：数据来自 `RecordingViewState` 与各计数，不直接持有任何 store。
struct HomeContent: View {
    let state: RecordingViewState
    let showsFirstRunTagline: Bool
    let activeCount: Int
    let syncPendingCount: Int
    let onStart: () -> Void
    let onStop: () -> Void
    let onOpenPromises: () -> Void
    let onOpenReview: () -> Void
    let onOpenSync: () -> Void

    private var promiseTotal: Int { activeCount }

    private var markColor: Color {
        switch state.phase {
        case .idle: return AthosTheme.brand
        case .starting: return AthosTheme.brand.opacity(0.55)
        case .listening: return AthosTheme.listening
        case .recording: return AthosTheme.recording
        case .interrupted: return AthosTheme.warning
        }
    }

    private var statusColor: Color {
        switch state.phase {
        case .recording: return AthosTheme.recording
        case .interrupted: return AthosTheme.warning
        default: return AthosTheme.listening
        }
    }

    private var statusText: String { state.phase.title }

    private var hintText: String? {
        switch state.phase {
        case .interrupted:
            return WatchCopy.interruptedHint
        case .listening:
            if state.waitingForSpeech { return WatchCopy.noSpeechListening }
            if state.firstTimeListening { return WatchCopy.listeningFirstHint }
            return nil
        default:
            return nil
        }
    }

    private var hintIsWarning: Bool {
        state.phase == .interrupted || (state.phase == .listening && state.waitingForSpeech)
    }

    private var accessibilityStatus: String {
        let duration = WatchCopy.aodDuration(state.sessionSeconds)
        switch state.phase {
        case .recording: return "正在录音，已开启 \(duration)"
        case .interrupted: return WatchCopy.interrupted
        default: return "麦克风已开启，正在监听，已开启 \(duration)"
        }
    }

    private var promiseSubtitle: String {
        activeCount > 0 ? "接下来 \(activeCount) 条" : WatchCopy.promisesSubtitle
    }

    private var promisesAccessibilityLabel: String {
        activeCount > 0 ? "答应了什么，接下来 \(activeCount) 条" : "答应了什么"
    }

    var body: some View {
        GeometryReader { geo in
            // 录音进行中（监听 / 录音 / 中断）时收紧标记与留白，优先让停止按钮在 42mm 首屏完整可见（P2-05）。
            let active = state.phase.isActive
            let markWidth: CGFloat = active ? 38 : (geo.size.width >= 190 ? 58 : 50)
            ScrollView {
                VStack(spacing: 0) {
                    AthosMarkView(
                        width: markWidth,
                        color: markColor,
                        lineWidth: markWidth >= 58 ? 3.0 : (markWidth >= 50 ? 2.8 : 2.2),
                        breathes: state.phase == .recording,
                        glow: state.phase == .idle
                    )
                    .padding(.top, 2)
                    .padding(.bottom, active ? 6 : 12)

                    statusArea

                    primaryControl
                        .padding(.top, active ? 8 : 12)

                    navRows
                        .padding(.top, active ? 10 : 12)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
            }
        }
        .background(AthosTheme.background)
    }

    // MARK: 状态区

    @ViewBuilder
    private var statusArea: some View {
        switch state.phase {
        case .idle:
            idleStatus
        case .starting:
            HStack(spacing: 6) {
                ProgressView()
                Text(WatchCopy.startingRecording)
                    .font(.subheadline)
                    .foregroundStyle(AthosTheme.secondaryText)
            }
            .frame(minHeight: 28)
            .accessibilityElement(children: .combine)
        case .listening, .recording, .interrupted:
            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    AthosStatusDot(color: statusColor, size: 8)
                    Text(statusText)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityStatus)

                Text(WatchCopy.clock(state.sessionSeconds))
                    .font(.system(.title2, design: .rounded).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)

                if let hintText {
                    Text(hintText)
                        .font(.footnote)
                        .foregroundStyle(hintIsWarning ? AthosTheme.warning : AthosTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var idleStatus: some View {
        switch state.notice {
        case .saved(let seconds):
            VStack(spacing: 2) {
                Text(WatchCopy.savedTitle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("本次 \(WatchCopy.clock(seconds))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(AthosTheme.secondaryText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("录音已保存，本次 \(WatchCopy.clock(seconds))")
        case .noSpeech:
            VStack(spacing: 2) {
                Text(WatchCopy.noSpeechResultTitle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(AthosTheme.warning)
                Text(WatchCopy.noSpeechResultMessage)
                    .font(.footnote)
                    .foregroundStyle(AthosTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        case .none:
            if showsFirstRunTagline {
                Text(WatchCopy.brandMeaning)
                    .font(.subheadline)
                    .foregroundStyle(AthosTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 主操作

    @ViewBuilder
    private var primaryControl: some View {
        switch state.phase {
        case .idle:
            AthosPrimaryButton(title: WatchCopy.startRecording, action: onStart)
                .accessibilityLabel("开始录音")
                .accessibilityAddTraits(.isButton)
        case .starting:
            AthosPrimaryButton(title: WatchCopy.startingRecording, isEnabled: false, action: {})
                .accessibilityLabel(WatchCopy.startingRecording)
        case .listening, .recording, .interrupted:
            AthosStopButton(title: WatchCopy.stopRecording, action: onStop)
                .accessibilityLabel("停止录音")
                .accessibilityAddTraits(.isButton)
        }
    }

    // MARK: 入口

    private var navRows: some View {
        VStack(spacing: 8) {
            HomeNavRowButton(
                title: WatchCopy.promises,
                subtitle: promiseSubtitle,
                badge: promiseTotal > 0 ? "\(promiseTotal)" : nil,
                action: onOpenPromises
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(promisesAccessibilityLabel)
            .accessibilityAddTraits(.isButton)

            HomeNavRowButton(
                title: WatchCopy.review,
                subtitle: WatchCopy.reviewSubtitle,
                badge: nil,
                action: onOpenReview
            )
            .accessibilityLabel("本周复盘")

            HomeNavRowButton(
                title: WatchCopy.syncAndLibrary,
                subtitle: syncPendingCount > 0 ? "待发送 \(syncPendingCount) 段" : nil,
                badge: nil,
                action: onOpenSync
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(syncPendingCount > 0 ? "同步与录音，\(syncPendingCount) 段待发送" : "同步与录音")
            .accessibilityAddTraits(.isButton)
        }
    }
}
