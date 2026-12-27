#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// Mac 上把触控板两指滑动 / 鼠标滚轮翻译成「手机上的拖动」。
/// 手机版所有手势逻辑不动，只多一路输入：began → changed(累计位移) → ended(松手)。
/// 滚动停手 `idle` 秒后算松手（触控板有惯性尾巴，所以以停手为准）。
struct MacScrollInput: UIViewRepresentable {
    var idle: TimeInterval = 0.28
    /// 累计位移（手指向上 = height 为负，和手机拖动同方向）
    var onChange: (CGSize) -> Void
    var onEnd: (CGSize) -> Void
    var onBegin: () -> Void = {}
    /// 起手时鼠标在窗口里的位置
    var onBeginAt: (CGPoint) -> Void = { _ in }

    func makeUIView(context: Context) -> UIView {
        let v = PassView()
        v.isUserInteractionEnabled = true
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.allowedScrollTypesMask = [.continuous, .discrete]
        pan.allowedTouchTypes = []          // 只接滚动，不抢触摸 / 鼠标拖拽
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        v.addGestureRecognizer(pan)
        context.coordinator.view = v
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// 点击穿透（鼠标点击仍交给下面的按钮），滚动事件照常被手势接走
    final class PassView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard bounds.contains(point) else { return nil }
            return event?.type == .touches ? nil : self
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
        var parent: MacScrollInput
        weak var view: UIView?
        private var total = CGSize.zero
        private var active = false
        private var timer: Timer?
        init(_ p: MacScrollInput) { parent = p }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began:
                total = .zero; active = true; parent.onBegin(); parent.onBeginAt(g.location(in: nil))
            case .changed:
                let t = g.translation(in: g.view)
                total = CGSize(width: t.x, height: t.y)
                parent.onChange(total)
                arm()
            case .ended, .cancelled:
                arm()      // 惯性还在滑，等真正停下
            default: break
            }
        }

        private func arm() {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: parent.idle, repeats: false) { [weak self] _ in
                guard let self, self.active else { return }
                self.active = false
                self.parent.onEnd(self.total)
                self.total = .zero
            }
        }
    }
}

/// 音量键在窗口里的位置。胶囊整层都接滚动、盖在音量键上面，所以由胶囊按鼠标位置分流：
/// 指着音量键 = 调音量，其余地方 = 拉面板。
@MainActor
enum MacVolumeKey {
    static var frame: CGRect = .zero
    /// 正按着音量键上下拖：胶囊的上滑手势让开
    static var pressing = false
    /// 往上 = 大声；每 150pt 走满全程
    static func volume(from base: Float, dy: CGFloat) -> Float { max(0, min(1, base - Float(dy) / 150)) }
    static func log(_ s: @autoclosure () -> String) {
        if ProcessInfo.processInfo.environment["YD_MAC_LOG"] == "1" { NSLog("mac-input %@", s()) }
    }
}

extension View {
    /// 给任意视图加「触控板 / 滚轮 = 拖动」输入（只在 Mac 生效）
    func macScroll(idle: TimeInterval = 0.28, begin: @escaping () -> Void = {},
                   beginAt: @escaping (CGPoint) -> Void = { _ in },
                   change: @escaping (CGSize) -> Void, end: @escaping (CGSize) -> Void) -> some View {
        overlay(MacScrollInput(idle: idle, onChange: change, onEnd: end, onBegin: begin, onBeginAt: beginAt))
    }
}
#endif
