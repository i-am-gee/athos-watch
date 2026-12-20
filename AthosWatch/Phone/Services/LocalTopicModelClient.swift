import Foundation
import HuggingFace
import MLX
import MLXGuidedGeneration
import MLXLLM
import MLXLMCommon
import Tokenizers

/// 端侧语义整理模型规格：Qwen3-4B（4bit，MLX）。
///
/// 和 Apple Foundation Models 的关系：两者都只实现 `TopicLanguageModel`，
/// 话题结构 / 证据校验 / 时间线全部仍在 `Shared/Domain/TopicDigest.swift`。
/// 这里只负责「模型从哪来、什么时候载入、把 system + user 变成原始文本」。
///
/// 模型权重存在 App 私有的 `Application Support/LocalTopicModel`（不进 iCloud 备份），
/// 采用 Hugging Face 缓存布局（`models--<org>--<repo>/snapshots/<commit>/`）。
/// 下载只在用户点「下载模型」时发生；下载完成后每次启动都直接从本地快照目录载入，
/// 不再依赖网络，也不依赖 Apple Intelligence。
enum LocalTopicModelSpec {

    static let modelID = "mlx-community/Qwen3-4B-4bit"
    static let revision = "main"
    static let displayName = "Qwen3-4B"
    static let displayNameWithPrecision = "Qwen3-4B（4bit）"
    /// 4bit 权重约 2.26 GB，加上分词器与配置，按 2.3 GB 提示用户。
    static let approximateSizeText = "约 2.3 GB"
    /// 输出上限：12 个话题的 JSON 草稿通常远小于此；留足余量避免截断触发重试。
    /// 汇总 + 一项一条的跟进清单（最多 15 条）完整输出约 1200–1500 token，留到 2048。
    static let maxOutputTokens = 2048
    static let directoryName = "LocalTopicModel"
    static let markerName = "installed.json"
    /// Qwen3 对话模板的结束标记（与 mlx-swift-lm 内置注册表一致）。
    static let extraEOSTokens: Set<String> = ["<|im_end|>"]
    /// 与 mlx-swift-lm 的 `modelDownloadPatterns` 一致：权重 + 配置/分词器。
    static let downloadPatterns = ["*.safetensors", "*.json", "*.jinja"]

    /// 话题整理草稿的 JSON Schema：与 `TopicDigestDraft` 解码结构一致。
    /// 约束解码只保证「结构合法」；话题证据/数字/摘要仍由 `TopicDigestValidator` 校验。
    static let draftJSONSchema = """
    {
      "type": "object",
      "properties": {
        "topics": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "title": {"type": "string"},
              "summary": {"type": "string"},
              "sentenceIDs": {"type": "array", "items": {"type": "string"}},
              "actionItems": {
                "type": "array",
                "items": {
                  "type": "object",
                  "properties": {
                    "text": {"type": "string"},
                    "evidenceSentenceIDs": {"type": "array", "items": {"type": "string"}},
                    "deadlineText": {"type": "string"}
                  },
                  "required": ["text", "evidenceSentenceIDs"]
                }
              }
            },
            "required": ["title", "summary", "sentenceIDs"]
          }
        },
        "ignoredSentenceIDs": {"type": "array", "items": {"type": "string"}}
      },
      "required": ["topics", "ignoredSentenceIDs"]
    }
    """

    struct Marker: Codable, Equatable {
        var modelID: String
        var revision: String
        var commitHash: String
        var installedAt: Date
    }

    /// App 私有缓存目录（`Application Support/LocalTopicModel`），并标为不参与 iCloud 备份。
    static func cacheDirectory() throws -> URL {
        let fm = FileManager.default
        let support = try fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let dir = support.appendingPathComponent(directoryName, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var url = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return dir
    }

    static func markerURL(in cacheDirectory: URL) -> URL {
        cacheDirectory.appendingPathComponent(markerName)
    }

    /// 本地快照目录：`<cache>/models--<org>--<repo>/snapshots/<commitHash>`。
    static func snapshotDirectory(in cacheDirectory: URL, commitHash: String) -> URL {
        let repoDir = "models--" + modelID.replacingOccurrences(of: "/", with: "--")
        return cacheDirectory
            .appendingPathComponent(repoDir, isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(commitHash, isDirectory: true)
    }

    /// 必需的模型文件是否都在快照目录里（HF 缓存里软链指向 blobs，fileExists 会跟随）。
    static func isSnapshotComplete(_ snapshotDirectory: URL) -> Bool {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool {
            fm.fileExists(atPath: snapshotDirectory.appendingPathComponent(name).path)
        }
        let hasWeights = exists("model.safetensors") || exists("model.safetensors.index.json")
        return hasWeights
            && exists("config.json")
            && exists("tokenizer.json")
            && exists("tokenizer_config.json")
    }

    /// 只有「清单存在 + 模型文件齐全」才算已安装；卸载/残缺文件都会回到未下载。
    static func readMarker(in cacheDirectory: URL) -> Marker? {
        guard let data = try? Data(contentsOf: markerURL(in: cacheDirectory)),
              let marker = try? JSONDecoder().decode(Marker.self, from: data),
              marker.modelID == modelID else { return nil }
        let snapshot = snapshotDirectory(in: cacheDirectory, commitHash: marker.commitHash)
        return isSnapshotComplete(snapshot) ? marker : nil
    }

    static func writeMarker(_ marker: Marker, in cacheDirectory: URL) throws {
        let data = try JSONEncoder().encode(marker)
        try data.write(to: markerURL(in: cacheDirectory), options: .atomic)
    }
}

enum LocalTopicModelError: Error, LocalizedError {
    case cacheDirectoryUnavailable
    case invalidRepository(String)
    case missingSnapshot
    case notLoaded

    var errorDescription: String? {
        switch self {
        case .cacheDirectoryUnavailable:
            return "无法创建本机模型缓存目录"
        case .invalidRepository(let id):
            return "模型仓库标识无效：\(id)"
        case .missingSnapshot:
            return "模型下载完成但本地文件不完整"
        case .notLoaded:
            return "模型尚未载入"
        }
    }
}

// MARK: - 本地快照加载与分词桥接

/// 从已经下载好的本地快照目录取模型（MLX 的 `resolve` 只认 `Downloader` 返回的目录）。
/// 载入阶段完全不访问网络。
private struct LocalSnapshotDownloader: MLXLMCommon.Downloader {

    let directory: URL

    func download(
        id: String,
        revision: String?,
        matching patterns: [String],
        useLatest: Bool,
        progressHandler: @Sendable @escaping (Progress) -> Void
    ) async throws -> URL {
        directory
    }
}

/// `swift-transformers` 分词器 → MLX `Tokenizer` 桥接（与 MLXHuggingFace 宏展开一致）。
private struct HuggingFaceTokenizerBridge: MLXLMCommon.Tokenizer {

    private let upstream: any Tokenizers.Tokenizer

    init(_ upstream: any Tokenizers.Tokenizer) {
        self.upstream = upstream
    }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? {
        upstream.convertTokenToId(token)
    }

    func convertIdToToken(_ id: Int) -> String? {
        upstream.convertIdToToken(id)
    }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(
                messages: messages,
                tools: tools,
                additionalContext: additionalContext
            )
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

private struct LocalHuggingFaceTokenizerLoader: MLXLMCommon.TokenizerLoader {

    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let upstream = try await Tokenizers.AutoTokenizer.from(modelFolder: directory)
        return HuggingFaceTokenizerBridge(upstream)
    }
}

// MARK: - 推理引擎

/// 载入阶段（读权重进度；下载进度由 Hugging Face 客户端单独上报）。
enum LocalTopicModelLoadStage: Sendable {
    case downloading(Double)
    case loading(Double)
}

/// 单个后台队列：同一时刻只跑一次生成，避免多天并行整理同时占用同一模型容器。
private actor TopicGenerationGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    func run<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await body()
    }
}

/// 生成中的请求计数（线程安全，供后台释放判断是否空闲）。
private final class GenerationActivity: @unchecked Sendable {    private let lock = NSLock()
    private var count = 0

    func begin() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func end() -> Int {
        lock.lock()
        count = max(0, count - 1)
        let value = count
        lock.unlock()
        return value
    }

    var active: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

/// MLX 缓冲池控制。
///
/// MLX 默认的复用缓存上限跟随设备内存，一次长生成就可能缓存数 GB 中间缓冲；
/// 在 iOS 上紧接着来第二个请求时会触发系统内存终止（signal 9）。
/// 这里把可复用缓存限制在 256MB，并在载入/生成结束后立刻清空缓存。
private enum LocalTopicModelMemory {
    private static let configureOnce: Void = {
        Memory.cacheLimit = 256 * 1024 * 1024
    }()

    static func configure() {
        _ = configureOnce
    }

    static func megabytes(_ bytes: Int) -> Int {
        bytes / (1024 * 1024)
    }
}

/// 约束解码（XGrammar）的一次性准备：词表提取 + 按 JSON Schema 编译。
/// 语法编译和 15 万词表的提取成本高；按 schema 字符串缓存编译结果（FIFO 淘汰），
/// 每次请求只新建一个 matcher（freshMatcher）。分段阶段每个窗口一个 schema（长度 = 句数），
/// 内容阶段共用一个固定 schema。
private final class LocalGuidedGrammar: @unchecked Sendable {

    static let shared = LocalGuidedGrammar()

    private let lock = NSLock()
    private var grammarTokenizer: GrammarTokenizer?
    private var vocabSizeValue = 0
    private var compiled: [String: GrammarConstraint] = [:]
    private var compiledOrder: [String] = []
    private let cacheCapacity = 6

    func makeMatcher(
        schema: String,
        hostTokenizer: any MLXLMCommon.Tokenizer
    ) throws -> (constraint: GrammarConstraint, vocabSize: Int) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = compiled[schema] {
            return (try existing.freshMatcher(), vocabSizeValue)
        }
        let tokenizer: GrammarTokenizer
        if let grammarTokenizer {
            tokenizer = grammarTokenizer
        } else {
            let vocab = TokenizerVocabExtractor.extractForGrammar(from: hostTokenizer)
            let created = try GrammarTokenizer(
                vocab: vocab.vocab,
                vocabType: vocab.vocabType,
                eosTokenId: Int32(hostTokenizer.eosTokenId ?? 0)
            )
            grammarTokenizer = created
            vocabSizeValue = created.vocabSize
            tokenizer = created
        }
        let constraint = try GrammarConstraint(
            tokenizer: tokenizer,
            jsonSchema: schema,
            fastForward: true,
            hostTokenizer: hostTokenizer
        )
        compiled[schema] = constraint
        compiledOrder.append(schema)
        if compiledOrder.count > cacheCapacity {
            let evicted = compiledOrder.removeFirst()
            compiled.removeValue(forKey: evicted)
        }
        return (try constraint.freshMatcher(), vocabSizeValue)
    }
}

/// MLX Qwen3-4B 的下载、加载与生成。所有重活都在 actor（非主线程）里完成。
actor LocalTopicModelEngine {

    private let gate = TopicGenerationGate()
    private let activity = GenerationActivity()
    private var container: ModelContainer?
    private var loadingTask: Task<ModelContainer, Error>?
    private var wantsUnload = false

    var isLoaded: Bool { container != nil }
    var isLoading: Bool { loadingTask != nil }

    // MARK: 下载

    /// 首次下载模型快照（权重 + 配置 + 分词器），返回下载完成的本地快照目录。
    /// 不载入权重；下载失败时已下载的块会留在 HF 缓存里，下次重试可复用。
    static func downloadSnapshot(
        cacheDirectory: URL,
        revision: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard let repoID = HuggingFace.Repo.ID(rawValue: LocalTopicModelSpec.modelID) else {
            throw LocalTopicModelError.invalidRepository(LocalTopicModelSpec.modelID)
        }
        let cache = HubCache(cacheDirectory: cacheDirectory)
        let client = HubClient(host: HubClient.defaultHost, cache: cache)
        let snapshot = try await client.downloadSnapshot(
            of: repoID,
            kind: .model,
            revision: revision,
            matching: LocalTopicModelSpec.downloadPatterns,
            progressHandler: { @MainActor report in
                progress(report.fractionCompleted)
            }
        )
        guard LocalTopicModelSpec.isSnapshotComplete(snapshot) else {
            throw LocalTopicModelError.missingSnapshot
        }
        return snapshot
    }

    // MARK: 载入

    /// 单飞载入：并发调用共享同一次读权重；已载入直接复用。
    func loadedContainer(
        snapshotDirectory: URL,
        progress: @escaping @Sendable (LocalTopicModelLoadStage) -> Void
    ) async throws -> ModelContainer {
        if let container { return container }
        if let loadingTask { return try await loadingTask.value }
        let task = Task {
            try await Self.load(snapshotDirectory: snapshotDirectory, progress: progress)
        }
        loadingTask = task
        do {
            let loaded = try await task.value
            loadingTask = nil
            container = loaded
            // 载入期间若已进入「本机重内存转写」独占（wantsUnload 被置位），载完立刻让出，
            // 由等待方（本机转写或下一次 ensureLoaded）重新载入；不把权重留在内存里两头挤。
            releaseIfIdle()
            return loaded
        } catch {
            loadingTask = nil
            throw error
        }
    }

    private static func load(
        snapshotDirectory: URL,
        progress: @escaping @Sendable (LocalTopicModelLoadStage) -> Void
    ) async throws -> ModelContainer {
        LocalTopicModelMemory.configure()
        Memory.clearCache()
        let configuration = ModelConfiguration(
            id: "local-qwen3-4b",
            defaultPrompt: "",
            extraEOSTokens: LocalTopicModelSpec.extraEOSTokens
        )
        let handlers = LoadProgressHandlers(
            weights: { report in
                progress(.loading(report.fractionCompleted))
            }
        )
        let container = try await LLMModelFactory.shared.loadContainer(
            from: LocalSnapshotDownloader(directory: snapshotDirectory),
            using: LocalHuggingFaceTokenizerLoader(),
            configuration: configuration,
            useLatest: false,
            progress: handlers
        )
        Memory.clearCache()
        let snapshot = Memory.snapshot()
        LinkLog.write("语义模型：载入内存 active=\(LocalTopicModelMemory.megabytes(snapshot.activeMemory))MB peak=\(LocalTopicModelMemory.megabytes(snapshot.peakMemory))MB cache=\(LocalTopicModelMemory.megabytes(snapshot.cacheMemory))MB")
        return container
    }

    // MARK: 生成

    /// 生成一次符合给定 JSON Schema 的原始文本（约束解码）。Qwen3 支持思考模式，这里显式关闭。
    func generate(system: String, user: String, schema: String) async throws -> String {
        guard let container else { throw LocalTopicModelError.notLoaded }
        let activity = self.activity
        return try await gate.run {
            activity.begin()
            defer {
                Memory.clearCache()
                let snapshot = Memory.snapshot()
                LinkLog.write("语义模型：生成后 active=\(LocalTopicModelMemory.megabytes(snapshot.activeMemory))MB peak=\(LocalTopicModelMemory.megabytes(snapshot.peakMemory))MB cache=\(LocalTopicModelMemory.megabytes(snapshot.cacheMemory))MB")
                if activity.end() == 0 {
                    Task { await self.releaseIfIdle() }
                }
            }
            return try await Self.respond(container: container, system: system, user: user, schema: schema)
        }
    }

    private static func respond(
        container: ModelContainer,
        system: String,
        user: String,
        schema: String
    ) async throws -> String {
        try await container.perform { context in
            let (constraint, vocabSize) = try LocalGuidedGrammar.shared.makeMatcher(
                schema: schema,
                hostTokenizer: context.tokenizer
            )
            let input = UserInput(
                chat: [
                    .system(system),
                    .user(user)
                ],
                additionalContext: ["enable_thinking": false]
            )
            let prepared = try await context.processor.prepare(input: input)
            var output = ""
            _ = try GuidedGenerationLoop.run(
                input: prepared,
                context: context,
                constraint: constraint,
                maxTokens: LocalTopicModelSpec.maxOutputTokens,
                vocabSize: vocabSize,
                emit: { delta in
                    output += delta
                    return true
                }
            )
            return output
        }
    }

    /// 退到后台时请求释放权重：等当前生成结束再释放，避免生成中途拆掉容器。
    func setWantsUnload(_ value: Bool) {
        wantsUnload = value
        releaseIfIdle()
    }

    /// 空闲时按需释放权重：只有当前没有生成、也没有载入任务在跑才丢容器。
    private func releaseIfIdle() {
        guard wantsUnload, activity.active == 0, loadingTask == nil else { return }
        guard container != nil else { return }
        container = nil
        // 同时清空 MLX 可复用缓冲池：只丢容器不清缓存时，池里仍可能留着 256MB 级中间缓冲，
        // 接着载入 WhisperKit 时这部分内存还没还给系统。
        Memory.clearCache()
    }

    /// 删除模型前调用：等加载任务收尾并丢掉内存里的容器。
    func unloadForRemoval() async {
        wantsUnload = true
        if let loadingTask {
            _ = try? await loadingTask.value
        }
        container = nil
    }
}

// MARK: - 主线程状态与对外客户端

/// 端侧 Qwen3-4B 的界面状态与生命周期（下载 / 载入 / 生成 / 删除）。
@MainActor
final class LocalTopicModelStore: ObservableObject {

    static let shared = LocalTopicModelStore()

    enum State: Equatable {
        case notDownloaded
        case downloading(progress: Double)
        case loading(progress: Double?)
        case ready
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .downloading, .loading: return true
            default: return false
            }
        }
    }

    @Published private(set) var state: State
    /// 模型权重是否完整落在本机（与内存里是否已载入无关）。
    private(set) var installed: Bool
    /// 已安装快照的目录名（下载完成时的 commit 哈希）。
    private(set) var commitHash: String?

    private let engine = LocalTopicModelEngine()
    private let cacheDirectory: URL?
    private var downloadTask: Task<Void, Never>?
    private var lastProgress: Double = -1

    // MARK: 与「本机重内存转写」的内存互斥

    /// 正在占用内存的本机转写层数（补转批次算一层，批次内每次 `LocalTranscriber.transcribe` 再各算一层）。
    private var transcriptionHold = 0
    /// 因本机转写而排队等待的生成请求。
    private var transcriptionWaiters: [CheckedContinuation<Void, Never>] = []
    /// 是否处于后台：后台时不解除「让出内存」，等回前台再按 hold 状态恢复。
    private var inBackground = false

    /// 同步登记一层「本机转写占用内存」：调用后新的整理请求会排队，直到配对 `endTranscriptionExclusive()`。
    func holdForTranscription() {
        transcriptionHold += 1
    }

    /// 等端侧语义模型把内存真正让出来（进行中的生成先结束，载入中的先载完再释放）。
    /// 调用前必须先 `holdForTranscription()`，保证让出后不会马上被新请求重新载入。
    func awaitSemanticMemoryReleased() async {
        let engine = self.engine
        await engine.setWantsUnload(true)
        while true {
            let loaded = await engine.isLoaded
            let loading = await engine.isLoading
            if !loaded, !loading { break }
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// 登记独占并等待语义模型让出：`LocalTranscriber.transcribe` 进入本机重内存引擎前调用。
    func beginTranscriptionExclusive() async {
        holdForTranscription()
        await awaitSemanticMemoryReleased()
    }

    /// 结束一层独占。最后一层结束时卸下 WhisperKit 权重、放行排队的整理请求。
    func endTranscriptionExclusive() {
        guard transcriptionHold > 0 else { return }
        transcriptionHold -= 1
        guard transcriptionHold == 0 else { return }
        // 转写全部结束：先把 WhisperKit 权重卸掉再放行语义模型，
        // 保证任何时刻内存里最多只有其中一个重模型（见 WhisperTranscription.unload 注释）。
        WhisperTranscription.unload()
        if !inBackground {
            let engine = self.engine
            Task.detached(priority: .utility) { await engine.setWantsUnload(false) }
        }
        releaseTranscriptionWaiters()
    }

    private func releaseTranscriptionWaiters() {
        let waiters = transcriptionWaiters
        transcriptionWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// 本机转写占用期间排队等待；取消时抛 `CancellationError`，不留在等待队列里。
    private func waitForTranscriptionIdle() async throws {
        while transcriptionHold > 0 {
            if Task.isCancelled { throw CancellationError() }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled {
                        continuation.resume()
                    } else {
                        transcriptionWaiters.append(continuation)
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    // 唤醒全部等待者：被取消的那个醒来后抛错退出，其余重新挂回队列。
                    self?.releaseTranscriptionWaiters()
                }
            }
        }
    }

    private init() {
        var installed = false
        var hash: String?
        var initialState: State = .notDownloaded
        do {
            let dir = try LocalTopicModelSpec.cacheDirectory()
            cacheDirectory = dir
            if let marker = LocalTopicModelSpec.readMarker(in: dir) {
                installed = true
                hash = marker.commitHash
                initialState = .ready
            }
        } catch {
            cacheDirectory = nil
            initialState = .failed(LocalTopicModelError.cacheDirectoryUnavailable.localizedDescription)
        }
        self.installed = installed
        self.commitHash = hash
        self.state = initialState
    }

    private var installedSnapshotDirectory: URL? {
        guard let cacheDirectory, let commitHash else { return nil }
        let snapshot = LocalTopicModelSpec.snapshotDirectory(in: cacheDirectory, commitHash: commitHash)
        return LocalTopicModelSpec.isSnapshotComplete(snapshot) ? snapshot : nil
    }

    // MARK: 下载与载入

    /// 开始下载并载入（设置页与话题页的「下载模型」按钮）。
    func downloadModel() {
        guard !installed, !state.isBusy, downloadTask == nil else { return }
        guard cacheDirectory != nil else {
            state = .failed(LocalTopicModelError.cacheDirectoryUnavailable.localizedDescription)
            return
        }
        state = .downloading(progress: 0)
        LinkLog.write("语义模型：开始下载 \(LocalTopicModelSpec.modelID)（\(LocalTopicModelSpec.approximateSizeText)）")
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.ensureLoaded()
            } catch {
                // ensureLoaded 已把失败原因写进 state；这里只记日志
                LinkLog.write("语义模型：下载/载入失败 \(DiagnosticLogParser.errorCode(error))")
            }
            self.downloadTask = nil
        }
    }

    /// 失败后重试：未安装就重新下载；已安装但载入/生成失败则重新载入。
    func retry() {
        guard !state.isBusy, downloadTask == nil else { return }
        guard installed else {
            downloadModel()
            return
        }
        lastProgress = -1
        state = .loading(progress: nil)
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.ensureLoaded()
            } catch {
                LinkLog.write("语义模型：重试载入失败 \(DiagnosticLogParser.errorCode(error))")
            }
            self.downloadTask = nil
        }
    }

    /// 删除本地模型权重（下载或载入中不提供）。
    func removeModel() {
        guard !state.isBusy, let cacheDirectory else { return }
        downloadTask?.cancel()
        downloadTask = nil
        let engine = self.engine
        Task { @MainActor [weak self] in
            await engine.unloadForRemoval()
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: cacheDirectory.path) {
                    let entries = try fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
                    for entry in entries {
                        try fm.removeItem(at: entry)
                    }
                }
                self?.installed = false
                self?.commitHash = nil
                self?.state = .notDownloaded
                self?.lastProgress = -1
                LinkLog.write("语义模型：已删除本地模型权重")
            } catch {
                self?.state = .failed("删除本地模型失败：\(error.localizedDescription)")
                LinkLog.write("语义模型：删除失败 \(DiagnosticLogParser.errorCode(error))")
            }
        }
    }

    /// 确保模型已载入内存；首次会先下载（若尚未安装），再从本地快照目录离线载入。
    private func ensureLoaded() async throws {
        guard let cacheDirectory else {
            let error = LocalTopicModelError.cacheDirectoryUnavailable
            state = .failed(error.localizedDescription)
            throw error
        }
        if await engine.isLoaded {
            if installed { state = .ready }
            return
        }
        do {
            let snapshot: URL
            if let installedSnapshotDirectory {
                // 已安装：离线路径，不访问网络
                snapshot = installedSnapshotDirectory
                lastProgress = -1
                state = .loading(progress: nil)
            } else {
                // 未安装或快照残缺：重新标记为未安装，走下载
                installed = false
                commitHash = nil
                lastProgress = -1
                state = .downloading(progress: 0)
                snapshot = try await LocalTopicModelEngine.downloadSnapshot(
                    cacheDirectory: cacheDirectory,
                    revision: LocalTopicModelSpec.revision
                ) { [weak self] fraction in
                    Task { @MainActor in self?.applyDownload(fraction) }
                }
                let hash = snapshot.lastPathComponent
                let marker = LocalTopicModelSpec.Marker(
                    modelID: LocalTopicModelSpec.modelID,
                    revision: LocalTopicModelSpec.revision,
                    commitHash: hash,
                    installedAt: Date()
                )
                // 清单写失败不致命：本次会话仍能载入使用，只是下次启动会重新校验/下载。
                try? LocalTopicModelSpec.writeMarker(marker, in: cacheDirectory)
                commitHash = hash
                installed = true
                lastProgress = -1
                state = .loading(progress: nil)
            }
            _ = try await engine.loadedContainer(snapshotDirectory: snapshot) { [weak self] stage in
                guard case .loading(let fraction) = stage else { return }
                Task { @MainActor in self?.applyLoading(fraction) }
            }
            lastProgress = -1
            state = .ready
            LinkLog.write("语义模型：就绪 \(LocalTopicModelSpec.modelID)@\(String(commitHash?.prefix(12) ?? "-"))")
        } catch {
            let message = Self.describe(error)
            state = .failed(message)
            throw error
        }
    }

    private func applyDownload(_ fraction: Double) {
        guard !installed else { return }
        let clamped = min(1, max(0, fraction))
        if clamped < 1, lastProgress >= 0, abs(clamped - lastProgress) < 0.002 { return }
        lastProgress = clamped
        state = .downloading(progress: clamped)
    }

    private func applyLoading(_ fraction: Double) {
        let clamped = min(1, max(0, fraction))
        if clamped < 1, lastProgress >= 0, abs(clamped - lastProgress) < 0.01 { return }
        lastProgress = clamped
        state = .loading(progress: clamped)
    }

    // MARK: 生成

    /// `TopicLanguageModel.complete` 的实现入口：保证已载入后生成原始文本。
    /// `schema` 为 nil 时使用旧版整篇草稿 schema（兼容单次草稿接口）；非 nil 时用传入 schema 约束解码。
    func complete(system: String, user: String, schema: String? = nil) async throws -> String {
        guard installed else {
            switch state {
            case .downloading(let progress):
                throw TopicModelUnavailableError.localModelDownloading(
                    Int((min(1, max(0, progress)) * 100).rounded())
                )
            case .failed(let reason):
                throw TopicModelUnavailableError.localModelFailed(reason)
            default:
                throw TopicModelUnavailableError.localModelNotDownloaded
            }
        }
        let started = Date()
        LinkLog.write("语义模型：请求开始（指令 \(system.count) 字，原话提示 \(user.count) 字）")
        do {
            var retries = 0
            while true {
                // 本机 Whisper 转写占用内存期间先排队：Qwen3-4B（约 2.2GB）与 Whisper large-v3
                // 同时驻留会触到系统 per-process 内存上限并被系统内存终止，两边必须串行用内存。
                try await waitForTranscriptionIdle()
                try await ensureLoaded()
                // 载入期间可能又开始了本机转写（hold 重新 > 0）：让出并重新排队。
                if transcriptionHold > 0 { continue }
                do {
                    let output = try await engine.generate(
                        system: system,
                        user: user,
                        schema: schema ?? LocalTopicModelSpec.draftJSONSchema
                    )
                    LinkLog.write("语义模型：请求完成 \(String(format: "%.1f", Date().timeIntervalSince(started)))s，输出 \(output.count) 字")
                    return output
                } catch LocalTopicModelError.notLoaded where retries < 2 {
                    // 载入完成到开始生成之间被转写独占让出了内存：重新排队再来一次。
                    retries += 1
                    LinkLog.write("语义模型：生成前模型已让出内存，重新排队（第 \(retries) 次）")
                }
            }
        } catch is CancellationError {
            LinkLog.write("语义模型：请求已取消")
            throw CancellationError()
        } catch let error as TopicModelUnavailableError {
            LinkLog.write("语义模型：请求失败 \(String(format: "%.1f", Date().timeIntervalSince(started)))s：\(error.message)")
            throw error
        } catch {
            let message = Self.describe(error)
            LinkLog.write("语义模型：请求失败 \(String(format: "%.1f", Date().timeIntervalSince(started)))s：\(message)")
            state = .failed(message)
            throw TopicModelUnavailableError.localModelFailed(message)
        }
    }

    // MARK: 前后台

    /// 退到后台时释放模型权重，避免长期占用 2GB+ 内存被系统回收；回到前台首次整理会重新载入。
    func handleDidEnterBackground() {
        inBackground = true
        guard installed else { return }
        let engine = self.engine
        Task.detached(priority: .utility) {
            await engine.setWantsUnload(true)
        }
    }

    func handleWillEnterForeground() {
        inBackground = false
        // 本机转写仍占着内存（hold > 0）时不解除让出，等转写结束由 endTranscriptionExclusive 恢复。
        guard transcriptionHold == 0 else { return }
        let engine = self.engine
        Task.detached(priority: .utility) {
            await engine.setWantsUnload(false)
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? LocalTopicModelError {
            return error.localizedDescription
        }
        if let error = error as? TopicModelUnavailableError {
            return error.message
        }
        let nsError = error as NSError
        if let url = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
            return "\(error.localizedDescription)（\(url.absoluteString)）"
        }
        return error.localizedDescription
    }
}

/// `TopicLanguageModel` 的 MLX Qwen3-4B 实现：只做「system + user + JSON Schema → 原始文本」。
struct LocalLLMTopicClient: TopicLanguageModel {

    var modelID: String { "mlx-qwen3-4b-4bit" }

    func complete(system: String, user: String) async throws -> String {
        try await LocalTopicModelStore.shared.complete(system: system, user: user, schema: nil)
    }

    func complete(system: String, user: String, jsonSchema: String?) async throws -> String {
        try await LocalTopicModelStore.shared.complete(system: system, user: user, schema: jsonSchema)
    }
}

// MARK: - DEBUG 验收钩子

#if DEBUG
extension LocalTopicModelStore {

    /// 验收用：启动参数 `-smokeTopicModel` 时，确保模型在本地（没有就下载），
    /// 再用样例原话跑一次真实的话题整理，把结果写到 Documents/topic-model-smoke.txt。
    func runSmokeIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-smokeTopicModel") else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let output = documents.appendingPathComponent("topic-model-smoke.txt")
        func write(_ text: String) {
            try? text.write(to: output, atomically: true, encoding: .utf8)
        }
        write("STARTING\n")
        LinkLog.write("语义模型验收：开始")
        if !installed {
            await downloadForSmoke()
        }
        guard installed else {
            let reason: String
            if case .failed(let message) = state {
                reason = message
            } else {
                reason = "模型未安装（state=\(state)）"
            }
            write("ERROR: \(reason)\n")
            LinkLog.write("语义模型验收失败：\(reason)")
            return
        }
        let client = LocalLLMTopicClient()
        let sentences = Self.smokeSentences()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        do {
            // 先单独取一次原始输出，便于核对模型实际生成的 JSON（与正式整理同提示词）。
            let rawStarted = Date()
            let userPrompt = TopicDigestPrompt.userPrompt(
                sentences: sentences,
                calendar: calendar,
                completenessNotes: [],
                feedback: nil,
                extraInstructions: nil
            )
            let raw = try await client.complete(
                system: TopicDigestPrompt.systemInstructions,
                user: userPrompt
            )
            let rawElapsed = Date().timeIntervalSince(rawStarted)
            let rawSection = "RAW(\(String(format: "%.1f", rawElapsed))s):\n\(raw)\n\n"

            let started = Date()
            do {
                let digest = try await TopicDigestService.organize(
                    sentences: sentences,
                    model: client,
                    calendar: calendar
                )
                let elapsed = Date().timeIntervalSince(started)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let json = (try? encoder.encode(digest)).flatMap { String(data: $0, encoding: .utf8) } ?? "(encode failed)"
                let report = "OK model=\(digest.modelID) elapsed=\(String(format: "%.1f", elapsed))s topics=\(digest.topics.count)\n"
                    + rawSection + json
                write(report)
                LinkLog.write("语义模型验收完成：话题=\(digest.topics.count) 用时 \(String(format: "%.1f", elapsed))s")
            } catch {
                write("ERROR: \(error)\n\n" + rawSection)
                LinkLog.write("语义模型验收失败：\(error)")
            }
        } catch {
            write("ERROR: \(error)\n")
            LinkLog.write("语义模型验收失败：\(error)")
        }
    }

    /// 下载并等待本次载入完成（不依赖界面按钮）。
    private func downloadForSmoke() async {
        guard cacheDirectory != nil else {
            state = .failed(LocalTopicModelError.cacheDirectoryUnavailable.localizedDescription)
            return
        }
        do {
            try await ensureLoaded()
        } catch {
            if case .failed = state {} else {
                state = .failed(Self.describe(error))
            }
        }
    }

    /// 一段包含「明确承诺 / 对方的话 / 无事项寒暄」的样例，用来验证话题分组、待办证据与 JSON 解析。
    private static func smokeSentences() -> [TranscriptSentence] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 0)) ?? Date()
        let rows: [(Speaker, String)] = [
            (.me, "我明天下午三点跟设计组过一下新版本的图标方案。"),
            (.other(name: "小王"), "好，那我先把动效稿整理一版发你。"),
            (.me, "我周五之前把测试机的系统升级到最新版本。"),
            (.other(name: "小王"), "测试机升级的事我来弄吧，周四下班前搞定。"),
            (.me, "今晚吃饭不用等我了，我可能要加班到很晚。"),
            (.other(name: "小王"), "收到，那你记得吃饭。")
        ]
        return rows.enumerated().map { index, row in
            let start = base.addingTimeInterval(Double(index) * 8)
            return TranscriptSentence(
                id: "smoke-\(index + 1)",
                audioSegmentID: "smoke-seg",
                audioOffset: Double(index) * 8,
                audioDuration: 5,
                text: row.1,
                wallTime: start,
                wallEndTime: start.addingTimeInterval(5),
                isEndTimeEstimated: false,
                isTimeEstimated: false,
                speaker: row.0,
                timeZoneID: "Asia/Shanghai"
            )
        }
    }
}
#endif
