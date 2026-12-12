import SwiftUI

// 官方核心给界面的槽位（与 Cores/YinDuo/CoreSlots.swift 同名同签名，编译期按 target 选）。
// 没声明能力的槽位（评论 / 下载 / 收藏三键 / 听歌模式 / 换源 / 长按菜单 / 今天卡片条）给空视图。

/// 面板里推进来的一页（专辑 / 歌手 / 歌单 / 分类）。官方核心 = LibraryRoute。
typealias CorePushRoute = LibraryRoute
/// 推进页导航栈。官方核心 = LibraryNav。
typealias CorePushNav = LibraryNav

@MainActor
enum CoreSlots {
    static func bootstrap() { _ = SourceStore.shared }

    static var pushedOnLaunch: Bool { !LibraryNav.shared.stack.isEmpty }

    /// 官方核心没有借源，这个键只是让设置页的开关有处可存（界面按 .borrow 能力隐藏）。
    static let autoBorrowKey = "officialAutoBorrow"
    static var capabilities: CoreCapabilities { OfficialCore.caps }
    static let supportedPlatforms = "Apple Music · Subsonic · 本机文件"

    /// 官方核心没有平台账号昵称。
    static func accountNicknames() -> [String] { [] }

    static func platformName(_ provider: String) -> String { SourceStore.shared.source(id: provider)?.displayName ?? provider }
    static func platformColor(_ provider: String) -> Color { provider == AppleMusicSource.sourceID ? .pink : .cyan }
    static func playingPlatform(of song: CoreSong) -> String { song.provider }

    // MARK: 视图槽位

    static func panelContent(player: SongPlayer, onClose: @escaping () -> Void, onPalette: @escaping () -> Void) -> some View {
        OfficialPanelContent(player: player, onClose: onClose, onPalette: onPalette)
    }

    static func pushPage(player: SongPlayer, route: CorePushRoute, played: @escaping () -> Void, back: @escaping () -> Void) -> some View {
        LibraryDetailPage(player: player, route: route, played: played, back: back)
    }

    static func commentsPage(song: CoreSong, total: Int, back: @escaping () -> Void) -> some View { EmptyView() }

    static func downloadsPage(player: SongPlayer, played: @escaping () -> Void) -> some View { EmptyView() }

    static func queuePage(player: SongPlayer, editing: Binding<Bool>) -> some View {
        OfficialQueuePage(player: player, editing: editing)
    }

    static func capsuleActions(player: SongPlayer) -> some View { EmptyView() }
    static func listeningModeChip(player: SongPlayer) -> some View { EmptyView() }
    static func albumSourceEntry(_ player: SongPlayer) -> some View { EmptyView() }
    static func songMenuOverlay(player: SongPlayer, width: CGFloat, bottom: CGFloat) -> some View { EmptyView() }

    static func wideCardStrip(player: SongPlayer, height: CGFloat, radius: CGFloat, narrowW: CGFloat, fullW: CGFloat,
                              maxOpenH: CGFloat, openP: Binding<CGFloat>, onOpen: @escaping () -> Void) -> some View {
        EmptyView()
    }
}

/// 官方核心挂在根视图上的东西：没有登录弹层 / 失效提醒，给空 modifier。
struct CoreScene: ViewModifier {
    @ObservedObject var player: SongPlayer
    func body(content: Content) -> some View { content }
}

/// 官方核心的面板主页：今天 = 首页推荐、搜索、歌手 = 发现、我的 = 音乐库、设置 = 音乐来源 + 外观入口。
struct OfficialPanelContent: View {
    @ObservedObject var player: SongPlayer
    let onClose: () -> Void
    let onPalette: () -> Void
    @AppStorage("panelTab") private var tab: PanelTab = .today

    var body: some View {
        VStack(spacing: 0) {
            TabStrip(tab: $tab).padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 8)
            Group {
                switch tab {
                case .today: HomePage(player: player, played: onClose)
                case .search: SearchPage(player: player, played: onClose)
                case .artist: DiscoverPage(player: player, played: onClose)
                case .mine: LibraryPage(player: player, played: onClose)
                case .settings: OfficialSettingsPage(onOpen: onPalette)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .scrollIndicators(.hidden)
    }
}

/// 设置 Tab：外观（播放 / 歌词 / 鱼池，走 onOpen 打开共用的外观面板）+ 音乐来源。
struct OfficialSettingsPage: View {
    let onOpen: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Button(action: onOpen) {
                Label("播放、歌词与鱼池", systemImage: "slider.horizontal.3").font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(15).contentShape(Rectangle())
            }
            .buttonStyle(.plain).tint(.cyan)
            .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 16)
            SourcesSettingsPage()
        }
    }
}

/// 待播清单（官方核心版：没有下载键 / 置灰原因）。
struct OfficialQueuePage: View {
    @ObservedObject var player: SongPlayer
    @Binding var editing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("待播清单").font(.system(size: 17, weight: .bold))
                Spacer()
                if !player.queue.isEmpty {
                    Button(editing ? "完成" : "排序") { editing.toggle() }.font(.system(size: 15, weight: .semibold))
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            if player.queue.isEmpty {
                Text("还没有要放的歌").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { i, s in
                        Button { player.jump(to: i) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.system(size: 15, weight: i == player.index ? .bold : .regular))
                                    .foregroundStyle(i == player.index ? Color.cyan : Color.primary).lineLimit(1)
                                Text(s.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .deleteDisabled(i == player.index)
                    }
                    .onDelete { set in set.sorted(by: >).forEach { player.removeFromQueue(at: $0) } }
                    .onMove(perform: editing ? { player.moveQueue(fromOffsets: $0, toOffset: $1) } : nil)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, .constant(editing ? .active : .inactive))
            }
        }
        .onDisappear { editing = false }
    }
}

// MARK: 官方核心界面的 Track 入口（池音页面按 Track 调 SongPlayer）

extension SongPlayer {
    func playList(_ tracks: [Track], start: Int, name: String) { playList(tracks.map(CoreSong.init), start: start, name: name) }
    @discardableResult
    func playNext(_ track: Track) -> String { playNext(CoreSong(track)) }
    /// Apple Music 电台（系统续歌）在双核心骨架里还没接：先提示，不假装在放。
    func playStation(id: String, name: String, cover: URL?) { notice("电台「\(name)」暂不支持，先放歌单 / 专辑") }
}

/// SongPlayer 推荐流 / 秒开缓存用到的纯规则（音多核心在 WarmCache.swift 里，官方核心没有秒开缓存，只保留骨架要的几条）。
enum WarmRules {
    static let minPlayed: Double = 10
    static func appendDistinct(_ queue: [String], _ incoming: [String]) -> [String] {
        var seen = Set(queue), out: [String] = []
        for id in incoming where seen.insert(id).inserted { out.append(id) }
        return out
    }
    static func feedInsertIndex(_ ids: [String], current: Int, backup: Set<String>) -> Int? {
        guard let at = ids.firstIndex(where: { backup.contains($0) }) else { return nil }
        return max(at, current + 1)
    }
}

/// 官方核心的歌曲行（从池音 MusicPanel 搬来）。
struct SongRow: View {
    let song: Track
    var index: Int?
    var playing = false
    var body: some View {
        HStack(spacing: 12) {
            if let index {
                Text("\(index + 1)").font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45)).frame(width: 22)
            }
            CoverThumb(url: song.coverURL, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(playing ? .cyan : .white)
                Text(song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 6)
            if playing { Image(systemName: "waveform").foregroundStyle(.cyan).symbolEffect(.variableColor.iterative) }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// 列表行长按：系统上下文菜单里放「下一首播放」（液态玻璃长按菜单是音多核心的，官方核心先不接）。
struct SongRowMenu: ViewModifier {
    let song: Track
    let player: SongPlayer
    func body(content: Content) -> some View {
        content.contextMenu {
            Button { player.notice(player.playNext(song)) } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .disabled(player.current?.id == song.id)
        }
    }
}

extension View {
    func songRowMenu(_ song: Track, player: SongPlayer) -> some View { modifier(SongRowMenu(song: song, player: player)) }
}

extension SongPlayer {
    /// 首页「随便听听」：问第一个有歌的音源要一批，都没有就放演示。
    func playRandom() {
        Task {
            for source in SourceStore.shared.all where source.isReady && source.id != DemoSource.sourceID {
                if let songs = try? await source.randomTracks(limit: 30), !songs.isEmpty {
                    playList(songs, start: 0, name: "随便听听 · \(source.displayName)")
                    return
                }
            }
            playList(SourceStore.shared.demo.tracks, start: 0, name: "演示")
        }
    }
}
