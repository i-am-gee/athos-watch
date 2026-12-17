import Foundation

// MARK: - 品牌标记呼吸（Logo 审查 R02）

/// 录音中「静山映影」标记的透明度呼吸策略。
/// SwiftUI（`AthosMarkView`）与 `make watchcheck` 共用，便于验证运行时切换。
///
/// 规则：只有 `breathes && !reduceMotion` 才会呼吸；否则必须无动画回到 1.0。
/// 条件变化时先复位到 1.0，再在允许呼吸时从 1.0 重新开始新周期。
enum AthosMarkMotionPolicy {
    struct Transition: Equatable {
        /// 无动画把相位复位到 1.0（常亮）。
        let resetToFullOpacity: Bool
        /// 从 1.0 开始一次新的呼吸周期。
        let startAnimation: Bool
    }

    static func shouldBreathe(breathes: Bool, reduceMotion: Bool) -> Bool {
        breathes && !reduceMotion
    }

    /// 生效条件变化后应执行的动作（`shouldBreathe` 是变化后的结果）。
    static func transition(nowShouldBreathe: Bool) -> Transition {
        if nowShouldBreathe {
            return Transition(resetToFullOpacity: true, startAnimation: true)
        }
        return Transition(resetToFullOpacity: true, startAnimation: false)
    }
}
