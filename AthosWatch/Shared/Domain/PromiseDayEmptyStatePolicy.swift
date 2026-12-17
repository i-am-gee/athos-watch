import Foundation

/// 手机首页「当日事件」空态（P2-02）：按真实录音、转写和筛选状态分别表达，
/// 不再把「还没转写」「只转写出一部分」「完整转写但没有承诺」混成一句。
enum PromiseDayEmptyKind: Equatable {
    case filtered(String)
    case memoryRangeRestricted
    case waitingTranscript
    case partialTranscript
    case transcriptFailed
    case noPromiseFound
    case noRecording
}

struct PromiseDayEmptyInput: Equatable {
    /// 非 nil 表示当前筛选条件下没有事件，但当天其实有承诺。
    var filterLabel: String?
    /// 记忆范围不是「全部」且当天没有承诺。
    var memoryRangeRestricted: Bool
    var pendingAudio: Int
    var partialAudio: Int
    var completeAudio: Int
    var failedAudio: Int
}

enum PromiseDayEmptyStatePolicy {

    static func kind(for input: PromiseDayEmptyInput) -> PromiseDayEmptyKind {
        if let filterLabel = input.filterLabel { return .filtered(filterLabel) }
        // 真实录音状态优先于记忆范围限制：范围内还在等待/部分/失败的转写不能被范围提示盖掉。
        if input.pendingAudio > 0 { return .waitingTranscript }
        if input.partialAudio > 0 { return .partialTranscript }
        if input.failedAudio > 0 { return .transcriptFailed }
        if input.memoryRangeRestricted { return .memoryRangeRestricted }
        if input.completeAudio > 0 { return .noPromiseFound }
        return .noRecording
    }

    static func title(for kind: PromiseDayEmptyKind) -> String {
        switch kind {
        case .filtered(let label): return "没有「\(label)」的事件"
        case .memoryRangeRestricted: return "这一天没有记到承诺"
        case .waitingTranscript: return "等待转写"
        case .partialTranscript: return "已收到部分转写"
        case .transcriptFailed: return "这段录音未能转写"
        case .noPromiseFound: return "这段没有发现明确承诺"
        case .noRecording: return "还没有记录"
        }
    }

    static func detail(for kind: PromiseDayEmptyKind) -> String {
        switch kind {
        case .filtered: return "可以切换筛选，查看其他状态的承诺。"
        case .memoryRangeRestricted: return "当前只显示所选记忆范围内记下的事；可在设置里调整记忆范围。"
        case .waitingTranscript: return "转写完成后会自动整理承诺。"
        case .partialTranscript: return "更多内容仍在处理中。"
        case .transcriptFailed: return "录音已保留，可在录音页查看。"
        case .noPromiseFound: return "录音和原话已保留。"
        case .noRecording: return "录音后，Athos 会自动记下明确答应的事。"
        }
    }
}
