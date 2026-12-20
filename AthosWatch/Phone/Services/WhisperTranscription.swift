import Foundation
import WhisperKit

/// 本机长录音转写引擎（V2 第一稿）：WhisperKit + Whisper large-v3（Core ML 端侧）。
///
/// 为什么替换 Apple Speech：
///   - Apple `SpeechTranscriber` 的中文转写下笔经常不符合语义、断句也不按话题；
///   - Whisper large-v3 在中文口语和标点还原上更完整（当前只在模拟器 TTS 上验证过，
///     真实人声与准确率仍需人工对照，不能把审计覆盖率当成文字准确率）。
///
/// 模型首次使用需要从 Hugging Face 下载约 620MB（`argmaxinc/whisperkit-coreml`），
/// 之后缓存在 Application Support/WhisperKit，离线可用；下载、缓存损坏或加载失败时由
/// `LocalTranscriber` 回退到 Apple 端侧识别，不会让转写流程直接卡死。
@MainActor
enum WhisperTranscription {

    static let engineLabel = "whisperkit-large-v3"
    static let modelVariant = "large-v3-v20240930_626MB"
    static let modelRepo = "argmaxinc/whisperkit-coreml"
    /// WhisperKit 加载模型后还会按该仓库名找分词器（见 `ModelUtilities.loadTokenizer`）。
    private static let tokenizerRepoName = "openai/whisper-large-v3"

    /// 随包预置的分词器文件：模型权重下载完成后，加载阶段仍会通过 Hub 联网取分词器，
    /// 国内网络默认 60 秒超时导致 large-v3 永远加载不起来（真机实测）。
    /// 这里把官方 `openai/whisper-large-v3` 的分词器随 App 打包，首次加载前复制到
    /// WhisperKit 的本地 hub 搜索路径，做到纯离线加载。
    private static let bundledTokenizerFiles: [(resource: String, ext: String, destination: String)] = [
        ("whisper-large-v3-tokenizer", "json", "tokenizer.json"),
        ("whisper-large-v3-tokenizer-config", "json", "tokenizer_config.json"),
        ("whisper-large-v3-config", "json", "config.json")
    ]

    /// 模型必需文件（相对模型文件夹）；缺任何一项都视为缓存不完整。
    static let requiredRelativeFiles = [
        "AudioEncoder.mlmodelc/model.mil",
        "AudioEncoder.mlmodelc/weights/weight.bin",
        "AudioEncoder.mlmodelc/coremldata.bin",
        "MelSpectrogram.mlmodelc/model.mil",
        "MelSpectrogram.mlmodelc/weights/weight.bin",
        "MelSpectrogram.mlmodelc/coremldata.bin",
        "TextDecoder.mlmodelc/model.mil",
        "TextDecoder.mlmodelc/weights/weight.bin",
        "TextDecoder.mlmodelc/coremldata.bin",
        "config.json"
    ]
    private static let manifestName = "athos-model-manifest.json"

    private static var loaded: WhisperKit?
    private static var loadingTask: Task<Void, Error>?
    /// 隔离失败且 marker 写不进去的坏目录：本次进程内直接排除，避免下一次重试又选中它（X09）。
    private static var excludedFolders = Set<String>()
    private static let requiredFileSet = Set(requiredRelativeFiles)

    /// 一次转写的完整结果：句子 + 词级审计区间 + 质量标记。
    struct TranscriptResult {
        let sentences: [ParagraphGrouper.Sentence]
        /// 仅来自有效词级时间的覆盖区间（不补 0.05 秒、不拿整段 segment 冒充覆盖）
        let spans: [TranscriptSpan]
        let hasWordTiming: Bool
        let wordCount: Int
        let invalidWordTimes: Int
        let lowConfidenceWords: Int
        /// 独立质量信息（R09）：低置信度/乱序/越界会要求补核或候选比较
        let quality: RecognitionQuality
    }

    /// 模型缓存文件清单：可验证的「下载/写入完成」标记（R10）。
    private struct ModelManifest: Codable {
        let variant: String
        let repo: String
        let files: [ManifestFile]
        let createdAt: Date
    }

    private struct ManifestFile: Codable {
        let path: String
        let size: Int64
    }

    /// 模型缓存根目录（Application Support/WhisperKit）。
    private static var modelBase: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WhisperKit", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    // MARK: - 转写

    /// 转写整段音频（传入已归一化的 16k 单声道 WAV）。
    /// 返回按时间排序的句子与词级审计区间；没有识别出内容时句子为空。
    static func transcribe(
        url: URL,
        language: String,
        audioDuration: Double,
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> TranscriptResult {
        progress?(TranscriptionProgress(stage: .preparingEngine, engine: engineLabel, note: "加载本机模型"))
        let whisper = try await loadModel(progress: progress)
        progress?(TranscriptionProgress(stage: .transcribing, engine: engineLabel, note: "模型已就绪，开始识别"))
        var options = DecodingOptions(
            task: .transcribe,
            language: language,
            temperature: 0,
            usePrefillPrompt: true,
            detectLanguage: false,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: true
        )
        #if DEBUG
        applyProbeOverrides(to: &options)
        #endif
        // 注意：不要用 promptTokens 强行要求简体——预填提示会破坏 Whisper 的时间戳 token 预测
        // （实测 8.5s 音频的词时间被压到 2.4s，整段完整度审计失真）。简体与中文标点由
        // 下方的 normalizedChinese 在结果层规整。
        // 音频切片最大 10 分钟（约 38MB 单声道 float）。实测 `.incremental` 的 VAD 30 秒分块会在块边界
        // 产生无效词时间/乱序词与覆盖缺口（10 分钟会议：20 无效、56 乱序、覆盖 86.7%）。改用默认
        // `.fullFile` 整段读入，由 TranscribeTask 自己按 30 秒窗口连续推进、共用同一解码状态；
        // 超过 30 分钟的超长文件仍用 `.incremental` 限制内存。
        let loadingMode = audioDuration > 1800 ? "incremental" : "fullFile"
        let input = AudioInputOptions(audioLoadingMode: audioDuration > 1800 ? .incremental : .fullFile)
        let totalWindows = max(1, Int(ceil(audioDuration / 30.0)))
        let results = try await whisper.transcribe(
            audioPath: url.path,
            audioInputOptions: input,
            decodeOptions: options,
            callback: { update in
                guard let progress else { return true }
                // windowId 为当前正在解码的 30 秒窗口序号（0 起）
                let completed = Double(max(0, min(update.windowId, totalWindows)))
                progress(TranscriptionProgress(
                    stage: .transcribing,
                    engine: engineLabel,
                    completed: completed,
                    total: Double(totalWindows),
                    note: "已处理 \(Int(completed))/\(totalWindows) 窗"
                ))
                return true
            }
        )

        let allSegments = results.flatMap { $0.segments }
        let allWords = allSegments.flatMap { $0.words ?? [] }
        LinkLog.write(String(
            format: "手机：WhisperKit 原始输出 results=%d segments=%d words=%d 首段 %.2f-%.2f 末词 %.2f-%.2f 加载模式=%@",
            results.count, allSegments.count, allWords.count,
            allSegments.first?.start ?? -1, allSegments.first?.end ?? -1,
            allWords.last?.start ?? -1, allWords.last?.end ?? -1, loadingMode
        ))
        // 首窗排查：WhisperKit 在温度 0 触发回退后会以 0.2 步长升到随机采样（温度≠0 用 Float.random），
        // 同文件同模型每次首窗结果不同。打印回退次数与前几段的解码温度/平均对数概率/压缩比，
        // 用于确认首窗是否回退、由哪个阈值触发（阈值只在 DecodingFallback 内判断）。
        let timings = results.first?.timings
        // 隐私：诊断只记录时间与解码指标，绝不写入识别出的文字/token 文本。
        let firstSegments = allSegments.prefix(4).map {
            String(format: "%.2f-%.2f τ=%.2f avgLP=%.2f cr=%.2f speech=%.2f",
                   Double($0.start), Double($0.end),
                   $0.temperature, $0.avgLogprob, $0.compressionRatio, $0.noSpeechProb)
        }.joined(separator: " | ")
        let seg0Tokens = allSegments.first.map { segment -> String in
            let logProbs = segment.tokenLogProbs.prefix(8).compactMap { $0.values.first }.map { String(format: "%.2f", $0) }
            return "n=\(segment.tokens.count) lp=[\(logProbs.joined(separator: ","))]"
        } ?? "无"
        LinkLog.write(String(
            format: "手机：WhisperKit 解码诊断 回退=%.0f 窗口=%.0f 解码循环=%.0f 首段=%@ 首段token{%@} 选项{回退上限=%d 初始温度=%.2f 预填=%@ 首词阈值=%@ 对数概率阈值=%@ 压缩比阈值=%@ 无语音阈值=%@}",
            timings?.totalDecodingFallbacks ?? -1,
            timings?.totalDecodingWindows ?? -1,
            timings?.totalDecodingLoops ?? -1,
            firstSegments,
            seg0Tokens,
            options.temperatureFallbackCount,
            options.temperature,
            options.usePrefillPrompt ? "开" : "关",
            options.firstTokenLogProbThreshold.map { String(format: "%.1f", $0) } ?? "关",
            options.logProbThreshold.map { String(format: "%.1f", $0) } ?? "关",
            options.compressionRatioThreshold.map { String(format: "%.1f", $0) } ?? "关",
            options.noSpeechThreshold.map { String(format: "%.1f", $0) } ?? "关"
        ))

        let upperBound = (audioDuration.isFinite && audioDuration > 0) ? audioDuration + 0.25 : Double.infinity
        var segmentInvalidTimes = 0
        var droppedNoText = 0
        var droppedSamples: [String] = []
        // 质量门控（2026-12-20）：低置信 / 高无语音概率 / 极短且低置信的段是噪声或幻觉
        // （真机日志里的「谢谢」「ah」「二」、平均对数概率 −1.93 的乱码段），
        // 旧逻辑只要非空且时间合法就全部成句，碎片因此成为独立原话。
        // 拒识的段其词也不再计入覆盖：审计要如实显示为缺口，而不是拿幻觉文字充数。
        var gateRejected = 0
        var gateRejectedSeconds = 0.0
        var gateSamples: [String] = []
        var rejectedKeys = Set<String>()
        var sentences: [ParagraphGrouper.Sentence] = []
        for (resultIndex, result) in results.enumerated() {
            for (segmentIndex, segment) in result.segments.enumerated() {
                let rawText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = language == "zh" ? Self.normalizedChinese(rawText) : rawText
                guard !text.isEmpty, text.contains(where: { $0.isLetter || $0.isNumber }) else {
                    droppedNoText += 1
                    if droppedSamples.count < 4 {
                        droppedSamples.append(String(format: "%.2f-%.2f「%@」", Double(segment.start), Double(segment.end), String(rawText.prefix(16))))
                    }
                    continue
                }
                let start = Double(segment.start)
                let end = Double(segment.end)
                // R09-D：用于展示/回听的句子时间必须落在音频边界内
                guard start.isFinite, end.isFinite, start >= 0, end > start, end <= upperBound else {
                    segmentInvalidTimes += 1
                    continue
                }
                let words = segment.words ?? []
                let meanProbability: Double? = words.isEmpty
                    ? nil
                    : words.reduce(0.0) { $0 + Double($1.probability) } / Double(words.count)
                let duration = end - start
                let lexical = ParagraphGrouper.lexicalCount(text)
                let noSpeech = Double(segment.noSpeechProb)
                let logProb = Double(segment.avgLogprob)
                var rejectReason: String?
                if noSpeech > 0.6 {
                    rejectReason = "无语音概率"
                } else if logProb < -1.0 {
                    rejectReason = "低对数概率"
                } else if duration < 1.0, lexical <= 3, logProb < -0.7 || (meanProbability ?? 1) < 0.5 {
                    rejectReason = "极短低置信"
                }
                if let rejectReason {
                    gateRejected += 1
                    gateRejectedSeconds += duration
                    rejectedKeys.insert("\(resultIndex)#\(segmentIndex)")
                    if gateSamples.count < 6 {
                        gateSamples.append(String(
                            format: "%.2f-%.2fs %@ lp=%.2f nsp=%.2f p=%@",
                            start, end, rejectReason, logProb, noSpeech,
                            meanProbability.map { String(format: "%.2f", $0) } ?? "-"
                        ))
                    }
                    continue
                }
                sentences.append(ParagraphGrouper.Sentence(
                    text: text,
                    start: start,
                    duration: duration
                ))
            }
        }
        if gateRejected > 0 {
            LinkLog.write(String(
                format: "手机：WhisperKit 质量门控 拒识 %d 条（低置信/无语音概率/极短）共 %.1fs〔%@〕",
                gateRejected,
                gateRejectedSeconds,
                gateSamples.joined(separator: " | ")
            ))
        }
        LinkLog.write(String(
            format: "手机：WhisperKit 句子过滤 原始段=%d 成句=%d 无文字丢弃=%d 质量拒识=%d〔%@〕 前3段=%@",
            allSegments.count, sentences.count, droppedNoText, gateRejected, droppedSamples.joined(separator: " | "),
            allSegments.prefix(3).map {
                String(format: "%.2f-%.2f「%@」", Double($0.start), Double($0.end), String($0.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(14)))
            }.joined(separator: " | ")
        ))

        // 词级审计区间（R09）：逐词校验有限性、顺序、非负、不超出音频边界；
        // 无效词/零时长词/乱序词都不进入覆盖证明（R09-B 真正剔除），低置信度词计数供质量比较。
        // 零时长词（WhisperKit 按 0.01 秒取整把极短单字压成 start == end）偶发（≤5%）不判
        // 整体时间损坏，超过阈值才计入无效（口径见 WordTimingFilter）。
        var filter = WordTimingFilter()
        var invalidSamples: [String] = []
        var outOfOrderSamples: [String] = []
        var zeroDurationSamples: [String] = []
        var trimmedSamples: [String] = []
        var chunkSummaries: [String] = []
        for (resultIndex, result) in results.enumerated() {
            let seek = Double(result.seekTime ?? -1)
            let wordsInResult = result.segments.flatMap { $0.words ?? [] }
            chunkSummaries.append(String(
                format: "r%d seek=%.2f 段%d/词%d %.2f→%.2f",
                resultIndex, seek, result.segments.count, wordsInResult.count,
                Double(result.segments.first?.start ?? -1),
                Double(result.segments.last?.end ?? -1)
            ))
            for (segmentIndex, segment) in result.segments.enumerated() {
                // 质量门控拒识的段：其词不算已覆盖文字，审计要如实显示缺口
                if rejectedKeys.contains("\(resultIndex)#\(segmentIndex)") { continue }
                for word in segment.words ?? [] {
                    let token = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !token.isEmpty else { continue }
                    let start = Double(word.start)
                    let end = Double(word.end)
                    let probability = Double(word.probability)
                    switch filter.append(token: token, start: start, end: end, probability: probability, upperBound: upperBound) {
                    case .invalid(let reason):
                        if invalidSamples.count < 8 {
                            invalidSamples.append(String(
                                format: "r%d seg%.2f-%.2f %.2f-%.2f p=%.2f %@",
                                resultIndex, Double(segment.start), Double(segment.end),
                                start, end, probability, reason
                            ))
                        }
                    case .outOfOrder:
                        let lastEnd = filter.spans.last?.end ?? -Double.infinity
                        if outOfOrderSamples.count < 8 {
                            outOfOrderSamples.append(String(
                                format: "r%d seg%.2f-%.2f %.2f-%.2f 前止%.2f 重叠%.2fs p=%.2f",
                                resultIndex, Double(segment.start), Double(segment.end),
                                start, end, lastEnd, lastEnd - start, probability
                            ))
                        }
                    case .zeroDuration:
                        if zeroDurationSamples.count < 5 {
                            zeroDurationSamples.append(String(
                                format: "r%d seg%.2f-%.2f %.2f p=%.2f",
                                resultIndex, Double(segment.start), Double(segment.end),
                                start, probability
                            ))
                        }
                    case .boundaryOverlapTrimmed(let trimmed):
                        if trimmedSamples.count < 5 {
                            trimmedSamples.append(String(
                                format: "r%d seg%.2f-%.2f %.2f-%.2f 裁掉开头 %.2fs p=%.2f",
                                resultIndex, Double(segment.start), Double(segment.end),
                                start, end, trimmed, probability
                            ))
                        }
                    case nil:
                        break
                    }
                }
            }
        }
        let wordSummary = filter.summary()
        let wordSpans = wordSummary.spans
        let lowConfidence = wordSummary.lowConfidence
        let outOfOrder = wordSummary.outOfOrder
        let wordInvalid = wordSummary.invalid
        let zeroDuration = wordSummary.zeroDuration
        let invalidTimes = segmentInvalidTimes + wordInvalid
        if zeroDuration > 0 {
            let percent = String(format: "%.1f", Double(zeroDuration) / Double(max(1, wordSummary.consideredWords)) * 100)
            let policy = wordSummary.zeroDurationTolerated
                ? "≤5% 视为偶发取整噪声，不计无效"
                : "超过 5% 阈值，全部计入无效时间"
            LinkLog.write("手机：WhisperKit 零时长词 \(zeroDuration) 个（\(percent)%）：剔除不证明覆盖，\(policy)〔\(zeroDurationSamples.joined(separator: " | "))〕")
        }
        if wordSummary.trimmedOverlaps > 0 {
            LinkLog.write("手机：WhisperKit 边界重叠词 \(wordSummary.trimmedOverlaps) 个（与前词重叠 ≤0.20s，裁掉重叠开头后计入覆盖，仍是原词区间子集）〔\(trimmedSamples.joined(separator: " | "))〕")
        }
        if invalidTimes > 0 || outOfOrder > 0 {
            LinkLog.write("手机：WhisperKit 词时间异常 无效=\(invalidTimes)（词 \(wordInvalid) + 句 \(segmentInvalidTimes)）〔\(invalidSamples.joined(separator: " | "))〕 乱序=\(outOfOrder)〔\(outOfOrderSamples.joined(separator: " | "))〕")
            if results.count <= 40 {
                LinkLog.write("手机：WhisperKit 分块明细 \(chunkSummaries.joined(separator: " · "))")
            }
        }
        let hasWordTiming = !wordSpans.isEmpty
        let validWordCount = max(1, wordSpans.count)
        let lowRatio = Double(lowConfidence) / Double(validWordCount)
        let reliableTiming = hasWordTiming && invalidTimes == 0 && outOfOrder == 0
        let requiresSecondary = !reliableTiming || lowRatio > 0.4
        let quality = RecognitionQuality(
            hasReliableWordTiming: reliableTiming,
            invalidWordCount: invalidTimes,
            outOfOrderWordCount: outOfOrder,
            lowConfidenceRatio: lowRatio,
            requiresSecondaryRecognition: requiresSecondary
        )
        if invalidTimes > 0 || outOfOrder > 0 || lowRatio > 0.4 {
            LinkLog.write(String(
                format: "手机：WhisperKit 质量 无效时间 %d 个 · 乱序 %d 个（已剔除，不证明覆盖）· 低置信度 %.0f%% · 需补核=%@",
                invalidTimes, outOfOrder, lowRatio * 100, requiresSecondary ? "是" : "否"
            ))
        }
        return TranscriptResult(
            sentences: sentences,
            spans: wordSpans,
            hasWordTiming: hasWordTiming,
            wordCount: allWords.count,
            invalidWordTimes: invalidTimes,
            lowConfidenceWords: lowConfidence,
            quality: quality
        )
    }

    #if DEBUG
    /// 真机首窗排查用启动开关（仅 DEBUG 探针使用，不改变正常流程的默认选项）：
    /// `-whisperFallback <n>` 覆盖 `temperatureFallbackCount`（0 = 禁用升温暖随机回退）；
    /// `-whisperNoFirstTok` / `-whisperNoLogProb` / `-whisperNoCompression` / `-whisperNoNoSpeech`
    /// 关闭对应回退阈值（WhisperKit 在解码失败时会把这些阈值当回退条件，进而升温采样）。
    private static func applyProbeOverrides(to options: inout DecodingOptions) {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-whisperFallback"), index + 1 < args.count, let count = Int(args[index + 1]) {
            options.temperatureFallbackCount = count
        }
        if let index = args.firstIndex(of: "-whisperInitTemp"), index + 1 < args.count, let value = Float(args[index + 1]) {
            options.temperature = value
        }
        if args.contains("-whisperNoPrefill") {
            options.usePrefillPrompt = false
            options.detectLanguage = false
        }
        if args.contains("-whisperNoFirstTok") { options.firstTokenLogProbThreshold = nil }
        if args.contains("-whisperNoLogProb") { options.logProbThreshold = nil }
        if args.contains("-whisperNoCompression") { options.compressionRatioThreshold = nil }
        if args.contains("-whisperNoNoSpeech") { options.noSpeechThreshold = nil }
    }
    #endif

    /// 中文结果兜底规整：繁转简 + 半角逗号/分号换成全角（仅处理中文语境，英文不受影响）。
    static func normalizedChinese(_ text: String) -> String {
        var result = text
        if let simplified = result.applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) {
            result = simplified
        }
        for (ascii, fullWidth) in [(",", "，"), (";", "；"), ("?", "？"), ("!", "！"),
                                   ("﹔", "；"), ("﹖", "？"), ("﹗", "！")] {
            result = result.replacingOccurrences(of: ascii, with: fullWidth)
        }
        return result
    }

    // MARK: - 模型加载、缓存校验与下载

    private enum CacheState: Equatable {
        case missing
        case valid
        /// 必需文件缺失/零字节（下载未完成或从未完整下载）
        case incompleteDownload
        /// 清单存在但解码失败/字段不符（不能当旧缓存迁移）
        case manifestCorrupt
        /// 文件大小与清单不符，或带隔离失败标记（已确认损坏）
        case damaged
    }

    private static let damagedMarkerName = "athos-cache-damaged.marker"
    private static let stagingOverrideKey = "athos.whisper.stagingModelPath"
    private static var activeFolder: URL?

    /// 卸下已加载的 WhisperKit 模型：转写全部结束后调用，释放常驻的 Core ML 权重。
    ///
    /// 为什么不一直缓存：真机 8GB 设备上 Whisper large-v3 与端侧语义模型 Qwen3-4B
    /// （约 2.2GB）同时驻留会触到系统 per-process 内存上限，进程被 Jetsam 杀掉
    /// （reason=per-process-limit，约 3.55GB）——正在转写的 10 分钟录音从头再转，
    /// 形成「每次都在这一步被杀、永远转不完」。两者串行使用后峰值只等于较大者。
    /// 模型编译缓存仍在磁盘，下次加载/换出后重新载入的成本远低于整段重来。
    static func unload() {
        loaded = nil
        loadingTask = nil
    }

    private static func loadModel(progress: (@Sendable (TranscriptionProgress) -> Void)? = nil) async throws -> WhisperKit {
        if let loaded { return loaded }
        if loadingTask == nil {
            loadingTask = Task { @MainActor in
                do {
                    let kit = try await createModelWithRecovery(progress: progress)
                    loaded = kit
                } catch {
                    loadingTask = nil
                    throw error
                }
                loadingTask = nil
            }
        }
        try await loadingTask?.value
        guard let loaded else {
            throw NSError(domain: "Athos.WhisperKit", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "WhisperKit 模型加载后不可用"])
        }
        return loaded
    }

    /// 首次创建；只有确认是缓存损坏类错误才隔离缓存并重下一次（R10）：
    /// 内存压力/中断/超时等临时错误不隔离，避免无谓重下 620MB。
    private static func createModelWithRecovery(progress: (@Sendable (TranscriptionProgress) -> Void)? = nil) async throws -> WhisperKit {
        do {
            return try await createModel(progress: progress)
        } catch {
            guard isLikelyCacheDamage(error) else {
                LinkLog.write("手机：WhisperKit 模型加载遇到临时错误（\(DiagnosticLogParser.errorCode(error))），不隔离缓存")
                throw error
            }
            guard let bad = activeFolder ?? activeOverrideFolder() ?? cachedModelFolder(quarantineInvalid: false) else {
                throw error
            }
            LinkLog.write("手机：WhisperKit 模型加载失败（\(DiagnosticLogParser.errorCode(error))），确认缓存损坏，隔离并重试一次")
            quarantine(bad)
            if activeOverrideFolder() == bad {
                UserDefaults.standard.removeObject(forKey: stagingOverrideKey)
            }
            activeFolder = nil
            return try await createModel(progress: progress)
        }
    }

    /// 只有明确的损坏/不兼容错误才隔离；临时资源错误返回 false。
    private static func isLikelyCacheDamage(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, [12, 35, 60].contains(ns.code) { return false }
        let text = (error.localizedDescription + " " + String(describing: error)).lowercased()
        for transient in ["memory", "out of memory", "interrupt", "cancel", "timeout", "timed out", "busy", "resource temporarily", "not enough"] {
            if text.contains(transient) { return false }
        }
        for damaged in ["corrupt", "invalid model", "failed to load", "error loading", "no such file", "decoding", "compile", "mlmodel", "model file", "unsupported", "version"] {
            if text.contains(damaged) { return true }
        }
        return false
    }

    private static func createModel(progress: (@Sendable (TranscriptionProgress) -> Void)? = nil) async throws -> WhisperKit {
        // 分词器必须在加载模型前就位：WhisperKit 若找不到本地 tokenizer.json 会联网下载，
        // 而该请求默认 60 秒超时，会让已下载好的 620MB 模型权重也加载失败。
        installBundledTokenizerIfNeeded()
        let folder: URL
        if let cached = cachedModelFolder() {
            folder = cached
        } else {
            progress?(TranscriptionProgress(stage: .preparingEngine, engine: engineLabel, note: "首次使用，正在下载端侧模型（约 620MB）"))
            folder = try await downloadModel(progress: progress)
        }
        activeFolder = folder
        let config = WhisperKitConfig(
            model: modelVariant,
            downloadBase: modelBase,
            modelRepo: modelRepo,
            modelFolder: folder.path,
            tokenizerFolder: modelBase,
            verbose: false,
            logLevel: .none,
            prewarm: false,
            load: true,
            download: false
        )
        let kit = try await WhisperKit(config)
        LinkLog.write("手机：WhisperKit 模型已加载 \(modelVariant) ← \(folder.path)")
        return kit
    }

    private static func repoDirectory() -> URL {
        HubApiWrapper(downloadBase: modelBase)
            .localRepoLocation(HubApiWrapper.Repo(id: modelRepo))
    }

    /// WhisperKit 本地分词器搜索的第一优先目录：`<modelBase>/models/openai/whisper-large-v3`。
    private static func tokenizerRepoDirectory() -> URL {
        HubApiWrapper(downloadBase: modelBase)
            .localRepoLocation(HubApiWrapper.Repo(id: tokenizerRepoName))
    }

    /// 把随包分词器复制到 WhisperKit 本地搜索路径；同名文件大小一致则跳过，不一致则覆盖。
    private static func installBundledTokenizerIfNeeded() {
        let fm = FileManager.default
        let dest = tokenizerRepoDirectory()
        let bundle = Bundle.main
        var installed: [String] = []
        for item in bundledTokenizerFiles {
            let target = dest.appendingPathComponent(item.destination)
            let source = bundle.url(forResource: item.resource, withExtension: item.ext)
            let sourceSize = source.flatMap {
                (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            }
            let targetSize = (try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            if let sourceSize, let targetSize, sourceSize == targetSize, targetSize > 0,
               fm.fileExists(atPath: target.path) {
                continue
            }
            guard let source, let sourceSize, sourceSize > 0 else {
                LinkLog.write("手机：WhisperKit 随包分词器缺少 \(item.resource).\(item.ext)，加载模型时可能仍需联网下载分词器")
                continue
            }
            do {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.copyItem(at: source, to: target)
                installed.append(item.destination)
            } catch {
                LinkLog.write("手机：WhisperKit 预置分词器 \(item.destination) 失败（\(DiagnosticLogParser.errorCode(error))）")
            }
        }
        if !installed.isEmpty {
            LinkLog.write("手机：WhisperKit 已预置本地分词器 \(installed.joined(separator: "、")) → \(dest.path)")
        }
    }

    private static func activeOverrideFolder() -> URL? {
        guard let path = UserDefaults.standard.string(forKey: stagingOverrideKey) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 校验单个缓存目录：必需文件必须是**非空常规文件**，清单存在时必须可解码且字段/文件大小一致；
    /// 清单缺失才是「旧缓存迁移」，清单存在但损坏一律判为损坏（R10）。
    private static func cacheState(of folder: URL) -> CacheState {
        let fm = FileManager.default
        if excludedFolders.contains(folder.standardizedFileURL.path) { return .damaged }
        if fm.fileExists(atPath: folder.appendingPathComponent(damagedMarkerName).path) { return .damaged }
        // 暂存区里的缺文件是下载未完成；规范仓库目录里缺必需文件视为损坏（X09）。
        let missingState: CacheState = folder.path.contains("/Staging-") ? .incompleteDownload : .damaged
        for relative in requiredRelativeFiles {
            let url = folder.appendingPathComponent(relative)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0 else {
                return missingState
            }
        }
        let manifestURL = folder.appendingPathComponent(manifestName)
        if fm.fileExists(atPath: manifestURL.path) {
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(ModelManifest.self, from: data) else {
                return .manifestCorrupt
            }
            guard manifest.variant == modelVariant, manifest.repo == modelRepo, !manifest.files.isEmpty else {
                return .manifestCorrupt
            }
            let manifestPaths = Set(manifest.files.map(\.path))
            // 清单必须覆盖全部必需文件，缺项清单不能当有效缓存（X09）
            guard requiredFileSet.isSubset(of: manifestPaths) else { return .damaged }
            for file in manifest.files {
                guard file.size > 0 else { return .damaged }
                let url = folder.appendingPathComponent(file.path)
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true,
                      let size = values.fileSize, Int64(size) == file.size else {
                    return .damaged
                }
            }
            return .valid
        }
        // 没有清单：只有必需文件全部非空（含权重文件）才认作旧缓存并补写清单
        writeManifest(for: folder)
        return fm.fileExists(atPath: manifestURL.path) ? .valid : .incompleteDownload
    }

    /// 在缓存目录里找已下载且通过完整性校验的当前模型文件夹。
    /// 直接枚举仓库目录的一级子目录（不依赖 AudioEncoder.mlmodelc 存在，编码器缺失也能识别损坏）。
    private static func cachedModelFolder(quarantineInvalid: Bool = true) -> URL? {
        if let override = activeOverrideFolder(), cacheState(of: override) == .valid {
            return override
        }
        let fm = FileManager.default
        let repoDir = repoDirectory()
        let children = (try? fm.contentsOfDirectory(
            at: repoDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let candidates = children.filter { url in
            let name = url.lastPathComponent
            return name.hasSuffix(modelVariant) && !name.hasPrefix(".")
                && !url.pathComponents.contains(".cache")
                && !excludedFolders.contains(url.standardizedFileURL.path)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for folder in candidates {
            switch cacheState(of: folder) {
            case .valid:
                return folder
            case .manifestCorrupt, .damaged:
                LinkLog.write("手机：WhisperKit 缓存 \(folder.lastPathComponent) 已损坏，隔离并重新下载")
                if quarantineInvalid { quarantine(folder) }
            case .incompleteDownload, .missing:
                LinkLog.write("手机：WhisperKit 缓存 \(folder.lastPathComponent) 不完整（下载未完成或文件缺失），忽略")
            }
        }
        return nil
    }

    /// 缓存完整性（供测试/外部检查）：只读校验，不写清单、不把损坏清单当旧缓存。
    static func isCompleteCache(_ folder: URL) -> Bool {
        let manifestURL = folder.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return false }
        return cacheState(of: folder) == .valid
    }

    /// 枚举模型文件写入完成标记。写不进去时不影响本次加载，但下次会重新核对。
    private static func writeManifest(for folder: URL) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var files: [ManifestFile] = []
        let prefix = folder.standardizedFileURL.path + "/"
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            if relative == manifestName { continue }
            files.append(ManifestFile(path: relative, size: Int64(size)))
        }
        guard !files.isEmpty else { return }
        let manifest = ModelManifest(
            variant: modelVariant,
            repo: modelRepo,
            files: files.sorted { $0.path < $1.path },
            createdAt: Date()
        )
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        try? data.write(to: folder.appendingPathComponent(manifestName), options: .atomic)
    }

    /// 隔离损坏缓存：优先移到 Quarantine；移不走时写入损坏标记**显式排除原缓存**
    /// （只删清单会让它下次被当旧缓存重新认证，R10）。
    private static func quarantine(_ folder: URL) {
        let fm = FileManager.default
        let quarantineDir = modelBase.appendingPathComponent("Quarantine", isDirectory: true)
        try? fm.createDirectory(at: quarantineDir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let destination = quarantineDir.appendingPathComponent("\(folder.lastPathComponent)-\(stamp)")
        do {
            try fm.moveItem(at: folder, to: destination)
            LinkLog.write("手机：WhisperKit 已隔离损坏模型缓存到 \(destination.lastPathComponent)")
            return
        } catch {
            LinkLog.write("手机：WhisperKit 隔离缓存失败（\(DiagnosticLogParser.errorCode(error))），写损坏标记排除原缓存")
        }
        let marker = folder.appendingPathComponent(damagedMarkerName)
        do {
            try Data("damaged at \(stamp)".utf8).write(to: marker, options: .atomic)
        } catch {
            // 隔离与 marker 都失败：至少在本进程内排除该目录，避免反复选中坏缓存（X09）
            excludedFolders.insert(folder.standardizedFileURL.path)
            LinkLog.write("手机：WhisperKit 损坏标记写入失败（\(DiagnosticLogParser.errorCode(error))），已临时排除该目录并改用独立目录加载新模型")
        }
    }

    /// 下载到独立暂存目录 → 校验必需文件非空完整 → 写清单并再次校验 → 再切换为生效目录；
    /// 规范目录被损坏缓存占用且隔离失败时，直接使用独立目录并在下次启动继续使用（R10）。
    /// 备用下载端点：默认 Hugging Face 直连在国内网络可能超时（真机实测 60 秒超时回退 Apple）。
    /// 镜像只用于下载公开模型权重，成功后同样落规范缓存目录并做完整性校验。
    private static let mirrorEndpoint = "https://hf-mirror.com"

    private static func downloadModel(progress: (@Sendable (TranscriptionProgress) -> Void)? = nil) async throws -> URL {
        do {
            return try await downloadModel(endpoint: Constants.defaultRemoteEndpoint, label: "默认端点", progress: progress)
        } catch {
            LinkLog.write("手机：WhisperKit 默认端点下载失败（\(DiagnosticLogParser.errorCode(error))），改试镜像 \(mirrorEndpoint)")
            return try await downloadModel(endpoint: mirrorEndpoint, label: "镜像", progress: progress)
        }
    }

    private static func downloadModel(
        endpoint: String,
        label: String,
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> URL {
        LinkLog.write("手机：WhisperKit 开始下载模型 \(modelVariant)（约 620MB，来自 \(modelRepo) · \(label) \(endpoint)）")
        let logger = DownloadProgressLogger()
        let stagingBase = modelBase.appendingPathComponent("Staging-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingBase, withIntermediateDirectories: true)
        let downloaded: URL
        do {
            downloaded = try await WhisperKit.download(
                variant: modelVariant,
                downloadBase: stagingBase,
                from: modelRepo,
                endpoint: endpoint
            ) { update in
                logger.update(update)
                progress?(TranscriptionProgress(
                    stage: .preparingEngine,
                    engine: engineLabel,
                    completed: update.fractionCompleted * 100,
                    total: 100,
                    note: "正在下载端侧模型（约 620MB）"
                ))
            }
        } catch {
            // 失败（超时/中断）时清掉这次暂存，避免残留半份 620MB 缓存占空间
            try? FileManager.default.removeItem(at: stagingBase)
            throw error
        }
        LinkLog.write("手机：WhisperKit 模型下载完成 \(downloaded.lastPathComponent)，校验完整性")
        guard cacheState(of: downloaded) == .valid else {
            throw NSError(domain: "Athos.WhisperKit", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "WhisperKit 模型下载后完整性校验失败"])
        }
        let fm = FileManager.default
        let canonicalParent = repoDirectory()
        try? fm.createDirectory(at: canonicalParent, withIntermediateDirectories: true)
        // 规范目录里同名目标已存在（损坏且隔离失败）：不覆盖，改用独立目录加载
        let canonical = canonicalParent.appendingPathComponent(downloaded.lastPathComponent, isDirectory: true)
        let destination: URL
        if fm.fileExists(atPath: canonical.path) {
            let altName = "recovered-\(Int(Date().timeIntervalSince1970))-\(modelVariant)"
            let alt = canonicalParent.appendingPathComponent(altName, isDirectory: true)
            do {
                try fm.moveItem(at: downloaded, to: alt)
                destination = alt
            } catch {
                destination = downloaded
            }
        } else {
            do {
                try fm.moveItem(at: downloaded, to: canonical)
                destination = canonical
            } catch {
                destination = downloaded
            }
        }
        // 若无法放入规范仓库目录（保留在 Staging），记录覆盖路径供下次启动直接使用
        if !destination.path.hasPrefix(canonicalParent.standardizedFileURL.path) {
            UserDefaults.standard.set(destination.path, forKey: stagingOverrideKey)
        } else {
            UserDefaults.standard.removeObject(forKey: stagingOverrideKey)
        }
        guard cacheState(of: destination) == .valid else {
            throw NSError(domain: "Athos.WhisperKit", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "WhisperKit 模型切换后校验失败"])
        }
        return destination
    }
}

/// 下载进度只按 10% 记日志，避免刷爆 link.log。
private final class DownloadProgressLogger: @unchecked Sendable {
    private var lastStep = -1
    private let lock = NSLock()

    func update(_ progress: Progress) {
        let step = Int((progress.fractionCompleted * 10).rounded(.down))
        lock.lock()
        defer { lock.unlock() }
        guard step > lastStep else { return }
        lastStep = step
        LinkLog.write("手机：WhisperKit 模型下载 \(min(step * 10, 100))%")
    }
}
