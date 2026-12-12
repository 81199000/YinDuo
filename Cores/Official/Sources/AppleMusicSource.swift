import Foundation
import MusicKit

/// Apple Music 音源（MusicKit 官方接口）：搜索 / 资料库 / 歌单 / 推荐 / 排行榜 / 分类 / 电台 / 播放。
/// 受 DRM 保护的音频由系统播放器渲染，不进池音自己的音频链：没有均衡器、没有音量包络；
/// 歌词 Apple 不给内容，用开放歌词库 LRCLIB 按歌名/歌手/时长补。
@MainActor
final class AppleMusicSource: MusicSource {
    static let sourceID = "applemusic"
    var id: String { Self.sourceID }
    var displayName: String { "Apple Music" }
    var isReady: Bool { MusicAuthorization.currentStatus == .authorized }

    /// 推荐 / 搜索里拿到的电台对象（个人电台不一定能按 id 从目录再取到，所以留着原对象）。
    private(set) var stationCache: [String: Station] = [:]

    /// 授权（首次弹系统授权框）。返回是否已授权。
    @discardableResult
    static func authorize() async -> Bool {
        if MusicAuthorization.currentStatus == .authorized { return true }
        return await MusicAuthorization.request() == .authorized
    }

    /// 当前账号能不能播目录里的歌（要有订阅）。
    static func canPlay() async -> Bool {
        (try? await MusicSubscription.current.canPlayCatalogContent) ?? false
    }

    /// 目录 id（纯数字 / pl. 歌单 / ra. 电台）还是资料库 id（i. 歌 / l. 专辑 / p. 歌单 / r. 歌手）。
    nonisolated static func isCatalogID(_ id: String) -> Bool {
        id.allSatisfy(\.isNumber) || id.hasPrefix("pl.") || id.hasPrefix("ra.")
    }

    // MARK: 转换

    func track(_ s: Song) -> Track {
        Track(sourceID: id, trackID: s.id.rawValue, title: s.title, artist: s.artistName,
              album: s.albumTitle ?? "", coverURL: s.artwork?.url(width: 600, height: 600),
              duration: s.duration ?? 0, trackNumber: s.trackNumber ?? 0)
    }

    /// 资料库里自己上传、云端没匹配上的歌没有播放参数，系统播放器放不了：列表里直接不出现。
    private func playable(_ s: Song) -> Bool { s.playParameters != nil }

    private func tracks(from items: MusicItemCollection<MusicKit.Track>?) -> [Track] {
        (items ?? []).compactMap { t -> Track? in
            if case .song(let s) = t, playable(s) { return track(s) } else { return nil }
        }
    }

    func albumRef(_ a: Album) -> AlbumRef {
        AlbumRef(id: a.id.rawValue, sourceID: id, title: a.title, artist: a.artistName,
                 coverURL: a.artwork?.url(width: 600, height: 600),
                 year: a.releaseDate.map { Calendar.current.component(.year, from: $0) } ?? 0,
                 trackCount: a.trackCount)
    }

    func playlistRef(_ p: Playlist) -> PlaylistRef {
        PlaylistRef(id: p.id.rawValue, sourceID: id, name: p.name,
                    coverURL: p.artwork?.url(width: 600, height: 600), trackCount: 0)
    }

    func artistRef(_ a: Artist) -> ArtistRef {
        ArtistRef(id: a.id.rawValue, sourceID: id, name: a.name, coverURL: a.artwork?.url(width: 600, height: 600), albumCount: 0)
    }

    func item(_ a: Album) -> BrowseItem { BrowseItem(album: albumRef(a)) }
    func item(_ p: Playlist) -> BrowseItem {
        BrowseItem(id: "pl:\(p.id.rawValue)", title: p.name, subtitle: p.curatorName ?? "",
                   coverURL: p.artwork?.url(width: 600, height: 600), target: .playlist(playlistRef(p)))
    }
    func item(_ a: Artist) -> BrowseItem { BrowseItem(artist: artistRef(a)) }
    func item(_ s: Station) -> BrowseItem {
        stationCache[s.id.rawValue] = s
        return BrowseItem(id: "st:\(s.id.rawValue)", title: s.name, subtitle: "电台",
                          coverURL: s.artwork?.url(width: 600, height: 600),
                          target: .station(id: s.id.rawValue, name: s.name, cover: s.artwork?.url(width: 600, height: 600)))
    }

    // MARK: 搜索 / 资料库

    func search(_ query: String, limit: Int) async throws -> [Track] {
        guard await Self.authorize() else { throw SourceError.server("没有 Apple Music 授权") }
        var req = MusicCatalogSearchRequest(term: query, types: [Song.self])
        req.limit = min(limit, 25)
        let resp = try await appleRetrying { try await req.response() }
        return resp.songs.map(track)
    }

    /// 搜索结果里的歌手 / 专辑 / 歌单（歌曲另走 search）。
    func searchExtras(_ query: String) async throws -> [BrowseShelf] {
        guard isReady else { return [] }
        var req = MusicCatalogSearchRequest(term: query, types: [Artist.self, Album.self, Playlist.self])
        req.limit = 15
        let r = try await appleRetrying { try await req.response() }
        return [BrowseShelf(id: "s-artist", title: "歌手", items: r.artists.map(item)),
                BrowseShelf(id: "s-album", title: "专辑", items: r.albums.map(item)),
                BrowseShelf(id: "s-playlist", title: "歌单", items: r.playlists.map(item))]
            .filter { !$0.items.isEmpty }
    }

    func randomTracks(limit: Int) async throws -> [Track] {
        guard isReady else { return [] }
        var req = MusicLibraryRequest<Song>()
        req.limit = 300
        let songs = try await req.response().items.filter(playable)
        return Array(songs.shuffled().prefix(limit)).map(track)
    }

    func recentAlbums(limit: Int) async throws -> [AlbumRef] {
        guard isReady else { return [] }
        var req = MusicLibraryRequest<Album>()
        req.sort(by: \.libraryAddedDate, ascending: false)
        req.limit = limit
        return try await req.response().items.map(albumRef)
    }

    func libraryAlbums() async throws -> [AlbumRef] {
        guard isReady else { return [] }
        var req = MusicLibraryRequest<Album>()
        req.sort(by: \.title, ascending: true)
        req.limit = 1000
        return try await req.response().items.map(albumRef)
    }

    func librarySongs() async throws -> [Track] {
        guard isReady else { return [] }
        var req = MusicLibraryRequest<Song>()
        req.sort(by: \.title, ascending: true)
        req.limit = 3000
        return try await req.response().items.filter(playable).map(track)
    }

    func artists() async throws -> [ArtistRef] {
        guard isReady else { return [] }
        var req = MusicLibraryRequest<Artist>()
        req.sort(by: \.name, ascending: true)
        req.limit = 500
        return try await req.response().items.map(artistRef)
    }

    func albums(of artist: ArtistRef) async throws -> [AlbumRef] {
        try await artistPage(artist).albums
    }

    /// 歌手页：目录歌手 = 热门歌曲 + 专辑；资料库歌手 = 资料库里的专辑。
    func artistPage(_ artist: ArtistRef) async throws -> (songs: [Track], albums: [AlbumRef]) {
        let mid = MusicItemID(artist.id)
        if Self.isCatalogID(artist.id) {
            let req = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: mid)
            guard let a = try await appleRetrying(4, { try await req.response().items.first }) else { return ([], []) }
            let full = try await appleRetrying { try await a.with([.topSongs, .albums]) }
            return ((full.topSongs ?? []).map(track), (full.albums ?? []).map(albumRef))
        }
        var req = MusicLibraryRequest<Artist>()
        req.filter(matching: \.id, equalTo: mid)
        guard let a = try await req.response().items.first else { return ([], []) }
        let full = try await a.with([.albums])
        return ([], (full.albums ?? []).map(albumRef))
    }

    func tracks(of album: AlbumRef) async throws -> [Track] {
        let mid = MusicItemID(album.id)
        if Self.isCatalogID(album.id) {
            let req = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: mid)
            guard let a = try await appleRetrying(4, { try await req.response().items.first }) else { return [] }
            return tracks(from: try await appleRetrying { try await a.with([.tracks]) }.tracks)
        }
        var req = MusicLibraryRequest<Album>()
        req.filter(matching: \.id, equalTo: mid)
        guard let a = try await req.response().items.first else { return [] }
        return tracks(from: try await a.with([.tracks]).tracks)
    }

    func playlists() async throws -> [PlaylistRef] {
        guard isReady else { return [] }
        var req = MusicLibraryRequest<Playlist>()
        req.limit = 300
        return try await req.response().items.map(playlistRef)
    }

    func tracks(of playlist: PlaylistRef) async throws -> [Track] {
        try await playlistDetail(playlist).tracks
    }

    /// 歌单详情：歌曲（目录歌单最多翻 300 首）+ 编辑写的简介。
    func playlistDetail(_ playlist: PlaylistRef) async throws -> (tracks: [Track], note: String?) {
        let mid = MusicItemID(playlist.id)
        let p: Playlist?
        if Self.isCatalogID(playlist.id) {
            let req = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: mid)
            p = try await appleRetrying { try await req.response().items.first }
        } else {
            var req = MusicLibraryRequest<Playlist>()
            req.filter(matching: \.id, equalTo: mid)
            p = try await req.response().items.first
        }
        guard let p else { return ([], nil) }
        let full = try await appleRetrying { try await p.with([.tracks]) }
        var out = tracks(from: full.tracks)
        var batch = full.tracks
        while out.count < 300, let b = batch, b.hasNextBatch, let next = try? await b.nextBatch() {
            out += tracks(from: next)
            batch = next
        }
        return (out, full.standardDescription ?? full.shortDescription)
    }

    // MARK: 推荐 / 排行榜 / 分类

    /// 「为你推荐」：和 Apple Music「主页」同一份个性化推荐，按它给的顺序和分组。
    func recommendations() async throws -> [BrowseShelf] {
        guard isReady else { return [] }
        let r = try await appleRetrying { try await MusicPersonalRecommendationsRequest().response() }
        return r.recommendations.compactMap { rec in
            let items: [BrowseItem] = rec.items.compactMap { it in
                switch it {
                case .album(let a): return item(a)
                case .playlist(let p): return item(p)
                case .station(let s): return item(s)
                @unknown default: return nil
                }
            }
            return items.isEmpty ? nil : BrowseShelf(id: "rec:\(rec.id.rawValue)", title: rec.title ?? "为你推荐", items: items)
        }
    }

    /// 排行榜（全部分类）或某个分类的排行榜。歌曲榜给歌，专辑 / 歌单榜给货架。
    func charts(genreID: String? = nil) async throws -> [BrowseShelf] {
        guard isReady else { return [] }
        var req: MusicCatalogChartsRequest
        if let genreID {
            let g = MusicCatalogResourceRequest<Genre>(matching: \.id, equalTo: MusicItemID(genreID))
            guard let genre = try await appleRetrying(4, { try await g.response().items.first }) else { return [] }
            req = MusicCatalogChartsRequest(genre: genre, types: [Song.self, Album.self, Playlist.self])
        } else {
            req = MusicCatalogChartsRequest(kinds: [.mostPlayed, .dailyGlobalTop, .cityTop],
                                            types: [Song.self, Album.self, Playlist.self])
        }
        req.limit = 50
        let r = try await appleRetrying { try await req.response() }
        var out: [BrowseShelf] = []
        for (i, c) in r.songCharts.enumerated() where !c.items.isEmpty {
            out.append(BrowseShelf(id: "sc\(i):\(c.title)", title: c.title, songs: c.items.map(track)))
        }
        for (i, c) in r.albumCharts.enumerated() where !c.items.isEmpty {
            out.append(BrowseShelf(id: "ac\(i):\(c.title)", title: c.title, items: c.items.map(item)))
        }
        for (i, c) in r.playlistCharts.enumerated() where !c.items.isEmpty {
            out.append(BrowseShelf(id: "pc\(i):\(c.title)", title: c.title, items: c.items.map(item)))
        }
        return out
    }

    /// 一级分类（「音乐」下面那层：华语流行、摇滚、古典…）。
    func genres() async throws -> [GenreRef] {
        guard isReady else { return [] }
        let sf = try await MusicDataRequest.currentCountryCode
        guard let url = URL(string: "https://api.music.apple.com/v1/catalog/\(sf)/genres") else { return [] }
        let r = try await appleRetrying { try await MusicDataRequest(urlRequest: URLRequest(url: url)).response() }
        struct DTO: Decodable {
            struct G: Decodable { let id: String; let attributes: A }
            struct A: Decodable { let name: String; let parentId: String? }
            let data: [G]
        }
        let d = try JSONDecoder().decode(DTO.self, from: r.data)
        return d.data.filter { $0.attributes.parentId == "34" }.map { GenreRef(id: $0.id, name: $0.attributes.name) }
    }

    // MARK: 播放

    func prepare(_ track: Track) async throws -> NowSong {
        guard await Self.authorize() else { throw SourceError.server("没有 Apple Music 授权，请在设置里允许") }
        guard await Self.canPlay() else { throw SourceError.server("这个账号没有 Apple Music 订阅") }
        let cover = await CoverCache.localFile(for: track.coverURL, key: track.id)
        let lrc = await Self.lyrics(title: track.title, artist: track.artist, album: track.album,
                                    duration: track.duration, songID: track.trackID)
        return NowSong(title: track.title, artist: track.artist, coverURL: cover,
                       audio: URL(string: "musickit://song/\(track.trackID)")!, lrc: lrc, externalID: track.trackID,
                       externalDuration: track.duration)
    }

    /// 歌词：Apple 不给内容，用 LRCLIB 补。
    /// 1) 原样歌名/歌手；2) Apple 的英文元数据（中国区把 Lenka 显示成「兰卡」，库里登记的是英文名）；
    /// 3) 去掉括号后缀只按歌名搜，且要求歌名一致、时长 ±2 秒、歌手名对得上。
    static func lyrics(title: String, artist: String, album: String, duration: TimeInterval, songID: String) async -> String {
        let first = await LRCLibClient.syncedLyrics(title: title, artist: artist, album: album, duration: duration)
        if !first.isEmpty { return first }
        var artists = [artist]
        var titles = [title]
        // 社区歌词库里中文歌多按繁体登记（我怀念的 → 我懷念的，孙燕姿 → 孫燕姿）
        let tTitle = LRCLibClient.traditional(title), tArtist = LRCLibClient.traditional(artist)
        if tTitle != title || tArtist != artist {
            titles.append(tTitle); artists.append(tArtist)
            let hant = await LRCLibClient.syncedLyrics(title: tTitle, artist: tArtist, album: "", duration: duration)
            if !hant.isEmpty { return hant }
        }
        // 美区店面的英文歌手名（孙燕姿 → Yanzi Sun / Stefanie Sun 这类）
        if let us = await englishNames(songID: songID, storefront: "us") {
            if !artists.contains(us.artist) { artists.append(us.artist) }
            if !titles.contains(us.title) { titles.append(us.title) }
        }
        if let en = await englishNames(songID: songID) {
            if en.artist != artist { artists.append(en.artist) }
            if en.title != title { titles.append(en.title) }
            if en.artist != artist || en.title != title {
                let second = await LRCLibClient.syncedLyrics(title: en.title, artist: en.artist, album: "", duration: duration)
                if !second.isEmpty { return second }
            }
        }
        return await LRCLibClient.byTitle(titles: titles, artists: artists, duration: duration)
    }

    /// 同一首歌的英文元数据（中国区店面支持 en-GB）。
    static func englishNames(songID: String, storefront: String? = nil) async -> (title: String, artist: String)? {
        guard let here = try? await MusicDataRequest.currentCountryCode else { return nil }
        // 别的店面只认目录 id；资料库 id 只能在本店查
        if storefront != nil, !isCatalogID(songID) { return nil }
        let sf = storefront ?? here
        let path = isCatalogID(songID) ? "/v1/catalog/\(sf)/songs/\(songID)?l=en-US"
                                       : "/v1/me/library/songs/\(songID)/catalog?l=en-GB"
        guard let url = URL(string: "https://api.music.apple.com" + path),
              let r = try? await appleRetrying(3, { try await MusicDataRequest(urlRequest: URLRequest(url: url)).response() })
        else { return nil }
        struct DTO: Decodable {
            struct D: Decodable { let attributes: A }
            struct A: Decodable { let name: String; let artistName: String }
            let data: [D]
        }
        guard let a = (try? JSONDecoder().decode(DTO.self, from: r.data))?.data.first?.attributes else { return nil }
        return (a.name, a.artistName)
    }
}

/// 系统播放器的薄封装。Apple Music 的音频在系统进程里渲染，这里只能控制播放、读进度。
@MainActor
final class AppleMusicPlayback {
    static let shared = AppleMusicPlayback()
    private let mp = ApplicationMusicPlayer.shared

    var currentTime: Double { mp.playbackTime }
    var status: MusicPlayer.PlaybackStatus { mp.state.playbackStatus }
    var debugStatus: String { "\(mp.state.playbackStatus)" }
    /// 电台模式下系统正在放的那首。
    var currentSong: Song? {
        if case .song(let s)? = mp.queue.currentEntry?.item { return s }
        return nil
    }

    /// 装一首并（可选）开始播。目录 id 直接取目录；资料库 id 先在资料库找。
    func load(id: String, autoplay: Bool) async throws {
        let mid = MusicItemID(id)
        PondLog.w("load id=\(id) autoplay=\(autoplay)")
        var song: Song?
        if !AppleMusicSource.isCatalogID(id) {
            var lib = MusicLibraryRequest<Song>()
            lib.filter(matching: \.id, equalTo: mid)
            song = try? await lib.response().items.first
        }
        if song == nil {
            let cat = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: mid)
            song = try await appleRetrying { try await cat.response().items.first }
        }
        guard let song else { throw SourceError.fileMissing }
        guard song.playParameters != nil else { throw SourceError.server("这首是资料库里自己上传的文件，Apple Music 没有可播放的版本") }
        mp.queue = [song]
        try await appleRetrying(3) {
            try await mp.prepareToPlay()
            if autoplay { try await mp.play() }
        }
        PondLog.w("load ok id=\(id) status=\(mp.state.playbackStatus)")
    }

    /// 放电台：系统自己往下续歌，我们只跟着读当前是哪首。
    func playStation(_ station: Station) async throws {
        mp.queue = [station]
        try await appleRetrying(3) {
            try await mp.prepareToPlay()
            try await mp.play()
        }
        PondLog.w("station ok \(station.name) status=\(mp.state.playbackStatus)")
    }

    func play() { Task { try? await mp.play() } }
    func pause() { mp.pause() }
    func seek(_ t: Double) { mp.playbackTime = t }
    func stop() { mp.stop() }
    func skipNext() { Task { try? await mp.skipToNextEntry() } }
    func skipPrevious() { Task { try? await mp.skipToPreviousEntry() } }
}

/// Apple Music 接口偶发 401/空响应（令牌刚换发时），一次失败不该让整首歌放不了：间隔递增重试。
func appleRetrying<T>(_ times: Int = 4, _ op: () async throws -> T) async throws -> T {
    var last: Error?
    for i in 0..<times {
        do { return try await op() } catch {
            if !(Task.isCancelled || (error as NSError).code == NSURLErrorCancelled) { PondLog.w("重试 \(i + 1)/\(times) 失败: \(String("\(error)".prefix(300)).replacingOccurrences(of: "\n", with: " "))") }
            last = error
            // 页面切走 / 任务被取消：不是网络问题，不重试
            if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled
                || (error as NSError).code == NSURLErrorCancelled { throw CancellationError() }
            try? await Task.sleep(for: .milliseconds(400 * (i + 1)))
        }
    }
    throw last ?? SourceError.notConfigured
}
