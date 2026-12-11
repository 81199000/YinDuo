import CodaCore
import SwiftUI

// 黑胶碟与唱臂（从 MusicDock.swift 拆出）

/// 黑胶碟：封面做中心贴标，播放时旋转；右上角唱臂，播放落到碟上，暂停抬开。
struct VinylDisc: View {
    let url: URL?
    let size: CGFloat
    let playing: Bool
    @ObservedObject private var dockPanel = DockPanelState.shared
    /// 一圈秒数（真黑胶 1.8 秒太快，看着晕）。
    private let period: Double = 9

    var body: some View {
        // 转圈交给系统渲染进程（Core Animation）：主线程不用每秒重算 30 次界面
        // 面板展开时黑胶在玻璃里：降到 15 帧转（9 秒一圈，看不出差别）
        SpinHost(playing: playing, period: period, fps: dockPanel.open ? 15 : 30) { disc }
        .frame(width: size, height: size)
        .overlay { Tonearm(size: size).rotationEffect(.degrees(playing ? 17 : -8), anchor: UnitPoint(x: 0.9, y: 0.06)) }
        .animation(.spring(response: 0.7, dampingFraction: 0.75), value: playing)
    }

    private var disc: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(white: 0.16), Color(white: 0.05), Color(white: 0.11), Color(white: 0.03)],
                                         center: .center, startRadius: size * 0.2, endRadius: size * 0.5))
            ForEach(0..<5) { i in
                Circle().stroke(.white.opacity(0.07), lineWidth: 0.5).padding(size * (0.05 + CGFloat(i) * 0.04))
            }
            // 斜向高光，转起来像唱片的反光
            Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.13), .clear, .clear, .white.opacity(0.09), .clear], center: .center))
            CoverThumb(url: url, size: size * 0.58, round: true)
            Circle().fill(.black.opacity(0.85)).frame(width: size * 0.06)
            Circle().stroke(.white.opacity(0.18), lineWidth: 0.8)
        }
    }
}

/// 唱臂：支点在碟的右上角，臂向下伸，末端唱头。
struct Tonearm: View {
    let size: CGFloat
    var body: some View {
        let pivot = CGPoint(x: size * 0.9, y: size * 0.06)
        let len = size * 0.6
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: pivot)
                p.addLine(to: CGPoint(x: pivot.x, y: pivot.y + len * 0.78))
                p.addLine(to: CGPoint(x: pivot.x - len * 0.09, y: pivot.y + len))
            }
            .stroke(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.6)], startPoint: .top, endPoint: .bottom),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(white: 0.85))
                .frame(width: size * 0.07, height: size * 0.13)
                .rotationEffect(.degrees(28))
                .position(x: pivot.x - len * 0.1, y: pivot.y + len)
            Circle().fill(RadialGradient(colors: [Color(white: 0.95), Color(white: 0.45)], center: .topLeading, startRadius: 0, endRadius: size * 0.1))
                .frame(width: size * 0.15, height: size * 0.15)
                .position(pivot)
                .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

/// 把 SwiftUI 内容放进一个 UIView，用 CABasicAnimation 让它转：动画在渲染进程里跑，
/// 暂停时记住当前角度停住，再播从那里接着转。
private struct SpinHost<Content: View>: UIViewRepresentable {
    let playing: Bool
    let period: Double
    var fps: Float = 30
    @ViewBuilder let content: () -> Content

    final class Box: UIView {
        let host: UIHostingController<AnyView>
        var angle: CGFloat = 0
        init(_ v: AnyView) {
            host = UIHostingController(rootView: v)
            super.init(frame: .zero)
            host.view.backgroundColor = .clear
            // 不吃安全区：否则内容被推偏，转起来是绕着别的点转（偏心）
            host.safeAreaRegions = []
            host.view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(host.view)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            host.view.bounds = bounds
            host.view.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        var fps: Float = 30
        func spin(_ on: Bool, period: Double) {
            let l = host.view.layer
            if on {
                guard l.animation(forKey: "spin") == nil else { return }
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = angle
                a.toValue = angle + .pi * 2
                a.duration = period
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                // 限 30 帧：不限的话 ProMotion 会把整屏拉到 120Hz，连带歌词、液态玻璃每秒重合成 120 次
                a.preferredFrameRateRange = CAFrameRateRange(minimum: min(15, fps), maximum: fps, preferred: fps)
                l.add(a, forKey: "spin")
            } else {
                guard l.animation(forKey: "spin") != nil else { return }
                angle = (l.presentation()?.value(forKeyPath: "transform.rotation.z") as? CGFloat) ?? angle
                l.removeAnimation(forKey: "spin")
                l.setValue(angle, forKeyPath: "transform.rotation.z")
            }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            // 回前台 / 重新挂上窗口时系统会把动画摘掉，补回来
            if window != nil, wantSpin { host.view.layer.removeAnimation(forKey: "spin"); spin(true, period: period) }
        }
        var wantSpin = false
        var period: Double = 9
    }

    func makeUIView(context: Context) -> Box {
        let b = Box(AnyView(content()))
        b.backgroundColor = .clear
        return b
    }

    func updateUIView(_ b: Box, context: Context) {
        b.host.rootView = AnyView(content())
        if b.fps != fps {
            b.spin(false, period: period)   // 换帧率：记下当前角度停住，下面再按新帧率接着转
            b.fps = fps
        }
        b.wantSpin = playing
        b.period = period
        b.spin(playing, period: period)
    }
}
