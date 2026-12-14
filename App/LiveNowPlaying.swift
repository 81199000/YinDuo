#if !targetEnvironment(macCatalyst)
import ActivityKit
import UIKit

/// 灵动岛 / 锁屏「正在播放」实时活动：开播时（App 在前台）起一个，之后切歌、暂停都只更新它
@MainActor
enum LiveNowPlaying {
    private static var activity: Activity<YDNowPlayingAttributes>?
    private static var last: YDNowPlayingAttributes.ContentState?
    private static var artKey: URL?
    private static var artData: Data?
    private static var wired = false
    /// 暂停后延一下再收：切歌时会短暂「不在播」，不能一切歌灵动岛就闪没
    private static var endLater: Task<Void, Never>?
    /// 锁屏时系统自带「正在播放」卡片已经有了，实时活动再挂一张就成了两张：锁屏期间收掉，解锁再起
    private static var liveScreenLocked = false

    /// 关：系统看到 App 在放歌，自己就会在灵动岛挂「正在播放」（封面 + 波形，长按有进度和控制）。
    /// 音多再挂一个实时活动，灵动岛就分成两个泡、两个封面。现在只留系统那个，起播时把遗留的都收掉。
    static let enabled = false

    static func sync(_ p: SongPlayer) {
        wire(p)
        guard enabled else {
            if !Activity<YDNowPlayingAttributes>.activities.isEmpty {
                let all = Activity<YDNowPlayingAttributes>.activities
                activity = nil; last = nil
                Task { for a in all { await a.end(nil, dismissalPolicy: .immediate) } }
            }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled, !p.title.isEmpty else { return }
        if liveScreenLocked {
            endLater?.cancel(); endLater = nil
            if !Activity<YDNowPlayingAttributes>.activities.isEmpty {
                let all = Activity<YDNowPlayingAttributes>.activities
                activity = nil; last = nil
                Task { for a in all { await a.end(nil, dismissalPolicy: .immediate) } }
            }
            return
        }
        // 暂停 → 灵动岛收起（1.5 秒内又播了就不收）
        if !p.isPlaying {
            if endLater == nil, !Activity<YDNowPlayingAttributes>.activities.isEmpty {
                endLater = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    endLater = nil
                    let all = Activity<YDNowPlayingAttributes>.activities
                    activity = nil; last = nil
                    for a in all { await a.end(nil, dismissalPolicy: .immediate) }
                }
            }
            return
        }
        endLater?.cancel(); endLater = nil
        let st = state(p)
        if let a = activity, a.activityState == .ended || a.activityState == .dismissed { activity = nil; last = nil }
        if activity == nil { activity = Activity<YDNowPlayingAttributes>.activities.first(where: { $0.activityState == .active }) }
        // 多余的（比如上次没结束干净的）关掉，只留一个
        for a in Activity<YDNowPlayingAttributes>.activities where a.id != activity?.id {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        guard let a = activity else {
            // 后台（控制中心点播放）也试着起；系统不让就等回前台再补
            activity = try? Activity.request(attributes: YDNowPlayingAttributes(),
                                             content: .init(state: st, staleDate: nil), pushType: nil)
            last = st
            return
        }
        if let l = last, same(l, st) { return }
        last = st
        Task { await a.update(.init(state: st, staleDate: nil)) }
    }

    static func end() {
        let all = Activity<YDNowPlayingAttributes>.activities
        activity = nil; last = nil
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            for a in all { await a.end(nil, dismissalPolicy: .immediate) }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1)
    }

    /// 进度条是按开始时刻自己走的：播放中进度只差一点（正常走动）不算变化，免得每秒都更新
    private static func same(_ a: YDNowPlayingAttributes.ContentState, _ b: YDNowPlayingAttributes.ContentState) -> Bool {
        guard a.title == b.title, a.artist == b.artist, a.playing == b.playing, a.art == b.art,
              abs(a.duration - b.duration) < 1 else { return false }
        if b.playing, let s0 = a.startedAt, let s1 = b.startedAt { return abs(s0.timeIntervalSince(s1)) < 2 }
        return abs(a.elapsed - b.elapsed) < 2
    }

    private static func state(_ p: SongPlayer) -> YDNowPlayingAttributes.ContentState {
        let t = p.currentTime
        return .init(title: p.title, artist: p.artist, playing: p.isPlaying, art: thumb(p.cover),
                     startedAt: p.isPlaying ? Date().addingTimeInterval(-t) : nil,
                     elapsed: t, duration: p.duration)
    }

    private static func thumb(_ url: URL?) -> Data? {
        if url == artKey { return artData }
        artKey = url
        artData = nil
        guard let url, let img = UIImage(contentsOfFile: url.path),
              let small = img.preparingThumbnail(of: CGSize(width: 64, height: 64)) else { return nil }
        // 实时活动整包数据不能超过 4KB：压到 3KB 以内
        var q: CGFloat = 0.7
        var d = small.jpegData(compressionQuality: q)
        while let x = d, x.count > 3000, q > 0.2 { q -= 0.15; d = small.jpegData(compressionQuality: q) }
        artData = (d?.count ?? 0) <= 3000 ? d : nil
        return artData
    }

    private static func wire(_ p: SongPlayer) {
        guard !wired else { return }
        wired = true
        YDLiveControl.handler = { [weak p] action in
            guard let p else { return }
            switch action {
            case .toggle: p.toggle()
            case .next: p.nextSong()
            case .previous: p.previousSong()
            }
        }
        // 回前台：后台开播没起成的补起来
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak p] _ in
            Task { @MainActor in if let p { sync(p) } }
        }
        // 锁屏 / 解锁（设了密码才有这两个通知）
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak p] _ in
            Task { @MainActor in liveScreenLocked = true; if let p { sync(p) } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak p] _ in
            Task { @MainActor in liveScreenLocked = false; if let p { sync(p) } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { end() }
        }
    }
}
#else
// Mac 上没有灵动岛 / 实时活动：留空壳，调用方不用改
import UIKit
@MainActor enum LiveNowPlaying { static func sync(_ p: SongPlayer) {} }
#endif
