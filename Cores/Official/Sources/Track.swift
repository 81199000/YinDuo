import Foundation

/// 一首歌。只描述「是什么」，不含怎么取音频——取音频由 `MusicSource` 按 `sourceID` 负责。
struct Track: Identifiable, Hashable, Sendable, Codable {
    /// 全局唯一：`<sourceID>:<sourceTrackID>`
    let id: String
    /// 来自哪个音源（本地 / Subsonic 服务器 / 演示）
    let sourceID: String
    /// 音源内部的歌曲 id
    let trackID: String
    let title: String
    let artist: String
    let album: String
    let coverURL: URL?
    let duration: TimeInterval
    /// 专辑内曲号，0 = 未知
    var trackNumber: Int = 0
    /// 所属专辑在音源里的 id（有就能直接跳专辑页）
    var albumID: String?

    init(sourceID: String, trackID: String, title: String, artist: String, album: String = "",
         coverURL: URL? = nil, duration: TimeInterval = 0, trackNumber: Int = 0, albumID: String? = nil) {
        self.id = "\(sourceID):\(trackID)"
        self.sourceID = sourceID
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.coverURL = coverURL
        self.duration = duration
        self.trackNumber = trackNumber
        self.albumID = albumID
    }

    /// 兼容旧界面代码里的 `provider` 叫法。
    var provider: String { sourceID }
}

// 官方核心 Track ↔ 两核共用的 CoreSong（id 同为 `<sourceID>:<trackID>`，provider = sourceID）。
extension CoreSong {
    init(_ t: Track) {
        self.init(id: t.id, provider: t.sourceID, trackID: t.trackID, title: t.title, artist: t.artist,
                  album: t.album, coverURL: t.coverURL, duration: t.duration)
    }
}

extension Track {
    init(_ s: CoreSong) {
        self.init(sourceID: s.provider, trackID: s.trackID, title: s.title, artist: s.artist, album: s.album,
                  coverURL: s.coverURL, duration: s.duration)
    }
}

/// 专辑 / 歌手 / 歌单的轻量描述，用于音乐库浏览。
struct AlbumRef: Identifiable, Hashable, Sendable {
    let id: String
    let sourceID: String
    let title: String
    let artist: String
    let coverURL: URL?
    let year: Int
    let trackCount: Int
}

struct ArtistRef: Identifiable, Hashable, Sendable {
    let id: String
    let sourceID: String
    let name: String
    let coverURL: URL?
    let albumCount: Int
}

struct PlaylistRef: Identifiable, Hashable, Sendable {
    let id: String
    let sourceID: String
    let name: String
    let coverURL: URL?
    let trackCount: Int
}

extension Track {
    /// 演示 / 自检用：不依赖任何音源就能造一首。
    static func demo(index: Int, title: String, artist: String, album: String, cover: URL?) -> Track {
        Track(sourceID: "demo", trackID: "\(index)", title: title, artist: artist, album: album,
              coverURL: cover, duration: 40, trackNumber: index + 1)
    }

    static func local(id: String, provider: String, title: String, artist: String, duration: TimeInterval) -> Track {
        Track(sourceID: provider, trackID: id, title: title, artist: artist, duration: duration)
    }
}

/// 分类（Apple Music 的流派）。
struct GenreRef: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

/// 货架上的一张卡：专辑 / 歌单 / 歌手 / 电台。点开去哪由 target 决定。
enum BrowseTarget: Hashable, Sendable {
    case album(AlbumRef)
    case playlist(PlaylistRef)
    case artist(ArtistRef)
    case station(id: String, name: String, cover: URL?)
}

struct BrowseItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let coverURL: URL?
    let target: BrowseTarget

    var isArtist: Bool { if case .artist = target { true } else { false } }
}

extension BrowseItem {
    init(album a: AlbumRef) {
        self.init(id: "al:\(a.sourceID):\(a.id)", title: a.title, subtitle: a.artist, coverURL: a.coverURL, target: .album(a))
    }
    init(artist a: ArtistRef) {
        self.init(id: "ar:\(a.sourceID):\(a.id)", title: a.name, subtitle: "歌手", coverURL: a.coverURL, target: .artist(a))
    }
    init(playlist p: PlaylistRef) {
        self.init(id: "pl:\(p.sourceID):\(p.id)", title: p.name, subtitle: p.trackCount > 0 ? "\(p.trackCount) 首" : "歌单",
                  coverURL: p.coverURL, target: .playlist(p))
    }
}

/// 一排内容：卡片货架（items）或歌曲榜（songs）。
struct BrowseShelf: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    var items: [BrowseItem] = []
    var songs: [Track] = []
}
