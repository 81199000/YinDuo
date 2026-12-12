import Foundation

/// 两个核心共用的歌曲模型：字段对应音多核心的 YDSong / 官方核心的 Track 的公共部分。
/// 界面和播放骨架只认它；各核心自己负责和内部类型互转。
struct CoreSong: Identifiable, Hashable, Sendable {
    let id: String
    let provider: String
    let trackID: String
    let title: String
    let artist: String
    let album: String
    let coverURL: URL?
    let duration: TimeInterval
}

/// 推荐流场景（听歌模式 / 默认推荐）。payload 是核心自己的场景对象，界面不碰。
struct CoreFeedScene: Identifiable, Equatable, @unchecked Sendable {
    let id: String
    let title: String
    let payload: Any?
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// 推荐流游标：hasMore 给骨架判断要不要续，payload 由核心解释。
struct CoreFeedCursor: @unchecked Sendable {
    let hasMore: Bool
    let payload: Any
}
