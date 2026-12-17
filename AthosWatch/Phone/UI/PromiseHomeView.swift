import AVFoundation
import SwiftUI

/// 首页：我答应了什么——按天的「时光」时间线（v2.2.6，按参考稿重做）。
///
/// 顶部「时光」+ 大号日期 + 星期 / 年月 + 一周数字条 + 24 小时录音活动柱；
/// 下面是「当日事件」：左侧时间列（开始时刻、结束时刻、分类标签），
/// 右侧带图标的承诺卡片。点卡片展开原话时间线与确认 / 完成操作。
///
/// 默认只显示选中那一天，所以跨天还没结束的承诺收在今天的页面底部
/// 「还没结束」里，点一条跳回它被说下的那天并展开。
struct PromiseHomeView: View {

    @EnvironmentObject private var store: PromiseStore
    @ObservedObject private var link = PhoneLink.shared
    @ObservedObject private var library = AudioLibrary.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var selected: Date = Calendar.current.startOfDay(for: Date())
    @State private var filter: EventFilter = .all
    @State private var showSettings = false
    @State private var hint: String?

    private enum EventFilter: String, CaseIterable {
        case all = "全部"
        case active = "进行中"
        case closed = "已完成"

        /// 所有筛选共用同一口径：只显示本人有效承诺（进行中 / 已完成）。
        /// 待确认归档、对方请求、已移除、已被取代都不进入默认列表。
        func matches(_ commitment: Commitment) -> Bool {
            guard commitment.promisor.isMe else { return false }
            switch self {
            case .all: return commitment.status == .active || commitment.status == .done
            case .active: return commitment.status == .active
            case .closed: return commitment.status == .done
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

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    topBar
                    header
                    syncStatusRow
                    weekStrip
                    activityChart
                    eventsSection
                    if isToday {
                        leftoverSection
                    }
                    versionFooter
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
            .onAppear {
                if !store.isDemoMode { library.reload() }
                #if DEBUG
                // 验收用：模拟器没有点击接口，加 -selectPreviousDay 直接看前一天。
                if ProcessInfo.processInfo.arguments.contains("-selectPreviousDay"),
                   let yesterday = calendar.date(byAdding: .day, value: -1, to: selected) {
                    selected = calendar.startOfDay(for: yesterday)
                }
                // 验收用：开场滚到当日事件。
                if ProcessInfo.processInfo.arguments.contains("-scrollToEvents") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        withAnimation(nil) { proxy.scrollTo("events", anchor: .top) }
                    }
                }
                // 验收用：开场直接弹出设置页，用来截设置界面。
                if ProcessInfo.processInfo.arguments.contains("-openSettings") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        showSettings = true
                    }
                }
                #endif
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .alert("演示数据没有音频文件", isPresented: Binding(
                get: { hint != nil },
                set: { if !$0 { hint = nil } }
            )) {
                Button("知道了", role: .cancel) { hint = nil }
            } message: {
                Text(hint ?? "")
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(alignment: .center) {
            Text("时光")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.ink)

            Spacer()

            HStack(spacing: 0) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("设置")

                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 1, height: 14)

                Menu {
                    Button {
                        select(calendar.startOfDay(for: Date()))
                    } label: {
                        Label("回到今天", systemImage: "calendar")
                    }
                    Button {
                        syncNow()
                    } label: {
                        Label("检查同步", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
            }
            .foregroundStyle(Theme.ink.opacity(0.82))
            .background(Theme.card.opacity(0.82), in: Capsule())
        }
    }

    /// 手表链路的一句话状态：已同步 / 新记下 N 条 / 同步超时，请重试 / 这条承诺已处理。
    private var syncStatusRow: some View {
        HStack(spacing: 6) {
            Image(systemName: store.syncNote.contains("超时") || store.syncNote.contains("未生效") ? "exclamationmark.circle" : "arrow.triangle.2.circlepath")
                .font(.system(size: 10, weight: .semibold))
            Text(store.syncNote)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(store.syncNote.contains("超时") || store.syncNote.contains("未生效") ? Theme.pending : .secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("同步状态：\(store.syncNote)")
    }

    private func syncNow() {
        library.reload()
        if !store.isDemoMode {
            PhoneLink.shared.activate()
        }
    }

    // MARK: - 日期

    private var isToday: Bool { calendar.isDateInToday(selected) }

    private var shortDay: String {
        let parts = calendar.dateComponents([.month, .day], from: selected)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(String(calendar.component(.day, from: selected)))
                .font(.system(size: 68, weight: .regular, design: .serif))
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
                .fixedSize()

            VStack(alignment: .leading, spacing: 3) {
                Text(weekdayText(selected))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(monthText(selected))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(daySummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isToday {
                Label("今天", systemImage: "calendar")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
            } else {
                Button {
                    select(calendar.startOfDay(for: Date()))
                } label: {
                    Label("今天", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
    }

    private var daySummary: String {
        let recordings = visibleRecordingCount(on: selected)
        let promises = allDayCommitments.count
        var parts: [String] = []
        if recordings > 0 { parts.append("\(recordings) 段录音") }
        if promises > 0 { parts.append("\(promises) 条承诺") }
        return parts.isEmpty ? "这一天还没有记录" : parts.joined(separator: " · ")
    }

    private func weekdayText(_ day: Date) -> String {
        let names = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
        let weekday = calendar.component(.weekday, from: day)
        return names[((weekday - 1) % 7 + 7) % 7]
    }

    private func monthText(_ day: Date) -> String {
        let parts = calendar.dateComponents([.year, .month], from: day)
        return "\(parts.year ?? 0)年\(parts.month ?? 0)月"
    }

    // MARK: - 一周数字条

    private var weekStrip: some View {
        let days = Timeline.weekDays(containing: selected, calendar: calendar)
        return HStack(spacing: 0) {
            weekArrow(systemName: "chevron.left", offset: -7, label: "上一周")
            ForEach(days, id: \.self) { day in
                dayChip(day)
            }
            weekArrow(systemName: "chevron.right", offset: 7, label: "下一周")
        }
    }

    private func weekArrow(systemName: String, offset: Int, label: String) -> some View {
        Button {
            guard let moved = calendar.date(byAdding: .day, value: offset, to: selected) else { return }
            select(calendar.startOfDay(for: moved))
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 20, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func dayChip(_ day: Date) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selected)
        let isFuture = day > calendar.startOfDay(for: Date())
        let hasContent = dayHasContent(day)
        return Button {
            select(calendar.startOfDay(for: day))
        } label: {
            VStack(spacing: 3) {
                Text(String(calendar.component(.day, from: day)))
                    .font(.system(size: 15, weight: isSelected ? .bold : .medium, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white : (isFuture ? Color.secondary.opacity(0.7) : Theme.ink.opacity(0.82)))
                    .monospacedDigit()
                    .frame(width: 32, height: 32)
                    .background {
                        if isSelected {
                            Circle().fill(Theme.accent)
                        }
                    }
                Circle()
                    .fill(hasContent ? (isSelected ? Theme.accent : Theme.bar) : Color.clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(shortDayText(day))\(hasContent ? "，有记录" : "")\(isSelected ? "，已选中" : "")")
    }

    private func shortDayText(_ day: Date) -> String {
        let parts = calendar.dateComponents([.month, .day], from: day)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
    }

    private func select(_ day: Date) {
        withAnimation(.snappy(duration: 0.22)) {
            selected = calendar.startOfDay(for: day)
        }
    }

    private func dayHasContent(_ day: Date) -> Bool {
        if visibleRecordingCount(on: day) > 0 { return true }
        return !Timeline.commitments(on: day, from: validCommitments, calendar: calendar)
            .filter { inMemoryRange($0.createdAt) }
            .isEmpty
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

    private func visibleRecordingCount(on day: Date) -> Int {
        if store.isDemoMode {
            return store.demoRecordings.filter {
                calendar.isDate($0.startedAt, inSameDayAs: day) && inMemoryRange($0.startedAt)
            }.count
        }
        return library.items.filter {
            calendar.isDate($0.startedAt, inSameDayAs: day) && inMemoryRange($0.startedAt)
        }.count
    }

    // MARK: - 每小时录音活动

    private var activitySpans: [Timeline.Span] {
        if store.isDemoMode {
            return store.demoRecordings
                .filter { inMemoryRange($0.startedAt) }
                .map { Timeline.Span(start: $0.startedAt, seconds: $0.duration) }
        }
        return library.items
            .filter { inMemoryRange($0.startedAt) }
            .map { Timeline.Span(start: $0.startedAt, seconds: $0.duration) }
    }

    private var activityChart: some View {
        let buckets = Timeline.hourlySeconds(spans: activitySpans, on: selected, calendar: calendar)
        let total = buckets.reduce(0, +)
        let peak = buckets.max() ?? 0
        let count = visibleRecordingCount(on: selected)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(settings.memoryRange == .allDay ? "录音活动" : "录音活动 · \(settings.memoryRange.label)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.6))
                Spacer()
                Text(total > 0 ? "\(count) 段 · 共 \(durationText(total))" : "这一天没有录音")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<24, id: \.self) { hour in
                    activityBar(seconds: buckets[hour], peak: peak)
                }
            }
            .frame(height: 42, alignment: .bottom)

            hourTicks
        }
        .padding(.top, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shortDay)录音活动：\(total > 0 ? "\(count) 段，共 \(durationText(total))" : "没有录音")")
    }

    private func activityBar(seconds: Double, peak: Double) -> some View {
        let stub: CGFloat = 3
        let maxHeight: CGFloat = 42
        let isPeak = peak > 0 && seconds >= peak - 0.001
        let height: CGFloat = seconds > 0 && peak > 0
            ? stub + CGFloat(seconds / peak) * (maxHeight - stub)
            : stub
        return Capsule()
            .fill(seconds > 0 ? (isPeak ? Theme.bar : Theme.bar.opacity(0.5)) : Theme.bar.opacity(0.18))
            .frame(width: 5, height: height)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private var hourTicks: some View {
        HStack(spacing: 0) {
            ForEach(["00", "06", "12", "18", "24"], id: \.self) { tick in
                Text(tick)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.tertiary)
                if tick != "24" { Spacer(minLength: 0) }
            }
        }
    }

    private func durationText(_ seconds: Double) -> String {
        guard seconds > 0 else { return "时长未知" }
        if seconds < 60 { return "不到 1 分钟" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
    }

    // MARK: - 当日事件

    private var allDayCommitments: [Commitment] {
        Timeline.commitments(on: selected, from: validCommitments, calendar: calendar)
            .filter { inMemoryRange($0.createdAt) }
    }

    private var eventsSection: some View {
        let items = allDayCommitments.filter { filter.matches($0) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: 3, height: 15)
                Text("当日事件")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 4)

                Menu {
                    ForEach(EventFilter.allCases, id: \.self) { option in
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { filter = option }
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
                            .font(.system(size: 11, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.72))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.card.opacity(0.85), in: Capsule())
                }

                Button {
                    syncNow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                        Text("检查同步")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.72))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.card.opacity(0.85), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if items.isEmpty {
                emptyEventsCard
            } else {
                VStack(spacing: 10) {
                    ForEach(items) { commitment in
                        PromiseEventRow(commitment: commitment)
                    }
                }
            }
        }
        .id("events")
    }

    private var emptyEventsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(emptyEventsTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(emptyEventsDetail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
    }

    private var emptyKind: PromiseDayEmptyKind {
        let dayItems = library.items.filter {
            calendar.isDate($0.startedAt, inSameDayAs: selected) && inMemoryRange($0.startedAt)
        }
        let demoRecordings = store.demoRecordings.filter {
            calendar.isDate($0.startedAt, inSameDayAs: selected) && inMemoryRange($0.startedAt)
        }
        let pending = store.isDemoMode ? 0 : dayItems.filter { $0.status == .pending }.count
        let partial = store.isDemoMode ? 0 : dayItems.filter { $0.status == .partial }.count
        let complete = store.isDemoMode
            ? demoRecordings.count
            : dayItems.filter { $0.status == .transcribed }.count
        let failed = store.isDemoMode ? 0 : dayItems.filter { $0.status == .failed }.count
        return PromiseDayEmptyStatePolicy.kind(for: PromiseDayEmptyInput(
            filterLabel: filter != .all && !allDayCommitments.isEmpty ? filter.rawValue : nil,
            memoryRangeRestricted: settings.memoryRange != .allDay && allDayCommitments.isEmpty,
            pendingAudio: pending,
            partialAudio: partial,
            completeAudio: complete,
            failedAudio: failed
        ))
    }

    private var emptyEventsTitle: String {
        PromiseDayEmptyStatePolicy.title(for: emptyKind)
    }

    private var emptyEventsDetail: String {
        PromiseDayEmptyStatePolicy.detail(for: emptyKind)
    }

    // MARK: - 还没完成（其他日子记下的）

    private var leftoverSection: some View {
        let others = store.mine
            .filter { $0.createdAt < selected }
        return Group {
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Theme.ink.opacity(0.25))
                            .frame(width: 3, height: 13)
                        Text("还没完成")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text("其他日子记下的 · 点一条回到那天")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(others.enumerated()), id: \.element.id) { index, commitment in
                            Button {
                                store.expandedIDs.insert(commitment.id)
                                filter = .all
                                select(calendar.startOfDay(for: commitment.createdAt))
                            } label: {
                                leftoverRow(commitment)
                            }
                            .buttonStyle(.plain)
                            if index < others.count - 1 {
                                Divider().opacity(0.45).padding(.leading, 32)
                            }
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
                }
            }
        }
    }

    private func leftoverRow(_ commitment: Commitment) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Theme.accent)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.title(for: commitment))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(leftoverSubline(commitment))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func leftoverSubline(_ commitment: Commitment) -> String {
        let day = shortDayText(commitment.createdAt)
        if let due = commitment.due {
            return "\(day)记下 · 截止 \(DueText.relative(due))"
        }
        return "\(day)记下 · 没定时间"
    }

    // MARK: - 版本号

    private var versionFooter: some View {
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
        if store.isSyncing(commitment.id) {
            list.append(("正在同步", Theme.pending))
        }
        switch commitment.status {
        case .done: list.append(("已完成", .green))
        case .needsConfirmation, .dropped, .superseded: break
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

            HStack(spacing: 3) {
                ForEach(0..<min(utterances.count, 4), id: \.self) { _ in
                    Circle().fill(Theme.accent.opacity(0.35)).frame(width: 4, height: 4)
                }
                Text("\(utterances.count) 句原话")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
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
