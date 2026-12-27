#if targetEnvironment(macCatalyst)
import Foundation
import UIKit
import WidgetKit

/// Mac 版：加载 AppKit 插件（PlugIns/YinDuoMacBridge.bundle），实现「关窗口后台继续放」+ 菜单栏常驻播放控制。
/// 插件只认三个入口：start:（命令回调：prev / toggle / next）、update:（播放状态字典）、updater:reply:（自动更新，见 MacUpdate.swift）。
@MainActor
enum MacMenuBar {
    private static var bridge: NSObject?
    private static var timer: Timer?
    private static var lastKey = ""
    private static var coverURL: URL?
    private static var coverData: Data?

    /// 加载插件，只加载一次；检查更新可能比 start 早到
    static func load() -> NSObject? {
        if let bridge { return bridge }
        guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("YinDuoMacBridge.bundle"),
              let b = Bundle(url: url), b.load(),
              let cls = b.principalClass as? NSObject.Type else { return nil }
        bridge = cls.init()
        return bridge
    }

    static func start(_ player: SongPlayer) {
        guard timer == nil, let o = load() else { return }
        let h: @convention(block) (NSString) -> Void = { cmd in
            DispatchQueue.main.async {
                switch cmd as String {
                case "prev": player.previousSong()
                case "toggle": player.toggle()
                case "next": player.nextSong()
                default: break
                }
            }
        }
        o.perform(NSSelectorFromString("start:"), with: unsafeBitCast(h, to: AnyObject.self))
        YDWidgetControl.handler = { a in
            switch a {
            case .toggle: player.toggle()
            case .next: player.nextSong()
            case .previous: player.previousSong()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
            MainActor.assumeIsolated { push(player) }
        }
        push(player)
    }

    // MARK: 桌面小组件（MacWidget/）：歌 / 播放状态 / 封面变了才写共享文件并刷新，不逐秒刷

    private static var widgetKey = ""
    private static var widgetCover: Data?

    private static func pushWidget(_ p: SongPlayer) {
        let key = "\(p.title)|\(p.artist)|\(p.isPlaying)|\(coverData?.count ?? 0)|\(Int(p.duration))"
        guard key != widgetKey, let url = YDWidgetShared.stateURL else { return }
        widgetKey = key
        let el = p.currentTime, du = p.duration
        let s = YDWidgetShared.State(title: p.title, artist: p.artist, playing: p.isPlaying,
                                     startedAt: p.isPlaying ? Date().addingTimeInterval(-el) : nil,
                                     elapsed: el, duration: du, hasCover: coverData != nil)
        if coverData != widgetCover, let cu = YDWidgetShared.coverURL {
            widgetCover = coverData
            if let d = coverData, let img = UIImage(data: d),
               let small = img.preparingThumbnail(of: CGSize(width: 360, height: 360)),
               let j = small.jpegData(compressionQuality: 0.85) {
                try? j.write(to: cu, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: cu)
            }
        }
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: url, options: .atomic) }
        WidgetCenter.shared.reloadTimelines(ofKind: YDWidgetShared.kind)
    }

    private static func push(_ p: SongPlayer) {
        if p.cover != coverURL {
            coverURL = p.cover; coverData = nil
            if let u = p.cover {
                Task {
                    let d = try? await URLSession.shared.data(from: u).0
                    if coverURL == u { coverData = d; lastKey = ""; push(p) }
                }
            }
        }
        let t = p.currentTime
        let line = p.lines.last { $0.start <= t + 0.15 }?.text.trimmingCharacters(in: .whitespaces) ?? ""
        pushWidget(p)
        let key = "\(p.title)|\(p.artist)|\(p.isPlaying)|\(line)|\(coverData?.count ?? 0)"
        guard key != lastKey, let bridge else { return }
        lastKey = key
        var s: [String: Any] = ["title": p.title, "artist": p.artist, "playing": NSNumber(value: p.isPlaying), "line": line]
        if let coverData { s["cover"] = coverData }
        bridge.perform(NSSelectorFromString("update:"), with: s as NSDictionary)
    }
}
#endif
