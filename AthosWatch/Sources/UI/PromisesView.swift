import SwiftUI

/// 手表上的「答应了什么」（v2.4.0）。
///
/// 内容全部由手表本地账本判断（手机只回传转写文本）。操作结果只有在账本真正
/// 落盘成功后才提示；失败时保留原条目并说明「更改未保存」。
struct PromisesView: View {

    @EnvironmentObject private var controller: RecordingController
    @EnvironmentObject private var router: WatchRouter
    @Environment(\.isLuminanceReduced) private var luminanceReduced
    @StateObject private var model = WatchLedger.shared
    @StateObject private var link = WatchLink.shared

    @State private var feedback: String?
    @State private var feedbackIsWarning = false
    @State private var failureMessage: String?
    @State private var feedbackTask: Task<Void, Never>?

    private var cards: [PromiseCardModel] {
        WatchPresentation.split(model)
    }

    private var transcriptNoticeKind: TranscriptNoticeKind? {
        TranscriptNoticePolicy.kind(
            failureAt: model.lastTranscriptFailureAt,
            acceptedAt: model.lastTranscriptAccepted?.receivedAt,
            acceptedComplete: model.lastTranscriptAccepted?.complete
        )
    }

    private var transcriptNotice: String? {
        switch transcriptNoticeKind {
        case .saveFailure: return WatchCopy.transcriptSaveFailure
        case .partial: return WatchCopy.syncTranscriptPartial
        case .full: return WatchCopy.syncTranscriptFull
        case .legacy: return WatchCopy.syncTranscriptLegacy
        case .none: return nil
        }
    }

    private var emptyKind: PromisesEmptyKind {
        PromisesEmptyStatePolicy.kind(for: PromisesEmptyInput(
            hasHistory: model.hasMyDoneHistory,
            pendingCount: link.pendingCount,
            lastTranscriptComplete: model.lastTranscriptAccepted?.complete,
            hasTranscriptEvent: model.lastTranscriptAccepted != nil,
            hasAnyUtterance: model.hasAnyUtterance,
            lastReceiptLandedOrKept: link.lastReceipt.map { $0.outcome == .landed || $0.outcome == .keptLocal } ?? false,
            activated: link.isActivated,
            reachable: link.isReachable,
            lastReceiptNewerThanTranscript: {
                guard let receipt = link.lastReceipt,
                      receipt.outcome == .landed || receipt.outcome == .keptLocal,
                      let accepted = model.lastTranscriptAccepted else { return false }
                // 不同录音段的回执也代表新录音在等待转写（P2-01）。
                return receipt.segmentID != accepted.segmentID || receipt.at > accepted.receivedAt
            }(),
            hasWaitingTranscript: {
                guard let receipt = link.lastReceipt,
                      receipt.outcome == .landed || receipt.outcome == .keptLocal else { return false }
                guard let accepted = model.lastTranscriptAccepted else { return true }
                return receipt.segmentID != accepted.segmentID
            }()
        ))
    }

    private var emptyState: (title: String, message: String) {
        switch emptyKind {
        case .pending(let count):
            return (WatchCopy.emptyPendingTitle, "有 \(count) 段待发送，恢复连接后将继续同步。")
        case .allDone:
            return (WatchCopy.emptyAllDoneTitle, WatchCopy.emptyAllDoneMessage)
        case .partialTranscript:
            return (WatchCopy.emptyPartialTitle, WatchCopy.emptyPartialMessage)
        case .noFound:
            return (WatchCopy.emptyNoFoundTitle, WatchCopy.emptyNoFoundMessage)
        case .waitingTranscript:
            return (WatchCopy.emptyWaitingTitle, WatchCopy.emptyWaitingMessage)
        case .offline:
            return (WatchCopy.emptyOfflineTitle, WatchCopy.emptyOfflineMessage)
        case .noPromise:
            return (WatchCopy.emptyNoPromiseTitle, WatchCopy.emptyNoPromiseMessage)
        }
    }

    var body: some View {
        let current = cards
        List {
            if controller.isRunning {
                RecordingBanner(
                    phase: WatchPresentation.livePhase(controller),
                    seconds: controller.sessionSeconds
                ) {
                    router.popToRoot()
                }
                .listRowBackground(Color.clear)
            }

            if model.isReadOnly {
                AthosNoticeRow(text: WatchCopy.readOnlyNotice, color: AthosTheme.warning, systemImage: "lock.fill")
                    .listRowBackground(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
            }

            if let feedback {
                AthosNoticeRow(
                    text: feedback,
                    color: feedbackIsWarning ? AthosTheme.warning : AthosTheme.done,
                    systemImage: feedbackIsWarning ? "exclamationmark.circle" : "checkmark.circle.fill"
                )
                .listRowBackground(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
                .accessibilityLabel(feedback)
            }

            // 空态已经承载「已收到部分转写」时不再重复一行提示（P2-04）。
            if shouldShowTranscriptNotice, let transcriptNotice {
                AthosNoticeRow(
                    text: transcriptNotice,
                    color: transcriptNotice == WatchCopy.transcriptSaveFailure ? AthosTheme.warning : AthosTheme.secondaryText,
                    systemImage: "text.bubble"
                )
                .listRowBackground(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
            }

            if current.isEmpty {
                Section {
                    AthosEmptyState(title: emptyState.title, message: emptyState.message)
                }
            } else {
                Section(WatchCopy.activeSection) {
                    ForEach(current) { card in
                        row(for: card)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(AthosTheme.background)
        .navigationTitle(WatchCopy.promises)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            link.syncPending()
        }
        .onDisappear {
            feedbackTask?.cancel()
        }
        .onChange(of: luminanceReduced) { _, reduced in
            // 低亮度（AOD）由导航容器统一替换为隐私画面，这里收起系统弹层。
            if reduced {
                failureMessage = nil
            }
        }
        .alert("提示", isPresented: failureBinding) {
            Button(WatchCopy.errorAcknowledge, role: .cancel) {
                failureMessage = nil
            }
        } message: {
            Text(failureMessage ?? "")
        }
    }

    private var shouldShowTranscriptNotice: Bool {
        // 只对与空态标题重复的「已收到部分转写」去重；保存失败等更高优先级的
        // 提示始终显示，避免被空态隐藏（P2-04 / P1-R2-04）。
        TranscriptNoticePolicy.shouldShow(
            kind: transcriptNoticeKind,
            listIsEmpty: cards.isEmpty,
            emptyKind: emptyKind
        )
    }

    // MARK: - 行

    private func row(for card: PromiseCardModel) -> some View {
        PromiseCardRow(
            card: card,
            onOpenDetail: { router.push(.promiseDetail(card.id)) },
            onComplete: { perform(card.context(.complete)) },
            actionsDisabled: model.isReadOnly
        )
        .listRowBackground(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
    }

    // MARK: - 操作

    /// 所有操作都携带发起时的预期状态交给账本校验；过期卡片或确认框
    /// 不会被误写成成功，也不会覆盖手机刚刚更新的事项（P1-02 / P1-R2-02）。
    private func perform(_ context: PromiseActionContext) {
        switch model.perform(context) {
        case .performed:
            let text: String
            switch context.action {
            case .complete: text = WatchCopy.feedbackCompleted
            case .dismiss: text = WatchCopy.feedbackRemoved
            }
            showFeedback(text)
        case .alreadyHandled:
            showFeedback(WatchCopy.promiseHandled, warning: true)
        case .readOnly:
            failureMessage = WatchCopy.readOnlyNotice
        case .saveFailed:
            showFailure()
        }
    }

    private func showFeedback(_ text: String, warning: Bool = false) {
        feedback = text
        feedbackIsWarning = warning
        failureMessage = nil
        feedbackTask?.cancel()
        feedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            if feedback == text { feedback = nil }
        }
    }

    private func showFailure() {
        failureMessage = WatchCopy.actionFailure
    }

    private var failureBinding: Binding<Bool> {
        Binding(
            get: { failureMessage != nil && !luminanceReduced },
            set: { if !$0 && !luminanceReduced { failureMessage = nil } }
        )
    }
}
