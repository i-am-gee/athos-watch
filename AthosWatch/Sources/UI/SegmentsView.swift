import SwiftUI

/// 本地录音列表（已降级为「同步与录音」下的核对与排障入口）。
struct WatchLibraryContent: View {
    let items: [LibraryItemModel]
    let totalCount: Int
    /// 录音进行中：正在写入的切片被有意排除在列表外，空态据此如实说明。
    var isRecording: Bool = false
    let onOpen: (LibraryItemModel) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AthosTheme.Space.button) {
            Text("共 \(totalCount) 段")
                .font(.footnote)
                .foregroundStyle(AthosTheme.secondaryText)
                .monospacedDigit()

            if items.isEmpty {
                AthosEmptyState(
                    title: isRecording ? WatchCopy.libraryEmptyRecordingTitle : WatchCopy.libraryEmptyTitle,
                    message: isRecording ? WatchCopy.libraryEmptyRecordingMessage : WatchCopy.libraryEmptyMessage
                )
            } else {
                VStack(spacing: AthosTheme.Space.button) {
                    ForEach(items) { item in
                        Button {
                            onOpen(item)
                        } label: {
                            row(item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(WatchCopy.timeOfDay(item.startedAt))，\(item.isDamaged ? WatchCopy.libraryDamaged : WatchCopy.clock(item.duration))")
                        .accessibilityAddTraits(.isButton)
                    }
                }
                if totalCount > items.count {
                    Text("仅显示最近 \(items.count) 段，其余 \(totalCount - items.count) 段未在此列出。")
                        .font(.footnote)
                        .foregroundStyle(AthosTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // 非空列表才展示脚注；空态已经有同样的自动清理说明，不重复（P2-04）。
                Text(WatchCopy.libraryFooter)
                    .font(.caption)
                    .foregroundStyle(AthosTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ item: LibraryItemModel) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(WatchCopy.timeOfDay(item.startedAt))
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Text(item.subtitle)
                    .font(.footnote)
                    .foregroundStyle(item.isDamaged ? AthosTheme.warning : AthosTheme.secondaryText)
                    .monospacedDigit()
            }
            Spacer(minLength: 4)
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

/// 实时本地录音列表。
struct WatchLibraryView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var router: WatchRouter
    @StateObject private var store = SegmentStore()
    @StateObject private var link = WatchLink.shared

    private var items: [LibraryItemModel] {
        store.segments.map(WatchPresentation.libraryItem(from:))
    }

    var body: some View {
        RecordingPage {
            ScrollView {
                WatchLibraryContent(items: items, totalCount: store.totalCount, isRecording: controller.isRunning) { item in
                    if let info = store.segments.first(where: { $0.url.lastPathComponent == item.id }) {
                        router.push(.segmentDetail(info.url))
                    }
                }
            }
        }
        .navigationTitle(WatchCopy.library)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.reload() }
        .onChange(of: router.path) { _, _ in store.reload() }
        .onChange(of: link.purgeRevision) { _, _ in store.reload() }
        .onChange(of: controller.isRunning) { _, _ in
            store.reload()
        }
        .onChange(of: controller.segmentCount) { _, _ in
            store.reload()
        }
    }
}
