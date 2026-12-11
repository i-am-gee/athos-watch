import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// 图标第二版：把「活跃、明亮、动感、简约」四个词落成几何。
///
/// 与第一版的差别不只是配色。第一版是深蓝底 + 12 根等角度短棒 + 对勾，
/// 语义靠「圆环 + 中心标记」这个结构撑住，安静、克制，但不动。
/// 这一版把动势做进构图本身：
///   A 波峰 —— 一条上升的双峰折线，第二峰高于第一峰，节奏向右上推
///   B 跃点 —— 三个直径递增的实心点沿上扬弧线排布，重心从右下推向中上
/// 两者都只用 1 个视觉元素，缩到 60pt 不会糊。
///
/// 用法：
///   swift tools/make-icon-v2.swift docs/icons-v2
///
/// 输出预览与对比图；**不写工程 Assets**，选定后再由 make-icon.swift 落地。

// MARK: - 外观

enum Appearance: String {
    case light
    case dark
    case tinted
}

enum Style: String, CaseIterable {
    case letterR // D 字母 R：一笔写成的倾斜 R + 一个红点
    case wave    // A 波峰：折线，节奏感
    case curve   // B 上扬弧：加速感
    case dots    // C 跃点：递进感
    case legacy  // 旧版对照，仅拼图用

    var title: String {
        switch self {
        case .letterR: return "D 字母 R + 星"
        case .wave: return "A 波峰"
        case .curve: return "B 上扬弧"
        case .dots: return "C 跃点"
        case .legacy: return "旧版对照"
        }
    }
}

struct Palette {
    let bgStart: CGColor
    let bgEnd: CGColor
    let ink: CGColor

    static func of(_ style: Style, _ appearance: Appearance) -> Palette {
        switch (style, appearance) {
        case (.wave, .light):
            // 光从左上来：左上亮黄、右下橙。暖色在桌面壁纸上最跳，
            // 亮度也够高——"明亮"是直给的，不需要靠描边或发光去补。
            return Palette(
                bgStart: CGColor(red: 1.00, green: 0.86, blue: 0.16, alpha: 1),
                bgEnd: CGColor(red: 1.00, green: 0.55, blue: 0.02, alpha: 1),
                ink: CGColor(red: 0.17, green: 0.08, blue: 0.00, alpha: 1)
            )
        case (.wave, .dark):
            return Palette(
                bgStart: CGColor(red: 0.35, green: 0.20, blue: 0.01, alpha: 1),
                bgEnd: CGColor(red: 0.20, green: 0.12, blue: 0.00, alpha: 1),
                ink: CGColor(red: 1.00, green: 0.76, blue: 0.16, alpha: 1)
            )
        case (.wave, .tinted):
            return Palette(
                bgStart: CGColor(gray: 0.14, alpha: 1),
                bgEnd: CGColor(gray: 0.06, alpha: 1),
                ink: CGColor(gray: 1.00, alpha: 1)
            )

        case (.dots, .light):
            // 青绿 → 薄荷。冷色里最亮的一档，和暖橙形成两种性格。
            return Palette(
                bgStart: CGColor(red: 0.62, green: 0.97, blue: 0.72, alpha: 1),
                bgEnd: CGColor(red: 0.02, green: 0.78, blue: 0.64, alpha: 1),
                ink: CGColor(red: 0.01, green: 0.17, blue: 0.14, alpha: 1)
            )

        case (.letterR, .light):
            // 直接沿用 B 的底色：亮紫 → 亮粉。这条渐变是三个候选里最好看的一档，
            // 也自带 AI 时代的色彩联想，不需要再靠图形去解释「这是 AI」。
            return Palette(
                bgStart: CGColor(red: 0.66, green: 0.56, blue: 1.00, alpha: 1),
                bgEnd: CGColor(red: 0.99, green: 0.42, blue: 0.71, alpha: 1),
                ink: CGColor(red: 0.11, green: 0.04, blue: 0.19, alpha: 1)
            )
        case (.letterR, .dark):
            return Palette(
                bgStart: CGColor(red: 0.22, green: 0.14, blue: 0.42, alpha: 1),
                bgEnd: CGColor(red: 0.12, green: 0.04, blue: 0.20, alpha: 1),
                ink: CGColor(red: 0.92, green: 0.86, blue: 1.00, alpha: 1)
            )
        case (.letterR, .tinted):
            return Palette(
                bgStart: CGColor(gray: 0.14, alpha: 1),
                bgEnd: CGColor(gray: 0.06, alpha: 1),
                ink: CGColor(gray: 1.00, alpha: 1)
            )

        case (.curve, .light):
            // 亮紫 → 亮粉。饱和度高、明度高，是这三张里最"跳"的一档。
            return Palette(
                bgStart: CGColor(red: 0.66, green: 0.56, blue: 1.00, alpha: 1),
                bgEnd: CGColor(red: 0.99, green: 0.42, blue: 0.71, alpha: 1),
                ink: CGColor(red: 0.13, green: 0.05, blue: 0.20, alpha: 1)
            )
        case (.curve, .dark):
            return Palette(
                bgStart: CGColor(red: 0.20, green: 0.13, blue: 0.40, alpha: 1),
                bgEnd: CGColor(red: 0.11, green: 0.04, blue: 0.19, alpha: 1),
                ink: CGColor(red: 0.86, green: 0.72, blue: 1.00, alpha: 1)
            )
        case (.curve, .tinted):
            return Palette(
                bgStart: CGColor(gray: 0.14, alpha: 1),
                bgEnd: CGColor(gray: 0.06, alpha: 1),
                ink: CGColor(gray: 1.00, alpha: 1)
            )
        case (.dots, .dark):
            return Palette(
                bgStart: CGColor(red: 0.01, green: 0.28, blue: 0.23, alpha: 1),
                bgEnd: CGColor(red: 0.02, green: 0.15, blue: 0.12, alpha: 1),
                ink: CGColor(red: 0.39, green: 1.00, blue: 0.79, alpha: 1)
            )
        case (.dots, .tinted):
            return Palette(
                bgStart: CGColor(gray: 0.14, alpha: 1),
                bgEnd: CGColor(gray: 0.06, alpha: 1),
                ink: CGColor(gray: 1.00, alpha: 1)
            )

        case (.legacy, _):
            return Palette(
                bgStart: CGColor(gray: 0.10, alpha: 1),
                bgEnd: CGColor(gray: 0.02, alpha: 1),
                ink: CGColor(gray: 1.0, alpha: 1)
            )
        }
    }
}

// MARK: - 绘制

func drawBackground(_ ctx: CGContext, size: CGFloat, palette: Palette) {
    // 对角渐变：左上亮、右下略沉。纯平色在 1024 下会显得像色块，不是图标。
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [palette.bgStart, palette.bgEnd] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: size),
        end: CGPoint(x: size, y: 0),
        options: []
    )
}

/// 四芒星。AI 的通用符号，四个尖、四个内凹，两条对称轴。
///
/// 内凹控制点半径取 0.28R：低于 0.22 凹得不够、像十字；
/// 高于 0.34 会鼓成花瓣，失去"尖"的锋利感。
func drawSparkle(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
    let k: CGFloat = 0.28
    func pt(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
        CGPoint(x: center.x + dx * radius, y: center.y + dy * radius)
    }
    let top = pt(0, 1)

    ctx.saveGState()
    ctx.setFillColor(color)
    ctx.beginPath()
    ctx.move(to: top)
    ctx.addQuadCurve(to: pt(1, 0), control: pt(k, k))
    ctx.addQuadCurve(to: pt(0, -1), control: pt(k, -k))
    ctx.addQuadCurve(to: pt(-1, 0), control: pt(-k, -k))
    ctx.addQuadCurve(to: top, control: pt(-k, k))
    ctx.closePath()
    ctx.fillPath()
    ctx.restoreGState()
}

/// D 字母 R：一笔写成的倾斜 R，右上一个四芒星。
///
/// 骨架直接借 A 那条连续描边——起笔、转向、回折、甩出，四个关键点。
/// 「运动」不靠加箭头，靠两件事叠加：
///   1. 整字右倾 7°。斜体本身就是速度，且不改变字形识别
///   2. 一笔写完，起笔和收笔各留一个圆头，像笔还没落下
///
/// 星刻意不跟着倾斜。正的星压住倾斜的 R，一动一静，
/// 比整张图一起歪显得稳。白色是唯一的高亮层级，用来把 AI 这层意思单独拎出来。
func drawLetterR(_ ctx: CGContext, size: CGFloat, palette: Palette, sparkle: CGColor) {
    let stroke = 92 * size / 1024
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x * size, y: y * size)
    }

    ctx.saveGState()
    // 右倾：图标坐标原点在左下，顺时针对应负角
    let center = size / 2
    ctx.translateBy(x: center, y: center)
    ctx.rotate(by: -7 * .pi / 180)
    ctx.translateBy(x: -center, y: -center)

    ctx.setStrokeColor(palette.ink)
    ctx.setLineWidth(stroke)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    ctx.move(to: p(0.270, 0.280))
    ctx.addLine(to: p(0.270, 0.720))
    // 碗：从顶向右半圈回到中部。控制点 0.622 → 右端落在 0.534，
    // 碗宽 0.264，扣掉笔画内孔 0.172，60pt 下约 10px，不会糊成一坨。
    ctx.addCurve(
        to: p(0.270, 0.500),
        control1: p(0.622, 0.720),
        control2: p(0.622, 0.500)
    )
    ctx.addLine(to: p(0.566, 0.280))
    ctx.strokePath()
    ctx.restoreGState()

    drawSparkle(ctx, center: p(0.722, 0.690), radius: 0.098 * size, color: sparkle)
}

/// A 波峰：一条上升的双峰折线。
///
/// 四点定形：低起 → 第一峰 → 回落 → 更高的第二峰。
/// 「渐强」不靠大小对比，靠两个峰的高度差——这是声音变大的直觉形状。
/// 线宽 110/1024，缩到 60pt 约 6.4px，圆头不会被磨掉。
func drawWave(_ ctx: CGContext, size: CGFloat, palette: Palette) {
    ctx.saveGState()
    ctx.setStrokeColor(palette.ink)
    ctx.setLineWidth(110 * size / 1024)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let points = [
        CGPoint(x: 0.175, y: 0.276),
        CGPoint(x: 0.379, y: 0.578),
        CGPoint(x: 0.559, y: 0.356),
        CGPoint(x: 0.825, y: 0.742)
    ].map { CGPoint(x: $0.x * size, y: $0.y * size) }

    ctx.move(to: points[0])
    for point in points.dropFirst() {
        ctx.addLine(to: point)
    }
    ctx.strokePath()
    ctx.restoreGState()
}

/// B 上扬弧：一条「先平后陡」的三次曲线。
///
/// 起点切线几乎水平、终点切线接近 70°。曲率本身就在讲加速，
/// 不需要第二段线、不需要箭头、不需要速度线——这是最省的动感写法。
/// 第一版给的是二次曲线，控制点离弦太近，出来几乎是一根斜棒，所以换成三次。
func drawCurve(_ ctx: CGContext, size: CGFloat, palette: Palette) {
    ctx.saveGState()
    ctx.setStrokeColor(palette.ink)
    ctx.setLineWidth(112 * size / 1024)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    ctx.move(to: CGPoint(x: 0.205 * size, y: 0.352 * size))
    ctx.addCurve(
        to: CGPoint(x: 0.812 * size, y: 0.738 * size),
        control1: CGPoint(x: 0.445 * size, y: 0.364 * size),
        control2: CGPoint(x: 0.702 * size, y: 0.474 * size)
    )
    ctx.strokePath()
    ctx.restoreGState()
}

/// B 跃点：三个直径递增的实心圆，沿一条上扬弧线排布。
///
/// 半径 40 / 72 / 112，位次越靠右上越大——眼睛会顺着这点向前追，
/// 动感来自方向与尺寸的同步递增，而不是加箭头或速度线。
func drawDots(_ ctx: CGContext, size: CGFloat, palette: Palette) {
    ctx.saveGState()
    ctx.setFillColor(palette.ink)

    let dots: [(CGFloat, CGFloat, CGFloat)] = [
        (0.250, 0.330, 0.062),
        (0.470, 0.500, 0.096),
        (0.700, 0.640, 0.124)
    ]
    for (x, y, r) in dots {
        let radius = r * size
        ctx.fillEllipse(in: CGRect(
            x: x * size - radius,
            y: y * size - radius,
            width: radius * 2,
            height: radius * 2
        ))
    }
    ctx.restoreGState()
}

/// 星的颜色。亮底用纯白，是全图唯一的高亮层级；
/// 着色版退成中灰——那版只能保留明度，颜色交给系统乘。
func accentSparkle(_ appearance: Appearance) -> CGColor {
    switch appearance {
    case .light:  return CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1)
    case .dark:   return CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1)
    case .tinted: return CGColor(gray: 0.78, alpha: 1)
    }
}

func drawIcon(into ctx: CGContext, size: CGFloat, style: Style, appearance: Appearance, isWatch: Bool = false) {
    let palette = Palette.of(style, appearance)
    drawBackground(ctx, size: size, palette: palette)

    // 手表的蒙版是内切圆，同样占宽 0.75 的图形放进去会显得发空。
    // 放大 1.06 让内容贴到直径的 0.80，圆形里才不飘。
    ctx.saveGState()
    if isWatch {
        let center = size / 2
        ctx.translateBy(x: center, y: center)
        ctx.scaleBy(x: 1.06, y: 1.06)
        ctx.translateBy(x: -center, y: -center)
    }
    switch style {
    case .letterR: drawLetterR(ctx, size: size, palette: palette, sparkle: accentSparkle(appearance))
    case .wave: drawWave(ctx, size: size, palette: palette)
    case .curve: drawCurve(ctx, size: size, palette: palette)
    case .dots: drawDots(ctx, size: size, palette: palette)
    case .legacy: break
    }
    ctx.restoreGState()
}

// MARK: - 输出

func render(size: CGFloat, style: Style, appearance: Appearance, isWatch: Bool = false) throws -> CGImage {
    guard let ctx = CGContext(
        data: nil,
        width: Int(size), height: Int(size),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else {
        throw NSError(domain: "icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "建不出画布"])
    }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    drawIcon(into: ctx, size: size, style: style, appearance: appearance, isWatch: isWatch)
    guard let image = ctx.makeImage() else {
        throw NSError(domain: "icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "转不出位图"])
    }
    return image
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else {
        throw NSError(domain: "icon", code: 3, userInfo: [NSLocalizedDescriptionKey: "建不出 PNG"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "icon", code: 4, userInfo: [NSLocalizedDescriptionKey: "写 PNG 失败"])
    }
}

func loadImage(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

// MARK: - 蒙版

/// iOS 的方圆形。半径取 0.2237 是从 Apple 的 squircle 近似来的，
/// 用它切预览图，桌面上看到的轮廓才和真机一致。
func roundedMaskPath(rect: CGRect) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: rect.width * 0.2237,
           cornerHeight: rect.width * 0.2237, transform: nil)
}

func drawText(_ text: String, in ctx: CGContext, at point: CGPoint, size: CGFloat, color: CGColor) {
    let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, size, nil)
    // 纯 Foundation 环境里没有 AppKit 的 .font/.foregroundColor，用 CoreText 的原始 key
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
    ]
    let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: attributes)
    )
    ctx.textPosition = point
    CTLineDraw(line, ctx)
}

/// 对比图：三列 × 两行，手机上用方圆形、手表上用圆形，
/// 再加一行 60pt 实尺，一次看全「1024 好看但 60 坍不坍」。
func buildCompare(_ outDir: URL, legacyPhone: URL?) throws {
    let thumb: CGFloat = 288
    let gap: CGFloat = 38
    let margin: CGFloat = 56
    let cols = 5
    let width = margin * 2 + CGFloat(cols) * thumb + CGFloat(cols - 1) * gap
    let height: CGFloat = 1030

    guard let ctx = CGContext(
        data: nil,
        width: Int(width), height: Int(height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return }

    // 浅灰底，模拟浅色桌面：亮底图标在浅背景上的表现才是真实考验
    ctx.setFillColor(CGColor(red: 0.945, green: 0.945, blue: 0.957, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let columnStyles: [(Style, CGImage?, CGImage?)] = [
        (.letterR,
         try? render(size: 1024, style: .letterR, appearance: .light),
         try? render(size: 1024, style: .letterR, appearance: .light, isWatch: true)),
        (.wave,
         try? render(size: 1024, style: .wave, appearance: .light),
         try? render(size: 1024, style: .wave, appearance: .light, isWatch: true)),
        (.curve,
         try? render(size: 1024, style: .curve, appearance: .light),
         try? render(size: 1024, style: .curve, appearance: .light, isWatch: true)),
        (.dots,
         try? render(size: 1024, style: .dots, appearance: .light),
         try? render(size: 1024, style: .dots, appearance: .light, isWatch: true)),
        (.legacy, legacyPhone.flatMap { loadImage($0) }, legacyPhone.flatMap { loadImage($0) })
    ]

    let ink = CGColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1)

    for (index, entry) in columnStyles.enumerated() {
        let x = margin + CGFloat(index) * (thumb + gap)

        // 标题
        drawText(entry.0.title, in: ctx, at: CGPoint(x: x + 4, y: height - 62),
                 size: 34, color: ink)

        // 第一行：手机方圆形
        if let image = entry.1 {
            let phoneRect = CGRect(x: x, y: height - 100 - thumb, width: thumb, height: thumb)
            ctx.saveGState()
            ctx.addPath(roundedMaskPath(rect: phoneRect))
            ctx.clip()
            ctx.draw(image, in: phoneRect)
            ctx.restoreGState()
        }

        // 第二行：手表圆形
        if let image = entry.2 {
            let watchRect = CGRect(x: x, y: height - 100 - thumb - gap - thumb, width: thumb, height: thumb)
            ctx.saveGState()
            ctx.addEllipse(in: watchRect)
            ctx.clip()
            ctx.draw(image, in: watchRect)
            ctx.restoreGState()
        }

        // 第三行：60pt 实尺，按 2× 放大画，便于肉眼判断糊没糊。
        // 旧版对照是外部读入的成品图，没有可重绘的矢量，跳过这一格。
        if entry.0 != .legacy, let small = try? render(size: 60, style: entry.0, appearance: .light) {
            let box: CGFloat = 120
            let smallRect = CGRect(x: x + 4, y: 96, width: box, height: box)
            ctx.saveGState()
            ctx.addPath(roundedMaskPath(rect: smallRect))
            ctx.clip()
            ctx.interpolationQuality = .none  // 不插值，看真实的像素边界
            ctx.draw(small, in: smallRect)
            ctx.restoreGState()
            ctx.interpolationQuality = .high
        }
    }

    drawText("上：手机方圆形　中：手表圆形　下：60pt 实尺放大 2×",
             in: ctx, at: CGPoint(x: margin, y: 44),
             size: 26, color: CGColor(red: 0.42, green: 0.42, blue: 0.46, alpha: 1))

    guard let image = ctx.makeImage() else { return }
    try writePNG(image, to: outDir.appendingPathComponent("compare.png"))
}

// MARK: - 落地到工程

let iosContents = """
{
  "images" : [
    { "filename" : "AppIcon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
      "filename" : "AppIcon-1024-dark.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ],
      "filename" : "AppIcon-1024-tinted.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""

let watchContents = """
{
  "images" : [
    { "filename" : "AppIcon-1024.png", "idiom" : "universal", "platform" : "watchos", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""

let catalogContents = """
{
  "info" : { "author" : "xcode", "version" : 1 }
}
"""

/// 把选定的候选写进两端的 Assets.xcassets。
/// 只在调用时显式传了样式名才执行，避免「只想看预览却覆盖了已发布的图标」。
func install(style: Style, into root: URL) throws {
    let targets: [(String, String, [(String, Appearance)], Bool)] = [
        ("Phone", iosContents,
         [("AppIcon-1024.png", .light), ("AppIcon-1024-dark.png", .dark),
          ("AppIcon-1024-tinted.png", .tinted)], false),
        ("Sources", watchContents, [("AppIcon-1024.png", .light)], true)
    ]
    for (folder, contents, images, isWatch) in targets {
        let catalog = root.appendingPathComponent(folder).appendingPathComponent("Assets.xcassets")
        let set = catalog.appendingPathComponent("AppIcon.appiconset")
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try catalogContents.write(to: catalog.appendingPathComponent("Contents.json"),
                                  atomically: true, encoding: .utf8)
        try contents.write(to: set.appendingPathComponent("Contents.json"),
                           atomically: true, encoding: .utf8)
        for (name, appearance) in images {
            let image = try render(size: 1024, style: style, appearance: appearance, isWatch: isWatch)
            try writePNG(image, to: set.appendingPathComponent(name))
        }
    }
}

// MARK: - main

let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "./icons-v2")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let projectRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // tools
    .deletingLastPathComponent()   // 工程根

// 每个候选 × 三档外观 × 两端
for style in [Style.letterR, .wave, .curve, .dots] {
    for appearance in [Appearance.light, .dark, .tinted] {
        let suffix = appearance == .light ? "" : "-\(appearance.rawValue)"
        let phone = try render(size: 1024, style: style, appearance: appearance)
        try writePNG(phone, to: outDir.appendingPathComponent("\(style.rawValue)-phone-1024\(suffix).png"))
        if appearance == .light {
            let watch = try render(size: 1024, style: style, appearance: appearance, isWatch: true)
            try writePNG(watch, to: outDir.appendingPathComponent("\(style.rawValue)-watch-1024.png"))
        }
    }
    // 小尺寸验收
    for edge in [180, 120, 60] {
        let small = try render(size: CGFloat(edge), style: style, appearance: .light)
        try writePNG(small, to: outDir.appendingPathComponent("\(style.rawValue)-preview-\(edge).png"))
    }
}

let legacy = projectRoot.appendingPathComponent("docs/icons/icon-phone-1024.png")
try buildCompare(outDir, legacyPhone: FileManager.default.fileExists(atPath: legacy.path) ? legacy : nil)

print("✓ 候选与对比图 → \(outDir.path)")

// 第三个参数给了样式名才写工程，例如 swift tools/make-icon-v2.swift docs/icons-v2 . wave
if args.count > 3, let style = Style(rawValue: args[3]), style != .legacy {
    try install(style: style, into: projectRoot)
    print("✓ 已写入 Phone/ 与 Sources/ 的 Assets.xcassets：\(style.title)")
}
