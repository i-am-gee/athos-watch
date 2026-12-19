import Foundation

var passed = 0
var failed = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("  FAIL  \(name) \(detail())")
    }
}

let day = Date(timeIntervalSince1970: 1_800_000_000)
let dayKey = "2026-12-18"
func sentence(_ id: String, seg: String, offset: Double, duration: Double, text: String = "这句话是原话") -> TranscriptSentence {
    TranscriptSentence(
        id: id, audioSegmentID: seg, audioOffset: offset, audioDuration: duration,
        text: text, wallTime: day, isTimeEstimated: false, speaker: .unknown
    )
}
func source(_ id: String, revision: Int = 1, digest: String? = "dig-a", duration: Double = 60, verified: Bool = true) -> AudioClipSource {
    AudioClipSource(segmentID: id, mediaDuration: duration, revision: revision, sourceDigest: digest,
                    isAvailable: true, isReplaced: false, isTranscriptVerified: verified)
}
func topic(_ id: String, sentences: [TranscriptSentence], title: String = "话题标题", summary: String = "摘要") -> TopicDisplayItem {
    TopicDisplayItem(id: id, order: 0, title: title, summary: summary,
                     startAt: day, endAt: day.addingTimeInterval(30),
                     sentences: sentences, actionItems: [], speakers: [])
}

let s1 = sentence("seg-a#r1#0", seg: "seg-a", offset: 2, duration: 4)
let s2 = sentence("seg-b#r1#0", seg: "seg-b", offset: 10, duration: 3)
let s3 = sentence("seg-a#r1#1", seg: "seg-a", offset: 20, duration: 5)
let t1 = topic("topic-1", sentences: [s1, s3, s2])
let sources = ["seg-a": source("seg-a"), "seg-b": source("seg-b", digest: "dig-b")]

// 1. 缓存键只跟音频相关来源有关
do {
    let key = TopicClipRules.cacheKey(dayKey: dayKey, topic: t1, sources: sources)
    let same = TopicClipRules.cacheKey(dayKey: dayKey, topic: topic("topic-1", sentences: [s1, s3, s2], title: "改了标题", summary: "改了摘要"), sources: sources)
    check("标题摘要变化不使音频切片失效", key == same)
    check("不同日期键不同", key != TopicClipRules.cacheKey(dayKey: "2026-12-19", topic: t1, sources: sources))
    check("不同话题 ID 不同", key != TopicClipRules.cacheKey(dayKey: dayKey, topic: topic("topic-2", sentences: [s1, s3, s2]), sources: sources))

    var changedDigest = sources
    changedDigest["seg-b"] = source("seg-b", digest: "dig-b2")
    check("源文件摘要变化使缓存失效", key != TopicClipRules.cacheKey(dayKey: dayKey, topic: t1, sources: changedDigest))

    var changedRevision = sources
    changedRevision["seg-a"] = source("seg-a", revision: 2)
    check("转写 revision 变化使缓存失效", key != TopicClipRules.cacheKey(dayKey: dayKey, topic: t1, sources: changedRevision))

    var unverified = sources
    unverified["seg-a"] = source("seg-a", verified: false)
    check("来源校验状态变化使缓存失效", key != TopicClipRules.cacheKey(dayKey: dayKey, topic: t1, sources: unverified))

    let changedOffset = topic("topic-1", sentences: [sentence("seg-a#r1#0", seg: "seg-a", offset: 3, duration: 4), s3, s2])
    check("句子偏移变化使缓存失效", key != TopicClipRules.cacheKey(dayKey: dayKey, topic: changedOffset, sources: sources))

    let reordered = topic("topic-1", sentences: [s2, s1, s3])
    check("句子顺序变化使缓存失效", key != TopicClipRules.cacheKey(dayKey: dayKey, topic: reordered, sources: sources))

    let missing = TopicClipRules.cacheKey(dayKey: dayKey, topic: t1, sources: ["seg-a": source("seg-a")])
    check("缺少来源时键与完整来源不同", key != missing)
}

// 2. 来源身份：按句子顺序去重
do {
    let identities = TopicClipRules.sourceIdentities(sentences: t1.sentences, sources: sources)
    check("按首次出现顺序去重来源段", identities.map(\.segmentID) == ["seg-a", "seg-b"])
    check("身份包含 revision 与摘要", identities.first?.revision == 1 && identities.first?.sourceDigest == "dig-a")
    check("身份包含媒体时长与校验标记", identities.first?.mediaDuration == 60 && identities.first?.isTranscriptVerified == true)
    let incomplete = TopicClipRules.sourceIdentities(sentences: t1.sentences, sources: ["seg-a": source("seg-a")])
    check("缺失的来源不生成身份", incomplete.map(\.segmentID) == ["seg-a"])
}

// 3. 清单与来源一致性校验
do {
    let identities = TopicClipRules.sourceIdentities(sentences: t1.sentences, sources: sources)
    let key = TopicClipRules.cacheKey(dayKey: dayKey, topic: t1, sources: sources)
    let manifest = TopicClipManifest(
        cacheKey: key, topicID: t1.id, dayKey: dayKey, duration: 12,
        bytes: 1234, outputDigest: "out", sources: identities,
        sentenceIDs: t1.sentences.map(\.id)
    )
    check("当前来源一致时清单有效",
          TopicClipRules.manifestMatchesCurrentSources(manifest, sentences: t1.sentences, sources: sources))
    check("句子列表变化时校验失败",
          !TopicClipRules.manifestMatchesCurrentSources(manifest, sentences: [s1, s3], sources: sources))
    var unverified = sources
    unverified["seg-b"] = source("seg-b", digest: "dig-b", verified: false)
    check("存在未校验来源时清单无效",
          !TopicClipRules.manifestMatchesCurrentSources(manifest, sentences: t1.sentences, sources: unverified))
    var digestChanged = sources
    digestChanged["seg-a"] = source("seg-a", digest: "other")
    check("来源摘要变化时清单无效",
          !TopicClipRules.manifestMatchesCurrentSources(manifest, sentences: t1.sentences, sources: digestChanged))

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try! encoder.encode(manifest)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try! decoder.decode(TopicClipManifest.self, from: data)
    check("清单 Codable 往返一致", decoded.cacheKey == manifest.cacheKey
          && decoded.sources == manifest.sources && decoded.sentenceIDs == manifest.sentenceIDs
          && decoded.bytes == manifest.bytes && decoded.outputDigest == manifest.outputDigest)
    check("清单 schema 版本固定", TopicClipManifest.currentSchemaVersion == 1)
}

// 4. 摘要与文件哈希
do {
    check("文本 SHA-256 标准向量",
          TopicClipRules.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("athos-clip-test-\(UUID().uuidString).txt")
    try! "abc".write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    check("文件 SHA-256 与文本一致",
          TopicClipRules.sha256Hex(ofFileAt: url) == TopicClipRules.sha256Hex("abc"))
    check("不存在的文件返回 nil",
          TopicClipRules.sha256Hex(ofFileAt: url.appendingPathExtension("missing")) == nil)
    check("快照签名覆盖日期与话题句子",
          TopicClipRules.snapshotSignature(dayKey: dayKey, snapshot: TopicDaySnapshot(day: day, topics: [t1], ignoredSentenceIDs: [], isStale: false))
          != TopicClipRules.snapshotSignature(dayKey: "2026-12-19", snapshot: TopicDaySnapshot(day: day, topics: [t1], ignoredSentenceIDs: [], isStale: false)))
}

// 5. 缓存预算与淘汰
do {
    let entries = [
        TopicClipCacheEntry(key: "a", bytes: 60, lastAccessedAt: day.addingTimeInterval(1)),
        TopicClipCacheEntry(key: "b", bytes: 60, lastAccessedAt: day.addingTimeInterval(2)),
        TopicClipCacheEntry(key: "c", bytes: 60, lastAccessedAt: day.addingTimeInterval(3))
    ]
    let evicted = TopicClipCachePolicy.evictions(entries: entries, budgetBytes: 130)
    check("超预算淘汰最久未使用项", evicted == ["a"])
    let kept = TopicClipCachePolicy.evictions(entries: entries, budgetBytes: 130, keeping: ["a"])
    check("受保护项不被淘汰", kept == ["b"])
    let enough = TopicClipCachePolicy.evictions(entries: entries, budgetBytes: 180)
    check("未超预算不淘汰", enough.isEmpty)
    check("预算常量符合约定",
          TopicClipCachePolicy.defaultBudgetBytes == 256 * 1024 * 1024
          && TopicClipRules.maxSingleFileBytes == 32 * 1024 * 1024)
    check("单文件上限边界", !TopicClipCachePolicy.allowsLongTermCache(bytes: 0)
          && TopicClipCachePolicy.allowsLongTermCache(bytes: 1)
          && TopicClipCachePolicy.allowsLongTermCache(bytes: TopicClipRules.maxSingleFileBytes)
          && !TopicClipCachePolicy.allowsLongTermCache(bytes: TopicClipRules.maxSingleFileBytes + 1))
}

// 6. 完整来源签名覆盖媒体版本（review R01）
do {
    let base = TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: sources)
    check("相同来源签名稳定", base == TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: sources))
    var changedDigest = sources
    changedDigest["seg-b"] = source("seg-b", digest: "dig-b-new")
    check("来源摘要变化使完整签名变化", base != TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: changedDigest))
    var changedRevision = sources
    changedRevision["seg-a"] = source("seg-a", revision: 2)
    check("转写 revision 变化使完整签名变化", base != TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: changedRevision))
    var unavailable = sources
    unavailable["seg-a"] = AudioClipSource(segmentID: "seg-a", mediaDuration: 60, revision: 1,
                                           sourceDigest: "dig-a", isAvailable: false, isReplaced: false,
                                           isTranscriptVerified: true)
    check("媒体不可用使完整签名变化", base != TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: unavailable))
    var replaced = sources
    replaced["seg-a"] = AudioClipSource(segmentID: "seg-a", mediaDuration: 60, revision: 1,
                                        sourceDigest: "dig-a", isAvailable: true, isReplaced: true,
                                        isTranscriptVerified: true)
    check("媒体被替换使完整签名变化", base != TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: replaced))
    var changedDuration = sources
    changedDuration["seg-a"] = source("seg-a", duration: 61)
    check("媒体时长变化使完整签名变化", base != TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: changedDuration))
    var unverified = sources
    unverified["seg-a"] = source("seg-a", verified: false)
    check("来源校验状态变化使完整签名变化", base != TopicClipRules.topicSignature(dayKey: dayKey, topic: t1, sources: unverified))
    let textChanged = topic("topic-1", sentences: [sentence("seg-a#r1#0", seg: "seg-a", offset: 2, duration: 4, text: "改了原话"), s3, s2])
    check("原话文本变化使完整签名变化", base != TopicClipRules.topicSignature(dayKey: dayKey, topic: textChanged, sources: sources))
    let snap = TopicDaySnapshot(day: day, topics: [t1], ignoredSentenceIDs: [], isStale: false)
    check("按日快照签名纳入完整媒体版本",
          TopicClipRules.snapshotSignature(dayKey: dayKey, snapshot: snap, sources: sources)
          != TopicClipRules.snapshotSignature(dayKey: dayKey, snapshot: snap, sources: changedDigest))
    check("按日快照签名可稳定重复", TopicClipRules.snapshotSignature(dayKey: dayKey, snapshot: snap, sources: sources)
          == TopicClipRules.snapshotSignature(dayKey: dayKey, snapshot: snap, sources: sources))
}

// 7. 部分导出确认统计（review R02 规则层）
do {
    let strict = AudioClipPlanner.makePlan(sentences: t1.sentences, sources: ["seg-a": source("seg-a")], allowPartial: false)
    let partial = AudioClipPlanner.makePlan(sentences: t1.sentences, sources: ["seg-a": source("seg-a")], allowPartial: true)
    check("严格计划缺失来源时不可导出", !strict.isExportable && strict.includedCount == 0)
    check("部分计划仅纳入可用句并保留事实", partial.isExportable && partial.includesPartial
          && partial.includedCount == 2 && partial.missingSentenceIDs == [s2.id])
    check("缺失统计可由计划推出", t1.sentences.count - partial.includedCount == 1
          && strict.issues.first?.message.isEmpty == false)
}

print("---------------------------------------------")
print(failed == 0 ? "全部通过（\(passed) 项）" : "失败 \(failed) / \(passed + failed) 项")
exit(failed == 0 ? 0 : 1)
