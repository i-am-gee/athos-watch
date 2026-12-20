import SwiftUI
import UIKit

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
    @State private var showLog = false
    @State private var cacheBytes = 0
    @State private var cacheStatus: String?

    // 云端转写配置（API Key 只存钥匙串，界面状态不持久化）
    private enum CloudTestState: Equatable {
        case idle
        case testing
        case success(String)
        case failure(String)
    }
    @State private var cloudAPIKey = ""
    @State private var cloudTestState: CloudTestState = .idle
    @State private var showCloudKey = false
    /// 每次提交配置或发起测试都递增；旧测试返回时编号不符则丢弃，避免覆盖新结果。
    @State private var cloudTestGeneration = 0
    // 云端配置草稿：编辑期间不写入生效配置，保存/测试时才整份提交，避免「地址已改、Key 还是旧的」。
    @State private var draftCloudBaseURL = CloudTranscriptionConfig.default.baseURL
    @State private var draftCloudModel = CloudTranscriptionConfig.default.model
    @State private var draftCloudLanguage = CloudTranscriptionConfig.default.language
    @State private var draftCloudSendsGlossary = CloudTranscriptionConfig.default.sendsGlossary
    @State private var draftCloudTimeout = CloudTranscriptionConfig.default.timeoutSeconds
    @State private var draftCloudMaxChunk = CloudTranscriptionConfig.default.maxChunkSeconds

    private var draftCloudConfig: CloudTranscriptionConfig {
        CloudTranscriptionConfig(
            baseURL: draftCloudBaseURL,
            model: draftCloudModel,
            language: draftCloudLanguage,
            sendsGlossary: draftCloudSendsGlossary,
            timeoutSeconds: draftCloudTimeout,
            maxChunkSeconds: draftCloudMaxChunk,
            maxUploadBytes: CloudTranscriptionConfig.default.maxUploadBytes
        )
    }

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
                    reminderSection
                    compatibilitySection
                    diagnosticsSection
                    aboutSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 36)
            }
            .scrollIndicators(.hidden)
            .sheet(isPresented: $showLog) {
                DiagnosticLogView()
            }
            .onAppear {
                cacheBytes = TopicClipCache.shared.totalBytes()
                loadCloudDraft()
            }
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
            sectionTitle("录音与转写")

            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    modeSwitch
                    Text(settings.transcriptionMode.caption)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                    if settings.transcriptionMode == .cloud && !settings.isCloudConfigured {
                        Label("云端转写尚未配置完整：请在下方填写 Base URL、API Key 与模型；未配置前转写会自动改用本机引擎，不会丢失录音。", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)

                if settings.transcriptionMode == .cloud {
                    Divider().opacity(0.45).padding(.leading, 14)
                    cloudConfigPanel
                }

                Divider().opacity(0.45).padding(.leading, 14)

                HStack(spacing: 10) {
                    rowIcon("text.badge.checkmark")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("自动转写新录音")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text(settings.autoTranscribe
                             ? "收到的录音会自动转写并更新当日话题"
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

            sectionTitle("识别优化")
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

    // MARK: - 云端转写配置

    private var cloudConfigPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                rowIcon("cloud")
                Text("云端服务配置")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                if settings.isCloudConfigured {
                    Label("已配置", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.accent)
                } else {
                    Text("未配置")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Text("支持 OpenAI 兼容的 /audio/transcriptions 接口（如 OpenAI、兼容网关或自建服务）。音频与可选术语会发送到该服务，可能产生费用，请确认信任此服务商。API Key 只保存在本机钥匙串，不随 iCloud 同步，也不写入日志。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            cloudField(title: "Base URL", prompt: "https://api.openai.com/v1", text: $draftCloudBaseURL, keyboard: .URL)
            if let endpoint = draftCloudConfig.validatedEndpoint {
                Text("请求地址：\(endpoint.absoluteString)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            } else if !draftCloudBaseURL.isEmpty {
                Label("地址无效：需要 https:// 开头（本机调试可用 http://localhost）", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("API Key")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if showCloudKey {
                        TextField("sk-…", text: $cloudAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("sk-…", text: $cloudAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Button {
                        showCloudKey.toggle()
                    } label: {
                        Image(systemName: showCloudKey ? "eye.slash" : "eye")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showCloudKey ? "隐藏 API Key" : "显示 API Key")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            cloudField(title: "模型", prompt: "gpt-4o-transcribe", text: $draftCloudModel, keyboard: .default)
            cloudField(title: "语言", prompt: "zh（留空自动识别）", text: $draftCloudLanguage, keyboard: .default)

            Toggle(isOn: $draftCloudSendsGlossary) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("发送转写术语表")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink)
                    Text("把上方术语表作为 prompt 发送，帮助识别专有名词")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(Theme.accent)

            Stepper(value: $draftCloudTimeout, in: 30...600, step: 30) {
                Text("请求超时：\(Int(draftCloudTimeout)) 秒")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink)
            }
            Stepper(value: $draftCloudMaxChunk, in: 30...900, step: 30) {
                Text("单段上传最长：\(Int(draftCloudMaxChunk)) 秒（超长录音自动分片）")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink)
            }

            HStack(spacing: 10) {
                Button {
                    saveCloudConfig()
                } label: {
                    Text("保存配置")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Theme.accent.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    testCloudConnection()
                } label: {
                    HStack(spacing: 5) {
                        if cloudTestState == .testing {
                            ProgressView().controlSize(.mini)
                        }
                        Text(cloudTestState == .testing ? "测试中…" : "保存并测试连接")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.accent.opacity(settings.isCloudConfigured ? 1 : 0.45), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(cloudTestState == .testing)
            }

            switch cloudTestState {
            case .idle:
                EmptyView()
            case .testing:
                Text("正在用一段合成提示音验证连接…")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            case .success(let message):
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            case .failure(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("启用云端转写后，新到和重转的录音会按当前配置上传识别；配置完整但服务请求失败时保留原音频并提示原因，不会自动改走本机；尚未配置完整时暂用本机引擎。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        // 换到另一个目标端点时，Key 草稿改为该端点自己的凭据（没有则留空），
        // 不会把旧地址的 Key 带过去保存或发送给新服务。
        .onChange(of: draftCloudConfig.validatedEndpoint) { _, newEndpoint in
            cloudAPIKey = CloudCredentialStore.load(for: newEndpoint)
        }
    }

    private func cloudField(
        title: String,
        prompt: String,
        text: Binding<String>,
        keyboard: UIKeyboardType
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .font(.system(size: 13))
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    /// 用当前生效配置填充草稿（打开设置页或提交成功后调用）。
    private func loadCloudDraft() {
        draftCloudBaseURL = settings.cloudBaseURL
        draftCloudModel = settings.cloudModel
        draftCloudLanguage = settings.cloudLanguage
        draftCloudSendsGlossary = settings.cloudSendsGlossary
        draftCloudTimeout = settings.cloudTimeoutSeconds
        draftCloudMaxChunk = settings.cloudMaxChunkSeconds
        cloudAPIKey = settings.cloudCredential
    }

    /// 校验草稿 → 把 Key 写入该端点对应的钥匙串位置 → 一次性提交整份配置。
    /// 任一步失败都不改动当前生效配置。
    private func commitCloudDraft(requireKey: Bool) -> Bool {
        guard let endpoint = draftCloudConfig.validatedEndpoint else {
            cloudTestState = .failure("Base URL 无效：需要 https:// 开头（本机调试可用 http://localhost）")
            return false
        }
        let trimmedModel = draftCloudModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            cloudTestState = .failure("请填写模型名称")
            return false
        }
        let trimmedKey = cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if requireKey && trimmedKey.isEmpty {
            cloudTestState = .failure("请填写 API Key")
            return false
        }
        guard CloudCredentialStore.save(trimmedKey, for: endpoint.absoluteString) else {
            cloudTestState = .failure("API Key 保存到钥匙串失败，请重试（原配置未改动）")
            return false
        }
        var committed = draftCloudConfig
        committed.model = trimmedModel
        committed.baseURL = draftCloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        committed.language = draftCloudLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.commitCloudConfig(committed)
        cloudTestGeneration += 1
        // 重新按生效配置同步草稿（例如语言留空、地址去空格）。
        draftCloudBaseURL = committed.baseURL
        draftCloudModel = committed.model
        draftCloudLanguage = committed.language
        return true
    }

    private func saveCloudConfig() {
        if commitCloudDraft(requireKey: false) {
            cloudTestState = .idle
        }
    }

    private func testCloudConnection() {
        guard commitCloudDraft(requireKey: true) else { return }
        cloudTestGeneration += 1
        let generation = cloudTestGeneration
        cloudTestState = .testing
        let config = settings.cloudConfig
        let key = settings.cloudCredential
        Task { @MainActor in
            do {
                let message = try await CloudTranscriber.testConnection(config: config, apiKey: key)
                guard generation == cloudTestGeneration else { return }
                cloudTestState = .success(message)
            } catch {
                guard generation == cloudTestGeneration else { return }
                cloudTestState = .failure(error.localizedDescription)
            }
        }
    }

    private var modeSwitch: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("转写方式")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("当前：\(settings.transcriptionMode.label)")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Theme.accent)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("当前选择的转写方式：\(settings.transcriptionMode.label)")
            }

            HStack(spacing: 8) {
                ForEach(AppSettings.TranscriptionMode.allCases) { mode in
                    let selected = settings.transcriptionMode == mode
                    Button {
                        selectMode(mode)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: modeIcon(mode))
                                .font(.system(size: 16, weight: .semibold))
                                .frame(height: 20)
                            Text(mode.label)
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 10, weight: .semibold))
                                .opacity(selected ? 1 : 0.35)
                        }
                        .foregroundStyle(selected ? Color.white : Theme.ink.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(selected ? Theme.accent : Color(.tertiarySystemFill))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Theme.accent : Theme.ink.opacity(0.08), lineWidth: selected ? 1.5 : 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mode.label)
                    .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
                    .accessibilityValue(selected ? "已选中" : "未选中")
                }
            }
        }
    }

    private func selectMode(_ mode: AppSettings.TranscriptionMode) {
        guard settings.transcriptionMode != mode else { return }
        withAnimation(.snappy(duration: 0.2)) {
            settings.transcriptionMode = mode
        }
    }

    private func modeIcon(_ mode: AppSettings.TranscriptionMode) -> String {
        switch mode {
        case .local: return "iphone"
        case .system: return "waveform"
        case .cloud: return "cloud"
        }
    }

    // MARK: - 语义整理（端侧 Qwen3-4B / MLX）

    private var semanticSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("本机语义模型")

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

    // MARK: - 记忆与承诺

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("记忆与承诺")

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
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    // MARK: - 提醒事项

    private var reminderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("提醒事项")

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    rowIcon("checklist")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("自动写入提醒事项")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text("新记下的承诺自动写入 Apple 提醒事项；历史承诺不批量写入。与手机到手表的话题、承诺同步互不影响。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle("", isOn: $settings.autoSyncCommitments)
                        .labelsHidden()
                        .tint(Theme.accent)
                        .accessibilityLabel("自动写入提醒事项")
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
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    // MARK: - 设备与兼容性

    private var compatibilitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("设备与兼容性")

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    rowIcon("applewatch")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Apple Watch 同步")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text(store.legacyWatchDetected
                             ? "检测到旧版手表数据；更新手表 App 后可使用新的承诺识别规则。"
                             : "手表连接后自动同步录音、转写与承诺；本机加入的承诺会先保存在手机，等手表连接后自动同步。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider().opacity(0.45).padding(.leading, 14)

                HStack(spacing: 10) {
                    rowIcon("cpu")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("本机语义模型")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text("Qwen3-4B 在本机运行，不需要 Apple 智能；未能就绪时可在上方下载或重试。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    // MARK: - 数据与诊断

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("数据与诊断")

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    rowIcon("waveform.path.ecg")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("话题语音切片缓存")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Text(cacheStatus ?? "已缓存 \(Self.byteText(cacheBytes))，最多保留 256 MB；超出按最近最少使用自动清理，清除后可按需重新生成。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("清除缓存") {
                        TopicClipCoordinator.shared.invalidateAll()
                        cacheBytes = TopicClipCache.shared.totalBytes()
                        cacheStatus = "已清除话题语音缓存，可随时重新生成。"
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.pending)
                    .buttonStyle(.plain)
                    .disabled(cacheBytes == 0)
                    .accessibilityLabel("清除话题语音切片缓存")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider().opacity(0.45).padding(.leading, 14)

                Button {
                    showLog = true
                } label: {
                    HStack(spacing: 10) {
                        rowIcon("doc.text.magnifyingglass")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("运行日志")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.ink)
                            Text("查看录音同步、转写、话题整理、语音切片与漫画的运行记录（已脱敏，保留 7 天）。")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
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
                .buttonStyle(.plain)
                .accessibilityLabel("查看运行日志")

                Divider().opacity(0.45).padding(.leading, 14)

                Button {
                    ShareFileStore.removeAll()
                    cacheStatus = "已清理临时分享文件，不影响缓存切片与录音原件。"
                } label: {
                    HStack(spacing: 10) {
                        rowIcon("trash")
                        Text("清理临时分享文件")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清理临时分享文件")
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }

    private static func byteText(_ bytes: Int) -> String {
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    // MARK: - 关于

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("关于")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    rowIcon("lock.shield")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Athos \(AppVersion.display)")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("录音、转写、话题整理与每日漫画都在本机处理；设置项集中在此页，由录音页右上角进入。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Athos 版本 \(AppVersion.current)，本机处理")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }
}
