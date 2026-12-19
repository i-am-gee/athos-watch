import SwiftUI
import UIKit

/// 打开文字稿预览时的请求：记录来源签名，并每次从最新业务状态解析当前来源（review R03）。
struct TranscriptPreviewRequest: Identifiable {
    let id = UUID()
    let initialTopic: TopicDisplayItem
    let day: Date
    let initialActions: [ResolvedActionItem]
    let initialIsPartial: Bool
    let notes: [String]
    let expectedSignature: String
    /// 返回 nil 表示话题已不存在、已过期或正在重新整理。
    let resolve: () -> TranscriptPreviewSource?
}

struct TranscriptPreviewSource {
    let topic: TopicDisplayItem
    let actions: [ResolvedActionItem]
    let isPartial: Bool
    let notes: [String]
    let sources: [String: AudioClipSource]
}

/// 话题文字稿预览与分享：可在「整理稿」与「原始转写」之间切换，
/// 支持整篇复制、系统分享与导出 `.txt` 文件。整理稿只做格式与标点清理，不改写事实。
///
/// 预览期间任一来源变化（录音删除/替换、重新转写、话题重新整理、待办编辑/删除、来源句变化）
/// 都会使旧稿立即失效：停止复制、分享、保存，并要求关闭后重新预览。
struct TopicTranscriptPreview: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var topics = TopicStore.shared
    @ObservedObject private var actionStore = ActionEditStore.shared
    @ObservedObject private var library = AudioLibrary.shared

    let request: TranscriptPreviewRequest

    @State private var mode: TopicTranscriptMode = .organized
    @State private var shareFile: ShareFile?
    @State private var exportFile: ShareFile?
    @State private var tempDirectory: URL?
    @State private var copiedMode: TopicTranscriptMode?
    @State private var staleHint: String?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = .current
        return calendar
    }

    private var resolvedSource: TranscriptPreviewSource? {
        request.resolve()
    }

    /// 当前有效来源的签名是否仍与打开预览时一致；来源消失也视为失效。
    private var isStale: Bool {
        guard let source = resolvedSource else { return true }
        let signature = TopicTranscriptSourceSignature.make(
            topic: source.topic,
            day: request.day,
            actions: source.actions,
            isPartial: source.isPartial,
            notes: source.notes,
            sources: source.sources,
            calendar: calendar
        )
        return signature != request.expectedSignature
    }

    private var document: TopicTranscriptDocument {
        let source = resolvedSource
        return TopicTranscriptBuilder.make(
            topic: source?.topic ?? request.initialTopic,
            day: request.day,
            actions: source?.actions ?? request.initialActions,
            isPartial: source?.isPartial ?? request.initialIsPartial,
            completenessNotes: source?.notes ?? request.notes,
            calendar: calendar
        )
    }

    private var rendered: String {
        document.rendered(mode: mode)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if isStale { staleCard }
                        headerCard
                        modePicker
                        Text(rendered)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .opacity(isStale ? 0.55 : 1)
                        if mode == .organized {
                            Text("整理稿只清理空白、重复标点与断句，不新增内容、不改写金额、日期与否定词；需要核对时请切换到原始转写。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let staleHint {
                            Text(staleHint)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.pending)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                bottomBar
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle("文字稿")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        cleanup()
                        dismiss()
                    }
                }
            }
            .sheet(item: $shareFile) { file in
                ShareSheet(items: [file.url]) {
                    cleanup()
                }
            }
            .sheet(item: $exportFile) { file in
                DocumentExporter(url: file.url)
            }
            .onDisappear { cleanup() }
            .onChange(of: isStale) { _, stale in
                if stale {
                    shareFile = nil
                    exportFile = nil
                    copiedMode = nil
                    staleHint = "内容已更新，旧文字稿已失效；请关闭后重新打开预览。"
                }
            }
        }
    }

    private var staleCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.pending)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("内容已更新，旧文字稿已失效")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("录音、转写、话题或待办在预览期间发生变化，已停止复制、分享与保存。请关闭后重新预览。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.pending.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.pending.opacity(0.20), lineWidth: 1)
        )
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(document.title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(document.dateLine)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
            if document.isPartial {
                Text("基于部分转写内容，可能不完整。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.pending)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var modePicker: some View {
        Picker("文字稿类型", selection: $mode) {
            ForEach(TopicTranscriptMode.allCases) { item in
                Text(item.rawValue).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("选择文字稿类型")
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                guard ensureCurrent() else { return }
                UIPasteboard.general.string = rendered
                copiedMode = mode
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    if copiedMode == mode { copiedMode = nil }
                }
            } label: {
                Label(copiedMode == mode ? "已复制" : "复制文字",
                      systemImage: copiedMode == mode ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(Theme.ink)
            }
            .buttonStyle(.plain)
            .disabled(isStale)
            .opacity(isStale ? 0.45 : 1)
            .accessibilityLabel("复制文字稿")

            Button {
                guard ensureCurrent(), let url = writeTempFile() else { return }
                shareFile = ShareFile(url: url)
            } label: {
                Label("分享", systemImage: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isStale)
            .opacity(isStale ? 0.45 : 1)
            .accessibilityLabel("分享文字稿")

            Button {
                guard ensureCurrent(), let url = writeTempFile() else { return }
                exportFile = ShareFile(url: url)
            } label: {
                Label("存为文本", systemImage: "folder")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(Theme.ink)
            }
            .buttonStyle(.plain)
            .disabled(isStale)
            .opacity(isStale ? 0.45 : 1)
            .accessibilityLabel("存储为文本文件")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Theme.page.opacity(0.96))
    }

    /// 复制/分享/保存前再次核对：失效时给出提示并阻止操作。
    private func ensureCurrent() -> Bool {
        if isStale {
            staleHint = "内容已更新，旧文字稿已失效；请关闭后重新打开预览。"
            return false
        }
        return true
    }

    private func writeTempFile() -> URL? {
        guard ensureCurrent() else { return nil }
        let dir: URL
        if let tempDirectory {
            dir = tempDirectory
        } else {
            guard let created = try? ShareFileStore.makeJobDirectory() else { return nil }
            tempDirectory = created
            dir = created
        }
        let suffix = mode == .organized ? "整理稿" : "原始转写"
        let url = dir.appendingPathComponent("Athos_\(TopicClipRules.dayKey(for: request.day, calendar: calendar))_\(suffix).txt")
        do {
            try rendered.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private func cleanup() {
        if let tempDirectory {
            ShareFileStore.remove(tempDirectory)
            self.tempDirectory = nil
        }
    }
}
