import CodaCore
import SwiftUI

// 内屏（两列）今天页：每个模块先收成一张同高的卡片，三列网格排齐；
// 点哪张，那一行下面整宽展开该模块的完整内容（复用现成模块视图），再点或点「收起」合上。

enum AggTodayModule: String, CaseIterable, Identifiable {
    case daily, listening, playlists, modes, hot, charts, songs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .daily: "融合日推"
        case .listening: "听歌模式"
        case .playlists: "为你推荐歌单"
        case .modes: "模式探索"
        case .hot: "热歌合榜"
        case .charts: "各家榜单"
        case .songs: "新歌热播"
        }
    }
    var icon: String {
        switch self {
        case .daily: "sun.max.fill"
        case .listening: "waveform"
        case .playlists: "square.stack.fill"
        case .modes: "dot.radiowaves.left.and.right"
        case .hot: "flame.fill"
        case .charts: "list.number"
        case .songs: "sparkles"
        }
    }
    var tint: Color {
        switch self {
        case .daily: .teal
        case .listening: .mint
        case .playlists: .indigo
        case .modes: .purple
        case .hot: .orange
        case .charts: .pink
        case .songs: .cyan
        }
    }
}

struct AggTodayTiles<Content: View>: View {
    let modules: [AggTodayModule]
    let subtitle: (AggTodayModule) -> String
    let covers: (AggTodayModule) -> [URL]
    @ViewBuilder let content: (AggTodayModule) -> Content
    @State private var open: AggTodayModule?

    static var tileH: CGFloat { 150 }
    static var spring: Animation { .spring(response: 0.42, dampingFraction: 0.86) }
    private let cols = 3

    var body: some View {
        let rows = stride(from: 0, to: modules.count, by: cols).map { Array(modules[$0..<min($0 + cols, modules.count)]) }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows, id: \.first) { row in
                HStack(spacing: 12) {
                    ForEach(row) { m in tile(m) }
                    ForEach(0..<(cols - row.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
                if let open, row.contains(open) { expanded(open) }
            }
        }
        .padding(.top, 6)
    }

    private func tile(_ m: AggTodayModule) -> some View {
        let on = open == m
        return Button { withAnimation(Self.spring) { open = on ? nil : m } } label: {
            // 底色先定死尺寸，封面和字都放 overlay——内容再宽也撑不大卡片（之前封面条把整个面板撑宽了）
            m.tint.opacity(0.12)
                .frame(maxWidth: .infinity).frame(height: Self.tileH)
                .overlay(alignment: .topTrailing) { coverStrip(m) }
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: m.icon).font(.system(size: 13, weight: .bold)).foregroundStyle(m.tint)
                        Text(m.title).font(.system(size: 17, weight: .heavy)).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: on ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                    }
                    Text(subtitle(m)).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                .padding(14)
                }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true,
                         tint: m.tint.opacity(on ? 0.32 : 0.14))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(m.tint.opacity(on ? 0.7 : 0), lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("todayTile_\(m.rawValue)")
    }

    /// 卡片上半部：该模块前几张封面斜着排一行（没封面就只留图标底色）
    private func coverStrip(_ m: AggTodayModule) -> some View {
        let urls = Array(covers(m).prefix(5))
        return Group {
            if urls.isEmpty {
                Image(systemName: m.icon).font(.system(size: 54, weight: .bold))
                    .foregroundStyle(m.tint.opacity(0.35)).padding(18)
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { _, u in CoverThumb(url: u, size: 62, cornerRadius: 12) }
                }
                .fixedSize()
                .rotationEffect(.degrees(-10))
                .offset(x: 26, y: 4)
                .opacity(0.85)
            }
        }
        .allowsHitTesting(false)
    }

    private func expanded(_ m: AggTodayModule) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: m.icon).foregroundStyle(m.tint)
                Text(m.title).font(.system(size: 16, weight: .heavy))
                Spacer()
                Button { withAnimation(Self.spring) { open = nil } } label: {
                    Label("收起", systemImage: "chevron.up").font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.cyan)
                }
                .buttonStyle(.plain)
            }
            content(m)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        // 从卡片底边往下抽出来：上沿固定，遮罩由 0 拉到全高
        .transition(.modifier(active: UnfoldDown(p: 0), identity: UnfoldDown(p: 1)))
    }
}

/// 展开区的出场：上沿贴着卡片行底部不动，像抽屉一样往下拉开。
private struct UnfoldDown: ViewModifier {
    let p: CGFloat
    func body(content: Content) -> some View {
        content
            .mask(alignment: .top) { Rectangle().scaleEffect(x: 1, y: max(p, 0.001), anchor: .top) }
            .offset(y: -10 * (1 - p))
            .opacity(0.35 + 0.65 * p)
    }
}
