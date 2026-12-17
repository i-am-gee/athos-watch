import SwiftUI

/// 本周复盘内容：只展示共享口径能支撑的事实，不做评分、完成率或情绪判断。
struct WeeklyReviewContent: View {
    let review: WeeklyReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: AthosTheme.Space.block) {
            Text(review.periodText)
                .font(.footnote)
                .foregroundStyle(AthosTheme.secondaryText)
                .monospacedDigit()

            if review.isEmpty {
                AthosEmptyState(title: WatchCopy.reviewEmptyTitle, message: WatchCopy.reviewEmptyMessage)
            } else {
                if review.created > 0 {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(review.created)")
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text("本周答应")
                            .font(.subheadline)
                            .foregroundStyle(AthosTheme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("本周答应 \(review.created) 件")
                }

                VStack(alignment: .leading, spacing: 10) {
                    if review.done > 0 {
                        fact(
                            title: review.created > 0 ? "完成 \(review.done) 件" : "本周完成了 \(review.done) 件以前答应的事",
                            detail: "含没有定时间的承诺"
                        )
                    }
                    if review.createdWithoutDue > 0 {
                        fact(
                            title: "其中 \(review.createdWithoutDue) 件",
                            detail: "答应时没定时间"
                        )
                    }
                    if review.rescheduled > 0 {
                        fact(
                            title: "\(review.rescheduled) 件后来改过日期",
                            detail: "按真实改期记录统计"
                        )
                    }
                }
            }

            Text(WatchCopy.reviewFooterView)
                .font(.caption)
                .foregroundStyle(AthosTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(AthosTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 实时本周复盘：复用 `WeeklyReview.compute`（上海时区、周一至下周一）。
struct WeeklyReviewView: View {
    @StateObject private var model = WatchLedger.shared

    var body: some View {
        RecordingPage {
            ScrollView {
                WeeklyReviewContent(review: reviewModel)
            }
        }
        .navigationTitle(WatchCopy.review)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var reviewModel: WeeklyReviewModel {
        WeeklyReviewModel.make(
            from: WeeklyReview.compute(commitments: model.allCommitments, weekOf: Date())
        )
    }
}
