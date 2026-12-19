import Combine
import SwiftUI

/// 打开话题语音分享面板的请求：默认分享整个话题对应的一段语音切片。
struct TopicShareRequest: Identifiable {
    let id = UUID()
    let day: Date
    let dayKey: String
    let topic: TopicDisplayItem
    let isPartial: Bool
}

/// 话题语音分享：默认整段话题语音（按话题句子媒体区间拼接），可试听、取消、分享、
/// 存储到文件，也可切换到逐句多选（复用 `AudioShareSheet`）。
struct TopicShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var coordinator = TopicClipCoordinator.shared
    @StateObject private var playback = AudioPlayback()

    let request: TopicShareRequest

    @State private var shareFile: ShareFile?
    @State private var exportFile: ShareFile?
    @State private var showSentencePicker = false
    @State private var hint: String?

    private var clipKey: String {
        TopicClipCoordinator.key(dayKey: request.dayKey, topicID: request.topic.id)
    }

    private var state: TopicClipCoordinator.ClipState {
        coordinator.states[clipKey] ?? .idle
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerCard
                    stateCard
                    sentencePickerButton
                    privacyNote
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle("分享话题语音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { close() }
                }
            }
            .sheet(item: $shareFile) { file in
                ShareSheet(items: [file.url]) {}
            }
            .sheet(item: $exportFile) { file in
                DocumentExporter(url: file.url)
            }
            .sheet(isPresented: $showSentencePicker) {
                AudioShareSheet(request: sentenceRequest)
            }
            .alert("提示", isPresented: Binding(
                get: { hint != nil },
                set: { if !$0 { hint = nil } }
            )) {
                Button("知道了", role: .cancel) { hint = nil }
            } message: {
                Text(hint ?? "")
            }
            .onAppear {
                coordinator.prepare(day: request.day, dayKey: request.dayKey, topic: request.topic)
            }
            .onDisappear {
                playback.stop()
            }
            .onChange(of: clipKey) { _, _ in
                playback.stop()
            }
        }
    }

    private var sentenceRequest: AudioShareRequest {
        let startedAt = request.topic.sentences.map(\.wallTime).min() ?? request.topic.startAt
        return AudioShareRequest(
            title: request.topic.title,
            sentences: request.topic.sentences,
            initialSelection: Set(request.topic.sentences.map(\.id)),
            startedAt: startedAt,
            isPartialTranscription: request.isPartial
        )
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(request.topic.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(dayTitle)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.secondary)
                Text("\(request.topic.sentences.count) 句原话")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if request.isPartial {
                Text("这个话题基于部分转写内容，可能不完整。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.pending)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var stateCard: some View {
        switch state {
        case .idle:
            VStack(alignment: .leading, spacing: 10) {
                Text("这个话题还没有生成语音切片。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Button {
                    coordinator.prepare(day: request.day, dayKey: request.dayKey,
                                         topic: request.topic, force: true)
                } label: {
                    primaryLabel("生成话题语音", systemImage: "waveform")
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .preparing:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在生成话题语音…")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
                Text("按话题内原话的实际录音区间顺序拼接成一段，不包含未属于这个话题的内容。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    coordinator.cancel(dayKey: request.dayKey, topicID: request.topic.id)
                } label: {
                    Text("取消生成")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.pending)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Theme.pending.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消生成话题语音")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .ready(_, let fromCache, let isPartial):
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: fromCache ? "bolt.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(fromCache ? Theme.accent : Theme.done)
                    Text(fromCache ? "已生成 · 已缓存可直接分享" : "话题语音已生成")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    if isPartial {
                        Text("部分片段")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.pending)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.pending.opacity(0.12), in: Capsule())
                    }
                }
                if isPartial {
                    Text("部分原话缺少可验证的录音来源，本次只包含可用片段。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.pending)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    if playback.isPlaying {
                        playback.stop()
                    } else if let verified = verifiedURL() {
                        if !playback.toggle(verified) {
                            hint = playback.lastError ?? "这段语音暂时无法试听。"
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: playback.isPlaying ? "stop.circle.fill" : "play.circle.fill")
                            .font(.system(size: 26))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(playback.isPlaying ? "停止试听" : "试听话题语音")
                                .font(.system(size: 14, weight: .semibold))
                            Text(playback.isPlaying ? clock(playback.currentTime) : (fromCache ? "缓存切片，点击试听" : "刚生成的切片，点击试听"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(12)
                    .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playback.isPlaying ? "停止试听话题语音" : "试听话题语音")

                HStack(spacing: 10) {
                    Button {
                        playback.stop()
                        if let verified = verifiedURL() {
                            shareFile = ShareFile(url: verified)
                        }
                    } label: {
                        primaryLabel("分享语音", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("分享话题语音到其他 App")

                    Button {
                        playback.stop()
                        if let verified = verifiedURL() {
                            exportFile = ShareFile(url: verified)
                        }
                    } label: {
                        Label("存储到文件", systemImage: "folder")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(Theme.ink)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("存储话题语音到文件")
                }

                Button {
                    playback.stop()
                    coordinator.prepare(day: request.day, dayKey: request.dayKey,
                                         topic: request.topic, force: true)
                } label: {
                    Label("重新生成", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink.opacity(0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新生成话题语音")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .needsConfirmation(let info):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.pending)
                    Text("部分原话缺少可验证的录音")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
                Text(info.summaryText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(info.reasonText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("预计时长 \(clock(info.estimatedDuration))，仅包含可用片段；需要你确认后才会生成，且不会写入长期缓存。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.pending)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    playback.stop()
                    coordinator.confirmPartial(day: request.day, dayKey: request.dayKey, topicID: request.topic.id)
                } label: {
                    primaryLabel("仅生成可用片段", systemImage: "scissors")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("确认仅生成可用片段")
                Button {
                    playback.stop()
                    coordinator.declinePartial(dayKey: request.dayKey, topicID: request.topic.id)
                } label: {
                    Text("取消")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink.opacity(0.75))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Theme.ink.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消部分语音导出")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.pending.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.pending)
                    Text("话题语音暂时无法生成")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    coordinator.prepare(day: request.day, dayKey: request.dayKey,
                                         topic: request.topic, force: true)
                } label: {
                    Text("重试")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.pending)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Theme.pending.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重试生成话题语音")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.pending.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var sentencePickerButton: some View {
        Button {
            playback.stop()
            showSentencePicker = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("按句子挑选语音")
                        .font(.system(size: 13, weight: .semibold))
                    Text("勾选其中几句单独导出分享，或重听原话")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(Theme.ink)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("按句子挑选语音分享")
    }

    private var privacyNote: some View {
        Text("语音切片只包含这个话题的原话录音区间，保存在手机本地临时空间或话题缓存中；分享由你自行选择目标 App。")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primaryLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(.white)
    }

    /// 试听/分享/保存前统一复核来源与缓存；失效时提示并返回 nil，绝不分享旧文件。
    private func verifiedURL() -> URL? {
        if let url = coordinator.verifyReady(day: request.day, dayKey: request.dayKey, topicID: request.topic.id) {
            return url
        }
        playback.stop()
        if case .failed(let message) = state {
            hint = message
        } else {
            hint = "话题语音尚未就绪，请先生成。"
        }
        return nil
    }

    private func close() {
        playback.stop()
        if state == .preparing {
            coordinator.cancel(dayKey: request.dayKey, topicID: request.topic.id)
        }
        dismiss()
    }

    private var dayTitle: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: request.day)
    }

    private func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
