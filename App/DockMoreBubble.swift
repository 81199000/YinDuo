import SwiftUI

/// 右胶囊第三个键（⋯）的「更多」：照抖多的气泡——深色圆角玻璃底、标题加 ×、三列图标格。
/// Mac 原来第三个键是下载，现在换成这个（下载挪进九格里）；手机那三个键不动。
struct DockMoreBubble: View {
    @ObservedObject var player: SongPlayer
    @State private var off = OffTimer.shared
    @State private var page: Page = .main
    var onQueue: () -> Void = {}
    var onFx: () -> Void = {}
    var onSource: () -> Void = {}
    var onAdd: () -> Void = {}
    var onDownload: () -> Void = {}
    var onClose: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Page { case main, timer }

    private let tileW: CGFloat = 70, gap: CGFloat = 6
    private var accent: Color { Color(red: 0.39, green: 0.82, blue: 1) }

    var body: some View {
        VStack(spacing: 10) {
            header
            if page == .main { mainGrid } else { timerGrid }
        }
        .padding(14)
        .frame(width: tileW * 3 + gap * 2 + 28)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(red: 26 / 255, green: 28 / 255, blue: 32 / 255).opacity(0.94))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if page == .timer {
                Button { withAnimation(.snappy(duration: 0.18)) { page = .main } } label: {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).accessibilityLabel("返回")
            }
            Text(page == .main ? "更多" : "定时关闭").font(.system(size: 14, weight: .bold))
                .padding(.leading, page == .main ? 2 : 0)
            Spacer(minLength: 6)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7)).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain).accessibilityLabel("收起")
        }
    }

    private var mainGrid: some View {
        VStack(spacing: 8) {
            HStack(spacing: gap) {
                tile(PlayMode.order.icon, PlayMode.order.title, on: player.playMode == .order) { withAnimation(.snappy(duration: 0.2)) { player.setPlayMode(.order) } }
                tile(PlayMode.shuffle.icon, PlayMode.shuffle.title, on: player.playMode == .shuffle) { withAnimation(.snappy(duration: 0.2)) { player.setPlayMode(.shuffle) } }
                tile(PlayMode.repeatOne.icon, PlayMode.repeatOne.title, on: player.playMode == .repeatOne) { withAnimation(.snappy(duration: 0.2)) { player.setPlayMode(.repeatOne) } }
            }
            HStack(spacing: gap) {
                tile("list.bullet", "待播清单", action: onQueue)
                tile("moon.zzz", "定时关闭", on: off.active) { withAnimation(.snappy(duration: 0.18)) { page = .timer } }
                tile("waveform", "音质和音效", action: onFx)
            }
            HStack(spacing: gap) {
                tile("arrow.triangle.2.circlepath", "换源", enabled: player.current != nil, action: onSource)
                tile("text.badge.plus", "加入歌单", enabled: player.current != nil, action: onAdd)
                tile("arrow.down.circle", "下载", enabled: player.current != nil, action: onDownload)
            }
        }
    }

    private var timerGrid: some View {
        VStack(spacing: 10) {
            if off.choice != .none {
                Text(off.statusText).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            let rows: [[SleepTimerChoice]] = [[.m15, .m30, .m45], [.m60, .endOfSong, .none]]
            VStack(spacing: 8) {
                ForEach(rows.indices, id: \.self) { i in
                    let row = rows[i]
                    HStack(spacing: gap) {
                        ForEach(row) { c in
                            let on = off.choice == c
                            tile(c == .none ? "xmark" : "moon.zzz", c == .none ? "取消定时" : c.name, on: on) {
                                off.set(c, player: player)
                                SongMenuCenter.shared.say(c == .none ? "已取消定时关闭" : c == .endOfSong ? "放完这首就停" : "\(c.rawValue) 分钟后停止播放")
                            }
                        }
                    }
                }
            }
        }
    }

    /// 一格：44 圆底图标加一行小字；选中的那格蓝底蓝字
    private func tile(_ icon: String, _ title: String, on: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(on ? accent : .white.opacity(enabled ? 0.9 : 0.3))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(on ? accent.opacity(0.22) : .white.opacity(enabled ? 0.1 : 0.04)))
                Text(title).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(on ? 1 : (enabled ? 0.82 : 0.3)))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .frame(width: tileW)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
