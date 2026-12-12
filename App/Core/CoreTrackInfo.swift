import Foundation

/// 当前歌曲详情（作词作曲 / 计数 / 是否喜欢 / 分享链接 / 专辑），字段与 YDTrackInfo 一一对应。
struct CoreTrackInfo: Sendable, Equatable {
    var lyricist: String = ""
    var composer: String = ""
    var liked: Bool = false
    var likeCount: Int = 0
    var commentCount: Int = 0
    var shareCount: Int = 0
    /// 平台标注的最高音质，例如「Hi-Res」「无损」「极高」。
    var bestQuality: String = ""
    var shareURL: URL?
    /// 高光片段（副歌）起点 / 时长，秒。
    var chorusStart: Double?
    var chorusDuration: Double?
    var albumName: String = ""
    var albumCover: URL?
    var releaseDate: Date?
    var albumTrackCount: Int = 0
    var genre: String = ""
    var playCount: Int = 0
}
