import SwiftUI

struct RootView: View {

    @StateObject private var controller = RecordingController()
    /// 盘上已有录音的总时长，口径与 `SegmentsView` 头部那行完全一致
    @StateObject private var library = SegmentStore()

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

    var body: some View {
        // 必须用 GeometryReader 拿到真实尺寸再显式下发。直接把 ZStack 放在根上时，
        // 它拿到的是「未指定」高度提议，于是缩成内容高度、被根视图居中——Spacer
        // 一个点都分不到，底部入口就永远贴在时长下面（上一版「录音」被挤进可视区
        // 之外也是这个原因，当时靠调小字号绕过去了，其实没修到根）。
        GeometryReader { geo in
            ZStack {
                // 全屏底色跟着状态走，抬腕一眼就知道在不在录
                background

                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    SonicOrbView(
                        isRunning: controller.isRunning,
                        isRecording: isRecording,
                        levelDBFS: controller.levelDBFS,
                        // 分母是切片长度，不是 120：切到 10 分钟一片后，
                        // 照旧用 120 会让进度弧前两分钟就绕满一圈，看着像要停了。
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
                        .foregroundStyle(controller.isRunning ? .white.opacity(0.85) : .white.opacity(0.4))
                        .padding(.top, 2)

                    Text(ClockText.short(displaySeconds))
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(durationColor)
                        .padding(.top, 1)
                        .accessibilityLabel("已录 \(ClockText.short(displaySeconds))")

                    Spacer(minLength: 0)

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
                    .padding(.bottom, 3)
                }
                .frame(width: geo.size.width, height: geo.size.height)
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

    private var durationColor: Color {
        if !controller.isRunning { return .white.opacity(0.32) }
        return isRecording
            ? Color(red: 0.30, green: 0.92, blue: 0.55)
            : Color(red: 0.35, green: 0.82, blue: 0.95).opacity(0.75)
    }

    private var background: some View {
        // 待机深灰、监听得偏青、记录中偏绿——颜色比文字先到眼睛
        LinearGradient(
            colors: {
                if !controller.isRunning {
                    return [Color(white: 0.10), Color.black]
                }
                return isRecording
                    ? [Color(red: 0.02, green: 0.14, blue: 0.09), Color.black]
                    : [Color(red: 0.02, green: 0.09, blue: 0.13), Color.black]
            }(),
            startPoint: .top,
            endPoint: .bottom
        )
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
