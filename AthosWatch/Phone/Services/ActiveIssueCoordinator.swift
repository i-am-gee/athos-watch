import Foundation

/// 把当前业务状态换算成「现在仍需要用户处理的问题」。
///
/// 只做纯映射：不读磁盘、不看历史日志，便于测试与复用；话题页顶栏只展示一个
/// 告警图标，展开后展示这里归一化排序后的完整列表。
public struct IssueSnapshot: Equatable {
    public var day: Date
    public var storeReadOnly: Bool
    public var storeError: String?
    public var dayFailedMessage: String?
    public var isStale: Bool
    public var isOrganizing: Bool
    public var pendingTranscription: Bool
    public var failedTranscription: Bool
    public var partialTranscription: Bool
    public var modelUnavailable: Bool
    public var modelFailedReason: String?
    public var actionStoreReadOnly: Bool
    public var actionStoreError: String?
    public var failedCommitmentCount: Int
    public var commitmentAttentionCount: Int
    public var dayNotes: [String]

    public init(
        day: Date,
        storeReadOnly: Bool = false,
        storeError: String? = nil,
        dayFailedMessage: String? = nil,
        dayNotes: [String] = [],
        isStale: Bool = false,
        isOrganizing: Bool = false,
        pendingTranscription: Bool = false,
        failedTranscription: Bool = false,
        partialTranscription: Bool = false,
        modelUnavailable: Bool = false,
        modelFailedReason: String? = nil,
        actionStoreReadOnly: Bool = false,
        actionStoreError: String? = nil,
        failedCommitmentCount: Int = 0,
        commitmentAttentionCount: Int = 0
    ) {
        self.day = day
        self.storeReadOnly = storeReadOnly
        self.storeError = storeError
        self.dayFailedMessage = dayFailedMessage
        self.isStale = isStale
        self.isOrganizing = isOrganizing
        self.pendingTranscription = pendingTranscription
        self.failedTranscription = failedTranscription
        self.partialTranscription = partialTranscription
        self.modelUnavailable = modelUnavailable
        self.modelFailedReason = modelFailedReason
        self.actionStoreReadOnly = actionStoreReadOnly
        self.actionStoreError = actionStoreError
        self.failedCommitmentCount = failedCommitmentCount
        self.commitmentAttentionCount = commitmentAttentionCount
        self.dayNotes = dayNotes
    }
}

public enum ActiveIssueCoordinator {

    /// - Parameter previous: 上一次仍在展示的问题列表。仍持续存在的问题沿用其首次发现时间，
    ///   避免每次状态重算都把发生时间改成 `now`；恢复后从 `previous` 消失，下次再出现按新时间记录（review R14）。
    public static func issues(
        for snapshot: IssueSnapshot,
        now: Date = Date(),
        previous: [ActiveIssue] = []
    ) -> [ActiveIssue] {
        var issues: [ActiveIssue] = []

        if snapshot.storeReadOnly {
            issues.append(ActiveIssue(
                id: "storage-read-only",
                severity: .critical,
                title: "话题与待办记录需要恢复",
                detail: snapshot.storeError ?? "记录当前只读，暂时无法保存新内容；可备份原记录并重建。",
                category: .storage,
                actionTitle: "查看恢复入口",
                actionKind: .recoverStorage,
                occurredAt: now
            ))
        } else if let error = snapshot.storeError, !error.isEmpty {
            issues.append(ActiveIssue(
                id: "storage-error",
                severity: .warning,
                title: "记录保存遇到问题",
                detail: error,
                category: .storage,
                actionTitle: "查看运行日志",
                actionKind: .openLog,
                occurredAt: now
            ))
        }

        if let message = snapshot.dayFailedMessage {
            issues.append(ActiveIssue(
                id: "day-failed",
                severity: .critical,
                title: "这一天的整理没有完成",
                detail: message + (snapshot.isOrganizing ? "" : "。可重试整理，原始转写不受影响。"),
                category: .topic,
                actionTitle: "重试整理",
                actionKind: .organize,
                occurredAt: now
            ))
        }

        if snapshot.isStale {
            issues.append(ActiveIssue(
                id: "day-stale",
                severity: .warning,
                title: "话题内容已过期",
                detail: "转写内容有更新，旧话题与待办已隐藏以避免引用错误的原话。请重新整理。",
                category: .topic,
                actionTitle: "重新整理",
                actionKind: .organize,
                occurredAt: now
            ))
        }

        let notes = snapshot.dayNotes.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !notes.isEmpty {
            issues.append(ActiveIssue(
                id: "day-notes",
                severity: .warning,
                title: "这一天的整理有补充提示",
                detail: notes.joined(separator: "\n"),
                category: .topic,
                actionTitle: "查看运行日志",
                actionKind: .openLog,
                occurredAt: now
            ))
        }

        if snapshot.failedTranscription {
            issues.append(ActiveIssue(
                id: "transcription-failed",
                severity: .warning,
                title: "有录音转写失败",
                detail: "可在录音页点重试；转写成功后会自动重新整理这一天的话题。",
                category: .transcription,
                actionTitle: "去录音页处理",
                actionKind: .openAudio,
                occurredAt: now
            ))
        }

        if snapshot.pendingTranscription {
            issues.append(ActiveIssue(
                id: "transcription-pending",
                severity: .warning,
                title: "有录音还在等待转写",
                detail: "转写完成后会自动补齐这一天的话题与待办。",
                category: .transcription,
                actionTitle: "去录音页查看",
                actionKind: .openAudio,
                occurredAt: now
            ))
        }

        if snapshot.partialTranscription {
            issues.append(ActiveIssue(
                id: "transcription-partial",
                severity: .warning,
                title: "部分录音有识别缺口",
                detail: "原话与话题可能不完整，可在录音页重试补转。",
                category: .transcription,
                actionTitle: "去录音页重试",
                actionKind: .openAudio,
                occurredAt: now
            ))
        }

        if snapshot.failedCommitmentCount > 0 {
            issues.append(ActiveIssue(
                id: "commitment-failed",
                severity: .warning,
                title: "有 \(snapshot.failedCommitmentCount) 条加入承诺未同步",
                detail: "本机已保存待办，但还没有确认写入承诺账本；可到「答应了什么」重试或取消。",
                category: .commitment,
                actionTitle: "查看承诺",
                actionKind: .openPromises,
                occurredAt: now
            ))
        }

        if snapshot.commitmentAttentionCount > 0 {
            issues.append(ActiveIssue(
                id: "commitment-attention",
                severity: .warning,
                title: "有 \(snapshot.commitmentAttentionCount) 条本机待办需要修复关联",
                detail: "这些待办还没有关联到正式的承诺记录，可到「答应了什么」查看并重新加入。",
                category: .commitment,
                actionTitle: "查看承诺",
                actionKind: .openPromises,
                occurredAt: now
            ))
        }

        if snapshot.actionStoreReadOnly {
            issues.append(ActiveIssue(
                id: "action-store-read-only",
                severity: .warning,
                title: "待办编辑记录当前只读",
                detail: snapshot.actionStoreError ?? "暂时无法修改或删除待办，已有待办仍会正常显示。",
                category: .storage,
                actionTitle: "查看运行日志",
                actionKind: .openLog,
                occurredAt: now
            ))
        }

        if snapshot.modelUnavailable {
            issues.append(ActiveIssue(
                id: "model-unavailable",
                severity: .warning,
                title: "本机语义模型尚未就绪",
                detail: "已转写的原话仍在。可在录音页右上角进入设置，下载本机 Qwen3-4B 模型后按话题整理，不依赖 Apple Intelligence。",
                category: .model,
                actionTitle: "去录音页设置",
                actionKind: .openSettings,
                occurredAt: now
            ))
        } else if let reason = snapshot.modelFailedReason {
            issues.append(ActiveIssue(
                id: "model-failed",
                severity: .warning,
                title: "本机语义模型上次未能就绪",
                detail: "\(reason)。可在录音页右上角进入设置重试下载或载入。",
                category: .model,
                actionTitle: "去录音页设置",
                actionKind: .openSettings,
                occurredAt: now
            ))
        }

        let normalized = ActiveIssueList.normalize(issues)
        guard !previous.isEmpty else { return normalized }
        var firstSeen: [String: Date] = [:]
        for item in previous {
            if let at = item.occurredAt,
               let existing = firstSeen[item.id] {
                firstSeen[item.id] = min(existing, at)
            } else if let at = item.occurredAt {
                firstSeen[item.id] = at
            }
        }
        return normalized.map { issue in
            guard let at = firstSeen[issue.id] else { return issue }
            return ActiveIssue(
                id: issue.id,
                severity: issue.severity,
                title: issue.title,
                detail: issue.detail,
                category: issue.category,
                actionTitle: issue.actionTitle,
                actionKind: issue.actionKind,
                occurredAt: at
            )
        }
    }
}

/// 界面侧问题历史：持续存在的问题保留首次发现时间，问题恢复后自动清出（review R14）。
public final class ActiveIssueTracker {
    private var last: [ActiveIssue] = []

    public init() {}

    public func update(_ snapshot: IssueSnapshot, now: Date = Date()) -> [ActiveIssue] {
        let next = ActiveIssueCoordinator.issues(for: snapshot, now: now, previous: last)
        last = next
        return next
    }

    public var current: [ActiveIssue] { last }
}
