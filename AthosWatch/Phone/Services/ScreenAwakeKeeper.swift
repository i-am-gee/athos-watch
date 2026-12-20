import UIKit

/// 长时间任务期间保持屏幕常亮（按「原因」登记，互不覆盖）。
///
/// 本机话题整理（Qwen3-4B）与本机转写（Whisper large-v3 + Apple 端侧）都可能跑几分钟；
/// 息屏后 App 被系统挂起，任务停在一半，用户再打开时往往只能从头再来。
/// 之前只有话题整理单独写 `isIdleTimerDisabled`，转写没有登记，两个模块还会互相
/// 覆盖对方的值（整理结束置 false 时转写仍在跑）。改成按原因汇总后，
/// 只要有任一原因仍持有，屏幕就保持常亮。
@MainActor
enum ScreenAwakeKeeper {
    private static var reasons = Set<String>()

    static func set(_ reason: String, _ on: Bool) {
        if on {
            reasons.insert(reason)
        } else {
            reasons.remove(reason)
        }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}
