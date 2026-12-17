#if DEBUG
import SwiftUI

/// DEBUG 审查探针（不是产品界面）：在真实手表模拟器里渲染实际的 `AthosMarkView`，
/// 按固定时间线切换「录音呼吸」与「减少动态效果」的环境值，供外部连续录屏/截图
/// 测量标记峰值亮度，验证运行时切换行为（Logo 审查 R02）。
///
/// 时间线（从视图出现起算，各 5 秒）：
/// 0–5s    breathes=true,  reduceMotion=false → 呼吸（0.86～1.00）
/// 5–10s   breathes=true,  reduceMotion=true  → 立即静止在 1.0
/// 10–15s  breathes=true,  reduceMotion=false → 从 1.0 重新呼吸
/// 15–20s  breathes=false, reduceMotion=false → 停止录音，静止在 1.0
///
/// 不触碰真实录音控制器、账本、麦克风或网络；Release 构建不包含本文件。
struct AthosMarkMotionProbe: View {
    @State private var breathes = false
    @State private var reduceMotion = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AthosMarkView(
                width: 38,
                color: AthosTheme.recording,
                lineWidth: 2.2,
                breathes: breathes
            )
            .environment(\.athosReduceMotionOverride, reduceMotion)
        }
        .task { await runTimeline() }
    }

    @MainActor
    private func runTimeline() async {
        breathes = true
        reduceMotion = false
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        reduceMotion = true
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        reduceMotion = false
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        breathes = false
        try? await Task.sleep(nanoseconds: 5_000_000_000)
    }
}
#endif
