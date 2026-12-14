#if !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents
import Foundation

/// 灵动岛 / 锁屏「正在播放」实时活动的数据（App 和小组件扩展共用）
struct YDNowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var playing: Bool
        /// 小封面（约 64px JPEG，实时活动数据上限 4KB，所以只放缩略图）
        var art: Data?
        /// 播放中：这首歌「第 0 秒」对应的时刻，用来让进度条自己走；暂停时为 nil
        var startedAt: Date?
        var elapsed: Double
        var duration: Double
    }
}

/// 灵动岛上的按钮。LiveActivityIntent 在 App 进程里执行，App 启动时把 handler 接上
enum YDLiveControl {
    enum Action: String { case toggle, next, previous }
    @MainActor static var handler: ((Action) -> Void)?
}

struct YDLiveToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "播放 / 暂停"
    static var isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult { YDLiveControl.handler?(.toggle); return .result() }
}

struct YDLiveNextIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "下一首"
    static var isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult { YDLiveControl.handler?(.next); return .result() }
}

struct YDLivePreviousIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "上一首"
    static var isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult { YDLiveControl.handler?(.previous); return .result() }
}
#endif
