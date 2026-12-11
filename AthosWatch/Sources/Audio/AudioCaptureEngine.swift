import AVFoundation
import Foundation

/// 采集引擎：常开会话 → 逐帧过门控 → 仅在判定有人声时写盘。
///
/// 关键设计：
/// 1. 音频线程只做「转换 + 分帧 + 判定 + 入队」，不做磁盘 I/O；
/// 2. 所有写盘操作在独立串行队列执行，队列积压时丢弃最旧的缓冲并计数；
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

    init(gate: SonicGate = SonicGate()) {
        self.gate = gate
        self.directory = SegmentInfo.directory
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

        // 上次被强杀留下的「正在写」占位必须在这里清掉：新进程里没有 writer，
        // 留着它们等于把这些分片判成永远发不出去，白占手表存储。
        SegmentWriter.sweepStaleMarkers(in: directory)

        input.installTap(onBus: 0, bufferSize: 1600, format: inputFormat) { [weak self] buffer, _ in
            self?.handle(buffer: buffer, targetFormat: targetFormat)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw CaptureError.engineStartFailed(error.localizedDescription)
        }

        processedFrames = 0
        framesSinceHeartbeat = 0
        Self.writeHeartbeat("session start")
    }

    /// 停止采集，并**同步**收尾当前切片。
    ///
    /// 返回值是最后一片的元数据。这里必须同步返回而不是走 `onSegment` 回调：
    /// 调用方（`RecordingController.stop()`）紧接着就要判断「这一轮到底录到没有」，
    /// 异步回调赶到之前它只能看到旧计数，于是明明录了一大段却报「没听到人声」。
    ///
    /// 更要紧的是：切片改按 10 分钟收尾后，**用户按下停止就是最常见的收片时机**。
    /// 之前 `flushWriter()` 只 close 不返回 info，最后一片永远不会登记、不会传，
    /// 等于每次手动停止都丢一段。
    @discardableResult
    func stop() -> SegmentInfo? {
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        Self.writeHeartbeat("session stop frames=\(processedFrames)")
        processedFrames = 0
        framesSinceHeartbeat = 0
        let flushed = finishOpenChunk()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        gate.reset()
        preRoll.removeAll()
        preRollFrames = 0
        return flushed
    }

    /// 被来电等中断抢占后恢复。不重建 tap，只重启引擎。
    func resumeAfterInterruption() {
        guard !engine.isRunning else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
        gate.reset()
        preRoll.removeAll()
        preRollFrames = 0
    }

    // MARK: - 音频线程

    private func handle(buffer: AVAudioPCMBuffer, targetFormat: AVAudioFormat) {
        guard let converted = convert(buffer, to: targetFormat) else { return }
        process(converted: converted)
    }

    /// 把已转换好的 16k 单声道缓冲送入门控与写盘流程。
    /// 抽出来是为了让合成信号（模拟器验证）走完全相同的链路。
    func process(converted: AVAudioPCMBuffer) {

        // 逐 20ms 帧送入门控
        let framesPerStep = Int(converted.format.sampleRate * 0.02)
        guard let channel = converted.floatChannelData?[0] else { return }
        let total = Int(converted.frameLength)

        var offset = 0
        // 这一整块里有没有涉及录音。写盘必须在循环结束后做且只做一次——
        // 之前写在 switch 里，每个 20ms 判断帧都把整块（约 33ms）写一遍，
        // 音频被重复约 1.4 倍：41 秒的会话产出 59.2 秒文件，播放像卡带，
        // ASR 只能听出「嘟嘟嘟嘟」。
        var recordedInThisBuffer = false

        while offset < total {
            let count = min(framesPerStep, total - offset)
            let frame = Array(UnsafeBufferPointer(start: channel + offset, count: count))
            let event = gate.process(frame: frame, sampleRate: converted.format.sampleRate)

            switch event {
            case .opened:
                Self.trace("gate opened")
                flushPreRollThenOpenSegment(format: converted.format)
                recordedInThisBuffer = true
            case .closed:
                Self.trace("gate closed（只暂停写盘，不收片）")
                // 不再 closeSegment()。收片（关文件 → 触发传输 → 手机转写）
                // 只发生在切片满 10 分钟或用户手动停止时，见 `.rotated` 与 `stop()`。
                // 之前在这里收片，等于每静默 45 秒就发半句话给手机去转写，
                // 待办只能从碎片里抽，这就是「仍然马上转写并传过去」的来源。
                recordedInThisBuffer = true
            case .rotated:
                Self.trace("gate rotated（满一片，收尾并开新片）")
                recordedInThisBuffer = true
                rotateChunk(format: converted.format)
            case .level:
                break
            }

            frameCounter += 1
            // 记住最近一帧的读数，给心跳用。心跳里带 dBFS 是有原因的：
            // 「数字不动」有两种可能——麦克风没输入（-140 dBFS 死值），
            // 或者有输入但一直是环境噪声（比如 -55 dBFS 附近浮动）。
            // 只看门控状态分不出来，看这一对数一眼就能分。
            lastReading = event.reading
            if frameCounter % 5 == 0 {
                let captured = event
                DispatchQueue.main.async { [weak self] in self?.onEvent?(captured) }
            }
            if frameCounter % 50 == 0 {
                let reading = event.reading
                Self.trace(String(format: "lvl=%.1f floor=%.1f open=%.1f zcr=%.3f state=%@",
                                  reading.levelDBFS, reading.noiseFloorDBFS, reading.openThresholdDBFS,
                                  reading.zeroCrossingRate, reading.state.rawValue))
            }
            offset += count
        }

        // 整块只写一次：录过就写，没录过就只进预录缓冲。
        if recordedInThisBuffer || gate.state == .recording {
            enqueueWrite(converted)
        }

        // 未开门时维护预录环形缓冲
        if gate.state == .idle {
            appendPreRoll(converted)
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

    private func appendPreRoll(_ buffer: AVAudioPCMBuffer) {
        guard let copy = copyBuffer(buffer) else { return }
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

    private func flushPreRollThenOpenSegment(format: AVAudioFormat) {
        let buffered = preRoll
        preRoll.removeAll()
        preRollFrames = 0

        writerQueue.async { [weak self] in
            guard let self else { return }
            // **关键**：同一片里反复开口（说一段 → 静默 → 接着说）不能新建文件。
            // 之前无条件 openSegmentLocked，而它第一件事是 `writer?.close()`，
            // 于是每次重新开口都把前一半音频关进一个不再有人认领的文件里。
            if self.writer == nil {
                self.openSegmentLocked(format: format)
            }
            for buffer in buffered {
                self.writer?.write(buffer)
            }
        }
    }

    /// 满一片：收尾当前文件（触发 `onSegment` → 传输 → 手机转写），
    /// 若此刻正在说话则顺手开新片，让下一分钟的内容直接进新文件。
    private func rotateChunk(format: AVAudioFormat) {
        let stillRecording = gate.state == .recording
        closeSegment()
        if stillRecording {
            openSegment(format: format)
        }
    }

    // MARK: - 写盘（仅在 writerQueue 上调用）

    private func openSegment(format: AVAudioFormat) {
        writerQueue.async { [weak self] in
            self?.openSegmentLocked(format: format)
        }
    }

    private func openSegmentLocked(format: AVAudioFormat) {
        writer?.close()
        do {
            writer = try SegmentWriter(directory: directory, format: format)
        } catch {
            writer = nil
            DispatchQueue.main.async { [weak self] in
                self?.onError?("无法创建录音文件：\(error.localizedDescription)")
            }
        }
    }

    private func enqueueWrite(_ buffer: AVAudioPCMBuffer) {
        // 队列积压过多说明磁盘跟不上，丢弃本缓冲而不是无限堆积
        guard pendingWrites < 40, let copy = copyBuffer(buffer) else {
            droppedBuffers += 1
            return
        }
        pendingWrites += 1
        writerQueue.async { [weak self] in
            guard let self else { return }
            self.writer?.write(copy)
            self.pendingWrites -= 1
        }
    }

    private func closeSegment() {
        writerQueue.async { [weak self] in
            guard let self, let finished = self.writer else { return }
            let info = finished.close()
            self.writer = nil
            guard info.duration >= 0.5 else {
                try? FileManager.default.removeItem(at: info.url)
                return
            }
            DispatchQueue.main.async { [weak self] in
                self?.onSegment?(info)
            }
        }
    }

    /// 同步收尾当前切片并返回元数据。时长 < 0.5 秒的当作噪声，删掉不登记。
    private func finishOpenChunk() -> SegmentInfo? {
        writerQueue.sync { () -> SegmentInfo? in
            guard let finished = self.writer else { return nil }
            let info = finished.close()
            self.writer = nil
            guard info.duration >= 0.5 else {
                try? FileManager.default.removeItem(at: info.url)
                return nil
            }
            return info
        }
    }
    // MARK: - 合成信号（仅模拟器验证用）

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
        Self.trace("synthetic pass begin, total=\(totalSeconds)s speed=\(speed)")
        let sampleRate = format.sampleRate
        let frameLength = Int(sampleRate * 0.02)
        let frameInterval = 0.02 / max(speed, 0.1)

        // 放到后台队列并按实时节奏推进：瞬间灌入会把写盘队列撑爆，
        // 触发丢弃策略，测不出真实行为。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var time: Double = 0
            while time < totalSeconds {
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
                self.process(converted: buffer)
                time += 0.02
                usleep(useconds_t(frameInterval * 1_000_000))
            }
            if self.gate.state == .recording {
                self.closeSegment()
            }
            Self.trace("synthetic pass end, dropped=\(self.droppedBuffers)")
            let done = self.onSyntheticFinished
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                done?()
            }
        }
    }

    /// 合成信号跑完后回调（主线程），供界面提示
    var onSyntheticFinished: (() -> Void)?

}

extension GateEvent {
    var reading: GateReading {
        switch self {
        case .level(let r), .opened(let r), .closed(let r), .rotated(let r):
            return r
        }
    }
}
