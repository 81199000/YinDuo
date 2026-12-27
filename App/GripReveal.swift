import SwiftUI
import UIKit

/// 胶囊上方的拉条：像系统底部横条那样，一段时间没碰就淡出；手指碰到任意一个胶囊（暂停、收藏、滑动…）就重新出来。
/// 拉条隐身时仍然能拖（只是看不见），碰到拉条所在那一溜也算碰到胶囊。
@MainActor
final class GripReveal: NSObject, ObservableObject {
    static let shared = GripReveal()
    @Published private(set) var visible = true
    /// 各胶囊在窗口里的位置（含上方拉条那一溜）
    var zones: [String: CGRect] = [:]
    private var hideTask: Task<Void, Never>?
    private weak var window: UIWindow?
    static let idle: Duration = .seconds(3)

    /// Mac：鼠标正指着胶囊，拉条一直亮着，移开后再照常淡出
    private var hovering = false
    private func hover(_ inside: Bool) {
        guard inside != hovering else { return }
        hovering = inside
        poke()
    }

    func poke() {
        if !visible { withAnimation(.easeOut(duration: 0.2)) { visible = true } }
        hideTask?.cancel()
        guard !hovering else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.idle)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { self.visible = false }
        }
    }

    private func inZone(_ p: CGPoint) -> Bool { zones.values.contains { $0.insetBy(dx: -4, dy: -4).contains(p) } }

    #if targetEnvironment(macCatalyst)
    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        let on = g.state == .began || g.state == .changed
        let inside = on && inZone(g.location(in: g.view))
        if inside != hovering { MacVolumeKey.log("hover \(inside)") }
        hover(inside)
    }
    #endif

    /// 在窗口上挂一个只旁听、不拦截的触摸识别器
    func install() {
        poke()
        guard window == nil,
              let w = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        window = w
        let r = TouchSpy { [weak self] p in
            guard let self else { return }
            if self.inZone(p) { self.poke() }
        }
        w.addGestureRecognizer(r)
        #if targetEnvironment(macCatalyst)
        let h = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        h.cancelsTouchesInView = false
        w.addGestureRecognizer(h)
        // 自测：YD_HOVER_TEST=1 当作鼠标一直指着胶囊，并记下各判定范围
        if ProcessInfo.processInfo.environment["YD_HOVER_TEST"] == "1" {
            hover(true)
            Task {
                try? await Task.sleep(for: .seconds(10))
                MacVolumeKey.log("selftest visible=\(visible) volumeKey=\(MacVolumeKey.frame) zones=\(zones) window=\(w.bounds)")
            }
        }
        #endif
    }
}

private final class TouchSpy: UIGestureRecognizer, UIGestureRecognizerDelegate {
    let onTouch: (CGPoint) -> Void
    init(_ onTouch: @escaping (CGPoint) -> Void) {
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first, let v = view { onTouch(t.location(in: v)) }
        state = .failed
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
}

extension View {
    /// 登记一个胶囊的触碰区（往上多算 `top`，盖住拉条那一溜）
    func gripZone(_ id: String, top: CGFloat = 34) -> some View {
        background {
            GeometryReader { g in
                let f = g.frame(in: .global)
                let r = CGRect(x: f.minX, y: f.minY - top, width: f.width, height: f.height + top)
                Color.clear
                    .onAppear { GripReveal.shared.zones[id] = r }
                    .onChange(of: r) { _, v in GripReveal.shared.zones[id] = v }
                    .onDisappear { GripReveal.shared.zones[id] = nil }
            }
        }
    }
}
