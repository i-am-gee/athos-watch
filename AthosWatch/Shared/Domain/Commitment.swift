import Foundation

/// 答应到什么程度。这是产品的第二个关键判断：
/// 「要不周五发？」和「我周五前发」都提到周五，但前者不能直接变成待办。
enum CommitmentStrength: String, Codable {
    /// 提议、征询（「要不…」「要不要…」「我可以帮你…」）
    case offer
    /// 有保留（「应该可以」「尽量」「看情况」）
    case tentative
    /// 明确承诺（「我周五前发」「就这么定」）
    case firm

    var label: String {
        switch self {
        case .offer: return "提议"
        case .tentative: return "有保留"
        case .firm: return "明确承诺"
        }
    }
}

enum CommitmentStatus: String, Codable {
    /// 还躺在「待你确认」里，不进提醒事项
    case needsConfirmation
    case active
    case done
    case dropped
    /// 被后来的话整体取代（不是改期，是换了一件事）
    case superseded

    var label: String {
        switch self {
        case .needsConfirmation: return "待确认"
        case .active: return "进行中"
        case .done: return "已完成"
        case .dropped: return "已放弃"
        case .superseded: return "已被取代"
        }
    }
}

enum ConfirmationSource: String, Codable {
    /// 用户亲手点的「确认」
    case user
    /// 后来的话把模糊说法说实了
    case restated
}

enum RevisionChange: Codable, Equatable {
    case created(due: Date?, strength: CommitmentStrength)
    case dueChanged(from: Date?, to: Date?)
    /// 转写识别日期被完整稿纠正，不是用户/对话里的真实改期（不计改期次数与周复盘）
    case dueCorrected(from: Date?, to: Date?)
    case strengthChanged(from: CommitmentStrength, to: CommitmentStrength)
    case confirmed(by: ConfirmationSource)
    case statusChanged(from: CommitmentStatus, to: CommitmentStatus)

    private enum CodingKeys: String, CodingKey {
        case created, dueChanged, strengthChanged, confirmed, statusChanged
    }

    private enum DueKeys: String, CodingKey {
        case from, to, corrected
    }

    private struct DueKeyed: Codable {
        let from: Date?
        let to: Date?
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.created) {
            let payload = try container.decode(CreatedKeyed.self, forKey: .created)
            self = .created(due: payload.due, strength: payload.strength)
        } else if container.contains(.dueChanged) {
            // 兼容旧端：旧模型只认识 dueChanged(from:to:)，会忽略额外的 corrected 字段。
            let payload = try container.nestedContainer(keyedBy: DueKeys.self, forKey: .dueChanged)
            let corrected = try payload.decodeIfPresent(Bool.self, forKey: .corrected) ?? false
            let from = try payload.decodeIfPresent(Date.self, forKey: .from)
            let to = try payload.decodeIfPresent(Date.self, forKey: .to)
            self = corrected ? .dueCorrected(from: from, to: to) : .dueChanged(from: from, to: to)
        } else if container.contains(.strengthChanged) {
            let payload = try container.decode(StrengthKeyed.self, forKey: .strengthChanged)
            self = .strengthChanged(from: payload.from, to: payload.to)
        } else if container.contains(.confirmed) {
            let payload = try container.decode(ConfirmedKeyed.self, forKey: .confirmed)
            self = .confirmed(by: payload.by)
        } else if container.contains(.statusChanged) {
            let payload = try container.decode(StatusKeyed.self, forKey: .statusChanged)
            self = .statusChanged(from: payload.from, to: payload.to)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "未知修订类型"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .created(let due, let strength):
            try container.encode(CreatedKeyed(due: due, strength: strength), forKey: .created)
        case .dueChanged(let from, let to):
            try container.encode(DueKeyed(from: from, to: to), forKey: .dueChanged)
        case .dueCorrected(let from, let to):
            // 线上编码成旧端已知的 dueChanged + 可选纠正标记，旧手机才可解码整份快照。
            var payload = container.nestedContainer(keyedBy: DueKeys.self, forKey: .dueChanged)
            try payload.encodeIfPresent(from, forKey: .from)
            try payload.encodeIfPresent(to, forKey: .to)
            try payload.encode(true, forKey: .corrected)
        case .strengthChanged(let from, let to):
            try container.encode(StrengthKeyed(from: from, to: to), forKey: .strengthChanged)
        case .confirmed(let by):
            try container.encode(ConfirmedKeyed(by: by), forKey: .confirmed)
        case .statusChanged(let from, let to):
            try container.encode(StatusKeyed(from: from, to: to), forKey: .statusChanged)
        }
    }

    private struct CreatedKeyed: Codable {
        let due: Date?
        let strength: CommitmentStrength
    }

    private struct StrengthKeyed: Codable {
        let from: CommitmentStrength
        let to: CommitmentStrength
    }

    private struct ConfirmedKeyed: Codable {
        let by: ConfirmationSource
    }

    private struct StatusKeyed: Codable {
        let from: CommitmentStatus
        let to: CommitmentStatus
    }
}

/// 一次变更，永远挂着它的来源原句。首页点开一条承诺，看到的就是这些。
struct Revision: Identifiable, Codable, Equatable {
    let id: UUID
    let at: Date
    /// 触发这次变更的原话。用户手点确认时为 nil（那一次没有说话）
    let utteranceID: UUID?
    let change: RevisionChange
    /// 该次改期后来被完整修订推翻（仅内部统计用；旧端忽略，编码为 nil 时不出现在线上）。
    var isReversed: Bool?

    init(id: UUID = UUID(), at: Date, utteranceID: UUID?, change: RevisionChange, isReversed: Bool? = nil) {
        self.id = id
        self.at = at
        self.utteranceID = utteranceID
        self.change = change
        self.isReversed = isReversed
    }

    /// 一句话说清这次改了什么，给时间线用
    var summary: String {
        switch change {
        case .created(let due, let strength):
            return due.map { "提出：\(strength.label)，截止 \(Self.day.string(from: $0))" }
                ?? "提出：\(strength.label)，未定时间"
        case .dueChanged(let from, let to):
            let a = from.map(Self.day.string(from:)) ?? "未定"
            let b = to.map(Self.day.string(from:)) ?? "未定"
            return "改期：\(a) → \(b)"
        case .dueCorrected(let from, let to):
            let a = from.map(Self.day.string(from:)) ?? "未定"
            let b = to.map(Self.day.string(from:)) ?? "未定"
            return "日期更正：\(a) → \(b)"
        case .strengthChanged(let from, let to):
            return "语气变化：\(from.label) → \(to.label)"
        case .confirmed(let by):
            return by == .user ? "你确认了这条" : "后来的话把它说实了"
        case .statusChanged(let from, let to):
            return "状态：\(from.label) → \(to.label)"
        }
    }

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE HH:mm"
        return f
    }()
}

/// 承诺的来源：自动从转写识别（nil）或用户在手机端手动加入（`.manual`）。
/// 手动加入的承诺没有真实原话支撑，后续自动修订/合并不得改写或撤销它。
enum CommitmentOrigin: String, Codable {
    case manual
}

/// 一条承诺（待办）。日期可以变、语气可以变，但始终是同一条，历史不丢。
struct Commitment: Identifiable, Codable, Equatable {
    let id: UUID
    /// 动作短语，去掉时间和语气词后的核心，例如「把报价发给小李」
    var action: String
    /// 谁答应的。对方提的请求、我还没接，就不是我的承诺
    var promisor: Speaker
    /// 答应给谁，例如「小李」
    var promisee: String?
    var due: Date?
    var strength: CommitmentStrength
    var status: CommitmentStatus
    var revisions: [Revision]
    var createdAt: Date
    var updatedAt: Date
    /// 业务修改版本：每次状态/日期/语气变更递增，即使两次变更落在同一录音时间也能被锚点识别。
    var businessVersion: Int?
    /// 来源：nil = 自动识别；`.manual` = 手机待办手动加入（旧端忽略，旧数据缺失为 nil）。
    var origin: CommitmentOrigin?

    init(
        id: UUID = UUID(),
        action: String,
        promisor: Speaker,
        promisee: String?,
        due: Date?,
        strength: CommitmentStrength,
        status: CommitmentStatus,
        revisions: [Revision],
        createdAt: Date,
        updatedAt: Date,
        businessVersion: Int? = nil,
        origin: CommitmentOrigin? = nil
    ) {
        self.id = id
        self.action = action
        self.promisor = promisor
        self.promisee = promisee
        self.due = due
        self.strength = strength
        self.status = status
        self.revisions = revisions
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.businessVersion = businessVersion
        self.origin = origin
    }

    /// 用户手动加入的承诺（没有自动识别原话，修订对账不得覆盖）。
    var isManual: Bool { origin == .manual }

    /// 当前业务版本（旧数据视为 0）。
    var mutationVersion: Int { businessVersion ?? 0 }

    /// 答复时说的截止时间。复盘里「答应时没确认交付时间」的判定口径，
    /// 看的是这个而不是当前 due——当前 due 可能已经被改过三次了。
    var originDue: Date? {
        for revision in revisions {
            if case .created(let due, _) = revision.change { return due }
        }
        return due
    }

    var hadDueAtCreation: Bool { originDue != nil }

    var rescheduleCount: Int {
        revisions.reduce(0) { count, revision in
            guard case .dueChanged = revision.change else { return count }
            if revision.isReversed == true { return count }
            return count + 1
        }
    }

    var wasRescheduled: Bool { rescheduleCount > 0 }

    /// 所有相关原话，按时间排序
    var utteranceIDs: [UUID] {
        revisions.compactMap(\.utteranceID)
    }

    /// 我答应的、已经确认进待办的。
    /// 待确认的不算——「要不周五发？」在我点头之前不该出现在待办清单里，
    /// 否则「我答应了什么」立刻变成一堆我自己都没答应的事。
    var isOpenMine: Bool {
        promisor.isMe && status == .active
    }

    /// 我说的、但还等我确认的
    var awaitingMyConfirmation: Bool {
        promisor.isMe && status == .needsConfirmation
    }

    mutating func apply(_ change: RevisionChange, at time: Date, utteranceID: UUID?) {
        revisions.append(Revision(at: time, utteranceID: utteranceID, change: change))
        // 业务修改必须严格前进：历史补转/同录音修订可能带着相同或更早的 recordedAt，
        // 若 `updatedAt` 不前进，旧详情锚点与过期指令会误判为仍然有效（P1-05/P1-07）。
        if time > updatedAt {
            updatedAt = time
        } else if time == updatedAt {
            // 同一录音时间的二次变更仍需让旧版时间锚点失效；更早的补转原话不回退也不提前。
            updatedAt = updatedAt.addingTimeInterval(0.001)
        }
        businessVersion = mutationVersion + 1
        switch change {
        case .created(let due, let strength):
            self.due = due
            self.strength = strength
        case .dueChanged(_, let to), .dueCorrected(_, let to):
            self.due = to
        case .strengthChanged(_, let to):
            self.strength = to
        case .confirmed:
            if status == .needsConfirmation { status = .active }
        case .statusChanged(_, let to):
            status = to
        }
    }
}
