import PondKit
import SwiftUI
import UIKit

// MARK: - 半折叠上半屏「封面流」+ 水面倒影
//
// 封面流：当前歌的封面居中正对，前后几首（待播队列）斜着叠在两侧——3D 排布、时长、缓动全走上游
// Coda 的 Cover Flow（翻面曲线抄自上游，见 CoverFlowFlipCurve）。左右滑切歌，跟手 + 1/3 阈值
// 和样式卡分页同一套手感；点中间那张翻到背面看歌名歌手专辑、作词作曲。
// 倒影：上半屏是封面类样式（完整封面 / 铺满裁剪 / 封面流）时，封面在下半屏水面靠折痕处投个轻倒影，
// 由鱼池的水面着色器画（和水底封面共用同一张贴图）。

/// 封面流的纯规则（不碰 UI，单测脚本 scripts/test-coverflow.sh 直接抽出来跑）
enum CoverFlowRules {
    /// 中间那张左右各画几张：上游按屏宽算的 reach，再被队列两头截断
    static func window(center: Int, count: Int, reach: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let c = min(count - 1, max(0, center))
        return max(0, c - reach)..<min(count, c + reach + 1)
    }

    /// 手指横向位移 → 封面流挪了几张（> 0 = 往下一首那边挪，左滑）。
    /// pitch = 手指走多远挪一张；一次最多挪一张，越过去或那边没歌了就带阻尼。
    /// 收拢态跟手：手指走一个书脊宽 = 挪一张，不限张数；越过队头队尾有阻尼
    static func stackShift(dx: CGFloat, pitch: CGFloat, center: Int, count: Int) -> CGFloat {
        guard pitch > 0, count > 0 else { return 0 }
        let s = -dx / pitch
        let lo = CGFloat(-center), hi = CGFloat(count - 1 - center)
        if s > hi { return hi + (s - hi) * 0.2 }
        if s < lo { return lo + (s - lo) * 0.2 }
        return s
    }

    /// 收拢态松手：按甩出去的预测落点算挪几张（可以一次挪好多张），夹在队列范围里
    static func stackCommit(dx: CGFloat, predicted: CGFloat, pitch: CGFloat, center: Int, count: Int) -> Int {
        guard pitch > 0, count > 0 else { return 0 }
        // 预测落点只信一半，不然轻轻一甩就飞出去十几张
        let s = -(dx + (predicted - dx) * 0.5) / pitch
        let lo = -center, hi = count - 1 - center
        return min(hi, max(lo, Int(s.rounded())))
    }

    static func shift(dx: CGFloat, pitch: CGFloat, hasPrev: Bool, hasNext: Bool) -> CGFloat {
        guard pitch > 0 else { return 0 }
        let s = -dx / pitch
        let open = s > 0 ? hasNext : hasPrev
        guard open else { return s * 0.2 }
        let a = abs(s)
        return a <= 1 ? s : (1 + (a - 1) * 0.2) * (s < 0 ? -1 : 1)
    }

    /// 松手：+1 下一首，-1 上一首，0 弹回。拖过 1/3 张，或甩得够快（预测落点过半张且同方向）就切。
    static func commit(dx: CGFloat, predicted: CGFloat, pitch: CGFloat, hasPrev: Bool, hasNext: Bool) -> Int {
        guard dx != 0, pitch > 0 else { return 0 }
        let step = dx < 0 ? 1 : -1
        guard step > 0 ? hasNext : hasPrev else { return 0 }
        let flung = abs(predicted) > pitch / 2 && predicted.sign == dx.sign && abs(dx) > 12
        return abs(dx) > pitch / 3 || flung ? step : 0
    }

    /// 翻面圈数（每点一下 +1，连续转，不倒着转回来）→ 给上游 pose 的 flip（±2 = 背面，4 = 转回正面）。
    /// eased = 上游的翻面缓动（一离开就快、落定慢）
    static func flip(turns: CGFloat, eased: (CGFloat) -> CGFloat) -> CGFloat {
        let n = turns.rounded(.down)
        return 2 * (n + eased(turns - n))
    }

    /// 这个 flip 看到的是背面吗（转过 90° 到 270° 之间）
    static func showsBack(_ flip: CGFloat) -> Bool {
        let a = flip.truncatingRemainder(dividingBy: 4)
        let p = a < 0 ? a + 4 : a
        return p > 1 && p < 3
    }

    /// 两边邻居被推开多少（0…1，给上游 spread 的 flip）：只看「转离正面多远」，
    /// 0 正面 → 侧立 0.71 → 背面 1 → 又回正面 0；上游翻面时邻居推开的就是 flip = 1 那一档
    static func spreadFlip(_ flip: CGFloat) -> CGFloat {
        let a = flip.truncatingRemainder(dividingBy: 4)
        let p = a < 0 ? a + 4 : a
        return sin((p <= 2 ? p : 4 - p) * .pi / 4)
    }

    /// 上半屏封面在屏幕上的方块（倒影按它镜像）；完全虚化没有封面形状 → nil。
    /// upper = 上半屏（宽 × 折痕高）；flow = 封面流中间那张的中心和边长
    static func coverRect(style: FoldCoverStyle, upper: CGSize, flow: (center: CGPoint, side: CGFloat)?) -> CGRect? {
        let w = upper.width, h = upper.height
        guard w > 0, h > 0 else { return nil }
        switch style {
        case .flow:
            guard let f = flow, f.side > 0 else { return nil }
            return CGRect(x: f.center.x - f.side / 2, y: f.center.y - f.side / 2, width: f.side, height: f.side)
        }
    }
}

// MARK: - 播放态 / 浏览态
//
// 播放态（默认）：当前歌的封面沉进下半屏水底（水底封面 + 歌名），上半屏两侧专辑往左右让开，
// 中间空出来只放当前这一句歌词。
// 浏览态：上半屏左右滑进入；当前歌词掉进水里，水底封面浮上来回到中间，专辑连成一排（封面流）。
// 左右滑只挪浏览光标、不切歌；在中间那张上往下滑 = 专辑掉进水里、播放这首、回播放态；
// 停手 6 秒或点空白处 = 回播放态，继续放原来那首。

enum FoldFlowPhase: Equatable {
    case playing
    case browsing
}

/// 两态切换的纯规则（单测 scripts/test-coverflow.sh 直接抽出来跑）
enum FoldFlowModeRules {
    /// 停手多久退回播放态（秒）
    static let idleTimeout: Double = 6
    /// 往下滑多远算「掉进水里」（pt）
    static let dropDistance: CGFloat = 70

    /// 一把拖动锁定方向后该怎么处理
    enum DragIntent: Equatable {
        /// 不归封面流管（底部信息条上换样式 / 播放态竖着拖）
        case none
        /// 进浏览态，并开始跟手挪光标
        case enterBrowse
        /// 浏览态里横着拖：跟手挪光标
        case browse
        /// 浏览态里在中间那张上往下拖：专辑跟着往下沉
        case dropDrag
    }

    /// horizontal = 方向锁定为横向；inFlow = 起点在封面区（不在底部信息条）；onCenter = 起点在中间那张上；
    /// down = 竖向且往下
    static func intent(phase: FoldFlowPhase, horizontal: Bool, down: Bool, inFlow: Bool, onCenter: Bool) -> DragIntent {
        guard inFlow else { return .none }
        if horizontal { return phase == .playing ? .enterBrowse : .browse }
        guard phase == .browsing, down, onCenter else { return .none }
        return .dropDrag
    }

    /// 松手：往下滑够远，或者往下甩得够快（预测落点过两倍阈值且手指至少走了 24pt），并且主要是竖着
    static func dropsToPlay(dx: CGFloat, dy: CGFloat, predictedDy: CGFloat) -> Bool {
        guard dy > 0, dy > abs(dx) * 1.2 else { return false }
        return dy >= dropDistance || (predictedDy >= dropDistance * 2 && dy >= 24)
    }

    /// 浏览光标挪一步（不越过队列两头）
    static func moveCursor(_ cursor: Int, by step: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(count - 1, max(0, cursor + step))
    }

    /// 停手超时了吗（now / lastTouch 单位秒）
    static func timedOut(lastTouch: Double, now: Double) -> Bool { now - lastTouch >= idleTimeout }
    /// 离超时还剩几秒（≥ 0）
    static func remaining(lastTouch: Double, now: Double) -> Double { max(0, idleTimeout - (now - lastTouch)) }

    /// 在浏览态点了一下：点中间那张 = 直接播放它；点别处（空白）= 回播放态。播放态点按照旧（切字体背景）
    enum TapAction: Equatable { case flip, play, exitBrowse, toggleHalo }
    static func tap(phase: FoldFlowPhase, onCenter: Bool) -> TapAction {
        guard phase == .browsing else { return .toggleHalo }
        return onCenter ? .play : .exitBrowse
    }

    /// 回播放态时要不要换歌：光标停在别的歌上才跳过去；还是正在放的那首就只续播
    static func playTarget(cursor: Int, playing: Int, count: Int) -> Int? {
        guard count > 0, cursor >= 0, cursor < count, cursor != playing else { return nil }
        return cursor
    }

    /// 播放态两侧让开：距中间 distance 的那张横向再往外推多少（amount 0…1 = 让开进度）
    static func spreadX(_ distance: CGFloat, push: CGFloat, amount: CGFloat) -> CGFloat {
        min(1, max(-1, distance)) * push * amount
    }

    /// 让开的距离：把第一个邻居推到「中间留出 ≥ 屏宽 45%」的位置，至少推半张
    static func push(screenW: CGFloat, side: CGFloat, firstX: CGFloat) -> CGFloat {
        let want = screenW * 0.45 / 2 + side * 0.32   // 邻居斜着时朝里那条边离它中心大约 0.32 张
        return max(side * 0.5, want - firstX)
    }

    /// 晃动：最多 ±8°（陀螺仪那边软限位到 ±12°，等比缩下来）
    static let tiltMax: Double = 8
    static func tiltDegrees(_ radians: Double) -> Double {
        let d = radians * 180 / .pi * tiltMax / 12
        return min(tiltMax, max(-tiltMax, d))
    }
    /// 视差：中间那张离眼睛近，跟着晃得多；越往两边越远、挪得越少（每度挪几 pt）
    static func parallax(_ distance: CGFloat) -> CGFloat { 1.6 * (1 - 0.5 * min(1, abs(distance))) }
    /// 半折叠封面流：下半屏水池放水底封面 + 歌名；浏览态也不浮上来（选中新歌掉下去后才换成新的那张）
    static func pondCover(fold: Bool, stage: Bool, phase: FoldFlowPhase) -> Bool { fold && stage }

    /// 浏览态字幕透明度：离中间 distance 张（拖动中跟着交叉淡入淡出，只有最靠中间的两张有字），
    /// spread = 让开进度（播放态 1 = 字幕藏起来）
    static func captionOpacity(distance: CGFloat, spread: CGFloat) -> Double {
        let near = max(0, 1 - abs(distance))
        return Double(near * (1 - min(1, max(0, spread))))
    }
    /// 字幕缩放：水底字图按原尺寸画（标题最大 40pt），上半屏封面下面空间小 → 等比缩到放得下，最多 0.75
    static func captionScale(room: CGFloat, height: CGFloat) -> CGFloat {
        guard height > 0 else { return 0.75 }
        return max(0.4, min(0.75, room / height))
    }

    /// 播放态歌词块（当前句 + 后两句）的竖直位置：信息条不显示了，空档一直用到折痕。
    /// 歌词块 = 当前句中心往上 ~blockAbove、往下 ~blockBelow（后两句），整块在 [slotTop, foldH] 里居中；
    /// 当前句不高于专辑中心（slotMid），也不让后两句压过折痕。
    static let lyricBlockAbove: CGFloat = 26
    static let lyricBlockBelow: CGFloat = 62 + 46 + 16
    static func lyricFocusY(slotTop: CGFloat, slotMid: CGFloat, foldH: CGFloat) -> CGFloat {
        let centered = (slotTop + foldH) / 2 - (lyricBlockBelow - lyricBlockAbove) / 2
        let lowest = foldH - lyricBlockBelow
        return max(min(slotMid, lowest), min(centered, lowest))
    }

    /// 歌词能用的宽度：中间空档（两个邻居朝里那条边之间）扣掉两边各 12pt，不超过屏宽 - 56
    static func lyricWidth(screenW: CGFloat, side: CGFloat, firstX: CGFloat, push: CGFloat) -> CGFloat {
        let gap = 2 * (firstX + push - side * 0.32) - 24
        return max(160, min(screenW - 56, gap))
    }
}

/// 歌词落水的「静音区」：进浏览态那一刻，正在显示的那句马上落水（forced），之后到回播放态之间
/// 唱完的句子都不显示、也不落字（歌词被藏起来了，字不能凭空掉下来）。
struct LidDropHush: Equatable {
    /// 被提前落水的那句（行号 + 原文，换歌后同号不同句不会误伤）
    var forcedID: Int?
    var forcedText = ""
    /// 提前落水的时刻（播放进度，秒）
    var forcedAt: Double = 0
    /// 静音区：[from, until)，until = nil 表示还在浏览
    var from: Double?
    var until: Double?

    var isEmpty: Bool { forcedID == nil && from == nil }

    /// 这一句实际什么时候落水（t = 现在的播放进度；往回拖过了提前落水的时刻就不算）
    func end(id: Int, text: String, end: Double, t: Double) -> Double {
        if id == forcedID, text == forcedText, t >= forcedAt - 1 { return min(end, forcedAt) }
        return end
    }

    /// 这一句被静音了吗（在浏览期间唱完，且不是被提前落水的那句；往回拖到静音区之前就不算）
    func silenced(id: Int, text: String, end: Double, t: Double) -> Bool {
        if id == forcedID, text == forcedText { return false }
        guard let from, t >= from - 1 else { return false }
        return end >= from && end < (until ?? .infinity)
    }

    /// 舞台上正在显示的那句 = 第一句还没唱完的（开唱前的预告也算在显示）
    static func stageLine(t: Double, ends: [Double]) -> Int? { ends.firstIndex { t < $0 } }
}

extension LidDropHush {
    /// 歌词盖板和落字用的句子：提前落水的那句改结束时间，静音的去掉
    func apply(_ lines: [LyricLine], t: Double) -> [LyricLine] {
        guard !isEmpty else { return lines }
        return lines.compactMap { l in
            if silenced(id: l.id, text: l.text, end: l.end, t: t) { return nil }
            let e = end(id: l.id, text: l.text, end: l.end, t: t)
            guard e != l.end else { return l }
            return LyricLine(id: l.id, start: min(l.start, e), end: e, text: l.text, words: l.words,
                             translation: l.translation)
        }
    }
}

/// 半折叠封面流播放态 / 浏览态（上半屏手势、下半屏水底封面、落字都看它）
@MainActor
final class FoldFlowMode: ObservableObject {
    static let shared = FoldFlowMode()
    @Published private(set) var phase: FoldFlowPhase = .playing
    /// 浏览光标（队列下标）
    @Published private(set) var cursor = 0
    /// 上半屏正在显示封面流（半折叠 + 盖板 + 封面流样式）；LyricLid 推进来
    @Published private(set) var stage = false
    private(set) var hush = LidDropHush()
    private var lastTouch: Double = 0
    private var idle: Task<Void, Never>?
    private weak var player: SongPlayer?

    static let spring = Animation.spring(response: 0.55, dampingFraction: 0.86)

    var browsing: Bool { phase == .browsing }
    /// 停手不自动弹回正在放的那首（半折叠 / 听歌模式：滑到哪停哪）；只有鱼池弹出的专辑架停手会沉回去
    var keepBrowse = false

    private var stageOff: Task<Void, Never>?

    /// 同时可能有好几块 LyricLid（换布局时新的先出现、旧的后消失）：谁都没在折叠展示才算真关
    private var holders: Set<UUID> = []

    func setStage(_ on: Bool, id: UUID) {
        if on { holders.insert(id) } else { holders.remove(id) }
        applyStage(!holders.isEmpty)
    }

    private func applyStage(_ on: Bool) {
        stageOff?.cancel(); stageOff = nil
        if !on {
            if keepBrowse && browsing {
                // 半折叠拿在手里铰链角度会抖，折叠布局可能闪断一下又回来：浏览位置先留着，真离开 1 秒再收
                stageOff = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled, !self.stage else { return }
                    self.exitBrowse(animated: false); self.hush = LidDropHush()
                }
            } else {
                exitBrowse(animated: false); hush = LidDropHush()
            }
        }
        if stage != on { stage = on }
        GlassTiltMotion.shared.glassTiltSet(flowShown: on)
    }

    /// 进浏览态：光标从正在放的那首开始，正在显示的那句歌词马上落水
    func enterBrowse(player: SongPlayer) {
        guard stage else { return }
        guard phase == .playing else { touch(); return }
        self.player = player
        let t = player.currentTime
        var h = LidDropHush()
        if let k = LidDropHush.stageLine(t: t, ends: player.lines.map(\.end)) {
            h.forcedID = player.lines[k].id
            h.forcedText = player.lines[k].text
            h.forcedAt = t
        }
        h.from = t
        // 直板机：歌词在上、专辑在下，选专辑时歌词照常走，不落水不静音
        hush = FoldFlowLayout.mirror && FoldFlowLayout.stage ? LidDropHush() : h
        cursor = player.queue.isEmpty ? 0 : player.index
        withAnimation(Self.spring) { phase = .browsing }
        player.browseAhead(from: cursor)
        touch()
        debugWalk()
    }

    func move(by step: Int, count: Int) {
        cursor = FoldFlowModeRules.moveCursor(cursor, by: step, count: count)
        player?.browseAhead(from: cursor)
        touch()
    }

    /// YD_SHELF_WALK=1：自动一张张往后翻，日志里看队列有没有提前续上
    private func debugWalk() {
        guard ProcessInfo.processInfo.environment["YD_SHELF_WALK"] == "1" else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<25 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.browsing, let p = self.player else { return }
                self.move(by: 1, count: p.queue.count)
                NSLog("shelf-walk cursor=%d count=%d playing=%d", self.cursor, p.queue.count, p.index)
            }
        }
    }

    /// 有操作：重新计时 6 秒
    func touch() {
        lastTouch = CACurrentMediaTime()
        guard idle == nil, phase == .browsing, !keepBrowse else { return }
        idle = Task { @MainActor [weak self] in
            while true {
                guard let self, self.phase == .browsing, !self.keepBrowse, !Task.isCancelled else { self?.idle = nil; return }
                let now = CACurrentMediaTime()
                if FoldFlowModeRules.timedOut(lastTouch: self.lastTouch, now: now) {
                    self.idle = nil
                    self.exitBrowse()
                    return
                }
                let wait = FoldFlowModeRules.remaining(lastTouch: self.lastTouch, now: now)
                try? await Task.sleep(for: .seconds(max(0.1, wait)))
            }
        }
    }

    /// 回播放态（继续放原来那首）。静音区封口：浏览期间唱完的句子不补落
    func exitBrowse(animated: Bool = true) {
        idle?.cancel()
        idle = nil
        guard phase == .browsing else { return }
        if hush.from != nil { hush.until = player?.currentTime ?? hush.from }
        if animated {
            withAnimation(Self.spring) { phase = .playing }
        } else {
            phase = .playing
        }
    }

    /// 换歌了：上一首的静音区和提前落水的那句都作废（新歌时间从 0 起，不能被旧区间误伤）；
    /// 还在浏览就从新歌开头起静音
    func songChanged() {
        hush = browsing && !(FoldFlowLayout.mirror && FoldFlowLayout.stage) ? LidDropHush(from: 0) : LidDropHush()
    }
}

/// 封面流跟手机晃（度，已缩到 ±8°）。GlassTiltMotion 推进来，只有封面流那几张卡看它
@MainActor
final class FoldFlowTilt: ObservableObject {
    static let shared = FoldFlowTilt()
    /// x = 左右（手机右边往下压为正），y = 前后
    @Published private(set) var deg: SIMD2<Double> = .zero

    /// rad = GlassTiltMotion 算好的角度（弧度，已软限位 ±12°）
    func set(_ rad: SIMD2<Float>) {
        let d = SIMD2(FoldFlowModeRules.tiltDegrees(Double(rad.x)), FoldFlowModeRules.tiltDegrees(Double(rad.y)))
        // 小于半度不推：每推一次整排专辑都要重算
        let moved = abs(d.x - deg.x) > 0.5 || abs(d.y - deg.y) > 0.5
        if moved || (d == .zero && deg != .zero) { deg = d }
    }
}

/// 封面流排在上半屏哪块：折痕上方扣掉底部「正在播放」信息条
/// 半折叠上半屏的「CD 架」排布（照 QQ 音乐半折叠那排）：中间一张正对，两侧的盒子斜着紧挨成一排，
/// 每张都有厚度、靠外那侧露出书脊；滑动时经过中间的那张先转成一条细书脊，再翻到另一边。
/// 接口和上游 YDCoverFlowGeometry 一样（side / center / reach / x / dimming / spread / transform），排布换成自己的。
struct CDShelfGeometry: Equatable {
    /// 两侧盒子的倾斜角
    static let sideAngle: Double = 60
    /// 中间到第一张的距离 / 之后每张的间距（按封面边长算）
    static let firstGap: CGFloat = 0.84
    static let step: CGFloat = 0.25
    static let sideScale: CGFloat = 1.0
    static let perspective: CGFloat = 0.22
    /// 盒子厚度（按封面边长算）
    static let depth: CGFloat = 0.065

    let side: CGFloat
    let center: CGPoint
    let reach: Int
    /// 收拢进度：0 = 展开（看得见封面），1 = 拖动中全部竖起来、书脊朝前挤成一排
    var stack: CGFloat = 0
    /// 每张自己的收拢进度：离中间越近越"晚展开"——两侧先让开，中间那张最后才转正
    func stackFor(_ distance: CGFloat) -> CGFloat {
        // 所有盒子同步展开（不让中间那张单独晚一拍再转正）
        _ = distance
        return stack
    }

    func stacked(_ k: CGFloat) -> CDShelfGeometry {
        var g = self
        g.stack = min(1, max(-0.04, k))
        return g
    }

    /// 收拢后相邻两张的间距（按封面边长算）
    static let stackStep: CGFloat = 0.23
    static let stackAngle: Double = 64

    init(size: CGSize, stage: Bool = false) {
        if stage {
            // 听歌模式整屏：专辑放大、往上提，下面留给歌名歌手 + 歌词
            #if targetEnvironment(macCatalyst)
            // Mac：窗口大，专辑缩小一圈（封顶 300），把位置让给歌词
            side = max(60, min(size.width * 0.30, size.height * 0.30, 300))
            #else
            side = max(60, min(size.width * 0.46, size.height * 0.40)) * (FoldFlowLayout.mirror ? 1.2 : 1)
            #endif
            if FoldFlowLayout.mirror {
                // 镜像：专辑贴下面靠近底栏，歌名歌手挂在专辑下面
                center = CGPoint(x: size.width / 2, y: size.height + 10 - FoldFlowLayout.stageCaptionH - side * 0.75)
            } else {
                center = CGPoint(x: size.width / 2, y: FoldFlowLayout.stageTop + max(0, side * 0.33 - FoldFlowLayout.stageTop + 12) + side / 2)   // 只下移到黑胶伸出 1/3 时顶上不出屏
            }
        } else if FoldFlowLayout.land {
            // 横屏高度矮：专辑占满可用高度（不缩小）
            // size.height 比胶囊上沿低一截：留 32pt，专辑 + 顶上伸出 1/3 的黑胶整个放得下，下沿贴着胶囊
            // 横屏高度紧：黑胶只伸出 1/6，专辑尽量大——黑胶顶贴屏幕上沿、专辑下沿压在胶囊上方 12pt
            // 实测 size.height 下沿 ≈ 胶囊上沿
            let dockTop = size.height
            let peek = 0.92 * FoldFlowLayout.landVinylPeek
            side = max(60, min((dockTop - 12 - 4) / (1 + peek), size.width * 0.34))
            center = CGPoint(x: size.width / 2, y: 4 + side * peek + side / 2)
        } else {
            side = max(60, min(size.height * 0.56, size.width * 0.33))
            center = CGPoint(x: size.width / 2, y: max(side / 2 + 8, size.height * 0.46))
        }
        let slots = (size.width / 2 / side - Self.firstGap) / Self.step
        reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    var thickness: CGFloat { max(4, side * Self.depth) }

    func x(_ distance: CGFloat) -> CGFloat {
        let near = min(1, max(-1, distance))
        // 直板机听歌模式：两侧专辑往中间靠
        let gap = FoldFlowLayout.mirror && FoldFlowLayout.stage ? Self.firstGap * 0.82 : Self.firstGap
        let open = (near * gap + (distance - near) * Self.step) * side
        // 收拢时中间留一道缝，书脊在缝里换边
        // 中缝 0.24：过中线那两张（各离中线半格）盒子带厚度刚好不重叠；0.16 时会插进对方 6% 边长，层级一换就像穿模闪一下
        let packed = (distance * Self.stackStep + near * 0.24) * side
        return open + (packed - open) * stack
    }

    /// 收拢态手指走多远 = 挪一张
    var stackPitch: CGFloat { max(16, side * Self.stackStep) }

    /// 一屏要画几张（收拢时挤得多，得多画）
    func visibleReach(width: CGFloat) -> Int {
        guard stack > 0.01 else { return reach + 1 }
        return max(reach + 1, Int((width / 2 / stackPitch).rounded(.up)) + 1)
    }

    func dimming(_ distance: CGFloat) -> Double {
        let d = abs(distance)
        return Double(min(0.25, min(1, d) * 0.04 + max(0, d - 1) * 0.03))
    }

    /// 中间那张翻面时两侧让开
    func spread(_ distance: CGFloat, flip: CGFloat) -> CGFloat {
        min(1, max(-1, distance)) * abs(flip) * side * 0.6
    }

    /// 离中间多远 → 斜多少度：离开中间很快就斜过去（半张距离已经快成书脊），两侧都是同一个角度
    func angle(_ distance: CGFloat, flip: CGFloat) -> Double {
        let near = min(1, max(-1, distance))
        let t = min(1, abs(near) / 0.62)
        let ease = t * t * (3 - 2 * t)
        let centered = 1 - abs(near)
        // 选中那张微微侧 9°，右边露出一点盒子厚度（QQ 那样不是死板的正对）
        let rest = -15 * Double(centered * centered)
        let open = Double(flip * centered) * 90 - Double(near < 0 ? -ease : ease) * Self.sideAngle + rest
        guard stack > 0 else { return open }
        let stack = stackFor(distance)
        // 收拢：两侧都转到快侧对（书脊朝前），越靠中间越竖，正中间是 90°（只剩一条书脊）。
        // 过中间是从 +90° 换到 -90°——同一个侧对姿态，看不出翻，不会转过正面（旧版从 +80° 经 0° 转到 -80°，像陀螺转一圈）
        let k = min(1, abs(distance) / 0.5)
        let packed = -(distance < 0 ? -1 : 1) * (90 - (90 - Self.stackAngle) * Double(k))
        // 避开正好 ±90°：那时投影矩阵退化（不可逆），SwiftUI 会扔掉变换、按原样画一帧整张平面封面——就是松手那一下"闪出一整张"
        return open + (packed - open) * Double(stack)
    }

    static func avoidEdgeOn(_ a: Double) -> Double {
        let r = a.truncatingRemainder(dividingBy: 180)
        let off = abs(r) - 90
        guard abs(off) < 2 else { return a }
        // 推到 88° / 92°（侧对，看着还是一条线）
        return a + (off >= 0 ? 2 - off : -2 - off) * (r < 0 ? -1 : 1)
    }

    func pose(_ distance: CGFloat, flip: CGFloat = 0, edgeSafe: Bool = true) -> CATransform3D {
        let near = min(1, max(-1, distance))
        let centered = 1 - abs(near)
        let lift = 1 + 0.1 * abs(sin(flip * .pi / 2)) * centered
        // 收拢时整排一样高（略缩一点，挤在一起不顶天）
        let scale = (1 - abs(near) * (1 - Self.sideScale)) * lift * (1 - 0.06 * stack)
        var persp = CATransform3DIdentity
        persp.m34 = -Self.perspective / side
        // 收拢成书脊时绕盒子厚度的中线转（过中线 +90° ↔ -90° 盒子原地镜像，位置不错开）
        let pivot = thickness / 2 * stack
        var m = CATransform3DMakeTranslation(0, 0, pivot)
        let a = angle(distance, flip: flip)
        // 收拢态封面那面正好侧对时由 coverOpacity 藏掉，不用再推开角度（推开会让书脊和封面错位闪一下）
        let safe = edgeSafe && stack < 0.5
        m = CATransform3DConcat(m, CATransform3DMakeRotation((safe ? Self.avoidEdgeOn(a) : a) * .pi / 180, 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(0, 0, -pivot))
        // 共用一个镜头：收拢时盒子先摆到书架上的位置，再统一按屏幕中线做透视（QQ 音乐那样）——
        // 露哪一面、露多少全由同一个透视算出来，过中线连续，相邻盒子不会各算各的透视互相插进去。
        // 展开态仍按各自中心透视（大小、样子保持原样），收拢程度在两者之间平滑过渡
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(cameraX(distance), 0, 0))
        m = CATransform3DConcat(m, persp)
        return CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1), m)
    }

    /// 放进透视里的那段横向位置（剩下的由视图 offset 负责）
    func cameraX(_ distance: CGFloat) -> CGFloat { x(distance) * stack }
    func offsetX(_ distance: CGFloat) -> CGFloat { x(distance) * (1 - stack) }

    /// 收拢态封面那面正对中线时：只剩一条看不见的线，且投影退化，直接不画
    func coverOpacity(_ distance: CGFloat, flip: CGFloat = 0) -> Double {
        guard stack > 0.5 else { return 1 }
        let a = abs(angle(distance, flip: flip).truncatingRemainder(dividingBy: 180))
        return abs(a - 90) < 1 && abs(cameraX(distance)) < thickness ? 0 : 1
    }

    /// 封面那一面（视图 = side × side，左上角起）
    func transform(_ distance: CGFloat, flip: CGFloat = 0) -> CATransform3D {
        let toOrigin = CATransform3DMakeTranslation(-side / 2, -side / 2, 0)
        let back = CATransform3DMakeTranslation(side / 2, side / 2, 0)
        return CATransform3DConcat(CATransform3DConcat(toOrigin, pose(distance, flip: flip)), back)
    }

    /// 书脊那一面（视图 = 厚度 × side，和封面同一个左上角）：竖在靠外那条边上，往后伸一个厚度
    func spineTransform(_ distance: CGFloat, flip: CGFloat = 0) -> CATransform3D {
        let t = thickness
        let outer: CGFloat = angle(distance, flip: flip) > 0 ? -1 : 1
        var m = CATransform3DMakeTranslation(-t / 2, -side / 2, 0)
        m = CATransform3DConcat(m, CATransform3DMakeRotation(outer * .pi / 2, 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(outer * side / 2, 0, -t / 2))
        // 书脊按原始角转：过中线时 +90°（左沿书脊）和 -90°（右沿书脊）画出来是同一个正对的书脊，接得上
        m = CATransform3DConcat(m, pose(distance, flip: flip, edgeSafe: false))
        return CATransform3DConcat(m, CATransform3DMakeTranslation(side / 2, side / 2, 0))
    }

    /// 书脊转到朝向屏幕的程度（0 = 侧对看不见，1 = 正对）：控制明暗
    func spineFacing(_ distance: CGFloat, flip: CGFloat = 0) -> CGFloat {
        CGFloat(abs(sin(angle(distance, flip: flip) * .pi / 180)))
    }
}

enum FoldFlowLayout {
    static func size(width: CGFloat, foldH: CGFloat) -> CGSize {
        CGSize(width: width, height: max(120, foldH - LidGeometry.foldStripH))
    }
    static func geometry(width: CGFloat, foldH: CGFloat) -> CDShelfGeometry {
        CDShelfGeometry(size: size(width: width, foldH: foldH), stage: stage)
    }
    /// 听歌模式（展开整屏）排法：正在放的专辑大、居中靠上，播放态不沉不让开，
    /// 专辑下面一直挂歌名歌手，歌词在歌名歌手下面（不再夹在两张专辑中间）。
    /// 听歌模式只在展开时有，半折叠不会同时出现，所以用一个全局开关，YinDuoApp 每帧写。
    nonisolated(unsafe) static var stage = false
    /// 上下半折叠上半屏：背景和听歌模式一样换成随专辑颜色的黑玻璃 + 倒影
    nonisolated(unsafe) static var foldGlass = false
    static var glass: Bool { stage || foldGlass }
    /// 直板机：上下镜像——CD 架在下半屏、上滑落水；听歌模式专辑在下、歌词在上。YinDuoApp 每帧写。
    nonisolated(unsafe) static var mirror = false
    /// 直板机横屏听歌：Duo 半折叠上半屏那套，播放时正在放的那张原大小挪到左边，右侧专辑让开，歌词放中间空档。YinDuoApp 每帧写。
    nonisolated(unsafe) static var land = false
    /// 横屏：左边让开灵动岛
    /// YinDuoApp 每帧按安全区写
    nonisolated(unsafe) static var landPadX: CGFloat = 28
    nonisolated(unsafe) static var landPadR: CGFloat = 28
    /// 横屏黑胶伸出多少（竖屏 1/3）
    static let landVinylPeek: CGFloat = 1.0 / 6

    /// 听歌模式专辑上沿（让开状态栏）
    static let stageTop: CGFloat = 70
    /// 听歌模式歌名歌手占的高度（专辑下沿到歌词之间）
    static let stageCaptionH: CGFloat = 86
    /// 翻面时长：上游的
    static var flipDuration: Double { CoverFlowFlipCurve.flip }
    /// 手指走多远 = 挪一张：中间那张到第一个邻居的横向距离（中间区域封面 1:1 跟手）
    static func pitch(_ g: CDShelfGeometry) -> CGFloat { max(40, g.x(1)) }
    /// 中间那张的点按区（屏幕坐标 = 盖板坐标，盖板从屏幕顶开始）
    static func centerRect(_ g: CDShelfGeometry) -> CGRect {
        CGRect(x: g.center.x - g.side / 2, y: g.center.y - g.side / 2, width: g.side, height: g.side)
    }
    /// 播放态两侧往外让多远
    static func push(width: CGFloat, _ g: CDShelfGeometry) -> CGFloat {
        FoldFlowModeRules.push(screenW: width, side: g.side, firstX: g.x(1))
    }
    /// 播放态歌词那一格：两侧专辑让开后中间的空档（屏幕坐标；歌词中心 = 中间那张的中心）
    static func lyricSlot(width: CGFloat, foldH: CGFloat) -> CGRect {
        let g = geometry(width: width, foldH: foldH)
        if land {
            // 当前专辑挪到左边后，它右沿到右侧让开那张朝里那条边之间
            let left = landPadX + g.side + 24
            let right = min(width - landPadR, g.center.x + g.x(1) + push(width: width, g) - g.side * 0.32 - 16)
            return CGRect(x: left, y: g.center.y - g.side / 2, width: max(160, right - left), height: g.side)
        }
        if stage && mirror {
            let top: CGFloat = 80, bottom = g.center.y - g.side / 2 - 16
            return CGRect(x: 28, y: top, width: width - 56, height: max(80, bottom - top))
        }
        if stage {
            let top = g.center.y + g.side / 2 + stageCaptionH
            return CGRect(x: 28, y: top, width: width - 56, height: max(80, foldH - top))
        }
        let w = FoldFlowModeRules.lyricWidth(screenW: width, side: g.side, firstX: g.x(1), push: push(width: width, g))
        return CGRect(x: g.center.x - w / 2, y: g.center.y - g.side / 2, width: w, height: g.side)
    }
}

/// 背面那几行字
struct FoldFlowInfo: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var lyricist = ""
    var composer = ""
    var quality = ""
    var source = ""
}

/// 封面流这一帧要画什么（LyricLid 从 player 里取，往下传给封面卡）
struct FoldFlowState: Equatable {
    /// 队列每首的封面（远程 URL）；队列空 = 只有正在放的那一张
    var covers: [URL?]
    /// 正中间那首在 covers 里的下标
    var center: Int
    /// 正在放的那首本地封面（队列空时用；已经装好时中间那张也用它，不等下载）
    var current: URL?
    /// 中间那首已经装好（current 就是它的封面）
    var currentLoaded = false
    /// 拖动中挪了几张（> 0 往下一首那边）
    var shift: CGFloat = 0
    /// 翻面圈数（整数 = 静止，偶数正面、奇数背面）
    var turns: CGFloat = 0
    var info = FoldFlowInfo()
    /// 让开进度：0 = 浏览态连成一排，1 = 播放态两侧让开、中间那张沉下去
    var spread: CGFloat = 0
    /// 往下滑把中间那张往水里按的进度（0…1）
    var drop: CGFloat = 0
    /// 每首的歌名 / 歌手（和 covers 一一对应）：浏览态封面下面的字幕
    var titles: [String] = []
    var artists: [String] = []
    /// 字幕字体（和水底歌名同一个：CoverCaption.fontName）
    var captionFont = AppFonts.round
    /// 中间那张是不是正在放（左下角圆钮显示暂停 / 播放）
    var playing = false
    /// 收拢进度（拖动中 1，松手展开回 0）
    var stack: CGFloat = 0
    /// 正在放那首在 covers 里的下标 / 是否在出声（直板机听歌模式：那张盒子伸出黑胶）
    var nowIndex = 0
    var nowPlaying = false

    /// 第 i 张画哪张封面。听歌模式一律用队列封面：点播放后「正在放的封面」会先清空再装新的，换来换去闪一下
    func url(_ i: Int) -> URL? {
        if FoldFlowLayout.stage { return covers[i] ?? (i == center ? current : nil) }
        return i == center && currentLoaded ? (current ?? covers[i]) : covers[i]
    }
}

@MainActor
extension FoldFlowState {
    /// cursor = 浏览光标（nil = 正在放的那首居中）
    init(player: SongPlayer, shift: CGFloat, turns: CGFloat, cursor: Int? = nil) {
        if player.queue.isEmpty {
            covers = [player.cover]
            titles = [player.title]
            artists = [player.artist]
            center = 0
        } else {
            covers = player.queue.map(\.coverURL)
            titles = player.queue.map(\.title)
            artists = player.queue.map(\.artist)
            center = cursor.map { min(max(0, $0), player.queue.count - 1) } ?? player.index
        }
        current = player.cover
        currentLoaded = (player.queue.isEmpty || player.isCurrentTrackLoaded) && center == player.index || player.queue.isEmpty
        self.shift = shift
        self.turns = turns
        playing = player.isPlaying && (player.queue.isEmpty || center == player.index)
        nowIndex = player.queue.isEmpty ? 0 : player.index
        nowPlaying = player.isPlaying
        if !player.queue.isEmpty, center != player.index {
            // 浏览到别的歌：背面只有队列里有的那几样
            let song = player.queue[center]
            info = FoldFlowInfo(title: song.title, artist: song.artist, album: song.album)
        } else {
            info = FoldFlowInfo(title: player.title, artist: player.artist, album: player.info?.albumName ?? "",
                                lyricist: player.lyricCredits.lyricist, composer: player.lyricCredits.composer,
                                quality: player.qualityLabel, source: player.hasQueue ? player.sourceName : "")
        }
    }
    var hasPrev: Bool { center > 0 }
    var hasNext: Bool { center + 1 < covers.count }
}

/// 封面流本体：上游 Cover Flow 的 3D 排布 + 背后一层当前封面的重虚化底色
struct FoldCoverFlow: View, Animatable {
    @AppStorage("flowBgBlur") private var flowBgBlur: Double = 50
    @State private var remoteBg: (url: URL, img: UIImage)?
    var state: FoldFlowState
    let size: CGSize
    let foldH: CGFloat
    /// 不画底色：直板机鱼池选专辑，专辑直接浮在鱼池上
    var bare = false

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(AnimatablePair(state.shift, state.turns), AnimatablePair(state.spread, AnimatablePair(state.drop, state.stack))) }
        set {
            state.shift = newValue.first.first; state.turns = newValue.first.second
            state.spread = newValue.second.first; state.drop = newValue.second.second.first
            state.stack = newValue.second.second.second
        }
    }

    var body: some View {
        let g = FoldFlowLayout.geometry(width: size.width, foldH: foldH).stacked(state.stack)
        let position = CGFloat(state.center) + state.shift
        // 每过一张轻震一下（收拢态拖动 / 松手滑行都算）
        let _ = FoldFlowHaptics.shared.pass(index: Int(position.rounded()), active: g.stack > 0.02)
        let flip = CoverFlowRules.flip(turns: state.turns, eased: CoverFlowFlipCurve.eased)
        let spreadFlip = CoverFlowRules.spreadFlip(flip)
        let range = CoverFlowRules.window(center: Int(position.rounded()), count: state.covers.count, reach: g.visibleReach(width: size.width))
        let push = FoldFlowLayout.push(width: size.width, g)
        // 听歌模式：播放态也不沉、不让开（spread 当 0），只有往下按进水才沉
        let spread = FoldFlowLayout.stage ? 0 : min(1, max(0, state.spread)), drop = min(1, max(0, state.drop))
        ZStack(alignment: .topLeading) {
            // 底色：正在放那首的封面重虚化压暗（和「完全虚化」一个路数），斜着的封面压在上面不显得空
            // 卡片按离中间远近给负 zIndex（远的垫底），底色得压得更低，不然两侧卡片全被它盖住
            if !bare { (FoldFlowLayout.glass ? AnyView(glassBackdrop) : AnyView(backdrop)).zIndex(-1_000) }
            ForEach(Array(range), id: \.self) { i in
                let d = CGFloat(i) - position
                let centered = i == state.center
                // 中间那张：播放态沉下去（缩小、淡掉、往下沉）；往下滑时跟着往水里掉
                let sink = centered ? (FoldFlowLayout.land ? drop : max(spread, drop)) : 0
                let landX: CGFloat = !FoldFlowLayout.land ? 0
                    : centered ? -(g.center.x - g.side / 2 - FoldFlowLayout.landPadX) * spread
                    : d < 0 ? -size.width * 0.6 * spread : 0
                let sinkY = !centered ? 0 : FoldFlowLayout.land ? drop * (size.height - g.center.y + g.side * 0.2) : FoldFlowLayout.mirror
                    ? -(spread * g.side * 0.35 + drop * (g.center.y + g.side * 0.7))   // 镜像：往上落水
                    : spread * g.side * 0.35 + drop * (size.height - g.center.y + g.side * 0.2)
                let f = centered ? flip : 0
                ZStack(alignment: .topLeading) {
                    // 正在放那张从盒子顶上伸出黑胶，放着 1/3、暂停收回一半（代替原来的播放 / 暂停小圆钮）
                    FlowVinyl(url: state.url(i), side: g.side)
                        .offset(y: -g.side * 0.92 * (i == state.nowIndex ? (state.nowPlaying ? (FoldFlowLayout.land ? FoldFlowLayout.landVinylPeek : 1.0 / 3) : 1.0 / 12 * (FoldFlowLayout.land ? 1 : 2)) : 0))
                        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: i == state.nowIndex && state.nowPlaying)
                        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: state.nowIndex)
                        .projectionEffect(ProjectionTransform(g.transform(d, flip: f)))
                    card(i, distance: d, flip: f, side: g.side)
                        .projectionEffect(ProjectionTransform(g.transform(d, flip: f)))
                        .opacity(g.coverOpacity(d, flip: f))
                    // 盒子厚度：靠外那侧的书脊（正对着的时候侧对屏幕，看不见）
                    if g.spineFacing(d, flip: f) > 0.035 {
                        spine(i, facing: g.spineFacing(d, flip: f), g: g)
                            .projectionEffect(ProjectionTransform(g.spineTransform(d, flip: f)))
                    }
                }
                .frame(width: g.side, height: g.side, alignment: .topLeading)
                    // 往水里拉：盒子以下沿为轴往前倒（像被手指按着躺进水面），拉到底差不多平躺——跟水底那只盒子一个姿态
                    .rotation3DEffect(.degrees(centered ? -Double(drop) * 62 : 0), axis: (x: 1, y: 0, z: 0),
                                      anchor: .bottom, perspective: 0.45)
                    // 听歌模式黑玻璃台面：专辑在台面上投一道倒影（同样的变形，上下翻过来贴在下沿，越往下越淡）
                    .background(alignment: .bottom) {
                        if FoldFlowLayout.glass && !FoldFlowLayout.mirror && drop < 0.05 {
                            card(i, distance: d, flip: f, side: g.side)
                                .projectionEffect(ProjectionTransform(g.transform(d, flip: f)))
                                .opacity(g.coverOpacity(d, flip: f))
                                .frame(width: g.side, height: g.side, alignment: .topLeading)
                                .scaleEffect(x: 1, y: -1)   // 原地上下翻：上沿 = 专辑下沿
                                // 两侧专辑经 3D 投影后画在自身方框外面：渐变遮罩横向放宽到好几倍，
                                // 只按竖向渐淡，不然方框外那截倒影被遮罩切掉（两边倒影缺一块 / 整张没有）
                                .mask(alignment: .top) {
                                    LinearGradient(stops: [.init(color: .black.opacity(0.62), location: 0),
                                                           .init(color: .black.opacity(0.3), location: 0.22),
                                                           .init(color: .black.opacity(0.08), location: 0.5),
                                                           .init(color: .clear, location: 0.72)],
                                                   startPoint: .top, endPoint: .bottom)
                                        .frame(width: g.side * 8, height: g.side)
                                }
                                .offset(y: g.side + 1)
                                .allowsHitTesting(false)
                        }
                    }
                    // 字幕挂在卡片下沿：跟着卡片一起缩、一起往水里掉（不跟着翻面 / 晃）
                    .overlay(alignment: .top) { caption(i, distance: d, g: g) }
                    .scaleEffect(1 - 0.4 * sink)
                    .opacity(centered ? Double(1 - sink * sink) : 1)
                    .offset(x: g.center.x - g.side / 2 + g.offsetX(d) + (centered ? 0 : g.spread(d, flip: spreadFlip))
                                + (centered ? 0 : FoldFlowModeRules.spreadX(d, push: push, amount: spread)) + landX,
                            y: g.center.y - g.side / 2 + sinkY)
                    // 离中线一样远的两张（正好各半格）层级打平会来回抢，按左右定个先后
                    .zIndex(-Double(abs(d)) + Double(d) * 1e-4)
            }
        }
        .overlay(alignment: .topLeading) { pickedCaption(position: position, spread: spread, drop: drop) }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }

    /// 拖动中（盒子斜着收起来）封面下面那行字：显示正对中间那张，每过一张换一次（跟震动同步）。
    /// 位置钉在展开后字幕的同一处，展开时跟卡片自带的字幕原地交叉，看不出换层。
    @ViewBuilder
    private func pickedCaption(position: CGFloat, spread: CGFloat, drop: CGFloat) -> some View {
        let open = FoldFlowLayout.geometry(width: size.width, foldH: foldH)
        let i = Int(position.rounded())
        let op = Double(min(1, state.stack * 2) * (1 - spread) * (1 - drop))
        if op > 0.01, i >= 0, i < state.titles.count, !state.titles[i].isEmpty,
           let cap = CoverSink.shared.caption(title: state.titles[i], artist: i < state.artists.count ? state.artists[i] : "",
                                              font: state.captionFont, width: max(160, min(size.width - 48, open.side * 1.6)),
                                              align: .center) {
            let room = max(0, size.height - LidGeometry.foldStripH - (open.center.y + open.side / 2) - 6)
            let k = FoldFlowModeRules.captionScale(room: room, height: cap.size.height)
            let baked = GPUBake.captionShadowed(cap.image, key: cap.key)
            Image(decorative: baked.0, scale: 3)
                .resizable()
                .frame(width: (cap.size.width + baked.1 * 2) * k, height: (cap.size.height + baked.1 * 2) * k)
                .padding(-baked.1 * k)
                .frame(width: size.width)
                .offset(y: open.center.y + open.side / 2 + 6)
                .opacity(op)
                .accessibilityHidden(true)
        }
    }

    /// 浏览态封面下面的歌名 + 歌手：和水底封面同一张立体字图（CoverCaption，字体 / 颜色 / 描边一致），居中
    @ViewBuilder
    private func caption(_ i: Int, distance d: CGFloat, g: CDShelfGeometry) -> some View {
        let op = FoldFlowModeRules.captionOpacity(distance: d, spread: FoldFlowLayout.stage ? 0 : state.spread)
        if op > 0.01, i < state.titles.count, !state.titles[i].isEmpty,
           let cap = CoverSink.shared.caption(title: state.titles[i], artist: i < state.artists.count ? state.artists[i] : "",
                                              font: state.captionFont, width: max(160, min(size.width - 48, g.side * 1.6)),
                                              align: .center) {
            let room = max(0, size.height - LidGeometry.foldStripH - (g.center.y + g.side / 2) - 6)
            let k = FoldFlowModeRules.captionScale(room: room, height: cap.size.height)
            let baked = GPUBake.captionShadowed(cap.image, key: cap.key)
            Image(decorative: baked.0, scale: 3)
                .resizable()
                .frame(width: (cap.size.width + baked.1 * 2) * k, height: (cap.size.height + baked.1 * 2) * k)
                .padding(-baked.1 * k)
                .offset(y: g.side + 6)
                .opacity(op * Double(1 - min(1, state.stack * 2)))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// 底色：正在放那首封面放大虚化铺满，再压一层暗色；虚化半径在 设置 › 歌词 里拖（flowBgBlur）
    private var backdrop: some View {
        // 听歌模式：背景跟中间那张的队列封面，点播放时不因正在放的封面换新而闪
        let bgURL = FoldFlowLayout.stage && state.covers.indices.contains(state.center)
            ? (state.covers[state.center] ?? state.current) : state.current
        // 队列封面多是远程地址：本地文件直接读，远程的用封面流缓存（没下完就先下，下完重画）
        // 冷启动时远程封面常常还没下好（或那家图床拒了），退到正在放那首的本地封面，不落成纯色底
        let img = bgURL.flatMap { $0.isFileURL ? FoldCoverImageCache.image($0) : (FoldFlowImageCache.cached($0) ?? (remoteBg?.url == $0 ? remoteBg?.img : nil)) }
            ?? state.current.flatMap { $0.isFileURL ? FoldCoverImageCache.image($0) : FoldFlowImageCache.cached($0) }
        let tone = img.map(FoldShelfTone.warm) ?? FoldShelfTone.base
        return ZStack {
            tone
            if let img {
                // 模糊事先烤好（原来 .blur 每帧整屏重算，滑专辑时 GPU 最大头）
                Image(uiImage: GPUBake.blurred(img, radius: flowBgBlur, key: bgURL?.absoluteString ?? "\(ObjectIdentifier(img))"))
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(1 + min(0.4, flowBgBlur / 160))
                    .overlay(Color.black.opacity(0.38))
                    .clipped()
                    .id(bgURL)
                    .transition(.opacity)
            }
            LinearGradient(colors: [.white.opacity(0.06), .clear, .black.opacity(0.28)], startPoint: .top, endPoint: .bottom)
        }
        .frame(width: size.width, height: size.height)
        .task(id: bgURL) {
            guard let u = bgURL, !u.isFileURL, FoldFlowImageCache.cached(u) == nil else { return }
            // 下载失败重试两次（冷启动网络还没起来时第一次常失败）
            for k in 0..<3 {
                if let i = await FoldFlowImageCache.load(u), !Task.isCancelled { remoteBg = (u, i); return }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(1 + Double(k) * 2))
            }
        }
        .animation(.easeInOut(duration: 0.6), value: bgURL)
    }

    /// 听歌模式：黑色玻璃台面——近黑底 + 封面色只透一点 + 上沿高光、台面反光带、细边线
    private var glassBackdrop: some View {
        let bgURL = state.covers.indices.contains(state.center) ? (state.covers[state.center] ?? state.current) : state.current
        let img = bgURL.flatMap { $0.isFileURL ? FoldCoverImageCache.image($0) : FoldFlowImageCache.cached($0) }
        let tint = img.map { GlassTint.color(of: $0, key: bgURL?.absoluteString ?? "") } ?? Color(white: 0.3)
        // 一整块黑玻璃，没有台面分界：近黑底 + 专辑主色当「玻璃里的光」（上方一团柔光、两侧边缘一点泛光）
        return ZStack {
            Color(white: 0.025)
            RadialGradient(colors: [tint.opacity(0.42), tint.opacity(0.12), .clear],
                           center: UnitPoint(x: 0.5, y: 0.18), startRadius: 0, endRadius: max(size.width, size.height) * 0.75)
            RadialGradient(colors: [tint.opacity(0.16), .clear],
                           center: UnitPoint(x: 0.5, y: 1.05), startRadius: 0, endRadius: max(size.width, size.height) * 0.6)
            LinearGradient(colors: [tint.opacity(0.10), .clear, tint.opacity(0.10)], startPoint: .leading, endPoint: .trailing)
            // 玻璃质感：上沿极淡的白光 + 底下压暗，整块连续，没有分割线
            LinearGradient(colors: [.white.opacity(0.05), .clear, .black.opacity(0.3)], startPoint: .top, endPoint: .bottom)
        }
        .frame(width: size.width, height: size.height)
        .animation(.easeInOut(duration: 0.8), value: bgURL)
    }

    /// 书脊：封面最靠边那一条拉成脊，按朝向压暗
    /// 书脊（照 QQ 音乐的 CD 架）：封面主色压暗当底，顶上一枚小封面，下面竖排「歌名  歌手」
    private func spine(_ i: Int, facing: CGFloat, g: CDShelfGeometry) -> some View {
        let url = state.url(i)
        let t = g.thickness
        let title = i < state.titles.count ? state.titles[i] : ""
        let artist = i < state.artists.count ? state.artists[i] : ""
        let label = artist.isEmpty ? title : "\(title)   \(artist)"
        return FoldSpineView(url: url, label: label, thickness: t, height: g.side)
            .overlay(Color.black.opacity(0.32 * Double(1 - facing)))
    }

    @ViewBuilder
    private func card(_ i: Int, distance d: CGFloat, flip: CGFloat, side: CGFloat) -> some View {
        let url = state.url(i)
        let g = FoldFlowLayout.geometry(width: size.width, foldH: foldH)
        ZStack {
            if CoverFlowRules.showsBack(flip) {
                FoldFlowBack(info: state.info, url: url, side: side)
                    .scaleEffect(x: -1, y: 1)   // 绕竖轴转过来是镜像的，翻回来字才是正的
            } else {
                // 原来的整面封面，只盖一张通用的「印刷纸面」贴图：纸纹颗粒、边缘轻微压暗、柔和的覆膜反光
                FoldFlowArtwork(url: url)
                    .overlay(Color.black.opacity(g.dimming(d)))
                    .overlay(Image(uiImage: SleeveFinish.texture).resizable().allowsHitTesting(false))
                    .overlay(alignment: .bottomLeading) {
                        // 选中那张左下角一枚播放圆钮（QQ 同款），离开中间就淡掉
                        let k = max(0, 1 - abs(d) * 2.5) * (1 - min(1, state.stack * 2))
                        if k > 0.01, CoverFlowRules.showsBack(flip) == false, false {
                            Image(systemName: i == state.center && state.playing ? "pause.fill" : "play.fill")
                                .font(.system(size: side * 0.07, weight: .bold))
                                .foregroundStyle(.black.opacity(0.8))
                                .frame(width: side * 0.16, height: side * 0.16)
                                .background(Circle().fill(.white.opacity(0.92)))
                                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                                .padding(side * 0.06)
                                .opacity(Double(k))
                        }
                    }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
        // 投影用烤好的软影贴图（原 .shadow 在 3D 变换的卡片上每帧离屏重算）
        .background {
            Image(uiImage: GPUBake.cardShadow)
                .resizable()
                .frame(width: side * 1.48, height: side * 1.48)
                .allowsHitTesting(false)
        }
    }
}

/// 书脊本体：底色跟着封面图走（图到了才换色）
private struct FoldSpineView: View {
    let url: URL?
    let label: String
    let thickness: CGFloat
    let height: CGFloat
    @State private var image: UIImage?

    var body: some View {
        let img = url.flatMap(FoldFlowImageCache.cached) ?? image
        let t = thickness
        ZStack(alignment: .top) {
            (img.map(FoldShelfTone.spine) ?? Color(white: 0.35))
            VStack(spacing: t * 0.35) {
                FoldFlowArtwork(url: url)
                    .frame(width: t * 0.72, height: t * 0.72)
                    .clipShape(RoundedRectangle(cornerRadius: 1, style: .continuous))
                    .padding(.top, t * 0.16)
                Text(label)
                    .font(.system(size: max(6, t * 0.46), weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: height - t * 1.4, alignment: .leading)
                    .rotationEffect(.degrees(90))
                    .frame(width: t, height: height - t * 1.4)
            }
            // 脊的两条棱：一亮一暗，有塑料盒的硬边
            HStack(spacing: 0) {
                Color.white.opacity(0.16).frame(width: 0.7)
                Spacer(minLength: 0)
                Color.black.opacity(0.35).frame(width: 0.7)
            }
        }
        .frame(width: t, height: height)
        .clipped()
        .task(id: url) {
            guard let url, FoldFlowImageCache.cached(url) == nil else { return }
            if let got = await FoldFlowImageCache.loadRetrying(url), !Task.isCancelled { image = got }
        }
    }
}

/// CD 架拖动时的震动：每换一张发一下最强最短的 rigid 撞击（像封面碰到手指），发生器预先 prepare，零延迟
@MainActor
final class FoldFlowHaptics {
    static let shared = FoldFlowHaptics()
    private let tick = UIImpactFeedbackGenerator(style: .rigid)
    private var last: Int?
    private var lastAt: CFTimeInterval = 0

    func pass(index: Int, active: Bool) {
        guard active else { last = nil; return }
        guard let prev = last else { last = index; tick.prepare(); return }
        guard index != prev else { return }
        last = index
        // 滑太快时一秒最多 30 下，糊成一片反而没质感
        let now = CACurrentMediaTime()
        guard now - lastAt > 0.033 else { return }
        lastAt = now
        tick.impactOccurred(intensity: 1.0)
        tick.prepare()
    }

    /// 往水里拉过了「松手就掉」那条线
    private let notchGen = UIImpactFeedbackGenerator(style: .medium)
    func notch() {
        notchGen.impactOccurred(intensity: 0.8)
        notchGen.prepare()
    }
}

/// CD 架底色：封面平均色 → 深暖色
enum FoldShelfTone {
    static let base = Color(red: 0.33, green: 0.19, blue: 0.18)
    private static var memo: [ObjectIdentifier: Color] = [:]

    private static var spineMemo: [ObjectIdentifier: Color] = [:]

    /// 书脊色：封面平均色压暗一档（亮封面也不刺眼，白字看得清）
    @MainActor static func spine(_ img: UIImage) -> Color {
        let key = ObjectIdentifier(img)
        if let c = spineMemo[key] { return c }
        let (r, g, b) = average(img)
        let c = Color(red: r * 0.62 + 0.05, green: g * 0.6 + 0.04, blue: b * 0.6 + 0.04)
        if spineMemo.count > 64 { spineMemo.removeAll() }
        spineMemo[key] = c
        return c
    }

    private static func average(_ img: UIImage) -> (Double, Double, Double) {
        var px = [UInt8](repeating: 0, count: 4)
        if let cg = img.cgImage,
           let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (Double(px[0]) / 255, Double(px[1]) / 255, Double(px[2]) / 255)
    }

    private static var domMemo: [ObjectIdentifier: Color] = [:]

    /// 封面主色：缩到 32×32，按色相分 24 格、亮度分 3 档投票（饱和度高的票重），
    /// 取票最多那格的平均色；再把亮度压到 0.30 左右、饱和度夹在 0.25–0.65，当背景不刺眼、封面跳得出来。
    /// 灰白黑封面（没什么彩色）就用它的平均灰调。
    @MainActor static func dominant(_ img: UIImage) -> Color {
        let key = ObjectIdentifier(img)
        if let c = domMemo[key] { return c }
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        if let cg = img.cgImage,
           let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        var votes = [Double](repeating: 0, count: 72)
        var sums = [(Double, Double, Double)](repeating: (0, 0, 0), count: 72)
        var grey = (0.0, 0.0, 0.0), greyW = 0.0, colorW = 0.0
        for k in 0..<(n * n) {
            let r = Double(px[k * 4]) / 255, g = Double(px[k * 4 + 1]) / 255, b = Double(px[k * 4 + 2]) / 255
            let ui = UIColor(red: r, green: g, blue: b, alpha: 1)
            var h: CGFloat = 0, sa: CGFloat = 0, br: CGFloat = 0
            ui.getHue(&h, saturation: &sa, brightness: &br, alpha: nil)
            if sa < 0.18 || br < 0.12 {
                grey.0 += r; grey.1 += g; grey.2 += b; greyW += 1
                continue
            }
            let bin = min(23, Int(h * 24)) * 3 + min(2, Int(br * 3))
            let w = 0.4 + Double(sa)
            votes[bin] += w; colorW += w
            sums[bin].0 += r * w; sums[bin].1 += g * w; sums[bin].2 += b * w
        }
        var rgb: (Double, Double, Double)
        if colorW < Double(n * n) * 0.08 {
            rgb = greyW > 0 ? (grey.0 / greyW, grey.1 / greyW, grey.2 / greyW) : (0.33, 0.19, 0.18)
        } else {
            let best = votes.indices.max { votes[$0] < votes[$1] }!
            rgb = (sums[best].0 / votes[best], sums[best].1 / votes[best], sums[best].2 / votes[best])
        }
        var h: CGFloat = 0, sa: CGFloat = 0, br: CGFloat = 0
        UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).getHue(&h, saturation: &sa, brightness: &br, alpha: nil)
        let outS = sa < 0.18 ? sa : min(0.65, max(0.25, sa * 0.85))
        let c = Color(hue: Double(h), saturation: Double(outS), brightness: 0.30)
        if domMemo.count > 64 { domMemo.removeAll() }
        domMemo[key] = c
        return c
    }

    @MainActor static func warm(_ img: UIImage) -> Color {
        let key = ObjectIdentifier(img)
        if let c = memo[key] { return c }
        var px = [UInt8](repeating: 0, count: 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        if let cg = img.cgImage,
           let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cs,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let r = Double(px[0]) / 255, g = Double(px[1]) / 255, b = Double(px[2]) / 255
        // 封面色占三成，其余是深棕；整体压在很暗的亮度上，封面才跳得出来
        let c = Color(red: 0.33 * 0.75 + r * 0.25 * 0.6, green: 0.19 * 0.75 + g * 0.25 * 0.5, blue: 0.18 * 0.75 + b * 0.25 * 0.5)
        if memo.count > 64 { memo.removeAll() }
        memo[key] = c
        return c
    }
}

/// 陀螺仪晃专辑：每张卡绕自己的中心轻轻转（最多 ±8°），近的（中间）横向挪得多、远的挪得少 → 视差
private struct FoldFlowSway: ViewModifier {
    let distance: CGFloat
    @ObservedObject private var tilt = FoldFlowTilt.shared

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(tilt.deg.x), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .rotation3DEffect(.degrees(-tilt.deg.y), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .offset(x: CGFloat(tilt.deg.x) * FoldFlowModeRules.parallax(distance),
                    y: CGFloat(-tilt.deg.y) * FoldFlowModeRules.parallax(distance) * 0.5)
    }
}

/// 背面：歌名歌手专辑 + 作词作曲 + 音质来源（封面重虚化当底）
private struct FoldFlowBack: View {
    let info: FoldFlowInfo
    let url: URL?
    let side: CGFloat

    var body: some View {
        ZStack {
            FoldFlowArtwork(url: url).blur(radius: 24, opaque: true)
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 6) {
                Text(info.title).font(.custom(AppFonts.round, size: 20)).lineLimit(2)
                Text(info.artist).font(.system(size: 13, weight: .medium)).opacity(0.85).lineLimit(1)
                if !info.album.isEmpty {
                    Text("《\(info.album)》").font(.system(size: 12)).opacity(0.7).lineLimit(1)
                }
                Spacer(minLength: 4)
                if !info.lyricist.isEmpty { row("作词", info.lyricist) }
                if !info.composer.isEmpty { row("作曲", info.composer) }
                if !info.quality.isEmpty || !info.source.isEmpty {
                    Text([info.quality, info.source].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11)).opacity(0.6).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .padding(14)
            .frame(width: side, height: side, alignment: .topLeading)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k).opacity(0.55)
            Text(v).lineLimit(1)
        }
        .font(.system(size: 12))
    }
}

/// 一张封面：本地文件直接读（和其它半折叠样式共用解码缓存），远程的下载一次缓存起来。
/// 换 URL 时先留着旧图，新图到了再换，拖动中不闪占位。
private struct FoldFlowArtwork: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(colors: [.teal.opacity(0.45), .indigo.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(Image(systemName: "music.note").font(.system(size: 28)).foregroundStyle(.white.opacity(0.6)))
            if let img = shown {
                Image(uiImage: img).resizable().scaledToFill()
            }
        }
        .task(id: url) {
            guard let url, FoldFlowImageCache.cached(url) == nil else { return }
            if let img = await FoldFlowImageCache.loadRetrying(url), !Task.isCancelled { image = img }
        }
    }

    private var shown: UIImage? { url.flatMap(FoldFlowImageCache.cached) ?? image }
}

/// 封面流的远程封面缓存：一屏最多十来张，按 URL 认，同一张只下载一次
@MainActor
enum FoldFlowImageCache {
    private static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 32
        return c
    }()
    private static var inflight: [URL: Task<UIImage?, Never>] = [:]

    static func cached(_ url: URL) -> UIImage? {
        if url.isFileURL { return FoldCoverImageCache.image(url) }
        return cache.object(forKey: url as NSURL)
    }

    /// 下载失败自动重试（冷启动网络没起来 / 弱网时第一次常失败）：封面不用等用户滑动才再试
    static func loadRetrying(_ url: URL) async -> UIImage? {
        for k in 0..<5 {
            if let i = await load(url) { return i }
            if Task.isCancelled { return nil }
            try? await Task.sleep(for: .seconds(0.8 + Double(k) * 1.6))
        }
        return nil
    }

    static func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        if let t = inflight[url] { return await t.value }
        let t = Task<UIImage?, Never>.detached(priority: .utility) {
            guard let (data, _) = try? await URLSession.shared.data(from: CoverHD.url(url)),
                  let raw = UIImage(data: data) else { return nil }
            let edge = CoverHD.decodeEdge(600)
            return raw.preparingThumbnail(of: CGSize(width: edge, height: edge)) ?? raw
        }
        inflight[url] = t
        let img = await t.value
        inflight[url] = nil
        if let img { cache.setObject(img, forKey: url as NSURL) }
        return img
    }
}

// MARK: - 水面倒影驱动

/// 不画东西：半折叠 + 上半屏是封面类样式时，把「封面在哪、多大」换算成池子坐标交给鱼池画倒影；
/// 不满足条件就让倒影淡出。倒影用正在放那首的本地封面（和水底封面同一路径 = 同一张贴图）。
struct FoldReflectionDriver: View {
    @ObservedObject var player: SongPlayer
    let controller: PondController
    /// 上半屏（宽 × 折痕高，屏幕坐标从顶算）
    let upper: CGSize
    let pond: CGRect
    let active: Bool
    @AppStorage("foldCover") private var style: FoldCoverStyle = .flow

    struct Target: Equatable {
        var url: URL?
        var spec: PondReflection.Spec?
    }

    static func target(url: URL?, style: FoldCoverStyle, upper: CGSize, pond: CGRect, active: Bool) -> Target {
        guard active, let url, upper.width > 0, upper.height > 0 else { return Target(url: nil, spec: nil) }
        var flow: (center: CGPoint, side: CGFloat)? = nil
        if style == .flow {
            let g = FoldFlowLayout.geometry(width: upper.width, foldH: upper.height)
            flow = (g.center, g.side)
        }
        guard let r = CoverFlowRules.coverRect(style: style, upper: upper, flow: flow) else { return Target(url: nil, spec: nil) }
        // 折痕 = 池子顶边：封面中心离池子顶边多远（中间隔着铰链那条缝也算进去）
        let spec = PondReflection.Spec(centerX: r.midX - pond.minX, aboveFold: pond.minY - r.midY, side: r.width)
        return Target(url: url, spec: spec)
    }

    var body: some View {
        let t = Self.target(url: player.cover, style: style, upper: upper, pond: pond, active: active)
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: t, initial: true) { _, v in controller.setReflection(v.url, spec: v.spec) }
    }
}

// MARK: - 截图 / 自检用演示队列

/// YD_FLOW_DEMO=<目录>：目录里的 c0.jpg、c1.jpg… 当一条待播队列（音频是现合成的节拍演示曲），
/// 不登录也能看封面流和倒影；YD_FOLD_COVER=flow/whole/fill/blur 启动时直接切上半屏样式。
@MainActor
enum FoldFlowDemo {
    private static let titles = ["晴天", "七里香", "起风了", "小幸运", "稻香", "夜曲", "告白气球", "后来"]
    static var audio: URL?

    static func startIfRequested(_ player: SongPlayer) {
        let env = ProcessInfo.processInfo.environment
        if let s = env["YD_FOLD_COVER"], let style = FoldCoverStyle(rawValue: s) {
            UserDefaults.standard.set(style.rawValue, forKey: "foldCover")
        }
        guard let dir = env["YD_FLOW_DEMO"], !dir.isEmpty else { return }
        let base = URL(fileURLWithPath: dir)
        let songs: [CoreSong] = (0..<titles.count).compactMap { i in
            let u = base.appendingPathComponent("c\(i).jpg")
            guard FileManager.default.fileExists(atPath: u.path) else { return nil }
            return CoreSong(id: "demo:\(i)", provider: "demo", trackID: String(i), title: titles[i], artist: "演示",
                            album: "封面流演示", coverURL: u, duration: 40)
        }
        guard !songs.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let wav = try? PondBeatDemo.makeWAV()
            DispatchQueue.main.async {
                audio = wav
                player.playList(songs, start: min(songs.count - 1, Int(env["YD_FLOW_DEMO_AT"] ?? "") ?? 2), name: "封面流演示")
            }
        }
    }

    static func prepare(_ song: CoreSong) -> Task<NowSong, Error>? {
        guard let audio else { return nil }
        let now = NowSong(title: song.title, artist: song.artist, coverURL: song.coverURL, audio: audio, lrc: "")
        return Task { now }
    }
}

/// 翻面时长与缓动：数值照抄 Coda 上游 CoverFlowFlip（Timing.flip 0.62；leave 0.34 / arrive 0.46 / blend 0.28 本处不用），
/// 一离开就快、落定慢，侧立时不停顿。抄到 App 里，封面流不再依赖核心。
enum CoverFlowFlipCurve {
    static let flip: Double = 0.62
    static func eased(_ t: CGFloat) -> CGFloat {
        t < 0.4 ? 0.5 * pow(t / 0.4, 1.7) : 1 - 0.5 * pow((1 - t) / 0.6, 2.55)
    }
}

/// 盒子里伸出来的黑胶：纹路 + 中间贴专辑封面
private struct FlowVinyl: View {
    let url: URL?
    let side: CGFloat
    var body: some View {
        let d = side * 0.92
        ZStack {
            Circle().fill(Color(white: 0.06))
            ForEach(0..<6, id: \.self) { k in
                Circle().strokeBorder(.white.opacity(0.06), lineWidth: 0.6)
                    .padding(d * (0.05 + CGFloat(k) * 0.05))
            }
            Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.14), .clear, .clear, .white.opacity(0.1), .clear],
                                          center: .center))
            FoldFlowArtwork(url: url)
                .frame(width: d * 0.36, height: d * 0.36)
                .clipShape(Circle())
            Circle().fill(Color(white: 0.05)).frame(width: d * 0.04, height: d * 0.04)
        }
        .frame(width: d, height: d)
        .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
        .frame(width: side, height: side)
    }
}

/// 专辑封面通用质感贴图：代码画一次缓存，所有封面共用。不改造型，只让平图像一张真的覆膜印刷卡纸
@MainActor
enum SleeveFinish {
    static let texture: UIImage = {
        let s: CGFloat = 600
        let r = UIGraphicsImageRenderer(size: CGSize(width: s, height: s))
        return r.image { ctx in
            let c = ctx.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
            // 1. 纸纹：细密明暗颗粒（印刷卡纸不是纯平的像素）
            for _ in 0..<5200 {
                c.setFillColor(UIColor(white: rnd() > 0.5 ? 1 : 0, alpha: 0.018 + rnd() * 0.02).cgColor)
                let w = 0.8 + rnd() * 1.2
                c.fill(CGRect(x: rnd() * s, y: rnd() * s, width: w, height: w))
            }
            // 2. 边缘压暗：四周往里一圈很淡的暗晕（纸边吃光少）
            if let g = CGGradient(colorsSpace: space, colors: [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.16).cgColor] as CFArray, locations: [0.72, 1]) {
                c.drawRadialGradient(g, startCenter: CGPoint(x: s / 2, y: s / 2), startRadius: 0,
                                     endCenter: CGPoint(x: s / 2, y: s / 2), endRadius: s * 0.72, options: [.drawsAfterEndLocation])
            }
            // 3. 覆膜反光：左上一大片很柔的光，不是一道硬斜线
            if let g = CGGradient(colorsSpace: space, colors: [UIColor(white: 1, alpha: 0.14).cgColor, UIColor(white: 1, alpha: 0).cgColor] as CFArray, locations: [0, 1]) {
                c.drawRadialGradient(g, startCenter: CGPoint(x: s * 0.18, y: s * 0.12), startRadius: 0,
                                     endCenter: CGPoint(x: s * 0.18, y: s * 0.12), endRadius: s * 0.75, options: [])
            }
            // 4. 纸边：上、左一线亮（受光），下、右一线暗；四个角略磨圆发白
            c.setFillColor(UIColor(white: 1, alpha: 0.2).cgColor)
            c.fill(CGRect(x: 0, y: 0, width: s, height: 1.5)); c.fill(CGRect(x: 0, y: 0, width: 1.2, height: s))
            c.setFillColor(UIColor(white: 0, alpha: 0.28).cgColor)
            c.fill(CGRect(x: 0, y: s - 1.5, width: s, height: 1.5)); c.fill(CGRect(x: s - 1.2, y: 0, width: 1.2, height: s))
            for p in [CGPoint(x: 0, y: 0), CGPoint(x: s, y: 0), CGPoint(x: 0, y: s), CGPoint(x: s, y: s)] {
                if let g = CGGradient(colorsSpace: space, colors: [UIColor(white: 1, alpha: 0.16).cgColor, UIColor(white: 1, alpha: 0).cgColor] as CFArray, locations: [0, 1]) {
                    c.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: 7, options: [])
                }
            }
            // 5. 少量使用痕迹：几道极淡的细擦痕
            c.setLineCap(.round)
            for _ in 0..<10 {
                let x = rnd() * s, y = rnd() * s, len = 15 + rnd() * 50, ang = -0.5 + rnd()
                c.setStrokeColor(UIColor(white: 1, alpha: 0.035 + rnd() * 0.03).cgColor)
                c.setLineWidth(0.6)
                c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x + cos(ang) * len, y: y + sin(ang) * len)); c.strokePath()
            }
        }
    }()
}


/// 黑玻璃的光线颜色：专辑缩到 1 像素取平均色，提饱和、定亮度（太灰的封面就给冷白）
@MainActor
enum GlassTint {
    private static var cache: [String: Color] = [:]

    static func color(of image: UIImage, key: String) -> Color {
        if let c = cache[key] { return c }
        var px = [UInt8](repeating: 0, count: 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        if let cg = image.cgImage,
           let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                               space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
            .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let c = s < 0.12 ? Color(hue: 0.6, saturation: 0.08, brightness: 0.85)
                         : Color(hue: Double(h), saturation: Double(min(1, s * 1.6 + 0.15)), brightness: 0.9)
        if cache.count > 64 { cache.removeAll() }
        cache[key] = c
        return c
    }
}
