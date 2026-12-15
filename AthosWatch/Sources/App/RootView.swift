import SwiftUI

/// 手表主屏（按参考稿重做）：纯黑底 + 线形标记。
///
/// 待机：「Tap to start recording」+「• Audio stays on your Watch」；
/// 录音中：标记带紫蓝发光 +「Recording...」+「• 00:00:05」+「Swipe up for sync」。
/// 轻点任意空白处开始 / 停止；录音中上滑触发一次待发段同步。
/// 压腕（Always-On）仍只留一个点——那一屏依旧什么字都不写。
struct RootView: View {

    @StateObject private var controller = RecordingController()
    /// 盘上已有录音的总时长，口径与 `SegmentsView` 头部那行完全一致
    @StateObject private var library = SegmentStore()

    /// 手腕放下、屏幕转入低亮度（Always-On）后 SwiftUI 自动置真。
    /// 这是唯一能「App 在后台还画得出东西」的状态：App 仍是最前台，只是屏幕压暗。
    @Environment(\.isLuminanceReduced) private var luminanceReduced

    /// `isLuminanceReduced` 在模拟器里没法手动触发，用 `-dimmed` 强制一次做截图验收。
    private var forcedDimmed: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-dimmed")
        #else
        false
        #endif
    }

    /// 模拟器里没法真开麦克风做录音态截图，`-recordingUI` 只强制界面显示成录音中（不动控制器）。
    private var forcedRecordingUI: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-recordingUI")
        #else
        false
        #endif
    }

    private var isDimmed: Bool { luminanceReduced || forcedDimmed }

    /// 真实门控状态与「仅界面」开关合起来：只给界面判断用，不影响控制器。
    private var showingRecording: Bool { controller.isRunning || forcedRecordingUI }

    private var shownSeconds: Double { forcedRecordingUI ? 5 : controller.sessionSeconds }

    private var isRecording: Bool { controller.gateState == .recording || forcedRecordingUI }

    /// 标记的紫蓝（与手机端 `Theme.bar` 同色系，手表端不引 Theme）。
    private let markColor = Color(red: 0.56, green: 0.64, blue: 0.98)

    /// 停了但一个片段都没产生：唯一真正的故障信号，必须说出来。
    private var noVoiceAfterStop: Bool {
        !controller.isRunning && controller.lastSessionSeconds >= 3 && !controller.lastSessionProducedSegments
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                if isDimmed {
                    // 息屏/压腕：只剩一个点。这一屏的意义是「别让人发现」，
                    // 不写字、不放按钮装饰，只表达「它还在」。
                    dimmedContent
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    VStack(spacing: 0) {
                        topBar
                            .padding(.top, 2)
                        Spacer(minLength: 0)
                        centralContent
                        Spacer(minLength: 0)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .ignoresSafeArea()
        // 新段落盘后重算总量；从列表页返回时也重算一次（那里可能删过段）
        .onAppear {
            library.reload()
            // 蓝牙通道在这里激活：主屏是唯一必然被创建过的视图，
            // 放这里能保证「录完就发」不需要用户额外点任何东西。
            WatchLink.shared.activate()
        }
        .onChange(of: controller.segmentCount) { _, _ in
            library.reload()
            // 只有切片收尾（满 10 分钟 / 手动停止）才会计数变化，所以这里
            // 天然就是「每 10 分钟发一次」。静默不再触发收片，见 SonicGate。
            WatchLink.shared.syncPending()
        }
        .alert("提示", isPresented: alertBinding) {
            Button("知道了", role: .cancel) { controller.errorMessage = nil }
        } message: {
            Text(controller.errorMessage ?? "")
        }
    }

    // MARK: - 顶栏：两个入口 + 版本号 + 时钟

    private var topBar: some View {
        HStack(spacing: 10) {
            NavigationLink {
                PromisesView()
            } label: {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("承诺")

            NavigationLink {
                SegmentsView()
            } label: {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("录音")

            // 双端版本号同一个常量，7pt 低透明度：能查版本，不抢标记的注意力。
            Text(AppVersion.display)
                .font(.system(size: 7, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.28))
                .allowsHitTesting(false)
                .accessibilityLabel("Athos 版本 \(AppVersion.current)")

            Spacer(minLength: 0)
            // 右上角的时间由 watchOS 状态栏画（实测与自绘时钟重叠，故不再自绘）
        }
        .foregroundStyle(.white.opacity(0.46))
        .tint(.white.opacity(0.46))
        .padding(.horizontal, 14)
    }

    // MARK: - 中央：标记 + 文案

    private var centralContent: some View {
        VStack(spacing: 0) {
            AthosMark()
                .stroke(markColor, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                .frame(width: 112, height: 58)
                .shadow(color: showingRecording ? markColor.opacity(0.85) : .clear, radius: 13)
                .shadow(color: showingRecording ? markColor.opacity(0.40) : .clear, radius: 26)
                .opacity(showingRecording ? 1 : 0.94)
                .padding(.bottom, 22)

            if showingRecording {
                Text("Recording...")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)

                HStack(spacing: 5) {
                    Circle()
                        .fill(markColor)
                        .frame(width: 4, height: 4)
                    Text(ClockText.short(shownSeconds))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.72))
                }
                .padding(.top, 8)
                .accessibilityLabel("已录 \(ClockText.short(shownSeconds))")

                hintLine(
                    // 引擎跑满几秒还一个字没听到：门控没开门，说清而不是只转圈
                    controller.isRunning && !isRecording && controller.sessionSeconds >= 4
                        ? "没听到人声 · 靠近一点说"
                        : "Swipe up for sync",
                    warning: controller.isRunning && !isRecording && controller.sessionSeconds >= 4
                )
                .padding(.top, 10)
            } else {
                Text("Tap to start recording")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)

                hintLine(
                    noVoiceAfterStop ? "没听到人声 · 检查麦克风" : "Audio stays on your Watch",
                    warning: noVoiceAfterStop
                )
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !forcedRecordingUI else { return }
            controller.toggle()
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 24).onEnded { value in
                // 上滑 = 让还没传走的段立刻重试一次
                if value.translation.height < -24 {
                    WatchLink.shared.syncPending()
                }
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(controller.isRunning ? "停止记录" : "开始录音")
        .accessibilityAddTraits(.isButton)
    }

    private func hintLine(_ text: String, warning: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(warning ? Color.red.opacity(0.9) : markColor)
                .frame(width: 4, height: 4)
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(warning ? Color.red.opacity(0.9) : .white.opacity(0.46))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    // MARK: - 息屏/压腕：只剩一个点

    private var dimmedContent: some View {
        ZStack {
            if controller.isRunning || forcedRecordingUI {
                RunningDot(color: runningColor, size: 6, animated: false)
            }
        }
    }

    /// 点色即状态：绿=正在录，青=在听还没开门。和旧圆球那套语义一致。
    private var runningColor: Color {
        isRecording
            ? Color(red: 0.30, green: 0.92, blue: 0.55)
            : Color(red: 0.35, green: 0.82, blue: 0.95).opacity(0.8)
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { controller.errorMessage != nil },
            set: { if !$0 { controller.errorMessage = nil } }
        )
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let minutes = total / 60
        let remainder = total % 60
        return minutes > 0 ? "\(minutes)′\(remainder)″" : "\(remainder)″"
    }
}

/// 息屏时代表「还在录」的那个点。
///
/// 拆成独立 View，是为了让呼吸动画只影响自己——主屏频繁刷新时，
/// 点若放在同一个 VStack 里会跟着整屏重绘，动画会被不停打断。
private struct RunningDot: View {

    let color: Color
    let size: CGFloat
    /// 低亮度下不动。常亮屏每秒只有一次刷新，动画毫无意义。
    let animated: Bool

    @State private var breathe = false

    var body: some View {
        ZStack {
            // 一圈很淡的光晕：纯色小点在黑底上会显得像坏点，有晕才像「指示灯」
            Circle()
                .fill(color.opacity(0.16))
                .frame(width: size * 3.0, height: size * 3.0)
                .blur(radius: size * 0.9)
                .opacity(breathe ? 1 : 0.4)

            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .opacity(breathe ? 1 : 0.72)
        }
        .onAppear {
            guard animated else { return }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
    }
}
