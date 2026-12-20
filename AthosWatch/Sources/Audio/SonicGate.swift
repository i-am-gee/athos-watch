import Foundation

/// 静音门控的核心参数。所有阈值都以「相对噪声底」表达，而不是绝对分贝，
/// 因为手表的麦克风没有标定过的声压级参考，绝对值在不同佩戴方式下漂移极大。
public struct SonicGateConfig: Sendable {

    /// 高于噪声底多少 dB 判定为有人声（开场阈值）
    public var openAboveFloorDB: Float = 8

    /// 低于噪声底多少 dB 判定为静音（收场阈值，必须小于开场值，形成迟滞）
    public var closeBelowFloorDB: Float = 6

    /// 开场需要累计满足该时长的语音帧，防止关门声、咳嗽、桌面敲击误触发
    public var openDwellSeconds: Double = 0.20

    /// 不达标帧的衰减率（每秒扣掉多少秒的累计量）。
    ///
    /// 这个值决定「多轻的说话还能开门」。1.0 = 一帧不达标就清零，
    /// 等于要求连续达标——实测只有喊才做得到；0.5 又刚好和「三帧里一帧达标」
    /// 的轻声抵消，永远攒不起来。取 0.3：轻声能攒上去，噪声突发攒不起来。
    public var aboveDecayRate: Float = 0.3

    /// 收场需要连续静音该时长，判定「这一轮话说完了」。
    ///
    /// **注意语义：收场 ≠ 收片。** 收场只是停止写盘（省电、不把静默录进文件），
    /// 同一个切片文件继续开着，下次开口接着往同一个文件里写。
    /// 之前把「收场」直接当成「收片」（关文件 → 触发传输 → 手机立刻转写）,
    /// 结果是每次静默 45 秒就把半句话送到手机上，待办自然只能从碎片里抽。
    public var closeDwellSeconds: Double = 2.0

    /// 绝对静音门限。低于此值无论噪声底多低都不开，用于压制极安静的稳态底噪。
    ///
    /// 从 -55 调到 -60 是实测结论：真机手表的说话段 RMS 只有 -49 左右、
    /// 峰值 -32，而 -55 的绝对门限让它必须在「很响」时才开门。门限按 RMS 比，
    /// 而人对音量的感受接近峰值，两者差约 10 dB——这就是「要喊才触发」的来源。
    public var absoluteGateDBFS: Float = -68

    /// 单个切片的长度，按**墙上时间**算，不是累计说话时长。
    ///
    /// 「每 10 分钟传一次」只能是墙钟：一场会开 40 分钟、中间一半时间在听别人说，
    /// 若按累计说话时长计时，一个切片可能要 20 分钟才收尾，手机就一直等。
    ///
    /// 这里**只是传输单元，不是语义单元**。语义切分交给手机按段落做：一段话
    /// 离开上下文什么也不是（「参加市政府的」+「演讲」）。代价是强杀损失上界
    /// 变成 10 分钟（MP4 的 moov 只在关闭时落盘），这是明知而取的交换。
    public var maxSegmentSeconds: Double = 600

    /// 自适应封存开关：手表端开启后不再按固定 10 分钟切片，
    /// 而是在自然停顿处按「有效录音时长 / 连续静默」封存并交给系统传输。
    /// 默认关闭以保持纯门控回归用例的确定性；`RecordingController` 启动时会打开。
    public var adaptiveSealEnabled: Bool = false

    /// 有效录音（真正写盘）达到该时长后，遇到自然停顿即可封存。
    public var softTargetRecordedSeconds: Double = 75

    /// 判为「自然停顿」的连续静默秒数（有效录音达标后才生效）。
    public var naturalPauseSeconds: Double = 3.0

    /// 已有足够内容且持续静默达到该时长时直接封存，避免整段对话长时间压在手表里。
    public var silenceSealSeconds: Double = 45

    /// 触发静默封存前至少已录下的有效时长，避免产出只有一两个字的碎片。
    public var minimumSealContentSeconds: Double = 3.0

    /// 开录前回吐的预录时长，保证「第一个字」不被切掉
    public var preRollSeconds: Double = 1.5

    /// 噪声底向上跟踪的速率（必须很慢，否则人声会把底噪顶上去）
    public var floorRiseRate: Float = 0.002

    /// 噪声底向下跟踪的速率（快），环境变安静时要迅速跟上
    public var floorFallRate: Float = 0.20

    public var minFloorDBFS: Float = -80
    public var maxFloorDBFS: Float = -35
    public var initialFloorDBFS: Float = -60

    /// 语音的过零率区间。宽带瞬态（关门、餐具碰撞）过零率显著偏高，
    /// 借此在不做 FFT 的前提下滤掉大部分非语音冲击。
    public var speechZeroCrossingRange: ClosedRange<Double> = 0.008...0.5

    public init() {}
}

/// 切片封存决策（纯逻辑）：硬上限一定封存；自适应模式下满足自然停顿或静默条件也封存。
public enum SegmentSealDecision: Equatable, Sendable {
    case keep
    case seal
}

public enum SegmentRotationPolicy {
    public static func decide(
        wallSeconds: Double,
        recordedSeconds: Double,
        silenceSeconds: Double,
        config: SonicGateConfig
    ) -> SegmentSealDecision {
        guard wallSeconds >= 0, recordedSeconds >= 0, silenceSeconds >= 0 else { return .keep }
        // 硬上限：无论是否停顿，到了就必须封存，保证传输时延和故障损失上限
        if wallSeconds >= config.maxSegmentSeconds { return .seal }
        guard config.adaptiveSealEnabled else { return .keep }
        // 内容太短时不因为静默就封存，避免碎片
        guard recordedSeconds >= config.minimumSealContentSeconds else { return .keep }
        // 有效录音达到软目标后，等一个自然停顿再封存（不在连续说话中间硬切）
        if recordedSeconds >= config.softTargetRecordedSeconds,
           silenceSeconds >= config.naturalPauseSeconds {
            return .seal
        }
        // 已有足够内容但长时间没人说话：直接封存先送去转写
        if silenceSeconds >= config.silenceSealSeconds {
            return .seal
        }
        return .keep
    }
}

public enum GateState: String, Sendable {
    case idle
    case recording
}

/// 每帧的输出读数，供 UI 与统计使用
public struct GateReading: Sendable {
    public var levelDBFS: Float
    public var noiseFloorDBFS: Float
    public var openThresholdDBFS: Float
    public var closeThresholdDBFS: Float
    public var zeroCrossingRate: Double
    public var state: GateState
    public var recordingSeconds: Double
    public var sessionSeconds: Double
    public var segmentSeconds: Double
    /// 当前切片已经跑了多久（墙钟，含静默）。进度弧用它，切片边界也用它。
    /// 给默认值是为了让 Tests/ 里那些只关心门控的构造调用不用跟着改。
    public var chunkSeconds: Double = 0

    /// 采集占空比：真正写盘的时长 / 会话总时长。这个数字直接决定省电幅度与云端成本。
    public var dutyCycle: Double {
        sessionSeconds > 0 ? recordingSeconds / sessionSeconds : 0
    }
}

public enum GateEvent: Sendable {
    case level(GateReading)
    case opened(GateReading)
    case closed(GateReading)
    case rotated(GateReading)
}

/// 纯逻辑的静音门控状态机。不依赖 AVFoundation，因此可以在 macOS 上直接编译测试。
public final class SonicGate {

    public var config: SonicGateConfig
    public private(set) var state: GateState = .idle
    public private(set) var noiseFloorDBFS: Float

    private var aboveSeconds: Double = 0
    private var belowSeconds: Double = 0
    private var segmentSeconds: Double = 0
    /// 当前切片内连续静默（未写盘）的秒数：录音中低于收场阈值，或门处于 idle 时累加；
    /// 一旦重新开口写盘就清零。自适应封存用它判断「自然停顿」。
    private var silenceSeconds: Double = 0
    /// 当前切片已跑的墙钟秒数。与 `segmentSeconds` 的区别：后者只累加「正在写盘」
    /// 的时间，前者每帧都涨。切片边界必须用它，否则半场会议只有几分钟在说话时，
    /// 「10 分钟一片」要拖到 20 分钟才成立。
    private var chunkSeconds: Double = 0
    private var sessionSeconds: Double = 0
    private var recordingSeconds: Double = 0

    public init(config: SonicGateConfig = SonicGateConfig()) {
        self.config = config
        self.noiseFloorDBFS = config.initialFloorDBFS
    }

    public func reset() {
        state = .idle
        noiseFloorDBFS = config.initialFloorDBFS
        aboveSeconds = 0
        belowSeconds = 0
        segmentSeconds = 0
        chunkSeconds = 0
        sessionSeconds = 0
        recordingSeconds = 0
        silenceSeconds = 0
    }

    /// 中断恢复时的温和重置（P1-R2-03）：只清「连续帧判定」状态，保留当前切片的
    /// 墙钟进度 `chunkSeconds` 与整轮会话统计，避免中断把 10 分钟切片边界清零、
    /// 导致同一切片被无限拉长。噪声底也保留，恢复后不必重新适应环境。
    public func resetForResume() {
        state = .idle
        aboveSeconds = 0
        belowSeconds = 0
        segmentSeconds = 0
    }

    /// 送入一帧采样，返回本帧产生的事件。帧长建议 20ms。
    public func process(frame samples: [Float], sampleRate: Double) -> GateEvent {
        guard !samples.isEmpty, sampleRate > 0 else {
            return .level(makeReading(level: config.minFloorDBFS, zcr: 0))
        }

        let dt = Double(samples.count) / sampleRate
        sessionSeconds += dt
        chunkSeconds += dt

        let level = Self.levelDBFS(of: samples)
        let zcr = Self.zeroCrossingRate(of: samples)

        updateNoiseFloor(with: level)

        let openAt = currentOpenAt
        let closeAt = currentCloseAt

        // 连续静默统计：idle（没在写盘）或录音中电平低于收场阈值都算静默；
        // 正在说话（写盘且高于收场阈值）则清零。
        if state == .idle || level < closeAt {
            silenceSeconds += dt
        } else {
            silenceSeconds = 0
        }

        switch state {
        case .idle:
            let looksLikeSpeech = level >= openAt && config.speechZeroCrossingRange.contains(zcr)
            if looksLikeSpeech {
                aboveSeconds += dt
            } else {
                // 不能清零。语音在音节之间有大量 20–40ms 的低谷，20ms 帧的电平
                // 起伏很大，硬清零等于要求「连续 0.3 秒每一帧都超标」——
                // 实测只有刻意喊才能凑够，这就是「要讲很响才录到」的真因。
                // 改成半速衰减：短暂低谷只扣一半，攒得起来又不至于被噪声顶开门。
                aboveSeconds = max(0, aboveSeconds - dt * Double(config.aboveDecayRate))
            }
            if aboveSeconds >= config.openDwellSeconds {
                state = .recording
                belowSeconds = 0
                aboveSeconds = 0
                silenceSeconds = 0
                return .opened(makeReading(level: level, zcr: zcr))
            }

        case .recording:
            // 有效语音时长：只统计高于收场阈值的帧，避免静默尾部把「内容」凑够门槛。
            if level >= closeAt {
                segmentSeconds += dt
            }
            recordingSeconds += dt

            if level < closeAt {
                belowSeconds += dt
            } else {
                belowSeconds = 0
            }

            if belowSeconds >= config.closeDwellSeconds {
                state = .idle
                aboveSeconds = 0
                // 注意：这里返回 `.closed` 代表「这一轮话说完了、停止写盘」，
                // **不是**「收片」。切片文件由引擎保持打开，下次开口接着写。
                return .closed(makeReading(level: level, zcr: zcr))
            }
        }

        // 切片边界。放在开关门之后判，是为了让本帧的开口/收场事件优先——
        // 到点该轮换时不吞掉「刚刚开了门」这件事，否则那一段预录会被记到
        // 下一片头上，前后各错 1.5 秒。
        //
        // 固定上限仍是墙钟 `chunkSeconds`；自适应模式下由 `SegmentRotationPolicy`
        // 根据有效录音时长与自然停顿决定封存时机（不再固定 10 分钟一刀切）。
        let reachedHardCap = chunkSeconds >= config.maxSegmentSeconds
        if SegmentRotationPolicy.decide(
            wallSeconds: chunkSeconds,
            recordedSeconds: segmentSeconds,
            silenceSeconds: silenceSeconds,
            config: config
        ) == .seal {
            // 静默/停顿触发的封存（非硬上限）：若此刻门还开着但电平已低于收场阈值，
            // 直接回到 idle，避免引擎在新片里继续写静默；下一轮开口再按需开新片。
            // 硬上限保持原语义：不因一个低电平帧提前关门，收场仍由 closeDwell 决定。
            if !reachedHardCap && state == .recording && level < closeAt {
                state = .idle
                aboveSeconds = 0
            }
            chunkSeconds = 0
            segmentSeconds = 0
            belowSeconds = 0
            silenceSeconds = 0
            return .rotated(makeReading(level: level, zcr: zcr))
        }

        return .level(makeReading(level: level, zcr: zcr))
    }

    // MARK: - 阈值口径

    /// 开场阈值。相对噪声底，但不低于绝对门限。
    private var currentOpenAt: Float {
        max(noiseFloorDBFS + config.openAboveFloorDB, config.absoluteGateDBFS)
    }

    /// 收场阈值 = 开场阈值减去迟滞宽度。
    ///
    /// 不能自己再套一层绝对下限：原来写 `max(floor+6, absGate-8)`，绝对门限一旦
    /// 下调，收场值就被拽到环境噪声（实测 RMS -68）以下，门开了再也关不上——
    /// 真机上出现过 59 秒一整段、以及「要喊才触发」的连带效应。
    private var currentCloseAt: Float {
        currentOpenAt - (config.openAboveFloorDB - config.closeBelowFloorDB)
    }

    // MARK: - 内部

    private func makeReading(level: Float, zcr: Double) -> GateReading {
        GateReading(
            levelDBFS: level,
            noiseFloorDBFS: noiseFloorDBFS,
            openThresholdDBFS: currentOpenAt,
            closeThresholdDBFS: currentCloseAt,
            zeroCrossingRate: zcr,
            state: state,
            recordingSeconds: recordingSeconds,
            sessionSeconds: sessionSeconds,
            segmentSeconds: segmentSeconds,
            chunkSeconds: chunkSeconds
        )
    }

    /// 噪声底只在「静音态」跟踪。录音期间冻结，否则人声会被当成环境噪声吸收，
    /// 导致阈值上漂、越录越难触发。
    private func updateNoiseFloor(with level: Float) {
        guard state == .idle, level > -120 else { return }
        let target = min(max(level, config.minFloorDBFS), config.maxFloorDBFS)

        if target > noiseFloorDBFS {
            // 疑似语音的帧不参与上行跟踪，否则人声会被吸进噪声底，
            // 导致阈值持续抬高、越录越难触发。
            guard target < noiseFloorDBFS + config.openAboveFloorDB * 0.6 else { return }
            noiseFloorDBFS += (target - noiseFloorDBFS) * config.floorRiseRate
        } else {
            noiseFloorDBFS += (target - noiseFloorDBFS) * config.floorFallRate
        }
    }

    // MARK: - 信号度量

    public static func levelDBFS(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return -160 }
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        let rms = (sum / Float(samples.count)).squareRoot()
        return 20 * log10(max(rms, 1e-7))
    }

    public static func zeroCrossingRate(of samples: [Float]) -> Double {
        guard samples.count > 1 else { return 0 }
        var crossings = 0
        for index in 1..<samples.count {
            let previous = samples[index - 1]
            let current = samples[index]
            if (previous >= 0 && current < 0) || (previous < 0 && current >= 0) {
                crossings += 1
            }
        }
        return Double(crossings) / Double(samples.count - 1)
    }
}
