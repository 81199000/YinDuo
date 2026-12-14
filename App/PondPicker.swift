import PhotosUI
import PondKit
import SwiftUI

/// 系统卡片版（自带导航栏）：给需要单独弹出的入口用。面板里「我的 → 外观」走 `PondPickerForm` 嵌入版。
struct PondPicker: View {
    let controller: PondController
    @Binding var lyricFont: String
    @Binding var lyricMode: LyricMode
    @Binding var backing: LyricBacking
    @Binding var lyricTemplate: String

    var body: some View {
        NavigationStack {
            PondPickerForm(controller: controller, lyricFont: $lyricFont, lyricMode: $lyricMode, backing: $backing,
                           lyricTemplate: $lyricTemplate)
                .navigationTitle("鱼池").navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// 鱼池与歌词样式表单主体（sheet 版和底栏面板内嵌版共用一份，水声 / 睡眠两节两边都有）。
/// `embedded`：嵌进液态玻璃面板时表单底透明，露出玻璃。
struct PondPickerForm: View {
    let controller: PondController
    @Binding var lyricFont: String
    @Binding var lyricMode: LyricMode
    @Binding var backing: LyricBacking
    @Binding var lyricTemplate: String
    var embedded = false
    /// 有播放器 = 第一节显示「待播清单」入口（面板内嵌版）。
    var player: SongPlayer? = nil
    @AppStorage(CrossfadeChoice.storageKey) private var crossfadeRaw = CrossfadeChoice.defaultChoice.rawValue
    @AppStorage("lyricTrans") private var lyricTrans = false
    @AppStorage(NowPlaying.carLyricsKey) private var carLyrics = false
    @AppStorage(CoverSink.storageKey) private var coverUnderwater = true
    @AppStorage(PondSFX.enabledKey) private var sfxOn = true
    @AppStorage(PondBeat.enabledKey) private var beatOn = true
    @AppStorage(PowerSaver.key) private var powerSaver = false
    @AppStorage(CoreSlots.autoBorrowKey) private var autoBorrow = true
    @AppStorage(SongPlayer.autoPlayOnLaunchKey) private var autoPlayOnLaunch = true
    /// 面板设置 Tab 推进来的分类（只看这一类）；sheet 版 / 旧版「我的 → 外观」= nil，整张表单都显示。
    @ObservedObject private var nav = SettingsNav.shared
    private var shown: SettingsCategory? { embedded ? nav.category : nil }
    @State private var theme: String = ""
    @State private var bedPick: PhotosPickerItem?
    @State private var savingBed = false
    @State private var showWall = false
    @State private var hasPhoto = PondBedStore.hasPhoto
    @State private var fish: Set<String> = []

    // 极简设置：能默认的都默认、能一键开关的不做多选。已隐藏的项（反光 / 水波 / 鱼体质感 / 封面位置 / 水声细项 /
    // 波纹强度 / 睡眠参数 / 歌词模板 / 字色 / 衬底 / 封面流虚化 / 字库下载）键和逻辑都还在，用默认值或用户以前设的值。

    /// 切歌过渡：开 = 默认档（2s），关 = 硬切。
    private var crossfadeOn: Binding<Bool> {
        Binding(get: { crossfadeRaw != CrossfadeChoice.off.rawValue },
                set: { crossfadeRaw = ($0 ? CrossfadeChoice.defaultChoice : .off).rawValue })
    }

    var body: some View {
        Form {
            Section {
                if let player {
                    PlayQueueEntryRow(player: player) {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { SongMenuCenter.shared.queueOpen = true }
                    }
                }
                Toggle("切歌过渡", isOn: crossfadeOn).accessibilityIdentifier("crossfadeToggle")
                Toggle("打开时自动播放", isOn: $autoPlayOnLaunch).accessibilityIdentifier("autoPlayOnLaunchToggle")
            } footer: {
                Text(autoPlayOnLaunch ? "上一首渐弱、下一首渐入。打开 App 时接着上次的歌自动播放。"
                                      : "上一首渐弱、下一首渐入。打开 App 只显示上次的歌，不自动出声，点播放再放。")
            }
            .settingsCategory(.play, shown: shown)
            if CoreSlots.capabilities.contains(.borrow) { Section {
                Toggle("自动切换其他平台播放", isOn: $autoBorrow).accessibilityIdentifier("autoBorrowToggle")
            } footer: {
                Text(autoBorrow ? "本家没会员或放不了时，自动借别家的音源播放，胶囊上会注明。"
                                : "只用歌曲所在平台的官方音源，放不了就跳过；融合推荐只收你的账号能放的歌。")
            }
            .settingsCategory(.play, shown: shown) }
            Section {
                Toggle("省电模式", isOn: $powerSaver).accessibilityIdentifier("powerSaverToggle")
            } footer: {
                Text("鱼池和歌词动画降到 30 帧，关掉水声和跟着音乐起的波纹，只预取下一首。音质、音效不变。手机开了低电量模式时自动生效。")
            }
            .settingsCategory(.play, shown: shown)
            Group {
                Section("池底主题") {
                    Picker("主题", selection: $theme) {
                        ForEach(controller.catalog.themes) { Text($0.name).tag($0.id) }
                        if hasPhoto { Text("自定义壁纸").tag(PondBedStore.custom) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    PhotosPicker(selection: $bedPick, matching: .images) {
                        Label(savingBed ? "正在换池底…" : hasPhoto ? "更换自定义壁纸" : "选择自定义壁纸",
                              systemImage: "photo.on.rectangle")
                    }
                    .disabled(savingBed)
                    if CoreSlots.capabilities.contains(.platformBadge) { Button { showWall = true } label: { Label("壁纸广场", systemImage: "square.grid.2x2") } }
                }
                Section {
                    Toggle("水底封面", isOn: $coverUnderwater)
                    Toggle("水声", isOn: $sfxOn)
                    Toggle("跟着音乐起波纹", isOn: $beatOn)
                }
                Section("池中的鱼") {
                    ForEach(controller.catalog.fish) { sp in
                        Toggle(isOn: Binding(
                            get: { fish.contains(sp.id) },
                            set: { on in if on { fish.insert(sp.id) } else { fish.remove(sp.id) } })) {
                            HStack(spacing: 10) {
                                Text(sp.name)
                                FishThumb(url: sp.spriteURL, headRight: sp.headRight)
                            }
                        }
                    }
                }
            }
            .settingsCategory(.pond, shown: shown)
            Group {
                Section {
                    Picker("鱼池歌词", selection: $lyricMode) {
                        ForEach(LyricMode.simple) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } header: { Text("鱼池歌词") }
                Section {
                    Toggle("显示翻译", isOn: $lyricTrans)
                }
                Section {
                    Toggle("车载蓝牙歌词", isOn: $carLyrics)
                }
                LyricFontPicker(selection: $lyricFont)
            }
            .settingsCategory(.lyrics, shown: shown)
        }
        .modifier(PondPickerEmbedded(on: embedded))
        .onAppear {
            theme = UserDefaults.standard.string(forKey: PondBedStore.key) ?? controller.themeID
            fish = Set(controller.fishIDs)
            hasPhoto = PondBedStore.hasPhoto
        }
        .onChange(of: theme) { _, v in
            PondBedStore.apply(v, to: controller)
            UserDefaults.standard.set(v, forKey: PondBedStore.key)
        }
        .sheet(isPresented: $showWall) {
            WallGallery(controller: controller) {
                hasPhoto = true
                theme = PondBedStore.custom
            }
        }
        .onChange(of: bedPick) { _, item in
            guard let item else { return }
            savingBed = true
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                let ok = data.map { PondBedStore.save($0, controller: controller) } ?? false
                savingBed = false
                bedPick = nil
                guard ok else { return }
                hasPhoto = true
                PondBedStore.apply(PondBedStore.custom, to: controller)   // 同一档也要重读新照片
                theme = PondBedStore.custom
                UserDefaults.standard.set(PondBedStore.custom, forKey: PondBedStore.key)
            }
        }
        .onChange(of: fish) { _, v in
            let ids = controller.catalog.fish.map(\.id).filter { v.contains($0) }
            controller.setFish(ids)
            UserDefaults.standard.set(ids.joined(separator: ","), forKey: PondFishStore.key)
        }
    }
}

/// 嵌进液态玻璃面板：表单底透明露出玻璃，左右留 16pt 跟面板其他页对齐。sheet 版不动系统默认样式。
private struct PondPickerEmbedded: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on {
            content.scrollContentBackground(.hidden).padding(.horizontal, 16)
        } else {
            content
        }
    }
}

/// 鱼的长相：直接用池子里那张俯视精灵图，头一律朝右。
private struct FishThumb: View {
    let url: URL?
    let headRight: Bool
    var body: some View {
        if let url, let img = Self.thumb(url) {
            Image(uiImage: img).resizable().scaledToFit()
                .frame(width: 56, height: 26)
                .scaleEffect(x: headRight ? 1 : -1)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        }
    }
    @MainActor private static var cache: [URL: UIImage] = [:]
    @MainActor private static func thumb(_ url: URL) -> UIImage? {
        if let i = cache[url] { return i }
        guard let src = UIImage(contentsOfFile: url.path) else { return nil }
        let w: CGFloat = 168, h = w * src.size.height / max(src.size.width, 1)
        let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { _ in
            src.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        cache[url] = img
        return img
    }
}

/// 池底：内置三张 + 用户自己的照片。选中的存 `pondTheme`（内置主题 id 或 `PondBedStore.custom`）。
/// 照片缩到长边 2048 存进 Application Support/PondKit/CustomBed/，水色光照沿用「山涧卵石」那套参数。
@MainActor
enum PondBedStore {
    static let key = "pondTheme"
    static let custom = "custom"
    static let base = "pebbles"
    static var dir: URL { PondCatalog.userRoot.appendingPathComponent("CustomBed", isDirectory: true) }
    /// 每张照片一个新文件名（bed-<时间戳>.jpg）：渲染器按池底文件 URL 判断要不要重读贴图，
    /// 同名覆盖它会以为没换，第二张起就不生效
    static var bedURL: URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix("bed") && $0.hasSuffix(".jpg") }.sorted().last
            .map { dir.appendingPathComponent($0) }
    }
    static var hasPhoto: Bool { bedURL != nil }

    /// 启动 / 设置里选中时调用
    static func apply(_ id: String, to controller: PondController) {
        if id == custom, let t = customTheme(controller) { controller.setTheme(t) }
        else if controller.catalog.theme(id) != nil { controller.setTheme(id) }
    }

    static func customTheme(_ controller: PondController) -> PondTheme? {
        guard let bed = bedURL, var t = controller.catalog.theme(base) ?? controller.catalog.themes.first else { return nil }
        t.id = "\(custom)-\(bed.deletingPathExtension().lastPathComponent)"
        t.name = "自定义壁纸"
        t.bed = bed.lastPathComponent
        t.bedScale = 1
        t.bedAlign = "center"
        t.baseURL = dir
        return t
    }

    /// 存照片：缩到长边 2048、转 JPEG；水面倒影的天空图从内置主题拷一张过来（同目录才找得到）
    /// 任意图片 → 长边 ≤2048 的 jpg（池底和上架壁纸广场共用）
    static func shrink(_ data: Data) -> Data? {
        guard let src = UIImage(data: data) else { return nil }
        let long = max(src.size.width, src.size.height), k = min(1, 2048 / max(long, 1))
        let size = CGSize(width: (src.size.width * k).rounded(), height: (src.size.height * k).rounded())
        let fmt = UIGraphicsImageRendererFormat.default(); fmt.scale = 1; fmt.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in src.draw(in: CGRect(origin: .zero, size: size)) }
        return img.jpegData(compressionQuality: 0.88)
    }

    static func save(_ data: Data, controller: PondController) -> Bool {
        guard let jpg = shrink(data) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = bedURL
        let new = dir.appendingPathComponent(String(format: "bed-%013.0f.jpg", Date().timeIntervalSince1970 * 1000))
        guard (try? jpg.write(to: new, options: .atomic)) != nil else { return false }
        if let old, old != new { try? fm.removeItem(at: old) }
        let legacy = dir.appendingPathComponent("bed.jpg")   // 旧版固定名，清掉
        if fm.fileExists(atPath: legacy.path) { try? fm.removeItem(at: legacy) }
        let sky = dir.appendingPathComponent("sky.jpg")
        if !fm.fileExists(atPath: sky.path), let from = controller.catalog.theme(base)?.skyURL {
            try? fm.copyItem(at: from, to: sky)
        }
        return true
    }
}

/// 池中的鱼：用户勾选的品种存成逗号串。没存过 = 用主题默认（只有锦鲤）。
enum PondFishStore {
    static let key = "pondFishIDs"
    static func decode(_ s: String, catalog: PondCatalog) -> [String] {
        let want = Set(s.split(separator: ",").map(String.init))
        return catalog.fish.map(\.id).filter { want.contains($0) }
    }
}
