import SwiftUI

/// v2.4.0 手表端视觉基础。
/// 设计来源：docs/design/watch-v2.4.0-interaction-design.md §2
///
/// 原则：纯黑背景、系统字体、单一主要操作、颜色只用于表达状态。
enum AthosTheme {

    // MARK: 背景
    static let background = Color.black
    /// #1C1C1E
    static let container = Color(red: 0.110, green: 0.110, blue: 0.118)
    /// #2C2C2E
    static let containerSecondary = Color(red: 0.173, green: 0.173, blue: 0.180)

    // MARK: 文字
    static let primaryText = Color.white
    /// #B8B8C0
    static let secondaryText = Color(red: 0.722, green: 0.722, blue: 0.753)

    // MARK: 状态色（与设计方案 §2.3 一致）
    /// #8FA3FA 品牌 / 主操作 / 待机标记
    static let brand = Color(red: 0.56, green: 0.64, blue: 0.98)
    /// #59D1F2 已开启录音、门控未打开（监听中）
    static let listening = Color(red: 0.35, green: 0.82, blue: 0.95)
    /// #4DEB8C 门控打开，正在记录
    static let recording = Color(red: 0.30, green: 0.92, blue: 0.55)
    /// #FFB341 需要用户判断（待确认）
    static let pending = Color(red: 1.0, green: 0.70, blue: 0.255)
    /// #A6D8B8 完成反馈、复盘数据
    static let done = Color(red: 0.65, green: 0.847, blue: 0.722)
    /// #FFD166 同步异常、需要注意
    static let warning = Color(red: 1.0, green: 0.82, blue: 0.40)
    /// #FF6961 删除、权限错误、保存失败
    static let danger = Color(red: 1.0, green: 0.412, blue: 0.38)

    // MARK: 间距与尺寸（4pt 基础单位）
    enum Space {
        static let hair: CGFloat = 4
        static let tight: CGFloat = 6
        static let button: CGFloat = 8
        static let block: CGFloat = 12
        static let section: CGFloat = 16
    }

    enum Radius {
        static let card: CGFloat = 14
        static let capsule: CGFloat = 999
    }

    /// 主要按钮参考高度（42mm 48pt / 46mm 50pt）
    static let primaryButtonHeight: CGFloat = 48
    /// 次级按钮与独立操作的最小点击区域
    static let minTap: CGFloat = 44
}

// MARK: - 标记

#if DEBUG
/// 验证用覆盖键（Logo 审查 R02）：只在 DEBUG 编译；Release 不包含该键，
/// `AthosMarkView` 直接读取系统 `accessibilityReduceMotion`。
/// 仅 DEBUG 探针在运行期切换它，以验证实际组件对「减少动态效果」的响应。
private struct AthosReduceMotionOverrideKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    var athosReduceMotionOverride: Bool? {
        get { self[AthosReduceMotionOverrideKey.self] }
        set { self[AthosReduceMotionOverrideKey.self] = newValue }
    }
}
#endif

/// Athos 标记「静山映影」：几何来自 `Shared/UI/AthosMark.swift`（`AthosMarkGeometry`）。
/// 待机首页可开启极轻的同色光晕；录音中只做透明度呼吸；其余场景静态。
/// 设计来源：docs/design/athos-logo-redesign-v1.md §4.4 / §6。
struct AthosMarkView: View {
    var width: CGFloat = 52
    var color: Color = AthosTheme.brand
    var lineWidth: CGFloat = 3
    /// 录音中允许极轻微的亮度变化；开启「减少动态效果」后自动停掉。
    var breathes: Bool = false
    /// 待机首页的一层极弱同色光晕（透明度 18%，模糊 2.5pt），不参与布局。
    var glow: Bool = false

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    #if DEBUG
    @Environment(\.athosReduceMotionOverride) private var reduceMotionOverride
    #endif
    @State private var dimmedPhase = false

    /// 生效的「减少动态效果」：Release 直接读系统值；仅 DEBUG 允许探针通过环境键覆盖。
    private var reduceMotion: Bool {
        #if DEBUG
        return reduceMotionOverride ?? systemReduceMotion
        #else
        return systemReduceMotion
        #endif
    }

    var body: some View {
        ZStack {
            if glow {
                AthosMark()
                    .stroke(color.opacity(0.18),
                            style: StrokeStyle(lineWidth: lineWidth + 5, lineCap: .round, lineJoin: .round))
                    .blur(radius: 2.5)
            }
            AthosMark()
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .frame(width: width, height: width * 58.0 / 112.0)
        .opacity(shouldBreathe ? (dimmedPhase ? 0.86 : 1.0) : 1.0)
        .onAppear { applyBreathing(active: shouldBreathe) }
        // 同时响应 breathes 与「减少动态效果」的运行时变化（R02）：
        // 录音过程中打开/关闭减少动态效果都会在这里重新计算。
        .onChange(of: shouldBreathe) { _, active in applyBreathing(active: active) }
        .accessibilityHidden(true)
    }

    /// 生效的呼吸条件：录音中且未开启「减少动态效果」。
    private var shouldBreathe: Bool {
        AthosMarkMotionPolicy.shouldBreathe(breathes: breathes, reduceMotion: reduceMotion)
    }

    /// 复位到 1.0 必须无动画；允许呼吸时再从 1.0 开始新的 0.86～1.00 / 单程 1.6s 往返。
    private func applyBreathing(active: Bool) {
        let transition = AthosMarkMotionPolicy.transition(nowShouldBreathe: active)
        if transition.resetToFullOpacity {
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { dimmedPhase = false }
        }
        guard transition.startAnimation else { return }
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
            dimmedPhase = true
        }
    }
}

// MARK: - 按钮

/// 主要操作：实心胶囊、黑色文字（深色背景上保证对比度）。
struct AthosPrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var tint: Color = AthosTheme.brand
    var height: CGFloat = AthosTheme.primaryButtonHeight
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.headline.weight(.semibold))
                }
                Text(title)
                    .font(.headline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(isEnabled ? Color.black : AthosTheme.secondaryText)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(
                Capsule(style: .continuous)
                    .fill(isEnabled ? tint : AthosTheme.containerSecondary)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

/// 次级操作：深灰底、白字，最少 44pt 点击区域。
struct AthosSecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    var foreground: Color = .white
    var height: CGFloat = AthosTheme.minTap
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(isEnabled ? foreground : AthosTheme.secondaryText)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(
                Capsule(style: .continuous)
                    .fill(AthosTheme.containerSecondary)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

/// 停止录音：深灰底、红色方块、白色文字（避免整屏长时间呈现危险色）。
struct AthosStopButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(AthosTheme.danger)
                    .frame(width: 14, height: 14)
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: AthosTheme.primaryButtonHeight)
            .background(
                Capsule(style: .continuous)
                    .fill(AthosTheme.containerSecondary)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 小部件

struct AthosStatusDot: View {
    let color: Color
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// 行内提示（状态、错误、反馈）。文字与颜色同时表达语义，不单靠颜色。
struct AthosNoticeRow: View {
    let text: String
    var color: Color = AthosTheme.secondaryText
    var systemImage: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.footnote)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(color)
    }
}

/// 空态：标题 + 说明，不含任何误导性按钮。
struct AthosEmptyState: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: AthosTheme.Space.tight) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(AthosTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, AthosTheme.Space.hair)
    }
}

/// 首页导航行：标题 + 说明 + 可选数量 + 箭头。整行 ≥44pt。
struct HomeNavRowLabel: View {
    let title: String
    let subtitle: String?
    var badge: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(AthosTheme.secondaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if let badge {
                Text(badge)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(AthosTheme.brand))
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AthosTheme.secondaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: AthosTheme.minTap, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous)
                .fill(AthosTheme.container)
        )
        .contentShape(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous))
    }
}

struct HomeNavRowButton: View {
    let title: String
    let subtitle: String?
    var badge: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HomeNavRowLabel(title: title, subtitle: subtitle, badge: badge)
        }
        .buttonStyle(.plain)
    }
}

/// 行内小操作按钮（确认 / 完成 / 不是），触控高度 ≥44pt。
struct AthosInlineButton: View {
    let title: String
    let systemImage: String
    var tint: Color = AthosTheme.brand
    var foreground: Color = .black
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(isEnabled ? foreground : AthosTheme.secondaryText)
            .frame(maxWidth: .infinity, minHeight: AthosTheme.minTap)
            .background(
                Capsule(style: .continuous)
                    .fill(isEnabled ? tint : AthosTheme.containerSecondary)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}
