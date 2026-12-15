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

    enum Status {
        case pending
        case transcribed
        case failed

        var label: String {
            switch self {
            case .pending: return "待转写"
            case .transcribed: return "已转写"
            case .failed: return "转写失败"
            }
        }
    }

    struct Item: Identifiable {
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
    }

    /// 持久化用的转写记录。只存成功的：失败可以重试，存下来只会让
    /// 「这条到底还试不试」变成一个需要用户决定的问题。
    struct TranscriptRecord: Codable {
        let segmentID: String
        let chunks: [TranscriptChunk]
        let engine: String
        let finishedAt: Date
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var lastReload: Date?

    private var records: [String: TranscriptRecord] = [:]
    private var failures: [String: String] = [:]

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
        loadRecords()
        loadFailures()
    }

    // MARK: 统计

    var pendingCount: Int { items.filter { $0.status == .pending }.count }
    var transcribedCount: Int { items.filter { $0.status == .transcribed }.count }
    var failedCount: Int { items.filter { $0.status == .failed }.count }
    var totalBytes: Int { items.reduce(0) { $0 + $1.bytes } }
    var totalDuration: Double { items.reduce(0) { $0 + $1.duration } }

    /// 有录音的日期（按当地时区取当天零点）。日历上拿它画小圆点。
    var markedDays: Set<Date> {
        let calendar = Calendar.current
        return Set(items.map { calendar.startOfDay(for: $0.startedAt) })
    }

    /// 某一天的全部录音，按时间正序——同一天的顺序就是实际说话顺序
    func items(on day: Date) -> [Item] {
        let calendar = Calendar.current
        return items
            .filter { calendar.isDate($0.startedAt, inSameDayAs: day) }
            .sorted { $0.startedAt < $1.startedAt }
    }

    func counts(on day: Date) -> (total: Int, transcribed: Int) {
        let list = items(on: day)
        return (list.count, list.filter { $0.status == .transcribed }.count)
    }

    // MARK: 刷新

    func reload() {
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: inbox,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        )) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        var list: [Item] = []
        list.reserveCapacity(files.count)

        for url in files {
            let id = url.lastPathComponent
            let sidecar = url.deletingPathExtension().appendingPathExtension("json")
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

            // 三种时间来源，按可靠度降序：sidecar → 文件名 → 文件修改时间。
            // 文件名里带毫秒戳，所以「没有 sidecar」这次不是灾难，
            // 只是少了精确时长。
            var started = SegmentStamp.date(from: id)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? Date(timeIntervalSince1970: 0)
            var duration = 0.0
            var bytes = size

            if let data = try? Data(contentsOf: sidecar),
               let descriptor = try? LinkPayload.decoder.decode(SegmentDescriptor.self, from: data) {
                started = descriptor.startedAt
                bytes = descriptor.bytes > 0 ? descriptor.bytes : size
                duration = descriptor.duration
            }

            // sidecar 里的时长可能是 0（手表端连文件都读不出时也照发），
            // 那就自己解一遍；再不行就退回「所有句子时长之和」。
            if duration <= 0, let file = try? AVAudioFile(forReading: url) {
                let rate = file.processingFormat.sampleRate
                duration = rate > 0 ? Double(file.length) / rate : 0
            }

            let record = records[id]
            let failure = failures[id]
            if duration <= 0, let record {
                duration = record.chunks.reduce(0) { $0 + $1.duration }
            }

            let status: Status
            if record != nil {
                status = .transcribed
            } else if failure != nil {
                status = .failed
            } else {
                status = .pending
            }

            list.append(Item(
                id: id,
                url: url,
                startedAt: started,
                duration: duration,
                bytes: bytes,
                status: status,
                text: record.map { $0.chunks.map(\.text).joined(separator: "\n") } ?? "",
                chunks: record?.chunks ?? [],
                engine: record?.engine,
                failure: failure
            ))
        }

        items = list.sorted { $0.startedAt > $1.startedAt }
        lastReload = Date()
    }

    // MARK: 写入转写结果

    func markTranscribed(_ segmentID: String, chunks: [TranscriptChunk], engine: String) {
        records[segmentID] = TranscriptRecord(
            segmentID: segmentID,
            chunks: chunks,
            engine: engine,
            finishedAt: Date()
        )
        failures.removeValue(forKey: segmentID)
        saveRecords()
        saveFailures()
        reload()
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
        try? FileManager.default.removeItem(at: item.url)
        try? FileManager.default.removeItem(
            at: item.url.deletingPathExtension().appendingPathExtension("json")
        )
        records.removeValue(forKey: item.id)
        failures.removeValue(forKey: item.id)
        saveRecords()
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
    static func writeSidecar(_ descriptor: SegmentDescriptor, for url: URL) {
        let sidecar = url.deletingPathExtension().appendingPathExtension("json")
        guard let data = LinkPayload.pack(descriptor) else { return }
        try? data.write(to: sidecar, options: .atomic)
    }

    // MARK: 持久化

    private func loadRecords() {
        guard let data = try? Data(contentsOf: recordsURL),
              let list = try? LinkPayload.decoder.decode([TranscriptRecord].self, from: data)
        else { return }

        // 不用 `Dictionary(uniqueKeysWithValues:)`：文件被写过两次时它会直接崩，
        // 而这种文件损坏恰恰最需要容错。
        var map: [String: TranscriptRecord] = [:]
        for record in list { map[record.segmentID] = record }
        records = map
    }

    private func saveRecords() {
        let list = records.values.sorted { $0.finishedAt < $1.finishedAt }
        guard let data = try? LinkPayload.encoder.encode(list) else { return }
        try? data.write(to: recordsURL, options: .atomic)
    }

    private func loadFailures() {
        guard let data = try? Data(contentsOf: failuresURL),
              let map = try? LinkPayload.decoder.decode([String: String].self, from: data)
        else { return }
        failures = map
    }

    private func saveFailures() {
        guard let data = try? LinkPayload.encoder.encode(failures) else { return }
        try? data.write(to: failuresURL, options: .atomic)
    }

    /// 界面上给识别引擎看的标签。
    /// `speech-analyzer` = iOS 26 的端侧长音频模型（SpeechTranscriber），
    /// `on-device` = 旧端侧模型（SFSpeechRecognizer），`server` = 系统服务。
    static func engineLabel(_ engine: String?) -> String? {
        guard let engine else { return nil }
        switch engine {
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
                LinkLog.write("手机：Received 建目录失败 → \(ns.domain)#\(ns.code) \(ns.localizedDescription)")
            }
        }
        return directory
    }
}
