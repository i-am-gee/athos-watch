import SwiftUI

/// ATHOS 品牌标记「静山映影 · Athos Reflection」：
/// 上方非对称山脊 + 下方更短、更浅的倒影，两条独立开放路径。
/// 几何唯一定义在 `AthosMarkGeometry`，颜色、线宽、光晕、呼吸交给使用处。
struct AthosMark: Shape {

    func path(in rect: CGRect) -> Path {
        Path(AthosMarkGeometry.outlinePath(in: rect))
    }
}
