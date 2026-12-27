import UIKit
import PondKit
import SwiftUI

@main
struct YinDuoApp: App {
    @UIApplicationDelegateAdaptor(CoreSlots.AppDelegate.self) private var appDelegate
    init() {
        AppFonts.register(); CoreSlots.bootstrap()
        // 歌词「字体背景」改成默认关：老用户之前存过的开也一次性关掉，要用去设置里打开
        let d = UserDefaults.standard
        if !d.bool(forKey: "lyricHaloOffMigrated") { d.set(false, forKey: "lyricHalo"); d.set(true, forKey: "lyricHaloOffMigrated") }
    }
    var body: some Scene {
        WindowGroup { YinDuoRoot().preferredColorScheme(.dark).statusBarHidden().persistentSystemOverlays(.hidden).defersSystemGestures(on: .bottom) }
    }
}

/// 试验台：模拟 Coda 半折叠舞台。
/// - 半折：上半屏 = 专辑封面虚化背景 + 歌名 + 进度；下半屏 = 鱼池。
/// - 合上 / 平放：整屏都是鱼池，歌词浮在池子上方（衬底压住池底的花纹，字才清楚）。
/// 三种姿态共用同一棵视图树，PondView 永不重建。
struct YinDuoRoot: View {
    @State private var controller = PondController(theme: "pebbles")
    @StateObject private var player = SongPlayer.shared   // 单例：CarPlay 冷启动时手机界面还没建也要能放
    @Environment(\.scenePhase) private var scenePhase
    @State private var engine = SkyLyrics()
    @State private var floater = FloatLyrics()
    @AppStorage("lyricFont") private var lyricFont = AppFonts.brush
    @AppStorage("lyricMode2") private var lyricMode: LyricMode = .lid
    @AppStorage("lyricTemplate") private var lyricTemplate = "karaoke"
    @AppStorage("foldCover") private var foldCover: FoldCoverStyle = .flow
    @State private var lid = LidState()
    @State private var dropper = LidDropper()
    @State private var lidWidths = LidWidthCache()
    @AppStorage("lyricBacking") private var backing: LyricBacking = .mist
    @State private var hingeDeg: Double?
    @State private var hingeClosed = false
    @State private var sleep = SleepMode()
    /// 展开时点水底封面捞出来的 CD 架
    @State private var shelfUp = false
    @AppStorage(ListenMode.key) private var listenMode = false
    @AppStorage(PowerSaver.key) private var powerSaver = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @ObservedObject private var sink = CoverSink.shared
    @ObservedObject private var dockPanel = DockPanelState.shared

    private func pondCoverTour(layout: StageLayout, sideListen: Bool) -> CGRect? {
        guard sink.shown, !layout.fold, !listenMode, !shelfUp, !sideListen, !player.queue.isEmpty,
              sink.rect.width > 20 else { return nil }
        return sink.rect.offsetBy(dx: layout.pond.minX, dy: layout.pond.minY)
    }

    var body: some View {
        GeometryReader { geo in
            let layout = StageLayout(geo, hingeOpen: hingeDeg != nil && !hingeClosed, hingeDegrees: hingeDeg,
                                     pondLeft: lyricMode == .lid)
            // 上下半折叠：上半屏固定是专辑排 + 逐字歌词（字穿过折痕掉进池子），跟「鱼池歌词」选顶部 / 中间无关
            let lm: LyricMode = layout.horizontalFold && lyricMode != .off ? .lid : lyricMode
            let band = layout.lyricBand(mode: lm)
            ZStack(alignment: .topLeading) {
                Color.black
                // 睡眠：歌词、上半屏、底栏都不画（连带它们的 TimelineView 一起停），只留鱼池 + 睡眠层
                let awake = !sleep.active
                // 左右半折叠（横屏，折痕竖着）：左半屏放外屏那套听歌页，右半屏鱼池
                let sideListen = awake && lm == .lid && layout.fold && !layout.horizontalFold
                // 鱼池只当背景（左右半折叠听歌 / 调出专辑架）：锁 30 帧
                let _ = { () -> Void in
                    let base = dockPanel.open ? 15 : (sideListen || shelfUp) ? 30 : 0
                    controller.fpsLimit = powerSaver || lowPower ? (base == 0 ? PowerSaver.pondFPS : min(base, PowerSaver.pondFPS)) : base
                }()
                if awake && layout.fold && !(lm == .lid && layout.horizontalFold) && !sideListen {
                    TopPanel(player: player)
                        .frame(width: layout.lyrics.width, height: layout.lyrics.height)
                        .offset(x: layout.lyrics.minX, y: layout.lyrics.minY)
                }
                PondView(controller: controller)
                    .frame(width: layout.pond.width, height: layout.pond.height)
                    .offset(x: layout.pond.minX, y: layout.pond.minY)
                if layout.fold {
                    Rectangle().fill(.black)
                        .frame(width: geo.size.width, height: max(layout.pond.minY - layout.lyrics.maxY, 0))
                        .offset(y: layout.lyrics.maxY)
                        .allowsHitTesting(false)
                } else if awake && !(listenMode && !layout.fold) && lm != .float && lm != .lid {
                    // 全屏鱼池：歌词那一带加衬底，把池底卵石/鱼的花纹压下去
                    LyricBackdrop(style: backing, band: band, size: geo.size)
                }
                if awake {
                LyricsCanvas(engine: engine, floater: floater, player: player, controller: controller, mode: lm,
                             stage: .init(sky: layout.lyrics, pond: layout.pond, fold: layout.fold, font: lyricFont))
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                // 听歌模式（展开）：直接用半折叠这块上半屏，铺满整屏，字不掉水。跟鱼池歌词选哪种无关
                let listen = listenMode && !layout.fold
                if awake && !listen && (lm == .karaoke || lm == .scroll) {
                    LineLyrics(mode: lm, player: player, font: lyricFont, band: band, size: geo.size, fillGap: layout.fold)
                }
                // 鱼池中间歌词：唱完的字从中间那行原地掉进水里
                let centerDrop = awake && !listen && !layout.fold && lm == .karaoke
                let _ = {
                    dropper.anchor = centerDrop ? LidDropper.Anchor(
                        center: PondCenterLyric.center(band: band, size: PondCenterLyric.fontSize("一", font: lyricFont, band: band)),
                        size: { [lyricFont, band] in PondCenterLyric.fontSize($0, font: lyricFont, band: band) }) : nil
                }()
                if centerDrop {
                    LidDropCanvas(dropper: dropper, player: player, controller: controller,
                                  geo: LidGeometry(size: geo.size, state: lid, topInset: 0),
                                  pond: layout.pond, font: lyricFont)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                // 直板机横屏听歌：照 Duo 半折叠上半屏那套——专辑一排居中，播放时两侧让开、歌词在中间
                let landCandy = DeviceForm.candybar && geo.size.width > geo.size.height
                let _ = { FoldFlowLayout.stage = ((listen && !landCandy) || sideListen) && awake }()
                let _ = { FoldFlowLayout.land = listen && landCandy && awake }()
                let _ = { FoldFlowLayout.foldGlass = awake && layout.horizontalFold }()
                let _ = {
                    let s = LidGeometry.systemSides   // 根视图忽略了安全区，从窗口取
                    FoldFlowLayout.landPadX = max(28, s.left + 12)
                    FoldFlowLayout.landPadR = max(28, s.right + 12)
                }()
                // 直板机：CD 架从下半屏弹出、上滑播放；听歌模式专辑在下、歌词在上
                // 鱼池专辑架两种机型都从下面出；听歌模式只有直板机镜像（Duo 仍专辑在上歌词在下）
                let _ = { FoldFlowLayout.mirror = awake && ((DeviceForm.candybar && listen && !landCandy) || (shelfUp && !listen)) }()
                if awake && (lm == .lid || listen) && (!layout.fold || layout.horizontalFold) {
                    let top = LidGeometry.systemTop   // 只用来让开摄像头开孔
                    let lw = lidWidths.width(player.lines, font: lyricFont)
                    let cam = StageLayout.camera(geo)
                    // 半折叠：盖板自动拉到折痕，铺满上半屏（封面 + 信息 + 歌词）；字穿过折痕掉进下半屏的池子
                    let foldH: CGFloat? = layout.horizontalFold ? layout.lyrics.maxY
                        : listen ? geo.size.height : nil
                    let lidGeo = LidGeometry(size: geo.size, state: lid, topInset: top, lyricW: lw, camera: cam,
                                             foldH: foldH, flowLyric: foldH != nil && (foldCover == .flow || listen),
                                             screenRadius: LidGeometry.systemCorner)
                    LyricLid(player: player, state: $lid, size: geo.size, font: lyricFont, templateID: lyricTemplate,
                             topInset: top, lyricW: lw, camera: cam, foldH: foldH, forceFlow: listen && !landCandy)
                    if !listen {
                        LidDropCanvas(dropper: dropper, player: player, controller: controller, geo: lidGeo,
                                      pond: layout.pond, font: lyricFont)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                if sideListen {
                    LyricLid(player: player, state: $lid, size: layout.lyrics.size, font: lyricFont, templateID: lyricTemplate,
                             topInset: LidGeometry.systemTop, lyricW: lidWidths.width(player.lines, font: lyricFont),
                             camera: nil, foldH: layout.lyrics.height, forceFlow: true)
                        .frame(width: layout.lyrics.width, height: layout.lyrics.height, alignment: .topLeading)
                        .clipped()
                        .offset(x: layout.lyrics.minX, y: layout.lyrics.minY)
                }
                CoverSinkDriver(player: player, controller: controller, size: geo.size, pond: layout.pond, bare: sideListen,
                                camera: StageLayout.camera(geo), fold: layout.fold,
                                lidOpen: awake && lm == .lid && lid.open, font: lyricFont,
                                foldFlow: awake && ((lm == .lid && layout.horizontalFold && foldCover == .flow) || listen))
                    .frame(width: 0, height: 0)
                // 半折叠上半屏是封面类样式：封面在下半屏水面靠折痕处投个轻倒影
                FoldReflectionDriver(player: player, controller: controller,
                                     upper: CGSize(width: geo.size.width, height: layout.lyrics.maxY), pond: layout.pond,
                                     active: awake && lm == .lid && layout.horizontalFold && !sleep.active)
                    .frame(width: 0, height: 0)
                Color.clear.frame(width: 0, height: 0)
                    // 睡眠期间鱼池明暗归睡眠管，这里不碰。展开：整屏听歌页盖住，鱼池停；
                    // 半折叠只有盖板歌词时停（别的歌词模式字画在鱼池上，停了就没字了）
                    // 半折叠不进听歌模式（半折叠就是看鱼池的姿势），开关留着，展开回来接着生效
                    .onChange(of: listenMode && !layout.fold && !sleep.active, initial: true) { _, on in
                        guard !sleep.active else { return }
                        ListenMode.apply(on, controller: controller)
                        if on { shelfUp = false }
                    }
                if awake && shelfUp && !layout.fold && !listenMode {
                    FlatShelfPicker(player: player, size: geo.size, font: lyricFont, templateID: lyricTemplate,
                                    lyricW: lidWidths.width(player.lines, font: lyricFont),
                                    camera: StageLayout.camera(geo), shown: $shelfUp)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .zIndex(50)
                }
                Color.clear.frame(width: 0, height: 0)
                    .onChange(of: layout.fold, initial: true) { _, f in sink.folded = f; if f { shelfUp = false } }
                    .onChange(of: sink.pickRequest) { _, _ in if !layout.fold && !player.queue.isEmpty { shelfUp = true } }
                    // 操作介绍：水里的专辑能点（平放、不在听歌模式、专辑架没捞起来）时才登记它的位置
                    .onChange(of: pondCoverTour(layout: layout, sideListen: sideListen), initial: true) { _, r in
                        OpsTour.shared.frames[.pondCover] = r
                    }
                if awake {
                    // 「我的 → 外观」在面板里左推进入、右滑返回（不再弹系统卡片）；POND_PICKER / POND_SFX_PAGE 也直达这里
                    // 左右半折叠听歌：胶囊只放右屏（听歌页那半）
                    let dockRect = sideListen ? layout.lyrics : CGRect(origin: .zero, size: geo.size)
                    let k = DockScale.factor(dockRect.size)   // Mac：胶囊跟着窗口等比缩放
                    MusicDock(player: player, area: (sideListen ? layout.lyrics.offsetBy(dx: -dockRect.minX, dy: 0) : layout.pond).divided(by: k),
                              size: CGSize(width: dockRect.width / k, height: dockRect.height / k), appearance: {
                        AnyView(PondPickerForm(controller: controller, lyricFont: $lyricFont, lyricMode: $lyricMode, backing: $backing,
                                               lyricTemplate: $lyricTemplate, embedded: true, player: player))
                    }, onSleep: { withAnimation(.easeInOut(duration: 0.8)) { sleep.enter() } })
                    .dockScaled(k, size: dockRect.size)
                    .offset(x: dockRect.minX)
                    .zIndex(60)   // 菜单胶囊盖在鱼池弹出的专辑架上面
                }
                if sleep.active {
                    SleepOverlay(sleep: sleep, player: player, layout: layout, size: geo.size)
                        .transition(.opacity)
                } else if sleep.askShown {
                    SleepAskToast(sleep: sleep)
                        .frame(width: geo.size.width)
                        .padding(.top, layout.fold ? 56 : 70)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .ignoresSafeArea()
        }
        // GeometryReader 自己也要忽略安全区，否则量到的高度少了底部 34pt → 底下一条黑边
        .ignoresSafeArea()
        .modifier(CoreScene(player: player))   // 核心挂在根视图上的东西：登录弹层 / 登录失效提醒 / 回前台核对登录与续下载
        .overlay(alignment: .top) { PlayFailBannerView() }   // 放不了时的醒目提示（面板盖着时底栏小字看不到）
        .modifier(SettingsFeedbackHost())   // 问题反馈 / 我的反馈全屏表单
        .modifier(YinDuoServicesHost())     // 检查更新（兼用户数统计）、通知弹窗、一次性设置迁移
        #if targetEnvironment(macCatalyst)
        .modifier(MacUpdateHost())          // 新版下好后提示重启更新
        #endif
        .modifier(HingeReader(openDegrees: $hingeDeg, closed: $hingeClosed))
        .onAppear {
            CoreSlots.debugAutoplay(player)
            CacheLimit.startMonitoring()   // 缓存超上限自动清（设置 → 储存空间）
            #if targetEnvironment(macCatalyst)
            MacWindow.configure()
            MacMenuBar.start(player)   // 关窗口后台继续放 + 菜单栏播放控制
            #endif
            UIApplication.shared.isIdleTimerDisabled = SleepClock.keepScreenAwake(foreground: true)   // 启动在前台：不息屏
            controller.onEvent = { e in MainActor.assumeIsolated { PondSFX.shared.handle(e) } }
            CoverSink.shared.attach(controller)
            if let bed = UserDefaults.standard.string(forKey: PondBedStore.key) {   // 用户选过的池底（含自己的照片）
                PondBedStore.apply(bed, to: controller)
            }
            if let saved = UserDefaults.standard.string(forKey: PondFishStore.key) {   // 用户在设置里勾过的鱼
                controller.setFish(PondFishStore.decode(saved, catalog: controller.catalog))
            }
            if ProcessInfo.processInfo.environment["YD_LID_OPEN"] == "1" { lid.open = true }
            if ProcessInfo.processInfo.environment["YD_SHELF"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if !player.queue.isEmpty { shelfUp = true } }
            }
            _ = PondSFX.shared    // 选了环境底声的话启动就起播
            player.startFusionIfIdle()
            sleep.attach(player: player, controller: controller)
            PondBeat.shared.attach(player: player, controller: controller)
            PondBeatDemo.playIfRequested(player)
            FoldFlowDemo.startIfRequested(player)
            // 截图 / 体检用：SLEEP_MODE=1 启动即进睡眠；SLEEP_PANEL=1 再弹面板；SLEEP_ASK=1 弹夜晚提示
            let env = ProcessInfo.processInfo.environment
            if env["SLEEP_MODE"] == "1" {
                sleep.enter()
                if env["SLEEP_PANEL"] == "1" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { sleep.showPanel() } }
            } else if env["SLEEP_ASK"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { withAnimation { sleep.checkNightAsk(force: true) } }
            }
        }
        // 进后台：鱼池/歌词/转盘全停，只留音频；回前台从当前进度接着画，过去的句子不补落
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onChange(of: scenePhase) { _, ph in
            let on = ph != .background
            // 前台不息屏（默认、无开关）；进后台交还系统。inactive（下拉通知等）不动。
            if ph == .active || ph == .background {
                UIApplication.shared.isIdleTimerDisabled = SleepClock.keepScreenAwake(foreground: ph == .active)
            }
            controller.suspended = !on
            EffectPlayer.background = !on
            if on { CoverSink.shared.resume() }   // 后台期间攒下的水底封面/歌名落点补交给鱼池
            PondSFX.shared.appActive = on
            if player.onScreen != on { player.onScreen = on }
            if ph == .active { GripReveal.shared.poke() }   // 每次回到 App：拉条亮出来提示一下，3 秒后照常淡出
        }
    }

}

extension YinDuoRoot {
}

struct RoundButton: View {
    let icon: String
    var big = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: big ? 22 : 16, weight: .semibold))
                .frame(width: big ? 52 : 40, height: big ? 52 : 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .foregroundStyle(.white)
    }
}

/// 机型形态：折叠屏 / 直板机。调试：POND_CANDY=1 / 0 强制。
enum DeviceForm {
    static let foldableModels: Set<String> = ["iPhone19,4"]
    /// 折叠屏（Duo）；POND_CANDY=0 的模拟器也当折叠屏
    static let foldable: Bool = {
        if let v = ProcessInfo.processInfo.environment["POND_CANDY"] { return v == "0" }
        return foldableModels.contains(FCDeviceInfo.identifier)
    }()
    static let candybar: Bool = {
        if let v = ProcessInfo.processInfo.environment["POND_CANDY"] { return v == "1" }
        return UIDevice.current.userInterfaceIdiom == .phone && !foldableModels.contains(FCDeviceInfo.identifier)
    }()
}

/// 折痕感知：iOS 27.1 读 reservedRegions(.division)；更低系统或模拟器回退。
struct StageLayout {
    var pond: CGRect
    var lyrics: CGRect
    var fold: Bool
    var size: CGSize
    /// 上下折（折痕横着）：上半屏放歌词盖板
    var horizontalFold: Bool { fold && lyrics.width >= size.width - 1 }

    /// pondLeft：左右半折叠时鱼池放左边、右半屏（含折痕）给听歌页
    init(_ geo: GeometryProxy, hingeOpen: Bool = false, hingeDegrees: Double? = nil, pondLeft: Bool = false) {
        let b = CGRect(origin: .zero, size: geo.size)
        size = geo.size
        // 完全展开（铰链 ≥ 160°）算平放：用原来的下拉盖板，不进半折叠布局
        let flat = ProcessInfo.processInfo.environment["POND_FLAT"] == "1" || (hingeDegrees ?? 0) >= 160
        if !flat, let hinge = Self.hinge(geo), hinge.width > hinge.height {
            lyrics = CGRect(x: 0, y: 0, width: b.width, height: hinge.minY)
            pond = CGRect(x: 0, y: hinge.maxY, width: b.width, height: b.height - hinge.maxY)
            fold = true
        } else if !flat, let hinge = Self.hinge(geo) ?? Self.debugVerticalHinge(b) {
            if pondLeft {
                // 和竖屏半折叠一样：折痕那一条留黑，左鱼池、右听歌页各停在折痕边沿
                pond = CGRect(x: 0, y: 0, width: hinge.minX, height: b.height)
                lyrics = CGRect(x: hinge.maxX, y: 0, width: b.width - hinge.maxX, height: b.height)
            } else {
                lyrics = CGRect(x: 0, y: 0, width: hinge.minX, height: b.height)
                pond = CGRect(x: hinge.maxX, y: 0, width: b.width - hinge.maxX, height: b.height)
            }
            fold = true
        } else if ProcessInfo.processInfo.environment["POND_FOLD"] == "1" {
            let mid = b.height * 0.5
            lyrics = CGRect(x: 0, y: 0, width: b.width, height: mid)
            pond = CGRect(x: 0, y: mid, width: b.width, height: b.height - mid)
            fold = true
        } else {
            // 合上 / 平放 / 完全展开：整屏都是池子，歌词浮在池子上方
            pond = b
            lyrics = CGRect(x: 0, y: 0, width: b.width, height: b.height * 0.45)
            fold = false
        }
    }

    /// 歌词所在的一带（屏幕坐标）。折叠 = 上半屏歌名与进度之间；全屏 = 池子上部。
    func lyricBand(mode: LyricMode) -> CGRect {
        if fold {
            let top = lyrics.minY + 150, bottom = lyrics.maxY - 150
            return CGRect(x: lyrics.minX, y: top, width: lyrics.width, height: max(bottom - top, 80))
        }
        let h = mode == .scroll ? size.height * 0.34 : size.height * 0.22
        return CGRect(x: 0, y: size.height * 0.30 - h / 2, width: size.width, height: h)
    }

    /// 屏幕里的前置摄像头开孔（外屏才有）：系统遮挡区里那块小方块。内屏 / 旧系统 = nil。
    /// 调试：POND_CAMERA="x,y,w,h" 强制指定。
    static func camera(_ geo: GeometryProxy) -> CGRect? {
        if let v = ProcessInfo.processInfo.environment["POND_CAMERA"] {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count == 4 { return CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
        }
        if #available(iOS 27.1, *) {
            return geo.reservedRegions(kind: .occlusion)
                .filter { $0.isActive && $0.frame.width < 70 && $0.frame.height < 70 && $0.frame.minY < 120 }
                .map(\.frame).first
        }
        return nil
    }

    static func debugVerticalHinge(_ b: CGRect) -> CGRect? {
        ProcessInfo.processInfo.environment["POND_FOLD"] == "v" ? CGRect(x: b.midX - 8, y: 0, width: 16, height: b.height) : nil
    }

    static func hinge(_ geo: GeometryProxy) -> CGRect? {
        if #available(iOS 27.1, *) {
            return geo.reservedRegions(kind: .division).first(where: { $0.isActive })?.frame
        }
        return nil
    }
}

/// 读铰链角度（iOS 27.1+）。`openDegrees`：合上≈0，完全展开≈180；读不到为 nil。
struct HingeReader: ViewModifier {
    @Binding var openDegrees: Double?
    @Binding var closed: Bool

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, new in
                guard let h = new.hinge else { openDegrees = nil; closed = false; return }
                closed = h.status == .closed
                openDegrees = h.angle.degrees
            }
        } else {
            content
        }
    }
}
