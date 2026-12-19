import SwiftUI

/// 漫画页的固定设计尺寸（正图 1080 × 1440，分享/保存相册都使用这个尺寸）。
enum ComicLayout {
    static let width: CGFloat = 1080
    static let height: CGFloat = 1440
}

/// 界面里按宽度等比缩放的漫画画布。
struct ComicCanvasView: View {
    let comic: DailyComic

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / ComicLayout.width
            ComicPage(comic: comic)
                .frame(width: ComicLayout.width, height: ComicLayout.height)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .aspectRatio(ComicLayout.width / ComicLayout.height, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ComicAccessibilityText.make(for: comic))
    }
}

/// 漫画页的可访问文本（向量画布与缓存成图两种展示共用）。
enum ComicAccessibilityText {

    static func make(for comic: DailyComic) -> String {
        var parts = ["\(comicTitleDate(comic)) 每日漫画：\(comic.title)，共 \(comic.panels.count) 格"]
        if comic.isPendingOrganization { parts.append("待整理") }
        if comic.isPartialContent { parts.append("部分转写内容") }
        for (index, panel) in comic.panels.enumerated() {
            var line = "第\(index + 1)格 \(panel.heading)"
            if !panel.caption.isEmpty { line += "：\(panel.caption)" }
            if let quote = panel.quote, !quote.isEmpty { line += "。原话：\(quote)" }
            if !panel.actions.isEmpty { line += "。待办：\(panel.actions.joined(separator: "、"))" }
            if panel.isUserNote { line += "（我的记录）" }
            parts.append(line)
        }
        if !comic.notes.isEmpty { parts.append("说明：\(comic.notes.joined(separator: "；"))") }
        return parts.joined(separator: "。")
    }

    private static func comicTitleDate(_ comic: DailyComic) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日"
        return formatter.string(from: comic.day)
    }
}

/// 固定 1080 × 1440 的漫画页（同时用于屏幕展示与 `ImageRenderer` 出图）。
struct ComicPage: View {
    let comic: DailyComic

    private let ink = Color(red: 0.16, green: 0.14, blue: 0.12)
    private let paper = Color(red: 0.975, green: 0.945, blue: 0.875)

    var body: some View {
        ZStack {
            background
            VStack(alignment: .leading, spacing: 18) {
                header
                panels
                if !comic.notes.isEmpty {
                    Text(comic.notes.joined(separator: " · "))
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(ink.opacity(0.62))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.leading, 6)
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, 34)
            .padding(.bottom, 30)
        }
        .frame(width: ComicLayout.width, height: ComicLayout.height)
        .clipped()
    }

    // MARK: 背景与页眉

    private var background: some View {
        ZStack {
            paper
            // 纸张暖色晕染
            RadialGradient(colors: [Color.white.opacity(0.55), .clear],
                           center: .topLeading, startRadius: 40, endRadius: 900)
            // 细横纹纸感
            Canvas { context, size in
                var y: CGFloat = 18
                while y < size.height {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(ink.opacity(0.035)), lineWidth: 1.5)
                    y += 22
                }
            }
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(dateText)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(ink.opacity(0.62))
                    .monospacedDigit()
                Spacer(minLength: 12)
                if comic.isPendingOrganization {
                    tag("待整理")
                }
                if comic.isPartialContent {
                    tag("部分内容")
                }
                Text("每日漫画")
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(paper)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(ink, in: Capsule())
            }
            Text(comic.title)
                .font(.system(size: 56, weight: .heavy, design: .serif))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
        }
        .frame(height: 150, alignment: .center)
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .bold, design: .rounded))
            .foregroundStyle(ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(red: 0.99, green: 0.84, blue: 0.52), in: Capsule())
            .overlay(Capsule().stroke(ink.opacity(0.5), lineWidth: 2))
    }

    private var dateText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: comic.day)
    }

    // MARK: 分格

    private var panels: some View {
        let count = max(1, comic.panels.count)
        let spacing: CGFloat = 18
        let outerVertical: CGFloat = 64
        let notesReserve: CGFloat = comic.notes.isEmpty ? 0 : 32 + 14
        let available = ComicLayout.height - outerVertical - 150 - 18 - notesReserve
        let panelHeight = max(120, (available - spacing * CGFloat(count - 1)) / CGFloat(count))
        return VStack(spacing: spacing) {
            ForEach(Array(comic.panels.enumerated()), id: \.element.id) { index, panel in
                ComicPanelView(panel: panel, index: index, height: panelHeight, ink: ink)
                    .frame(height: panelHeight)
            }
        }
    }
}

/// 单格漫画：按视觉计划在左右交替排布场景插画与文字，配色与景别随分镜变化。
private struct ComicPanelView: View {
    let panel: ComicPanel
    let index: Int
    let height: CGFloat
    let ink: Color

    private var isCompact: Bool { height < 330 }

    private var plan: ComicVisualPlan {
        panel.visualPlan ?? ComicVisualPlanner.plan(index: index, kind: panel.kind, count: 2)
    }

    /// 奇偶交替左右布局，让连续分镜的阅读节奏更灵动。
    private var illustrationOnRight: Bool { index % 2 == 1 }

    var body: some View {
        let illustrationSide: CGFloat = height > 700 ? 440 : min(height - 36, isCompact ? 224 : 312)
        let fontBoost: CGFloat = height > 700 ? 1.28 : (height > 430 ? 1.12 : 1.0)

        HStack(alignment: .top, spacing: 20) {
            if illustrationOnRight {
                textColumn(fontBoost: fontBoost)
                illustration(illustrationSide)
            } else {
                illustration(illustrationSide)
                textColumn(fontBoost: fontBoost)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(panelBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(ink.opacity(0.9), lineWidth: 5)
        )
        .overlay(alignment: .bottomTrailing) {
            // 角落排线装饰
            HStack(spacing: 5) {
                ForEach(0..<4, id: \.self) { _ in
                    Capsule().fill(ink.opacity(0.22)).frame(width: 5, height: 16)
                }
            }
            .rotationEffect(.degrees(-32))
            .padding(.trailing, 22)
            .padding(.bottom, 16)
        }
        .overlay(alignment: .topLeading) {
            // 顶部主题色小标签，强化每格节奏变化
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(accentColor.opacity(0.85))
                .frame(width: 46, height: 8)
                .padding(.leading, 26)
                .padding(.top, 14)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func illustration(_ side: CGFloat) -> some View {
        SceneIllustration(panel: panel, index: index, plan: plan, ink: ink)
            .frame(width: side, height: side)
            .padding(.top, max(0, (min(height - 32, side + 16) - side) / 2))
            .fixedSize(horizontal: true, vertical: false)
    }

    private func textColumn(fontBoost: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 12) {
            HStack(spacing: 10) {
                Text("\(index + 1)")
                    .font(.system(size: (isCompact ? 22 : 26) * fontBoost, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: (isCompact ? 34 : 40) * fontBoost, height: (isCompact ? 34 : 40) * fontBoost)
                    .background(accentColor, in: Circle())
                Text(panel.heading)
                    .font(.system(size: (isCompact ? 25 : 28) * fontBoost, weight: .heavy, design: .rounded))
                    .foregroundStyle(ink.opacity(0.86))
                if panel.isUserNote {
                    Text("我的记录")
                        .font(.system(size: (isCompact ? 19 : 21) * fontBoost, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(red: 0.45, green: 0.22, blue: 0.08))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Color(red: 1.0, green: 0.88, blue: 0.62), in: Capsule())
                }
                Spacer(minLength: 0)
            }

            content(fontBoost: fontBoost)
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var panelBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(panelColor)
            LinearGradient(
                colors: [Color.white.opacity(0.42), Color.clear, accentColor.opacity(0.10)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            // 斜向浅色动感条纹
            Canvas { context, size in
                var offset: CGFloat = -size.height
                while offset < size.width {
                    var path = Path()
                    path.move(to: CGPoint(x: offset, y: size.height))
                    path.addLine(to: CGPoint(x: offset + size.height, y: 0))
                    context.stroke(path, with: .color(accentColor.opacity(0.06)), lineWidth: 12)
                    offset += 88
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
    }

    private var panelColor: Color {
        switch plan.paletteID % 5 {
        case 0: return Color(red: 1.0, green: 0.985, blue: 0.94)
        case 1: return Color(red: 0.91, green: 0.955, blue: 0.92)
        case 2: return Color(red: 0.995, green: 0.925, blue: 0.84)
        case 3: return Color(red: 0.90, green: 0.94, blue: 0.975)
        default: return Color(red: 0.96, green: 0.92, blue: 0.98)
        }
    }

    private var accentColor: Color {
        switch plan.paletteID % 5 {
        case 0: return Color(red: 0.90, green: 0.40, blue: 0.28)
        case 1: return Color(red: 0.16, green: 0.58, blue: 0.52)
        case 2: return Color(red: 0.85, green: 0.55, blue: 0.16)
        case 3: return Color(red: 0.30, green: 0.46, blue: 0.82)
        default: return Color(red: 0.52, green: 0.36, blue: 0.72)
        }
    }

    @ViewBuilder
    private func content(fontBoost: CGFloat) -> some View {
        switch panel.kind {
        case .quote:
            if let quote = panel.quote, !quote.isEmpty {
                SpeechBubble(text: quote, fontSize: (isCompact ? 28 : 31) * fontBoost, ink: ink)
            } else if !panel.caption.isEmpty {
                captionText(fontBoost: fontBoost, bold: true)
            }
        case .nextSteps:
            if !panel.caption.isEmpty {
                captionText(fontBoost: fontBoost, bold: true)
            }
            if !panel.actions.isEmpty {
                VStack(alignment: .leading, spacing: isCompact ? 6 : 9) {
                    ForEach(Array(panel.actions.prefix(3).enumerated()), id: \.offset) { _, action in
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(ink.opacity(0.8), lineWidth: 3)
                                .frame(width: 22 * fontBoost, height: 22 * fontBoost)
                                .overlay(
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13 * fontBoost, weight: .heavy))
                                        .foregroundStyle(Color(red: 0.85, green: 0.32, blue: 0.22))
                                )
                                .padding(.top, 2)
                            Text(action)
                                .font(.system(size: (isCompact ? 26 : 29) * fontBoost, weight: .semibold, design: .rounded))
                                .foregroundStyle(ink)
                                .lineLimit(isCompact ? 1 : 2)
                                .minimumScaleFactor(0.72)
                        }
                    }
                }
            } else if let quote = panel.quote, !quote.isEmpty {
                SpeechBubble(text: quote, fontSize: (isCompact ? 26 : 29) * fontBoost, ink: ink)
            }
        default:
            if !panel.caption.isEmpty {
                captionText(fontBoost: fontBoost, bold: panel.kind == .opening)
            }
            if let quote = panel.quote, !quote.isEmpty {
                SpeechBubble(text: quote, fontSize: (isCompact ? 24 : 27) * fontBoost, ink: ink)
            }
        }
    }

    private func captionText(fontBoost: CGFloat, bold: Bool) -> some View {
        Text(panel.caption)
            .font(.system(size: (isCompact ? 27 : 30) * fontBoost,
                          weight: bold ? .heavy : .semibold, design: .rounded))
            .foregroundStyle(ink)
            .lineLimit(isCompact ? 2 : 4)
            .minimumScaleFactor(0.72)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 对话气泡：用于真实原话（严格取自 `TranscriptSentence.text`）。
private struct SpeechBubble: View {
    let text: String
    let fontSize: CGFloat
    let ink: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("“\(text)”")
                .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                .foregroundStyle(ink)
                .lineLimit(4)
                .minimumScaleFactor(0.68)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.white.opacity(0.96))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(ink.opacity(0.85), lineWidth: 3.5)
                )
                .overlay(alignment: .bottomLeading) {
                    BubbleTail()
                        .fill(Color.white)
                        .overlay(BubbleTail().stroke(ink.opacity(0.85), lineWidth: 3.5))
                        .frame(width: 26, height: 18)
                        .offset(x: 30, y: 15)
                }
        }
        .padding(.bottom, 10)
    }
}

private struct BubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX + 2, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - 场景插画（原创矢量角色 + 时段场景 + 道具）

private struct SceneIllustration: View {
    let panel: ComicPanel
    let index: Int
    let plan: ComicVisualPlan
    let ink: Color

    private var sceneColors: (top: Color, bottom: Color) {
        switch panel.scene {
        case .morning: return (Color(red: 1.0, green: 0.93, blue: 0.76), Color(red: 1.0, green: 0.85, blue: 0.72))
        case .daytime: return (Color(red: 0.83, green: 0.93, blue: 0.99), Color(red: 0.79, green: 0.90, blue: 0.85))
        case .evening: return (Color(red: 0.99, green: 0.84, blue: 0.72), Color(red: 0.92, green: 0.72, blue: 0.70))
        case .night: return (Color(red: 0.23, green: 0.27, blue: 0.45), Color(red: 0.35, green: 0.38, blue: 0.58))
        }
    }

    private var shirt: Color {
        let palette: [Color] = [
            Color(red: 0.90, green: 0.38, blue: 0.32),
            Color(red: 0.20, green: 0.55, blue: 0.55),
            Color(red: 0.91, green: 0.66, blue: 0.22),
            Color(red: 0.46, green: 0.36, blue: 0.66),
            Color(red: 0.20, green: 0.48, blue: 0.78)
        ]
        return palette[(plan.paletteID + index) % palette.count]
    }

    private var isNight: Bool { panel.scene == .night || panel.scene == .evening }

    private var charX: CGFloat {
        switch plan.composition {
        case .leftFocus: return 0.36
        case .rightFocus: return 0.64
        case .diagonal: return 0.40
        case .centered: return 0.50
        }
    }

    private var charY: CGFloat {
        switch plan.shot {
        case .closeUp: return 0.60
        case .detail, .medium: return 0.61
        case .wide: return 0.62
        }
    }

    private var backdropX: CGFloat {
        switch plan.composition {
        case .rightFocus: return 0.27
        case .leftFocus, .diagonal, .centered: return 0.74
        }
    }

    private var propX: CGFloat {
        switch plan.composition {
        case .rightFocus: return 0.20
        case .centered: return 0.82
        case .leftFocus, .diagonal: return 0.80
        }
    }

    private var shotScale: CGFloat {
        switch plan.shot {
        case .wide: return 0.92
        case .medium: return 1.0
        case .closeUp: return 1.22
        case .detail: return 1.06
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(colors: [sceneColors.top, sceneColors.bottom],
                                         startPoint: .top, endPoint: .bottom))
                sceneBackdrop(side: side)
                floorLine(side: side)
                if plan.pose == .striding || plan.pose == .stretching {
                    motionLines(side: side)
                }
                ComicPerson(
                    shirt: shirt,
                    pose: plan.pose,
                    expression: expression,
                    ink: ink,
                    looksRight: plan.composition != .rightFocus
                )
                .frame(width: side * 0.54, height: side * 0.66)
                .scaleEffect(shotScale, anchor: .bottom)
                .position(x: side * charX, y: side * charY)
                prop(side: side)
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(ink.opacity(0.75), lineWidth: 3.5)
            )
        }
    }

    private var expression: ComicPerson.Expression {
        switch plan.pose {
        case .leaning: return .calm
        case .presenting: return .happy
        case .thinking: return .thinking
        case .takingNotes: return .focused
        case .striding: return .surprised
        case .stretching: return .happy
        }
    }

    private func motionLines(side: CGFloat) -> some View {
        ZStack {
            ForEach(0..<3, id: \.self) { line in
                Capsule()
                    .fill(ink.opacity(0.22))
                    .frame(width: side * (0.14 - CGFloat(line) * 0.025), height: 4)
                    .rotationEffect(.degrees(-12))
                    .offset(
                        x: side * (plan.pose == .stretching ? -0.30 : -0.26),
                        y: side * (-0.10 + CGFloat(line) * 0.09)
                    )
            }
        }
        .frame(width: side, height: side)
    }

    @ViewBuilder
    private func sceneBackdrop(side: CGFloat) -> some View {
        // 窗户 + 天体/云
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isNight ? Color(red: 0.16, green: 0.20, blue: 0.36) : Color.white.opacity(0.72))
                .frame(width: side * 0.36, height: side * 0.28)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(ink.opacity(0.55), lineWidth: 3)
                )
                .overlay {
                    if isNight {
                        if panel.scene == .night {
                            // 月亮 + 星星
                            ZStack {
                                Circle().fill(Color(red: 1.0, green: 0.95, blue: 0.74))
                                    .frame(width: side * 0.12, height: side * 0.12)
                                    .offset(x: side * 0.05, y: -side * 0.03)
                                Circle().fill(Color(red: 0.16, green: 0.20, blue: 0.36))
                                    .frame(width: side * 0.10, height: side * 0.10)
                                    .offset(x: side * 0.02, y: -side * 0.05)
                                ForEach(0..<3, id: \.self) { star in
                                    Circle().fill(Color(red: 1.0, green: 0.95, blue: 0.74))
                                        .frame(width: side * 0.022, height: side * 0.022)
                                        .offset(x: side * (-0.10 + CGFloat(star) * 0.08),
                                                y: side * (0.05 - CGFloat(star % 2) * 0.06))
                                }
                            }
                        } else {
                            // 傍晚：太阳落到窗沿
                            Circle().fill(Color(red: 1.0, green: 0.72, blue: 0.42))
                                .frame(width: side * 0.13, height: side * 0.13)
                                .offset(y: side * 0.05)
                        }
                    } else if panel.scene == .morning {
                        ZStack {
                            Circle().fill(Color(red: 1.0, green: 0.78, blue: 0.30))
                                .frame(width: side * 0.11, height: side * 0.11)
                                .offset(x: side * 0.04, y: -side * 0.03)
                            ForEach(0..<5, id: \.self) { ray in
                                Capsule()
                                    .fill(Color(red: 1.0, green: 0.72, blue: 0.26))
                                    .frame(width: 3.5, height: side * 0.035)
                                    .offset(y: -side * 0.085)
                                    .rotationEffect(.degrees(Double(ray) * 72 + 10))
                                    .offset(x: side * 0.04, y: -side * 0.03)
                            }
                        }
                    } else {
                        CloudShape()
                            .fill(Color.white.opacity(0.95))
                            .frame(width: side * 0.17, height: side * 0.09)
                            .offset(x: -side * 0.03, y: side * 0.01)
                    }
                }
        }
        .position(x: side * backdropX, y: side * 0.26)
    }

    private func floorLine(side: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(ink.opacity(0.10))
                .frame(width: side, height: side * 0.22)
                .position(x: side * 0.5, y: side * 0.89)
            Rectangle()
                .fill(ink.opacity(0.45))
                .frame(width: side * 0.94, height: 3)
                .position(x: side * 0.5, y: side * 0.78)
        }
    }

    @ViewBuilder
    private func prop(side: CGFloat) -> some View {
        Group {
            switch plan.propID {
            case "coffee":
                // 咖啡杯
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white)
                        .frame(width: side * 0.13, height: side * 0.15)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ink.opacity(0.8), lineWidth: 3))
                    Circle()
                        .stroke(ink.opacity(0.8), lineWidth: 3)
                        .frame(width: side * 0.07, height: side * 0.07)
                        .offset(x: side * 0.085, y: side * 0.005)
                    // 热气
                    ForEach(0..<2, id: \.self) { wisp in
                        Capsule()
                            .fill(ink.opacity(0.35))
                            .frame(width: 3, height: side * 0.05)
                            .offset(x: side * (-0.025 + CGFloat(wisp) * 0.05), y: -side * 0.11)
                            .rotationEffect(.degrees(wisp == 0 ? -12 : 12))
                    }
                }
            case "whiteboard":
                // 白板 + 三条要点线
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.96))
                        .frame(width: side * 0.32, height: side * 0.25)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ink.opacity(0.8), lineWidth: 3))
                    VStack(alignment: .leading, spacing: side * 0.032) {
                        ForEach(0..<3, id: \.self) { row in
                            Capsule()
                                .fill(row == 0 ? Color(red: 0.90, green: 0.38, blue: 0.32).opacity(0.8) : ink.opacity(0.28))
                                .frame(width: side * (row == 2 ? 0.14 : 0.20), height: 5)
                        }
                    }
                }
            case "bubble":
                // 大引号 + 小对话点
                ZStack {
                    Text("“ ”")
                        .font(.system(size: side * 0.24, weight: .heavy, design: .serif))
                        .foregroundStyle(ink.opacity(0.28))
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color.white.opacity(0.95))
                        .frame(width: side * 0.20, height: side * 0.12)
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(ink.opacity(0.75), lineWidth: 3))
                        .overlay(HStack(spacing: 6) {
                            ForEach(0..<3, id: \.self) { _ in
                                Circle().fill(ink.opacity(0.65)).frame(width: 7, height: 7)
                            }
                        })
                }
            default:
                // 清单夹板
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.99, green: 0.95, blue: 0.82))
                        .frame(width: side * 0.24, height: side * 0.30)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ink.opacity(0.8), lineWidth: 3))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(ink.opacity(0.7))
                        .frame(width: side * 0.10, height: side * 0.035)
                        .offset(y: -side * 0.14)
                    VStack(alignment: .leading, spacing: side * 0.036) {
                        ForEach(0..<3, id: \.self) { row in
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: side * 0.035, weight: .heavy))
                                    .foregroundStyle(Color(red: 0.85, green: 0.32, blue: 0.22))
                                Capsule().fill(ink.opacity(0.32))
                                    .frame(width: side * (row == 1 ? 0.08 : 0.11), height: 4)
                            }
                        }
                    }
                    .offset(y: side * 0.015)
                }
            }
        }
        .scaleEffect(plan.shot == .detail ? 1.14 : 1.0)
        .rotationEffect(.degrees(plan.shot == .detail ? -4 : (plan.pose == .stretching ? -3 : 0)))
        .position(x: side * propX, y: side * 0.58)
    }
}

private struct CloudShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        path.addEllipse(in: CGRect(x: 0, y: h * 0.35, width: w * 0.5, height: h * 0.62))
        path.addEllipse(in: CGRect(x: w * 0.22, y: 0, width: w * 0.46, height: h))
        path.addEllipse(in: CGRect(x: w * 0.5, y: h * 0.25, width: w * 0.5, height: h * 0.72))
        path.addRect(CGRect(x: w * 0.2, y: h * 0.55, width: w * 0.55, height: h * 0.42))
        return path
    }
}

/// 原创简洁角色：6 种姿态（倾身、讲解、思考、记录、迈步、伸展）与 5 种表情，
/// 搭配视线方向与手臂动作，让每格漫画都更生动；不引入任何真实人物或地点。
private struct ComicPerson: View {
    enum Expression {
        case happy
        case calm
        case focused
        case surprised
        case thinking
    }

    let shirt: Color
    let pose: ComicPose
    let expression: Expression
    let ink: Color
    let looksRight: Bool

    private let skin = Color(red: 1.0, green: 0.86, blue: 0.74)
    private let hair = Color(red: 0.20, green: 0.16, blue: 0.14)

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width
            let h = geometry.size.height
            ZStack(alignment: .bottom) {
                legs(w: w, h: h)
                arms(w: w, h: h)
                bodyFigure(w: w, h: h)
                head(w: w)
                    .offset(y: -h * headOffset)
            }
            .frame(width: w, height: h, alignment: .bottom)
            .rotationEffect(.degrees(bodyTilt), anchor: .bottom)
        }
    }

    private var bodyTilt: Double {
        switch pose {
        case .leaning: return -5
        case .presenting: return -2
        case .thinking: return 4
        case .takingNotes: return 2
        case .striding: return 7
        case .stretching: return -3
        }
    }

    private var headOffset: Double {
        switch pose {
        case .leaning: return 0.38
        case .presenting: return 0.37
        case .thinking: return 0.36
        case .takingNotes: return 0.34
        case .striding: return 0.37
        case .stretching: return 0.40
        }
    }

    private var headTilt: Double {
        switch pose {
        case .leaning: return -10
        case .presenting: return 2
        case .thinking: return 7
        case .takingNotes: return 5
        case .striding: return -4
        case .stretching: return -6
        }
    }

    private func legs(w: CGFloat, h: CGFloat) -> some View {
        let leftTilt: Double = pose == .striding ? 16 : 4
        let rightTilt: Double = pose == .striding ? -18 : -4
        return HStack(spacing: w * 0.11) {
            Capsule()
                .fill(ink.opacity(0.82))
                .frame(width: w * 0.12, height: h * 0.20)
                .rotationEffect(.degrees(leftTilt))
            Capsule()
                .fill(ink.opacity(0.82))
                .frame(width: w * 0.12, height: h * 0.20)
                .rotationEffect(.degrees(rightTilt))
        }
        .offset(y: pose == .stretching ? h * 0.01 : 0)
    }

    private func bodyFigure(w: CGFloat, h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: w * 0.20, style: .continuous)
            .fill(shirt)
            .frame(width: w * 0.62, height: h * 0.42)
            .overlay(
                RoundedRectangle(cornerRadius: w * 0.20, style: .continuous)
                    .strokeBorder(ink.opacity(0.75), lineWidth: 3.5)
            )
            .overlay(alignment: .top) {
                Circle()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: w * 0.09, height: w * 0.09)
                    .offset(y: w * 0.03)
            }
            .offset(y: -h * 0.10)
    }

    @ViewBuilder
    private func arms(w: CGFloat, h: CGFloat) -> some View {
        let arm = Capsule()
            .fill(shirt)
            .frame(width: w * 0.115, height: h * 0.26)
            .overlay(Capsule().strokeBorder(ink.opacity(0.55), lineWidth: 3))
        let hand = Circle()
            .fill(skin)
            .frame(width: w * 0.10, height: w * 0.10)

        switch pose {
        case .presenting:
            ZStack {
                arm.rotationEffect(.degrees(16)).offset(x: -w * 0.34, y: -h * 0.18)
                hand.offset(x: -w * 0.38, y: -h * 0.07)
                arm.rotationEffect(.degrees(-62)).offset(x: w * 0.34, y: -h * 0.32)
                hand.offset(x: w * 0.50, y: -h * 0.44)
            }
        case .thinking:
            ZStack {
                arm.rotationEffect(.degrees(12)).offset(x: -w * 0.34, y: -h * 0.18)
                arm.rotationEffect(.degrees(72)).offset(x: w * 0.28, y: -h * 0.24)
                hand.offset(x: w * 0.20, y: -h * 0.38)
            }
        case .takingNotes:
            ZStack {
                arm.rotationEffect(.degrees(58)).offset(x: -w * 0.22, y: -h * 0.15)
                arm.rotationEffect(.degrees(-58)).offset(x: w * 0.22, y: -h * 0.15)
                hand.offset(x: -w * 0.06, y: -h * 0.19)
                hand.offset(x: w * 0.06, y: -h * 0.19)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(red: 0.99, green: 0.96, blue: 0.86))
                    .frame(width: w * 0.34, height: w * 0.24)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(ink.opacity(0.7), lineWidth: 3))
                    .offset(y: -h * 0.14)
            }
        case .striding:
            ZStack {
                arm.rotationEffect(.degrees(-42)).offset(x: w * 0.30, y: -h * 0.22)
                arm.rotationEffect(.degrees(38)).offset(x: -w * 0.32, y: -h * 0.18)
                hand.offset(x: w * 0.40, y: -h * 0.34)
            }
        case .stretching:
            ZStack {
                arm.rotationEffect(.degrees(26)).offset(x: -w * 0.34, y: -h * 0.44)
                hand.offset(x: -w * 0.42, y: -h * 0.57)
                arm.rotationEffect(.degrees(-26)).offset(x: w * 0.34, y: -h * 0.44)
                hand.offset(x: w * 0.42, y: -h * 0.57)
            }
        default: // leaning
            ZStack {
                arm.rotationEffect(.degrees(14)).offset(x: -w * 0.34, y: -h * 0.18)
                arm.rotationEffect(.degrees(-18)).offset(x: w * 0.34, y: -h * 0.18)
                hand.offset(x: w * 0.38, y: -h * 0.06)
            }
        }
    }

    private func head(w: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(skin)
                .frame(width: w * 0.42, height: w * 0.42)
                .overlay(Circle().stroke(ink.opacity(0.75), lineWidth: 3.5))
            // 头发
            Capsule()
                .fill(hair)
                .frame(width: w * 0.46, height: w * 0.20)
                .offset(y: -w * 0.15)
                .clipShape(Rectangle().offset(y: -w * 0.02))
            // 刘海弧线
            Circle()
                .trim(from: 0.52, to: 0.98)
                .stroke(hair, style: StrokeStyle(lineWidth: w * 0.085, lineCap: .round))
                .frame(width: w * 0.40, height: w * 0.40)
                .offset(y: -w * 0.01)
            // 眼睛（视线随构图方向变化）
            HStack(spacing: w * 0.11) {
                eye
                eye
            }
            .offset(x: looksRight ? w * 0.018 : -w * 0.018, y: w * 0.025)
            // 眉毛（惊讶/思考/专注时出现）
            if expression == .focused || expression == .thinking || expression == .surprised {
                HStack(spacing: w * 0.105) {
                    eyebrowLeft(w: w)
                    eyebrowRight(w: w)
                }
                .offset(y: -w * 0.035)
            }
            // 腮红
            HStack(spacing: w * 0.21) {
                Circle().fill(Color(red: 0.98, green: 0.62, blue: 0.56).opacity(0.55))
                    .frame(width: w * 0.055, height: w * 0.055)
                Circle().fill(Color(red: 0.98, green: 0.62, blue: 0.56).opacity(0.55))
                    .frame(width: w * 0.055, height: w * 0.055)
            }
            .offset(y: w * 0.095)
            mouth
                .offset(y: w * 0.115)
        }
        .rotationEffect(.degrees(headTilt))
    }

    private var eye: some View {
        Group {
            switch expression {
            case .happy:
                Circle().trim(from: 0.55, to: 0.95)
                    .stroke(ink, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .frame(width: 14, height: 14)
            case .surprised:
                Circle().fill(.white)
                    .frame(width: 15, height: 15)
                    .overlay(Circle().stroke(ink, lineWidth: 3))
                    .overlay(Circle().fill(ink).frame(width: 6, height: 6))
            case .thinking:
                Circle().fill(ink).frame(width: 8, height: 8)
                    .offset(y: -2)
            default:
                Circle().fill(ink).frame(width: 9, height: 9)
            }
        }
    }

    private func eyebrowLeft(w: CGFloat) -> some View {
        Capsule().fill(ink.opacity(0.85))
            .frame(width: w * 0.10, height: 3.5)
            .rotationEffect(.degrees(expression == .focused ? 14 : -8))
    }

    private func eyebrowRight(w: CGFloat) -> some View {
        Capsule().fill(ink.opacity(0.85))
            .frame(width: w * 0.10, height: 3.5)
            .rotationEffect(.degrees(expression == .focused ? -14 : 8))
    }

    @ViewBuilder
    private var mouth: some View {
        let stroke = StrokeStyle(lineWidth: 4, lineCap: .round)
        switch expression {
        case .happy:
            SmileArc()
                .stroke(ink, style: stroke)
                .frame(width: 26, height: 12)
        case .calm:
            Capsule().fill(ink).frame(width: 18, height: 4)
        case .focused:
            Capsule().fill(ink).frame(width: 20, height: 4).rotationEffect(.degrees(-5))
        case .surprised:
            Ellipse().stroke(ink, lineWidth: 3.5)
                .frame(width: 13, height: 16)
        case .thinking:
            Capsule().fill(ink).frame(width: 14, height: 4).rotationEffect(.degrees(8))
        }
    }
}

private struct SmileArc: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                          control: CGPoint(x: rect.midX, y: rect.maxY * 1.6))
        return path
    }
}
