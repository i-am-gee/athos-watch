import Combine
import Foundation
import SwiftUI
import UIKit

/// 每日漫画成图缓存：`Library/Caches/DailyComics/v1/<dayKey>/<fingerprint>.jpg`。
/// 缓存只是渲染产物，可随时由输入重建；丢失/删除不影响录音与用户编辑。
enum ComicCache {

    static var root: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches
            .appendingPathComponent("DailyComics", isDirectory: true)
            .appendingPathComponent("v1", isDirectory: true)
    }

    static func directory(forDayKey dayKey: String) -> URL {
        root.appendingPathComponent(dayKey, isDirectory: true)
    }

    static func imageURL(dayKey: String, fingerprint: String) -> URL {
        directory(forDayKey: dayKey).appendingPathComponent("\(fingerprint).jpg")
    }

    static func thumbnailURL(dayKey: String, fingerprint: String) -> URL {
        directory(forDayKey: dayKey).appendingPathComponent("\(fingerprint)-thumb.jpg")
    }

    /// 后台编码用的独立临时目录（review R2-06）：编码写临时文件，校验通过后才替换正式缓存。
    static func makeStagingDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AthosComicStaging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 将后台写好的临时图提交为正式缓存（原子写 + 清理同目录旧指纹）。
    static func commitStaged(
        dayKey: String,
        fingerprint: String,
        stagedFull: URL,
        stagedThumb: URL
    ) throws {
        let full = try Data(contentsOf: stagedFull)
        let thumb = try Data(contentsOf: stagedThumb)
        let directory = directory(forDayKey: dayKey)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try full.write(to: imageURL(dayKey: dayKey, fingerprint: fingerprint), options: .atomic)
        try thumb.write(to: thumbnailURL(dayKey: dayKey, fingerprint: fingerprint), options: .atomic)
        removeOtherImages(dayKey: dayKey, keeping: fingerprint)
    }

    /// 只移除指定指纹的正式缓存（不触碰其他代任务）。
    static func removeImages(dayKey: String, fingerprint: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: imageURL(dayKey: dayKey, fingerprint: fingerprint))
        try? fm.removeItem(at: thumbnailURL(dayKey: dayKey, fingerprint: fingerprint))
    }

    static func store(dayKey: String, fingerprint: String, full: Data, thumbnail: Data) throws {
        let directory = directory(forDayKey: dayKey)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try full.write(to: imageURL(dayKey: dayKey, fingerprint: fingerprint), options: .atomic)
        try thumbnail.write(to: thumbnailURL(dayKey: dayKey, fingerprint: fingerprint), options: .atomic)
        removeOtherImages(dayKey: dayKey, keeping: fingerprint)
    }

    /// 标记最近访问时间（LRU 淘汰依据，review F17）
    static func touch(dayKey: String, fingerprint: String) {
        let now = Date()
        for url in [imageURL(dayKey: dayKey, fingerprint: fingerprint),
                    thumbnailURL(dayKey: dayKey, fingerprint: fingerprint)] {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
    }

    /// 同一输入指纹不需要同时保留多份：重转写/编辑待办后旧成图立即删除。
    static func removeOtherImages(dayKey: String, keeping fingerprint: String) {
        let directory = directory(forDayKey: dayKey)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for file in files {
            let name = file.lastPathComponent
            guard name.hasSuffix(".jpg") else { continue }
            if !name.hasPrefix("\(fingerprint).jpg") && !name.hasPrefix("\(fingerprint)-thumb.jpg") {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    static func thumbnail(from image: UIImage, width: CGFloat = 270) -> UIImage {
        let ratio = width / max(1, image.size.width)
        let size = CGSize(width: width, height: max(1, (image.size.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 按 100MB 预算淘汰最久未修改的缓存文件（不淘汰 keeping 中的 key），返回被删除的相对 key。
    @discardableResult
    static func enforceBudget(
        budgetBytes: Int = ComicCachePolicy.defaultBudgetBytes,
        keeping: Set<String> = [],
        now: Date = Date()
    ) -> [String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var entries: [ComicCacheEntry] = []
        var urlByKey: [String: URL] = [:]
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "jpg" else { continue }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? 0
            let modified = values?.contentModificationDate ?? .distantPast
            let key = url.path.replacingOccurrences(of: root.path + "/", with: "")
            entries.append(ComicCacheEntry(key: key, bytes: size, modifiedAt: modified))
            urlByKey[key] = url
        }
        let evicted = ComicCachePolicy.evictions(entries: entries, budgetBytes: budgetBytes, keeping: keeping)
        for key in evicted {
            if let url = urlByKey[key] { try? fm.removeItem(at: url) }
        }
        return evicted
    }
}

struct ComicRenderResult: Equatable {
    let comic: DailyComic
    let imageURL: URL
    let thumbnailURL: URL
    let fromCache: Bool
}

/// 每日漫画服务：汇总当天有效输入（话题快照 + 真实原话 + 用户待办修改）、
/// 用确定性规划器生成分镜、在需要时用 SwiftUI `ImageRenderer` 渲染并缓存。
/// 不调用模型推理，不增加生成式绘画 API。
///
/// 并发与失效（review R2-06/R2-07）：
/// - 每个日期有生成代数；失效/删除会推进代数并取消正在运行的任务；
/// - 后台编码写入独立临时目录，回主线程复核来源指纹与代数后才替换正式缓存；
/// - 无输入/失败清理幂等，只在内存或磁盘实际发生变化时递增 `cacheRevision`。
@MainActor
final class DailyComicService: ObservableObject {

    static let shared = DailyComicService()

    enum Failure: LocalizedError {
        case renderFailed
        case encodeFailed
        case saveFailed(String)

        var errorDescription: String? {
            switch self {
            case .renderFailed: return "漫画渲染失败，请重试。"
            case .encodeFailed: return "漫画图片编码失败。"
            case .saveFailed(let reason): return "漫画缓存写入失败：\(reason)"
            }
        }
    }

    /// 当前已加载的每日结果（按日期）
    @Published private(set) var results: [Date: ComicRenderResult] = [:]
    @Published private(set) var busyDays: Set<Date> = []
    @Published private(set) var lastError: String?
    /// 缓存失效版本（仅在结果/磁盘缓存实际变化时递增）
    @Published private(set) var cacheRevision = 0

    private struct InFlight {
        let id: UUID
        let generation: Int
        let fingerprint: String?
        let task: Task<ComicRenderResult?, Never>
    }

    private var inFlight: [Date: InFlight] = [:]
    /// 每个日期的生成代数（失效即递增，旧任务失去提交资格）
    private var generation: [Date: Int] = [:]
    /// 输入版本缓存（review R09）：同一输入版本复用规划结果，避免每次 isCurrentResult/load 重复整理。
    private var plannedCache: [Date: (key: String, value: PlannedDay?)] = [:]
    private var calendar: Calendar

    init() {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "zh_CN")
        cal.timeZone = .current
        self.calendar = cal
    }

    func result(for day: Date) -> ComicRenderResult? {
        results[calendar.startOfDay(for: day)]
    }

    func generationValue(for day: Date) -> Int {
        generation[calendar.startOfDay(for: day)] ?? 0
    }

    /// 主动失效某天的漫画结果与磁盘缓存（删除录音、清空输入等，review P1-09/R2-06）。
    func invalidate(for day: Date) {
        invalidate(days: [day])
    }

    /// 批量失效（跨午夜录音涉及多天，review R2-06）：推进代数、取消任务、清结果与磁盘，
    /// 仅当确实有内容被清除时递增 `cacheRevision`。
    func invalidate(days: [Date]) {
        let dayStarts = Set(days.map { calendar.startOfDay(for: $0) })
        var changed = false
        for dayStart in dayStarts {
            plannedCache.removeValue(forKey: dayStart)
            bumpGeneration(dayStart)
            if let flight = inFlight.removeValue(forKey: dayStart) {
                flight.task.cancel()
                busyDays.remove(dayStart)
            }
            if clearDay(dayStart) { changed = true }
        }
        if changed { cacheRevision += 1 }
    }

    private struct PlannedDay {
        let comic: DailyComic
        var fingerprint: String { comic.inputFingerprint }
    }

    private var plannedCacheKey: String {
        "\(TopicStore.shared.stateRevision)|\(ActionEditStore.shared.revision)"
    }

    /// 一次性构造当天输入并规划漫画：避免「算指纹」和「生成」各做一遍完整输入整理；
    /// 同一输入版本（话题/待办修订）内直接复用上次规划结果（review R09）。
    private func plannedDay(for dayStart: Date) -> PlannedDay? {
        let key = plannedCacheKey
        if let cached = plannedCache[dayStart], cached.key == key {
            return cached.value
        }
        let value: PlannedDay?
        if let input = makeInput(for: dayStart),
           let comic = DailyComicPlanner.plan(input) {
            value = PlannedDay(comic: comic)
        } else {
            value = nil
        }
        plannedCache[dayStart] = (key, value)
        return value
    }

    /// 当前输入对应的漫画指纹（无可用输入返回 nil）。
    func desiredFingerprint(for day: Date) -> String? {
        planFingerprint(for: calendar.startOfDay(for: day))
    }

    private func planFingerprint(for dayStart: Date) -> String? {
        plannedDay(for: dayStart)?.fingerprint
    }

    /// 当前要展示/分享的结果是否仍与日期、输入指纹和成图文件一致（review R3-07）。
    func isCurrentResult(_ result: ComicRenderResult, for day: Date) -> Bool {
        let dayStart = calendar.startOfDay(for: day)
        let fm = FileManager.default
        return ComicRequestPolicy.displayIsCurrent(
            resultDay: result.comic.day,
            resultFingerprint: result.comic.inputFingerprint,
            imageExists: fm.fileExists(atPath: result.imageURL.path),
            thumbnailExists: fm.fileExists(atPath: result.thumbnailURL.path),
            targetDay: dayStart,
            desiredFingerprint: planFingerprint(for: dayStart),
            calendar: calendar
        )
    }

    /// 加载/生成某一天的漫画。`forceRegenerate` 时忽略缓存重新渲染（不额外调用模型）。
    /// 只合并同代数、同输入指纹的在途任务；输入变化/强制重生成会取代旧任务重新生成（review R3-07）。
    @discardableResult
    func load(for day: Date, forceRegenerate: Bool = false) async -> ComicRenderResult? {
        let dayStart = calendar.startOfDay(for: day)
        let planned = plannedDay(for: dayStart)
        guard let planned else {
            // 无可用输入：取消在途旧任务并清空该日结果/缓存（幂等）
            if let old = inFlight.removeValue(forKey: dayStart) {
                bumpGeneration(dayStart)
                old.task.cancel()
                busyDays.remove(dayStart)
            }
            if clearDay(dayStart) { cacheRevision += 1 }
            return nil
        }
        let desired = planned.fingerprint
        if let existing = inFlight[dayStart] {
            if ComicRequestPolicy.shouldJoinInFlight(
                existingGeneration: existing.generation,
                currentGeneration: currentGeneration(dayStart),
                existingFingerprint: existing.fingerprint,
                desiredFingerprint: desired,
                forceRegenerate: forceRegenerate
            ) {
                return await existing.task.value
            }
            // 输入已变化 / 强制重生成：推进代数作废旧任务并立即开始最新任务
            bumpGeneration(dayStart)
            existing.task.cancel()
            inFlight.removeValue(forKey: dayStart)
        }
        let gen = currentGeneration(dayStart)
        let id = UUID()
        let task = Task<ComicRenderResult?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.produce(for: dayStart, generation: gen, forceRegenerate: forceRegenerate, planned: planned)
        }
        inFlight[dayStart] = InFlight(id: id, generation: gen, fingerprint: desired, task: task)
        busyDays.insert(dayStart)
        let result = await task.value
        if inFlight[dayStart]?.id == id {
            inFlight.removeValue(forKey: dayStart)
            busyDays.remove(dayStart)
        }
        return result
    }

    /// 供界面刷新：仅当输入指纹变化时才重新渲染；无可用输入时移除旧结果（幂等，不循环触发）。
    func refreshIfNeeded(for day: Date) async {
        let dayStart = calendar.startOfDay(for: day)
        guard let input = makeInput(for: dayStart),
              let comic = DailyComicPlanner.plan(input) else {
            if clearDay(dayStart) { cacheRevision += 1 }
            return
        }
        if let existing = results[dayStart], existing.comic.inputFingerprint == comic.inputFingerprint,
           FileManager.default.fileExists(atPath: existing.imageURL.path) {
            return
        }
        _ = await load(for: dayStart, forceRegenerate: false)
    }

    private func currentGeneration(_ dayStart: Date) -> Int {
        generation[dayStart] ?? 0
    }

    private func bumpGeneration(_ dayStart: Date) {
        generation[dayStart] = currentGeneration(dayStart) + 1
    }

    private func isValid(_ dayStart: Date, generation gen: Int) -> Bool {
        currentGeneration(dayStart) == gen && !Task.isCancelled
    }

    /// 清理内存结果与整天磁盘缓存；返回是否实际清除了内容（用于幂等的 revision 递增）。
    @discardableResult
    private func clearDay(_ dayStart: Date) -> Bool {
        let dayKeyText = dayKey(dayStart)
        let hadResult = results.removeValue(forKey: dayStart) != nil
        let directory = ComicCache.directory(forDayKey: dayKeyText)
        let hadDisk = FileManager.default.fileExists(atPath: directory.path)
        if hadDisk {
            try? FileManager.default.removeItem(at: directory)
        }
        return hadResult || hadDisk
    }

    // MARK: 输入

    private func makeInput(for dayStart: Date) -> DailyComicInput? {
        let topicsStore = TopicStore.shared
        let snapshot = topicsStore.snapshot(for: dayStart)
        let sentences = topicsStore.sentences(on: dayStart)
        let validTopics: [TopicDisplayItem]? = {
            guard let snapshot, !snapshot.isStale, !snapshot.topics.isEmpty else { return nil }
            return snapshot.topics
        }()
        guard validTopics != nil || !sentences.isEmpty else { return nil }

        let resolution = ActionEditStore.shared.resolution(for: dayStart, topics: validTopics ?? [])
        var actions: [ResolvedActionItem] = []
        if let validTopics {
            for topic in validTopics {
                actions.append(contentsOf: resolution.itemsByTopic[topic.id] ?? [])
            }
            actions.append(contentsOf: resolution.unlinked)
        }
        let isPartial = topicsStore.hasPartialTranscription(on: dayStart)
        let notes = snapshot?.completenessNotes ?? []
        // 来源签名覆盖全部真实来源字段（review F16），提取为可逐字段回归的纯逻辑。
        let signature = DailyComicSourceSignature.make(
            sentences: sentences,
            topics: validTopics,
            actions: actions,
            notes: notes,
            partial: isPartial
        )
        return DailyComicInput(
            day: dayStart,
            dayKey: dayKey(dayStart),
            calendar: calendar,
            topics: validTopics,
            sentences: sentences,
            actions: actions,
            isPartialContent: isPartial,
            completenessNotes: notes,
            sourceSignature: signature
        )
    }

    func dayKey(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }

    // MARK: 生成与渲染

    private struct ImageBox: @unchecked Sendable {
        let image: UIImage
    }

    private func produce(
        for dayStart: Date,
        generation gen: Int,
        forceRegenerate: Bool,
        planned: PlannedDay? = nil
    ) async -> ComicRenderResult? {
        guard isValid(dayStart, generation: gen) else { return nil }
        let currentPlan = planned ?? plannedDay(for: dayStart)
        guard let comic = currentPlan?.comic else {
            // 无有效输入：幂等清理（review R2-07），仅在确实清掉结果/磁盘时递增 revision
            if clearDay(dayStart) { cacheRevision += 1 }
            if isValid(dayStart, generation: gen) { lastError = nil }
            return nil
        }
        let dayKeyText = comic.dayKey
        let fingerprint = comic.inputFingerprint
        let imageURL = ComicCache.imageURL(dayKey: dayKeyText, fingerprint: fingerprint)
        let thumbURL = ComicCache.thumbnailURL(dayKey: dayKeyText, fingerprint: fingerprint)
        let fm = FileManager.default
        if !forceRegenerate, fm.fileExists(atPath: imageURL.path), fm.fileExists(atPath: thumbURL.path) {
            guard isValid(dayStart, generation: gen) else { return nil }
            ComicCache.removeOtherImages(dayKey: dayKeyText, keeping: fingerprint)
            // 命中即更新最近访问时间，预算淘汰按真正 LRU 执行（review F17）
            ComicCache.touch(dayKey: dayKeyText, fingerprint: fingerprint)
            let result = ComicRenderResult(comic: comic, imageURL: imageURL, thumbnailURL: thumbURL, fromCache: true)
            results[dayStart] = result
            lastError = nil
            return result
        }

        var staging: URL?
        defer {
            if let staging { try? fm.removeItem(at: staging) }
        }
        do {
            let page = ComicPage(comic: comic).frame(width: ComicLayout.width, height: ComicLayout.height)
            let renderer = ImageRenderer(content: page)
            renderer.scale = 1
            guard let image = renderer.uiImage else { throw Failure.renderFailed }
            guard isValid(dayStart, generation: gen) else { return nil }

            // 后台编码写入独立临时目录（review R2-06/F18）；正式缓存由主线程复核后提交。
            let folder = try ComicCache.makeStagingDirectory()
            staging = folder
            let stagedFull = folder.appendingPathComponent("full.jpg")
            let stagedThumb = folder.appendingPathComponent("thumb.jpg")
            let box = ImageBox(image: image)
            let encodeError: String? = await Task.detached(priority: .userInitiated) {
                guard let fullData = box.image.jpegData(compressionQuality: 0.9) else {
                    return "漫画图片编码失败。"
                }
                let thumb = ComicCache.thumbnail(from: box.image)
                guard let thumbData = thumb.jpegData(compressionQuality: 0.78) else {
                    return "漫画缩略图编码失败。"
                }
                do {
                    try fullData.write(to: stagedFull, options: .atomic)
                    try thumbData.write(to: stagedThumb, options: .atomic)
                    return nil
                } catch {
                    return "漫画缓存写入失败：\(error.localizedDescription)"
                }
            }.value
            guard isValid(dayStart, generation: gen) else { return nil }
            if let encodeError { throw Failure.saveFailed(encodeError) }

            // 后台期间来源可能被删除/编辑：重新生成输入与指纹，不一致则丢弃本次结果并清理该日旧缓存（review R3-07）。
            guard let latestInput = makeInput(for: dayStart),
                  let latestComic = DailyComicPlanner.plan(latestInput),
                  latestComic.inputFingerprint == fingerprint else {
                if isValid(dayStart, generation: gen) {
                    if clearDay(dayStart) { cacheRevision += 1 }
                    lastError = nil
                }
                return nil
            }

            // 以下为同一次主线程同步段：复核、替换正式缓存、发布结果之间不会被失效打断。
            guard isValid(dayStart, generation: gen) else { return nil }
            do {
                try ComicCache.commitStaged(
                    dayKey: dayKeyText,
                    fingerprint: fingerprint,
                    stagedFull: stagedFull,
                    stagedThumb: stagedThumb
                )
            } catch {
                throw Failure.saveFailed(error.localizedDescription)
            }
            guard isValid(dayStart, generation: gen) else {
                ComicCache.removeImages(dayKey: dayKeyText, fingerprint: fingerprint)
                ComicImageCache.shared.removeImage(for: imageURL)
                return nil
            }
            // review R08：新成图覆盖同一路径时，同步淘汰内存里旧的解码位图。
            ComicImageCache.shared.removeImage(for: imageURL)
            let result = ComicRenderResult(comic: comic, imageURL: imageURL, thumbnailURL: thumbURL, fromCache: false)
            results[dayStart] = result
            lastError = nil
            let keeping: Set<String> = [
                "\(dayKeyText)/\(fingerprint).jpg",
                "\(dayKeyText)/\(fingerprint)-thumb.jpg"
            ]
            Task.detached(priority: .utility) {
                ComicCache.enforceBudget(keeping: keeping)
            }
            return result
        } catch {
            // 失败时清理该日结果与磁盘缓存（review R2-06），并清空错误状态可重试。
            // 已被新代数/新任务取代的旧任务绝不清新任务的结果（review R3-07）。
            guard isValid(dayStart, generation: gen) else { return nil }
            let changed = clearDay(dayStart)
            if changed { cacheRevision += 1 }
            lastError = error.localizedDescription
            return nil
        }
    }
}
