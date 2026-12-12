import SwiftUI

// 浏览用的通用组件：封面卡、横向货架、歌曲榜网格、分类方块、详情页大封面头。
// 只认 BrowseItem / BrowseShelf / Track，不认具体音源。

/// 点一张卡：专辑 / 歌单 / 歌手推进详情页，电台直接放。
@MainActor
func openBrowse(_ item: BrowseItem, player: SongPlayer, played: () -> Void) {
    switch item.target {
    case .album(let a): LibraryNav.shared.push(.album(a))
    case .playlist(let p): LibraryNav.shared.push(.playlist(p))
    case .artist(let a): LibraryNav.shared.push(.artist(a))
    case .station(let id, let name, let cover):
        player.playStation(id: id, name: name, cover: cover)
        played()
    }
}

struct BrowseCard: View {
    let item: BrowseItem
    var size: CGFloat = 150

    var body: some View {
        VStack(alignment: item.isArtist ? .center : .leading, spacing: 6) {
            CoverThumb(url: item.coverURL, size: size, round: item.isArtist, cornerRadius: 10)
                .overlay(alignment: .bottomLeading) {
                    if case .station = item.target {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 12, weight: .bold)).padding(6)
                            .background(Circle().fill(.black.opacity(0.45))).padding(8)
                    }
                }
            Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if !item.subtitle.isEmpty {
                Text(item.subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
        }
        .frame(width: size, alignment: item.isArtist ? .center : .leading)
        .contentShape(Rectangle())
    }
}

/// 一排横向滑动的卡片。
struct ShelfRow: View {
    @ObservedObject var player: SongPlayer
    let title: String
    let items: [BrowseItem]
    let played: () -> Void
    var size: CGFloat = 150

    var body: some View {
        SectionHeader(title: title)
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items) { it in
                    Button { openBrowse(it, player: player, played: played) } label: { BrowseCard(item: it, size: size) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)
    }
}

/// 歌曲榜：横向翻页，每列 4 首，带名次。
struct SongChartRow: View {
    @ObservedObject var player: SongPlayer
    let title: String
    let songs: [Track]
    let played: () -> Void

    var body: some View {
        SectionHeader(title: title, action: "全部播放") { player.playList(songs, start: 0, name: title); played() }
        ScrollView(.horizontal) {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(58), spacing: 0), count: min(4, max(songs.count, 1))), spacing: 18) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { i, t in
                    Button { player.playList(songs, start: i, name: title); played() } label: {
                        SongRow(song: t, index: i, playing: player.current?.id == t.id).frame(width: 300)
                    }
                    .buttonStyle(.plain)
                    .songRowMenu(t, player: player)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)
    }
}

/// 一组货架（推荐 / 榜单 / 分类榜通用）。
struct ShelfStack: View {
    @ObservedObject var player: SongPlayer
    let shelves: [BrowseShelf]
    let played: () -> Void

    var body: some View {
        ForEach(shelves) { s in
            if !s.songs.isEmpty {
                SongChartRow(player: player, title: s.title, songs: s.songs, played: played)
            } else {
                ShelfRow(player: player, title: s.title, items: s.items, played: played)
            }
        }
    }
}

/// 分类方块（两列）。没有官方配图，用分类 id 算一组稳定的渐变色。
struct GenreGrid: View {
    let genres: [GenreRef]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(genres) { g in
                Button { LibraryNav.shared.push(.genre(g)) } label: {
                    Text(g.name).font(.system(size: 15, weight: .bold)).lineLimit(2).multilineTextAlignment(.leading)
                        .padding(12).frame(maxWidth: .infinity, minHeight: 72, alignment: .bottomLeading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.gradient(g.id)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    static func gradient(_ id: String) -> LinearGradient {
        var h: UInt64 = 1469598103934665603
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let hue = Double(h % 360) / 360
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.62),
                                       Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.65, brightness: 0.38)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// 详情页大封面头：封面 + 标题 + 副标题 + 播放 / 随机。
struct DetailHeader: View {
    let cover: URL?
    let title: String
    let subtitle: String
    var note: String?
    var round = false
    let onPlay: (() -> Void)?
    let onShuffle: (() -> Void)?
    @State private var noteOpen = false

    var body: some View {
        VStack(spacing: 10) {
            CoverThumb(url: cover, size: round ? 170 : 220, round: round, cornerRadius: 14)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                .padding(.top, 6)
            Text(title).font(.system(size: 20, weight: .bold)).multilineTextAlignment(.center).lineLimit(2)
            if !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 14, weight: .medium)).foregroundStyle(.cyan).lineLimit(1)
            }
            if let note, !note.isEmpty {
                Text(note).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                    .lineLimit(noteOpen ? nil : 2).multilineTextAlignment(.center)
                    .onTapGesture { withAnimation(.snappy) { noteOpen.toggle() } }
            }
            if onPlay != nil || onShuffle != nil {
                HStack(spacing: 12) {
                    if let onPlay { pill("播放", "play.fill", onPlay) }
                    if let onShuffle { pill("随机播放", "shuffle", onShuffle) }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 6)
    }

    private func pill(_ text: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: icon).font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 44)
                .liquidGlass(RoundedRectangle(cornerRadius: 12, style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// 专辑网格（音乐库「专辑」）。
struct AlbumGrid: View {
    let albums: [AlbumRef]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], alignment: .leading, spacing: 16) {
            ForEach(albums) { a in
                Button { LibraryNav.shared.push(.album(a)) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        GeometryReader { g in CoverThumb(url: a.coverURL, size: g.size.width, cornerRadius: 10) }
                            .aspectRatio(1, contentMode: .fit)
                        Text(a.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(a.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
