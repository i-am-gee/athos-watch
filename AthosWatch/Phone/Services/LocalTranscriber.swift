import AVFoundation
import Foundation
import Speech

/// 手机侧的系统语音识别。
///
/// 为什么转写只能在手机上做：watchOS 27.2 SDK 里根本没有 `Speech.framework`
/// （`ls .../WatchOS27.2.sdk/System/Library/Frameworks | grep Speech` 无输出），
/// 所以「手表自己把声音变成字」在系统层面不成立。这不是取舍，是边界。
///
/// 两条引擎，按可用性降级：
///
///   1. **SpeechAnalyzer + SpeechTranscriber**（iOS 26+，端侧）：为长音频设计，
///      整段 10 分钟文件直接喂进去，结果逐段带 audioTimeRange，不截断。
///      这是 2026-12-15 真机实测后被换上的主路径——旧引擎对 600 秒文件
///      只认出了末尾 20 秒或中间 6 秒（日志：`转写覆盖只到 374.9s / 600.0s`），
///      10 分钟录音的转写稿只剩一句话。
///   2. **SFSpeechRecognizer**（iOS 17+ 兜底）：旧引擎对长文件有约 1 分钟的
///      上限，所以这里自己按 ~50 秒切窗（切点落在静音处），逐窗识别后把时间戳
///      偏移回去再拼起来。仍然优先端侧模型，跑不了才退到系统服务。
///
/// 两条路都先过 `AudioNormalizer`：真机录音的说话段比正常电平低 25–30 dB，
/// 不放大时 on-device 识别出来的基本是乱码（详见 AudioNormalizer 的注释）。
@MainActor
enum LocalTranscriber {

    /// 复用同一个识别器实例。
    ///
    /// 每段都新建 `SFSpeechRecognizer` 会踩到一个很难查的坑：
    /// 前一个实例还持有着底层资源时，新实例的 task 会直接报
    /// 「Failed to initialize recognizer」——错误发生在 task 启动瞬间，
    /// 看起来像权限问题，其实是实例竞争。
    private static var shared: SFSpeechRecognizer?

    private static func recognizer(_ locale: Locale) -> SFSpeechRecognizer? {
        if let shared, shared.locale == locale { return shared }
        let made = SFSpeechRecognizer(locale: locale)
        shared = made
        return made
    }

    /// 句子模型与聚段规则都在 `Shared/Domain/ParagraphGrouper.swift`。
    /// 放在那边是为了能在 macOS 上跑用例——本文件 `import Speech`，macOS 编不过，
    /// 规则留在这里就永远进不了 `make promises`。
    typealias Sentence = ParagraphGrouper.Sentence

    private static let grouper = ParagraphGrouper()

    /// 调试用语言开关：`-locale en-US`。
    private static var debugLocale: Locale? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-locale"), index + 1 < args.count else { return nil }
        return Locale(identifier: args[index + 1])
    }

    struct Outcome {
        let sentences: [Sentence]
        let engine: String
    }

    enum TranscribeError: LocalizedError {
        case unauthorized
        case unavailable
        case noSpeech
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .unauthorized: return "语音识别权限被拒绝"
            case .unavailable: return "这台设备的语音识别暂时不可用"
            case .noSpeech: return "这段音频里没识别出文字"
            case .failed(let reason): return "识别失败：\(reason)"
            }
        }
    }

    // MARK: 权限

    static func requestAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        switch current {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        @unknown default:
            return false
        }
    }

    // MARK: 转写主流程

    static func transcribe(url: URL, locale: Locale? = nil) async throws -> Outcome {
        let locale = locale ?? debugLocale ?? Locale(identifier: "zh-CN")
        guard await requestAuthorization() else { throw TranscribeError.unauthorized }

        // 1. 归一化：读出 16 kHz 单声道、按说话电平放大、写成临时 WAV
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("athos-asr", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let normalizedURL = scratch.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: normalizedURL) }

        let report: AudioNormalizer.Report
        do {
            report = try AudioNormalizer.normalize(source: url, destination: normalizedURL)
        } catch {
            throw TranscribeError.failed("音频预处理失败：\(error.localizedDescription)")
        }
        LinkLog.write(String(
            format: "手机：归一化 %@ 片长 %.1fs 语音RMS %.1fdB 增益 +%.1fdB 峰值 %.1f→%.1fdB 限幅 %d 帧",
            url.lastPathComponent, report.duration, report.speechRMSDB, report.gainDB,
            report.inputPeakDB, report.outputPeakDB, report.limitedFrames
        ))

        var failures: [String] = []
        // 设置 → 转写方式。系统转写跳过端侧长音频引擎，直接走 SFSpeechRecognizer 的系统服务；
        // 速度/网络策略由系统决定。默认本机，录音不出这台手机。
        let mode = AppSettings.shared.transcriptionMode

        // 2. iOS 26+：SpeechAnalyzer 长音频端侧转写（仅「本机转写」）
        if mode == .local, #available(iOS 26.0, *) {
            do {
                let raw = try await analyzerSentences(url: normalizedURL, locale: locale)
                let sentences = grouping(raw)
                if !sentences.isEmpty {
                    return Outcome(sentences: sentences, engine: "speech-analyzer")
                }
                failures.append("SpeechAnalyzer 没有返回结果")
            } catch {
                failures.append("SpeechAnalyzer：\(error.localizedDescription)")
                LinkLog.write("手机：SpeechAnalyzer 不可用/失败 → \(error.localizedDescription)，改走分窗识别")
            }
        }

        // 3. 兜底/系统转写：SFSpeechRecognizer 分窗
        do {
            let result = try await windowed(url: normalizedURL, locale: locale, forceSystem: mode == .system)
            let sentences = grouping(result.sentences)
            guard !sentences.isEmpty else { throw TranscribeError.noSpeech }
            return Outcome(sentences: sentences, engine: result.engine)
        } catch {
            let detail = (failures + [error.localizedDescription]).joined(separator: "；")
            throw TranscribeError.failed(detail)
        }
    }

    private static func grouping(_ sentences: [Sentence]) -> [Sentence] {
        grouper.group(grouper.mergeUnfinished(sentences))
    }

    // MARK: SpeechAnalyzer（iOS 26+）

    @available(iOS 26.0, *)
    private static func analyzerSentences(url: URL, locale: Locale) async throws -> [Sentence] {
        guard SpeechTranscriber.isAvailable else { throw TranscribeError.unavailable }
        var supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        if supported == nil {
            supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN"))
        }
        guard let supported else {
            throw TranscribeError.failed("SpeechTranscriber 不支持语种 \(locale.identifier)")
        }

        let transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )

        // 语言模型资产：已安装就直接用；没装就下一次（首次可能要联网）。
        // 下载失败会抛错，由上层降级到分窗识别。
        let status = await AssetInventory.status(forModules: [transcriber])
        if status != .installed {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                LinkLog.write("手机：SpeechAnalyzer 正在安装 \(supported.identifier) 端侧模型…")
                try await request.downloadAndInstall()
                LinkLog.write("手机：SpeechAnalyzer 端侧模型安装完成")
            }
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])

        // 先开始收结果再喂音频：结果流必须在分析完成前被消费
        let collector = Task { () throws -> [SpeechTranscriber.Result] in
            var collected: [SpeechTranscriber.Result] = []
            for try await result in transcriber.results {
                collected.append(result)
            }
            return collected
        }

        do {
            let audioFile = try AVAudioFile(forReading: url)
            let last = try await analyzer.analyzeSequence(from: audioFile)
            if let last {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let results = try await collector.value
            LinkLog.write("手机：SpeechAnalyzer 返回 \(results.count) 条结果  locale=\(supported.identifier) 片长 \(String(format: "%.1f", Double(audioFile.length) / audioFile.processingFormat.sampleRate))s")
            return sentences(from: results)
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    /// 把 SpeechTranscriber 的 result 展开成带时间的句子。
    /// 一个 result 可能含多句：按句末标点切开，时间按字数比例分摊到该 result 的区间内。
    @available(iOS 26.0, *)
    private static func sentences(from results: [SpeechTranscriber.Result]) -> [Sentence] {
        var output: [Sentence] = []
        for result in results {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let startSeconds = result.range.start.seconds
            let start = startSeconds.isFinite ? max(0, startSeconds) : 0
            let durationSeconds = result.range.duration.seconds
            let duration = durationSeconds.isFinite && durationSeconds > 0.2 ? durationSeconds : 0.2

            let parts = ParagraphGrouper.splitSentences(text)
            if parts.count <= 1 {
                output.append(Sentence(text: text, start: start, duration: duration))
                continue
            }
            let totalCharacters = max(1, text.count)
            var consumed = 0
            for part in parts {
                let partStart = start + duration * Double(consumed) / Double(totalCharacters)
                let partDuration = max(0.2, duration * Double(part.count) / Double(totalCharacters))
                output.append(Sentence(text: part, start: partStart, duration: partDuration))
                consumed += part.count
            }
        }
        return output
    }

    // MARK: SFSpeechRecognizer 分窗兜底

    private struct WindowedOutcome {
        let sentences: [Sentence]
        let engine: String
    }

    private static func windowed(url: URL, locale: Locale, forceSystem: Bool = false) async throws -> WindowedOutcome {
        guard let engineRecognizer = Self.recognizer(locale), engineRecognizer.isAvailable else {
            throw TranscribeError.unavailable
        }
        // 设置里选了「系统转写」，或调试开关 `-serverASR`：强制走系统服务，不用端侧模型。
        let forcedServer = forceSystem || ProcessInfo.processInfo.arguments.contains("-serverASR")
        let onDevice = !forcedServer && engineRecognizer.supportsOnDeviceRecognition
        let engine = onDevice ? "on-device" : "server"

        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let samples = try AudioNormalizer.readMono(file)
        guard !samples.isEmpty else { throw TranscribeError.noSpeech }

        let points = AudioNormalizer.cutPoints(samples: samples, sampleRate: rate)
        let windows = max(0, points.count - 1)
        LinkLog.write("手机：分窗识别 \(windows) 窗（约 50s/窗，切点取静音处）engine=\(engine)")

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("athos-asr", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        var collected: [Sentence] = []
        var windowErrors: [String] = []

        for index in 0..<windows {
            let start = points[index]
            let end = points[index + 1]
            guard end - start > Int(rate * 0.3) else { continue }

            let partURL = scratch.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: partURL) }
            try AudioNormalizer.writeMono(Array(samples[start..<end]), to: partURL)

            let offset = Double(start) / rate
            do {
                let part = try await recognizeWindow(partURL, engineRecognizer: engineRecognizer, onDevice: onDevice)
                for sentence in part {
                    collected.append(Sentence(
                        text: sentence.text,
                        start: offset + sentence.start,
                        duration: sentence.duration
                    ))
                }
            } catch TranscribeError.noSpeech {
                LinkLog.write("手机：第 \(index + 1)/\(windows) 窗没有语音，跳过")
            } catch {
                windowErrors.append("第 \(index + 1) 窗：\(error.localizedDescription)")
            }
        }

        guard !collected.isEmpty else {
            throw TranscribeError.failed(windowErrors.isEmpty
                ? "这段音频里没识别出文字"
                : windowErrors.joined(separator: "；"))
        }
        if !windowErrors.isEmpty {
            LinkLog.write("手机：分窗识别有 \(windowErrors.count) 窗失败：\(windowErrors.joined(separator: "；"))")
        }
        return WindowedOutcome(sentences: collected, engine: engine)
    }

    private static func recognizeWindow(_ url: URL, engineRecognizer: SFSpeechRecognizer, onDevice: Bool) async throws -> [Sentence] {
        var lastError: Error = TranscribeError.unavailable
        for attempt in 1...2 {
            do {
                return try await runRequest(url: url, engineRecognizer: engineRecognizer, onDevice: onDevice)
            } catch TranscribeError.noSpeech {
                throw TranscribeError.noSpeech
            } catch {
                lastError = error
                if attempt == 1 {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                }
            }
        }
        throw lastError
    }

    private static func runRequest(url: URL, engineRecognizer: SFSpeechRecognizer, onDevice: Bool) async throws -> [Sentence] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        // 口语长句用 dictation 更准；不要用 .search，那会把时间词当搜索关键词砍掉。
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = onDevice

        let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SFSpeechRecognitionResult, Error>) in
            var resumed = false
            engineRecognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: result)
                    return
                }
                if let error {
                    resumed = true
                    let text = error.localizedDescription
                    if text.localizedCaseInsensitiveContains("no speech") {
                        continuation.resume(throwing: TranscribeError.noSpeech)
                    } else {
                        continuation.resume(throwing: TranscribeError.failed(text))
                    }
                }
            }
        }
        let sentences = group(result.bestTranscription.segments)
        guard !sentences.isEmpty else { throw TranscribeError.noSpeech }
        return sentences
    }

    // MARK: 聚句（旧引擎的 segment → 句）

    /// `SFTranscriptionSegment` 在中文里是按词（甚至单字）切的，
    /// 直接把每个 segment 当成一句话，会得到「我 / 周五 / 前 / 把 / 报价 / 发给 / 小李」，
    /// 承诺解析器一句都认不出来。所以这里按停顿和标点重新聚成句子。
    private static func group(_ segments: [SFTranscriptionSegment]) -> [Sentence] {
        guard !segments.isEmpty else { return [] }

        var result: [Sentence] = []
        var buffer = ""
        var start: Double = segments[0].timestamp
        var end: Double = start

        func flush() {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                result.append(Sentence(text: text, start: start, duration: max(0.2, end - start)))
            }
            buffer = ""
        }

        for (index, segment) in segments.enumerated() {
            if buffer.isEmpty { start = segment.timestamp }
            buffer += segment.substring
            end = segment.timestamp + segment.duration

            let next = index + 1 < segments.count ? segments[index + 1] : nil
            // 三种断句：句末标点、明显停顿、已经太长
            let last = buffer.last
            let endsSentence = last.map { ParagraphGrouper.sentenceEnders.contains($0) } ?? false
            // 以「，、：」结尾说明话还在继续，这种地方绝不断句。
            let continues = last.map { "，、：,:".contains($0) } ?? false
            // 0.55 秒太短：真机录音里词与词之间常有半秒以上的自然停顿，
            // 实测把「…提醒我一下要 / 参加市政府的 / 演讲。」切成三段，
            // 后两段各自变成没有时间的孤立任务。
            let longPause = next.map { $0.timestamp - end > 1.2 } ?? false
            let tooLong = buffer.count > 60

            if endsSentence || next == nil || ((longPause || tooLong) && !continues) {
                // 标点本身留在句子里，承诺解析器靠它判断疑问句
                flush()
            } else if ParagraphGrouper.needsSpace(buffer, segment.substring) {
                buffer += " "
            }
        }

        flush()
        return result
    }
}
