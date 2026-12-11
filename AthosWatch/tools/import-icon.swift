import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 把一张「展示用」的图标图（白底 + 自带圆角的方块）转成能直接装机的 App 图标。
///
/// 为什么不能直接用：App Store 与 actool 要的是**不带透明、不带圆角、四角填满**的
/// 1024 方图，圆角由系统自己裁。而设计稿通常是白底加圆角方块的展示图，
/// 直接塞进 Assets 会有两道毛病：系统裁完后四角露白，且圆角边缘多一圈毛边。
///
/// 做法：找出圆角方块的外接矩形 → 采样底色 → 铺满 1024 → 用 even-odd
/// 把「外框减圆角矩形」的区域重新填底色。圆角半径从原图顶部那一行直接量，
/// 不靠目测，避免错位留下白边。
///
/// 用法：
///   swift tools/import-icon.swift <源图.png> <输出目录> [工程根目录]

enum Appearance: String {
    case light, dark, tinted
}

struct Canvas {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        self.pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    func color(at x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }

    var image: CGImage? {
        var copy = pixels
        return copy.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
    }
}

func load(_ url: URL) -> Canvas? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    var canvas = Canvas(width: image.width, height: image.height)
    canvas.pixels.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(
            data: raw.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return canvas
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else { throw NSError(domain: "icon", code: 1) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "icon", code: 2) }
}

// MARK: - 量出圆角方块

struct Plate {
    let rect: CGRect      // 在原图里的外接矩形
    let cornerRadius: CGFloat
    let background: (Int, Int, Int)
}

func detect(_ canvas: Canvas) -> Plate {
    // 白底判定：三通道都过 240。设计稿的底几乎是纯白，阈值给宽一点也能挡住抗锯齿边。
    func isBackdrop(_ c: (Int, Int, Int)) -> Bool { c.0 > 240 && c.1 > 240 && c.2 > 240 }

    var top = 0
    var bottom = canvas.height - 1
    var left = 0
    var right = canvas.width - 1

    outer: for y in 0..<canvas.height {
        for x in 0..<canvas.width where !isBackdrop(canvas.color(at: x, y)) {
            top = y
            break outer
        }
    }
    outer: for y in stride(from: canvas.height - 1, through: 0, by: -1) {
        for x in 0..<canvas.width where !isBackdrop(canvas.color(at: x, y)) {
            bottom = y
            break outer
        }
    }
    outer: for x in 0..<canvas.width {
        for y in 0..<canvas.height where !isBackdrop(canvas.color(at: x, y)) {
            left = x
            break outer
        }
    }
    outer: for x in stride(from: canvas.width - 1, through: 0, by: -1) {
        for y in 0..<canvas.height where !isBackdrop(canvas.color(at: x, y)) {
            right = x
            break outer
        }
    }

    // 顶部那一行非白像素的起点就是 left + 圆角半径，半径由此直接量出
    var cornerInset = 0
    for x in left..<right {
        if !isBackdrop(canvas.color(at: x, top)) { cornerInset = x - left; break }
    }

    // 底色采样：顶部中间偏内一点，这里一定落在方块底色上而不是图形里
    var sum = (0, 0, 0)
    var count = 0
    let sampleY = top + max(3, (bottom - top) / 60)
    for x in stride(from: left + (right - left) / 3, to: left + (right - left) * 2 / 3, by: 3) {
        let c = canvas.color(at: x, sampleY)
        if !isBackdrop(c) { sum = (sum.0 + c.0, sum.1 + c.1, sum.2 + c.2); count += 1 }
    }
    let bg = count > 0 ? (sum.0 / count, sum.1 / count, sum.2 / count) : (10, 14, 40)

    return Plate(
        rect: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1),
        cornerRadius: CGFloat(max(cornerInset, 1)),
        background: bg
    )
}

// MARK: - 重绘成 1024

func render(source: CGImage, plate: Plate, size: CGFloat, appearance: Appearance, gray: Bool) -> CGImage? {
    guard let ctx = CGContext(
        data: nil, width: Int(size), height: Int(size),
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue   // 图标不能带 alpha
    ) else { return nil }

    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    let full = CGRect(x: 0, y: 0, width: size, height: size)
    let bg = CGColor(red: CGFloat(plate.background.0) / 255,
                     green: CGFloat(plate.background.1) / 255,
                     blue: CGFloat(plate.background.2) / 255, alpha: 1)

    // 1. 先铺底色，避免任何一条缝透出来
    ctx.setFillColor(bg)
    ctx.fill(full)

    // 2. 先裁到方块外接矩形再拉伸。直接整幅 draw 会把原图的白边一起拉进来，
    //    结果就是套一圈白框——这是第一版的错。
    // 内缩 2px：bounding box 的第一行/第一列正好压在圆角的抗锯齿带上，
    // 那一行是浅色，拉伸到顶部就会变成一条 1px 的浅线（120px 下看得见）。
    let cropRect = plate.rect.insetBy(dx: 2, dy: 2)
    guard let plateImage = source.cropping(to: cropRect) else { return nil }
    ctx.draw(plateImage, in: full)

    // 3. 把「外框减圆角矩形」重新填底色——这一步是重点：
    //    原图四角是白，不盖住的话系统裁完会留一圈白边。
    //    半径取原图量出的 0.253 再乘 1.06。等于 0.258 时白弧刚好露一圈——
    //    原图圆角本身有一条从白到深蓝的抗锯齿带，必须盖过它一档才能压干净。
    //    多盖的那点区域本来就在系统裁切线外侧，装机后看不见。
    let radius = plate.cornerRadius / plate.rect.width * size * 1.06
    let outer = CGMutablePath()
    outer.addRect(full)
    outer.addPath(CGPath(roundedRect: full, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(bg)
    ctx.addPath(outer)
    ctx.fillPath(using: .evenOdd)

    guard let composed = ctx.makeImage() else { return nil }
    let scrubbed = scrubCorners(composed, radius: size * 0.2237, background: plate.background) ?? composed
    if gray { return grayscale(scrubbed) }
    return scrubbed
}

/// 着色版必须是灰度图，系统会拿明度乘用户选的色相。
/// 顺便做一次轻微的 gamma 提亮，让深底不至于在中灰档塌成一片。
func grayscale(_ image: CGImage) -> CGImage? {
    let w = image.width
    let h = image.height
    var src = Canvas(width: w, height: h)
    src.pixels.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(
            data: raw.baseAddress, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }

    var out = Canvas(width: w, height: h)
    for i in stride(from: 0, to: min(src.pixels.count, out.pixels.count), by: 4) {
        let r = Double(src.pixels[i]) / 255
        let g = Double(src.pixels[i + 1]) / 255
        let b = Double(src.pixels[i + 2]) / 255
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let lifted = pow(min(max(luma, 0), 1), 0.82)
        let v = UInt8(min(max(lifted * 255, 0), 255))
        out.pixels[i] = v
        out.pixels[i + 1] = v
        out.pixels[i + 2] = v
        out.pixels[i + 3] = 255
    }
    return out.image
}

/// 把圆角遮罩之外残留的白色逐像素擦成底色。
///
/// 几何覆盖只能盖住"整块区域"，盖不住原图圆角那条 1px 的抗锯齿过渡带——
/// 它一半在遮罩内、一半在外，填色填不干净，最后一定在边缘留一圈极细的白线。
/// 这里按"到圆角矩形的距离"精确判断，只擦掉遮罩外的白像素，不碰图形本身。
func scrubCorners(_ image: CGImage, radius: CGFloat, background: (Int, Int, Int)) -> CGImage? {
    let w = image.width
    let h = image.height
    var canvas = Canvas(width: w, height: h)
    canvas.pixels.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(
            data: raw.baseAddress, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }

    let r = Double(radius)
    let maxX = Double(w) - r
    let maxY = Double(h) - r
    for y in 0..<h {
        for x in 0..<w {
            let cx = min(max(Double(x), r), maxX)
            let cy = min(max(Double(y), r), maxY)
            let dx = Double(x) - cx
            let dy = Double(y) - cy
            guard dx * dx + dy * dy > r * r else { continue }

            let i = (y * w + x) * 4
            // 只擦白，别误伤深色图形
            if canvas.pixels[i] > 190 && canvas.pixels[i + 1] > 190 && canvas.pixels[i + 2] > 190 {
                canvas.pixels[i] = UInt8(background.0)
                canvas.pixels[i + 1] = UInt8(background.1)
                canvas.pixels[i + 2] = UInt8(background.2)
                canvas.pixels[i + 3] = 255
            }
        }
    }
    return canvas.image
}

// MARK: - main

let args = CommandLine.arguments
guard args.count > 2 else {
    print("用法: swift tools/import-icon.swift <源图> <输出目录> [工程根目录]")
    exit(1)
}

let sourceURL = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

guard let origin = load(sourceURL),
      let sourceImage = origin.image else {
    print("读不了源图：\(sourceURL.path)")
    exit(1)
}

let plate = detect(origin)
print("方块：\(Int(plate.rect.width))×\(Int(plate.rect.height))  圆角 \(Int(plate.cornerRadius))  底色 \(plate.background)")

let light = render(source: sourceImage, plate: plate, size: 1024, appearance: .light, gray: false)
let dark = render(source: sourceImage, plate: plate, size: 1024, appearance: .dark, gray: false)
let tinted = render(source: sourceImage, plate: plate, size: 1024, appearance: .tinted, gray: true)
let watch = render(source: sourceImage, plate: plate, size: 1024, appearance: .light, gray: false)

try? writePNG(light!, to: outDir.appendingPathComponent("imported-phone-1024.png"))
try? writePNG(dark ?? light!, to: outDir.appendingPathComponent("imported-phone-1024-dark.png"))
try? writePNG(tinted ?? light!, to: outDir.appendingPathComponent("imported-phone-1024-tinted.png"))
try? writePNG(watch ?? light!, to: outDir.appendingPathComponent("imported-watch-1024.png"))

// 小尺寸验收：60pt 会不会糊是这张图唯一的真实风险（"AI"两个字注定会糊）
for edge in [180, 120, 60] {
    if let small = render(source: sourceImage, plate: plate, size: CGFloat(edge), appearance: .light, gray: false) {
        try? writePNG(small, to: outDir.appendingPathComponent("imported-preview-\(edge).png"))
    }
}

print("✓ 输出 → \(outDir.path)")

// 第三个参数给了工程根目录才写 Assets
if args.count > 3 {
    let root = URL(fileURLWithPath: args[3])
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
    { "info" : { "author" : "xcode", "version" : 1 } }
    """

    let targets: [(String, String, [String])] = [
        ("Phone", iosContents, ["AppIcon-1024.png", "AppIcon-1024-dark.png", "AppIcon-1024-tinted.png"]),
        ("Sources", watchContents, ["AppIcon-1024.png"])
    ]
    let rendered = [light!, dark ?? light!, tinted ?? light!]

    for (folder, contents, names) in targets {
        let catalog = root.appendingPathComponent(folder).appendingPathComponent("Assets.xcassets")
        let set = catalog.appendingPathComponent("AppIcon.appiconset")
        try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try? catalogContents.write(to: catalog.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
        try? contents.write(to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
        for (index, name) in names.enumerated() {
            try? writePNG(rendered[index], to: set.appendingPathComponent(name))
        }
    }
    print("✓ 已写入 Phone/ 与 Sources/ 的 Assets.xcassets")
}
