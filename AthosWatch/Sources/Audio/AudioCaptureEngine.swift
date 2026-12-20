import AVFoundation
import Foundation

/// 采集引擎：常开会话 → 逐帧过门控 → 仅在判定有人声时写盘。
///
/// 关键设计：
/// 1. 音频线程只做「转换 + 分帧 + 判定 + 入队」，不做磁盘 I/O；
/// 2. 所有写盘操作、以及**整轮会话的结算**都在独立串行队列执行；
/// 3. 维护 1.5s 预录环形缓冲，开门瞬间回吐，保证第一个字不被切掉。
final class AudioCaptureEngine {

    enum CaptureError: LocalizedError {
        case formatUnavailable
        case engineStartFailed(String)

        var errorDescription: String? {
            switch self {
            case .formatUnavailable:
                return "无法建立 16kHz 单声道目标格式"
            case .engineStartFailed(let reason):
                return "音频引擎启动失败：\(reason)"
            }
        }
    }

    /// 停止时的整轮结算结果（P1-R2-01）：包含本轮已经轮换过的全部有效片段，
    /// 不再依赖还挂在主线程队列上的异步回调。
    struct StopResult {
        let segments: [SegmentInfo]
        let issue: SegmentSaveIssue?

        var saveFailed: Bool { issue != nil }
    }

    private let engine = AVAudioEngine()
    private let gate: SonicGate
    private let writerQueue = DispatchQueue(label: "com.athos.writer", qos: .utility)
    private let directory: URL

    private var converter: AVAudioConverter?
    private var writer: SegmentWriter?
    private var preRoll: [AVAudioPCMBuffer] = []
    private var preRollFrames: AVAudioFramePosition = 0
    private var preRollLimitFrames: AVAudioFramePosition = 0
    private var pendingWrites = 0
    private var frameCounter = 0
    private(set) var droppedBuffers = 0

    // MARK: 会话身份与回调隔离（P1-R2-01 / P1-R3-01）
    //
    // `sessionSequence` 只在 `writerQueue` 上读写：`lastIssued` 单调递增、永不复位，
    // `current` 是当前有效会话，停止/作废只清 `current`，所以每一轮会话的 token 都不同。
    // `captureToken` 由 `captureLock` 保护（音频线程读取、主线程在开始/停止时替换），
    // tap 与合成信号在创建时捕获不可变的会话 token，不再在每次回调里重新读取。
    // `deliveryToken` 只在主线程读写，主线程投递用 `== token` 校验旧回调。
    private var sessionSequence = SessionTokenSequence()
    private var captureToken: UInt64 = 0
    private let captureLock = NSLock()
    private var deliveryToken: UInt64 = 0
    private var sessionSegments: [SegmentInfo] = []
    /// 会话累计（成功片段数/时长/最严重保存问题）由纯逻辑结算器维护。
    private var settlement = SegmentSessionSettlement()

    /// 输入 tap 是否已经安装。不能用 `engine.isRunning` 推断：
    /// 音频中断后引擎可能已停止，但 tap 仍然挂着（P1-R2-03）。
    private var tapInstalled = false

    /// 采集会话标识与片序：只在 `beginSession()` 换发新会话，同一会话内每个新片段递增片序。
    private var captureSessionID = UUID()
    private var segmentSequence = 0

    // MARK: 后台存活心跳
    //
    // 「切到后台还在录吗」这个问题没法靠读文档回答——watchOS 的实现细节会变，
    // 而且我们的用法（AVAudioEngine 的 tap + .record 会话）不在 Apple 示例里。
    // 所以让它自己留证据：录音期间每积满 30 秒音频写一行，
    // 带累计帧数与门控状态。手表放下五分钟再抬手，看这个文件就够了：
    // 行数跟着时间涨 → 后台仍在回调；断在中途 → 那一刻被挂起了。
    //
    // 模拟器验不了这件事（没有麦克风，tap 只产出零缓冲）。
    private var framesSinceHeartbeat = 0
    private var processedFrames = 0

    /// 本次会话已处理的样本数换算成秒（`stop()` 时清零）。
    ///
    /// 主屏计时必须读它，不能读 `recordedSeconds`：后者只统计「已经写进片段」的部分，
    /// 门控没开门时恒为 0——用户会以为点了录音没反应。这个数只要引擎在跑就一直在涨，
    /// 正好用来区分「在录但没听到人声」和「压根没启动」。
    var sessionSeconds: Double {
        guard let rate = Self.targetFormat?.sampleRate, rate > 0 else { return 0 }
        return Double(processedFrames) / rate
    }
    private var lastReading: GateReading?

    /// 回调在主线程
    var onEvent: ((GateEvent) -> Void)?
    var onSegment: ((SegmentInfo) -> Void)?
    var onError: ((String) -> Void)?

    static let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )

    /// 写入故障配置：生产走 `configuredWriterFault()`（Release 恒为 `.none`），
    /// 测试可显式注入。
    private let writerFault: SegmentWriterFault

    init(
        gate: SonicGate = SonicGate(),
        directory: URL = SegmentInfo.directory,
        writerFault: SegmentWriterFault? = nil
    ) {
        self.gate = gate
        self.directory = directory
        self.writerFault = writerFault ?? Self.configuredWriterFault()
        // 预录窗口在这里就确定，而不是等 start()：合成信号通路不启动引擎，
        // 若留到 start() 里设置，预录缓冲会永远被裁成 0。
        self.preRollLimitFrames = AVAudioFramePosition(
            1.5 * (Self.targetFormat?.sampleRate ?? 16_000)
        )
    }

    func updateConfig(_ config: SonicGateConfig) {
        gate.config = config
    }

    // MARK: - 生命周期

    /// 开启新一轮会话：重置本轮结算统计并换发一个**从未使用过**的 token。
    /// 必须在安装 tap / 开始灌入合成信号**之前**调用；返回本次会话标识。
    @discardableResult
    func beginSession() -> UInt64 {
        var token: UInt64 = 0
        writerQueue.sync {
            token = sessionSequence.begin()
            sessionSegments.removeAll()
            settlement.reset()
            captureSessionID = UUID()
            segmentSequence = 0
        }
        setCaptureToken(token)
        deliveryToken = token
        return token
    }

    private func setCaptureToken(_ value: UInt64) {
        captureLock.lock()
        captureToken = value
        captureLock.unlock()
    }

    private func currentCaptureToken() -> UInt64 {
        captureLock.lock()
        defer { captureLock.unlock() }
        return captureToken
    }

    /// 该 token 是否仍是当前采集会话（音频线程读取 tap 回调前校验）。
    private func isCaptureTokenActive(_ token: UInt64) -> Bool {
        captureLock.lock()
        defer { captureLock.unlock() }
        return token != 0 && captureToken == token
    }

    func start() throws {
        guard let targetFormat = Self.targetFormat else {
            throw CaptureError.formatUnavailable
        }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [])
        try session.setActive(true)

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let conv = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw CaptureError.formatUnavailable
        }
        converter = conv
        preRollLimitFrames = AVAudioFramePosition(1.5 * targetFormat.sampleRate)
        preRoll.removeAll()
        preRollFrames = 0

        // 上次被强杀留下的「正在写」占位必须在这里清掉：新进程里没有 writer，
        // 留着它们等于把这些分片判成永远发不出去，白占手表存储。
        SegmentWriter.sweepStaleMarkers(in: directory)

        // 上一轮若因异常没有清理 tap，先摘掉再安装，避免重复 tap（P1-R2-03）。
        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        let sessionToken = beginSession()
        gate.reset()
        // tap 回调绑定创建时的会话标识（不可变），停止/重启后旧 tap 投递的缓冲
        // 一律被 `isCaptureTokenActive` 拒绝，不会重新读取新会话的标识。
        input.installTap(onBus: 0, bufferSize: 1600, format: inputFormat) { [weak self] buffer, _ in
            self?.handle(buffer: buffer, targetFormat: targetFormat, token: sessionToken)
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            if tapInstalled {
                input.removeTap(onBus: 0)
                tapInstalled = false
            }
            abandonSession()
            throw CaptureError.engineStartFailed(error.localizedDescription)
        }

        processedFrames = 0
        framesSinceHeartbeat = 0
        Self.writeHeartbeat("session start")
    }

    /// 启动失败时作废刚开启的会话，避免残留 token。
    private func abandonSession() {
        deliveryToken = 0
        setCaptureToken(0)
        writerQueue.sync {
            _ = sessionSequence.endCurrent()
            sessionSegments.removeAll()
            settlement.reset()
        }
    }

    /// 停止采集，并**同步**结算整轮会话。
    ///
    /// 返回值包含本轮所有有效片段（含此前轮换过的）与最严重的保存问题。
    /// 停止前先作废投递 token，之后到达的旧回调不会再影响调用方；
    /// 所有写盘闭包在 `writerQueue` 上先于本次结算执行，因此不会漏算或错算。
    func stop() -> StopResult {
        deliveryToken = 0
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
        Self.writeHeartbeat("session stop frames=\(processedFrames)")
        processedFrames = 0
        framesSinceHeartbeat = 0

        setCaptureToken(0)
        let settled: StopResult = writerQueue.sync {
            guard sessionSequence.endCurrent() != nil else { return StopResult(segments: [], issue: nil) }
            if let finished = writer {
                writer = nil
                let outcome = finished.close()
                apply(outcome, token: 0, notify: false)
            }
            let result = StopResult(segments: sessionSegments, issue: settlement.issue)
            sessionSegments.removeAll()
            settlement.reset()
            return result
        }

        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        gate.reset()
        preRoll.removeAll()
        preRollFrames = 0
        return settled
    }

    /// 被来电等中断抢占后恢复。不重建 tap，只重启引擎。
    /// 明确返回是否恢复成功：上层只有拿到 true 才能切回监听/录音（P1-09）。
    @discardableResult
    func resumeAfterInterruption() -> Bool {
        if engine.isRunning { return true }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
            try engine.start()
        } catch {
            return false
        }
        guard engine.isRunning else { return false }
        // 只清连续帧判定，保留当前切片的墙钟进度，避免 10 分钟边界被中断清零（P1-R2-03）。
        gate.resetForResume()
        preRoll.removeAll()
        preRollFrames = 0
        return true
    }

    // MARK: - 音频线程

    private func handle(buffer: AVAudioPCMBuffer, targetFormat: AVAudioFormat, token: UInt64) {
        guard let converted = convert(buffer, to: targetFormat) else { return }
        process(converted: converted, token: token)
    }

    /// 把已转换好的 16k 单声道缓冲送入门控与写盘流程。
    /// 抽出来是为了让合成信号（模拟器验证）走完全相同的链路。
    /// `token` 是产生该缓冲的会话标识，必须由调用方在会话创建时捕获并原样传入。
    func process(converted: AVAudioPCMBuffer, token: UInt64) {
        guard isCaptureTokenActive(token) else { return }

        // 逐 20ms 帧送入门控
        let framesPerStep = Int(converted.format.sampleRate * 0.02)
        guard let channel = converted.floatChannelData?[0] else { return }
        let total = Int(converted.frameLength)

        var offset = 0
        // 这一整块里有没有涉及录音（当前分片段）。写盘必须在循环结束后做且只做一次——
        // 之前写在 switch 里，每个 20ms 判断帧都把整块（约 33ms）写一遍，
        // 音频被重复约 1.4 倍：41 秒的会话产出 59.2 秒文件，播放像卡带，
        // ASR 只能听出「嘟嘟嘟嘟」。
        var recordedInPortion = false
        // 一块缓冲里跨越轮换点时拆成两段：轮换前的帧写入旧片，轮换后的写入新片，
        // 每帧只写一次，不整块错位进新片。
        var rotatedInBuffer = false
        var suffixStart = 0

        while offset < total {
            let count = min(framesPerStep, total - offset)
            let frame = Array(UnsafeBufferPointer(start: channel + offset, count: count))
            let wasRecording = gate.state == .recording
            if wasRecording { recordedInPortion = true }
            let event = gate.process(frame: frame, sampleRate: converted.format.sampleRate)
            let frameEnd = offset + count

            switch event {
            case .opened:
                #if DEBUG
                Self.trace("gate opened")
                #endif
                flushPreRollThenOpenSegment(format: converted.format, token: token)
                recordedInPortion = true
            case .closed:
                #if DEBUG
                Self.trace("gate closed（只暂停写盘，不收片）")
                #endif
                // 不再 closeSegment()。收片（关文件 → 触发传输 → 手机转写）
                // 只发生在切片达到封存条件或用户手动停止时，见 `.rotated` 与 `stop()`。
                recordedInPortion = true
            case .rotated:
                #if DEBUG
                Self.trace("gate rotated（封存一片，按需开新片）")
                #endif
                if recordedInPortion && frameEnd > 0 {
                    enqueueWrite(converted, from: 0, to: frameEnd, token: token)
                }
                rotateChunk(format: converted.format, token: token)
                rotatedInBuffer = true
                suffixStart = frameEnd
                recordedInPortion = false
            case .level:
                break
            }

            frameCounter += 1
            lastReading = event.reading
            if frameCounter % 5 == 0 {
                let captured = event
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.deliveryToken == token else { return }
                    self.onEvent?(captured)
                }
            }
            #if DEBUG
            if frameCounter % 50 == 0 {
                let reading = event.reading
                Self.trace(String(format: "lvl=%.1f floor=%.1f open=%.1f zcr=%.3f state=%@",
                                  reading.levelDBFS, reading.noiseFloorDBFS, reading.openThresholdDBFS,
                                  reading.zeroCrossingRate, reading.state.rawValue))
            }
            #endif
            offset += count
        }

        if rotatedInBuffer {
            // 轮换后的剩余帧写入新片（仅当这一段确实录到了内容）
            if recordedInPortion || gate.state == .recording, total > suffixStart {
                enqueueWrite(converted, from: suffixStart, to: total, token: token)
            }
        } else if recordedInPortion || gate.state == .recording {
            // 整块只写一次：录过就写，没录过就只进预录缓冲。
            enqueueWrite(converted, token: token)
        }

        // 未开门时维护预录环形缓冲。轮换后前缀已写入旧片，
        // 只把后缀（属于新一段的采样）放进预录，避免已写帧被回吐到下一片。
        if gate.state == .idle {
            if rotatedInBuffer {
                if total > suffixStart { appendPreRoll(converted, from: suffixStart, to: total) }
            } else {
                appendPreRoll(converted)
            }
        }

        noteHeartbeat(converted.frameLength)
    }

    /// 每积满 30 秒音频写一行心跳。写盘放到 utility 队列，
    /// 音频线程上只做加法——这里慢一帧，麦克风就会丢缓冲。
    private func noteHeartbeat(_ frames: AVAudioFrameCount) {
        guard let format = Self.targetFormat else { return }
        let count = Int(frames)
        processedFrames += count
        framesSinceHeartbeat += count
        guard framesSinceHeartbeat >= Int(format.sampleRate * 30) else { return }
        framesSinceHeartbeat = 0

        let total = processedFrames
        let state = gate.state.rawValue
        let running = engine.isRunning
        let level = lastReading?.levelDBFS ?? -999
        let floor = lastReading?.noiseFloorDBFS ?? -999
        let open = lastReading?.openThresholdDBFS ?? -999
        writerQueue.async {
            Self.writeHeartbeat(String(
                format: "frames=%d state=%@ engine=%@ lvl=%.1f floor=%.1f open=%.1f",
                total, state, running ? "true" : "false", level, floor, open
            ))
        }
    }

    /// 心跳日志。和 trace 分开存：trace 只在合成信号下写、行数极多，
    /// 混在一起会把这个「几行就能看出结论」的证据埋掉。
    static func writeHeartbeat(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = base.appendingPathComponent("athos-heartbeat.log")

        // 手表空间小，也怕长期录音把日志写大。超过 200 KB 就从头来过。
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 200_000 {
            try? FileManager.default.removeItem(at: url)
        }

        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if error != nil { return nil }
        return output.frameLength > 0 ? output : nil
    }

    // MARK: - 预录

    private func appendPreRoll(_ buffer: AVAudioPCMBuffer, from start: Int = 0, to end: Int? = nil) {
        let upper = end ?? Int(buffer.frameLength)
        let count = upper - start
        guard count > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)) else { return }
        copy.frameLength = AVAudioFrameCount(count)
        let channels = Int(buffer.format.channelCount)
        for channel in 0..<channels {
            guard let src = buffer.floatChannelData?[channel],
                  let dst = copy.floatChannelData?[channel] else { continue }
            dst.update(from: src + start, count: count)
        }
        preRoll.append(copy)
        preRollFrames += AVAudioFramePosition(copy.frameLength)
        while preRollFrames > preRollLimitFrames, let first = preRoll.first {
            preRollFrames -= AVAudioFramePosition(first.frameLength)
            preRoll.removeFirst()
        }
    }

    private func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return nil
        }
        copy.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        for channel in 0..<channels {
            guard let src = buffer.floatChannelData?[channel],
                  let dst = copy.floatChannelData?[channel] else { continue }
            dst.update(from: src, count: Int(buffer.frameLength))
        }
        return copy
    }

    private func flushPreRollThenOpenSegment(format: AVAudioFormat, token: UInt64) {
        let buffered = preRoll
        preRoll.removeAll()
        preRollFrames = 0

        writerQueue.async { [weak self] in
            guard let self, self.sessionSequence.isCurrent(token) else { return }
            // **关键**：同一片里反复开口（说一段 → 静默 → 接着说）不能新建文件。
            if self.writer == nil {
                self.openSegmentLocked(format: format, token: token)
            }
            for buffer in buffered {
                self.writer?.write(buffer)
            }
        }
    }

    /// 满一片：收尾当前文件（触发 `onSegment` → 传输 → 手机转写），
    /// 若此刻正在说话则顺手开新片，让下一分钟的内容直接进新文件。
    private func rotateChunk(format: AVAudioFormat, token: UInt64) {
        let stillRecording = gate.state == .recording
        closeSegment(token: token)
        if stillRecording {
            openSegment(format: format, token: token)
        }
    }

    // MARK: - 写盘（仅在 writerQueue 上调用）

    private func openSegment(format: AVAudioFormat, token: UInt64) {
        writerQueue.async { [weak self] in
            guard let self, self.sessionSequence.isCurrent(token) else { return }
            self.openSegmentLocked(format: format, token: token)
        }
    }

    /// 调试 / 测试用写入故障注入，由启动参数配置；Release 恒为 `.none`。
    private static func configuredWriterFault() -> SegmentWriterFault {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-simulateMarkerFailure") {
            return SegmentWriterFault(failMarkerCreation: true)
        }
        if let index = args.firstIndex(of: "-simulateWriteFailureAfter"),
           index + 1 < args.count,
           let succeedCount = Int(args[index + 1]) {
            return SegmentWriterFault(failFlushFromIndex: max(1, succeedCount + 1))
        }
        if args.contains("-simulateWriteFailure") {
            return SegmentWriterFault(failFlushFromIndex: 1)
        }
        if args.contains("-simulateFileInfoUnavailable") {
            return SegmentWriterFault(failAttributeRead: true)
        }
        if args.contains("-simulateRecoveryMarkerFailure") {
            return SegmentWriterFault(failRecoveryMarkerCreation: true)
        }
        if args.contains("-simulateSidecarFailure") {
            return SegmentWriterFault(failSidecarWrite: true)
        }
        if args.contains("-simulateMarkerRemovalFailure") {
            return SegmentWriterFault(failMarkerRemoval: true)
        }
        if args.contains("-simulateUnreadableAudio") {
            return SegmentWriterFault(injectUnreadableAudio: true)
        }
        #endif
        return .none
    }

    private func openSegmentLocked(format: AVAudioFormat, token: UInt64) {
        if let existing = writer {
            writer = nil
            apply(existing.close(), token: token, notify: true)
        }
        do {
            let sequence = segmentSequence
            segmentSequence += 1
            writer = try SegmentWriter(
                directory: directory,
                format: format,
                fault: writerFault,
                sessionID: captureSessionID,
                sequence: sequence
            )
        } catch {
            writer = nil
            // 创建失败（含 `.writing` 占位失败）必须进入本轮失败结算（P0-01 / P1-R2-01）。
            let first = settlement.recordFailure(.nothingWritten)
            if first {
                deliverError("无法创建录音文件：\(error.localizedDescription)", token: token)
            }
        }
    }

    /// 把一块缓冲的 `[start, end)` 帧单独写出（跨片时使用，保证每帧只写一次）。
    private func enqueueWrite(_ buffer: AVAudioPCMBuffer, from start: Int, to end: Int, token: UInt64) {
        let count = end - start
        guard count > 0,
              let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)) else { return }
        slice.frameLength = AVAudioFrameCount(count)
        let channels = Int(buffer.format.channelCount)
        let source = buffer.floatChannelData
        let target = slice.floatChannelData
        for channel in 0..<channels {
            guard let src = source?[channel], let dst = target?[channel] else { continue }
            dst.update(from: src + start, count: count)
        }
        enqueueWrite(slice, token: token)
    }

    private func enqueueWrite(_ buffer: AVAudioPCMBuffer, token: UInt64) {
        // 队列积压过多说明磁盘跟不上，丢弃本缓冲而不是无限堆积
        guard pendingWrites < 40, let copy = copyBuffer(buffer) else {
            droppedBuffers += 1
            return
        }
        pendingWrites += 1
        writerQueue.async { [weak self] in
            guard let self else { return }
            defer { self.pendingWrites -= 1 }
            guard self.sessionSequence.isCurrent(token) else { return }
            self.writer?.write(copy)
        }
    }

    private func closeSegment(token: UInt64) {
        writerQueue.async { [weak self] in
            guard let self, self.sessionSequence.isCurrent(token), let finished = self.writer else { return }
            self.writer = nil
            let outcome = finished.close()
            self.apply(outcome, token: token, notify: true)
        }
    }

    /// 在 `writerQueue` 上把一次收尾结果并入当前会话统计。
    private func apply(_ outcome: SegmentCloseOutcome, token: UInt64, notify: Bool) {
        switch outcome {
        case .saved(let info):
            guard info.duration >= 0.5 else {
                discardShort(info)
                return
            }
            sessionSegments.append(info)
            settlement.recordSaved(duration: info.duration)
            if notify {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.deliveryToken == token, token != 0 else { return }
                    self.onSegment?(info)
                }
            }
        case .empty:
            break
        case .failed(let issue):
            // 首次出现或后发生的问题更严重时才即时更新提示（P1-R4-02）：
            // 较早的轻度异常不会阻止后续内容损失提示送达。
            let changed = settlement.recordFailure(issue)
            if notify, changed {
                let current = settlement.issue ?? issue
                let message = SegmentSaveIssuePolicy.message(current, producedCount: settlement.producedCount)
                deliverError(message, token: token)
            }
        }
    }

    private func deliverError(_ message: String, token: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.deliveryToken == token, token != 0 else { return }
            self.onError?(message)
        }
    }

    private func discardShort(_ info: SegmentInfo) {
        let sidecar = info.url.deletingPathExtension().appendingPathExtension("json")
        try? FileManager.default.removeItem(at: info.url)
        try? FileManager.default.removeItem(at: sidecar)
    }

    #if DEBUG
    // MARK: - 合成信号（仅模拟器 / 调试验证用，Release 不编译）

    /// 诊断输出：写到 Documents/athos-trace.log，便于模拟器自动化验证后回读。
    ///
    /// 默认只在 `-synthetic`（合成信号）下生效，真机日常运行不产生任何日志文件。
    /// 但真机调试门控时必须能看见逐秒电平——`-trace` 就是给这种情况用的开关：
    /// 心跳每 30 秒只采一个电平读数，正巧落在说话间隙就会把「麦克风没输入」
    /// 和「有输入但没过门控」两种情况混为一谈。
    static func trace(_ message: String) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-synthetic") || args.contains("-trace") else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = base.appendingPathComponent("athos-trace.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        print("[ATHOS] \(message)")
    }

    /// 以最快速度灌入一段已知结构的音频，用于验证门控 + 写盘链路。
    /// 结构：2s 静音 → 3s 语音 → 4s 静音 → 3s 语音
    func runSyntheticPass(totalSeconds: Double = 12, speed: Double = 1.0) {
        guard let format = Self.targetFormat else { return }
        // 合成信号同样绑定创建时的会话标识：停止/重启后旧合成流不再写入，
        // 延迟的结束回调也不会作用到新会话（P1-R3-01）。
        let sessionToken = currentCaptureToken()
        guard sessionToken != 0 else { return }
        Self.trace("synthetic pass begin, total=\(totalSeconds)s speed=\(speed) token=\(sessionToken)")
        let sampleRate = format.sampleRate
        let frameLength = Int(sampleRate * 0.02)
        let frameInterval = 0.02 / max(speed, 0.1)

        // 放到后台队列并按实时节奏推进：瞬间灌入会把写盘队列撑爆，
        // 触发丢弃策略，测不出真实行为。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var time: Double = 0
            while time < totalSeconds {
                guard self.isCaptureTokenActive(sessionToken) else {
                    Self.trace("synthetic pass aborted: session \(sessionToken) ended")
                    return
                }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                                    frameCapacity: AVAudioFrameCount(frameLength)) else { break }
                buffer.frameLength = AVAudioFrameCount(frameLength)
                let inSpeech = (time >= 2 && time < 5) || (time >= 9 && time < 12)
                if let channel = buffer.floatChannelData?[0] {
                    for index in 0..<frameLength {
                        let t = time + Double(index) / sampleRate
                        if inSpeech {
                            channel[index] = Float(0.05 * sin(2 * Double.pi * 200 * t)
                                                 + 0.03 * sin(2 * Double.pi * 700 * t))
                        } else {
                            channel[index] = Float.random(in: -0.0004...0.0004)
                        }
                    }
                }
                self.process(converted: buffer, token: sessionToken)
                time += 0.02
                usleep(useconds_t(frameInterval * 1_000_000))
            }
            // 不再在这里异步 closeSegment：收尾统一交给 stop() 在 writerQueue 上同步结算，
            // 避免「先关片、后停止」之间的结果竞争（P1-R2-01）。
            Self.trace("synthetic pass end, dropped=\(self.droppedBuffers)")
            let done = self.onSyntheticFinished
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                // 结束回调只对原会话生效：会话已停止或被新会话替换时丢弃。
                guard let self, self.deliveryToken == sessionToken, sessionToken != 0 else { return }
                done?()
            }
        }
    }

    /// 合成信号跑完后回调（主线程），供界面提示
    var onSyntheticFinished: (() -> Void)?
    #endif
}

extension GateEvent {
    var reading: GateReading {
        switch self {
        case .level(let r), .opened(let r), .closed(let r), .rotated(let r):
            return r
        }
    }
}
