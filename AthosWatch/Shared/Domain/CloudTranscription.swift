import Foundation

/// 云端转写服务配置（不含密钥；密钥存放于本机钥匙串 `CloudCredentialStore`）。
///
/// 首版只支持 OpenAI 兼容的 `/audio/transcriptions` multipart 接口：
/// 请求 `response_format=verbose_json` 获取段级时间戳；服务只返回纯文本时仍可使用，
/// 但时间区间只能按分片范围近似，完整度核对会按实际覆盖区间给出。
public struct CloudTranscriptionConfig: Codable, Equatable, Sendable {
    /// 例如 `https://api.openai.com/v1` 或 `https://your-gateway.example.com/v1`
    public var baseURL: String
    public var model: String
    /// 空字符串表示让服务自动识别语言
    public var language: String
    /// 是否把「转写术语表」作为 prompt 发送
    public var sendsGlossary: Bool
    public var timeoutSeconds: Double
    /// 单个上传分片的最大秒数
    public var maxChunkSeconds: Double
    /// 单个上传分片的最大音频字节数（WAV 16k 单声道 16-bit 约 32 KB/s）
    public var maxUploadBytes: Int

    public static let `default` = CloudTranscriptionConfig(
        baseURL: "",
        model: "gpt-4o-transcribe",
        language: "zh",
        sendsGlossary: true,
        timeoutSeconds: 180,
        maxChunkSeconds: 600,
        maxUploadBytes: 20 * 1024 * 1024
    )

    public init(
        baseURL: String,
        model: String,
        language: String,
        sendsGlossary: Bool,
        timeoutSeconds: Double,
        maxChunkSeconds: Double,
        maxUploadBytes: Int
    ) {
        self.baseURL = baseURL
        self.model = model
        self.language = language
        self.sendsGlossary = sendsGlossary
        self.timeoutSeconds = timeoutSeconds
        self.maxChunkSeconds = maxChunkSeconds
        self.maxUploadBytes = maxUploadBytes
    }

    /// 校验并规范化 Base URL。要求 HTTPS（仅回环地址允许 HTTP 方便本机代理调试）。
    public var validatedEndpoint: URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else { return nil }
        let loopback = ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
        if scheme != "https" && !(scheme == "http" && loopback) { return nil }
        guard components.user == nil, components.password == nil else { return nil }
        // 规范化：去掉尾部斜杠；若未带 /audio/transcriptions 则补全
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/audio/transcriptions") {
            path += "/audio/transcriptions"
        }
        var result = URLComponents()
        result.scheme = scheme
        result.host = host
        result.port = components.port
        result.path = path
        return result.url
    }

    /// 配置是否完整：地址可用 + 模型非空 + 提供了 API Key。
    public func isConfigured(apiKey: String) -> Bool {
        validatedEndpoint != nil
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 单次上传的音频范围（录音文件时间坐标，秒）。
public struct CloudChunkRange: Equatable, Sendable {
    public let index: Int
    public let start: Double
    public let end: Double

    public var duration: Double { max(0, end - start) }
}

/// 把长录音按上传大小 / 时长上限切成若干块。
///
/// 归一化后的音频固定为 16 kHz 单声道 16-bit PCM：32 000 字节/秒（另加 WAV 头）。
/// 单块时长取 `min(maxChunkSeconds, (maxUploadBytes - 4096) / 32000)`，向下取整秒并至少 5 秒。
public enum CloudChunkPlanner {
    public static let bytesPerSecond: Double = 16_000 * 2
    public static let wavHeaderBytes: Int = 44
    public static let minimumChunkSeconds: Double = 5

    public static func chunkSeconds(maxChunkSeconds: Double, maxUploadBytes: Int) -> Double {
        let usableBytes = max(0, maxUploadBytes - 4096)
        let byteLimited = Double(usableBytes) / bytesPerSecond
        let limit = max(minimumChunkSeconds, floor(min(maxChunkSeconds, byteLimited)))
        return limit
    }

    public static func plan(duration: Double, maxChunkSeconds: Double, maxUploadBytes: Int) -> [CloudChunkRange] {
        guard duration.isFinite, duration > 0 else { return [] }
        let chunk = chunkSeconds(maxChunkSeconds: maxChunkSeconds, maxUploadBytes: maxUploadBytes)
        var ranges: [CloudChunkRange] = []
        var cursor = 0.0
        var index = 0
        // 避免浮点累积误差：用 index * chunk 计算边界
        while cursor < duration - 0.01 {
            let end = min(duration, Double(index + 1) * chunk)
            ranges.append(CloudChunkRange(index: index, start: cursor, end: end))
            cursor = end
            index += 1
            if index > 10_000 { break }
        }
        return ranges
    }
}

/// 云端返回的带时间戳片段（相对当前上传分片的秒数）。
public struct CloudTranscribedSegment: Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// 云端响应解析结果：要么是带时间戳的片段，要么只有纯文本。
public enum CloudTranscriptionPayload: Equatable, Sendable {
    case timed([CloudTranscribedSegment])
    case textOnly(String)
    case empty
}

/// OpenAI 兼容 `/audio/transcriptions` 响应解析（verbose_json / json）。
public enum CloudTranscriptionParser {

    public static func parse(data: Data) throws -> CloudTranscriptionPayload {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudTranscriptionError.invalidResponse("云端返回的不是 JSON")
        }
        if let error = object["error"] as? [String: Any] {
            let message = (error["message"] as? String) ?? "云端返回错误"
            throw CloudTranscriptionError.service(message)
        }

        // verbose_json: { text, segments: [{start,end,text}] }
        let rawSegmentsValue = object["segments"]
        if let rawSegmentsValue, !(rawSegmentsValue is NSNull), !(rawSegmentsValue is [[String: Any]]) {
            throw CloudTranscriptionError.invalidResponse("segments 字段类型异常")
        }
        let rawSegments = rawSegmentsValue as? [[String: Any]]
        enum Item {
            case timed(CloudTranscribedSegment)
            case untimed(String)
        }
        var items: [Item] = []
        var hasUntimed = false
        if let rawSegments {
            for raw in rawSegments {
                guard let text = (raw["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { continue }
                let start = doubleValue(raw["start"])
                let end = doubleValue(raw["end"])
                if let start, let end, start.isFinite, end.isFinite, end > start, start >= -0.5 {
                    items.append(.timed(CloudTranscribedSegment(start: max(0, start), end: end, text: text)))
                } else {
                    // 时间无效的段不丢弃文字，保留在响应原位置
                    items.append(.untimed(text))
                    hasUntimed = true
                }
            }
        }
        let topTextValue = object["text"]
        let topText = (topTextValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if topTextValue != nil, !(topTextValue is NSNull), topText == nil {
            throw CloudTranscriptionError.invalidResponse("text 字段不是字符串")
        }
        if !hasUntimed {
            let segments = items.compactMap { item -> CloudTranscribedSegment? in
                if case .timed(let segment) = item { return segment }
                return nil
            }
            if !segments.isEmpty { return .timed(segments) }
        }
        // 有坏时间戳段或没有有效段：按响应原序保留全部段文字；
        // 顶层 text 仅在明显更完整（字数更多）时采用，避免顶层缺字丢段。
        if !items.isEmpty {
            let ordered = items.map { item -> String in
                switch item {
                case .timed(let segment): return segment.text
                case .untimed(let text): return text
                }
            }.joined(separator: " ")
            if let topText, topText.count > ordered.count { return .textOnly(topText) }
            if !ordered.isEmpty { return .textOnly(ordered) }
        }
        if let topText { return topText.isEmpty ? .empty : .textOnly(topText) }
        if rawSegments != nil || topTextValue != nil { return .empty }
        throw CloudTranscriptionError.invalidResponse("缺少 text 或 segments 字段")
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }
}

public enum CloudTranscriptionError: LocalizedError, Equatable {
    case notConfigured
    case invalidEndpoint
    case invalidResponse(String)
    case service(String)
    case http(status: Int, message: String)
    case emptyTranscript

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "云端转写未配置完整，请在「设置 → 转写方式」填写 Base URL、API Key 与模型"
        case .invalidEndpoint:
            return "云端 Base URL 无效：需要 HTTPS 地址（本机调试可用 http://localhost）"
        case .invalidResponse(let detail):
            return "云端响应格式异常：\(detail)"
        case .service(let message):
            return "云端服务返回错误：\(message)"
        case .http(let status, let message):
            switch status {
            case 401, 403:
                return "云端凭据无效（\(status)），请检查 API Key\(message.isEmpty ? "" : "：\(message)")"
            case 404:
                return "云端接口或模型不存在（404），请检查 Base URL 与模型名\(message.isEmpty ? "" : "：\(message)")"
            case 413:
                return "音频超过云端服务允许的大小（413），可调小分片时长后重试\(message.isEmpty ? "" : "：\(message)")"
            case 429:
                return "云端请求过于频繁或额度不足（429），请稍后重试\(message.isEmpty ? "" : "：\(message)")"
            case 500...599:
                return "云端服务暂时不可用（\(status)），请稍后重试\(message.isEmpty ? "" : "：\(message)")"
            default:
                return "云端转写失败（\(status)）\(message.isEmpty ? "" : "：\(message)")"
            }
        case .emptyTranscript:
            return "云端没有识别出文字"
        }
    }

    public static func classify(status: Int, body: Data) -> CloudTranscriptionError {
        var message = ""
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let text = error["message"] as? String {
                message = text
            } else if let text = object["message"] as? String {
                message = text
            }
        } else if let text = String(data: body, encoding: .utf8) {
            message = text
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return .http(status: status, message: String(trimmed.prefix(160)))
    }
}

/// 16 kHz 单声道 Float32 样本 → 16-bit PCM WAV 数据（带 44 字节头），供云端上传分片使用。
public enum CloudWAVEncoder {
    public static func encode(samples: ArraySlice<Float>, sampleRate: Int) -> Data {
        let dataBytes = samples.count * 2
        var data = Data(capacity: 44 + dataBytes)
        func appendLE32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE32(UInt32(36 + dataBytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))
        appendLE16(2)
        appendLE16(16)
        data.append(contentsOf: Array("data".utf8))
        appendLE32(UInt32(dataBytes))
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            let value = Int16((clamped * 32_767).rounded())
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }
}
