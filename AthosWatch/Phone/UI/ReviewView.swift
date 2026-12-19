import Photos
import SwiftUI
import UIKit

/// 复盘：一天一张的每日漫画。
///
/// 取消全部周统计、百分比与排名；只展示当天真实内容排出的四格漫画，
/// 支持切换日期、重新生成（不额外调用模型）、保存到相册与系统分享。
struct ReviewView: View {

    @ObservedObject private var topics = TopicStore.shared
    @ObservedObject private var actionStore = ActionEditStore.shared
    @ObservedObject private var service = DailyComicService.shared
    @ObservedObject private var navigation = AppNavigation.shared

    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var hasExplicitDay = false
    @State private var result: ComicRenderResult?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var savedNote: String?
    @State private var showViewer = false
    @State private var shareFile: ShareFile?
    @State private var shareDirectory: URL?
    @State private var imageReloadToken = 0

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        calendar.timeZone = .current
        return calendar
    }

    private var availableDays: [Date] {
        // TopicStore.availableDays() 已按日期降序返回，这里只做 startOfDay 归一化（review R09）。
        topics.availableDays().map { calendar.startOfDay(for: $0) }
    }

    /// 输入/日期/模型快照任一变化都触发重算指纹
    private var reloadToken: String {
        "\(selected.timeIntervalSince1970)|\(topics.stateRevision)|\(actionStore.revision)|\(service.cacheRevision)"
    }

    var body: some View {
        let days = availableDays
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                topBar
                dateBar(days: days)
                if !days.isEmpty {
                    dayStrip(days)
                }
                if let errorMessage {
                    errorCard(errorMessage)
                }
                content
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
        .task(id: reloadToken) {
            let target = selected
            // 日期/来源已变化：立即作废不再匹配当前输入或日期的旧图（review R3-07）
            if let existing = result, !DailyComicService.shared.isCurrentResult(existing, for: target) {
                result = nil
            }
            isLoading = true
            defer { if calendar.isDate(selected, inSameDayAs: target) { isLoading = false } }
            let loaded = await DailyComicService.shared.load(for: target)
            guard !Task.isCancelled, calendar.isDate(selected, inSameDayAs: target) else { return }
            result = loaded
            if let message = DailyComicService.shared.lastError { errorMessage = message }
        }
        .onChange(of: reloadToken) { _, _ in
            if let existing = result, !DailyComicService.shared.isCurrentResult(existing, for: selected) {
                result = nil
                savedNote = nil
            }
        }
        .onAppear {
            if let route = navigation.route {
                handleNavigation(route)
            }
            chooseInitialDay()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-reloadComic") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    await reload(force: true)
                }
            }
            #endif
        }
        .onReceive(navigation.$route.compactMap { $0 }) { route in
            handleNavigation(route)
        }
        .onChange(of: topics.stateRevision) { _, _ in
            // 显式路由指定的日期（如话题页点「看漫画」）不被自动回退覆盖
            guard !hasExplicitDay else { return }
            // 转写/话题变化后，先刷新当前选中日期是否仍存在
            if !availableDays.contains(where: { calendar.isDate($0, inSameDayAs: selected) }),
               let first = availableDays.first {
                selected = first
            }
        }
        .sheet(isPresented: $showViewer) {
            if let result {
                ComicViewerSheet(imageURL: result.imageURL, title: result.comic.title)
            }
        }
        .sheet(item: $shareFile, onDismiss: { cleanupShareDirectory() }) { file in
            ShareSheet(items: [file.url])
        }
        .alert("提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// 跨 Tab 路由：从话题页「看漫画」带日期进入，固定该日期不被自动回退覆盖。
    private func handleNavigation(_ route: AppNavigation.Route) {
        guard route.tab == 3 else { return }
        if let day = route.day {
            selected = calendar.startOfDay(for: day)
            hasExplicitDay = true
            errorMessage = nil
            savedNote = nil
        }
        navigation.consume(route.id)
    }

    private func chooseInitialDay() {
        guard !hasExplicitDay else { return }
        let days = availableDays
        guard !days.isEmpty else { return }
        let today = calendar.startOfDay(for: Date())
        let todayHasContent = !topics.sentences(on: today).isEmpty || topics.snapshot(for: today) != nil
        let inRange = days.contains { calendar.isDate($0, inSameDayAs: selected) }
        if !inRange || !todayHasContent {
            if !todayHasContent || !inRange, let first = days.first {
                if !inRange || !calendar.isDate(selected, inSameDayAs: today) || !todayHasContent {
                    selected = todayHasContent ? today : first
                }
            }
        }
    }

    // MARK: 顶栏与日期

    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("每日漫画")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.ink)
            Spacer()
            if isLoading {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func dateBar(days: [Date]) -> some View {
        HStack(spacing: 10) {
            Button {
                step(-1, days: days)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 32)
                    .background(Theme.card.opacity(0.85), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(neighborDay(-1, days: days) == nil)
            .opacity(neighborDay(-1, days: days) == nil ? 0.35 : 1)
            .accessibilityLabel("前一天")

            VStack(alignment: .leading, spacing: 1) {
                Text(dayTitle(selected))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(isToday(selected) ? "今天" : "一天一张漫画")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                step(1, days: days)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 32)
                    .background(Theme.card.opacity(0.85), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(neighborDay(1, days: days) == nil)
            .opacity(neighborDay(1, days: days) == nil ? 0.35 : 1)
            .accessibilityLabel("后一天")
        }
    }

    private func dayStrip(_ days: [Date]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(days, id: \.self) { day in
                    let active = calendar.isDate(day, inSameDayAs: selected)
                    Button {
                        selected = day
                        result = nil
                        errorMessage = nil
                        savedNote = nil
                    } label: {
                        VStack(spacing: 2) {
                            Text("\(calendar.component(.day, from: day))")
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text(calendar.isDateInToday(day) ? "今天" : weekdayShort(day))
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(active ? Color.white : Theme.ink)
                        .frame(width: 50, height: 50)
                        .background(active ? Theme.accent : Theme.card,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dayTitle(day))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if let result {
            VStack(alignment: .leading, spacing: 12) {
                ComicRasterView(imageURL: result.imageURL, comic: result.comic, reloadToken: imageReloadToken)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.10), radius: 14, x: 0, y: 6)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if DailyComicService.shared.isCurrentResult(result, for: selected) {
                            showViewer = true
                        } else {
                            errorMessage = "漫画内容已变化，请等待重新生成。"
                        }
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("点按放大查看")

                if !result.comic.notes.isEmpty {
                    Text(result.comic.notes.joined(separator: " · "))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                actionRow(result)
                if let savedNote {
                    Text(savedNote)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.done)
                }
                Text("漫画由这一天的话题、摘要、待办与真实原话自动排版；点任意一格可放大查看。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if isLoading {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在生成这一天的漫画…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 56)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            emptyCard
        }
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("这一天还没有漫画")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("这一天没有可用的录音或转写。手表录音传到手机并转写后，会自动为当天生成一张漫画；待转写的录音不会凭空生成内容。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func actionRow(_ result: ComicRenderResult) -> some View {
        // 是否仍与当前输入一致在点按时再次核验（saveToPhotos / shareImage），
        // 渲染 body 时不再重复规划整天输入，避免切 Tab / 刷新时主线程卡顿。
        let usable = !isLoading
        return HStack(spacing: 8) {
            Button {
                Task { await saveToPhotos(result) }
            } label: {
                Label("保存到相册", systemImage: "square.and.arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(isLoading || !usable)
            .opacity(usable ? 1 : 0.45)
            .accessibilityLabel("保存到相册")

            Button {
                shareImage(result)
            } label: {
                Label("分享", systemImage: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(isLoading || !usable)
            .opacity(usable ? 1 : 0.45)
            .accessibilityLabel("分享漫画图片")

            Button {
                Task {
                    savedNote = nil
                    await reload(force: true)
                    if errorMessage == nil { savedNote = "已按当前内容重新生成" }
                }
            } label: {
                Label("重新生成", systemImage: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .accessibilityLabel("重新生成漫画")
        }
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .padding(.top, 2)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.pending)
        .padding(10)
        .background(Theme.pending.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: 操作

    private func reload(force: Bool) async {
        let target = selected
        isLoading = true
        defer { isLoading = false }
        let loaded = await DailyComicService.shared.load(for: target, forceRegenerate: force)
        guard calendar.isDate(selected, inSameDayAs: target) else { return }
        result = loaded
        if force { imageReloadToken &+= 1 }
        if let message = DailyComicService.shared.lastError {
            errorMessage = message
        } else {
            errorMessage = nil
        }
    }

    private func neighborDay(_ offset: Int, days: [Date]) -> Date? {
        guard let index = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: selected) }) else { return nil }
        let next = index + offset
        guard days.indices.contains(next) else { return nil }
        return days[next]
    }

    private func step(_ offset: Int, days: [Date]) {
        guard let day = neighborDay(offset, days: days) else { return }
        selected = day
        result = nil
        errorMessage = nil
        savedNote = nil
    }

    private func saveToPhotos(_ result: ComicRenderResult) async {
        guard DailyComicService.shared.isCurrentResult(result, for: selected) else {
            self.result = nil
            errorMessage = "漫画内容已变化，请重新生成后再保存。"
            return
        }
        guard let image = UIImage(contentsOfFile: result.imageURL.path) else {
            errorMessage = "找不到生成的漫画图片，请重新生成。"
            return
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            errorMessage = "没有相册写入权限。可在系统设置里允许 Athos 添加照片，或直接使用「分享」保存到文件。"
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            savedNote = "已保存到相册"
        } catch {
            errorMessage = "保存到相册失败：\(error.localizedDescription)。可改用「分享」保存到文件。"
        }
    }

    private func shareImage(_ result: ComicRenderResult) {
        // 分享前再次核验日期、输入指纹与成图文件（review R3-07）
        guard DailyComicService.shared.isCurrentResult(result, for: selected) else {
            self.result = nil
            errorMessage = "漫画内容已变化，请重新生成后再分享。"
            return
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: result.imageURL.path) else {
            errorMessage = "找不到生成的漫画图片，请重新生成。"
            return
        }
        do {
            let directory = try ShareFileStore.makeJobDirectory()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd"
            let destination = directory.appendingPathComponent(
                "Athos_\(formatter.string(from: result.comic.day))_每日漫画.jpg"
            )
            try fm.copyItem(at: result.imageURL, to: destination)
            shareDirectory = directory
            shareFile = ShareFile(url: destination)
        } catch {
            errorMessage = "准备分享图片失败：\(error.localizedDescription)"
        }
    }

    private func cleanupShareDirectory() {
        if let shareDirectory { ShareFileStore.remove(shareDirectory) }
        shareDirectory = nil
    }

    // MARK: 文案

    private func isToday(_ day: Date) -> Bool { calendar.isDateInToday(day) }

    private func dayTitle(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = calendar.isDateInToday(day) ? "'今天' M月d日" : "M月d日 EEEE"
        return formatter.string(from: day)
    }

    private func weekdayShort(_ day: Date) -> String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return names[max(0, calendar.component(.weekday, from: day) - 1)]
    }
}

/// 放大查看漫画：可上下/左右滚动看细节，不改变固定成图尺寸。
private struct ComicViewerSheet: View {
    let imageURL: URL
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let image = UIImage(contentsOfFile: imageURL.path) {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 760)
                            .padding(12)
                    }
                } else {
                    Text("找不到漫画图片")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
            }
            .background(Theme.page)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
