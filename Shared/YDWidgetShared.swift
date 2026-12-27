#if targetEnvironment(macCatalyst)
import AppIntents
import Foundation
import Security

/// Mac 桌面小组件（MacWidget/）和 App 共用：正在播放状态 + 小组件按钮。
/// 状态由 App 写进 App Group 共享目录（state.json + cover.jpg），小组件只读；按钮是 AudioPlaybackIntent，系统在 App 进程里执行。
enum YDWidgetShared {
    /// $(TeamIdentifierPrefix)me.rrmm.yinduo（Mac 式 App Group，免在开发者后台注册）。前缀跟签名走，从自身权限里读；没签名时为 nil
    static let group: String? = {
        guard let task = SecTaskCreateFromSelf(nil),
              let v = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String] else { return nil }
        return v.first { $0.hasSuffix(".me.rrmm.yinduo") }
    }()
    static let kind = "YinDuoNowPlaying"

    struct State: Codable, Equatable {
        var title: String
        var artist: String
        var playing: Bool
        /// 播放中：这首「第 0 秒」对应的时刻（进度条自己走）；暂停为 nil
        var startedAt: Date?
        var elapsed: Double
        var duration: Double
        var hasCover: Bool
    }

    static var dir: URL? { group.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) } }
    static var stateURL: URL? { dir?.appendingPathComponent("widget-state.json") }
    static var coverURL: URL? { dir?.appendingPathComponent("widget-cover.jpg") }

    static func read() -> State? {
        guard let u = stateURL, let d = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(State.self, from: d)
    }
}

/// 小组件按钮回调：App 启动时接上（App/MacMenuBar.swift）
enum YDWidgetControl {
    enum Action: String { case toggle, next, previous }
    @MainActor static var handler: ((Action) -> Void)?
}

struct YDWidgetToggleIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放 / 暂停"
    static var isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult { YDWidgetControl.handler?(.toggle); return .result() }
}

struct YDWidgetNextIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "下一首"
    static var isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult { YDWidgetControl.handler?(.next); return .result() }
}

struct YDWidgetPreviousIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "上一首"
    static var isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult { YDWidgetControl.handler?(.previous); return .result() }
}
#endif
