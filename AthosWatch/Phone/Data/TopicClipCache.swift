import CryptoKit
import Foundation

/// 话题语音切片的长期缓存：`Library/Caches/TopicClips/v1/<cacheKey>/{audio.m4a,manifest.json}`。
///
/// 每个切片独立目录、先写临时目录再整体替换；读取时校验清单、来源身份、文件大小与
/// 内容摘要，任何不一致都丢弃该缓存（可重建）。缓存超出预算时按最近最少使用淘汰。
@MainActor
final class TopicClipCache {

    static let shared = TopicClipCache()

    struct CachedClip {
        let url: URL
        let manifest: TopicClipManifest
    }

    let root: URL
    let budgetBytes: Int
    private let fileManager = FileManager.default
    private var protectedKeys: Set<String> = []

    init(root: URL? = nil, budgetBytes: Int = TopicClipCachePolicy.defaultBudgetBytes) {
        let defaultRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TopicClips", isDirectory: true)
            .appendingPathComponent("v1", isDirectory: true)
        self.root = root ?? defaultRoot
        self.budgetBytes = max(1, budgetBytes)
    }

    // MARK: - 路径

    func directory(forKey key: String) -> URL {
        root.appendingPathComponent(key, isDirectory: true)
    }

    func audioURL(forKey key: String) -> URL {
        directory(forKey: key).appendingPathComponent("audio.m4a")
    }

    func manifestURL(forKey key: String) -> URL {
        directory(forKey: key).appendingPathComponent("manifest.json")
    }

    // MARK: - 读

    func manifest(forKey key: String) -> TopicClipManifest? {
        guard let data = try? Data(contentsOf: manifestURL(forKey: key)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(TopicClipManifest.self, from: data)
    }

    /// 仅当缓存切片仍与当前话题句子及音频来源一致时才返回；否则清理失效目录。
    func cachedClip(
        dayKey: String,
        topic: TopicDisplayItem,
        sources: [String: AudioClipSource]
    ) -> CachedClip? {
        let key = TopicClipRules.cacheKey(dayKey: dayKey, topic: topic, sources: sources)
        guard let manifest = manifest(forKey: key),
              manifest.schemaVersion == TopicClipManifest.currentSchemaVersion,
              manifest.cacheKey == key,
              manifest.topicID == topic.id,
              manifest.dayKey == dayKey,
              TopicClipRules.manifestMatchesCurrentSources(
                  manifest, sentences: topic.sentences, sources: sources
              ) else {
            invalidate(key: key)
            return nil
        }
        let audio = audioURL(forKey: key)
        guard fileManager.fileExists(atPath: audio.path),
              let attributes = try? fileManager.attributesOfItem(atPath: audio.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue == manifest.bytes,
              size.intValue > 0,
              sha256Hex(ofFileAt: audio) == manifest.outputDigest else {
            invalidate(key: key)
            return nil
        }
        touch(key: key)
        return CachedClip(url: audio, manifest: manifest)
    }

    // MARK: - 写

    /// 写入长期缓存并原子替换同键旧目录；超出单文件限制或内容摘要不符时拒绝写入。
    @discardableResult
    func storeClip(from stagedURL: URL, manifest: TopicClipManifest) throws -> URL {
        let bytes = (try? fileManager.attributesOfItem(atPath: stagedURL.path)[.size] as? NSNumber)?.intValue ?? 0
        guard TopicClipCachePolicy.allowsLongTermCache(bytes: bytes),
              bytes == manifest.bytes else {
            throw TopicClipCacheError.tooLarge(bytes: bytes)
        }
        guard sha256Hex(ofFileAt: stagedURL) == manifest.outputDigest else {
            throw TopicClipCacheError.digestMismatch
        }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let key = manifest.cacheKey
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let destination = directory(forKey: key)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let stagedAudio = staging.appendingPathComponent("audio.m4a")
            try fileManager.copyItem(at: stagedURL, to: stagedAudio)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(manifest).write(
                to: staging.appendingPathComponent("manifest.json"), options: .atomic
            )
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: staging, to: destination)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        enforceBudget(keeping: protectedKeys)
        touch(key: key)
        return audioURL(forKey: key)
    }

    // MARK: - 预算与失效

    func setProtected(_ key: String, _ isProtected: Bool) {
        if isProtected { protectedKeys.insert(key) } else { protectedKeys.remove(key) }
    }

    func entries() -> [TopicClipCacheEntry] {
        guard let children = try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return children.compactMap { child in
            let key = child.lastPathComponent
            let audio = audioURL(forKey: key)
            guard fileManager.fileExists(atPath: audio.path),
                  let attributes = try? fileManager.attributesOfItem(atPath: audio.path),
                  let size = attributes[.size] as? NSNumber else { return nil }
            let accessed = (attributes[.modificationDate] as? Date) ?? .distantPast
            return TopicClipCacheEntry(key: key, bytes: size.intValue, lastAccessedAt: accessed)
        }
    }

    @discardableResult
    func enforceBudget(keeping: Set<String> = []) -> [String] {
        let removed = TopicClipCachePolicy.evictions(
            entries: entries(), budgetBytes: budgetBytes, keeping: protectedKeys.union(keeping)
        )
        for key in removed { invalidate(key: key) }
        return removed
    }

    func totalBytes() -> Int {
        entries().reduce(0) { $0 + max(0, $1.bytes) }
    }

    func invalidate(key: String) {
        let dir = directory(forKey: key)
        if fileManager.fileExists(atPath: dir.path) {
            try? fileManager.removeItem(at: dir)
        }
    }

    /// 失效某一天的全部切片缓存。
    func invalidate(dayKey: String) {
        guard let children = try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return }
        for child in children {
            let key = child.lastPathComponent
            if let manifest = manifest(forKey: key), manifest.dayKey == dayKey {
                invalidate(key: key)
            }
        }
    }

    func invalidateAll() {
        guard let children = try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return }
        for child in children {
            try? fileManager.removeItem(at: child)
        }
    }

    /// 读取时顺带把命中项标记为最近使用（只改 m4a 的修改时间）。
    private func touch(key: String) {
        let audio = audioURL(forKey: key)
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: audio.path)
    }

    private func sha256Hex(ofFileAt url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while true {
                let data = try handle.read(upToCount: 256 * 1024) ?? Data()
                if data.isEmpty { break }
                hasher.update(data: data)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }
}

enum TopicClipCacheError: LocalizedError, Equatable {
    case tooLarge(bytes: Int)
    case digestMismatch

    var errorDescription: String? {
        switch self {
        case .tooLarge:
            return "这个话题的语音切片太大，无法长期缓存；可直接按需导出分享。"
        case .digestMismatch:
            return "生成的语音切片校验失败，请重试。"
        }
    }
}
