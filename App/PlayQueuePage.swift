import SwiftUI

// 待播清单：设置（我的 → 外观设置）顶上「播放 · 待播清单」进来，在面板里左推进入、右滑 / ‹ 返回。
// 内容 = SongPlayer.queue / index：点一首直接跳过去放；左滑删（正在放的那首不能删）；「排序」后拖动把手调顺序；
// 「清空后面的」只留到正在放的这首（推荐流也停掉自动续）。规则在 PlayQueue.swift（有单测）。
// 排序中整个面板的拖动手势让开（`editing` 绑定回 MusicDock），免得拖歌时把面板拉下来。

/// 设置页里的入口行（嵌在 PondPickerForm 第一节）。
struct PlayQueueEntryRow: View {
    @ObservedObject var player: SongPlayer
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "list.bullet.below.rectangle").foregroundStyle(.cyan).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("待播清单").foregroundStyle(.primary)
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(player.hasQueue ? "\(player.queue.count) 首" : "空").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("playQueueEntry")
    }

    private var summary: String {
        guard let cur = player.current else { return "还没有在放的歌" }
        let left = max(0, player.queue.count - player.index - 1)
        return "正在放「\(cur.title)」 · 后面还有 \(left) 首"
    }
}
