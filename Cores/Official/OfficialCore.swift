import Foundation
import MusicKit

// 官方核心：Apple Music（MusicKit）/ Subsonic 服务器 / 本机文件 / 演示，歌词走 LRCLIB。
// 不链接 Coda；没有的能力（评论、多平台收藏、下载、借源、汽水档位音效、聚合今天页…）不声明，界面按能力隐藏。

enum AppCore {
    @MainActor static func make() -> MusicCore { OfficialCore() }
}

/// Apple Music 系统播放器接到 SongPlayer 的外部播放分支上。
extension AppleMusicPlayback: ExternalPlayback {
    var isRunning: Bool { status == .playing }
}

@MainActor
final class OfficialCore: MusicCore {
    /// 官方核心不声明任何平台能力（评论 / 收藏 / 下载 / 借源 / 边下边播 / 登录 / 聚合今天 / 推荐流 / 档位 / 汽水音效 / 平台角标 / 歌单广场 / 扫码登录）：界面一律按能力隐藏。
    static let caps: CoreCapabilities = []
    var capabilities: CoreCapabilities { Self.caps }
    var external: ExternalPlayback? { AppleMusicPlayback.shared }
    private var store: SourceStore { .shared }

    // MARK: 取源

    func prepare(_ song: CoreSong) async throws -> NowSong {
        guard let source = store.source(id: song.provider) else { throw SourceError.notConfigured }
        return try await source.prepare(Track(song))
    }

    func keepPrefetch(_ ids: Set<String>) {}
    func note(_ text: String) { PondLog.w(text) }

    // MARK: 钩子

    func afterLoad(_ song: CoreSong, now: NowSong, off: String?) -> CoreSourceNote { .none }
    func offReason(_ song: CoreSong) -> String? {
        guard let s = store.source(id: song.provider) else { return "这首的音源已移除" }
        return s.isReady ? nil : "\(s.displayName)不可用"
    }
    func queueFilter(_ songs: [CoreSong], start: Int) -> (indices: [Int], start: Int)? {
        (Array(songs.indices), start)
    }
    func blockedNote(_ song: CoreSong) -> String? { offReason(song) }
    func pruneQueue(_ songs: [CoreSong], current: Int) -> (indices: [Int], current: Int) {
        (Array(songs.indices), current)
    }
    func isUsable(_ song: CoreSong) -> Bool { store.source(id: song.provider)?.isReady ?? false }
    func failure(_ error: Error, song: CoreSong) -> CoreFailure {
        CoreFailure(why: error.localizedDescription, settle: false)
    }
    func settle(_ songs: [CoreSong]) async {}

    /// 放不了就跳下一首；连续 3 首放不了停下。
    func failureDecision(_ songs: [CoreSong], at: Int, streak: Int) -> CoreSkipDecision {
        if streak >= 3 { return .stop }
        return at + 1 < songs.count ? .next(at + 1) : .end
    }

    func onPlatformsChanged(_ handler: @escaping @MainActor () -> Void) {}
    func platformsDidChange() {}

    // MARK: 推荐流（官方核心没有）

    var canFeed: Bool { false }
    var defaultScene: CoreFeedScene? { nil }
    func startFeed(_ scene: CoreFeedScene) -> CoreFeedCursor? { nil }
    func nextFeed(_ cursor: CoreFeedCursor, excluding trackIDs: Set<String>) async throws -> (songs: [CoreSong], cursor: CoreFeedCursor) {
        ([], CoreFeedCursor(hasMore: false, payload: cursor.payload))
    }
    var feedStoppedNote: String { "推荐流已停" }
    var feedUnavailableNote: String { "推荐流不可用" }

    // MARK: 秒开缓存（官方核心没有）

    func warmStartPick() -> CoreSong? { nil }
    func warmStartBackup(excluding id: String) -> [CoreSong] { [] }
    func warmSkipOnce(_ id: String) {}
    func warmRemember(_ song: CoreSong, now: NowSong, played: Double) {}

    // MARK: 详情 / 收藏

    func trackInfo(_ song: CoreSong) async -> CoreTrackInfo? { nil }
    func setLiked(_ song: CoreSong, liked: Bool) async throws {}
    func like(_ song: CoreSong, liked: Bool, only platform: String) async -> (applied: Bool, message: String?) { (false, nil) }

    // MARK: 音质 / 音效（官方核心没有汽水档位 / 音效）

    func hasTrackExtras(_ song: CoreSong) -> Bool { false }
    func gears(_ song: CoreSong) async -> [CoreGear] { [] }
    func effectCatalog() async -> CoreEffectCatalog? { nil }
    func smartEffect(_ song: CoreSong) async -> CoreEffectPreset? { nil }
    func gearAllowsEffects(_ gear: String) -> Bool { true }
}
