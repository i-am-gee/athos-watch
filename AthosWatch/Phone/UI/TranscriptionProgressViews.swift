import SwiftUI

/// 转写进行中的实时进度行：阶段标题 + 详情 + 可信进度条（无分母时只显示活动指示）。
struct TranscriptionLiveIndicator: View {
    let progress: TranscriptionProgress
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            HStack(spacing: 6) {
                if progress.stage == .finished {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                } else if progress.stage == .failed || progress.stage == .cancelled {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(progress.title)
                    .font(.system(size: compact ? 11 : 13, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .lineLimit(1)
                if let fraction = progress.fraction, !progress.stage.isTerminal, progress.stage != .saving {
                    Spacer(minLength: 4)
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: compact ? 11 : 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                        .monospacedDigit()
                }
            }

            if !progress.detailText.isEmpty {
                Text(progress.detailText)
                    .font(.system(size: compact ? 10 : 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(compact ? 2 : 3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let fraction = progress.fraction,
               !progress.stage.isTerminal,
               progress.stage != .saving {
                ProgressView(value: max(0, min(1, fraction)))
                    .tint(Theme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(progress.title)，\(progress.detailText)")
    }
}
