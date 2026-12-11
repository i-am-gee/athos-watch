import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 生成 App 图标，并直接写出两端的 Assets.xcassets。
///
/// 为什么用代码画而不是出图：图标要缩到 60pt 显示，几何必须干净——
/// 边缘半像素的模糊、描边粗细不一致、圆角半径差 2px，在小尺寸下都会被放大。
/// 这里画的是矢量定义的几何图形，每次输出完全一致，改一个参数就能重出全套。
///
/// 图形语言取自 App 内的主视觉（Sources/UI/SonicOrbView.swift）：
/// 一圈长短不一的声波短棒 + 中心一个实心折角。语义是「录下来 → 兑现」，
/// 缩到最小也还能看出「圆环 + 中心标记」这个基本形。
///
/// 用法：
///   swift tools/make-icon.swift                      # 只出预览图到 ./docs/icons
///   swift tools/make-icon.swift docs/icons .         # 预览图 + 写进工程 Assets
///
/// 第二个参数是工程根目录。给了它就会生成：
///   Phone/Assets.xcassets/AppIcon.appiconset      （iOS，含深色 / 着色变体）
///   Sources/Assets.xcassets/AppIcon.appiconset    （watchOS，单尺寸）

// MARK: - 参数

/// 三种外观。iOS 18 起系统会按用户设置挑其中一张，
/// 不给深色和着色版的话系统会自己拿主图硬算，结果通常发灰发脏。
enum Appearance {
    case light
    case dark
    case tinted

    var bgInner: CGColor {
        switch self {
        case .light:  return CGColor(red: 0.11, green: 0.20, blue: 0.36, alpha: 1)
        case .dark:   return CGColor(red: 0.05, green: 0.09, blue: 0.17, alpha: 1)
        case .tinted: return CGColor(gray: 0.10, alpha: 1)
        }
    }

    var bgOuter: CGColor {
        switch self {
        case .light:  return CGColor(red: 0.04, green: 0.08, blue: 0.17, alpha: 1)
        case .dark:   return CGColor(red: 0.01, green: 0.02, blue: 0.05, alpha: 1)
        case .tinted: return CGColor(gray: 0.02, alpha: 1)
        }
    }

    /// 青色取自录音态（0.35, 0.82, 0.95），在这个底色上对比够
    var wave: CGColor {
        switch self {
        case .light:  return CGColor(red: 0.36, green: 0.83, blue: 0.96, alpha: 1)
        case .dark:   return CGColor(red: 0.41, green: 0.87, blue: 0.99, alpha: 1)
        // 着色图标只保留明度信息，系统再用用户选的色相去乘。
        case .tinted: return CGColor(gray: 0.66, alpha: 1)
        }
    }

    var mark: CGColor {
        switch self {
        case .light:  return CGColor(red: 0.96, green: 0.98, blue: 1.00, alpha: 1)
        case .dark:   return CGColor(red: 0.95, green: 0.97, blue: 1.00, alpha: 1)
        case .tinted: return CGColor(gray: 1.00, alpha: 1)
        }
    }

    var halo: CGColor {
        switch self {
        case .light, .dark:
            return CGColor(red: 0.36, green: 0.83, blue: 0.96, alpha: 1)
        case .tinted:
            return CGColor(gray: 0.8, alpha: 1)
        }
    }
}

/// 12 根短棒的相对长度。刻意不规则：等长的 12 根看起来像齿轮，不像声波。
let barLengths: [CGFloat] = [0.30, 0.62, 0.44, 0.86, 0.52, 0.34, 0.72, 0.46, 0.94, 0.58, 0.38, 0.66]

// MARK: - 绘制

func drawIcon(into ctx: CGContext, size: CGFloat, isWatch: Bool, appearance: Appearance) {
    let center = CGPoint(x: size / 2, y: size / 2)
    // 手表的图标会被裁成圆形。短棒外端最大只到半径 447，本来就在内切圆 512 之内，
    // 所以不需要为了避让四角而整体缩小——缩了反而让内容只占圆半径的七成，
    // 在手表网格里显得发空。压到 0.95 是让图形贴近圆边又留一线呼吸。
    let inset: CGFloat = isWatch ? 0.95 : 1.0
    let s = size / 1024 * inset

    // ---- 背景 ----
    ctx.saveGState()
    ctx.setFillColor(appearance.bgOuter)
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

    // 中心略亮的径向填充，避免大面积纯色显得死板；
    // 半径给到 0.75 倍画布，边缘正好压到最深的那档。
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [appearance.bgInner, appearance.bgOuter] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        gradient,
        startCenter: CGPoint(x: center.x, y: center.y + 60 * s),
        startRadius: 0,
        endCenter: center,
        endRadius: size * 0.75,
        options: []
    )
    ctx.restoreGState()

    // ---- 中心光晕 ----
    ctx.saveGState()
    let halo = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            appearance.halo.copy(alpha: appearance == .tinted ? 0.18 : 0.30)!,
            appearance.halo.copy(alpha: 0.0)!
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        halo,
        startCenter: center, startRadius: 0,
        endCenter: center, endRadius: 300 * s,
        options: []
    )
    ctx.restoreGState()

    // ---- 不画外圈细环 ----
    // 曾经画过一圈 alpha 0.09 的细环给构图收边，但在设备上它一定被圆角蒙版
    // 切断：iOS 的方圆形四个对角、watchOS 的整圈，都会把半径 470 的环切出缺口，
    // 留下一条断掉的白发丝。60pt 下看不见，1024 下是瑕疵，所以整圈不要。
    // 构图的收边交给短棒自身的不等长节奏。

    // ---- 声波短棒 ----
    // 外端最大 430 + 圆头半径 17 = 447，离画布边 512 还有 65 的留白。
    // 之前给到 544 直接把四周切平了——图标出界比构图松散严重得多。
    ctx.saveGState()
    ctx.setStrokeColor(appearance.wave)
    ctx.setLineCap(.round)
    ctx.setLineWidth(34 * s)

    let baseRadius: CGFloat = 255 * s
    for (index, factor) in barLengths.enumerated() {
        // 从正上方开始，顺时针均分。十二根对 12 个小时刻度，摆位天然稳。
        let angle = CGFloat(index) / CGFloat(barLengths.count) * 2 * .pi - .pi / 2
        let length = (85 + 95 * factor) * s
        let inner = baseRadius
        let outer = baseRadius + length

        let from = CGPoint(
            x: center.x + cos(angle) * inner,
            y: center.y + sin(angle) * inner
        )
        let to = CGPoint(
            x: center.x + cos(angle) * outer,
            y: center.y + sin(angle) * outer
        )
        ctx.move(to: from)
        ctx.addLine(to: to)
        ctx.strokePath()
    }
    ctx.restoreGState()

    // ---- 中心对勾 ----
    // 三个控制点定形：起笔在左中偏下，折点在下方正中，收笔在右上。
    // 折角刻意做成钝角——锐角在小尺寸下会糊成一团。
    ctx.saveGState()
    ctx.setStrokeColor(appearance.mark)
    ctx.setLineWidth(66 * s)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let checkWidth: CGFloat = 300 * s
    let checkHeight: CGFloat = 195 * s
    let left = CGPoint(
        x: center.x - checkWidth / 2,
        y: center.y + checkHeight * 0.04
    )
    let middle = CGPoint(
        x: center.x - checkWidth * 0.14,
        y: center.y - checkHeight * 0.46
    )
    let right = CGPoint(
        x: center.x + checkWidth / 2,
        y: center.y + checkHeight * 0.36
    )

    ctx.move(to: left)
    ctx.addLine(to: middle)
    ctx.addLine(to: right)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - 输出

func renderIcon(
    size: CGFloat,
    isWatch: Bool,
    appearance: Appearance,
    to url: URL
) throws {
    guard let ctx = CGContext(
        data: nil,
        width: Int(size), height: Int(size),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        // 图标不能带 alpha 通道，App Store 会因此拒收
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

func write(_ text: String, to url: URL) throws {
    try text.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - 装配 Assets.xcassets

/// iOS 用单尺寸 1024（Xcode 14+ 自动裁全套），三档外观各一张。
let iosContents = """
{
  "images" : [
    {
      "filename" : "AppIcon-1024.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "AppIcon-1024-dark.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "tinted"
        }
      ],
      "filename" : "AppIcon-1024-tinted.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""

/// watchOS 同样支持单尺寸，一张 1024 就够。
let watchContents = """
{
  "images" : [
    {
      "filename" : "AppIcon-1024.png",
      "idiom" : "universal",
      "platform" : "watchos",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""

let catalogContents = """
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""

func buildAssetCatalog(at root: URL, contents: String, images: [(String, Appearance)]) throws {
    let catalog = root.appendingPathComponent("Assets.xcassets")
    let set = catalog.appendingPathComponent("AppIcon.appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

    try write(catalogContents, to: catalog.appendingPathComponent("Contents.json"))
    try write(contents, to: set.appendingPathComponent("Contents.json"))

    for (name, appearance) in images {
        try renderIcon(
            size: 1024,
            isWatch: root.lastPathComponent == "Sources",
            appearance: appearance,
            to: set.appendingPathComponent(name)
        )
    }
}

// MARK: - main

let args = CommandLine.arguments
let outDir = args.count > 1
    ? URL(fileURLWithPath: args[1])
    : URL(fileURLWithPath: "./icons")

try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

// 预览图：对外看效果用的母版
try renderIcon(size: 1024, isWatch: false, appearance: .light,
               to: outDir.appendingPathComponent("icon-phone-1024.png"))
try renderIcon(size: 1024, isWatch: true, appearance: .light,
               to: outDir.appendingPathComponent("icon-watch-1024.png"))
try renderIcon(size: 1024, isWatch: false, appearance: .dark,
               to: outDir.appendingPathComponent("icon-phone-1024-dark.png"))
try renderIcon(size: 1024, isWatch: false, appearance: .tinted,
               to: outDir.appendingPathComponent("icon-phone-1024-tinted.png"))

// 小尺寸是验收集：图标真正的考验是 60pt，不是 1024。
for edge in [180, 120, 80, 60] {
    try renderIcon(size: CGFloat(edge) * 2, isWatch: false, appearance: .light,
                   to: outDir.appendingPathComponent("preview-phone-\(edge).png"))
    try renderIcon(size: CGFloat(edge) * 2, isWatch: true, appearance: .light,
                   to: outDir.appendingPathComponent("preview-watch-\(edge).png"))
}

print("✓ 预览图 → \(outDir.path)")

// 第二个参数给了才写工程，避免误改
if args.count > 2 {
    let projectRoot = URL(fileURLWithPath: args[2])
    try buildAssetCatalog(
        at: projectRoot.appendingPathComponent("Phone"),
        contents: iosContents,
        images: [
            ("AppIcon-1024.png", .light),
            ("AppIcon-1024-dark.png", .dark),
            ("AppIcon-1024-tinted.png", .tinted)
        ]
    )
    try buildAssetCatalog(
        at: projectRoot.appendingPathComponent("Sources"),
        contents: watchContents,
        images: [("AppIcon-1024.png", .light)]
    )
    print("✓ Assets.xcassets → Phone/ 与 Sources/")
}
