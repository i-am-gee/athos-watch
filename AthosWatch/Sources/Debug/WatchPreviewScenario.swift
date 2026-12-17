#if DEBUG
import SwiftUI

// MARK: - 启动参数

enum WatchPreviewScenario: String, CaseIterable {
    case idle, firstRun, listening, noSpeech, recording, recordingLong, recordingDayPlus
    case interrupted, saved, noSegments
    case promises, promisesEmpty, promisesHistoryPending, promiseDetail, promiseDetailRecording
    case promiseDetailHandled, ledgerReadOnly, longEnglish, crossDay, largeText, overflowCombo
    case review, reviewEmpty
    case sync, syncOffline, syncPending3, syncNotActivated
    case partialTranscript, fullTranscript
    case microphoneDenied, saveFailed
    case damagedSegment, library, libraryMany, segmentDetail, segmentDetailRecording
    case segmentDetailWriting, longText
    /// 审查用探针（不是产品界面）：按时间线切换真实 AthosMarkView 的呼吸与减少动态效果。
    case markMotionProbe
}

struct WatchPreviewConfig {
    let scenario: WatchPreviewScenario
    let dimmed: Bool

    static var current: WatchPreviewConfig? {
        let args = ProcessInfo.processInfo.arguments
        var scenario: WatchPreviewScenario?
        if let index = args.firstIndex(of: "-uiScenario"), index + 1 < args.count {
            scenario = WatchPreviewScenario(rawValue: args[index + 1])
        } else if args.contains("-recordingUI") {
            scenario = .recording
        }
        guard let scenario else { return nil }
        return WatchPreviewConfig(scenario: scenario, dimmed: args.contains("-dimmed"))
    }
}

/// DEBUG 演示页内部的纯内存导航（不触碰真实账本 / 链路）。
enum PreviewRoute: Hashable {
    case promises, review, sync, library, promiseDetail, segmentDetail
}

// MARK: - 内存演示数据（不写账本、不录音、不发消息）

extension PromiseAnchor {
    static let previewActive = PromiseAnchor(status: .active, promisorIsMe: true)
}

enum WatchPreviewData {

    static let activeCards: [PromiseCardModel] = [
        PromiseCardModel(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            title: "把报价发给小李",
            dueText: "周五前",
            rescheduleCount: 1,
            anchor: .previewActive
        ),
        PromiseCardModel(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            title: "整理会议纪要",
            dueText: "明天 18:00",
            rescheduleCount: 0,
            anchor: .previewActive
        ),
        PromiseCardModel(
            id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            title: "确认下周供应商评审的会议安排，并把最终版本的中文与 English 说明一起发给项目组所有相关同事",
            dueText: "12月25日 23:59",
            rescheduleCount: 0,
            anchor: .previewActive
        )
    ]

    /// 连续英文、无空格长串：验证换行不截断（G06 / P2-01-R2）。
    static let longEnglishCard = PromiseCardModel(
        id: UUID(uuidString: "55555555-5555-5555-5555-555555555555")!,
        title: "Please review https://intranet.example.com/projects/2026/Q4-supplier-review-deck-final-version-with-all-appendix-tables-and-english-notes before Friday morning",
        dueText: "周五前",
        rescheduleCount: 0,
        anchor: .previewActive
    )

    /// 最大字号组合：连续无空格长串 + 超长中文标题 + 长日期 + 改期说明（P2-01-R2 补证）。
    static let overflowComboCard = PromiseCardModel(
        id: UUID(uuidString: "77777777-7777-7777-7777-777777777777")!,
        title: "DeadlineApproachingSupercalifragilisticexpialidociousTokenWithoutAnyBreakOpportunity 确认下周供应商评审会议安排并把最终版本的中文与 English 说明一起发给项目组所有相关同事",
        dueText: "12月24日 23:59",
        rescheduleCount: 2,
        anchor: .previewActive
    )

    /// 跨日与明确的 23:59（P2-02 修复后由 WatchCopy.dueText 计算）。
    static let crossDayCards: [PromiseCardModel] = {
        let calendar = WatchCopy.shanghaiCalendar
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let todayLate = calendar.date(byAdding: DateComponents(day: 0, hour: 23, minute: 59), to: startOfToday)
            ?? now
        let tomorrowEarly = calendar.date(byAdding: DateComponents(day: 1, minute: 30), to: startOfToday)
            ?? now
        let tomorrowEnd = calendar.date(byAdding: DateComponents(day: 1, hour: 23, minute: 59, second: 59), to: startOfToday)
            ?? now
        let explicit2359 = calendar.date(byAdding: DateComponents(day: 2, hour: 23, minute: 59), to: startOfToday)
            ?? now
        return [
            PromiseCardModel(
                id: UUID(uuidString: "66666666-6666-6666-6666-666666666661")!,
                title: "今天晚上给出答复",
                dueText: WatchCopy.dueText(todayLate, now: now),
                rescheduleCount: 0,
                anchor: .previewActive
            ),
            PromiseCardModel(
                id: UUID(uuidString: "66666666-6666-6666-6666-666666666662")!,
                title: "跨零点后提交周报",
                dueText: WatchCopy.dueText(tomorrowEarly, now: now),
                rescheduleCount: 0,
                anchor: .previewActive
            ),
            PromiseCardModel(
                id: UUID(uuidString: "66666666-6666-6666-6666-666666666663")!,
                title: "明天结束前确认预算",
                dueText: WatchCopy.dueText(tomorrowEnd, now: now),
                rescheduleCount: 0,
                anchor: .previewActive
            ),
            PromiseCardModel(
                id: UUID(uuidString: "66666666-6666-6666-6666-666666666664")!,
                title: "明确时刻 23:59 交付",
                dueText: WatchCopy.dueText(explicit2359, now: now),
                rescheduleCount: 0,
                anchor: .previewActive
            )
        ]
    }()

    static let detail = PromiseDetailModel(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
        title: "把报价发给小李",
        dueText: "周五前",
        rescheduleCount: 1,
        utterances: ["我周五前把报价发给小李。", "改成周五之前一定发。"],
        anchor: .previewActive
    )

    /// 手机已处理（完成）后详情页应显示的状态（P1-02）。
    static let handledDetail = PromiseDetailModel(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
        title: "把报价发给小李",
        dueText: "周五前",
        rescheduleCount: 1,
        utterances: ["我周五前把报价发给小李。", "改成周五之前一定发。"],
        anchor: nil
    )

    static let periodText: String = {
        let base = WeeklyReview.compute(commitments: [], weekOf: Date())
        return WatchCopy.weekRange(weekStart: base.weekStart, weekEnd: base.weekEnd)
    }()

    static let review = WeeklyReviewModel(
        periodText: periodText,
        created: 8,
        createdWithoutDue: 3,
        rescheduled: 2,
        done: 5
    )

    static let emptyReview = WeeklyReviewModel(
        periodText: periodText,
        created: 0,
        createdWithoutDue: 0,
        rescheduled: 0,
        done: 0
    )

    static func libraryItems(includeDamaged: Bool) -> [LibraryItemModel] {
        var items = [
            LibraryItemModel(
                id: "preview-1",
                startedAt: Date().addingTimeInterval(-900),
                duration: 321,
                bytes: 2_800_000,
                isDamaged: false
            ),
            LibraryItemModel(
                id: "preview-2",
                startedAt: Date().addingTimeInterval(-7200),
                duration: 0,
                bytes: 2048,
                isDamaged: true
            )
        ]
        if !includeDamaged { items.removeAll { $0.isDamaged } }
        return items
    }

    /// 超过 60 段的列表：展示上限 60 条，totalCount 为真实总数。
    static func manyLibraryItems(total: Int) -> [LibraryItemModel] {
        (0..<total).map { index in
            LibraryItemModel(
                id: "preview-many-\(index)",
                startedAt: Date().addingTimeInterval(-Double(index) * 600 - 300),
                duration: 420 + Double(index % 5) * 30,
                bytes: 2_400_000 + index * 1024,
                isDamaged: false
            )
        }
    }

    static func recordingState(_ scenario: WatchPreviewScenario) -> RecordingViewState {
        switch scenario {
        case .listening:
            return RecordingViewState(phase: .listening, sessionSeconds: 12, hasDetectedSpeech: false, waitingForSpeech: false, firstTimeListening: true)
        case .noSpeech:
            return RecordingViewState(phase: .listening, sessionSeconds: 6, hasDetectedSpeech: false, waitingForSpeech: true, firstTimeListening: true)
        case .recording:
            return RecordingViewState(phase: .recording, sessionSeconds: 328, hasDetectedSpeech: true)
        case .recordingLong:
            return RecordingViewState(phase: .recording, sessionSeconds: 4325, hasDetectedSpeech: true)
        case .recordingDayPlus:
            // 跨日计时：超过 24 小时仍按 H:MM:SS 完整展示。
            return RecordingViewState(phase: .recording, sessionSeconds: 90061, hasDetectedSpeech: true)
        case .interrupted:
            return RecordingViewState(phase: .interrupted, sessionSeconds: 328, hasDetectedSpeech: true)
        case .saved:
            return RecordingViewState(phase: .idle, sessionSeconds: 0, notice: .saved(seconds: 328))
        case .noSegments:
            return RecordingViewState(phase: .idle, sessionSeconds: 0, notice: .noSpeech)
        default:
            return RecordingViewState()
        }
    }
}

// MARK: - 场景根视图

struct PreviewScenarioRoot: View {
    let config: WatchPreviewConfig
    @State private var path: [PreviewRoute] = []

    var body: some View {
        if config.scenario == .markMotionProbe {
            AthosMarkMotionProbe()
        } else {
            scenarioStack
        }
    }

    private var scenarioStack: some View {
        NavigationStack(path: $path) {
            Group {
                // 低亮度处理放在场景分发之前，所有场景（含待机首页、详情页）都走同一路径（P1-07）。
                if config.dimmed {
                    DimmedRecordingContent(phase: dimmedPhase, seconds: dimmedSeconds)
                } else {
                    content
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: PreviewRoute.self) { route in
                destination(route)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var dimmedPhase: RecordingPhase {
        switch config.scenario {
        case .listening, .noSpeech:
            return .listening
        case .recording, .recordingLong, .recordingDayPlus, .promiseDetailRecording, .segmentDetailRecording:
            return .recording
        case .interrupted:
            return .interrupted
        default:
            return .idle
        }
    }

    private var dimmedSeconds: Double {
        switch config.scenario {
        case .listening, .noSpeech: return 42
        case .recording: return 328
        case .recordingLong, .recordingDayPlus, .promiseDetailRecording, .segmentDetailRecording: return 4325
        case .interrupted: return 328
        default: return 0
        }
    }

    @ViewBuilder
    private func destination(_ route: PreviewRoute) -> some View {
        switch route {
        case .promises:
            PreviewPromisesPage(scenario: .promises, onOpenDetail: { _ in path.append(.promiseDetail) })
                .navigationTitle(WatchCopy.promises)
        case .review:
            ScrollView { WeeklyReviewContent(review: WatchPreviewData.review) }
                .background(AthosTheme.background)
                .navigationTitle(WatchCopy.review)
        case .sync:
            PreviewSyncPage(scenario: .sync)
                .navigationTitle(WatchCopy.syncAndLibrary)
        case .library:
            PreviewLibraryPage(includeDamaged: false, many: false)
                .navigationTitle(WatchCopy.library)
        case .promiseDetail:
            PreviewPromiseDetailPage(detail: WatchPreviewData.detail, recording: false)
                .navigationTitle(WatchCopy.promiseDetail)
        case .segmentDetail:
            PreviewSegmentDetailPage(item: WatchPreviewData.libraryItems(includeDamaged: false)[0], recording: false)
                .navigationTitle(WatchCopy.segmentDetail)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch config.scenario {
        case .idle, .firstRun, .longText:
            PreviewHomePage(
                state: WatchPreviewData.recordingState(.idle),
                tagline: config.scenario == .firstRun,
                active: config.scenario == .longText ? 34 : 0,
                syncPending: config.scenario == .longText ? 12 : 0,
                onOpenPromises: { path.append(.promises) },
                onOpenReview: { path.append(.review) },
                onOpenSync: { path.append(.sync) }
            )
        case .listening, .noSpeech, .recording, .recordingLong, .recordingDayPlus, .interrupted, .saved, .noSegments:
            PreviewHomePage(
                state: WatchPreviewData.recordingState(config.scenario),
                tagline: false,
                active: 3,
                syncPending: 0,
                onOpenPromises: { path.append(.promises) },
                onOpenReview: { path.append(.review) },
                onOpenSync: { path.append(.sync) }
            )
        case .microphoneDenied:
            PreviewHomePage(
                state: WatchPreviewData.recordingState(.idle),
                tagline: false,
                active: 0,
                syncPending: 0,
                alertTitle: WatchCopy.errorMicTitle,
                alertMessage: "请在设置中允许 Athos 使用麦克风。"
            )
        case .saveFailed:
            PreviewHomePage(
                state: WatchPreviewData.recordingState(.idle),
                tagline: false,
                active: 0,
                syncPending: 0,
                alertTitle: WatchCopy.errorSaveTitle,
                alertMessage: WatchCopy.saveFailureMessage
            )
        case .promises, .promisesEmpty, .promisesHistoryPending, .partialTranscript,
             .fullTranscript, .ledgerReadOnly, .longEnglish, .crossDay:
            PreviewPromisesPage(scenario: config.scenario, onOpenDetail: { _ in path.append(.promiseDetail) })
                .navigationTitle(WatchCopy.promises)
        case .largeText:
            PreviewPromisesPage(scenario: .promises, onOpenDetail: { _ in path.append(.promiseDetail) })
                .environment(\.dynamicTypeSize, .accessibility5)
                .navigationTitle(WatchCopy.promises)
        case .overflowCombo:
            PreviewPromisesPage(scenario: .overflowCombo, onOpenDetail: { _ in path.append(.promiseDetail) })
                .environment(\.dynamicTypeSize, .accessibility5)
                .navigationTitle(WatchCopy.promises)
        case .promiseDetail:
            PreviewPromiseDetailPage(detail: WatchPreviewData.detail, recording: false)
                .navigationTitle(WatchCopy.promiseDetail)
        case .promiseDetailRecording:
            PreviewPromiseDetailPage(detail: WatchPreviewData.detail, recording: true)
                .navigationTitle(WatchCopy.promiseDetail)
        case .promiseDetailHandled:
            PreviewPromiseDetailPage(detail: WatchPreviewData.handledDetail, recording: false)
                .navigationTitle(WatchCopy.promiseDetail)
        case .review, .reviewEmpty:
            ScrollView {
                WeeklyReviewContent(review: config.scenario == .review ? WatchPreviewData.review : WatchPreviewData.emptyReview)
            }
            .background(AthosTheme.background)
            .navigationTitle(WatchCopy.review)
        case .sync, .syncOffline, .syncPending3, .syncNotActivated:
            PreviewSyncPage(scenario: config.scenario)
                .navigationTitle(WatchCopy.syncAndLibrary)
        case .damagedSegment, .library, .libraryMany:
            PreviewLibraryPage(
                includeDamaged: config.scenario == .damagedSegment,
                many: config.scenario == .libraryMany
            )
            .navigationTitle(WatchCopy.library)
        case .segmentDetail:
            PreviewSegmentDetailPage(item: WatchPreviewData.libraryItems(includeDamaged: false)[0], recording: false)
                .navigationTitle(WatchCopy.segmentDetail)
        case .segmentDetailRecording:
            PreviewSegmentDetailPage(item: WatchPreviewData.libraryItems(includeDamaged: false)[0], recording: true)
                .navigationTitle(WatchCopy.segmentDetail)
        case .segmentDetailWriting:
            PreviewSegmentDetailPage(item: WatchPreviewData.libraryItems(includeDamaged: false)[0], recording: true, isWriting: true)
                .navigationTitle(WatchCopy.segmentDetail)
        case .markMotionProbe:
            AthosMarkMotionProbe()
        }
    }
}

// MARK: - 首页预览

private struct PreviewHomePage: View {
    let state: RecordingViewState
    let tagline: Bool
    let active: Int
    let syncPending: Int
    var alertTitle: String? = nil
    var alertMessage: String? = nil
    var onOpenPromises: () -> Void = {}
    var onOpenReview: () -> Void = {}
    var onOpenSync: () -> Void = {}

    @State private var showAlert = false

    var body: some View {
        HomeContent(
            state: state,
            showsFirstRunTagline: tagline,
            activeCount: active,
            syncPendingCount: syncPending,
            onStart: {
                if alertMessage != nil { showAlert = true }
            },
            onStop: {},
            onOpenPromises: onOpenPromises,
            onOpenReview: onOpenReview,
            onOpenSync: onOpenSync
        )
        .background(AthosTheme.background)
        .onAppear {
            if alertMessage != nil { showAlert = true }
        }
        .alert(alertTitle ?? "", isPresented: $showAlert) {
            Button(WatchCopy.errorAcknowledge, role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }
}

// MARK: - 承诺页预览（本地内存状态，可点按演示）

private struct PreviewPromisesPage: View {
    let scenario: WatchPreviewScenario
    var onOpenDetail: ((PromiseCardModel) -> Void)? = nil

    @State private var active: [PromiseCardModel]

    init(scenario: WatchPreviewScenario, onOpenDetail: ((PromiseCardModel) -> Void)? = nil) {
        self.scenario = scenario
        self.onOpenDetail = onOpenDetail
        switch scenario {
        case .promisesEmpty, .promisesHistoryPending:
            _active = State(initialValue: [])
        case .longEnglish:
            _active = State(initialValue: [WatchPreviewData.longEnglishCard])
        case .overflowCombo:
            _active = State(initialValue: [WatchPreviewData.overflowComboCard])
        case .crossDay:
            _active = State(initialValue: WatchPreviewData.crossDayCards)
        default:
            _active = State(initialValue: WatchPreviewData.activeCards)
        }
    }

    private var readOnly: Bool { scenario == .ledgerReadOnly }

    private var notice: String? {
        switch scenario {
        case .partialTranscript: return WatchCopy.syncTranscriptPartial
        case .fullTranscript: return WatchCopy.syncTranscriptFull
        default: return nil
        }
    }

    private var showsEmpty: Bool {
        scenario == .promisesEmpty || scenario == .partialTranscript || scenario == .promisesHistoryPending
    }

    private var emptyMessage: String {
        switch scenario {
        case .partialTranscript: return WatchCopy.emptyPartialMessage
        case .promisesHistoryPending: return "有 3 段待发送，恢复连接后将继续同步。"
        default: return WatchCopy.emptyWaitingMessage
        }
    }

    var body: some View {
        if railEnabled {
            railPreview
        } else {
        ScrollViewReader { proxy in
        List {
            if readOnly {
                AthosNoticeRow(text: WatchCopy.readOnlyNotice, color: AthosTheme.warning, systemImage: "lock.fill")
                    .listRowBackground(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
            }
            // 空态已经承载同一信息时不重复显示提示行（P2-04）。
            if !(showsEmpty && scenario == .partialTranscript), let notice {
                AthosNoticeRow(text: notice, color: AthosTheme.secondaryText, systemImage: "text.bubble")
                    .listRowBackground(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
            }
            if showsEmpty || active.isEmpty {
                Section {
                    AthosEmptyState(title: emptyTitle, message: emptyMessage)
                }
            } else {
                Section(WatchCopy.activeSection) {
                    ForEach(active) { card in
                        PromiseCardRow(
                            card: card,
                            onOpenDetail: onOpenDetail.map { open in { open(card) } },
                            onComplete: { active.removeAll { $0.id == card.id } },
                            actionsDisabled: readOnly
                        )
                        .listRowBackground(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
                        .id("card-\(card.id.uuidString)")
                    }
                }
            }
            // 滚动定位锚点：带 -uiScrollBottom 启动时滚到卡片底部（最大字号滚动证据）。
            Color.clear
                .frame(height: 1)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .id("promisesBottom")
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(AthosTheme.background)
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            let anchor: UnitPoint?
            if args.contains("-uiScrollBottom") {
                anchor = .bottom
            } else if let index = args.firstIndex(of: "-uiScrollRail"), index + 1 < args.count,
                      let rail = Int(args[index + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    withAnimation(.none) { proxy.scrollTo("rail-\(rail)", anchor: .center) }
                }
                return
            } else if let index = args.firstIndex(of: "-uiScrollCardCenter"), index + 1 < args.count {
                let cardID = args[index + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    withAnimation(.none) { proxy.scrollTo(cardID, anchor: .center) }
                }
                return
            } else {
                anchor = nil
            }
            guard let anchor else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                withAnimation(.none) { proxy.scrollTo("promisesBottom", anchor: anchor) }
            }
        }
        }
        }
    }

    /// 最大字号滚动取证的定位轨（仅预览页、仅在带 `-uiScrollRail` 参数时出现）：
    /// 在卡片上方叠加一层透明锚点（每 8pt 一个），不改变卡片布局与正式页面。
    private var railEnabled: Bool {
        scenario == .overflowCombo && ProcessInfo.processInfo.arguments.contains("-uiScrollRail")
    }

    private var emptyTitle: String {
        switch scenario {
        case .partialTranscript: return WatchCopy.emptyPartialTitle
        case .promisesHistoryPending: return WatchCopy.emptyPendingTitle
        default: return WatchCopy.emptyWaitingTitle
        }
    }

    /// 最大字号滚动取证的专用滚动视图（仅预览页、仅 overflowCombo + `-uiScrollRail` 时使用）：
    /// 用可定位的透明锚点轨（每 8pt 一个）把卡片任意位置滚到屏幕中央，不改变卡片本身。
    private var railPreview: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(WatchCopy.activeSection)
                        .font(.footnote)
                        .foregroundStyle(AthosTheme.secondaryText)
                    if let card = active.first {
                        PromiseCardRow(
                            card: card,
                            onOpenDetail: onOpenDetail.map { open in { open(card) } },
                            onComplete: { active.removeAll { $0.id == card.id } },
                            actionsDisabled: readOnly
                        )
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: AthosTheme.Radius.card, style: .continuous).fill(AthosTheme.container))
                        // 锚点轨放背景层：不参与布局，卡片高度不变，rail-n 即距卡片顶部 8n pt。
                        .background(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                ForEach(0..<260, id: \.self) { index in
                                    Color.clear
                                        .frame(width: 1, height: 8)
                                        .id("rail-\(index)")
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }
            .background(AthosTheme.background)
            .onAppear {
                let args = ProcessInfo.processInfo.arguments
                guard let index = args.firstIndex(of: "-uiScrollRail"),
                      index + 1 < args.count,
                      let rail = Int(args[index + 1]) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    withAnimation(.none) { proxy.scrollTo("rail-\(rail)", anchor: .center) }
                }
            }
        }
    }

}

// MARK: - 详情页预览

private struct PreviewPromiseDetailPage: View {
    let detail: PromiseDetailModel
    let recording: Bool
    var seconds: Double = 328

    var body: some View {
        VStack(spacing: 0) {
            if recording {
                RecordingBanner(phase: .recording, seconds: seconds, onReturn: {})
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                    .padding(.bottom, 4)
            }
            PromiseDetailContent(detail: detail)
        }
        .background(AthosTheme.background)
    }
}

private struct PreviewSegmentDetailPage: View {
    let item: LibraryItemModel
    let recording: Bool
    var isWriting: Bool = false
    var seconds: Double = 328

    var body: some View {
        VStack(spacing: 0) {
            if recording {
                RecordingBanner(phase: .recording, seconds: seconds, onReturn: {})
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                    .padding(.bottom, 4)
            }
            SegmentDetailContent(
                item: item,
                isRecording: recording,
                isPlaying: false,
                isWriting: isWriting,
                onTogglePlay: { false },
                onDelete: { false }
            )
        }
        .background(AthosTheme.background)
    }
}

// MARK: - 同步页预览

private struct PreviewSyncPage: View {
    let scenario: WatchPreviewScenario
    @State private var message: String?

    init(scenario: WatchPreviewScenario) {
        self.scenario = scenario
        if scenario == .syncNotActivated {
            // 展示点击「立即同步」后的真实判定文案（与 SyncStatusView 共用 SyncFeedbackPolicy）。
            _message = State(initialValue: SyncFeedbackPolicy.manualSyncMessage(queued: 0, pendingCount: 3, activated: false))
        } else {
            _message = State(initialValue: nil)
        }
    }

    private var model: SyncStatusModel {
        switch scenario {
        case .syncOffline:
            return SyncStatusModel(connection: .offline, pendingCount: 2, notice: nil, noticeIsWarning: false)
        case .syncPending3:
            return SyncStatusModel(connection: .connected, pendingCount: 3, notice: nil, noticeIsWarning: false)
        case .syncNotActivated:
            return SyncStatusModel(connection: .preparing, pendingCount: 3, notice: nil, noticeIsWarning: false)
        default:
            return SyncStatusModel(connection: .connected, pendingCount: 0, notice: WatchCopy.syncReceiptLanded, noticeIsWarning: false)
        }
    }

    private var libraryCount: Int {
        switch scenario {
        case .syncPending3, .syncNotActivated: return 3
        default: return 2
        }
    }

    private var activated: Bool { scenario != .syncNotActivated }
    private var pendingCount: Int { model.pendingCount }

    var body: some View {
        ScrollView {
            SyncStatusContent(
                model: model,
                libraryCount: libraryCount,
                versionText: AppVersion.display,
                syncMessage: message,
                isSyncing: false,
                transcriptNotice: nil,
                onSyncNow: {
                    // 与真实页面共用同一判定策略，演示未激活 / 仍有积压 / 已提交 / 确实没有的区别。
                    switch scenario {
                    case .syncNotActivated:
                        message = SyncFeedbackPolicy.manualSyncMessage(queued: 0, pendingCount: pendingCount, activated: activated)
                    case .syncPending3, .syncOffline:
                        message = SyncFeedbackPolicy.manualSyncMessage(queued: pendingCount, pendingCount: 0, activated: activated)
                    default:
                        message = SyncFeedbackPolicy.manualSyncMessage(queued: 0, pendingCount: 0, activated: activated)
                    }
                },
                onOpenLibrary: {}
            )
        }
        .background(AthosTheme.background)
    }
}

// MARK: - 本地录音页预览

private struct PreviewLibraryPage: View {
    @State private var items: [LibraryItemModel]
    private let totalCount: Int

    init(includeDamaged: Bool, many: Bool) {
        if many {
            let all = WatchPreviewData.manyLibraryItems(total: 61)
            _items = State(initialValue: Array(all.prefix(60)))
            totalCount = all.count
        } else {
            _items = State(initialValue: WatchPreviewData.libraryItems(includeDamaged: includeDamaged))
            totalCount = WatchPreviewData.libraryItems(includeDamaged: includeDamaged).count
        }
    }

    var body: some View {
        ScrollView {
            WatchLibraryContent(items: items, totalCount: totalCount) { _ in }
        }
        .background(AthosTheme.background)
    }
}
#endif
