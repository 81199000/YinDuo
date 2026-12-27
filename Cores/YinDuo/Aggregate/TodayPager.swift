import CodaCore
import SwiftUI

/// 超宽屏底部左侧的「今天」翻页条：一次一张卡（融合推荐 / 融合日推 / 热歌合榜 / 各听歌模式 / 推荐歌单），
/// 上下滑翻卡（只翻不放）；点封面 = 拉开 / 收回全部卡片，拉开后点哪张放哪张；
/// 点横排里某首 = 从那首放起，点卡片别处不动。正在放的那张横排是队列接下来几首。
struct TodayPager: View {
    @ObservedObject var player: SongPlayer
    let height: CGFloat
    let radius: CGFloat
    /// 收起时的宽度（左边那一截）和拉开后的宽度（整条）
    let narrowW: CGFloat
    let fullW: CGFloat
    /// 拉开后最高多高（跟右边面板展开一样高）
    let maxOpenH: CGFloat
    /// 拉开进度 0 = 胶囊，1 = 整条拉宽拉高、里面铺全部卡片。外面据此把右边播放胶囊淡掉
    @Binding var openP: CGFloat
    /// 没登录任何平台时那张提示卡：点开面板去登录
    var onOpen: () -> Void = {}
    @ObservedObject private var today = YDAggToday.shared
    @ObservedObject private var explore = YDAggExplore.shared
    @ObservedObject private var modes = YDListeningModes.shared
    @ObservedObject private var preview = TodayPreview.shared
    /// 停在哪张：记卡的 id，不记第几张——数据陆续到、「正在播放」卡插到最前时不会跳到别的卡
    @State private var curID: String?
    @State private var drag: CGFloat = 0
    @State private var busy: String?
    /// 拉手拖动开始时的进度（拖动中途跟手）
    @State private var dragBase: CGFloat?
    private let pad: CGFloat = 8

    struct Item: Identifiable {
        let id: String
        let title: String
        let caption: String
        let cover: URL?
        let icon: String
        let tint: Color
        /// 播放时队列名（用来判断「正在放这张」）
        let source: String
        /// 卡里现成的歌（日推/热歌合榜有；推荐流、歌单要点开才拉）
        var songs: [YDSong] = []
        /// 推荐歌单卡对应的歌单（长按能收藏）
        var list: YDAggList? = nil
        let play: @MainActor () async -> Void
    }

    private var items: [Item] {
        var r: [Item] = []
        let fusion = YDQishui.defaultScene
        // 融合推荐、听歌模式是汽水推荐流，汽水没登录就不放这两类卡；日推/热歌/歌单走已登录的任意平台
        let qishui = YDAggCore.shared.isActive("qishui")
        if qishui {
            let pre = preview.songs["fusion"] ?? []
            r.append(Item(id: "fusion", title: "融合推荐", caption: "汽水连续推歌", cover: pre.first?.coverURL,
                          icon: "sparkles", tint: .teal, source: fusion.title, songs: pre) { [player] in player.playFeed(fusion) })
        }
        if !today.mergedDaily.isEmpty {
            let songs = today.mergedDaily
            r.append(Item(id: "daily", title: "融合日推", caption: "\(songs.count) 首 · 各家每日推荐", cover: songs.first?.coverURL,
                          icon: "sun.max.fill", tint: .orange, source: "融合日推", songs: songs) { [player] in player.playList(songs, start: 0, name: "融合日推") })
        }
        if !explore.hot.isEmpty {
            let songs = explore.hot.map(\.song)
            r.append(Item(id: "hot", title: AggHotCard.name, caption: "去重后 \(songs.count) 首", cover: songs.first?.coverURL,
                          icon: "flame.fill", tint: .red, source: AggHotCard.name, songs: songs) { [player] in player.playList(songs, start: 0, name: AggHotCard.name) })
        }
        for m in modes.modes.prefix(8) where qishui && m.id != fusion.id {
            let pre = preview.songs["mode-\(m.id)"] ?? []
            r.append(Item(id: "mode-\(m.id)", title: m.title, caption: "听歌模式", cover: pre.first?.coverURL,
                          icon: "waveform", tint: .mint, source: m.title, songs: pre) { [player] in player.playFeed(m) })
        }
        for l in today.fusionPlaylists.prefix(10) {
            let pre = preview.songs["list-\(l.id)"] ?? []
            r.append(Item(id: "list-\(l.id)", title: l.name, caption: l.caption ?? "推荐歌单", cover: pre.first?.coverURL ?? l.coverURL,
                          icon: "square.stack.fill", tint: .indigo, source: l.name, songs: pre, list: l) { [player, today] in
                let songs = pre.isEmpty ? ((try? await today.songs(of: l)) ?? []) : pre
                if !songs.isEmpty { player.playList(songs, start: 0, name: l.name) }
            })
        }
        // 正在放的东西不在今天这几张里（上次听的 / 搜索 / 别的歌单）：最前面补一张「正在播放」
        if player.hasQueue, !r.contains(where: isCurrent) {
            let name = player.sourceName.isEmpty ? "正在播放" : player.sourceName
            r.insert(Item(id: "now", title: name, caption: "正在播放", cover: player.current?.coverURL,
                          icon: "music.note", tint: .pink, source: player.sourceName) { }, at: 0)
        }
        if r.isEmpty {
            r.append(Item(id: "login", title: "登录音乐平台", caption: "登录汽水 / QQ / 网易云 / 酷狗任一家，这里就有今天的推荐",
                          cover: nil, icon: "person.crop.circle.badge.plus", tint: .teal, source: "\u{0}") { [onOpen] in onOpen() })
        }
        return r
    }

    var body: some View {
        let list = items
        let i = position(in: list)
        let p = openP
        let openH = openHeight(list.count)
        let h = height + (openH - height) * p
        VStack(spacing: 0) {
            if p > 0.01 {
                grid(list, at: i)
                    .frame(height: max(0, h - height))
                    .opacity(Double(min(1, p * 1.6)))
                    .clipped()
            }
            strip(list, at: i)
        }
        .frame(width: narrowW + (fullW - narrowW) * p, height: h, alignment: .bottom)
        .clipShape(DockShape(radius: radius))
        .liquidGlass(DockShape(radius: radius))
        // 拉手挂在最后：整条上沿都能拉（一半伸出胶囊上沿），压在卡片点击之上，不会点成播放
        .overlay(alignment: .top) { grip(openH) }
        .task {
            await today.load(force: false); await explore.loadHot(); await modes.load()
            await preview.warm(modes: Array(modes.modes.prefix(8)), lists: Array(today.fusionPlaylists.prefix(10)))
        }
        .accessibilityIdentifier("todayPager")
    }

    /// 底下那一条：一次一张卡，上下滑翻卡
    private func strip(_ list: [Item], at i: Int) -> some View {
        ZStack {
            ForEach(Array(list.enumerated()), id: \.element.id) { k, item in
                if abs(k - i) <= 1 {
                    row(item)
                        .offset(y: CGFloat(k - i) * height + drag)
                        .opacity(k == i ? 1 : 0.6)
                }
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
        .overlay(alignment: .trailing) { counter(list.count, at: i).padding(.trailing, min(radius, height / 2) * 0.35 + 4) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 8)
            .onChanged { v in stripDrag(v.translation.height, list: list, at: i) }
            .onEnded { v in stripEnd(v.predictedEndTranslation.height, list: list, at: i) })
        #if targetEnvironment(macCatalyst)
        // Mac：触控板两指 / 鼠标滚轮上下滑 = 手机上手指上下滑，同样跟手 + 松手翻卡
        .macScroll(change: { t in stripDrag(t.height, list: list, at: i) },
                   end: { t in stripEnd(t.height * 1.6, list: list, at: i) })
        #endif
    }

    private func stripDrag(_ y: CGFloat, list: [Item], at i: Int) {
        let atEdge = (y > 0 && i == 0) || (y < 0 && i >= list.count - 1)
        drag = atEdge ? y * 0.25 : max(-height, min(height, y))
    }

    private func stripEnd(_ y: CGFloat, list: [Item], at i: Int) {
        var next = i
        if y < -height * 0.4 { next = min(list.count - 1, i + 1) }
        if y > height * 0.4 { next = max(0, i - 1) }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) { curID = list[next].id; drag = 0 }
    }

    /// 当前停的那张在列表里的位置；没选过 / 那张没了 → 正在放的那张，再没有就第一张
    private func position(in list: [Item]) -> Int {
        if let id = curID, let k = list.firstIndex(where: { $0.id == id }) { return k }
        return list.firstIndex(where: isCurrent) ?? 0
    }

    private var columns: Int { max(2, Int(fullW / 300)) }

    /// 拉开后的高度：放得下全部卡片就到那么高，放不下到 maxOpenH 为止（里面再滚）
    private func openHeight(_ count: Int) -> CGFloat {
        let rows = CGFloat((count + columns - 1) / columns)
        return min(maxOpenH, height + 52 + rows * 64 + 12)
    }

    private func isCurrent(_ item: Item) -> Bool {
        guard player.hasQueue else { return false }
        if item.id == "now" { return true }
        if let scene = player.feedScene { return item.id == "fusion" ? scene.id == YDQishui.defaultScene.id : item.id == "mode-\(scene.id)" }
        return player.sourceName == item.source
    }

    /// 一张卡：左封面 + 标题/状态，右边横排这张卡里的几首歌（正在放的那张 = 队列里接下来几首）。
    /// 点封面 = 拉开 / 收回全部卡片，点某首歌 = 从这首放起，点别处不动。
    private func row(_ item: Item) -> some View {
        let current = isCurrent(item)
        let side = height - pad * 2
        let peek = upcoming(item, current: current)
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: side / 2, style: .continuous).fill(item.tint.opacity(0.25))
                if let u = current ? (player.current?.coverURL ?? item.cover) : item.cover {
                    CoverThumb(url: u, size: side, round: true)
                } else {
                    Image(systemName: item.icon).font(.system(size: 24, weight: .bold)).foregroundStyle(item.tint)
                }
                if busy == item.id {
                    Circle().fill(.black.opacity(0.4)); ProgressView().tint(.white)
                }
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
            // 封面 = 左胶囊菜单开关：收着就拉开全部卡片，开着就收回
            .onTapGesture { item.id == "login" ? onOpen() : setOpen(openP < 0.5) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: item.icon).font(.system(size: 11, weight: .bold)).foregroundStyle(item.tint)
                    Text(item.title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                }
                HStack(spacing: 5) {
                    if current { PlayingBars(on: player.isPlaying).frame(width: 12, height: 10) }
                    Text(current ? (player.current.map { "\($0.title) · \($0.artist)" } ?? "正在播放") : item.caption)
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(current ? 0.9 : 0.6)).lineLimit(1)
                }
            }
            // 有横排歌就限宽让给歌；没有（听歌模式 / 歌单要点开才拉）就整行给标题，不截断
            .frame(minWidth: 120, maxWidth: peek.isEmpty ? .infinity : 220, alignment: .leading)
            if !peek.isEmpty {
                Rectangle().fill(.white.opacity(0.15)).frame(width: 1, height: side * 0.6)
                GeometryReader { g in
                HStack(spacing: 10) {
                    Text(current ? "接下来" : "歌单里").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                        .fixedSize()
                    // 放得下几首放几首，每首歌名至少露 6~7 个字，不挤成「别…」
                    ForEach(peek.prefix(max(1, Int((g.size.width - 40) / 166))), id: \.offset) { n, s in
                        Button { pick(item, song: s, at: n, current: current) } label: {
                            HStack(spacing: 7) {
                                CoverThumb(url: s.coverURL, size: 36, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    Text(s.artist).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                                }
                                .frame(width: 113, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { cardMenu(item) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .clipped()
            }
        }
        .padding(.leading, pad)
        .padding(.trailing, tail)
        .frame(height: height)
        .contentShape(Rectangle())
        // 点卡片别处不放歌（滑卡时手停一下不会误换歌）；只有登录卡点哪都去登录
        .onTapGesture { if item.id == "login" { onOpen() } }
        .foregroundStyle(.white)
    }

    /// 横排要露的几首：正在放的那张 = 队列接下来；有现成歌的卡 = 前几首。
    private func upcoming(_ item: Item, current: Bool) -> [(offset: Int, element: YDSong)] {
        if current {
            let q = player.queue.map(\.yd), i = player.index
            guard i + 1 < q.count else { return [] }
            return Array(q[(i + 1)...].prefix(5).enumerated()).map { (i + 1 + $0.offset, $0.element) }
        }
        return Array(item.songs.prefix(5).enumerated()).map { ($0.offset, $0.element) }
    }

    private func pick(_ item: Item, song: YDSong, at n: Int, current: Bool) {
        if current { player.jump(to: n); return }
        // 推荐流卡（融合推荐 / 听歌模式）横排只是预览：点哪首都起这条流，流才能一直往下推
        if item.id == "fusion" || item.id.hasPrefix("mode-") { tap(item); return }
        player.playList(item.songs, start: n, name: item.source)
    }

    /// 右端留给「第几张」计数的宽度
    private let tail: CGFloat = 56

    /// 右端「3/24」：只是个位置提示，翻到哪都跟着走
    private func counter(_ count: Int, at i: Int) -> some View {
        Text("\(i + 1)/\(count)")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.5))
            .opacity(count > 1 ? 1 : 0)
            .allowsHitTesting(false)
    }

    /// 竖着拖 = 拉高 / 压回（拉条和整张卡都挂这个；横着拖留给翻卡）
    private func openDrag(_ span: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(OpsTourOverlay.space))
            .onChanged { v in
                guard dragBase != nil || abs(v.translation.height) > abs(v.translation.width) else { return }
                let base = dragBase ?? openP
                if dragBase == nil { dragBase = base }
                openP = max(0, min(1, base - v.translation.height / span))
            }
            .onEnded { v in
                guard let base = dragBase else { return }
                dragBase = nil
                let projected = base - v.predictedEndTranslation.height / span
                setOpen(projected > 0.5)
            }
    }

    /// 上沿拉手：整条宽都能拉（大半截伸到胶囊外面），往上拉 = 整个胶囊拉宽拉高，往下压回去；点一下开 / 关
    private func grip(_ openH: CGFloat) -> some View {
        let span = max(1, openH - height)
        // 24pt 高，往上挪 16：只盖到胶囊里 8pt（= 封面上沿），点卡片不会点成拉手
        return Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .overlay { GlassGrip().opacity(openP > 0.5 ? 0 : 1) }
            .contentShape(Rectangle())
            #if targetEnvironment(macCatalyst)
            // Mac：点一下拉条、或指着它往上滑，都拉开（开着时反过来收回）
            .onTapGesture { setOpen(openP < 0.5) }
            .macScroll(begin: { dragBase = openP }, change: { t in
                openP = max(0, min(1, (dragBase ?? openP) - t.height / span))
            }, end: { t in
                let base = dragBase ?? openP
                dragBase = nil
                setOpen(abs(t.height) > 24 ? t.height < 0 : base > 0.5)
            })
            #endif
            // 跟右边胶囊一致：液态玻璃拉条贴在胶囊上方
            .offset(y: -20)
            .gesture(openDrag(span))
            .accessibilityLabel(openP > 0.5 ? "收起全部卡片" : "展开全部卡片")
    }

    /// 卡片长按：歌单卡能收藏到对应平台；其他卡只给「播放」
    @ViewBuilder private func cardMenu(_ item: Item) -> some View {
        Button { curID = item.id; setOpen(false); tap(item) } label: { Label("播放这张", systemImage: "play.fill") }
        if let l = item.list {
            Button {
                Task {
                    do { try await today.subscribe(l, true); SongMenuCenter.shared.say("已收藏「\(l.name)」") }
                    catch { SongMenuCenter.shared.say("收藏失败：\(error.localizedDescription)") }
                }
            } label: { Label("收藏这张歌单", systemImage: "star") }
        }
    }

    private func setOpen(_ on: Bool) {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { openP = on ? 1 : 0 }
    }

    /// 拉开后胶囊里铺的全部卡片：当前那张高亮；点哪张就翻到哪张并播放、胶囊收回
    private func grid(_ list: [Item], at i: Int) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("今天").font(.system(size: 15, weight: .bold))
                Text("\(list.count) 张").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 6)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { k, item in
                        let cur = isCurrent(item)
                        Button {
                            // 点哪张放哪张（正在放的那张不重放），胶囊收回
                            curID = item.id; setOpen(false)
                            if !cur { tap(item) }
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle().fill(item.tint.opacity(0.25))
                                    if let u = cur ? (player.current?.coverURL ?? item.cover) : item.cover {
                                        CoverThumb(url: u, size: 44, round: true)
                                    } else {
                                        Image(systemName: item.icon).font(.system(size: 17, weight: .bold)).foregroundStyle(item.tint)
                                    }
                                }
                                .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                    HStack(spacing: 4) {
                                        if cur { PlayingBars(on: player.isPlaying).frame(width: 10, height: 8) }
                                        Text(cur ? "正在播放" : item.caption).font(.system(size: 11))
                                            .foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .fill(.white.opacity(k == i ? 0.16 : 0.06)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .foregroundStyle(.white)
    }

    private func tap(_ item: Item) {
        if item.id == "login" { onOpen(); return }
        if isCurrent(item) { return }
        busy = item.id
        Task { @MainActor in
            await item.play()
            busy = nil
        }
    }
}

/// 正在播放的小跳动条（暂停时静止）
struct PlayingBars: View {
    let on: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 8, paused: !on)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { k in
                    Capsule().fill(.white.opacity(0.9))
                        .frame(width: 2.5, height: on ? 3 + 7 * abs(sin(t * 5 + Double(k) * 1.3)) : 4)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

/// 卡片预取：调出「今天」卡片时就把推荐流 / 听歌模式 / 推荐歌单的头一批歌拉下来，
/// 封面用第一首歌的，横排也有歌可看——不用等点播放才知道里面是什么。30 分钟内不重拉。
@MainActor
final class TodayPreview: ObservableObject {
    static let shared = TodayPreview()
    @Published private(set) var songs: [String: [YDSong]] = [:]
    private var at: [String: Date] = [:]
    private var running = false

    func warm(modes: [YDScene], lists: [YDAggList]) async {
        guard !running else { return }
        running = true
        defer { running = false }
        var jobs: [(String, () async -> [YDSong])] = []
        if YDAggCore.shared.isActive("qishui") {
            for s in [YDQishui.defaultScene] + modes {
                let key = s.id == YDQishui.defaultScene.id ? "fusion" : "mode-\(s.id)"
                jobs.append((key, { (try? await YDQishui.shared.nextFeed(YDQishui.shared.startFeed(s), excluding: []).songs) ?? [] }))
            }
        }
        for l in lists {
            jobs.append(("list-\(l.id)", { (try? await YDAggToday.shared.songs(of: l)) ?? [] }))
        }
        let fresh = jobs.filter { j in
            guard let t = at[j.0] else { return true }
            return Date().timeIntervalSince(t) > 1800 || (songs[j.0] ?? []).isEmpty
        }
        // 一次 3 个并发，别一下子把十几个请求砸给平台
        for chunk in stride(from: 0, to: fresh.count, by: 3).map({ Array(fresh[$0..<min($0 + 3, fresh.count)]) }) {
            await withTaskGroup(of: (String, [YDSong]).self) { g in
                for (key, run) in chunk { g.addTask { (key, await run()) } }
                for await (key, got) in g where !got.isEmpty {
                    songs[key] = got
                    at[key] = Date()
                }
            }
        }
    }
}
