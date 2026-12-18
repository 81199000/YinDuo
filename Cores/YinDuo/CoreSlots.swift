import CodaCore
import Security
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
    /// 储存空间「清理缓存」/ 超上限：核心自己记账的缓存（秒开缓存 + 开头缓存）连账一起清
    @MainActor static func clearCoreCaches() { WarmCache.shared.clearAll(); StreamHead.clear() }
    /// 仅调试：YD_AUTOPLAY=1 启动后放「最近播放」第一首，状态逐秒写到 /tmp/yd-autoplay.log（Mac 上不用点鼠标就能验证出声）
    static func debugAutoplay(_ player: SongPlayer) {
        guard ProcessInfo.processInfo.environment["YD_AUTOPLAY"] == "1" else { return }
        Task { @MainActor in
            func log(_ s: String) {
                let line = "\(Date()) \(s)\n"
                if let h = FileHandle(forWritingAtPath: "/tmp/yd-autoplay.log") { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
                else { try? line.write(toFile: "/tmp/yd-autoplay.log", atomically: true, encoding: .utf8) }
            }
            try? FileManager.default.removeItem(atPath: "/tmp/yd-autoplay.log")
            for dp in [true, false] {
                var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
                if dp { q[kSecUseDataProtectionKeychain as String] = true }
                var r: CFTypeRef?
                let st = SecItemCopyMatching(q as CFDictionary, &r)
                let items = (r as? [[String: Any]]) ?? []
                log("钥匙串 dp=\(dp) status=\(st) 共\(items.count)条：" + items.map { "\($0[kSecAttrService as String] ?? "")/\($0[kSecAttrAccount as String] ?? "")" }.joined(separator: " | "))
            }
            await YDAggMine.shared.refresh(force: true)
            var songs = YDAggMine.shared.recent
            log("最近播放 \(songs.count) 首；分区 \(YDAggMine.shared.sections.map { "\($0.platform):\($0.error ?? "ok"):\($0.likedCount)" })")
            if songs.isEmpty {
                let lists = YDAggMine.shared.sections.flatMap { [$0.liked].compactMap { $0 } + $0.created + $0.collected }
                for l in lists {
                    do { songs = try await YDAggMine.shared.songs(l); log("取歌单「\(l.name)」\(songs.count) 首") }
                    catch { log("取歌单「\(l.name)」失败：\(error)") }
                    if !songs.isEmpty { break }
                }
            }
            guard !songs.isEmpty else { return }
            player.playList(songs, start: 0, name: "调试")
            for i in 0..<25 {
                try? await Task.sleep(for: .seconds(1))
                log("idx=\(player.index)/\(player.queue.count) t=\(i + 1) playing=\(player.isPlaying) time=\(String(format: "%.1f", player.currentTime)) dur=\(String(format: "%.0f", player.duration)) loading=\(player.loadingText ?? "-") err=\(player.errorText ?? "-") title=\(player.title)")
            }
        }
    }
    final class AppDelegate: NSObject, UIApplicationDelegate {}

    /// 启动时就要推进一页（调试直达）。
    static var pushedOnLaunch: Bool { !AggExploreNav.shared.stack.isEmpty }

    /// 「自动借别家音源」开关的设置键。
    static let autoBorrowKey = YDPlatforms.autoBorrowKey
    /// 核心能力（没有 player 的界面也要判断，如设置页 / 关于页）。
    static var capabilities: CoreCapabilities { YinDuoCore.caps }
    /// 关于页「支持平台」。
    static let supportedPlatforms = "汽水 · 网易云 · QQ · 酷狗 · 波点"
    static func diag(_ s: String) {}
    static let showPersonalLinks = true
    static let aboutDisclaimer = "音多只调用各平台官方网页接口，播放的都是平台给的普通文件，不破解任何加密格式。歌曲版权归各平台及权利人所有。"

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
