import SwiftUI

// 长按歌曲菜单的状态中心（从 Cores/YinDuo/SongMenu.swift 抽回，两核共用）：菜单针对哪首、提示条、待播清单 / 评论页开关。
// 菜单本体、下载、去歌手 / 专辑页的路由在核心里（音多：SongMenu.swift 的 extension）。

@MainActor
final class SongMenuCenter: ObservableObject {
    static let shared = SongMenuCenter()
    /// 菜单针对的歌；nil = 菜单收起。
    @Published var song: CoreSong?
    /// 菜单开在哪儿：滚筒（当前这首）还是列表行。
    @Published private(set) var fromDock = false
    /// 底栏上方的一句话提示。
    @Published private(set) var toast: String?
    /// 菜单里点了「去歌手页 / 去专辑页」（每次 +1）：MusicDock 展开面板，核心的面板页接走具体路由。
    @Published var routeToken = 0
    /// 面板里推着待播清单页（外观设置 → 待播清单）。
    /// 别处（歌词页竖排）要开评论：MusicDock 接走后置回 false。
    @Published var commentsOpen = false
    @Published var queueOpen = ProcessInfo.processInfo.environment["YD_QUEUE"] == "1"
    /// 胶囊第三个键（⋯）的「更多」气泡开着（Mac）：画在 MusicDock 上，跟着胶囊一起滑。
    @Published var moreOpen = ProcessInfo.processInfo.environment["YD_MORE"] == "1"
    /// 菜单一打开就进「下载」列表页（胶囊下载键长按）。
    @Published private(set) var downloadPage = false
    private var toastTask: Task<Void, Never>?

    func present(_ song: CoreSong, fromDock: Bool = false, download: Bool = false) {
        self.fromDock = fromDock
        downloadPage = download
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { self.song = song }
    }

    func dismiss() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { song = nil }
    }

    func say(_ text: String) {
        toastTask?.cancel()
        withAnimation(.snappy) { toast = text }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { toast = nil }
        }
    }
}
