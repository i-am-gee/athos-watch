import Foundation

// MARK: - 录音保存问题（P0-R2-01）

/// 收尾时发现的保存问题。定义在纯逻辑层，供 `SegmentWriter`、采集引擎、
/// 界面提示与 macOS 回归测试共用。
enum SegmentSaveIssue: Equatable {
    /// 首次写入就失败，没有任何成功写入的内容可以保留。
    case nothingWritten
    /// 已经成功写入部分内容后失败：原件保留为待恢复文件，不写 sidecar，不当成完整片段。
    case partialWritePreserved
    /// 收尾（封装/可读性/字节数校验）失败：原件保留，不删除。
    case finalizePreserved
    /// 读取文件属性失败：不能当成空文件删除，原件保留。
    case fileInfoUnavailable
    /// 音频已写入，但 sidecar 元数据写入失败：已建立恢复保护，不会被自动发送。
    case metadataWriteFailed
    /// 音频与 sidecar 已写入，但 `.writing` 占位未能解除：重启清扫后才可见。
    case markerReleaseFailed

    /// 原件是否被保留。
    var isPreserved: Bool {
        switch self {
        case .nothingWritten: return false
        case .partialWritePreserved, .finalizePreserved, .fileInfoUnavailable,
             .metadataWriteFailed, .markerReleaseFailed:
            return true
        }
    }

    /// 严重度：内容损失（3）> 元数据异常但原件待恢复（2）> 完整音频暂时不可见（1）。
    /// 整轮结算按严重度升级，后发生的更严重问题不会被较早的轻度异常遮蔽（P1-R4-02）。
    var severity: Int {
        switch self {
        case .markerReleaseFailed: return 1
        case .metadataWriteFailed: return 2
        case .nothingWritten, .partialWritePreserved, .finalizePreserved, .fileInfoUnavailable:
            return 3
        }
    }
}

/// 保存问题 → 用户可见文案。
enum SegmentSaveIssuePolicy {
    static let nothingWrittenMessage = "录音保存失败：未能写入录音文件。"
    static let partialPreservedMessage = "部分录音未能保存，已保留可恢复内容。"
    static let partialNothingMessage = "部分录音未能保存。"
    static let metadataWriteFailedMessage = "录音已保留，但保存记录失败，暂未同步。"
    /// 只描述当前可证实的文件状态；不承诺「重新打开即可查看」（库刷新并不必然触发清扫，P1-R4-01）。
    static let markerReleaseFailedMessage = "录音已写入，但暂时无法在列表中显示。"
    static let metadataWriteFailedTitle = "录音保存异常"
    static let markerReleaseFailedTitle = "录音暂时无法显示"

    static func message(_ issue: SegmentSaveIssue, producedCount: Int = 0) -> String {
        switch issue {
        case .partialWritePreserved, .finalizePreserved, .fileInfoUnavailable:
            return partialPreservedMessage
        case .nothingWritten:
            return producedCount > 0 ? partialNothingMessage : nothingWrittenMessage
        case .metadataWriteFailed:
            return metadataWriteFailedMessage
        case .markerReleaseFailed:
            return markerReleaseFailedMessage
        }
    }

    /// 结构化标题（P1-R4-01）：由问题类型直接决定，不依赖中文关键词匹配；
    /// 标题与正文结论一致（例如「录音暂时无法显示」不会再配「录音保存失败」）。
    static func title(_ issue: SegmentSaveIssue, producedCount: Int = 0) -> String {
        switch issue {
        case .markerReleaseFailed:
            return markerReleaseFailedTitle
        case .metadataWriteFailed:
            return metadataWriteFailedTitle
        case .partialWritePreserved, .finalizePreserved, .fileInfoUnavailable:
            return "部分录音未保存"
        case .nothingWritten:
            return producedCount > 0 ? "部分录音未保存" : "录音保存失败"
        }
    }
}

/// 整轮录音会话的结算累计（P1-R2-01 纯逻辑部分）。
/// 采集引擎在写盘串行队列上按发生顺序调用 `recordSaved` / `recordFailure`，
/// `stop()` 读取快照即得到整轮成功片段数、时长与最严重保存问题（含已轮换片段）。
struct SegmentSessionSettlement: Equatable {
    private(set) var durations: [Double] = []
    private(set) var issue: SegmentSaveIssue?
    /// 整轮多维统计（P1-R4-02）：至少分别记录内容损失、待恢复原件、元数据异常、
    /// 完整音频暂时不可见，以及失败片段数，避免单一布尔字段丢失更严重的问题。
    private(set) var failureCount = 0
    private(set) var hasContentLoss = false
    private(set) var hasRecoverableOriginal = false
    private(set) var hasMetadataIssue = false
    private(set) var hasInvisibleSavedAudio = false

    var producedCount: Int { durations.count }

    mutating func reset() {
        durations.removeAll()
        issue = nil
        failureCount = 0
        hasContentLoss = false
        hasRecoverableOriginal = false
        hasMetadataIssue = false
        hasInvisibleSavedAudio = false
    }

    mutating func recordSaved(duration: Double) {
        durations.append(max(0, duration))
    }

    /// 把一处保存问题并入整轮结算。返回 `true` 表示当前最严重问题发生了变化
    /// （首次出现或后发生的问题更严重），调用方据此决定是否立即更新用户提示。
    @discardableResult
    mutating func recordFailure(_ next: SegmentSaveIssue) -> Bool {
        failureCount += 1
        switch next {
        case .nothingWritten:
            hasContentLoss = true
        case .partialWritePreserved, .finalizePreserved, .fileInfoUnavailable:
            hasContentLoss = true
            hasRecoverableOriginal = true
        case .metadataWriteFailed:
            hasMetadataIssue = true
            hasRecoverableOriginal = true
        case .markerReleaseFailed:
            hasInvisibleSavedAudio = true
        }
        guard let current = issue else {
            issue = next
            return true
        }
        // 严重度更高者胜出；同级时保留类问题（有可能找回的内容）优先于彻底失败。
        if next.severity > current.severity
            || (next.severity == current.severity && next.isPreserved && !current.isPreserved) {
            issue = next
            return true
        }
        return false
    }
}

// MARK: - 承诺操作

/// 手表界面上可发起的承诺操作：只有完成与「不是我答应的」（移除）。
/// 旧审批入口（确认）已取消；历史待确认条目归档，不接受任何业务操作。
enum PromiseAction: Equatable {
    case complete
    case dismiss
}

/// 操作结果。`alreadyHandled` 表示最新账本状态已不允许该操作（例如手机已处理），
/// 界面必须显示「这条承诺已处理」而不是保存失败或操作成功。
enum PromiseActionResult: Equatable {
    case performed
    case alreadyHandled
    case readOnly
    case saveFailed
}

/// 用户发起操作时看到的状态快照（状态 + 主体，P1-R2-02）。
struct PromiseAnchor: Equatable {
    let status: CommitmentStatus
    let promisorIsMe: Bool
    /// 捕获时的更新时间：确认框停留期间改期等更新后，旧操作不得再生效（P1-07）。
    let updatedAt: Date?
    /// 独立业务修改版本：即使修正日期/状态落在同一录音时间，旧锚点也会失效（P1-05）。
    let businessVersion: Int?

    init(status: CommitmentStatus, promisorIsMe: Bool, updatedAt: Date? = nil, businessVersion: Int? = nil) {
        self.status = status
        self.promisorIsMe = promisorIsMe
        self.updatedAt = updatedAt
        self.businessVersion = businessVersion
    }

    init(_ commitment: Commitment) {
        self.init(status: commitment.status,
                  promisorIsMe: commitment.promisor.isMe,
                  updatedAt: commitment.updatedAt,
                  businessVersion: commitment.businessVersion)
    }

    func matches(_ commitment: Commitment) -> Bool {
        guard commitment.status == status,
              commitment.promisor.isMe == promisorIsMe else { return false }
        if let businessVersion, commitment.businessVersion != businessVersion { return false }
        if let updatedAt {
            let a = Int64((updatedAt.timeIntervalSince1970 * 1000).rounded())
            let b = Int64((commitment.updatedAt.timeIntervalSince1970 * 1000).rounded())
            return a == b
        }
        return true
    }
}

/// 一次带预期状态的承诺操作：确认框打开、按钮点击时捕获，提交时校验。
struct PromiseActionContext: Equatable {
    let id: UUID
    let action: PromiseAction
    let anchor: PromiseAnchor

    init(id: UUID, action: PromiseAction, anchor: PromiseAnchor) {
        self.id = id
        self.action = action
        self.anchor = anchor
    }

    init(id: UUID, action: PromiseAction, expecting commitment: Commitment) {
        self.init(id: id, action: action, anchor: PromiseAnchor(commitment))
    }
}

/// 承诺操作的最新状态校验规则（纯逻辑）
///
/// 规则统一约束手表界面入口，与账本 `setStatus` 的流转一致：
/// - 完成：仅本人、进行中（`.active`）
/// - 不是我答应的（移除）：仅本人、进行中（`.active`）
/// - 历史待确认（`.needsConfirmation`）已归档：不接受任何操作
/// - 已处理（`.done` / `.dropped` / `.superseded`）一律拒绝
enum PromiseActionPolicy {

    static func allows(_ action: PromiseAction, on commitment: Commitment) -> Bool {
        guard commitment.promisor.isMe, commitment.status == .active else { return false }
        switch action {
        case .complete, .dismiss:
            return true
        }
    }

    /// 该事项是否已不在可操作范围（用于详情页显示「这条承诺已处理」并禁用旧操作）。
    static func isHandled(_ commitment: Commitment) -> Bool {
        switch commitment.status {
        case .done, .dropped, .superseded, .needsConfirmation:
            return true
        case .active:
            return !commitment.promisor.isMe
        }
    }
}

/// 按最新账本与发起时的预期状态执行承诺操作（纯逻辑）。
/// 返回 nil 表示该操作在最新状态下不合法、与用户确认时不一致或无状态变化，
/// 调用方不得落盘、推送或报成功。
enum PromiseActionEngine {

    static func apply(
        _ context: PromiseActionContext,
        to ledger: CommitmentLedger,
        at time: Date = Date()
    ) -> CommitmentLedger? {
        guard let latest = ledger.commitment(id: context.id) else { return nil }
        // 用户打开确认框/点击按钮时看到的状态与主体必须仍是当前状态：
        // 详情页停留期间手机已处理/完成的事项，旧操作不得再生效。
        guard context.anchor.matches(latest) else { return nil }
        guard PromiseActionPolicy.allows(context.action, on: latest) else { return nil }
        var next = ledger
        switch context.action {
        case .complete:
            next.setStatus(context.id, to: .done, at: time)
        case .dismiss:
            next.setStatus(context.id, to: .dropped, at: time)
        }
        guard let updated = next.commitment(id: context.id), updated != latest else { return nil }
        return next
    }
}

// MARK: - 本地录音文件

/// 录音会话身份序列（P1-R3-01，纯逻辑，被 `AudioCaptureEngine` 实际使用）。
///
/// `lastIssued` 单调递增、**永不归零**；`current` 表示当前有效会话，停止/作废只清
/// `current`。这样连续多轮录音拿到的 token 一定不同，上一轮的延迟回调、写盘闭包
/// 与合成结束回调都无法通过 `token == current` 校验。
struct SessionTokenSequence: Equatable {
    private(set) var lastIssued: UInt64 = 0
    private(set) var current: UInt64 = 0

    @discardableResult
    mutating func begin() -> UInt64 {
        lastIssued &+= 1
        if lastIssued == 0 { lastIssued = 1 } // 溢出跳过 0：0 保留给「无会话」
        current = lastIssued
        return current
    }

    /// 使当前会话失效；不影响 `lastIssued`，下一次 `begin()` 仍拿到新标识。
    @discardableResult
    mutating func endCurrent() -> UInt64? {
        guard current != 0 else { return nil }
        let ended = current
        current = 0
        return ended
    }

    func isCurrent(_ token: UInt64) -> Bool {
        token != 0 && token == current
    }
}

/// 停止时的最终反馈选择（P1-R3-03，纯逻辑）：
/// 整轮保存结算问题优先于中断、启动等过程提示，保证最终真实保存结果可见。
enum SessionFeedbackPolicy {
    static func finalMessage(
        issue: SegmentSaveIssue?,
        producedCount: Int,
        existing: String?
    ) -> String? {
        guard let issue else { return existing }
        return SegmentSaveIssuePolicy.message(issue, producedCount: producedCount)
    }
}

/// 录音文件可见性与删除保护（P0-01）。
/// 写入中的切片用同目录同名 `.writing` 占位标记表达（见 `SegmentWriter`）。
enum SegmentFilePolicy {

    static func isActivelyWriting(_ audioURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: audioURL.appendingPathExtension("writing").path)
    }

    static func isActivelyWriting(_ audioURL: URL, fileExists: (String) -> Bool) -> Bool {
        fileExists(audioURL.appendingPathExtension("writing").path)
    }

    /// 待恢复文件：写入失败（部分写入/收尾异常/记录失败）后保留的录音。
    /// 用同目录 `<音频>.recovery` 标记持久化表达：重启后仍有效，不进入自动发送、
    /// 待发送计数与自动清理，但保留在本地录音列表中供查看与手动删除（P0-R3-01）。
    static func isRecoverable(_ audioURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: recoveryMarkerURL(for: audioURL).path)
    }

    static func isRecoverable(_ audioURL: URL, fileExists: (String) -> Bool) -> Bool {
        fileExists(recoveryMarkerURL(for: audioURL).path)
    }

    static func recoveryMarkerURL(for audioURL: URL) -> URL {
        audioURL.appendingPathExtension("recovery")
    }

    /// 受保护（正在写入或待恢复）：不得自动发送、不得自动清理、不得计入待发送。
    static func isProtected(_ audioURL: URL) -> Bool {
        isActivelyWriting(audioURL) || isRecoverable(audioURL)
    }

    static func isProtected(_ audioURL: URL, fileExists: (String) -> Bool) -> Bool {
        isActivelyWriting(audioURL, fileExists: fileExists)
            || isRecoverable(audioURL, fileExists: fileExists)
    }

    /// 从本地录音列表中剔除仍在写入的切片；待恢复文件仍需在本地可见（排障与手动删除）。
    static func visibleAudioFiles(_ urls: [URL]) -> [URL] {
        urls.filter { !isActivelyWriting($0) }
    }
}

/// 发送 / 自动清理的资格判断（P0-R3-01，纯逻辑，被 `WatchLink` 实际使用）。
enum SegmentSendPolicy {

    /// 自动发送、手动批量同步与待发送计数的唯一资格：非写入中、非待恢复。
    static func isEligible(isWriting: Bool, isRecovery: Bool) -> Bool {
        !isWriting && !isRecovery
    }

    /// 历史强杀残留（无 JSON、无保护标记、闲置超过 300 秒）保留原有补发能力。
    static func shouldOfferLegacyResidue(idleSeconds: Double?) -> Bool {
        guard let idleSeconds else { return true }
        return idleSeconds > 300
    }

    /// 收到回执后能否自动清理本地原件：正在写入或待恢复文件一律保留。
    static func canAutoPurge(isWriting: Bool, isRecovery: Bool) -> Bool {
        !isWriting && !isRecovery
    }
}

/// 自动清理的最终文件操作（P0-R3-01 / 第四轮场景 3）：`WatchLink.purge` 与测试调用同一入口。
enum AutoPurgeOutcome: Equatable {
    case purged
    case blocked
    case missing
    case failed

    var succeeded: Bool { self == .purged || self == .missing }
}

enum SegmentAutoPurge {

    /// 删除前复查写入 `.writing` 与待恢复 `.recovery` 保护；音频删除成功后才清理附属文件。
    static func purge(audioURL: URL, manager: FileManager = .default) -> AutoPurgeOutcome {
        let exists: (String) -> Bool = { manager.fileExists(atPath: $0) }
        let writing = SegmentFilePolicy.isActivelyWriting(audioURL, fileExists: exists)
        let recovery = SegmentFilePolicy.isRecoverable(audioURL, fileExists: exists)
        guard SegmentSendPolicy.canAutoPurge(isWriting: writing, isRecovery: recovery) else {
            return .blocked
        }
        guard exists(audioURL.path) else { return .missing }
        do {
            try manager.removeItem(at: audioURL)
        } catch {
            return .failed
        }
        try? manager.removeItem(at: audioURL.deletingPathExtension().appendingPathExtension("json"))
        try? manager.removeItem(at: SegmentFilePolicy.recoveryMarkerURL(for: audioURL))
        return .purged
    }
}

/// 落地回执核验结论（纯逻辑，`WatchLink.handle` 与测试共用）。
enum ReceiptVerdict: Equatable {
    case invalidBytes
    case sizeMismatch
    case digestMissingOrMismatch
    /// 字节数与摘要都匹配，但本地原件仍在写入或待恢复：保留原件，不自动清理。
    case protectedLocal
    /// 匹配且可清理，但用户关闭了自动清理。
    case keptByPreference
    case purgeAllowed
}

enum ReceiptPolicy {

    static func verdict(
        audioURL: URL,
        receiptBytes: Int,
        receiptDigest: String?,
        autoPurge: Bool,
        manager: FileManager = .default
    ) -> ReceiptVerdict {
        guard receiptBytes > 0 else { return .invalidBytes }
        let attributes = try? manager.attributesOfItem(atPath: audioURL.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard size == receiptBytes else { return .sizeMismatch }
        guard let receiptDigest,
              let local = TranscriptFingerprint.file(at: audioURL),
              local == receiptDigest else {
            return .digestMissingOrMismatch
        }
        let exists: (String) -> Bool = { manager.fileExists(atPath: $0) }
        let writing = SegmentFilePolicy.isActivelyWriting(audioURL, fileExists: exists)
        let recovery = SegmentFilePolicy.isRecoverable(audioURL, fileExists: exists)
        guard SegmentSendPolicy.canAutoPurge(isWriting: writing, isRecovery: recovery) else {
            return .protectedLocal
        }
        return autoPurge ? .purgeAllowed : .keptByPreference
    }
}

/// 删除二次确认流程（P1-R1 / 第三轮 #12 / 第四轮正式页接入）：
/// 取消只关闭确认框，不触发任何文件操作；确认后执行删除并返回结果。
struct DeleteConfirmationFlow: Equatable {
    private(set) var isPresented = false

    mutating func request() {
        isPresented = true
    }

    mutating func cancel() {
        isPresented = false
    }

    mutating func dismissForLowLuminance() {
        isPresented = false
    }

    /// 确认框内的「删除」：先关闭确认框，再执行操作并原样返回是否成功。
    mutating func confirm(_ perform: () -> Bool) -> Bool {
        isPresented = false
        return perform()
    }
}

/// 录音中详情页 → 顶部状态条 → 返回首页 → 首页停止的等效隔离交互模型
/// （第三轮 #11）。与正式接线一一对应：`RecordingPage` 调 `router.popToRoot()`，
/// 首页停止按钮调用 `controller.stop()`（`guard isRunning` 只执行一次）。
struct DetailReturnInteraction: Equatable {
    private(set) var isRecording: Bool
    private(set) var seconds: Double
    private(set) var routeDepth: Int
    private(set) var stopCount: Int

    init(isRecording: Bool, seconds: Double, routeDepth: Int) {
        self.isRecording = isRecording
        self.seconds = seconds
        self.routeDepth = routeDepth
        self.stopCount = 0
    }

    /// 录音继续走时。
    mutating func tick(seconds: Double) {
        self.seconds = seconds
    }

    /// 点击状态条「返回录音控制」：只清空导航路径，不改变录音与计时。
    /// 传入正式 `WatchRouter` 时由它真实执行 `popToRoot()`（第四轮场景 11）。
    mutating func returnToRoot() {
        routeDepth = 0
    }

    @MainActor
    mutating func returnToRoot(router: WatchRouter) {
        router.popToRoot()
        routeDepth = router.path.count
    }

    /// 首页点停止：仅在首页且仍在录音时执行一次。
    @discardableResult
    mutating func stopFromHome() -> Bool {
        guard routeDepth == 0, isRecording else { return false }
        isRecording = false
        stopCount += 1
        return true
    }
}

/// 单段录音的删除结果（统一列表删除、详情删除与自动清理的保护语义）。
enum SegmentDeletionOutcome: Equatable {
    case deleted
    case alreadyMissing
    case blockedWhileWriting
    case failed

    var succeeded: Bool {
        self == .deleted || self == .alreadyMissing
    }
}

enum SegmentFileDeletion {

    /// 删除一段本地录音：先复查活动写入标记；音频删除成功后才删 sidecar。
    /// 音频删除失败时保留 sidecar 与原始文件（P0-01）。
    static func delete(audioURL: URL, manager: FileManager = .default) -> SegmentDeletionOutcome {
        if SegmentFilePolicy.isActivelyWriting(audioURL, fileExists: { manager.fileExists(atPath: $0) }) {
            return .blockedWhileWriting
        }
        let sidecar = audioURL.deletingPathExtension().appendingPathExtension("json")
        let existed = manager.fileExists(atPath: audioURL.path)
        if existed {
            do {
                try manager.removeItem(at: audioURL)
            } catch {
                return .failed
            }
        }
        if manager.fileExists(atPath: sidecar.path) {
            try? manager.removeItem(at: sidecar)
        }
        let recovery = SegmentFilePolicy.recoveryMarkerURL(for: audioURL)
        if manager.fileExists(atPath: recovery.path) {
            try? manager.removeItem(at: recovery)
        }
        return existed ? .deleted : .alreadyMissing
    }
}

// MARK: - 承诺页空态

/// 承诺页空态的判定结果；优先级固定，便于自动化回归（P1-05）。
enum PromisesEmptyKind: Equatable {
    case pending(Int)
    case allDone
    case partialTranscript
    case noFound
    case waitingTranscript
    case offline
    case noPromise
}

struct PromisesEmptyInput: Equatable {
    var hasHistory: Bool
    var pendingCount: Int
    var lastTranscriptComplete: Bool?
    var hasTranscriptEvent: Bool
    var hasAnyUtterance: Bool
    var lastReceiptLandedOrKept: Bool
    var activated: Bool
    var reachable: Bool
    /// 最近一次落地回执晚于最近一批转写事件（或对应不同录音段）：新录音还在等手机转写（P2-01）。
    var lastReceiptNewerThanTranscript: Bool = false
    /// 有新录音段等待/正在转写：优先于「全部完成」的空态表达。
    var hasWaitingTranscript: Bool = false
}

enum PromisesEmptyStatePolicy {

    /// 有本地积压录音时必须先告知「录音还在手表上」，即使账本里已有历史承诺；
    /// 否则用户会以为没有待办，而忽略尚未同步的录音。
    static func kind(for input: PromisesEmptyInput) -> PromisesEmptyKind {
        if input.pendingCount > 0 { return .pending(input.pendingCount) }
        // 新录音等待转写优先于历史完成状态：否则有一条已完成历史时新录音被误显示为全部完成。
        if input.hasWaitingTranscript || input.lastReceiptNewerThanTranscript
            || (input.lastReceiptLandedOrKept && !input.hasTranscriptEvent) {
            return .waitingTranscript
        }
        if input.hasHistory { return .allDone }
        if input.hasTranscriptEvent {
            if input.lastTranscriptComplete == false { return .partialTranscript }
            return .noFound
        }
        if input.hasAnyUtterance { return .noFound }
        if input.activated && !input.reachable { return .offline }
        return .noPromise
    }
}

// MARK: - 转写提示

/// 承诺页顶部的转写提示（P1-R2-04）。优先级固定，空态去重只针对真正重复的
/// 「已收到部分转写」文案；保存失败等更高优先级的错误始终显示。
enum TranscriptNoticeKind: Equatable {
    case saveFailure
    case partial
    case full
    case legacy
}

enum TranscriptNoticePolicy {

    static func kind(
        failureAt: Date?,
        acceptedAt: Date?,
        acceptedComplete: Bool?
    ) -> TranscriptNoticeKind? {
        if let failureAt {
            if let acceptedAt {
                if failureAt > acceptedAt { return .saveFailure }
            } else {
                return .saveFailure
            }
        }
        guard acceptedAt != nil else { return nil }
        switch acceptedComplete {
        case .some(true): return .full
        case .some(false): return .partial
        case .none: return .legacy
        }
    }

    /// 是否显示顶部提示行。
    static func shouldShow(
        kind: TranscriptNoticeKind?,
        listIsEmpty: Bool,
        emptyKind: PromisesEmptyKind
    ) -> Bool {
        guard let kind else { return false }
        if kind == .partial, listIsEmpty, emptyKind == .partialTranscript { return false }
        return true
    }
}

// MARK: - 同步提示

/// 同步页「有积压时」的说明（P2-02-R2）：必须与当前连接状态一致。
enum SyncHintPolicy {

    static func pendingHint(activated: Bool, reachable: Bool) -> String {
        if !activated { return "同步通道正在准备" }
        return reachable ? "正在等待发送，可立即同步" : "恢复连接后自动发送"
    }
}

// MARK: - 手动同步反馈

/// 手动同步后的说明文案（P1-05）：区分「通道未就绪」「仍有积压」「已提交」「确实没有待发送」。
enum SyncFeedbackPolicy {

    static func manualSyncMessage(queued: Int, pendingCount: Int, activated: Bool) -> String {
        if queued > 0 {
            return "已提交 \(queued) 段，等待手机接收"
        }
        if !activated {
            return pendingCount > 0
                ? "同步通道尚未就绪，仍有 \(pendingCount) 段待发送"
                : "同步通道尚未就绪，暂无待发送录音"
        }
        if pendingCount > 0 {
            return "仍有 \(pendingCount) 段待发送，尚未交给手机"
        }
        return "已检查，暂无新的待发送录音"
    }
}
