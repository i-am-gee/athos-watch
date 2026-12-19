import Combine
import SwiftUI

@main
struct AthosPhoneApp: App {
    @StateObject private var store = PromiseStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 临时分享文件（语音片段 / 每日漫画）只在分享期间有效：启动时清掉超过 24 小时的残留。
        ShareFileStore.sweepStale()
        #if DEBUG
        // 隔离可写演示：承诺加入与话题语音分享只读写 Caches/AthosIsolatedDemo，不触碰真实数据。
        if ProcessInfo.processInfo.arguments.contains("-isolatedDemo") {
            let root = IsolatedDemoAudio.prepareRoot()
            ActionEditStore.shared.activateIsolatedDemo(root: root)
            CommandOutbox.shared.activateIsolatedDemo(root: root)
        }
        Self.runWhisperProbeIfRequested()
        Task { @MainActor in
            await LocalTopicModelStore.shared.runSmokeIfRequested()
        }
        #endif
    }

    #if DEBUG
    /// 验收用：`-whisperProbe <Documents/Probe 下的音频文件名>`，
    /// 直接跑完整的本机转写链路并把结果写到 Documents/whisper-probe.txt。
    private static func runWhisperProbeIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-whisperProbe"), index + 1 < args.count else { return }
        let name = args[index + 1]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let probe = documents.appendingPathComponent("Probe").appendingPathComponent(name)
        // 没建 Probe 目录时回退到 Inbox 副本，便于直接用真实录音做引擎对比
        let source = FileManager.default.fileExists(atPath: probe.path)
            ? probe
            : documents.appendingPathComponent("Received").appendingPathComponent(name)
        let output = documents.appendingPathComponent("whisper-probe.txt")
        let preferWhisper = args.contains("-whisperProbeOnly")
        Task { @MainActor in
            do {
                let outcome = try await LocalTranscriber.transcribe(url: source, preferWhisper: preferWhisper)
                let lines = outcome.sentences.map {
                    String(format: "[%.2f +%.2f] %@", $0.start, $0.duration, $0.text)
                }
                let report = "engine=\(outcome.engine)\ncomplete=\(outcome.audit.completeness.rawValue) gaps=\(outcome.audit.gaps.count)\n" + lines.joined(separator: "\n")
                try? report.write(to: output, atomically: true, encoding: .utf8)
                LinkLog.write("手机：WhisperProbe 完成 engine=\(outcome.engine) 句子=\(outcome.sentences.count) 完整度=\(outcome.audit.completeness.rawValue)")
            } catch {
                try? "ERROR: \(error)".write(to: output, atomically: true, encoding: .utf8)
                LinkLog.write("手机：WhisperProbe 失败 \(DiagnosticLogParser.errorCode(error))")
            }
        }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
                .tint(Theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                // 端侧语义模型权重约 2.3 GB：退后台时释放，避免长期驻留被系统回收。
                LocalTopicModelStore.shared.handleDidEnterBackground()
            case .active:
                LocalTopicModelStore.shared.handleWillEnterForeground()
                TopicStore.shared.refreshIdleTimer()
                // 前台恢复窗口：立即核查超时/只读重试与漏掉的创建回执（review R2-02）。
                CommandOutbox.shared.resume()
            default:
                break
            }
        }
    }
}

struct RootTabView: View {
    /// 支持启动参数：模拟器里没法脚本点击 TabBar，
    /// 直接让某一页成为首屏，截图和验收才有稳定的入口。
    @State private var selection = Self.initialTab
    @StateObject private var navigation = AppNavigation.shared

    private static var initialTab: Int {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-showAudio") { return 2 }
        if args.contains("-showSettings") || args.contains("-openSettings") { return 2 }
        if args.contains("-showReview") { return 3 }
        if args.contains("-showPromises") { return 1 }
        return 0
    }

    var body: some View {
        TabView(selection: $selection) {
            // 默认首页：按真实聊天话题展示完整时间线（不再按 10 分钟音频文件分段）。
            TopicTimelineView()
                .tabItem { Label("话题", systemImage: "text.bubble.fill") }
                .tag(0)

            PromiseHomeView()
                .tabItem { Label("承诺", systemImage: "checkmark.seal.fill") }
                .tag(1)

            // 录音放在中间：它是每天都会翻的东西，不是设置项。
            AudioLibraryView()
                .tabItem { Label("录音", systemImage: "waveform.circle.fill") }
                .tag(2)

            ReviewView()
                .tabItem { Label("复盘", systemImage: "photo.on.rectangle.angled") }
                .tag(3)
        }
        .onReceive(navigation.$route.compactMap { $0 }) { route in
            if (0..<4).contains(route.tab) {
                selection = route.tab
            }
        }
    }
}
