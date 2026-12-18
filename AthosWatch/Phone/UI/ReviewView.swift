import SwiftUI

/// 复盘：本周指标与这周的原话；「全部记忆」按月归档所有记下过的承诺。
struct ReviewView: View {

    @EnvironmentObject private var store: PromiseStore
    @State private var scope: Scope = .week

    private enum Scope: String, CaseIterable, Identifiable {
        case week = "本周"
        case all = "全部记忆"
        var id: String { rawValue }
    }

    private var review: WeeklyReview { store.review }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("复盘")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.ink)

                scopeSwitch

                if scope == .week {
                    weeklyContent
                } else {
                    archiveContent
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 96)
        }
        .scrollIndicators(.hidden)
        .background {
            LinearGradient(colors: [Theme.sky, Theme.page], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    private var scopeSwitch: some View {
        HStack(spacing: 4) {
            ForEach(Scope.allCases) { option in
                let selected = scope == option
                Button {
                    withAnimation(.snappy(duration: 0.2)) { scope = option }
                } label: {
                    Text(option.rawValue)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.ink : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            selected ? Color(.systemBackground) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .shadow(color: selected ? .black.opacity(0.07) : .clear, radius: 4, x: 0, y: 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 本周

    @ViewBuilder
    private var weeklyContent: some View {
        headlineCard
        metricGrid
        if let advice = review.advice {
            adviceCard(advice)
        }
        transcriptSection
    }

    private var headlineCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(weekRange)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Text(review.headline)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var weekRange: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        let end = review.weekEnd.addingTimeInterval(-1)
        return "\(formatter.string(from: review.weekStart)) — \(formatter.string(from: end))"
    }

    private var metricGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            MetricTile(
                title: "本周答应",
                value: "\(review.metrics.created)",
                color: Theme.accent
            )
            MetricTile(
                title: "本周完成",
                value: "\(review.metrics.done)",
                color: Theme.done
            )
            MetricTile(
                title: "答应时没定时间",
                value: "\(review.metrics.createdWithoutDue)",
                caption: review.metrics.created == 0 ? nil : "占本周 \(Int(review.metrics.noDueRate * 100))%",
                color: Theme.pending
            )
            MetricTile(
                title: "后来改期",
                value: "\(review.metrics.rescheduledFromNoDue)",
                caption: review.metrics.createdWithoutDue == 0
                    ? nil
                    : "其中 \(Int(review.metrics.churnAfterNoDue * 100))% 改过",
                color: Theme.rescheduled
            )
        }
    }

    private func adviceCard(_ advice: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 14))
                .foregroundStyle(Theme.pending)
                .padding(.top, 2)
            Text(advice)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.pending.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("这周的原话")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)

            // 原话清单与指标共用范围：只取本人有效承诺关联的原话，不含归档候选/请求。
            let validUtteranceIDs = Set(store.validCommitments.flatMap { $0.revisions.compactMap(\.utteranceID) })
            let lines = store.validUtterances
                .filter {
                    validUtteranceIDs.contains($0.id)
                        && $0.recordedAt >= review.weekStart && $0.recordedAt < review.weekEnd
                }
                .sorted { $0.recordedAt > $1.recordedAt }

            if lines.isEmpty {
                EmptyHint(text: "本周暂无相关承诺原话。")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, utterance in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(DueText.stamp(utterance.recordedAt))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                Text("「\(utterance.text)」")
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                            }
                            Spacer(minLength: 0)
                            Text(utterance.speaker.displayName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 9)

                        if index < lines.count - 1 {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: - 全部记忆（原「长期记忆」）

    private var archiveContent: some View {
        let valid = store.validCommitments
        return VStack(alignment: .leading, spacing: 14) {
            Text("\(valid.count) 条有效承诺 · \(store.validUtterances.count) 句原话")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            if memoryGroups.isEmpty {
                EmptyHint(text: "还没有记下任何承诺。手表录音转写完、识别出承诺后，会出现在这里。")
            } else {
                ForEach(memoryGroups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(group.title) · \(group.items.count) 条")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, commitment in
                                memoryRow(commitment)
                                if index < group.items.count - 1 {
                                    Divider().opacity(0.45).padding(.leading, 14)
                                }
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }
        }
    }

    private struct MonthGroup: Identifiable {
        let id: String
        let title: String
        let items: [Commitment]
    }

    private var memoryGroups: [MonthGroup] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy年M月"
        var buckets: [String: [Commitment]] = [:]
        for commitment in store.ledger.commitments {
            buckets[formatter.string(from: commitment.createdAt), default: []].append(commitment)
        }
        return buckets.keys
            .sorted { lhs, rhs in
                let left = buckets[lhs]?.first?.createdAt ?? .distantPast
                let right = buckets[rhs]?.first?.createdAt ?? .distantPast
                return left > right
            }
            .map { key in
                MonthGroup(
                    id: key,
                    title: key,
                    items: (buckets[key] ?? []).sorted { $0.createdAt > $1.createdAt }
                )
            }
    }

    private func memoryRow(_ commitment: Commitment) -> some View {
        let utterances = store.utterances(for: commitment)
        let category = EventCategory.classify(commitment.action + " " + utterances.map(\.text).joined(separator: " "))
        let tint = Theme.categoryColor(category)
        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: category.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(store.title(for: commitment))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(commitment.status == .done ? .secondary : Theme.ink)
                    .strikethrough(commitment.status == .done)
                    .lineLimit(2)
                Text("\(memoryDayText(commitment.createdAt)) · \(memoryStatusLabel(commitment)) · \(utterances.count) 句原话")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func memoryDayText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    /// 历史归档可保留，但旧待确认不再以「待确认」口吻出现（避免暗示还需审批）。
    private func memoryStatusLabel(_ commitment: Commitment) -> String {
        commitment.status == .needsConfirmation ? "历史归档" : commitment.status.label
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    var caption: String?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
            if let caption, !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
