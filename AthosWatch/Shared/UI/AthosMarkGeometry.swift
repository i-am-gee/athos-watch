import CoreGraphics
import Foundation

/// ATHOS 品牌标记「静山映影 · Athos Reflection」的唯一几何定义。
/// 设计来源：docs/design/athos-logo-redesign-v1.md（Codex 设计提案 V1.0）。
///
/// - 坐标系：100 × 100 逻辑网格，原点左上、X 向右、Y 向下（与 SVG 一致）。
/// - 线形版（产品内标记）：两条开放路径（山脊 `ridge` + 倒影 `reflection`），
///   只画描边；有效视口为 `(0, 20, 100, 60)`，在给定矩形内等比缩放并居中。
/// - 实心版（应用图标）：同一轮廓的闭合填充版，坐标已按设计稿 §4.5 的
///   光学校正（x × 0.80、y × 1.25、中心 (50,50)）展开为 100 × 100 图标网格。
///
/// 路径先以「设计网格指令」保存一次，再由同一批指令分别生成 `CGPath`
/// （SwiftUI / CoreGraphics）与 SVG `d` 字符串（图标基准），任何地方都
/// 不再维护第二套坐标（审查 R01）。
enum AthosMarkGeometry {

    enum Component {
        case ridge
        case reflection
    }

    enum Variant {
        case outline
        case solid
    }

    /// 一条路径指令；数值为设计网格坐标（原点左上、Y 向下）。
    /// quad = (控制点 x, y, 终点 x, y)；cubic = (控制点 1 x, y, 控制点 2 x, y, 终点 x, y)。
    enum PathCommand: Equatable {
        case move(CGFloat, CGFloat)
        case line(CGFloat, CGFloat)
        case quad(CGFloat, CGFloat, CGFloat, CGFloat)
        case cubic(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        case close
    }

    /// 线形版有效视口（设计稿 §4.4）：x 0..100，y 20..80。
    static let outlineViewport = CGRect(x: 0, y: 20, width: 100, height: 60)
    /// 线形版设计稿参考描边宽度（相对 100 宽视口，仅作几何参考）。
    static let outlineReferenceStroke: CGFloat = 6

    // MARK: - 唯一坐标来源（设计稿 §4.2 / §4.3 / §4.5）

    private static let ridgeOutlineCommands: [PathCommand] = [
        .move(5, 46),
        .cubic(11, 46, 17, 39, 23, 36),
        .quad(28, 33, 32, 34),
        .quad(37, 34, 41, 36),
        .cubic(46, 37, 52, 32, 58, 28),
        .quad(61, 26, 64, 26),
        .quad(67, 26, 70, 29),
        .line(88, 43),
        .quad(91, 46, 95, 46),
    ]

    private static let reflectionOutlineCommands: [PathCommand] = [
        .move(17, 64),
        .cubic(25, 64, 34, 69, 43, 71),
        .cubic(49, 73, 54, 74, 58, 74),
        .quad(64, 74, 70, 70),
        .quad(77, 65, 83, 64),
    ]

    private static let ridgeSolidCommands: [PathCommand] = [
        .move(14, 45),
        .cubic(18.8, 45, 23.6, 36.25, 28.4, 32.5),
        .quad(32.4, 28.75, 35.6, 30),
        .quad(39.6, 30, 42.8, 32.5),
        .cubic(46.8, 33.75, 51.6, 27.5, 56.4, 22.5),
        .quad(58.8, 20, 61.2, 20),
        .quad(63.6, 20, 66, 23.75),
        .line(80.4, 41.25),
        .quad(82.8, 45, 86, 45),
        .quad(89, 45, 89, 48),
        .quad(89, 51, 86, 51),
        .line(14, 51),
        .quad(11, 51, 11, 48),
        .quad(11, 45, 14, 45),
        .close,
    ]

    private static let reflectionSolidCommands: [PathCommand] = [
        .move(22, 60),
        .line(78, 60),
        .quad(81, 60, 81, 63),
        .quad(81, 66, 76.4, 67.5),
        .quad(71.6, 68.75, 66, 75),
        .quad(61.2, 80, 56.4, 80),
        .cubic(53.2, 80, 49.2, 78.75, 44.4, 76.25),
        .cubic(37.2, 73.75, 30, 67.5, 23.6, 67.5),
        .quad(19, 66, 19, 63),
        .quad(19, 60, 22, 60),
        .close,
    ]

    /// 指定变体与部件的设计网格指令（SVG 与 `CGPath` 共用）。
    static func commands(_ variant: Variant, _ component: Component) -> [PathCommand] {
        switch (variant, component) {
        case (.outline, .ridge): return ridgeOutlineCommands
        case (.outline, .reflection): return reflectionOutlineCommands
        case (.solid, .ridge): return ridgeSolidCommands
        case (.solid, .reflection): return reflectionSolidCommands
        }
    }

    // MARK: - 统一入口（CGPath）

    /// 线形版（开放路径，供描边）按矩形等比缩放居中。
    static func path(_ component: Component, in rect: CGRect) -> CGPath {
        outlinePath(component, in: rect)
    }

    /// 两条线形路径合并（SwiftUI `Shape` / 图标生成共用）。
    static func outlinePath(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addPath(outlinePath(.ridge, in: rect))
        path.addPath(outlinePath(.reflection, in: rect))
        return path
    }

    /// 实心版（闭合填充）按正方形等比缩放居中。
    static func solidPath(_ component: Component, in rect: CGRect) -> CGPath {
        let scale = min(rect.width, rect.height) / 100
        let originX = rect.midX - 50 * scale
        let originY = rect.midY - 50 * scale

        return makePath(commands(.solid, component)) { x, y in
            CGPoint(x: originX + x * scale, y: originY + y * scale)
        }
    }

    /// 线形版单条开放路径：x/y 为 100 网格坐标，按 100 × 60 视口等比缩放居中。
    private static func outlinePath(_ component: Component, in rect: CGRect) -> CGPath {
        let viewport = outlineViewport
        let scale = min(rect.width / viewport.width, rect.height / viewport.height)
        let centerX = rect.midX
        let centerY = rect.midY

        return makePath(commands(.outline, component)) { x, y in
            CGPoint(
                x: centerX + (x - viewport.midX) * scale,
                y: centerY + (y - viewport.midY) * scale
            )
        }
    }

    private static func makePath(_ commands: [PathCommand], transform: (CGFloat, CGFloat) -> CGPoint) -> CGPath {
        let path = CGMutablePath()
        for command in commands {
            switch command {
            case let .move(x, y):
                path.move(to: transform(x, y))
            case let .line(x, y):
                path.addLine(to: transform(x, y))
            case let .quad(cx, cy, x, y):
                path.addQuadCurve(to: transform(x, y), control: transform(cx, cy))
            case let .cubic(c1x, c1y, c2x, c2y, x, y):
                path.addCurve(to: transform(x, y), control1: transform(c1x, c1y), control2: transform(c2x, c2y))
            case .close:
                path.closeSubpath()
            }
        }
        return path
    }

    // MARK: - SVG 导出（与 CGPath 同指令）

    /// 生成 SVG `<path d="…">` 的 `d` 值。
    static func svgPathData(_ variant: Variant, _ component: Component) -> String {
        commands(variant, component).flatMap { command -> [String] in
            switch command {
            case let .move(x, y):
                return ["M", svgNumber(x), svgNumber(y)]
            case let .line(x, y):
                return ["L", svgNumber(x), svgNumber(y)]
            case let .quad(cx, cy, x, y):
                return ["Q", svgNumber(cx), svgNumber(cy), svgNumber(x), svgNumber(y)]
            case let .cubic(c1x, c1y, c2x, c2y, x, y):
                return ["C", svgNumber(c1x), svgNumber(c1y), svgNumber(c2x), svgNumber(c2y), svgNumber(x), svgNumber(y)]
            case .close:
                return ["Z"]
            }
        }.joined(separator: " ")
    }

    /// 坐标 → SVG 数字（最多 3 位小数，去掉多余的 0）。
    private static func svgNumber(_ value: CGFloat) -> String {
        let rounded = (value * 1000).rounded() / 1000
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        var text = String(format: "%.3f", Double(rounded))
        while text.hasSuffix("0") {
            text.removeLast()
        }
        if text.hasSuffix(".") {
            text.removeLast()
        }
        return text
    }
}
