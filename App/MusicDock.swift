import SwiftUI

// MARK: - 液态玻璃

extension View {
    /// iOS 26+ 用系统液态玻璃，旧系统退回毛玻璃。
    func liquidGlass<S: Shape>(_ shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(LiquidGlassMod(shape: shape, interactive: interactive, tint: tint))
    }

    /// 底栏玻璃：**尺寸固定**（= 能到的最高高度），只让 mask 跟着当前高度走。
    /// 液态玻璃直接挂在一个高度每帧都变的容器上时，每换一次形状 render server 都要重新采样图层背景，
    /// 主线程在 CATransaction 提交时同步等 IOSurface 拷贝（拖动中实测占主线程 7.3% 的时间）。
    /// 固定尺寸后每帧只改一条 mask 路径，背景采样不再重算。
    /// 注意：不能「拖动时换一套实现」——中途切换会让 SwiftUI 重建这棵子树，正在进行的拖动手势
    /// 收不到 onEnded（面板会卡在半高），所以两种状态共用这一套。
    func dockGlass<S: Shape, H: Shape>(_ hole: H, mask: S, height: CGFloat, maxHeight: CGFloat) -> some View {
        self.background(alignment: .bottom) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: maxHeight)
                .liquidGlass(hole)
                .mask(alignment: .bottom) {
                    mask.frame(maxWidth: .infinity).frame(height: height)
                }
                .allowsHitTesting(false)
        }
    }
}

// MARK: - 底部胶囊 + 上拉面板

/// 一块液态玻璃，三种高度：
/// - 胶囊：黑胶封面 / 歌名 + 进度 / 大播放键；
/// - 专辑卡：点黑胶，胶囊拉高露出专辑信息 + 喜欢 / 评论 / 转发；
/// - 详情面板：点歌名区或按住上沿横条往上拉（今天 / 搜索 / 歌手 / 我的）。
/// 正在播放那一行始终留在底部。
struct MusicDock: View {
    @ObservedObject var player: SongPlayer
    /// 面板可占的区域（半折时只占下半屏鱼池）。
    let area: CGRect
    let size: CGSize
    /// 外观设置页（鱼池与歌词样式），在面板里左推进入、右滑返回。
    let appearance: () -> AnyView
    /// 月亮按钮：进睡眠模式。
    var onSleep: () -> Void = {}
    @AppStorage(SleepMode.startMinuteKey) private var sleepStartMinute = SleepClock.defaultStartMinute
    /// 调试直达设置分类页：YD_SETTINGS=<分类> / YD_AGG=downloads / YD_PALETTE=1 / POND_PICKER=1 / POND_SFX_PAGE=1（后者再滚到「水声」一节），见 SettingsNav。
    private static let paletteOnLaunch = SettingsNav.openOnLaunch
    @State private var expanded = ProcessInfo.processInfo.environment["YD_PANEL"] == "1" || paletteOnLaunch || CoreSlots.pushedOnLaunch
    /// 面板内是否推进了外观页 / 待播清单；`backDrag` = 外观页 / 待播清单 / 歌单广场等推进页右滑跟手量。
    @State private var paletteOpen = paletteOnLaunch
    @State private var backDrag: CGFloat = 0
    /// 「今天」页底部入口推进来的歌单广场 / 排行榜（可多层：广场 → 歌单），见 AggExplorePage.swift。
    @ObservedObject private var explore = CorePushNav.shared
    @ObservedObject private var relogin = ReloginNav.shared
    @State private var albumOpen = ProcessInfo.processInfo.environment["YD_ALBUM"] == "1"
    /// 手指拖动量（向下为正）。
    @State private var drag: CGFloat = 0
    /// 评论页：点胶囊里的评论 → 胶囊直接拉高成面板，面板里推进评论页（顶上平台 TAB）
    @State private var commentsPage = false
    @State private var showFX = ProcessInfo.processInfo.environment["YD_FX"] == "1"
    /// 「更多」气泡里的「换源」开的来源面板
    @State private var moreSource = false
    /// 胶囊 ⋯ 按钮在根坐标系里的中点 x（气泡对准它）
    @State private var moreX: CGFloat?
    /// 点黑胶：封面沉入水底（默认）/ 弹出专辑卡（旧版）。长按黑胶、点水底封面都能打开专辑卡
    @ObservedObject private var sink = CoverSink.shared
    /// 听歌模式：鱼池停掉，整屏换成半折叠上半屏那套（两边专辑、中间歌词）。点黑胶切换
    @AppStorage(ListenMode.key) private var listenMode = false
    /// 长按菜单 / 待播清单：菜单浮层、提示条、去歌手专辑页、外观页里再推一层待播清单。
    @ObservedObject private var songMenu = SongMenuCenter.shared
    /// 设置 Tab 推进来的分类：决定推进页的标题和内容（nil = 旧版整张外观表单）。
    @ObservedObject private var settingsNav = SettingsNav.shared
    /// 待播清单在排序中：面板拖动手势整个让开，拖把手不会把面板拉下来。
    @State private var queueEditing = false
    /// 展开后在列表上一滑就自动撑高的那一档（比展开再高一点，浏览更宽）。
    @State private var lifted = false
    /// 超宽屏左边卡片胶囊的拉开进度（0 = 胶囊，1 = 拉宽拉高铺全部卡片）
    @State private var todayP: CGFloat = 0

    /// 当前屏幕圆角（内外屏不同，实时读）。
    @State private var screenRadius: CGFloat = 55
    /// 胶囊高度；两端半圆半径 = 高/2。
    private let collapsedH: CGFloat = 82
    private let albumCardH: CGFloat = 196
    /// 四周等距内缩 = 屏幕圆角 − 胶囊半径：胶囊两端的半圆正好跟屏幕圆角同心。
    private var inset: CGFloat {
        #if targetEnvironment(macCatalyst)
        return 14      // Mac：窗口是方角，没有屏幕圆角要同心；也没有「上滑退出」横条，胶囊贴近底边
        #else
        return max(6, screenRadius - collapsedH / 2)
        #endif
    }
    /// 超宽屏（iPad 屏幕圆角小）两件都用两端整半圆的原胶囊，不跟屏幕圆角变方。
    private var cornerR: CGFloat {
        #if targetEnvironment(macCatalyst)
        return collapsedH / 2     // Mac 永远整半圆胶囊（小窗口不再变方）
        #else
        return wide ? collapsedH / 2 : screenRadius - inset
        #endif
    }
    /// 直板机：胶囊整体往上挪，离开底部横条（主屏幕指示条）那一带，滚轮左右滑不再误触回桌面
    /// 直板机竖屏胶囊上移一截；横屏回到原位
    /// iPad 横竖屏都抬：屏幕大、底部横条一直在，胶囊贴底老碰到退出横条
    private var liftUp: CGFloat {
        #if targetEnvironment(macCatalyst)
        return 0
        #else
        if UIDevice.current.userInterfaceIdiom == .pad { return 22 }
        return DeviceForm.candybar && size.height > size.width ? 18 : 0
        #endif
    }
    /// 摆法：外屏（窄，一列）/ 内屏（竖屏、横屏同一套：底部上拉，内容两列）。
    private var pose: PanelPose { PanelPose(size: size, area: area) }
    private var expandedH: CGFloat {
        // 直板机竖屏：面板固定展开到 2/3 屏，上面留给封面 / 歌词
        if DeviceForm.candybar && size.height > size.width { return min(area.height - 40, size.height * 2 / 3) }
        return min(area.height - 40, max(440, size.height * 0.68), size.height - LidGeometry.systemTop - 8)
    }
    /// 撑高那一档：展开后在列表上滑一下就到这。外屏窄，几乎撑满整屏（只让出状态栏）；
    /// 内屏 0.85 屏，不盖住上面的 CD 架。
    private var liftedH: CGFloat {
        switch pose {
        // 外屏：最高只到摄像头下面。系统报的顶部安全区在 Duo 外屏上只有 24，不含摄像头，
        // 所以按实测定：面板顶离屏顶至少 ~74pt（屏高 678 → 留 92 含底部边距）
        case .outer: min(area.height - 10, max(expandedH + 40, size.height - max(92, LidGeometry.systemTop + 68)))
        case .inner: min(area.height - 10, max(expandedH + 40, size.height * 0.85))
        }
    }
    private var fullW: CGFloat { size.width - inset * 2 }
    /// 超宽屏（iPad / 直板机横屏）：拆成两件——左边今天卡片翻页条，右边播放胶囊。展开面板按进度拉回全宽。
    private var wide: Bool { WideDock.isWide(size) }
    /// 拆开那两件：右边播放胶囊贴右，左边卡片条。拉开时卡片条不拆掉（拉手在它上面，拆了手势就断），
    /// 只跟着拉开进度淡出，右边胶囊往左长过来盖住它。
    private var split: Bool { wide }
    private var pagerShown: Bool { wide && !expanded && !albumOpen }
    private var dockW: CGFloat {
        guard wide else { return fullW }
        let p = max(progress, albumProgress)
        let narrowW = WideDock.capsuleW(fullW)
        return narrowW + (fullW - narrowW) * p
    }
    /// 玻璃固定尺寸要用到的最高点（拖过头那 30pt 也要盖住）。
    private var maxReachH: CGFloat { halfCap ? expandedH + 30 : max(liftedH, expandedH + 30) }
    // 展开一律直接到最高那档（各屏都不再先停半高）
    /// 直板机竖屏：面板最高只到 2/3 屏（不撑高档），上半屏留给封面 / 歌词
    private var halfCap: Bool { DeviceForm.candybar && size.height > size.width }
    private var restH: CGFloat {
        if lifted || expanded { return halfCap ? expandedH : liftedH }
        return albumOpen ? collapsedH + albumCardH : collapsedH
    }
    private var height: CGFloat { min(maxReachH, max(collapsedH - 10, restH - drag)) }
    /// 0 = 胶囊，1 = 全展开
    private var progress: CGFloat { max(0, min(1, (height - collapsedH) / (expandedH - collapsedH))) }
    private var albumProgress: CGFloat { albumOpen && !expanded ? max(0, min(1, (height - collapsedH) / albumCardH)) : 0 }
    private var open: Bool { expanded || albumOpen }
    /// 玻璃最大高度（= height 的上限）：拖动期间玻璃按这个固定尺寸画，只换 mask。
    /// 收成胶囊不动时玻璃只要胶囊那么高：玻璃每帧都要采样身后的画面，原来按「能到的最高」铺了大半屏，
    /// 下面歌词每动一帧就整块重采样（实测占 GPU 约 2/3）。一拖动 / 展开就切回最高，拖动中尺寸照旧不变。
    /// 展开停稳后同理：只要当前那一档高度。
    private var glassMaxH: CGFloat { drag == 0 ? restH : maxReachH }

    /// 胶囊第三个键的「更多」气泡：贴在胶囊正上方，从按钮底部弹大（跟抖多一个手感）
    @ViewBuilder private var moreBubble: some View {
        if songMenu.moreOpen {
            DockMoreBubble(player: player,
                           onQueue: { closeMore(); withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { songMenu.queueOpen = true } },
                           onFx: { closeMore(); showFX = true },
                           onSource: { closeMore(); moreSource = true },
                           onAdd: { closeMore(); if let s = player.current { songMenu.present(s.yd, fromDock: true) } },
                           onDownload: { closeMore(); if let s = player.current { songMenu.download(s.yd, player: player) } },
                           onClose: { closeMore() })
                .transition(.scale(scale: 0.28, anchor: .bottom).combined(with: .opacity))
        }
    }

    private func closeMore() {
        withAnimation(.easeIn(duration: 0.16)) { songMenu.moreOpen = false }
    }

    var body: some View {
        let shape = DockShape(radius: cornerR)
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.22 * max(progress, albumProgress * 0.5, todayP))
                .ignoresSafeArea()
                .allowsHitTesting(open || todayP > 0)
                .onTapGesture {
                    if todayP > 0 { withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { todayP = 0 } } else { collapse() }
                }
            VStack(spacing: 0) {
                if expanded || (!albumOpen && progress > 0.02) {
                    panelPages
                        // 淡入按 5% 步进：每帧都换 opacity 会让整块面板反复离屏合成。
                        .opacity(Double(min(20, (progress * 1.6 * 20).rounded())) / 20)
                        .allowsHitTesting(expanded)
                        .background(gestureProbe)
                } else if albumOpen {
                    AlbumCard(player: player, dockCornerRadius: cornerR, comments: { openComments() })
                        .frame(height: albumCardH)
                        .opacity(Double(min(1, albumProgress * 1.4)))
                }
                NowCapsule(player: player, height: collapsedH, dockWidth: dockW,
                           onCover: { withAnimation(.easeInOut(duration: 0.5)) { listenMode.toggle() } },
                           onCoverLong: { set(album: !albumOpen) },
                           onInfo: { if open { collapse() } },   // 点胶囊不再展开，只在展开时收回
                           onQuality: { showFX = true },
                           onRollerLong: { if let s = player.current { songMenu.present(s, fromDock: true) } },
                           stretch: bodyStretch,
                           onScrollStretch: { t in drag = min(0, t.height) },
                           onScrollStretchEnd: scrollStretchEnd)
            }
            // 专辑卡自己为封面和上沿留等距内边距；额外的 16pt 只给全展开面板。
            .padding(.top, expanded ? 16 : 0)
            .frame(width: dockW, height: height, alignment: .bottom)
            .overlay(alignment: .top) { handle }
            .clipShape(shape)
            // 玻璃在滚轮位置抠出通孔，孔里透出鱼池；内容只按外形裁，滚筒画在孔里。
            .dockGlass(RollerHoleDockShape(radius: cornerR, rowHeight: collapsedH, pad: 8,
                                           rollerWidth: CapsulePaging.rollerWidth(dockWidth: dockW,
                                                                                  controlHeight: collapsedH - 16,
                                                                                  coverWidth: collapsedH - 16)),
                       mask: shape, height: height, maxHeight: glassMaxH)
            // 超宽屏收起时：拉手是整条上沿那一溜（大半截在胶囊外面），挂在裁剪之后才点得到；
            // 只盖到胶囊里 8pt（= 封面上沿），点黑胶 / 播放不会点成拉手
            .overlay(alignment: .top) { if !expanded { wideGrip } }
            // 拖进度时的时间气泡：浮在胶囊上沿上方，手指不会挡住
            .onAppear { if let f = ScrubBubble.fake { ScrubBubble.shared.show(fraction: CGFloat(f), time: f * 40, total: 40) } }
            .overlay(alignment: .topLeading) {
                ScrubBubbleView().frame(maxWidth: .infinity).offset(y: -42)
            }
            .gripZone("dock")
            .padding(.bottom, inset + liftUp)
            .overlay(alignment: .topTrailing) { sleepMoon.sheet(isPresented: $moreSource) { AggSourceSheet(player: player) } }
            .frame(maxWidth: .infinity, alignment: split ? .trailing : .center)
            .padding(.trailing, split ? inset : 0)
            .animation(.spring(response: 0.45, dampingFraction: 0.86), value: open)
            // 左边卡片胶囊拉开时盖住右边，右边淡掉、不接触摸
            .opacity(Double(1 - todayP))
            .allowsHitTesting(todayP == 0)
            if pagerShown {
                CoreSlots.wideCardStrip(player: player, height: collapsedH, radius: cornerR,
                                        narrowW: max(0, fullW - WideDock.capsuleW(fullW) - 14), fullW: fullW,
                                        maxOpenH: expandedH, openP: $todayP, onOpen: { set(panel: true) })
                    .tourTarget(.pager)
                    .gripZone("pager")
                    .opacity(Double(max(0.02, 1 - progress * 2)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, inset)
                    .padding(.bottom, inset + liftUp)
                    .transition(.opacity)
            }
            // 胶囊第三个键的「更多」气泡：压在胶囊上方、画在整屏层（跟右胶囊一个缩放层，才不被玻璃裁掉）
            if songMenu.moreOpen {
                Color.black.opacity(0.2).ignoresSafeArea().onTapGesture { closeMore() }
                GeometryReader { g in
                    moreBubble
                        .padding(.bottom, inset + liftUp + collapsedH + 12)
                        .frame(width: g.size.width, height: g.size.height, alignment: .bottom)
                        .offset(x: (moreX ?? g.size.width / 2) - g.size.width / 2)
                }
            }
            CoreSlots.songMenuOverlay(player: player, width: size.width - inset * 2, bottom: inset + liftUp + collapsedH + 10)
            OpsTourOverlay()
        }
        .coordinateSpace(name: OpsTourOverlay.space)
        .coordinateSpace(name: "dockRoot")
        #if targetEnvironment(macCatalyst)
        .onPreferenceChange(CapsuleMoreAnchor.self) { moreX = $0 }
        #endif
        .onAppear { GripReveal.shared.install() }
        // 诊断：外屏展开高度/顶部安全区（核对「不盖摄像头」用）
        .onChange(of: expanded) { _, e in if e { logExpanded() } }
        .onChange(of: relogin.openToken) { _, _ in
            UserDefaults.standard.set(PanelTab.mine.rawValue, forKey: "panelTab")
            set(panel: true)
        }
        .onReceive(OpsTour.shared.$replayToken.dropFirst()) { _ in
            collapse()
            Task {
                try? await Task.sleep(for: .seconds(0.7))
                OpsTour.shared.start()
            }
        }
        .task {
            // 首次进入：每秒看一次，胶囊收着、键都摆出来了再开讲；等了 25 秒键还没出来（还没放歌）也照样开讲，没有的那几步自动跳过
            for i in 0..<60 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled || OpsTour.shared.stop != nil { return }
                if UserDefaults.standard.bool(forKey: OpsTour.seenKey) { return }
                guard !expanded, todayP == 0 else { continue }
                if OpsTour.shared.frames[.like] != nil || (i >= 25 && OpsTour.shared.frames[.grip] != nil) {
                    try? await Task.sleep(for: .seconds(0.8))
                    OpsTour.shared.startIfFirst(); return
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .foregroundStyle(.white)
        .background(ScreenCornerReader(radius: $screenRadius).allowsHitTesting(false))
        // 面板展开（菜单盖住大半屏）：告诉外面把身后的鱼池 / 歌词降速，玻璃要采样的画面动得少就省 GPU
        .onChange(of: expanded || lifted, initial: true) { _, open in DockPanelState.shared.open = open }
        .onChange(of: sink.albumRequest) { _, _ in set(album: true) }
        // 菜单里点了「去歌手页 / 去专辑页」：展开面板回主页（MusicPanel 切到歌手 Tab 接走路由）
        .onChange(of: songMenu.routeToken) { _, _ in set(panel: true) }
        .onChange(of: songMenu.queueOpen) { _, open in if open && !expanded { set(panel: true) } }
        .onChange(of: songMenu.commentsOpen) { _, open in
            guard open else { return }
            songMenu.commentsOpen = false
            // 再点一次评论 = 收回胶囊
            if commentsPage && expanded { closeComments() } else { openComments() }
        }
        .sheet(isPresented: $showFX) { EffectsSheet(player: player) }
    }

    /// 胶囊右上方的小月亮：点了进睡眠模式。只在胶囊收起、且处在夜晚时段 [开始时间, 次日 05:00) 时出现；
    /// 每分钟对一次表，跨时段自己出现 / 消失。
    private var sleepMoon: some View {
        TimelineView(.everyMinute) { ctx in
            sleepMoonButton(night: SleepClock.isNight(minute: SleepClock.minuteOfDay(ctx.date), start: sleepStartMinute))
        }
    }

    @ViewBuilder private func sleepMoonButton(night: Bool) -> some View {
        if night && !open && drag == 0 {
            Button(action: onSleep) {
                Image(systemName: "moon.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 0.95, green: 0.82, blue: 0.6))
                    .frame(width: 40, height: 40)
                    .liquidGlass(Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.trailing, inset + 4)
            .offset(y: -48)
            .accessibilityLabel("睡眠模式")
            .transition(.opacity)
        }
    }

    /// 胶囊上沿的横条：拖它拉高 / 压回。展开后整行（含横条）由 `gestureProbe` 接管拖动，这里只留点按。
    private var handle: some View {
        // 超宽屏收起时整条上沿都能拉（跟左边卡片胶囊一样），不用瞄那一小截横条
        GlassGrip(width: 44)
            .frame(width: 120, height: 14)
            // 拉起来后拉条直接不显示（仍可点 / 拖收回）
            .opacity(0)
            .allowsHitTesting(expanded)
            .contentShape(Rectangle())
            .gesture(stretch, including: expanded ? .none : .all)
            // 收起时这块透明、但以前还接点按 → 正好盖在评论 / 转发上方，点空白就展开。现在只在展开时点它收回
            .onTapGesture { if expanded { collapse() } }
    }

    private var wideGrip: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .overlay { GlassGrip().tourTarget(.grip) }
            .contentShape(Rectangle())
            #if targetEnvironment(macCatalyst)
            // Mac：点一下拉条、或指着它往上滑，都展开
            .onTapGesture { MacVolumeKey.log("grip tap"); set(panel: true) }
            .macScroll(change: { t in drag = min(0, t.height) }, end: scrollStretchEnd)
            #endif
            // 液态玻璃拉条贴在胶囊上方 6pt；触控区完全在胶囊外，不跟收藏 / 评论 / 转发重叠。
            // 跟胶囊身上同一套上滑：要真往上拖够距离才展开，点一下 / 手指一抖都不算
            .offset(y: -22)
            .gesture(bodyStretch)
            .accessibilityLabel("拉开面板")
    }

    /// 面板内两页：主面板（今天/搜索/歌手/我的）和外观页；整页 push——主面板整页左滑出，外观页从右边整页滑入，中途各露一半。
    private var panelPages: some View {
        panelPagesBody.environment(\.insideGlass, true)
    }

    private var panelPagesBody: some View {
        GeometryReader { g in
            let w = g.size.width
            let back = min(max(backDrag, 0), w)
            let pages = explore.stack
            let covered = paletteOpen || !pages.isEmpty || commentsPage
            ZStack(alignment: .top) {
                // 主面板：被推进页盖住时整页左移；右滑时只有最上一层下面那页跟着回来。
                MusicPanel(player: player, onClose: { collapse() }, onPalette: { pushPalette(true) })
                    .environment(\.panelColumns, pose == .inner ? 2 : 1)
                    .offset(x: covered ? -(w - (commentsPage || paletteOpen || pages.count == 1 ? back : 0)) : 0)
                    .opacity(commentsPage && back == 0 ? 0 : 1)
                    .allowsHitTesting(!covered)
                    .accessibilityHidden(covered)
                // 歌单广场 / 排行榜 / 歌单详情：一层压一层，下面的留着（保住滚动位置和所选分类）。
                ForEach(Array(pages.enumerated()), id: \.element.key) { i, route in
                    let top = i == pages.count - 1
                    // 被盖住的下层页透明掉：液态玻璃 chip 会越过 clipped() 在左缘漏一条边。右滑时紧挨的那页再露出来。
                    let peek = i == pages.count - 2 && back > 0
                    CoreSlots.pushPage(player: player, route: route, played: { collapse() }, back: { explore.pop() })
                        .offset(x: top ? back : -(w - (peek ? back : 0)))
                        .opacity(top || peek ? 1 : 0)
                        .allowsHitTesting(top)
                        .accessibilityHidden(!top)
                        .transition(.move(edge: .trailing))
                        .zIndex(Double(i + 1))
                }
                if paletteOpen {
                    appearancePage
                        .offset(x: songMenu.queueOpen ? -(w - back) : back)
                        .allowsHitTesting(!songMenu.queueOpen)
                        .accessibilityHidden(songMenu.queueOpen)
                        .transition(.move(edge: .trailing))
                        .zIndex(100)
                }
                if commentsPage, let song = player.current {
                    CoreSlots.commentsPage(song: song, total: player.info?.commentCount ?? 0, back: { closeComments() })
                        .id(song.id)
                        .offset(x: back)
                        .transition(.move(edge: .trailing))
                        .zIndex(102)
                }
                if songMenu.queueOpen {
                    queuePage
                        .offset(x: back)
                        .transition(.move(edge: .trailing))
                        .zIndex(101)
                }
            }
            .frame(width: w, height: g.size.height)
            .clipped()
        }
    }

    /// 设置分类页：Tab 条那一行换成「‹ 分类名」标题栏 + 该分类的设置（表单底透明，露出同一块玻璃）。
    /// 下载管理直接放 AggDownloadsPage；其余分类是同一份 PondPickerForm 按分类过滤。
    private var appearancePage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { pushPalette(false) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        Text(settingsNav.category?.title ?? "外观设置").font(.system(size: 17, weight: .bold))
                    }
                    .frame(height: 44).padding(.trailing, 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paletteBack")
                Spacer()
            }
            .padding(.horizontal, 20)
            Group {
                if settingsNav.category == .downloads {
                    ScrollView {
                        CoreSlots.downloadsPage(player: player, played: { collapse() })
                            .padding(.horizontal, 16).padding(.bottom, 12)
                    }
                    .scrollIndicators(.hidden)
                } else if settingsNav.category == .storage {
                    StorageSettingsPage()
                } else if settingsNav.category == .notices {
                    SettingsNoticesPage()
                } else if settingsNav.category == .about {
                    SettingsAboutPage()
                } else {
                    appearance()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
        .contentShape(Rectangle())
    }

    /// 待播清单页：从外观设置里「待播清单」再左推一层；‹ / 右滑回外观设置。
    private var queuePage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { pushQueue(false) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        Text("待播清单").font(.system(size: 17, weight: .bold))
                    }
                    .frame(height: 44).padding(.trailing, 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("queueBack")
                Spacer()
            }
            .padding(.horizontal, 20)
            CoreSlots.queuePage(player: player, editing: $queueEditing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
        .contentShape(Rectangle())
    }

    /// 整行下拉 / 列表到顶再拉 / 外观页右滑返回，全部走一个 UIKit 拖动识别器（见 PanelGestures.swift）。
    private var gestureProbe: some View {
        PanelGestureProbe(
            // 设置页也开右滑返回：手指落在滑块（UISlider）上时识别器自己放弃，见 PanelGestures.touchesSlider
            enabled: expanded && !queueEditing, backEnabled: commentsPage || songMenu.queueOpen || paletteOpen || !explore.stack.isEmpty || explore.section != nil, topExtra: 16,
            onPull: { drag = PanelGestureRules.follow($0) },
            onPullEnd: { projected in
                if restH - projected > (collapsedH + expandedH) / 2 { set(panel: true) } else { collapse() }
            },
            onBack: { backDrag = $0; if !paletteOpen { explore.swiping() } },
            onBackEnd: { projected in
                let goBack = PanelGestureRules.shouldGoBack(projected: projected, width: dockW)
                if commentsPage { if goBack { closeComments() } else { withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { backDrag = 0 } }; return }
                if songMenu.queueOpen { pushQueue(!goBack); return }
                if paletteOpen { pushPalette(!goBack); return }
                explore.swiping()
                // 先退详情页栈；栈空了、停在音乐库二级列表（歌单/歌手/专辑…）就退回音乐库第一屏
                if goBack && explore.stack.isEmpty, explore.section != nil {
                    withAnimation(.snappy) { explore.section = nil; backDrag = 0 }
                    return
                }
                withAnimation(CorePushNav.animation) {
                    if goBack { explore.popLast() }
                    backDrag = 0
                }
            },
            onScroll: { liftForScroll() })
        .allowsHitTesting(false)
    }

    private func logExpanded() {
        CoreSlots.diag("面板展开 size=\(Int(size.width))x\(Int(size.height)) area=\(Int(area.minY))+\(Int(area.height)) systemTop=\(Int(LidGeometry.systemTop)) expandedH=\(Int(expandedH)) liftedH=\(Int(liftedH)) pose=\(pose)")
    }

    private func pushQueue(_ open: Bool) {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            if open { paletteOpen = true; if settingsNav.category == nil || [.downloads, .notices, .about].contains(settingsNav.category!) { settingsNav.category = .play } }
            songMenu.queueOpen = open
            backDrag = 0
        }
    }

    private func pushPalette(_ open: Bool) {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            paletteOpen = open
            backDrag = 0
        }
    }

    /// 胶囊身上（封面 / 歌名 / 三个互动键）的上滑：起拖门槛 24pt、必须明显往上，
    /// 点按时手指抖几个点不会被当成拖动（拖动一旦成立，按钮那下点按会被取消）
    private var bodyStretch: AnyGesture<Void> {
        AnyGesture(DragGesture(minimumDistance: 24, coordinateSpace: .named(OpsTourOverlay.space))
            .onChanged { v in
                #if targetEnvironment(macCatalyst)
                guard !MacVolumeKey.pressing else { return }   // 按着音量键拖 = 调音量
                #endif
                guard -v.translation.height > abs(v.translation.width) * 1.5 || drag != 0 else { return }
                drag = min(0, v.translation.height + 24)
            }
            .onEnded { v in
                guard drag != 0 else { return }
                #if targetEnvironment(macCatalyst)
                scrollStretchEnd(CGSize(width: 0, height: v.translation.height + 16))   // 鼠标按住往上拖 40pt 就展开
                return
                #else
                // 手指实际要往上走满 60pt；快甩时再看惯性落点，防止轻点一下的速度被算成甩
                let projected = restH - v.predictedEndTranslation.height
                if v.translation.height < -60 && projected > (collapsedH + expandedH) / 2 { set(panel: true) }
                else { withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { drag = 0 } }
                #endif
            }
            .map { _ in () })
    }

    /// Mac 滚一小下就展开（手机要手指走 60pt）
    private func scrollStretchEnd(_ t: CGSize) {
        if t.height < -24 { set(panel: true) }
        else { withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { drag = 0 } }
    }

    private var stretch: AnyGesture<Void> {
        AnyGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named(OpsTourOverlay.space))
            .onChanged { v in
                guard abs(v.translation.height) > abs(v.translation.width) else { return }
                drag = v.translation.height
            }
            .onEnded { v in
                guard abs(v.translation.height) > abs(v.translation.width) else {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { drag = 0 }
                    return
                }
                let projected = restH - v.predictedEndTranslation.height
                if projected > (collapsedH + expandedH) / 2 { set(panel: true) }
                else if albumOpen && !expanded && projected > collapsedH + albumCardH / 2 { set(album: true) }
                else { collapse() }
            }
            .map { _ in () })
    }

    /// 展开后在列表上一滑：自动撑高一档（不用再拽把手）。只在展开、还没撑高时触发。
    private func liftForScroll() {
        // 直板机：只拉一段，列表滚动时不再继续往上撑
        guard !DeviceForm.candybar, PanelGestureRules.shouldLift(mode: .watch, expanded: expanded, lifted: lifted) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { lifted = true }
    }

    private func set(panel: Bool = false, album: Bool = false) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            expanded = panel
            albumOpen = album && !panel
            drag = 0
            // 超宽屏（iPad / 横屏）一拉开就到最高那档，不再先停半高
            lifted = panel
            // 收起后再展开回到原来的页（外观页不留着）
            if !panel { paletteOpen = false; songMenu.queueOpen = false; queueEditing = false; backDrag = 0; commentsPage = false }
        }
    }

    private func collapse() { set() }

    /// 评论：胶囊直接拉高（撑高那一档），面板里推进评论页。
    private func openComments() {
        guard player.current != nil else { return }
        if !expanded { set(panel: true) }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
            commentsPage = true
            if !DeviceForm.candybar { lifted = true }
        }
    }

    /// 评论页返回：从胶囊点进来的直接收回胶囊。
    private func closeComments() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { commentsPage = false; backDrag = 0 }
        collapse()
    }

}

/// 读当前窗口所在屏幕的圆角半径（系统没公开接口，读私有值；读不到按 55pt）。
/// 折叠屏内外屏圆角不同，所以跟着窗口所在的屏走，屏幕切换会重新读。
struct ScreenCornerReader: UIViewRepresentable {
    @Binding var radius: CGFloat
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.onChange = { r in DispatchQueue.main.async { if radius != r { radius = r } } }; return v }
    func updateUIView(_ v: Probe, context: Context) { v.report() }
    final class Probe: UIView {
        var onChange: ((CGFloat) -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        func report() {
            guard let screen = window?.windowScene?.screen ?? window?.screen else { return }
            let key = ["_display", "Corner", "Radius"].joined()
            let r = (screen.value(forKey: key) as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 55
            onChange?(r)
        }
    }
}

/// 面板外形：四角统一半径（= 屏幕圆角 − 内缩），高度不够时自动收成胶囊。
struct DockShape: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(radius, rect.height / 2, rect.width / 2), style: .continuous).path(in: rect)
    }
}

enum CapsulePaging {
    static func isVertical(_ delta: CGSize) -> Bool {
        abs(delta.height) > abs(delta.width) * 1.25
    }

    static func direction(_ delta: CGSize, projectedY: CGFloat, page: CGFloat) -> Int {
        let y = delta.height
        guard isVertical(delta) else { return 0 }
        let flick = abs(y) >= 18 && y * projectedY > 0 && abs(projectedY) >= page * 0.68
        guard abs(y) >= page * 0.46 || flick else { return 0 }
        return y < 0 ? 1 : -1
    }

    static func offset(_ delta: CGSize, page: CGFloat, hasNeighbor: Bool) -> CGFloat {
        guard isVertical(delta) else { return 0 }
        let y = max(-page, min(page, delta.height))
        return hasNeighbor ? y : y * 0.25
    }

    static func rollerAngle(_ delta: CGSize) -> CGFloat {
        guard isVertical(delta) else { return 0 }
        return max(-1.2, min(1.2, delta.height * 0.027))
    }

    static func rollerWidth(dockWidth: CGFloat, controlHeight: CGFloat, coverWidth: CGFloat) -> CGFloat {
        // 16pt 横向内边距 + 两处 12pt 间隔；曲目信息优先保留 112pt。
        let budget = dockWidth - coverWidth - 40 - 112
        return max(controlHeight, min(controlHeight * 2.7, dockWidth * 0.36, budget))
    }

    /// Visible side of the drum: vertical positions on the curved face compress near its rim.
    static func rollerProjection(_ theta: CGFloat) -> (offset: CGFloat, facing: CGFloat)? {
        guard abs(theta) < .pi / 2 else { return nil }
        return (sin(theta), cos(theta))
    }
}

/// 胶囊和滚轮轴固定，黑胶、歌名、进度和歌手在里面像短视频一样垂直翻页。
struct NowCapsule: View {
    @ObservedObject var player: SongPlayer
    var height: CGFloat = 82
    let dockWidth: CGFloat
    var onCover: () -> Void = {}
    var onCoverLong: () -> Void = {}
    @State private var coverLongFired = false
    var onInfo: () -> Void = {}
    var onQuality: () -> Void = {}
    /// 长按滚筒：弹当前这首的液态玻璃菜单。
    var onRollerLong: () -> Void = {}
    var stretch: AnyGesture<Void>?
    /// Mac：触控板 / 滚轮在滚轮以外的地方上滑 = 展开菜单（跟手拉高，松手判定）
    var onScrollStretch: (CGSize) -> Void = { _ in }
    var onScrollStretchEnd: (CGSize) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Mac：这次滚动从音量键上起手时的音量；nil = 不是调音量
    @State private var scrollVolume: Float?
    @State private var pageOffset: CGFloat = 0
    @State private var settling = false
    @State private var dragOrigin: String?
    /// 封面到胶囊边的距离（四周相等才同心）。
    private let pad: CGFloat = 8

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ForEach(pageIndices, id: \.self) { i in
                    let active = i == player.index
                    songPage(index: i, active: active)
                        .offset(y: CGFloat(i - player.index) * height + pageOffset)
                        .allowsHitTesting(active && pageOffset == 0 && !settling)
                        .accessibilityHidden(!active)
                }
            }
            .frame(height: height)
            .clipped()
            .simultaneousGesture(stretch ?? AnyGesture(TapGesture().map { _ in () }))
            #if targetEnvironment(macCatalyst)
            .macScroll(beginAt: { p in
                scrollVolume = MacVolumeKey.frame.contains(p) ? player.volume : nil
                MacVolumeKey.log("scroll at \(p) volumeKey=\(MacVolumeKey.frame) hit=\(scrollVolume != nil)")
            }, change: { t in
                if let base = scrollVolume { player.volume = MacVolumeKey.volume(from: base, dy: t.height) }
                else if t.height < 0 { onScrollStretch(t) }
            }, end: { t in
                if scrollVolume != nil { scrollVolume = nil; MacVolumeKey.log("volume=\(player.volume)") }
                else { onScrollStretchEnd(t) }
            })
            #endif
            SwipePlayButton(player: player, size: height - pad * 2,
                            width: CapsulePaging.rollerWidth(dockWidth: dockWidth, controlHeight: height - pad * 2, coverWidth: height - pad * 2),
                            pageHeight: height,
                            onDrag: follow, onPage: finish, onCancel: cancelDrag, onLong: onRollerLong)
                .allowsHitTesting(!settling)
                .tourTarget(.roller)
        }
        .padding(.horizontal, pad)
        .frame(height: height)
        .onChange(of: player.current?.id) { _, id in
            if let dragOrigin, dragOrigin != id, !settling { cancelDrag() }
        }
    }

    private var pageIndices: [Int] {
        guard player.hasQueue else { return [player.index] }
        return (-1...1).map { player.index + $0 }.filter { player.queue.indices.contains($0) }
    }

    private func songPage(index: Int, active: Bool) -> some View {
        let song = player.queue.indices.contains(index) ? player.queue[index] : nil
        let live = active && (song == nil || player.isCurrentTrackLoaded)
        return HStack(spacing: 12) {
            // 点 = 听歌模式；长按 = 专辑卡（长按成立后松手那一下不再算点）
            Button(action: { if coverLongFired { coverLongFired = false } else { onCover() } }) {
                VinylDisc(url: live ? (player.cover ?? song?.coverURL) : song?.coverURL,
                          size: height - pad * 2, playing: live && player.animating)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                coverLongFired = true; onCoverLong()
            })
            .modifier(TourIf(on: live, stop: .cover))
            // 歌名行、歌手行固定等高，进度条正好落在行中线，跟滚筒销钉一条水平线（DockTrackLayout）。
            VStack(alignment: .leading, spacing: DockTrackLayout.spacing) {
                HStack(spacing: 6) {
                    // 歌名歌手在听歌页 / 灵动岛 / 锁屏都有了：当前页进度条上面只放音质 / 音效，翻页预览照旧显示歌名
                    if !live {
                        Text(song?.title ?? player.title)
                            .font(.system(size: 16, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    }
                    // 进度条上面：收藏 / 评论 / 分享；音质 / 音效挪到进度条下面
                    if live { CoreSlots.capsuleActions(player: player) }
                    if active && !live { CoreSlots.listeningModeChip(player: player) }   // 取源中也显示当前模式
                    if !live { Spacer(minLength: 0) }
                    if active && player.loadingText != nil { ProgressView().tint(.white).scaleEffect(0.65).frame(width: 14, height: 14) }
                }
                // 宽度固定跟胶囊走：放不下就被裁掉，不把胶囊撑变形。
                // 当前页（三个互动键）不裁：键的可点范围要往上伸进胶囊上沿空白；三键平分整行，本身不会超宽
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: DockTrackLayout.lineRow, maxHeight: DockTrackLayout.lineRow, alignment: .bottomLeading)
                .clipShape(Rectangle().inset(by: live ? -18 : 0))
                if live {
                    Scrubber(player: player).tourTarget(.scrubber)
                    subtitle
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: DockTrackLayout.lineRow, maxHeight: DockTrackLayout.lineRow, alignment: .topLeading)
                        .clipped()
                } else {
                    // 非当前页的占位进度线：跟 Scrubber 同粗同位置，翻页滑进来时不跳。
                    Capsule().fill(.white.opacity(0.2)).frame(height: DockTrackLayout.track)
                        .overlay(alignment: .leading) {
                            Circle().fill(.white).frame(width: DockTrackLayout.knob, height: DockTrackLayout.knob)
                        }
                        .frame(height: DockTrackLayout.scrubberHeight)
                    Text(song?.artist ?? "")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: DockTrackLayout.lineRow, maxHeight: DockTrackLayout.lineRow, alignment: .topLeading)
                }
            }
            .frame(height: DockTrackLayout.stackHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: onInfo)
        }
        .frame(height: height)
    }

    private func follow(_ delta: CGSize) {
        guard !settling else { return }
        if abs(delta.height) > 5, CapsulePaging.isVertical(delta), dragOrigin == nil {
            dragOrigin = player.current?.id
        }
        let step = delta.height < 0 ? 1 : -1
        pageOffset = CapsulePaging.offset(delta, page: height, hasNeighbor: player.queue.indices.contains(player.index + step))
    }

    private func finish(_ step: Int) {
        guard !settling else { return }
        let origin = player.current?.id
        guard step != 0, dragOrigin == nil || dragOrigin == origin else { cancelDrag(); return }
        let target = player.index + step
        guard player.queue.indices.contains(target) else {
            cancelDrag()
            // 保留推荐流到末尾的续页行为，但不伪造下一首的预览。
            if step > 0 && player.hasQueue { player.nextSong() }
            return
        }
        let targetID = player.queue[target].id
        settling = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.23), completionCriteria: .logicallyComplete) {
            pageOffset = -CGFloat(step) * height
        } completion: {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if origin == player.current?.id, player.queue.indices.contains(target), player.queue[target].id == targetID {
                    player.jump(to: target)
                }
                pageOffset = 0
                dragOrigin = nil
                settling = false
            }
        }
    }

    private func cancelDrag() {
        guard !settling else { return }
        dragOrigin = nil
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) { pageOffset = 0 }
    }

    /// 进度条下面：已播 / 总长（取源中 / 出错时显示状态）。
    @ViewBuilder private var subtitle: some View {
        if let status = player.loadingText ?? player.errorText ?? player.noticeText {
            Text(status)
                .font(.system(size: 12))
                .foregroundStyle(player.loadingText == nil ? .orange : .white.opacity(0.65))
                .lineLimit(1)
        } else {
            // 音质 / 音效 + 听歌模式（放不下就被裁，不撑胶囊）
            HStack(spacing: 6) {
                qualityChip
                sourceChip
                CoreSlots.listeningModeChip(player: player)
            }
            // minWidth 0：里面的角标再宽也只报胶囊给的宽度，不往外撑（不写 min 时会报子视图实际宽度）
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
    }

    /// 音质 / 音效角标：显示实际档位（+ 当前音效名）；点开是「音质 / 音效」面板。
    @AppStorage("qishuiGear") private var gear = ""
    @ViewBuilder private var qualityChip: some View {
        if !player.qualityLabel.isEmpty, player.qualityLabel != "Apple Music" {
            let picked = player.gears.first { $0.key == gear }
            let fxName = player.activeEffect == nil ? nil : player.effectCatalog?.preset(player.effectKey)?.title
            let text = (picked?.title ?? player.qualityLabel) + (fxName.map { " · \($0)" } ?? "")
            let gold = picked?.isPremium == true || fxName != nil || player.qualityLabel.hasPrefix("Hi-Res") || player.qualityLabel.hasPrefix("无损")
            Button(action: onQuality) {
                Text(text)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(gold ? .yellow : .white.opacity(0.85))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.35), lineWidth: 0.8))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(!player.hasQueue)
            .tourTarget(.quality)
        }
    }

    /// 音质右边：这首现在从哪家放（换源后跟着变；本地 / 缓存也照实显示）
    @ViewBuilder private var sourceChip: some View {
        if let song = player.current, !player.qualityLabel.isEmpty, player.qualityLabel != "Apple Music" {
            let p = player.borrowKey ?? CoreSlots.playingPlatform(of: song)
            let full = { (x: String) in CoreSlots.platformName(x) }
            // 本地 / 缓存：再带上这首原本是哪家的（平台写全名，跟各家 App 一致）
            let text = player.borrowFlash ?? (p == "cache" ? "缓存 · " + full(song.provider) : p == "local" ? "本地 · " + full(song.provider) : full(p))
            // 放不下就在角标里滚动，不撑胶囊
            ChipMarquee(text: text)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(CoreSlots.platformColor(p).opacity(0.45)))
                .layoutPriority(-1)
                .contentShape(Rectangle())
                .onTapGesture { if player.borrowedNote != nil { player.showBorrowedNote() } }
                .accessibilityLabel(player.borrowedNote ?? "播放源 \(CoreSlots.platformName(p))")
        }
    }

    static func short(_ n: Int) -> String {
        if n >= 100_000_000 { return String(format: "%.1f亿", Double(n) / 1e8) }
        if n >= 10_000 { return String(format: n >= 100_000 ? "%.0fw" : "%.1fw", Double(n) / 1e4) }
        return "\(n)"
    }
}

/// 整个轮面可按也可滚；刻字与滚花随轮面转动，轮轴和光照固定。
struct SwipePlayButton: View {
    @ObservedObject var player: SongPlayer
    let size: CGFloat
    let width: CGFloat
    let pageHeight: CGFloat
    let onDrag: (CGSize) -> Void
    let onPage: (Int) -> Void
    let onCancel: () -> Void
    var onLong: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: CGFloat = 0
    @State private var armed: Int = 0
    @GestureState private var pressed = false
    /// 长按判定（RollerLongPress）：按下起计时，按满 0.5s 且没挪过 8pt 才算；成立后这一按不再播放/暂停、不再切歌。
    @State private var holdTask: Task<Void, Never>?
    @State private var holdMoved = false
    @State private var longFired = false


    var body: some View {
        MechanicalRoller(angle: angle, playing: player.isPlaying, depressed: pressed && armed == 0 && abs(angle) < 0.12,
                         holeInset: RollerHole.inset(rowHeight: pageHeight, controlHeight: size))
        .frame(width: width, height: size)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(OpsTourOverlay.space))
                .updating($pressed) { _, down, _ in down = true }
                .onChanged { v in
                    if longFired { return }
                    if holdTask == nil && !holdMoved && !longFired { startHold() }
                    if !RollerLongPress.stillHolding(v.translation) {
                        holdMoved = true
                        holdTask?.cancel(); holdTask = nil
                    }
                    let dy = v.translation.height
                    angle = reduceMotion ? 0 : CapsulePaging.rollerAngle(v.translation)
                    onDrag(v.translation)
                    let step = CapsulePaging.direction(v.translation, projectedY: dy, page: pageHeight)
                    let a = player.queue.indices.contains(player.index + step) ? step : 0
                    if a != armed {
                        if a != 0 { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                        armed = a
                    }
                }
                .onEnded { v in
                    holdTask?.cancel(); holdTask = nil
                    holdMoved = false
                    if longFired {
                        longFired = false
                        onPage(0)
                        recenter()
                        return
                    }
                    let moved = !RollerLongPress.stillHolding(v.translation)
                    let step = CapsulePaging.direction(v.translation, projectedY: v.predictedEndTranslation.height, page: pageHeight)
                    if step != 0, step != armed, player.queue.indices.contains(player.index + step) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    onPage(step)
                    if !moved { UIImpactFeedbackGenerator(style: .light).impactOccurred(); player.toggle() }
                    recenter()
                }
        )
        .onChange(of: pressed) { _, down in
            if !down { holdTask?.cancel(); holdTask = nil; holdMoved = false; longFired = false; recenter(); onCancel() }
        }
        #if targetEnvironment(macCatalyst)
        // Mac：触控板两指在滚轮上下滑 = 手机上手指在滚轮上滑（上滑下一首、下滑上一首）
        .macScroll(change: { t in
            angle = reduceMotion ? 0 : CapsulePaging.rollerAngle(t)
            onDrag(t)
            let step = CapsulePaging.direction(t, projectedY: t.height, page: pageHeight)
            let a = player.queue.indices.contains(player.index + step) ? step : 0
            if a != armed { armed = a }
        }, end: { t in
            onPage(CapsulePaging.direction(t, projectedY: t.height, page: pageHeight))
            recenter()
        })
        #endif
        .accessibilityElement()
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
        .accessibilityHint("向上滚下一首，向下滚上一首")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { player.toggle() }
        .accessibilityAction(named: "下一首") { onPage(1) }
        .accessibilityAction(named: "上一首") { onPage(-1) }
        .accessibilityAction(named: "更多（加入歌单、去歌手页…）") { onLong() }
    }

    private func startHold() {
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(RollerLongPress.duration))
            guard !Task.isCancelled, !holdMoved else { return }
            longFired = true
            holdTask = nil
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(.spring(response: 0.27, dampingFraction: 0.78)) { angle = 0; armed = 0 }
            onDrag(.zero)
            onLong()
        }
    }

    private func recenter() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.27, dampingFraction: 0.78)) {
            angle = 0
            armed = 0
        }
    }
}

/// 滚筒长按判定（纯规则，单测 scripts/test-queue-menu.sh）：按满 0.5s，期间手指移动不超过 8pt（同点按的「没动」阈值）。
enum RollerLongPress {
    static let duration: Double = 0.5
    static let slop: CGFloat = 8
    /// 手指还算「按着没动」。
    static func stillHolding(_ t: CGSize) -> Bool { abs(t.width) <= slop && abs(t.height) <= slop }
    /// 松手时这一按算什么：长按已触发 = 菜单（不切歌不暂停）；没动 = 点按播放/暂停；动了 = 交给翻页判定。
    enum Outcome: Equatable { case menu, toggle, page }
    static func outcome(held: Double, translation: CGSize) -> Outcome {
        guard stillHolding(translation) else { return .page }
        return held >= duration ? .menu : .toggle
    }
}

/// 进度条下面的时间：已播 / 总长。每秒刷一次，只重画这几个字
private struct DockClock: View {
    @ObservedObject var player: SongPlayer
    @State private var tick = 0
    var body: some View {
        let _ = tick
        Text(Scrubber.clock(player.currentTime) + " / " + Scrubber.clock(player.duration))
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.white.opacity(0.65))
            .lineLimit(1)
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                if player.animating { tick &+= 1 }
            }
    }
}

/// 面板是否展开：鱼池 / 歌词据此降速（面板后面基本看不见）
@MainActor final class DockPanelState: ObservableObject {
    static let shared = DockPanelState()
    @Published var open = false
}

extension EnvironmentValues {
    /// 已经在一整块液态玻璃里面（展开的面板）：里面的按钮 / 卡片不再各自做液态玻璃，
    /// 改成半透明色块。玻璃套玻璃每一层都要单独采样身后画面，面板一展开 GPU 就翻倍。
    @Entry var insideGlass = false
}

private struct LiquidGlassMod<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    @Environment(\.insideGlass) private var inside

    func body(content: Content) -> some View {
        if inside {
            content.background {
                ZStack {
                    shape.fill(Color.white.opacity(0.10))
                    if let tint { shape.fill(tint.opacity(0.9)) }
                    shape.stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                }
            }
        } else if #available(iOS 26.0, *) {
            let g: Glass = interactive ? .regular.interactive() : .regular
            content.glassEffect(tint.map { g.tint($0) } ?? g, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}


// MARK: - 超宽屏胶囊

/// iPad / 直板机横屏：胶囊太长，拆成左边今天卡片翻页条 + 右边播放胶囊。
enum WideDock {
    static func isWide(_ size: CGSize) -> Bool {
        #if targetEnvironment(macCatalyst)
        return true      // Mac 永远两个胶囊：窗口拉得再高也不当成竖屏手机
        #else
        if UIDevice.current.userInterfaceIdiom == .pad { return size.width >= 700 }
        guard size.width > size.height else { return false }
        // 直板机横屏；Duo 内屏横屏（内容区约 867 宽）。外屏横屏不到 700 宽，不拆
        return DeviceForm.candybar || size.width >= 800
        #endif
    }
    /// 右边播放胶囊的宽度：够放黑胶 + 进度 + 滚轮，剩下的都给卡片条。
    static func capsuleW(_ full: CGFloat) -> CGFloat { min(560, max(420, full * 0.5)) }
}

/// 只在当前页登记引导位置（翻页预览那几页不算）
private struct TourIf: ViewModifier {
    let on: Bool
    let stop: TourStop
    func body(content: Content) -> some View {
        if on { content.tourTarget(stop) } else { content }
    }
}
