import SwiftUI

/// AOD 常亮屏（压腕 / 低亮度）：只表达当前录音状态与分钟级时长，不显示私人内容，
/// 不做呼吸、声波或发光动画，不维持高频刷新。
struct DimmedRecordingContent: View {
    let phase: RecordingPhase
    let seconds: Double

    private var isActive: Bool { phase.isActive }

    private var color: Color {
        switch phase {
        case .recording: return AthosTheme.recording
        case .interrupted: return AthosTheme.warning
        default: return AthosTheme.listening
        }
    }

    private var accessibilityText: String {
        switch phase {
        case .recording: return "正在录音，" + WatchCopy.aodDuration(seconds)
        case .interrupted: return WatchCopy.interrupted
        default: return "正在监听，" + WatchCopy.aodDuration(seconds)
        }
    }

    var body: some View {
        ZStack {
            AthosTheme.background.ignoresSafeArea()
            if isActive {
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(color.opacity(0.8))
                            .frame(width: 8, height: 8)
                        Text(phase.title)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(WatchCopy.aodDuration(seconds))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 8)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityText)
            } else {
                // 标记本身始终是装饰性图形（AthosMarkView 内 accessibilityHidden(true)）；
                // 「未录音」语义交给外部的独立无障碍容器，VoiceOver 可读且不会重复朗读图形（R03）。
                ZStack {
                    AthosMarkView(width: 40, color: AthosTheme.brand.opacity(0.35), lineWidth: 2.2)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel("未录音")
            }
        }
    }
}

/// 子页面顶部的录音状态条：录音期间进入承诺 / 复盘 / 同步 / 录音页时显示，
/// 点击回到首页录音控制。
struct RecordingBanner: View {
    let phase: RecordingPhase
    let seconds: Double
    let onReturn: () -> Void

    private var dotColor: Color {
        switch phase {
        case .recording: return AthosTheme.recording
        case .interrupted: return AthosTheme.warning
        default: return AthosTheme.listening
        }
    }

    private var accessibilityPhase: String {
        switch phase {
        case .recording: return "录音中"
        case .interrupted: return WatchCopy.interrupted
        default: return "监听中"
        }
    }

    var body: some View {
        Button(action: onReturn) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    AthosStatusDot(color: dotColor, size: 6)
                    // 允许换行，大字号下不缩放、不截断（P2-05）。
                    Text(phase.title + " · " + WatchCopy.clock(seconds))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(WatchCopy.backToRecording)
                    .font(.caption)
                    .foregroundStyle(AthosTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: AthosTheme.minTap, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous)
                    .fill(AthosTheme.container)
            )
            .contentShape(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("返回录音控制，\(accessibilityPhase)，已开启 \(WatchCopy.aodDuration(seconds))")
    }
}

/// 首次点击「开始录音」时的简短说明。只用本地偏好记录是否看过，不写账本、不发消息。
struct RecordingIntroView: View {
    let onContinue: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(WatchCopy.recordingIntroTitle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(WatchCopy.recordingIntroBody)
                    .font(.footnote)
                    .foregroundStyle(AthosTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    AthosPrimaryButton(title: WatchCopy.introContinue, action: onContinue)
                    AthosSecondaryButton(title: WatchCopy.introCancel, action: onCancel)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
        .background(AthosTheme.background.ignoresSafeArea())
    }
}
