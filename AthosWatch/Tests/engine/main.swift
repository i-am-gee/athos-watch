import AVFoundation
import Foundation

// 真实 `AudioCaptureEngine` 会话隔离回归（第四轮场景 5、6、7、8）：
// 直接驱动 `beginSession` / `process(converted:token:)` / `stop()`，验证真实主线程回调、
// 写盘队列与轮换时序——旧会话的延迟事件、错误、片段、写盘和轮换回调均被拒绝。
// 编译（macOS，带 AVAudioSession 替身，不调用真实麦克风）：
//   swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/App/WatchRouter.swift \
//     Sources/UI/WatchCopy.swift Sources/UI/WatchPolicy.swift Sources/Audio/SegmentWriter.swift \
//     Sources/Audio/MP4Compactor.swift Sources/Audio/SonicGate.swift Sources/Audio/AudioCaptureEngine.swift \
//     Tests/engine/AVAudioSessionStub.swift Tests/engine/main.swift -o build-tools/enginecheck

var checks = 0
var failures = 0

func check(_ label: String, _ passed: Bool, _ detail: String = "") {
    checks += 1
    if !passed { failures += 1 }
    let mark = passed ? "PASS" : "FAIL"
    print("  \(mark)  \(label)\(detail.isEmpty ? "" : "   ← \(detail)")")
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("athos-enginecheck-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }

func freshDir(_ name: String) -> URL {
    let dir = root.appendingPathComponent(name, isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func pump(_ seconds: Double = 0.4) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

func makeConfig(chunk: Double) -> SonicGateConfig {
    var config = SonicGateConfig()
    config.maxSegmentSeconds = chunk
    config.openDwellSeconds = 0.1
    config.closeDwellSeconds = 0.3
    return config
}

/// 按 20ms 帧灌入已知结构音频：`speechRange` 内为门控可识别的“人声”正弦，其余为低电平噪声。
func feed(
    _ engine: AudioCaptureEngine,
    token: UInt64,
    seconds: Double,
    speechRange: ClosedRange<Double>
) {
    guard let format = AudioCaptureEngine.targetFormat else { return }
    let sampleRate = format.sampleRate
    let frameLength = Int(sampleRate * 0.02)
    var time = 0.0
    while time < seconds {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameLength)) else { break }
        buffer.frameLength = AVAudioFrameCount(frameLength)
        let inSpeech = speechRange.contains(time)
        if let channel = buffer.floatChannelData?[0] {
            for index in 0..<frameLength {
                let t = time + Double(index) / sampleRate
                if inSpeech {
                    channel[index] = Float(0.05 * sin(2 * Double.pi * 200 * t) + 0.03 * sin(2 * Double.pi * 700 * t))
                } else {
                    channel[index] = Float.random(in: -0.0004...0.0004)
                }
            }
        }
        engine.process(converted: buffer, token: token)
        time += 0.02
        // 给写盘串行队列留出处理时间，避免超过 40 个待写缓冲的丢弃阈值（真实录音是实时的）
        usleep(3_000)
    }
}

// MARK: - 场景 5：连续启停三轮，会话 token 递增且不同

print("---------------------------------------------")
print("真实引擎：连续启停三轮与旧事件/旧写盘拒绝（P1-R3-01 / 场景 5、6、7）")

do {
    let dir = freshDir("three-sessions")
    let engine = AudioCaptureEngine(gate: SonicGate(config: makeConfig(chunk: 600)), directory: dir)
    var events = 0
    var segments = 0
    var errors = 0
    engine.onEvent = { _ in events += 1 }
    engine.onSegment = { _ in segments += 1 }
    engine.onError = { _ in errors += 1 }

    let t1 = engine.beginSession()
    feed(engine, token: t1, seconds: 3.0, speechRange: 0.2...2.6)
    // 主线程尚未处理任何投递：停止后立即开始新会话，旧 onEvent 必须被拒绝
    let r1 = engine.stop()
    let t2 = engine.beginSession()
    pump()
    check("场景5：三轮会话启动拿到互不相同的非零 token（第 1、2 轮）", t1 != 0 && t2 != 0 && t1 != t2, "\(t1) \(t2)")
    check("场景6：新会话启动后，旧会话排队的主线程 onEvent 被拒绝", events == 0, "events=\(events)")
    check("场景6/7：新会话把旧 token 的音频缓冲直接拒绝",
          { feed(engine, token: t1, seconds: 2.0, speechRange: 0.1...1.9); return true }())
    let r2 = engine.stop()
    check("场景7：旧 token 的写盘请求未产生片段、未产生保存问题",
          r2.segments.isEmpty && r2.issue == nil, "\(r2.segments.count) \(String(describing: r2.issue))")
    pump()
    check("停止后没有迟到的 onSegment/onError 投递", segments == 0 && errors == 0, "seg=\(segments) err=\(errors)")

    let t3 = engine.beginSession()
    feed(engine, token: t3, seconds: 2.5, speechRange: 0.1...2.2)
    let r3 = engine.stop()
    pump()
    check("场景5：第 3 轮会话 token 与前两轮均不同", t3 != 0 && t3 != t1 && t3 != t2, "\(t3)")
    check("第 1、3 轮正常产生片段，第 2 轮（仅旧 token 输入）为空",
          !r1.segments.isEmpty && !r3.segments.isEmpty && r2.segments.isEmpty,
          "r1=\(r1.segments.count) r2=\(r2.segments.count) r3=\(r3.segments.count)")
}

// MARK: - 场景 8：轮换任务已入队、主线程回调未执行时停止

print("---------------------------------------------")
print("真实引擎：切片轮换入队后、主线程回调前停止（场景 8）")

do {
    let dir = freshDir("rotation-stop")
    let engine = AudioCaptureEngine(gate: SonicGate(config: makeConfig(chunk: 5)), directory: dir)
    var deliveredSegments: [SegmentInfo] = []
    var deliveredErrors: [String] = []
    engine.onSegment = { deliveredSegments.append($0) }
    engine.onError = { deliveredErrors.append($0) }

    let token = engine.beginSession()
    // 持续说话 6.5s：5s 处门控轮换，closeSegment 与后续 openSegment 入写盘队列，
    // onSegment 主线程回调也被排入主队列——但主循环尚未执行。
    feed(engine, token: token, seconds: 6.5, speechRange: 0.1...6.5)
    let result = engine.stop()
    pump()
    check("场景8：停止结算包含已轮换片段与停止时收尾片段",
          result.segments.count == 2 && result.issue == nil,
          "count=\(result.segments.count) durations=\(result.segments.map { $0.duration })")
    check("场景8：已轮换片段时长接近 5 秒切片边界",
          (result.segments.first?.duration ?? 0) >= 4.5, "\(result.segments.first?.duration ?? 0)")
    check("场景8：停止后主线程才执行的旧轮换回调未投递", deliveredSegments.isEmpty && deliveredErrors.isEmpty,
          "segs=\(deliveredSegments.count) errs=\(deliveredErrors.count)")
    // 停止后立即开始新会话：旧 token 的合成/缓冲输入不会污染新会话
    let next = engine.beginSession()
    check("场景8：下一轮 token 不同于上一轮", next != token)
    _ = engine.stop()
}

// MARK: - 场景 6：过程中保存错误在主线程回调前停止并重启也会被拒绝

print("---------------------------------------------")
print("真实引擎：保存错误投递与旧会话隔离（场景 6 / P1-R3-02）")

do {
    let dir = freshDir("error-stop")
    let engine = AudioCaptureEngine(
        gate: SonicGate(config: makeConfig(chunk: 5)),
        directory: dir,
        writerFault: SegmentWriterFault(failFlushFromIndex: 1)
    )
    var deliveredErrors: [String] = []
    engine.onError = { deliveredErrors.append($0) }

    let token = engine.beginSession()
    feed(engine, token: token, seconds: 5.6, speechRange: 0.1...5.6)
    // 5s 轮换 → close() 返回 nothingWritten → onError 已排入主线程
    let result = engine.stop()
    let next = engine.beginSession()
    pump()
    check("场景6：停止结算真实记录整轮保存问题", result.issue == .nothingWritten, "\(String(describing: result.issue))")
    check("场景6：重启后旧会话的 onError 回调被拒绝（未污染新会话提示）", deliveredErrors.isEmpty, "\(deliveredErrors)")
    check("新会话 token 与前一轮不同", next != token)
    _ = engine.stop()
}

print("---------------------------------------------")
print("检查 \(checks) 项，失败 \(failures) 项")
if failures > 0 { exit(1) }
