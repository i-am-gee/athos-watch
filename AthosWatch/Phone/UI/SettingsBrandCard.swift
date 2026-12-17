import SwiftUI

/// 手机设置页品牌卡（Logo 审查 R03-C）：从 `SettingsView` 提取为独立 SwiftUI 组件，
/// 由产品设置页与无障碍验证宿主共用，确保运行期 AX 元素树验证的是实际渲染的同一段代码。
/// 结构与视觉参数与提取前逐字一致：44×44pt 渐变底板 + 28×16pt 白色标记（1.8pt，装饰性隐藏）
/// + `Athos` 品牌文字/版本徽标 + 说明文字 + 「本机处理」。
struct SettingsBrandCard: View {

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.44, green: 0.53, blue: 0.97), Color(red: 0.28, green: 0.36, blue: 0.84)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(width: 44, height: 44)
                AthosMark()
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .frame(width: 28, height: 16)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Athos")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(AppVersion.display)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accent, in: Capsule())
                }
                Text("录音在手表上采集，文字在这台手机上转写")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            VStack(spacing: 4) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("本机处理")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }
}
