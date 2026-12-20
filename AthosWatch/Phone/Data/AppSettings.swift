import Foundation

/// 手机端设置（设置页）。每个开关都真实生效，不摆装饰：
///
/// - `transcriptionMode`：本机转写（WhisperKit large-v3 端侧，失败时回退 Apple 端侧识别）/ 系统转写
///   （跳过端侧长音频引擎，直接走 `SFSpeechRecognizer` 的系统服务）；`LocalTranscriber.transcribe` 读它。
/// - `autoTranscribe`：关掉后新到的录音只落盘、不回执后自动转写，留在「待转写」；
///   重新打开时 `PhoneLink.transcribePending()` 会把积压的补转。
/// - `memoryRange`：首页时间线只展示这个时段内记下的承诺与录音的活动柱
///   （默认全天，避免晚上的话被藏起来）；可切 08:00-18:00 / 09:00-21:00。
/// - `autoSyncCommitments`：默认关闭。用户主动开启后，新记下的承诺自动写入
///   Apple 提醒事项；已记录的历史承诺不批量写入。关闭后停止后续同步，不删已有提醒。
/// - `transcriptionGlossary`：转写术语表（每行/逗号分隔，最多 100 个）。作为 Apple
///   端侧识别（SpeechAnalyzer / SFSpeechRecognizer）的上下文提示，减少专有名词、
///   英文缩写与同音字的误识别；WhisperKit 不走 promptTokens（会破坏词级时间戳）。
@MainActor
final class AppSettings: ObservableObject {

    static let shared = AppSettings()

    private let defaults: UserDefaults

    enum TranscriptionMode: String, CaseIterable, Identifiable {
        case local
        case system
        case cloud

        var id: String { rawValue }

        var label: String {
            switch self {
            case .local: return "本机转写"
            case .system: return "系统转写"
            case .cloud: return "云端转写"
            }
        }

        var caption: String {
            switch self {
            case .local:
                return "Whisper large-v3 端侧模型（首次使用下载约 620MB），录音不离开这台手机"
            case .system:
                return "改用系统语音服务做识别，需要网络时由系统决定"
            case .cloud:
                return "上传录音到你配置的云端语音服务（OpenAI 兼容接口），识别速度取决于网络与服务"
            }
        }
    }

    enum MemoryRange: String, CaseIterable, Identifiable {
        case allDay
        case workHours
        case dayHours

        var id: String { rawValue }

        var label: String {
            switch self {
            case .allDay: return "全天"
            case .workHours: return "08:00-18:00"
            case .dayHours: return "09:00-21:00"
            }
        }

        var startHour: Int {
            switch self {
            case .allDay: return 0
            case .workHours: return 8
            case .dayHours: return 9
            }
        }

        var endHour: Int {
            switch self {
            case .allDay: return 24
            case .workHours: return 18
            case .dayHours: return 21
            }
        }
    }

    @Published var transcriptionMode: TranscriptionMode {
        didSet {
            guard oldValue != transcriptionMode else { return }
            defaults.set(transcriptionMode.rawValue, forKey: Keys.mode)
        }
    }

    @Published var autoTranscribe: Bool {
        didSet {
            guard oldValue != autoTranscribe else { return }
            defaults.set(autoTranscribe, forKey: Keys.auto)
            if autoTranscribe {
                PhoneLink.shared.transcribePending()
            }
        }
    }

    @Published var memoryRange: MemoryRange {
        didSet {
            guard oldValue != memoryRange else { return }
            defaults.set(memoryRange.rawValue, forKey: Keys.range)
        }
    }

    /// 自动同步答应的事（默认关闭）。旧的「确认后写入提醒事项」不再等价于同意自动导出。
    @Published var autoSyncCommitments: Bool {
        didSet {
            guard oldValue != autoSyncCommitments else { return }
            defaults.set(autoSyncCommitments, forKey: Keys.autoSync)
            if autoSyncCommitments {
                ReminderSyncCoordinator.shared.enableFromUser()
            } else {
                ReminderSyncCoordinator.shared.stop()
            }
        }
    }

    // MARK: - 云端转写配置（API Key 存钥匙串，不在此处持久化）

    @Published var cloudBaseURL: String {
        didSet {
            guard oldValue != cloudBaseURL else { return }
            defaults.set(cloudBaseURL, forKey: Keys.cloudBaseURL)
        }
    }

    @Published var cloudModel: String {
        didSet {
            guard oldValue != cloudModel else { return }
            defaults.set(cloudModel, forKey: Keys.cloudModel)
        }
    }

    @Published var cloudLanguage: String {
        didSet {
            guard oldValue != cloudLanguage else { return }
            defaults.set(cloudLanguage, forKey: Keys.cloudLanguage)
        }
    }

    @Published var cloudSendsGlossary: Bool {
        didSet {
            guard oldValue != cloudSendsGlossary else { return }
            defaults.set(cloudSendsGlossary, forKey: Keys.cloudSendsGlossary)
        }
    }

    @Published var cloudTimeoutSeconds: Double {
        didSet {
            guard oldValue != cloudTimeoutSeconds else { return }
            defaults.set(cloudTimeoutSeconds, forKey: Keys.cloudTimeout)
        }
    }

    @Published var cloudMaxChunkSeconds: Double {
        didSet {
            guard oldValue != cloudMaxChunkSeconds else { return }
            defaults.set(cloudMaxChunkSeconds, forKey: Keys.cloudMaxChunk)
        }
    }

    var cloudConfig: CloudTranscriptionConfig {
        CloudTranscriptionConfig(
            baseURL: cloudBaseURL,
            model: cloudModel,
            language: cloudLanguage,
            sendsGlossary: cloudSendsGlossary,
            timeoutSeconds: cloudTimeoutSeconds,
            maxChunkSeconds: cloudMaxChunkSeconds,
            maxUploadBytes: CloudTranscriptionConfig.default.maxUploadBytes
        )
    }

    /// 当前配置对应的钥匙串凭据（按端点隔离，改地址后不会沿用旧地址的 Key）。
    var cloudCredential: String {
        CloudCredentialStore.load(for: cloudConfig.validatedEndpoint)
    }

    /// 当前云端配置是否可用（地址合法、模型与 API Key 已填写）。
    var isCloudConfigured: Bool {
        cloudConfig.isConfigured(apiKey: cloudCredential)
    }

    /// 一次性提交整份云端配置（草稿校验通过、对应端点的 Key 写入成功后再调用）。
    func commitCloudConfig(_ config: CloudTranscriptionConfig) {
        cloudBaseURL = config.baseURL
        cloudModel = config.model
        cloudLanguage = config.language
        cloudSendsGlossary = config.sendsGlossary
        cloudTimeoutSeconds = config.timeoutSeconds
        cloudMaxChunkSeconds = config.maxChunkSeconds
    }

    /// 转写术语表原文（设置页直接编辑；解析规则见 `TranscriptionGlossary.parse`）。
    @Published var transcriptionGlossary: String {
        didSet {
            guard oldValue != transcriptionGlossary else { return }
            defaults.set(transcriptionGlossary, forKey: Keys.glossary)
        }
    }

    /// 当前生效的术语（去重、限长、限数）。
    var transcriptionTerms: [String] {
        TranscriptionGlossary.parse(transcriptionGlossary)
    }

    private enum Keys {
        static let mode = "athos.settings.transcriptionMode"
        static let auto = "athos.settings.autoTranscribe"
        static let range = "athos.settings.memoryRange"
        static let autoSync = "athos.settings.autoSyncCommitments"
        static let glossary = "athos.settings.transcriptionGlossary"
        static let cloudBaseURL = "athos.settings.cloudBaseURL"
        static let cloudModel = "athos.settings.cloudModel"
        static let cloudLanguage = "athos.settings.cloudLanguage"
        static let cloudSendsGlossary = "athos.settings.cloudSendsGlossary"
        static let cloudTimeout = "athos.settings.cloudTimeout"
        static let cloudMaxChunk = "athos.settings.cloudMaxChunk"
    }

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        transcriptionMode = TranscriptionMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .local
        autoTranscribe = defaults.object(forKey: Keys.auto) as? Bool ?? true
        memoryRange = MemoryRange(rawValue: defaults.string(forKey: Keys.range) ?? "") ?? .allDay
        autoSyncCommitments = defaults.object(forKey: Keys.autoSync) as? Bool ?? false
        transcriptionGlossary = defaults.string(forKey: Keys.glossary) ?? TranscriptionGlossary.defaultText
        let cloudDefault = CloudTranscriptionConfig.default
        cloudBaseURL = defaults.string(forKey: Keys.cloudBaseURL) ?? cloudDefault.baseURL
        cloudModel = defaults.string(forKey: Keys.cloudModel) ?? cloudDefault.model
        cloudLanguage = defaults.string(forKey: Keys.cloudLanguage) ?? cloudDefault.language
        cloudSendsGlossary = defaults.object(forKey: Keys.cloudSendsGlossary) as? Bool ?? cloudDefault.sendsGlossary
        cloudTimeoutSeconds = defaults.object(forKey: Keys.cloudTimeout) as? Double ?? cloudDefault.timeoutSeconds
        cloudMaxChunkSeconds = defaults.object(forKey: Keys.cloudMaxChunk) as? Double ?? cloudDefault.maxChunkSeconds
    }
}
