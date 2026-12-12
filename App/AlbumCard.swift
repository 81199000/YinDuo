import SwiftUI

// 专辑卡与评论（从 MusicDock.swift 拆出）

/// 专辑卡：点胶囊上的黑胶，胶囊拉高露出来。
struct AlbumCard: View {
    @ObservedObject var player: SongPlayer
    let dockCornerRadius: CGFloat
    let comments: () -> Void
    private let coverInset: CGFloat = 18
    private let coverSize: CGFloat = 116

    // 上、左同时内移，半径也减去同一个值，封面左上角与胶囊共用视觉圆心。
    private var coverCornerRadius: CGFloat { min(coverSize / 2, max(0, dockCornerRadius - coverInset)) }

    /// 多平台聚合界面开关（默认开）；关掉回旧版。
    @AppStorage("aggUI") private var aggUI = true

    var body: some View {
        let info = player.info
        return
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                CoverThumb(url: info?.albumCover ?? player.cover, size: coverSize, cornerRadius: coverCornerRadius)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 5) {
                    Text(info?.albumName.nonEmpty ?? player.title)
                        .font(.system(size: 18, weight: .bold)).lineLimit(2)
                    Text(player.artist).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    Spacer(minLength: 2)
                    if let d = info?.releaseDate { meta("发行", d.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))) }
                    if let n = info?.albumTrackCount, n > 0 { meta("曲目", "共 \(n) 首") }
                    if let g = info?.genre.nonEmpty { meta("流派", g) }
                    if let q = info?.bestQuality.nonEmpty { meta("最高", q) }
                    if aggUI { CoreSlots.albumSourceEntry(player) }   // 「当前来源 ›」+ 换源面板（聚合④ AggSourceSheet.swift）
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: coverSize)
            }
            HStack(spacing: 10) {
                pill(player.liked ? "heart.fill" : "heart", tint: player.liked ? .pink : .white,
                     text: count(info?.likeCount, "喜欢")) { player.toggleLike() }
                pill("text.bubble", text: count(info?.commentCount, "评论"), action: comments)
                if let url = info?.shareURL {
                    ShareLink(item: url, subject: Text(player.title), message: Text("\(player.title) - \(player.artist)")) {
                        pillLabel("arrowshape.turn.up.right", tint: .white, text: count(info?.shareCount, "转发"))
                    }
                    .buttonStyle(.plain)
                }
                // 更多：加入歌单 / 新建歌单 / 去歌手页 / 去专辑页（沿用长按滚筒那份菜单）
                Button { if let s = player.current { SongMenuCenter.shared.present(s, fromDock: true) } } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
                        .frame(width: 44, height: 40).liquidGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多")
            }
        }
        .padding(.horizontal, coverInset).padding(.top, coverInset)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func count(_ n: Int?, _ fallback: String) -> String {
        guard let n, n > 0 else { return fallback }
        return NowCapsule.short(n)
    }

    private func meta(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k).foregroundStyle(.white.opacity(0.45))
            Text(v).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
        }
        .font(.system(size: 12))
    }

    private func pill(_ icon: String, tint: Color = .white, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { pillLabel(icon, tint: tint, text: text) }.buttonStyle(.plain)
    }

    private func pillLabel(_ icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
            Text(text).font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity).frame(height: 40)
        .liquidGlass(Capsule(), interactive: true)
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// 胶囊上的小心形：收藏当前这首（同步到已登录各家），已收藏 = 粉色实心。
struct LikeHeart: View {
    @ObservedObject var player: SongPlayer
    var size: CGFloat = 15
    var body: some View {
        Button { player.toggleLike() } label: {
            Image(systemName: player.liked ? "heart.fill" : "heart")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(player.liked ? .pink : .white.opacity(0.85))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 16, height: size + 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.liked ? "取消收藏" : "收藏")
    }
}

/// 歌词页右侧竖排：收藏 / 评论 / 分享，图标下面带数字（汽水的竖排习惯）。
struct SongActionColumn: View {
    @ObservedObject var player: SongPlayer
    var body: some View {
        let info = player.info
        VStack(spacing: 14) {
            Button { player.toggleLike() } label: {
                cell(player.liked ? "heart.fill" : "heart", tint: player.liked ? .pink : .white, n: info?.likeCount)
            }
            .buttonStyle(.plain).accessibilityLabel(player.liked ? "取消收藏" : "收藏")
            Button { SongMenuCenter.shared.commentsOpen = true } label: {
                cell("text.bubble", tint: .white, n: info?.commentCount)
            }
            .buttonStyle(.plain).accessibilityLabel("评论")
            .tourTarget(.comment)
            if let url = info?.shareURL {
                ShareLink(item: url, subject: Text(player.title), message: Text("\(player.title) - \(player.artist)")) {
                    cell("arrowshape.turn.up.right", tint: .white, n: info?.shareCount)
                }
                .buttonStyle(.plain).accessibilityLabel("分享")
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
    }

    private func cell(_ icon: String, tint: Color, n: Int?) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
            Text(n.map { $0 > 0 ? NowCapsule.short($0) : "" } ?? "")
                .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.8))
        }
        .frame(width: 44)
        .contentShape(Rectangle())
    }
}

/// 胶囊上方的拉条：一小截液态玻璃（白芯描一道，浅底上也看得见）。
struct GlassGrip: View {
    var width: CGFloat = 52
    /// 收起状态的拉条：一段时间不碰胶囊就淡出（展开后那根收回用的不隐藏）
    var autoHide = true
    @ObservedObject private var reveal = GripReveal.shared
    @ObservedObject private var tour = OpsTour.shared
    var body: some View {
        grip.opacity(!autoHide || reveal.visible || tour.stop != nil ? 1 : 0)
    }
    private var grip: some View {
        // 跟胶囊同一套液态玻璃（不再盖白底）：透出身后鱼池 / 歌词，只留一圈高光描边看得出形状
        Color.clear
            .frame(width: width, height: 10)
            .liquidGlass(Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
    }
}
