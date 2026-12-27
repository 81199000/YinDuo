import SwiftUI

/// 胶囊随窗口等比缩放（只有 Mac；手机 / iPad 恒为 1）。
/// 胶囊在固定大小的虚拟画布里排版，再整体缩放回窗口：窗口缩小时字和间距一起变小，不会互相挤压。
enum DockScale {
    /// Mac 默认打开的窗口宽度（1024×768）：这时胶囊是原尺寸，之后占窗口宽度的比例不变
    static let baseWidth: CGFloat = 1024
    /// 窗口拉得很扁时按高度兜底，虚拟画布至少留这么高，展开面板才放得下
    static let minCanvasHeight: CGFloat = 560

    static func factor(_ size: CGSize) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        guard size.width > 0, size.height > 0 else { return 1 }
        return max(0.4, min(size.width / baseWidth, size.height / minCanvasHeight))
        #else
        return 1
        #endif
    }
}

extension CGRect {
    func multiplied(by k: CGFloat) -> CGRect { CGRect(x: minX * k, y: minY * k, width: width * k, height: height * k) }
    func divided(by k: CGFloat) -> CGRect { CGRect(x: minX / k, y: minY / k, width: width / k, height: height / k) }
}

extension View {
    /// 按 `size / k` 排版，再放大 k 倍铺满 `size`。
    func dockScaled(_ k: CGFloat, size: CGSize) -> some View { modifier(DockScaled(k: k, size: size)) }
}

private struct DockScaled: ViewModifier {
    let k: CGFloat
    let size: CGSize
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .environment(\.displayScale, displayScale * max(1, k))   // 放大时按更高分辨率画字，不糊
            .frame(width: size.width / k, height: size.height / k)
            .scaleEffect(k, anchor: .topLeading)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        #else
        content.frame(width: size.width, height: size.height)
        #endif
    }
}
