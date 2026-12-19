import SwiftUI

/// 连续日期密度条（周视图）：7 天横排，用柱高与数量直观体现哪几天话题更多。
/// 只采用当前有效快照的话题数量；待整理/失败/过期/空日不制造虚假的 0。
struct WeekDensityStrip: View {
    let weekDays: [TopicDayDensity]
    let selected: Date
    let calendar: Calendar
    /// 相邻周（上一周/下一周）的密度：分页滑动时实时显示前后周，松手吸附后成为当前周。
    let density: (Date) -> TopicDayDensity
    let onSelect: (Date) -> Void
    let onPreviousWeek: () -> Void
    let onNextWeek: () -> Void
    let onOpenMonth: () -> Void

    /// 0 = 上一周，1 = 当前周，2 = 下一周；日期切周后同步回到中间页，视觉上停在刚滑出的那一周。
    @State private var page = 1

    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]
    /// 一周日期行固定高度（周几、日期、柱形、计数与内外边距之和）。
    private let weekRowHeight: CGFloat = 120

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onOpenMonth) {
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

                Button(action: onPreviousWeek) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 30, height: 28)
                        .background(Theme.card.opacity(0.85), in: Circle())
                        .foregroundStyle(Theme.ink.opacity(0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("上一周")

                Button(action: onNextWeek) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 30, height: 28)
                        .background(Theme.card.opacity(0.85), in: Circle())
                        .foregroundStyle(Theme.ink.opacity(0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下一周")
            }

            // 跟手分页：拖动时上一周/下一周的日期与柱形实时滑入，松手吸附到整周，不再一滑就整块跳变。
            TabView(selection: $page) {
                ForEach(0..<3, id: \.self) { index in
                    weekRow(for: index)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: weekRowHeight)
            .background(Color.clear)
            .onChange(of: page) { _, newValue in
                guard newValue != 1 else { return }
                // 先无动画回到中间页，再切换选中周：新数据推入后中间页正好是用户刚滑到的那一周，无回弹闪烁。
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { page = 1 }
                if newValue == 0 {
                    onPreviousWeek()
                } else {
                    onNextWeek()
                }
            }
        }
        // 长按日期条展开月视图。
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    onOpenMonth()
                }
        )
    }

    /// 第 index 页对应的整周密度：中间页用当前周，两侧按 ±7 天取密度。
    private func pageDays(_ index: Int) -> [TopicDayDensity] {
        guard index != 1 else { return weekDays }
        let offset = (index - 1) * 7
        return weekDays.map { item in
            guard let shifted = calendar.date(byAdding: .day, value: offset, to: item.day) else { return item }
            return density(calendar.startOfDay(for: shifted))
        }
    }

    private func weekRow(for index: Int) -> some View {
        let days = pageDays(index)
        return HStack(spacing: 4) {
            ForEach(Array(days.enumerated()), id: \.element.id) { column, item in
                dayColumn(item, weekday: weekdayNames[min(column, 6)])
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.ink.opacity(0.05), lineWidth: 1)
        )
    }

    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter.string(from: selected)
    }

    private func dayColumn(_ item: TopicDayDensity, weekday: String) -> some View {
        let isSelected = calendar.isDate(item.day, inSameDayAs: selected)
        let isToday = calendar.isDateInToday(item.day)
        // review R13：未来日期用虚线边框与降权文字区分，不与历史空日混淆。
        let isFuture = calendar.startOfDay(for: item.day) > calendar.startOfDay(for: Date())
        return Button {
            onSelect(item.day)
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
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
