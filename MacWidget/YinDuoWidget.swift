import AppIntents
import SwiftUI
import WidgetKit

// 音多 Mac 桌面小组件：正在播放（小 / 中两种尺寸），带上一首 / 播放暂停 / 下一首。
// 数据由 App 写进 App Group（Shared/YDWidgetShared.swift），这里只读；App 换歌 / 播放暂停时主动刷新。

@main
struct YinDuoWidgetBundle: WidgetBundle {
    var body: some Widget { YinDuoNowPlayingWidget() }
}

struct YinDuoNowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: YDWidgetShared.kind, provider: NowProvider()) { e in
            NowPlayingWidgetView(e: e)
        }
        .configurationDisplayName("音多 · 正在播放")
        .description("看正在放的歌，直接播放 / 暂停、切歌。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct NowEntry: TimelineEntry {
    let date: Date
    let state: YDWidgetShared.State?
    let cover: UIImage?
}

struct NowProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowEntry {
        NowEntry(date: .now, state: .init(title: "歌名", artist: "歌手", playing: false, startedAt: nil, elapsed: 0, duration: 1, hasCover: false), cover: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (NowEntry) -> Void) { completion(load()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<NowEntry>) -> Void) {
        completion(Timeline(entries: [load()], policy: .never))   // App 主动 reload
    }
    private func load() -> NowEntry {
        let s = YDWidgetShared.read()
        var img: UIImage?
        if s?.hasCover == true, let u = YDWidgetShared.coverURL { img = UIImage(contentsOfFile: u.path) }
        return NowEntry(date: .now, state: s, cover: img)
    }
}

struct NowPlayingWidgetView: View {
    let e: NowEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let s = e.state, !s.title.isEmpty {
                if family == .systemMedium { medium(s) } else { small(s) }
            } else {
                empty
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) { background }
    }

    private var background: some View {
        ZStack {
            Color(red: 0.08, green: 0.09, blue: 0.11)
            if let c = e.cover {
                Image(uiImage: c).resizable().scaledToFill().blur(radius: 28).opacity(0.75)
            }
            LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note").font(.system(size: 28, weight: .semibold))
            Text("音多没在放歌").font(.system(size: 13, weight: .semibold))
            Button(intent: YDWidgetToggleIntent()) {
                Label("播放", systemImage: "play.fill").font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(.white.opacity(0.18), in: Capsule())
        }
    }

    private func art(_ size: CGFloat, corner: CGFloat) -> some View {
        Group {
            if let c = e.cover { Image(uiImage: c).resizable().scaledToFill() }
            else { ZStack { Color.white.opacity(0.12); Image(systemName: "music.note").font(.system(size: size * 0.4)) } }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
    }

    private func titles(_ s: YDWidgetShared.State, big: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.title).font(.system(size: big ? 15 : 13, weight: .bold)).lineLimit(1)
            Text(s.artist).font(.system(size: big ? 12 : 11, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
    }

    private func controls(_ s: YDWidgetShared.State, size: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button(intent: YDWidgetPreviousIntent()) { icon("backward.fill", size * 0.78) }.buttonStyle(.plain)
            Spacer(minLength: 0)
            Button(intent: YDWidgetToggleIntent()) { icon(s.playing ? "pause.fill" : "play.fill", size) }.buttonStyle(.plain)
            Spacer(minLength: 0)
            Button(intent: YDWidgetNextIntent()) { icon("forward.fill", size * 0.78) }.buttonStyle(.plain)
        }
    }

    private func icon(_ name: String, _ size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold))
            .frame(width: size * 1.9, height: size * 1.6).contentShape(Rectangle())
    }

    @ViewBuilder private func progress(_ s: YDWidgetShared.State) -> some View {
        let d = max(s.duration, 1)
        Group {
            if s.playing, let start = s.startedAt, start.addingTimeInterval(d) > .now {
                ProgressView(timerInterval: start...start.addingTimeInterval(d), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            } else {
                ProgressView(value: min(max(s.elapsed / d, 0), 1))
            }
        }
        .progressViewStyle(.linear)
        .tint(.white)
        .labelsHidden()
    }

    private func small(_ s: YDWidgetShared.State) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                art(54, corner: 10)
                Spacer(minLength: 0)
                Image(systemName: s.playing ? "waveform" : "pause.circle")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            }
            Spacer(minLength: 0)
            titles(s, big: false)
            controls(s, size: 17)
        }
    }

    private func medium(_ s: YDWidgetShared.State) -> some View {
        HStack(spacing: 14) {
            art(118, corner: 14)
            VStack(alignment: .leading, spacing: 8) {
                titles(s, big: true)
                Spacer(minLength: 0)
                progress(s)
                controls(s, size: 20)
            }
        }
    }
}
