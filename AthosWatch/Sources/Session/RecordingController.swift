import AVFoundation
import Combine
import Foundation
#if os(watchOS)
import WatchKit
#endif

@MainActor
final class RecordingController: ObservableObject {

    // MARK: 运行状态
    @Published private(set) var isRunning = false
    @Published private(set) var gateState: GateState = .idle
    @Published private(set) var levelDBFS: Float = -80
    @Published private(set) var noiseFloorDBFS: Float = -60
    @Published private(set) var openThresholdDBFS: Float = -48
    @Published private(set) var dutyCycle: Double = 0
    @Published private(set) var recordedSeconds: Double = 0
    /// 当前这一段的已录时长，用于主屏那圈进度弧
    @Published private(set) var segmentSeconds: Double = 0
    /// 本次监听已经跑了多久（引擎处理过的音频长度，不是墙上时钟）。
    /// 门控没开门时它是唯一会动的数，主屏那个大时钟在录音期间就显示它。
    @Published private(set) var sessionSeconds: Double = 0
    /// 上一轮停下来的结果，用来告诉用户「这轮是录到了，还是一个片段都没产生」
    @Published private(set) var lastSessionSeconds: Double = 0
    @Published private(set) var lastSessionProducedSegments = true
    @Published private(set) var segmentCount: Int = 0
    @Published private(set) var droppedBuffers: Int = 0
    @Published private(set) var estimatedPctPerHour: Double = 0
    @Published var errorMessage: String?

    /// 开场阈值相对噪声底的偏移。调低更灵敏但更费电、更容易录进噪声。
    /// 界面上没有入口（46mm 屏留给状态表达），用启动参数调：
    /// `-sensitivity 8` / `-closeDwell 1.5`，见 tools/preview.sh。
    @Published var sensitivityOffsetDB: Float = 12 { didSet { pushConfig() } }

    /// 收场驻留时长。语义是「多久没有声音算这场说完了」，不是「句子间隔」。
    ///
    /// 从 2 秒提到 45 秒：2 秒会把每次呼吸、每个思考停顿都切成新片，
    /// 一片一句话，手机拿到的都是断章，谈不上「整体理解」。
    /// 45 秒以内回到说话仍算同一场。
    @Published var closeDwellSeconds: Double = 45 { didSet { pushConfig() } }

    private let capture = AudioCaptureEngine()
    #if os(watchOS)
    private let runtime = RecordingRuntime()
    #endif
    private var config = SonicGateConfig()
    private var ledger = PowerLedger()
    private var ticker: Timer?
    private var interruptionObserver: NSObjectProtocol?

    init() {
        bind()
        observeInterruptions()
        applyLaunchOverrides()
        #if DEBUG
        // 仅用于模拟器自动化验证：以 -autostart 启动时自动开始监听
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-autostart") {
            Task { await start() }
        }
        if args.contains("-synthetic") {
            Task { await startSynthetic() }
        }
        if args.contains("-transcribeTest") {
            Task { await Self.runTranscribeProbe() }
        }
        #endif
    }

    /// 从启动参数读取门控参数。手表上没有设置界面，调阈值只能靠这个：
    ///   -sensitivity 8      开场阈值 = 噪声底 + 8 dB（默认 12，越小越灵敏）
    ///   -closeDwell 1.5     静音 1.5 秒收场（默认 2.0）
    private func applyLaunchOverrides() {
        let args = ProcessInfo.processInfo.arguments
        if let value = Self.doubleValue(after: "-sensitivity", in: args) {
            // 下限 3 dB：再低噪声底自身的抖动就会触发开门。
            sensitivityOffsetDB = Float(min(max(value, 3), 40))
        }
        if let value = Self.doubleValue(after: "-closeDwell", in: args) {
            closeDwellSeconds = min(max(value, 0.5), 10)
        }
        // 绝对门限也要能在真机上现调，否则每次试都要重新构建安装一轮。
        // 下限 -75：再往下噪声底自身的抖动就会反复推开门。
        if let value = Self.doubleValue(after: "-absGate", in: args) {
            config.absoluteGateDBFS = Float(min(max(value, -75), -40))
            LinkLog.write(String(format: "启动参数：绝对门限 absGate=%.1f dBFS", config.absoluteGateDBFS))
        }
        // 切片长度。默认 600 秒（10 分钟），真机上想快速验「满一片会不会自动
        // 收尾并传输」就把它调短，比如 `-chunk 40`。下限 5 秒，再短就不是切片了。
        if let value = Self.doubleValue(after: "-chunk", in: args) {
            config.maxSegmentSeconds = min(max(value, 5), 600)
            LinkLog.write(String(format: "启动参数：切片 chunk=%.0f 秒", config.maxSegmentSeconds))
        }
        // init 阶段给存储属性赋值不会触发 didSet，需要手动推一次。
        pushConfig()
        if args.contains("-sensitivity") || args.contains("-closeDwell") {
            AudioCaptureEngine.trace(
                String(format: "launch overrides: open=floor+%.1fdB closeDwell=%.2fs absGate=%.1fdB",
                       sensitivityOffsetDB, closeDwellSeconds, config.absoluteGateDBFS)
            )
        }
    }

    private static func doubleValue(after flag: String, in args: [String]) -> Double? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return Double(args[index + 1])
    }

    #if DEBUG
    /// 探针：对最新一段录音跑系统语音识别，结果写 Documents/transcribe-probe.log。
    /// 目的只有一个——确认 watchOS 上这条转写路径真的能用，而不是查文档查出来的。
    static func runTranscribeProbe() async {
        let dir = SegmentInfo.directory
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        )) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        guard let latest = files.last else {
            probeLog("没有可转写的文件")
            return
        }

        let name = latest.lastPathComponent
        do {
            let result = try await RemoteTranscriber.transcribe(url: latest)
            probeLog("转写 OK \(name) → \(result.text.prefix(120))")
            for todo in result.todos {
                probeLog("  待办：\(todo.title)  截止=\(todo.due.map { "\($0)" } ?? "无")")
            }
        } catch {
            probeLog("转写 FAIL \(name) → \(error.localizedDescription)")
        }

        // 说明：手表端无法写提醒事项。watchOS SDK 里 EKEventStore 的
        // saveReminder / saveEvent / saveCalendar / commit 全部标了 __WATCHOS_PROHIBITED，
        // 所以「手表自己建待办」在系统层面就不成立，只能由服务端或 iPhone 侧落。
    }

    static func probeLog(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let url = SegmentInfo.directory
            .deletingLastPathComponent()
            .appendingPathComponent("transcribe-probe.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        print("[PROBE] \(message)")
    }
    #endif

    #if DEBUG
    /// 模拟器验证通路：合成音频不经过麦克风，因此不弹权限框。
    /// 目的是把「门控 → 切段 → AAC 写盘」这条链路单独跑通，不让权限对话框卡住自动化。
    private func startSynthetic() async {
        AudioCaptureEngine.trace("startSynthetic args=\(ProcessInfo.processInfo.arguments)")
        pushConfig()
        // 注意：这里绝对不能启动引擎。模拟器没有麦克风，tap 会持续产出全零缓冲，
        // 每帧电平 -140 dBFS 判定为静音，把门控的 aboveSeconds 反复清零，
        // 导致合成语音永远累积不满驻留时间。
        ledger.begin()
        recordedSeconds = 0
        segmentCount = 0
        droppedBuffers = 0
        isRunning = true
        startTicker()
        try? await Task.sleep(nanoseconds: 300_000_000)
        // 默认 12 秒够验证门控与切段，但验证「后台心跳」需要跨过 30 秒那个阈值，
        // 所以给一个可调的时长：-syntheticSeconds 45。
        let seconds = Self.doubleValue(after: "-syntheticSeconds", in: ProcessInfo.processInfo.arguments) ?? 12
        capture.runSyntheticPass(totalSeconds: seconds)
    }
    #endif

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    // MARK: - 对外操作

    func toggle() {
        if isRunning {
            stop()
        } else {
            Task { await start() }
        }
    }

    func start() async {
        guard !isRunning else { return }
        guard await requestMicrophonePermission() else {
            errorMessage = "麦克风权限被拒绝，请到「设置 → 隐私 → 麦克风」中允许 Athos。"
            return
        }

        pushConfig()
        do {
            try capture.start()
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        ledger.begin()
        recordedSeconds = 0
        segmentCount = 0
        droppedBuffers = 0
        sessionSeconds = 0
        isRunning = true
        #if os(watchOS)
        // 先申请后台保活再开表盘计时，否则手腕一放音频就断。
        runtime.start()
        #endif
        startTicker()
    }

    func stop() {
        guard isRunning else { return }
        // 收片改成按 10 分钟 + 手动停止两处触发后，「用户按停止」就是最常见的
        // 收片时机。引擎同步返回最后一片的元数据，这里当场记账，界面才能立刻
        // 回答「这一轮录到了没有」，也才能立刻把它发出去。
        let flushed = capture.stop()
        stopTicker()
        if let flushed {
            ledger.noteSegment(duration: flushed.duration)
            recordedSeconds = ledger.recordedSeconds
            segmentCount = ledger.segmentCount
        }
        // 停之前先把这轮的账结掉：引擎在 stop() 里会把样本数清零，
        // 读晚了就只剩 0，界面也就没法回答「刚才到底录到没有」。
        lastSessionSeconds = sessionSeconds
        lastSessionProducedSegments = segmentCount > 0
        isRunning = false
        gateState = .idle
        dutyCycle = 0
        segmentSeconds = 0
        #if os(watchOS)
        runtime.stop()
        #endif
    }

    // MARK: - 权限

    private func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    // MARK: - 事件绑定

    private func bind() {
        capture.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .level(let reading), .opened(let reading), .closed(let reading), .rotated(let reading):
                self.apply(reading)
            }
        }

        capture.onSegment = { [weak self] info in
            guard let self else { return }
            self.ledger.noteSegment(duration: info.duration)
            self.recordedSeconds = self.ledger.recordedSeconds
            self.segmentCount = self.ledger.segmentCount
        }

        capture.onError = { [weak self] message in
            self?.errorMessage = message
        }
    }

    private func apply(_ reading: GateReading) {
        gateState = reading.state
        levelDBFS = reading.levelDBFS
        noiseFloorDBFS = reading.noiseFloorDBFS
        openThresholdDBFS = reading.openThresholdDBFS
        dutyCycle = reading.dutyCycle
        droppedBuffers = capture.droppedBuffers
        // 这次监听跑了多久，直接问引擎要样本数：只要音频在流，它就在涨。
        // 用它而不是自己记时间，是因为「数字在动」本身要证明麦克风真的有输入。
        sessionSeconds = capture.sessionSeconds
        // 已录时长要含「当前这段还没关闭」的部分，否则录音中会一直显示 0
        recordedSeconds = ledger.recordedSeconds
            + (reading.state == .recording ? reading.segmentSeconds : 0)
        // 进度弧跟的是**切片墙钟**，不是说话时长：切片按 10 分钟一刀切，
        // 用说话时长会让弧在半场会时就绕满一圈，看着像马上要停。
        segmentSeconds = reading.chunkSeconds
    }

    private func pushConfig() {
        config.openAboveFloorDB = sensitivityOffsetDB
        config.closeDwellSeconds = closeDwellSeconds
        capture.updateConfig(config)
    }

    private func startTicker() {
        stopTicker()
        ticker = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.estimatedPctPerHour = self.ledger.estimatedBatteryRate()
                self.dutyCycle = self.ledger.dutyCycle()
            }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: - 中断

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleInterruption(notification)
            }
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        switch type {
        case .began:
            // 来电或他人抢麦：录音已经物理中断，如实标记而不是假装还在录
            gateState = .idle
            errorMessage = "录音被来电或其他应用中断，已保留中断前的内容。"
        case .ended:
            guard isRunning else { return }
            let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map {
                AVAudioSession.InterruptionOptions(rawValue: $0)
            }
            if options?.contains(.shouldResume) ?? true {
                capture.resumeAfterInterruption()
                errorMessage = nil
            }
        @unknown default:
            break
        }
    }
}

#if os(watchOS)
/// 后台录音保活。
///
/// 手腕一放下 watchOS 就把前台 App 挂起，音频随之停——这正是之前「命令拉起
/// 的 App 六秒后就没动静」的原因。要连续录到 10 分钟，必须显式申请一个
/// extended runtime session（self-care 类型），它允许 App 在退到后台后继续
/// 运行并保持音频采集。到期或失效都写进链路日志，不靠猜。
@MainActor
final class RecordingRuntime: NSObject, WKExtendedRuntimeSessionDelegate {

    private var session: WKExtendedRuntimeSession?
    private var pendingStart = false
    private var activationObserver: NSObjectProtocol?

    func start() {
        guard session == nil else { return }

        // 系统有一条硬规矩：会话必须在 App **处于 active 状态**、且尚未
        // resignActive 的时候启动。否则报
        //   "The app must be active and before applicationWillResignActive
        //    to start or schedule a WKExtendedRuntimeSession."
        // 实测：用 devicectl 无界面拉起时这条必中（App 起来了但屏幕没亮、
        // 状态不是 active）；用户亲手点球时是 active，能直接成功。
        // 所以这里不放弃，改成排队——下次 active 一定会来。
        guard WKExtension.shared().applicationState == .active else {
            if !pendingStart {
                LinkLog.write("后台会话：App 不在 active，排队等激活后再启动")
                pendingStart = true
            }
            observeActivation()
            return
        }
        begin()
    }

    func stop() {
        pendingStart = false
        removeActivationObserver()
        guard let session else { return }
        session.invalidate()
        self.session = nil
        LinkLog.write("后台会话：主动结束")
    }

    private func begin() {
        guard session == nil else { return }
        let made = WKExtendedRuntimeSession()
        made.delegate = self
        session = made
        made.start()
        LinkLog.write("后台会话：请求启动")
    }

    /// active 通知在 App 每次进前台都会来。挂上它，排队中的请求就能补上。
    private func observeActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: WKExtension.applicationDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pendingStart else { return }
                self.pendingStart = false
                self.removeActivationObserver()
                LinkLog.write("后台会话：App 已 active，补启动")
                self.begin()
            }
        }
    }

    private func removeActivationObserver() {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        // 到期时间要落日志：physical-therapy 会话上限 1 小时，
        // 「第 61 分钟为什么断了」只能靠这个数回答。
        let expires = extendedRuntimeSession.expirationDate?.description ?? "nil"
        LinkLog.write("后台会话：已运行 到期=\(expires)")
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        LinkLog.write("后台会话：即将到期")
    }

    nonisolated func extendedRuntimeSession(
        _ extendedRuntimeSession: WKExtendedRuntimeSession,
        didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
        error: Error?
    ) {
        LinkLog.write("后台会话：失效 reason=\(reason.rawValue) err=\(error?.localizedDescription ?? "-")")
    }
}
#endif
