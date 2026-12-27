import AppKit
import ObjectiveC

/// 音多 Mac 版的 AppKit 插件（Catalyst 主程序在运行时加载 PlugIns/YinDuoMacBridge.bundle）。
/// 两件事：
/// 1. 关窗口 = 藏起窗口、音乐接着放（红色关闭键 / ⌘W 都走 performClose:）；点 Dock 图标或菜单栏「显示音多」再叫回来；⌘Q 才真正退出。
/// 2. 菜单栏常驻：图标 + 正在放的歌名（或当前这句歌词），点开是封面、上一首 / 播放暂停 / 下一首。
/// 3. 自动更新（YDMacUpdater.swift）：下载校验好后菜单栏多一项「重启更新」。
/// 跟主程序只走三个入口：start:（注册命令回调）、update:（推送播放状态字典）、updater:reply:（更新），不共享类型。
@objc(YDMacBridge)
final class YDMacBridge: NSObject, NSMenuDelegate {
    private var item: NSStatusItem?
    private var handler: ((String) -> Void)?
    private var state: [String: Any] = [:]
    private var coverImage: NSImage?
    private static let lyricsKey = "ydMenuBarLyrics"
    private var showLyrics: Bool {
        get { UserDefaults.standard.object(forKey: Self.lyricsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.lyricsKey) }
    }

    /// 藏起来的主窗口（关闭时记下，叫回来时用）
    nonisolated(unsafe) static weak var hiddenWindow: NSWindow?

    @objc func start(_ h: @escaping (NSString) -> Void) {
        handler = { h($0 as NSString) }
        // 窗口藏起来时没有可见窗口：别让系统当成闲置自动退出
        ProcessInfo.processInfo.disableAutomaticTermination("音多后台播放")
        ProcessInfo.processInfo.disableSuddenTermination()
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        it.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        it.menu = menu
        item = it
        refreshButton()
        Self.hookReopen()
        Self.hookNoTerminate()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in YDMacBridge.quitting = true }
        hookWindowsSoon(tries: 20)
    }

    @objc func update(_ s: NSDictionary) {
        let new = s as? [String: Any] ?? [:]
        if let d = new["cover"] as? Data, (state["cover"] as? Data) != d { coverImage = NSImage(data: d) }
        if new["cover"] == nil { coverImage = nil }
        state = new
        refreshButton()
    }

    // MARK: 自动更新

    private lazy var updater = YDMacUpdater.forRunningApp()

    /// req 的 cmd：prepare（version / url / size / sha256 / auto）下载并校验；install 换成新版并重启。reply 在主线程回。
    @objc func updater(_ req: NSDictionary, reply: @escaping (NSDictionary) -> Void) {
        let back: ([String: Any]) -> Void = { r in DispatchQueue.main.async { reply(r as NSDictionary) } }
        if req["cmd"] as? String == "install" { installUpdate(back); return }
        guard let v = req["version"] as? String, let u = (req["url"] as? String).flatMap(URL.init(string:)),
              let size = req["size"] as? NSNumber, let sha = req["sha256"] as? String else { return }
        updater.prepare(.init(version: v, url: u, size: size.int64Value, sha256: sha), auto: (req["auto"] as? NSNumber)?.boolValue ?? true, reply: back)
    }

    private func installUpdate(_ back: ([String: Any]) -> Void) {
        do { try updater.install() } catch {
            back(["stage": "error", "msg": (error as? YDMacUpdater.Failure)?.msg ?? "更新没成功，还是原来的版本"]); return
        }
        Self.quitting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }   // 正常退出被拦住时兜底
        NSApp.terminate(nil)
    }

    @objc private func restartToUpdate() {
        installUpdate { r in
            let a = NSAlert()
            a.messageText = "更新没成功"; a.informativeText = r["msg"] as? String ?? ""
            a.runModal()
        }
    }

    // MARK: 菜单栏

    private var title: String { state["title"] as? String ?? "" }
    private var artist: String { state["artist"] as? String ?? "" }
    private var playing: Bool { (state["playing"] as? NSNumber)?.boolValue ?? false }
    private var line: String { state["line"] as? String ?? "" }

    private func refreshButton() {
        guard let b = item?.button else { return }
        let icon = NSImage(systemSymbolName: playing ? "music.note" : "pause.fill", accessibilityDescription: "音多")
        icon?.isTemplate = true
        b.image = icon
        var text = ""
        if !title.isEmpty {
            if showLyrics, playing, !line.isEmpty { text = line }
            else { text = artist.isEmpty ? title : "\(title) - \(artist)" }
        }
        b.title = text.isEmpty ? "" : " " + Self.clip(text, 28)
        b.toolTip = title.isEmpty ? "音多" : "\(title) - \(artist)"
    }

    private static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        let head = NSMenuItem()
        let a = NSMutableAttributedString(string: title.isEmpty ? "音多" : Self.clip(title, 34),
                                          attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        if !artist.isEmpty {
            a.append(NSAttributedString(string: "\n" + Self.clip(artist, 40),
                                        attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        head.attributedTitle = a
        if let img = coverImage?.copy() as? NSImage {
            img.size = NSSize(width: 40, height: 40)
            head.image = img
        }
        head.target = self; head.action = #selector(showWindow)
        menu.addItem(head)
        menu.addItem(.separator())
        menu.addItem(cmd("上一首", "backward.fill", "prev"))
        menu.addItem(cmd(playing ? "暂停" : "播放", playing ? "pause.fill" : "play.fill", "toggle"))
        menu.addItem(cmd("下一首", "forward.fill", "next"))
        menu.addItem(.separator())
        let ly = NSMenuItem(title: "菜单栏显示歌词", action: #selector(toggleLyrics), keyEquivalent: "")
        ly.target = self; ly.state = showLyrics ? .on : .off
        menu.addItem(ly)
        if let v = updater.ready?.version {
            let up = NSMenuItem(title: "重启更新到 \(v)", action: #selector(restartToUpdate), keyEquivalent: "")
            up.target = self
            menu.addItem(up)
        }
        let show = NSMenuItem(title: "显示音多窗口", action: #selector(showWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        let quit = NSMenuItem(title: "退出音多", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
    }

    private func cmd(_ t: String, _ icon: String, _ c: String) -> NSMenuItem {
        let m = NSMenuItem(title: t, action: #selector(run(_:)), keyEquivalent: "")
        m.target = self
        m.representedObject = c
        m.image = NSImage(systemSymbolName: icon, accessibilityDescription: t)
        return m
    }

    @objc private func run(_ m: NSMenuItem) { if let c = m.representedObject as? String { handler?(c) } }
    @objc private func toggleLyrics() { showLyrics.toggle(); refreshButton() }
    @objc private func showWindow() { _ = Self.showMain() }
    @objc private func quit() { Self.quitting = true; NSApp.terminate(nil) }

    // MARK: 关窗口 = 藏起来

    private static func isMain(_ w: NSWindow) -> Bool { NSStringFromClass(type(of: w)).contains("UINSWindow") }

    static func log(_ s: String) {
        guard ProcessInfo.processInfo.environment["YD_MACBRIDGE_LOG"] == "1" else { return }
        let line = "\(Date()) \(s)\n"
        if let h = FileHandle(forWritingAtPath: "/tmp/yd-macbridge.log") { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
        else { try? line.write(toFile: "/tmp/yd-macbridge.log", atomically: true, encoding: .utf8) }
    }

    private func hookWindowsSoon(tries: Int) {
        Self.log("windows: " + NSApp.windows.map { "\(NSStringFromClass(type(of: $0))) btn=\(String(describing: $0.standardWindowButton(.closeButton)?.action)) tgt=\(String(describing: $0.standardWindowButton(.closeButton)?.target)) del=\(String(describing: $0.delegate))" }.joined(separator: " ; "))
        if let w = NSApp.windows.first(where: Self.isMain) { Self.hookClose(type(of: w)); Self.log("hooked \(type(of: w)) appdel=\(String(describing: NSApp.delegate))"); return }
        guard tries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.hookWindowsSoon(tries: tries - 1) }
    }

    private static var closeHooked = false
    /// 红色关闭键走私有的 _close:，⌘W / 菜单「关闭」走 performClose:，两个都接住
    private static func hookClose(_ cls: AnyClass) {
        guard !closeHooked else { return }
        closeHooked = true
        for name in ["performClose:", "_close:"] { swizzleClose(cls, NSSelectorFromString(name)) }
    }

    private static func swizzleClose(_ cls: AnyClass, _ sel: Selector) {
        guard let m = class_getInstanceMethod(cls, sel) else { log("no \(sel)"); return }
        let orig = method_getImplementation(m)
        typealias Orig = @convention(c) (NSWindow, Selector, Any?) -> Void
        let blk: @convention(block) (NSWindow, Any?) -> Void = { w, sender in
            guard isMain(w), !quitting else { unsafeBitCast(orig, to: Orig.self)(w, sel, sender); return }
            log("hide via \(sel)")
            hiddenWindow = w
            if w.styleMask.contains(.fullScreen) {
                // 全屏时直接藏会留一块黑屏：先退全屏再藏
                w.toggleFullScreen(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { w.orderOut(nil) }
            } else {
                w.orderOut(nil)
            }
        }
        let imp = imp_implementationWithBlock(blk)
        if !class_addMethod(cls, sel, imp, method_getTypeEncoding(m)) { method_setImplementation(m, imp) }
    }

    /// ⌘Q / 菜单栏「退出」时放行真正关闭
    nonisolated(unsafe) static var quitting = false

    /// 把藏起来的主窗口叫回来；没有可叫的返回 false
    @discardableResult
    static func showMain() -> Bool {
        guard let w = hiddenWindow ?? NSApp.windows.first(where: isMain) else { return false }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// 关掉最后一个窗口不退出（系统默认会退）
    private static func hookNoTerminate() {
        guard let d = NSApp.delegate else { return }
        let cls: AnyClass = type(of: d)
        let sel = NSSelectorFromString("applicationShouldTerminateAfterLastWindowClosed:")
        let blk: @convention(block) (AnyObject, NSApplication) -> Bool = { _, _ in false }
        let imp = imp_implementationWithBlock(blk)
        if let m = class_getInstanceMethod(cls, sel) { method_setImplementation(m, imp) }
        else {
            #if arch(arm64)
            class_addMethod(cls, sel, imp, "B@:@")
            #else
            class_addMethod(cls, sel, imp, "c@:@")
            #endif
        }
    }

    /// 点 Dock 图标：没有可见窗口时把藏起来的那个拿出来（不让系统另开一个新窗口）
    private static func hookReopen() {
        guard let d = NSApp.delegate else { return }
        let cls: AnyClass = type(of: d)
        let sel = NSSelectorFromString("applicationShouldHandleReopen:hasVisibleWindows:")
        typealias Orig = @convention(c) (AnyObject, Selector, NSApplication, Bool) -> Bool
        let m = class_getInstanceMethod(cls, sel)
        let orig = m.map { method_getImplementation($0) }
        let blk: @convention(block) (AnyObject, NSApplication, Bool) -> Bool = { me, app, visible in
            if !visible, let w = hiddenWindow, !w.isVisible { showMain(); return false }
            if let o = orig { return unsafeBitCast(o, to: Orig.self)(me, sel, app, visible) }
            return true
        }
        let imp = imp_implementationWithBlock(blk)
        if let m {
            if !class_addMethod(cls, sel, imp, method_getTypeEncoding(m)) { method_setImplementation(m, imp) }
        } else {
            #if arch(arm64)
            class_addMethod(cls, sel, imp, "B@:@B")
            #else
            class_addMethod(cls, sel, imp, "c@:@c")
            #endif
        }
    }
}
