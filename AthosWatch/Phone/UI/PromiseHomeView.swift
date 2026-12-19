import Combine
import AVFoundation
import SwiftUI

/// 首页：我答应了什么——按天分组的承诺瀑布流。
///
/// - 默认加载最近 7 天（有承诺的日期），下滑到末尾每次再加载 7 天更早日期；
/// - 顶部右上角把「本机已加入 / 待处理（未绑定手表时的本机记录）」折叠成一个带条数的图标，
///   点开才是明细，让首屏主要内容留给承诺本身；
/// - 单条承诺沿用可展开卡片（点开看原话时间线与确认 / 完成操作）。
struct PromiseHomeView: View {

    @EnvironmentObject private var store: PromiseStore
    @ObservedObject private var library = AudioLibrary.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var outbox = CommandOutbox.shared

    @State private var filter: EventFilter = .active
    @State private var visibleDayCount = DayFeedPaging.defaultPageSize
    @State private var hint: String?
    @State private var showLocalSheet = false
    /// 顶部日期条默认折叠；点按才展开月历（review R03，与录音页同款交互）。
    @State private var showCalendar = false
    @State private var month = Calendar.current.startOfDay(for: Date())
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var emptyNoticeDay: Date?
    /// 分组结果缓存：仅在筛选/账本/记忆时段变化时重建，界面其他状态刷新不再全量分组排序（review R11）。
    @State private var feedCache: FeedCache?

    private struct FeedCache {
        let filter: EventFilter
        let commitments: [Commitment]
        let startHour: Int
        let endHour: Int
        let groups: DayFeedGroups<Commitment>
    }

    private enum EventFilter: String, CaseIterable {
        case active = "进行中"
        case done = "已完成"
        /// 全部记忆：所有记下过的承诺（含历史归档状态）。
        case memory = "全部记忆"

        func matches(_ commitment: Commitment) -> Bool {
            switch self {
            case .active: return commitment.status == .active
            case .done: return commitment.status == .done
            case .memory: return true
            }
        }
    }

    /// 手机首页统一数据源：本人有效承诺。
    private var validCommitments: [Commitment] {
        store.ledger.commitments.filter {
            $0.promisor.isMe && ($0.status == .active || $0.status == .done)
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        calendar.timeZone = .current
        return calendar
    }

    /// 当前筛选下参与列表的承诺。
    private var filteredCommitments: [Commitment] {
        switch filter {
        case .active:
            return validCommitments.filter { $0.status == .active && inMemoryRange($0.createdAt) }
        case .done:
            return validCommitments.filter { $0.status == .done && inMemoryRange($0.createdAt) }
        case .memory:
            return store.ledger.commitments
        }
    }

    /// 按天分组，天从新到旧；天内沿用时间正序（一天的先后经过）。
    private var feed: DayFeedGroups<Commitment> {
        if let cache = feedCache,
           cache.filter == filter,
           cache.commitments == store.ledger.commitments,
           cache.startHour == settings.memoryRange.startHour,
           cache.endHour == settings.memoryRange.endHour {
            return cache.groups
        }
        return makeFeed()
    }

    private func makeFeed() -> DayFeedGroups<Commitment> {
        DayFeedPaging.group(
            filteredCommitments,
            calendar: calendar,
            date: { $0.createdAt },
            sorted: { $0.createdAt < $1.createdAt }
        )
    }

    private func refreshFeedCache() {
        feedCache = FeedCache(
            filter: filter,
            commitments: store.ledger.commitments,
            startHour: settings.memoryRange.startHour,
            endHour: settings.memoryRange.endHour,
            groups: makeFeed()
        )
    }

    /// 本机加入记录统一展示口径（含被正式承诺去重隐藏的待修复记录，review R13 复核）。
    private var localDisplay: LocalCommitmentDisplay {
        LocalCommitmentProjectionBuilder.display(
            records: outbox.projectionSnapshots(),
            officialCommitmentIDs: Set(store.ledger.commitments.map(\.id))
        )
    }

    /// 右上角图标徽标：与弹层实际展示的记录总数完全一致。
    private var localProjectionCount: Int { localDisplay.totalCount }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    topBar
                    dateHeader(proxy: proxy)
                    if showCalendar {
                        MonthCalendar(
                            month: $month,
                            selected: $selectedDay,
                            marked: Set(feed.days.map { calendar.startOfDay(for: $0.day) }),
                            calendar: calendar,
                            onSelect: { day in focusDay(day, proxy: proxy) }
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if let notice = emptyNoticeDay, !hasDays(on: notice) {
                        emptyDayNotice(notice)
                    }
                    feedContent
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
            .sheet(isPresented: $showLocalSheet) {
                LocalCommitmentsSheet(
                    officialCommitmentIDs: Set(store.ledger.commitments.map(\.id))
                )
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
                refreshFeedCache()
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-showLocalSheet") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        showLocalSheet = true
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-openPromiseCalendar") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        withAnimation(.snappy(duration: 0.2)) { showCalendar = true }
                    }
                }
                if let pickIndex = ProcessInfo.processInfo.arguments.firstIndex(of: "-promisePickDay"),
                   pickIndex + 1 < ProcessInfo.processInfo.arguments.count,
                   let dayNumber = Int(ProcessInfo.processInfo.arguments[pickIndex + 1]) {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        var comps = calendar.dateComponents([.year, .month], from: Date())
                        comps.day = dayNumber
                        if let picked = calendar.date(from: comps) {
                            focusDay(picked, proxy: proxy)
                        }
                    }
                }
                // 验收用：模拟器没有点击接口，加 -selectPreviousDay 直接定位到前一天。
                if ProcessInfo.processInfo.arguments.contains("-selectPreviousDay"),
                   let yesterday = calendar.date(byAdding: .day, value: -1, to: Date()) {
                    let target = calendar.startOfDay(for: yesterday)
                    if let needed = DayFeedPaging.limitToInclude(
                        day: target,
                        in: feed.days.map(\.day),
                        calendar: calendar
                    ) {
                        visibleDayCount = max(visibleDayCount, needed)
                    }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        withAnimation(nil) { proxy.scrollTo(calendar.startOfDay(for: target), anchor: .top) }
                    }
                }
                #endif
                if let route = AppNavigation.shared.route {
                    handleNavigation(route, proxy: proxy)
                }
            }
            .onReceive(AppNavigation.shared.$route.compactMap { $0 }) { route in
                handleNavigation(route, proxy: proxy)
            }
            .onChange(of: store.ledger.commitments) { _, _ in refreshFeedCache() }
            .onChange(of: filter) { _, _ in refreshFeedCache() }
            .onChange(of: settings.memoryRange.startHour) { _, _ in refreshFeedCache() }
            .onChange(of: settings.memoryRange.endHour) { _, _ in refreshFeedCache() }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 8) {
            Text("答应了什么")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 4)
            filterMenu
            localProjectionButton
        }
    }

    private var filterMenu: some View {
        Menu {
            ForEach(EventFilter.allCases, id: \.self) { option in
                Button {
                    filter = option
                    visibleDayCount = DayFeedPaging.defaultPageSize
                    showCalendar = false
                    emptyNoticeDay = nil
                } label: {
                    if filter == option {
                        Label(option.rawValue, systemImage: "checkmark")
                    } else {
                        Text(option.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(filter.rawValue)
                    .font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(Theme.ink.opacity(0.78))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.card.opacity(0.9), in: Capsule())
        }
        .accessibilityLabel("筛选承诺：\(filter.rawValue)")
    }

    /// 未绑定手表 / 本机已加入信息折叠为右上角一个带条数的图标。
    private var localProjectionButton: some View {
        let count = localProjectionCount
        return Button {
            showLocalSheet = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "applewatch")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(count > 0 ? Theme.accent : Theme.ink.opacity(0.5))
                    .frame(width: 36, height: 32)
                    .background(Theme.card.opacity(0.9), in: Capsule())
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Theme.pending, in: Capsule())
                        .offset(x: 5, y: -4)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 0
            ? "本机已加入与待处理共 \(count) 条，点按查看"
            : "查看本机已加入与待处理记录，当前 0 条")
        .accessibilityHint("本机已加入、等待手表绑定或需要处理的加入记录")
    }

    // MARK: - 折叠日期条与月历

    private var selectedDaySummary: String {
        dayTitle(selectedDay)
    }

    /// 折叠后的紧凑日期条：只占一行，点按展开/收起月历。
    private func dateHeader(proxy: ScrollViewProxy) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { showCalendar.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(selectedDaySummary)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(showCalendar ? "收起" : "选择日期")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Image(systemName: showCalendar ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(selectedDaySummary)，\(showCalendar ? "收起日历" : "展开日历选择日期")")
    }

    private func emptyDayNotice(_ day: Date) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.pending)
            Text("\(dayTitle(day))没有承诺记录")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 4)
            Button("关闭") { emptyNoticeDay = nil }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.pending.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func hasDays(on day: Date) -> Bool {
        feed.days.contains { calendar.isDate($0.day, inSameDayAs: day) }
    }

    /// 从月历/路由定位到某天：折叠日历、按页补齐并滚动；没有承诺则给出提示。
    private func focusDay(_ day: Date, proxy: ScrollViewProxy) {
        let target = calendar.startOfDay(for: day)
        selectedDay = target
        month = target
        withAnimation(.snappy(duration: 0.2)) { showCalendar = false }
        let groups = feed
        if let index = groups.index(of: target, calendar: calendar) {
            emptyNoticeDay = nil
            if let needed = DayFeedPaging.limitToInclude(
                day: target,
                in: groups.days.map(\.day),
                calendar: calendar,
                minimum: visibleDayCount
            ), needed > visibleDayCount {
                visibleDayCount = max(visibleDayCount, needed)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 90_000_000)
                withAnimation(nil) { proxy.scrollTo(groups.days[index].day, anchor: .top) }
            }
        } else {
            emptyNoticeDay = target
        }
    }

    // MARK: - 瀑布流内容

    @ViewBuilder
    private var feedContent: some View {
        let data = feed
        if data.isEmpty {
            emptyCard
            Text("暂无承诺记录")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        } else {
            let visible = data.visibleDays(limit: visibleDayCount)
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(visible) { group in
                    dayGroup(day: group.day, items: group.items)
                }
                feedFooter(totalDays: data.totalDays)
            }
        }
    }

    private func dayGroup(day: Date, items: [Commitment]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(dayTitle(day))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 4)
                Text("\(items.count) 条承诺")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            LazyVStack(spacing: 10) {
                ForEach(items) { commitment in
                    Group {
                        if filter == .memory, Self.isArchivedStatus(commitment.status) {
                            MemoryArchiveRow(commitment: commitment)
                        } else {
                            PromiseEventRow(commitment: commitment)
                        }
                    }
                    .id(commitment.id)
                }
            }
        }
        .id(day)
    }

    /// 底部提示：还有更早日期时自动追加 7 天；到底后提示已展示全部。
    @ViewBuilder
    private func feedFooter(totalDays: Int) -> some View {
        if visibleDayCount < totalDays {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载更早的承诺…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .onAppear {
                visibleDayCount = DayFeedPaging.nextLimit(current: visibleDayCount, totalDays: totalDays)
            }
        } else {
            Text("没有更早的承诺了 · 已显示全部 \(totalDays) 天")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .accessibilityLabel("没有更早的承诺了，已显示全部 \(totalDays) 天")
        }
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(emptyTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(emptyDetail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    private var emptyTitle: String {
        switch filter {
        case .active: return "还没有进行中的承诺"
        case .done: return "还没有已完成的承诺"
        case .memory: return "还没有记下任何承诺"
        }
    }

    private var emptyDetail: String {
        switch filter {
        case .active:
            return "手表录音转写完、识别出你要答应的事，或在话题页点「加入承诺」后，会出现在这里。"
        case .done:
            return "把进行中的承诺标记完成后，会按日期归档到这里。"
        case .memory:
            return "手表录音转写完、识别出承诺后，会按日期出现在这里。"
        }
    }

    /// 历史归档状态：全部记忆里改用归档行（review R12）。
    static func isArchivedStatus(_ status: CommitmentStatus) -> Bool {
        switch status {
        case .needsConfirmation, .dropped, .superseded: return true
        case .active, .done: return false
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        let date = formatter.string(from: day)
        if calendar.isDateInToday(day) { return "今天 · \(date)" }
        if calendar.isDateInYesterday(day) { return "昨天 · \(date)" }
        return date
    }

    // MARK: - 记忆范围

    private func inMemoryRange(_ date: Date) -> Bool {
        Timeline.withinMemoryRange(
            date,
            startHour: settings.memoryRange.startHour,
            endHour: settings.memoryRange.endHour,
            calendar: calendar
        )
    }

    // MARK: - 跨 Tab 路由

    /// 跨 Tab 路由：按承诺日期加载到对应天并滚动；本机加入记录直接展开右上角明细。
    private func handleNavigation(_ route: AppNavigation.Route, proxy: ScrollViewProxy) {
        guard route.tab == 1 else { return }

        if route.opensLocalCommitments {
            showLocalSheet = true
            AppNavigation.shared.consume(route.id)
            return
        }

        // 1) 具体承诺 ID 优先于日期；找不到时明确提示，不静默落入日期分支（review R12）。
        if let commitmentID = route.commitmentID {
            guard let commitment = store.ledger.commitments.first(where: { $0.id == commitmentID }) else {
                store.expandedIDs.remove(commitmentID)
                hint = "这条承诺已不在当前账本中（可能已删除或尚未同步到手机）。"
                AppNavigation.shared.consume(route.id)
                return
            }
            let preferred: EventFilter
            switch commitment.status {
            case .done: preferred = .done
            case .active: preferred = .active
            default: preferred = .memory
            }
            filter = preferred
            visibleDayCount = DayFeedPaging.defaultPageSize
            let targetDay = calendar.startOfDay(for: commitment.createdAt)
            // 记忆时段或筛选可能排除该条；退到「全部记忆」保证目标一定能被渲染出来。
            if !filteredCommitments.contains(where: { $0.id == commitmentID }) {
                filter = .memory
            }
            selectedDay = targetDay
            month = targetDay
            showCalendar = false
            emptyNoticeDay = nil
            ensureLoaded(day: targetDay)
            store.expandedIDs.insert(commitment.id)
            AppNavigation.shared.consume(route.id)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                withAnimation(.snappy(duration: 0.25)) {
                    proxy.scrollTo(commitmentID, anchor: .top)
                }
            }
            return
        }

        if let sourceActionID = route.sourceActionID {
            let display = localDisplay
            if display.active.contains(where: { $0.sourceActionID == sourceActionID })
                || display.attention.contains(where: { $0.sourceActionID == sourceActionID })
                || display.repairs.contains(where: { $0.sourceActionID == sourceActionID }) {
                showLocalSheet = true
                AppNavigation.shared.consume(route.id)
                return
            }
        }

        // 2) 指定日期：当前筛选没有该日时回落到「全部记忆」；仍没有则提示后再消费路由。
        if let day = route.day {
            let target = calendar.startOfDay(for: day)
            selectedDay = target
            month = target
            if !hasDays(on: target) {
                filter = .memory
                visibleDayCount = DayFeedPaging.defaultPageSize
            }
            if hasDays(on: target) {
                showCalendar = false
                emptyNoticeDay = nil
                ensureLoaded(day: target)
                AppNavigation.shared.consume(route.id)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    withAnimation(nil) { proxy.scrollTo(target, anchor: .top) }
                }
                return
            }
            hint = "\(dayTitle(target))没有承诺记录。"
            AppNavigation.shared.consume(route.id)
            return
        }

        AppNavigation.shared.consume(route.id)
    }

    private func ensureLoaded(day: Date) {
        let days = feed.days.map(\.day)
        if let needed = DayFeedPaging.limitToInclude(
            day: day,
            in: days,
            calendar: calendar,
            minimum: visibleDayCount
        ) {
            visibleDayCount = max(visibleDayCount, needed)
        }
    }
}

// MARK: - 本机已加入 / 需要处理（右上角图标弹层）

private struct LocalCommitmentsSheet: View {

    let officialCommitmentIDs: Set<UUID>

    @ObservedObject private var outbox = CommandOutbox.shared
    @Environment(\.dismiss) private var dismiss
    @State private var hint: String?

    /// 弹层统一展示口径：活动 / 需要处理 / 待修复一次算出，条数与顶栏徽标同源。
    private var display: LocalCommitmentDisplay {
        LocalCommitmentProjectionBuilder.display(
            records: outbox.projectionSnapshots(),
            officialCommitmentIDs: officialCommitmentIDs
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if display.totalCount == 0 {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 30))
                            .foregroundStyle(Theme.accent)
                        Text("没有本机待同步的加入记录")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("在话题页点「加入承诺」后，手表未绑定时的记录会先保存在本机并显示在这里；绑定后会自动同步。")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            localSection
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle("本机加入记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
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
        }
    }

    @ViewBuilder
    private var localSection: some View {
        let data = display
        if !data.active.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("本机已加入", tint: Theme.accent, count: data.active.count)
                Text(localSectionSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(Array(data.active.enumerated()), id: \.element.id) { index, item in
                        projectionRow(item)
                        if index < data.active.count - 1 {
                            Divider().opacity(0.45).padding(.leading, 14)
                        }
                    }
                }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        if !data.attention.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("需要处理", tint: Theme.pending, count: data.attention.count)
                Text("这些加入记录未完成同步或本机关联待修复；可重新加入、查看来源或清理已终止的记录。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(Array(data.attention.enumerated()), id: \.element.id) { index, item in
                        attentionRow(item)
                        if index < data.attention.count - 1 {
                            Divider().opacity(0.45).padding(.leading, 14)
                        }
                    }
                }
                .background(Theme.pending.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.pending.opacity(0.18), lineWidth: 1)
                )
            }
        }
        let repairs = data.repairs
        if !repairs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("本机记录待修复", tint: Theme.warningYellow, count: repairs.count)
                Text("这些承诺已同步到手表，但本机待办关联尚未写入；点「重试」补齐即可，不会重新发送承诺。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(Array(repairs.enumerated()), id: \.element.id) { index, item in
                        repairRow(item)
                        if index < repairs.count - 1 {
                            Divider().opacity(0.45).padding(.leading, 14)
                        }
                    }
                }
                .background(Theme.warningYellow.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.warningYellow.opacity(0.22), lineWidth: 1)
                )
            }
        }
    }

    private func repairRow(_ item: LocalCommitmentRepairItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.warningYellow)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.action)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                    Text("已同步 · 本机记录待修复")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.warningYellow)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(repairMetaLine(item))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                smallAction("重试", tint: Theme.accent) {
                    outbox.retry(commandID: item.commandID)
                    if outbox.records.contains(where: { $0.commandID == item.commandID && $0.state == .needsLink }),
                       let error = outbox.lastError {
                        hint = error
                    }
                }
                .accessibilityLabel("重试写入本机关联")
                if item.sourceActionID != nil {
                    smallAction("查看来源", tint: Theme.accent) {
                        openRepairSource(item)
                    }
                    .accessibilityLabel("查看这条承诺的来源话题")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func repairMetaLine(_ item: LocalCommitmentRepairItem) -> String {
        var parts = ["来源 \(Self.shortDay(item.sourceDay))", "加入 \(Self.dayMinute(item.createdAt))"]
        if let due = item.due {
            parts.append("期限 \(DueText.relative(due))")
        }
        return parts.joined(separator: " · ")
    }

    private func openRepairSource(_ item: LocalCommitmentRepairItem) {
        let record = item.sourceActionID.flatMap { outbox.actionStore.record(localID: $0) }
        dismiss()
        AppNavigation.shared.openTopics(day: item.sourceDay, topicID: record?.sourceTopicID)
    }

    private var localSectionSubtitle: String {
        outbox.knownLedgerID == nil
            ? "已直接加入承诺并保存在本机；首次绑定手表账本时需要你确认，绑定后再自动同步。正式记录到达后自动接替这里。"
            : "已直接加入承诺并保存在本机；手表连接后自动同步到承诺账本，正式记录到达后自动接替这里。"
    }

    private func sectionTitle(_ title: String, tint: Color, count: Int) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(tint)
                .frame(width: 3, height: 15)
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text("\(count)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func projectionRow(_ item: LocalCommitmentProjection) -> some View {
        let record = outbox.records.first(where: { $0.commandID == item.commandID })
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.action)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if item.syncState == .syncing {
                        ProgressView().controlSize(.mini)
                    }
                    Text(item.statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(item.syncState == .failed ? Theme.pending : Theme.accent)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(metaLine(item))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if let record {
                if item.syncState == .needsLocalLink || (item.needsManualSyncAction && item.syncState != .failed) {
                    Button {
                        outbox.retry(commandID: record.commandID)
                    } label: {
                        Text("重试")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Theme.accent.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重试同步这条本机承诺")
                }
                if outbox.canCancel(commandID: record.commandID) {
                    Button {
                        if !outbox.cancel(commandID: record.commandID) {
                            hint = outbox.lastError ?? "暂时无法取消加入，请稍后重试。"
                        }
                    } label: {
                        Text("取消")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.pending)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.pending.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消加入承诺")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func attentionRow(_ item: LocalCommitmentProjection) -> some View {
        let record = outbox.records.first(where: { $0.commandID == item.commandID })
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.pending)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.action)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                    Text(item.statusText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.pending)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(metaLine(item))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if let record {
                HStack(spacing: 8) {
                    smallAction("查看来源", tint: Theme.accent) {
                        openSource(item)
                    }
                    .accessibilityLabel("查看这条承诺的来源话题")
                    smallAction("重新加入", tint: Theme.pending) {
                        if !outbox.rejoin(commandID: record.commandID) {
                            hint = outbox.lastError ?? "重新加入失败，请稍后重试。"
                        }
                    }
                    .accessibilityLabel("重新加入这条承诺")
                    smallAction("清理记录", tint: .secondary) {
                        if !outbox.dismissFailed(commandID: record.commandID) {
                            hint = outbox.lastError ?? "暂时无法清理这条记录。"
                        }
                    }
                    .accessibilityLabel("清理这条已失败的加入记录")
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func smallAction(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(tint.opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func metaLine(_ item: LocalCommitmentProjection) -> String {
        var parts = ["来源 \(Self.shortDay(item.sourceDay))", "加入 \(Self.dayMinute(item.createdAt))"]
        if let due = item.due {
            parts.append("期限 \(DueText.relative(due))")
        }
        return parts.joined(separator: " · ")
    }

    private func openSource(_ item: LocalCommitmentProjection) {
        let record = outbox.actionStore.record(localID: item.sourceActionID ?? item.id)
        dismiss()
        AppNavigation.shared.openTopics(day: item.sourceDay, topicID: record?.sourceTopicID)
    }

    private static func shortDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    private static func dayMinute(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 全部记忆：按月归档的一行（保留原话入口）

struct MemoryArchiveRow: View {
    let commitment: Commitment

    @EnvironmentObject private var store: PromiseStore
    @State private var expanded = false

    private var utterances: [Utterance] { store.utterances(for: commitment) }

    private var category: EventCategory {
        EventCategory.classify(commitment.action + " " + utterances.map(\.text).joined(separator: " "))
    }

    private var statusLabel: String {
        commitment.status == .needsConfirmation ? "历史归档" : commitment.status.label
    }

    private var sourceText: String {
        if commitment.isManual {
            return utterances.isEmpty ? "手动加入 · 手动记录" : "手动加入 · \(utterances.count) 句原话"
        }
        return "\(utterances.count) 句原话"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                guard !utterances.isEmpty else { return }
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Theme.categoryColor(category).opacity(0.14))
                            .frame(width: 30, height: 30)
                        Image(systemName: category.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.categoryColor(category))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.title(for: commitment))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(commitment.status == .done ? .secondary : Theme.ink)
                            .strikethrough(commitment.status == .done)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text("\(Self.dayText(commitment.createdAt)) · \(statusLabel) · \(sourceText)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !utterances.isEmpty {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(utterances) { utterance in
                        HStack(alignment: .top, spacing: 6) {
                            Text(DueText.stamp(utterance.recordedAt))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Text("「\(utterance.text)」")
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private static func dayText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 单条事件：左时间列 + 右卡片

/// 时间线的一行：左边是开始时刻、结束时刻（不同分钟才有）与分类标签（工作/学习/生活），
/// 右边是带图标的承诺卡片。点卡片展开原话时间线、截止信息与确认/完成操作。
struct PromiseEventRow: View {

    let commitment: Commitment

    @EnvironmentObject private var store: PromiseStore
    @ObservedObject private var library = AudioLibrary.shared
    @StateObject private var audio = AudioPlayback()
    @State private var activeAlert: RowAlert?

    private enum RowAlert: Identifiable {
        case dismiss
        case audio(String)

        var id: String {
            switch self {
            case .dismiss: return "dismiss"
            case .audio(let message): return "audio-\(message)"
            }
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = .current
        return calendar
    }

    private var isExpanded: Bool { store.expandedIDs.contains(commitment.id) }
    private var utterances: [Utterance] { store.utterances(for: commitment) }
    private var isClosed: Bool {
        commitment.status == .done || commitment.status == .dropped || commitment.status == .superseded
    }

    private var span: (start: Date, end: Date) {
        if let first = utterances.first {
            let last = utterances.last ?? first
            return (first.recordedAt, last.recordedAt.addingTimeInterval(max(last.duration, 0)))
        }
        return (commitment.createdAt, commitment.createdAt)
    }

    private var category: EventCategory {
        EventCategory.classify(commitment.action + " " + utterances.map(\.text).joined(separator: " "))
    }

    private var tint: Color { Theme.categoryColor(category) }

    private func clock(_ date: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private var startClock: String { clock(span.start) }
    private var endClock: String { clock(span.end) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            leftColumn
            card
        }
        .onDisappear { audio.stop() }
        .alert(item: $activeAlert) { alert in
            switch alert {
            case .dismiss:
                return Alert(
                    title: Text("移除这条承诺？"),
                    message: Text("将从承诺列表中移除，录音和原话会保留。"),
                    primaryButton: .destructive(Text("移除")) {
                        store.dismiss(commitment)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            case .audio(let message):
                return Alert(
                    title: Text("无法播放"),
                    message: Text(message),
                    dismissButton: .default(Text("知道了"))
                )
            }
        }
    }

    /// 真实播放：用 Inbox 里的音频副本定位到对应录音段；不可用时给出明确说明。
    private func play(_ utterance: Utterance) {
        guard let item = library.items.first(where: { $0.id == utterance.segmentFile }) else {
            let message = store.isDemoMode
                ? "演示数据没有音频文件。"
                : "这段录音的音频不在手机上，可能尚未同步或已被清理。"
            activeAlert = .audio(message)
            return
        }
        let target = max(0, utterance.offsetInSegment.isFinite ? utterance.offsetInSegment : 0)
        let isCurrent = audio.playingURL == item.url
        let ok = audio.toggle(item.url, from: isCurrent ? 0 : target)
        if !ok {
            activeAlert = .audio(audio.lastError ?? "音频文件无法播放。")
        }
    }

    /// 只有非空 URL 且确实正在播这一句时才显示停止图标（P2-03）。
    private func isPlaying(_ utterance: Utterance) -> Bool {
        guard let playing = audio.playingURL,
              let item = library.items.first(where: { $0.id == utterance.segmentFile }) else { return false }
        return playing == item.url
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(startClock)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
            if endClock != startClock {
                Text("- \(endClock)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(category.label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(.top, 1)
        }
        .frame(width: 46, alignment: .leading)
        .padding(.top, 11)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(startClock)，\(category.label)")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    store.toggleExpanded(commitment.id)
                }
            } label: {
                summary
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().opacity(0.5)
                metaRow
                if !utterances.isEmpty {
                    utteranceTimeline
                }
                actionRow
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: category.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(store.title(for: commitment))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isClosed ? Color.secondary : Theme.ink)
                    .strikethrough(commitment.status == .done)
                    .multilineTextAlignment(.leading)
                    .lineLimit(isExpanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)

                if let excerpt {
                    Text(excerpt)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(isExpanded ? 4 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !badges.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(badges.indices, id: \.self) { index in
                            Badge(text: badges[index].text, color: badges[index].color)
                        }
                    }
                    .padding(.top, 1)
                }
            }

            Spacer(minLength: 2)

            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 5)
        }
        .contentShape(Rectangle())
    }

    private var badges: [(text: String, color: Color)] {
        var list: [(String, Color)] = []
        if commitment.isManual {
            list.append(("手动加入", Theme.accent))
        }
        if store.isSyncing(commitment.id) {
            list.append(("正在同步", Theme.pending))
        }
        switch commitment.status {
        case .done: list.append(("已完成", .green))
        case .needsConfirmation: list.append(("历史归档", Color.secondary))
        case .dropped: list.append(("已放弃", Color.secondary))
        case .superseded: list.append(("已被替代", Color.secondary))
        case .active: list.append(("进行中", Theme.accent))
        }
        if commitment.wasRescheduled {
            list.append(("已改期", Theme.rescheduled))
        }
        if commitment.status == .active && commitment.due == nil {
            list.append(("没定时间", Theme.pending))
        }
        if let state = ReminderSyncCoordinator.shared.status(for: commitment.id) {
            list.append((state, state.contains("失败") || state.contains("未获得") || state.contains("修改") ? .red : .green))
        }
        return list
    }

    private var excerpt: String? {
        let title = store.title(for: commitment)
        return utterances.first { $0.text != title && !$0.text.isEmpty }?.text
    }

    private var metaRow: some View {
        HStack(spacing: 8) {
            if let due = commitment.due {
                Label {
                    Text("截止 \(DueText.relative(due))")
                } icon: {
                    Image(systemName: "clock")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(due < Date() && commitment.status == .active ? Color.red : Color.secondary)
            } else {
                Label("没定时间", systemImage: "questionmark.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.pending)
            }

            if let promisee = commitment.promisee {
                Text("·").foregroundStyle(.tertiary)
                Text("给 \(promisee)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Text(utterances.isEmpty
                 ? (commitment.isManual ? "手动记录" : "0 句原话")
                 : "\(utterances.count) 句原话")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
        }
    }

    private var utteranceTimeline: some View {
        let list = utterances
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, utterance in
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(index == 0 ? Theme.accent : Theme.rescheduled)
                            .frame(width: 7, height: 7)
                            .padding(.top, 5)
                        if index < list.count - 1 {
                            Rectangle()
                                .fill(Color(.separator))
                                .frame(width: 1)
                                .frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 7)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(DueText.stamp(utterance.recordedAt))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(utterance.speaker.displayName)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                            Button {
                                play(utterance)
                            } label: {
                                Image(systemName: isPlaying(utterance) ? "stop.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 17))
                                    .foregroundStyle(Theme.accent.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isPlaying(utterance) ? "停止回听" : "回听这句话")
                        }
                        Text("「\(utterance.text)」")
                            .font(.footnote)
                            .foregroundStyle(.primary)
                    }
                    .padding(.bottom, 10)
                }
            }

            if let last = commitment.revisions.max(by: { $0.at < $1.at }),
               case .dueChanged(let from, let to) = last.change {
                Text("日期从 \(from.map(DueText.absolute) ?? "未定") 改成 \(to.map(DueText.absolute) ?? "未定")，仍是同一条。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 15)
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private var actionRow: some View {
        switch commitment.status {
        case .active:
            if store.isSyncing(commitment.id) {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在同步")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.vertical, 6)
                .accessibilityLabel("正在同步")
            } else {
                HStack(spacing: 10) {
                    Button {
                        activeAlert = .dismiss
                    } label: {
                        Text("不是我答应的")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("不是我答应的，移除这条承诺")

                    Spacer(minLength: 4)

                    Button {
                        store.complete(commitment)
                    } label: {
                        outlinedLabel("标记完成", systemImage: "checkmark.circle", tint: Theme.ink.opacity(0.82))
                    }
                    .buttonStyle(.plain)
                }
            }
        default:
            EmptyView()
        }
    }

    private func outlinedLabel(_ title: String, systemImage: String, tint: Color) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(tint.opacity(0.30), lineWidth: 1)
            )
            .contentShape(Rectangle())
    }
}

// MARK: - 小组件

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

struct SectionHeader: View {
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .textCase(nil)
    }
}

struct EmptyHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.vertical, 10)
    }
}
