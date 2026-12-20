import AVFoundation
import Foundation

/// 云端转写（OpenAI 兼容 `/audio/transcriptions`）。
///
/// 输入是已归一化的 16 kHz 单声道 WAV：按 `CloudChunkPlanner` 的分片计划切成
/// PCM 片，每片单独 multipart 上传，结果时间戳平移回原始录音坐标。
/// 失败时明确抛错（不静默切回本机），由界面提示「重试」或让用户改选本机转写。
enum CloudTranscriber {

    struct Outcome {
        let sentences: [ParagraphGrouper.Sentence]
        let spans: [TranscriptSpan]
        let engine: String
        /// 服务只返回纯文本、时间戳是按字数比例估算的：这些区间只用于展示定位，
        /// 不能当作「完整度已核对」的证据。
        let timingEstimated: Bool
    }

    static func transcribe(
        url: URL,
        duration: Double,
        config: CloudTranscriptionConfig,
        apiKey: String,
        glossary: [String],
        progress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> Outcome {
        guard config.isConfigured(apiKey: apiKey), let endpoint = config.validatedEndpoint else {
            throw CloudTranscriptionError.notConfigured
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let engineLabel = "cloud:\(model)"

        let ranges = CloudChunkPlanner.plan(
            duration: duration,
            maxChunkSeconds: config.maxChunkSeconds,
            maxUploadBytes: config.maxUploadBytes
        )
        guard !ranges.isEmpty else { throw CloudTranscriptionError.emptyTranscript }

        // 读取归一化音频（16 kHz 单声道 Float32）。只在成功后再取分片，避免一次性占用大缓冲。
        let file = try AVAudioFile(forReading: url)
        let sampleRate = file.processingFormat.sampleRate
        let allSamples = try AudioNormalizer.readMono(file)
        guard !allSamples.isEmpty, sampleRate > 0 else {
            throw CloudTranscriptionError.emptyTranscript
        }

        let prompt = config.sendsGlossary ? glossary.filter { !$0.isEmpty }.joined(separator: "、") : ""
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = max(15, min(600, config.timeoutSeconds))
        sessionConfig.timeoutIntervalForResource = max(60, config.timeoutSeconds * 2 + 60)
        sessionConfig.waitsForConnectivity = false
        let session = URLSession(configuration: sessionConfig, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var sentences: [ParagraphGrouper.Sentence] = []
        var spans: [TranscriptSpan] = []
        var timingEstimated = false
        let total = ranges.count

        for range in ranges {
            try Task.checkCancellation()
            progress?(TranscriptionProgress(
                stage: .transcribing,
                engine: engineLabel,
                completed: Double(range.index),
                total: Double(total),
                note: "第 \(range.index + 1)/\(total) 段上传识别中",
                unit: "段"
            ))

            let lower = max(0, min(allSamples.count, Int((range.start * sampleRate).rounded())))
            let upper = max(lower, min(allSamples.count, Int((range.end * sampleRate).rounded())))
            guard upper > lower else { continue }
            let wav = wavData(from: allSamples[lower..<upper], sampleRate: Int(sampleRate))

            let boundary = "athos-\(UUID().uuidString)"
            var body = Data()
            body.appendMultipartField(name: "model", value: model, boundary: boundary)
            body.appendMultipartField(name: "response_format", value: "verbose_json", boundary: boundary)
            if !config.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                body.appendMultipartField(name: "language", value: config.language, boundary: boundary)
            }
            if !prompt.isEmpty {
                body.appendMultipartField(name: "prompt", value: prompt, boundary: boundary)
            }
            body.appendMultipartFile(name: "file", filename: "audio.wav", mimeType: "audio/wav", data: wav, boundary: boundary)
            body.appendString("--\(boundary)--\r\n")

            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = max(15, min(600, config.timeoutSeconds))
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = body

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.upload(for: request, from: body)
            } catch let error as URLError {
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
                throw mapURLError(error)
            }
            guard let http = response as? HTTPURLResponse else {
                throw CloudTranscriptionError.invalidResponse("不是 HTTP 响应")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw CloudTranscriptionError.classify(status: http.statusCode, body: data)
            }

            let payload = try CloudTranscriptionParser.parse(data: data)
            let mapped = map(payload: payload, range: range)
            sentences.append(contentsOf: mapped.sentences)
            spans.append(contentsOf: mapped.spans)
            if mapped.timingEstimated { timingEstimated = true }

            progress?(TranscriptionProgress(
                stage: .transcribing,
                engine: engineLabel,
                completed: Double(range.index + 1),
                total: Double(total),
                note: "已完成 \(range.index + 1)/\(total) 段",
                unit: "段"
            ))
        }

        guard !sentences.isEmpty else { throw CloudTranscriptionError.emptyTranscript }
        let ordered = sentences.sorted { $0.start < $1.start }
        return Outcome(sentences: ordered, spans: spans, engine: engineLabel, timingEstimated: timingEstimated)
    }

    /// 「测试连接」：上传一段随 App 生成的合成提示音（不包含任何用户录音），
    /// 验证地址、凭据、模型与响应格式。成功仅说明该请求通过，不代表长音频一定在服务限制内。
    static func testConnection(config: CloudTranscriptionConfig, apiKey: String) async throws -> String {
        guard config.isConfigured(apiKey: apiKey), let endpoint = config.validatedEndpoint else {
            throw CloudTranscriptionError.notConfigured
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let sampleRate = 16_000
        let count = sampleRate / 2
        let tone: [Float] = (0..<count).map { index in
            0.12 * sin(2 * .pi * 440 * Float(index) / Float(sampleRate))
        }
        let wav = wavData(from: tone[...], sampleRate: sampleRate)

        let boundary = "athos-test-\(UUID().uuidString)"
        var body = Data()
        body.appendMultipartField(name: "model", value: model, boundary: boundary)
        body.appendMultipartField(name: "response_format", value: "verbose_json", boundary: boundary)
        body.appendMultipartFile(name: "file", filename: "connection-test.wav", mimeType: "audio/wav", data: wav, boundary: boundary)
        body.appendString("--\(boundary)--\r\n")

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = max(15, min(120, config.timeoutSeconds))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = max(15, min(120, config.timeoutSeconds))
        sessionConfig.waitsForConnectivity = false
        let session = URLSession(configuration: sessionConfig, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.upload(for: request, from: body)
            guard let http = response as? HTTPURLResponse else {
                throw CloudTranscriptionError.invalidResponse("不是 HTTP 响应")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw CloudTranscriptionError.classify(status: http.statusCode, body: data)
            }
            // 与正式请求同一契约：必须能解析出非空片段（timed 非空或 textOnly 非空）才算通过；
            // 正式转写对空结果会失败，测试连接也不能把空结果报成成功。
            let payload = try CloudTranscriptionParser.parse(data: data)
            let hasContent: Bool
            switch payload {
            case .timed(let segments):
                hasContent = !segments.isEmpty
            case .textOnly(let text):
                hasContent = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .empty:
                hasContent = false
            }
            guard hasContent else {
                throw CloudTranscriptionError.invalidResponse("返回空结果，未识别出任何文字，请确认模型与响应格式（verbose_json / text）")
            }
            return "连接成功：模型 \(model) 可访问，响应格式正常（测试可能产生少量服务费用）"
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
            throw mapURLError(error)
        }
    }

    // MARK: - 结果映射

    private struct Mapped {
        var sentences: [ParagraphGrouper.Sentence] = []
        var spans: [TranscriptSpan] = []
        var timingEstimated = false
    }

    private static func map(payload: CloudTranscriptionPayload, range: CloudChunkRange) -> Mapped {
        var mapped = Mapped()
        let chunkDuration = range.duration
        switch payload {
        case .empty:
            return mapped
        case .timed(let segments):
            let chunkEnd = range.start + chunkDuration
            let minDuration = min(0.05, max(0.001, chunkDuration))
            for segment in segments {
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                // 越界或非有限的时间戳不丢文字：夹到本片范围内再定位，保证区间不越出片尾。
                let rawStart = segment.start.isFinite ? segment.start : 0
                let rawEnd = segment.end.isFinite ? segment.end : rawStart
                if !segment.start.isFinite || !segment.end.isFinite || rawStart < 0 || rawStart > chunkDuration
                    || rawEnd > chunkDuration || rawEnd - rawStart < 0.05 {
                    // 被夹紧/修正过的时间只用于展示定位，不作为完整度审计证据
                    mapped.timingEstimated = true
                }
                let clampedStart = max(0, min(rawStart, max(0, chunkDuration - minDuration)))
                let clampedEnd = max(clampedStart, min(rawEnd, chunkDuration))
                let start = range.start + clampedStart
                let end = min(chunkEnd, range.start + max(clampedEnd, clampedStart + minDuration))
                let duration = max(0.001, end - start)
                mapped.sentences.append(.init(text: text, start: start, duration: duration))
                mapped.spans.append(TranscriptSpan(start: start, end: start + duration))
            }
            return mapped
        case .textOnly(let text):
            // 服务未返回段级时间：按句切分后在本片范围内按字数比例分配时间（近似定位）。
            // 这些区间仅用于展示/定位，`timingEstimated` 让完整度审计不把它们当证据。
            mapped.timingEstimated = true
            let parts = ParagraphGrouper.splitSentences(text).filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let usable = parts.isEmpty ? [text] : parts
            let totalChars = max(1, usable.reduce(0) { $0 + $1.count })
            var consumed = 0
            for part in usable {
                let startOffset = max(0, min(chunkDuration, chunkDuration * Double(consumed) / Double(totalChars)))
                let partDuration = max(0.001, min(chunkDuration - startOffset, chunkDuration * Double(part.count) / Double(totalChars)))
                let start = range.start + startOffset
                mapped.sentences.append(.init(text: part, start: start, duration: partDuration))
                mapped.spans.append(TranscriptSpan(start: start, end: start + partDuration))
                consumed += part.count
            }
            return mapped
        }
    }

    private static func mapURLError(_ error: URLError) -> CloudTranscriptionError {
        switch error.code {
        case .timedOut:
            return .service("请求超时（请求可能已被服务端处理，请稍后在列表中核对再重试）")
        case .notConnectedToInternet, .networkConnectionLost:
            return .service("网络不可用，请检查网络后重试")
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return .service("无法连接云端地址，请检查 Base URL 与网络")
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return .service("云端证书校验失败，已停止连接")
        case .cancelled:
            return .service("请求已取消")
        default:
            return .service(error.localizedDescription)
        }
    }

    // MARK: - WAV 编码与 multipart

    /// 把 Float32 样本编码成 16-bit PCM 单声道 WAV 数据（带 44 字节头）。
    static func wavData(from samples: ArraySlice<Float>, sampleRate: Int) -> Data {
        CloudWAVEncoder.encode(samples: samples, sampleRate: sampleRate)
    }
}

/// 拒绝 HTTP 重定向：避免把 Authorization 头随 3xx 带到其他服务。
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private extension Data {
    mutating func appendString(_ string: String) {
        if let data = string.data(using: .utf8) { append(data) }
    }

    mutating func appendMultipartField(name: String, value: String, boundary: String) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        appendString("\(value)\r\n")
    }

    mutating func appendMultipartFile(name: String, filename: String, mimeType: String, data fileData: Data, boundary: String) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        appendString("Content-Type: \(mimeType)\r\n\r\n")
        append(fileData)
        appendString("\r\n")
    }
}
