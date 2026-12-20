import Foundation

var passed = 0
var failed = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
    if condition() { passed += 1 } else { failed += 1; print("  FAIL  \(name) \(detail())") }
}

// 1. 地址校验与补全
do {
    var config = CloudTranscriptionConfig.default
    config.baseURL = "https://api.openai.com/v1"
    check("补全 /audio/transcriptions", config.validatedEndpoint?.absoluteString == "https://api.openai.com/v1/audio/transcriptions", config.validatedEndpoint?.absoluteString ?? "nil")

    config.baseURL = "https://api.openai.com/v1/"
    check("去尾斜杠再补全", config.validatedEndpoint?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")

    config.baseURL = "https://example.com/custom/audio/transcriptions"
    check("已有完整路径不重复追加", config.validatedEndpoint?.absoluteString == "https://example.com/custom/audio/transcriptions")

    config.baseURL = "http://api.openai.com/v1"
    check("拒绝非回环 HTTP", config.validatedEndpoint == nil)

    config.baseURL = "http://localhost:8080/v1"
    check("允许本机 HTTP 调试", config.validatedEndpoint?.absoluteString == "http://localhost:8080/v1/audio/transcriptions")

    config.baseURL = "https://user:pass@example.com/v1"
    check("拒绝带账号密码的 URL", config.validatedEndpoint == nil)

    config.baseURL = "not a url"
    check("拒绝非法地址", config.validatedEndpoint == nil)

    config.baseURL = "https://api.openai.com/v1"
    check("配置完整判定", config.isConfigured(apiKey: "sk-test"))
    check("缺 Key 未配置", !config.isConfigured(apiKey: "  "))
    config.model = "  "
    check("缺模型未配置", !config.isConfigured(apiKey: "sk-test"))
}

// 2. 分片规划
do {
    let chunk = CloudChunkPlanner.chunkSeconds(maxChunkSeconds: 600, maxUploadBytes: 20 * 1024 * 1024)
    check("20MB 允许 600 秒上限", chunk == 600, "chunk=\(chunk)")
    let small = CloudChunkPlanner.chunkSeconds(maxChunkSeconds: 600, maxUploadBytes: 1_024 * 1024)
    check("1MB 按字节限制为 32 秒", small == 32, "chunk=\(small)")
    check("最小 5 秒保护", CloudChunkPlanner.chunkSeconds(maxChunkSeconds: 600, maxUploadBytes: 1024) == 5)

    let plan = CloudChunkPlanner.plan(duration: 1500, maxChunkSeconds: 600, maxUploadBytes: 20 * 1024 * 1024)
    check("1500 秒切成 3 片", plan.count == 3, "count=\(plan.count)")
    check("首片 0-600", plan.first?.start == 0 && plan.first?.end == 600)
    check("尾片收在总时长", plan.last?.end == 1500 && plan.last?.start == 1200)
    check("分片连续无重叠", plan.count == 3 && plan[0].end == plan[1].start && plan[1].end == plan[2].start)

    let exact = CloudChunkPlanner.plan(duration: 600, maxChunkSeconds: 600, maxUploadBytes: 20 * 1024 * 1024)
    check("刚好 600 秒只切 1 片", exact.count == 1 && exact[0].end == 600)
    check("非法时长不生成分片", CloudChunkPlanner.plan(duration: 0, maxChunkSeconds: 600, maxUploadBytes: 20 * 1024 * 1024).isEmpty)
    check("小于分片上界的音频一片装下", CloudChunkPlanner.plan(duration: 120, maxChunkSeconds: 600, maxUploadBytes: 20 * 1024 * 1024).count == 1)
}

// 3. 响应解析
do {
    let verbose = """
    {"text":"你好世界","segments":[{"start":0.0,"end":1.2,"text":"你好"},{"start":1.2,"end":2.5,"text":"世界"}]}
    """.data(using: .utf8)!
    let parsed = try CloudTranscriptionParser.parse(data: verbose)
    guard case .timed(let segments) = parsed else { failed += 1; print("  FAIL  解析 verbose_json"); exit(1) }
    check("verbose_json 解析两段", segments.count == 2 && segments[0].text == "你好" && segments[1].end == 2.5)

    let plain = try CloudTranscriptionParser.parse(data: "{\"text\":\"只有文字\"}".data(using: .utf8)!)
    check("纯 json 文本", plain == .textOnly("只有文字"))

    let empty = try CloudTranscriptionParser.parse(data: "{\"text\":\"  \"}".data(using: .utf8)!)
    check("空文本", empty == .empty)

    let badTimes = try CloudTranscriptionParser.parse(data: "{\"text\":\"兜底文本\",\"segments\":[{\"start\":5,\"end\":2,\"text\":\"坏的\"}]}".data(using: .utf8)!)
    check("段级时间非法时回落到纯文本", badTimes == .textOnly("兜底文本"))

    let badOnly = try CloudTranscriptionParser.parse(data: "{\"segments\":[{\"start\":5,\"end\":2,\"text\":\"坏的\"}]}".data(using: .utf8)!)
    check("坏时间戳段的文字不丢：无顶层 text 时拼接为纯文本", badOnly == .textOnly("坏的"))

    do {
        _ = try CloudTranscriptionParser.parse(data: "{}".data(using: .utf8)!)
        check("未知结构 {} 应抛出响应异常", false)
    } catch let error as CloudTranscriptionError {
        check("未知结构 {} 判为响应异常", error == .invalidResponse("缺少 text 或 segments 字段"))
    }

    let mixed = try CloudTranscriptionParser.parse(data: "{\"segments\":[{\"start\":0,\"end\":1,\"text\":\"甲\"},{\"start\":5,\"end\":2,\"text\":\"乙\"},{\"start\":2,\"end\":3,\"text\":\"丙\"}]}".data(using: .utf8)!)
    check("混合响应保留原段顺序：甲 乙 丙", mixed == .textOnly("甲 乙 丙"))

    do {
        _ = try CloudTranscriptionParser.parse(data: "{\"text\":42}".data(using: .utf8)!)
        check("text 字段类型错误应抛出", false)
    } catch let error as CloudTranscriptionError {
        check("text 字段类型错误判为响应异常", error == .invalidResponse("text 字段不是字符串"))
    }

    do {
        _ = try CloudTranscriptionParser.parse(data: "{\"error\":{\"message\":\"invalid api key\"}}".data(using: .utf8)!)
        check("错误响应应抛出", false)
    } catch let error as CloudTranscriptionError {
        check("错误响应带服务信息", error == .service("invalid api key"))
    }

    do {
        _ = try CloudTranscriptionParser.parse(data: "not json".data(using: .utf8)!)
        check("非 JSON 应抛出", false)
    } catch let error as CloudTranscriptionError {
        check("非 JSON 报格式异常", error.errorDescription?.contains("格式异常") == true)
    }

    let body = "{\"error\":{\"message\":\"rate limit\"}}".data(using: .utf8)!
    let e401 = CloudTranscriptionError.classify(status: 401, body: body)
    check("401 提示凭据", e401.errorDescription?.contains("凭据无效") == true && e401.errorDescription?.contains("rate limit") == true)
    let e413 = CloudTranscriptionError.classify(status: 413, body: Data())
    check("413 提示调小分片", e413.errorDescription?.contains("分片") == true)
    let e429 = CloudTranscriptionError.classify(status: 429, body: Data())
    check("429 提示稍后重试", e429.errorDescription?.contains("稍后重试") == true)
}

// 4. WAV 编码
do {
    let samples: [Float] = [0, 0.5, -0.5, 1.5]
    let data = CloudWAVEncoder.encode(samples: samples[...], sampleRate: 16_000)
    check("WAV 头长度", data.count == 44 + samples.count * 2)
    check("RIFF/WAVE 标识", String(data: data[0..<4], encoding: .ascii) == "RIFF" && String(data: data[8..<12], encoding: .ascii) == "WAVE")
    let dataBytes = data.count - 44
    check("data 段长度", String(data: data[36..<40], encoding: .ascii) == "data" && data[40..<44].withUnsafeBytes { $0.load(as: UInt32.self).littleEndian } == UInt32(dataBytes))
    check("采样率写入正确", data[24..<28].withUnsafeBytes { $0.load(as: UInt32.self).littleEndian } == 16_000)
    let half = data[44+2..<44+4].withUnsafeBytes { $0.load(as: Int16.self).littleEndian }
    check("样本量化正确", half == Int16((0.5 * 32767).rounded()))
    let negative = data[44+4..<44+6].withUnsafeBytes { $0.load(as: Int16.self).littleEndian }
    check("负样本量化正确", negative == Int16((-0.5 * 32767).rounded()))
    let clipped = data[44+6..<44+8].withUnsafeBytes { $0.load(as: Int16.self).littleEndian }
    check("超幅样本限幅", clipped == 32767)
}

print("---------------------------------------------")
print(failed == 0 ? "全部通过（\(passed) 项）" : "失败 \(failed) / \(passed + failed) 项")
exit(failed == 0 ? 0 : 1)
