import Combine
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
    @ObservedObject private var actionStore = ActionEditStore.shared
    @ObservedObject private var outbox = CommandOutbox.shared
    @ObservedObject private var diagnosticAck = DiagnosticAckStore.shared
    @ObservedObject private var transcriptionMonitor = TranscriptionMonitor.shared
    @ObservedObject private var audioLibrary = AudioLibrary.shared
    @EnvironmentObject private var promiseStore: PromiseStore
    @StateObject private var playback = AudioPlayback()

    @State private var selected = Calendar.current.startOfDay(for: Date())
    /// 话题瀑布流默认加载最近 7 天，下滑到末尾再追加 7 天更早日期（与承诺页同一分页规则）。
    @State private var visibleDayCount = DayFeedPaging.defaultPageSize
    @State private var expanded: Set<String> = []
    @State private var playingSentenceID: String?
    @State private var playingTopicID: String?
    @State private var showIssues = false
    @State private var showLog = false
    @State private var showMonthCalendar = false
    @State private var hint: String?
    @State private var toast: String?
    @State private var shareRequest: AudioShareRequest?
    @State private var topicShareRequest: TopicShareRequest?
    @State private var transcriptPreview: TranscriptPreviewRequest?
    @State private var editorContext: TopicActionEditorSheet.Context?
    @State private var clipSignaturesByDay: [String: String] = [:]
    @State private var didInitialDaySelection = false
    @State private var issueTracker = ActiveIssueTracker()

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
            VStack(alignment: .leading, spacing: 14) {
                topBar
                if topics.storeReadOnly {
                    storageRecoveryCard
                }
                header
                densitySection(proxy: proxy)
                content
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 96)
        }
        .scrollIndicators(.hidden)
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.ink.opacity(0.9), in: Capsule())
                    .padding(.bottom, 22)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .onAppear {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let index = args.firstIndex(of: "-scrollToTopic"), index + 1 < args.count,
               let target = Int(args[index + 1]),
               let snapshot = topics.snapshot(for: selected) {
                let ordered = TopicTimelineOrder.newestFirst(snapshot.topics)
                guard target >= 0, target < ordered.count else { return }
                let topic = ordered[target]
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
        .sheet(isPresented: $showIssues) {
            IssueCenterView(issues: activeIssues, onAction: handleIssueAction) {
                showLog = true
            }
        }
        .sheet(isPresented: $showLog) {
            DiagnosticLogView()
                // 日志查看后不再告警：日志类提示（整理补充说明、诊断记录等）用户无法直接处理，看过即视为已读。
                .onAppear { acknowledgeLogIssues() }
        }
        .sheet(isPresented: $showMonthCalendar) {
            MonthDensitySheet(
                initialSelected: selected,
                calendar: calendar,
                density: { topics.density(for: $0) },
                onSelect: { selectDay($0, focus: true, proxy: proxy, scroll: true) }
            )
        }
        .sheet(item: $topicShareRequest) { request in
            TopicShareSheet(request: request)
        }
        .sheet(item: $transcriptPreview) { request in
            TopicTranscriptPreview(request: request)
        }
        .sheet(item: $shareRequest) { request in
            AudioShareSheet(request: request)
        }
        .sheet(item: $editorContext) { context in
            TopicActionEditorSheet(context: context) { localID in
                submitJoin(topicID: context.topicID, localID: localID, day: context.day)
            }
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
            // 自动选择只在首次初始化时执行；用户主动选择的空日期或路由指定日期不被覆盖（review R11）。
            let days = topics.availableDays()
            if let resolved = TopicDaySelectionPolicy.initialSelection(
                current: selected,
                availableDays: days,
                hasInitialized: didInitialDaySelection,
                calendar: calendar
            ) {
                selected = resolved
            }
            didInitialDaySelection = true
            ensureDayVisible(selected)
            topics.focus(on: selected)
            if let route = AppNavigation.shared.route {
                handleNavigation(route, proxy: proxy)
            }
            refreshClipContent()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-expandFirstTopic"),
               let first = topics.snapshot(for: selected).map({ TopicTimelineOrder.newestFirst($0.topics).first }) ?? nil {
                expanded.insert(first.id)
            }
            // 设置入口已统一到录音页；旧参数转到录音页并打开设置。
            if ProcessInfo.processInfo.arguments.contains("-showSettings")
                || ProcessInfo.processInfo.arguments.contains("-openSettings") {
                AppNavigation.shared.openSettings()
            }
            if ProcessInfo.processInfo.arguments.contains("-openFirstShare"),
               let snapshot = topics.snapshot(for: selected),
               let topic = TopicTimelineOrder.newestFirst(snapshot.topics).first {
                expanded.insert(topic.id)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    openTopicShare(topic, day: selected)
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-openFirstTranscript"),
               let snapshot = topics.snapshot(for: selected),
               let topic = TopicTimelineOrder.newestFirst(snapshot.topics).first {
                expanded.insert(topic.id)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    openTranscript(topic, day: selected)
                }
            }
            // 隔离可写演示：自动点击第一条待办的「加入承诺」，用于验证非阻塞反馈与本机已加入状态。
            if ProcessInfo.processInfo.arguments.contains("-joinFirstAction"),
               let snapshot = topics.snapshot(for: selected) {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    let resolution = actionStore.resolution(for: selected, topics: snapshot.topics)
                    let ordered = TopicTimelineOrder.newestFirst(snapshot.topics)
                    if let first = ordered.first(where: { !(resolution.itemsByTopic[$0.id] ?? []).isEmpty }),
                       let item = resolution.itemsByTopic[first.id]?.first {
                        expanded.insert(first.id)
                        joinAction(topicID: first.id, item: item, day: selected)
                    }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-openIssues") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    showIssues = true
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-openLog") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    showLog = true
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-openMonthCalendar") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    showMonthCalendar = true
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-editFirstAction"),
               let snapshot = topics.snapshot(for: selected) {
                let resolution = actionStore.resolution(for: selected, topics: snapshot.topics)
                let ordered = TopicTimelineOrder.newestFirst(snapshot.topics)
                if let topic = ordered.first(where: { !(resolution.itemsByTopic[$0.id] ?? []).isEmpty }) {
                    let items = resolution.itemsByTopic[topic.id] ?? []
                    expanded.insert(topic.id)
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        if let first = items.first { openEditor(topic: topic, item: first, day: selected) }
                    }
                }
            }
            #endif
        }
        .onReceive(AppNavigation.shared.$route.compactMap { $0 }) { route in
            handleNavigation(route, proxy: proxy)
        }
        .onChange(of: localModel.state) { _, newState in
            // 模型下载/载入/重试就绪：清除历史失败标记，立刻补跑缺失或过期的话题整理。
            if newState == .ready {
                topics.modelDidBecomeReady()
            }
        }
        .onChange(of: topics.stateRevision) { _, _ in
            refreshClipContent()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // R03-C：模型恢复可用 / App 回前台时补偿扫描缺失或过期的话题
            topics.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .diagnosticLogDidClear)) { _ in
            // 清空/删除日志后同步清理日志类告警，不残留「需要处理」。
            acknowledgeLogIssues()
        }
        }
    }

    /// 跨 Tab 路由：持久路由状态在首次加载/切 Tab 过程中也不会丢（review F11）。
    private func handleNavigation(_ route: AppNavigation.Route, proxy: ScrollViewProxy) {
        guard route.tab == 0, let day = route.day else { return }
        let dayStart = calendar.startOfDay(for: day)
        selected = dayStart
        expanded.removeAll()
        playingSentenceID = nil
        playingTopicID = nil
        playback.stop()
        if let topicID = route.topicID {
            expanded.insert(topicID)
        }
        revealDay(dayStart, proxy: proxy)
        topics.focus(on: dayStart)
        refreshClipContent()
        AppNavigation.shared.consume(route.id)
    }

    /// 选中日期切换（含日期密度条、月历选择、瀑布流天分组标题）。
    private func selectDay(_ day: Date, focus: Bool, proxy: ScrollViewProxy? = nil, scroll: Bool = false) {
        let dayStart = calendar.startOfDay(for: day)
        let changed = !calendar.isDate(dayStart, inSameDayAs: selected)
        selected = dayStart
        if changed {
            expanded.removeAll()
            playingSentenceID = nil
            playingTopicID = nil
            playback.stop()
        }
        if focus {
            topics.focus(on: dayStart)
        }
        refreshClipContent()
        if scroll, let proxy {
            revealDay(dayStart, proxy: proxy)
        } else {
            ensureDayVisible(dayStart)
        }
    }

    // MARK: - 日期瀑布流（与承诺页同一分页方式）

    /// 瀑布流包含的日期：有原话/已存摘要/待转写录音的日期 + 有快照或整理状态的日期 + 当前选中日期。
    /// 选中日期始终保留一组（哪怕是空日期或未来日期），这样日期条选到没有内容的日期时能看到对应状态说明。
    private func feedDays(including extra: [Date] = []) -> [Date] {
        var set = Set<Date>()
        for day in topics.availableDays() { set.insert(calendar.startOfDay(for: day)) }
        for key in topics.snapshots.keys { set.insert(calendar.startOfDay(for: key)) }
        for key in topics.statusByDay.keys { set.insert(calendar.startOfDay(for: key)) }
        for day in extra { set.insert(calendar.startOfDay(for: day)) }
        set.insert(calendar.startOfDay(for: selected))
        return set.sorted(by: >)
    }

    private var visibleFeedDays: [Date] {
        let all = feedDays()
        return Array(all.prefix(max(1, visibleDayCount)))
    }

    /// 保证某天位于已加载分页内（定位到较早日期时自动补齐分页，不丢该天内容）。
    private func ensureDayVisible(_ day: Date) {
        let target = calendar.startOfDay(for: day)
        let all = feedDays(including: [target])
        if let index = all.firstIndex(of: target), index + 1 > visibleDayCount {
            visibleDayCount = index + 1
        }
    }

    private func revealDay(_ day: Date, proxy: ScrollViewProxy) {
        let target = calendar.startOfDay(for: day)
        ensureDayVisible(target)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000)
            withAnimation(nil) { proxy.scrollTo(target, anchor: .top) }
        }
    }

    /// 当前日期话题快照变化时让该日过期切片失效，并对就绪内容做一次按日管理的预热调度。
    /// 签名按日期分别保存：切换日期只改变展示，绝不因选中日变化而删除另一天仍有效的缓存（review R08）。
    private func refreshClipContent() {
        let capturedDay = selected
        let dayKey = TopicClipRules.dayKey(for: capturedDay, calendar: calendar)
        let sources = AudioClipExporter.catalog(items: AudioLibrary.shared.items).sources
        let signature = topics.snapshot(for: capturedDay).map {
            TopicClipRules.snapshotSignature(dayKey: dayKey, snapshot: $0, sources: sources)
                + "|" + (topics.hasPartialTranscription(on: capturedDay) ? "p" : "f")
        } ?? "nil"
        if let previous = clipSignaturesByDay[dayKey], previous != signature {
            TopicClipCoordinator.shared.invalidate(dayKey: dayKey)
        }
        clipSignaturesByDay[dayKey] = signature
        guard let snapshot = topics.snapshot(for: capturedDay),
              !snapshot.isStale,
              topics.status(for: capturedDay) != .organizing,
              !topics.isDemoMode || topics.allowsIsolatedDemoWrites else { return }
        let topicsList = snapshot.topics
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            // 延迟执行时仍使用捕获的日期与快照，不读取可能已切换的 selected。
            let nowSources = AudioClipExporter.catalog(items: AudioLibrary.shared.items).sources
            let nowSignature = topics.snapshot(for: capturedDay).map {
                TopicClipRules.snapshotSignature(dayKey: dayKey, snapshot: $0, sources: nowSources)
                    + "|" + (topics.hasPartialTranscription(on: capturedDay) ? "p" : "f")
            } ?? "nil"
            guard clipSignaturesByDay[dayKey] == nowSignature else { return }
            TopicClipCoordinator.shared.prewarm(day: capturedDay, dayKey: dayKey, topics: topicsList)
        }
    }

    // MARK: - 顶栏与日期

    /// 当前业务状态实时推导出的全部活跃问题（尚未按日志已读过滤）。
    private var rawActiveIssues: [ActiveIssue] {
        let snapshot = topics.snapshot(for: selected)
        let status = topics.status(for: selected)
        let dayFailed: String?
        if case .failed(let message) = status { dayFailed = message } else { dayFailed = nil }
        var notes: [String] = []
        if let snapshot, !snapshot.isStale {
            notes.append(contentsOf: snapshot.completenessNotes)
            notes.append(contentsOf: snapshot.reviewNotes)
        }
        let display = LocalCommitmentProjectionBuilder.display(
            records: outbox.projectionSnapshots(),
            officialCommitmentIDs: Set(promiseStore.ledger.commitments.map(\.id))
        )
        let failedCommitments = display.attention.filter { $0.syncState == .failed }.count
        // review R13 复核：问题中心告警数与修复弹层共用同一展示口径（含被去重隐藏的待修复项）。
        let attentionCommitments = display.linkRepairCount
        let modelFailed: String?
        if case .failed(let reason) = localModel.state { modelFailed = reason } else { modelFailed = nil }
        let modelUnavailable = !topics.isDemoMode && !TopicModelProvider.isAvailable
            && !topics.sentences(on: selected).isEmpty
        return issueTracker.update(IssueSnapshot(
            day: selected,
            storeReadOnly: topics.storeReadOnly,
            storeError: topics.lastError,
            dayFailedMessage: dayFailed,
            dayNotes: notes,
            isStale: snapshot?.isStale ?? false,
            isOrganizing: status == .organizing,
            pendingTranscription: topics.hasPendingTranscription(on: selected),
            failedTranscription: topics.hasFailedTranscription(on: selected),
            partialTranscription: topics.hasPartialTranscription(on: selected),
            modelUnavailable: modelUnavailable,
            modelFailedReason: modelFailed,
            actionStoreReadOnly: actionStore.storeReadOnly,
            actionStoreError: actionStore.lastError,
            failedCommitmentCount: failedCommitments,
            commitmentAttentionCount: attentionCommitments
        ))
    }

    /// 展示与顶栏告警口径：日志类提示在查看/清空运行日志后视为已读，不再告警。
    private var activeIssues: [ActiveIssue] {
        DiagnosticAckPolicy.visible(rawActiveIssues, acknowledged: diagnosticAck.keys)
    }

    /// 查看或清空运行日志后调用：把当前日志类问题（动作入口是查看日志）记为已读并持久化。
    private func acknowledgeLogIssues() {
        let logIssues = rawActiveIssues.filter(DiagnosticAckPolicy.isLogBound)
        diagnosticAck.acknowledge(logIssues)
    }

    private func handleIssueAction(_ kind: IssueActionKind) {
        switch kind {
        case .organize:
            Task { await topics.organize(day: selected) }
        case .openAudio:
            AppNavigation.shared.openAudio(day: selected)
        case .openSettings:
            AppNavigation.shared.openSettings()
        case .recoverStorage:
            showToast("可在页面顶部的恢复卡片中备份并重建话题记录。")
        case .openPromises:
            AppNavigation.shared.openPromises(day: selected, showsLocalSheet: true)
        case .openLog:
            showLog = true
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.18)) { toast = text }
        let current = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            if toast == current {
                withAnimation(.easeIn(duration: 0.2)) { toast = nil }
            }
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("话题")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Text("按聊天话题整理每天的录音")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            // 告警收起为一个图标：无问题时绿色对勾，有新问题时黄色提醒；点开进问题中心/日志。
            let hasIssues = !activeIssues.isEmpty
            let iconTint: Color = hasIssues ? Theme.warningYellow : Color.green
            Button {
                showIssues = true
            } label: {
                Image(systemName: hasIssues ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconTint)
                    .frame(width: 36, height: 32)
                    .background(Theme.card.opacity(0.9), in: Capsule())
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(iconTint.opacity(0.28), lineWidth: 1)
                    )
                    // 视觉尺寸不变，把可点击区域扩到 44×44（review R14）。
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(issueIconAccessibilityLabel)
            .accessibilityHint(hasIssues ? "展开查看需要处理的问题与运行日志" : "当前没有需要处理的问题，点按查看运行日志")
        }
    }

    private var issueIconAccessibilityLabel: String {
        if activeIssues.isEmpty { return "没有需要处理的问题，图标为绿色对勾" }
        let critical = activeIssues.filter { $0.severity == .critical }.count
        if critical > 0 {
            return "有 \(activeIssues.count) 项需要处理，其中 \(critical) 项严重问题"
        }
        return "有 \(activeIssues.count) 项提醒，点按查看"
    }

    private var header: some View {
        let snapshot = topics.snapshot(for: selected)
        let status = topics.status(for: selected)
        let density = topics.density(for: selected)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(dayTitle(selected))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Text(yearMonthText(selected))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button {
                    AppNavigation.shared.openReview(day: selected)
                } label: {
                    Label("看漫画", systemImage: "photo.on.rectangle.angled")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Theme.accent.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看这一天的话题漫画")
            }

            HStack(spacing: 6) {
                summaryPill(
                    text: density.isKnownCount ? "\(density.countText) 个话题" : stateSummaryText(status: status, density: density),
                    icon: "text.bubble",
                    highlight: density.isKnownCount
                )
                if let liveTranscription = dayTranscriptionProgress {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(liveTranscription.stage == .queued ? "等待转写" : liveTranscription.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Theme.accent.opacity(0.08), in: Capsule())
                    .accessibilityLabel("转写进度：\(liveTranscription.title) \(liveTranscription.detailText)")
                }
                if status == .organizing {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("整理中")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Theme.accent.opacity(0.08), in: Capsule())
                } else if let snapshot, !snapshot.isStale, !isFailed(status) {
                    summaryPill(
                        text: snapshot.actionCount > 0 ? "\(snapshot.actionCount) 条待办" : "无待办",
                        icon: "checklist",
                        highlight: snapshot.actionCount > 0
                    )
                    if let range = snapshot.timeRange {
                        summaryPill(
                            text: "\(clockText(range.lowerBound))–\(clockText(range.upperBound))",
                            icon: "clock",
                            highlight: false
                        )
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// 当前选中日期下仍在进行/排队的转写任务（取最早开始的一条用于顶部提示）。
    private var dayTranscriptionProgress: TranscriptionProgress? {
        let ids = Set(audioLibrary.items(on: selected).map(\.id))
        let active = transcriptionMonitor.live.filter { ids.contains($0.key) && $0.value.progress.stage.isActive }
        return active.values.min { $0.startedAt < $1.startedAt }?.progress
    }

    private func stateSummaryText(status: TopicStore.DayStatus, density: TopicDayDensity) -> String {
        switch density.state {
        case .organizing: return "整理中"
        case .failed: return "整理未完成"
        case .stale: return "话题已过期"
        case .ready, .partial: return "\(density.countText) 个话题"
        case .empty:
            return isFailed(status) ? "整理未完成" : "暂无话题记录"
        }
    }

    private func summaryPill(text: String, icon: String, highlight: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(highlight ? Theme.accent : Theme.ink.opacity(0.72))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background((highlight ? Theme.accent.opacity(0.10) : Theme.card.opacity(0.9)), in: Capsule())
    }

    private func densitySection(proxy: ScrollViewProxy) -> some View {
        DayDensityStrip(
            selected: selected,
            calendar: calendar,
            density: { topics.density(for: $0) },
            onSelect: { selectDay($0, focus: true, proxy: proxy, scroll: true) },
            onOpenMonth: { showMonthCalendar = true }
        )
    }

    private func shiftWeek(_ days: Int, proxy: ScrollViewProxy) {
        guard let target = calendar.date(byAdding: .day, value: days, to: selected) else { return }
        selectDay(target, focus: true, proxy: proxy, scroll: true)
    }

    // MARK: - 内容（日期瀑布流，参考承诺页）

    /// 按天分组的瀑布流：天从新到旧、每页 7 天，滑到底部自动追加更早日期；
    /// 选中日期始终保留一组，空日期/未来日期也能看到对应状态说明。
    private var content: some View {
        let days = visibleFeedDays
        return LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(days, id: \.self) { day in
                dayGroup(day)
            }
            feedFooter(totalDays: feedDays().count)
        }
    }

    /// 天分组：天标题（今天/昨天前缀）+ 右侧话题数/状态 + 天内话题卡片瀑布流。
    /// 点天标题把该天设为当前选中日（顶栏告警、看漫画、新增待办都以选中日为准）。
    private func dayGroup(_ day: Date) -> some View {
        let density = topics.density(for: day)
        let isSelectedDay = calendar.isDate(day, inSameDayAs: selected)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if !isSelectedDay { selectDay(day, focus: true) }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(dayTitleForGroup(day))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isSelectedDay ? Theme.accent : Theme.ink)
                    Spacer(minLength: 4)
                    Text(dayGroupMeta(density: density))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(dayTitleForGroup(day))，\(dayGroupMeta(density: density))")
            dayContent(day)
        }
        .id(day)
    }

    private func dayGroupMeta(density: TopicDayDensity) -> String {
        switch density.state {
        case .empty: return "暂无话题"
        case .organizing: return "整理中"
        case .failed: return "整理失败"
        case .stale: return "话题已过期"
        case .ready, .partial:
            return density.isKnownCount ? "\(density.countText) 个话题" : "话题"
        }
    }

    /// 底部提示：还有更早日期时自动追加 7 天；到底后提示已展示全部。
    @ViewBuilder
    private func feedFooter(totalDays: Int) -> some View {
        if visibleDayCount < totalDays {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载更早的话题…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .onAppear {
                visibleDayCount = DayFeedPaging.nextLimit(current: visibleDayCount, totalDays: totalDays)
            }
        } else {
            Text("没有更早的话题了 · 已显示全部 \(totalDays) 天")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .accessibilityLabel("没有更早的话题了，已显示全部 \(totalDays) 天")
        }
    }

    /// 某一天的话题内容：进行中进度 + 过期/失败/空态/话题卡片（告警已收起到顶栏单个图标）。
    @ViewBuilder
    private func dayContent(_ day: Date) -> some View {
        let status = topics.status(for: day)
        let snapshot = topics.snapshot(for: day)
        let failed = isFailed(status)

        if status == .organizing {
            organizingCard(day)
        }

        if let snapshot {
            if snapshot.isStale {
                emptyCard(
                    day: day,
                    title: "话题内容已过期",
                    detail: "这一天的转写内容有更新（新增、删除或重新转写），旧话题与待办已收起以避免引用错误的原话。",
                    showsOrganize: canOrganize && status != .organizing
                )
            } else {
                let resolution = actionStore.resolution(for: day, topics: snapshot.topics)
                // 话题按时间从最新到最早展示（快照内部仍保持连续时间线顺序）。
                let ordered = TopicTimelineOrder.newestFirst(snapshot.topics)
                if ordered.isEmpty {
                    emptyCard(
                        day: day,
                        title: "还没有整理出话题",
                        detail: "这一天的转写内容暂时无法归入任何话题，可以重新整理试试。",
                        showsOrganize: canOrganize && status != .organizing
                    )
                } else {
                    if canOrganize, status != .organizing {
                        organizeBar(day)
                    }
                    ForEach(ordered) { topic in
                        topicCard(topic, day: day, resolution: resolution)
                    }
                }
                if !resolution.unlinked.isEmpty {
                    unlinkedSection(resolution.unlinked, day: day)
                }
            }
        } else if status != .organizing, !failed {
            if topics.availableDays().isEmpty {
                emptyCard(
                    day: day,
                    title: "还没有可整理的话题",
                    detail: "手表把录音传到手机并完成转写后，会自动按真实聊天话题整理在这里。",
                    showsOrganize: false
                )
            } else if !topics.sentences(on: day).isEmpty {
                // R11：已有可用句子时，其他未完成录音不阻断手动整理；分别说明待转写/失败
                emptyCard(
                    day: day,
                    title: topics.hasPartialTranscription(on: day) ? "有部分转写待整理" : "这一天还没整理话题",
                    detail: readyDetail(day),
                    showsOrganize: canOrganize
                )
            } else if topics.hasPendingTranscription(on: day) {
                emptyCard(
                    day: day,
                    title: "还有录音在等待转写",
                    detail: "转写完成并自动整理后，这里会按话题显示这一天的完整时间线。",
                    showsOrganize: false
                )
            } else if topics.hasFailedTranscription(on: day) {
                emptyCard(
                    day: day,
                    title: "这一天的录音转写失败",
                    detail: "请到录音页点重试；转写成功并自动整理后，这里会按话题显示完整时间线。",
                    showsOrganize: false
                )
            } else {
                emptyCard(
                    day: day,
                    title: "这一天还没有可整理的话题",
                    detail: "这一天的录音没有可用的转写内容；若已有摘要记录，可能对应录音已被删除，重新转写后会按新内容整理。",
                    showsOrganize: false
                )
            }
        } else if failed, snapshot == nil, let message = topics.error(on: day) {
            emptyCard(
                day: day,
                title: "本次整理没有完成",
                detail: message,
                showsOrganize: canOrganize
            )
        }
    }

    private func organizeBar(_ day: Date) -> some View {
        HStack {
            Text("整理完成 · 可回听、分享语音或导出文字稿")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button {
                Task { await topics.organize(day: day) }
            } label: {
                Label("重新整理", systemImage: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Theme.accent.opacity(0.10), in: Capsule())
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重新整理话题")
        }
    }

    /// 有可用句子但尚未生成话题时的说明文案（模型不可用原因安全展开 Optional）。
    private func readyDetail(_ day: Date) -> String {
        let unavailableMessage = TopicModelProvider.unavailableMessage ?? "原因未知"
        let partial = topics.hasPartialTranscription(on: day)
        var details: [String] = []
        if !TopicModelProvider.isAvailable {
            details.append("本机语义模型暂不可用（\(unavailableMessage)）。转写内容与回听仍可用；可在录音页右上角进入设置，下载本机 Qwen3-4B 模型（不依赖 Apple 智能）后会自动整理成话题。")
        } else if partial {
            details.append("部分转写存在识别缺口，可先整理已有内容，缺口句仍可在原话中核对。")
        } else {
            details.append("已转写的句子还在，点一下即可按聊天话题提炼标题、摘要和待办。")
        }
        if topics.hasPendingTranscription(on: day) {
            details.append("另有录音还在等待转写，转写完成后会自动补齐。")
        }
        if topics.hasFailedTranscription(on: day) {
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

    /// 只有真实数据、存储可写且模型可用时才显示整理入口（R11）。
    private var canOrganize: Bool {
        !topics.isDemoMode && !topics.storeReadOnly && TopicModelProvider.isAvailable
    }

    private func isFailed(_ status: TopicStore.DayStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func organizingCard(_ day: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在按聊天话题整理这一天的转写…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.8))
                Spacer(minLength: 0)
            }
            if let detail = topics.progress(for: day) {
                Text("\(detail) · 结果会按话题逐个生成并校验")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在整理话题")
    }

    private func emptyCard(day: Date, title: String, detail: String, showsOrganize: Bool) -> some View {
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
                    Task { await topics.organize(day: day) }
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
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    // MARK: - 话题卡片

    private var canEditActions: Bool {
        (!topics.isDemoMode || topics.allowsIsolatedDemoWrites) && !actionStore.storeReadOnly
    }

    private func topicCard(_ topic: TopicDisplayItem, day: Date, resolution: ActionDayResolution) -> some View {
        let isExpanded = expanded.contains(topic.id)
        let actionItems = resolution.itemsByTopic[topic.id] ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(timeRangeText(topic))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Spacer(minLength: 4)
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

            quickActions(topic, day: day)

            if !actionItems.isEmpty || canEditActions {
                actionSection(topic, items: actionItems, day: day)
            }

            Divider().opacity(0.6)

            HStack(spacing: 8) {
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
                        Text(isExpanded ? "收起" : "展开")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "收起原话" : "展开原话")

                if isExpanded, !topic.sentences.isEmpty {
                    Button {
                        openShare(topic: topic, selection: Set(topic.sentences.map(\.id)), day: day)
                    } label: {
                        Text("多选分享")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Theme.accent.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("多选句子分享语音")
                }
            }

            if isExpanded {
                sentenceList(topic, day: day)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    /// 折叠状态可直接使用的核心能力入口：回听话题、分享这个话题对应的语音切片、导出文字稿。
    private func quickActions(_ topic: TopicDisplayItem, day: Date) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if topic.sentences.contains(where: { !$0.text.isEmpty }) {
                    let isPlayingTopic = playingTopicID == topic.id && playback.isPlaying
                    Button {
                        if isPlayingTopic {
                            playback.stop()
                            playingTopicID = nil
                        } else {
                            playTopic(topic)
                        }
                    } label: {
                        Label(isPlayingTopic ? "停止回听" : "回听话题",
                              systemImage: isPlayingTopic ? "stop.fill" : "play.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.accent.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("按顺序回听整个话题")
                    .accessibilityHint("按话题内句子的媒体时间区间依次播放，不包含未选内容")
                }
                if !topic.sentences.isEmpty {
                    Button {
                        openTopicShare(topic, day: day)
                    } label: {
                        Label("分享语音", systemImage: "waveform.badge.mic")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("分享这个话题对应的语音切片")
                    .accessibilityHint("把整个话题的原话录音拼成一个语音片段，可试听、分享或存储到文件")

                    Button {
                        openTranscript(topic, day: day)
                    } label: {
                        Label("分享文字稿", systemImage: "doc.text")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.ink.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.ink.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("预览并分享这个话题的文字稿")
                }
                Spacer(minLength: 0)
            }
        }
        .scrollClipDisabled()
    }

    private func actionSection(_ topic: TopicDisplayItem, items: [ResolvedActionItem], day: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "checklist")
                    .font(.system(size: 11, weight: .semibold))
                Text(items.isEmpty ? "待办" : "待办 \(items.count) 项")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                if canEditActions {
                    Button {
                        openNewAction(topic, day: day)
                    } label: {
                        Label("新增待办", systemImage: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Theme.pending.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.pending)
                    .accessibilityLabel("新增待办")
                }
            }
            .foregroundStyle(Theme.pending)

            ForEach(items) { item in
                actionRow(topic, item: item, day: day)
            }

            if actionStore.storeReadOnly {
                Text(actionStore.lastError ?? "待办编辑记录当前只读，暂时无法修改。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.pending)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(Theme.pending.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("待办 \(items.count) 项")
    }

    private func actionRow(_ topic: TopicDisplayItem, item: ResolvedActionItem, day: Date) -> some View {
        let record = item.localID.flatMap { outbox.activeRecord(forSourceAction: $0) }
        return HStack(alignment: .top, spacing: 8) {
            Circle()
                .strokeBorder(Theme.pending, lineWidth: 1.5)
                .frame(width: 14, height: 14)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    if let deadline = item.deadlineText, !deadline.isEmpty {
                        Text("期限：\(deadline)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.pending)
                    }
                    if item.isEdited {
                        actionTag("已修改", color: Theme.accent)
                    }
                    if item.isManual {
                        actionTag("手动", color: Theme.done)
                    }
                    if item.needsRelink {
                        actionTag("待重新关联", color: Theme.pending)
                    }
                }
                if let record, let localID = item.localID, item.linkedCommitmentID == nil {
                    Text(outbox.statusText(forSourceAction: localID) ?? "已加入 · 待同步")
                        .font(.system(size: 11))
                        .foregroundStyle(record.state == .failed ? Theme.pending : Theme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)

            if let linked = item.linkedCommitmentID {
                Button {
                    AppNavigation.shared.openPromises(commitmentID: linked, day: day)
                } label: {
                    Label("已加入 · 查看承诺", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.done)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Theme.done.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("已加入承诺，查看")
            } else if let localID = item.localID,
                      let pendingRecord = outbox.activeRecord(forSourceAction: localID),
                      pendingRecord.state != .failed {
                // 队列有效状态统一决定保护：waiting/pending/needsRetry/needsLink 期间不提供编辑/删除（R2-04）
                HStack(spacing: 6) {
                    if pendingRecord.state == .pending {
                        ProgressView().controlSize(.mini)
                    }
                    Text(outbox.statusText(forSourceAction: localID) ?? "已加入 · 待同步")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                    Button("查看") {
                        AppNavigation.shared.openPromises(day: day, sourceActionID: localID)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("查看已加入的本机承诺")
                    // pending 超时/回执丢失时也提供手动核对重试（复用同一命令 ID，review P1-03）
                    Button("重试") {
                        outbox.retry(commandID: pendingRecord.commandID)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("重试加入承诺")
                    if outbox.canCancel(commandID: pendingRecord.commandID) {
                        Button("取消") {
                            if !outbox.cancel(commandID: pendingRecord.commandID) {
                                hint = outbox.lastError ?? "暂时无法取消加入，请稍后重试。"
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.pending)
                        .accessibilityLabel("取消加入承诺")
                    }
                }
            } else if canEditActions {
                HStack(spacing: 6) {
                    Button {
                        openEditor(topic: topic, item: item, day: day)
                    } label: {
                        Text("编辑")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.ink.opacity(0.75))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Theme.ink.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑待办")

                    Button {
                        joinAction(topicID: topic.id, item: item, day: day)
                    } label: {
                        Label("加入承诺", systemImage: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("加入承诺")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func actionTag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }

    /// 重新整理后无法唯一匹配回新待办的编辑记录：仍展示，不丢用户修改。
    private func unlinkedSection(_ items: [ResolvedActionItem], day: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 11, weight: .semibold))
                Text("待重新关联的待办 \(items.count) 项")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.accent)

            ForEach(items) { item in
                let record = item.localID.flatMap { outbox.activeRecord(forSourceAction: $0) }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.text)
                            .font(.system(size: 13, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        if let record, let localID = item.localID, item.linkedCommitmentID == nil {
                            HStack(spacing: 6) {
                                Text(outbox.statusText(forSourceAction: localID) ?? "已加入 · 待同步")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.accent)
                                if record.state == .pending || record.state == .waiting
                                    || record.state == .needsRetry || record.state == .needsLink {
                                    Button("重试") {
                                        outbox.retry(commandID: record.commandID)
                                    }
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                    .buttonStyle(.plain)
                                }
                                if outbox.canCancel(commandID: record.commandID) {
                                    Button("取消") {
                                        if !outbox.cancel(commandID: record.commandID) {
                                            hint = outbox.lastError ?? "暂时无法取消加入，请稍后重试。"
                                        }
                                    }
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.pending)
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    if let linked = item.linkedCommitmentID {
                        Button("已加入 · 查看承诺") {
                            AppNavigation.shared.openPromises(commitmentID: linked, day: day)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.done)
                        .buttonStyle(.plain)
                    } else if let localID = item.localID, !outbox.blocksSourceAction(localID), canEditActions {
                        Button("编辑") {
                            openEditor(topicID: item.topicID, topicTitle: "", item: item, day: day)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.ink.opacity(0.75))
                        .buttonStyle(.plain)
                        Button("加入承诺") {
                            joinAction(topicID: item.topicID, item: item, localIDHint: localID, day: day)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func sentenceList(_ topic: TopicDisplayItem, day: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(topic.sentences) { sentence in
                sentenceRow(sentence, topic: topic, day: day)
            }
        }
        .padding(.top, 2)
    }

    private func sentenceRow(_ sentence: TranscriptSentence, topic: TopicDisplayItem, day: Date) -> some View {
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
                    if sentence.speaker != .unknown {
                        Text(sentence.speaker.displayName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(sentence.speaker.isMe ? Theme.accent : .secondary)
                    }
                    Text(sentence.text)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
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
        .accessibilityLabel(sentence.text)
        .accessibilityHint(isPlaying ? "点按停止播放" : "点按回听这句原话，长按可分享这句语音")
        .contextMenu {
            Button {
                openShare(topic: topic, selection: [sentence.id], day: day)
            } label: {
                Label("分享这句语音", systemImage: "square.and.arrow.up")
            }
            Button {
                expanded.insert(topic.id)
                openShare(topic: topic, selection: Set(topic.sentences.map(\.id)), day: day)
            } label: {
                Label("选择多句分享…", systemImage: "checklist")
            }
        }
    }

    // MARK: - 操作

    private func play(_ sentence: TranscriptSentence) {
        playingTopicID = nil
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

    /// 回听整个话题（review F14）：用裁剪规划器得到按媒体时间排列的区间序列，
    /// 跨文件/跨区间按顺序连续播放，只播句子所属区间。
    private func playTopic(_ topic: TopicDisplayItem) {
        guard !topics.isDemoMode else {
            hint = "演示数据没有独立录音文件，不能回听。"
            return
        }
        let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
        let plan = AudioClipPlanner.makePlan(sentences: topic.sentences, sources: catalog.sources,
                                             allowPartial: true)
        let clips = plan.ranges.compactMap { range -> AudioPlayback.SequenceClip? in
            guard let url = catalog.urls[range.segmentID] else { return nil }
            return AudioPlayback.SequenceClip(id: range.segmentID, url: url,
                                              start: range.startSeconds, end: range.endSeconds)
        }
        guard !clips.isEmpty else {
            playingTopicID = nil
            hint = plan.issues.first?.message ?? "这个话题没有可回听的语音。"
            return
        }
        playingSentenceID = nil
        if playback.playSequence(clips, sequenceID: topic.id) {
            playingTopicID = topic.id
        } else {
            playingTopicID = nil
            hint = playback.lastError ?? "这段录音暂时无法播放。"
        }
    }

    private func topicShareRequest(for topic: TopicDisplayItem, selection: Set<String>, day: Date) -> AudioShareRequest {
        let startedAt = topic.sentences.map(\.wallTime).min() ?? topic.startAt
        return AudioShareRequest(
            title: topic.title,
            sentences: topic.sentences,
            initialSelection: selection,
            startedAt: startedAt,
            isPartialTranscription: topics.hasPartialTranscription(on: day)
        )
    }

    private func openShare(topic: TopicDisplayItem, selection: Set<String>, day: Date) {
        guard !topics.isDemoMode else {
            hint = "演示数据没有对应录音文件，不能分享语音。"
            return
        }
        playback.stop()
        playingSentenceID = nil
        shareRequest = topicShareRequest(for: topic, selection: selection, day: day)
    }

    /// 分享整个话题对应的语音切片（一个话题一段语音，默认整段；面板内可再切换逐句挑选）。
    private func openTopicShare(_ topic: TopicDisplayItem, day: Date) {
        guard !topics.isDemoMode || topics.allowsIsolatedDemoWrites else {
            hint = "演示数据没有对应录音文件，不能分享语音。"
            return
        }
        guard !topic.sentences.isEmpty else {
            hint = "这个话题还没有可分享的原话。"
            return
        }
        playback.stop()
        playingSentenceID = nil
        playingTopicID = nil
        topicShareRequest = TopicShareRequest(
            day: day,
            dayKey: TopicClipRules.dayKey(for: day, calendar: calendar),
            topic: topic,
            isPartial: topics.hasPartialTranscription(on: day)
        )
    }

    /// 预览并分享话题文字稿（整理稿 / 原始转写可切换，支持复制、分享与导出 txt）。
    /// 记录打开时的来源签名并提供最新状态解析闭包：预览期间来源变化会立即让旧稿失效（review R03）。
    private func openTranscript(_ topic: TopicDisplayItem, day: Date) {
        guard !topic.sentences.isEmpty || !topic.summary.isEmpty else {
            hint = "这个话题还没有可导出的文字内容。"
            return
        }
        let capturedDay = day
        let topicID = topic.id
        let resolution = actionStore.resolution(for: capturedDay, topics: [topic])
        let actions = resolution.itemsByTopic[topic.id] ?? []
        var notes = topics.completenessNotes(on: capturedDay)
        if let review = topics.snapshot(for: capturedDay), !review.isStale {
            notes.append(contentsOf: review.reviewNotes)
        }
        let partial = topics.hasPartialTranscription(on: capturedDay)
        let sources = AudioClipExporter.catalog(items: AudioLibrary.shared.items).sources
        let signature = TopicTranscriptSourceSignature.make(
            topic: topic,
            day: capturedDay,
            actions: actions,
            isPartial: partial,
            notes: notes,
            sources: sources,
            calendar: calendar
        )
        transcriptPreview = TranscriptPreviewRequest(
            initialTopic: topic,
            day: capturedDay,
            initialActions: actions,
            initialIsPartial: partial,
            notes: notes,
            expectedSignature: signature,
            resolve: {
                guard let snapshot = TopicStore.shared.snapshot(for: capturedDay),
                      !snapshot.isStale,
                      TopicStore.shared.status(for: capturedDay) != .organizing,
                      let current = snapshot.topics.first(where: { $0.id == topicID }) else {
                    return nil
                }
                let currentResolution = ActionEditStore.shared.resolution(for: capturedDay, topics: [current])
                let currentActions = currentResolution.itemsByTopic[current.id] ?? []
                var currentNotes = TopicStore.shared.completenessNotes(on: capturedDay)
                currentNotes.append(contentsOf: snapshot.reviewNotes)
                return TranscriptPreviewSource(
                    topic: current,
                    actions: currentActions,
                    isPartial: TopicStore.shared.hasPartialTranscription(on: capturedDay),
                    notes: currentNotes,
                    sources: AudioClipExporter.catalog(items: AudioLibrary.shared.items).sources
                )
            }
        )
    }

    // MARK: - 待办编辑与加入承诺

    private func openNewAction(_ topic: TopicDisplayItem, day: Date) {
        editorContext = TopicActionEditorSheet.Context(
            day: day,
            dayKey: actionStore.dayKey(day),
            topicID: topic.id,
            topicTitle: topic.title,
            originalAction: nil,
            record: nil,
            initialText: "",
            initialDeadline: "",
            initialDue: nil
        )
    }

    private func openEditor(topic: TopicDisplayItem, item: ResolvedActionItem, day: Date) {
        let dayKey = actionStore.dayKey(day)
        if let localID = item.localID, let record = actionStore.record(localID: localID) {
            editorContext = TopicActionEditorSheet.Context(
                day: day, dayKey: dayKey,
                topicID: record.sourceTopicID ?? topic.id, topicTitle: topic.title,
                originalAction: nil, record: record,
                initialText: record.effectiveText,
                initialDeadline: record.deadlineText ?? "",
                initialDue: record.due
            )
            return
        }
        guard let sourceID = item.sourceActionID else { return }
        let action = TopicActionItem(
            id: sourceID,
            text: item.originalText ?? item.text,
            evidenceSentenceIDs: item.evidenceSentenceIDs,
            deadlineText: item.deadlineText
        )
        guard let record = actionStore.ensureRecord(dayKey: dayKey, topicID: topic.id, action: action) else {
            hint = actionStore.lastError ?? "无法保存这条待办"
            return
        }
        editorContext = TopicActionEditorSheet.Context(
            day: day, dayKey: dayKey,
            topicID: topic.id, topicTitle: topic.title,
            originalAction: action, record: record,
            initialText: record.effectiveText,
            initialDeadline: record.deadlineText ?? "",
            initialDue: record.due
        )
    }

    private func openEditor(topicID: String, topicTitle: String, item: ResolvedActionItem, day: Date) {
        guard let localID = item.localID, let record = actionStore.record(localID: localID) else { return }
        editorContext = TopicActionEditorSheet.Context(
            day: day, dayKey: actionStore.dayKey(day),
            topicID: record.sourceTopicID ?? topicID, topicTitle: topicTitle,
            originalAction: nil, record: record,
            initialText: record.effectiveText,
            initialDeadline: record.deadlineText ?? "",
            initialDue: record.due
        )
    }

    private func joinAction(topicID: String, item: ResolvedActionItem, localIDHint: UUID? = nil, day: Date) {
        guard !topics.isDemoMode || topics.allowsIsolatedDemoWrites else {
            hint = "演示数据不会加入承诺。"
            return
        }
        let dayKey = actionStore.dayKey(day)
        let localID: UUID
        if let hintID = localIDHint ?? item.localID,
           actionStore.activeRecord(forSourceAction: hintID) != nil {
            localID = hintID
        } else if let created = actionStore.ensureRecord(
            dayKey: dayKey,
            topicID: topicID,
            action: TopicActionItem(
                id: item.sourceActionID ?? item.id,
                text: item.originalText ?? item.text,
                evidenceSentenceIDs: item.evidenceSentenceIDs,
                deadlineText: item.deadlineText
            )
        ) {
            localID = created.id
        } else {
            hint = actionStore.lastError ?? "无法保存这条待办"
            return
        }
        submitJoin(topicID: topicID, localID: localID, day: day)
    }

    /// 把用户确认的待办正文交给持久命令队列；手表确认落账后才在待办上显示「已加入・查看承诺」。
    private func submitJoin(topicID: String?, localID: UUID, day: Date) {
        guard let record = actionStore.record(localID: localID), !record.isDeleted else {
            hint = "这条待办已不存在。"
            return
        }
        guard record.linkedCommitmentID == nil else { return }
        // 本地落盘即完成加入：不弹阻塞提示，不要求手表在线；由命令队列在条件满足时自动同步。
        if outbox.blocksSourceAction(record.id) {
            if let active = outbox.activeRecord(forSourceAction: record.id), active.state != .failed {
                showToast(outbox.joinFeedback(forSourceAction: record.id)?.message ?? "已加入承诺，正在同步")
            }
            return
        }
        if let active = outbox.activeRecord(forSourceAction: record.id), active.state != .failed {
            showToast(outbox.joinFeedback(forSourceAction: record.id)?.message ?? "已加入承诺，正在同步")
            return
        }
        if record.pendingCommandID != nil {
            // 队列已丢失或命令已失效：清掉残留的等待标记，允许重新发起创建
            _ = actionStore.setPending(localID: record.id, commandID: nil)
        }
        let text = record.effectiveText
        guard !text.isEmpty else {
            hint = "待办内容为空。"
            return
        }
        var due = record.due
        // review R05：用户明确清除过截止时间后，不得再从原话日期提示自动回填。
        if due == nil, record.dueCleared != true, let deadline = record.deadlineText, !deadline.isEmpty {
            // 相对日期以待办所属录音日（而不是今天）为参考，避免历史录音的「明天」被解析到未来（review F21）
            let reference = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            due = ChineseDueParser().parse(deadline, reference: reference)?.date
        }
        let submitted = outbox.submitCreate(
            sourceActionID: record.id,
            text: text,
            due: due,
            dayKey: day,
            editVersion: record.editVersion
        )
        guard submitted != nil else {
            hint = outbox.lastError ?? "无法加入承诺，请稍后重试。"
            return
        }
        // 成功即给出非阻塞反馈；反馈文案完全由队列真实状态生成（未绑定账本不会提示自动同步，review R06）。
        if let feedback = outbox.joinFeedback(forSourceAction: record.id) {
            if feedback.isFailure {
                hint = feedback.message
            } else {
                showToast(feedback.message)
            }
        } else {
            showToast("已加入承诺，仅保存在本机")
        }
    }

    // MARK: - 文案

    private func dayTitle(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: day)
    }

    /// 瀑布流天分组标题：与承诺页一致，今天/昨天加前缀。
    private func dayTitleForGroup(_ day: Date) -> String {
        let date = dayTitle(day)
        if calendar.isDateInToday(day) { return "今天 · \(date)" }
        if calendar.isDateInYesterday(day) { return "昨天 · \(date)" }
        return date
    }

    private func yearMonthText(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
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

}
