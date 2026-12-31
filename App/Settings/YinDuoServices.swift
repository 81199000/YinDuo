import SwiftUI
import UIKit

// 音多自家服务：版本更新 / 用户数统计 / 通知。关于页的分组内容在 YinDuoAboutContent.swift。
// 统计不接任何 SDK：启动时用 UA「YinDuo-iOS/<版本>」读一次 dl.oneduo.app 上的软件源，
// 后端 oneduo_usage.py 按这个路径 + UA 数每天的独立设备（同抖多、果多一套）。
// 通知：跟抖多 / 果多 / 一键签共用 oneduo/notices.json（发布用 oneduo-release/notice.py，apps / versions 按 App 过滤）；
// 新通知进 App 弹一次，设置里有通知列表和红点。

// MARK: - 远端配置

enum YinDuoRemote {
    #if targetEnvironment(macCatalyst)
    /// Mac 版单独发版，清单和安装包都挂在 GitHub 固定的 mac 发行页（附件直链，不占接口次数）；
    /// 不读 releases/latest，那是 iPhone 版的。2.3 读 dl.oneduo.app，发版脚本两边都写。
    /// YD_UPDATE_SOURCE 只用于本机测试更新流程；换了来源，安装包照样要过签名校验。
    static let sourceURL = ProcessInfo.processInfo.environment["YD_UPDATE_SOURCE"].flatMap(URL.init(string:))
        ?? URL(string: "https://github.com/81199000/YinDuo/releases/download/mac/latest.json")!
    #else
    static let sourceURL = URL(string: "https://dl.oneduo.app/yinduo/yinduo.json")!
    #endif
    static let noticeURL = URL(string: "https://dl.oneduo.app/oneduo/notices.json")!
    /// 在统一通知里的 App 名
    static let noticeApp = "yinduo"
    #if targetEnvironment(macCatalyst)
    static var userAgent: String { "YinDuo-Mac/\(YinDuoAbout.version)" }
    #else
    static var userAgent: String { "YinDuo-iOS/\(YinDuoAbout.version)" }
    #endif

    static func get(_ url: URL) async -> Data? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.httpShouldSetCookies = false
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession(configuration: cfg).data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

// MARK: - 关于

enum YinDuoAbout {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    /// 显示名：音多 / 池音（各 target 的 Info.plist）。
    static var appName: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "音多" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0" }

    /// 开源仓库（关于页「源码」）和官网。
    static let sourceURL = URL(string: "https://github.com/81199000/YinDuo")!
    static let siteURL = URL(string: "https://oneduo.app")!
    /// Mac 版下载页
    static let macReleaseURL = URL(string: "https://github.com/81199000/YinDuo/releases/tag/mac")!

    /// 通知 / 关于里的链接：抖音链接拉不起就开官网，其它直接打开。
    @MainActor static func open(_ url: URL) {
        let host = url.host ?? ""
        if url.scheme == "snssdk1128" || host.hasSuffix("douyin.com") || host.hasSuffix("iesdouyin.com") {
            UIApplication.shared.open(url, options: [:]) { ok in
                if !ok { UIApplication.shared.open(siteURL) }
            }
        } else {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - 版本更新

struct YinDuoRelease: Equatable, Identifiable {
    let version: String
    let date: String
    let notes: String
    let page: URL?
    /// Mac 版自动更新用的安装包；清单里没写 sha256 就是 nil。
    var package: YinDuoPackage?
    var id: String { version }
}

struct YinDuoPackage: Equatable {
    let url: String
    let size: Int64
    let sha256: String
    let minOS: String?
}

@MainActor
final class YinDuoUpdate: ObservableObject {
    static let shared = YinDuoUpdate()
    @Published private(set) var latest: YinDuoRelease?
    @Published private(set) var checking = false
    @Published private(set) var checkedAt: Date?
    @Published private(set) var failed = false

    var hasUpdate: Bool { latest.map { Self.newer($0.version, than: YinDuoAbout.version) } ?? false }

    /// 启动时调一次（顺带完成当天的用户数统计）；关于页「检查更新」再手动调。
    func check(auto: Bool = true) async {
        guard !checking else { return }
        checking = true; failed = false
        defer { checking = false; checkedAt = Date() }
        guard let data = await YinDuoRemote.get(YinDuoRemote.sourceURL) else { failed = true; return }
        latest = Self.parse(data)
        AppLog.write("update 软件源 \(latest?.version ?? "无") 本机 \(YinDuoAbout.version)")
        #if targetEnvironment(macCatalyst)
        if hasUpdate, let latest { MacUpdate.shared.prepare(latest, auto: auto) }
        #endif
    }

    /// 软件源 JSON（全能签格式）：apps[0].version / versionDate / versionDescription / downloadURL。
    nonisolated static func parse(_ data: Data) -> YinDuoRelease? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = (obj["apps"] as? [[String: Any]])?.first,
              let ver = app["version"] as? String, ver.first?.isNumber == true else { return nil }
        let page = (app["pageURL"] as? String ?? obj["website"] as? String).flatMap(URL.init(string:))
        var pkg: YinDuoPackage?
        if let u = app["downloadURL"] as? String, let n = app["size"] as? NSNumber, let h = app["sha256"] as? String {
            pkg = YinDuoPackage(url: u, size: n.int64Value, sha256: h, minOS: obj["minOS"] as? String)
        }
        return YinDuoRelease(version: ver, date: app["versionDate"] as? String ?? "",
                             notes: app["versionDescription"] as? String ?? "", page: page, package: pkg)
    }

    /// 1.2.10 > 1.2.9：按段比数字。
    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

// MARK: - 通知

struct YinDuoNotice: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let body: String
    var date: String?
    /// 点按钮去哪：抖音视频 / 主页链接、网页；空 = 只看文字。
    var url: String?
    /// 按钮文字，默认「去看看」。
    var action: String?
    /// 进 App 弹一次（默认是）；false 只进列表、亮红点。
    var popup: Bool?
    /// 只发给哪些 App（douduo / guoduo / oneduo / yinduo）；空 = 全部。
    var apps: [String]?
    /// 按 App 限版本：{"yinduo": "<0.11.0"}；没写 = 全部版本。
    var versions: [String: String]?

    var link: URL? { url.flatMap(URL.init(string:)) }
}

@MainActor
final class YinDuoNotices: ObservableObject {
    static let shared = YinDuoNotices()
    @Published private(set) var items: [YinDuoNotice] = []
    @Published var popup: YinDuoNotice?
    @AppStorage("yinduoNoticeRead") private var readRaw = ""
    @AppStorage("yinduoNoticeShown") private var shownRaw = ""
    @AppStorage("yinduoNoticeCache") private var cacheRaw = ""

    private var read: Set<String> { Set(readRaw.split(separator: ",").map(String.init)) }
    var unread: Int { items.filter { !read.contains($0.id) }.count }
    func isRead(_ n: YinDuoNotice) -> Bool { read.contains(n.id) }

    init() {
        if let d = cacheRaw.data(using: .utf8), let list = try? JSONDecoder().decode([YinDuoNotice].self, from: d) { items = list }
    }

    func markRead(_ n: YinDuoNotice) {
        guard !read.contains(n.id) else { return }
        readRaw = (Array(read) + [n.id]).suffix(200).joined(separator: ",")
    }
    func markAllRead() { readRaw = (Array(read) + items.map(\.id)).suffix(200).joined(separator: ",") }

    func refresh() async {
        guard let data = await YinDuoRemote.get(YinDuoRemote.noticeURL) else { return }
        apply(Self.parse(data))
    }

    private func apply(_ list: [YinDuoNotice]) {
        items = list.filter { Self.applies($0, app: YinDuoRemote.noticeApp, version: YinDuoAbout.version) }
        if let d = try? JSONEncoder().encode(items) { cacheRaw = String(decoding: d, as: UTF8.self) }
        let shown = Set(shownRaw.split(separator: ",").map(String.init))
        if popup == nil, let n = items.first(where: { $0.popup != false && !shown.contains($0.id) && !read.contains($0.id) }) {
            shownRaw = (Array(shown) + [n.id]).suffix(200).joined(separator: ",")
            popup = n
            AppLog.write("notice 弹出 \(n.id)")
        }
    }

    /// notices.json：{"notices":[{id,title,body,date,url,action,popup,apps,versions}]}，新的在前。单条解析不了就跳过。
    nonisolated static func parse(_ data: Data) -> [YinDuoNotice] {
        struct Loose: Decodable { let item: YinDuoNotice?; init(from d: Decoder) throws { item = try? YinDuoNotice(from: d) } }
        struct Box: Decodable { let notices: [Loose] }
        return (try? JSONDecoder().decode(Box.self, from: data))?.notices.compactMap(\.item) ?? []
    }

    nonisolated static func applies(_ n: YinDuoNotice, app: String, version: String) -> Bool {
        if let apps = n.apps, !apps.isEmpty, !apps.contains(app) { return false }
        return matches(n.versions?[app], version)
    }

    /// 版本条件："<0.11.0" / "<=…" / ">=…" / ">…" / "=…"，多个用空格隔开（同时满足）。
    nonisolated static func matches(_ rule: String?, _ version: String) -> Bool {
        guard let rule, !rule.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        for part in rule.split(separator: " ") {
            let s = String(part)
            let ops = ["<=", ">=", "<", ">", "="]
            guard let op = ops.first(where: { s.hasPrefix($0) }) else { continue }
            let v = String(s.dropFirst(op.count))
            let gt = YinDuoUpdate.newer(version, than: v), lt = YinDuoUpdate.newer(v, than: version), eq = !gt && !lt
            let ok: Bool = switch op {
            case "<=": lt || eq
            case ">=": gt || eq
            case "<": lt
            case ">": gt
            default: eq
            }
            if !ok { return false }
        }
        return true
    }
}

// MARK: - 启动挂点

/// 挂在根视图上：启动 / 回前台查更新（兼统计）、拉通知，新通知弹一张卡片。
struct YinDuoServicesHost: ViewModifier {
    @ObservedObject private var notices = YinDuoNotices.shared
    @Environment(\.scenePhase) private var phase
    @State private var lastRun = Date.distantPast

    func body(content: Content) -> some View {
        content
            .task {
                Self.migrate()
                AppLog.launch()
                await run()
                await FCFeedbackStore.shared.refresh()
            }
            .onChange(of: phase) { _, p in
                if p == .active, Date().timeIntervalSince(lastRun) > 30 * 60 { Task { await run() } }
            }
            .sheet(item: $notices.popup) { n in
                NoticePopup(notice: n) { notices.popup = nil }
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
    }

    private func run() async {
        lastRun = Date()
        // 调试 / 截图启动不去打扰（除非显式要假数据）
        let env = ProcessInfo.processInfo.environment
        let debug = env.keys.contains { $0.hasPrefix("POND_") || $0 == "YD_PANEL" }
        if debug { return }
        await YinDuoUpdate.shared.check()
        await YinDuoNotices.shared.refresh()
    }

    /// 一次性迁移：入水声改为默认关，老用户存过的「开」也关掉一次（之后用户自己打开就不再动）。
    static func migrate() {
        let d = UserDefaults.standard
        if !d.bool(forKey: "migrate.impactOff.v1") {
            d.set(false, forKey: PondSFX.impactKey)
            d.set(true, forKey: "migrate.impactOff.v1")
        }
        // 极简设置：歌词只留顶部 / 卡拉OK / 不显示，选过已隐藏模式的迁到顶部歌词（一次）
        if !d.bool(forKey: "migrate.simpleLyricMode.v1") {
            if let raw = d.string(forKey: "lyricMode2"), let m = LyricMode(rawValue: raw), !LyricMode.simple.contains(m) {
                d.set(LyricMode.lid.rawValue, forKey: "lyricMode2")
            }
            d.set(true, forKey: "migrate.simpleLyricMode.v1")
        }
        // 秒开缓存不再给开关：一律开
        d.set(true, forKey: "warmCache")   // = WarmCache.enabledKey（音多核心），键名不变
        // 听歌模式染色已下线：清掉旧键
        d.removeObject(forKey: "listeningModeTint")
        d.removeObject(forKey: "listeningModeTintStrength")
    }
}

/// 新通知弹窗。
struct NoticePopup: View {
    let notice: YinDuoNotice
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SettingsIcon(symbol: "bell.badge.fill", tint: .orange)
                Text("音多通知").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                if let d = notice.date { Text(d).font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
            }
            Text(notice.title).font(.system(size: 22, weight: .bold))
            ScrollView { Text(notice.body).font(.system(size: 15)).foregroundStyle(.white.opacity(0.8)).frame(maxWidth: .infinity, alignment: .leading) }
            HStack(spacing: 12) {
                Button("知道了") { YinDuoNotices.shared.markRead(notice); close() }
                    .buttonStyle(.plain).font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if let url = notice.link {
                    Button(notice.action ?? "去看看") { YinDuoNotices.shared.markRead(notice); close(); YinDuoAbout.open(url) }
                        .buttonStyle(.plain).font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.05, green: 0.08, blue: 0.13).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
