import SwiftUI

/// 设置页（参考稿 图3）：关闭按钮 + 居中标题「设置」，
/// 品牌卡（Athos、版本号、本机处理）、「转写」与「时光与记忆」两组。
/// 每个开关都绑定到 `AppSettings` 并真实生效，说明文字写清关掉后会发生什么。
struct SettingsView: View {

    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var reminderSync = ReminderSyncCoordinator.shared
    @ObservedObject private var localModel = LocalTopicModelStore.shared
    @EnvironmentObject private var store: PromiseStore
    @Environment(\.dismiss) private var dismiss

    @State private var showRemoveModelConfirm = false

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = .current
        return calendar
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    topBar
                    transcriptionSection
                    semanticSection
                    memorySection
                    footer
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 36)
            }
            .scrollIndicators(.hidden)
            .onChange(of: localModel.state) { _, newState in
                // 模型就绪后立刻补跑当天/历史缺整理或过期的话题（下载期间页面没有可整理的入口）。
                if newState == .ready {
                    TopicStore.shared.modelDidBecomeReady()
                }
            }
            .background {
                LinearGradient(colors: [Theme.sky, Theme.page], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 34, height: 34)
                    .background(Theme.card.opacity(0.78), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")

            Spacer()

            Text("设置")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)

            Spacer()

            Color.clear.frame(width: 34, height: 34)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }

    private func rowIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.bar)
            .frame(width: 22)
    }

    // MARK: - 转写

    private var transcriptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("转写")

            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    modeSwitch
                    Text(settings.transcriptionMode.caption)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)

                Divider().opacity(0.45).padding(.leading, 14)

                HStack(spacing: 10) {
                    rowIcon("text.badge.checkmark")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("自动转写新录音")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text(settings.autoTranscribe
                             ? "收到的录音会自动转写并更新当日事件"
                             : "新录音先留在「待转写」，打开开关后自动补转")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: $settings.autoTranscribe)
                        .labelsHidden()
                        .tint(Theme.accent)
                        .accessibilityLabel("自动转写新录音")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    rowIcon("character.book.closed")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("转写术语表")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text("每行或逗号分隔一个词，最多 \(TranscriptionGlossary.maxTerms) 个；帮助本机识别英文缩写、人名与产品名（当前生效 \(settings.transcriptionTerms.count) 个）。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("恢复默认") {
                        settings.transcriptionGlossary = TranscriptionGlossary.defaultText
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    .accessibilityLabel("恢复默认转写术语表")
                }
                TextEditor(text: $settings.transcriptionGlossary)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                    .frame(minHeight: 92, maxHeight: 132)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
                    )
                    .accessibilityLabel("转写术语表")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: 4) {
            ForEach(AppSettings.TranscriptionMode.allCases) { mode in
                let selected = settings.transcriptionMode == mode
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        settings.transcriptionMode = mode
                    }
                } label: {
                    Text(mode.label)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.ink : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            selected ? Color(.systemBackground) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .shadow(color: selected ? .black.opacity(0.07) : .clear, radius: 4, x: 0, y: 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 语义整理（端侧 Qwen3-4B / MLX）

    private var semanticSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("语义整理")

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    rowIcon("sparkles")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本机语义模型 · \(LocalTopicModelSpec.displayName)")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text("按真实聊天话题整理原话。\(LocalTopicModelSpec.displayNameWithPrecision) 用 MLX 在本机运行，不依赖 Apple Intelligence，原话不出手机。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                localModelStatus
                localModelActions
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
        .confirmationDialog("删除本机语义模型？", isPresented: $showRemoveModelConfirm, titleVisibility: .visible) {
            Button("删除本地模型（\(LocalTopicModelSpec.approximateSizeText)）", role: .destructive) {
                localModel.removeModel()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后话题整理会停用，直到重新下载或系统模型可用。已整理好的话题、录音和转写都会保留。")
        }
    }

    @ViewBuilder
    private var localModelStatus: some View {
        switch localModel.state {
        case .notDownloaded:
            HStack(spacing: 6) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                Text("未下载 · 首次需下载\(LocalTopicModelSpec.approximateSizeText)，之后离线可用")
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.secondary)

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: min(1, max(0, progress)))
                    .tint(Theme.accent)
                Text("正在下载 \(Int((min(1, max(0, progress)) * 100).rounded()))% · 请保持 Athos 在前台，完成后会自动开始整理")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .loading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                if let progress {
                    ProgressView(value: min(1, max(0, progress)))
                        .tint(Theme.accent)
                } else {
                    ProgressView()
                        .tint(Theme.accent)
                }
                Text(progress.map { "正在载入模型 \(Int((min(1, max(0, $0)) * 100).rounded()))%…" } ?? "正在载入模型…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

        case .ready:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("已就绪 · 离线可用（\(LocalTopicModelSpec.displayNameWithPrecision)）")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink)
            }

        case .failed(let reason):
            VStack(alignment: .leading, spacing: 2) {
                Label("未能使用本机语义模型", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.pending)
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var localModelActions: some View {
        switch localModel.state {
        case .notDownloaded:
            Button {
                localModel.downloadModel()
            } label: {
                Label("下载模型（\(LocalTopicModelSpec.approximateSizeText)）", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.accent, in: Capsule())
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下载本机语义模型")

        case .failed:
            Button {
                localModel.retry()
            } label: {
                Label("重试", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.accent, in: Capsule())
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重试本机语义模型")

        case .downloading, .loading:
            EmptyView()

        case .ready:
            Button {
                showRemoveModelConfirm = true
            } label: {
                Text("删除本地模型")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.pending)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.pending.opacity(0.10), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除本地模型")
        }
    }

    // MARK: - 时光与记忆

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("时光与记忆")

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    rowIcon("clock")
                    Text("记忆范围")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Menu {
                        ForEach(AppSettings.MemoryRange.allCases) { range in
                            Button {
                                settings.memoryRange = range
                            } label: {
                                if settings.memoryRange == range {
                                    Label(range.label, systemImage: "checkmark")
                                } else {
                                    Text(range.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(settings.memoryRange.label)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)

                Text("首页只显示这个时段内记下的承诺。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 11)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().opacity(0.45).padding(.leading, 14)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        rowIcon("checklist")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("自动同步答应的事")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.ink)
                            Text("新记下的承诺自动写入 Apple 提醒事项；历史承诺不批量写入。")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        Toggle("", isOn: $settings.autoSyncCommitments)
                            .labelsHidden()
                            .tint(Theme.accent)
                            .accessibilityLabel("自动同步答应的事")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    if let notice = reminderSync.lastNotice {
                        Divider().opacity(0.45).padding(.leading, 14)
                        HStack(spacing: 8) {
                            Text(notice)
                                .font(.system(size: 10))
                                .foregroundStyle(reminderSync.lastNoticeIsWarning ? Theme.pending : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if reminderSync.canRetry {
                                Button("重试") { reminderSync.retry() }
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                    .buttonStyle(.plain)
                            }
                            if reminderSync.needsSettingsShortcut {
                                Button("前往设置") { reminderSync.openSystemSettings() }
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }

                    if store.legacyWatchDetected {
                        Divider().opacity(0.45).padding(.leading, 14)
                        Text("更新手表 App 后可使用新的承诺识别规则")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.pending)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                    }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    private var footer: some View {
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
