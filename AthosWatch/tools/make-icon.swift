import Foundation
import CoreGraphics
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// Athos App 图标生成（「静山映影 · Athos Reflection」）。
/// 几何来自 `Shared/UI/AthosMarkGeometry.swift`，与产品内 SwiftUI 标记共用同一份定义；
/// 颜色、规格来自 docs/design/athos-logo-redesign-v1.md §4.5 / §5。
///
/// 编译运行（`make icon` 已封装）：
///   swiftc -O Shared/UI/AthosMarkGeometry.swift build-tools/icon-src/main.swift -o build-tools/makeicon
///   ./build-tools/makeicon docs/brand/athos-reflection [工程根目录]
///
/// 给了第二个参数才写工程 Assets：
///   Phone/Assets.xcassets/AppIcon.appiconset    （light / dark / tinted 1024）
///   Sources/Assets.xcassets/AppIcon.appiconset  （watchOS 单版 1024）

// MARK: - 参数

enum Appearance: String, CaseIterable {
    case light
    case dark
    case tinted

    /// 左上背景色
    var bgStart: CGColor {
        switch self {
        case .light:  return rgb(0x28, 0x3B, 0x78)
        case .dark:   return rgb(0x15, 0x1E, 0x3B)
        case .tinted: return rgb(0x10, 0x10, 0x10)
        }
    }

    /// 右下背景色
    var bgEnd: CGColor {
        switch self {
        case .light:  return rgb(0x10, 0x17, 0x2F)
        case .dark:   return rgb(0x07, 0x0A, 0x13)
        case .tinted: return rgb(0x10, 0x10, 0x10)
        }
    }

    var ridge: CGColor {
        switch self {
        case .light:  return rgb(0xF7, 0xF9, 0xFF)
        case .dark:   return rgb(0xEE, 0xF2, 0xFF)
        case .tinted: return rgb(0xFF, 0xFF, 0xFF)
        }
    }

    var reflection: CGColor {
        switch self {
        case .light:  return rgb(0x8F, 0xA3, 0xFA)
        case .dark:   return rgb(0xA2, 0xB3, 0xFF)
        case .tinted: return rgb(0xB8, 0xB8, 0xB8)
        }
    }
}

/// 手表图标的背景（比手机略深，衬在黑色系统界面里更沉稳）。
let watchBackgroundStart = rgb(0x24, 0x36, 0x6D)
let watchBackgroundEnd = rgb(0x0D, 0x14, 0x2A)
let watchRidge = rgb(0xF7, 0xF9, 0xFF)
let watchReflection = rgb(0x8F, 0xA3, 0xFA)

let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let ciContext = CIContext(options: [.workingColorSpace: srgbSpace])

func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a)
}

func brandBlue(_ a: CGFloat = 1) -> CGColor { rgb(0x8F, 0xA3, 0xFA, a) }

/// 与 `AthosTheme` 状态色一致的评审板用色（设计稿 §6）。
func listeningColor() -> CGColor { rgb(0x59, 0xD1, 0xF2) }
func recordingColor() -> CGColor { rgb(0x4D, 0xEB, 0x8C) }
func interruptedColor() -> CGColor { rgb(0xFF, 0xD1, 0x66) }

/// CGColor → `#RRGGBB`（供 SVG 复用同一套色值）。
func hexString(_ color: CGColor) -> String {
    let comps = color.components ?? [0, 0, 0, 1]
    let channel = { (value: CGFloat) in Int((value * 255).rounded()) }
    return String(format: "#%02X%02X%02X", channel(comps[0]), channel(comps[1]), channel(comps[2]))
}

// MARK: - 绘制（统一左上原点、Y 向下）

func drawIcon(into ctx: CGContext, size: CGFloat, isWatch: Bool, appearance: Appearance) {
    // 统一翻转到左上原点、Y 向下的设计坐标系（设计稿 §9.4 提醒的常见错误）。
    ctx.saveGState()
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)

    let rect = CGRect(x: 0, y: 0, width: size, height: size)

    // 背景：左上 → 右下对角渐变（tinted 为纯灰 #101010，满足 R=G=B）
    let bgStart = isWatch ? watchBackgroundStart : appearance.bgStart
    let bgEnd = isWatch ? watchBackgroundEnd : appearance.bgEnd
    if let gradient = CGGradient(
        colorsSpace: srgbSpace,
        colors: [bgStart, bgEnd] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size, y: size), options: [])
    } else {
        ctx.setFillColor(bgStart)
        ctx.fill(rect)
    }

    // 白色山体
    ctx.setFillColor(isWatch ? watchRidge : appearance.ridge)
    ctx.addPath(AthosMarkGeometry.solidPath(.ridge, in: rect))
    ctx.fillPath()

    // 紫蓝倒影
    ctx.setFillColor(isWatch ? watchReflection : appearance.reflection)
    ctx.addPath(AthosMarkGeometry.solidPath(.reflection, in: rect))
    ctx.fillPath()

    ctx.restoreGState()
}

// MARK: - 位图输出

func render(size: CGFloat, isWatch: Bool = false, appearance: Appearance = .light) throws -> CGImage {
    guard let ctx = CGContext(
        data: nil,
        width: Int(size), height: Int(size),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: srgbSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else {
        throw NSError(domain: "icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "建不出画布"])
    }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    drawIcon(into: ctx, size: size, isWatch: isWatch, appearance: appearance)
    guard let image = ctx.makeImage() else {
        throw NSError(domain: "icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "转不出位图"])
    }
    return image
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "icon", code: 3, userInfo: [NSLocalizedDescriptionKey: "建不出 PNG"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "icon", code: 4, userInfo: [NSLocalizedDescriptionKey: "写 PNG 失败"])
    }
}

func writeText(_ text: String, to url: URL) throws {
    try text.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - SVG 基准（路径与色值均来自共享定义，不在此维护坐标）

func outlineSVG(stroke: String) -> String {
    let ridge = AthosMarkGeometry.svgPathData(.outline, .ridge)
    let reflection = AthosMarkGeometry.svgPathData(.outline, .reflection)
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(svgViewBox(AthosMarkGeometry.outlineViewport))" fill="none" stroke="\(stroke)" stroke-width="\(Int(AthosMarkGeometry.outlineReferenceStroke))" stroke-linecap="round" stroke-linejoin="round">
      <path id="ridge" d="\(ridge)"/>
      <path id="reflection" d="\(reflection)"/>
    </svg>

    """
}

func solidSVG() -> String {
    let light = Appearance.light
    let ridge = AthosMarkGeometry.svgPathData(.solid, .ridge)
    let reflection = AthosMarkGeometry.svgPathData(.solid, .reflection)
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
      <defs>
        <linearGradient id="background" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0%" stop-color="\(hexString(light.bgStart))"/>
          <stop offset="100%" stop-color="\(hexString(light.bgEnd))"/>
        </linearGradient>
      </defs>
      <rect width="100" height="100" fill="url(#background)"/>
      <path id="ridge-solid" fill="\(hexString(light.ridge))" d="\(ridge)"/>
      <path id="reflection-solid" fill="\(hexString(light.reflection))" d="\(reflection)"/>
    </svg>

    """
}

func svgViewBox(_ rect: CGRect) -> String {
    func number(_ value: CGFloat) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%g", Double(value))
    }
    return "\(number(rect.minX)) \(number(rect.minY)) \(number(rect.width)) \(number(rect.height))"
}

// MARK: - 评审板（左上原点、Y 向下）

func drawLabel(_ ctx: CGContext, text: String, x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor, bold: Bool = false) {
    let font = CTFontCreateWithName((bold ? "PingFangSC-Semibold" : "PingFangSC-Regular") as CFString, size, nil)
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    ctx.saveGState()
    // 在一个「Y 向下」的画布上让 CoreText 正向显示
    ctx.translateBy(x: x, y: y)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func drawImageUpright(_ ctx: CGContext, image: CGImage, in rect: CGRect) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    ctx.restoreGState()
}

func squirclePath(_ rect: CGRect) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: rect.width * 0.2237, cornerHeight: rect.width * 0.2237, transform: nil)
}

func drawMasked(_ ctx: CGContext, image: CGImage, in rect: CGRect, circle: Bool) {
    ctx.saveGState()
    if circle {
        ctx.addEllipse(in: rect)
    } else {
        ctx.addPath(squirclePath(rect))
    }
    ctx.clip()
    drawImageUpright(ctx, image: image, in: rect)
    ctx.restoreGState()
}

func drawOutlineMark(_ ctx: CGContext, in rect: CGRect, color: CGColor, lineWidth: CGFloat) {
    ctx.saveGState()
    ctx.setStrokeColor(color)
    ctx.setLineWidth(lineWidth)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(AthosMarkGeometry.outlinePath(in: rect))
    ctx.strokePath()
    ctx.restoreGState()
}

/// 真实场景的待机光晕（与 SwiftUI 同构：同色 18%、线宽 +5、Gaussian blur 2.5pt、单层）。
func drawOutlineMarkWithGlow(_ ctx: CGContext, in rect: CGRect, color: CGColor, lineWidth: CGFloat, glowAlpha: CGFloat = 0.18, glowBlur: CGFloat = 2.5) {
    let pad: CGFloat = 14
    let pixelW = Int((rect.width + pad * 2).rounded(.up))
    let pixelH = Int((rect.height + pad * 2).rounded(.up))
    if let bctx = CGContext(
        data: nil, width: pixelW, height: pixelH,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: srgbSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) {
        bctx.clear(CGRect(x: 0, y: 0, width: CGFloat(pixelW), height: CGFloat(pixelH)))
        bctx.translateBy(x: 0, y: CGFloat(pixelH))
        bctx.scaleBy(x: 1, y: -1)
        let comps = color.components ?? [0, 0, 0, 1]
        bctx.setStrokeColor(CGColor(srgbRed: comps[0], green: comps[1], blue: comps[2], alpha: glowAlpha))
        bctx.setLineWidth(lineWidth + 5)
        bctx.setLineCap(.round)
        bctx.setLineJoin(.round)
        let inner = CGRect(x: pad, y: pad, width: rect.width, height: rect.height)
        bctx.addPath(AthosMarkGeometry.outlinePath(in: inner))
        bctx.strokePath()
        if let raw = bctx.makeImage(),
           let filter = CIFilter(name: "CIGaussianBlur") {
            let source = CIImage(cgImage: raw)
            filter.setValue(source, forKey: kCIInputImageKey)
            filter.setValue(glowBlur, forKey: kCIInputRadiusKey)
            if let blurred = filter.outputImage,
               let output = ciContext.createCGImage(blurred, from: source.extent) {
                drawImageUpright(ctx, image: output, in: CGRect(
                    x: rect.minX - pad, y: rect.minY - pad,
                    width: CGFloat(pixelW), height: CGFloat(pixelH)
                ))
            }
        }
    }
    drawOutlineMark(ctx, in: rect, color: color, lineWidth: lineWidth)
}

/// 真实设置页品牌卡样本（参数取自 Phone/UI/SettingsView.swift）：
/// 底板 44×44pt、圆角 12、渐变 (0.44,0.53,0.97)→(0.28,0.36,0.84)；标记 28×16pt 白色 1.8pt。
func drawSettingsCardSample(_ ctx: CGContext, tileOrigin: CGPoint) {
    let tile = CGRect(x: tileOrigin.x, y: tileOrigin.y, width: 44, height: 44)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: 12, cornerHeight: 12, transform: nil))
    ctx.clip()
    let start = CGColor(srgbRed: 0.44, green: 0.53, blue: 0.97, alpha: 1)
    let end = CGColor(srgbRed: 0.28, green: 0.36, blue: 0.84, alpha: 1)
    if let gradient = CGGradient(colorsSpace: srgbSpace, colors: [start, end] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: tile.minX, y: tile.minY),
            end: CGPoint(x: tile.maxX, y: tile.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()
    let mark = CGRect(x: tile.midX - 14, y: tile.midY - 8, width: 28, height: 16)
    drawOutlineMark(ctx, in: mark, color: rgb(0xFF, 0xFF, 0xFF), lineWidth: 1.8)
}

/// 评审板：三态图标 + 手表圆 + 小尺寸 + 纯几何样本 + 真实场景样本（含设置页 28×16pt 标记）。
func buildComparison(outDir: URL) throws {
    let width: CGFloat = 1560
    let height: CGFloat = 1200
    guard let ctx = CGContext(
        data: nil,
        width: Int(width), height: Int(height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: srgbSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.translateBy(x: 0, y: height)
    ctx.scaleBy(x: 1, y: -1)

    // 画布底
    ctx.setFillColor(rgb(0xF1, 0xF1, 0xF4))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let ink = rgb(0x1C, 0x1C, 0x22)
    let muted = rgb(0x6B, 0x6B, 0x75)
    let panelInk = rgb(0xC9, 0xCF, 0xE8)
    let panelLabel = rgb(0xB8, 0xC0, 0xD8)

    drawLabel(ctx, text: "ATHOS · 静山映影 Reflection", x: 48, y: 56, size: 34, color: ink, bold: true)
    drawLabel(ctx, text: "上方：记录生活的起伏　下方：经过整理的自己", x: 48, y: 88, size: 20, color: muted)

    // 图标行
    let iconSize: CGFloat = 200
    let iconY: CGFloat = 150
    let cells: [(String, CGImage, Bool)] = [
        ("Light", try render(size: 1024, appearance: .light), false),
        ("Dark", try render(size: 1024, appearance: .dark), false),
        ("Tinted", try render(size: 1024, appearance: .tinted), false),
        ("Watch（圆形蒙版）", try render(size: 1024, isWatch: true), true)
    ]
    for (index, cell) in cells.enumerated() {
        let x = 48 + CGFloat(index) * (iconSize + 36)
        drawMasked(ctx, image: cell.1, in: CGRect(x: x, y: iconY, width: iconSize, height: iconSize), circle: cell.2)
        drawLabel(ctx, text: cell.0, x: x, y: iconY + iconSize + 30, size: 18, color: muted)
    }

    // 小尺寸（60 / 40 / 32 / 24）：按目标像素直接渲染，再 3× 最近邻放大观察真实形态
    let smallSizes: [CGFloat] = [60, 40, 32, 24]
    var sx: CGFloat = 1000
    for size in smallSizes {
        let native = try render(size: size, appearance: .light)
        let zoom: CGFloat = 3
        let side = size * zoom
        let target = CGRect(x: sx, y: iconY + (iconSize - side) / 2, width: side, height: side)
        ctx.saveGState()
        ctx.addPath(squirclePath(target))
        ctx.clip()
        ctx.interpolationQuality = .none
        drawImageUpright(ctx, image: native, in: target)
        ctx.restoreGState()
        ctx.interpolationQuality = .high
        drawLabel(ctx, text: "\(Int(size))pt", x: sx, y: iconY + iconSize + 30, size: 16, color: muted)
        sx += side + 18
    }

    // 面板 A：纯几何样本（黑底）
    let panelA = CGRect(x: 48, y: 440, width: width - 96, height: 190)
    ctx.setFillColor(rgb(0x00, 0x00, 0x00))
    ctx.fill(panelA)
    drawLabel(ctx, text: "A · 纯几何样本（黑底，仅线形轮廓与描边，不含光晕 / 状态底板）", x: panelA.minX + 24, y: panelA.minY + 36, size: 19, color: panelInk)

    let geometryMarks: [(CGFloat, CGFloat, CGFloat, String)] = [
        (58, 3.0, 1.0, "58pt 待机"),
        (50, 2.8, 1.0, "50pt 待机"),
        (40, 2.2, 0.35, "40pt AOD 35%"),
        (38, 2.2, 1.0, "38pt 活跃")
    ]
    let stepA = (panelA.width - 120) / CGFloat(geometryMarks.count)
    for (index, item) in geometryMarks.enumerated() {
        let (w, line, alpha, label) = item
        let h = w * 58.0 / 112.0
        let mx = panelA.minX + 60 + CGFloat(index) * stepA
        let rect = CGRect(x: mx, y: panelA.midY - h / 2 + 6, width: w, height: h)
        drawOutlineMark(ctx, in: rect, color: brandBlue(alpha), lineWidth: line)
        drawLabel(ctx, text: label, x: mx, y: panelA.maxY - 28, size: 15, color: panelLabel)
    }

    // 面板 B：真实场景样本（黑底 + 设置页浅色卡片）
    let panelB = CGRect(x: 48, y: 660, width: width - 96, height: 280)
    ctx.setFillColor(rgb(0x00, 0x00, 0x00))
    ctx.fill(panelB)
    drawLabel(ctx, text: "B · 真实场景样本（与产品参数一致：待机光晕、状态色、AOD、设置页品牌卡）", x: panelB.minX + 24, y: panelB.minY + 36, size: 19, color: panelInk)

    let sceneCenterY = panelB.minY + 142
    let idleW: CGFloat = 58
    let idleH = idleW * 58.0 / 112.0
    drawOutlineMarkWithGlow(
        ctx,
        in: CGRect(x: panelB.minX + 70, y: sceneCenterY - idleH / 2, width: idleW, height: idleH),
        color: brandBlue(), lineWidth: 3.0
    )
    drawLabel(ctx, text: "待机 58pt · 3.0 + 光晕", x: panelB.minX + 44, y: panelB.maxY - 28, size: 15, color: panelLabel)

    let stateW: CGFloat = 38
    let stateH = stateW * 58.0 / 112.0
    let states: [(CGColor, String)] = [
        (listeningColor(), "监听 38pt"),
        (recordingColor(), "录音 38pt"),
        (interruptedColor(), "中断 38pt")
    ]
    for (index, item) in states.enumerated() {
        let x = panelB.minX + 268 + CGFloat(index) * 140
        drawOutlineMark(ctx, in: CGRect(x: x, y: sceneCenterY - stateH / 2, width: stateW, height: stateH), color: item.0, lineWidth: 2.2)
        drawLabel(ctx, text: item.1, x: x - 6, y: panelB.maxY - 28, size: 15, color: panelLabel)
    }

    let aodW: CGFloat = 40
    let aodH = aodW * 58.0 / 112.0
    let aodX = panelB.minX + 690
    drawOutlineMark(ctx, in: CGRect(x: aodX, y: sceneCenterY - aodH / 2, width: aodW, height: aodH), color: brandBlue(0.35), lineWidth: 2.2)
    drawLabel(ctx, text: "AOD 40pt · 35%", x: aodX - 14, y: panelB.maxY - 28, size: 15, color: panelLabel)

    // 设置页真实底板：浅色页面卡片 + 44×44pt 渐变底板 + 28×16pt 白色描边
    let pageCard = CGRect(x: panelB.maxX - 456, y: panelB.minY + 58, width: 432, height: 168)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: pageCard, cornerWidth: 18, cornerHeight: 18, transform: nil))
    ctx.setFillColor(rgb(0xF2, 0xF2, 0xF7))
    ctx.fillPath()
    ctx.restoreGState()
    drawSettingsCardSample(ctx, tileOrigin: CGPoint(x: pageCard.minX + 28, y: pageCard.minY + 30))
    drawLabel(ctx, text: "Athos", x: pageCard.minX + 88, y: pageCard.minY + 48, size: 17, color: ink, bold: true)
    drawLabel(ctx, text: "设置页品牌卡（真实参数，1pt = 1px）", x: pageCard.minX + 88, y: pageCard.minY + 72, size: 13, color: muted)
    drawLabel(ctx, text: "底板 44×44pt · 圆角 12 · 渐变 (0.44,0.53,0.97)→(0.28,0.36,0.84)", x: pageCard.minX + 28, y: pageCard.minY + 114, size: 13, color: muted)
    drawLabel(ctx, text: "白色标记 28×16pt · 描边 1.8pt（不是 28×14.5pt）", x: pageCard.minX + 28, y: pageCard.minY + 138, size: 13, color: muted)

    // 色板条
    let swatches: [(String, CGColor)] = [
        ("Athos Blue #8FA3FA", rgb(0x8F, 0xA3, 0xFA)),
        ("Athos White #F7F9FF", rgb(0xF7, 0xF9, 0xFF)),
        ("Deep Indigo #283B78", rgb(0x28, 0x3B, 0x78)),
        ("Midnight #10172F", rgb(0x10, 0x17, 0x2F))
    ]
    var bx: CGFloat = 48
    for (name, color) in swatches {
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: bx, y: 990, width: 64, height: 64))
        ctx.setStrokeColor(rgb(0xD5, 0xD6, 0xDC))
        ctx.setLineWidth(1)
        ctx.stroke(CGRect(x: bx, y: 990, width: 64, height: 64))
        drawLabel(ctx, text: name, x: bx + 80, y: 1030, size: 17, color: ink)
        bx += 360
    }

    drawLabel(ctx, text: "图标：不预画系统圆角；手表圆形仅为预览蒙版。线形标记有效视口 100×60，等比缩放居中。",
              x: 48, y: 1100, size: 18, color: muted)
    drawLabel(ctx, text: "A 为纯几何样本；B 为真实场景样本：待机含 18% 同色光晕（blur 2.5pt），状态色 2.2pt，设置页按真实 44pt 底板绘制。",
              x: 48, y: 1132, size: 18, color: muted)

    guard let image = ctx.makeImage() else { return }
    try writePNG(image, to: outDir.appendingPathComponent("appicon-comparison.png"))
}

/// 线形标记多尺寸预览：纯几何样本与真实场景样本分开（含设置页 28×16pt 真实底板）。
func buildMarkSizes(outDir: URL) throws {
    let width: CGFloat = 1440
    let height: CGFloat = 560
    guard let ctx = CGContext(
        data: nil, width: Int(width), height: Int(height),
        bitsPerComponent: 8, bytesPerRow: 0,
        space: srgbSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return }
    ctx.setShouldAntialias(true)
    ctx.translateBy(x: 0, y: height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setFillColor(rgb(0x00, 0x00, 0x00))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let bright = rgb(0xC9, 0xCF, 0xE8)
    let panelLabel = rgb(0xB8, 0xC0, 0xD8)
    let ink = rgb(0x1C, 0x1C, 0x22)
    let muted = rgb(0x6B, 0x6B, 0x75)

    // A · 纯几何样本（黑底）
    drawLabel(ctx, text: "A · 纯几何样本（黑底 · 品牌色 #8FA3FA）", x: 60, y: 44, size: 20, color: bright, bold: true)
    let geometryMarks: [(CGFloat, CGFloat, CGFloat, String)] = [
        (58, 3.0, 1.0, "58pt · 3.0"),
        (50, 2.8, 1.0, "50pt · 2.8"),
        (40, 2.2, 0.35, "40pt AOD · 2.2"),
        (38, 2.2, 1.0, "38pt 活跃 · 2.2")
    ]
    var x: CGFloat = 70
    for (w, line, alpha, label) in geometryMarks {
        let h = w * 58.0 / 112.0
        let rect = CGRect(x: x, y: 150 - h / 2, width: w, height: h)
        drawOutlineMark(ctx, in: rect, color: brandBlue(alpha), lineWidth: line)
        drawLabel(ctx, text: label, x: x - 4, y: 230, size: 16, color: panelLabel)
        x += max(w, 150) + 70
    }

    // B · 真实场景样本（黑底）
    drawLabel(ctx, text: "B · 真实场景样本（待机含 18% 同色光晕 blur 2.5pt；监听 / 录音 / 中断用状态色 2.2pt）",
              x: 60, y: 300, size: 20, color: bright, bold: true)
    let row2Y: CGFloat = 410
    let idleW: CGFloat = 58
    let idleH = idleW * 58.0 / 112.0
    drawOutlineMarkWithGlow(
        ctx,
        in: CGRect(x: 70, y: row2Y - idleH / 2, width: idleW, height: idleH),
        color: brandBlue(), lineWidth: 3.0
    )
    drawLabel(ctx, text: "待机 58pt · 3.0 + 光晕", x: 58, y: 510, size: 16, color: panelLabel)

    let stateW: CGFloat = 38
    let stateH = stateW * 58.0 / 112.0
    let states: [(CGColor, String, CGFloat)] = [
        (listeningColor(), "监听 38pt · #59D1F2", 350),
        (recordingColor(), "录音 38pt · #4DEB8C", 570),
        (interruptedColor(), "中断 38pt · #FFD166", 790)
    ]
    for (color, label, sx) in states {
        drawOutlineMark(ctx, in: CGRect(x: sx, y: row2Y - stateH / 2, width: stateW, height: stateH), color: color, lineWidth: 2.2)
        drawLabel(ctx, text: label, x: sx - 6, y: 510, size: 16, color: panelLabel)
    }

    // 右 · 真实设置页品牌卡（浅色页面底，1pt = 1px 实尺）
    let card = CGRect(x: 1040, y: 30, width: 370, height: 500)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: card, cornerWidth: 20, cornerHeight: 20, transform: nil))
    ctx.setFillColor(rgb(0xF2, 0xF2, 0xF7))
    ctx.fillPath()
    ctx.restoreGState()
    drawLabel(ctx, text: "真实场景：设置页品牌卡", x: card.minX + 24, y: card.minY + 44, size: 19, color: ink, bold: true)
    drawSettingsCardSample(ctx, tileOrigin: CGPoint(x: card.minX + 30, y: card.minY + 96))
    drawLabel(ctx, text: "Athos", x: card.minX + 90, y: card.minY + 114, size: 17, color: ink, bold: true)
    drawLabel(ctx, text: "v2.4.0", x: card.minX + 90, y: card.minY + 138, size: 12, color: muted)
    drawLabel(ctx, text: "底板 44×44pt · 圆角 12", x: card.minX + 30, y: card.minY + 218, size: 14, color: muted)
    drawLabel(ctx, text: "渐变 (0.44,0.53,0.97) → (0.28,0.36,0.84)", x: card.minX + 30, y: card.minY + 248, size: 14, color: muted)
    drawLabel(ctx, text: "白色标记 28×16pt · 描边 1.8pt", x: card.minX + 30, y: card.minY + 278, size: 14, color: muted)
    drawLabel(ctx, text: "（以上为 1pt = 1px 实尺，非等比放大）", x: card.minX + 30, y: card.minY + 332, size: 14, color: muted)
    drawLabel(ctx, text: "参数来源：Phone/UI/SettingsView.swift", x: card.minX + 30, y: card.minY + 400, size: 13, color: muted)

    guard let image = ctx.makeImage() else { return }
    try writePNG(image, to: outDir.appendingPathComponent("watch-mark-sizes.png"))
}

// MARK: - 装配 Assets.xcassets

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

/// 只在文件不存在时写入；已存在且内容一致则跳过，内容不同则保留现有文件（避免覆盖手工配置，P3）。
func writeJSONIfNeeded(_ text: String, to url: URL) throws {
    if let existing = try? String(contentsOf: url, encoding: .utf8) {
        if existing != text {
            print("注意：保留已存在的 \(url.path)（与生成模板不同，不覆盖）")
        }
        return
    }
    try writeText(text, to: url)
}

func buildAssetCatalog(at root: URL, contents: String, images: [(String, Appearance, Bool)]) throws {
    let catalog = root.appendingPathComponent("Assets.xcassets")
    let set = catalog.appendingPathComponent("AppIcon.appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    try writeJSONIfNeeded(catalogContents, to: catalog.appendingPathComponent("Contents.json"))
    try writeJSONIfNeeded(contents, to: set.appendingPathComponent("Contents.json"))
    for (name, appearance, isWatch) in images {
        let image = try render(size: 1024, isWatch: isWatch, appearance: appearance)
        try writePNG(image, to: set.appendingPathComponent(name))
    }
}

// MARK: - main

let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "./docs/brand/athos-reflection")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

// 预览母版
for appearance in Appearance.allCases {
    let suffix = appearance == .light ? "" : "-\(appearance.rawValue)"
    try writePNG(try render(size: 1024, appearance: appearance),
                 to: outDir.appendingPathComponent("appicon-phone-1024\(suffix).png"))
}
try writePNG(try render(size: 1024, isWatch: true), to: outDir.appendingPathComponent("appicon-watch-1024.png"))

// 小尺寸独立预览（按目标像素直接渲染）
for edge in [180, 120, 80, 60, 40, 32, 24] {
    try writePNG(try render(size: CGFloat(edge), appearance: .light),
                 to: outDir.appendingPathComponent("appicon-preview-\(edge).png"))
}

// SVG 基准
try writeText(outlineSVG(stroke: "#8FA3FA"), to: outDir.appendingPathComponent("mark-outline.svg"))
try writeText(outlineSVG(stroke: "#000000"), to: outDir.appendingPathComponent("mark-monochrome.svg"))
try writeText(solidSVG(), to: outDir.appendingPathComponent("mark-solid.svg"))

// 评审板
try buildComparison(outDir: outDir)
try buildMarkSizes(outDir: outDir)

print("✓ 预览与基准 → \(outDir.path)")

if args.count > 2 {
    let projectRoot = URL(fileURLWithPath: args[2])
    try buildAssetCatalog(
        at: projectRoot.appendingPathComponent("Phone"),
        contents: iosContents,
        images: [
            ("AppIcon-1024.png", .light, false),
            ("AppIcon-1024-dark.png", .dark, false),
            ("AppIcon-1024-tinted.png", .tinted, false)
        ]
    )
    try buildAssetCatalog(
        at: projectRoot.appendingPathComponent("Sources"),
        contents: watchContents,
        images: [("AppIcon-1024.png", .light, true)]
    )
    print("✓ Assets.xcassets → Phone/ 与 Sources/")
}
