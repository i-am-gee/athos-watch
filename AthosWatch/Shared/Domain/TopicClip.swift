import CryptoKit
import Foundation

/// 按话题切片的音频产物与缓存规则（纯逻辑）。
///
/// 每个有效话题对应一个可重建的完整音频切片（`m4a`），由该话题句子实际所属的
/// 媒体区间按顺序拼接；缓存键与来源身份覆盖日期、话题句子、转写 revision 与
/// 原录音内容摘要，任一来源变化都会使旧切片失效。

public struct TopicClipSourceIdentity: Codable, Equatable {
    public let segmentID: String
    public let revision: Int
    public let sourceDigest: String?
    public let mediaDuration: Double
    public let isTranscriptVerified: Bool

    public init(
        segmentID: String,
        revision: Int,
        sourceDigest: String?,
        mediaDuration: Double,
        isTranscriptVerified: Bool
    ) {
        self.segmentID = segmentID
        self.revision = revision
        self.sourceDigest = sourceDigest
        self.mediaDuration = mediaDuration
        self.isTranscriptVerified = isTranscriptVerified
    }
}

public struct TopicClipManifest: Codable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let cacheKey: String
    public let topicID: String
    public let dayKey: String
    public let duration: Double
    public let bytes: Int
    public let outputDigest: String
    public let sources: [TopicClipSourceIdentity]
    public let sentenceIDs: [String]
    public let createdAt: Date

    public init(
        schemaVersion: Int = TopicClipManifest.currentSchemaVersion,
        cacheKey: String,
        topicID: String,
        dayKey: String,
        duration: Double,
        bytes: Int,
        outputDigest: String,
        sources: [TopicClipSourceIdentity],
        sentenceIDs: [String],
        createdAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.cacheKey = cacheKey
        self.topicID = topicID
        self.dayKey = dayKey
        self.duration = duration
        self.bytes = bytes
        self.outputDigest = outputDigest
        self.sources = sources
        self.sentenceIDs = sentenceIDs
        self.createdAt = createdAt
    }
}

public enum TopicClipRules {

    public static let cacheBudgetBytes = 256 * 1024 * 1024
    public static let maxSingleFileBytes = 32 * 1024 * 1024

    public static func dayKey(for day: Date, calendar: Calendar = .current) -> String {
        var cal = calendar
        cal.locale = Locale(identifier: "en_US_POSIX")
        let formatter = DateFormatter()
        formatter.calendar = cal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = cal.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }

    public static func sourceIdentities(
        sentences: [TranscriptSentence],
        sources: [String: AudioClipSource]
    ) -> [TopicClipSourceIdentity] {
        var seen = Set<String>()
        var result: [TopicClipSourceIdentity] = []
        for sentence in sentences {
            let segmentID = sentence.audioSegmentID
            guard seen.insert(segmentID).inserted, let source = sources[segmentID] else { continue }
            result.append(TopicClipSourceIdentity(
                segmentID: segmentID,
                revision: source.revision,
                sourceDigest: source.sourceDigest,
                mediaDuration: source.mediaDuration,
                isTranscriptVerified: source.isTranscriptVerified
            ))
        }
        return result
    }

    /// 缓存键只覆盖影响音频内容与归属的字段，不包含标题、摘要或待办文字。
    public static func cacheKey(
        dayKey: String,
        topic: TopicDisplayItem,
        sources: [String: AudioClipSource]
    ) -> String {
        var parts: [String] = ["v1", dayKey, topic.id]
        for sentence in topic.sentences {
            let source = sources[sentence.audioSegmentID]
            parts.append([
                sentence.id,
                sentence.audioSegmentID,
                String(sentence.audioOffset),
                String(sentence.audioDuration),
                String(source?.revision ?? -1),
                source?.sourceDigest ?? "-",
                String(source?.mediaDuration ?? 0),
                (source?.isTranscriptVerified ?? false) ? "verified" : "unverified"
            ].joined(separator: "|"))
        }
        return sha256Hex(parts.joined(separator: "\u{241E}"))
    }

    /// 话题语音的完整来源签名：覆盖句子内容、媒体区间与转写/文件身份的每个版本字段。
    /// 分享前复核、缓存失效与后台预热任务都以它判断来源是否仍是同一份。
    public static func topicSignature(
        dayKey: String,
        topic: TopicDisplayItem,
        sources: [String: AudioClipSource]
    ) -> String {
        var parts: [String] = ["sig-v2", dayKey, topic.id]
        for sentence in topic.sentences {
            let source = sources[sentence.audioSegmentID]
            parts.append([
                sentence.id,
                sentence.audioSegmentID,
                String(sentence.audioOffset),
                String(sentence.audioDuration),
                sentence.text,
                String(source?.revision ?? -1),
                source?.sourceDigest ?? "-",
                String(source?.mediaDuration ?? 0),
                (source?.isAvailable ?? false) ? "available" : "missing",
                (source?.isReplaced ?? false) ? "replaced" : "original",
                (source?.isTranscriptVerified ?? false) ? "verified" : "unverified"
            ].joined(separator: "|"))
        }
        return sha256Hex(parts.joined(separator: "\u{241E}"))
    }

    /// 某天全部话题的完整签名（含每个话题的媒体来源版本）；未传 `sources` 时只按句子与文本计算。
    public static func snapshotSignature(
        dayKey: String,
        snapshot: TopicDaySnapshot,
        sources: [String: AudioClipSource] = [:]
    ) -> String {
        var parts: [String] = ["snap-v2", dayKey, String(snapshot.isStale)]
        for topic in snapshot.topics {
            if sources.isEmpty {
                parts.append(topic.id)
                parts.append(topic.sentences.map(\.id).joined(separator: ","))
            } else {
                parts.append(topicSignature(dayKey: dayKey, topic: topic, sources: sources))
            }
        }
        return sha256Hex(parts.joined(separator: "\u{241E}"))
    }

    public static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 文件内容摘要（分块读取，不把整段音频载入内存）。
    public static func sha256Hex(ofFileAt url: URL) -> String? {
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

    /// 当前来源是否仍与切片清单完全一致（用于分享前二次校验）。
    public static func manifestMatchesCurrentSources(
        _ manifest: TopicClipManifest,
        sentences: [TranscriptSentence],
        sources: [String: AudioClipSource]
    ) -> Bool {
        let current = sourceIdentities(sentences: sentences, sources: sources)
        guard current == manifest.sources else { return false }
        guard sentences.map(\.id) == manifest.sentenceIDs else { return false }
        return current.allSatisfy(\.isTranscriptVerified)
    }
}

public struct TopicClipCacheEntry: Equatable {
    public let key: String
    public let bytes: Int
    public let lastAccessedAt: Date

    public init(key: String, bytes: Int, lastAccessedAt: Date) {
        self.key = key
        self.bytes = bytes
        self.lastAccessedAt = lastAccessedAt
    }
}

public enum TopicClipCachePolicy {

    public static let defaultBudgetBytes = TopicClipRules.cacheBudgetBytes

    /// 超预算时按最近最少使用淘汰；正在使用/正在生成的文件不淘汰。
    public static func evictions(
        entries: [TopicClipCacheEntry],
        budgetBytes: Int = defaultBudgetBytes,
        keeping: Set<String> = []
    ) -> [String] {
        let total = entries.reduce(0) { $0 + max(0, $1.bytes) }
        guard total > budgetBytes else { return [] }
        let candidates = entries
            .filter { !keeping.contains($0.key) }
            .sorted { lhs, rhs in
                if lhs.lastAccessedAt != rhs.lastAccessedAt { return lhs.lastAccessedAt < rhs.lastAccessedAt }
                return lhs.key < rhs.key
            }
        var remaining = total
        var removed: [String] = []
        for entry in candidates where remaining > budgetBytes {
            remaining -= max(0, entry.bytes)
            removed.append(entry.key)
        }
        return removed
    }

    /// 单个切片超过长期缓存预算时只允许按需临时导出，不写入长期缓存。
    public static func allowsLongTermCache(bytes: Int, singleFileLimit: Int = TopicClipRules.maxSingleFileBytes) -> Bool {
        bytes > 0 && bytes <= singleFileLimit
    }
}
