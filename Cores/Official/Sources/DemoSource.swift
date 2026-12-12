import Foundation

/// 内置演示源：没有 NAS、没有本地歌的人（包括 App Review）也能完整体验鱼池、歌词和播放器。
/// 音频是现场合成的节拍，歌词是原创的几句话，不含任何第三方作品。
@MainActor
final class DemoSource: MusicSource {
    static let sourceID = "demo"
    let id = DemoSource.sourceID
    var displayName: String { "演示" }
    var isReady: Bool { true }

    private static let titles = ["池边晨光", "落水声", "慢游", "月下涟漪", "金鱼的梦", "静水"]
    private static let lyric = """
    [00:02.00]水面轻轻晃动
    [00:06.00]一尾金鱼游过
    [00:10.00]字落进池里
    [00:14.00]涟漪慢慢散开
    [00:18.00]月光铺在水上
    [00:22.00]一切都很安静
    [00:26.00]听，水声在唱
    [00:30.00]这是一首演示曲
    [00:35.00]
    """

    private var wav: URL?

    var tracks: [Track] {
        Self.titles.enumerated().map { i, t in
            Track(sourceID: id, trackID: "\(i)", title: t, artist: "池音演示", album: "演示专辑", duration: 40, trackNumber: i + 1)
        }
    }

    func search(_ query: String, limit: Int) async throws -> [Track] {
        let q = query.lowercased()
        return tracks.filter { $0.title.contains(q) || $0.artist.lowercased().contains(q) }
    }

    func randomTracks(limit: Int) async throws -> [Track] { Array(tracks.shuffled().prefix(limit)) }

    func artists() async throws -> [ArtistRef] { [ArtistRef(id: "demo", sourceID: id, name: "池音演示", coverURL: nil, albumCount: 1)] }
    func albums(of artist: ArtistRef) async throws -> [AlbumRef] {
        [AlbumRef(id: "demo", sourceID: id, title: "演示专辑", artist: "池音演示", coverURL: nil, year: 0, trackCount: tracks.count)]
    }
    func tracks(of album: AlbumRef) async throws -> [Track] { tracks }

    func prepare(_ track: Track) async throws -> NowSong {
        if wav == nil || !FileManager.default.fileExists(atPath: wav!.path) {
            wav = try await Task.detached(priority: .userInitiated) { try PondBeatDemo.makeWAV() }.value
        }
        return NowSong(title: track.title, artist: track.artist, coverURL: track.coverURL, audio: wav!, lrc: Self.lyric)
    }
}
