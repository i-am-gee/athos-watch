import SwiftUI

struct RootView: View {

    @StateObject private var controller = RecordingController()
    /// 盘上已有录音的总时长，口径与 `SegmentsView` 头部那行完全一致
    @StateObject private var library = SegmentStore()

    /// 手腕放下、屏幕进入常亮低亮度（Always-On）后 SwiftUI 会自动置真。
    /// 这时候只画一个点——低亮度下面积越大越扎眼，也越费电。
    @Environment(\.isLuminanceReduced) private var luminanceReduced

    /// `isLuminanceReduced` 在模拟器里没法手动触发，用 `-dimmed` 强制一次，
    /// 好让截图能验收「压腕时到底长什么样」。仅 DEBUG 生效。
    private var forcedDimmed: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-dimmed")
        #else
        false
        #endif
    }

    private var isDimmed: Bool { luminanceReduced || forcedDimmed }

    private var isRecording: Bool { controller.gateState == .recording }

    /// 三个字就能说完的状态，不需要更多
    private var statusText: String {
        if !controller.isRunning {
            // 停了但一个片段都没产生：这是唯一真正的故障信号，必须说出来。
            // 否则用户对着「待机」和一个不动的数字，只会以为按钮坏了。
            if controller.lastSessionSeconds >= 3, !controller.lastSessionProducedSegments {
                return "没听到人声"
            }
            return "待机"
        }
        if isRecording { return "记录中" }
        // 引擎已跑满 4 秒还没开门 = 麦克风有输入但不够响，或根本没输入
        return controller.sessionSeconds >= 4 ? "没听到人声" : "在听"
    }

    /// 录音期间显示**本次监听**跑了多久，待机时归零。
    ///
    /// 不能用「库总时长 + 当前段」当唯一口径：门控没开门时这两项都是 0，
    /// 点完录音数字纹丝不动，用户判断必然是「这个按钮没反应」。
    private var displaySeconds: Double {
        // 停止后必须归零。之前待机时显示「库里的总时长」，用户看到的是上一次的
        // 数字停在原地，判断就是「计时器没重置」。库总量在「录音」页头部本来就有。
        if controller.isRunning { return controller.sessionSeconds }
        return 0
    }

    /// 运行中但一直没开门，且已经跑过 4 秒——这才是需要出声提示的异常
    private var isDeafSoFar: Bool {
        controller.isRunning && !isRecording && controller.sessionSeconds >= 4
    }

    var body: some View {
        // 必须用 GeometryReader 拿到真实尺寸再显式下发。直接把 ZStack 放在根上时，
        // 它拿到的是「未指定」高度提议，于是缩成内容高度、被根视图居中——Spacer
        // 一个点都分不到，底部入口就永远贴在时长下面（上一版「录音」被挤进可视区
        // 之外也是这个原因，当时靠调小字号绕过去了，其实没修到根）。
        GeometryReader { geo in
            ZStack {
                background

                if isDimmed {
                    // 低亮度（抬腕之外的所有时间）：只留一个点。面积最小、最不扎眼。
                    dimmedContent
                } else if controller.isRunning {
                    // 前台但正在听：原来那个大球和跳跃的进度弧是「吸引注意」的根源，
                    // 换成一个小点 + 小号数字兜底。想知道细节再点球展开也来得及，
                    // 但日常在饭桌上瞄一眼，只需要确认「它还在」。
                    quietContent
                } else {
                    fullContent
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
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
            // 每收一段就往手机丢一段。发不出去也没关系，
            // syncPending 会把没送达的留到下次一起补。
            WatchLink.shared.syncPending()
        }
        .alert("提示", isPresented: alertBinding) {
            Button("知道了", role: .cancel) { controller.errorMessage = nil }
        } message: {
            Text(controller.errorMessage ?? "")
        }
    }

    // MARK: - 三种画面

    /// 待机：完整界面。用户此刻在主动操作，信息多是好事。
    private var fullContent: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            SonicOrbView(
                isRunning: controller.isRunning,
                isRecording: isRecording,
                levelDBFS: controller.levelDBFS,
                segmentProgress: min(1, controller.segmentSeconds / 600)
            )
            .frame(width: 154, height: 154)
            .contentShape(Circle())
            .onTapGesture { controller.toggle() }
            .accessibilityLabel(controller.isRunning ? "停止记录" : "开始监听")
            .accessibilityAddTraits(.isButton)

            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .tracking(3)
                .foregroundStyle(.white.opacity(0.4))
                .padding(.top, 2)

            Text(ClockText.short(displaySeconds))
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.32))
                .padding(.top, 1)
                .accessibilityLabel("已录 \(ClockText.short(displaySeconds))")

            Spacer(minLength: 0)

            bottomLinks
                .padding(.bottom, 3)
        }
    }

    /// 前台运行中：一个小点代替整个球。点本身就是停止按钮（命中区放大到 44pt，
    /// 但可见面积只有 9pt——看得见、碰不到是不行的）。
    private var quietContent: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)

            Button {
                controller.stop()
            } label: {
                RunningDot(color: runningColor, size: 9, animated: true)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止记录")
            .accessibilityAddTraits(.isButton)

            Text(ClockText.short(displaySeconds))
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.26))

            // 异常要出声，正常就一个字都不写
            if isDeafSoFar {
                Text("没听到人声")
                    .font(.system(size: 10, weight: .medium))
                    .tracking(2)
                    .foregroundStyle(Color(red: 0.95, green: 0.72, blue: 0.30).opacity(0.75))
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.2), value: isDeafSoFar)
    }

    /// 低亮度/压腕：只剩一个点。没有文字、没有按钮装饰、没有渐变色块。
    /// 这一屏的意义是「别让人发现」，所以除了「它还在」之外什么都不表达。
    private var dimmedContent: some View {
        ZStack {
            if controller.isRunning {
                RunningDot(color: runningColor, size: 6, animated: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomLinks: some View {
        // 两个入口并排。左「承诺」是产品的主问题（我答应了什么），
        // 右「录音」是原始素材——日常只点左边，出问题才翻右边。
        HStack(spacing: 16) {
            NavigationLink {
                PromisesView()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 11))
                    Text("承诺")
                        .font(.system(size: 11))
                }
            }
            .buttonStyle(.plain)

            NavigationLink {
                SegmentsView()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .font(.system(size: 11))
                    Text("录音")
                        .font(.system(size: 11))
                }
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white.opacity(0.4))
        .tint(.white.opacity(0.4))
    }

    // MARK: - 配色

    /// 点色即状态：绿=正在录，青=在听还没开门。和原来球体那套颜色保持一致，
    /// 换了个形状但没换语义，用户不用重新学。
    private var runningColor: Color {
        isRecording
            ? Color(red: 0.30, green: 0.92, blue: 0.55)
            : Color(red: 0.35, green: 0.82, blue: 0.95).opacity(0.8)
    }

    private var background: some View {
        Group {
            if controller.isRunning || isDimmed {
                // 运行中一律纯黑。之前那层「偏青/偏绿」的渐变本身就是一块发光面板，
                // 表盘在暗处一闪一闪的，比球还显眼。
                Color.black
            } else {
                LinearGradient(
                    colors: [Color(white: 0.10), Color.black],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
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

/// 代表「后台还在跑」的那个点。
///
/// 拆成独立 View 是为了让呼吸动画只影响自己，不带着整屏一起重绘——
/// 主屏每 20ms 都在更新电平，如果点在 VStack 里跟着重算，动画会不停被打断。
private struct RunningDot: View {

    let color: Color
    let size: CGFloat
    /// 低亮度下不动。常亮屏每秒只有一次刷新，动画毫无意义，只会让画面上报更频繁。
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
