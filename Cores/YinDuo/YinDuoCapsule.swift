import CodaCore
import SwiftUI

// 音多核心：胶囊收藏/评论/下载三键与评论页（从 App/AlbumCard.swift 搬来，界面经 CoreSlots 槽位取用）

/// 评论（汽水热门 / 最新），玻璃底弹层。
struct CommentsSheet: View {
    let song: YDSong
    let total: Int
    @State private var latest = false
    @State private var items: [YDComment] = []
    @State private var more = false
    @State private var status = "加载中…"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("评论").font(.system(size: 18, weight: .bold))
                if total > 0 { Text(NowCapsule.short(total)).font(.subheadline).foregroundStyle(.secondary) }
                Spacer()
                Picker("", selection: $latest) { Text("热门").tag(false); Text("最新").tag(true) }
                    .pickerStyle(.segmented).frame(width: 130)
            }
            .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10)
            Text("\(song.title) · \(song.artist)").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            List {
                if items.isEmpty { Text(status).foregroundStyle(.secondary).listRowBackground(Color.clear) }
                ForEach(items) { c in
                    HStack(alignment: .top, spacing: 10) {
                        AsyncImage(url: c.avatarURL) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
                            .frame(width: 32, height: 32).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(c.nickname).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                                Spacer()
                                if c.likeCount > 0 {
                                    Label(NowCapsule.short(c.likeCount), systemImage: "heart").font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                            Text(c.content).font(.system(size: 15))
                            Text(c.date, format: .dateTime.year().month().day()).font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                if more {
                    Button("加载更多") { Task { await load(reset: false) } }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
        .task(id: latest) { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        if reset { items = []; status = "加载中…" }
        guard YDAggCore.shared.isActive(song.provider) else { status = "\(song.provider == "qishui" ? "汽水" : song.provider)未登录"; return }   // 统一闸门
        do {
            let page = try await YDQishui.shared.comments(song, latest: latest, offset: reset ? 0 : items.count)
            items += page.items
            more = page.more
            if items.isEmpty { status = "还没有评论" }
        } catch { status = "评论加载失败：\(error.localizedDescription)" }
    }
}

/// 右胶囊一排键（手机三个、Mac 四个）：按各键实际宽度排，间隙全部相等，两头对齐进度条。
private struct CapsuleActionsRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let s = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: proposal.width ?? s.map(\.width).reduce(0, +), height: s.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let s = subviews.map { $0.sizeThatFits(.unspecified) }
        let gap = max(0, (bounds.width - s.map(\.width).reduce(0, +)) / CGFloat(max(1, s.count - 1)))
        if ProcessInfo.processInfo.environment["YD_ACTIONS_LOG"] == "1" {
            NSLog("actions-row w=%.1f gap=%.1f each=%@", bounds.width, gap, s.map { String(format: "%.1f", $0.width) }.joined(separator: ","))
        }
        var x = bounds.minX
        for (v, size) in zip(subviews, s) {
            v.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            x += size.width + gap
        }
    }
}

/// 右胶囊进度条下面那一行：收藏 / 评论 / 分享（替掉原来的进度时间）。
/// 点心 = 所有已登录平台一起收藏（没这首的自动跳过）；长按心 = 选只在某一家收藏。
struct CapsuleActions: View {
    @ObservedObject var player: SongPlayer
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var agg = AggPlayback.shared

    var body: some View {
        let info = player.info
        // 等间隙排开，两头对齐进度条
        CapsuleActionsRow {
            Menu {
                Section("只在一家收藏") {
                    ForEach(platforms, id: \.self) { p in
                        let on = state(p) == .ok && agg.likeTarget[player.current?.id ?? ""] == true
                        Button { player.like(only: p, liked: !on) } label: {
                            Label(on ? "\(PlatformBrand.name(p))（已收藏，点了取消）" : PlatformBrand.name(p),
                                  systemImage: on ? "heart.fill" : "heart")
                        }
                    }
                }
            } label: {
                item(player.liked ? "heart.fill" : "heart", tint: player.liked ? .pink : .white, n: info?.likeCount)
            } primaryAction: {
                player.toggleLike()
            }
            .menuStyle(.button).buttonStyle(.plain)
            .accessibilityLabel(player.liked ? "取消收藏" : "收藏")
            .tourTarget(.like)
            Button { SongMenuCenter.shared.commentsOpen = true } label: {
                item("text.bubble", tint: .white, n: info?.commentCount)
            }
            .buttonStyle(.plain).accessibilityLabel("评论")
            #if targetEnvironment(macCatalyst)
            // Mac：第三个键换成「更多」——弹抖多的气泡（下载挪进九格里），手机还是下载
            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.55)) { SongMenuCenter.shared.moreOpen.toggle() }
            } label: {
                item("ellipsis", tint: .white, n: nil)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多")
            .background(GeometryReader { g in
                Color.clear.preference(key: CapsuleMoreAnchor.self, value: g.frame(in: .named("dockRoot")).midX)
            })
            .tourTarget(.download)
            #else
            if let song = player.current {
                CapsuleDownload(song: song.yd, cell: { a, b, c in item(a, tint: b, n: c) }, player: player)
                    .tourTarget(.download)
            }
            #endif
            #if targetEnvironment(macCatalyst)
            // Mac 没有机身音量键：下载右边加音量键（点开滑杆，指着它上下滑 / 滚轮 / 按住拖直接调）
            CapsuleVolume(player: player)
            #endif
        }
    }

    private var platforms: [String] { PlatformBrand.order.filter { core.platforms.contains($0) } }

    private func state(_ p: String) -> AggPlayback.LikeState? { agg.likes[player.current?.id ?? ""]?[p] }

    /// 收藏 / 评论每格固定宽：图标 24 + 3 + 「99w+」约 32（直板机放得下三键的最小间距）
    static let slotW: CGFloat = 59
    static let iconW: CGFloat = 22   // 外框贴着图形，看上去的间隙才相等

    /// 胶囊上的数字封顶 99w+
    static func cap(_ n: Int) -> String {
        guard n > 0 else { return "" }
        return n >= 1_000_000 ? "99w+" : NowCapsule.short(n)
    }

    private func item(_ icon: String, tint: Color, n: Int?) -> some View {
        // 固定格子、固定字号，不随屏宽伸缩：有数字的（收藏 / 评论）占 slotW，下载只占图标宽
        let numFont = Font.system(size: 11, weight: .semibold).monospacedDigit()
        let num = n.map(CapsuleActions.cap) ?? ""
        let counted = icon != "arrow.down.circle" && !icon.hasPrefix("arrow.down")
        // 有数字的格子占固定 slotW（数字在格内收缩、不外溢到邻格）；无数字或下载键只占图标宽
        let cellW = counted && !num.isEmpty ? CapsuleActions.slotW : CapsuleActions.iconW
        return HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: CapsuleActions.iconW)
            if !num.isEmpty {
                Text(num).font(numFont).foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: cellW, alignment: .leading)
        .frame(minHeight: DockTrackLayout.lineRow, maxHeight: DockTrackLayout.lineRow, alignment: .leading)
        .layoutPriority(counted ? 0 : 1)
        // 可点范围往上伸满胶囊上沿那段空白（拉条已挪到胶囊外），往下不动（下面是进度条）
        .padding(.top, 16).padding(.horizontal, 10)   // 左右也各伸 10，图标窄也好点
        .contentShape(Rectangle())
        .padding(.top, -16).padding(.horizontal, -10)
    }
}

/// 面板里的评论页：顶上平台 TAB（已登录的各家），下面热门 / 最新。
struct CommentsPanel: View {
    let song: YDSong
    let total: Int
    let back: () -> Void
    @ObservedObject private var core = YDAggCore.shared
    @State private var tab = ""
    @State private var latest = false
    @State private var items: [YDComment] = []
    @State private var more = false
    @State private var status = "加载中…"
    @State private var loading = true   // 请求没结束前一律显示加载中，不先露出失败文案
    @State private var counts: [String: Int] = [:]

    /// TAB = 已登录的各家（没登录的搜不到同一首，给了也只会报「没有这首」）
    private var platforms: [String] {
        // 已登录的平台 + 这首歌本身所属那家（有它自己的 id，不登录也读得到评论，胶囊上的评论数也是它的）
        return PlatformBrand.order.filter { core.platforms.contains($0) || $0 == song.provider }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: back) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        Text("评论").font(.system(size: 17, weight: .bold))
                        if let n = counts[tab], n > 0 { Text(NowCapsule.short(n)).font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)) }
                    }
                    .frame(height: 44).padding(.trailing, 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Picker("", selection: $latest) { Text("热门").tag(false); Text("最新").tag(true) }
                    .pickerStyle(.segmented).frame(width: 120)
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(platforms, id: \.self) { p in
                        Button { tab = p } label: {
                            Text(PlatformBrand.name(p).replacingOccurrences(of: "音乐", with: ""))
                                .font(.system(size: 13, weight: tab == p ? .bold : .medium))
                                .foregroundStyle(tab == p ? .white : .white.opacity(0.6))
                                .padding(.horizontal, 14).frame(height: 30)
                                .background(Capsule().fill(tab == p ? PlatformBrand.color(p).opacity(0.55) : .white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .padding(.bottom, 6)
            List {
                if items.isEmpty {
                    Text(loading ? "加载中…" : status).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity).padding(.vertical, 30).listRowBackground(Color.clear)
                }
                ForEach(items) { c in
                    HStack(alignment: .top, spacing: 10) {
                        AsyncImage(url: c.avatarURL) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
                            .frame(width: 32, height: 32).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(c.nickname).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                                Spacer()
                                if c.likeCount > 0 {
                                    Label(NowCapsule.short(c.likeCount), systemImage: "heart").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                                }
                            }
                            Text(c.content).font(.system(size: 15))
                            Text(c.date, format: .dateTime.year().month().day()).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                if more {
                    Button("加载更多") { Task { await load(reset: false) } }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .contentShape(Rectangle())
        .onAppear {
            // 默认停在胶囊上评论数那一家（= 这首歌本身所属的平台，胶囊的数字就是按它拉的）；
            // 那家没登录时退到正在放的源，再退到第一个
            let using = AggPlayback.shared.platform(of: song)
            tab = platforms.contains(song.provider) ? song.provider
                : platforms.contains(using) ? using : (platforms.first ?? song.provider)
        }
        .task(id: "\(tab)|\(latest)") { if !tab.isEmpty { await load(reset: true) } }
    }

    private func load(reset: Bool) async {
        let p = tab
        if reset { items = []; more = false; status = "加载中…"; loading = true }
        do {
            let page = try await YDAggSource.shared.comments(song, on: p, latest: latest, offset: reset ? 0 : items.count)
            guard p == tab, !Task.isCancelled else { return }
            items += page.items
            more = page.more
            counts[p] = page.total
            loading = false
            if items.isEmpty { status = "还没有评论" }
        } catch {
            // 切平台 / 热门最新时旧请求被取消，不能把它的结果（尤其是失败）写到新页面上
            guard p == tab, !Task.isCancelled, !(error is CancellationError) else { return }
            let why = error.localizedDescription
            loading = false
            status = why.contains("没有这首") ? "\(PlatformBrand.name(p))没有这首" : "评论加载失败：\(why)"
        }
    }
}

/// 胶囊第三个键：点 = 下载正在放的这首（直接存已缓存好的那份，不重下）；长按 = 打开当前列表的下载页（单首 / 批量）。
private struct CapsuleDownload<Cell: View>: View {
    let song: YDSong
    let cell: (String, Color, Int?) -> Cell
    @ObservedObject private var dl = YDDownload.shared
    let player: SongPlayer

    var body: some View {
        let done = dl.isDownloaded(song), busy = dl.isPending(song)
        cell(done ? "arrow.down.circle.fill" : busy ? "arrow.down.circle.dotted" : "arrow.down.circle",
             done ? .cyan : .white, nil)
            .contentShape(Rectangle())
            .onTapGesture { SongMenuCenter.shared.download(song, player: player) }
            .onLongPressGesture(minimumDuration: 0.45) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                SongMenuCenter.shared.present(song, fromDock: true, download: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(done ? "已下载" : busy ? "下载中" : "下载")
            .accessibilityAction { SongMenuCenter.shared.download(song, player: player) }
            .accessibilityAction(named: "批量下载") { SongMenuCenter.shared.present(song, fromDock: true, download: true) }
    }
}

#if targetEnvironment(macCatalyst)
/// Mac 胶囊上的音量键：点 = 弹出音量滑杆（含静音）；图标上双指上下滑 / 滚轮 = 直接调大调小。
/// 调的是音多自己的播放音量（SongPlayer.volume），不动系统音量，下次打开记住。
private struct CapsuleVolume: View {
    @ObservedObject var player: SongPlayer
    @State private var open = false
    @State private var dragFrom: Float?

    var body: some View {
        Image(systemName: CapsuleVolume.icon(player.volume))
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(player.volume < 0.001 ? Color.orange : Color.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 30, height: DockTrackLayout.lineRow, alignment: .center)
            .padding(.top, 16)
            .contentShape(Rectangle())
            .padding(.top, -16)
            .onTapGesture { open.toggle() }
            // 指着它滚动由胶囊那层分流过来（见 MacVolumeKey）；这里管按住上下拖
            .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { v in
                    if dragFrom == nil { dragFrom = player.volume; MacVolumeKey.pressing = true }
                    player.volume = MacVolumeKey.volume(from: dragFrom ?? player.volume, dy: v.translation.height)
                }
                .onEnded { _ in
                    dragFrom = nil
                    MacVolumeKey.log("drag volume=\(player.volume)")
                    DispatchQueue.main.async { MacVolumeKey.pressing = false }
                })
            .background {
                GeometryReader { g in
                    let f = g.frame(in: .global)
                    let hit = CGRect(x: f.minX - 6, y: f.minY - 16, width: f.width + 12, height: f.height + 20)
                    Color.clear
                        .onAppear { MacVolumeKey.frame = hit }
                        .onChange(of: hit) { _, v in MacVolumeKey.frame = v }
                }
            }
            .popover(isPresented: $open, arrowEdge: .top) {
                CapsuleVolumePanel(player: player)
            }
            .help("音量 \(Int((player.volume * 100).rounded()))%")
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("音量")
            .accessibilityValue("\(Int((player.volume * 100).rounded()))%")
            .accessibilityAdjustableAction { dir in
                switch dir {
                case .increment: player.volume += 0.1
                case .decrement: player.volume -= 0.1
                @unknown default: break
                }
            }
    }

    static func icon(_ v: Float) -> String {
        v < 0.001 ? "speaker.slash.fill" : v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

private struct CapsuleVolumePanel: View {
    @ObservedObject var player: SongPlayer

    var body: some View {
        HStack(spacing: 12) {
            Button { player.toggleMute() } label: {
                Image(systemName: CapsuleVolume.icon(player.volume))
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 24)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(player.volume < 0.001 ? "取消静音" : "静音")
            Slider(value: Binding(get: { Double(player.volume) }, set: { player.volume = Float($0) }), in: 0...1)
                .frame(width: 200)
            Text("\(Int((player.volume * 100).rounded()))%")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .presentationCompactAdaptation(.popover)
    }
}
#endif

#if targetEnvironment(macCatalyst)
/// 「更多」按钮在根坐标系里的中点心 x：MusicDock 拿它把气泡对准按钮，而不是对准整个窗口
struct CapsuleMoreAnchor: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}
#endif
