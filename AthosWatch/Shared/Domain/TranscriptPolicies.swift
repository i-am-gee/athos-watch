import Foundation

/// 转写持久化前的写入门卫（纯逻辑，可被 `make promises` 断言）。
///
/// 背景：`transcripts.json` 是手机端唯一的转写历史。加载失败时如果直接把内存里的
/// 「空记录 + 一条新稿」写回去，原子写入保证不了历史不丢——它会用一条新记录覆盖
/// 整份旧历史。所以「加载时看到了什么」必须决定「能不能写、写之前要不要留副本」。
public enum TranscriptStoreState: Equatable {
    /// 文件不存在（全新安装或已被用户清掉）
    case absent
    /// 整表解码成功
    case clean
    /// 整表解码失败但逐条救回了一部分（有记录没救回来）
    case recovered(kept: Int, dropped: Int)
    /// 文件存在，但读不出或完全无法解码
    case unreadable
}

public enum TranscriptStorePolicy {
    public enum WriteDecision: Equatable {
        /// 正常覆盖
        case write
        /// 先把原始文件复制一份到备份路径，成功后再覆盖
        case writeAfterBackup
        /// 拒绝写入，保留原始文件原样
        case refuse
    }

    public static func decide(_ state: TranscriptStoreState) -> WriteDecision {
        switch state {
        case .absent, .clean:
            return .write
        case .recovered:
            return .writeAfterBackup
        case .unreadable:
            return .refuse
        }
    }
}

/// 新旧两版转写谁更值得保留（纯逻辑）。
///
/// 只看可核对的事实：字数、缺口秒数、旧记录是否被审计过（`complete`）。
/// v2.2.6 及更早的记录没有 `complete` 字段，解码为 `nil`——这是「未审计」，
/// **不能当成完整稿**，否则一份 15 字的历史残稿会把补回 1500 字的新稿挡在门外。
public enum TranscriptDowngradePolicy {

    public struct Snapshot: Equatable {
        public var complete: Bool?
        public var characters: Int
        public var gapSeconds: Double
        /// 切分管线版本：0 = 旧管线（或历史记录无字段），2 = utterance 级聚合 + 质量门控。
        public var pipelineVersion: Int

        public init(complete: Bool?, characters: Int, gapSeconds: Double, pipelineVersion: Int = 0) {
            self.complete = complete
            self.characters = characters
            self.gapSeconds = gapSeconds
            self.pipelineVersion = pipelineVersion
        }
    }

    public static func shouldKeep(old: Snapshot, new: Snapshot) -> Bool {
        // 旧稿有字、新稿一个字都没有：任何情况下都不覆盖
        if old.characters > 0 && new.characters == 0 { return true }
        // 新管线稿替换旧管线稿：2026-12-20 真机旧稿 21 条碎片（154 字、缺口 293.4s），
        // 新管线聚合+门控后 15 条原话（141 字、缺口 312.9s）——字数略少、缺口略大是因为
        // 幻觉/极短碎片被拒识，不能按旧口径的「字数与缺口」把它挡回去。
        // 新管线至少保留旧稿六成文字且缺口不显著扩大（≤20%+5s）时才允许替换。
        if new.pipelineVersion > old.pipelineVersion {
            if old.characters == 0 { return false }
            let enoughText = new.characters * 5 >= old.characters * 3
            let gapOK = new.gapSeconds <= old.gapSeconds * 1.2 + 5
            if enoughText && gapOK { return false }
        }
        // 旧稿至少 20 字，新稿不到一半：明显更差
        if old.characters >= 20 && new.characters * 2 < old.characters { return true }
        // 旧稿是核对过的完整稿，新稿不完整：保留旧稿
        if old.complete == true, new.complete != true { return true }
        // 新稿缺口更大、字数又没变多：保留旧稿（旧稿是否已审计都适用）
        if new.gapSeconds > old.gapSeconds + 0.5, new.characters <= old.characters { return true }
        // 旧稿明确不完整或未审计，但新稿字数更多、缺口没变差 → 接受新稿
        return false
    }
}

/// 手表账本收到一段转写时该不该处理（纯逻辑）。
///
/// 版本约定：
///   - 新协议带 `revision`（从 1 开始，每次成功保存 +1）；
///   - 旧协议（v2.2.6 及更早）不带版本号，**视为 legacy，不占用第 1 版**；
///   - 账本已应用过某版本，重复到达直接跳过；
///   - 收到比已应用版本更高的版本 → 作为修订，只补入账本里没有的句子。
public enum TranscriptRevisionDecision: Equatable {
    /// 首次处理这一段的转写
    case applyNew
    /// 更高版本的修订
    case applyRevision
    /// 同一版本或更旧版本：跳过
    case skipSameOrOlder
    /// 旧协议且账本里已有该段原话：跳过
    case skipLegacyProcessed
    /// 账本已应用过带版本号的新稿，又收到旧协议消息：跳过（旧消息不能回退）
    case skipStaleLegacy
}

public enum TranscriptRevisionGate {
    public static func decide(incoming: Int?, recorded: Int, processed: Bool) -> TranscriptRevisionDecision {
        if let incoming {
            if incoming <= recorded { return .skipSameOrOlder }
            return (processed || recorded > 0) ? .applyRevision : .applyNew
        }
        // 旧协议（无版本号）
        if recorded > 0 { return .skipStaleLegacy }
        if processed { return .skipLegacyProcessed }
        return .applyNew
    }
}
