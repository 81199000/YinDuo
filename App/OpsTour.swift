import SwiftUI

// 首次进入的操作介绍：逐个圈出胶囊上的控件，说清「怎么操作 + 干什么」，点「下一步」走下一个。
// 各控件用 `.tourTarget(.xxx)` 登记自己在 MusicDock 坐标系里的位置；当前屏幕上没有的那步自动跳过。
// 看完 / 跳过记 `opsTourSeen`；「设置 › 关于音多 › 重看操作介绍」可以再来一遍。

enum TourStop: String, CaseIterable {
    case welcome            // Mac 专用：开头讲「触控板 = 手机上的手指」（无圈，居中说明）
    case grip, cover, pondCover, like, comment, download, scrubber, quality, roller, pager
    case listen             // Mac 专用：听歌模式里的手势（专辑 / 歌词不在首屏，无圈，居中说明）

    /// 没有要圈的控件、直接居中讲的那种步骤
    var isFree: Bool { self == .welcome || self == .listen }

    /// 本平台要走的步骤：Mac 才有 welcome / listen
    static var tourOrder: [TourStop] {
        #if targetEnvironment(macCatalyst)
        return allCases
        #else
        return allCases.filter { !$0.isFree }
        #endif
    }

    var title: String {
        switch self {
        case .welcome: "用触控板操作"
        case .listen: "听歌模式里"
        case .grip: "拉条"
        case .cover: "黑胶封面"
        case .pondCover: "水里的专辑"
        case .like: "收藏"
        case .comment: "评论"
        case .download: "下载"
        case .scrubber: "进度条"
        case .quality: "音质 / 音效"
        case .roller: "滚筒"
        case .pager: "今天卡片"
        }
    }

    /// 每行：手势 → 作用
    var lines: [(String, String)] {
        #if targetEnvironment(macCatalyst)
        return macLines
        #else
        return phoneLines
        #endif
    }

    /// Mac：以触控板为主。「双指滑」= 两根手指贴着触控板滑动（鼠标用户用滚轮，效果一样）
    var macLines: [(String, String)] {
        switch self {
        case .welcome: [("轻点", "单指在触控板上轻点一下 = 手机上的点"),
                        ("按住", "单指按住不动约半秒 = 手机上的长按"),
                        ("双指滑", "两根手指贴着触控板上下 / 左右滑 = 手机上手指拖动，跟手、松手就停"),
                        ("鼠标", "没有触控板：点 = 左键，滑 = 滚轮")]
        case .grip: [("双指上滑", "在右边胶囊的歌名处（除播放键外）轻轻上滑一小下，菜单就拉开：今天 / 搜索 / 歌手 / 我的 / 设置"),
                     ("双指下滑", "菜单里列表滑到顶后再下滑，收回"),
                     ("点空白", "点菜单外面的空白也能收回")]
        case .cover: [("轻点", "进 / 出听歌模式（整屏歌词 + 两边专辑）"), ("按住", "打开专辑卡")]
        case .pondCover: [("轻点", "从水里捞出专辑架，左右双指滑翻专辑，点一张直接换着听"), ("点水别处", "只泛起涟漪")]
        case .like: [("轻点", "收藏 / 取消（各家一起）"), ("按住", "只在某一家收藏")]
        case .comment: [("轻点", "打开评论，默认这首歌所属平台；顶上可切换别家"), ("再点一次", "收回")]
        case .download: [("轻点", "下载正在放的这首（直接存已缓存的那份，不重下）"), ("按住", "打开当前列表：单首下载或勾选批量下载")]
        case .scrubber: [("按住左右拖", "单指按在进度条上左右拖，跳到任意位置"), ("小白点", "副歌起点，点一下跳过去")]
        case .quality: [("轻点", "选音质档位、汽水音效、均衡器")]
        case .roller: [("轻点", "播放 / 暂停"), ("双指上下滑", "切上一首 / 下一首"), ("按住", "菜单：单曲循环 / 随机 / 顺序、加入歌单、去歌手 / 专辑")]
        case .pager: [("双指上下滑", "在左边卡片胶囊上翻卡片（推荐 / 日推 / 榜单 / 歌单）"), ("轻点封面", "放这张卡")]
        case .listen: [("专辑上双指左右滑", "翻专辑；手指一松，专辑就地停下并展开，不会滑过头"),
                       ("歌词上双指上下滑", "擦洗歌词：边滑边看，松手跳到那一句"),
                       ("轻点中间专辑", "播放 / 暂停"),
                       ("轻点封面", "退出听歌模式")]
        }
    }

    var phoneLines: [(String, String)] {
        switch self {
        case .welcome, .listen: []
        case .grip: [("上滑", "拉开面板：今天 / 搜索 / 歌手 / 我的 / 设置"), ("胶囊任意位置上滑", "同样能拉开"), ("下滑 / 点空白", "收回")]
        case .cover: [("点", "进 / 出听歌模式（整屏歌词 + 两边专辑）"), ("长按", "打开专辑卡")]
        case .pondCover: [("点", "从水里捞出专辑架，左右翻、点一张直接换着听"), ("点水别处", "只泛起涟漪")]
        case .like: [("点", "收藏 / 取消（各家一起）"), ("长按", "只在某一家收藏")]
        case .comment: [("点", "打开评论，默认这首歌所属平台；顶上可切换别家"), ("再点一次", "收回")]
        case .download: [("点", "下载正在放的这首（直接存已缓存的那份，不重下）"), ("长按", "打开当前列表：单首下载或勾选批量下载")]
        case .scrubber: [("拖动", "跳到任意位置"), ("小白点", "副歌起点，点一下跳过去")]
        case .quality: [("点", "选音质档位、汽水音效、均衡器")]
        case .roller: [("点", "播放 / 暂停"), ("上下滑", "切上一首 / 下一首"), ("长按", "菜单：单曲循环 / 随机 / 顺序、加入歌单、去歌手 / 专辑")]
        case .pager: [("上下滑", "翻卡片（推荐 / 日推 / 榜单 / 歌单）"), ("点封面", "放这张卡"), ("上滑拉条", "铺开全部卡片")]
        }
    }
}

@MainActor
final class OpsTour: ObservableObject {
    static let shared = OpsTour()
    static let seenKey = "opsTourSeen"
    @Published var frames: [TourStop: CGRect] = [:]
    @Published private(set) var stop: TourStop?
    /// 调试：`YD_TOUR=1` 启动即当作首次（重看引导）
    private init() {
        if ProcessInfo.processInfo.environment["YD_TOUR"] == "1" { UserDefaults.standard.set(false, forKey: Self.seenKey) }
    }
    /// 设置里要求重看：MusicDock 看到变化就收起面板再开始
    @Published var replayToken = 0

    /// 同一个控件翻页 / 重绘时新旧两份会先后出现、消失：按份数记，全没了才删，免得新的刚登记就被旧的抹掉
    private var counts: [TourStop: Int] = [:]
    func attach(_ s: TourStop, _ f: CGRect) { counts[s, default: 0] += 1; frames[s] = f }
    func detach(_ s: TourStop) {
        counts[s, default: 1] -= 1
        if counts[s, default: 0] <= 0 { counts[s] = nil; frames[s] = nil }
    }

    /// 首次：等胶囊上的控件都摆好（当前这首已装上）再开始。
    func startIfFirst() {
        guard !UserDefaults.standard.bool(forKey: Self.seenKey) else { return }
        if ProcessInfo.processInfo.environment["YD_TOUR"] == "0" { return }
        start()
    }

    func start() {
        stop = next(after: nil)
    }

    func advance() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            stop = next(after: stop)
            if stop == nil { UserDefaults.standard.set(true, forKey: Self.seenKey) }
        }
    }

    func skip() {
        withAnimation(.easeOut(duration: 0.25)) { stop = nil }
        UserDefaults.standard.set(true, forKey: Self.seenKey)
    }

    private func next(after s: TourStop?) -> TourStop? {
        let all = TourStop.tourOrder
        let from = s.flatMap { all.firstIndex(of: $0).map { $0 + 1 } } ?? 0
        return all[from...].first { $0.isFree || (frames[$0].map { $0.width > 4 && $0.height > 4 } ?? false) }
    }

    /// 还剩几步（算上当前），给「下一步 / 完成」与进度点用
    var visibleStops: [TourStop] { TourStop.tourOrder.filter { $0.isFree || (frames[$0].map { $0.width > 4 && $0.height > 4 } ?? false) } }
}

extension View {
    /// 登记操作介绍要圈的位置（MusicDock 坐标系）。
    func tourTarget(_ s: TourStop) -> some View {
        background {
            GeometryReader { g in
                let f = g.frame(in: .named(OpsTourOverlay.space))
                Color.clear
                    .onAppear { OpsTour.shared.attach(s, f) }
                    .onChange(of: f) { _, v in OpsTour.shared.frames[s] = v }
                    .onDisappear { OpsTour.shared.detach(s) }
            }
        }
    }
}

struct OpsTourOverlay: View {
    static let space = "opsTour"
    @ObservedObject private var tour = OpsTour.shared

    var body: some View {
        GeometryReader { g in
            if let s = tour.stop, s.isFree || tour.frames[s] != nil {
                let hole: CGRect? = s.isFree ? nil : tour.frames[s]!.insetBy(dx: -8, dy: -6)
                let stops = tour.visibleStops
                let idx = (stops.firstIndex(of: s) ?? 0) + 1
                ZStack(alignment: .topLeading) {
                    // 暗底挖洞：洞里就是要讲的控件
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: g.size))
                        if let hole { p.addRoundedRect(in: hole, cornerSize: CGSize(width: 14, height: 14)) }
                    }
                    .fill(Color.black.opacity(0.62), style: FillStyle(eoFill: true))
                    .contentShape(Rectangle())
                    .onTapGesture { tour.advance() }
                    if let hole {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.cyan, lineWidth: 2)
                            .frame(width: hole.width, height: hole.height)
                            .position(x: hole.midX, y: hole.midY)
                            .allowsHitTesting(false)
                    }
                    if let hole {
                        // 气泡宽 w：中心夹在 [w/2+16, 窗宽-w/2-16]，左右都不出窗口（MusicDock 本身可能比窗口宽）
                        let w = min(330, g.size.width - 32)
                        let cx = min(max(hole.midX, w / 2 + 16), g.size.width - w / 2 - 16)
                        bubble(s, index: idx, total: stops.count, last: idx >= stops.count)
                            .frame(width: w)
                            .position(x: cx,
                                      y: hole.minY > 260 ? hole.minY - 120 : hole.maxY + 120)
                    } else {
                        // 无圈的步骤：气泡居中，字多一点所以放宽
                        bubble(s, index: idx, total: stops.count, last: idx >= stops.count)
                            .frame(width: min(420, g.size.width - 32))
                            .position(x: g.size.width / 2, y: g.size.height / 2)
                    }
                }
                .transition(.opacity)
                .id(s)
            }
        }
        .allowsHitTesting(tour.stop != nil)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: tour.stop)
    }

    private func bubble(_ s: TourStop, index: Int, total: Int, last: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(s.title).font(.system(size: 18, weight: .bold))
                Spacer()
                Text("\(index) / \(total)").font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
            }
            ForEach(Array(s.lines.enumerated()), id: \.offset) { _, l in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(l.0).font(.system(size: 13, weight: .bold)).foregroundStyle(.cyan)
                        .fixedSize()
                    Text(l.1).font(.system(size: 14)).foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("跳过") { OpsTour.shared.skip() }
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                    .accessibilityIdentifier("tourSkip")
                Spacer()
                Button { OpsTour.shared.advance() } label: {
                    Text(last ? "完成" : "下一步").font(.system(size: 15, weight: .bold))
                        .padding(.horizontal, 20).frame(height: 36)
                        .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.5))
                }
                .accessibilityIdentifier("tourNext")
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(16)
        .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .foregroundStyle(.white)
    }
}

/// 设置里点「重看操作介绍」：先让 MusicDock 收起面板，收好后再开讲
@MainActor
enum OpsTourReplay {
    static func request() {
        UserDefaults.standard.set(false, forKey: OpsTour.seenKey)
        OpsTour.shared.replayToken += 1
    }
}
