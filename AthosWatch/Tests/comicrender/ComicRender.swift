import AppKit
import Foundation
import SwiftUI

/// 每日漫画离屏成图（macOS）：用真实 `DailyComicPlanner` + 真实 `ComicCanvasView`（ComicPage）
/// 渲染 1 / 2 / 3 / 4 格样例，用于核对构图、景别与文字不遮挡（E3 C12/C13）。
@main
struct ComicRender {
    static var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "zh_CN")
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }()

    static func sentence(_ id: String, _ text: String, minute: Int) -> TranscriptSentence {
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 30))!
        return TranscriptSentence(
            id: id, audioSegmentID: "seg", audioOffset: Double(minute) * 60, audioDuration: 4,
            text: text, wallTime: base.addingTimeInterval(Double(minute) * 60),
            isTimeEstimated: false, speaker: .other(name: "同事 A")
        )
    }

    static func action(_ id: String, _ text: String, deadline: String? = nil, evidence: [String]) -> ResolvedActionItem {
        ResolvedActionItem(
            id: id, localID: nil, topicID: "t-\(id)", text: text, originalText: text,
            deadlineText: deadline, isEdited: false, isManual: false,
            linkedCommitmentID: nil, pendingCommandID: nil, needsRelink: false,
            evidenceSentenceIDs: evidence, sourceActionID: id
        )
    }

    static func topic(_ index: Int, title: String, summary: String, sentences: [TranscriptSentence]) -> TopicDisplayItem {
        let start = sentences.first?.wallTime ?? Date()
        return TopicDisplayItem(
            id: "topic-\(index)", order: index, title: title, summary: summary,
            startAt: start, endAt: start.addingTimeInterval(120),
            sentences: sentences, actionItems: [], speakers: ["同事 A"]
        )
    }

    @MainActor
    static func render(_ comic: DailyComic, to url: URL) throws {
        let renderer = ImageRenderer(content:
            ComicPage(comic: comic)
                .frame(width: 1080, height: 1440)
        )
        renderer.scale = 1
        renderer.isOpaque = true
        guard let cg = renderer.cgImage else {
            throw NSError(domain: "ComicRender", code: 1, userInfo: [NSLocalizedDescriptionKey: "ImageRenderer 未产出图像"])
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ComicRender", code: 2, userInfo: [NSLocalizedDescriptionKey: "PNG 编码失败"])
        }
        try data.write(to: url, options: .atomic)
    }

    static func makeComic(topics: [TopicDisplayItem]?, sentences: [TranscriptSentence],
                          actions: [ResolvedActionItem]) -> DailyComic? {
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18))!
        let input = DailyComicInput(
            day: day, dayKey: "2026-12-18", calendar: calendar,
            topics: topics, sentences: sentences, actions: actions,
            isPartialContent: false, completenessNotes: [], sourceSignature: "sig"
        )
        return DailyComicPlanner.plan(input)
    }

    @MainActor
    static func main() async {
        let outputDir: URL
        if CommandLine.arguments.count > 1 {
            outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        } else {
            outputDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("docs/acceptance/screenshots/1103261218", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let s1 = sentence("s1", "那周五之前能给我完整名单吗？", minute: 0)
        let s2 = sentence("s2", "北京先选五家门店试点，望京和国贸各一家。", minute: 1)
        let s3 = sentence("s3", "供应商那边报价调整，确认了没有？", minute: 5)
        let s4 = sentence("s4", "周末天气怎么样？", minute: 9)
        let s5 = sentence("s5", "周一下午先对流程，再约下周门店培训。", minute: 12)

        let t1 = topic(1, title: "北京门店试点名单与培训安排", summary: "确定北京先选五家门店试点，我周五前把名单发给同事 A。", sentences: [s1, s2, s5])
        let t2 = topic(2, title: "供应商报价调整与付款周期", summary: "供应商报价调整，付款周期改为月结 30 天。", sentences: [s3])
        let t3 = topic(3, title: "周末天气与休闲安排", summary: "周末降温，适合室内活动。", sentences: [s4])
        let a1 = action("a1", "周五前把试点门店名单发给同事 A", deadline: "周五之前", evidence: ["s1"])
        let a2 = action("a2", "周一下午先对培训流程", deadline: "周一下午", evidence: ["s5"])

        // 1 格：单话题、无摘要、无待办（只生成开场格，不强行补满）
        let singlePlain = topic(1, title: "一个简短的同步", summary: "", sentences: [sentence("one", "今天的进度先同步到这儿。", minute: 0)])
        // 2 格：单话题 + 待办（开场 + 接下来）
        let singleWithAction = topic(1, title: "预算确认", summary: "", sentences: [sentence("two", "预算按 12 万执行。", minute: 0)])
        // 3 格：两个话题 + 待办（开场 + 讨论 + 接下来）
        let twoTopics = [t1, t2]
        // 4 格：三个话题 + 待办（开场 + 讨论 + 讨论 + 接下来）
        let fourPanels = [t1, t2, t3]

        let oneSentence = sentence("one", "今天的进度先同步到这儿。", minute: 0)
        let twoSentence = sentence("two", "预算按 12 万执行。", minute: 0)
        let scenarios: [(name: String, expected: Int, comic: DailyComic?)] = [
            // 1 格：只有真实原话、没有可用话题（待整理简版）
            ("comic-1-panel", 1, makeComic(topics: nil, sentences: [oneSentence], actions: [])),
            // 2 格：单话题、无摘要、无待办（开场 + 原话，不强行补满）
            ("comic-2-panels", 2, makeComic(topics: [singlePlain], sentences: [oneSentence], actions: [])),
            // 3 格：单话题 + 待办（开场 + 原话 + 接下来）
            ("comic-3-panels", 3, makeComic(topics: [singleWithAction], sentences: [twoSentence],
                                            actions: [action("a2g", "预算表发给财务", evidence: ["two"])])),
            // 4 格：三个话题 + 待办（开场 + 讨论 + 讨论 + 接下来）
            ("comic-4-panels", 4, makeComic(topics: fourPanels, sentences: [s1, s2, s3, s4, s5], actions: [a1, a2]))
        ]

        var allOK = true
        for (name, expected, comic) in scenarios {
            guard let comic else {
                print("FAIL \(name): 规划返回 nil")
                allOK = false
                continue
            }
            guard comic.panels.count == expected else {
                print("FAIL \(name): 期望 \(expected) 格，实际 \(comic.panels.count) 格")
                allOK = false
                continue
            }
            let url = outputDir.appendingPathComponent("\(name).png")
            do {
                try render(comic, to: url)
                let poses = comic.panels.map { $0.visualPlan?.pose.rawValue ?? "nil" }
                let shots = comic.panels.map { $0.visualPlan?.shot.rawValue ?? "nil" }
                let comps = comic.panels.map { $0.visualPlan?.composition.rawValue ?? "nil" }
                print("PASS \(name): \(comic.panels.count) 格 → \(url.lastPathComponent)")
                print("     姿态=\(poses) 景别=\(shots) 构图=\(comps)")
            } catch {
                print("FAIL \(name): \(error)")
                allOK = false
            }
        }
        exit(allOK ? 0 : 1)
    }
}
