#if os(macOS)
import AVFoundation

/// macOS 命令行回归专用的最小 `AVAudioSession` 替身：
/// 真实 `AudioCaptureEngine.start()` 在模拟器/真机才调用这些接口，本回归只走
/// `beginSession` / `process` / `stop` 与 `stop()` 中的失活调用，不接触真实音频硬件。
struct AVAudioSession {
    struct Category {
        static let record = Category()
    }
    struct Mode {
        static let measurement = Mode()
    }
    struct CategoryOptions: OptionSet {
        let rawValue: Int
        init(rawValue: Int) { self.rawValue = rawValue }
        static let notifyOthersOnDeactivation = CategoryOptions(rawValue: 1 << 0)
    }

    private static let instance = AVAudioSession()
    static func sharedInstance() -> AVAudioSession { instance }

    func setCategory(_ category: Category, mode: Mode, options: CategoryOptions) throws {}
    func setActive(_ active: Bool, options: CategoryOptions = []) throws {}
}
#endif
