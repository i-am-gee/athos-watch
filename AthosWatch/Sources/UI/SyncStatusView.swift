import SwiftUI

/// 「同步与录音」内容：统一收纳连接状态、待发送、手动同步、本地录音入口与版本号。
/// 只描述各字段的真实语义：不把「已提交」说成「已送达」，不把「不可达」推断成「蓝牙已关闭」。
struct SyncStatusContent: View {
    let model: SyncStatusModel
    let libraryCount: Int
    let versionText: String
    let syncMessage: String?
    let isSyncing: Bool
    let transcriptNotice: String?
    let onSyncNow: () -> Void
    let onOpenLibrary: () -> Void

    private var connectionColor: Color {
        switch model.connection {
        case .connected: return AthosTheme.brand
        case .offline: return AthosTheme.warning
        case .preparing: return AthosTheme.secondaryText
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AthosTheme.Space.block) {
            VStack(alignment: .leading, spacing: AthosTheme.Space.hair) {
                Text("手机连接")
                    .font(.footnote)
                    .foregroundStyle(AthosTheme.secondaryText)
                HStack(spacing: 6) {
                    AthosStatusDot(color: connectionColor, size: 7)
                    Text(model.connectionText)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("手机连接，\(model.connectionText)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            syncBlock

            if let notice = model.notice {
                AthosNoticeRow(
                    text: notice,
                    color: model.noticeIsWarning ? AthosTheme.warning : AthosTheme.secondaryText,
                    systemImage: model.noticeIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
            }

            if let transcriptNotice {
                AthosNoticeRow(
                    text: transcriptNotice,
                    color: transcriptNotice == WatchCopy.transcriptSaveFailure ? AthosTheme.warning : AthosTheme.secondaryText,
                    systemImage: "text.bubble"
                )
            }

            // 同步结果说明放在按钮上方，确保小屏首屏可见，不必滚动才能看到反馈。
            if let syncMessage {
                AthosNoticeRow(
                    text: syncMessage,
                    color: AthosTheme.secondaryText,
                    systemImage: "info.circle"
                )
            }

            AthosPrimaryButton(
                title: isSyncing ? WatchCopy.syncChecking : WatchCopy.syncNow,
                systemImage: "arrow.triangle.2.circlepath",
                isEnabled: !isSyncing,
                action: onSyncNow
            )
            .accessibilityLabel(isSyncing ? WatchCopy.syncChecking : "立即同步")

            Button(action: onOpenLibrary) {
                HomeNavRowLabel(
                    title: WatchCopy.library,
                    subtitle: libraryCount > 0 ? "共 \(libraryCount) 段" : WatchCopy.libraryEmptyMessage,
                    badge: libraryCount > 0 ? "\(libraryCount)" : nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("手表上的录音，\(libraryCount) 段")
            .accessibilityAddTraits(.isButton)

            Text("Athos \(versionText)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(AthosTheme.secondaryText.opacity(0.75))
                .accessibilityLabel("Athos 版本 \(versionText)")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var syncBlock: some View {
        if let pendingText = model.pendingText {
            VStack(alignment: .leading, spacing: 2) {
                Text(pendingText)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                Text(model.pendingHint)
                    .font(.footnote)
                    .foregroundStyle(AthosTheme.secondaryText)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(WatchCopy.syncNoPending)
                .font(.footnote)
                .foregroundStyle(AthosTheme.secondaryText)
        }
    }
}

/// 实时「同步与录音」页。
struct SyncStatusView: View {
    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var router: WatchRouter
    @StateObject private var link = WatchLink.shared
    @StateObject private var ledger = WatchLedger.shared
    @StateObject private var library = SegmentStore()

    @State private var syncMessage: String?
    @State private var isSyncing = false

    private var transcriptNotice: String? {
        if let failureAt = ledger.lastTranscriptFailureAt {
            if let acceptedAt = ledger.lastTranscriptAccepted?.receivedAt {
                if failureAt > acceptedAt { return WatchCopy.transcriptSaveFailure }
            } else {
                return WatchCopy.transcriptSaveFailure
            }
        }
        if let event = ledger.lastTranscriptAccepted {
            return WatchPresentation.transcriptNotice(event)
        }
        return nil
    }

    var body: some View {
        RecordingPage {
            ScrollView {
                SyncStatusContent(
                    model: WatchPresentation.sync(link: link),
                    libraryCount: library.totalCount,
                    versionText: AppVersion.display,
                    syncMessage: syncMessage,
                    isSyncing: isSyncing,
                    transcriptNotice: transcriptNotice,
                    onSyncNow: syncNow,
                    onOpenLibrary: { router.push(.library) }
                )
            }
        }
        .navigationTitle(WatchCopy.syncAndLibrary)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            library.reload()
            link.activate()
        }
        .onChange(of: link.purgeRevision) { _, _ in
            library.reload()
        }
    }

    private func syncNow() {
        guard !isSyncing else { return }
        isSyncing = true
        syncMessage = nil
        Task { @MainActor in
            await Task.yield()
            let queued = link.syncPending()
            // 零返回可能是通道未激活、仍有积压或确实没有待发送，必须按真实状态说明（P1-05）。
            syncMessage = SyncFeedbackPolicy.manualSyncMessage(
                queued: queued,
                pendingCount: link.pendingCount,
                activated: link.isActivated
            )
            isSyncing = false
        }
    }
}
