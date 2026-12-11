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
                AudioDetailSheet(item: item, library: library)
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
                return "手表上还有 \(watchPending) 段在排队，等蓝牙连上就会传过来。"
            }
            return "手表录到的话，会在蓝牙连上后自动传到这里。抬腕录音后稍等片刻。"
        }

        // 先说「东西在哪」——这是用户点进这一页最想知道的一句。
        var parts: [String] = []
        if let watchPending {
            parts.append(watchPending > 0
                         ? "手表上还有 \(watchPending) 段在排队"
                         : "手表上已清空，原件都搬到了这里")
        }
        parts.append("\(library.items.count) 段已安全存在这台手机上")
        if library.failedCount > 0 {
            parts.append("\(library.failedCount) 段没转出文字，点开能看到原因")
        }
        if let last = library.items.first?.startedAt {
            parts.append("最近一段 \(DueText.stamp(last))")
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
                    if let engine = item.engine {
                        Text(engine == "on-device" ? "本机识别" : "系统识别")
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
                if let engine = item.engine {
                    Text(engine == "on-device" ? "本机识别" : "系统识别")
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
            Text("转写成的话")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            if item.text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.status == .failed
                         ? (item.failure ?? "这段没转写成功")
                         : "还没转出文字。")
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
            if item.status != .transcribed {
                Button {
                    PhoneLink.shared.retranscribe(item.id)
                    playback.stop()
                    // 详情里的 item 是值拷贝，转写状态不会自己更新。
                    // 关掉回到列表，用户能看到状态从「转写失败」变成「待转写」。
                    dismiss()
                } label: {
                    HStack {
                        Image(systemName: "arrow.clockwise")
                        Text("重新转写")
                    }
                    .font(.system(size: 15, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.pending.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }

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

    private var player: AVAudioPlayer?
    private var ticker: Timer?

    var isPlaying: Bool { playingURL != nil }

    func toggle(_ url: URL) {
        if playingURL == url {
            stop()
            return
        }
        stop()

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)

        guard let created = try? AVAudioPlayer(contentsOf: url) else { return }
        created.delegate = self
        created.prepareToPlay()
        created.play()

        player = created
        playingURL = url
        duration = created.duration
        currentTime = created.currentTime
        startTicker()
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
