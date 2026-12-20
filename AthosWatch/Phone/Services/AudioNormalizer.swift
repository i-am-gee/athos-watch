import AVFoundation
import Foundation

/// 识别前的音频预处理：统一成 16 kHz 单声道，并把说话声放大到引擎听得清的电平。
///
/// 为什么必须做这件事——2026-12-15 真机 10 分钟切片实测数据
/// （`seg-20261215-112812-586.m4a`，16 kHz 单声道 AAC）：
///   - 整段平均电平 −58.8 dBFS，峰值 −18.6 dBFS；
///   - 按 1 秒统计的帧 RMS：中位 −66.2 dB，最响的一秒也只有 −38.2 dB；
///     说话帧基本落在 −48 ~ −43 dB；
///   - 同一份音频 +32 dB 增益后用 whisper-small 能转出成段的通顺中文，
///     不放大直接交给 on-device `SFSpeechRecognizer` 只得到一句乱码。
///
/// 也就是说「识别率低」的主因不是模型，而是输入比正常语音低了 25–30 dB。
/// 这里按「高于噪声底 8 dB 的块的中位 RMS」当语音电平，一次算好全局增益
/// （不做逐帧 AGC，避免把静音段的底噪泵起来），超过 0.7 的样点软限幅。
enum AudioNormalizer {

    enum NormalizeError: LocalizedError {
        case empty
        case converter
        case write

        var errorDescription: String? {
            switch self {
            case .empty: return "音频太短或解不出采样"
            case .converter: return "无法建立音频格式转换器"
            case .write: return "写不出归一化后的音频"
            }
        }
    }

    struct Report {
        let duration: Double
        let inputPeakDB: Double
        let outputPeakDB: Double
        /// 估计的说话段 RMS（dBFS，归一化前）
        let speechRMSDB: Double
        /// 实际施加的增益（dB，≥ 0）
        let gainDB: Double
        /// 进入软限幅区的样点数
        let limitedFrames: Int
        /// 从原始（未放大）样本估计的疑似语音区间，用于检查是否有漏转缺口
        let activity: [TranscriptSpan]
    }

    static let sampleRate: Double = 16_000

    /// 目标：说话段 RMS 拉到 −20 dBFS（峰值大约 −6 dBFS，留足余量）。
    static let targetSpeechRMSDB: Double = -20
    /// 最多放大 36 dB（2026-12-20 21:47 从 42 下调，此前试过 24 但真机回退）。
    ///
    /// 真机 2026-12-20 同日同段 600s 对照（`seg-20261220-101435-478.m4a`，语音 RMS −56.5 dB）：
    ///   - 42 dB 上限（实际 +36.5 dB）：SpeechAnalyzer 覆盖 27.8%→48.8%，WhisperKit 20.4%；
    ///   - 24 dB 上限（实际 +24.0 dB）：SpeechAnalyzer 降至 29.3%，WhisperKit 仅 8.8%（33 段/90 词）。
    /// 识别引擎依赖足够的输入电平，放大不足（约 −32 dBFS）带来的漏识别比削波更伤；
    /// 36 dB 上限对 −52~−57 dB 的录音几乎等同原来的实际增益（+32~+36 dB），只裁掉更极端的过度放大。
    static let maxGainDB: Double = 36

    // MARK: 入口

    /// 读 `source`，归一化后写成 16 kHz 单声道 16-bit WAV 到 `destination`。
    @discardableResult
    static func normalize(
        source: URL,
        destination: URL,
        progress: ((Double) -> Void)? = nil
    ) throws -> Report {
        let file = try AVAudioFile(forReading: source)
        // 读入约占总进度 0–45%
        let samples = try readMono(file) { fraction in progress?(fraction * 0.45) }
        progress?(0.5)

        let analysis = analyze(samples)
        // 用放大前的样本做语音活动估计：保留原始信噪比，避免把底噪一起泵起来。
        let activity = SpeechActivity.spans(samples: samples, sampleRate: sampleRate)
        let gain = Float(pow(10, analysis.gainDB / 20))
        var output = [Float](repeating: 0, count: samples.count)

        let knee: Float = 0.7
        let ceiling: Float = 0.98
        var limited = 0
        var outputPeak: Float = 0
        let stride = max(1, samples.count / 200)
        for index in samples.indices {
            if index % stride == 0 {
                // 放大与限幅约占 50–90%
                progress?(0.5 + 0.4 * Double(index) / Double(max(1, samples.count)))
            }
            let amplified = samples[index] * gain
            let magnitude = abs(amplified)
            let value: Float
            if magnitude <= knee {
                value = amplified
            } else {
                limited += 1
                let squashed = knee + (ceiling - knee) * tanh((magnitude - knee) / (ceiling - knee))
                value = amplified < 0 ? -squashed : squashed
            }
            output[index] = value
            outputPeak = max(outputPeak, abs(value))
        }

        progress?(0.92)
        try writeMono(output, to: destination)
        progress?(1.0)

        return Report(
            duration: Double(samples.count) / sampleRate,
            inputPeakDB: analysis.inputPeakDB,
            outputPeakDB: Double(20 * log10(max(Double(outputPeak), 1e-7))),
            speechRMSDB: analysis.speechRMSDB,
            gainDB: analysis.gainDB,
            limitedFrames: limited,
            activity: activity
        )
    }

    // MARK: 读

    /// 读成 16 kHz 单声道 Float32。手表录的 m4a 本来就是
    /// 16 kHz 单声道 float PCM，走直读；其他格式才过转换器。
    static func readMono(_ file: AVAudioFile, progress: ((Double) -> Void)? = nil) throws -> [Float] {
        let sourceFormat = file.processingFormat
        let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )!

        if sourceFormat.commonFormat == .pcmFormatFloat32,
           sourceFormat.channelCount == 1,
           abs(sourceFormat.sampleRate - sampleRate) < 0.5 {
            var samples: [Float] = []
            samples.reserveCapacity(Int(file.length))
            let capacity: AVAudioFrameCount = 32_768
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: capacity) else { break }
                try file.read(into: buffer)
                if buffer.frameLength == 0 { break }
                if file.length > 0 {
                    progress?(min(1, Double(file.framePosition) / Double(file.length)))
                }
                if let channel = buffer.floatChannelData?[0] {
                    samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                }
            }
            return samples
        }

        guard let converter = AVAudioConverter(from: sourceFormat, to: target) else {
            throw NormalizeError.converter
        }
        let inputCapacity = AVAudioFrameCount(max(1, file.length))
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: inputCapacity) else {
            throw NormalizeError.converter
        }
        try file.read(into: inputBuffer)

        let ratio = sampleRate / sourceFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio) + 1024
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outputCapacity) else {
            throw NormalizeError.converter
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }
        if status == .error {
            throw error ?? NormalizeError.converter
        }
        guard let channel = outputBuffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength)))
    }

    // MARK: 电平分析

    struct LevelAnalysis {
        let inputPeakDB: Double
        let speechRMSDB: Double
        let gainDB: Double
        let activeBlocks: Int
        let noiseFloorDB: Double
    }

    /// 20 ms 一块统计 RMS；噪声底取 10 分位，语音电平取「高于噪声底 8 dB」
    /// 那些块的中位数。没有足够活跃块（纯静音/底噪）就不放大。
    static func analyze(_ samples: [Float]) -> LevelAnalysis {
        let block = Int(sampleRate * 0.02)
        var levels: [Double] = []
        levels.reserveCapacity(samples.count / block + 1)

        var peak: Float = 0
        for sample in samples {
            let magnitude = abs(sample)
            if magnitude > peak { peak = magnitude }
        }
        let inputPeakDB = Double(20 * log10(max(Double(peak), 1e-7)))

        var index = 0
        while index + block <= samples.count {
            var sum: Double = 0
            for offset in index..<(index + block) {
                let value = Double(samples[offset])
                sum += value * value
            }
            let rms = (sum / Double(block)).squareRoot()
            levels.append(20 * log10(max(rms, 1e-7)))
            index += block
        }
        guard !levels.isEmpty else {
            return LevelAnalysis(inputPeakDB: inputPeakDB, speechRMSDB: inputPeakDB, gainDB: 0, activeBlocks: 0, noiseFloorDB: inputPeakDB)
        }

        let sorted = levels.sorted()
        func percentile(_ p: Double) -> Double {
            let position = Int((Double(sorted.count - 1) * p).rounded())
            return sorted[min(sorted.count - 1, max(0, position))]
        }
        let floorDB = percentile(0.10)
        // −62 dB 以下算数字静音：噪声底很低时不要把底噪当门限
        let gate = max(floorDB + 8, -62)
        let active = levels.filter { $0 > gate }.sorted()

        let speechDB: Double
        let gainDB: Double
        if active.count >= 20 {
            speechDB = active[active.count / 2]
            gainDB = min(max(0, targetSpeechRMSDB - speechDB), maxGainDB)
        } else {
            speechDB = percentile(0.95)
            gainDB = 0
        }

        return LevelAnalysis(
            inputPeakDB: inputPeakDB,
            speechRMSDB: speechDB,
            gainDB: gainDB,
            activeBlocks: active.count,
            noiseFloorDB: floorDB
        )
    }

    // MARK: 写

    private static let wavSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ]

    /// 写 16 kHz 单声道 16-bit WAV。按 1 秒分块写，不占大 buffer。
    static func writeMono(_ samples: [Float], to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let file: AVAudioFile
        do {
            file = try AVAudioFile(
                forWriting: url,
                settings: wavSettings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
        } catch {
            throw NormalizeError.write
        }

        let chunkFrames = Int(sampleRate)
        var position = 0
        while position < samples.count {
            let count = min(chunkFrames, samples.count - position)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(count)
            ) else {
                throw NormalizeError.write
            }
            buffer.frameLength = AVAudioFrameCount(count)
            if let pointer = buffer.int16ChannelData?[0] {
                for offset in 0..<count {
                    let value = max(-1, min(1, samples[position + offset]))
                    pointer[offset] = Int16((value * 32_767).rounded())
                }
            }
            try file.write(from: buffer)
            position += count
        }
    }

    // MARK: 分窗切点

    /// 给旧引擎（`SFSpeechRecognizer`）切窗用的切点：每约 `window` 秒一刀，
    /// 刀口落在 ±`search`/2 秒内最安静的一个 20 ms 块里，避免把一个词切成两半。
    /// 返回升序帧下标，首尾是 0 与总数；尾巴不足 `minTail` 秒就并进前一个窗。
    static func cutPoints(
        samples: [Float],
        sampleRate: Double,
        window: Double = 50,
        search: Double = 2.0,
        minTail: Double = 8
    ) -> [Int] {
        let total = samples.count
        let windowFrames = Int(window * sampleRate)
        let searchFrames = Int(search / 2 * sampleRate)
        let minTailFrames = Int(minTail * sampleRate)
        let block = max(1, Int(sampleRate * 0.02))

        guard total > windowFrames + minTailFrames, windowFrames > 0 else { return [0, total] }

        func rms(at start: Int) -> Double {
            let lower = max(0, min(start, total - 1))
            let upper = min(total, lower + block)
            guard upper > lower else { return .infinity }
            var sum: Double = 0
            for i in lower..<upper {
                let v = Double(samples[i])
                sum += v * v
            }
            return (sum / Double(upper - lower)).squareRoot()
        }

        var points: [Int] = [0]
        var cursor = windowFrames
        while cursor < total - minTailFrames {
            let lower = max(points[points.count - 1] + block, cursor - searchFrames)
            let upper = min(total - 1, cursor + searchFrames)
            var bestIndex = cursor
            var bestRMS = Double.infinity
            var probe = lower
            while probe <= upper {
                let value = rms(at: probe)
                if value < bestRMS {
                    bestRMS = value
                    bestIndex = probe
                }
                probe += block
            }
            points.append(bestIndex)
            cursor = bestIndex + windowFrames
        }
        points.append(total)
        return points
    }
}
