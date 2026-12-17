import SwiftUI
import UIKit

/// 话题页：按真实聊天话题展示完整时间线（V2 第一稿）。
///
/// 这里不再按「10 分钟录音文件」列条目：一个话题可以跨多段录音，
/// 每张卡片给出时间范围、标题、摘要；只有确实有待办项的话题才单独列出待办，
/// 点开可以看原话并回听定位。转写内容更新后话题标记为过期，可一键重新整理。
struct TopicTimelineView: View {

    @ObservedObject private var topics = TopicStore.shared
    @ObservedObject private var localModel = LocalTopicModelStore.shared
    @StateObject private var playback = AudioPlayback()

    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var expanded: Set<String> = []
    @State private var playingSentenceID: String?
    @State private var showSettings = false
    @State private var hint: String?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        calendar.timeZone = .current
        return calendar
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                topBar
                header
                dayStrip
                localModelCard
                content
                versionFooter
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 96)
        }
        .scrollIndicators(.hidden)
        .onAppear {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let index = args.firstIndex(of: "-scrollToTopic"), index + 1 < args.count,
               let target = Int(args[index + 1]),
               let snapshot = topics.snapshot(for: selected),
               target >= 0, target < snapshot.topics.count {
                let topic = snapshot.topics[target]
                expanded.insert(topic.id)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    withAnimation(nil) { proxy.scrollTo(topic.id, anchor: .top) }
                }
            }
            #endif
        }
        .background {
            LinearGradient(colors: [Theme.sky, Theme.page], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .alert("提示", isPresented: Binding(
            get: { hint != nil },
            set: { if !$0 { hint = nil } }
        )) {
            Button("知道了", role: .cancel) { hint = nil }
        } message: {
            Text(hint ?? "")
        }
        .onAppear {
            let days = topics.availableDays()
            if !days.contains(selected), let first = days.first {
                selected = first
            }
            topics.focus(on: selected)
            topics.refresh()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-expandFirstTopic"),
               let first = topics.snapshot(for: selected)?.topics.first {
                expanded.insert(first.id)
            }
            if ProcessInfo.processInfo.arguments.contains("-showSettings") {
                showSettings = true
            }
            #endif
        }
        .onChange(of: localModel.state) { _, newState in
            // 模型下载/载入/重试就绪：清除历史失败标记，立刻补跑缺失或过期的话题整理。
            if newState == .ready {
                topics.modelDidBecomeReady()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // R03-C：模型恢复可用 / App 回前台时补偿扫描缺失或过期的话题
            topics.refresh()
        }
        }
    }

    // MARK: - 顶栏与日期

    private var topBar: some View {
        HStack(alignment: .center) {
            Text("话题")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.ink)

            Spacer()

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ink.opacity(0.82))
            .background(Theme.card.opacity(0.82), in: Capsule())
            .accessibilityLabel("设置")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(dayTitle(selected))
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("按真实聊天话题整理，不再按录音文件切段；只有存在待办的话题才列出待办。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dayStrip: some View {
        let days = topics.availableDays()
        return Group {
            if !days.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(days, id: \.self) { day in
                            dayChip(day)
                        }
                    }
                }
            }
        }
    }

    private func dayChip(_ day: Date) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selected)
        return Button {
            let dayStart = calendar.startOfDay(for: day)
            selected = dayStart
            expanded.removeAll()
            playingSentenceID = nil
            playback.stop()
            topics.focus(on: dayStart)
        } label: {
            VStack(spacing: 2) {
                Text(dayNumber(day))
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(calendar.isDateInToday(day) ? "今天" : weekdayShort(day))
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(isSelected ? Color.white : Theme.ink)
            .frame(width: 54, height: 52)
            .background(isSelected ? Theme.accent : Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dayTitle(day))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        let status = topics.status(for: selected)
        let snapshot = topics.snapshot(for: selected)

        if topics.storeReadOnly {
            storageRecoveryCard
        } else if let error = topics.lastError {
            errorBanner(error)
        }
        if status == .organizing {
            organizingCard
        }
        if case .failed(let message) = status {
            failureCard(message, hasOldSnapshot: snapshot != nil && snapshot?.isStale == false)
        }

        if let snapshot {
            if snapshot.isStale {
                staleCard
            } else {
                if !snapshot.completenessNotes.isEmpty {
                    noticeCard(snapshot.completenessNotes.joined(separator: "\n"))
                }
                if !snapshot.reviewNotes.isEmpty {
                    noticeCard(snapshot.reviewNotes.joined(separator: "\n"))
                }
                if topics.hasPendingTranscription(on: selected) {
                    noticeCard("这一天还有录音在等待转写，转写完成后会自动重新整理。")
                }
                if topics.hasFailedTranscription(on: selected) {
                    noticeCard("这一天有录音转写失败，可在录音页重试；重试成功后会自动重新整理。")
                }
                if topics.hasPartialTranscription(on: selected) {
                    noticeCard("有录音存在识别缺口（部分内容未转出文字），原话与话题可能不完整，可在录音页重试补转。")
                }
                snapshotSummary(snapshot, status: status)
                if snapshot.topics.isEmpty {
                    emptyCard(
                        title: "还没有整理出话题",
                        detail: "这一天的转写内容暂时无法归入任何话题，可以重新整理试试。",
                        showsOrganize: canOrganize && status != .organizing
                    )
                } else {
                    ForEach(snapshot.topics) { topic in
                        topicCard(topic)
                    }
                    if !snapshot.ignoredSentenceIDs.isEmpty {
                        Text("另有 \(snapshot.ignoredSentenceIDs.count) 句寒暄或语气词未归入话题")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } else if status != .organizing, !isFailed(status) {
            if topics.availableDays().isEmpty {
                emptyCard(
                    title: "还没有可整理的话题",
                    detail: "手表把录音传到手机并完成转写后，会自动按真实聊天话题整理在这里。",
                    showsOrganize: false
                )
            } else if !topics.sentences(on: selected).isEmpty {
                // R11：已有可用句子时，其他未完成录音不阻断手动整理；分别说明待转写/失败
                emptyCard(
                    title: topics.hasPartialTranscription(on: selected) ? "有部分转写待整理" : "这一天还没整理话题",
                    detail: readyDetail(),
                    showsOrganize: canOrganize
                )
            } else if topics.hasPendingTranscription(on: selected) {
                emptyCard(
                    title: "还有录音在等待转写",
                    detail: "转写完成并自动整理后，这里会按话题显示这一天的完整时间线。",
                    showsOrganize: false
                )
            } else if topics.hasFailedTranscription(on: selected) {
                emptyCard(
                    title: "这一天的录音转写失败",
                    detail: "请到录音页点重试；转写成功并自动整理后，这里会按话题显示完整时间线。",
                    showsOrganize: false
                )
            } else {
                emptyCard(
                    title: "这一天还没有可整理的话题",
                    detail: "这一天的录音没有可用的转写内容；若已有摘要记录，可能对应录音已被删除，重新转写后会按新内容整理。",
                    showsOrganize: false
                )
            }
        }
    }

    /// 有可用句子但尚未生成话题时的说明文案（模型不可用原因安全展开 Optional）。
    private func readyDetail() -> String {
        let unavailableMessage = TopicModelProvider.unavailableMessage ?? "原因未知"
        let partial = topics.hasPartialTranscription(on: selected)
        var details: [String] = []
        if !TopicModelProvider.isAvailable {
            details.append("本机语义模型暂不可用（\(unavailableMessage)）。转写内容与回听仍可用；在设置下载本机 Qwen3-4B 模型（或开启 Apple 智能）后会自动整理成话题。")
        } else if partial {
            details.append("部分转写存在识别缺口，可先整理已有内容，缺口句仍可在原话中核对。")
        } else {
            details.append("已转写的句子还在，点一下即可按聊天话题提炼标题、摘要和待办。")
        }
        if topics.hasPendingTranscription(on: selected) {
            details.append("另有录音还在等待转写，转写完成后会自动补齐。")
        }
        if topics.hasFailedTranscription(on: selected) {
            details.append("另有录音转写失败，可在录音页重试。")
        }
        return details.joined(separator: "\n")
    }

    /// 存储只读/损坏时的恢复入口（R04）：明确展示原因，备份后重建派生记录。
    private var storageRecoveryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 12))
                Text("话题记录需要恢复")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Theme.pending)
            Text(topics.lastError ?? "话题记录当前为只读，暂时无法保存新的整理结果。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !topics.isDemoMode {
                Button {
                    if topics.resetCorruptStore() { hint = "已备份原话题记录并重建，正在重新整理。" }
                } label: {
                    Text("备份并重建话题记录")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.pending.opacity(0.14), in: Capsule())
                        .foregroundStyle(Theme.pending)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("备份并重建话题记录")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.pending.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// 本机语义模型未就绪且有可整理原话时的引导卡：直接在话题页下载 Qwen3-4B（不依赖 Apple Intelligence）。
    @ViewBuilder
    private var localModelCard: some View {
        if !topics.isDemoMode, !TopicModelProvider.isAvailable, !topics.sentences(on: selected).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("本机语义模型尚未就绪")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
                Text(localModelDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                localModelControl
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var localModelDetail: String {
        switch localModel.state {
        case .notDownloaded:
            return "已转写的原话还在。下载 \(LocalTopicModelSpec.displayName)（\(LocalTopicModelSpec.approximateSizeText)）后，不依赖 Apple Intelligence 也能在本机按话题整理，下载一次后可离线使用。"
        case .downloading(let progress):
            return "正在下载 \(Int((min(1, max(0, progress)) * 100).rounded()))% · 请保持 Athos 在前台，完成后会自动开始整理。"
        case .loading:
            return "正在载入模型…"
        case .failed(let reason):
            return "上次未能就绪：\(reason)"
        case .ready:
            return ""
        }
    }

    @ViewBuilder
    private var localModelControl: some View {
        switch localModel.state {
        case .notDownloaded:
            Button {
                localModel.downloadModel()
            } label: {
                Label("下载本机模型（\(LocalTopicModelSpec.approximateSizeText)）", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.accent, in: Capsule())
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下载本机语义模型")
        case .downloading(let progress):
            ProgressView(value: min(1, max(0, progress)))
                .tint(Theme.accent)
        case .loading:
            ProgressView()
                .tint(Theme.accent)
        case .failed:
            Button {
                localModel.retry()
            } label: {
                Label("重试", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.accent, in: Capsule())
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重试本机语义模型")
        case .ready:
            EmptyView()
        }
    }

    /// 只有真实数据、存储可写且模型可用时才显示整理入口（R11）。
    private var canOrganize: Bool {
        !topics.isDemoMode && !topics.storeReadOnly && TopicModelProvider.isAvailable
    }

    private func isFailed(_ status: TopicStore.DayStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func noticeCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .semibold))
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.accent.opacity(0.9))
        .padding(10)
        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func errorBanner(_ message: String) -> some View {        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .padding(.top, 2)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.pending)
        .padding(10)
        .background(Theme.pending.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func snapshotSummary(_ snapshot: TopicDaySnapshot, status: TopicStore.DayStatus) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            let parts = summaryParts(snapshot)
            Text(parts)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink.opacity(0.78))
            Spacer(minLength: 4)
            if status != .organizing, canOrganize {
                Button {
                    Task { await topics.organize(day: selected) }
                } label: {
                    Label(snapshot.topics.isEmpty ? "整理话题" : "重新整理", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Theme.accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(snapshot.topics.isEmpty ? "整理话题" : "重新整理话题")
            }
        }
    }

    private var organizingCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在按聊天话题整理这一天的转写…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.8))
                Spacer(minLength: 0)
            }
            if let detail = topics.progress(for: selected) {
                Text("\(detail) · 结果会按话题逐个生成并校验")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在整理话题")
    }

    private func failureCard(_ message: String, hasOldSnapshot: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                Text("本次整理没有完成")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Theme.pending)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if hasOldSnapshot {
                Text("下面显示的是上一次成功保存的内容，可能已与最新转写不一致。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            if canOrganize {
                Button {
                    Task { await topics.organize(day: selected) }
                } label: {
                    Text("重试整理")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.pending.opacity(0.14), in: Capsule())
                        .foregroundStyle(Theme.pending)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.pending.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// 转写变化后旧 digest 已不可信：隐藏旧摘要与待办，只保留重新整理入口。
    private var staleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                Text("话题已过期")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Theme.pending)
            Text("这一天的转写内容有更新（新增、删除或重新转写），旧话题与待办已隐藏，避免引用错误的原话。请重新整理。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if canOrganize {
                Button {
                    Task { await topics.organize(day: selected) }
                } label: {
                    Label("重新整理", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.pending.opacity(0.14), in: Capsule())
                        .foregroundStyle(Theme.pending)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.pending.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func emptyCard(title: String, detail: String, showsOrganize: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if showsOrganize {
                Button {
                    Task { await topics.organize(day: selected) }
                } label: {
                    Label("整理话题", systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Theme.accent, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 话题卡片

    private func topicCard(_ topic: TopicDisplayItem) -> some View {
        let isExpanded = expanded.contains(topic.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(timeRangeText(topic))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("·")
                Text(durationText(topic.duration))
                Spacer(minLength: 4)
                if !topic.speakers.isEmpty {
                    Text(topic.speakers.joined(separator: "、"))
                        .lineLimit(1)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.bar)
            .accessibilityElement(children: .combine)

            Text(topic.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)

            Text(topic.summary)
                .font(.system(size: 14))
                .foregroundStyle(.primary.opacity(0.82))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if topic.showsActionSection {
                actionSection(topic)
            }

            Divider().opacity(0.6)

            Button {
                if isExpanded {
                    expanded.remove(topic.id)
                } else {
                    expanded.insert(topic.id)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                    Text("\(topic.sentences.count) 句原话")
                        .font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 0)
                    Text(isExpanded ? "收起" : "查看原话与回听")
                        .font(.system(size: 12))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起原话" : "展开原话")

            if isExpanded {
                sentenceList(topic)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.ink.opacity(0.05), lineWidth: 1)
        )
    }

    /// 只有话题里确实有待办项时才会调用。
    private func actionSection(_ topic: TopicDisplayItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "checklist")
                    .font(.system(size: 11, weight: .semibold))
                Text("待办 \(topic.actionItems.count) 项")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.pending)

            ForEach(topic.actionItems) { item in
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .strokeBorder(Theme.pending, lineWidth: 1.5)
                        .frame(width: 14, height: 14)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.text)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let deadline = item.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !deadline.isEmpty {
                            Text("期限：\(deadline)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.pending)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .background(Theme.pending.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("待办 \(topic.actionItems.count) 项")
    }

    private func sentenceList(_ topic: TopicDisplayItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(topic.sentences) { sentence in
                sentenceRow(sentence)
            }
        }
        .padding(.top, 2)
    }

    private func sentenceRow(_ sentence: TranscriptSentence) -> some View {
        let isPlaying = playingSentenceID == sentence.id && playback.isPlaying
        return Button {
            play(sentence)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Text(clockText(sentence.wallTime))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .leading)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sentence.speaker.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(sentence.speaker.isMe ? Theme.accent : .secondary)
                    Text(sentence.text)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if sentence.isTimeEstimated {
                        Text("时间为估算")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: isPlaying ? "waveform" : "play.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isPlaying ? Theme.accent : .secondary)
                    .padding(.top, 2)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isPlaying ? Theme.accent.opacity(0.08) : Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(sentence.speaker.displayName)，\(clockText(sentence.wallTime))，\(sentence.text)")
        .accessibilityHint(isPlaying ? "点按停止播放" : "点按回听这句原话")
    }

    private var versionFooter: some View {
        Text("Athos \(AppVersion.display)")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            .accessibilityLabel("Athos 版本 \(AppVersion.current)")
    }

    // MARK: - 操作

    private func play(_ sentence: TranscriptSentence) {
        // R12：演示模式不访问真实录音库，直接禁用回听并说明原因
        if topics.isDemoMode {
            playingSentenceID = nil
            hint = "演示数据没有独立录音文件，不能回听；真实录音可在原话行点按回听。"
            return
        }
        if playingSentenceID == sentence.id, playback.isPlaying {
            playback.stop()
            playingSentenceID = nil
            return
        }
        guard let item = AudioLibrary.shared.items.first(where: { $0.id == sentence.audioSegmentID }),
              FileManager.default.fileExists(atPath: item.url.path) else {
            playingSentenceID = nil
            hint = "这句原话对应的录音不在手机里（原录音已删除或尚未落地），无法回听。"
            return
        }
        if playback.toggle(item.url, from: sentence.audioOffset) {
            playingSentenceID = playback.isPlaying ? sentence.id : nil
        } else {
            playingSentenceID = nil
            hint = playback.lastError ?? "这段录音暂时无法播放。"
        }
    }

    // MARK: - 文案

    private func summaryParts(_ snapshot: TopicDaySnapshot) -> String {
        var parts = ["\(snapshot.topicCount) 个话题"]
        parts.append(snapshot.actionCount > 0 ? "\(snapshot.actionCount) 条待办" : "无待办")
        if let range = snapshot.timeRange {
            parts.append("\(clockText(range.lowerBound))–\(clockText(range.upperBound))")
        }
        return parts.joined(separator: " · ")
    }

    private func dayTitle(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: day)
    }

    private func dayNumber(_ day: Date) -> String {
        "\(calendar.component(.day, from: day))"
    }

    private func weekdayShort(_ day: Date) -> String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return names[max(0, calendar.component(.weekday, from: day) - 1)]
    }

    private func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private func timeRangeText(_ topic: TopicDisplayItem) -> String {
        let start = clockText(topic.startAt)
        let end = clockText(topic.endAt)
        return start == end ? start : "\(start)–\(end)"
    }

    private func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(max(total, 1)) 秒" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
    }
}
