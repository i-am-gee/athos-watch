import SwiftUI

/// Athos 的线形标记：一笔写成的「N」接一个环。
/// 手表待机 / 录音页用紫蓝发光描边，手机设置页的品牌卡里用白色细描边。
/// 只画路径，颜色、线宽、发光都交给使用处。
struct AthosMark: Shape {

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // 左竖笔：从下方往上，到顶后圆角右拐成斜线，斜着落向环的左下缺口
        path.move(to: point(0.10, 0.88))
        path.addLine(to: point(0.10, 0.24))
        path.addQuadCurve(to: point(0.205, 0.16), control: point(0.10, 0.05))
        path.addLine(to: point(0.43, 0.80))

        // 环：圆心在 (0.72w, 0.48h)，从缺口处绕一整圈少一段。
        // 用采样折线画弧，避免 SwiftUI 翻转坐标系下 clockwise 参数的反直觉行为。
        let radius = min(w * 0.265, h * 0.46)
        let center = point(0.72, 0.47)
        let startDegrees = 148.0
        let sweepDegrees = 318.0
        var angle = startDegrees
        var first = true
        while angle <= startDegrees + sweepDegrees {
            let rad = CGFloat(angle * .pi / 180)
            let p = CGPoint(x: center.x + radius * cos(rad), y: center.y + radius * sin(rad))
            if first {
                path.move(to: p)
                first = false
            } else {
                path.addLine(to: p)
            }
            angle += 3
        }

        return path
    }
}
