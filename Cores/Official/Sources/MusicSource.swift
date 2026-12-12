import Foundation

/// 音源：音乐从哪来。播放器和界面只认这个协议，不知道具体是 NAS 还是本地文件。
@MainActor
protocol MusicSource: AnyObject {
    var id: String { get }
    var displayName: String { get }
    /// 能不能用（Subsonic 要已配置并连得上；本地文件要已授权文件夹）
    var isReady: Bool { get }

    func search(_ query: String, limit: Int) async throws -> [Track]
    func randomTracks(limit: Int) async throws -> [Track]
    func recentAlbums(limit: Int) async throws -> [AlbumRef]
    func artists() async throws -> [ArtistRef]
    func albums(of artist: ArtistRef) async throws -> [AlbumRef]
    func tracks(of album: AlbumRef) async throws -> [Track]
    func playlists() async throws -> [PlaylistRef]
    func tracks(of playlist: PlaylistRef) async throws -> [Track]

    /// 把一首歌变成播放器能直接读的本地文件 + 歌词 + 封面。
    func prepare(_ track: Track) async throws -> NowSong
}

enum SourceError: LocalizedError {
    case notConfigured
    case unreachable(String)
    case server(String)
    case badResponse
    case fileMissing

    var errorDescription: String? {
        switch self {
        case .notConfigured: "还没添加音乐来源"
        case .unreachable(let m): "连不上服务器：\(m)"
        case .server(let m): "服务器返回错误：\(m)"
        case .badResponse: "服务器返回的内容看不懂"
        case .fileMissing: "文件找不到了"
        }
    }
}

/// 没实现的浏览能力给空结果，各音源只覆盖自己支持的。
extension MusicSource {
    func randomTracks(limit: Int) async throws -> [Track] { [] }
    func recentAlbums(limit: Int) async throws -> [AlbumRef] { [] }
    func artists() async throws -> [ArtistRef] { [] }
    func albums(of artist: ArtistRef) async throws -> [AlbumRef] { [] }
    func tracks(of album: AlbumRef) async throws -> [Track] { [] }
    func playlists() async throws -> [PlaylistRef] { [] }
    func tracks(of playlist: PlaylistRef) async throws -> [Track] { [] }
}

/// 封面落本地（上半屏虚化背景、水底封面都只读本地文件）。
enum CoverCache {
    static func localFile(for url: URL?, key: String? = nil) async -> URL? {
        guard let url else { return nil }
        if url.isFileURL { return url }
        let name = "cover-\(WarmName.safe(key ?? url.absoluteString)).jpg"
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        try? data.write(to: dest)
        return dest
    }
}

enum WarmName {
    /// 任意字符串 → 安全文件名（字母数字 + FNV-1a 防撞）。
    static func safe(_ s: String) -> String {
        let clean = String(s.unicodeScalars.map { u -> Character in
            let ok = u.value < 128 && (CharacterSet.alphanumerics.contains(u) || u == "_" || u == "-")
            return ok ? Character(u) : "_"
        }.prefix(60))
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return clean + "-" + String(h, radix: 16)
    }
}
