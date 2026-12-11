import ActivityKit
import SwiftUI
import WidgetKit

@main
struct YinDuoLiveBundle: WidgetBundle {
    var body: some Widget { NowPlayingLive() }
}

struct NowPlayingLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: YDNowPlayingAttributes.self) { ctx in
            LockScreenNowPlaying(s: ctx.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveArt(data: s.art, size: 52, corner: 10)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LiveBars(playing: s.playing).frame(width: 26, height: 20).padding(.top, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).font(.headline).lineLimit(1)
                        Text(s.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        LiveProgress(s: s)
                        LiveControls(playing: s.playing)
                    }
                }
            } compactLeading: {
                LiveArt(data: s.art, size: 22, corner: 6)
            } compactTrailing: {
                LiveBars(playing: s.playing).frame(width: 18, height: 14)
            } minimal: {
                LiveArt(data: s.art, size: 22, corner: 11)
            }
        }
    }
}

private struct LockScreenNowPlaying: View {
    let s: YDNowPlayingAttributes.ContentState
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                LiveArt(data: s.art, size: 56, corner: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title).font(.headline).lineLimit(1)
                    Text(s.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                LiveBars(playing: s.playing).frame(width: 24, height: 18)
            }
            LiveProgress(s: s)
            LiveControls(playing: s.playing)
        }
        .foregroundStyle(.white)
        .padding(14)
    }
}

private struct LiveArt: View {
    let data: Data?
    let size: CGFloat
    let corner: CGFloat
    var body: some View {
        Group {
            if let data, let img = UIImage(data: data) {
                Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.gray.opacity(0.4)
                    Image(systemName: "music.note").foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// 播放中：几根跳动的竖条；暂停：静止的短条
private struct LiveBars: View {
    let playing: Bool
    var body: some View {
        if playing {
            Image(systemName: "waveform")
                .resizable().aspectRatio(contentMode: .fit)
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .foregroundStyle(.white)
        } else {
            Image(systemName: "pause.fill")
                .resizable().aspectRatio(contentMode: .fit)
                .foregroundStyle(.white.opacity(0.7))
                .padding(2)
        }
    }
}

private struct LiveProgress: View {
    let s: YDNowPlayingAttributes.ContentState
    var body: some View {
        if s.duration > 1 {
            if s.playing, let start = s.startedAt {
                ProgressView(timerInterval: start...start.addingTimeInterval(s.duration), countsDown: false) {
                    EmptyView()
                } currentValueLabel: { EmptyView() }
                .tint(.white)
            } else {
                ProgressView(value: min(max(s.elapsed / s.duration, 0), 1)).tint(.white)
            }
        }
    }
}

private struct LiveControls: View {
    let playing: Bool
    var body: some View {
        HStack(spacing: 44) {
            Button(intent: YDLivePreviousIntent()) { Image(systemName: "backward.fill") }
            Button(intent: YDLiveToggleIntent()) { Image(systemName: playing ? "pause.fill" : "play.fill").font(.title2) }
            Button(intent: YDLiveNextIntent()) { Image(systemName: "forward.fill") }
        }
        .buttonStyle(.plain)
        .font(.title3)
        .foregroundStyle(.white)
    }
}
