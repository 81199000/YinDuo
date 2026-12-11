import CodaCore
import SwiftUI

// 专辑卡与评论（从 MusicDock.swift 拆出）

/// 专辑卡：点胶囊上的黑胶，胶囊拉高露出来。
struct AlbumCard: View {
    @ObservedObject var player: SongPlayer
    let dockCornerRadius: CGFloat
    let comments: () -> Void
    private let coverInset: CGFloat = 18
    private let coverSize: CGFloat = 116

    // 上、左同时内移，半径也减去同一个值，封面左上角与胶囊共用视觉圆心。
    private var coverCornerRadius: CGFloat { min(coverSize / 2, max(0, dockCornerRadius - coverInset)) }

    /// 多平台聚合界面开关（默认开）；关掉回旧版。
    @AppStorage("aggUI") private var aggUI = true

    var body: some View {
        let info = player.info
        return
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                CoverThumb(url: info?.albumCover ?? player.cover, size: coverSize, cornerRadius: coverCornerRadius)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 5) {
                    Text(info?.albumName.nonEmpty ?? player.title)
                        .font(.system(size: 18, weight: .bold)).lineLimit(2)
                    Text(player.artist).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    Spacer(minLength: 2)
                    if let d = info?.releaseDate { meta("发行", d.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))) }
                    if let n = info?.albumTrackCount, n > 0 { meta("曲目", "共 \(n) 首") }
                    if let g = info?.genre.nonEmpty { meta("流派", g) }
                    if let q = info?.bestQuality.nonEmpty { meta("最高", q) }
                    if aggUI { AggSourceEntry(player: player) }   // 「当前来源 ›」+ 换源面板（聚合④ AggSourceSheet.swift）
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: coverSize)
            }
            HStack(spacing: 10) {
                pill(player.liked ? "heart.fill" : "heart", tint: player.liked ? .pink : .white,
                     text: count(info?.likeCount, "喜欢")) { player.toggleLike() }
                pill("text.bubble", text: count(info?.commentCount, "评论"), action: comments)
                if let url = info?.shareURL {
                    ShareLink(item: url, subject: Text(player.title), message: Text("\(player.title) - \(player.artist)")) {
                        pillLabel("arrowshape.turn.up.right", tint: .white, text: count(info?.shareCount, "转发"))
                    }
                    .buttonStyle(.plain)
                }
                // 更多：加入歌单 / 新建歌单 / 去歌手页 / 去专辑页（沿用长按滚筒那份菜单）
                Button { if let s = player.current { SongMenuCenter.shared.present(s, fromDock: true) } } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
                        .frame(width: 44, height: 40).liquidGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多")
            }
        }
        .padding(.horizontal, coverInset).padding(.top, coverInset)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func count(_ n: Int?, _ fallback: String) -> String {
        guard let n, n > 0 else { return fallback }
        return NowCapsule.short(n)
    }

    private func meta(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k).foregroundStyle(.white.opacity(0.45))
            Text(v).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
        }
        .font(.system(size: 12))
    }

    private func pill(_ icon: String, tint: Color = .white, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { pillLabel(icon, tint: tint, text: text) }.buttonStyle(.plain)
    }

    private func pillLabel(_ icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
            Text(text).font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity).frame(height: 40)
        .liquidGlass(Capsule(), interactive: true)
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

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

/// 胶囊上的小心形：收藏当前这首（同步到已登录各家），已收藏 = 粉色实心。
struct LikeHeart: View {
    @ObservedObject var player: SongPlayer
    var size: CGFloat = 15
    var body: some View {
        Button { player.toggleLike() } label: {
            Image(systemName: player.liked ? "heart.fill" : "heart")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(player.liked ? .pink : .white.opacity(0.85))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 16, height: size + 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.liked ? "取消收藏" : "收藏")
    }
}

/// 歌词页右侧竖排：收藏 / 评论 / 分享，图标下面带数字（汽水的竖排习惯）。
struct SongActionColumn: View {
    @ObservedObject var player: SongPlayer
    var body: some View {
        let info = player.info
        VStack(spacing: 14) {
            Button { player.toggleLike() } label: {
                cell(player.liked ? "heart.fill" : "heart", tint: player.liked ? .pink : .white, n: info?.likeCount)
            }
            .buttonStyle(.plain).accessibilityLabel(player.liked ? "取消收藏" : "收藏")
            Button { SongMenuCenter.shared.commentsOpen = true } label: {
                cell("text.bubble", tint: .white, n: info?.commentCount)
            }
            .buttonStyle(.plain).accessibilityLabel("评论")
            .tourTarget(.comment)
            if let url = info?.shareURL {
                ShareLink(item: url, subject: Text(player.title), message: Text("\(player.title) - \(player.artist)")) {
                    cell("arrowshape.turn.up.right", tint: .white, n: info?.shareCount)
                }
                .buttonStyle(.plain).accessibilityLabel("分享")
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
    }

    private func cell(_ icon: String, tint: Color, n: Int?) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
            Text(n.map { $0 > 0 ? NowCapsule.short($0) : "" } ?? "")
                .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.8))
        }
        .frame(width: 44)
        .contentShape(Rectangle())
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
        // 固定排法（各机型一样，按直板机最窄那档定间距）：收藏、评论各占固定一格靠左，下载贴右（跟进度条右端对齐）
        HStack(spacing: 0) {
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
            Spacer(minLength: 0)
            if let song = player.current {
                CapsuleDownload(song: song, cell: { a, b, c in item(a, tint: b, n: c) }, player: player)
                    .tourTarget(.download)
            }
        }
    }

    private var platforms: [String] { PlatformBrand.order.filter { core.platforms.contains($0) } }

    private func state(_ p: String) -> AggPlayback.LikeState? { agg.likes[player.current?.id ?? ""]?[p] }

    /// 收藏 / 评论每格固定宽：图标 24 + 3 + 「99w+」约 32（直板机放得下三键的最小间距）
    static let slotW: CGFloat = 59
    static let iconW: CGFloat = 24

    /// 胶囊上的数字封顶 99w+
    static func cap(_ n: Int) -> String {
        guard n > 0 else { return "" }
        return n >= 1_000_000 ? "99w+" : NowCapsule.short(n)
    }

    private func item(_ icon: String, tint: Color, n: Int?) -> some View {
        // 固定格子、固定字号，不随屏宽伸缩：有数字的（收藏 / 评论）占 slotW，下载只占图标宽
        let numFont = Font.system(size: 12, weight: .semibold).monospacedDigit()
        let num = n.map(CapsuleActions.cap) ?? ""
        let counted = icon != "arrow.down.circle" && !icon.hasPrefix("arrow.down")
        return HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: CapsuleActions.iconW)
            if !num.isEmpty {
                Text(num).font(numFont).foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).fixedSize()
            }
        }
        .frame(width: counted ? CapsuleActions.slotW : CapsuleActions.iconW,
               height: DockTrackLayout.lineRow, alignment: .leading)
        // 可点范围往上伸满胶囊上沿那段空白（拉条已挪到胶囊外），往下不动（下面是进度条）
        .padding(.top, 16)
        .contentShape(Rectangle())
        .padding(.top, -16)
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
                    Text(status).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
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
        if reset { items = []; more = false; status = "加载中…" }
        do {
            let page = try await YDAggSource.shared.comments(song, on: p, latest: latest, offset: reset ? 0 : items.count)
            guard p == tab else { return }
            items += page.items
            more = page.more
            counts[p] = page.total
            if items.isEmpty { status = "还没有评论" }
        } catch {
            guard p == tab else { return }
            let why = error.localizedDescription
            status = why.contains("没有这首") ? "\(PlatformBrand.name(p))没有这首" : "评论加载失败：\(why)"
        }
    }
}

/// 胶囊上方的拉条：一小截液态玻璃（白芯描一道，浅底上也看得见）。
struct GlassGrip: View {
    var width: CGFloat = 52
    /// 收起状态的拉条：一段时间不碰胶囊就淡出（展开后那根收回用的不隐藏）
    var autoHide = true
    @ObservedObject private var reveal = GripReveal.shared
    @ObservedObject private var tour = OpsTour.shared
    var body: some View {
        grip.opacity(!autoHide || reveal.visible || tour.stop != nil ? 1 : 0)
    }
    private var grip: some View {
        // 跟胶囊同一套液态玻璃（不再盖白底）：透出身后鱼池 / 歌词，只留一圈高光描边看得出形状
        Color.clear
            .frame(width: width, height: 10)
            .liquidGlass(Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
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
