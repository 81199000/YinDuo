#if targetEnvironment(macCatalyst)
import SwiftUI

/// Mac 版自动更新的界面和状态；下载、校验、替换在插件里（MacBridge/YDMacUpdater.swift）。
@MainActor
final class MacUpdate: ObservableObject {
    static let shared = MacUpdate()

    enum Stage: Equatable {
        case idle, verifying, ready, installing
        case downloading(Double)
        case failed(String)
        case unsupported(String)   // 只能去 GitHub 手动更新
    }

    @Published private(set) var stage = Stage.idle
    /// 下好后弹一次的提示
    @Published var popup: YinDuoRelease?
    private static let promptedKey = "macUpdatePrompted"

    /// 有新版就下载；auto = 启动 / 定时检查触发，不用热点流量
    func prepare(_ r: YinDuoRelease, auto: Bool) {
        guard let p = r.package else { stage = .unsupported(""); return }
        if let m = p.minOS, !Self.systemOK(m) { stage = .unsupported("新版需要 macOS \(m) 以上"); return }
        send(["cmd": "prepare", "version": r.version, "url": p.url, "size": NSNumber(value: p.size), "sha256": p.sha256,
              "auto": NSNumber(value: auto)], release: r)
    }

    func install() {
        stage = .installing
        send(["cmd": "install"], release: nil)
    }

    private func send(_ req: [String: Any], release: YinDuoRelease?) {
        guard let b = MacMenuBar.load() else { stage = .unsupported(""); return }
        let h: @convention(block) (NSDictionary) -> Void = { d in
            MainActor.assumeIsolated { MacUpdate.shared.apply(d, release) }
        }
        b.perform(NSSelectorFromString("updater:reply:"), with: req as NSDictionary, with: unsafeBitCast(h, to: AnyObject.self))
    }

    private func apply(_ d: NSDictionary, _ r: YinDuoRelease?) {
        let msg = d["msg"] as? String ?? ""
        switch d["stage"] as? String {
        case "download": stage = .downloading((d["p"] as? NSNumber)?.doubleValue ?? 0); return
        case "verify": stage = .verifying
        case "error": stage = .failed(msg)
        case "unsupported": stage = .unsupported(msg)
        case "ready":
            stage = .ready
            if let r, YinDuoNotices.shared.popup == nil, UserDefaults.standard.string(forKey: Self.promptedKey) != r.version {
                UserDefaults.standard.set(r.version, forKey: Self.promptedKey)
                popup = r
            }
        default: return
        }
        AppLog.write("update \(d["stage"] ?? "") \(r?.version ?? "") \(msg)")
    }

    private static func systemOK(_ min: String) -> Bool {
        let n = min.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: n[0], minorVersion: n[1], patchVersion: n[2]))
    }
}

/// 关于页「版本更新」卡片里的进度和按钮。
struct MacUpdateAction: View {
    let release: YinDuoRelease
    @ObservedObject private var mac = MacUpdate.shared

    var body: some View {
        switch mac.stage {
        case .downloading(let p):
            ProgressView(value: p) { note("正在下载新版 \(Int(p * 100))%") }.tint(.cyan)
        case .verifying:
            note("正在校验…")
        case .installing:
            note("正在更新，马上重新打开…")
        case .ready:
            note("已经下好，重启音多就能用上。正在放的歌会停一下。")
            button("重启更新", id: "about.restartUpdate") { mac.install() }
        case .failed(let m):
            note(m)
            button("重试", id: "about.retryUpdate") { mac.prepare(release, auto: false) }
            Button("去 GitHub 下载") { site() }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(.cyan)
        case .idle, .unsupported:
            if case .unsupported(let m) = mac.stage, !m.isEmpty { note(m) }
            button("去 GitHub 下载新版", id: "about.siteUpdate") { site() }
        }
    }

    private func site() { YinDuoAbout.open(release.page ?? YinDuoAbout.macReleaseURL) }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)) }
    private func button(_ t: String, id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(t).font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                .frame(maxWidth: .infinity).frame(height: 42)
                .background(Color.cyan, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// 新版下好后弹一次；点「以后再说」就不再弹，菜单栏和关于页随时能更新。
struct MacUpdateHost: ViewModifier {
    @ObservedObject private var mac = MacUpdate.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $mac.popup) { r in
                VStack(alignment: .leading, spacing: 14) {
                    Text("音多 \(r.version) 已经下好").font(.system(size: 22, weight: .bold))
                    ScrollView { Text(r.notes).font(.system(size: 15)).foregroundStyle(.white.opacity(0.8)).frame(maxWidth: .infinity, alignment: .leading) }
                    Text("登录和设置都会保留，正在放的歌会停一下。").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    HStack(spacing: 12) {
                        Button { mac.popup = nil } label: { label("以后再说").background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                            .accessibilityIdentifier("macUpdate.later")
                        Button { mac.popup = nil; mac.install() } label: { label("重启更新").foregroundStyle(.black).background(Color.cyan, in: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                            .accessibilityIdentifier("macUpdate.restart")
                    }
                    .buttonStyle(.plain)
                }
                .padding(22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(red: 0.05, green: 0.08, blue: 0.13).ignoresSafeArea())
                .preferredColorScheme(.dark)
                .presentationDetents([.medium])
            }
            .task {
                // 关窗后还在后台放歌的，几天不回前台也能查到新版
                while (try? await Task.sleep(for: .seconds(6 * 3600))) != nil { await YinDuoUpdate.shared.check() }
            }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 15, weight: .bold)).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle())
    }
}
#endif
