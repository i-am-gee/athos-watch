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

    /// 调试开关 `-serverASR`（强制走系统服务排查用）只在 DEBUG 构建里生效：
    /// Release 下哪怕带了这个参数也不能改变本机识别策略（N09 附带）。
    private static var forceServerRequested: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-serverASR")
        #else
        return false
        #endif
    }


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
        /// 完整度审计：疑似语音区间里还有多少没转出文字（尾部静默不算缺口）
        let audit: TranscriptAudit
        /// 识别质量（R09）：低置信度/无效时间/乱序词会让结果强制进入候选比较或补核
        var quality: RecognitionQuality? = nil

        var requiresSecondaryRecognition: Bool {
            quality?.requiresSecondaryRecognition ?? false
        }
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

    /// `preferWhisper` 仅供 DEBUG 探针使用：有 WhisperKit 候选时直接返回它（即使不完整），
    /// 用于把 WhisperKit 文本与 Apple 端侧结果单独取出来对比。
    static func transcribe(
        url: URL,
        locale: Locale? = nil,
        preferWhisper: Bool = false,
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> Outcome {
        let locale = locale ?? debugLocale ?? Locale(identifier: "zh-CN")
        progress?(TranscriptionProgress(stage: .normalizing, note: "读取并归一化音频"))

        // 1. 归一化：读出 16 kHz 单声道、按说话电平放大、写成临时 WAV
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("athos-asr", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let normalizedURL = scratch.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: normalizedURL) }

        let report: AudioNormalizer.Report
        do {
            let source = url
            let destination = normalizedURL
            // 归一化是同步重任务（整段读入 + 放大 + 写回），放到后台执行，
            // 让进度能逐阶段刷新到界面，不阻塞主线程。
            report = try await Task.detached(priority: .userInitiated) {
                var lastStep = -1
                return try AudioNormalizer.normalize(source: source, destination: destination) { fraction in
                    let step = Int((fraction * 100).rounded())
                    guard step != lastStep else { return }
                    lastStep = step
                    progress?(TranscriptionProgress(stage: .normalizing, completed: fraction, total: 1))
                }
            }.value
        } catch {
            throw TranscribeError.failed("音频预处理失败：\(error.localizedDescription)")
        }
        progress?(TranscriptionProgress(stage: .normalizing, completed: 1, total: 1, note: "音频预处理完成"))
        LinkLog.write(String(
            format: "手机：归一化 %@ 片长 %.1fs 语音RMS %.1fdB 增益 +%.1fdB 峰值 %.1f→%.1fdB 限幅 %d 帧 疑似语音 %.1fs/%d段",
            url.lastPathComponent, report.duration, report.speechRMSDB, report.gainDB,
            report.inputPeakDB, report.outputPeakDB, report.limitedFrames,
            TranscriptSpans.totalDuration(report.activity), report.activity.count
        ))

        var failures: [String] = []
        // 术语表（设置里维护）：作为 Apple 引擎的上下文提示，减少专有名词/缩写误识别。
        let glossary = AppSettings.shared.transcriptionTerms
        // 设置 → 转写方式。系统转写跳过端侧长音频引擎，直接走 SFSpeechRecognizer 的系统服务；
        // 速度/网络策略由系统决定。默认本机，录音不出这台手机。
        var mode = AppSettings.shared.transcriptionMode
        // 选了云端转写但配置不完整（没填地址/模型/Key）：直接失败会让所有录音卡在失败态，
        // 这里退回本机引擎并明确提示；已配置完整时云端请求失败仍照常报错，不静默回退。
        if mode == .cloud && !AppSettings.shared.isCloudConfigured {
            LinkLog.write("手机：已选云端转写但配置不完整，本次改用本机转写")
            progress?(TranscriptionProgress(
                stage: .preparingEngine,
                note: "云端转写未配置完整，本次改用本机转写"
            ))
            mode = .local
        }
        // 调试开关 `-serverASR`：跳过长音频端侧引擎，强制走服务端分窗（排查用）。
        let forceServer = Self.forceServerRequested
        let allowServer = mode == .system || forceServer

        // 1.5 云端转写（用户可选）：OpenAI 兼容 /audio/transcriptions。
        // 录音会上传到用户配置的服务；失败时明确报错并保留音频，不静默切回本机。
        if mode == .cloud {
            let settings = AppSettings.shared
            progress?(TranscriptionProgress(stage: .preparingEngine, engine: "cloud", note: "准备云端转写请求"))
            do {
                let cloud = try await CloudTranscriber.transcribe(
                    url: normalizedURL,
                    duration: report.duration,
                    config: settings.cloudConfig,
                    apiKey: settings.cloudCredential,
                    glossary: glossary,
                    progress: progress
                )
                let sentences = grouping(cloud.sentences, engine: cloud.engine)
                guard !sentences.isEmpty else { throw TranscribeError.noSpeech }
                progress?(TranscriptionProgress(stage: .auditing, engine: cloud.engine, note: "核对转写完整度"))
                // 纯文本响应的按比例时间只是近似定位，不进入完整度审计的证据。
                let audit = auditor(cloud.timingEstimated ? [] : cloud.spans, report: report, hasText: true)
                logAudit(audit, engine: cloud.engine)
                return Outcome(sentences: sentences, engine: cloud.engine, audit: audit, quality: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as TranscribeError {
                throw error
            } catch {
                throw TranscribeError.failed(error.localizedDescription)
            }
        }

        // 2. 本机转写（默认）：WhisperKit large-v3 端侧模型。
        //    中文口语/标点/语义完整度比 Apple Speech 稳；模型不可用或下载失败时
        //    再回退到下面的 Apple 端侧识别，保证转写链路不中断。
        //    R09：WhisperKit 结果先按词级时间审计，不完整时保留为候选并继续尝试
        //    Apple 端侧，最后按完整度/覆盖率比较，避免低质量结果直接覆盖更好的候选。
        //
        //    内存互斥：真机 8GB 设备上 Whisper large-v3 与端侧语义模型 Qwen3-4B（约 2.2GB）
        //    同时驻留会触到系统 per-process 内存上限被 Jetsam 杀掉（reason=per-process-limit，
        //    约 3.55GB），10 分钟录音总在转写中段被杀、永远转不完。进本机重内存引擎前先让
        //    语义模型把内存让出来，期间整理请求排队等待；全部转写结束后由配对调用释放。
        var holdsTranscriptionMemory = false
        defer {
            if holdsTranscriptionMemory {
                LocalTopicModelStore.shared.endTranscriptionExclusive()
            }
        }
        if mode == .local, !forceServer {
            if preferWhisper {
                LinkLog.write("手机：WhisperProbe 等语义模型让出内存后再载入 WhisperKit")
            }
            await LocalTopicModelStore.shared.beginTranscriptionExclusive()
            holdsTranscriptionMemory = true
        }

        var whisperCandidate: Outcome?
        if mode == .local, !forceServer {
            do {
                if let whisper = try await whisperOutcome(url: normalizedURL, report: report, locale: locale, progress: progress) {
                    if preferWhisper {
                        LinkLog.write("手机：WhisperProbe 强制取 WhisperKit 候选（完整性由日志审计给出，不等 Apple 端侧）")
                        return whisper
                    }
                    if whisper.audit.isComplete, !whisper.requiresSecondaryRecognition {
                        return whisper
                    }
                    whisperCandidate = whisper
                    progress?(TranscriptionProgress(
                        stage: .auditing,
                        engine: WhisperTranscription.engineLabel,
                        note: "转写结果不完整，改用 Apple 端侧识别补核"
                    ))
                    if whisper.requiresSecondaryRecognition {
                        let quality = whisper.quality
                        LinkLog.write(String(
                            format: "手机：WhisperKit 质量需补核 覆盖 %.1f%% 缺口 %d 处 低置信度 %.0f%% 无效时间 %d 乱序 %d，保留为候选并尝试 Apple 端侧",
                            whisper.audit.speechCoverage * 100, whisper.audit.gaps.count,
                            (quality?.lowConfidenceRatio ?? 0) * 100,
                            quality?.invalidWordCount ?? 0, quality?.outOfOrderWordCount ?? 0
                        ))
                    } else {
                        LinkLog.write(String(
                            format: "手机：WhisperKit 审计不完整 覆盖 %.1f%% 缺口 %d 处，保留为候选并尝试 Apple 端侧补核",
                            whisper.audit.speechCoverage * 100, whisper.audit.gaps.count
                        ))
                    }
                } else {
                    LinkLog.write("手机：WhisperKit 没有识别出文字，继续尝试 Apple 端侧识别")
                }
            } catch {
                failures.append("WhisperKit：\(error.localizedDescription)")
                progress?(TranscriptionProgress(
                    stage: .preparingEngine,
                    engine: "apple-on-device",
                    note: "本机模型不可用，改用 Apple 端侧识别"
                ))
                LinkLog.write("手机：WhisperKit 本机转写不可用/失败 → \(DiagnosticLogParser.errorCode(error))，改用 Apple 端侧识别")
            }
        }

        // Apple 语音识别（端侧兜底 / 系统转写）才需要系统授权；WhisperKit 全程端侧、不依赖它。
        // 如果已经有 WhisperKit 候选而用户拒绝 Apple 授权，返回候选（带缺口提示）而不是整段失败。
        guard await requestAuthorization() else {
            if let whisperCandidate {
                LinkLog.write("手机：Apple 语音识别未授权，保留 WhisperKit 候选结果（不完整）")
                return whisperCandidate
            }
            throw TranscribeError.unauthorized
        }

        // 3. iOS 26+：SpeechAnalyzer 长音频端侧转写（仅「本机转写」，且没有被调试开关强制走服务端）
        if mode == .local, !forceServer, #available(iOS 26.0, *) {
            do {
                progress?(TranscriptionProgress(stage: .preparingEngine, engine: "speech-analyzer", note: "准备本机语音识别资源"))
                let analyzerOutput = try await analyzerSentences(url: normalizedURL, locale: locale, glossary: glossary, progress: progress)
                let raw = analyzerOutput.sentences
                let analyzerQuality = analyzerOutput.quality
                // 审计区间取自**原始 result 层**、先截断再拆句：一条 60 秒的 result
                // 被拆成四句 15 秒不会绕过「只信首尾各 10 秒」的截断（N03）。
                let mainSpans = analyzerOutput.auditSpans
                var audit = auditor(mainSpans, report: report, hasText: !raw.isEmpty)
                let grouped = grouping(raw, engine: "speech-analyzer")
                if audit.isComplete, !grouped.isEmpty {
                    logAudit(audit, engine: "speech-analyzer")
                    return bestOutcome(
                        Outcome(sentences: grouped, engine: "speech-analyzer", audit: audit, quality: analyzerQuality),
                        whisperCandidate
                    )
                }
                if audit.isComplete, grouped.isEmpty {
                    // 识别器认为没有可转写内容（静默）：与分窗路径一致，交给下游报「没识别出文字」，
                    // 不能用空稿冒充「转写成功」。
                    failures.append("SpeechAnalyzer 没有返回结果")
                } else {
                    // 非空 ≠ 完整：10 分钟只出 1 句也会走到这里。按缺口局部补转，
                    // 补不到的地方保留在 audit.gaps 里交给界面提示与再次补转。
                    LinkLog.write("手机：SpeechAnalyzer 结果不完整 覆盖 \(Int((audit.speechCoverage * 100).rounded()))% 缺口 \(audit.gaps.count) 处 共 \(String(format: "%.1f", audit.gapSeconds))s，尝试局部补转")
                    if let repaired = await repairGaps(url: normalizedURL, duration: report.duration, gaps: audit.gaps, locale: locale, forceSystem: false, glossary: glossary, progress: progress),
                       !repaired.sentences.isEmpty {
                        let merged = TranscriptMerge.merge(primary: raw, supplement: repaired.sentences)
                        let mergedAudit = auditor(mainSpans + repaired.spans, report: report, hasText: !merged.isEmpty)
                        if !merged.isEmpty {
                            logAudit(mergedAudit, engine: "speech-analyzer+repair")
                            return bestOutcome(
                                Outcome(sentences: grouping(merged, engine: "speech-analyzer+repair"), engine: "speech-analyzer", audit: mergedAudit, quality: analyzerQuality),
                                whisperCandidate
                            )
                        }
                    }
                    if !raw.isEmpty {
                        // 补转没带来新文字，但主引擎有部分结果：保留部分稿与缺口，不谎称完整。
                        logAudit(audit, engine: "speech-analyzer(partial)")
                        return bestOutcome(
                            Outcome(sentences: grouping(raw, engine: "speech-analyzer"), engine: "speech-analyzer", audit: audit, quality: analyzerQuality),
                            whisperCandidate
                        )
                    }
                    failures.append("SpeechAnalyzer 没有返回完整结果")
                }
            } catch {
                failures.append("SpeechAnalyzer：\(error.localizedDescription)")
                LinkLog.write("手机：SpeechAnalyzer 不可用/失败 → \(DiagnosticLogParser.errorCode(error))，改走分窗识别")
            }
        }

        // 4. 兜底/系统转写：SFSpeechRecognizer 分窗
        do {
            progress?(TranscriptionProgress(
                stage: .transcribing,
                engine: allowServer ? "server" : "on-device",
                note: "开始分窗识别"
            ))
            let result = try await windowed(url: normalizedURL, locale: locale, forceSystem: allowServer, glossary: glossary, progress: progress)
            var raw = result.sentences
            // 审计优先用逐词/逐 segment 的细粒度时间，而不是聚句后的外包区间：
            // 聚句会把「我明天，……发给你。」合成一段跨越几十秒的句子，中间漏转会被盖住。
            var fineSpans = result.spans
            let failedRanges = result.failedRanges
            var audit = auditor(fineSpans, report: report, failedRanges: failedRanges, hasText: !raw.isEmpty)
            if !audit.isComplete {
                LinkLog.write("手机：分窗识别结果不完整 覆盖 \(Int((audit.speechCoverage * 100).rounded()))% 缺口 \(audit.gaps.count) 处 共 \(String(format: "%.1f", audit.gapSeconds))s，尝试局部补转")
                if let repaired = await repairGaps(url: normalizedURL, duration: report.duration, gaps: audit.gaps, locale: locale, forceSystem: allowServer, glossary: glossary, progress: progress),
                   !repaired.sentences.isEmpty {
                    raw = TranscriptMerge.merge(primary: raw, supplement: repaired.sentences)
                    fineSpans += repaired.spans
                    audit = auditor(fineSpans, report: report, failedRanges: failedRanges, hasText: !raw.isEmpty)
                }
            }
            let sentences = grouping(raw, engine: result.engine)
            guard !sentences.isEmpty else { throw TranscribeError.noSpeech }
            logAudit(audit, engine: result.engine)
            return bestOutcome(Outcome(sentences: sentences, engine: result.engine, audit: audit), whisperCandidate)
        } catch {
            if let whisperCandidate {
                LinkLog.write("手机：Apple 分窗识别失败（\(DiagnosticLogParser.errorCode(error))），保留 WhisperKit 候选结果")
                return whisperCandidate
            }
            let detail = (failures + [error.localizedDescription]).joined(separator: "；")
            throw TranscribeError.failed(detail)
        }
    }

    /// 当前切分管线版本（落盘记录带此版本，供旧稿降级比较识别口径）：
    /// 2 = utterance 级原话聚合（桥接 4s 空洞、吸收 6s 内碎片、拒识重复幻觉）+ 引擎质量门控。
    static let pipelineVersion = 2

    /// 单个缺口达到该秒数 = 一大段疑似语音没有任何识别文字（不是换气/半句停顿）。
    /// 真机 10 分钟录音上观察到 WhisperKit 首窗偶发整窗未转出（0–30s 丢失、缺口 46.3s 中约 23s 在此），
    /// 这类候选即使词级时间可靠也不能压过没有大缺口的候选。
    private static let largeGapSeconds = 8.0

    /// 候选质量比较（R09）：完整且无需补核 > 无大缺口（<8s）> 词级时间可靠性 > 异常少 >
    /// 覆盖率 > 低置信度比例低 > 文字量；低质量结果不能因为字多胜出。
    private static func bestOutcome(_ primary: Outcome, _ alternative: Outcome?) -> Outcome {
        guard let alternative else { return primary }
        struct Score {
            let complete: Int
            let largeGap: Int
            let reliableTiming: Int
            let anomalies: Int
            let coverage: Double
            let lowConfidence: Double
            let characters: Int
        }
        func score(_ outcome: Outcome) -> Score {
            let quality = outcome.quality
            let complete = outcome.audit.isComplete && !(quality?.requiresSecondaryRecognition ?? false)
            let hasLargeGap = outcome.audit.gaps.contains { $0.duration >= Self.largeGapSeconds }
            return Score(
                complete: complete ? 1 : 0,
                largeGap: hasLargeGap ? 1 : 0,
                // 未提供质量统计的候选（如 Apple 端侧）不能默认得到最优值（X09/R09-C）
                reliableTiming: quality?.hasReliableWordTiming == true ? 1 : 0,
                anomalies: quality.map { $0.invalidWordCount + $0.outOfOrderWordCount * 2 } ?? 1,
                coverage: outcome.audit.speechCoverage,
                lowConfidence: quality?.lowConfidenceRatio ?? 0.5,
                characters: outcome.sentences.reduce(0) { $0 + $1.text.count }
            )
        }
        let a = score(primary)
        let b = score(alternative)
        if a.complete != b.complete { return a.complete > b.complete ? primary : alternative }
        if a.largeGap != b.largeGap { return a.largeGap < b.largeGap ? primary : alternative }
        // 2026-12-20 真机同一段 600s 实测：SpeechAnalyzer 覆盖 27.8%~48.8%，WhisperKit 仅 8.8%~20.4%。
        // 两者都残缺时若仍按「词级时间可靠」把覆盖低 20 多个百分点的 Whisper 判胜，
        // 近半段内容没有任何文字。覆盖差距悬殊（≥15 个百分点且高覆盖方至少 1.5 倍）时覆盖率优先。
        let higherCoverage = max(a.coverage, b.coverage)
        let lowerCoverage = min(a.coverage, b.coverage)
        if higherCoverage - lowerCoverage >= 0.15, higherCoverage >= lowerCoverage * 1.5 {
            return a.coverage > b.coverage ? primary : alternative
        }
        if a.reliableTiming != b.reliableTiming { return a.reliableTiming > b.reliableTiming ? primary : alternative }
        if a.anomalies != b.anomalies { return a.anomalies < b.anomalies ? primary : alternative }
        if abs(a.coverage - b.coverage) > 0.01 { return a.coverage > b.coverage ? primary : alternative }
        if abs(a.lowConfidence - b.lowConfidence) > 0.02 { return a.lowConfidence < b.lowConfidence ? primary : alternative }
        return a.characters >= b.characters ? primary : alternative
    }

    /// WhisperKit 端侧转写：返回聚好段的结果，并用**词级时间**审计覆盖（R09）。
    /// 没有识别出文字（静默/无语音）返回 nil，由调用方继续走 Apple 端侧识别。
    private static func whisperOutcome(
        url: URL,
        report: AudioNormalizer.Report,
        locale: Locale,
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> Outcome? {
        let language = locale.language.languageCode?.identifier ?? "zh"
        let result = try await WhisperTranscription.transcribe(
            url: url,
            language: language,
            audioDuration: report.duration,
            progress: progress
        )
        guard !result.sentences.isEmpty else { return nil }
        let grouped = grouping(result.sentences, engine: WhisperTranscription.engineLabel)
        guard !grouped.isEmpty else { return nil }
        if result.quality.requiresSecondaryRecognition {
            let quality = result.quality
            LinkLog.write(String(
                format: "手机：WhisperKit 质量标记需补核 可靠词时间=%@ 低置信度 %.0f%% 无效 %d 乱序 %d",
                quality.hasReliableWordTiming ? "是" : "否", quality.lowConfidenceRatio * 100,
                quality.invalidWordCount, quality.outOfOrderWordCount
            ))
        }
        let audit = auditor(result.spans, report: report, hasText: true)
        logAudit(audit, engine: WhisperTranscription.engineLabel)
        return Outcome(
            sentences: grouped,
            engine: WhisperTranscription.engineLabel,
            audit: audit,
            quality: result.quality
        )
    }

    /// 由聚句结果回退构造审计区间：仅限文字非空且时间有效的句子；
    /// 不给无效时间补 0.05s，避免无证据的句子被算作覆盖（F04）。
    private static func spans(of sentences: [Sentence]) -> [TranscriptSpan] {
        sentences.compactMap { sentence -> TranscriptSpan? in
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  sentence.start.isFinite,
                  sentence.duration.isFinite,
                  sentence.duration > 0 else { return nil }
            let start = max(0, sentence.start)
            return TranscriptSpan(start: start, end: start + sentence.duration)
        }
    }

    /// 原话条目聚合（2026-12-20）：输入 ASR 片段，输出可直接当作「一条原话」的 utterance。
    ///
    /// 旧实现 `group(mergeUnfinished(...))` 要求「上一句没有句末标点 + 间隔 <2.5s」且每段 ≤3 句，
    /// 真机上 92% 相邻片段间隔 ≥2s、Whisper 又常给短段补句号，结果 7 段 600s 切成 102 条碎片
    /// （60% <5s、仅 15% 有句末标点），每条都成了独立原话。现在由 `ParagraphGrouper.utterances`
    /// 统一做重复幻觉拒识、碎片吸收与按间隔/时长/字数合并，并把计数写进日志便于真机核对。
    private static func grouping(_ sentences: [Sentence], engine: String) -> [Sentence] {
        let build = grouper.utterances(sentences)
        LinkLog.write(String(
            format: "手机：原话聚合 %@ 输入 %d 句 → %d 条（吸收碎片 %d · 丢弃孤立极短 %d · 拒识重复 %d）",
            engine, sentences.count, build.utterances.count,
            build.absorbedFragments, build.droppedIsolatedFragments, build.rejectedHallucinations
        ))
        return build.utterances
    }

    // MARK: 完整度审计与缺口补转

    private struct RepairResult {
        let sentences: [Sentence]
        /// 补转窗口里识别出的逐 segment 时间（已偏移回整片坐标），供再审计使用。
        let spans: [TranscriptSpan]
    }

    private static func auditor(
        _ recognized: [TranscriptSpan],
        report: AudioNormalizer.Report,
        failedRanges: [TranscriptSpan] = [],
        hasText: Bool? = nil
    ) -> TranscriptAudit {
        TranscriptAuditor.audit(
            audioDuration: report.duration,
            activity: report.activity,
            recognized: recognized,
            failedRanges: failedRanges,
            hasRecognizedText: hasText
        )
    }

    private static func logAudit(_ audit: TranscriptAudit, engine: String) {
        let state: String
        switch audit.completeness {
        case .complete: state = "完整"
        case .partial: state = "部分"
        case .silent: state = "静默"
        case .unverified: state = "待核对"
        }
        let maxGap = audit.gaps.map(\.duration).max() ?? 0
        LinkLog.write(String(
            format: "手机：转写审计 %@ engine=%@ 疑似语音 %.1fs 已覆盖 %.1f%% 缺口 %d 处 %.1fs（最大 %.1fs）",
            state, engine, audit.speechSeconds, audit.speechCoverage * 100, audit.gaps.count, audit.gapSeconds, maxGap
        ))
    }

    /// 只对缺口附近重新识别：每个缺口前后各扩 1.5 秒，按 ~38 秒在安静点切开，
    /// 逐窗识别后把时间偏移回整片坐标。最多补 18 窗，剩余缺口保留给审计/界面。
    private static func repairGaps(
        url: URL,
        duration: Double,
        gaps: [TranscriptGap],
        locale: Locale,
        forceSystem: Bool,
        glossary: [String],
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async -> RepairResult? {
        guard !gaps.isEmpty else { return nil }
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0, let samples = try? AudioNormalizer.readMono(file), !samples.isEmpty else { return nil }
        guard let engineRecognizer = Self.recognizer(locale), engineRecognizer.isAvailable else {
            LinkLog.write("手机：缺口补转不可用（SFSpeechRecognizer 不可用）")
            return nil
        }
        // 「本机转写」模式绝不放宽到系统联网识别：端侧不支持就放弃补转，
        // 保留缺口让界面提示；只有用户明确选了「系统转写」或调试开关才允许服务端。
        let allowServer = forceSystem || Self.forceServerRequested
        if !allowServer && !engineRecognizer.supportsOnDeviceRecognition {
            LinkLog.write("手机：缺口补转放弃（本机识别不支持端侧，不改走系统联网识别）")
            return nil
        }
        let onDevice = !allowServer

        let total = samples.count
        var sequences: [(lo: Int, hi: Int)] = []
        for gap in gaps {
            let pad = 1.5
            let lo = max(0, min(total, Int((gap.start - pad) * rate)))
            let hi = max(lo, min(total, Int((gap.end + pad) * rate)))
            guard hi - lo > Int(rate * 0.3) else { continue }
            let slice = Array(samples[lo..<hi])
            let points = AudioNormalizer.cutPoints(samples: slice, sampleRate: rate, window: 38, search: 2.0, minTail: 4)
            guard points.count >= 2 else {
                sequences.append((lo, hi))
                continue
            }
            for index in 0..<(points.count - 1) {
                sequences.append((lo + points[index], lo + points[index + 1]))
            }
        }
        guard !sequences.isEmpty else { return nil }
        let cap = 18
        let selected = Array(sequences.prefix(cap))
        if sequences.count > cap {
            LinkLog.write("手机：缺口补转计划 \(sequences.count) 窗，超出上限只补前 \(cap) 窗，其余保留为缺口")
        }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("athos-repair", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        var collected: [Sentence] = []
        var collectedSpans: [TranscriptSpan] = []
        var failed = 0
        var silent = 0
        progress?(TranscriptionProgress(
            stage: .repairing,
            engine: onDevice ? "on-device" : "server",
            completed: 0,
            total: Double(selected.count),
            note: "补转识别缺口",
            unit: "处"
        ))
        for (repairIndex, sequence) in selected.enumerated() {
            let partURL = scratch.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: partURL) }
            do {
                try AudioNormalizer.writeMono(Array(samples[sequence.lo..<sequence.hi]), to: partURL)
                let offset = Double(sequence.lo) / rate
                do {
                    let part = try await recognizeWindow(partURL, engineRecognizer: engineRecognizer, onDevice: onDevice, glossary: glossary)
                    collected.append(contentsOf: part.sentences.map {
                        Sentence(text: $0.text, start: offset + $0.start, duration: $0.duration)
                    })
                    let windowSpans = part.spans
                    collectedSpans.append(contentsOf: windowSpans.map {
                        TranscriptSpan(start: offset + $0.start, end: offset + $0.end)
                    })
                } catch TranscribeError.noSpeech {
                    silent += 1
                } catch {
                    failed += 1
                }
            } catch {
                failed += 1
            }
            progress?(TranscriptionProgress(
                stage: .repairing,
                engine: onDevice ? "on-device" : "server",
                completed: Double(repairIndex + 1),
                total: Double(selected.count),
                note: "补转识别缺口",
                unit: "处"
            ))
        }
        LinkLog.write("手机：缺口补转 缺口 \(gaps.count) 处 → 计划 \(sequences.count) 窗，补 \(selected.count) 窗：成功 \(selected.count - failed - silent) · 无语音 \(silent) · 失败 \(failed)，得 \(collected.count) 句 engine=\(onDevice ? "on-device" : "server")")
        return RepairResult(sentences: collected, spans: collectedSpans)
    }

    // MARK: SpeechAnalyzer（iOS 26+）

    /// SpeechAnalyzer 的输出：展示用句子 + 原始 result 层截断后的审计区间。
    private struct AnalyzerOutput {
        let sentences: [Sentence]
        let auditSpans: [TranscriptSpan]
        /// SpeechAnalyzer 的置信度质量（启用 .transcriptionConfidence 后才有；无属性时为 nil）
        let quality: RecognitionQuality?
    }

    @available(iOS 26.0, *)
    private static func analyzerSentences(
        url: URL,
        locale: Locale,
        glossary: [String],
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> AnalyzerOutput {
        guard SpeechTranscriber.isAvailable else { throw TranscribeError.unavailable }
        var supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        if supported == nil {
            supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN"))
        }
        guard let supported else {
            throw TranscribeError.failed("SpeechTranscriber 不支持语种 \(locale.identifier)")
        }

        // 置信度（.transcriptionConfidence）用于判断是否需要二次补核；
        // 多候选（.alternativeTranscriptions）保留在 result.alternatives 里只做日志与后续评测，不改变选定文本。
        let transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [.alternativeTranscriptions],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence]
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
        if !glossary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = glossary
            try await analyzer.setContext(context)
        }

        // 先开始收结果再喂音频：结果流必须在分析完成前被消费
        let audioFile = try AVAudioFile(forReading: url)
        let totalSeconds = max(0.1, Double(audioFile.length) / audioFile.processingFormat.sampleRate)
        progress?(TranscriptionProgress(
            stage: .transcribing,
            engine: "speech-analyzer",
            completed: 0,
            total: totalSeconds,
            note: "识别中",
            unit: "秒"
        ))
        let collector = Task { () throws -> [SpeechTranscriber.Result] in
            var collected: [SpeechTranscriber.Result] = []
            for try await result in transcriber.results {
                collected.append(result)
                let end = result.range.end.seconds
                if let progress, end.isFinite {
                    progress(TranscriptionProgress(
                        stage: .transcribing,
                        engine: "speech-analyzer",
                        completed: min(totalSeconds, max(0, end)),
                        total: totalSeconds,
                        note: "识别中",
                        unit: "秒"
                    ))
                }
            }
            return collected
        }

        do {
            let last = try await analyzer.analyzeSequence(from: audioFile)
            if let last {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let results = try await collector.value
            LinkLog.write("手机：SpeechAnalyzer 返回 \(results.count) 条结果  locale=\(supported.identifier) 片长 \(String(format: "%.1f", Double(audioFile.length) / audioFile.processingFormat.sampleRate))s 术语 \(glossary.count) 个")
            let stats = confidenceStats(from: results)
            let quality = analyzerQuality(from: stats)
            if let ratio = quality?.lowConfidenceRatio, stats.samples > 0 {
                LinkLog.write(String(
                    format: "手机：SpeechAnalyzer 置信度 样本 %d 低置信度 %.0f%%（置信度 <0.35 的占比）最低 %.2f 候选 %d 条",
                    stats.samples, ratio * 100, stats.minimum ?? -1, stats.alternatives
                ))
            } else {
                LinkLog.write("手机：SpeechAnalyzer 未返回置信度属性（候选 \(stats.alternatives) 条）")
            }
            // 审计区间在原始 result 层构造并截断，再交给展示拆句——顺序反了（先拆句
            // 再按句截断）时，一条 60 秒 result 拆成四句 15 秒会全部绕过截断。
            //
            // 质量门控（2026-12-20）：极短（<1s）且低置信（<0.35 占多数）的 result 是噪声碎片
            // （真机上出现过「嘿Siri」「二」这类），既不进入原话，也不计入已覆盖文字。
            var keptResults: [SpeechTranscriber.Result] = []
            var rejectedResults = 0
            for result in results {
                if isLowConfidenceFragment(result) {
                    rejectedResults += 1
                } else {
                    keptResults.append(result)
                }
            }
            if rejectedResults > 0 {
                LinkLog.write("手机：SpeechAnalyzer 质量门控 拒识极短低置信 \(rejectedResults) 条")
            }
            var rawSpans: [TranscriptSpan] = []
            for result in keptResults {
                // 只有真的产出非空文字的 result 才能证明覆盖，也才配带审计区间（R06）：
                // 空文本 result 的时间不能算已识别；有文字但没有有效时间戳的 result
                // 不产生区间，交给 `hasRecognizedText: true` 判「未核对」而不是静默。
                let resultText = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !resultText.isEmpty else { continue }
                let start = result.range.start.seconds
                let duration = result.range.duration.seconds
                guard start.isFinite, duration.isFinite, duration > 0 else { continue }
                let lower = max(0, start)
                rawSpans.append(TranscriptSpan(start: lower, end: lower + duration))
            }
            let auditSpans = TranscriptSpans.cappedEdges(rawSpans, maxDuration: 20)
            return AnalyzerOutput(sentences: sentences(from: keptResults), auditSpans: auditSpans, quality: quality)
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    /// Apple 置信度统计：读取 `.transcriptionConfidence` 属性（runs 级 Double，0…1）。
    /// 低置信度阈值 0.35 与 WhisperKit 路径（词概率 < 0.35）一致，便于两条引擎口径可比。
    @available(iOS 26.0, *)
    private struct ConfidenceStats {
        var samples = 0
        var low = 0
        var minimum: Double?
        var sum = 0.0
        var alternatives = 0
    }

    @available(iOS 26.0, *)
    private static func confidenceStats(from results: [SpeechTranscriber.Result]) -> ConfidenceStats {
        var stats = ConfidenceStats()
        for result in results {
            stats.alternatives += result.alternatives.count
            for run in result.text.runs {
                guard let value = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self], value.isFinite else { continue }
                stats.samples += 1
                stats.sum += value
                stats.minimum = min(stats.minimum ?? value, value)
                if value < 0.35 { stats.low += 1 }
            }
        }
        return stats
    }

    /// 把置信度统计转成 `RecognitionQuality`：低置信度 run 占比 > 40% 时要求二次补核
    /// （与 WhisperKit 的 requiresSecondaryRecognition 阈值一致）；没有任何置信度样本返回 nil，
    /// 不伪造质量分数。`hasReliableWordTiming` 恒为 false：SpeechAnalyzer 只给 result 级时间段，
    /// 不冒充词级时间可靠性（R09/X09）。
    @available(iOS 26.0, *)
    private static func analyzerQuality(from stats: ConfidenceStats) -> RecognitionQuality? {
        guard stats.samples > 0 else { return nil }
        let ratio = Double(stats.low) / Double(stats.samples)
        return RecognitionQuality(
            hasReliableWordTiming: false,
            invalidWordCount: 0,
            outOfOrderWordCount: 0,
            lowConfidenceRatio: ratio,
            requiresSecondaryRecognition: ratio > 0.4
        )
    }

    /// 是否应拒识的「极短低置信」result：时长 <1s、实字 ≤3，且置信度样本里低置信（<0.35）过半。
    /// 没有置信度属性时保守放行（不凭时长臆断）。
    @available(iOS 26.0, *)
    private static func isLowConfidenceFragment(_ result: SpeechTranscriber.Result) -> Bool {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        let lexical = ParagraphGrouper.lexicalCount(text)
        let duration = result.range.duration.seconds
        guard lexical > 0, lexical <= 3, duration.isFinite, duration < 1.0 else { return false }
        var samples = 0
        var low = 0
        for run in result.text.runs {
            guard let value = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self], value.isFinite else { continue }
            samples += 1
            if value < 0.35 { low += 1 }
        }
        guard samples > 0 else { return false }
        return Double(low) / Double(samples) > 0.5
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
            let duration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 0.05

            let parts = ParagraphGrouper.splitSentences(text)
            if parts.count <= 1 {
                output.append(Sentence(text: text, start: start, duration: duration))
                continue
            }
            let totalCharacters = max(1, text.count)
            var consumed = 0
            for part in parts {
                let partStart = start + duration * Double(consumed) / Double(totalCharacters)
                let partDuration = max(0.05, duration * Double(part.count) / Double(totalCharacters))
                output.append(Sentence(text: part, start: partStart, duration: partDuration))
                consumed += part.count
            }
        }
        return output
    }

    // MARK: SFSpeechRecognizer 分窗兜底

    /// 一次窗口识别的结果：聚好的句子 + 逐 segment 的细粒度时间 + 原始词段时间。
    /// 审计用细粒度时间：聚句后的外包区间会掩盖中间的长停顿漏转。
    private struct RecognizedPart {
        let sentences: [Sentence]
        let spans: [TranscriptSpan]
    }

    private struct WindowedOutcome {
        let sentences: [Sentence]
        let engine: String
        /// 每个窗口内逐 segment 的绝对时间
        let spans: [TranscriptSpan]
        /// 识别失败（不是「无语音」）的窗口在整片里的时间范围
        let failedRanges: [TranscriptSpan]
    }

    private static func windowed(
        url: URL,
        locale: Locale,
        forceSystem: Bool = false,
        glossary: [String] = [],
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> WindowedOutcome {
        guard let engineRecognizer = Self.recognizer(locale), engineRecognizer.isAvailable else {
            throw TranscribeError.unavailable
        }
        // 设置里选了「系统转写」，或调试开关 `-serverASR`：强制走系统服务，不用端侧模型。
        let forcedServer = forceSystem || Self.forceServerRequested
        // 「本机转写」模式不允许静默放宽到联网识别：端侧不支持该语种就明确失败。
        if !forcedServer && !engineRecognizer.supportsOnDeviceRecognition {
            throw TranscribeError.failed("本机识别不可用：这台设备的端侧语音识别不支持当前语言，未改走系统联网识别")
        }
        let onDevice = !forcedServer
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
        var collectedSpans: [TranscriptSpan] = []
        var failedRanges: [TranscriptSpan] = []
        var windowErrors: [String] = []
        progress?(TranscriptionProgress(
            stage: .transcribing,
            engine: engine,
            completed: 0,
            total: Double(windows),
            note: "分窗识别",
            unit: "窗"
        ))

        for index in 0..<windows {
            let start = points[index]
            let end = points[index + 1]
            guard end - start > Int(rate * 0.3) else { continue }

            let partURL = scratch.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: partURL) }
            try AudioNormalizer.writeMono(Array(samples[start..<end]), to: partURL)

            let offset = Double(start) / rate
            do {
                let part = try await recognizeWindow(partURL, engineRecognizer: engineRecognizer, onDevice: onDevice, glossary: glossary)
                for sentence in part.sentences {
                    collected.append(Sentence(
                        text: sentence.text,
                        start: offset + sentence.start,
                        duration: sentence.duration
                    ))
                }
                let partSpans = part.spans
                collectedSpans.append(contentsOf: partSpans.map {
                    TranscriptSpan(start: offset + $0.start, end: offset + $0.end)
                })
            } catch TranscribeError.noSpeech {
                LinkLog.write("手机：第 \(index + 1)/\(windows) 窗没有语音，跳过")
            } catch {
                windowErrors.append("第 \(index + 1) 窗：\(error.localizedDescription)")
                // 失败的窗口不能当成静默：它的时间范围必须参与审计（H01）。
                failedRanges.append(TranscriptSpan(start: offset, end: offset + Double(end - start) / rate))
            }
            progress?(TranscriptionProgress(
                stage: .transcribing,
                engine: engine,
                completed: Double(index + 1),
                total: Double(windows),
                note: "分窗识别",
                unit: "窗"
            ))
        }

        guard !collected.isEmpty else {
            throw TranscribeError.failed(windowErrors.isEmpty
                ? "这段音频里没识别出文字"
                : windowErrors.joined(separator: "；"))
        }
        if !windowErrors.isEmpty {
            LinkLog.write("手机：分窗识别有 \(windowErrors.count) 窗失败：\(windowErrors.joined(separator: "；"))")
        }
        return WindowedOutcome(sentences: collected, engine: engine, spans: collectedSpans, failedRanges: failedRanges)
    }

    private static func recognizeWindow(_ url: URL, engineRecognizer: SFSpeechRecognizer, onDevice: Bool, glossary: [String]) async throws -> RecognizedPart {
        var lastError: Error = TranscribeError.unavailable
        for attempt in 1...2 {
            do {
                return try await runRequest(url: url, engineRecognizer: engineRecognizer, onDevice: onDevice, glossary: glossary)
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

    private static func runRequest(url: URL, engineRecognizer: SFSpeechRecognizer, onDevice: Bool, glossary: [String]) async throws -> RecognizedPart {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        // 口语长句用 dictation 更准；不要用 .search，那会把时间词当搜索关键词砍掉。
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = onDevice
        if !glossary.isEmpty {
            request.contextualStrings = glossary
        }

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
        let segments = result.bestTranscription.segments
        let sentences = group(segments)
        guard !sentences.isEmpty else { throw TranscribeError.noSpeech }
        // 逐 segment 时间：只让「有非空文字且时间戳有限、时长>0」的 segment 证明覆盖。
        // 空文本或无效时间的 segment 不能靠 0.05s 兜底增加覆盖率（F04）。
        let spans = segments.compactMap { segment -> TranscriptSpan? in
            let text = segment.substring.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  segment.timestamp.isFinite,
                  segment.duration.isFinite,
                  segment.duration > 0 else { return nil }
            let start = max(0, segment.timestamp)
            return TranscriptSpan(start: start, end: start + segment.duration)
        }
        return RecognizedPart(sentences: sentences, spans: spans)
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
                result.append(Sentence(text: text, start: start, duration: max(0.05, end - start)))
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
