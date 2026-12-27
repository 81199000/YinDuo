import SwiftUI
import UIKit

// 关于页各分组（「我们的其他 App」等）从官网拉：https://oneduo.app/about/about.json，和抖多 / 果多同一份。
// 官网改了，下次打开关于页就是新的，不用发版。拉不到用上次存的，再没有用内置的。

struct YinDuoAboutContent: Codable, Equatable {
    var sections: [Group]

    struct Group: Codable, Equatable, Identifiable {
        var id: String
        var title: String?
        var footer: String?
        var only: [String]?
        var hide: [String]?
        var items: [Item]
    }

    struct Item: Codable, Equatable, Identifiable {
        var id: String
        var kind: String          // app / link / douyin，不认识的不显示
        var title: String
        var subtitle: String?
        var icon: String?
        var url: String?
        var only: [String]?
        var hide: [String]?
        var uid: String?          // 抖音卡：拉起抖音 App
        var sec_uid: String?      // 抖音卡：网页版

        var link: URL? { url.flatMap(URL.init(string:)) }
        var usable: Bool {
            switch kind {
            case "douyin": !(uid ?? "").isEmpty || !(sec_uid ?? "").isEmpty
            case "app", "link": link?.scheme == "https"
            default: false
            }
        }
    }

    static let base = URL(string: "https://oneduo.app/about/")!

    static func iconURL(_ name: String?) -> URL? {
        guard let name, !name.isEmpty else { return nil }
        return name.hasPrefix("https://") ? URL(string: name) : URL(string: name, relativeTo: base)?.absoluteURL
    }

    /// 该给这个 App 看的分组：去掉自己那行、按 only / hide 过滤、去掉用不了的行和空组。
    func groups(for app: String) -> [Group] {
        func shows(_ only: [String]?, _ hide: [String]?) -> Bool {
            (only ?? []).isEmpty || only!.contains(app) ? !(hide ?? []).contains(app) : false
        }
        return sections.compactMap { g in
            guard shows(g.only, g.hide) else { return nil }
            var g = g
            g.items = g.items.filter { $0.id != app && shows($0.only, $0.hide) && $0.usable }
            return g.items.isEmpty ? nil : g
        }
    }

    static func parse(_ data: Data) -> YinDuoAboutContent? {
        guard let c = try? JSONDecoder().decode(YinDuoAboutContent.self, from: data), !c.sections.isEmpty else { return nil }
        return c
    }

    static let builtin = YinDuoAboutContent(sections: [Group(id: "family", title: "我们的其他 App", items: [
        Item(id: "douduo", kind: "app", title: "抖多 DouDuo", subtitle: "第三方抖音客户端", icon: "douduo.png", url: "https://github.com/81199000/DouDuo"),
        Item(id: "guoduo", kind: "app", title: "果多 GuoDuo", subtitle: "红果短剧客户端", icon: "guoduo.png", url: "https://github.com/81199000/GuoDuo"),
        Item(id: "guoduo-tv", kind: "app", title: "果多 TV", subtitle: "安卓电视版", icon: "guoduo.png", url: "https://github.com/81199000/GuoDuo-TV"),
        Item(id: "oneduo", kind: "app", title: "一键签 OneDuo", subtitle: "电脑一键签名装机", icon: "oneduo.png", url: "https://github.com/81199000/OneDuo"),
        Item(id: "download", kind: "link", title: "全部下载", subtitle: "oneduo.app", icon: "oneduo.png", url: "https://oneduo.app"),
    ])])
}

// MARK: - 拉取与缓存

@MainActor
final class YinDuoAboutStore: ObservableObject {
    static let shared = YinDuoAboutStore()
    @Published private(set) var content: YinDuoAboutContent
    private static let cacheKey = "yinduoAboutContent", fetchedKey = "yinduoAboutFetchedAt"

    private init() {
        content = UserDefaults.standard.data(forKey: Self.cacheKey).flatMap(YinDuoAboutContent.parse) ?? .builtin
    }

    /// 打开关于页时调；5 分钟内拉过就不重复拉。
    func refresh() async {
        let d = UserDefaults.standard, age = Date().timeIntervalSince1970 - d.double(forKey: Self.fetchedKey)
        guard !(0..<300).contains(age) else { return }
        // 官网那份写坏了或删空了就不覆盖
        guard let data = await YinDuoRemote.get(YinDuoAboutContent.base.appendingPathComponent("about.json")),
              let c = YinDuoAboutContent.parse(data) else { return }
        AppLog.write("about 官网分组 \(c.sections.map(\.id))")
        d.set(Date().timeIntervalSince1970, forKey: Self.fetchedKey)
        d.set(data, forKey: Self.cacheKey)
        if c != content { content = c }
    }
}

// MARK: - 界面

struct YinDuoAboutSections: View {
    @ObservedObject private var store = YinDuoAboutStore.shared

    var body: some View {
        VStack(spacing: 16) {
            ForEach(store.content.groups(for: YinDuoRemote.noticeApp)) { group($0) }
        }
        .task { await store.refresh() }
    }

    private func group(_ g: YinDuoAboutContent.Group) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let t = g.title, !t.isEmpty {
                Text(t).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
            }
            VStack(spacing: 0) {
                ForEach(g.items) { i in
                    if i.id != g.items.first?.id { Divider().overlay(.white.opacity(0.08)).padding(.leading, 60) }
                    row(i)
                }
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
            if let f = g.footer, !f.isEmpty {
                Text(f).font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)).padding(.horizontal, 6)
            }
        }
    }

    private func row(_ i: YinDuoAboutContent.Item) -> some View {
        Button { open(i) } label: {
            HStack(spacing: 14) {
                icon(i.icon).frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 30 * 0.27, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.title).font(.system(size: 15.5, weight: .semibold))
                    if let s = i.subtitle, !s.isEmpty {
                        Text(s).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.3))
            }
            .padding(.horizontal, 15).frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("about.app.\(i.id)")
    }

    /// 自带图标的几个 App 用包里的（没网也有图），其余从官网取。
    @ViewBuilder private func icon(_ name: String?) -> some View {
        let local = "OtherApp-" + (name ?? "").replacingOccurrences(of: ".png", with: "")
        if UIImage(named: local) != nil {
            Image(local).resizable().scaledToFill()
        } else {
            AsyncImage(url: YinDuoAboutContent.iconURL(name)) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.12) }
        }
    }

    private func open(_ i: YinDuoAboutContent.Item) {
        guard i.kind == "douyin" else { if let u = i.link { UIApplication.shared.open(u) }; return }
        let web = (i.sec_uid ?? "").isEmpty ? nil : URL(string: "https://www.douyin.com/user/\(i.sec_uid!)")
        guard let uid = i.uid, !uid.isEmpty, let app = URL(string: "snssdk1128://user/profile/\(uid)") else {
            if let web { UIApplication.shared.open(web) }
            return
        }
        UIApplication.shared.open(app, options: [:]) { ok in if !ok, let web { UIApplication.shared.open(web) } }
    }
}
