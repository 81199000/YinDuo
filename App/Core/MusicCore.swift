import Foundation

/// 装上一首后，底栏要说明的来源情况。
enum CoreSourceNote {
    case none
    /// 借了别家音源：角标平台键、起播头 5 秒闪的本家状态、点开看的说明
    case borrowed(key: String?, flash: String, note: String)
    /// 底栏副标题一闪而过的说明（如「汽水未登录，已改用 QQ」）
    case notice(String)
}

/// 一首放不了之后往哪走。
enum CoreSkipDecision: Equatable {
    case next(Int)
    case stop
    case end
}

/// 放不了的说明：why = 给用户看的原因；settle = 要先把后面几首一起查清（本家退出、别家也没有）。
struct CoreFailure {
    let why: String
    let settle: Bool
}

/// 外部播放器（系统进程里渲染的音频，如 Apple Music）：SongPlayer 只能控制播放、读进度。
@MainActor
protocol ExternalPlayback: AnyObject {
    var currentTime: Double { get }
    /// 系统播放器此刻是否在出声。
    var isRunning: Bool { get }
    func load(id: String, autoplay: Bool) async throws
    func play()
    func pause()
    func seek(_ t: Double)
    func stop()
    /// 把下一首提前塞进系统播放器自己的队列，让它预缓冲（切歌不用再等 prepareToPlay）。
    func enqueueNext(id: String) async
    /// 系统播放器此刻正在放的条目 id（系统自己无缝切到下一首时，用它发现切歌了）。
    var currentEntryID: String? { get }
}

extension ExternalPlayback {
    func enqueueNext(id: String) async {}
    var currentEntryID: String? { nil }
}

/// 播放核心：音多核心（多平台聚合）/ 官方核心（Apple Music 等）各实现一份。
/// SongPlayer 只持有 `core`，平台相关的取源、跳歌决策、推荐流、收藏、音效都从这里走。
/// 入口 `AppCore.make()` 由各 target 的核心目录各提供一份同名实现，编译期选定。
@MainActor
protocol MusicCore: AnyObject {
    var capabilities: CoreCapabilities { get }
    /// NowSong.externalID 非空时交给它放；没有外部播放的核心给 nil。
    var external: ExternalPlayback? { get }

    // MARK: 取源
    /// 取一首的音频 + 歌词。
    func prepare(_ song: CoreSong) async throws -> NowSong
    /// 预取窗口变了：窗口外在路上的下载可以停（ids = 要留的）。
    func keepPrefetch(_ ids: Set<String>)
    /// 调试日志（取源 / 切歌时序）。
    func note(_ text: String)

    // MARK: 钩子
    /// 装上之后：算借源角标 / 改用别家说明。off = 取源前 offReason 给的原因（取源途中平台变了也按起点算）。
    func afterLoad(_ song: CoreSong, now: NowSong, off: String?) -> CoreSourceNote
    /// 这首的平台当前不可用的原因（取源前的提示用）；nil = 正常。
    func offReason(_ song: CoreSong) -> String?
    /// 放一组歌之前过滤：判死的不进队列。nil = 点的那首本身放不了（note 给原因）。
    func queueFilter(_ songs: [CoreSong], start: Int) -> (indices: [Int], start: Int)?
    func blockedNote(_ song: CoreSong) -> String?
    /// 平台退出后清队列：别家也没有的移出，正在放的不动。
    func pruneQueue(_ songs: [CoreSong], current: Int) -> (indices: [Int], current: Int)
    /// 这首的平台现在还能不能用（平台变化时丢预取用）。
    func isUsable(_ song: CoreSong) -> Bool
    /// 放不了：原因 + 要不要先查后面几首。
    func failure(_ error: Error, song: CoreSong) -> CoreFailure
    /// 把后面几首一起查清（判死的之后一次跳过）。
    func settle(_ songs: [CoreSong]) async
    /// 失败后跳到哪首 / 停下。
    func failureDecision(_ songs: [CoreSong], at: Int, streak: Int) -> CoreSkipDecision
    /// 平台登录 / 退出 / 开关变了就回调。
    func onPlatformsChanged(_ handler: @escaping @MainActor () -> Void)
    /// 平台刚变：作废手动换源等核心内部状态。
    func platformsDidChange()

    // MARK: 推荐流（.feed 能力）
    var canFeed: Bool { get }
    var defaultScene: CoreFeedScene? { get }
    func startFeed(_ scene: CoreFeedScene) -> CoreFeedCursor?
    /// 这个场景给不出新歌时轮着接的场景（最后一个是它自己）。
    func feedAlternates(_ scene: CoreFeedScene) async -> [CoreFeedScene]
    /// 推荐流暂时没新歌时垫上的第 turn 批歌；nil = 没有更多批了。
    func feedFiller(_ scene: CoreFeedScene, turn: Int) async -> [CoreSong]?
    /// 队列空着点播放、又开不了推荐流时放的歌；空 = 没有，提示 idleEmptyNote
    func idleSongs() async -> [CoreSong]
    var idleEmptyNote: String { get }
    func nextFeed(_ cursor: CoreFeedCursor, excluding trackIDs: Set<String>) async throws -> (songs: [CoreSong], cursor: CoreFeedCursor)
    /// 推荐流因平台退出停了的说明。
    var feedStoppedNote: String { get }
    /// 想开推荐流但现在开不了的说明。
    var feedUnavailableNote: String { get }

    // MARK: 秒开缓存
    func warmStartPick() -> CoreSong?
    func warmStartBackup(excluding id: String) -> [CoreSong]
    func warmSkipOnce(_ id: String)
    func warmRemember(_ song: CoreSong, now: NowSong, played: Double)

    // MARK: 详情 / 收藏
    /// 这首的详情；nil = 不拉（如所属平台已退出）。
    func trackInfo(_ song: CoreSong) async -> CoreTrackInfo?
    func setLiked(_ song: CoreSong, liked: Bool) async throws
    /// 只在某一家收藏 / 取消：applied = 至少一家成功；message = 给用户的一句话（nil = 不说）。
    func like(_ song: CoreSong, liked: Bool, only platform: String) async -> (applied: Bool, message: String?)

    // MARK: 音质 / 音效（.gears / .qishuiEffects 能力）
    /// 这首要不要拉按曲智能音效 / 档位。
    func hasTrackExtras(_ song: CoreSong) -> Bool
    func gears(_ song: CoreSong) async -> [CoreGear]
    func effectCatalog() async -> CoreEffectCatalog?
    func smartEffect(_ song: CoreSong) async -> CoreEffectPreset?
    /// 这个档位能不能叠加音效（空 = 自动档）。
    func gearAllowsEffects(_ gear: String) -> Bool
}

extension MusicCore {
    var external: ExternalPlayback? { nil }
}
