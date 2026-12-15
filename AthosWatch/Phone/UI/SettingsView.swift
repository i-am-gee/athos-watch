import SwiftUI

/// 设置页（参考稿 图3）：关闭按钮 + 居中标题「设置」，
/// 品牌卡（Athos、版本号、本机处理）、「转写」与「时光与记忆」两组。
/// 每个开关都绑定到 `AppSettings` 并真实生效，说明文字写清关掉后会发生什么。
struct SettingsView: View {

    @ObservedObject private var settings = AppSettings.shared
    @EnvironmentObject private var store: PromiseStore
    @Environment(\.dismiss) private var dismiss

    @State private var infoMessage: String?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = .current
        return calendar
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    topBar
                    brandCard
                    transcriptionSection
                    memorySection
                    footer
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 36)
            }
            .scrollIndicators(.hidden)
            .background {
                LinearGradient(colors: [Theme.sky, Theme.page], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            .toolbar(.hidden, for: .navigationBar)
            .alert("本地模型", isPresented: Binding(
                get: { infoMessage != nil },
                set: { if !$0 { infoMessage = nil } }
            )) {
                Button("知道了", role: .cancel) { infoMessage = nil }
            } message: {
                Text(infoMessage ?? "")
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 34, height: 34)
                    .background(Theme.card.opacity(0.78), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")

            Spacer()

            Text("设置")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)

            Spacer()

            Color.clear.frame(width: 34, height: 34)
        }
    }

    // MARK: - 品牌卡

    private var brandCard: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.44, green: 0.53, blue: 0.97), Color(red: 0.28, green: 0.36, blue: 0.84)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(width: 44, height: 44)
                AthosMark()
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 28, height: 16)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Athos")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(AppVersion.display)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accent, in: Capsule())
                }
                Text("录音在手表上采集，文字在这台手机上转写")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            VStack(spacing: 4) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("本机处理")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }

    private func rowIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.bar)
            .frame(width: 22)
    }

    // MARK: - 转写

    private var transcriptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("转写")

            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    modeSwitch
                    Text(settings.transcriptionMode.caption)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)

                Divider().opacity(0.45).padding(.leading, 14)

                Button {
                    infoMessage = "本机转写：iOS 26 的 SpeechTranscriber 端侧模型（标为 Apple Speech），整段 10 分钟音频一次识别，先做音量归一化再识别。系统转写：改用 SFSpeechRecognizer 的系统语音服务，分窗识别兜底。"
                } label: {
                    HStack(spacing: 10) {
                        rowIcon("waveform.badge.mic")
                        Text("本地模型")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text("Apple Speech")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().opacity(0.45).padding(.leading, 14)

                HStack(spacing: 10) {
                    rowIcon("text.badge.checkmark")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("自动转写新录音")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text(settings.autoTranscribe
                             ? "收到的录音会自动转写并更新当日事件"
                             : "新录音先留在「待转写」，打开开关后自动补转")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: $settings.autoTranscribe)
                        .labelsHidden()
                        .tint(Theme.accent)
                        .accessibilityLabel("自动转写新录音")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: 4) {
            ForEach(AppSettings.TranscriptionMode.allCases) { mode in
                let selected = settings.transcriptionMode == mode
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        settings.transcriptionMode = mode
                    }
                } label: {
                    Text(mode.label)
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

    // MARK: - 时光与记忆

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("时光与记忆")

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    rowIcon("clock")
                    Text("记忆范围")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Menu {
                        ForEach(AppSettings.MemoryRange.allCases) { range in
                            Button {
                                settings.memoryRange = range
                            } label: {
                                if settings.memoryRange == range {
                                    Label(range.label, systemImage: "checkmark")
                                } else {
                                    Text(range.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(settings.memoryRange.label)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)

                Text("首页时间线只展示这个时段内记下的承诺与录音活动；选「全天」则全部展示。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 11)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().opacity(0.45).padding(.leading, 14)

                NavigationLink {
                    LongTermMemoryView()
                } label: {
                    HStack(spacing: 10) {
                        rowIcon("books.vertical")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("长期记忆")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.ink)
                            Text("所有记下过的承诺与它们的原话，按月归档")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Text("\(store.ledger.commitments.count) 条")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().opacity(0.45).padding(.leading, 14)

                HStack(spacing: 10) {
                    rowIcon("checklist")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("确认后写入提醒事项")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text(settings.writeReminders
                             ? "点「确认承诺」时同时写进系统提醒事项"
                             : "已关闭：确认只改状态，不碰系统提醒事项")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: $settings.writeReminders)
                        .labelsHidden()
                        .tint(Theme.accent)
                        .accessibilityLabel("确认后写入提醒事项")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Text("Athos \(AppVersion.display)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Athos 版本 \(AppVersion.current)")
            Spacer()
        }
        .padding(.top, 4)
    }
}

// MARK: - 长期记忆

/// 所有记下过的承诺（含已完成 / 已放弃 / 已被取代），按「记下的月份」倒序分组。
/// 每一条都能看到当时的状态与句数——这里只是归档，改状态仍回首页。
struct LongTermMemoryView: View {

    @EnvironmentObject private var store: PromiseStore

    private struct MonthGroup: Identifiable {
        let id: String
        let title: String
        let items: [Commitment]
    }

    private var monthFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy年M月"
        return formatter
    }

    private var dayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }

    private var groups: [MonthGroup] {
        let formatter = monthFormatter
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard

                if groups.isEmpty {
                    EmptyHint(text: "还没有记下任何承诺。手表录音转写完、识别出承诺后，会出现在这里。")
                } else {
                    ForEach(groups) { group in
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
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background {
            LinearGradient(colors: [Theme.sky, Theme.page], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .navigationTitle("长期记忆")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var summaryCard: some View {
        let commitments = store.ledger.commitments
        let done = commitments.filter { $0.status == .done }.count
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(commitments.count) 条承诺 · \(store.ledger.utterances.count) 句原话")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("从最早一次答应到最近一次改期，原话和结论都留着；其中 \(done) 条已完成。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func memoryRow(_ commitment: Commitment) -> some View {
        let utterances = store.utterances(for: commitment)
        let symbol = EventCategory.classify(commitment.action + " " + utterances.map(\.text).joined(separator: " "))
        let tint = Theme.categoryColor(symbol)
        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: symbol.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(store.title(for: commitment))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(commitment.status == .done ? .secondary : Theme.ink)
                    .strikethrough(commitment.status == .done)
                    .lineLimit(2)
                Text("\(dayFormatter.string(from: commitment.createdAt)) · \(commitment.status.label) · \(commitment.revisions.count) 句原话")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
