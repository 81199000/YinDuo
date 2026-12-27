import SwiftUI

/// 展开（非半折叠）时选专辑：点水底封面 → 半折叠那整块上半屏（LyricLid 折叠态 + 封面流）原样浮上来，
/// 直接进浏览态。手势、显示、播放、6 秒沉回全是半折叠那套；回到播放态就沉回水里。
struct FlatShelfPicker: View {
    @ObservedObject var player: SongPlayer
    let size: CGSize
    let font: String
    let templateID: String
    let lyricW: CGFloat
    let camera: CGRect?
    @Binding var shown: Bool

    @ObservedObject private var flowMode = FoldFlowMode.shared
    @State private var lid = LidState(open: true)
    @State private var rise: CGFloat = 0
    @State private var entered = false

    /// 面板可见高度：和半折叠一样半屏
    private var panelH: CGFloat { (size.height * 0.5).rounded() }
    /// 交给盖板的高度多出底下那条歌词位：这里不放歌词，那条落在面板外被裁掉，
    /// 半折叠那套排版就把整块面板都给专辑用（专辑变大），显示 / 手势代码一行不改
    private var foldH: CGFloat { panelH + LidGeometry.foldStripH }

    /// 直板机：从下半屏弹出
    /// 鱼池专辑架一律从下半屏弹出、不带底板（直板机和 Duo 一样）
    private var mirror: Bool { true }
    /// 直板机专辑架：紧贴专辑——上沿留一点，下面放歌名歌手 + 让出底栏
    private var shelfSide: CGFloat { max(60, min(foldH * 0.56, size.width * 0.33)) }
    /// 盖板里专辑上沿（盖板自己的坐标）
    private var albumTopInLid: CGFloat { max(shelfSide / 2 + 8, foldH * 0.46) - shelfSide / 2 }
    /// 原半屏高度不动，只把专辑上方那块空白裁掉一半
    private var cropTop: CGFloat { mirror ? max(0, albumTopInLid / 2) : 0 }
    private var shownH: CGFloat { panelH - cropTop }
    /// 整块往上抬：专辑下面挂的歌名歌手要落在底栏上沿之上（Duo 内外屏原来被底栏压住）
    private var lift: CGFloat {
        guard mirror else { return 0 }
        let dockTop = size.height - max(6, LidGeometry.systemCorner - 41) - 82 * DockScale.factor(size)
        let albumBottom = size.height - shownH + albumTopInLid - cropTop + shelfSide
        return max(0, albumBottom + 6 + 52 + 8 - dockTop)
    }
    /// 黑胶伸出 1/3 + 放大余量
    private var vinylRoom: CGFloat { mirror ? shelfSide * 0.7 : 0 }

    var body: some View {
        ZStack(alignment: .top) {
            // 下半屏空白处：点一下 = 不选了，沉回去
            Color.black.opacity((mirror ? 0 : 0.35) * rise)
                .contentShape(Rectangle())
                .onTapGesture { flowMode.exitBrowse() }
            LyricLid(player: player, state: $lid, size: size, font: font, templateID: templateID,
                     topInset: LidGeometry.systemTop, lyricW: lyricW, camera: camera,
                     foldH: foldH, forceFlow: true)
                .frame(width: size.width, height: size.height, alignment: .top)
                // 遮罩往上多放一截，留给盒子顶上伸出来的黑胶（不然被裁平）
                // 矩形裁切走 clipShape（只设裁切框），原来 .mask 每帧整屏离屏合成一遍，调出专辑时 GPU 大头
                .clipShape(ShelfBand(top: mirror ? max(0, cropTop - vinylRoom) : 0, height: mirror ? shownH + vinylRoom : panelH))
                .offset(y: mirror ? size.height - shownH - cropTop - lift + (1 - rise) * shownH * 0.6 : -(1 - rise) * panelH * 0.6)
                .opacity(Double(rise))
        }
        .frame(width: size.width, height: size.height)
        .task {
            // 等折叠盖板把 stage 推上去再进浏览态
            for _ in 0..<40 where !flowMode.stage { try? await Task.sleep(for: .milliseconds(16)) }
            flowMode.enterBrowse(player: player)
            entered = true
            withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { rise = 1 }
        }
        .onChange(of: flowMode.phase) { _, p in
            guard entered, p == .playing else { return }
            withAnimation(.easeInOut(duration: 0.4)) { rise = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { shown = false }
        }
    }
}


/// 专辑架露出的那条横带（盖板坐标）
private struct ShelfBand: Shape {
    var top: CGFloat
    var height: CGFloat
    func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: height)) }
}
