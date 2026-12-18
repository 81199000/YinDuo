import SwiftUI
import UIKit

// 设置分类、分类导航、通知 / 关于页、反馈全屏表单（从 Cores/YinDuo/Aggregate/AggSettingsPage.swift 拆出，两核共用）。

/// 设置分类。nil（见 SettingsNav.category）= 整张表单全显示（sheet 版 PondPicker）。
enum SettingsCategory: String, CaseIterable, Identifiable {
    case play, downloads, storage, pond, lyrics, notices, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .play: "播放"
        case .downloads: "下载管理"
        case .storage: "储存空间"
        case .pond: "鱼池"
        case .lyrics: "歌词"
        case .notices: "通知"
        case .about: "关于\(YinDuoAbout.appName)"
        }
    }

    var icon: String {
        switch self {
        case .play: "play.fill"
        case .downloads: "arrow.down.to.line"
        case .storage: "internaldrive.fill"
        case .pond: "drop.fill"
        case .lyrics: "quote.bubble.fill"
        case .notices: "bell.fill"
        case .about: "info"
        }
    }

    var tint: Color {
        switch self {
        case .play: Color(red: 0.98, green: 0.36, blue: 0.42)
        case .downloads: Color(red: 0.22, green: 0.62, blue: 1.0)
        case .storage: Color(red: 0.55, green: 0.58, blue: 0.64)
        case .pond: Color(red: 0.12, green: 0.74, blue: 0.86)
        case .lyrics: Color(red: 0.62, green: 0.42, blue: 1.0)
        case .notices: Color(red: 1.0, green: 0.58, blue: 0.16)
        case .about: Color(red: 0.24, green: 0.78, blue: 0.48)
        }
    }

    var detail: String {
        switch self {
        case .play, .pond, .lyrics, .downloads, .storage, .notices, .about: ""
        }
    }
}

/// 设置 Tab 当前推进去的分类。MusicDock 的外观页读它决定标题和内容。
@MainActor
final class SettingsNav: ObservableObject {
    static let shared = SettingsNav()
    @Published var category: SettingsCategory? = SettingsNav.launchCategory
    /// 问题反馈 / 我的反馈 全屏表单
    @Published var feedback: FeedbackRoute?

    enum FeedbackRoute: String, Identifiable { case new, mine; var id: String { rawValue } }

    /// 调试直达：`YD_SETTINGS=play|downloads|storage|pond|lyrics|notices|about`、`YD_AGG=downloads` 启动即推进该分类；
    /// 旧开关 POND_SFX_PAGE=1 → 鱼池，YD_QUEUE=1 / YD_PALETTE=1 / POND_PICKER=1 → 播放。
    static let launchCategory: SettingsCategory? = {
        let env = ProcessInfo.processInfo.environment
        if let s = env["YD_SETTINGS"], let c = SettingsCategory(rawValue: s) { return c }
        if env["YD_AGG"] == "downloads" { return .downloads }
        if env["POND_SFX_PAGE"] == "1" { return .pond }
        if ["YD_QUEUE", "YD_PALETTE", "POND_PICKER"].contains(where: { env[$0] == "1" }) { return .play }
        return nil
    }()

    /// 启动就要推进设置页（MusicDock.paletteOnLaunch 用）。
    static var openOnLaunch: Bool { launchCategory != nil }
}

/// 设置里的彩色方块图标（iOS 设置那种）。
struct SettingsIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 30
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.72)], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
    }
}

/// App 图标（读 Info.plist 里的主图标文件，读不到用音符兜底）。
struct AppIconImage: View {
    var size: CGFloat = 58
    private static let image: UIImage? = {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String], let name = files.last else { return nil }
        return UIImage(named: name)
    }()
    var body: some View {
        Group {
            if let img = Self.image { Image(uiImage: img).resizable().scaledToFill() }
            else {
                ZStack {
                    Color(red: 0.06, green: 0.13, blue: 0.24)
                    Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.cyan)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 0.5))
    }
}

// MARK: - 通知页

struct SettingsNoticesPage: View {
    @ObservedObject private var notices = YinDuoNotices.shared
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if notices.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bell.slash").font(.system(size: 30)).foregroundStyle(.white.opacity(0.35))
                        Text(loading ? "正在获取…" : "暂时没有通知").foregroundStyle(.white.opacity(0.55))
                        Text("新功能、使用教程会在这里发，也可以关注我们的抖音").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 50)
                } else {
                    if notices.unread > 0 {
                        HStack {
                            Spacer()
                            Button("全部已读") { notices.markAllRead() }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan)
                        }
                    }
                    ForEach(notices.items) { n in card(n) }
                }
                if CoreSlots.showPersonalLinks { DouyinCard() }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
        .task { loading = true; await notices.refresh(); loading = false }
    }

    private func card(_ n: YinDuoNotice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !notices.isRead(n) { Circle().fill(Color.red).frame(width: 8, height: 8) }
                Text(n.title).font(.system(size: 16, weight: .bold))
                Spacer()
                if let d = n.date { Text(d).font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
            }
            Text(n.body).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            if let url = n.link {
                Button { notices.markRead(n); YinDuoAbout.open(url) } label: {
                    HStack(spacing: 6) {
                        Text(n.action ?? "去看看").font(.system(size: 14, weight: .semibold))
                        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.cyan)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { notices.markRead(n) }
    }
}

/// 我们的抖音：抖音色图标 + 名字 + 抖音号 + 一键打开。
struct DouyinCard: View {
    var body: some View {
        Button { YinDuoAbout.openDouyin() } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black)
                    Image(systemName: "music.note").font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(Color(red: 0.15, green: 0.95, blue: 0.93)).offset(x: -1.2, y: -1.2)
                    Image(systemName: "music.note").font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(Color(red: 1.0, green: 0.17, blue: 0.33)).offset(x: 1.2, y: 1.2).blendMode(.screen)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("抖音 · \(YinDuoAbout.douyinName)").font(.system(size: 16, weight: .bold))
                    Text("抖音号 \(YinDuoAbout.douyinID) · 教程和新功能都在这").font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("去关注").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color(red: 1.0, green: 0.17, blue: 0.33), in: Capsule())
            }
            .padding(14)
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous), interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.douyinCard")
    }
}

// MARK: - 关于页

struct SettingsAboutPage: View {
    @ObservedObject private var update = YinDuoUpdate.shared
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 8) {
                    AppIconImage(size: 84)
                    Text(YinDuoAbout.appName).font(.system(size: 24, weight: .bold))
                    Text("版本 \(YinDuoAbout.version)（\(YinDuoAbout.build)）").font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .padding(.top, 10)

                if CoreSlots.showPersonalLinks { updateCard }
                if CoreSlots.showPersonalLinks { DouyinCard() }

                VStack(spacing: 0) {
                    if CoreSlots.showPersonalLinks {
                        info("抖音号", YinDuoAbout.douyinID, copy: true)
                        Divider().overlay(.white.opacity(0.08)).padding(.leading, 16)
                    }
                    info("支持平台", CoreSlots.supportedPlatforms)
                    Divider().overlay(.white.opacity(0.08)).padding(.leading, 16)
                    info("账号凭证", "只存在本机，不上传")
                    Divider().overlay(.white.opacity(0.08)).padding(.leading, 16)
                    if CoreSlots.showPersonalLinks {
                        link("源码", "github.com/81199000/YinDuo", YinDuoAbout.sourceURL, id: "about.source")
                        Divider().overlay(.white.opacity(0.08)).padding(.leading, 16)
                    }
                    Button {
                        SettingsNav.shared.category = nil
                        OpsTourReplay.request()
                    } label: {
                        HStack {
                            Text("重看操作介绍").font(.system(size: 15))
                            Spacer()
                            Image(systemName: "hand.point.up.left").foregroundStyle(.cyan)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 13).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("about.tour")
                }
                .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))

                if CoreSlots.showPersonalLinks { otherApps }

                Text(CoreSlots.aboutDisclaimer)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)).multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .task { if CoreSlots.showPersonalLinks, update.checkedAt == nil { await update.check() } }
    }

    private var updateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SettingsIcon(symbol: "arrow.triangle.2.circlepath", tint: Color(red: 0.24, green: 0.78, blue: 0.48))
                VStack(alignment: .leading, spacing: 2) {
                    Text("版本更新").font(.system(size: 15.5, weight: .semibold))
                    Text(statusText).font(.system(size: 12)).foregroundStyle(update.hasUpdate ? Color.cyan : .white.opacity(0.5))
                }
                Spacer()
                Button {
                    Task { await update.check() }
                } label: {
                    Group {
                        if update.checking { ProgressView().controlSize(.small).tint(.white) }
                        else { Text("检查更新").font(.system(size: 13, weight: .semibold)) }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("about.checkUpdate")
            }
            if update.hasUpdate, let r = update.latest {
                if !r.notes.isEmpty {
                    Text(r.notes).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
                }
                Text("新版安装教程在我们抖音里，装新版不会丢登录和设置。")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                Button { YinDuoAbout.openDouyin() } label: {
                    Text("去抖音看怎么更新").font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).frame(height: 42)
                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(15)
        .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// 我们的其他 App：每行图标 + 名字 + 一句话，点开对应 GitHub；底下一行去官网全部下载。
    private var otherApps: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("我们的其他 App").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
            VStack(spacing: 0) {
                ForEach(YinDuoAbout.otherApps) { app in
                    Button { UIApplication.shared.open(app.url) } label: {
                        HStack(spacing: 14) {
                            Image(app.icon).resizable().scaledToFill()
                                .frame(width: 30, height: 30)
                                .clipShape(RoundedRectangle(cornerRadius: 30 * 0.27, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).font(.system(size: 15.5, weight: .semibold))
                                Text(app.blurb).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.3))
                        }
                        .padding(.horizontal, 15).frame(minHeight: 60)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("about.app.\(app.id)")
                    Divider().overlay(.white.opacity(0.08)).padding(.leading, 60)
                }
                link("全部下载", "oneduo.app", YinDuoAbout.siteURL, id: "about.site")
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func link(_ k: String, _ v: String, _ url: URL, id: String) -> some View {
        Button { UIApplication.shared.open(url) } label: {
            HStack {
                Text(k).font(.system(size: 15))
                Spacer()
                Text(v).font(.system(size: 14)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Image(systemName: "arrow.up.right").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 16).frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var statusText: String {
        if update.checking { return "正在检查…" }
        if update.hasUpdate, let v = update.latest?.version { return "发现新版 \(v)" }
        if update.failed { return "暂时查不到，稍后再试" }
        if update.checkedAt != nil { return "已是最新版本" }
        return "启动时自动检查"
    }

    private func info(_ k: String, _ v: String, copy: Bool = false) -> some View {
        HStack {
            Text(k).font(.system(size: 15))
            Spacer()
            Text(copy && copied ? "已复制" : v).font(.system(size: 14)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            if copy { Image(systemName: "doc.on.doc").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
        }
        .padding(.horizontal, 16).frame(height: 48)
        .contentShape(Rectangle())
        .onTapGesture {
            guard copy else { return }
            UIPasteboard.general.string = v
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        }
    }
}

// MARK: - 反馈全屏表单挂点

/// 挂在根视图上：设置里点「问题反馈 / 我的反馈」弹全屏表单。
struct SettingsFeedbackHost: ViewModifier {
    @ObservedObject private var nav = SettingsNav.shared

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $nav.feedback) { route in
                NavigationStack {
                    Group {
                        switch route {
                        case .new: FCFeedbackScreen()
                        case .mine: FCMyFeedbackScreen()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭") { nav.feedback = nil }
                        }
                        if route == .mine {   // 设置里只有一行「反馈」：有记录先看记录，右上角写新的
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("新反馈") { nav.feedback = .new }
                            }
                        }
                    }
                }
                .tint(.cyan)
                .preferredColorScheme(.dark)
            }
            .task {
                let env = ProcessInfo.processInfo.environment["YD_FEEDBACK"]
                if env == "new" { nav.feedback = .new } else if env == "mine" { nav.feedback = .mine }
            }
    }
}

/// PondPickerForm 里每一节挂这个：当前分类不是它就整节不出（nil = 全显示）。
struct SettingsSectionFilter: ViewModifier {
    let category: SettingsCategory
    let shown: SettingsCategory?
    func body(content: Content) -> some View {
        if shown == nil || shown == category { content }
    }
}

extension View {
    func settingsCategory(_ c: SettingsCategory, shown: SettingsCategory?) -> some View {
        modifier(SettingsSectionFilter(category: c, shown: shown))
    }
}
