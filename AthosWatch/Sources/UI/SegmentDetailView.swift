import SwiftUI

/// 录音详情：试听、损坏提示与二次确认删除。
/// 删除后列表以实际文件状态为准；删除失败保留页面并说明，不展示虚假成功。
struct SegmentDetailContent: View {
    let item: LibraryItemModel
    let isRecording: Bool
    let isPlaying: Bool
    /// 目标文件旁存在 `.writing` 占位，仍在写入，禁止删除（P0-01）。
    var isWriting: Bool = false
    /// 返回是否成功（停止 / 开始播放）。失败时显示「暂时无法播放这段录音」。
    let onTogglePlay: () -> Bool
    /// 返回是否确实删除；调用方负责成功后返回上一页。
    let onDelete: () -> Bool

    @Environment(\.isLuminanceReduced) private var luminanceReduced
    /// 正式页面直接使用被测的 `DeleteConfirmationFlow`（第四轮场景 12），不再另立布尔状态。
    @State private var deleteFlow = DeleteConfirmationFlow()
    @State private var playError: String?
    @State private var deleteError: String?

    private var deleteDialogPresented: Binding<Bool> {
        Binding(
            get: { deleteFlow.isPresented },
            set: { presented in
                // 点「取消」或系统手势关闭：只关闭确认框，不触发任何删除。
                if !presented { deleteFlow.cancel() }
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AthosTheme.Space.block) {
                VStack(alignment: .leading, spacing: AthosTheme.Space.hair) {
                    Text(WatchCopy.timeOfDay(item.startedAt))
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    Text("时长 \(item.isDamaged ? "—" : WatchCopy.clock(item.duration))")
                        .font(.footnote)
                        .foregroundStyle(AthosTheme.secondaryText)
                        .monospacedDigit()
                    Text("大小 \(WatchCopy.bytes(item.bytes))")
                        .font(.footnote)
                        .foregroundStyle(AthosTheme.secondaryText)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if item.isDamaged {
                    AthosNoticeRow(
                        text: WatchCopy.damagedCannotPlay,
                        color: AthosTheme.warning,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                } else {
                    VStack(spacing: AthosTheme.Space.hair) {
                        AthosPrimaryButton(
                            title: isPlaying ? WatchCopy.stopPlay : WatchCopy.play,
                            systemImage: isPlaying ? "stop.fill" : "play.fill",
                            isEnabled: !isRecording
                        ) {
                            if onTogglePlay() {
                                playError = nil
                            } else {
                                playError = WatchCopy.playFailed
                            }
                        }
                        .accessibilityLabel(isPlaying ? WatchCopy.stopPlay : "试听这段录音")
                        if isRecording {
                            Text(WatchCopy.playBlockedWhileRecording)
                                .font(.footnote)
                                .foregroundStyle(AthosTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if let playError {
                    AthosNoticeRow(
                        text: playError,
                        color: AthosTheme.warning,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                }

                AthosSecondaryButton(
                    title: WatchCopy.deleteRecording,
                    systemImage: "trash",
                    foreground: AthosTheme.danger,
                    isEnabled: !isWriting
                ) {
                    deleteFlow.request()
                }
                .accessibilityLabel("删除这段录音")

                if isWriting {
                    Text(WatchCopy.deleteBlockedWhileWriting)
                        .font(.footnote)
                        .foregroundStyle(AthosTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let deleteError {
                    AthosNoticeRow(
                        text: deleteError,
                        color: AthosTheme.danger,
                        systemImage: "exclamationmark.circle.fill"
                    )
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(AthosTheme.background)
        .onChange(of: luminanceReduced) { _, reduced in
            // AOD 降亮度只收起确认框，不执行删除。
            if reduced { deleteFlow.dismissForLowLuminance() }
        }
        .confirmationDialog(
            WatchCopy.deleteConfirmTitle,
            isPresented: deleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button(WatchCopy.delete, role: .destructive) {
                _ = deleteFlow.confirm {
                    if onDelete() {
                        deleteError = nil
                        return true
                    }
                    deleteError = WatchCopy.deleteFailed
                    return false
                }
            }
            Button(WatchCopy.cancel, role: .cancel) {
                deleteFlow.cancel()
            }
        } message: {
            Text(WatchCopy.deleteConfirmMessage)
        }
    }
}

/// 实时录音详情：文件已不存在时如实说明（可能已被手机核验后清理或已被删除）。
struct SegmentDetailView: View {
    let url: URL

    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var router: WatchRouter
    @StateObject private var store = SegmentStore()
    @StateObject private var player = SegmentPlayer()
    @StateObject private var link = WatchLink.shared

    private var info: SegmentInfo? {
        store.segments.first { $0.url == url }
    }

    private var isWriting: Bool { SegmentFilePolicy.isActivelyWriting(url) }

    var body: some View {
        RecordingPage {
            Group {
                if let info {
                    SegmentDetailContent(
                        item: WatchPresentation.libraryItem(from: info),
                        isRecording: controller.isRunning,
                        isPlaying: player.playingURL == url,
                        isWriting: SegmentFilePolicy.isActivelyWriting(info.url),
                        onTogglePlay: {
                            guard !controller.isRunning else { return false }
                            return player.toggle(info.url)
                        },
                        onDelete: {
                            // 正在写入的活动文件不得删除；store.delete 内部还会再次复查写入标记。
                            guard !SegmentFilePolicy.isActivelyWriting(info.url) else { return false }
                            if player.playingURL == info.url { player.stop() }
                            let ok = store.delete(info)
                            if ok { router.pop() }
                            return ok
                        }
                    )
                } else {
                    ScrollView {
                        AthosEmptyState(
                            title: "这段录音已不在此列表中",
                            message: "它可能已由手机核验后自动清理，或已被删除。"
                        )
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                    }
                    .background(AthosTheme.background)
                }
            }
        }
        .navigationTitle(WatchCopy.segmentDetail)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.reload() }
        .onDisappear { player.stop() }
        .onChange(of: controller.isRunning) { _, running in
            if running { player.stop() }
        }
        .onChange(of: store.segments.count) { _, _ in
            if player.playingURL == url, info == nil {
                player.stop()
            }
        }
        .onChange(of: link.purgeRevision) { _, _ in
            // 原件被回执清理后列表立即刷新；若正在播放的这段已不存在则停止播放。
            store.reload()
            if player.playingURL == url, info == nil {
                player.stop()
            }
        }
    }
}
