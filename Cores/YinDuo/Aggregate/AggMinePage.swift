import CodaCore
import SwiftUI

// 我的页（聚合②）。
// 顶部：平台账号行（折叠一行：五色点 + 已登录 N/5 家）；展开后每家可登录 / 开关 / 按住 ≡ 拖动排序，
// 「排序」按钮弹 AggPlatformOrder（列表拖动）。顺序走 YDAggCore → AggregateMode.order。
// 下面按平台顺序一家一个可折叠分区（色点 + 昵称）：我喜欢的音乐 + 创建的歌单 + 收藏的歌单，点进去能播。
// 「最近播放」单独一节不分平台；「收藏专辑 / 关注歌手」多家合并成一节。数据全走门面 YDAggMine。

struct AggMinePage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var mine = YDAggMine.shared
    @ObservedObject private var dl = YDDownload.shared
    @State private var detail: YDAggMineList?
    /// 四个方块点进去的页（我喜欢 / 最近 / 已下载 / 收藏）。
    @State private var route: AggMineRoute?
    @State private var showOrder = AggDebug.screen == "order"
    /// YD_LOGIN=qishui|qq|… 调试时直接展开该平台的登录块（配 YD_AGG=accounts）。
    @State private var loginOpen: String? = ProcessInfo.processInfo.environment["YD_LOGIN"]
    @State private var collectionTab = 0
    /// 账号行每次进「我的」都默认折叠成一行（不记忆上次展开）；一家都没登录时强制展开；YD_AGG=accounts 调试时展开。
    @State private var accountsOpen = AggDebug.screen == "accounts"
    @ObservedObject private var relogin = ReloginNav.shared
    /// 歌单墙的平台筛选（nil = 全部）。
    @State private var wallPlatform: String?
    @State private var wallAll = false
    @Environment(\.panelColumns) private var columns

    var body: some View {
        VStack(spacing: 0) {
            if let detail {
                AggBackBar(title: detail.name) { self.detail = nil }
                ScrollView {
                    AggMineListDetail(player: player, list: detail, played: played)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
            } else if let route {
                AggBackBar(title: route.title) { self.route = nil }
                ScrollView {
                    routePage(route).padding(.horizontal, 16).padding(.bottom, 12)
                }
            } else {
                ScrollView {
                    // 内屏竖屏两列：左 = 账号 + 四方块，右 = 歌单墙；一列时上下排
                    if columns >= 2 {
                        PanelColumns {
                            accounts
                            if core.platforms.isEmpty { AggLoginHint { withAnimation(.snappy) { accountsOpen = true } } }
                            tiles
                            if !core.platforms.isEmpty { AggTasteExportRow() }
                        } right: {
                            playlistWall
                        }
                        .padding(.horizontal, 16).padding(.bottom, 12)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            accounts
                            if core.platforms.isEmpty {
                                AggLoginHint { withAnimation(.snappy) { accountsOpen = true } }
                            } else {
                                tiles
                                AggTasteExportRow()
                                playlistWall
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 12)
                    }
                }
                .refreshable { await mine.refresh(force: true) }
            }
        }
        .animation(.snappy, value: detail)
        .animation(.snappy, value: route)
        .task(id: core.platforms) { await mine.refresh() }
        // 登录失效弹窗点了「重新登录」：直接展开账号区和这家的登录块
        .onChange(of: relogin.pending, initial: true) { _, p in
            guard let p else { return }
            detail = nil
            withAnimation(.snappy) { accountsOpen = true; loginOpen = p }
            relogin.pending = nil
        }
        // 开着的歌单属于刚退出 / 关掉的平台：收起回列表（收藏专辑 / 歌手跨平台，不收）
        .onChange(of: core.platforms) { _, ps in
            if let d = detail, d.kind != .album, d.kind != .artist, !ps.contains(d.platform) { detail = nil }
            if let w = wallPlatform, !ps.contains(w) { wallPlatform = nil }
        }
        .onChange(of: mine.sections) { _, v in
            // 调试直达：YD_AGG=download-select [YD_AGG_LIST_P=qq] → 打开该平台「我喜欢」并进入多选下载。
            guard AggDebug.screen == "download-select", detail == nil else { return }
            let p = ProcessInfo.processInfo.environment["YD_AGG_LIST_P"]
            if let l = v.first(where: { p == nil || $0.platform == p })?.liked { detail = l }
        }
        .sheet(isPresented: $showOrder) { AggPlatformOrder().presentationDetents([.medium, .large]) }
    }

    // MARK: 四个方块

    private var likedTotal: Int { mine.sections.reduce(0) { $0 + ($1.liked == nil ? 0 : $1.likedCount) } }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            tile(.liked, icon: "heart.fill", tint: .pink, value: likedTotal > 0 ? "\(likedTotal) 首" : "")
            tile(.recent, icon: "clock.fill", tint: .orange, value: mine.recent.isEmpty ? "" : "\(mine.recent.count) 首")
            tile(.downloads, icon: "arrow.down.circle.fill", tint: .cyan,
                 value: !dl.tasks.isEmpty ? "下载中 \(dl.tasks.count)" : dl.downloadedCount > 0 ? "\(dl.downloadedCount) 首" : "")
            tile(.collections, icon: "square.stack.fill", tint: .purple,
                 value: mine.albums.count + mine.artists.count > 0 ? "\(mine.albums.count + mine.artists.count) 个" : "")
        }
        .padding(.top, 14)
    }

    private func tile(_ r: AggMineRoute, icon: String, tint: Color, value: String) -> some View {
        Button { route = r } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
                HStack(alignment: .firstTextBaseline) {
                    Text(r.title).font(.system(size: 16, weight: .bold))
                    Spacer(minLength: 4)
                    Text(value).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mineTile.\(r.rawValue)")
    }

    @ViewBuilder private func routePage(_ r: AggMineRoute) -> some View {
        switch r {
        case .liked: AggMergedLiked(player: player, lists: mine.sections.compactMap(\.liked), played: played)
        case .recent: recentPage
        case .downloads: AggDownloadsPage(player: player, played: played)
        case .collections: collectionsPage
        }
    }

    // MARK: 歌单墙（各家创建 + 收藏的歌单，封面三列）

    private var wallLists: [YDAggMineList] {
        mine.sections.filter { wallPlatform == nil || $0.platform == wallPlatform }.flatMap { $0.created + $0.collected }
    }

    @ViewBuilder private var playlistWall: some View {
        let lists = wallLists
        let loading = mine.sections.contains { $0.loading }
        HStack(spacing: 8) {
            Text("歌单").font(.system(size: 17, weight: .bold))
            if loading { ProgressView().controlSize(.small).tint(.white) }
            Spacer()
        }
        .padding(.top, 18).padding(.bottom, 8)
        if mine.sections.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(nil, "全部")
                    ForEach(mine.sections) { chip($0.platform, PlatformBrand.name($0.platform)) }
                }
            }
            .padding(.bottom, 10)
        }
        let limit = wallAll ? lists.count : 8
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        LazyVGrid(columns: cols, alignment: .leading, spacing: 14) {
            ForEach(lists.prefix(limit)) { wallCell($0) }
            if lists.count > 8 {
                Button { withAnimation(.snappy) { wallAll.toggle() } } label: {
                    VStack(spacing: 6) {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .liquidGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(Image(systemName: wallAll ? "chevron.up" : "square.grid.3x3.fill").font(.title2).foregroundStyle(.cyan))
                        Text(wallAll ? "收起" : "全部 \(lists.count) 个").font(.system(size: 12, weight: .semibold)).foregroundStyle(.cyan)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mineWallAll")
            }
        }
        if lists.isEmpty && !loading {
            Text(mine.sections.compactMap(\.error).first.map { "加载失败：\($0)，下拉重试" } ?? "还没有歌单")
                .font(.footnote).foregroundStyle(.white.opacity(0.55)).padding(.vertical, 10)
        }
    }

    private func chip(_ p: String?, _ name: String) -> some View {
        let on = wallPlatform == p
        return Button { withAnimation(.snappy) { wallPlatform = p; wallAll = false } } label: {
            HStack(spacing: 5) {
                if let p { Circle().fill(PlatformBrand.color(p)).frame(width: 7, height: 7) }
                Text(name).font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 12).frame(height: 30)
            .liquidGlass(Capsule(), interactive: true, tint: on ? .cyan.opacity(0.4) : nil)
            .foregroundStyle(on ? .white : .white.opacity(0.7))
        }
        .buttonStyle(.plain)
    }

    private func wallCell(_ l: YDAggMineList) -> some View {
        Button { detail = l } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay(GeometryReader { g in CoverThumb(url: l.coverURL, size: g.size.width, cornerRadius: 14) })
                Text(l.name).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 平台账号（折叠一行 / 展开：登录、开关、拖动排序）

    private var loggedCount: Int { YDAggCore.allPlatforms.filter(core.isLoggedIn).count }
    /// 一家都没登录时强制展开，否则找不到登录入口。
    private var accountsShown: Bool { accountsOpen || loggedCount == 0 }

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "音乐平台", action: "排序") { showOrder = true }
            VStack(spacing: 0) {
                accountsHeader
                #if !targetEnvironment(macCatalyst)
                Divider().overlay(.white.opacity(0.1)).padding(.leading, 16)
                LanLoginEntryRow()
                #endif
                if accountsShown {
                    Divider().overlay(.white.opacity(0.1)).padding(.leading, 16)
                    ForEach(core.order, id: \.self) { p in
                        accountRow(p)
                        if loginOpen == p && !core.isLoggedIn(p) {
                            Group {
                                if p == "qishui" { QRLoginPane().colorScheme(.dark) }
                                else if p == "qq" { QQLoginPane() }
                                else if let platform = Platform(rawValue: p) { PlatformQRPane(platform: platform) }
                            }
                            .padding(.bottom, 14).transition(.opacity)
                        }
                        if p != core.order.last { Divider().overlay(.white.opacity(0.1)).padding(.leading, 38) }
                    }
                }
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var accountsHeader: some View {
        Button {
            withAnimation(.snappy) { accountsOpen.toggle(); if !accountsOpen { loginOpen = nil } }
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    ForEach(core.order, id: \.self) { p in
                        Circle().fill(PlatformBrand.color(p)).frame(width: 9, height: 9)
                            .opacity(core.platforms.contains(p) ? 1 : core.isLoggedIn(p) ? 0.5 : 0.2)
                    }
                }
                Text(loggedCount == 0 ? "还没登录平台" : "已登录 \(loggedCount) / \(YDAggCore.allPlatforms.count) 家")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(core.platforms.map { Platform(rawValue: $0)?.name ?? $0 }.joined(separator: " › "))
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.5))
                    .rotationEffect(.degrees(accountsShown ? 180 : 0))
            }
            .padding(.horizontal, 16).frame(height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func accountRow(_ p: String) -> some View {
        let logged = core.isLoggedIn(p)
        return HStack(spacing: 12) {
            Text("\(core.rank(p) + 1)").font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.4)).frame(width: 14)
            Circle().fill(PlatformBrand.color(p)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(PlatformBrand.name(p)).font(.system(size: 15, weight: .semibold))
                if let name = core.nickname(p) {
                    Text(name).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if logged {
                Toggle("", isOn: Binding(get: { core.isEnabled(p) }, set: { on in withAnimation(.snappy) { core.setEnabled(p, on) } }))
                    .labelsHidden().tint(PlatformBrand.color(p)).scaleEffect(0.8)
                Menu {
                    Button("退出登录", role: .destructive) {
                        Task { try? await core.signOutAndPurge(p) }   // 汽水也要删掉核心账号表里存的那份
                    }
                } label: { Image(systemName: "ellipsis.circle").foregroundStyle(.white.opacity(0.7)) }
            } else {
                Button(loginOpen == p ? "收起" : (p == "qishui" || p == "qq" ? "登录" : "扫码登录")) { withAnimation(.snappy) { loginOpen = loginOpen == p ? nil : p } }
                    .font(.system(size: 13, weight: .semibold)).buttonStyle(.plain).foregroundStyle(PlatformBrand.color(p))
            }
            Image(systemName: "line.3.horizontal").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45)).frame(width: 28, height: 40).contentShape(Rectangle())
                .draggable(p) {
                    HStack(spacing: 8) {
                        Circle().fill(PlatformBrand.color(p)).frame(width: 10, height: 10)
                        Text(PlatformBrand.name(p)).font(.system(size: 14, weight: .semibold))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8).background(.ultraThinMaterial, in: Capsule())
                }
        }
        .padding(.leading, 12).padding(.trailing, 8).frame(height: 52)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            guard let from = items.first, from != p, YDAggCore.allPlatforms.contains(from) else { return false }
            withAnimation(.snappy) { core.setOrder(AggMineOrder.moving(from, onto: p, in: core.order)) }
            return true
        }
    }

    // MARK: 最近播放（不分平台）

    @ViewBuilder private var recentPage: some View {
        if mine.recent.isEmpty {
            Text("还没有播放记录").font(.footnote).foregroundStyle(.white.opacity(0.55)).padding(.vertical, 14)
        } else {
            HStack {
                Text(mine.recentIsLocal ? "\(mine.recent.count) 首" : "\(mine.recent.count) 首 · 各平台记录")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button("全部播放") { play(mine.recent, 0) }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan).buttonStyle(.plain)
            }
            .padding(.vertical, 8)
            LazyVStack(spacing: 0) {
                ForEach(Array(mine.recent.enumerated()), id: \.element.id) { i, s in
                    Button { play(mine.recent, i) } label: { SongRow(song: s, playing: player.current?.id == s.id) }
                        .buttonStyle(.plain)
                        .songRowMenu(s, player: player)
                }
            }
        }
    }

    private func play(_ songs: [YDSong], _ i: Int) {
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: "最近播放")
        YDAggMine.shared.recordPlay(songs[i])
        played()
    }

    // MARK: 收藏的专辑 / 关注的歌手（多家合并）

    @ViewBuilder private var collectionsPage: some View {
        let items = collectionTab == 0 ? mine.albums : mine.artists
        HStack {
            Picker("", selection: $collectionTab) {
                Text("专辑 \(mine.albums.count)").tag(0)
                Text("歌手 \(mine.artists.count)").tag(1)
            }
            .pickerStyle(.segmented).frame(width: 200)
            Spacer()
            if mine.collectionsLoading { ProgressView().controlSize(.small).tint(.white) }
        }
        .padding(.vertical, 8)
        LazyVStack(spacing: 0) {
            ForEach(items) { collectionRow($0) }
            if items.isEmpty && !mine.collectionsLoading {
                Text(collectionTab == 0 ? "还没收藏专辑" : "还没关注歌手").font(.footnote)
                    .foregroundStyle(.white.opacity(0.55)).padding(.vertical, 14)
            }
        }
    }

    private func collectionRow(_ l: YDAggMineList) -> some View {
        Button { detail = l } label: {
            HStack(spacing: 12) {
                CoverThumb(url: l.coverURL, size: 44, round: l.kind == .artist)
                VStack(alignment: .leading, spacing: 3) {
                    Text(l.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if !l.subtitle.isEmpty {
                        Text(l.subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                PlatformDots(lit: l.platforms.compactMap(Platform.init(rawValue:)))
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.35))
            }
            .padding(.horizontal, 12).padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 歌单 / 专辑 / 歌手 点进去：封面 + 全部播放 + 歌曲列表。
struct AggMineListDetail: View {
    @ObservedObject var player: SongPlayer
    let list: YDAggMineList
    let played: () -> Void
    @State private var songs: [YDSong] = []
    @State private var status = "加载中…"
    /// 「下载」多选模式（AggDownload.swift）。
    @State private var selecting = AggDebug.screen == "download-select"
    @State private var queued: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverThumb(url: list.coverURL ?? songs.first?.coverURL, size: 100, round: list.kind == .artist)
                VStack(alignment: .leading, spacing: 8) {
                    Text(list.name).font(.system(size: 20, weight: .heavy)).lineLimit(2)
                    HStack(spacing: 6) {
                        PlatformDots(lit: list.platforms.compactMap(Platform.init(rawValue:)))
                        Text([PlatformBrand.name(list.platform), songs.isEmpty ? "" : "\(songs.count) 首"]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.white.opacity(0.6))
                    }
                    HStack(spacing: 8) {
                        Button { play(0) } label: {
                            Label("全部播放", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 16).frame(height: 38)
                                .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                        }
                        .buttonStyle(.plain).disabled(songs.isEmpty)
                        Button { withAnimation(.snappy) { selecting.toggle(); queued = nil } } label: {
                            Label("下载", systemImage: "arrow.down.circle").font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 14).frame(height: 38)
                                .liquidGlass(Capsule(), interactive: true)
                        }
                        .buttonStyle(.plain).disabled(songs.isEmpty)
                        .accessibilityIdentifier("listDownload")
                    }
                }
            }
            .padding(.vertical, 8)
            if let queued {
                Text(queued > 0 ? "已加入下载 \(queued) 首，到「我的 › 已下载」看进度" : "没有能下载的歌")
                    .font(.system(size: 12)).foregroundStyle(.cyan).padding(.bottom, 6)
            }
            if songs.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.top, 12) }
            if selecting, !songs.isEmpty {
                AggDownloadSelect(songs: songs, list: list) { n in
                    withAnimation(.snappy) { selecting = false; queued = n > 0 ? n : nil }
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                        Button { play(i) } label: { SongRow(song: s, index: i, playing: player.current?.id == s.id) }
                            .buttonStyle(.plain)
                            .songRowMenu(s, player: player)
                    }
                }
            }
        }
        .task(id: list.id) {
            do { songs = try await YDAggMine.shared.songs(list); status = songs.isEmpty ? "这里是空的" : "" }
            catch { status = "加载失败：\(error.localizedDescription)" }
        }
    }

    private func play(_ i: Int) {
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: list.name)
        YDAggMine.shared.recordPlay(songs[i])
        played()
    }
}

/// 「我的」四个方块。
enum AggMineRoute: String, Hashable {
    case liked, recent, downloads, collections
    var title: String {
        switch self {
        case .liked: "我喜欢"
        case .recent: "最近播放"
        case .downloads: "已下载"
        case .collections: "收藏"
        }
    }
}

/// 各家「我喜欢」合成一张：按平台顺序拼起来，同名同歌手只留排前面那家。
struct AggMergedLiked: View {
    @ObservedObject var player: SongPlayer
    let lists: [YDAggMineList]
    let played: () -> Void
    @State private var songs: [YDSong] = []
    @State private var status = "加载中…"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                PlatformDots(lit: lists.compactMap { Platform(rawValue: $0.platform) })
                Text(songs.isEmpty ? status : "\(songs.count) 首").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button { play(0) } label: {
                    Label("全部播放", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                        .padding(.horizontal, 16).frame(height: 36)
                        .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                }
                .buttonStyle(.plain).disabled(songs.isEmpty)
                .accessibilityIdentifier("likedPlayAll")
            }
            .padding(.vertical, 8)
            LazyVStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                    Button { play(i) } label: { SongRow(song: s, index: i, playing: player.current?.id == s.id) }
                        .buttonStyle(.plain)
                        .songRowMenu(s, player: player)
                }
            }
        }
        .task(id: lists.map(\.id)) { await load() }
    }

    private func load() async {
        guard !lists.isEmpty else { status = "还没登录平台"; return }
        var parts = [[YDSong]](repeating: [], count: lists.count)
        var failed = 0
        await withTaskGroup(of: (Int, [YDSong]?).self) { g in
            for (i, l) in lists.enumerated() { g.addTask { (i, try? await YDAggMine.shared.songs(l)) } }
            for await (i, r) in g { if let r { parts[i] = r } else { failed += 1 } }
        }
        songs = AggLikedMerge.merge(parts)
        status = songs.isEmpty ? (failed > 0 ? "加载失败，返回再进重试" : "这里是空的") : ""
    }

    private func play(_ i: Int) {
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: "我喜欢")
        YDAggMine.shared.recordPlay(songs[i])
        played()
    }
}

enum AggLikedMerge {
    /// 按传入顺序拼接，歌名 + 歌手（忽略大小写和空白）重复的只留第一次出现的。
    static func merge(_ parts: [[YDSong]]) -> [YDSong] {
        var seen = Set<String>(), out: [YDSong] = []
        for part in parts {
            for s in part {
                let k = (s.title + "|" + s.artist).lowercased().filter { !$0.isWhitespace }
                if seen.insert(k).inserted { out.append(s) }
            }
        }
        return out
    }
}

/// 拖动排序的纯函数（单测用）：把 from 挪到 target 的位置，其余相对顺序不变。
enum AggMineOrder {
    static func moving(_ from: String, onto target: String, in order: [String]) -> [String] {
        guard let i = order.firstIndex(of: from), let j = order.firstIndex(of: target), i != j else { return order }
        var next = order
        next.remove(at: i)
        next.insert(from, at: j)
        return next
    }
}
