import Foundation
import Speech

/// 手机侧的系统语音识别。
///
/// 为什么转写只能在手机上做：watchOS 27.2 SDK 里根本没有 `Speech.framework`
/// （`ls .../WatchOS27.2.sdk/System/Library/Frameworks | grep Speech` 无输出），
/// 所以「手表自己把声音变成字」在系统层面不成立。这不是取舍，是边界。
///
/// 用 `SFSpeechRecognizer` 而不是 iOS 26 新的 `SpeechAnalyzer`：
/// 前者在 iOS 27 头文件里仍是 `API_AVAILABLE(ios(10.0))`、未标弃用，
/// 且 `requiresOnDeviceRecognition` 这条路径成熟、不需要先下载语言资产。
/// 等这条链路稳定了再换 `SpeechAnalyzer` 换取更好的长音频与标点。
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
    ///
    /// 存在的理由很具体——要验证「10 分钟长片会不会被识别引擎截断」，
    /// 手边只有英文语音包（中文语音没下载，`say` 只吐出 10 毫秒静音）。
    /// 而 SFSpeech 的时长上限与语种无关，用英文能验同一件事。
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

    // MARK: 转写

    static func transcribe(url: URL, locale: Locale? = nil) async throws -> Outcome {
        let locale = locale ?? debugLocale ?? Locale(identifier: "zh-CN")
        guard await requestAuthorization() else { throw TranscribeError.unauthorized }

        // 一次失败就重试一次。系统识别器偶尔会在上一个 task 的资源
        // 还没回收时直接报「Failed to initialize recognizer」，
        // 隔不到一秒再来一次就好了——这种失败不该让用户看到「转写失败」。
        var lastError: Error = TranscribeError.unavailable
        for attempt in 1...2 {
            do {
                return try await run(url: url, locale: locale)
            } catch {
                lastError = error
                if attempt == 1 {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                }
            }
        }
        throw lastError
    }

    private static func run(url: URL, locale: Locale) async throws -> Outcome {
        guard let recognizer = recognizer(locale), recognizer.isAvailable else {
            throw TranscribeError.unavailable
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        // 语记类的短句用 dictation 更准；不要用 .search，那会把
        // 「我周五前把报价发给小李」里的时间词当搜索关键词砍掉。
        request.taskHint = .dictation
        request.addsPunctuation = true

        // 设备上能跑就在设备上跑：录音不出手机。跑不了才退到系统服务，
        // 并在结果里如实标出来——engine 字段就是给排查用的。
        //
        // `-serverASR`：强制走系统服务，仅调试。存在的理由：模拟器里
        // `supportsOnDeviceRecognition` 报 true，但端侧模型资产并不在，
        // 于每一段都报「Failed to initialize recognizer」——看起来像识别服务
        // 挂了，其实是我们坚持要端侧。强制服务端就能把「引擎坏」和「资产缺」
        // 分开，这是判断该修哪边最快的办法。
        let forcedServer = ProcessInfo.processInfo.arguments.contains("-serverASR")
        let onDevice = !forcedServer && recognizer.supportsOnDeviceRecognition
        request.requiresOnDeviceRecognition = onDevice
        let engine = onDevice ? "on-device" : "server"

        let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SFSpeechRecognitionResult, Error>) in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: result)
                    return
                }
                if let error {
                    resumed = true
                    continuation.resume(throwing: TranscribeError.failed(error.localizedDescription))
                }
            }
        }

        let sentences = grouper.group(grouper.mergeUnfinished(group(result.bestTranscription.segments)))
        guard !sentences.isEmpty else { throw TranscribeError.noSpeech }
        return Outcome(sentences: sentences, engine: engine)
    }

    // MARK: 聚句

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
            let endsSentence = last.map { "。！？!?…；;".contains($0) } ?? false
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
