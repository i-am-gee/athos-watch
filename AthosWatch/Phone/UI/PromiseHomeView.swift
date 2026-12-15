import AVFoundation
import SwiftUI

/// 首页：我答应了什么——按天看的时间线（v2.2.5，按参考稿重做）。
///
/// 以前是一张按紧急度排的清单；现在是一天一页：
/// 顶部大号日期 + 一周小日历 + 当天每小时的录音活动柱，
/// 下面依次是当天的录音和当天记下的承诺卡片。默认停在今天。
///
/// 跨天还没结束的承诺收在「还没结束」里，点一下跳回它被说下的那天，
/// 这样默认只看今天也不会把前几天待确认 / 进行中的事藏起来。
struct PromiseHomeView: View {

    @EnvironmentObject private var store: PromiseStore
    @ObservedObject private var link = PhoneLink.shared
    @ObservedObject private var library = AudioLibrary.shared

    @State private var selected: Date = Calendar.current.startOfDay(for: Date())
    @State private var detail: AudioLibrary.Item?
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
            VStack(alignment: .leading, spacing: 20) {
                // 连接状态只是一行小字；演示模式不接蓝牙，不显示。
                if !store.isDemoMode {
                    LinkPill(link: link)
                        .padding(.top, 2)
                }
                header
                weekStrip
                activityChart
                recordingsSection
                eventsSection
                if isToday {
                    leftoverSection
                }
                versionFooter
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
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
            // 验收用：模拟器没有滚动接口，加 -scrollToEvents 直接滚到承诺卡片再截图。
            if ProcessInfo.processInfo.arguments.contains("-scrollToEvents") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    withAnimation(nil) { proxy.scrollTo("events", anchor: .top) }
                }
            }
            #endif
        }
        }
        .sheet(item: $detail) { item in
            AudioDetailSheet(item: item, library: library)
                .presentationDetents([.medium, .large])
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

    // MARK: - 日期

    private var isToday: Bool { calendar.isDateInToday(selected) }

    private var shortDay: String {
        let parts = calendar.dateComponents([.month, .day], from: selected)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(String(calendar.component(.day, from: selected)))
                .font(.system(size: 68, weight: .medium, design: .serif))
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
                .fixedSize()

            VStack(alignment: .leading, spacing: 3) {
                Text(weekdayText(selected))
                    .font(.system(size: 22, weight: .semibold))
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
                Text("今天")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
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
        let recordings = recordings(on: selected).count
        let promises = Timeline.commitments(on: selected, from: store.ledger.commitments, calendar: calendar).count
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

    // MARK: - 一周小日历

    private var weekStrip: some View {
        let days = Timeline.weekDays(containing: selected, calendar: calendar)
        return HStack(spacing: 2) {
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 44)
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
                Text(weekdayInitial(day))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isSelected ? Theme.accent : .secondary)
                Text(String(calendar.component(.day, from: day)))
                    .font(.system(size: 15, weight: isSelected ? .semibold : .regular, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white : (isFuture ? Color.secondary : Theme.ink))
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

    private func weekdayInitial(_ day: Date) -> String {
        let names = ["日", "一", "二", "三", "四", "五", "六"]
        let weekday = calendar.component(.weekday, from: day)
        return names[((weekday - 1) % 7 + 7) % 7]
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
        if !recordings(on: day).isEmpty { return true }
        return !Timeline.commitments(on: day, from: store.ledger.commitments, calendar: calendar).isEmpty
    }

    // MARK: - 每小时录音活动

    private var activitySpans: [Timeline.Span] {
        if store.isDemoMode {
            return store.demoRecordings.map { Timeline.Span(start: $0.startedAt, seconds: $0.duration) }
        }
        return library.items.map { Timeline.Span(start: $0.startedAt, seconds: $0.duration) }
    }

    private var activityChart: some View {
        let buckets = Timeline.hourlySeconds(spans: activitySpans, on: selected, calendar: calendar)
        let total = buckets.reduce(0, +)
        let peak = buckets.max() ?? 0
        let count = recordings(on: selected).count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("录音活动")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.72))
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
            .frame(height: 46, alignment: .bottom)

            hourTicks
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shortDay)录音活动：\(total > 0 ? "\(count) 段，共 \(durationText(total))" : "没有录音")")
    }

    private func activityBar(seconds: Double, peak: Double) -> some View {
        let stub: CGFloat = 3
        let maxHeight: CGFloat = 46
        let height: CGFloat = seconds > 0 && peak > 0
            ? stub + CGFloat(seconds / peak) * (maxHeight - stub)
            : stub
        return Capsule()
            .fill(seconds > 0 ? Theme.bar : Theme.bar.opacity(0.22))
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

    // MARK: - 一天的录音

    private struct RecordingRow: Identifiable {
        let id: String
        let startedAt: Date
        let duration: Double
        let title: String
        let status: String
        /// 真机上的录音条目；演示数据没有音频文件，为 nil
        let item: AudioLibrary.Item?
    }

    private func recordings(on day: Date) -> [RecordingRow] {
        if store.isDemoMode {
            return store.demoRecordings
                .filter { calendar.isDate($0.startedAt, inSameDayAs: day) }
                .sorted { $0.startedAt < $1.startedAt }
                .map {
                    RecordingRow(
                        id: $0.id,
                        startedAt: $0.startedAt,
                        duration: $0.duration,
                        title: $0.title,
                        status: "已转写",
                        item: nil
                    )
                }
        }
        return library.items(on: day).map { item in
            let firstLine = item.text
                .split(whereSeparator: { $0.isNewline })
                .first
                .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            let title: String
            switch item.status {
            case .transcribed: title = firstLine.isEmpty ? "已转写的录音" : firstLine
            case .pending: title = "待转写的录音"
            case .failed: title = "转写失败的录音"
            }
            return RecordingRow(
                id: item.id,
                startedAt: item.startedAt,
                duration: item.duration,
                title: title,
                status: item.status.label,
                item: item
            )
        }
    }

    private var recordingsSection: some View {
        let rows = recordings(on: selected)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(isToday ? "今天的录音" : "\(shortDay)的录音")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if !rows.isEmpty {
                    Text("\(rows.count) 段")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            if rows.isEmpty {
                Text("这一天还没有收到手表录音。\n手表每录满 10 分钟会切一段传过来。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .padding(.top, 2)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        recordingRow(row)
                        if index < rows.count - 1 {
                            Divider().opacity(0.45).padding(.leading, 46)
                        }
                    }
                }
            }
        }
    }

    private func recordingRow(_ row: RecordingRow) -> some View {
        Button {
            if let item = row.item {
                detail = item
            } else {
                hint = "演示数据只有文字。真机上点开会播放这段录音，并显示转写全文。"
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.bar.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "waveform")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.bar)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(recordingSubline(row))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func recordingSubline(_ row: RecordingRow) -> String {
        let range = Timeline.rangeLabel(
            from: row.startedAt,
            to: row.startedAt.addingTimeInterval(max(row.duration, 0)),
            calendar: calendar
        )
        return "\(range) · \(durationText(row.duration)) · \(row.status)"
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

    // MARK: - 当天记下的承诺

    private var eventsSection: some View {
        let items = Timeline.commitments(on: selected, from: store.ledger.commitments, calendar: calendar)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(isToday ? "今天的承诺" : "\(shortDay)的承诺")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if !items.isEmpty {
                    Text("\(items.count) 条 · 按说话时间")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            if items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("这一天没有记到承诺")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    Text("录音传过来、转写成文字并识别出承诺后，会按说话时间排在这里。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else {
                ForEach(items) { commitment in
                    PromiseCard(commitment: commitment)
                }
            }
        }
        .id("events")
    }

    // MARK: - 还没结束（其他日子记下的）

    private var leftoverSection: some View {
        let others = (store.pending + store.mine)
            .filter { !calendar.isDate($0.createdAt, inSameDayAs: selected) }
        return Group {
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("还没结束")
                            .font(.system(size: 17, weight: .semibold))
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
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
    }

    private func leftoverRow(_ commitment: Commitment) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(commitment.status == .needsConfirmation ? Theme.pending : Theme.accent)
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func leftoverSubline(_ commitment: Commitment) -> String {
        let day = shortDayText(commitment.createdAt)
        switch commitment.status {
        case .needsConfirmation:
            return "\(day)记下 · 待你确认"
        default:
            if let due = commitment.due {
                return "\(day)记下 · 截止 \(DueText.relative(due))"
            }
            return "\(day)记下 · 没定时间"
        }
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

// MARK: - 承诺卡片

/// 时间线里的一张承诺卡片：像参考稿的事件卡，顶部是说话时间小字，
/// 中间是标题、原话摘录和截止信息，点一下展开原话时间线。
struct PromiseCard: View {
    let commitment: Commitment

    @EnvironmentObject private var store: PromiseStore
    @State private var showAudioHint = false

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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            timeRow
            VStack(alignment: .leading, spacing: 6) {
                titleText
                if let excerpt {
                    Text(excerpt)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                metaRow
            }
            if isExpanded {
                utteranceTimeline
            }
            actionRow
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {
            withAnimation(.snappy(duration: 0.22)) {
                store.toggleExpanded(commitment.id)
            }
        }
        .alert("这段原话没有音频文件", isPresented: $showAudioHint) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("演示数据只有文本。真机上这段会播放手表当时录下的那句话，并高亮它前后的上下文。")
        }
    }

    private var timeRange: String {
        if let first = utterances.first {
            let last = utterances.last ?? first
            return Timeline.rangeLabel(
                from: first.recordedAt,
                to: last.recordedAt.addingTimeInterval(max(last.duration, 0)),
                calendar: calendar
            )
        }
        return Timeline.rangeLabel(from: commitment.createdAt, to: commitment.createdAt, calendar: calendar)
    }

    private var timeRow: some View {
        HStack(spacing: 6) {
            Text(timeRange)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer(minLength: 4)

            if commitment.status == .done {
                Badge(text: "已完成", color: .green)
            } else if commitment.status == .dropped {
                Badge(text: "已放弃", color: Theme.done)
            } else if commitment.status == .superseded {
                Badge(text: "已被取代", color: Theme.done)
            }
            if commitment.wasRescheduled {
                Badge(text: "改期 \(commitment.rescheduleCount)", color: Theme.rescheduled)
            }
            if !commitment.promisor.isMe {
                Badge(text: "对方提的", color: Theme.done)
            }
            if let state = store.reminderState[commitment.id] {
                Badge(text: state, color: state.contains("已写入") ? .green : .red)
            }
        }
    }

    private var titleText: some View {
        Text(store.title(for: commitment))
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(isClosed ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(Theme.ink))
            .strikethrough(commitment.status == .done)
            .lineLimit(isExpanded ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 卡片正文摘录：挑第一句和标题不同的原话。标题本身就是原话（短句、对方提的）时不重复。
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
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("给 \(promisee)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 3) {
                ForEach(0..<min(commitment.revisions.count, 4), id: \.self) { _ in
                    Circle().fill(Theme.accent.opacity(0.35)).frame(width: 4, height: 4)
                }
                Text("\(commitment.revisions.count) 句原话")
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
                                showAudioHint = true
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 17))
                                    .foregroundStyle(Theme.accent.opacity(0.85))
                            }
                            .buttonStyle(.plain)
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
        case .needsConfirmation:
            HStack(spacing: 10) {
                Button {
                    store.dismiss(commitment)
                } label: {
                    Text("不是承诺")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Button {
                    store.confirm(commitment)
                } label: {
                    outlinedLabel("确认承诺", systemImage: "checkmark", tint: Theme.accent)
                }
                .buttonStyle(.plain)
            }
        case .active:
            HStack {
                Spacer(minLength: 4)
                Button {
                    store.complete(commitment)
                } label: {
                    outlinedLabel("标记完成", systemImage: "checkmark.circle", tint: Theme.ink.opacity(0.82))
                }
                .buttonStyle(.plain)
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
