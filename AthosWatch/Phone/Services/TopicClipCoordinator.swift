import Combine
import Foundation

/// 话题语音切片协调器：同一时间只跑一个导出，按需生成整段话题语音，整理完成后后台串行预热。
///
/// - 分享/试听/保存前必须调用 `verifyReady` 重新读取最新话题、转写版本、录音来源与缓存清单，
///   任一变化都会把旧切片置为失效并提示重新生成（review R01）。
/// - 严格计划失败时不会自动降级：必须由 `confirmPartial` 在展示缺失统计后经用户明确确认，
///   才能以部分模式导出；后台预热永不降级（review R02）。
/// - 预热按日期与来源签名排队，完成一条继续下一条；切换日期只影响展示，不主动删除其他日期的有效缓存（review R08）。
@MainActor
final class TopicClipCoordinator: ObservableObject {

    static let shared = TopicClipCoordinator()

    /// 部分导出确认所需的统计信息：总句数、可用句数、缺失句数、缺失原因与预计时长。
    struct PartialConfirmation: Equatable {
        let totalSentences: Int
        let availableSentences: Int
        let missingSentences: Int
        let missingReasons: String
        let estimatedDuration: Double

        var summaryText: String {
            "共 \(totalSentences) 句 · 可用 \(availableSentences) 句 · 缺失 \(missingSentences) 句"
        }

        var reasonText: String {
            "缺失原因：\(missingReasons)"
        }
    }

    enum ClipState: Equatable {
        case idle
        case preparing
        case ready(url: URL, fromCache: Bool, isPartial: Bool)
        /// 严格计划不可导出：等待用户明确确认「仅生成可用片段」。
        case needsConfirmation(PartialConfirmation)
        case failed(message: String)
    }

    /// 后台预热所需的最小可用磁盘空间。
    static let prewarmFreeDiskThreshold: Int64 = 500 * 1024 * 1024

    @Published private(set) var states: [String: ClipState] = [:]
    @Published private(set) var activeKey: String?

    private let exporter: AudioClipExporter
    private let cache: TopicClipCache
    private var currentTask: Task<Void, Never>?
    private var currentIsPrewarm = false
    private var generation = 0
    /// 每个 `.ready` 状态对应的完整来源签名（verifyReady 据此判断来源是否仍一致）。
    private var readySignatures: [String: String] = [:]
    /// 进入 `.needsConfirmation` 时的来源签名，确认时要求仍一致。
    private var pendingConfirmations: [String: String] = [:]
    private var prewarmQueue: [PrewarmJob] = []
    private var currentPrewarmJob: PrewarmJob?

    private struct PrewarmJob: Equatable {
        let clipKey: String
        let day: Date
        let dayKey: String
        let topicID: String
        let signature: String
    }

    private struct PartialConfirmationNeeded: Error {
        let confirmation: PartialConfirmation
        let signature: String
    }

    init(exporter: AudioClipExporter? = nil, cache: TopicClipCache? = nil) {
        self.exporter = exporter ?? AudioClipExporter()
        self.cache = cache ?? TopicClipCache.shared
    }

    // MARK: - 键与查询

    static func key(dayKey: String, topicID: String) -> String {
        "\(dayKey)|\(topicID)"
    }

    func key(day: Date, topicID: String) -> String {
        Self.key(dayKey: TopicClipRules.dayKey(for: day), topicID: topicID)
    }

    func state(day: Date, topic: TopicDisplayItem) -> ClipState {
        state(dayKey: TopicClipRules.dayKey(for: day), topic: topic)
    }

    func state(dayKey: String, topic: TopicDisplayItem) -> ClipState {
        states[Self.key(dayKey: dayKey, topicID: topic.id)] ?? .idle
    }

    /// 同步查询可用缓存（用于点击分享时判断是否可立即分享）；缓存读取本身校验清单、大小与摘要。
    func cachedURL(dayKey: String, topic: TopicDisplayItem) -> URL? {
        let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
        return cache.cachedClip(dayKey: dayKey, topic: topic, sources: catalog.sources)?.url
    }

    // MARK: - 生成

    /// 请求生成话题语音：优先使用长期缓存，否则导出并写入缓存。
    func prepare(day: Date, dayKey: String, topic: TopicDisplayItem, force: Bool = false) {
        let clipKey = Self.key(dayKey: dayKey, topicID: topic.id)
        if !force {
            switch states[clipKey] {
            case .preparing, .needsConfirmation:
                return
            case .ready(let url, _, _) where FileManager.default.fileExists(atPath: url.path):
                return
            default:
                break
            }
            let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
            if let cached = cache.cachedClip(dayKey: dayKey, topic: topic, sources: catalog.sources) {
                states[clipKey] = .ready(url: cached.url, fromCache: true, isPartial: false)
                readySignatures[clipKey] = TopicClipRules.topicSignature(
                    dayKey: dayKey, topic: topic, sources: catalog.sources
                )
                pendingConfirmations.removeValue(forKey: clipKey)
                return
            }
        }
        startTask(clipKey: clipKey, day: day, dayKey: dayKey, topicID: topic.id,
                  force: force, isPrewarm: false, allowPartial: false)
    }

    /// 用户在看到缺失统计后明确确认「仅生成可用片段」；确认只对当时那份来源有效。
    func confirmPartial(day: Date, dayKey: String, topicID: String) {
        let clipKey = Self.key(dayKey: dayKey, topicID: topicID)
        guard case .needsConfirmation = states[clipKey] ?? .idle,
              let topic = currentTopic(day: day, topicID: topicID) else { return }
        let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
        let signature = TopicClipRules.topicSignature(dayKey: dayKey, topic: topic, sources: catalog.sources)
        guard pendingConfirmations[clipKey] == signature else {
            pendingConfirmations.removeValue(forKey: clipKey)
            states[clipKey] = .failed(message: "话题内容或原始录音已变化，请重新生成话题语音。")
            return
        }
        startTask(clipKey: clipKey, day: day, dayKey: dayKey, topicID: topicID,
                  force: true, isPrewarm: false, allowPartial: true)
    }

    /// 用户放弃部分导出：回到未生成状态，不产生任何文件。
    func declinePartial(dayKey: String, topicID: String) {
        let clipKey = Self.key(dayKey: dayKey, topicID: topicID)
        if case .needsConfirmation = states[clipKey] ?? .idle {
            states[clipKey] = .idle
            pendingConfirmations.removeValue(forKey: clipKey)
        }
    }

    // MARK: - 分享前来源复核（R01）

    /// 试听/分享/保存前统一复核：重新读取最新话题、转写版本、录音来源与缓存清单/文件摘要。
    /// 通过则返回当前可用的本地文件；来源变化、话题失效或缓存损坏时把状态置为 `.failed` 并返回 nil。
    @discardableResult
    func verifyReady(day: Date, dayKey: String, topicID: String) -> URL? {
        let clipKey = Self.key(dayKey: dayKey, topicID: topicID)
        guard case .ready(let url, _, let isPartial) = states[clipKey] ?? .idle else {
            return nil
        }
        guard let topic = currentTopic(day: day, topicID: topicID) else {
            return invalidateReady(clipKey, "这个话题已不存在或正在重新整理，旧语音已失效，请重新生成。")
        }
        let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
        let currentSignature = TopicClipRules.topicSignature(
            dayKey: dayKey, topic: topic, sources: catalog.sources
        )
        guard readySignatures[clipKey] == currentSignature else {
            return invalidateReady(clipKey, "话题内容或原始录音已更新，旧语音已失效，请重新生成。")
        }
        if isPartial {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return invalidateReady(clipKey, "部分语音片段已不存在，请重新生成。")
            }
            return url
        }
        // 完整切片无论来自缓存还是刚生成，都统一按缓存清单（来源身份、大小、内容摘要）复核。
        guard let cached = cache.cachedClip(dayKey: dayKey, topic: topic, sources: catalog.sources),
              FileManager.default.fileExists(atPath: cached.url.path) else {
            return invalidateReady(clipKey, "话题语音缓存已失效，请重新生成。")
        }
        if cached.url.path != url.path {
            states[clipKey] = .ready(url: cached.url, fromCache: true, isPartial: false)
        }
        return cached.url
    }

    private func invalidateReady(_ clipKey: String, _ message: String) -> URL? {
        readySignatures.removeValue(forKey: clipKey)
        pendingConfirmations.removeValue(forKey: clipKey)
        states[clipKey] = .failed(message: message)
        return nil
    }

    // MARK: - 后台预热队列（R08）

    /// 整理完成后后台预热：按日期与来源签名排队，串行生成尚未缓存的话题；
    /// 严格计划不可导出的话题直接跳过（不自动降级为部分导出），空间不足时停止排队。
    func prewarm(day: Date, dayKey: String, topics: [TopicDisplayItem]) {
        guard !TopicStore.shared.isDemoMode || TopicStore.shared.allowsIsolatedDemoWrites else { return }
        guard Self.freeDiskBytes() >= Self.prewarmFreeDiskThreshold else { return }
        let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
        var added = false
        for topic in topics where !topic.sentences.isEmpty {
            let clipKey = Self.key(dayKey: dayKey, topicID: topic.id)
            if case .ready = states[clipKey] { continue }
            if case .preparing = states[clipKey] { continue }
            if cache.cachedClip(dayKey: dayKey, topic: topic, sources: catalog.sources) != nil {
                states[clipKey] = .ready(
                    url: cache.audioURL(forKey: TopicClipRules.cacheKey(
                        dayKey: dayKey, topic: topic, sources: catalog.sources
                    )),
                    fromCache: true, isPartial: false
                )
                readySignatures[clipKey] = TopicClipRules.topicSignature(
                    dayKey: dayKey, topic: topic, sources: catalog.sources
                )
                continue
            }
            // 预热只处理可严格完整导出的切片：部分导出必须由用户明确确认，不得后台自动降级。
            let strict = AudioClipPlanner.makePlan(
                sentences: topic.sentences, sources: catalog.sources, allowPartial: false
            )
            guard strict.isExportable else { continue }
            let signature = TopicClipRules.topicSignature(
                dayKey: dayKey, topic: topic, sources: catalog.sources
            )
            let job = PrewarmJob(
                clipKey: clipKey, day: day, dayKey: dayKey, topicID: topic.id, signature: signature
            )
            if prewarmQueue.contains(where: { $0.clipKey == clipKey && $0.signature == signature }) {
                continue
            }
            // 同键旧签名的排队任务已过时，直接替换。
            prewarmQueue.removeAll { $0.clipKey == clipKey }
            prewarmQueue.append(job)
            added = true
        }
        if added { startNextPrewarmIfNeeded() }
    }

    private func startNextPrewarmIfNeeded() {
        guard currentTask == nil else { return }
        guard Self.freeDiskBytes() >= Self.prewarmFreeDiskThreshold else {
            prewarmQueue.removeAll()
            return
        }
        while !prewarmQueue.isEmpty {
            let job = prewarmQueue.removeFirst()
            switch states[job.clipKey] ?? .idle {
            case .ready, .preparing, .needsConfirmation:
                continue
            default:
                break
            }
            guard let topic = currentTopic(day: job.day, topicID: job.topicID) else { continue }
            let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
            let signature = TopicClipRules.topicSignature(
                dayKey: job.dayKey, topic: topic, sources: catalog.sources
            )
            guard signature == job.signature else { continue }
            if let cached = cache.cachedClip(dayKey: job.dayKey, topic: topic, sources: catalog.sources) {
                states[job.clipKey] = .ready(url: cached.url, fromCache: true, isPartial: false)
                readySignatures[job.clipKey] = signature
                continue
            }
            let strict = AudioClipPlanner.makePlan(
                sentences: topic.sentences, sources: catalog.sources, allowPartial: false
            )
            guard strict.isExportable else { continue }
            currentPrewarmJob = job
            startTask(clipKey: job.clipKey, day: job.day, dayKey: job.dayKey, topicID: job.topicID,
                      force: false, isPrewarm: true, allowPartial: false)
            return
        }
    }

    // MARK: - 任务执行

    private func startTask(
        clipKey: String,
        day: Date,
        dayKey: String,
        topicID: String,
        force: Bool,
        isPrewarm: Bool,
        allowPartial: Bool
    ) {
        // 单任务：新的用户请求会取消上一个任务（包括后台预热）；被用户打断的预热任务保留在队首。
        if currentTask != nil {
            if let interrupted = currentPrewarmJob, !isPrewarm,
               !prewarmQueue.contains(where: { $0 == interrupted }) {
                prewarmQueue.insert(interrupted, at: 0)
            }
            if let previous = activeKey, previous != clipKey {
                states[previous] = .idle
            }
            exporter.cancel()
            currentTask?.cancel()
        }
        generation += 1
        let myGeneration = generation
        states[clipKey] = .preparing
        // 用户明确确认的部分导出保留确认签名，直到导出完成或失败。
        if !(allowPartial && !isPrewarm) {
            pendingConfirmations.removeValue(forKey: clipKey)
        }
        readySignatures.removeValue(forKey: clipKey)
        activeKey = clipKey
        currentIsPrewarm = isPrewarm
        if !isPrewarm { currentPrewarmJob = nil }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == myGeneration {
                    self.currentTask = nil
                    self.activeKey = nil
                    self.currentIsPrewarm = false
                    self.currentPrewarmJob = nil
                    self.startNextPrewarmIfNeeded()
                }
            }
            do {
                let outcome = try await self.run(
                    clipKey: clipKey, day: day, dayKey: dayKey,
                    topicID: topicID, force: force, allowPartial: allowPartial,
                    myGeneration: myGeneration
                )
                guard self.generation == myGeneration, !Task.isCancelled else { return }
                self.states[clipKey] = .ready(
                    url: outcome.url, fromCache: outcome.fromCache, isPartial: outcome.isPartial
                )
                self.readySignatures[clipKey] = outcome.signature
                self.pendingConfirmations.removeValue(forKey: clipKey)
            } catch is CancellationError {
                if self.generation == myGeneration {
                    self.states[clipKey] = .idle
                }
            } catch let error as AudioClipExporter.ExportError where error == .cancelled {
                if self.generation == myGeneration {
                    self.states[clipKey] = .idle
                }
            } catch let need as PartialConfirmationNeeded {
                guard self.generation == myGeneration else { return }
                if isPrewarm {
                    // 预热不进入待确认：保持未生成，等用户主动打开分享面板再决定。
                    self.states[clipKey] = .idle
                } else {
                    self.pendingConfirmations[clipKey] = need.signature
                    self.states[clipKey] = .needsConfirmation(need.confirmation)
                }
            } catch {
                if self.generation == myGeneration {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? error.localizedDescription
                    self.states[clipKey] = .failed(message: message)
                    self.readySignatures.removeValue(forKey: clipKey)
                    self.pendingConfirmations.removeValue(forKey: clipKey)
                    LinkLog.write("手机：话题语音切片生成失败 → \(message)")
                }
            }
        }
        currentTask = task
    }

    private struct Outcome {
        let url: URL
        let fromCache: Bool
        let isPartial: Bool
        let signature: String
    }

    private func run(
        clipKey: String,
        day: Date,
        dayKey: String,
        topicID: String,
        force: Bool,
        allowPartial: Bool,
        myGeneration: Int
    ) async throws -> Outcome {
        guard !TopicStore.shared.isDemoMode || TopicStore.shared.allowsIsolatedDemoWrites else {
            throw ClipError.message("演示数据没有独立录音文件，不能生成话题语音。")
        }
        guard let topic = currentTopic(day: day, topicID: topicID) else {
            throw ClipError.message("这个话题已不存在或正在重新整理，暂时无法生成语音。")
        }
        let catalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
        let signature = TopicClipRules.topicSignature(
            dayKey: dayKey, topic: topic, sources: catalog.sources
        )
        let cacheKey = TopicClipRules.cacheKey(dayKey: dayKey, topic: topic, sources: catalog.sources)

        if !force, let cached = cache.cachedClip(dayKey: dayKey, topic: topic, sources: catalog.sources) {
            return Outcome(url: cached.url, fromCache: true, isPartial: false, signature: signature)
        }
        try Task.checkCancellation()

        let strict = AudioClipPlanner.makePlan(
            sentences: topic.sentences, sources: catalog.sources, allowPartial: false
        )
        let plan: AudioClipPlan
        let cacheable: Bool
        if strict.isExportable {
            plan = strict
            cacheable = true
        } else {
            let partial = AudioClipPlanner.makePlan(
                sentences: topic.sentences, sources: catalog.sources, allowPartial: true
            )
            guard allowPartial else {
                // 严格计划失败：不自动降级，返回缺失统计等待用户明确确认。
                var reasons: [String] = []
                for issue in strict.issues where !reasons.contains(issue.message) {
                    reasons.append(issue.message)
                }
                let confirmation = PartialConfirmation(
                    totalSentences: topic.sentences.count,
                    availableSentences: partial.includedCount,
                    missingSentences: max(0, topic.sentences.count - partial.includedCount),
                    missingReasons: reasons.isEmpty
                        ? "部分原话缺少可验证的录音来源"
                        : reasons.prefix(3).joined(separator: "；"),
                    estimatedDuration: partial.estimatedDuration
                )
                throw PartialConfirmationNeeded(confirmation: confirmation, signature: signature)
            }
            guard partial.isExportable else {
                let message = strict.issues.first?.message ?? "这个话题没有可分享的语音。"
                throw ClipError.message(message)
            }
            plan = partial
            cacheable = false
        }
        try Task.checkCancellation()

        let result = try await exporter.export(
            plan: plan,
            fileName: AudioClipPlanner.defaultFileName(startedAt: topic.startAt),
            sourceURLs: catalog.urls,
            sources: catalog.sources,
            latestSources: {
                let latest = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
                return (latest.sources, latest.urls)
            }
        )
        try Task.checkCancellation()

        // 导出完成后再次读取最新话题与最新录音库：任一来源变化都必须丢弃本次结果。
        guard let latestTopic = currentTopic(day: day, topicID: topicID) else {
            ShareFileStore.remove(result.url.deletingLastPathComponent())
            throw ClipError.message("这个话题在导出期间已更新，请重新生成话题语音。")
        }
        let latestCatalog = AudioClipExporter.catalog(items: AudioLibrary.shared.items)
        let latestSignature = TopicClipRules.topicSignature(
            dayKey: dayKey, topic: latestTopic, sources: latestCatalog.sources
        )
        guard latestSignature == signature,
              latestTopic.sentences.map(\.id) == topic.sentences.map(\.id) else {
            ShareFileStore.remove(result.url.deletingLastPathComponent())
            throw ClipError.message("话题内容或原始录音在导出期间有更新，请重新生成话题语音。")
        }

        guard cacheable else {
            // 部分导出：确认必须仍对应当前来源。
            guard allowPartial, pendingConfirmations[clipKey] == signature else {
                ShareFileStore.remove(result.url.deletingLastPathComponent())
                throw ClipError.message("部分导出确认已失效，请重新生成话题语音。")
            }
            return Outcome(url: result.url, fromCache: false, isPartial: true, signature: latestSignature)
        }

        let bytes = (try? FileManager.default.attributesOfItem(atPath: result.url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard let outputDigest = TopicClipRules.sha256Hex(ofFileAt: result.url) else {
            ShareFileStore.remove(result.url.deletingLastPathComponent())
            throw ClipError.message("生成的语音片段无法读取，请重试。")
        }
        let manifest = TopicClipManifest(
            cacheKey: cacheKey,
            topicID: latestTopic.id,
            dayKey: dayKey,
            duration: result.plan.estimatedDuration,
            bytes: bytes,
            outputDigest: outputDigest,
            sources: TopicClipRules.sourceIdentities(
                sentences: latestTopic.sentences, sources: latestCatalog.sources
            ),
            sentenceIDs: latestTopic.sentences.map(\.id)
        )
        guard TopicClipRules.manifestMatchesCurrentSources(
            manifest, sentences: latestTopic.sentences, sources: latestCatalog.sources
        ) else {
            ShareFileStore.remove(result.url.deletingLastPathComponent())
            throw ClipError.message("话题语音的来源校验未通过，请重新生成。")
        }

        cache.setProtected(cacheKey, true)
        defer { cache.setProtected(cacheKey, false) }
        do {
            let stored = try cache.storeClip(from: result.url, manifest: manifest)
            ShareFileStore.remove(result.url.deletingLastPathComponent())
            return Outcome(url: stored, fromCache: false, isPartial: false, signature: latestSignature)
        } catch {
            ShareFileStore.remove(result.url.deletingLastPathComponent())
            throw error
        }
    }

    private func currentTopic(day: Date, topicID: String) -> TopicDisplayItem? {
        guard let snapshot = TopicStore.shared.snapshot(for: day), !snapshot.isStale,
              TopicStore.shared.status(for: day) != .organizing else { return nil }
        return snapshot.topics.first(where: { $0.id == topicID })
    }

    // MARK: - 取消与失效

    func cancel(dayKey: String, topicID: String) {
        let clipKey = Self.key(dayKey: dayKey, topicID: topicID)
        prewarmQueue.removeAll { $0.clipKey == clipKey }
        pendingConfirmations.removeValue(forKey: clipKey)
        readySignatures.removeValue(forKey: clipKey)
        guard activeKey == clipKey else {
            if states[clipKey] == .preparing { states[clipKey] = .idle }
            return
        }
        generation += 1
        exporter.cancel()
        currentTask?.cancel()
        currentTask = nil
        activeKey = nil
        currentIsPrewarm = false
        currentPrewarmJob = nil
        states[clipKey] = .idle
        startNextPrewarmIfNeeded()
    }

    func cancelAll() {
        generation += 1
        exporter.cancel()
        currentTask?.cancel()
        currentTask = nil
        if let key = activeKey { states[key] = .idle }
        activeKey = nil
        currentIsPrewarm = false
        currentPrewarmJob = nil
        prewarmQueue.removeAll()
    }

    /// 某天转写或录音有变化：清掉该天全部切片状态与缓存。
    func invalidate(day: Date) {
        let dayKey = TopicClipRules.dayKey(for: day)
        invalidate(dayKey: dayKey)
    }

    func invalidate(dayKey: String) {
        prewarmQueue.removeAll { $0.dayKey == dayKey }
        if let activeKey, activeKey.hasPrefix(dayKey + "|") {
            generation += 1
            exporter.cancel()
            currentTask?.cancel()
            currentTask = nil
            self.activeKey = nil
            currentIsPrewarm = false
            currentPrewarmJob = nil
        }
        cache.invalidate(dayKey: dayKey)
        for key in states.keys where key.hasPrefix(dayKey + "|") {
            states[key] = .idle
            readySignatures.removeValue(forKey: key)
            pendingConfirmations.removeValue(forKey: key)
        }
        // 只影响这一天的状态，其他日期仍在排队的预热继续串行执行。
        startNextPrewarmIfNeeded()
    }

    func invalidateAll() {
        cancelAll()
        cache.invalidateAll()
        states = [:]
        readySignatures.removeAll()
        pendingConfirmations.removeAll()
    }

    // MARK: - 磁盘空间

    static func freeDiskBytes() -> Int64 {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

enum ClipError: LocalizedError, Equatable {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}
