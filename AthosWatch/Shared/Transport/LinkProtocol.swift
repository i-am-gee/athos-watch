import Foundation

/// 手表 ↔ 手机之间到底传什么。
///
/// 三条通道刻意分开用，不图省事合并成一条：
///
///   - **音频**走 `transferFile`：只有它能搬文件，而且是排队 + 断点友好的，
///     对端不在前台也会在合适时机送达。手表录完一段就扔进去，不必管手机在不在。
///   - **转写文本**走 `transferUserInfo`：体积小，但必须在手表下次抬腕时还在，
///     不能用 `sendMessage`（对端不可达就直接丢）。
///   - **账本快照**走 `updateApplicationContext`：系统只保留最新一份，旧的自然被覆盖。
///     这正是账本想要的语义——手机不需要知道第 3 版长什么样，只需要当前这版。
enum LinkKey {
    /// 三处都用同一个 payload key，值是 JSON 编码后的 Data。
    /// 不把字段摊进字典：`updateApplicationContext` 只认 property list，
    /// 摊开会遇到 Date/enum 的转换问题，包一层 Data 反而干净。
    static let payload = "athos.payload"
    /// 小段音频直接塞在字典通道里传（见 `smallPayloadLimit`）
    static let audio = "athos.audio"
    /// 放在 metadata 里，用来在文件还没解包时就能在日志里读出来
    static let kind = "athos.kind"
    static let segmentKind = "segment"
    /// 手表 → 手机：当前传输进度（和账本快照共用一个 applicationContext，各占一个 key）
    static let transfer = "athos.transfer"

    /// 字典通道（`transferUserInfo`）单条上限约 65KB。
    /// 留 8KB 给元数据，剩下的才放音频。
    ///
    /// 为什么不用一条 `transferFile` 通吃：真机上 `transferFile` 是对的，
    /// 但模拟器上它不会真的投递（日志里连 `handleIncomingFile` 都不出现），
    /// 链路就完全没法验证。而 24kbps 下 56KB ≈ 18 秒，
    /// 日常一句「我周五前把报价发给小李」也就 15KB——绝大多数段根本不需要走文件通道。
    static let smallPayloadLimit = 56_000
}

/// 一段录音的身份。文件名是两端唯一的对齐键——
/// 手表沙盒路径重装就变，文件名（含毫秒时间戳）不会。
struct SegmentDescriptor: Codable, Hashable, Identifiable {
    /// `seg-20261117-152430-318.m4a`
    var id: String
    var startedAt: Date
    var duration: Double
    var bytes: Int
    /// 发送端核验过的文件内容指纹（可选；旧版消息缺失时走旧逻辑）
    var digest: String? = nil
    /// 同一场连续录音的会话标识（新协议可选；旧手表不带时为 nil）
    var sessionID: UUID? = nil
    /// 会话内切片序号，从 0 开始（600 秒墙上时间切片后递增）
    var sequence: Int? = nil
    /// 该片实际结束写入的现实时间（可选）
    var wallEndedAt: Date? = nil
    /// 媒体时间→现实时间映射（静默暂停写盘时不会把静默算进时间线）
    var timelineSpans: [MediaTimeSpan]? = nil
    /// 录制设备时区，用于相对日期（「下周三」）的解释
    var timeZoneID: String? = nil
    /// 协议版本（新字段为 2；旧端省略）
    var schemaVersion: Int? = nil
}

/// 转写出来的一句话，带它在音频里的真实位置。
///
/// 这个 `start` 不是估算的：`SFSpeechRecognizer` 的 `SFTranscriptionSegment`
/// 本身就带 `timestamp`，所以首页那个播放键能真的跳到这句话开始的地方。
struct TranscriptChunk: Codable, Hashable {
    let start: Double
    let duration: Double
    let text: String
}

struct TranscriptEnvelope: Codable {
    let segmentID: String
    let startedAt: Date
    let chunks: [TranscriptChunk]
    /// 实际用了哪个引擎（"on-device" / "server" / "speech-analyzer"），排查识别质量时要用
    let engine: String
    let finishedAt: Date

    // v2.3.0 新增（可选，旧版 JSON 缺失时解码为 nil，旧端也能忽略）：
    /// 同一段录音的第几版转写，从 1 开始；补转/重转会递增。
    /// 手表只接受比已应用版本更新的稿，并只补入新出现的句子。
    var revision: Int? = nil
    /// 是否未检出可疑缺口（`TranscriptAudit.isComplete`）。nil 视为旧稿、不宣称完整。
    var complete: Bool? = nil
    /// 疑似有人声但尚未转出文字的区间；补转后可能缩短。
    var gaps: [TranscriptGap]? = nil

    var plainText: String {
        chunks.map(\.text).joined(separator: " ")
    }
}

/// 一条手机指令对手表的明确处理结果（P2-04）：区分成功、过期、已处理、只读、目标不存在与保存失败。
struct CommandReceipt: Codable, Equatable {
    enum Outcome: String, Codable {
        case success
        case expired
        case alreadyHandled
        case notFound
        case readOnly
        case saveFailed
        case rejected
    }

    let commandID: UUID
    let commitmentID: UUID
    let outcome: Outcome
    /// 创建命令已存在时指向实际承诺（如同来源/同动作的已有承诺，手机据此关联而不是重复创建）。
    var resolvedCommitmentID: UUID? = nil
    /// 拒绝/失效的具体原因，如 `ledgerChanged`、`sourceConflict`、`similarExisting`。
    var reasonCode: String? = nil
}

/// 协议能力标识（P5 创建承诺）：旧手表无法解码未知 `LinkCommand.Action`，
/// 所以手机只有看到快照里明确声明支持 `create` 才发创建命令。
enum LinkCapability {
    static let currentProtocolVersion = 2
    static let create = "create"
    static let drop = "drop"
    static let complete = "complete"

    static let watchSupportedActions = [drop, complete, create]
}

/// 手机 → 手表：创建一条手动加入的承诺（来自话题待办）。
/// 不携带音频、整段转写或完整 digest，只带用户确认过的正文、可选截止时间与来源引用。
struct CreateCommitmentPayload: Codable, Equatable {
    struct Evidence: Codable, Equatable {
        let segmentID: String
        let revision: Int?
        let mediaStart: Double
        let mediaDuration: Double
        let textFingerprint: String?
    }

    /// 待办在手机端的稳定本地 ID（UUID 字符串形式见 ActionOverlay；这里用 UUID 保证去重身份）。
    let sourceActionID: UUID
    /// 用户确认/编辑后的正文
    let action: String
    /// 用户确认的截止日期（不是解析猜测）
    let due: Date?
    /// 待办所属录音日期
    let sourceDay: Date
    /// 创建时待办编辑版本
    let sourceEditVersion: Int
    /// 可选来源引用（仅用于回听，不伪造原话）
    var evidence: [Evidence]? = nil
}

/// 手表端账本的完整快照。手机拿到它就能画出和手表一模一样的首页。
struct LedgerSnapshot: Codable {
    let commitments: [Commitment]
    let utterances: [Utterance]
    let generatedAt: Date
    /// 手表上还没搬到手机的录音段数。
    ///
    /// 手机端唯一看不到的就是这件事——它只能知道自己收到了什么，
    /// 不知道那边还压着多少。可选类型保证旧版本推送的快照仍能解码。
    var pendingSegments: Int?
    /// 新提取策略版本（v2.5.0 起为 1：只记明确答应的事）。旧端快照没有该字段。
    var extractionPolicyVersion: Int?
    /// 手表账本提交序号：成功落盘一次 +1，用于手机忽略重复/乱序快照。
    var ledgerSequence: Int?
    /// 账本实例标识：重装/换表/恢复另一份历史账本后 UUID 空间不再相同。
    var ledgerID: UUID?
    /// 本次快照回执的手机指令标识（成功执行或明确拒绝都回执，手机据此结束「正在同步」）。
    var acknowledgedCommandID: UUID?
    /// 最近若干条已处理指令标识（兼容并发多指令，旧端只读 acknowledgedCommandID）。
    var acknowledgedCommandIDs: [UUID]?
    /// 每条已处理指令的明确结果（手机据此给出准确反馈）。
    var commandReceipts: [CommandReceipt]?
    /// 手表当前支持的命令动作（能力协商；旧端为空/缺失视为不支持 create）。
    var supportedCommandActions: [String]?
    /// 账本协议版本（旧端为 nil）。
    var commandProtocolVersion: Int?
    /// 账本当前是否可写（只读保护时为 false；旧端 nil 视为未知/支持旧动作）。
    var ledgerWritable: Bool?

    init(
        commitments: [Commitment],
        utterances: [Utterance],
        generatedAt: Date,
        pendingSegments: Int? = nil,
        extractionPolicyVersion: Int? = nil,
        ledgerSequence: Int? = nil,
        ledgerID: UUID? = nil,
        acknowledgedCommandID: UUID? = nil,
        acknowledgedCommandIDs: [UUID]? = nil,
        commandReceipts: [CommandReceipt]? = nil,
        supportedCommandActions: [String]? = nil,
        commandProtocolVersion: Int? = nil,
        ledgerWritable: Bool? = nil
    ) {
        self.commitments = commitments
        self.utterances = utterances
        self.generatedAt = generatedAt
        self.pendingSegments = pendingSegments
        self.extractionPolicyVersion = extractionPolicyVersion
        self.ledgerSequence = ledgerSequence
        self.ledgerID = ledgerID
        self.acknowledgedCommandID = acknowledgedCommandID
        self.acknowledgedCommandIDs = acknowledgedCommandIDs
        self.commandReceipts = commandReceipts
        self.supportedCommandActions = supportedCommandActions
        self.commandProtocolVersion = commandProtocolVersion
        self.ledgerWritable = ledgerWritable
    }
}

/// 手机端快照顺序判断（C12）：重复/乱序快照不得让手机状态倒退。
enum SnapshotSequencePolicy {
    static func shouldApply(
        incomingSequence: Int?,
        incomingGeneratedAt: Date,
        lastSequence: Int?,
        lastGeneratedAt: Date?
    ) -> Bool {
        if let incomingSequence {
            guard let lastSequence else { return true }
            return incomingSequence > lastSequence
        }
        // 旧端没有提交序号：退回生成时间单调性判断。
        guard let lastGeneratedAt else { return true }
        return incomingGeneratedAt > lastGeneratedAt
    }
}

/// 手机端已应用快照游标（持久化到 UserDefaults，重启后仍拒绝回退）。
struct SnapshotCursor: Equatable {
    var lastSequence: Int?
    var lastGeneratedAt: Date?
    var lastLedgerID: UUID?
    /// 已退役的旧账本实例：延迟到达的旧实例快照不得重新覆盖当前账本（P0-R06）。
    var retiredLedgerIDs: [UUID]
    /// 旧协议（无 ledgerID）快照独立游标，不与新协议混用。
    var legacyLastSequence: Int?
    var legacyLastGeneratedAt: Date?

    init(
        lastSequence: Int? = nil,
        lastGeneratedAt: Date? = nil,
        lastLedgerID: UUID? = nil,
        retiredLedgerIDs: [UUID] = [],
        legacyLastSequence: Int? = nil,
        legacyLastGeneratedAt: Date? = nil
    ) {
        self.lastSequence = lastSequence
        self.lastGeneratedAt = lastGeneratedAt
        self.lastLedgerID = lastLedgerID
        self.retiredLedgerIDs = retiredLedgerIDs
        self.legacyLastSequence = legacyLastSequence
        self.legacyLastGeneratedAt = legacyLastGeneratedAt
    }
}

enum SnapshotApplyDecision: Equatable {
    /// 应用业务账本；`ledgerChanged` 表示首次接入未知的新账本实例。
    case applyBusiness(ledgerChanged: Bool)
    /// 只消费指令回执：不替换业务账本、不推进/回退序号（低序号/同序号回执，P0-R06）。
    case applyReceiptOnly
    /// 手机内存账本为空（重启未恢复）时，允许用同实例同序号快照恢复初始账本。
    case restoreInitial
    case ignore
}

/// 手机端能力刷新独立游标（review R3-05）：能力状态不能只跟随业务快照游标，
/// 必须按账本身份 + 提交序号 + 生成时间单调推进，避免同序号多次刷新乱序回退。
struct CapabilityCursor: Equatable {
    var ledgerID: UUID
    var sequence: Int?
    var generatedAt: Date
}

/// 能力快照是否可接受的纯规则（review R3-05）：
/// - 仅现代快照（带 ledgerID）、非退役账本、同账本实例；
/// - 序号更大接受；同序号要求生成时间不早于游标；无序号只允许在无序号游标上按时间单调推进。
enum CapabilityRefreshGate {
    static func accepts(
        snapshot: LedgerSnapshot,
        cursor: CapabilityCursor?,
        retiredLedgerIDs: Set<UUID> = []
    ) -> Bool {
        guard let ledger = snapshot.ledgerID, !retiredLedgerIDs.contains(ledger) else { return false }
        guard let cursor else { return true }
        guard cursor.ledgerID == ledger else { return false }
        if let incoming = snapshot.ledgerSequence {
            if let last = cursor.sequence {
                if incoming < last { return false }
                if incoming == last { return snapshot.generatedAt >= cursor.generatedAt }
                return true
            }
            return snapshot.generatedAt >= cursor.generatedAt
        }
        // 已建立提交序号游标后，不带序号的旧协议快照不能刷新能力。
        guard cursor.sequence == nil else { return false }
        return snapshot.generatedAt >= cursor.generatedAt
    }
}

/// 手机快照入口的纯决策（P1-07 / P0-R05 / P0-R06）：序列、账本实例、旧协议与指令回执。
enum SnapshotApplyGate {

    struct PendingCommand: Equatable {
        let commandID: UUID
        let commitmentID: UUID
        let expectedUpdatedAt: Date
        let sentAt: Date
    }

    static func acknowledgedPendingIDs(
        snapshot: LedgerSnapshot,
        pending: [PendingCommand],
        extraCommandIDs: [UUID] = []
    ) -> Set<UUID> {
        var acknowledged = Set<UUID>()
        if let single = snapshot.acknowledgedCommandID { acknowledged.insert(single) }
        if let list = snapshot.acknowledgedCommandIDs { acknowledged.formUnion(list) }
        if let receipts = snapshot.commandReceipts { acknowledged.formUnion(receipts.map(\.commandID)) }
        let pendingIDs = Set(pending.map(\.commandID)).union(extraCommandIDs)
        return acknowledged.intersection(pendingIDs)
    }

    static func receipt(for commandID: UUID, in snapshot: LedgerSnapshot) -> CommandReceipt? {
        snapshot.commandReceipts?.last { $0.commandID == commandID }
    }

    /// 同账本同序号、生成时间不早于业务游标的快照允许进入能力刷新分支，
    /// 但不替换业务账本、不推进/回退游标（review R2-02）。
    /// 低序号、旧协议、已退役/未知账本实例一律不允许刷新能力。
    /// 注意：这只是业务游标前置门控；同序号连续刷新之间的乱序回退由
    /// `CommandOutbox` 持有的独立 `CapabilityCursor` + `CapabilityRefreshGate` 最终拒绝（review R3-05）。
    static func allowsCapabilityRefresh(snapshot: LedgerSnapshot, cursor: SnapshotCursor) -> Bool {
        guard let ledgerID = snapshot.ledgerID,
              cursor.lastLedgerID == ledgerID,
              !cursor.retiredLedgerIDs.contains(ledgerID) else { return false }
        if let sequence = snapshot.ledgerSequence {
            guard let lastSequence = cursor.lastSequence, sequence == lastSequence else {
                return false
            }
        } else if cursor.lastSequence != nil {
            // 现代账本已建立序号游标后，不带序号的旧协议快照不得刷新能力。
            return false
        }
        guard let lastGenerated = cursor.lastGeneratedAt else { return true }
        return snapshot.generatedAt >= lastGenerated
    }

    /// `extraCommandIDs` 为手机持久创建队列中仍等待回执的命令（review P1-01）：
    /// 手表拒绝/只读/保存失败/关联已有承诺这些回执不增加账本序号，也必须让同序号快照进入回执消费分支。
    static func decide(
        snapshot: LedgerSnapshot,
        cursor: SnapshotCursor,
        pending: [PendingCommand],
        hasLedger: Bool = true,
        extraCommandIDs: [UUID] = []
    ) -> SnapshotApplyDecision {
        let hasAck = !acknowledgedPendingIDs(snapshot: snapshot, pending: pending,
                                            extraCommandIDs: extraCommandIDs).isEmpty

        guard let ledgerID = snapshot.ledgerID else {
            // 旧协议快照：已有新账本游标时绝不覆盖现代账本，只允许处理回执（P0-R06 场景三）。
            if cursor.lastLedgerID != nil {
                return hasAck ? .applyReceiptOnly : .ignore
            }
            if let sequence = snapshot.ledgerSequence {
                guard let last = cursor.legacyLastSequence else {
                    return .applyBusiness(ledgerChanged: false)
                }
                if sequence > last { return .applyBusiness(ledgerChanged: false) }
                if sequence == last, !hasLedger { return .restoreInitial }
                return hasAck ? .applyReceiptOnly : .ignore
            }
            if let lastGenerated = cursor.legacyLastGeneratedAt {
                if snapshot.generatedAt > lastGenerated { return .applyBusiness(ledgerChanged: false) }
                return hasAck ? .applyReceiptOnly : .ignore
            }
            return .applyBusiness(ledgerChanged: false)
        }

        if let current = cursor.lastLedgerID {
            if current == ledgerID {
                if let sequence = snapshot.ledgerSequence {
                    if let last = cursor.lastSequence {
                        if sequence > last { return .applyBusiness(ledgerChanged: false) }
                        if sequence == last {
                            if !hasLedger { return .restoreInitial }
                            return hasAck ? .applyReceiptOnly : .ignore
                        }
                        // 低序号永远不能替换业务账本，只能消费回执。
                        return hasAck ? .applyReceiptOnly : .ignore
                    }
                    return .applyBusiness(ledgerChanged: false)
                }
                guard let lastGenerated = cursor.lastGeneratedAt else {
                    return .applyBusiness(ledgerChanged: false)
                }
                if snapshot.generatedAt > lastGenerated { return .applyBusiness(ledgerChanged: false) }
                if snapshot.generatedAt == lastGenerated, !hasLedger { return .restoreInitial }
                return hasAck ? .applyReceiptOnly : .ignore
            }
            // 旧账本实例：已退役的一律拒绝，只能消费回执。
            if cursor.retiredLedgerIDs.contains(ledgerID) {
                return hasAck ? .applyReceiptOnly : .ignore
            }
            // 未知的新实例（换表/重装）：接受切换并退役旧实例。
            return .applyBusiness(ledgerChanged: true)
        }

        // 尚未绑定任何账本实例：首份现代快照直接作为当前账本。
        return .applyBusiness(ledgerChanged: false)
    }

    /// 应用后的新游标：换实例时先退役旧实例并清旧序号；旧协议只更新独立旧游标。
    static func nextCursor(
        after snapshot: LedgerSnapshot,
        previous: SnapshotCursor,
        ledgerChanged: Bool
    ) -> SnapshotCursor {
        var next = previous
        guard let ledgerID = snapshot.ledgerID else {
            if let sequence = snapshot.ledgerSequence { next.legacyLastSequence = sequence }
            next.legacyLastGeneratedAt = snapshot.generatedAt
            return next
        }
        if ledgerChanged {
            if let old = previous.lastLedgerID, !next.retiredLedgerIDs.contains(old) {
                next.retiredLedgerIDs.append(old)
            }
            next.lastSequence = nil
        }
        if let sequence = snapshot.ledgerSequence { next.lastSequence = sequence }
        next.lastGeneratedAt = snapshot.generatedAt
        next.lastLedgerID = ledgerID
        return next
    }
}

/// 手机 → 手表的动作指令。
///
/// 为什么必须有这条反向通道：判断的真相在手表，手机只是镜像。
/// 用户在手机首页点了「完成」或「不是我答应的」，如果只改手机本地，
/// 手表下一次推快照就会把它盖回去——同一个动作在两个地方都发生，就必须有一个地方说了算。
/// 这里让手表说了算，手机负责把动作送过去。
struct LinkCommand: Codable {
    enum Action: String, Codable {
        /// 旧版本审批流遗留：可解码但新手表拒绝执行，绝不激活历史待确认条目。
        case confirm
        case drop
        case complete
        /// 手机端从话题待办手动加入承诺（需要手表快照声明支持 create 才发送）。
        case create
    }

    let action: Action
    let commitmentID: UUID
    let at: Date
    /// 发起操作时看到的承诺 updatedAt；手表端不一致时拒绝，避免过期操作覆盖新状态。
    var expectedUpdatedAt: Date?
    /// 发起操作时看到的业务修改版本：同一录音时间的日期纠正也能识别过期（P1-07）。
    var expectedBusinessVersion: Int?
    /// 操作幂等标识（客户端生成，用于回执精确对应）
    var commandID: UUID?
    /// 创建命令限定的目标账本实例（换表/重装后旧命令不得自动写入新账本）。
    var targetLedgerID: UUID?
    /// 创建承诺的载荷（action == .create 时必填）。
    var createPayload: CreateCommitmentPayload?
    /// 命令使用的协议版本标识（旧端省略）。
    var protocolVersion: Int?

    init(
        action: Action,
        commitmentID: UUID,
        at: Date,
        expectedUpdatedAt: Date? = nil,
        expectedBusinessVersion: Int? = nil,
        commandID: UUID? = nil,
        targetLedgerID: UUID? = nil,
        createPayload: CreateCommitmentPayload? = nil,
        protocolVersion: Int? = nil
    ) {
        self.action = action
        self.commitmentID = commitmentID
        self.at = at
        self.expectedUpdatedAt = expectedUpdatedAt
        self.expectedBusinessVersion = expectedBusinessVersion
        self.commandID = commandID
        self.targetLedgerID = targetLedgerID
        self.createPayload = createPayload
        self.protocolVersion = protocolVersion
    }
}

/// 手机收下音频后的回执。手表凭它删除本地原件。
///
/// 语义刻意定成「已落盘」而不是「已转写」：音频一旦完整写进手机的 Inbox，
/// 就再也不会丢——转写随时可以重做，原件没必要在手表上留第二份。
/// 反过来，如果等转写成功才删，识别失败的段就会永远卡在手表里
/// （权限没授权的头几次很常见），用户看着录音列表却不知道它们为什么不消失。
struct LandedReceipt: Codable {
    let segmentID: String
    /// 落盘完成的时刻
    let at: Date
    /// 手机写下去的实际字节数，用来核对是否完整
    let bytes: Int
    /// 手机核验过的文件内容摘要（可选；旧版消息没有时手表端不能仅凭 ID/字节数删原件）
    var digest: String? = nil
}

/// 手表 → 手机：某一段音频此刻传到哪了。
///
/// 为什么手机自己算不出这件事：`WCSession.transferFile` 只有发送方拿得到
/// `Progress`，接收方只能等整份文件落盘后收到 `didReceive file:`。在那之前
/// 手机对「正在传的这段有多大、传了几成」一无所知——于是打开手机 App 时
/// 只能显示一条静态的「没连接/没安装」，而实际上音频正在后台一段段过来。
/// 手表在传输期间把这份状态塞进 applicationContext（只保留最新一份，
/// 丢一帧无所谓），手机一激活就能读到当前进度。
struct TransferStatus: Codable, Equatable {
    enum Phase: String, Codable {
        /// 没有在传的段（queued 仍然有效：手表上还压着几段）
        case idle
        /// 已交给系统,等蓝牙通道把文件送出去
        case queued
        /// 已经传出字节
        case sending
    }

    /// 正在传的那一段；idle 时为 nil
    let segmentID: String?
    let sentBytes: Int
    let totalBytes: Int
    let fraction: Double
    /// 手表侧还没送到手机的段数（含正在传的这一段）
    let queued: Int
    let phase: Phase
    let at: Date

    var isActive: Bool { phase == .queued || phase == .sending }
}

/// 从文件名里读出这段录音的起始时间。
///
/// 两端都要用：手表靠它给没有 sidecar 的残段补元数据，手机靠它在重放 Inbox 时
/// 还原「这句话是什么时候说的」。放在 Shared 里，规则就只存在一份。
enum SegmentStamp {

    static func date(from fileName: String) -> Date? {
        // 必须先去掉扩展名。文件名是 seg-20261117-153609-000.m4a，
        // 直接 split 的话第三段是 "000.m4a"，拼出来的时间戳永远解析失败——
        // 而这个函数失败是静默的（返回 nil 就走别的分支），
        // 症状是「没有 sidecar 的段永远不会被补发、重放时全部跳过」。
        let base = (fileName as NSString).deletingPathExtension
        let parts = base.split(separator: "-")
        guard parts.count >= 4 else { return nil }
        return formatter.date(from: "\(parts[1])-\(parts[2])-\(parts[3])")
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter
    }()
}

enum LinkPayload {
    /// 毫秒时间戳。不用 `deferredToDate`：它是 Double 的 reference date 秒数，
    /// 日志里读不出来；也不丢精度。
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()

    static func pack<T: Encodable>(_ value: T) -> Data? {
        try? encoder.encode(value)
    }

    static func unpack<T: Decodable>(_ data: Data, as type: T.Type) -> T? {
        try? decoder.decode(type, from: data)
    }

    /// 包成 WCSession 认识的字典
    static func envelope<T: Encodable>(_ value: T) -> [String: Any]? {
        guard let data = pack(value) else { return nil }
        return [LinkKey.payload: data]
    }
}
