import Foundation
import Combine

/// 正在进行的转写任务进度（按录音条目 ID 索引）。
///
/// 与 `AudioLibrary.items` 分开：进度是高频变化数据，不应该触发列表全量重排、
/// 话题重算或日期柱重绘；界面单独观察本对象即可。
///
/// 每个录音条目同一时刻只接受一个任务令牌（`begin(_:token:)` 登记）：
/// 删除、替换或重新投递会让旧令牌失效，旧任务的迟到回调、清理与终态都无法
/// 污染新任务的状态。
@MainActor
final class TranscriptionMonitor: ObservableObject {

    static let shared = TranscriptionMonitor()

    struct Live: Equatable {
        var progress: TranscriptionProgress
        var startedAt: Date
    }

    @Published private(set) var live: [String: Live] = [:]

    private var tokens: [String: UUID] = [:]
    private var throttles: [String: TranscriptionProgressThrottle] = [:]
    private var clearTasks: [String: Task<Void, Never>] = [:]

    private init() {}

    /// 当前是否有排队/转写中的任务（补转批次期间保持屏幕常亮用）。
    var hasActiveTasks: Bool { !tokens.isEmpty }

    private func syncScreenAwake() {
        ScreenAwakeKeeper.set("transcribe", !tokens.isEmpty)
    }

    /// 为一次新的转写任务登记令牌，并清掉该条目上一次的进度与延迟清理。
    @discardableResult
    func begin(_ id: String, token: UUID = UUID()) -> UUID {
        clearTasks[id]?.cancel()
        clearTasks[id] = nil
        throttles[id] = nil
        live.removeValue(forKey: id)
        tokens[id] = token
        syncScreenAwake()
        return token
    }

    func isCurrent(_ id: String, token: UUID) -> Bool {
        tokens[id] == token
    }

    /// 上报一条进度；令牌不符、终态之后的事件与乱序事件一律丢弃，高频更新按节流合并。
    func report(_ progress: TranscriptionProgress, for id: String, token: UUID) {
        guard tokens[id] == token else { return }
        if let previous = live[id]?.progress {
            // 终态不可被覆盖；同引擎不允许阶段回退，换引擎只接受阶段前进（例如回退到端侧）。
            guard !previous.stage.isTerminal,
                  TranscriptionProgressOrder.accepts(previous: previous, next: progress) else { return }
        }
        var throttle = throttles[id] ?? TranscriptionProgressThrottle(minimumInterval: 0.3)
        if live[id] != nil, !throttle.shouldPublish(progress) {
            return
        }
        throttle.markPublished(progress)
        throttles[id] = throttle

        var startedAt = live[id]?.startedAt ?? progress.updatedAt
        if let previous = live[id]?.progress, previous.engine != progress.engine, !progress.stage.isTerminal {
            // 换引擎重新计时的任务视为新尝试
            startedAt = progress.updatedAt
        }
        live[id] = Live(progress: progress, startedAt: startedAt)

        clearTasks[id]?.cancel()
        clearTasks[id] = nil
        if progress.stage.isTerminal {
            // 终态短暂保留，让列表行显示「保存成功 / 保留旧稿 / 失败」，随后交给 AudioLibrary 状态徽标。
            clearTasks[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { return }
                self?.dismiss(id, token: token)
            }
        }
    }

    /// 清除进度。传入令牌时只清自己的任务，避免旧任务退出时清掉新任务的排队状态。
    func clear(_ id: String, token: UUID? = nil) {
        if let token, tokens[id] != token { return }
        clearTasks[id]?.cancel()
        clearTasks[id] = nil
        throttles[id] = nil
        live.removeValue(forKey: id)
        tokens[id] = nil
        syncScreenAwake()
    }

    func progress(for id: String) -> TranscriptionProgress? {
        live[id]?.progress
    }

    /// 仅用于终态定时清理，不重置终态显示前不取消自身任务。
    private func dismiss(_ id: String, token: UUID) {
        guard tokens[id] == token else { return }
        clearTasks[id] = nil
        throttles[id] = nil
        live.removeValue(forKey: id)
        tokens[id] = nil
        syncScreenAwake()
    }
}
