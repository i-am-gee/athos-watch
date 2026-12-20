import Foundation

/// 单段录音转写的阶段。用于手机端进度展示，纯值类型，可在 macOS 上跑回归。
///
/// 目标：长录音转写时不再黑盒等待——每个阶段都说清楚在做什么、做到哪一步；
/// 没有可靠分母的步骤只显示阶段与活动指示，不伪造百分比。
public enum TranscriptionStage: String, Sendable, Codable, Equatable, CaseIterable {
    case queued
    case normalizing
    case preparingEngine
    case transcribing
    case auditing
    case repairing
    case saving
    case finished
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .finished, .failed, .cancelled: return true
        default: return false
        }
    }

    public var isActive: Bool { !isTerminal }
}

/// 一次转写任务对外暴露的进度快照。
public struct TranscriptionProgress: Sendable, Equatable {
    public var stage: TranscriptionStage
    /// 当前实际执行的引擎（whisperkit-large-v3 / speech-analyzer / on-device / server / cloud），可为空
    public var engine: String?
    /// 已完成量（窗口数 / 音频秒数 / 缺口数 / 字节），无可靠进度时为 nil
    public var completed: Double?
    /// 总量；与 completed 配对决定是否有可信百分比
    public var total: Double?
    /// 补充说明（如「改用 Apple 端侧识别」「正在加载本机模型」）
    public var note: String?
    /// 计数单位（窗 / 秒 / 处 / 字节），用于详细文案
    public var unit: String?
    public var updatedAt: Date

    public init(
        stage: TranscriptionStage,
        engine: String? = nil,
        completed: Double? = nil,
        total: Double? = nil,
        note: String? = nil,
        unit: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.stage = stage
        self.engine = engine
        self.completed = completed
        self.total = total
        self.note = note
        self.unit = unit
        self.updatedAt = updatedAt
    }

    /// 可信进度 0…1：仅当 completed/total 合理时给出，否则 nil（界面显示活动指示而不是假进度）。
    public var fraction: Double? {
        guard let completed, let total,
              completed.isFinite, total.isFinite,
              total > 0, completed >= 0 else { return nil }
        return min(1, max(0, completed / total))
    }

    /// 主标题文案（中文）。
    public var title: String {
        switch stage {
        case .queued:
            return "排队等待转写"
        case .normalizing:
            return "正在预处理音频"
        case .preparingEngine:
            return "正在准备转写引擎"
        case .transcribing:
            return engineDisplayName.map { "正在转写 · \($0)" } ?? "正在转写"
        case .auditing:
            return "正在核对转写完整度"
        case .repairing:
            return "正在补转缺口"
        case .saving:
            return "正在保存转写结果"
        case .finished:
            return "转写完成"
        case .failed:
            return "转写失败"
        case .cancelled:
            return "转写已取消"
        }
    }

    /// 第二行详细文案：百分比、窗口/缺口计数或补充说明。
    public var detailText: String {
        var parts: [String] = []
        if let note, !note.isEmpty { parts.append(note) }
        switch stage {
        case .normalizing:
            if let fraction { parts.append("已完成 \(Int((fraction * 100).rounded()))%") }
        case .transcribing, .repairing:
            if let completed, let total, total > 0 {
                let done = Int(max(0, min(completed, total)).rounded(.down))
                let resolvedUnit = unit ?? (stage == .repairing ? "处" : "窗")
                if stage == .repairing {
                    parts.append("已补 \(done)/\(Int(total)) \(resolvedUnit)")
                } else {
                    parts.append("\(done)/\(Int(total)) \(resolvedUnit)")
                }
            }
            if let fraction { parts.append("\(Int((fraction * 100).rounded()))%") }
        case .preparingEngine:
            if let fraction { parts.append("已下载 \(Int((fraction * 100).rounded()))%") }
        default:
            break
        }
        return parts.joined(separator: " · ")
    }

    private var engineDisplayName: String? {
        guard let engine, !engine.isEmpty else { return nil }
        let lower = engine.lowercased()
        if lower.contains("whisper") { return "本机模型" }
        if lower.contains("speech-analyzer") || lower.contains("apple") || lower.contains("on-device") { return "本机识别" }
        if lower.contains("cloud") { return "云端模型" }
        if lower.contains("server") { return "系统服务" }
        return engine
    }

    /// 用于界面是否展示进度条：有可信比例才显示确定进度条。
    public var hasMeasuredFraction: Bool { fraction != nil }
}

/// 进度节流：高频回调（WhisperKit 每个 token、归一化每帧）合并到约 0.3 秒一次；
/// 阶段切换与终态立即发布，保证界面不会卡顿又能及时响应。
public struct TranscriptionProgressThrottle: Sendable {
    public let minimumInterval: TimeInterval
    private var lastPublishedAt: Date?
    private var lastStage: TranscriptionStage?

    public init(minimumInterval: TimeInterval = 0.3) {
        self.minimumInterval = minimumInterval
    }

    public mutating func shouldPublish(_ progress: TranscriptionProgress, now: Date = Date()) -> Bool {
        guard let lastPublishedAt, let lastStage else { return true }
        if progress.stage != lastStage { return true }
        if progress.stage.isTerminal || progress.stage == .saving { return true }
        if progress.fraction == 1, progress.stage != .saving { return true }
        return now.timeIntervalSince(lastPublishedAt) >= minimumInterval
    }

    public mutating func markPublished(_ progress: TranscriptionProgress, at now: Date = Date()) {
        lastPublishedAt = now
        lastStage = progress.stage
    }

    public mutating func reset() {
        lastPublishedAt = nil
        lastStage = nil
    }
}

/// 进度阶段排序：用于防止乱序到达的迟到回调把界面回退到更早阶段。
public enum TranscriptionProgressOrder {
    public static func rank(_ stage: TranscriptionStage) -> Int {
        switch stage {
        case .queued: return 0
        case .normalizing: return 1
        case .preparingEngine: return 2
        case .transcribing: return 3
        case .auditing: return 4
        case .repairing: return 5
        case .saving: return 6
        case .finished: return 7
        case .failed: return 8
        case .cancelled: return 9
        }
    }

    /// 是否接受新进度。同一阶段内进度只允许前进（除非换引擎）；终态一律接受；
    /// 引擎切换（如本机失败改走备用）允许重新从头计。
    public static func accepts(previous: TranscriptionProgress, next: TranscriptionProgress) -> Bool {
        if next.stage.isTerminal { return true }
        if previous.stage.isTerminal { return false }
        let previousRank = rank(previous.stage)
        let nextRank = rank(next.stage)
        if nextRank < previousRank {
            // 只在换引擎时允许回退阶段（例如转写失败回退到备用引擎重新准备）
            return next.engine != previous.engine
        }
        if nextRank == previousRank,
           let oldFraction = previous.fraction,
           let newFraction = next.fraction,
           newFraction + 0.0001 < oldFraction {
            return next.engine != previous.engine
        }
        return true
    }
}
