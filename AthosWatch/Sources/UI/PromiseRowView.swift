import SwiftUI

/// 承诺列表中的一张卡片：标题区可点进详情，行内只保留「完成」。
struct PromiseCardRow: View {
    let card: PromiseCardModel
    var onOpenDetail: (() -> Void)? = nil
    var onComplete: (() -> Void)? = nil
    var actionsDisabled: Bool = false

    private var dueColor: Color { AthosTheme.listening }

    var body: some View {
        VStack(alignment: .leading, spacing: AthosTheme.Space.button) {
            titleArea
            actions
        }
        .padding(.vertical, 2)
    }

    private var cardLabel: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(card.dueText)
                        .font(.subheadline)
                        .foregroundStyle(dueColor)
                        .fixedSize(horizontal: false, vertical: true)
                    if card.showsReschedule {
                        Text(card.rescheduleText)
                            .font(.subheadline)
                            .foregroundStyle(AthosTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if card.isManual {
                        Text(WatchCopy.manualBadge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AthosTheme.secondaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(AthosTheme.secondaryText.opacity(0.16))
                            )
                    }
                }
            }
            Spacer(minLength: 0)
            if onOpenDetail != nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AthosTheme.secondaryText)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: AthosTheme.minTap, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var titleArea: some View {
        if let onOpenDetail {
            Button(action: onOpenDetail) {
                cardLabel
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(cardAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
        } else {
            cardLabel
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(cardAccessibilityLabel)
        }
    }

    private var cardAccessibilityLabel: String {
        var parts = [card.title, card.dueText]
        if card.showsReschedule { parts.append(card.rescheduleText) }
        parts.append(card.statusText)
        return parts.joined(separator: "，")
    }

    @ViewBuilder
    private var actions: some View {
        AthosInlineButton(
            title: WatchCopy.complete,
            systemImage: "checkmark.circle",
            tint: AthosTheme.brand,
            isEnabled: !actionsDisabled
        ) { onComplete?() }
        .accessibilityLabel("完成，\(card.title)")
    }
}
