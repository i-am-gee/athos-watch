import AVFoundation
import Foundation

/// 手机 Inbox 里那些音频的索引，以及它们的同步状态。
///
/// 为什么需要这一层：音频从手表过来以后落在 `Documents/Inbox`，在此之前
/// 没有任何东西能回答「到底同步成功没有」——唯一的办法是把手机连上电脑导容器。
/// 这个类把那批文件变成一个可观察的列表，界面才有东西可画。
///
/// 状态只有三档，刻意不多：
///   - `pending`     已到手机，还没轮到转写
///   - `transcribed` 转写完成（文本已持久化，重启后仍在）
///   - `failed`      转写失败，可以重试
@MainActor
final class AudioLibrary: ObservableObject {

    static let shared = AudioLibrary()

    enum Status: Equatable {
        case pending
        case transcribed
        /// 识别出了文字，但疑似有人声的区间里仍有缺口（见 TranscriptAudit）
        case partial
        case failed

        var label: String {
            switch self {
            case .pending: return "待转写"
            case .transcribed: return "已转写"
            case .partial: return "部分转写"
            case .failed: return "转写失败"
            }
        }
    }

    /// 录音目录扫描状态（X06）：读取失败不能与「目录真的为空」混为一谈，
    /// 否则会把读取异常当作全部录音已删除，触发派生数据清理。
    enum ReadState: Equatable {
        case loaded
        case failed(String)
    }

    @Published private(set) var readState: ReadState = .loaded

    struct Item: Identifiable, Equatable {
        let id: String
        let url: URL
        let startedAt: Date
        let duration: Double
        let bytes: Int
        let status: Status
        /// 转写全文（按 chunk 直接拼，句间不加空格——中文句子自带标点）
        let text: String
        let chunks: [TranscriptChunk]
        let engine: String?
        let failure: String?
        /// 疑似有人声却没转出文字的区间；旧记录或完整稿为空数组
        let gaps: [TranscriptGap]
        /// 同一段录音的转写版本（每次成功保存 +1）
        let revision: Int
        /// 完整度：true 完整 / false 有缺口 / nil 未核对（旧版记录也为 nil，不得显示「完整」）
        let complete: Bool?
        /// 所属连续录音会话（旧协议/旧录音为 nil）
        let sessionID: UUID?
        /// 会话内片序（旧协议为 nil）
        let sequence: Int?
        /// 媒体时间→现实时间映射（旧协议为 nil；nil 时时间只能按 startedAt 估算）
        let timelineSpans: [MediaTimeSpan]?
        let wallEndedAt: Date?
        /// 录制设备时区（用于解释「明天/下周三」等相对时间；旧协议为 nil）
        let timeZoneID: String?
        /// 协议版本（来自 sidecar 真实字段，不再由 sessionID 推测，R08）
        let schemaVersion: Int?
        /// 当前音频文件内容摘要（R02-A）：用于判断已保存转写是否仍对应当前文件
        let sourceDigest: String?
        /// 旧转写属于被替换前的音频（不展示旧稿，等待重新转写）
        let recordReplaced: Bool
        /// 转写记录带有来源摘要且与当前文件摘要一致（可证明同源，review R3-06）。
        /// 历史无摘要转写保持可阅读，但为 false，禁止按句子裁剪分享。
        let transcriptSourceVerified: Bool
    }

    /// 持久化用的转写记录。
    ///
    /// v2.3.0 新增 `revision` / `complete` / `gaps` 均为可选：旧版
    /// `transcripts.json` 没有这些字段，解码时得到 nil，按「旧稿、未宣称完整」处理，
    /// 不自动重转用户的历史录音。
    struct TranscriptRecord: Codable {
        let segmentID: String
        let chunks: [TranscriptChunk]
        let engine: String
        let finishedAt: Date
        var revision: Int? = nil
        var complete: Bool? = nil
        var gaps: [TranscriptGap]? = nil
        /// 这份转写对应的源音频内容摘要（可选）：同 ID 替换文件时用于判断旧记录是否还适用。
        var sourceDigest: String? = nil
        /// 产出这份转写的切分管线版本（可选，nil=旧管线）：2 = utterance 级聚合 + 质量门控。
        /// 降级比较时新管线稿可以替换旧管线稿的碎片型旧稿（见 `TranscriptDowngradePolicy`）。
        var pipelineVersion: Int? = nil

        var textCharCount: Int { chunks.reduce(0) { $0 + $1.text.count } }
        var gapSeconds: Double { (gaps ?? []).reduce(0) { $0 + $1.duration } }
    }

    /// 保存结果：手表只应该收到真正落盘成功（或保留旧稿时旧稿已有）的版本。
    enum SaveOutcome {
        case saved(TranscriptRecord)
        case kept(TranscriptRecord)
        case failed(String)
    }

    @Published private(set) var items: [Item] = []
    private(set) var lastReload: Date?
    /// 最近一次保存失败原因/删除失败信息的落盘失败提示（R10）；成功保存后清空。
    @Published private(set) var lastSaveError: String?

    /// 单段音频的磁盘派生元数据（缓存键 = 音频文件名）。
    ///
    /// 为什么缓存：切 Tab / 回前台都会走到 `reload()`，旧实现每次都把每个 m4a 整文件读进内存算
    /// FNV 摘要、重解 sidecar、按需读 AVAudioFile，再无条件给 `items` 赋值——录音一多就卡主线程，
    /// 而且赋值会触发 `TopicStore` 重新索引所有句子。现在只对「音频或 sidecar 的大小 / 修改时间
    /// 变了」的文件重新解析，其余直接命中缓存；`items` 内容没变时不发布。
    private struct CachedFileMeta {
        let fileSize: Int64
        let fileMtime: Date
        let sidecarSize: Int64
        let sidecarMtime: Date
        let startedAt: Date
        let duration: Double
        let bytes: Int
        let sessionID: UUID?
        let sequence: Int?
        let timelineSpans: [MediaTimeSpan]?
        let wallEndedAt: Date?
        let timeZoneID: String?
        let schemaVersion: Int?
        let digest: String?
    }
    private var fileMetaCache: [String: CachedFileMeta] = [:]

    private var records: [String: TranscriptRecord] = [:]
    private var failures: [String: String] = [:]
    /// 删除后记录文件写盘失败时留下的墓碑：重启后不再把旧记录当有效历史（R09）。
    private var pendingDeletes: Set<String> = []
    /// 每段历史最高已保存版本号，独立于可删除的正文存在（F01）：
    /// 删除录音后同 ID 重投必须从旧版本继续递增，不能归零被手表当旧稿跳过。
    private var revisionFloors: [String: Int] = [:]
    private var revisionFloorsReadFailed = false
    private var failuresReadOnly = false

    private var pendingDeletesURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("transcripts-pending-delete.json")
    }

    private var revisionFloorsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("transcripts-max-revisions.json")
    }
    /// 上一次读 `transcripts.json` 的结果。写回之前必须按它决定能不能覆盖（见 TranscriptStorePolicy）。
    private var storeState: TranscriptStoreState = .absent

    /// 与 `PhoneLink` 写盘用的是同一个目录。
    ///
    /// 两处各写一份路径，改一处忘另一处就会「文件在盘上、列表是空的」——
    /// 接收目录从 Inbox 改名 Received 时就踩了这个，用户看到的就是
    /// 「录音没传到手机」。现在统一从这里取。
    var inbox: URL { PhoneStorage.received }

    private var recordsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("transcripts.json")
    }

    /// 失败原因也要落盘。
    ///
    /// 只放内存的话，App 重启后这些段会重新显示成「待转写」——用户看到的是
    /// 「还在排队」，实际是「已经失败且不会再自动试」。状态说错比不显示更糟。
    private var failuresURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("failures.json")
    }

    private init() {
        loadRevisionFloors()
        loadPendingDeletes()
        loadRecords()
        loadFailures()
    }

    // MARK: 统计

    var pendingCount: Int { items.filter { $0.status == .pending }.count }
    var transcribedCount: Int { items.filter { $0.status == .transcribed }.count }
    var partialCount: Int { items.filter { $0.status == .partial }.count }
    var failedCount: Int { items.filter { $0.status == .failed }.count }
    /// 已经出了文字（完整或部分）的段数
    var textedCount: Int { transcribedCount + partialCount }

    /// 某一段当前的转写记录（不存在说明还没成功转写过）
    func record(for segmentID: String) -> TranscriptRecord? {
        records[segmentID]
    }
    var totalBytes: Int { items.reduce(0) { $0 + $1.bytes } }
    var totalDuration: Double { items.reduce(0) { $0 + $1.duration } }

    /// 有录音的日期（按当地时区取当天零点）。日历上拿它画小圆点。
    var markedDays: Set<Date> {
        let calendar = Calendar.current
        return Set(items.map { calendar.startOfDay(for: $0.startedAt) })
    }

    /// 某一天的全部录音，按时间从最新到最早排列。
    func items(on day: Date) -> [Item] {
        let calendar = Calendar.current
        return items
            .filter { calendar.isDate($0.startedAt, inSameDayAs: day) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    func counts(on day: Date) -> (total: Int, transcribed: Int) {
        let list = items(on: day)
        return (list.count, list.filter { $0.status == .transcribed }.count)
    }

    // MARK: 刷新

    func reload() {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: inbox,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
            )
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        } catch {
            // X06：扫描失败保留上次可信列表，等待下次重试；不把失败解释成录音已全部删除
            readState = .failed(error.localizedDescription)
            LinkLog.write("手机：录音目录读取失败，保留上次索引（\(DiagnosticLogParser.errorCode(error))）")
            return
        }
        readState = .loaded

        var list: [Item] = []
        list.reserveCapacity(files.count)
        var nextCache: [String: CachedFileMeta] = [:]
        nextCache.reserveCapacity(files.count)

        for url in files {
            let id = url.lastPathComponent
            let sidecar = url.deletingPathExtension().appendingPathExtension("json")
            let fileValues = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let fileSize = Int64(fileValues?.fileSize ?? 0)
            let fileMtime = fileValues?.contentModificationDate ?? Date(timeIntervalSince1970: 0)
            let sidecarValues = try? sidecar.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sidecarSize = Int64(sidecarValues?.fileSize ?? 0)
            let sidecarMtime = sidecarValues?.contentModificationDate ?? Date(timeIntervalSince1970: 0)

            let meta: CachedFileMeta
            if let cached = fileMetaCache[id],
               cached.fileSize == fileSize, cached.fileMtime == fileMtime,
               cached.sidecarSize == sidecarSize, cached.sidecarMtime == sidecarMtime {
                meta = cached
            } else {
                meta = scanFile(
                    url: url, id: id, sidecar: sidecar,
                    fileSize: fileSize, fileMtime: fileMtime,
                    sidecarSize: sidecarSize, sidecarMtime: sidecarMtime
                )
            }
            nextCache[id] = meta

            // R02-A：同 ID 文件被替换时，旧转写立即失去当前有效身份（不再展示旧稿/旧摘要），
            // 等重新转写成功才恢复；旧记录保留在 transcripts.json 但不会绑定到新音频。
            let savedRecord = records[id]
            let recordIsCurrent: Bool = {
                guard let savedRecord else { return false }
                guard let stored = savedRecord.sourceDigest else {
                    // 历史记录没有源文件摘要：保留阅读能力，但不能证明与当前文件同源（review R3-06）
                    return true
                }
                // 有摘要但当前文件读不出摘要：无法证明仍是原件，按已替换处理
                guard let currentDigest = meta.digest else { return false }
                return stored == currentDigest
            }()
            let transcriptSourceVerified: Bool = {
                guard let savedRecord,
                      let stored = savedRecord.sourceDigest,
                      let currentDigest = meta.digest else { return false }
                return stored == currentDigest
            }()
            let replaced = savedRecord != nil && !recordIsCurrent
            let record = recordIsCurrent ? savedRecord : nil
            let failure = failures[id]
            var duration = meta.duration
            if duration <= 0, let record {
                duration = record.chunks.reduce(0) { $0 + $1.duration }
            } else if duration <= 0, let savedRecord {
                duration = savedRecord.chunks.reduce(0) { $0 + $1.duration }
            }

            let status: Status
            if let record {
                // false = 有缺口；nil 且带 revision = 新版「未核对」（活动检测与识别矛盾）。
                // 旧版记录（revision == nil）的 complete 也是 nil，仍显示「已转写」。
                if record.complete == false || (record.complete == nil && record.revision != nil) {
                    status = .partial
                } else {
                    status = .transcribed
                }
            } else if failure != nil {
                // X08：同 ID 替换后的新音频若转写失败，应显示失败而不是一直显示待转写
                status = .failed
            } else if replaced {
                // 文件内容已被替换，旧转写不再适用：视为待转写
                status = .pending
            } else {
                status = .pending
            }

            list.append(Item(
                id: id,
                url: url,
                startedAt: meta.startedAt,
                duration: duration,
                bytes: meta.bytes,
                status: status,
                text: record.map { $0.chunks.map(\.text).joined(separator: "\n") } ?? "",
                chunks: record?.chunks ?? [],
                engine: record?.engine,
                failure: failure,
                gaps: record?.gaps ?? [],
                revision: record?.revision ?? 0,
                complete: record?.complete,
                sessionID: meta.sessionID,
                sequence: meta.sequence,
                timelineSpans: meta.timelineSpans,
                wallEndedAt: meta.wallEndedAt,
                timeZoneID: meta.timeZoneID,
                schemaVersion: meta.schemaVersion,
                sourceDigest: meta.digest,
                recordReplaced: replaced,
                transcriptSourceVerified: transcriptSourceVerified
            ))
        }

        fileMetaCache = nextCache
        lastReload = Date()
        let sorted = list.sorted { $0.startedAt > $1.startedAt }
        // 只在内容真的变化时发布：否则每次 reload 都会让所有观察者（含 TopicStore 的整库索引）白跑一遍。
        if sorted != items {
            items = sorted
        }
    }

    /// 解析单段音频的磁盘元数据：sidecar 优先，时长缺失时用 AVAudioFile，摘要从整文件算出。
    /// 只在文件或 sidecar 的大小 / 修改时间变化（或首次扫描）时调用。
    private func scanFile(
        url: URL,
        id: String,
        sidecar: URL,
        fileSize: Int64,
        fileMtime: Date,
        sidecarSize: Int64,
        sidecarMtime: Date
    ) -> CachedFileMeta {
        // 三种时间来源，按可靠度降序：sidecar → 文件名 → 文件修改时间。
        // 文件名里带毫秒戳，所以「没有 sidecar」这次不是灾难，
        // 只是少了精确时长。
        var started = SegmentStamp.date(from: id) ?? fileMtime
        var duration = 0.0
        var bytes = Int(fileSize)
        var sessionID: UUID?
        var sequence: Int?
        var timelineSpans: [MediaTimeSpan]?
        var wallEndedAt: Date?
        var timeZoneID: String?
        var schemaVersion: Int?

        if let data = try? Data(contentsOf: sidecar),
           let descriptor = try? LinkPayload.decoder.decode(SegmentDescriptor.self, from: data) {
            started = descriptor.startedAt
            bytes = descriptor.bytes > 0 ? descriptor.bytes : Int(fileSize)
            duration = descriptor.duration
            sessionID = descriptor.sessionID
            sequence = descriptor.sequence
            timelineSpans = descriptor.timelineSpans
            wallEndedAt = descriptor.wallEndedAt
            timeZoneID = descriptor.timeZoneID
            schemaVersion = descriptor.schemaVersion
        }

        // sidecar 里的时长可能是 0（手表端连文件都读不出时也照发），
        // 那就自己解一遍；再不行就退回「所有句子时长之和」。
        if duration <= 0, let file = try? AVAudioFile(forReading: url) {
            let rate = file.processingFormat.sampleRate
            duration = rate > 0 ? Double(file.length) / rate : 0
        }

        return CachedFileMeta(
            fileSize: fileSize,
            fileMtime: fileMtime,
            sidecarSize: sidecarSize,
            sidecarMtime: sidecarMtime,
            startedAt: started,
            duration: duration,
            bytes: bytes,
            sessionID: sessionID,
            sequence: sequence,
            timelineSpans: timelineSpans,
            wallEndedAt: wallEndedAt,
            timeZoneID: timeZoneID,
            schemaVersion: schemaVersion,
            digest: TranscriptFingerprint.file(at: url)
        )
    }

    // MARK: 写入转写结果

    /// 保存一段转写。绝不静默用更差的新稿覆盖旧稿，也绝不用空记录覆盖读不出的历史：
    ///   1. 旧稿比新稿更值得保留（见 `TranscriptDowngradePolicy`）→ `.kept`；
    ///   2. 历史文件读不出且未被备份保护 → `.failed`（不覆盖原文件）；
    ///   3. 落盘失败 → 回滚内存、记为可见的失败状态并返回 `.failed`。
    /// `complete`：true 完整 / false 有缺口 / nil 未能核对（活动检测与识别结果矛盾）。
    @discardableResult
    func markTranscribed(
        _ segmentID: String,
        chunks: [TranscriptChunk],
        engine: String,
        gaps: [TranscriptGap] = [],
        complete: Bool? = true,
        sourceDigest: String? = nil,
        pipelineVersion: Int? = nil
    ) -> SaveOutcome {
        let old = records[segmentID]
        // 防降级只适用于「同一份音频」的转写：同 ID 但内容已替换（摘要不同）时
        // 旧稿不能压制新音频的转写（G03）。
        let sameSource: Bool = {
            guard let old, let newDigest = sourceDigest, let oldDigest = old.sourceDigest else { return false }
            return newDigest == oldDigest
        }()
        if let old, sameSource {
            let oldSnapshot = TranscriptDowngradePolicy.Snapshot(
                complete: old.complete,
                characters: old.textCharCount,
                gapSeconds: old.gapSeconds,
                pipelineVersion: old.pipelineVersion ?? 0
            )
            let newSnapshot = TranscriptDowngradePolicy.Snapshot(
                complete: complete,
                characters: chunks.reduce(0) { $0 + $1.text.count },
                gapSeconds: gaps.reduce(0) { $0 + $1.duration },
                pipelineVersion: pipelineVersion ?? 0
            )
            if TranscriptDowngradePolicy.shouldKeep(old: oldSnapshot, new: newSnapshot) {
                LinkLog.write("手机：\(segmentID) 新稿不如旧稿（旧 \(old.textCharCount) 字/缺口 \(String(format: "%.1f", old.gapSeconds))s/complete=\(String(describing: old.complete))，新 \(newSnapshot.characters) 字/缺口 \(String(format: "%.1f", newSnapshot.gapSeconds))s/complete=\(String(describing: complete))），保留旧稿")
                return .kept(old)
            }
        }
        // 版本号从「历史最高」继续递增，不因正文被删除归零（F01）。
        let previousFloor = revisionFloors[segmentID] ?? 0
        let nextRevision = max(old?.revision ?? 0, previousFloor) + 1
        let hadTombstone = pendingDeletes.contains(segmentID)
        let candidate = TranscriptRecord(
            segmentID: segmentID,
            chunks: chunks,
            engine: engine,
            finishedAt: Date(),
            revision: nextRevision,
            complete: complete,
            gaps: gaps,
            sourceDigest: sourceDigest,
            pipelineVersion: pipelineVersion
        )
        // 提交顺序：先让墓碑/版本号可靠落盘，再写正文，最后更新内存；
        // 任何一步失败都恢复旧状态并返回 .failed，不谎报保存成功（G05）。
        if hadTombstone {
            pendingDeletes.remove(segmentID)
            if !savePendingDeletes() {
                pendingDeletes.insert(segmentID)
                failures[segmentID] = "上次转写没有保存成功：删除清理标记写入失败"
                saveFailures()
                reload()
                return .failed("删除清理标记写入失败")
            }
        }
        revisionFloors[segmentID] = nextRevision
        if !saveRevisionFloors() {
            revisionFloors[segmentID] = previousFloor
            if hadTombstone { pendingDeletes.insert(segmentID); savePendingDeletes() }
            failures[segmentID] = "上次转写没有保存成功：历史版本号写入失败"
            saveFailures()
            reload()
            return .failed("历史版本号写入失败")
        }
        records[segmentID] = candidate
        failures.removeValue(forKey: segmentID)
        guard saveRecords() else {
            let reason = "transcripts.json 写入失败"
            if let old { records[segmentID] = old } else { records.removeValue(forKey: segmentID) }
            revisionFloors[segmentID] = previousFloor
            if hadTombstone { pendingDeletes.insert(segmentID); savePendingDeletes() }
            // 保存失败不能悄悄退回「待转写」：第一次保存失败要显示成失败（可重试），
            // 已有旧稿时保留旧稿但把原因记下来。
            failures[segmentID] = "上次转写没有保存成功：\(reason)"
            saveFailures()
            reload()
            return .failed(reason)
        }
        saveFailures()
        reload()
        return .saved(candidate)
    }

    func markFailed(_ segmentID: String, reason: String) {
        failures[segmentID] = reason
        saveFailures()
        reload()
    }

    /// 转写成功（或用户重试）后清掉旧的失败记录
    func clearFailure(_ segmentID: String) {
        guard failures.removeValue(forKey: segmentID) != nil else { return }
        saveFailures()
    }

    // MARK: 管理

    /// 删掉一段（音频、sidecar、转写记录一起）。手机是唯一副本，
    /// 所以界面上要二次确认——手表那份在同步完成后就删了。
    func delete(_ item: Item) {
        // 删除前先把历史版本下限可靠落下（含从旧正文补录的最高版本，G01）。
        let floor = max(revisionFloors[item.id] ?? 0, records[item.id]?.revision ?? 0)
        revisionFloors[item.id] = floor
        guard saveRevisionFloors() else {
            lastSaveError = "删除前未能保存历史版本号，已取消删除"
            return
        }
        // 先写墓碑再动音频：墓碑写不进去就不删，避免「音频没了、重启旧记录又回来」（G05）。
        pendingDeletes.insert(item.id)
        guard savePendingDeletes() else {
            pendingDeletes.remove(item.id)
            lastSaveError = "删除清理标记未能保存，已取消删除"
            return
        }
        do {
            try FileManager.default.removeItem(at: item.url)
        } catch {
            pendingDeletes.remove(item.id)
            savePendingDeletes()
            LinkLog.write("手机：删除 \(item.id) 音频失败 → \(DiagnosticLogParser.errorCode(error))，保留记录")
            lastSaveError = "删除 \(item.id) 失败：\(error.localizedDescription)"
            return
        }
        try? FileManager.default.removeItem(
            at: item.url.deletingPathExtension().appendingPathExtension("json")
        )
        // 作废该段正在排队/转写的旧任务，之后同 ID 重投按新文件处理（R04）。
        PhoneLink.shared.didDeleteAudio(item.id)
        records.removeValue(forKey: item.id)
        failures.removeValue(forKey: item.id)
        // 删除原件后主动清理派生副本与漫画缓存（review P1-09）
        AudioClipExporter.shared.cancel()
        ShareFileStore.removeAll()
        // 跨午夜录音涉及多天：按来源实际时间范围失效全部相关日期的漫画（review R2-06）。
        var invalidationCalendar = Calendar(identifier: .gregorian)
        invalidationCalendar.locale = Locale(identifier: "zh_CN")
        invalidationCalendar.timeZone = .current
        var affectedDays = DailyComicInvalidation.days(
            startedAt: item.startedAt,
            wallEndedAt: item.wallEndedAt,
            duration: item.duration,
            calendar: invalidationCalendar
        )
        // 再按话题句子归属补齐：跨午夜且时间范围未能覆盖的日子（review R2-06）
        let topicDays = TopicStore.shared.availableDays().filter { day in
            TopicStore.shared.sentences(on: day).contains { $0.audioSegmentID == item.id }
        }
        for day in topicDays where !affectedDays.contains(where: { invalidationCalendar.isDate($0, inSameDayAs: day) }) {
            affectedDays.append(invalidationCalendar.startOfDay(for: day))
        }
        DailyComicService.shared.invalidate(days: affectedDays)
        // 正文删除保存成功才清墓碑；失败则保留墓碑，重启后过滤旧记录（G05）。
        if saveRecords() {
            pendingDeletes.remove(item.id)
            savePendingDeletes()
            lastSaveError = nil
        } else {
            LinkLog.write("手机：删除 \(item.id) 后转写记录未保存成功，已留下删除墓碑，重启后不会恢复该记录")
            lastSaveError = "删除后转写记录未能保存，已留下清理标记"
        }
        saveFailures()
        reload()
    }

    /// 把一段转写成提醒事项的正文：带上原文，避免提醒列表里只剩一句标题
    func reminderContent(for item: Item) -> (title: String, notes: String) {
        let stamp = Self.dayFormatter.string(from: item.startedAt)
        let body: String
        if item.text.isEmpty {
            body = "（这段录音还没转写出文字）"
        } else {
            body = item.text
        }
        return (
            title: "听 \(stamp) 的录音",
            notes: "\(body)\n\n录音文件：\(item.id)"
        )
    }

    // MARK: sidecar

    /// 手机端落盘时补一个 sidecar，供之后重新解析。
    /// 手表发过来的是元数据字典，落到 Inbox 时如果不写下来，
    /// 下次开机就只能靠文件名猜时长了。
    /// 返回 nil 表示成功，否则返回失败原因（R01-C：调用方不能忽略写盘失败）。
    @discardableResult
    static func writeSidecar(_ descriptor: SegmentDescriptor, for url: URL) -> String? {
        let sidecar = url.deletingPathExtension().appendingPathExtension("json")
        guard let data = LinkPayload.pack(descriptor) else {
            LinkLog.write("手机：\(url.lastPathComponent) sidecar 编码失败，元数据未保存")
            return "sidecar 编码失败"
        }
        do {
            try data.write(to: sidecar, options: .atomic)
            return nil
        } catch {
            LinkLog.write("手机：\(url.lastPathComponent) sidecar 写入失败 → \(DiagnosticLogParser.errorCode(error))")
            return "sidecar 写入失败：\(error.localizedDescription)"
        }
    }

    /// 读取已落盘的 sidecar 描述对象（不存在或损坏返回 nil）。
    static func readSidecar(for url: URL) -> SegmentDescriptor? {
        let sidecar = url.deletingPathExtension().appendingPathExtension("json")
        guard let data = try? Data(contentsOf: sidecar) else { return nil }
        return try? LinkPayload.decoder.decode(SegmentDescriptor.self, from: data)
    }

    /// 合并 sidecar 元数据：已有字段不能被缺少元数据的新消息抹掉；新消息带来的**有效**字段优先。
    /// 重转（本地重新构造 descriptor）与重复投递都走这里，保证 sessionID/时间映射不丢失。
    /// R01-B：空数组、无效时区、非法映射不得覆盖已有有效值；同 ID 但内容摘要不同视为替换，
    /// 不继承旧音频的会话与时间映射。
    static func mergeSidecar(existing: SegmentDescriptor?, incoming: SegmentDescriptor) -> SegmentDescriptor {
        guard let existing, existing.id == incoming.id else { return incoming }
        if let oldDigest = existing.digest, let newDigest = incoming.digest, oldDigest != newDigest {
            // 同 ID 不同内容：旧映射不能沿用，以新文件为准
            return incoming
        }
        var merged = existing
        if incoming.duration.isFinite, incoming.duration > 0 { merged.duration = incoming.duration }
        if incoming.bytes > 0 { merged.bytes = incoming.bytes }
        if let digest = incoming.digest, !digest.isEmpty { merged.digest = digest }
        if let sessionID = incoming.sessionID { merged.sessionID = sessionID }
        if let sequence = incoming.sequence, sequence >= 0 { merged.sequence = sequence }
        if let wallEndedAt = incoming.wallEndedAt, wallEndedAt >= existing.startedAt.addingTimeInterval(-0.5) {
            merged.wallEndedAt = wallEndedAt
        }
        if let spans = incoming.timelineSpans, !spans.isEmpty,
           !ConversationTimeline(spans: spans).isEmpty {
            merged.timelineSpans = spans
        }
        if let zone = incoming.timeZoneID, !zone.isEmpty, TimeZone(identifier: zone) != nil {
            merged.timeZoneID = zone
        }
        if let schemaVersion = incoming.schemaVersion, schemaVersion > 0 {
            merged.schemaVersion = schemaVersion
        }
        return merged
    }

    // MARK: 持久化

    /// 逐条容错解码：一条记录损坏不应让整份转写历史被当成空。
    private struct LossyRecord: Decodable {
        let value: TranscriptRecord?
        init(from decoder: Decoder) throws {
            value = try? TranscriptRecord(from: decoder)
        }
    }

    private func loadRecords() {
        guard FileManager.default.fileExists(atPath: recordsURL.path) else {
            storeState = .absent
            return
        }
        guard let data = try? Data(contentsOf: recordsURL) else {
            // 文件在但读不出来：本次以空记录运行，但绝不把空记录写回去覆盖它。
            storeState = .unreadable
            LinkLog.write("手机：读取 transcripts.json 失败，本次以空记录启动，且不会覆盖原文件")
            return
        }
        if let list = try? LinkPayload.decoder.decode([TranscriptRecord].self, from: data) {
            var map: [String: TranscriptRecord] = [:]
            for record in list where !pendingDeletes.contains(record.segmentID) { map[record.segmentID] = record }
            records = map
            mergeRevisionFloors(from: map)
            storeState = .clean
            return
        }
        // 旧文件/部分损坏：逐条解，能用的尽量救回来。
        do {
            let lossy = try LinkPayload.decoder.decode([LossyRecord].self, from: data)
            let recovered = lossy.compactMap(\.value)
            guard !recovered.isEmpty else {
                storeState = .unreadable
                LinkLog.write("手机：transcripts.json 整表与逐条解码都失败（\(lossy.count) 条），本次不覆盖原文件")
                return
            }
            var map: [String: TranscriptRecord] = [:]
            for record in recovered where !pendingDeletes.contains(record.segmentID) { map[record.segmentID] = record }
            records = map
            mergeRevisionFloors(from: map)
            let dropped = lossy.count - recovered.count
            storeState = dropped > 0 ? .recovered(kept: recovered.count, dropped: dropped) : .clean
            LinkLog.write("手机：transcripts.json 整表解码失败，逐条救回 \(recovered.count)/\(lossy.count) 条")
        } catch {
            storeState = .unreadable
            LinkLog.write("手机：transcripts.json 无法解码 → \(DiagnosticLogParser.errorCode(error))，本次以空记录启动且不覆盖原文件")
        }
    }

    /// 覆盖前把原始历史文件原样留一份；失败则不允许覆盖。
    /// 文件名带时间戳：连续两次历史损坏时，不删上一次留下的备份。
    private func backupOriginalRecords() -> Bool {
        let backup = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("transcripts.recovery-backup-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.copyItem(at: recordsURL, to: backup)
            LinkLog.write("手机：transcripts.json 原文件已备份到 \(backup.lastPathComponent)")
            return true
        } catch {
            LinkLog.write("手机：transcripts.json 备份失败 → \(DiagnosticLogParser.errorCode(error))，拒绝覆盖历史文件")
            return false
        }
    }

    @discardableResult
    private func saveRecords() -> Bool {
        switch TranscriptStorePolicy.decide(storeState) {
        case .refuse:
            LinkLog.write("手机：transcripts.json 上次读取失败，拒绝覆盖原文件（新稿未落盘）")
            return false
        case .writeAfterBackup:
            guard backupOriginalRecords() else { return false }
        case .write:
            break
        }
        let list = records.values.sorted { $0.finishedAt < $1.finishedAt }
        guard let data = try? LinkPayload.encoder.encode(list) else {
            LinkLog.write("手机：transcripts.json 编码失败")
            return false
        }
        do {
            try data.write(to: recordsURL, options: .atomic)
            storeState = .clean
            return true
        } catch {
            LinkLog.write("手机：transcripts.json 写入失败 → \(DiagnosticLogParser.errorCode(error))")
            lastSaveError = "转写记录未能保存：\(error.localizedDescription)"
            return false
        }
    }

    private func loadFailures() {
        guard FileManager.default.fileExists(atPath: failuresURL.path) else { return }
        guard let data = try? Data(contentsOf: failuresURL),
              let map = try? LinkPayload.decoder.decode([String: String].self, from: data) else {
            failuresReadOnly = true
            lastSaveError = "失败记录读取失败，暂不覆盖原文件"
            return
        }
        failures = map
    }

    private func loadPendingDeletes() {
        guard let data = try? Data(contentsOf: pendingDeletesURL),
              let list = try? LinkPayload.decoder.decode([String].self, from: data)
        else { return }
        pendingDeletes = Set(list)
    }

    private func loadRevisionFloors() {
        guard FileManager.default.fileExists(atPath: revisionFloorsURL.path) else { return }
        guard let data = try? Data(contentsOf: revisionFloorsURL),
              let map = try? LinkPayload.decoder.decode([String: Int].self, from: data) else {
            revisionFloorsReadFailed = true
            lastSaveError = "历史版本号读取失败，暂停写入以防版本回退"
            return
        }
        revisionFloors = map
    }

    /// 把已加载正文里的最高版本并入历史下限（旧版没有独立版本文件时靠它迁移，G01）。
    private func mergeRevisionFloors(from map: [String: TranscriptRecord]) {
        var changed = false
        for (id, record) in map {
            let revision = record.revision ?? 0
            if revision > (revisionFloors[id] ?? 0) {
                revisionFloors[id] = revision
                changed = true
            }
        }
        if changed { _ = saveRevisionFloors() }
    }

    @discardableResult
    private func saveRevisionFloors() -> Bool {
        guard !revisionFloorsReadFailed else { return false }
        guard let data = try? LinkPayload.encoder.encode(revisionFloors) else {
            lastSaveError = "历史版本号无法编码"
            return false
        }
        do {
            try data.write(to: revisionFloorsURL, options: .atomic)
            return true
        } catch {
            LinkLog.write("手机：历史版本号写入失败 → \(DiagnosticLogParser.errorCode(error))")
            lastSaveError = "历史版本号未能保存：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    private func savePendingDeletes() -> Bool {
        guard let data = try? LinkPayload.encoder.encode(Array(pendingDeletes)) else {
            lastSaveError = "删除清理标记无法编码"
            return false
        }
        do {
            try data.write(to: pendingDeletesURL, options: .atomic)
            return true
        } catch {
            LinkLog.write("手机：删除墓碑写入失败 → \(DiagnosticLogParser.errorCode(error))")
            lastSaveError = "删除清理未能保存：\(error.localizedDescription)"
            return false
        }
    }

    /// 保存失败原因：返回是否真的落盘；失败时把原因挂到 `lastSaveError` 给界面持续提示（R10）。
    @discardableResult
    private func saveFailures() -> Bool {
        guard !failuresReadOnly else { return false }
        guard let data = try? LinkPayload.encoder.encode(failures) else {
            lastSaveError = "失败原因无法编码"
            return false
        }
        do {
            try data.write(to: failuresURL, options: .atomic)
            return true
        } catch {
            LinkLog.write("手机：failures.json 写入失败 → \(DiagnosticLogParser.errorCode(error))")
            lastSaveError = "转写失败原因未能保存：\(error.localizedDescription)"
            return false
        }
    }

    /// 界面上给识别引擎看的标签。
    /// `speech-analyzer` = iOS 26 的端侧长音频模型（SpeechTranscriber），
    /// `on-device` = 旧端侧模型（SFSpeechRecognizer），`server` = 系统服务。
    static func engineLabel(_ engine: String?) -> String? {
        guard let engine else { return nil }
        switch engine {
        case "whisperkit-large-v3": return "WhisperKit 本机识别"
        case "speech-analyzer", "on-device": return "本机识别"
        case "server": return "系统识别"
        case "injected": return "注入（非识别）"
        default: return engine
        }
    }

    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 HH:mm"
        return formatter
    }()
}

/// 手机端落盘目录的唯一真源。
///
/// 名字绝不能是 `Inbox`：iOS 把 `Documents/Inbox` 当作 WCSession 自己的投递区，
/// 里面会出现 `com.apple.watchconnectivity/<UUID>/FileMetadata/contents.index`。
/// 往同一目录写自有文件会报「没权限写入 Inbox」，真机上正是这个错误让三段音频全部落盘失败。
enum PhoneStorage {
    static var received: URL {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Received", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                let ns = error as NSError
                LinkLog.write("手机：Received 建目录失败 → \(ns.domain)#\(ns.code)")
            }
        }
        return directory
    }
}
