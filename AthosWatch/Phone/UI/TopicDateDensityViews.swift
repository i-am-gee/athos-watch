import SwiftUI

/// 连续日期密度条：横向无限滚动的按天日期列（周一…周日不再整块翻页），
/// 保留星期、日期、柱形密度与计数状态。
///
/// 交互约定：
/// - 拖动时日期逐列跟手移动，停稳后吸附到最近一天（`.viewAligned`）；
/// - 滚动经过的日期只更新预览高亮与月标题，不作为选日提交；
/// - 停稳后（约 0.26 秒无新位置）才提交一次 `onSelect`，避免拖动中途停播/收起/
///   瀑布流跳动；
/// - 点选日期、左右箭头（前一天/后一天）、月历选择会立即提交并滚动居中；
/// - 长按 0.45 秒展开月视图。
struct DayDensityStrip: View {
    let selected: Date
    let calendar: Calendar
    let density: (Date) -> TopicDayDensity
    let onSelect: (Date) -> Void
    let onOpenMonth: () -> Void

    @State private var window = TopicDayWindow(days: [])
    @State private var scrolledDay: Date?
    @State private var previewDay: Date
    @State private var initialised = false
    @State private var commitTask: Task<Void, Never>?
    /// 用户手势驱动的滚动（含松手后的减速阶段）：只有它为真时，位置变化才会在停稳后提交选日。
    @State private var userScrolling = false
    @State private var isDragging = false
    @State private var pendingCommitDay: Date?

    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]
    private let columnWidth: CGFloat = 50
    private let stripHeight: CGFloat = 112

    init(
        selected: Date,
        calendar: Calendar,
        density: @escaping (Date) -> TopicDayDensity,
        onSelect: @escaping (Date) -> Void,
        onOpenMonth: @escaping () -> Void
    ) {
        self.selected = selected
        self.calendar = calendar
        self.density = density
        self.onSelect = onSelect
        self.onOpenMonth = onOpenMonth
        _previewDay = State(initialValue: calendar.startOfDay(for: selected))
    }

    var body: some View {
        VStack(spacing: 8) {
            header

            GeometryReader { geo in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(window.days, id: \.self) { day in
                            dayColumn(density(day), weekday: weekdayName(for: day))
                                .frame(width: columnWidth)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, max(0, (geo.size.width - columnWidth) / 2), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $scrolledDay, anchor: .center)
                .scrollClipDisabled(false)
            }
            .frame(height: stripHeight)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.ink.opacity(0.05), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        // 长按日期条展开月视图；允许轻微位移，拖动滚动时自动取消。长按打开月历时放弃未提交的候选日。
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45, maximumDistance: 14)
                .onEnded { _ in
                    cancelPendingCommit()
                    isDragging = false
                    userScrolling = false
                    onOpenMonth()
                }
        )
        // 只有真实拖动才进入「用户滚动」状态：程序定位（初始化、月历、箭头、同步）不触发提交。
        .simultaneousGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .local)
                .onChanged { _ in
                    if !isDragging {
                        isDragging = true
                        userScrolling = true
                    }
                    commitTask?.cancel()
                }
                .onEnded { _ in
                    isDragging = false
                    // 手势已被长按/月历/外部定位取消时，不再重建候选
                    guard userScrolling else { return }
                    // 松手后可能还有减速滚动，等位置不再变化再提交
                    if let target = pendingCommitDay {
                        scheduleCommit(target)
                    } else if let current = scrolledDay {
                        let day = calendar.startOfDay(for: current)
                        pendingCommitDay = day
                        scheduleCommit(day)
                    }
                }
        )
        .onAppear { initialiseIfNeeded() }
        .onChange(of: selected) { _, newValue in
            syncSelection(newValue)
        }
        .onChange(of: scrolledDay) { _, newValue in
            guard let newValue else { return }
            let day = calendar.startOfDay(for: newValue)
            previewDay = day
            extendWindowIfNeeded(around: day)
            guard userScrolling else {
                // 程序定位或提交后的回调：只同步视觉，不产生新的提交
                pendingCommitDay = nil
                commitTask?.cancel()
                return
            }
            pendingCommitDay = day
            if !isDragging {
                // 减速阶段的每次位置变化都顺延提交计时
                scheduleCommit(day)
            }
        }
        .onDisappear {
            cancelPendingCommit()
            isDragging = false
            userScrolling = false
        }
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                cancelPendingCommit()
                isDragging = false
                userScrolling = false
                onOpenMonth()
            } label: {
                HStack(spacing: 4) {
                    Text(monthTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Image(systemName: "calendar")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.card.opacity(0.85), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(monthTitle)，打开月历查看每天话题数量")

            Spacer(minLength: 0)

            Button { step(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .background(Theme.card.opacity(0.85), in: Circle())
                    .foregroundStyle(Theme.ink.opacity(0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("前一天")

            Button { step(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .background(Theme.card.opacity(0.85), in: Circle())
                    .foregroundStyle(Theme.ink.opacity(0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("后一天")
        }
    }

    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter.string(from: previewDay)
    }

    // MARK: - 状态同步

    private func initialiseIfNeeded() {
        guard !initialised else { return }
        initialised = true
        let anchor = calendar.startOfDay(for: selected)
        window = TopicDayWindow.initial(center: anchor, calendar: calendar)
        previewDay = anchor
        cancelPendingCommit()
        Task { @MainActor in
            await Task.yield()
            guard !userScrolling, !isDragging else { return }
            scrolledDay = anchor
        }
    }

    /// 外部改变选中日（月历、箭头、瀑布流标题、路由等）：窗口不覆盖时重建，并居中到目标日。
    private func syncSelection(_ newValue: Date) {
        let target = calendar.startOfDay(for: newValue)
        previewDay = target
        cancelPendingCommit()
        userScrolling = false
        guard initialised else { return }
        if !window.covers(target, calendar: calendar) {
            window = TopicDayWindow.initial(center: target, calendar: calendar)
            Task { @MainActor in
                await Task.yield()
                guard !userScrolling, !isDragging else { return }
                scrolledDay = target
            }
            return
        }
        if let scrolledDay, calendar.isDate(scrolledDay, inSameDayAs: target) { return }
        scrolledDay = target
    }

    private func extendWindowIfNeeded(around day: Date) {
        guard let extended = window.extended(near: day, calendar: calendar) else { return }
        let trimmed = extended.trimmed(around: day, calendar: calendar) ?? extended
        if trimmed != window {
            window = trimmed
        }
    }

    private func cancelPendingCommit() {
        commitTask?.cancel()
        commitTask = nil
        pendingCommitDay = nil
    }

    /// 用户手势停稳后提交一次选日：拖动中不提交，松手且位置不再变化达到静置阈值才提交；
    /// 每次位置变化都会取消并重排，拖回原处则不提交。
    private func scheduleCommit(_ day: Date) {
        commitTask?.cancel()
        let target = calendar.startOfDay(for: day)
        commitTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            guard !isDragging, userScrolling else { return }
            guard let current = scrolledDay.map({ calendar.startOfDay(for: $0) }),
                  calendar.isDate(current, inSameDayAs: target) else { return }
            defer {
                userScrolling = false
                pendingCommitDay = nil
            }
            guard !calendar.isDate(target, inSameDayAs: selected) else { return }
            previewDay = target
            onSelect(target)
        }
    }

    private func step(_ delta: Int) {
        guard let target = calendar.date(byAdding: .day, value: delta, to: calendar.startOfDay(for: selected)) else { return }
        cancelPendingCommit()
        isDragging = false
        userScrolling = false
        onSelect(calendar.startOfDay(for: target))
    }

    private func weekdayName(for day: Date) -> String {
        let index = (calendar.component(.weekday, from: day) - 2 + 7) % 7
        return weekdayNames[min(index, 6)]
    }

    // MARK: - 单日列

    private func dayColumn(_ item: TopicDayDensity, weekday: String) -> some View {
        let isSelected = calendar.isDate(item.day, inSameDayAs: previewDay)
        let isToday = calendar.isDateInToday(item.day)
        // review R13：未来日期用虚线边框与降权文字区分，不与历史空日混淆。
        let isFuture = calendar.startOfDay(for: item.day) > calendar.startOfDay(for: Date())
        return Button {
            previewDay = calendar.startOfDay(for: item.day)
            commitTask?.cancel()
            onSelect(calendar.startOfDay(for: item.day))
        } label: {
            VStack(spacing: 3) {
                Text(weekday)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? Theme.accent : .secondary)

                Text("\(calendar.component(.day, from: item.day))")
                    .font(.system(size: 14, weight: isSelected ? .bold : .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Theme.accent : (isFuture ? Theme.ink.opacity(0.42) : Theme.ink))
                    .frame(width: 26, height: 20)

                ZStack(alignment: .bottom) {
                    Capsule()
                        .fill(Theme.ink.opacity(0.06))
                        .frame(width: 12, height: 34)
                    if item.level > 0 {
                        Capsule()
                            .fill(barColor(item))
                            .frame(width: 12, height: barHeight(item.level))
                    } else if item.state == .organizing {
                        Circle()
                            .fill(Theme.pending.opacity(0.8))
                            .frame(width: 6, height: 6)
                            .padding(.bottom, 3)
                    } else if item.state == .failed || item.state == .stale {
                        Image(systemName: "exclamationmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.pending)
                            .padding(.bottom, 8)
                    }
                }
                .frame(height: 34)

                Text(countLabel(item))
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isFuture ? Color(.tertiaryLabel)
                        : (item.isKnownCount ? (isSelected ? Theme.accent : Color.secondary) : Color(.tertiaryLabel)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(height: 13)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 2)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Theme.accent.opacity(0.10) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? Theme.accent.opacity(0.7)
                            : (isToday ? Theme.accent.opacity(0.28)
                                : (isFuture ? Theme.ink.opacity(0.18) : Color.clear)),
                        style: StrokeStyle(lineWidth: isSelected ? 1.5 : 1,
                                           dash: isFuture && !isSelected ? [3, 2] : [])
                    )
            )
            .opacity(isFuture && !isSelected ? 0.72 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText(item))
        .accessibilityAddTraits(calendar.isDate(item.day, inSameDayAs: selected) ? .isSelected : [])
    }

    private func barHeight(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 8
        case 2: return 14
        case 3: return 20
        case 4: return 27
        default: return 34
        }
    }

    private func barColor(_ item: TopicDayDensity) -> Color {
        switch item.level {
        case 1: return Theme.bar.opacity(0.36)
        case 2: return Theme.bar.opacity(0.52)
        case 3: return Theme.bar.opacity(0.70)
        case 4: return Theme.bar.opacity(0.86)
        default: return Theme.bar
        }
    }

    private func countLabel(_ item: TopicDayDensity) -> String {
        switch item.state {
        case .empty: return "—"
        case .organizing: return "整理"
        case .failed: return "失败"
        case .stale: return "过期"
        case .ready, .partial: return item.countText
        }
    }

    private func accessibilityText(_ item: TopicDayDensity) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        let date = formatter.string(from: item.day)
        let futurePrefix = calendar.startOfDay(for: item.day) > calendar.startOfDay(for: Date()) ? "未来日期，" : ""
        switch item.state {
        case .empty: return "\(futurePrefix)\(date)，没有话题记录"
        case .organizing: return "\(futurePrefix)\(date)，正在整理话题"
        case .failed: return "\(futurePrefix)\(date)，整理失败"
        case .stale: return "\(futurePrefix)\(date)，话题已过期"
        case .ready: return "\(futurePrefix)\(date)，\(item.countText) 个话题"
        case .partial: return "\(futurePrefix)\(date)，\(item.countText) 个话题，部分转写"
        }
    }
}

/// 月历热力弹层：按周一开始的月网格展示每天话题数量强度，点选日期即定位。
struct MonthDensitySheet: View {
    @Environment(\.dismiss) private var dismiss

    let initialSelected: Date
    let calendar: Calendar
    let density: (Date) -> TopicDayDensity
    let onSelect: (Date) -> Void

    @State private var monthAnchor: Date

    init(
        initialSelected: Date,
        calendar: Calendar,
        density: @escaping (Date) -> TopicDayDensity,
        onSelect: @escaping (Date) -> Void
    ) {
        self.initialSelected = initialSelected
        self.calendar = calendar
        self.density = density
        self.onSelect = onSelect
        _monthAnchor = State(initialValue: MonthDensitySheet.monthStart(for: initialSelected, calendar: calendar))
    }

    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]

    private var days: [Date] {
        guard let range = calendar.range(of: .day, in: .month, for: monthAnchor) else { return [] }
        return range.compactMap { day in
            calendar.date(byAdding: .day, value: day - 1, to: monthAnchor).map { calendar.startOfDay(for: $0) }
        }
    }

    private var leadingBlanks: Int {
        let weekday = calendar.component(.weekday, from: monthAnchor)
        return (weekday - 2 + 7) % 7
    }

    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter.string(from: monthAnchor)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Button {
                        shiftMonth(-1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 34, height: 32)
                            .background(Theme.card, in: Circle())
                            .foregroundStyle(Theme.ink)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("上个月")

                    Spacer()
                    Text(monthTitle)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Spacer()

                    Button {
                        shiftMonth(1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 34, height: 32)
                            .background(Theme.card, in: Circle())
                            .foregroundStyle(Theme.ink)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("下个月")
                }

                HStack(spacing: 0) {
                    ForEach(weekdayNames, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }

                let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(0..<leadingBlanks, id: \.self) { _ in
                        Color.clear.frame(height: 52)
                    }
                    ForEach(days, id: \.self) { day in
                        monthCell(day)
                    }
                }

                legend

                Button {
                    let today = calendar.startOfDay(for: Date())
                    monthAnchor = MonthDensitySheet.monthStart(for: today, calendar: calendar)
                    onSelect(today)
                    dismiss()
                } label: {
                    Text("回到今天")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Theme.ink)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("回到今天")

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .background(Theme.page.ignoresSafeArea())
            // 月视图同样支持左右滑动切换上个月/下个月。
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > abs(dy), abs(dx) >= 44 else { return }
                        shiftMonth(dx < 0 ? 1 : -1)
                    }
            )
            .navigationTitle("话题日历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                monthAnchor = MonthDensitySheet.monthStart(for: initialSelected, calendar: calendar)
            }
        }
    }

    private func monthCell(_ day: Date) -> some View {
        let item = density(day)
        let isSelected = calendar.isDate(day, inSameDayAs: initialSelected)
        let isToday = calendar.isDateInToday(day)
        let isFuture = calendar.startOfDay(for: day) > calendar.startOfDay(for: Date())
        return Button {
            onSelect(day)
            dismiss()
        } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(item.level >= 4 && !isFuture ? Color.white
                        : (isFuture ? Theme.ink.opacity(0.42) : Theme.ink))
                Text(cellLabel(item))
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(item.level >= 4 ? Color.white.opacity(0.9) : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(heatColor(item, isSelected: isSelected))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Theme.accent
                            : (isToday ? Theme.accent.opacity(0.45)
                                : (isFuture ? Theme.ink.opacity(0.22) : Color.clear)),
                        style: StrokeStyle(lineWidth: isSelected ? 2 : 1,
                                           dash: isFuture && !isSelected ? [3, 2] : [])
                    )
            )
            .opacity(isFuture && !isSelected ? 0.68 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(cellAccessibility(item))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func cellLabel(_ item: TopicDayDensity) -> String {
        switch item.state {
        case .empty: return ""
        case .organizing: return "…"
        case .failed: return "!"
        case .stale: return "旧"
        case .ready, .partial: return item.countText
        }
    }

    private func cellAccessibility(_ item: TopicDayDensity) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        let date = formatter.string(from: item.day)
        let futurePrefix = calendar.startOfDay(for: item.day) > calendar.startOfDay(for: Date()) ? "未来日期，" : ""
        switch item.state {
        case .empty: return "\(futurePrefix)\(date)，没有话题记录"
        case .organizing: return "\(futurePrefix)\(date)，正在整理"
        case .failed: return "\(futurePrefix)\(date)，整理失败"
        case .stale: return "\(futurePrefix)\(date)，话题已过期"
        case .ready, .partial: return "\(futurePrefix)\(date)，\(item.countText) 个话题"
        }
    }

    private func heatColor(_ item: TopicDayDensity, isSelected: Bool) -> Color {
        switch item.level {
        case 0:
            if item.state == .empty { return Theme.card.opacity(isSelected ? 0.9 : 0.55) }
            return Theme.pending.opacity(0.12)
        case 1: return Theme.bar.opacity(0.16)
        case 2: return Theme.bar.opacity(0.30)
        case 3: return Theme.bar.opacity(0.48)
        case 4: return Theme.bar.opacity(0.68)
        default: return Theme.bar.opacity(0.88)
        }
    }

    private var legend: some View {
        HStack(spacing: 6) {
            Text("少")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            ForEach(1...5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Theme.bar.opacity([0.16, 0.30, 0.48, 0.68, 0.88][level - 1]))
                    .frame(width: 16, height: 10)
            }
            Text("多")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text("颜色按当天话题数量分级")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private func shiftMonth(_ delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: monthAnchor) {
            monthAnchor = MonthDensitySheet.monthStart(for: next, calendar: calendar)
        }
    }

    private static func monthStart(for date: Date, calendar: Calendar) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: comps).map { calendar.startOfDay(for: $0) } ?? calendar.startOfDay(for: date)
    }
}
