import CryptoKit
import Foundation

/// Subsonic 兼容服务器（Navidrome / Airsonic / Gonic / Jellyfin 的 Subsonic 插件等）的连接配置。
/// 密码只存在本机钥匙串，不落 UserDefaults、不上传。
struct SubsonicConfig: Codable, Equatable {
    var name: String
    var baseURL: String       // 如 http://nas.local:4533
    var username: String
    var id: String { "subsonic-" + WarmName.safe(baseURL + "|" + username) }
}

@MainActor
final class SubsonicSource: MusicSource {
    let config: SubsonicConfig
    private let password: String
    private let session: URLSession

    var id: String { config.id }
    var displayName: String { config.name.isEmpty ? config.baseURL : config.name }
    var isReady: Bool { !config.baseURL.isEmpty && !config.username.isEmpty }

    init(config: SubsonicConfig, password: String) {
        self.config = config
        self.password = password
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: c)
    }

    // MARK: 请求

    /// 鉴权参数：token = md5(密码 + 随机盐)，密码不走网络。
    private func authItems() -> [URLQueryItem] {
        let salt = String((0..<8).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        let token = Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
        return [.init(name: "u", value: config.username), .init(name: "t", value: token), .init(name: "s", value: salt),
                .init(name: "v", value: "1.16.1"), .init(name: "c", value: "PondPlayer"), .init(name: "f", value: "json")]
    }

    func url(_ endpoint: String, _ items: [URLQueryItem] = []) throws -> URL {
        let base = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard var c = URLComponents(string: base + "/rest/" + endpoint) else { throw SourceError.notConfigured }
        c.queryItems = authItems() + items
        guard let u = c.url else { throw SourceError.notConfigured }
        return u
    }

    private func json(_ endpoint: String, _ items: [URLQueryItem] = []) async throws -> [String: Any] {
        let u = try url(endpoint, items)
        let data: Data
        do { (data, _) = try await session.data(from: u) }
        catch { throw SourceError.unreachable(error.localizedDescription) }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = root["subsonic-response"] as? [String: Any] else { throw SourceError.badResponse }
        if (body["status"] as? String) != "ok" {
            let msg = (body["error"] as? [String: Any])?["message"] as? String ?? "未知错误"
            throw SourceError.server(msg)
        }
        return body
    }

    /// 连通性检测（添加服务器时用）。
    func ping() async throws { _ = try await json("ping") }

    // MARK: 解析

    private func coverURL(_ id: Any?) -> URL? {
        guard let id = id as? String, !id.isEmpty else { return nil }
        return try? url("getCoverArt", [.init(name: "id", value: id), .init(name: "size", value: "800")])
    }

    private func track(_ d: [String: Any]) -> Track? {
        guard let tid = d["id"] as? String, let title = d["title"] as? String else { return nil }
        return Track(sourceID: id, trackID: tid, title: title, artist: d["artist"] as? String ?? "",
                     album: d["album"] as? String ?? "", coverURL: coverURL(d["coverArt"]),
                     duration: (d["duration"] as? Double) ?? Double(d["duration"] as? Int ?? 0),
                     trackNumber: d["track"] as? Int ?? 0, albumID: d["albumId"] as? String)
    }

    private func album(_ d: [String: Any]) -> AlbumRef? {
        guard let aid = d["id"] as? String else { return nil }
        return AlbumRef(id: aid, sourceID: id, title: (d["name"] as? String) ?? (d["title"] as? String) ?? "",
                        artist: d["artist"] as? String ?? "", coverURL: coverURL(d["coverArt"]),
                        year: d["year"] as? Int ?? 0, trackCount: d["songCount"] as? Int ?? 0)
    }

    /// Subsonic 在只有一个元素时有的实现会给对象而不是数组：统一成数组。
    private func list(_ any: Any?) -> [[String: Any]] {
        if let a = any as? [[String: Any]] { return a }
        if let d = any as? [String: Any] { return [d] }
        return []
    }

    // MARK: MusicSource

    func search(_ query: String, limit: Int) async throws -> [Track] {
        let body = try await json("search3", [.init(name: "query", value: query), .init(name: "songCount", value: "\(limit)"),
                                              .init(name: "artistCount", value: "0"), .init(name: "albumCount", value: "0")])
        let r = body["searchResult3"] as? [String: Any]
        return list(r?["song"]).compactMap(track)
    }

    func randomTracks(limit: Int) async throws -> [Track] {
        let body = try await json("getRandomSongs", [.init(name: "size", value: "\(limit)")])
        return list((body["randomSongs"] as? [String: Any])?["song"]).compactMap(track)
    }

    func recentAlbums(limit: Int) async throws -> [AlbumRef] {
        let body = try await json("getAlbumList2", [.init(name: "type", value: "newest"), .init(name: "size", value: "\(limit)")])
        return list((body["albumList2"] as? [String: Any])?["album"]).compactMap(album)
    }

    func artists() async throws -> [ArtistRef] {
        let body = try await json("getArtists")
        let indexes = list((body["artists"] as? [String: Any])?["index"])
        return indexes.flatMap { list($0["artist"]) }.compactMap { d in
            guard let aid = d["id"] as? String, let name = d["name"] as? String else { return nil }
            return ArtistRef(id: aid, sourceID: id, name: name, coverURL: coverURL(d["coverArt"]), albumCount: d["albumCount"] as? Int ?? 0)
        }
    }

    func albums(of artist: ArtistRef) async throws -> [AlbumRef] {
        let body = try await json("getArtist", [.init(name: "id", value: artist.id)])
        return list((body["artist"] as? [String: Any])?["album"]).compactMap(album)
    }

    func tracks(of album: AlbumRef) async throws -> [Track] {
        let body = try await json("getAlbum", [.init(name: "id", value: album.id)])
        return list((body["album"] as? [String: Any])?["song"]).compactMap(track)
    }

    func playlists() async throws -> [PlaylistRef] {
        let body = try await json("getPlaylists")
        return list((body["playlists"] as? [String: Any])?["playlist"]).compactMap { d in
            guard let pid = d["id"] as? String, let name = d["name"] as? String else { return nil }
            return PlaylistRef(id: pid, sourceID: id, name: name, coverURL: coverURL(d["coverArt"]), trackCount: d["songCount"] as? Int ?? 0)
        }
    }

    func tracks(of playlist: PlaylistRef) async throws -> [Track] {
        let body = try await json("getPlaylist", [.init(name: "id", value: playlist.id)])
        return list((body["playlist"] as? [String: Any])?["entry"]).compactMap(track)
    }

    /// 取音频：下载原文件到临时目录（EffectPlayer 要本地文件）；歌词优先服务器给的，没有就空。
    func prepare(_ track: Track) async throws -> NowSong {
        async let lyric = lyrics(for: track)
        async let cover = CoverCache.localFile(for: track.coverURL, key: track.coverURL?.absoluteString.components(separatedBy: "id=").last)
        let file = try await download(track)
        return NowSong(title: track.title, artist: track.artist, coverURL: await cover, audio: file, lrc: await lyric)
    }

    private func download(_ track: Track) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PondPlayer-Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = try url("download", [.init(name: "id", value: track.trackID)])
        let (tmp, resp) = try await session.download(from: u)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw SourceError.badResponse }
        // 服务器按原格式给；扩展名从 Content-Type / 文件名猜，AVAudioFile 靠内容识别，扩展名只用于音质标签
        let ext = Self.extensionFor(resp as? HTTPURLResponse)
        let dest = dir.appendingPathComponent(WarmName.safe(track.id) + "." + ext)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    private static func extensionFor(_ r: HTTPURLResponse?) -> String {
        if let cd = r?.value(forHTTPHeaderField: "Content-Disposition"),
           let name = cd.components(separatedBy: "filename=").last?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ;")),
           let e = name.split(separator: ".").last, e.count <= 5 { return String(e).lowercased() }
        switch r?.value(forHTTPHeaderField: "Content-Type") ?? "" {
        case let t where t.contains("flac"): return "flac"
        case let t where t.contains("mpeg"): return "mp3"
        case let t where t.contains("mp4"), let t where t.contains("m4a"): return "m4a"
        case let t where t.contains("ogg"): return "ogg"
        case let t where t.contains("wav"): return "wav"
        default: return "mp3"
        }
    }

    /// getLyricsBySongId（OpenSubsonic 扩展，带时间轴）→ 退回 getLyrics（纯文本，无时间轴，不能当 LRC）。
    private func lyrics(for track: Track) async -> String {
        if let body = try? await json("getLyricsBySongId", [.init(name: "id", value: track.trackID)]),
           let lists = (body["lyricsList"] as? [String: Any])?["structuredLyrics"] {
            let best = list(lists).first { ($0["synced"] as? Bool) == true } ?? list(lists).first
            if let best, (best["synced"] as? Bool) == true {
                return list(best["line"]).compactMap { l -> String? in
                    guard let ms = l["start"] as? Int ?? (l["start"] as? Double).map(Int.init), let text = l["value"] as? String else { return nil }
                    return String(format: "[%02d:%05.2f]%@", ms / 60000, Double(ms % 60000) / 1000, text)
                }.joined(separator: "\n")
            }
        }
        return ""
    }
}
