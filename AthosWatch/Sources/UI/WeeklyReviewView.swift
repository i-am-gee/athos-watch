import SwiftUI

/// 手表端「每日漫画」入口：只说明在哪里看，不做任何统计（周统计/完成率/排名全部移除）。
struct WeeklyReviewGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: AthosTheme.Space.block) {
            Label(WatchCopy.reviewGuideTitle, systemImage: "rectangle.3.group.bubble.left")
                .font(.headline)
                .foregroundStyle(.white)

            Text(WatchCopy.reviewGuideMessage)
                .font(.footnote)
                .foregroundStyle(AthosTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Text(WatchCopy.reviewGuideFooter)
                .font(.caption)
                .foregroundStyle(AthosTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 手表端复盘页：内容消费已统一到 iPhone 的每日漫画，这里只保留引导。
struct WeeklyReviewView: View {
    var body: some View {
        RecordingPage {
            ScrollView {
                WeeklyReviewGuide()
            }
        }
        .navigationTitle(WatchCopy.review)
        .navigationBarTitleDisplayMode(.inline)
    }
}
