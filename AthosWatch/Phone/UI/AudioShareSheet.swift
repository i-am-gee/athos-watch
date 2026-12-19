import SwiftUI
import UIKit

/// 打开按话题/句子分享面板的请求。
struct AudioShareRequest: Identifiable {
    let id = UUID()
    let title: String
    let sentences: [TranscriptSentence]
    let initialSelection: Set<String>
    let startedAt: Date
    /// 当天转写是否为部分内容（有缺口）
    let isPartialTranscription: Bool

    init(
        title: String,
        sentences: [TranscriptSentence],
        initialSelection: Set<String>,
        startedAt: Date,
        isPartialTranscription: Bool = false
    ) {
        self.title = title
        self.sentences = sentences
        self.initialSelection = initialSelection
        self.startedAt = startedAt
        self.isPartialTranscription = isPartialTranscription
    }
}

/// 按话题/句子导出语音并分享：真实裁剪媒体区间、跨文件拼接后得到临时 m4a，
/// 再交给系统分享面板（可分享到微信等已安装 App）或「存储到文件」。
///
/// 流程分阶段（review F13）：先生成片段 → 可试听/核对来源 → 再分享或存储；
/// 来源在导出后发生变化时丢弃结果（review P1-08 / P1-09）。
struct AudioShareSheet: View {

    let request: AudioShareRequest

    @ObservedObject private var library = AudioLibrary.shared
    @ObservedObject private var exporter = AudioClipExporter.shared
    @Environment(\.dismiss) private var dismiss

    @StateObject private var preview = AudioPlayback()
    @State private var selected: Set<String>
    @State private var allowPartial = false
    @State private var exportedURL: URL?
    @State private var jobDirectory: URL?
    @State private var exportedPlan: AudioClipPlan?
    @State private var exportedFrozen: [String: AudioClipExporter.SourceIdentity] = [:]
    /// 面板是否仍在屏幕上：异步导出完成后据此决定是否交付（review R2-08）
    @State private var isVisible = false
    @State private var errorMessage: String?
    @State private var shareFile: ShareFile?
    @State private var showDocumentPicker = false
    @State private var isExporting = false
    /// 导出时缓存本次涉及录音的描述（只处理 request.sentences 引用的录音段，review F19）
    @State private var cachedSources: [String: AudioClipSource] = [:]
    @State private var cachedURLs: [String: URL] = [:]

    init(request: AudioShareRequest) {
        self.request = request
        _selected = State(initialValue: request.initialSelection)
    }

    private var strictPlan: AudioClipPlan {
        AudioClipPlanner.makePlan(sentences: request.sentences, selectedSentenceIDs: selected,
                                  sources: cachedSources, allowPartial: false)
    }

    private var partialPlan: AudioClipPlan {
        AudioClipPlanner.makePlan(sentences: request.sentences, selectedSentenceIDs: selected,
                                  sources: cachedSources, allowPartial: true)
    }

    private var currentPlan: AudioClipPlan {
        allowPartial ? partialPlan : strictPlan
    }

    /// 展示用预计时长：严格计划可用时用它，否则展示可用片段的时长
    private var displayDuration: Double {
        let plan = currentPlan
        return plan.isExportable ? plan.estimatedDuration
            : (strictPlan.issues.isEmpty ? partialPlan.estimatedDuration : 0)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    issueCard
                    selectionList
                    exportControls
                }
                .padding(18)
            }
            .background(Theme.page)
            .navigationTitle("分享语音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { close() }
                }
            }
            .sheet(item: $shareFile, onDismiss: { resetExport() }) { file in
                ShareSheet(items: [file.url])
            }
            .sheet(isPresented: $showDocumentPicker, onDismiss: { resetExport() }) {
                if let exportedURL {
                    DocumentExporter(url: exportedURL)
                }
            }
            .alert("无法分享", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("知道了", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .onAppear {
                isVisible = true
                refreshCatalog()
            }
            .onChange(of: library.items) { _, _ in
                refreshCatalog()
                if exportedURL != nil { resetExport() }
            }
            .onDisappear {
                isVisible = false
                preview.stop()
                if isExporting { exporter.cancel() }
                cleanupTemp()
            }
        }
    }

    // MARK: 头部

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(request.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.timeRangeText(sentences: selectedSentences, startedAt: request.startedAt))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("已选择 \(selected.count) 句")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                if displayDuration > 0 {
                    Text("约 \(AudioLibraryView.durationText(displayDuration))")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
            }
            if selectedSentences.contains(where: { $0.isTimeEstimated || $0.isEndTimeEstimated }) {
                Text("部分句子的现实时间来自估算，只影响展示时间；裁剪严格使用媒体时间 offset。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if request.isPartialTranscription {
                Text("当天的转写是部分内容（存在识别缺口），缺失部分无法导出。")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.pending)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("只裁剪所选句子的媒体时间区间，不包含未选内容；手机上的原件不会被修改。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: 缺失与警告

    @ViewBuilder
    private var issueCard: some View {
        let plan = currentPlan
        if !plan.issues.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(plan.includesPartial ? "仅导出可用片段" : "有 \(plan.issues.count) 句暂时不能导出")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Theme.pending)
                ForEach(Array(plan.issues.prefix(4).enumerated()), id: \.offset) { _, issue in
                    Text("· \(issue.message)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.issues.count > 4 {
                    Text("…另有 \(plan.issues.count - 4) 处")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                if !allowPartial, partialPlan.isExportable {
                    Button {
                        allowPartial = true
                        resetExport()
                    } label: {
                        Text("仅导出可用的 \(partialPlan.includedCount) 句")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Theme.pending.opacity(0.14), in: Capsule())
                            .foregroundStyle(Theme.pending)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("仅导出可用片段")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.pending.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: 句子选择

    private var selectionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选择要分享的句子")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(selected.count == request.sentences.count ? "全不选" : "全选") {
                    selected = selected.count == request.sentences.count
                        ? []
                        : Set(request.sentences.map(\.id))
                    allowPartial = false
                    resetExport()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.accent)
                .disabled(isExporting)
            }

            VStack(spacing: 6) {
                ForEach(request.sentences) { sentence in
                    let isOn = selected.contains(sentence.id)
                    Button {
                        if isOn { selected.remove(sentence.id) } else { selected.insert(sentence.id) }
                        allowPartial = false
                        resetExport()
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17))
                                .foregroundStyle(isOn ? Theme.accent : .secondary)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.clock(sentence.wallTime))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Text(sentence.text)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isOn ? Theme.accent.opacity(0.08) : Color.primary.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)
                    .accessibilityLabel("\(isOn ? "已选择" : "未选择")：\(sentence.text)")
                }
            }
        }
    }

    // MARK: 导出与分享

    @ViewBuilder
    private var exportControls: some View {
        VStack(spacing: 10) {
            if isExporting {
                VStack(spacing: 8) {
                    if let progress = exporter.progress {
                        ProgressView(value: progress)
                            .tint(Theme.accent)
                        Text("正在生成片段 \(Int((progress * 100).rounded()))%")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在生成语音片段…")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button("取消导出") {
                        exporter.cancel()
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.pending)
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            } else if let exportedURL, let exportedPlan {
                exportedCard(url: exportedURL, plan: exportedPlan)
            } else {
                Button {
                    Task { await exportClip() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.badge.plus")
                        Text("生成语音片段")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(canExport ? Theme.accent : Color.gray.opacity(0.5),
                                in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(!canExport)
                .accessibilityLabel("生成语音片段")

                if selected.isEmpty {
                    Text("至少选择一句原话")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else if !currentPlan.isExportable {
                    Text("当前无法导出：请检查缺失项，或选择「仅导出可用片段」。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.pending)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("先生成片段，确认试听后再分享到其他 App 或存储到文件。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 生成完成阶段：试听 / 分享 / 存到文件 / 重新生成（review F13）
    private func exportedCard(url: URL, plan: AudioClipPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.done)
                Text("已生成 \(plan.includedCount) 句 · \(AudioLibraryView.durationText(plan.estimatedDuration))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                if plan.includesPartial {
                    Text("仅可用片段")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.pending)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.pending.opacity(0.12), in: Capsule())
                }
            }
            Text(url.lastPathComponent)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Button {
                preview.toggle(url)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: preview.isPlaying ? "stop.fill" : "play.fill")
                    Text(preview.isPlaying ? "停止试听" : "试听生成的片段")
                    Spacer()
                    Text(AudioLibraryView.durationText(preview.duration > 0 ? preview.duration : plan.estimatedDuration))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            Button {
                prepareAndShare(.share)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                    Text("分享到其他 App")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("分享到其他 App")

            HStack(spacing: 8) {
                Button {
                    prepareAndShare(.files)
                } label: {
                    Label("存储到文件", systemImage: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("存储到文件")

                Button {
                    resetExport()
                } label: {
                    Label("重新生成", systemImage: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新生成")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var canExport: Bool {
        !selected.isEmpty && currentPlan.isExportable && !isExporting
    }

    private enum ShareAction { case share, files }

    /// 当前选中的句子（用于日期范围与估算提示，review F12）。
    private var selectedSentences: [TranscriptSentence] {
        request.sentences.filter { selected.contains($0.id) }
    }

    /// 仅刷新本请求句子涉及的录音段描述，避免每次遍历整库（review F19）。
    private func refreshCatalog() {
        var segmentIDs = Set<String>()
        for sentence in request.sentences { segmentIDs.insert(sentence.audioSegmentID) }
        var sources: [String: AudioClipSource] = [:]
        var urls: [String: URL] = [:]
        for item in library.items where segmentIDs.contains(item.id) {
            let available = FileManager.default.fileExists(atPath: item.url.path)
            sources[item.id] = AudioClipSource(
                segmentID: item.id,
                mediaDuration: item.duration,
                revision: item.revision,
                sourceDigest: item.sourceDigest,
                isAvailable: available,
                isReplaced: item.recordReplaced,
                isTranscriptVerified: item.transcriptSourceVerified
            )
            urls[item.id] = item.url
        }
        cachedSources = sources
        cachedURLs = urls
    }

    private func exportClip() async {
        guard canExport else { return }
        refreshCatalog()
        let plan = currentPlan
        let snapshots = cachedSources
        let urls = cachedURLs
        guard plan.isExportable, !plan.ranges.isEmpty else {
            errorMessage = "没有可导出的语音片段。"
            return
        }
        resetExport()
        isExporting = true
        defer { isExporting = false }
        do {
            let result = try await exporter.export(
                plan: plan,
                fileName: AudioClipPlanner.defaultFileName(startedAt: request.startedAt),
                sourceURLs: urls,
                sources: snapshots,
                latestSources: {
                    // 导出完成前重新读取最新录音库状态，避免使用开始时的旧描述（B4.7）
                    let latest = AudioClipExporter.catalog(items: library.items)
                    return (latest.sources, latest.urls)
                }
            )
            // 面板已关闭或任务已取消：不交付本次结果，清理导出目录（review R2-08）
            guard isVisible, !Task.isCancelled else {
                ShareFileStore.remove(result.url.deletingLastPathComponent())
                return
            }
            exportedURL = result.url
            jobDirectory = result.url.deletingLastPathComponent()
            exportedPlan = result.plan
            exportedFrozen = result.frozen
        } catch let error as AudioClipExporter.ExportError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 分享/存储前再次核验来源与导出文件；发生变化时丢弃本次导出并提示。
    private func prepareAndShare(_ action: ShareAction) {
        guard let url = exportedURL, let plan = exportedPlan else { return }
        guard isVisible else { return }
        refreshCatalog()
        do {
            // 当前来源必须与导出开始时冻结的实际文件摘要/版本/URL 一致（review R2-08）
            let exported = AudioClipExporter.ExportResult(url: url, plan: plan, frozen: exportedFrozen)
            try exporter.revalidate(exported, sources: cachedSources, sourceURLs: cachedURLs)
            switch action {
            case .share: shareFile = ShareFile(url: url)
            case .files: showDocumentPicker = true
            }
        } catch {
            resetExport()
            errorMessage = (error as? AudioClipExporter.ExportError)?.localizedDescription
                ?? "录音在导出后发生了变化，请重新选择。"
        }
    }

    private func resetExport() {
        preview.stop()
        cleanupTemp()
        exportedURL = nil
        jobDirectory = nil
        exportedPlan = nil
        exportedFrozen = [:]
    }

    private func cleanupTemp() {
        if let jobDirectory { ShareFileStore.remove(jobDirectory) }
    }

    private func close() {
        if isExporting { exporter.cancel() }
        preview.stop()
        cleanupTemp()
        dismiss()
    }

    private static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// 日期跨度（按实际选中句子的最早开始与最晚结束时间计算，跨午夜单句也提示，review F12）
    static func timeRangeText(sentences: [TranscriptSentence], startedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        guard let bounds = AudioClipDateRange.bounds(sentences) else {
            return formatter.string(from: startedAt)
        }
        let calendar = Calendar.current
        let startText = formatter.string(from: bounds.start)
        let endFormatter = DateFormatter()
        endFormatter.locale = Locale(identifier: "zh_CN")
        endFormatter.dateFormat = calendar.isDate(bounds.start, inSameDayAs: bounds.end) ? "HH:mm" : "M月d日 HH:mm"
        let endText = endFormatter.string(from: bounds.end)
        if calendar.isDate(bounds.start, inSameDayAs: bounds.end) {
            return "录音日期 \(startText)–\(endText)"
        }
        return "跨午夜：\(startText)–\(endText)"
    }
}

/// 「存储到文件」：系统文件导出面板（复制一份，不改临时原件）。
struct DocumentExporter: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
