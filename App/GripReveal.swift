import SwiftUI
import UIKit

/// 胶囊上方的拉条：像系统底部横条那样，一段时间没碰就淡出；手指碰到任意一个胶囊（暂停、收藏、滑动…）就重新出来。
/// 拉条隐身时仍然能拖（只是看不见），碰到拉条所在那一溜也算碰到胶囊。
@MainActor
final class GripReveal: ObservableObject {
    static let shared = GripReveal()
    @Published private(set) var visible = true
    /// 各胶囊在窗口里的位置（含上方拉条那一溜）
    var zones: [String: CGRect] = [:]
    private var hideTask: Task<Void, Never>?
    private weak var window: UIWindow?
    static let idle: Duration = .seconds(3)

    func poke() {
        if !visible { withAnimation(.easeOut(duration: 0.2)) { visible = true } }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.idle)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { self.visible = false }
        }
    }

    /// 在窗口上挂一个只旁听、不拦截的触摸识别器
    func install() {
        poke()
        guard window == nil,
              let w = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        window = w
        let r = TouchSpy { [weak self] p in
            guard let self else { return }
            if self.zones.values.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(p) }) { self.poke() }
        }
        w.addGestureRecognizer(r)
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
