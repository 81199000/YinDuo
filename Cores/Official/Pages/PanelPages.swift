import SwiftUI

// 面板的页面：首页 / 搜索 / 音乐库 / 设置。全部只和 `MusicSource` 打交道，不认识任何具体平台。

/// 音乐库里推进去的一页（专辑 / 歌手 / 歌单），一层压一层。
enum LibraryRoute: Hashable {
    case album(AlbumRef)
    case artist(ArtistRef)
    case playlist(PlaylistRef)
    /// 分类页（Apple Music 流派：该分类的歌曲 / 专辑 / 歌单榜）
    case genre(GenreRef)
    /// 音乐库里的「全部歌曲」
    case allSongs

    var title: String {
        switch self {
        case .album(let a): a.title
        case .artist(let a): a.name
        case .playlist(let p): p.name
        case .genre(let g): g.name
        case .allSongs: "歌曲"
        }
    }
    var key: String {
        switch self {
        case .album(let a): "album:\(a.sourceID):\(a.id)"
        case .artist(let a): "artist:\(a.sourceID):\(a.id)"
        case .playlist(let p): "playlist:\(p.sourceID):\(p.id)"
        case .genre(let g): "genre:\(g.id)"
        case .allSongs: "allSongs"
        }
    }
}

@MainActor
final class LibraryNav: ObservableObject {
    static let shared = LibraryNav()
    @Published private(set) var stack: [LibraryRoute] = []
    static let animation = Animation.spring(response: 0.38, dampingFraction: 0.9)

    func push(_ route: LibraryRoute) {
        // 右滑返回起手按在卡片上时，松手那一下卡片也会收到点按：返回中 / 刚返回 0.4 秒内的推页一律不认。
        if let at = lastSwipe, Date().timeIntervalSince(at) < 0.4 { return }
        withAnimation(Self.animation) { stack.append(route) }
    }
    /// MusicDock 右滑跟手时每帧调用。
    func swiping() { lastSwipe = Date() }
    private var lastSwipe: Date?
    /// 不带动画：给 MusicDock 在自己的动画事务里用。
    func popLast() { _ = stack.popLast() }
    func pop() { withAnimation(Self.animation) { _ = stack.popLast() } }
    func clear() { stack.removeAll() }
}

/// 推进来的一页：顶上「‹ 标题」栏 + 歌曲列表。
struct LibraryDetailPage: View {
    @ObservedObject var player: SongPlayer
    let route: LibraryRoute
    let played: () -> Void
    let back: () -> Void
    @State private var tracks: [Track] = []
    @State private var albums: [AlbumRef] = []
    @State private var shelves: [BrowseShelf] = []
    @State private var note: String?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: back) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        Text(route.title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                    }
                    .frame(height: 44).padding(.trailing, 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if loading { ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 40) }
                    if let error { Text(error).font(.footnote).foregroundStyle(.orange).padding(.top, 20) }
                    if case .artist = route, !tracks.isEmpty {
                        SectionHeader(title: "热门歌曲")
                        TrackList(player: player, tracks: Array(tracks.prefix(10)), name: route.title, played: played)
                    }
                    if !albums.isEmpty {
                        if case .artist = route, albums.first?.sourceID == AppleMusicSource.sourceID {
                            ShelfRow(player: player, title: "专辑", items: albums.map(BrowseItem.init(album:)), played: played)
                        } else {
                            SectionHeader(title: "专辑")
                            ForEach(albums) { a in
                                Button { LibraryNav.shared.push(.album(a)) } label: { AlbumRow(album: a) }.buttonStyle(.plain)
                            }
                        }
                    }
                    ShelfStack(player: player, shelves: shelves, played: played)
                    if !tracks.isEmpty, !isArtist {
                        if !albums.isEmpty { SectionHeader(title: "歌曲") }
                        TrackList(player: player, tracks: tracks, name: route.title, played: played, numbered: isAlbum)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
        .task(id: route.key) { await load() }
    }

    private var isArtist: Bool { if case .artist = route { true } else { false } }
    private var isAlbum: Bool { if case .album = route { true } else { false } }

    @ViewBuilder private var header: some View {
        let play: (() -> Void)? = tracks.isEmpty ? nil : { player.playList(tracks, start: 0, name: route.title); played() }
        let shuffle: (() -> Void)? = tracks.count < 2 ? nil : { player.playList(tracks.shuffled(), start: 0, name: route.title); played() }
        switch route {
        case .album(let a):
            DetailHeader(cover: a.coverURL, title: a.title,
                         subtitle: [a.artist, a.year > 0 ? "\(a.year)" : ""].filter { !$0.isEmpty }.joined(separator: " · "),
                         onPlay: play, onShuffle: shuffle)
        case .playlist(let p):
            DetailHeader(cover: p.coverURL, title: p.name, subtitle: tracks.isEmpty ? "" : "\(tracks.count) 首", note: note,
                         onPlay: play, onShuffle: shuffle)
        case .artist(let a):
            DetailHeader(cover: a.coverURL, title: a.name, subtitle: "", round: true, onPlay: play, onShuffle: shuffle)
        case .allSongs:
            DetailHeader(cover: nil, title: "全部歌曲", subtitle: tracks.isEmpty ? "" : "\(tracks.count) 首", onPlay: play, onShuffle: shuffle)
        case .genre:
            EmptyView()
        }
    }

    private func load() async {
        loading = true; defer { loading = false }
        let am = SourceStore.shared.appleMusic
        do {
            switch route {
            case .album(let a):
                guard let s = SourceStore.shared.source(id: a.sourceID) else { throw SourceError.notConfigured }
                tracks = try await s.tracks(of: a)
            case .playlist(let p):
                if p.sourceID == AppleMusicSource.sourceID {
                    let d = try await am.playlistDetail(p)
                    tracks = d.tracks; note = d.note
                } else {
                    guard let s = SourceStore.shared.source(id: p.sourceID) else { throw SourceError.notConfigured }
                    tracks = try await s.tracks(of: p)
                }
            case .artist(let a):
                if a.sourceID == AppleMusicSource.sourceID {
                    let r = try await am.artistPage(a)
                    tracks = r.songs; albums = r.albums
                } else {
                    guard let s = SourceStore.shared.source(id: a.sourceID) else { throw SourceError.notConfigured }
                    albums = try await s.albums(of: a)
                }
            case .genre(let g):
                shelves = try await am.charts(genreID: g.id)
            case .allSongs:
                tracks = try await am.librarySongs()
            }
        } catch { self.error = error.localizedDescription }
    }
}

/// 一组歌的列表：点一首 = 以这组为队列从它开始放。
struct TrackList: View {
    @ObservedObject var player: SongPlayer
    let tracks: [Track]
    let name: String
    let played: () -> Void
    var numbered = false

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { player.playList(tracks, start: i, name: name); played() } label: {
                    SongRow(song: t, index: numbered ? i : nil, playing: player.current?.id == t.id)
                }
                .buttonStyle(.plain)
                .songRowMenu(t, player: player)
            }
        }
    }
}

struct AlbumRow: View {
    let album: AlbumRef
    var body: some View {
        HStack(spacing: 12) {
            CoverThumb(url: album.coverURL, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(album.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text([album.artist, album.year > 0 ? "\(album.year)" : "", album.trackCount > 0 ? "\(album.trackCount) 首" : ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.35))
        }
        .padding(.vertical, 6).contentShape(Rectangle())
    }
}

// MARK: 首页

struct HomePage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var store = SourceStore.shared
    @State private var recent: [AlbumRef] = []
    @State private var recs: [BrowseShelf] = []
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button { player.playRandom(); played() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "shuffle").font(.system(size: 20, weight: .semibold))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("随便听听").font(.system(size: 17, weight: .bold))
                            Text(store.hasRealSource ? "从你的音乐库随机放一批" : "先放几首演示曲看看效果")
                                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                        }
                        Spacer()
                    }
                    .padding(16).frame(maxWidth: .infinity)
                    .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
                }
                .buttonStyle(.plain).padding(.top, 4)

                if !store.hasRealSource { addServerHint }

                if player.hasQueue {
                    SectionHeader(title: "接下来 · \(player.sourceName)")
                    let upcoming = Array(player.queue.enumerated()).filter { $0.offset >= player.index }.prefix(8)
                    ForEach(Array(upcoming), id: \.element.id) { i, t in
                        Button { player.jump(to: i); played() } label: { SongRow(song: Track(t), index: nil, playing: i == player.index) }
                            .buttonStyle(.plain)
                            .songRowMenu(Track(t), player: player)
                    }
                }
                // Apple Music「主页」的个性化推荐，按它给的顺序和分组
                ShelfStack(player: player, shelves: recs, played: played)
                if !recent.isEmpty {
                    ShelfRow(player: player, title: "最近添加", items: recent.map(BrowseItem.init(album:)), played: played)
                }
                if loading { ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 24) }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .task(id: store.servers.map(\.id)) { await loadRecent() }
        .refreshable { await loadRecent() }
    }

    private var addServerHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("连接你的音乐").font(.system(size: 15, weight: .bold))
            Text("在「设置 → 音乐来源」添加家里 NAS 上的 Navidrome / Subsonic 服务器，或把音乐文件放进手机的「文件」里。")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.07)))
        .padding(.top, 14)
    }

    private func loadRecent() async {
        loading = true; defer { loading = false }
        var all: [AlbumRef] = []
        for s in store.all where s.isReady && s.id != DemoSource.sourceID { all += (try? await s.recentAlbums(limit: 12)) ?? [] }
        recent = all
        do { recs = try await store.appleMusic.recommendations() }
        catch { PondLog.w("推荐取不到: \(error)") }
    }
}

// MARK: 搜索

struct SearchPage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @State private var text = ""
    @State private var results: [Track] = []
    @State private var extras: [BrowseShelf] = []
    @State private var searching = false
    @State private var searched = false
    @AppStorage("searchHistory") private var historyRaw = ""
    private var history: [String] { historyRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                GlassField(text: $text, prompt: "搜歌曲、歌手、专辑", onSubmit: { Task { await run() } }).padding(.top, 4)
                if searching { ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30) }
                else if !results.isEmpty || !extras.isEmpty {
                    if let artist = extras.first(where: { $0.id == "s-artist" }) {
                        ShelfRow(player: player, title: artist.title, items: artist.items, played: played, size: 96)
                    }
                    if !results.isEmpty {
                        SectionHeader(title: "歌曲")
                        TrackList(player: player, tracks: results, name: "搜索「\(text)」", played: played)
                    }
                    ShelfStack(player: player, shelves: extras.filter { $0.id != "s-artist" }, played: played)
                } else if searched {
                    Text("没找到「\(text)」").font(.footnote).foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity).padding(.top, 40)
                } else if !history.isEmpty {
                    SectionHeader(title: "搜索历史", action: "清空") { historyRaw = "" }
                    FlowChips(items: history) { text = $0; Task { await run() } }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
    }

    private func run() async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true; defer { searching = false; searched = true }
        var found: [Track] = []
        async let more = SourceStore.shared.appleMusic.searchExtras(q)
        for s in SourceStore.shared.all where s.isReady && s.id != DemoSource.sourceID {
            found += (try? await s.search(q, limit: 30)) ?? []
        }
        if found.isEmpty { found = (try? await SourceStore.shared.demo.search(q, limit: 30)) ?? [] }
        results = found
        extras = (try? await more) ?? []
        historyRaw = ([q] + history.filter { $0 != q }).prefix(12).joined(separator: "\n")
    }
}

// MARK: 音乐库

struct LibraryPage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var store = SourceStore.shared
    @AppStorage("libraryMode") private var mode = 1
    @State private var albums: [AlbumRef] = []
    @State private var songs: [Track] = []
    @State private var artists: [ArtistRef] = []
    @State private var playlists: [PlaylistRef] = []
    @State private var localTracks: [Track] = []
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                Text("歌单").tag(1); Text("歌手").tag(0); Text("专辑").tag(3); Text("歌曲").tag(4); Text("本机").tag(2)
            }
            .pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if loading { ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30) }
                    switch mode {
                    case 0:
                        ForEach(artists) { a in
                            Button { LibraryNav.shared.push(.artist(a)) } label: {
                                HStack(spacing: 12) {
                                    CoverThumb(url: a.coverURL, size: 46, cornerRadius: 23)
                                    Text(a.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                    Spacer()
                                    if a.albumCount > 0 { Text("\(a.albumCount) 张").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)) }
                                }
                                .padding(.vertical, 6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if artists.isEmpty && !loading { empty("还没有歌手。先在「设置 → 音乐来源」添加服务器，或放入本机音乐。") }
                    case 1:
                        ForEach(playlists) { p in
                            Button { LibraryNav.shared.push(.playlist(p)) } label: {
                                HStack(spacing: 12) {
                                    CoverThumb(url: p.coverURL, size: 46)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(p.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                        Text(p.trackCount > 0 ? "\(p.trackCount) 首" : (p.sourceID == AppleMusicSource.sourceID ? "Apple Music" : "歌单"))
                                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if playlists.isEmpty && !loading { empty("服务器上还没有歌单。") }
                    case 3:
                        AlbumGrid(albums: albums).padding(.top, 4)
                        if albums.isEmpty && !loading { empty("还没有专辑。") }
                    case 4:
                        if !songs.isEmpty {
                            Text("\(songs.count) 首").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).padding(.vertical, 4)
                            TrackList(player: player, tracks: songs, name: "资料库歌曲", played: played)
                        } else if !loading { empty("还没有歌曲。") }
                    default:
                        if !localTracks.isEmpty { TrackList(player: player, tracks: localTracks, name: "本机音乐", played: played) }
                        else if !loading { empty("「文件」App → 池音 文件夹里放入音乐，或在「设置 → 音乐来源」选一个文件夹。") }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
        .task(id: mode) { await load() }
        .task(id: store.servers.map(\.id)) { await load() }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.top, 40).padding(.horizontal, 20)
    }

    private func load() async {
        loading = true; defer { loading = false }
        switch mode {
        case 0:
            var all: [ArtistRef] = []
            for s in store.all where s.isReady && s.id != DemoSource.sourceID { all += (try? await s.artists()) ?? [] }
            if all.isEmpty { all = (try? await store.demo.artists()) ?? [] }
            artists = all
        case 1:
            var all: [PlaylistRef] = []
            for s in store.all where s.isReady && s.id != DemoSource.sourceID { all += (try? await s.playlists()) ?? [] }
            playlists = all
        case 3:
            var all: [AlbumRef] = []
            for s in store.all where s.isReady && s.id != DemoSource.sourceID {
                if s.id == AppleMusicSource.sourceID { all += (try? await store.appleMusic.libraryAlbums()) ?? [] }
                else { all += (try? await s.recentAlbums(limit: 500)) ?? [] }
            }
            albums = all
        case 4:
            songs = (try? await store.appleMusic.librarySongs()) ?? []
        default:
            await store.local.rescan()
            localTracks = await store.local.allTracks()
        }
    }
}

// MARK: 通用小组件

struct GlassField: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(.white.opacity(0.45)))
                .submitLabel(.search).onSubmit(onSubmit)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5)) }
            }
        }
        .padding(.horizontal, 16).frame(height: 46)
        .liquidGlass(Capsule(), interactive: true)
    }
}

struct FlowChips: View {
    let items: [String]
    let tap: (String) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { w in
                Button { tap(w) } label: {
                    Text(w).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        .padding(.horizontal, 12).frame(height: 32).frame(maxWidth: .infinity)
                        .liquidGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: 发现（Apple Music 排行榜 + 分类）

struct DiscoverPage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @State private var charts: [BrowseShelf] = []
    @State private var genres: [GenreRef] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !SourceStore.shared.appleMusic.isReady {
                    Text("在「设置 → Apple Music」连接你的订阅后，这里显示排行榜和分类。")
                        .font(.footnote).foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity).padding(.top, 40)
                }
                if loading && charts.isEmpty { ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30) }
                if let error { Text(error).font(.footnote).foregroundStyle(.orange).padding(.top, 12) }
                ShelfStack(player: player, shelves: charts, played: played)
                if !genres.isEmpty {
                    SectionHeader(title: "分类")
                    GenreGrid(genres: genres)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .task { if charts.isEmpty { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        let am = SourceStore.shared.appleMusic
        guard am.isReady else { return }
        loading = true; defer { loading = false }
        error = nil
        async let c = am.charts()
        async let g = am.genres()
        do { charts = try await c } catch { self.error = "排行榜取不到：\(error.localizedDescription)" }
        genres = (try? await g) ?? []
    }
}
