import Combine
import Foundation

/// 网易云 / QQ / 酷狗 / 波点 的薄转接层。逻辑全部调 Coda 核心现成实现：
/// 扫码走各家 Auth/API + MusicAccountManager；按平台客户端走 UnblockSessionPool（与当前激活平台隔离，
/// 四家可同时用）；播放走各家 playback（自带降档）→ PlaybackSourceResolver.resolve（官方拿不到自动跨平台）。
/// 加密格式（mflac/mgg/kgm/ncm）核心本就不给，这里也不碰。

public struct YDPlatformQR: Sendable {
    public let provider: String
    public let token: String
    /// 要画成二维码的文本；QQ 直接给图片 `image`。
    public let payload: String?
    public let image: Data?
}

/// 某个平台能给的一档音质。rank 越大越好（标准 0 … Hi-Res 4 …）。
public struct YDQualityOffer: Sendable, Hashable {
    public let provider: String
    public let rank: Int
    public let title: String
}

public enum YDPlatformError: LocalizedError {
    case notLoggedIn(String), unsupported, unavailable(String)
    public var errorDescription: String? {
        switch self {
        case .notLoggedIn(let p): return "\(p)还没登录"
        case .unsupported: return "这个平台暂不支持该操作"
        case .unavailable(let why): return why
        }
    }
}

@MainActor
public final class YDPlatforms: ObservableObject {
    public static let shared = YDPlatforms()
    public static let providers = ["netease", "qq", "kugou", "bodian"]

    /// provider → 昵称（只含已登录的平台）。
    @Published public private(set) var nicknames: [String: String] = [:]

    /// song.id → 核心 Track。聚合页（YDAggCore.song）也往这里登记，播放 / 换源 / 红心按 song.id 取回。
    var tracks: [String: Track] = [:]
    private var neteaseLogin: NeteaseClient?
    private var qqLogin: QQMusicAuth?
    private var watch: AnyCancellable?

    private init() {
        refresh()
        watch = MusicAccountManager.shared.$accounts.sink { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    public func isLoggedIn(_ provider: String) -> Bool { nicknames[provider] != nil }

    /// 「自动切换其他平台播放」开关（默认开）。关 = 只用本家官方音源，本家放不了就不放；融合推荐也只收本家能放的歌。
    public static let autoBorrowKey = "autoBorrow"
    nonisolated public static var autoBorrow: Bool { UserDefaults.standard.object(forKey: autoBorrowKey) as? Bool ?? true }

    /// 本家不收费的歌（不是会员 / 付费歌）
    func ownFree(_ song: YDSong) -> Bool {
        guard let t = tracks[song.id] else { return false }
        let fee = t.platformSong?.fee ?? t.fee
        return song.provider == "netease" ? (fee == 0 || fee == 8) : fee == 0
    }

    /// 本家大概率能放：不是会员歌，或账号有会员（会员状态查不到时按能放算，不误删）。
    public func ownPlayable(_ song: YDSong) -> Bool {
        guard let t = tracks[song.id] else { return true }
        let fee = t.platformSong?.fee ?? t.fee
        let paid = song.provider == "netease" ? (fee == 1 || fee == 4) : (fee != 0 && fee != 8)
        guard paid else { return true }
        guard let p = MusicProvider(rawValue: song.provider),
              let m = MusicAccountManager.shared.accounts.first(where: { $0.provider == p })?.membership?.membership
        else { return true }
        return m == .unknown || m.isMember
    }

    /// 刚查出登录失效、已自动退出的平台（App 弹窗提醒重新登录，看完调 `ackExpired`）。
    @Published public private(set) var expired: [String] = []
    private var checking: Set<String> = []

    public func ackExpired() { expired = [] }

    /// 逐家向官方核对登录还在不在；确认失效（不是网络不通）就退出登录并记进 `expired`。
    /// 不信单次播放报错：播放那边只是喊一声，这里再问一遍账号接口才下结论。
    public func checkLogins(_ only: String? = nil) async {
        let manager = MusicAccountManager.shared
        for item in manager.accounts where Self.providers.contains(item.provider.rawValue) && !item.credentials.isEmpty {
            let p = item.provider.rawValue
            if let only, only != p { continue }
            guard checking.insert(p).inserted else { continue }
            defer { checking.remove(p) }
            await manager.refreshStatus(of: item)
            guard manager.validity(for: item) == .invalid else { continue }
            NSLog("YD 登录失效 %@，自动退出", p)
            try? await logout(p)
            if !expired.contains(p) { expired.append(p) }
        }
    }

    /// 播放时官方说「登录失效」：回头核对一下这家。
    func suspectLogin(_ raw: String, _ error: Error) {
        let hit: Bool
        switch error {
        case let e as QQPlaybackError: hit = e == .loginExpired || e == .loginUnrecognized
        case let e as KugouPlaybackError: hit = e == .loginExpired
        case NeteaseAPIError.needLogin: hit = true
        default: hit = false
        }
        guard hit, isLoggedIn(raw) else { return }
        Task { await checkLogins(raw) }
    }

    private func refresh() {
        var next: [String: String] = [:]
        for item in MusicAccountManager.shared.accounts where Self.providers.contains(item.provider.rawValue) && !item.credentials.isEmpty {
            next[item.provider.rawValue] = item.nickname.isEmpty ? item.provider.name : item.nickname
        }
        if next != nicknames { nicknames = next }
    }

    private static func provider(_ raw: String) throws -> MusicProvider {
        guard let p = MusicProvider(rawValue: raw), providers.contains(raw) else { throw YDPlatformError.unsupported }
        return p
    }

    private func credentials(_ p: MusicProvider) -> [String: String]? { UnblockSessionPool.shared.credentials(for: p) }

    private func bodian() throws -> BodianMusicAPI {
        let api = BodianMusicAPI(persistsSession: false)
        if let c = credentials(.bodian) { try api.restore(c) }
        return api
    }

    // MARK: 扫码登录（出码 + 轮询；成功后存进 MusicAccountManager）

    public func startQRLogin(_ raw: String) async throws -> YDPlatformQR {
        switch try Self.provider(raw) {
        case .netease:
            let client = NeteaseClient(configuration: .ephemeral, persistsCookies: false)
            neteaseLogin = client
            let key = try await NeteaseAPI.qrKey(using: client)
            return .init(provider: raw, token: key, payload: NeteaseAPI.qrLoginURL(unikey: key), image: nil)
        case .qq:
            let auth = QQMusicAuth(persistsSession: false)
            qqLogin = auth
            let png = try await auth.fetchQRCode()
            return .init(provider: raw, token: "qq", payload: nil, image: png)
        case .kugou:
            let qr = try await KugouMusicAPI.shared.qrKey()
            return .init(provider: raw, token: qr.key, payload: qr.url, image: nil)
        case .bodian:
            let qr = try await BodianMusicAPI.shared.qrCode()
            return .init(provider: raw, token: qr.key, payload: qr.scanURL.absoluteString, image: nil)
        case .qishui: throw YDPlatformError.unsupported
        }
    }

    public func pollQRLogin(_ qr: YDPlatformQR) async throws -> YDQRState {
        let p = try Self.provider(qr.provider)
        var done: (credentials: [String: String], nickname: String)?
        switch p {
        case .netease:
            guard let client = neteaseLogin else { return .expired }
            let check = try await NeteaseAPI.qrCheck(unikey: qr.token, using: client)
            switch check.code {
            case 800: return .expired
            case 802: return .scanned
            case 803: done = (client.authenticationCookies(), check.nickname ?? "")
            default: return .waiting
            }
        case .qq:
            guard let auth = qqLogin else { return .expired }
            switch try await auth.poll() {
            case .waiting: return .waiting
            case .scanned: return .scanned
            case .expired: return .expired
            case .error(let message): throw YDPlatformError.unavailable(message)
            case .success(let nickname): done = (auth.exportedCredentials, nickname)
            }
        case .kugou:
            switch try await KugouMusicAPI.shared.pollQR(key: qr.token) {
            case .waiting: return .waiting
            case .scanned: return .scanned
            case .expired: return .expired
            case .error(let message): throw YDPlatformError.unavailable(message)
            case .success(let c): done = (c, c["nickname"] ?? "酷狗音乐用户")
            }
        case .bodian:
            switch try await BodianMusicAPI.shared.pollQRCode(qr.token) {
            case .waiting: return .waiting
            case .scanned: return .scanned
            case .expired: return .expired
            case .confirmed(let c): done = (c, c["nickname"] ?? "波点音乐用户")
            }
        case .qishui: throw YDPlatformError.unsupported
        }
        guard let done else { return .waiting }
        let item = try await MusicAccountManager.shared.addAccount(provider: p, credentials: done.credentials, nickname: done.nickname)
        neteaseLogin = nil; qqLogin = nil
        refresh()
        return .loggedIn(nickname: item.nickname)
    }

    public func cancelLogin() { neteaseLogin = nil; qqLogin = nil }

    /// 退出：从核心账号表移除该平台已存账号。
    public func logout(_ raw: String) async throws {
        let p = try Self.provider(raw)
        for item in MusicAccountManager.shared.accounts where item.provider == p {
            try await MusicAccountManager.shared.remove(item)
        }
        refresh()
    }

    // MARK: 搜索

    public func search(_ raw: String, _ keyword: String, limit: Int = 20) async throws -> [YDSong] {
        let p = try Self.provider(raw)
        let found: [Track]
        switch p {
        case .netease:
            let client = UnblockSessionPool.shared.neteaseClient()
            let data = try await client.eapi("/cloudsearch/pc", ["s": keyword, "type": NeteaseAPI.SearchType.songs.rawValue,
                                                                  "limit": limit, "offset": 0, "total": true])
            found = try client.decoded(NeteaseAPI.SearchResponse.self, from: data).result?.songs ?? []
        case .qq: found = try PlatformMusicAPI.shared.tracks(try await UnblockSessionPool.shared.qqAPI().searchSongs(keyword: keyword, limit: limit))
        case .kugou: found = try PlatformMusicAPI.shared.tracks(try await UnblockSessionPool.shared.kugouAPI().searchSongs(keyword: keyword, limit: limit))
        case .bodian: found = try PlatformMusicAPI.shared.tracks(try await bodian().searchSongs(keyword: keyword, limit: limit, offset: 0).songs)
        case .qishui: throw YDPlatformError.unsupported
        }
        return found.map { remember($0, raw) }
    }

    func remember(_ track: Track, _ raw: String) -> YDSong {
        let song = YDSong(id: "\(raw):\(track.id)", provider: raw, trackID: String(track.id), title: track.name,
                          artist: track.artists.map(\.name).filter { !$0.isEmpty }.joined(separator: " / "),
                          album: track.album.name, coverURL: track.album.picUrl.flatMap(URL.init(string:)),
                          duration: TimeInterval(track.durationMS) / 1000)
        tracks[song.id] = track
        return song
    }

    func track(_ song: YDSong) throws -> Track {
        guard let t = tracks[song.id] else { throw MusicProviderError.missingTrack }
        return t
    }

    // MARK: 播放：官方地址（各家自带降档）→ 核心 resolve（拿不到自动跨平台）→ 下载到本地

    public func playableFile(_ song: YDSong) async throws -> URL {
        let track = try track(song)
        let official = await officialURL(track, song.provider)
        let resolution = await PlaybackSourceResolver.resolve(track, official: official)
        guard let url = resolution.url else { throw YDPlatformError.unavailable(resolution.failure.message(for: track)) }
        if resolution.isTrial { throw YDError.previewOnly }
        if url.isFileURL { return url }
        let ext = ["flac", "mp3", "m4a", "ogg", "wav"].first { url.path.lowercased().hasSuffix($0) } ?? "mp3"
        return try await Self.download(url, ext: ext)
    }

    func officialURL(_ track: Track, _ raw: String) async -> PlaybackSourceResolver.Official {
        do {
            switch try Self.provider(raw) {
            case .netease:
                let client = UnblockSessionPool.shared.neteaseClient()
                var trial: SongURLData?
                for level in [AudioQuality.hires, .lossless, .exhigh, .standard] {
                    let data = try await client.eapi("/song/enhance/player/url/v1", ["ids": "[\(track.id)]", "level": level.rawValue, "encodeType": "flac"])
                    guard let s = try client.decoded(NeteaseAPI.SongURLResponse.self, from: data).data.first(where: { $0.id == track.id }) else { continue }
                    guard s.code == nil || s.code == 200, s.url?.isEmpty == false else { trial = trial ?? s; continue }
                    if s.freeTrialInfo == nil { return .init(data: s) }
                    trial = trial ?? s
                }
                return .init(data: trial)
            case .qq:
                guard let song = track.platformSong, let mid = song.qqMid else { throw MusicProviderError.missingTrack }
                let answer = try await UnblockSessionPool.shared.qqAPI().playback(songmid: mid, mediaMid: song.qqMediaMid, quality: .hires)
                guard let r = answer.result else { throw answer.refusal ?? YDError.unavailable }
                return .init(data: try Self.urlData(track, r.url, level: r.quality))
            case .kugou:
                guard let song = track.platformSong else { throw MusicProviderError.missingTrack }
                let answer = try await UnblockSessionPool.shared.kugouAPI().playback(song: song, quality: .hires)
                guard let r = answer.result else { throw answer.refusal ?? YDError.unavailable }
                return .init(data: try Self.urlData(track, r.url, level: r.quality.flatMap { AudioQuality(rawValue: $0.rawValue) }))
            case .bodian:
                guard let ref = track.platformSong?.bodian else { throw MusicProviderError.missingTrack }
                let r = try await bodian().playback(ref, quality: nil)
                return .init(data: try Self.urlData(track, r.url, level: r.quality))
            case .qishui: throw YDPlatformError.unsupported
            }
        } catch {
            suspectLogin(raw, error)
            return .init(error: error)
        }
    }

    private static func urlData(_ track: Track, _ url: String, level: AudioQuality?) throws -> SongURLData {
        var object: [String: Any] = ["id": track.id, "url": url, "br": 0, "size": 0, "fee": 0, "time": track.durationMS, "code": 200]
        if let level { object["level"] = level.rawValue }
        return try PlatformMusicAPI.decode(SongURLData.self, object)
    }

    private static func download(_ url: URL, ext: String) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("YinDuo-Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await URLSession.shared.download(for: request)
        guard let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { throw YDError.unavailable }
        let dest = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    // MARK: 普通 LRC

    public func lyric(_ song: YDSong) async -> String {
        guard let track = try? track(song), let s = track.platformSong else {
            return (try? await neteaseLyric(song)) ?? ""
        }
        switch s.source {
        case .qq:
            let r = try? await UnblockSessionPool.shared.qqAPI().lyric(songmid: s.qqMid ?? "")
            return r?.original ?? ""
        case .kugou: return await UnblockSessionPool.shared.kugouAPI().lyric(song: s)
        case .bodian:
            let r = try? await bodian().lyric(musicID: s.bodian?.musicID ?? "")
            return r?.lrc?.lyric ?? ""
        default: return ""
        }
    }

    private func neteaseLyric(_ song: YDSong) async throws -> String {
        let client = UnblockSessionPool.shared.neteaseClient()
        let data = try await client.eapi("/song/lyric", ["id": song.trackID, "lv": -1, "tv": -1, "rv": -1])
        return try JSONDecoder().decode(LyricResponse.self, from: data).lrc?.lyric ?? ""
    }

    // MARK: 融合用：各平台最高音质 / 按平台点喜欢

    /// 每个已登录（网易/QQ/酷狗 匿名也可查）平台对这首歌能给的最高一档，按音质从高到低排。
    /// 融合播放：取第一个；播不了换下一个。
    public func bestQualities(_ song: YDSong) async -> [YDQualityOffer] {
        guard let track = try? track(song) else { return [] }
        let query = UnblockQuery(track: track)
        let sources: [(String, any UnblockSource)] = [("netease", NeteaseUnblockSource()), ("qq", QQUnblockSource()), ("kugou", KugouUnblockSource())]
        var offers: [YDQualityOffer] = []
        for (raw, source) in sources {
            guard let options = try? await source.qualityOptions(query),
                  let best = options.max(by: { Self.rank($0.quality) < Self.rank($1.quality) }) else { continue }
            offers.append(.init(provider: raw, rank: Self.rank(best.quality), title: best.title))
        }
        return offers.sorted { $0.rank > $1.rank }
    }

    private static func rank(_ q: AudioQuality) -> Int { AudioQuality.allCases.firstIndex(of: q) ?? 0 }

    /// 在指定平台点 / 取消喜欢。歌来自别的平台时先在该平台搜同一首（核心匹配器）。
    public func setLiked(_ song: YDSong, liked: Bool, on raw: String) async throws {
        let p = try Self.provider(raw)
        guard credentials(p) != nil else { throw YDPlatformError.notLoggedIn(p.name) }
        let local = song.provider == raw ? try track(song) : try await match(song, on: raw)
        switch p {
        case .netease:
            let client = UnblockSessionPool.shared.neteaseClient()
            _ = try await client.eapi("/radio/like", ["alg": "itembased", "trackId": String(local.id), "like": liked ? "true" : "false", "time": "3"])
        case .qq:
            guard let s = local.platformSong, let mid = s.qqMid else { throw MusicProviderError.missingTrack }
            try await UnblockSessionPool.shared.qqAPI().like(songID: s.id, songmid: mid, liked: liked)
        case .bodian:
            guard let id = local.platformSong?.bodian?.musicID else { throw MusicProviderError.missingTrack }
            try await bodian().setLiked(musicID: id, liked: liked)
        case .kugou:
            guard let s = local.platformSong, let c = credentials(.kugou) else { throw MusicProviderError.missingTrack }
            KugouMusicAuth.shared.restore(c)
            let lists = try await KugouMusicAPI.shared.userPlaylists()
            guard let list = lists.first(where: { ["我喜欢", "我的喜欢", "我喜欢的音乐", "喜欢的音乐"].contains($0.name) }) else {
                throw YDPlatformError.unavailable("未找到酷狗「我喜欢」歌单")
            }
            if liked { try await KugouMusicAPI.shared.addSongs(listID: list.id, songs: [s]) }
            else { try await KugouMusicAPI.shared.deleteSongs(listID: list.id, songs: [s]) }
        case .qishui: throw YDPlatformError.unsupported
        }
    }

    /// 红心同步到所有已登录平台；返回失败的平台及原因。
    public func setLikedEverywhere(_ song: YDSong, liked: Bool) async -> [String: String] {
        var failures: [String: String] = [:]
        for raw in Self.providers where isLoggedIn(raw) {
            do { try await setLiked(song, liked: liked, on: raw) }
            catch { failures[raw] = error.localizedDescription }
        }
        return failures
    }

    func match(_ song: YDSong, on raw: String) async throws -> Track {
        let results = try await search(raw, "\(song.title) \(song.artist.components(separatedBy: " / ").first ?? "")", limit: 10)
        let query = UnblockQuery(track: try track(song))
        let candidates = results.compactMap { s in tracks[s.id].map {
            UnblockCandidate(title: s.title, artist: s.artist, album: s.album, durationMS: Int(s.duration * 1000), payload: $0)
        } }
        guard let hit = AudioSourceTrackMatcher.best(query, in: candidates) else { throw YDPlatformError.unavailable("该平台没找到同一首") }
        return hit
    }
}

// MARK: 评论：各家自己的评论接口（读评论不要求登录）
extension YDPlatforms {
    /// 这一首在平台 raw 上的评论（song 必须已经是该平台的版本，见 YDAggSource.match）。
    func comments(_ song: YDSong, on raw: String, latest: Bool, offset: Int, limit: Int) async throws -> (items: [YDComment], total: Int, more: Bool) {
        let p = try Self.provider(raw)
        guard let ps = try track(song).platformSong else { throw MusicProviderError.missingTrack }
        func map(_ list: [ProviderSongComment]) -> [YDComment] {
            list.map { YDComment(id: $0.id, nickname: $0.nickname, avatarURL: $0.avatarURL, content: $0.content, likeCount: $0.likedCount, date: $0.time) }
        }
        switch p {
        case .netease:
            let client = UnblockSessionPool.shared.neteaseClient()
            let rid = "R_SO_4_\(ps.id)"
            let path = latest ? "/v1/resource/comments/\(rid)" : "/v1/resource/hotcomments/\(rid)"
            let data = try await client.weapi(path, ["rid": ps.id, "offset": offset, "limit": limit, "beforeTime": 0])
            let page = try client.decoded(SongCommentsPage.self, from: data)
            let list = latest || page.hotComments.isEmpty ? page.comments : page.hotComments
            let items = list.map { YDComment(id: $0.commentId, nickname: $0.user.nickname, avatarURL: $0.user.avatarUrl.flatMap(URL.init(string:)),
                                             content: $0.content, likeCount: $0.likedCount, date: $0.date) }
            return (items, page.total ?? items.count, page.more ?? page.hasMore ?? false)
        case .qq:
            let size = min(limit, 25)
            let api = UnblockSessionPool.shared.qqAPI()
            var sid = ps.id
            if sid <= 0 || sid > 4_000_000_000, let mid = ps.qqMid, !mid.isEmpty { sid = try await api.songID(mid: mid) }
            let page = try await api.comments(songID: sid, limit: size, pagenum: offset / size)
            let items = map(page.comments)
            return (items, page.total, !items.isEmpty && offset + items.count < page.total)
        case .kugou:
            let page = try await UnblockSessionPool.shared.kugouAPI().comments(mixSongID: ps.kugouAlbumAudioId ?? "", hash: ps.kugouHash,
                                                                               page: offset / max(1, limit) + 1, limit: limit)
            let items = map(page.comments)
            return (items, page.total, !items.isEmpty && offset + items.count < page.total)
        case .bodian:
            guard let id = ps.bodian?.musicID else { throw MusicProviderError.missingTrack }
            let page = try await bodian().comments(musicID: id, sort: latest ? .latest : .hot, page: offset / BodianMusicAPI.commentPageSize + 1)
            let items = page.comments.map { YDComment(id: $0.id, nickname: $0.nickname, avatarURL: $0.avatarURL, content: $0.content, likeCount: $0.likedCount, date: $0.time) }
            return (items, page.total, page.more)
        case .qishui: throw YDPlatformError.unsupported
        }
    }
}

// MARK: 胶囊上的数字（非汽水的歌）：评论数、是否已收藏、分享链接
extension YDPlatforms {
    /// 各家公开接口给得出来的就填：评论数（评论接口的 total）、我是否收藏过（已同步的「我喜欢」）、网页分享链接。
    /// 收藏数：网易云、QQ 有公开接口；转发数各家不公开，留 0（胶囊只显示图标）。
    public func trackInfo(_ song: YDSong) async -> YDTrackInfo {
        var info = YDTrackInfo()
        guard let p = try? Self.provider(song.provider), let t = try? track(song), let ps = t.platformSong else { return info }
        switch p {
        case .netease: info.shareURL = URL(string: "https://music.163.com/song?id=\(ps.id)")
        case .qq: info.shareURL = ps.qqMid.flatMap { URL(string: "https://y.qq.com/n/ryqq/songDetail/\($0)") }
        case .kugou: info.shareURL = ps.kugouHash.flatMap { URL(string: "https://www.kugou.com/song/#hash=\($0)") }
        default: break
        }
        info.liked = AggregateMode.shared.likedIDs(of: p).contains(t.id)
        // 收藏（红心）人数：网易云、QQ 有公开接口；酷狗、波点没有
        switch p {
        case .netease:
            if let url = URL(string: "https://music.163.com/api/song/red/count?songId=\(ps.id)"),
               let (data, _) = try? await URLSession.shared.data(for: { var r = URLRequest(url: url); r.setValue("https://music.163.com/", forHTTPHeaderField: "Referer"); return r }()),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let count = (json["data"] as? [String: Any])?["count"] as? Int {
                info.likeCount = count
            }
        case .qq:
            let api = UnblockSessionPool.shared.qqAPI()
            var sid = ps.id
            if sid <= 0 || sid > 4_000_000_000, let mid = ps.qqMid, !mid.isEmpty { sid = (try? await api.songID(mid: mid)) ?? 0 }
            if sid > 0, let n = try? await api.fansCount(songID: sid) { info.likeCount = n }
        default: break
        }
        if let page = try? await comments(song, on: song.provider, latest: true, offset: 0, limit: 1) {
            info.commentCount = page.total
        }
        return info
    }
}
