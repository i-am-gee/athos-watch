import SwiftUI

/// 承诺详情内容：帮助用户判断判断是否正确。
/// 只读取账本已关联的原话，不生成新的摘要。
struct PromiseDetailContent: View {
    let detail: PromiseDetailModel
    var isReadOnly: Bool = false
    /// 回调携带**用户点击/打开确认框时**看到的状态快照。
    var onComplete: ((PromiseAnchor) -> Void)? = nil
    var onDismiss: ((PromiseAnchor) -> Void)? = nil

    @Environment(\.isLuminanceReduced) private var luminanceReduced
    @State private var showDismissConfirm = false
    /// 打开「不是我答应的」确认框时捕获的锚点：账本在框打开期间变化时，旧确认不得生效。
    @State private var pendingDismissAnchor: PromiseAnchor?

    private var statusColor: Color {
        detail.anchor == nil ? AthosTheme.secondaryText : AthosTheme.listening
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AthosTheme.Space.block) {
                VStack(alignment: .leading, spacing: AthosTheme.Space.hair) {
                    Text(detail.statusText)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(statusColor)
                    Text(detail.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if detail.isManual {
                        Text(WatchCopy.manualBadge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AthosTheme.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(AthosTheme.secondaryText.opacity(0.16))
                            )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(WatchCopy.detailDueTitle)
                        .font(.footnote)
                        .foregroundStyle(AthosTheme.secondaryText)
                    Text(detail.dueText)
                        .font(.body)
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    if let reschedule = detail.rescheduleText {
                        Text(reschedule)
                            .font(.footnote)
                            .foregroundStyle(AthosTheme.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !detail.utterances.isEmpty {
                    VStack(alignment: .leading, spacing: AthosTheme.Space.hair) {
                        Text(WatchCopy.detailUtteranceTitle)
                            .font(.footnote)
                            .foregroundStyle(AthosTheme.secondaryText)
                        ForEach(Array(detail.utterances.enumerated()), id: \.offset) { _, text in
                            Text("“\(text)”")
                                .font(.footnote)
                                .foregroundStyle(AthosTheme.secondaryText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        // 音频副本主要在手机 Inbox；手表不假装能播，给出明确的手机回听引导。
                        Label(WatchCopy.detailListenOnPhone, systemImage: "iphone")
                            .font(.footnote)
                            .foregroundStyle(AthosTheme.secondaryText)
                            .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if detail.isHandled {
                    // 最新状态已处理：禁用并隐藏旧操作，只说明事实（P1-02）。
                    AthosNoticeRow(
                        text: WatchCopy.promiseHandled,
                        color: AthosTheme.secondaryText,
                        systemImage: "checkmark.circle"
                    )
                } else {
                    if isReadOnly {
                        AthosNoticeRow(text: WatchCopy.readOnlyNotice, color: AthosTheme.warning, systemImage: "lock.fill")
                    }
                    actions
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(AthosTheme.background)
        .onChange(of: luminanceReduced) { _, reduced in
            // 进入低亮度（AOD）时收起确认框，避免私人内容通过系统弹层停留在常亮屏上。
            if reduced {
                showDismissConfirm = false
                pendingDismissAnchor = nil
            }
        }
        .confirmationDialog(
            WatchCopy.confirmDismissTitle,
            isPresented: $showDismissConfirm,
            titleVisibility: .visible
        ) {
            Button(WatchCopy.remove, role: .destructive) {
                let anchor = pendingDismissAnchor
                pendingDismissAnchor = nil
                if let anchor { onDismiss?(anchor) }
            }
            Button(WatchCopy.cancel, role: .cancel) {
                pendingDismissAnchor = nil
            }
        } message: {
            Text(WatchCopy.confirmDismissMessage)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if detail.anchor == nil {
            EmptyView()
        } else {
            VStack(spacing: AthosTheme.Space.button) {
                AthosPrimaryButton(title: WatchCopy.complete, systemImage: "checkmark.circle", isEnabled: !isReadOnly && detail.anchor != nil) {
                    if let anchor = detail.anchor { onComplete?(anchor) }
                }
                .accessibilityLabel("完成，\(detail.title)")
                AthosSecondaryButton(title: WatchCopy.notMine, foreground: AthosTheme.danger, isEnabled: !isReadOnly && detail.anchor != nil) {
                    pendingDismissAnchor = detail.anchor
                    showDismissConfirm = true
                }
                .accessibilityLabel("不是我答应的，移除，\(detail.title)")
            }
        }
    }
}

/// 实时承诺详情：按 UUID 从账本读取最新状态，操作成功才返回列表。
struct PromiseDetailView: View {
    let commitmentID: UUID

    @EnvironmentObject private var router: WatchRouter
    @Environment(\.isLuminanceReduced) private var luminanceReduced
    @StateObject private var model = WatchLedger.shared
    @State private var failureMessage: String?

    var body: some View {
        RecordingPage {
            Group {
                if let commitment = model.commitment(id: commitmentID) {
                    PromiseDetailContent(
                        detail: WatchPresentation.detail(for: commitment, ledger: model),
                        isReadOnly: model.isReadOnly,
                        onComplete: { anchor in perform(.complete, expecting: anchor) },
                        onDismiss: { anchor in perform(.dismiss, expecting: anchor) }
                    )
                } else {
                    ScrollView {
                        AthosEmptyState(
                            title: "这条承诺已不在此列表中",
                            message: "它可能已经在 iPhone 或手表上被处理。返回列表查看最新状态。"
                        )
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                    }
                    .background(AthosTheme.background)
                }
            }
        }
        .navigationTitle(WatchCopy.promiseDetail)
        .navigationBarTitleDisplayMode(.inline)
        .alert("提示", isPresented: failureBinding) {
            Button(WatchCopy.errorAcknowledge, role: .cancel) { failureMessage = nil }
        } message: {
            Text(failureMessage ?? "")
        }
    }

    private func perform(_ action: PromiseAction, expecting anchor: PromiseAnchor) {
        let context = PromiseActionContext(id: commitmentID, action: action, anchor: anchor)
        switch model.perform(context) {
        case .performed:
            router.pop()
        case .alreadyHandled:
            // 页面会随账本刷新显示「这条承诺已处理」并撤掉旧操作。
            failureMessage = WatchCopy.promiseHandled
        case .readOnly:
            failureMessage = WatchCopy.readOnlyNotice
        case .saveFailed:
            failureMessage = WatchCopy.actionFailure
        }
    }

    private var failureBinding: Binding<Bool> {
        Binding(
            get: { failureMessage != nil && !luminanceReduced },
            set: { if !$0 && !luminanceReduced { failureMessage = nil } }
        )
    }
}
