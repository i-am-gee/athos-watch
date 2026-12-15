import Foundation

/// 手机端设置（设置页）。每个开关都真实生效，不摆装饰：
///
/// - `transcriptionMode`：本机转写（iOS 26 `SpeechAnalyzer` 端侧）/ 系统转写
///   （跳过端侧长音频引擎，直接走 `SFSpeechRecognizer` 的系统服务）；`LocalTranscriber.transcribe` 读它。
/// - `autoTranscribe`：关掉后新到的录音只落盘、不回执后自动转写，留在「待转写」；
///   重新打开时 `PhoneLink.transcribePending()` 会把积压的补转。
/// - `memoryRange`：首页时间线只展示这个时段内记下的承诺与录音的活动柱
///   （默认全天，避免晚上的话被藏起来）；可切 08:00-18:00 / 09:00-21:00。
/// - `writeReminders`：关掉后点「确认承诺」只改账本状态，不写系统提醒事项。
@MainActor
final class AppSettings: ObservableObject {

    static let shared = AppSettings()

    private let defaults: UserDefaults

    enum TranscriptionMode: String, CaseIterable, Identifiable {
        case local
        case system

        var id: String { rawValue }

        var label: String { self == .local ? "本机转写" : "系统转写" }

        var caption: String {
            self == .local
                ? "iOS 26 端侧长音频模型，录音不离开这台手机"
                : "改用系统语音服务做识别，需要网络时由系统决定"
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

    @Published var writeReminders: Bool {
        didSet {
            guard oldValue != writeReminders else { return }
            defaults.set(writeReminders, forKey: Keys.reminders)
        }
    }

    private enum Keys {
        static let mode = "athos.settings.transcriptionMode"
        static let auto = "athos.settings.autoTranscribe"
        static let range = "athos.settings.memoryRange"
        static let reminders = "athos.settings.writeReminders"
    }

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        transcriptionMode = TranscriptionMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .local
        autoTranscribe = defaults.object(forKey: Keys.auto) as? Bool ?? true
        memoryRange = MemoryRange(rawValue: defaults.string(forKey: Keys.range) ?? "") ?? .allDay
        writeReminders = defaults.object(forKey: Keys.reminders) as? Bool ?? true
    }
}
