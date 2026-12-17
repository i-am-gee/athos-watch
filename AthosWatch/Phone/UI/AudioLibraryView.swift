import AVFoundation
import SwiftUI

/// 录音页：同步状态 + 按日期回放 + 事项提醒。
///
/// 这一页存在的理由很具体：音频从手表过来以后落在 `Documents/Inbox`，
/// 此前它完全不可见——用户没法确认「到底传过来了没有」，也没法回听。
/// 现在它是一张能点能听的日历。
struct AudioLibraryView: View {

    @ObservedObject private var library = AudioLibrary.shared
    @ObservedObject private var link = PhoneLink.shared
    @EnvironmentObject private var store: PromiseStore

    @State private var month = Calendar.current.startOfDay(for: Date())
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var detail: AudioLibrary.Item?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        return calendar
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    // 先答「能不能连上」，再答「传过来多少」——
                    // 没连上的时候，下面那张卡的数字全都不动，会让人误以为卡住了。
                    LinkStatusCard(link: link)
                    // 后台正在传的段必须看得见：这是用户打开这一页最想问的问题。
                    TransferProgressCard(
                        link: link,
                        watchPending: store.watchPendingSegments
                    )
                    SyncStatusCard(
                        library: library,
                        watchPending: store.watchPendingSegments
                    )
                    MonthCalendar(
                        month: $month,
                        selected: $selected,
                        marked: library.markedDays,
                        calendar: calendar
                    )
                    daySection

                    Text("Athos \(AppVersion.display)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                        .accessibilityLabel("Athos 版本 \(AppVersion.current)")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                // 浮起的 TabBar 会盖住最后一行，而且底栏是半透明的，
                // 不给这一截留白，最后一条录音看上去就像被裁掉了。
                .padding(.bottom, 72)
            }
            .background(Theme.page)
            .navigationTitle("录音")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        library.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .sheet(item: $detail) { item in
                // 用当前库里的版本而不是弹窗时的值拷贝：补转/重转保存后，
                // 详情里的「完整转写」和缺口提示要立刻跟着刷新。
                AudioDetailSheet(
                    item: library.items.first { $0.id == item.id } ?? item,
                    library: library
                )
                .presentationDetents([.medium, .large])
            }
            .onAppear {
                library.reload()
                #if DEBUG
                // 验收用：模拟器没有点击接口，直接打开一条有文本的详情，
                // 否则「播放 + 写提醒」这一屏拍不到，等于没验。
                // 延迟一拍再弹，onAppear 当场设 sheet 会被导航转场吃掉。
                if ProcessInfo.processInfo.arguments.contains("-openFirstAudio"), detail == nil {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        detail = library.items.first { $0.status == .transcribed }
                            ?? library.items.first
                    }
                }
                #endif
            }
        }
    }

    private var daySection: some View {
        let list = library.items(on: selected)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(dayTitle)
                    .font(.system(size: 15, weight: .medium))
                Spacer()
                if !list.isEmpty {
                    Text("\(list.count) 段 · \(Self.durationText(list.reduce(0) { $0 + $1.duration }))")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            if list.isEmpty {
                Text(emptyDayHint)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 18)
                    .padding(.horizontal, 14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 8) {
                    ForEach(list) { item in
                        Button {
                            detail = item
                        } label: {
                            AudioRow(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var dayTitle: String {
        if calendar.isDateInToday(selected) { return "今天" }
        if calendar.isDateInYesterday(selected) { return "昨天" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 EEEE"
        return formatter.string(from: selected)
    }

    private var emptyDayHint: String {
        let pending = library.pendingCount
        if !library.items.isEmpty && pending > 0 {
            return "这一天没有录音。还有 \(pending) 段在等转写。"
        }
        return "这一天没有录音。"
    }

    static func durationText(_ seconds: Double) -> String {
        if seconds < 60 { return String(format: "%.0f 秒", seconds) }
        let minutes = Int(seconds) / 60
        let rest = Int(seconds) % 60
        return rest == 0 ? "\(minutes) 分" : "\(minutes) 分 \(rest) 秒"
    }
}

// MARK: - 同步状态

/// 「手表正把音频传过来」的实时进度。
///
/// 为什么手机自己画不出这条进度条：`WCSession.transferFile` 只有发送方拿得到
/// `Progress`，接收方要等整份文件落盘才收到 `didReceive file:`。所以由手表把
/// `TransferStatus` 写进 applicationContext（系统只保留最新一份），手机激活时
/// 就能读到当前进度；`TimelineView` 每秒重新判断一次「这条进度还新鲜吗」，
/// 手表没声了超过 15 秒就自动收起，不会卡在 63%。
struct TransferProgressCard: View {

    @ObservedObject var link: PhoneLink
    let watchPending: Int?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(now: context.date)
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if let active = link.activeTransfer(at: now) {
            activeCard(active)
        } else if let queued = link.liveQueued(at: now) ?? watchPending, queued > 0 {
            queuedCard(queued)
        }
    }

    private func activeCard(_ active: TransferStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(active.phase == .sending ? "正在接收手表录音" : "等待蓝牙通道")
                    .font(.system(size: 15, weight: .medium))
                Spacer()
                if active.phase == .sending {
                    Text("\(Int((active.fraction * 100).rounded()))%")
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                }
            }

            if active.phase == .sending {
                ProgressView(value: max(0.02, min(1, active.fraction)))
                    .tint(Theme.accent)
            } else {
                ProgressView()
                    .tint(Theme.accent)
            }

            Text(activeDetail(active))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func queuedCard(_ queued: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView()
                .tint(Theme.pending)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("手表上还有 \(queued) 段等待传输")
                    .font(.system(size: 14, weight: .medium))
                Text("手表在后台录着，切片会排队等蓝牙通道空闲后自动传来，不用打开手表 App。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func activeDetail(_ status: TransferStatus) -> String {
        var parts: [String] = []
        parts.append(segmentLabel(status.segmentID))
        if status.totalBytes > 0 {
            let sent = Double(status.sentBytes) / 1024
            let total = Double(status.totalBytes) / 1024 / 1024
            parts.append(String(format: "已传 %.0f KB / %.1f MB", sent, total))
        }
        let others = status.queued - 1
        if others > 0 {
            parts.append("手表上还有 \(others) 段排队")
        }
        return parts.joined(separator: " · ")
    }

    private func segmentLabel(_ identifier: String?) -> String {
        guard let identifier, let date = SegmentStamp.date(from: identifier) else { return "录音段" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return "\(formatter.string(from: date)) 开始的那段"
    }
}

struct SyncStatusCard: View {

    @ObservedObject var library: AudioLibrary
    let watchPending: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("同步到手机")
                    .font(.system(size: 15, weight: .medium))
                Spacer()
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 0) {
                metric("\(library.items.count)", "段", Theme.accent)
                divider
                metric("\(library.transcribedCount)", "已转写", .green)
            if library.partialCount > 0 {
                divider
                metric("\(library.partialCount)", "部分", .orange)
            }
            divider
            metric("\(library.pendingCount)", "待转写", Theme.pending)
            if library.failedCount > 0 {
                    divider
                    metric("\(library.failedCount)", "失败", .red)
                }
            }

            Text(note)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // 保存失败（记录/失败原因/删除墓碑写盘失败）必须持续可见，不能只写日志（R10）。
            if let saveError = library.lastSaveError {
                Label("有状态未能保存：\(saveError)", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.15))
            .frame(width: 0.5, height: 26)
    }

    private func metric(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 19, weight: .medium, design: .rounded))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var summary: String {
        if library.items.isEmpty { return "还没有" }
        let mb = Double(library.totalBytes) / 1024 / 1024
        if mb < 1 {
            return String(format: "共 %.0f KB", Double(library.totalBytes) / 1024)
        }
        return String(format: "共 %.1f MB", mb)
    }

    private var note: String {
        if library.items.isEmpty {
            if let watchPending, watchPending > 0 {
                return "手表上还有 \(watchPending) 段在排队，连上后会自动传过来。"
            }
            return "手表每录满 10 分钟切一段传过来，到达后会出现在这里并自动转写。"
        }

        // 只写手机自己核实过的事实。以前这里会写「手表上已清空」——
        // 依据是账本快照里的 pendingSegments，而那份快照可能已经过时，
        // 说错比不说更糟。
        var parts: [String] = []
        parts.append("\(library.items.count) 段已安全存在这台手机上")
        if library.failedCount > 0 {
            parts.append("\(library.failedCount) 段没转出文字，点开能看到原因")
        }
        if library.partialCount > 0 {
            parts.append("\(library.partialCount) 段只转出部分内容，点开能看到缺口位置")
        }
        if let last = library.items.first?.startedAt {
            parts.append("最近一段录于 \(DueText.stamp(last))")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 月历

struct MonthCalendar: View {

    @Binding var month: Date
    @Binding var selected: Date
    let marked: Set<Date>
    let calendar: Calendar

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
            // 选到别的月份的日子时，把月份也跟过去，否则高亮在视野外
            if !calendar.isDate(start, equalTo: month, toGranularity: .month) {
                month = start
            }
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
    }

    private func foreground(isSelected: Bool, isToday: Bool) -> Color {
        if isSelected { return .white }
        return isToday ? Theme.accent : .primary
    }

    /// 当月所有格子，前面补空格对齐到周一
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

                HStack(spacing: 6) {
                    StatusBadge(status: item.status)
                    if let engine = AudioLibrary.engineLabel(item.engine) {
                        Text(engine)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private var clockText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: item.startedAt)
    }

    private var primaryText: String {
        if !item.text.isEmpty { return item.text }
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

    @StateObject private var playback = AudioPlayback()
    @Environment(\.dismiss) private var dismiss
    @State private var reminderNote: String?
    @State private var isWritingReminder = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerRow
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
            .onDisappear { playback.stop() }
        }
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(fullTimeText)
                .font(.system(size: 16, weight: .medium))
            HStack(spacing: 8) {
                StatusBadge(status: item.status)
                Text(AudioLibraryView.durationText(item.duration))
                Text(byteText)
                if let engine = AudioLibrary.engineLabel(item.engine) {
                    Text(engine)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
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

    private var transcriptBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                // 只有明确核对过完整（complete == true）的稿才叫「完整转写」；
                // 旧版记录没有 complete，显示「旧版未核对」，不能默认宣称完整（R07）。
                Text(item.complete == true && item.status == .transcribed
                     ? "完整转写"
                     : (item.status == .partial
                        ? "部分转写"
                        : (item.revision > 0 ? "转写内容" : "转写内容 · 旧版未核对")))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let engine = AudioLibrary.engineLabel(item.engine) {
                    // 旧版记录没有版本号（revision == 0），不要伪装成「第 1 版」
                    Text(item.revision > 0 ? "第 \(item.revision) 版 · \(engine)" : "旧版记录 · \(engine)")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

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
                        Text("识别出了文字，但没能用语音活动核对整段是否转全。原音已安全存在这台手机上，点下方「重新转写整段」再试一次。")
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
                        Text("原音已安全存在这台手机上。点下方「重新转写整段」会着重补这些区间。")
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
                Text(item.text)
                    .font(.system(size: 15))
                    .lineSpacing(5)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var actions: some View {
        VStack(spacing: 10) {
            // 待转写（自动转写关闭时留下的）、失败、已转写、部分转写都允许手动重转；
            // 已在队列里的重复点击由 PhoneLink 的 inFlight 拦住。
            Button {
                PhoneLink.shared.retranscribe(item.id)
                playback.stop()
                // 详情里的 item 是值拷贝，转写状态不会自己更新。
                // 关掉回到列表，用户能看到状态从「转写失败」变成「待转写」。
                dismiss()
            } label: {
                HStack {
                    Image(systemName: "arrow.clockwise")
                    Text(item.status == .transcribed || item.status == .partial ? "重新转写整段" : "重新转写")
                }
                .font(.system(size: 15, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.pending.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            Button {
                Task { await writeReminder() }
            } label: {
                HStack {
                    if isWritingReminder {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "bell.badge")
                    }
                    Text(isWritingReminder ? "正在写入…" : "写成提醒事项")
                }
                .font(.system(size: 15, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(isWritingReminder)

            if let reminderNote {
                Text(reminderNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(role: .destructive) {
                playback.stop()
                library.delete(item)
                dismiss()
            } label: {
                Text("删除这段录音")
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            Text("手机是这段音频的唯一副本——手表上的原件在同步成功后已经删除。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    private var byteText: String {
        let kb = Double(item.bytes) / 1024
        return kb < 1024 ? String(format: "%.0f KB", kb) : String(format: "%.1f MB", kb / 1024)
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 播放

/// 手机端回放。手表那份原件已经删了，所以用的是 Inbox 里的副本。
@MainActor
final class AudioPlayback: NSObject, ObservableObject {

    @Published private(set) var playingURL: URL?
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    /// 最近一次播放失败的原因：文件损坏/不可解码时界面必须给出反馈（P2-03）。
    @Published private(set) var lastError: String?

    private var player: AVAudioPlayer?
    private var ticker: Timer?

    var isPlaying: Bool { playingURL != nil }

    /// 播放/停止。`from` 用于定位到这句原话在录音段内的起点；返回是否成功开始/停止。
    @discardableResult
    func toggle(_ url: URL, from time: Double = 0) -> Bool {
        if playingURL == url {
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
        playingURL = nil
        currentTime = 0
        duration = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startTicker() {
        ticker?.invalidate()
        // 0.2 秒够顺，也不至于让 1 分钟的录音跑 60 次无谓的重绘
        ticker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

extension AudioPlayback: AVAudioPlayerDelegate {}
