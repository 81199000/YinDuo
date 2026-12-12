import CodaCore
import SwiftUI

// 音多核心给界面的槽位（同名 enum 由各 target 的核心目录各自提供一份，编译期按 target 选）。
// App/ 里的骨架只认这里的入口，不直接碰 YD* / Agg* 类型。

/// 面板里推进来的一页（歌单广场 / 排行榜 / 歌单详情）。音多核心 = AggExploreRoute。
typealias CorePushRoute = AggExploreRoute
/// 推进页导航栈。音多核心 = AggExploreNav。
typealias CorePushNav = AggExploreNav

@MainActor
enum CoreSlots {
    /// App.init 里调用：调试直达开关（YD_AGG=…）。
    static func bootstrap() { AggDebug.bootstrap() }

    /// 启动时就要推进一页（调试直达）。
    static var pushedOnLaunch: Bool { !AggExploreNav.shared.stack.isEmpty }

    /// 「自动借别家音源」开关的设置键。
    static let autoBorrowKey = YDPlatforms.autoBorrowKey
    /// 核心能力（没有 player 的界面也要判断，如设置页 / 关于页）。
    static var capabilities: CoreCapabilities { YinDuoCore.caps }
    /// 关于页「支持平台」。
    static let supportedPlatforms = "汽水 · 网易云 · QQ · 酷狗 · 波点"

    /// 反馈日志脱敏用：各平台账号昵称。
    static func accountNicknames() -> [String] { YDAggCore.allPlatforms.compactMap { YDAggCore.shared.nickname($0) } }

    static func platformName(_ provider: String) -> String { PlatformBrand.name(provider) }
    static func platformColor(_ provider: String) -> Color { PlatformBrand.color(provider) }
    /// 这首现在实际从哪家放（换源后跟着变）。
    static func playingPlatform(of song: CoreSong) -> String { AggPlayback.shared.platform(of: song.yd) }

    // MARK: 视图槽位

    /// 面板主页（今天 / 搜索 / 歌手 / 我的 / 设置）。
    static func panelContent(player: SongPlayer, onClose: @escaping () -> Void, onPalette: @escaping () -> Void) -> some View {
        YinDuoPanelContent(player: player, onClose: onClose, onPalette: onPalette)
    }

    static func pushPage(player: SongPlayer, route: CorePushRoute, played: @escaping () -> Void, back: @escaping () -> Void) -> some View {
        AggExplorePage(player: player, route: route, played: played, back: back)
    }

    static func commentsPage(song: CoreSong, total: Int, back: @escaping () -> Void) -> some View {
        CommentsPanel(song: song.yd, total: total, back: back)
    }

    static func downloadsPage(player: SongPlayer, played: @escaping () -> Void) -> some View {
        AggDownloadsPage(player: player, played: played)
    }

    static func queuePage(player: SongPlayer, editing: Binding<Bool>) -> some View {
        PlayQueuePage(player: player, editing: editing)
    }

    /// 胶囊进度条上面那一行：收藏 / 评论 / 下载。
    static func capsuleActions(player: SongPlayer) -> some View { CapsuleActions(player: player) }

    /// 底栏歌名下的听歌模式角标。
    static func listeningModeChip(player: SongPlayer) -> some View { AggListeningModeChip(player: player) }

    /// 专辑卡上的「当前来源 ›」+ 换源面板。
    static func albumSourceEntry(_ player: SongPlayer) -> some View { AggSourceEntry(player: player) }

    /// 长按菜单浮层 + 提示条。
    static func songMenuOverlay(player: SongPlayer, width: CGFloat, bottom: CGFloat) -> some View {
        SongMenuOverlay(player: player, width: width, bottom: bottom)
    }

    /// 超宽屏左边的今天卡片翻页条。
    static func wideCardStrip(player: SongPlayer, height: CGFloat, radius: CGFloat, narrowW: CGFloat, fullW: CGFloat,
                              maxOpenH: CGFloat, openP: Binding<CGFloat>, onOpen: @escaping () -> Void) -> some View {
        TodayPager(player: player, height: height, radius: radius, narrowW: narrowW, fullW: fullW,
                   maxOpenH: maxOpenH, openP: openP, onOpen: onOpen)
    }
}
