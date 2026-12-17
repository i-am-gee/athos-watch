import AVFoundation
import Foundation

// 录音文件写入层回归（macOS 命令行，真实文件系统 + 真实 AVAudioFile/AAC 写入）：
//   swiftc -O Shared/Domain/*.swift Shared/Transport/*.swift Sources/UI/WatchCopy.swift \
//     Sources/UI/WatchPolicy.swift Sources/Audio/SegmentWriter.swift Sources/Audio/MP4Compactor.swift \
//     Sources/Audio/SonicGate.swift Tests/segment/main.swift -o build-tools/segmentcheck

var checks = 0
var failures = 0

func check(_ label: String, _ passed: Bool, _ detail: String = "") {
    checks += 1
    if !passed { failures += 1 }
    let mark = passed ? "PASS" : "FAIL"
    print("  \(mark)  \(label)\(detail.isEmpty ? "" : "   ← \(detail)")")
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("athos-segmentcheck-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }

let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

func makeBuffer(seconds: Double) -> AVAudioPCMBuffer {
    let frames = AVAudioFrameCount(16_000 * seconds)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    let channel = buffer.floatChannelData![0]
    for index in 0..<Int(frames) {
        channel[index] = Float(0.05 * sin(2 * Double.pi * 440 * Double(index) / 16_000))
    }
    return buffer
}

func readingOf(_ event: GateEvent) -> GateReading {
    switch event {
    case .level(let r), .opened(let r), .closed(let r), .rotated(let r):
        return r
    }
}

func contents(_ dir: URL) -> [String] {
    ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
}

func freshDir(_ name: String) -> URL {
    let dir = root.appendingPathComponent(name, isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - P0-01：`.writing` 占位先于音频文件建立，创建失败必须阻止写入

print("---------------------------------------------")
print("占位标记（P0-01 / 场景 3）")

do {
    let dir = freshDir("marker-fail")
    var threw = false
    do {
        _ = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failMarkerCreation: true))
    } catch {
        threw = true
    }
    check("占位创建失败：初始化抛错，writer 不进入正常写入流程", threw)
    check("占位创建失败：目录不留下音频文件或占位", contents(dir).isEmpty, "\(contents(dir))")
}

do {
    let dir = freshDir("marker-first")
    let writer = try SegmentWriter(directory: dir, format: format)
    let during = contents(dir)
    check("写入期间同时存在 .m4a 与 .writing 占位",
          during.contains { $0.hasSuffix(".m4a") } && during.contains { $0.hasSuffix(".writing") },
          "\(during)")
    writer.write(makeBuffer(seconds: 1.2))
    let outcome = writer.close()
    if case .saved(let info) = outcome {
        check("正常收尾：sidecar 写入、占位摘除、文件完整",
              fm.fileExists(atPath: info.url.path)
              && fm.fileExists(atPath: info.url.deletingPathExtension().appendingPathExtension("json").path)
              && !fm.fileExists(atPath: info.url.appendingPathExtension("writing").path)
              && info.bytes > 0 && info.duration > 1.0,
              "bytes=\(info.bytes) duration=\(info.duration)")
        let sidecar = info.url.deletingPathExtension().appendingPathExtension("json")
        if let data = try? Data(contentsOf: sidecar),
           let decoded = try? LinkPayload.decoder.decode(SegmentInfo.self, from: data) {
            check("sidecar 可解码且字节数一致", decoded.bytes == info.bytes && abs(decoded.duration - info.duration) < 0.001)
        } else {
            check("sidecar 可解码且字节数一致", false, "无法解码")
        }
    } else {
        check("正常收尾返回 saved", false, "\(outcome)")
    }
}

// MARK: - P0-R2-01：首次写入即失败 / 部分写入后失败 / 收尾属性读取失败

print("---------------------------------------------")
print("写盘失败分类与原件保护（P0-R2-01 / 场景 1、2）")

do {
    let dir = freshDir("first-flush-fail")
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failFlushFromIndex: 1))
    writer.write(makeBuffer(seconds: 1.2))
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    check("首次写入即失败：分类为 nothingWritten", issue == .nothingWritten)
    check("首次写入即失败：清理空残片与占位", contents(dir).isEmpty, "\(contents(dir))")
    check("首次写入即失败：framesWritten 为 0（失败缓冲不计入时长）", writer.framesWritten == 0, "\(writer.framesWritten)")
}

do {
    let dir = freshDir("partial-after-success")
    // 每次 write(0.25s) 累积到 0.5s 触发一次 flush；第 3 次 flush 起失败。
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failFlushFromIndex: 3))
    for _ in 0..<8 { writer.write(makeBuffer(seconds: 0.25)) }   // 2.0s → 前两次 flush 成功，之后失败
    check("部分失败：writeFailed 已标记", writer.writeFailed)
    let succeededFrames = writer.framesWritten
    check("部分失败：已成功写入帧数计为前两次 flush（约 1.0s）",
          succeededFrames == 16_000, "frames=\(succeededFrames)")
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    check("部分写入后失败：分类为 partialWritePreserved", issue == .partialWritePreserved, "\(outcome)")
    let files = contents(dir)
    let audio = files.filter { $0.hasSuffix(".m4a") }
    check("部分写入后失败：原件保留（不是空文件）",
          audio.count == 1 && ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(audio[0]).path)[.size] as? NSNumber)?.intValue ?? 0) > 0,
          "\(files)")
    check("部分写入后失败：不写 sidecar（不当成完整片段登记/自动发送）", !files.contains { $0.hasSuffix(".json") })
    check("部分写入后失败：摘除占位使其在本地可见", !files.contains { $0.hasSuffix(".writing") })
    check("部分失败文案：保留可恢复内容", SegmentSaveIssuePolicy.message(.partialWritePreserved) == "部分录音未能保存，已保留可恢复内容。")
}

do {
    let dir = freshDir("attr-unavailable")
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failAttributeRead: true))
    writer.write(makeBuffer(seconds: 1.2))
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    check("属性读取失败：分类为 fileInfoUnavailable（非空文件）", issue == .fileInfoUnavailable, "\(outcome)")
    let files = contents(dir)
    check("属性读取失败：原件保留且不误删",
          files.contains { $0.hasSuffix(".m4a") } && !files.contains { $0.hasSuffix(".writing") },
          "\(files)")
    check("属性读取失败：不写 sidecar", !files.contains { $0.hasSuffix(".json") })
}

do {
    let dir = freshDir("empty-no-write")
    let writer = try SegmentWriter(directory: dir, format: format)
    let outcome = writer.close()
    var isEmpty = false
    if case .empty = outcome { isEmpty = true }
    check("从未写入：分类为 empty 并清理占位与空文件", isEmpty && contents(dir).isEmpty, "\(contents(dir))")
}

// MARK: - P1-R2-03：中断恢复保留切片进度

print("---------------------------------------------")
print("中断恢复的切片进度（P1-R2-03 / 场景 9、10）")

do {
    var config = SonicGateConfig()
    config.maxSegmentSeconds = 600
    let gate = SonicGate(config: config)
    let frame = [Float](repeating: 0, count: 320) // 20ms @ 16k
    var last: GateReading?
    // 推进到 599.9 秒
    for _ in 0..<29_995 { last = readingOf(gate.process(frame: frame, sampleRate: 16_000)) }
    let beforeInterrupt = last?.chunkSeconds ?? -1
    gate.resetForResume()
    let afterResume = readingOf(gate.process(frame: frame, sampleRate: 16_000))
    check("中断前切片墙钟进度接近整片", beforeInterrupt > 599.8 && beforeInterrupt < 600.0, "\(beforeInterrupt)")
    check("中断恢复后保留切片进度（不归零）", afterResume.chunkSeconds > beforeInterrupt, "\(afterResume.chunkSeconds)")
    // 接近 600 秒时恢复后应很快触发切片轮换，而不是再等 10 分钟
    var rotated = false
    for _ in 0..<10 {
        if case .rotated = gate.process(frame: frame, sampleRate: 16_000) { rotated = true; break }
    }
    check("临近十分钟中断恢复后仍按原边界轮换切片", rotated)
    check("中断恢复后门控状态为 idle（需重新检测人声）", gate.state == .idle)

    let gate2 = SonicGate(config: config)
    for _ in 0..<60 { _ = readingOf(gate2.process(frame: frame, sampleRate: 16_000)) }
    gate2.reset()
    let afterReset = readingOf(gate2.process(frame: frame, sampleRate: 16_000))
    check("完全重置仍清零切片进度（新会话）", afterReset.chunkSeconds < 0.05, "\(afterReset.chunkSeconds)")
}

// MARK: - 第三轮整改：恢复保护、收尾分类、发送资格与删除确认（P0-R3-01 / P1-R3-02）

print("---------------------------------------------")
print("恢复保护与收尾完整判定（P0-R3-01 / P1-R3-02 / 场景 1–4、10、12）")

func sizeOf(_ url: URL) -> Int {
    (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
}

// 场景 1：部分写入失败 → .recovery 持久保护；模拟闲置 301 秒 + 重启清扫 + 同步资格
do {
    let dir = freshDir("recovery-partial")
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failFlushFromIndex: 3))
    for _ in 0..<8 { writer.write(makeBuffer(seconds: 0.25)) }
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    let files = contents(dir)
    let audio = dir.appendingPathComponent(files.first { $0.hasSuffix(".m4a") } ?? "missing")
    check("场景1：部分写入失败分类为 partialWritePreserved", issue == .partialWritePreserved, "\(outcome)")
    check("场景1：原件保留且已建立 .recovery 恢复标记", fm.fileExists(atPath: audio.path) && SegmentFilePolicy.isRecoverable(audio), "\(files)")
    check("场景1：无 JSON、无残留 .writing", !files.contains { $0.hasSuffix(".json") || $0.hasSuffix(".writing") }, "\(files)")
    check("场景1：待恢复文件被排除在发送资格之外",
          !SegmentSendPolicy.isEligible(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)))
    // 模拟闲置 301 秒
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-301)], ofItemAtPath: audio.path)
    SegmentWriter.sweepStaleMarkers(in: dir)   // 模拟重启：只清 .writing，不动 .recovery
    // 注意：同一个 URL 实例的 resourceValues 会缓存，这里用 FileManager 直接读磁盘上的 mtime
    let modified1 = (try? fm.attributesOfItem(atPath: audio.path)[.modificationDate]) as? Date ?? Date()
    let idle = Date().timeIntervalSince(modified1)
    check("场景1：闲置超过 300 秒且经重启清扫后恢复保护仍有效",
          idle > 300 && SegmentFilePolicy.isRecoverable(audio) && fm.fileExists(atPath: audio.path), "idle=\(idle)")
    check("场景1：闲置 301 秒后同步资格仍为 false（不会被当历史残留补发）",
          !SegmentSendPolicy.isEligible(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)))
    // 场景 3：待恢复文件即便收到匹配字节数与摘要的回执，自动清理仍被拒绝、原件保留
    let local = TranscriptFingerprint.file(at: audio)
    check("场景3：本地指纹可计算（回执校验链成立前提）", local != nil)
    let purgeAllowed = SegmentSendPolicy.canAutoPurge(
        isWriting: SegmentFilePolicy.isActivelyWriting(audio),
        isRecovery: SegmentFilePolicy.isRecoverable(audio)
    )
    check("场景3：待恢复文件收到匹配回执仍拒绝自动清理，原件保留",
          !purgeAllowed && fm.fileExists(atPath: audio.path) && sizeOf(audio) > 0)
    // 手动删除：仍可删除，并一并清理 .recovery 标记
    let manual = SegmentFileDeletion.delete(audioURL: audio)
    check("场景1/3：待恢复文件可手动删除，音频与 .recovery 标记一并清除",
          manual == .deleted && !fm.fileExists(atPath: audio.path)
          && !fm.fileExists(atPath: SegmentFilePolicy.recoveryMarkerURL(for: audio).path))
}

// 场景 4：真正无保护标记的历史强杀残留（无 JSON、无 .writing、无 .recovery）闲置 301 秒仍补发
do {
    let dir = freshDir("legacy-residue")
    let audio = dir.appendingPathComponent("seg-20260101-000000-000.m4a")
    fm.createFile(atPath: audio.path, contents: Data(repeating: 0x11, count: 64))
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-301)], ofItemAtPath: audio.path)
    SegmentWriter.sweepStaleMarkers(in: dir)
    let idle = Date().timeIntervalSince((try? audio.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date())
    let eligible = SegmentSendPolicy.isEligible(
        isWriting: SegmentFilePolicy.isActivelyWriting(audio),
        isRecovery: SegmentFilePolicy.isRecoverable(audio)
    )
    check("场景4：历史强杀残留仍具备发送资格", eligible)
    check("场景4：闲置 >300 秒按原策略补发", idle > 300 && SegmentSendPolicy.shouldOfferLegacyResidue(idleSeconds: idle), "idle=\(idle)")
    check("场景4：刚写完 100 秒的无标记残留不提前补发", !SegmentSendPolicy.shouldOfferLegacyResidue(idleSeconds: 100))
}

// 场景 2：属性读取失败 → 保留并建立恢复保护；模拟重启后仍受保护
do {
    let dir = freshDir("recovery-attr")
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failAttributeRead: true))
    writer.write(makeBuffer(seconds: 1.2))
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    let files = contents(dir)
    let audio = dir.appendingPathComponent(files.first { $0.hasSuffix(".m4a") } ?? "missing")
    check("场景2：属性读取失败分类为 fileInfoUnavailable", issue == .fileInfoUnavailable, "\(outcome)")
    check("场景2：原件保留且已建立 .recovery 标记，无 JSON、无 .writing",
          SegmentFilePolicy.isRecoverable(audio) && !files.contains { $0.hasSuffix(".json") || $0.hasSuffix(".writing") }, "\(files)")
    SegmentWriter.sweepStaleMarkers(in: dir)   // 模拟重启
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-301)], ofItemAtPath: audio.path)
    check("场景2：重启后恢复保护仍有效，闲置 301 秒仍不进入发送资格",
          SegmentFilePolicy.isRecoverable(audio)
          && !SegmentSendPolicy.isEligible(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)))
}

// 场景 10 之一：恢复标记建立失败 → 保守保留 .writing（无 .recovery，不解除保护）
do {
    let dir = freshDir("recovery-marker-fail")
    let writer = try SegmentWriter(directory: dir, format: format,
                                   fault: SegmentWriterFault(failFlushFromIndex: 3, failRecoveryMarkerCreation: true))
    for _ in 0..<8 { writer.write(makeBuffer(seconds: 0.25)) }
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    let files = contents(dir)
    let audio = dir.appendingPathComponent(files.first { $0.hasSuffix(".m4a") } ?? "missing")
    check("恢复标记失败：仍归类为 partialWritePreserved 并保留原件", issue == .partialWritePreserved && sizeOf(audio) > 0, "\(outcome) \(files)")
    check("恢复标记失败：保守保留 .writing，不建立 .recovery",
          files.contains { $0.hasSuffix(".writing") } && !SegmentFilePolicy.isRecoverable(audio), "\(files)")
    check("恢复标记失败：仍被 .writing 保护，不具备发送/清理资格",
          !SegmentSendPolicy.isEligible(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio))
          && !SegmentSendPolicy.canAutoPurge(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)))

    // P0-R4-01 生命周期：同进程内再次开始录音（下一次 start() 会调用 sweepStaleMarkers），
    // 不得把保守保留的 `.writing` 当成历史残留无条件清掉。
    // 先模拟磁盘仍不可写（目录只读）：补建 `.recovery` 失败 → `.writing` 必须保留。
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    SegmentWriter.sweepStaleMarkers(in: dir)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    check("P0-R4-01：补建标记仍失败时，下一次清扫保留 .writing（继续受保护）",
          contents(dir).contains { $0.hasSuffix(".writing") } && !SegmentFilePolicy.isRecoverable(audio),
          "\(contents(dir))")
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-301)], ofItemAtPath: audio.path)
    let idleDuringFail = Date().timeIntervalSince((try fm.attributesOfItem(atPath: audio.path)[.modificationDate]) as? Date ?? Date())
    let eligibleDuringFail = SegmentSendPolicy.isEligible(
        isWriting: SegmentFilePolicy.isActivelyWriting(audio),
        isRecovery: SegmentFilePolicy.isRecoverable(audio)
    )
    check("P0-R4-01：补建失败 + 闲置 301 秒：仍不具备发送/清理资格",
          idleDuringFail > 300 && !eligibleDuringFail
          && !SegmentSendPolicy.canAutoPurge(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)),
          "idle=\(idleDuringFail)")

    // 磁盘恢复后下一次清扫（等同同进程再次录音或新进程启动）补建 `.recovery` 成功并摘掉 `.writing`，
    // 文件保持受保护，不会变成无标记残留。
    SegmentWriter.sweepStaleMarkers(in: dir)
    let afterSweep = contents(dir)
    check("P0-R4-01：下一次清扫成功补建 .recovery 并摘除 .writing",
          SegmentFilePolicy.isRecoverable(audio) && !afterSweep.contains { $0.hasSuffix(".writing") },
          "\(afterSweep)")
    check("P0-R4-01：补建后闲置 301 秒仍不具备发送/自动清理资格，原件保留",
          sizeOf(audio) > 0
          && !SegmentSendPolicy.isEligible(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio))
          && !SegmentSendPolicy.canAutoPurge(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)))
    // 匹配回执（真实路径：ReceiptPolicy + SegmentAutoPurge）也不得自动清理
    let digest = TranscriptFingerprint.file(at: audio)
    let localSize = sizeOf(audio)
    let verdict = ReceiptPolicy.verdict(audioURL: audio, receiptBytes: localSize, receiptDigest: digest, autoPurge: true)
    let purgeOutcome = SegmentAutoPurge.purge(audioURL: audio)
    check("P0-R4-01：补建恢复保护后，匹配字节与指纹的回执仍拒绝自动清理",
          verdict == .protectedLocal && purgeOutcome == .blocked && fm.fileExists(atPath: audio.path),
          "verdict=\(verdict) purge=\(purgeOutcome)")
}

// 场景 10 之二：sidecar 写入失败 → metadataWriteFailed，音频保留且建立恢复保护
do {
    let dir = freshDir("sidecar-fail")
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failSidecarWrite: true))
    writer.write(makeBuffer(seconds: 1.2))
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    let files = contents(dir)
    let audio = dir.appendingPathComponent(files.first { $0.hasSuffix(".m4a") } ?? "missing")
    check("JSON 落盘失败：分类为 metadataWriteFailed 而非 saved", issue == .metadataWriteFailed, "\(outcome)")
    check("JSON 落盘失败：音频保留、无 JSON、已建立 .recovery、无 .writing",
          sizeOf(audio) > 0 && !files.contains { $0.hasSuffix(".json") || $0.hasSuffix(".writing") }
          && SegmentFilePolicy.isRecoverable(audio), "\(files)")
    check("JSON 落盘失败：文案准确且不进入发送资格",
          SegmentSaveIssuePolicy.message(issue ?? .nothingWritten) == "录音已保留，但保存记录失败，暂未同步。"
          && !SegmentSendPolicy.isEligible(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)))
}

// 场景 10 之三：.writing 解除失败 → markerReleaseFailed，不误报完整保存
do {
    let dir = freshDir("marker-removal-fail")
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(failMarkerRemoval: true))
    writer.write(makeBuffer(seconds: 1.2))
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    let files = contents(dir)
    check("标记解除失败：分类为 markerReleaseFailed 而非 saved", issue == .markerReleaseFailed, "\(outcome)")
    check("标记解除失败：音频与 JSON 都在、.writing 仍在（当前会话不可见/不发送）",
          files.contains { $0.hasSuffix(".m4a") } && files.contains { $0.hasSuffix(".json") }
          && files.contains { $0.hasSuffix(".writing") }, "\(files)")
    check("标记解除失败：文案如实说明暂时无法显示且不承诺重开即恢复",
          SegmentSaveIssuePolicy.message(issue ?? .nothingWritten) == "录音已写入，但暂时无法在列表中显示。")
    // 重启清扫后文件恢复可见（JSON 完整）
    SegmentWriter.sweepStaleMarkers(in: dir)
    check("标记解除失败：重启清扫 .writing 后 JSON 仍在，文件可正常进入发送资格",
          contents(dir).contains { $0.hasSuffix(".json") } && !contents(dir).contains { $0.hasSuffix(".writing") })
}

// 场景 10 之四：非零但不可读的音频 → finalizePreserved，保留原件并建立恢复保护
do {
    let dir = freshDir("unreadable-audio")
    let writer = try SegmentWriter(directory: dir, format: format, fault: SegmentWriterFault(injectUnreadableAudio: true))
    writer.write(makeBuffer(seconds: 1.2))
    let outcome = writer.close()
    var issue: SegmentSaveIssue?
    if case .failed(let found) = outcome { issue = found }
    let files = contents(dir)
    let audio = dir.appendingPathComponent(files.first { $0.hasSuffix(".m4a") } ?? "missing")
    check("非零损坏音频：分类为 finalizePreserved 而非 saved", issue == .finalizePreserved, "\(outcome)")
    check("非零损坏音频：原件保留为非零文件且建立 .recovery，无 JSON、无 .writing",
          sizeOf(audio) > 0 && SegmentFilePolicy.isRecoverable(audio)
          && !files.contains { $0.hasSuffix(".json") || $0.hasSuffix(".writing") }, "\(files)")
    check("非零损坏音频：不具备发送资格", !SegmentSendPolicy.isEligible(isWriting: false, isRecovery: true))
}

// 场景 12：删除确认框 → 取消 / 失败 / 重试成功（真实文件 + 真实只读目录失败）
do {
    let dir = freshDir("delete-confirm-real")
    let audio = dir.appendingPathComponent("seg-del.m4a")
    let json = dir.appendingPathComponent("seg-del.json")
    let recovery = SegmentFilePolicy.recoveryMarkerURL(for: audio)
    fm.createFile(atPath: audio.path, contents: Data([1, 2, 3]))
    fm.createFile(atPath: json.path, contents: Data("{}".utf8))
    fm.createFile(atPath: recovery.path, contents: Data())

    var flow = DeleteConfirmationFlow()
    flow.request()
    flow.cancel()
    check("场景12：取消后确认框关闭且音频/JSON/恢复标记全部原样保留",
          !flow.isPresented && fm.fileExists(atPath: audio.path)
          && fm.fileExists(atPath: json.path) && fm.fileExists(atPath: recovery.path))

    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    flow.request()
    let failed = flow.confirm { SegmentFileDeletion.delete(audioURL: audio).succeeded }
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    check("场景12：确认删除但目录只读失败 → 如实返回 false，文件/JSON/恢复标记保留",
          !failed && fm.fileExists(atPath: audio.path) && fm.fileExists(atPath: json.path) && fm.fileExists(atPath: recovery.path))

    flow.request()
    let retried = flow.confirm { SegmentFileDeletion.delete(audioURL: audio) == .deleted }
    check("场景12：失败后重试确认成功 → 音频、JSON、恢复标记全部删除",
          retried && !fm.fileExists(atPath: audio.path) && !fm.fileExists(atPath: json.path) && !fm.fileExists(atPath: recovery.path))
}

// 第四轮：清扫语义（历史强杀残留保守转恢复保护；真正无标记残留仍补发）
do {
    let dir = freshDir("sweep-writing-crash")
    let audio = dir.appendingPathComponent("seg-20260101-010101-000.m4a")
    fm.createFile(atPath: audio.path, contents: Data(repeating: 0x22, count: 128))
    fm.createFile(atPath: audio.path + ".writing", contents: Data())
    SegmentWriter.sweepStaleMarkers(in: dir)
    check("清扫：无 JSON 的 `.writing` 残留转为 `.recovery` 保护，不再是无标记残留",
          SegmentFilePolicy.isRecoverable(audio) && !contents(dir).contains { $0.hasSuffix(".writing") }
          && !SegmentSendPolicy.isEligible(isWriting: SegmentFilePolicy.isActivelyWriting(audio), isRecovery: SegmentFilePolicy.isRecoverable(audio)),
          "\(contents(dir))")
    // 孤立 `.writing`（音频不存在）应被清理
    let orphan = dir.appendingPathComponent("gone.m4a.writing")
    fm.createFile(atPath: orphan.path, contents: Data())
    SegmentWriter.sweepStaleMarkers(in: dir)
    check("清扫：孤立 `.writing`（音频已不存在）直接删除", !fm.fileExists(atPath: orphan.path))
    // 有 JSON 的 `.writing`（仅上次解除占位失败）：直接摘占位恢复可见，不建恢复标记
    let complete = dir.appendingPathComponent("seg-20260101-020202-000.m4a")
    fm.createFile(atPath: complete.path, contents: Data(repeating: 0x33, count: 96))
    fm.createFile(atPath: complete.path + ".writing", contents: Data())
    fm.createFile(atPath: dir.appendingPathComponent("seg-20260101-020202-000.json").path, contents: Data("{}".utf8))
    SegmentWriter.sweepStaleMarkers(in: dir)
    check("清扫：完整文件（有 JSON）只摘 `.writing`，不误加 `.recovery`",
          !fm.fileExists(atPath: complete.path + ".writing") && !SegmentFilePolicy.isRecoverable(complete)
          && SegmentSendPolicy.isEligible(isWriting: false, isRecovery: false))
}

// 第四轮回执与自动清理真实入口（ReceiptPolicy + SegmentAutoPurge，真实文件最终状态）
do {
    let dir = freshDir("receipt-purge")
    let audio = dir.appendingPathComponent("seg-receipt.m4a")
    let json = dir.appendingPathComponent("seg-receipt.json")
    fm.createFile(atPath: audio.path, contents: Data(repeating: 0x44, count: 300))
    fm.createFile(atPath: json.path, contents: Data("{}".utf8))
    let bytes = sizeOf(audio)
    let digest = TranscriptFingerprint.file(at: audio)

    check("回执：字节数为 0 判为无效", ReceiptPolicy.verdict(audioURL: audio, receiptBytes: 0, receiptDigest: digest, autoPurge: true) == .invalidBytes)
    check("回执：字节数不符保留原件", ReceiptPolicy.verdict(audioURL: audio, receiptBytes: bytes + 1, receiptDigest: digest, autoPurge: true) == .sizeMismatch)
    check("回执：无摘要或摘要不符保留原件",
          ReceiptPolicy.verdict(audioURL: audio, receiptBytes: bytes, receiptDigest: nil, autoPurge: true) == .digestMissingOrMismatch
          && ReceiptPolicy.verdict(audioURL: audio, receiptBytes: bytes, receiptDigest: "bad", autoPurge: true) == .digestMissingOrMismatch)
    check("回执：匹配但关闭自动清理 → keptByPreference", ReceiptPolicy.verdict(audioURL: audio, receiptBytes: bytes, receiptDigest: digest, autoPurge: false) == .keptByPreference)
    check("回执：匹配且开启自动清理 → purgeAllowed", ReceiptPolicy.verdict(audioURL: audio, receiptBytes: bytes, receiptDigest: digest, autoPurge: true) == .purgeAllowed)
    let purged = SegmentAutoPurge.purge(audioURL: audio)
    check("自动清理入口：可清理文件删除成功，音频与 JSON 均删除", purged == .purged && !fm.fileExists(atPath: audio.path) && !fm.fileExists(atPath: json.path))
    check("自动清理入口：已缺失返回 missing", SegmentAutoPurge.purge(audioURL: audio) == .missing)

    // 写入中/待恢复：即使字节与指纹匹配也保留
    let recoveryAudio = dir.appendingPathComponent("seg-recovery.m4a")
    fm.createFile(atPath: recoveryAudio.path, contents: Data(repeating: 0x55, count: 200))
    fm.createFile(atPath: SegmentFilePolicy.recoveryMarkerURL(for: recoveryAudio).path, contents: Data())
    let rBytes = sizeOf(recoveryAudio)
    let rDigest = TranscriptFingerprint.file(at: recoveryAudio)
    check("回执：待恢复文件收到匹配字节+指纹回执 → protectedLocal",
          ReceiptPolicy.verdict(audioURL: recoveryAudio, receiptBytes: rBytes, receiptDigest: rDigest, autoPurge: true) == .protectedLocal)
    check("自动清理入口：待恢复文件被拒绝，原件保留", SegmentAutoPurge.purge(audioURL: recoveryAudio) == .blocked && fm.fileExists(atPath: recoveryAudio.path))
    let writingAudio = dir.appendingPathComponent("seg-writing.m4a")
    fm.createFile(atPath: writingAudio.path, contents: Data(repeating: 0x66, count: 100))
    fm.createFile(atPath: writingAudio.path + ".writing", contents: Data())
    check("自动清理入口：写入中文件被拒绝，原件保留", SegmentAutoPurge.purge(audioURL: writingAudio) == .blocked && fm.fileExists(atPath: writingAudio.path))
}

print("---------------------------------------------")
print("检查 \(checks) 项，失败 \(failures) 项")
if failures > 0 { exit(1) }
