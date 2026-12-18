import CodaCore
import SwiftUI
import UniformTypeIdentifiers

/// 给系统「存储到」面板用的 JSON 文件
struct TasteJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(url: URL) { data = (try? Data(contentsOf: url)) ?? Data() }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

// 我的页「导出歌单给池音」：先列出能导的东西让用户勾选（我的喜欢 / 歌单 / 收藏专辑，
// 融合推荐、各平台推荐、雷达、排行榜），勾完才去拉歌，生成一个只含歌名 + 歌手 + 专辑的 JSON 文件。
// 不含任何登录凭据。池音那边读同一份文件，再勾选要导的。

/// 可勾选的一项。取歌是延后的闭包：不勾就不请求，列表几百项也不会一进页面就发几百个请求。
struct TasteExportItem: Identifiable {
    let id: String
    let group: String
    let platform: String
    let name: String
    /// 已知歌数（0 = 点开才知道）
    let count: Int
    let fetch: @MainActor () async throws -> [YDSong]
}

@MainActor
final class AggTasteExporter: ObservableObject {
    enum Phase: Equatable { case idle, scanning, choosing, working(String, Int, Int), ready(Int, Int), saved(Int, Int, String), failed(String) }
    @Published var phase: Phase = .idle
    @Published var items: [TasteExportItem] = []
    @Published var picked: Set<String> = []
    @Published var file: URL?
    private var task: Task<Void, Never>?

    /// 扫描能导出的东西：只列名字和数量，不拉歌
    func scan() async {
        phase = .scanning
        let core = YDAggCore.shared, mine = YDAggMine.shared, today = YDAggToday.shared, explore = YDAggExplore.shared
        await mine.refresh()
        async let a: Void = today.load(force: false)
        async let b: Void = explore.loadCharts()
        async let c: Void = explore.loadHot()
        _ = await (a, b, c)

        var out: [TasteExportItem] = []
        func add(_ id: String, _ group: String, _ platform: String, _ name: String, _ count: Int,
                 _ fetch: @escaping @MainActor () async throws -> [YDSong]) {
            if !out.contains(where: { $0.id == id }) {
                out.append(TasteExportItem(id: id, group: group, platform: platform, name: name, count: count, fetch: fetch))
            }
        }

        // 我的：喜欢 / 自建歌单 / 收藏的歌单 / 收藏专辑
        for sec in mine.sections {
            let pn = core.name(sec.platform)
            if let liked = sec.liked {
                add("liked:\(liked.id)", "我的喜欢", sec.platform, "\(pn) · 我喜欢的音乐", sec.likedCount) { try await mine.songs(liked) }
            }
            for l in sec.created {
                add("created:\(l.id)", "我的歌单", sec.platform, "\(pn) · \(l.name)", l.trackCount) { try await mine.songs(l) }
            }
            for l in sec.collected {
                add("collected:\(l.id)", "我的歌单", sec.platform, "\(pn) · \(l.name)（收藏）", l.trackCount) { try await mine.songs(l) }
            }
        }
        for l in mine.albums {
            add("album:\(l.id)", "收藏专辑", l.platform, "\(l.name) - \(l.subtitle)", l.trackCount) { try await mine.songs(l) }
        }
        // 融合推荐：融合日推、热歌合榜
        if !today.mergedDaily.isEmpty {
            let s = today.mergedDaily
            add("fusion:daily", "融合推荐", "", "融合日推（各家每日推荐合并）", s.count) { s }
        }
        if !explore.hot.isEmpty {
            let s = explore.hot.map(\.song)
            add("fusion:hot", "融合推荐", "", "热歌合榜（各家热歌榜去重）", s.count) { s }
        }
        // 各平台推荐：每家日推、私人雷达、货架里的歌曲和歌单
        for b in today.blocks {
            let pn = core.name(b.platform)
            if !b.daily.isEmpty {
                let s = b.daily
                add("daily:\(b.platform)", "各平台推荐", b.platform, "\(pn) · \(b.dailyTitle)", s.count) { s }
            }
            for l in b.radars {
                add("radar:\(l.id)", "各平台推荐", b.platform, "\(pn) · \(l.name)", 0) { try await today.songs(of: l) }
            }
            for sh in b.shelves {
                if !sh.songs.isEmpty {
                    let s = sh.songs
                    add("shelf:\(b.platform):\(sh.id)", "各平台推荐", b.platform, "\(pn) · \(sh.title)", s.count) { s }
                }
                for l in sh.lists {
                    add("pl:\(l.id)", "各平台推荐", b.platform, "\(pn) · \(l.name)", 0) { try await today.songs(of: l) }
                }
            }
        }
        // 排行榜：各家官方榜
        for (p, cs) in explore.charts.sorted(by: { $0.key < $1.key }) {
            for ch in cs {
                add("chart:\(ch.id)", "排行榜", p, "\(core.name(p)) · \(ch.name)", 0) { try await today.songs(of: ch.list) }
            }
        }
        items = out
        picked = []
        phase = out.isEmpty ? .failed("没读到可导的内容：先登录至少一个平台") : .choosing
    }

    func run() {
        let chosen = items.filter { picked.contains($0.id) }
        guard !chosen.isEmpty else { return }
        task?.cancel()
        task = Task {
            var lists: [TasteList] = []
            var total = 0
            for (i, it) in chosen.enumerated() {
                if Task.isCancelled { return }
                phase = .working(it.name, i, chosen.count)
                guard let songs = try? await it.fetch(), !songs.isEmpty else { continue }
                let rows = songs.map { TasteSong(title: $0.title, artist: $0.artist, album: $0.album) }
                lists.append(TasteList(id: it.id, name: it.name, songs: rows, group: it.group, platform: it.platform))
                total += rows.count
            }
            if Task.isCancelled { return }
            guard !lists.isEmpty else { phase = .failed("勾的这些都没取到歌，可能是平台暂时没响应，稍后再试"); return }
            do { file = try TasteSync.export(lists, writer: "音多", source: Self.sourceLabel(chosen)); phase = .ready(lists.count, total) }
            catch { phase = .failed(error.localizedDescription) }
        }
    }

    func cancel() { task?.cancel(); if case .working = phase { phase = .choosing } }

    /// 文件名里的来源：只选了一家就用这家的名字（汽水音乐 / 网易云…），融合类叫「融合」，两家用「+」连，更多写「某某等N家」
    static func sourceLabel(_ items: [TasteExportItem]) -> String {
        var names: [String] = []
        for it in items {
            let n = it.platform.isEmpty ? "融合" : YDAggCore.shared.name(it.platform)
            if !names.contains(n) { names.append(n) }
        }
        switch names.count {
        case 0: return ""
        case 1, 2: return names.joined(separator: "+")
        default: return "\(names[0])等\(names.count)家"
        }
    }

    /// 「存储到」面板真的存成功了才标成已保存，并记下存到哪
    func markSaved(_ where_: String) {
        switch phase {
        case .ready(let l, let n), .saved(let l, let n, _): phase = .saved(l, n, where_)
        default: break
        }
    }

    /// 把系统返回的路径翻成人能看懂的位置
    static func describe(_ url: URL) -> String {
        let p = url.path
        var dir = url.deletingLastPathComponent().lastPathComponent
        if p.contains("Mobile Documents") { return "iCloud 云盘 › \(dir)" }
        if p.contains("/Documents") && p.contains("/Containers/") == false && dir == "Documents" { dir = "我的 iPhone" }
        return "\(dir) › \(url.lastPathComponent)"
    }
    func backToChoose() { phase = .choosing }
}

/// 我的页入口行：点一下弹出勾选页
struct AggTasteExportRow: View {
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.up.on.square.fill").foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text("导出歌单给池音").font(.system(size: 15, weight: .semibold))
                    Text("勾选要带走的：我的歌单、融合推荐、各平台推荐、排行榜（只有歌名歌手）")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.35))
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tasteSyncButton")
        .sheet(isPresented: $open) { AggTasteExportSheet().preferredColorScheme(.dark) }
    }
}

/// 第一层的一张卡：融合 / 某个平台。点进去再看小分类。
private struct ExportBucket: Identifiable {
    let id: String          // "fusion" 或平台 rawValue
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let items: [TasteExportItem]
}

struct AggTasteExportSheet: View {
    @StateObject private var ex = AggTasteExporter()
    @Environment(\.dismiss) private var dismiss
    /// nil = 第一层（大类卡片）；有值 = 已点进某一类
    @State private var open: String?
    @State private var exporting = false
    @State private var exportError: String?

    private static let tints: [Color] = [.cyan, .pink, .orange, .green, .purple, .yellow, .mint, .indigo]

    /// 融合永远第一；其后按平台出现顺序。平台内小分类顺序：我的喜欢 → 歌单 → 专辑 → 推荐 → 榜
    private var buckets: [ExportBucket] {
        let core = YDAggCore.shared
        var out: [ExportBucket] = []
        let fusion = ex.items.filter { $0.platform.isEmpty }
        if !fusion.isEmpty {
            out.append(.init(id: "fusion", title: "融合", subtitle: "各家合并：融合日推、热歌合榜", symbol: "sparkles", tint: .cyan, items: fusion))
        }
        var order: [String] = []
        for it in ex.items where !it.platform.isEmpty && !order.contains(it.platform) { order.append(it.platform) }
        for (i, p) in order.enumerated() {
            let rows = ex.items.filter { $0.platform == p }
            out.append(.init(id: p, title: core.name(p), subtitle: "\(rows.count) 项可选", symbol: "music.note.list",
                             tint: Self.tints[(i + 1) % Self.tints.count], items: rows))
        }
        return out
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.10), Color(white: 0.05)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                content
            }
        }
        .task { if ex.phase == .idle { await ex.scan() } }
        .fileExporter(isPresented: $exporting,
                      document: ex.file.map { TasteJSONDocument(url: $0) },
                      contentType: .json,
                      defaultFilename: ex.file?.deletingPathExtension().lastPathComponent ?? "音多歌单") { r in
            switch r {
            case .success(let u): exportError = nil; ex.markSaved(AggTasteExporter.describe(u))
            case .failure(let e): exportError = "没存成功：\(e.localizedDescription)"
            }
        }
    }

    // MARK: 顶栏：随阶段变化，让人一直知道自己在第几步

    private var isSaved: Bool { if case .saved = ex.phase { return true } else { return false } }

    private var topBar: some View {
        VStack(spacing: 10) {
            HStack {
                if open != nil, ex.phase == .choosing {
                    Button { withAnimation(.snappy) { open = nil } } label: {
                        Label("返回", systemImage: "chevron.left").font(.system(size: 15, weight: .semibold))
                    }.tint(.cyan)
                } else {
                    Text("导出歌单给池音").font(.system(size: 18, weight: .bold))
                }
                Spacer()
                Button(isSaved ? "完成" : "关闭") { ex.cancel(); dismiss() }
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            }
            steps
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)
    }

    /// ① 选内容 → ② 取歌 → ③ 保存文件。第 3 步没点之前，文件还没存出去
    private var steps: some View {
        let cur: Int = {
            switch ex.phase {
            case .idle, .scanning, .choosing, .failed: return 1
            case .working: return 2
            case .ready, .saved: return 3
            }
        }()
        return HStack(spacing: 6) {
            ForEach(Array(["选内容", "取歌", "保存文件"].enumerated()), id: \.offset) { i, t in
                let on = i + 1 <= cur
                HStack(spacing: 5) {
                    Text("\(i + 1)").font(.system(size: 11, weight: .bold)).frame(width: 18, height: 18)
                        .background(Circle().fill(on ? Color.cyan : Color.white.opacity(0.12)))
                        .foregroundStyle(on ? Color.black : Color.white.opacity(0.5))
                    Text(t).font(.system(size: 12, weight: i + 1 == cur ? .bold : .regular))
                        .foregroundStyle(on ? Color.white : Color.white.opacity(0.4))
                }
                if i < 2 { Capsule().fill(Color.white.opacity(i + 1 < cur ? 0.5 : 0.12)).frame(height: 2) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch ex.phase {
        case .idle, .scanning:
            center {
                ProgressView().controlSize(.large)
                Text("正在整理能导出的内容…").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
            }
        case .choosing:
            if let o = open, let b = buckets.first(where: { $0.id == o }) { detail(b) } else { home }
        case .working(let name, let i, let n):
            center {
                ProgressView(value: Double(i), total: Double(max(n, 1))).tint(.cyan).frame(width: 220)
                Text("正在取歌 \(i + 1) / \(n)").font(.system(size: 17, weight: .bold))
                Text(name).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55)).lineLimit(2).multilineTextAlignment(.center)
                bigButton("取消", filled: false) { ex.cancel() }
            }
        case .ready(let l, let n):
            center {
                Image(systemName: "doc.badge.arrow.up.fill").font(.system(size: 46)).foregroundStyle(.orange)
                Text("还差最后一步：保存文件").font(.system(size: 19, weight: .bold))
                Text("已整理好 \(l) 份、\(n) 首。\n已自动存一份到「文件 › 我的 iPhone › 音多」：\n\(ex.file?.lastPathComponent ?? "")\n想放到 iCloud 云盘等别处，点下面选位置。")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
                if ex.file != nil {
                    Button { exporting = true } label: { bigLabel("选择保存位置", "folder.badge.plus", filled: true) }.buttonStyle(.plain)
                }
                if let e = exportError { Text(e).font(.system(size: 12.5)).foregroundStyle(.red) }
                Button("重新选择内容") { ex.backToChoose() }.font(.system(size: 14)).foregroundStyle(.white.opacity(0.55))
            }
        case .saved(let l, let n, let place):
            center {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 46)).foregroundStyle(.green)
                Text("已保存").font(.system(size: 19, weight: .bold))
                Text("\(l) 份 · \(n) 首\n存在：\(place)\n另有一份在「文件 › 我的 iPhone › 音多」。\n到池音「设置 → 导入音多歌单」选这个文件。")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
                Button { exporting = true } label: { bigLabel("再存到别处", "folder.badge.plus", filled: false) }.buttonStyle(.plain)
                if let f = ex.file {
                    ShareLink(item: f) { Label("用分享发送（AirDrop 等）", systemImage: "square.and.arrow.up").font(.system(size: 13.5)) }.tint(.cyan)
                }
                Button("继续导别的") { ex.backToChoose() }.font(.system(size: 14)).foregroundStyle(.white.opacity(0.55))
            }
        case .failed(let m):
            center {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundStyle(.orange)
                Text(m).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                bigButton("重试", filled: true) { Task { await ex.scan() } }
            }
        }
    }

    // MARK: 第一层：大类卡片（融合置顶）

    private var home: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    Text("点进去选要导的歌单。融合是各家合并后的推荐，最值得先看。")
                        .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                    ForEach(buckets) { b in bucketCard(b) }
                }.padding(.horizontal, 16).padding(.vertical, 8)
            }
            footer
        }
    }

    private func bucketCard(_ b: ExportBucket) -> some View {
        let n = b.items.filter { ex.picked.contains($0.id) }.count
        let big = b.id == "fusion"
        return Button { withAnimation(.snappy) { open = b.id } } label: {
            HStack(spacing: 14) {
                Image(systemName: b.symbol).font(.system(size: big ? 22 : 18, weight: .semibold)).foregroundStyle(.black)
                    .frame(width: big ? 48 : 42, height: big ? 48 : 42)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(b.tint.gradient))
                VStack(alignment: .leading, spacing: 3) {
                    Text(b.title).font(.system(size: big ? 18 : 16, weight: .bold))
                    Text(b.subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
                if n > 0 {
                    Text("已选 \(n)").font(.system(size: 12, weight: .bold)).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.cyan)).foregroundStyle(Color.black)
                }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.3))
            }
            .padding(.horizontal, 14).padding(.vertical, big ? 16 : 13)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(big ? 0.10 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(big ? b.tint.opacity(0.5) : Color.white.opacity(0.06), lineWidth: 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: 第二层：某一类里的小分类

    private func detail(_ b: ExportBucket) -> some View {
        let groups = Dictionary(grouping: b.items, by: \.group).sorted { TasteGroup.rank($0.key) < TasteGroup.rank($1.key) }
        let ids = Set(b.items.map(\.id)); let all = ids.isSubset(of: ex.picked)
        return VStack(spacing: 0) {
            HStack {
                Text(b.title).font(.system(size: 22, weight: .bold))
                Spacer()
                Button(all ? "取消全选" : "全选这一类") { if all { ex.picked.subtract(ids) } else { ex.picked.formUnion(ids) } }
                    .font(.system(size: 13, weight: .semibold)).tint(.cyan)
            }.padding(.horizontal, 20).padding(.vertical, 6)
            ScrollView {
                VStack(spacing: 16) {
                    ForEach(groups, id: \.0) { g, rows in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(g).font(.system(size: 13, weight: .bold)).foregroundStyle(.white.opacity(0.55))
                                Spacer()
                                let gids = Set(rows.map(\.id)); let gall = gids.isSubset(of: ex.picked)
                                Button(gall ? "取消" : "全选") { if gall { ex.picked.subtract(gids) } else { ex.picked.formUnion(gids) } }
                                    .font(.system(size: 12)).tint(.cyan)
                            }.padding(.horizontal, 6)
                            VStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { i, it in
                                    row(it, platform: b.id != "fusion")
                                    if i < rows.count - 1 { Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 46) }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.06)))
                        }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 8)
            }
            footer
        }
    }

    private func row(_ it: TasteExportItem, platform: Bool) -> some View {
        let on = ex.picked.contains(it.id)
        // 平台页里不重复写「网易云 · 」前缀
        let title = platform ? it.name.components(separatedBy: " · ").dropFirst().joined(separator: " · ") : it.name
        let shown = title.isEmpty ? it.name : title
        return Button { if on { ex.picked.remove(it.id) } else { ex.picked.insert(it.id) } } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 21))
                    .foregroundStyle(on ? Color.cyan : Color.white.opacity(0.25))
                Text(shown).font(.system(size: 14.5)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                if it.count > 0 { Text("\(it.count) 首").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
            }
            .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: 底部：主按钮一眼能看出是「去导出」，而不是已完成

    private var footer: some View {
        VStack(spacing: 8) {
            Divider().overlay(Color.white.opacity(0.08))
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ex.picked.isEmpty ? "还没选内容" : "已选 \(ex.picked.count) 项").font(.system(size: 14, weight: .bold))
                    Text(ex.picked.isEmpty ? "点上面的类别进去勾选" : "下一步：取歌并生成文件").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
                Button { ex.run() } label: {
                    HStack(spacing: 6) { Text("开始导出"); Image(systemName: "arrow.right") }
                        .font(.system(size: 16, weight: .bold)).padding(.horizontal, 24).padding(.vertical, 13)
                        .background(Capsule().fill(ex.picked.isEmpty ? Color.white.opacity(0.1) : Color.cyan))
                        .foregroundStyle(ex.picked.isEmpty ? Color.white.opacity(0.35) : Color.black)
                }.buttonStyle(.plain).disabled(ex.picked.isEmpty)
            }.padding(.horizontal, 18).padding(.bottom, 10)
        }.background(.ultraThinMaterial)
    }

    // MARK: 小零件

    private func center<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 16) { c() }.padding(.horizontal, 30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func bigLabel(_ t: String, _ icon: String, filled: Bool) -> some View {
        Label(t, systemImage: icon).font(.system(size: 17, weight: .bold))
            .padding(.horizontal, 28).padding(.vertical, 15)
            .background(Capsule().fill(filled ? Color.cyan : Color.white.opacity(0.1)))
            .foregroundStyle(filled ? Color.black : Color.white)
    }
    private func bigButton(_ t: String, filled: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { bigLabel(t, filled ? "arrow.clockwise" : "xmark", filled: filled) }.buttonStyle(.plain)
    }
}
