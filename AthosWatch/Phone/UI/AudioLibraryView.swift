import AVFoundation
import SwiftUI
import UIKit

/// 录音页：一张卡看同步状态与转写进度，月历选日，下面列出当日录音。
/// 点开一段可回听、查看转写、分享导出、重新转写、写成提醒事项或删除。
struct AudioLibraryView: View {

    @ObservedObject private var library = AudioLibrary.shared
    @ObservedObject private var link = PhoneLink.shared
    @EnvironmentObject private var store: PromiseStore

    @State private var month = Calendar.current.startOfDay(for: Date())
    @State private var selected = Calendar.current.startOfDay(for: Date())
    /// 瀑布流默认加载最近 7 天，下滑到末尾再追加 7 天更早日期。
    @State private var visibleDayCount = DayFeedPaging.defaultPageSize
    /// 顶部日历默认折叠，需要时再展开。
    @State private var showCalendar = false
    /// 从日历/路由选到没有录音的日期时给出的提示。
    @State private var emptyNoticeDay: Date?
    @State private var detail: AudioLibrary.Item?
    @State private var showSettings = false
    /// 分组结果缓存：仅在录音条目变化时重建，界面其他状态刷新不再全量分组/排序（review R11）。
    @State private var feedCache: DayFeedGroups<AudioLibrary.Item>?
    @ObservedObject private var navigation = AppNavigation.shared

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        return calendar
    }

    /// 按天分组的瀑布流：天从新到旧，天内录音从新到旧。
    private var feed: DayFeedGroups<AudioLibrary.Item> {
        feedCache ?? Self.buildFeed(library.items, calendar: calendar)
    }

    private static func buildFeed(
        _ items: [AudioLibrary.Item], calendar: Calendar
    ) -> DayFeedGroups<AudioLibrary.Item> {
        DayFeedPaging.group(
            items,
            calendar: calendar,
            date: { $0.startedAt },
            sorted: { $0.startedAt > $1.startedAt }
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    topBar
                    AudioSyncCard(link: link, library: library, watchPending: store.watchPendingSegments)
                    dateHeader
                    if showCalendar {
                        MonthCalendar(
                            month: $month,
                            selected: $selected,
                            marked: library.markedDays,
                            calendar: calendar,
                            onSelect: { day in focusDay(day, proxy: proxy) }
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if let notice = emptyNoticeDay, !hasRecordings(on: notice) {
                        emptyDayNotice(notice)
                    }
                    feedSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                // 浮起的 TabBar 会盖住最后一行，给底部留出空间。
                .padding(.bottom, 96)
            }
            .scrollIndicators(.hidden)
            .background {
                LinearGradient(colors: [Theme.sky, Theme.page], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            .sheet(item: $detail) { item in
                // 用当前库里的版本而不是弹窗时的值拷贝：补转/重转保存后，
                // 详情里的转写与缺口提示要立刻跟着刷新。
                AudioDetailSheet(
                    item: library.items.first { $0.id == item.id } ?? item,
                    library: library
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .onReceive(navigation.$route.compactMap { $0 }) { route in
                handleNavigation(route, proxy: proxy)
            }
            .onChange(of: library.items) { _, items in
                feedCache = Self.buildFeed(items, calendar: calendar)
            }
            .onAppear {
                feedCache = Self.buildFeed(library.items, calendar: calendar)
                if let route = navigation.route {
                    handleNavigation(route, proxy: proxy)
                }
                #if DEBUG
                // 验收用：模拟器没有点击接口，直接打开一条有文本的详情。
                // 延迟一拍再弹，onAppear 当场设 sheet 会被转场吃掉。
                if ProcessInfo.processInfo.arguments.contains("-openFirstAudio"), detail == nil {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        detail = library.items.first { $0.status == .transcribed }
                            ?? library.items.first
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-showSettings")
                    || ProcessInfo.processInfo.arguments.contains("-openSettings") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        showSettings = true
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-openLog") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        showSettings = true
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-scrollFeedToEnd") {
                    // 连续滚到当前已加载的最后一天：页脚露出 → 自动追加下一页，直至到底。
                    Task { @MainActor in
                        for _ in 0..<4 {
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            if let last = feed.visibleDays(limit: visibleDayCount).last {
                                withAnimation(nil) { proxy.scrollTo(last.day, anchor: .bottom) }
                            }
                        }
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-openCalendar") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        withAnimation(.snappy(duration: 0.2)) { showCalendar = true }
                    }
                }
                #endif
            }
        }
    }

    private func handleNavigation(_ route: AppNavigation.Route, proxy: ScrollViewProxy) {
        guard route.tab == 2 else { return }
        if route.opensSettings {
            showSettings = true
            navigation.consume(route.id)
            return
        }
        // review R12：从话题页跳转录音页时消费指定日期，并在瀑布流中定位到那一天。
        if let day = route.day {
            let target = calendar.startOfDay(for: day)
            selected = target
            month = target
            navigation.consume(route.id)
            focusDay(target, proxy: proxy)
        }
    }

    /// 日历/路由定位到某天：折叠日历、按页补齐到该天并滚动；没有录音则给出提示。
    private func focusDay(_ day: Date, proxy: ScrollViewProxy) {
        let target = calendar.startOfDay(for: day)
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

    private func hasRecordings(on day: Date) -> Bool {
        feed.days.contains { calendar.isDate($0.day, inSameDayAs: day) }
    }

    private var topBar: some View {
        HStack(alignment: .center) {
            Text("录音")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.ink)
            Spacer()
            Button {
                library.reload()
                if !store.isDemoMode { link.activate() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.82))
                    .frame(width: 34, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Theme.card.opacity(0.82), in: Capsule())
            .accessibilityLabel("检查同步")

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.82))
                    .frame(width: 34, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Theme.card.opacity(0.82), in: Capsule())
            .accessibilityLabel("设置")
            .accessibilityHint("打开设置：录音与转写、本机模型、提醒事项、诊断与关于")
        }
    }

    /// 折叠后的紧凑日期条：只占一行，点按展开/收起月历。
    private var dateHeader: some View {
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

    private var selectedDaySummary: String {
        dayTitle(for: selected, relative: true)
    }

    private func emptyDayNotice(_ day: Date) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.pending)
            Text("\(dayTitle(for: day, relative: true))没有录音")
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

    @ViewBuilder
    private var feedSection: some View {
        let data = feed
        if data.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("还没有录音")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("手表录音传到手机并完成转写后，会按天出现在这里。也可以点右上角刷新检查同步。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)

            Text("暂无录音数据")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        } else {
            let visible = data.visibleDays(limit: visibleDayCount)
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(visible) { group in
                    dayGroup(group)
                }
                feedFooter(totalDays: data.totalDays)
            }
        }
    }

    private func dayGroup(_ group: DayFeedGroups<AudioLibrary.Item>.Day) -> some View {
        let duration = group.items.reduce(0) { $0 + $1.duration }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(dayTitle(for: group.day, relative: true))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 4)
                Text("\(group.items.count) 段 · \(Self.durationText(duration))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            LazyVStack(spacing: 10) {
                ForEach(group.items) { item in
                    Button {
                        detail = item
                    } label: {
                        AudioRow(item: item)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .id(group.day)
    }

    /// 底部提示：还有更早日期时自动追加 7 天；到底后提示已展示全部。
    @ViewBuilder
    private func feedFooter(totalDays: Int) -> some View {
        if visibleDayCount < totalDays {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载更早的录音…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .onAppear {
                visibleDayCount = DayFeedPaging.nextLimit(current: visibleDayCount, totalDays: totalDays)
            }
        } else {
            Text("没有更早的录音了 · 已显示全部 \(totalDays) 天")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .accessibilityLabel("没有更早的录音了，已显示全部 \(totalDays) 天")
        }
    }

    private func dayTitle(for day: Date, relative: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        let date = formatter.string(from: day)
        guard relative else { return date }
        if calendar.isDateInToday(day) { return "今天 · \(date)" }
        if calendar.isDateInYesterday(day) { return "昨天 · \(date)" }
        return date
    }

    static func durationText(_ seconds: Double) -> String {
        if seconds < 60 { return String(format: "%.0f 秒", seconds) }
        let minutes = Int(seconds) / 60
        let rest = Int(seconds) % 60
        return rest == 0 ? "\(minutes) 分" : "\(minutes) 分 \(rest) 秒"
    }
}

// MARK: - 同步状态

/// 把原来的「链路卡 / 传输进度卡 / 同步统计卡」三张并成一张：
/// 一行链路状态 + 转写计数；只有正在传输、链路异常或保存失败时才展开细节。
struct AudioSyncCard: View {

    @ObservedObject var link: PhoneLink
    @ObservedObject var library: AudioLibrary
    @ObservedObject private var monitor = TranscriptionMonitor.shared
    let watchPending: Int?

    var body: some View {
        // 传输进度与「手表是否还在报进度」需要每秒重判；正常时这里只是一张轻量小卡。
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(now: context.date)
        }
    }

    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(linkTint)
                    .frame(width: 8, height: 8)
                Text(linkTitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if !library.items.isEmpty {
                    Text("\(library.items.count) 段")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            if let active = link.activeTransfer(at: now) {
                transferRow(active)
            } else if let queued = link.liveQueued(at: now) ?? watchPending, queued > 0 {
                Text("手表上还有 \(queued) 段等待传输")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            if !countsText.isEmpty {
                Text(countsText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            if let live = monitor.live.values.first {
                HStack(spacing: 6) {
                    TranscriptionLiveIndicator(progress: live.progress, compact: true)
                }
            }

            if let guidance = linkGuidance {
                Text(guidance)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case .failed(let reason) = library.readState {
                Label("读取录音目录失败：\(reason)", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 保存失败（记录/失败原因/删除墓碑写盘失败）必须持续可见，不能只写日志（R10）。
            if let saveError = library.lastSaveError {
                Label("有状态未能保存：\(saveError)", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func transferRow(_ active: TransferStatus) -> some View {
        if active.phase == .sending {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text("正在接收手表录音")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("\(Int((active.fraction * 100).rounded()))%")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                }
                ProgressView(value: max(0.02, min(1, active.fraction)))
                    .tint(Theme.accent)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("等待蓝牙通道")
                    .font(.system(size: 12, weight: .medium))
            }
        }
    }

    private var countsText: String {
        guard !library.items.isEmpty else { return "" }
        var parts = ["\(library.transcribedCount) 段已转写"]
        if library.pendingCount > 0 { parts.append("\(library.pendingCount) 段待转写") }
        if library.partialCount > 0 { parts.append("\(library.partialCount) 段部分转写") }
        if library.failedCount > 0 { parts.append("\(library.failedCount) 段转写失败") }
        return parts.joined(separator: " · ")
    }

    private var linkTitle: String {
        switch link.health {
        case .ready: return "手表已连接"
        case .away: return "已配对 · 手表在后台"
        case .notPaired: return "没有已配对的手表"
        case .watchAppMissing: return "手表上还没装 Athos"
        case .activating: return "正在连接手表…"
        case .unsupported: return "此设备不支持手表通道"
        }
    }

    /// 只在链路真的需要用户处理时给一句做法；正常的「手表在后台」不解释。
    private var linkGuidance: String? {
        switch link.health {
        case .notPaired: return "在 iPhone 的 Watch App 里配对后，录音会自动传过来。"
        case .watchAppMissing: return "在 iPhone 的 Watch App 里安装 Athos。"
        case .unsupported: return "这台设备无法接收手表录音。"
        case .ready, .away, .activating: return nil
        }
    }

    private var linkTint: Color {
        switch link.health {
        case .ready: return .green
        case .away: return Theme.accent
        case .notPaired, .watchAppMissing: return Theme.pending
        case .activating, .unsupported: return Theme.done
        }
    }
}

// MARK: - 月历

struct MonthCalendar: View {

    @Binding var month: Date
    @Binding var selected: Date
    let marked: Set<Date>
    let calendar: Calendar
    /// 点击日期时立即回调（同一天重复点击也会触发；review R10）。
    var onSelect: ((Date) -> Void)? = nil

    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        VStack(spacing: 10) {
            header
            HStack(spacing: 0) {
                ForEach(weekdays, id: \.self) { name in
                    Text(name)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7),
                spacing: 4
            ) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day {
                        dayCell(day)
                    } else {
                        Color.clear.frame(height: 38)
                    }
                }
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var header: some View {
        HStack {
            Button { shift(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)

            Spacer()

            Text(monthTitle)
                .font(.system(size: 14, weight: .medium))

            Spacer()

            Button { shift(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(Theme.accent)
    }

    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy 年 M 月"
        return formatter.string(from: month)
    }

    private func shift(_ value: Int) {
        guard let moved = calendar.date(byAdding: .month, value: value, to: month) else { return }
        month = calendar.startOfDay(for: moved)
    }

    private func dayCell(_ day: Date) -> some View {
        let start = calendar.startOfDay(for: day)
        let isSelected = calendar.isDate(start, inSameDayAs: selected)
        let isToday = calendar.isDateInToday(start)
        let hasAudio = marked.contains(start)

        return Button {
            selected = start
            // 选到别的月份的日子时，把月份也跟过去，否则高亮在视野外。
            if !calendar.isDate(start, equalTo: month, toGranularity: .month) {
                month = start
            }
            onSelect?(start)
        } label: {
            VStack(spacing: 3) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(foreground(isSelected: isSelected, isToday: isToday))
                Circle()
                    .fill(hasAudio ? (isSelected ? Color.white : Theme.accent) : Color.clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9).fill(Theme.accent)
                } else if isToday {
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Theme.accent.opacity(0.35), lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.dayAccessibilityLabel(
            day: start, calendar: calendar, hasAudio: hasAudio, isToday: isToday, isSelected: isSelected
        ))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    static func dayAccessibilityLabel(
        day: Date, calendar: Calendar, hasAudio: Bool, isToday: Bool, isSelected: Bool
    ) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        var label = "\(parts.year ?? 0)年\(parts.month ?? 0)月\(parts.day ?? 0)日"
        if isToday { label += "，今天" }
        label += hasAudio ? "，有录音" : "，没有录音"
        if isSelected { label += "，已选中" }
        return label
    }

    private func foreground(isSelected: Bool, isToday: Bool) -> Color {
        if isSelected { return .white }
        return isToday ? Theme.accent : .primary
    }

    /// 当月所有格子，前面补空格对齐到周一。
    private var cells: [Date?] {
        guard let range = calendar.range(of: .day, in: .month, for: month),
              let first = calendar.date(from: calendar.dateComponents([.year, .month], from: month))
        else { return [] }

        // Calendar 的 weekday：1 = 周日。firstWeekday = 2（周一）时，
        // 周一的偏移是 0、周日是 6。
        let weekday = calendar.component(.weekday, from: first)
        let leading = (weekday + 5) % 7

        var result: [Date?] = Array(repeating: nil, count: leading)
        for offset in 0..<range.count {
            result.append(calendar.date(byAdding: .day, value: offset, to: first))
        }
        return result
    }
}

// MARK: - 一行

struct AudioRow: View {

    let item: AudioLibrary.Item
    @ObservedObject private var monitor = TranscriptionMonitor.shared

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 1) {
                Text(clockText)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                Text(AudioLibraryView.durationText(item.duration))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 54, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(primaryText)
                    .font(.system(size: 13))
                    .foregroundStyle(item.text.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                // 有实时转写进度时优先展示阶段与百分比；否则只在待处理/异常时提示。
                if let live = monitor.live[item.id] {
                    TranscriptionLiveIndicator(progress: live.progress, compact: true)
                } else if item.status != .transcribed {
                    StatusBadge(status: item.status)
                }
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    private var clockText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: item.startedAt)
    }

    private var primaryText: String {
        if !item.text.isEmpty { return item.text }
        if let live = monitor.live[item.id], !live.progress.stage.isTerminal,
           item.status == .pending || item.status == .failed {
            return live.progress.title
        }
        switch item.status {
        case .pending: return "已到手机，正在排队转写"
        case .failed: return item.failure ?? "转写失败"
        case .transcribed: return "这段没有识别出文字"
        case .partial: return "只转出了部分内容，点开查看缺口"
        }
    }
}

struct StatusBadge: View {
    let status: AudioLibrary.Status

    var body: some View {
        Text(status.label)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var color: Color {
        switch status {
        case .transcribed: return .green
        case .partial: return .orange
        case .pending: return Theme.pending
        case .failed: return .red
        }
    }
}

// MARK: - 详情

struct AudioDetailSheet: View {

    let item: AudioLibrary.Item
    @ObservedObject var library: AudioLibrary
    @ObservedObject private var monitor = TranscriptionMonitor.shared

    @StateObject private var playback = AudioPlayback()
    @Environment(\.dismiss) private var dismiss
    @State private var reminderNote: String?
    @State private var isWritingReminder = false
    @State private var shareFile: ShareFile?
    @State private var exportError: String?
    @State private var showDeleteConfirm = false
    @State private var showTechnical = false
    /// 转写默认只展示前 2 行，其余折叠。
    @State private var transcriptExpanded = false
    @State private var transcriptWidth: CGFloat = 0
    @State private var transcriptNeedsExpansion = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerRow
                    if let live = monitor.live[item.id] {
                        TranscriptionLiveIndicator(progress: live.progress)
                            .padding(12)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    quickActionBar
                    playbackBar
                    transcriptBlock
                    actions
                }
                .padding(18)
            }
            .background(Theme.page)
            .navigationTitle("这一段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        playback.stop()
                        dismiss()
                    }
                }
            }
            .sheet(item: $shareFile) { file in
                ShareSheet(items: [file.url]) {
                    ShareFileStore.remove(file.url)
                }
            }
            .alert("无法分享", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button("知道了", role: .cancel) { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
            .alert("删除这段录音？", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    playback.stop()
                    library.delete(item)
                    dismiss()
                }
            } message: {
                Text("原件可能早已从手表清理，这台手机上的副本是唯一留存。删除后，回听、语音分享导出以及对应话题里这句话的回听都会失效。")
            }
            .onDisappear { playback.stop() }
            .onAppear { recomputeTranscriptExpansion() }
            .onChange(of: item.text) { _, _ in
                transcriptExpanded = false
                recomputeTranscriptExpansion()
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(fullTimeText)
                .font(.system(size: 16, weight: .medium))
            Spacer(minLength: 4)
            Text(AudioLibraryView.durationText(item.duration))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if item.status != .transcribed {
                StatusBadge(status: item.status)
            }
        }
    }

    /// 分享等操作收成首屏可见的一排图形按钮，不再占整块纵向空间。
    private var quickActionBar: some View {
        HStack(spacing: 6) {
            iconAction("square.and.arrow.up", title: "分享", tint: .white, fill: Theme.accent) {
                shareAudio()
            }
            if item.status == .transcribed || item.status == .partial {
                iconAction("text.bubble", title: "话题", tint: Theme.accent, fill: Theme.accent.opacity(0.10)) {
                    openTopicPage()
                }
            }
            iconAction("arrow.clockwise", title: "重转", tint: Theme.pending, fill: Theme.pending.opacity(0.12)) {
                retranscribe()
            }
            if isWritingReminder {
                VStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 38, height: 38)
                        .background(Theme.accent.opacity(0.10), in: Circle())
                    Text("写入中")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .accessibilityLabel("正在写入提醒事项")
            } else {
                iconAction("bell.badge", title: "提醒", tint: Theme.accent, fill: Theme.accent.opacity(0.10)) {
                    Task { await writeReminder() }
                }
            }
            iconAction("trash", title: "删除", tint: .red, fill: Color.red.opacity(0.10)) {
                playback.stop()
                showDeleteConfirm = true
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func iconAction(
        _ symbol: String,
        title: String,
        tint: Color,
        fill: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(fill, in: Circle())
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func shareAudio() {
        playback.stop()
        switch AudioExporter.shareCopy(of: item) {
        case .success(let url):
            shareFile = ShareFile(url: url)
        case .failure(let error):
            exportError = error.localizedDescription
        }
    }

    private func openTopicPage() {
        playback.stop()
        let day = Calendar.current.startOfDay(for: item.startedAt)
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            AppNavigation.shared.openTopics(day: day)
        }
    }

    private func retranscribe() {
        PhoneLink.shared.retranscribe(item.id)
        playback.stop()
        // 详情里的 item 是值拷贝，转写状态不会自己更新。
        // 关掉回到列表，用户能看到状态从「转写失败」变成「待转写」。
        dismiss()
    }

    private var playbackBar: some View {
        HStack(spacing: 12) {
            Button {
                playback.toggle(item.url)
            } label: {
                Image(systemName: playback.isPlaying ? "stop.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(Theme.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isPlaying ? "停止播放" : "播放录音")

            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { playback.currentTime },
                        set: { playback.seek($0) }
                    ),
                    in: 0...max(displayDuration, 0.01)
                )
                .tint(Theme.accent)
                HStack {
                    Text(Self.clock(playback.currentTime))
                    Spacer()
                    Text(Self.clock(displayDuration))
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    /// 没按播放之前播放器还没建起来，`playback.duration` 是 0。
    /// 这时候必须退回元数据里的时长——否则一进来就是「0:00 / 0:00」，
    /// 看上去像文件坏了。
    private var displayDuration: Double {
        playback.duration > 0 ? playback.duration : item.duration
    }

    private var transcriptTitle: String {
        // 只有明确核对过完整（complete == true）的稿才叫「完整转写」；
        // 旧版记录没有 complete，显示「旧版未核对」，不能默认宣称完整（R07）。
        if item.complete == true && item.status == .transcribed { return "完整转写" }
        if item.status == .partial { return "部分转写" }
        return item.revision > 0 ? "转写内容" : "转写内容 · 旧版未核对"
    }

    private var transcriptBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(transcriptTitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            // 已有旧稿时最近一次重转/保存失败的原因（旧稿仍保留）
            if let failure = item.failure, item.status == .transcribed || item.status == .partial {
                Text("最近一次转写未保存：\(failure)")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if item.status == .partial {
                VStack(alignment: .leading, spacing: 5) {
                    if item.gaps.isEmpty {
                        Label("部分转写 · 完整度未能核对", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.orange)
                        Text("识别出了文字，但没能用语音活动核对整段是否转全。原音已安全存在这台手机上，点上方「重转」再试一次。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label("部分转写 · 还有 \(item.gaps.count) 处疑似有人声没有转出文字", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.orange)
                        ForEach(Array(item.gaps.enumerated()), id: \.offset) { _, gap in
                            Text("\(Self.clock(gap.start))–\(Self.clock(gap.end)) · 约 \(String(format: "%.0f", gap.duration)) 秒")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text("原音已安全存在这台手机上。点上方「重转」会着重补这些区间。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if item.text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.status == .failed
                         ? (item.failure ?? "这段没转写成功")
                         : (item.status == .partial ? "只识别出很少的内容。" : "还没转出文字。"))
                        .font(.system(size: 14))
                    if item.status != .failed {
                        Text("音频已经安全存在这台手机上，转写会在识别服务可用时继续。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.text)
                        .font(.system(size: 15))
                        .lineSpacing(5)
                        .lineLimit(transcriptExpanded ? nil : 2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .background {
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { updateTranscriptWidth(geo.size.width) }
                                    .onChange(of: geo.size.width) { _, width in
                                        updateTranscriptWidth(width)
                                    }
                            }
                        }
                    if transcriptNeedsExpansion || transcriptExpanded {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { transcriptExpanded.toggle() }
                        } label: {
                            HStack(spacing: 4) {
                                Text(transcriptExpanded ? "收起" : "展开全文")
                                Image(systemName: transcriptExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(transcriptExpanded ? "收起转写全文" : "展开转写全文")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    /// 用实际文本容器宽度重新判定是否需要展开入口（review R06）。
    /// 宽度先留 8pt 余量，宁可多显示一个无害的「展开全文」，也不让被截断的转写没有入口。
    private func updateTranscriptWidth(_ width: CGFloat) {
        guard width > 20, abs(width - transcriptWidth) > 0.5 else { return }
        transcriptWidth = width
        recomputeTranscriptExpansion()
    }

    private func recomputeTranscriptExpansion() {
        let fallback = max(120, UIScreen.main.bounds.width - 18 * 2 - 14 * 2)
        let width = transcriptWidth > 20 ? transcriptWidth : fallback
        transcriptNeedsExpansion = Self.transcriptOverflowsTwoLines(item.text, width: width)
    }

    static func transcriptOverflowsTwoLines(_ text: String, width: CGFloat) -> Bool {
        guard !text.isEmpty else { return false }
        // 显式换行：只要不是「单行 + 末尾换行」就按可能超过两行处理。
        let trimmedNewlines = text.trimmingCharacters(in: .newlines)
        if trimmedNewlines.contains("\n") { return true }
        let font = UIFont.systemFont(ofSize: 15)
        let lineHeight = font.lineHeight + 5
        let measureWidth = max(80, width - 8)
        let rect = (trimmedNewlines as NSString).boundingRect(
            with: CGSize(width: measureWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return rect.height > lineHeight * 2 + 1
    }

    /// 补充信息：提醒写入结果、唯一副本说明与技术信息（操作入口已收到首屏图形按钮栏）。
    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reminderNote {
                Text(reminderNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("手机是这段音频的唯一副本——手表上的原件在同步成功后已经删除。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            technicalInfo
        }
    }

    /// 模型名、文件大小、版本等技术信息收进可折叠详情，日常界面不铺开。
    private var technicalInfo: some View {
        DisclosureGroup(isExpanded: $showTechnical) {
            VStack(alignment: .leading, spacing: 5) {
                technicalLine("录音段", item.id)
                technicalLine("文件大小", ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))
                technicalLine("时长", String(format: "%.2f 秒", item.duration))
                technicalLine("转写引擎", item.engine?.isEmpty == false ? (item.engine ?? "") : "未记录")
                technicalLine("转写版本", "r\(item.revision)")
                technicalLine("原文完整度", item.complete == nil ? "旧版未核对" : (item.complete == true ? "完整" : "有缺口"))
                technicalLine("音频摘要", item.sourceDigest.map { String($0.prefix(12)) } ?? "未记录")
                technicalLine("文件", item.url.lastPathComponent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        } label: {
            Text("技术信息")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 2)
    }

    private func technicalLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func writeReminder() async {
        isWritingReminder = true
        defer { isWritingReminder = false }
        let content = library.reminderContent(for: item)
        do {
            try await ReminderWriter.write(
                title: content.title,
                notes: content.notes,
                due: nil
            )
            reminderNote = "已写进提醒事项，去系统「提醒事项」里就能看到。"
        } catch {
            reminderNote = "没写进去：\(error.localizedDescription)"
        }
    }

    private var fullTimeText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 EEEE HH:mm"
        return formatter.string(from: item.startedAt)
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 语音导出分享

struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 系统分享面板（UIActivityViewController）。直接拿临时目录里的音频副本去分享，
/// 本地 `Documents/Received` 的唯一原件不移动、不改名。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    /// 分享面板完成/取消后的回调（清理临时副本，review P1-09）
    var onComplete: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        let coordinator = context.coordinator
        controller.completionWithItemsHandler = { _, _, _, _ in
            coordinator.onComplete?()
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}

    final class Coordinator {
        let onComplete: (() -> Void)?
        init(onComplete: (() -> Void)?) { self.onComplete = onComplete }
    }
}

enum AudioExporter {

    struct ExportError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    /// 复制一段录音到临时目录，返回可分享的文件 URL。
    /// 文件名用录制开始时间（`Athos_20261218-093000.m4a`），方便对方识别。
    static func shareCopy(of item: AudioLibrary.Item) -> Result<URL, ExportError> {
        guard FileManager.default.fileExists(atPath: item.url.path) else {
            return .failure(ExportError("这段录音不在手机上，可能已被删除。"))
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("AthosShare", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let destination = directory
                .appendingPathComponent("Athos_\(formatter.string(from: item.startedAt))")
                .appendingPathExtension(item.url.pathExtension.isEmpty ? "m4a" : item.url.pathExtension)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: item.url, to: destination)
            return .success(destination)
        } catch {
            return .failure(ExportError("导出失败：\(error.localizedDescription)"))
        }
    }
}

// MARK: - 播放

/// 手机端回放。手表那份原件已经删了，所以用的是 Inbox 里的副本。
///
/// 话题连续回听（review F14）：使用 `AVPlayer` + `forwardPlaybackEndTime`
/// 精确停在每个裁剪区间末尾，不再依赖 0.2 秒轮询检查越界；
/// 所有回调（结束通知、周期时间观察、AVAudioPlayer 代理）都校验播放器/任务身份。
@MainActor
final class AudioPlayback: NSObject, ObservableObject {

    @Published private(set) var playingURL: URL?
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    /// 最近一次播放失败的原因：文件损坏/不可解码时界面必须给出反馈（P2-03）。
    @Published private(set) var lastError: String?

    /// 连续播放的一段媒体区间（话题回听：跨文件/跨区间按真实媒体时间顺序播放）
    struct SequenceClip {
        let id: String
        let url: URL
        let start: Double
        let end: Double
    }

    private var player: AVAudioPlayer?
    private var ticker: Timer?
    private var sequence: [SequenceClip] = []
    private var sequenceIndex = 0
    private var sequenceEnd: Double = 0

    /// 话题连续播放的专用播放器（按区间结束时间硬停）
    private var sequencePlayer: AVPlayer?
    private var sequenceItem: AVPlayerItem?
    private var sequenceEndObserver: NSObjectProtocol?
    private var sequenceTimeObserver: Any?
    private var sequenceToken = UUID()

    var isPlaying: Bool { playingURL != nil }
    /// 正在连续播放的话题区间 ID（nil 表示普通单句/整段播放）
    @Published private(set) var playingSequenceID: String?

    /// 按媒体区间顺序连续播放（话题回听，review F14）：每个区间只播 [start, end)，播完自动切下一段。
    @discardableResult
    func playSequence(_ clips: [SequenceClip], sequenceID: String) -> Bool {
        guard !clips.isEmpty else { return false }
        stop()
        lastError = nil
        sequence = clips
        sequenceIndex = 0
        playingSequenceID = sequenceID
        if !startCurrentSequenceClip() {
            stop()
            return false
        }
        return true
    }

    private func startCurrentSequenceClip() -> Bool {
        guard sequenceIndex < sequence.count else { return false }
        cleanupSequencePlayer()
        let clip = sequence[sequenceIndex]
        guard clip.start.isFinite, clip.end.isFinite,
              clip.start >= 0, clip.end > clip.start + 0.005 else {
            lastError = "选中的语音区间无效，无法回听。"
            return false
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        guard FileManager.default.fileExists(atPath: clip.url.path) else {
            lastError = "这句原话对应的录音不在手机里，无法回听。"
            return false
        }
        let item = AVPlayerItem(url: clip.url)
        item.forwardPlaybackEndTime = CMTime(seconds: clip.end, preferredTimescale: 600)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        let token = UUID()
        sequenceToken = token
        sequenceItem = item
        sequencePlayer = avPlayer
        sequenceEnd = clip.end

        // 区间结束通知：校验仍然属于当前序列代与当前播放项
        sequenceEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, self.sequenceToken == token,
                      let finished = note.object as? AVPlayerItem,
                      finished === self.sequenceItem else { return }
                self.advanceSequence()
            }
        }
        // 进度显示由 AVPlayer 周期时间观察驱动（不负责停止，停止由 forwardPlaybackEndTime 保证）
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        sequenceTimeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.sequenceToken == token, self.sequencePlayer === avPlayer else { return }
                let seconds = time.seconds
                if seconds.isFinite {
                    self.currentTime = seconds
                }
            }
        }
        player = nil
        playingURL = clip.url
        duration = clip.end
        currentTime = clip.start
        avPlayer.seek(
            to: CMTime(seconds: clip.start, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        avPlayer.play()
        return true
    }

    private func cleanupSequencePlayer() {
        if let observer = sequenceEndObserver {
            NotificationCenter.default.removeObserver(observer)
            sequenceEndObserver = nil
        }
        if let observer = sequenceTimeObserver {
            sequencePlayer?.removeTimeObserver(observer)
            sequenceTimeObserver = nil
        }
        sequencePlayer?.pause()
        sequencePlayer = nil
        sequenceItem = nil
        sequenceToken = UUID()
    }

    private func advanceSequence() {
        guard !sequence.isEmpty else {
            stop()
            return
        }
        sequenceIndex += 1
        if sequenceIndex < sequence.count {
            if !startCurrentSequenceClip() {
                stop()
            }
        } else {
            stop()
        }
    }

    /// 播放/停止。`from` 用于定位到这句原话在录音段内的起点；返回是否成功开始/停止。
    @discardableResult
    func toggle(_ url: URL, from time: Double = 0) -> Bool {
        if playingURL == url && playingSequenceID == nil {
            stop()
            return true
        }
        stop()
        lastError = nil

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)

        let created: AVAudioPlayer
        do {
            created = try AVAudioPlayer(contentsOf: url)
        } catch {
            lastError = "音频文件无法解码：\(error.localizedDescription)"
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return false
        }
        created.delegate = self
        created.prepareToPlay()
        let start = max(0, min(time, max(0, created.duration - 0.05)))
        if start > 0 { created.currentTime = start }
        let started = created.play()
        guard started else {
            lastError = "音频播放器未能开始播放。"
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return false
        }

        player = created
        playingURL = url
        duration = created.duration
        currentTime = created.currentTime
        startTicker()
        return true
    }

    func seek(_ time: Double) {
        guard let player else { return }
        let clamped = min(max(time, 0), player.duration)
        player.currentTime = clamped
        currentTime = clamped
    }

    func stop() {
        ticker?.invalidate()
        ticker = nil
        player?.stop()
        player = nil
        cleanupSequencePlayer()
        playingURL = nil
        currentTime = 0
        duration = 0
        sequence = []
        sequenceIndex = 0
        sequenceEnd = 0
        playingSequenceID = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startTicker() {
        ticker?.invalidate()
        // 单段播放的进度刷新足够轻量；区间停止不依赖轮询
        ticker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            // 只接受当前播放器的结束回调，旧播放器回调不得推进新序列（review F14）
            guard let self, self.player === finished else { return }
            self.stop()
        }
    }
}

extension AudioPlayback: AVAudioPlayerDelegate {}
