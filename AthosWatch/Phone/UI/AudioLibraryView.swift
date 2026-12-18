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
    @State private var detail: AudioLibrary.Item?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        return calendar
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                topBar
                AudioSyncCard(link: link, library: library, watchPending: store.watchPendingSegments)
                MonthCalendar(
                    month: $month,
                    selected: $selected,
                    marked: library.markedDays,
                    calendar: calendar
                )
                daySection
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
        .onAppear {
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
            #endif
        }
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

/// 把原来的「链路卡 / 传输进度卡 / 同步统计卡」三张并成一张：
/// 一行链路状态 + 转写计数；只有正在传输、链路异常或保存失败时才展开细节。
struct AudioSyncCard: View {

    @ObservedObject var link: PhoneLink
    @ObservedObject var library: AudioLibrary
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

                // 已转写是常态，不再给每行挂「已转写」徽标；只在待处理/异常时提示。
                if item.status != .transcribed {
                    StatusBadge(status: item.status)
                }
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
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
    @State private var shareFile: ShareFile?
    @State private var exportError: String?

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
            .sheet(item: $shareFile) { file in
                ShareSheet(items: [file.url])
            }
            .alert("无法分享", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button("知道了", role: .cancel) { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
            .onDisappear { playback.stop() }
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
            // 导出分享：复制一份带可读文件名的副本到临时目录，手机上的唯一原件不动。
            Button {
                playback.stop()
                switch AudioExporter.shareCopy(of: item) {
                case .success(let url):
                    shareFile = ShareFile(url: url)
                case .failure(let error):
                    exportError = error.localizedDescription
                }
            } label: {
                HStack {
                    Image(systemName: "square.and.arrow.up")
                    Text("分享语音")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("分享语音")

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

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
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
