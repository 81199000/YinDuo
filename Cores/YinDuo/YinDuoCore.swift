import CodaCore
import Combine
import Foundation

// 音多核心：把 CodaCore（YinDuoBridge）+ App 里的聚合取源接到 MusicCore 协议上。
// 下一步整体搬到 Cores/YinDuo/；ChiYin target 不编这个文件。

extension CoreSong {
    init(_ s: YDSong) {
        self.init(id: s.id, provider: s.provider, trackID: s.trackID, title: s.title, artist: s.artist,
                  album: s.album, coverURL: s.coverURL, duration: s.duration)
    }
    /// 还原成核心内部的 YDSong（字段原样）。
    var yd: YDSong {
        YDSong.restored(id: id, provider: provider, trackID: trackID, title: title, artist: artist,
                        album: album, coverURL: coverURL, duration: duration)
    }
}

extension CoreTrackInfo {
    init(_ i: YDTrackInfo) {
        self.init(lyricist: i.lyricist, composer: i.composer, liked: i.liked, likeCount: i.likeCount,
                  commentCount: i.commentCount, shareCount: i.shareCount, bestQuality: i.bestQuality,
                  shareURL: i.shareURL, chorusStart: i.chorusStart, chorusDuration: i.chorusDuration,
                  albumName: i.albumName, albumCover: i.albumCover, releaseDate: i.releaseDate,
                  albumTrackCount: i.albumTrackCount, genre: i.genre, playCount: i.playCount)
    }
}

extension CoreGear {
    init(_ g: YDGear) {
        self.init(key: g.key, title: g.title, subtitle: g.subtitle, codec: g.codec, bitrate: g.bitrate, isPremium: g.isPremium)
    }
}

extension CoreEffectPreset {
    init(_ p: YDEffectPreset) { self.init(key: p.key, title: p.title, subtitle: p.subtitle, json: p.effect.json) }
    /// 这首歌单独调校的智能音效（标题沿用通用版）。
    init(smart fx: YDAudioEffect) { self.init(key: "intelligent", title: "智能音效", subtitle: "跟随曲风智能适配", json: fx.json) }
}

extension CoreFeedScene {
    init(_ s: YDScene) { self.init(id: s.id, title: s.title, payload: s) }
    var yd: YDScene? { payload as? YDScene }
}

enum AppCore {
    @MainActor static func make() -> MusicCore { YinDuoCore() }
}

@MainActor
final class YinDuoCore: MusicCore {
    static let caps: CoreCapabilities = [.comments, .like, .likeOnePlatform, .download, .borrow, .streaming, .login,
                                         .aggregateToday, .feed, .gears, .qishuiEffects, .platformBadge, .explore, .lanLogin]
    var capabilities: CoreCapabilities { Self.caps }
    private var platformWatch: AnyCancellable?
    private var agg: YDAggCore { .shared }
    private var offline: YDAggOffline { .shared }

    // MARK: 取源

    func prepare(_ song: CoreSong) async throws -> NowSong {
        let yd = song.yd
        if song.provider == "demo", let t = FoldFlowDemo.prepare(song) { return try await t.value }
        return try await AggPlayback.load(yd)   // 聚合④：音质优先选源，放不了换下一家（关 aggUI 回 PlatformSources）
    }

    func keepPrefetch(_ ids: Set<String>) { StreamingAudio.keep(ids) }
    func note(_ text: String) { StreamingAudio.note(text) }

    // MARK: 钩子

    func afterLoad(_ song: CoreSong, now: NowSong, off: String?) -> CoreSourceNote {
        let shortName = { (x: String) in PlatformBrand.name(x).replacingOccurrences(of: "音乐", with: "") }
        let keyOf = { (name: String) in PlatformBrand.order.first { PlatformBrand.name($0) == name || shortName($0) == name } }
        let usingP = AggPlayback.shared.using[song.id]?.platform
        let fromStore = usingP == "cache" || usingP == "local"
        if let b = (now.stream as? StreamingAudio)?.borrowed { MembershipHint.remember(song.id, from: b.from, reason: b.reason) }
        else if !fromStore, now.stream != nil { MembershipHint.remember(song.id, from: nil, reason: nil) }
        var lender: (key: String?, reason: String?)? = nil
        if let b = (now.stream as? StreamingAudio)?.borrowed ?? (fromStore && now.stream == nil ? MembershipHint.recalled(song.id) : nil) {
            lender = (keyOf(b.from), b.reason)
        } else if let off, let p = usingP, p != song.provider {
            return .notice("\(off)，已改用\(AggSourceText.short(p))")
        } else if let p = usingP, p != song.provider, !fromStore {
            lender = (p, AggPlayback.shared.ownFailure[song.id])
        }
        guard let lender else { return .none }
        // 官方只说「没给地址」但这首是会员歌、账号又没会员 → 照实说没会员
        var chip = MembershipHint.chip(lender.reason)
        if ["没给地址", "官方没给音源", "无播放权限"].contains(chip), !YDPlatforms.shared.ownPlayable(song.yd) { chip = "无会员" }
        let flash = PlatformBrand.name(song.provider) + chip
        let note = MembershipHint.borrowed(own: song.provider, from: lender.key.map { PlatformBrand.name($0) } ?? "别家", reason: lender.reason)
        NSLog("YD 胶囊 %@ ← 原因 %@", flash, lender.reason ?? "nil")
        return .borrowed(key: lender.key, flash: flash, note: note)
    }

    func offReason(_ song: CoreSong) -> String? { offline.offReason(song.yd) }

    func queueFilter(_ songs: [CoreSong], start: Int) -> (indices: [Int], start: Int)? {
        YDAggPlayability.keepInQueue(songs.map { offline.state($0.yd) }, start: start)
    }

    func blockedNote(_ song: CoreSong) -> String? { offline.state(song.yd).note }

    func pruneQueue(_ songs: [CoreSong], current: Int) -> (indices: [Int], current: Int) {
        YDAggPlayability.pruneQueue(songs.map { offline.state($0.yd) }, current: current)
    }

    func isUsable(_ song: CoreSong) -> Bool {
        YDAggPlayability.usable(song.provider, lit: agg.platforms, aggregate: YDAggCore.allPlatforms)
    }

    func failure(_ error: Error, song: CoreSong) -> CoreFailure {
        CoreFailure(why: MembershipHint.failed(error.localizedDescription, provider: song.provider),
                    settle: error is YDAggUnavailable)
    }

    func settle(_ songs: [CoreSong]) async { await offline.settleAll(songs.map(\.yd)) }

    func failureDecision(_ songs: [CoreSong], at: Int, streak: Int) -> CoreSkipDecision {
        let offline = offline
        let d = YDAggPlayability.afterFailure(at: at, count: songs.count, streak: streak) {
            if case .blocked = offline.state(songs[$0].yd) { return true } else { return false }
        }
        switch d {
        case .next(let j): return .next(j)
        case .stop: return .stop
        case .end: return .end
        }
    }

    func onPlatformsChanged(_ handler: @escaping @MainActor () -> Void) {
        platformWatch = agg.$platforms.dropFirst().removeDuplicates()
            .sink { _ in Task { @MainActor in handler() } }
    }

    func platformsDidChange() { AggPlayback.shared.dropUnlit(agg.platforms) }

    // MARK: 推荐流

    var canFeed: Bool { agg.isActive("qishui") }
    var defaultScene: CoreFeedScene? { CoreFeedScene(YDQishui.defaultScene) }

    /// 默认推荐一轮只有十几首：用完接「新鲜」「熟悉」。用户自己挑的场景不串味，只重开它自己。
    func feedAlternates(_ scene: CoreFeedScene) async -> [CoreFeedScene] {
        guard scene.id == YDQishui.defaultScene.id, let all = try? await YDQishui.shared.scenes() else { return [scene] }
        return ["fresh", "familiar"].compactMap { id in all.first { $0.id == id }.map { CoreFeedScene($0) } } + [scene]
    }

    /// 融合推荐：第 0 批 = 融合日推 + 新歌热播，之后每批一张：推荐歌单 → 电台 → 榜单（今天页同一份数据）。
    /// 只登了汽水时没有推荐歌单，靠电台和榜单接。
    /// 用户自己挑的场景不垫。
    func feedFiller(_ scene: CoreFeedScene, turn: Int) async -> [CoreSong]? {
        guard scene.id == YDQishui.defaultScene.id else { return nil }
        let today = YDAggToday.shared
        func sources() -> [YDAggList] {
            today.fusionPlaylists + today.blocks.flatMap { $0.shelves.filter { $0.id.hasSuffix(":radios") }.flatMap(\.lists) } + today.blocks.flatMap(\.charts)
        }
        if sources().isEmpty { await today.load(force: false) }
        let songs: [CoreSong]
        if turn == 0 {
            songs = (today.mergedDaily + today.fusionSongs).map(CoreSong.init)
        } else {
            let lists = sources()
            guard lists.indices.contains(turn - 1) else { return nil }
            songs = ((try? await today.songs(of: lists[turn - 1])) ?? []).map(CoreSong.init)
        }
        return songs.filter { blockedNote($0) == nil }
    }

    /// 没登汽水时点播放：融合日推 + 新歌热播
    func idleSongs() async -> [CoreSong] {
        guard !agg.platforms.isEmpty else { return [] }
        let today = YDAggToday.shared
        if today.mergedDaily.isEmpty { await today.load(force: false) }
        return (today.mergedDaily + today.fusionSongs).map(CoreSong.init).filter { blockedNote($0) == nil }
    }
    var idleEmptyNote: String { agg.platforms.isEmpty ? "请先登录音乐平台" : "推荐没拉到，请重试" }

    func startFeed(_ scene: CoreFeedScene) -> CoreFeedCursor? {
        guard let s = scene.yd else { return nil }
        let c = YDQishui.shared.startFeed(s)
        return CoreFeedCursor(hasMore: c.hasMore, payload: c)
    }

    func nextFeed(_ cursor: CoreFeedCursor, excluding trackIDs: Set<String>) async throws -> (songs: [CoreSong], cursor: CoreFeedCursor) {
        guard let c = cursor.payload as? YDFeedCursor else { return ([], CoreFeedCursor(hasMore: false, payload: cursor.payload)) }
        let (songs, next) = try await YDQishui.shared.nextFeed(c, excluding: trackIDs)
        return (songs.map(CoreSong.init), CoreFeedCursor(hasMore: next.hasMore, payload: next))
    }

    var feedStoppedNote: String { offline.offReasonFor("qishui").map { "\($0)，推荐流已停" } ?? "推荐流已停" }
    var feedUnavailableNote: String { "汽水未登录，推荐流不可用" }

    // MARK: 秒开缓存

    func warmStartPick() -> CoreSong? { WarmCache.shared.startPick().map(CoreSong.init) }
    func warmStartBackup(excluding id: String) -> [CoreSong] { WarmCache.shared.startBackup(excluding: id).map(CoreSong.init) }
    func warmSkipOnce(_ id: String) { WarmCache.shared.skipOnce(id) }
    func warmRemember(_ song: CoreSong, now: NowSong, played: Double) {
        let platform = AggPlayback.shared.using[song.id]?.platform ?? song.provider
        WarmCache.shared.remember(song.yd, now: now, platform: platform, played: played)
    }

    // MARK: 详情 / 收藏

    func trackInfo(_ song: CoreSong) async -> CoreTrackInfo? {
        // 其他平台：只拉胶囊上能拿到的数字（评论数 / 是否已收藏 / 分享链接）
        if song.provider != "qishui" { return CoreTrackInfo(await YDPlatforms.shared.trackInfo(song.yd)) }
        guard agg.isActive("qishui") else { return nil }   // 汽水退出后不再拉详情 / 档位
        return CoreTrackInfo(await YDQishui.shared.trackInfo(song.yd))
    }

    func setLiked(_ song: CoreSong, liked: Bool) async throws {
        try await AggPlayback.shared.like(song.yd, liked: liked)   // 聚合④：同步到所有已登录平台
    }

    func like(_ song: CoreSong, liked target: Bool, only platform: String) async -> (applied: Bool, message: String?) {
        let r = await AggPlayback.shared.like(song.yd, liked: target, only: platform)
        let name = PlatformBrand.name(platform)
        if !r.ok.isEmpty { return (true, target ? "已在\(name)收藏" : "已在\(name)取消收藏") }
        if !r.missing.isEmpty { return (false, "\(name)没有这首") }
        if let why = r.failed.first?.value { return (false, "\(name)收藏失败：\(why)") }
        return (false, nil)
    }

    // MARK: 音质 / 音效

    /// 汽水专属：按曲智能音效、档位。其他平台跳过。
    func hasTrackExtras(_ song: CoreSong) -> Bool { song.provider == "qishui" && agg.isActive("qishui") }

    func gears(_ song: CoreSong) async -> [CoreGear] {
        ((try? await YDQishui.shared.gears(trackID: song.trackID)) ?? []).map(CoreGear.init)
    }

    /// 汽水音效目录（通用音效）对所有平台的本地文件都生效；汽水没登录不拉。
    func effectCatalog() async -> CoreEffectCatalog? {
        guard agg.isActive("qishui"), let c = await YDQishui.shared.effectCatalog() else { return nil }
        return CoreEffectCatalog(visible: c.visible.map(CoreEffectPreset.init), speakerJSON: c.speaker?.json)
    }

    func smartEffect(_ song: CoreSong) async -> CoreEffectPreset? {
        await YDQishui.shared.intelligentEffect(trackID: song.trackID).map { CoreEffectPreset(smart: $0) }
    }

    func gearAllowsEffects(_ gear: String) -> Bool { YDGear.effectCompatible.contains(gear) }
}

// MARK: 音多界面的 YDSong / YDScene 入口（界面迁到 CoreSong 前的过渡，搬家时跟 Agg* 页一起走）

extension SongPlayer {
    func playList(_ songs: [YDSong], start: Int, name: String) { playList(songs.map(CoreSong.init), start: start, name: name) }
    @discardableResult
    func playNext(_ song: YDSong) -> String { playNext(CoreSong(song)) }
    func playFeed(_ scene: YDScene, append: Bool = false) { playFeed(CoreFeedScene(scene), append: append) }
}
