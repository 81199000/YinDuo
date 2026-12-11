import PondKit
import PhotosUI
import SwiftUI
import UIKit

/// 壁纸广场：大家上架的池底壁纸（后台 oneduo.app/api/wall，先上后删，后台可下架 / 删除 / 封设备 / 改规则）。
/// 列表三种排序：最新、下载榜、点赞榜；点开大图可点赞、设为池底（算一次下载）、举报。
struct WallItem: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let w: Int
    let h: Int
    var likes: Int
    var downloads: Int
    let created_at: String
    let img: String
    let thumb: String
    var liked: Bool
}

enum WallAPI {
    static let base = URL(string: "https://oneduo.app")!
    struct Failure: LocalizedError { let errorDescription: String? }

    /// 本机随机 ID（不是硬件号），只用来防重复点赞和限制每天上架张数
    static var device: String {
        let k = "wallDeviceID"
        if let v = UserDefaults.standard.string(forKey: k) { return v }
        let v = UUID().uuidString
        UserDefaults.standard.set(v, forKey: k)
        return v
    }

    static func url(_ path: String) -> URL { URL(string: path, relativeTo: base)!.absoluteURL }

    private static func request(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: url(path))
        r.httpMethod = method
        r.setValue(device, forHTTPHeaderField: "X-YD-Device")
        r.timeoutInterval = 60
        return r
    }

    private struct Resp<T: Decodable>: Decodable { let ok: Bool; let error: String?; let items: [T]?; let item: T? }
    private struct Like: Decodable { let ok: Bool; let liked: Bool?; let likes: Int?; let downloads: Int?; let error: String? }

    static func list(sort: String) async throws -> [WallItem] {
        let (d, _) = try await URLSession.shared.data(for: request("/api/wall/list?sort=\(sort)"))
        let r = try JSONDecoder().decode(Resp<WallItem>.self, from: d)
        guard r.ok else { throw Failure(errorDescription: r.error ?? "加载失败") }
        return r.items ?? []
    }

    static func like(_ id: String) async throws -> (Bool, Int) {
        let (d, _) = try await URLSession.shared.data(for: request("/api/wall/like/\(id)", method: "POST"))
        let r = try JSONDecoder().decode(Like.self, from: d)
        guard r.ok else { throw Failure(errorDescription: r.error ?? "操作失败") }
        return (r.liked ?? false, r.likes ?? 0)
    }

    static func countDownload(_ id: String) async -> Int? {
        guard let (d, _) = try? await URLSession.shared.data(for: request("/api/wall/download/\(id)", method: "POST")) else { return nil }
        return (try? JSONDecoder().decode(Like.self, from: d))?.downloads
    }

    static func report(_ id: String) async {
        _ = try? await URLSession.shared.data(for: request("/api/wall/report/\(id)", method: "POST"))
    }

    static func image(_ path: String) async throws -> Data {
        let (d, resp) = try await URLSession.shared.data(from: url(path))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(errorDescription: "图片下载失败") }
        return d
    }

    /// 上架：原图（已是长边 ≤2048 的 jpg）+ 缩略图
    static func upload(name: String, jpg: Data, size: CGSize) async throws -> WallItem {
        guard let img = UIImage(data: jpg) else { throw Failure(errorDescription: "图片读不出来") }
        let k = min(1, 600 / max(size.width, 1))
        let ts = CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        let fmt = UIGraphicsImageRendererFormat.default(); fmt.scale = 1; fmt.opaque = true
        let thumb = UIGraphicsImageRenderer(size: ts, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: ts)) }
        guard let tj = thumb.jpegData(compressionQuality: 0.8) else { throw Failure(errorDescription: "缩略图生成失败") }
        var form = FCFeedbackAPI.Form()
        form.field("name", name)
        form.field("w", String(Int(size.width)))
        form.field("h", String(Int(size.height)))
        form.file("img", "img.jpg", "image/jpeg", jpg)
        form.file("thumb", "thumb.jpg", "image/jpeg", tj)
        var r = request("/api/wall/upload", method: "POST")
        r.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 180
        let (d, _) = try await URLSession.shared.upload(for: r, from: form.finished())
        let resp = try JSONDecoder().decode(Resp<WallItem>.self, from: d)
        guard resp.ok, let it = resp.item else { throw Failure(errorDescription: resp.error ?? "上架失败") }
        return it
    }
}

/// 缩略图 / 大图：带内存缓存的远程图片
@MainActor
final class WallImageCache {
    static let shared = WallImageCache()
    private var mem: [String: UIImage] = [:]
    func get(_ path: String) -> UIImage? { mem[path] }
    func load(_ path: String) async -> UIImage? {
        if let i = mem[path] { return i }
        guard let d = try? await WallAPI.image(path), let i = UIImage(data: d) else { return nil }
        mem[path] = i
        return i
    }
}

private struct WallImage: View {
    let path: String
    var fill = true
    @State private var img: UIImage?
    var body: some View {
        ZStack {
            Color.white.opacity(0.06)
            if let img {
                Image(uiImage: img).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                ProgressView()
            }
        }
        .clipped()
        .task(id: path) { img = WallImageCache.shared.get(path); if img == nil { img = await WallImageCache.shared.load(path) } }
    }
}

struct WallGallery: View {
    let controller: PondController
    /// 设为池底后回调（设置页刷新选中项）
    var onApplied: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var sort = "new"
    @State private var items: [WallItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var open: WallItem?
    @State private var showUpload = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Picker("排序", selection: $sort) {
                    Text("最新").tag("new")
                    Text("下载榜").tag("downloads")
                    Text("点赞榜").tag("likes")
                }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.top, 8)
                if let error {
                    Text(error).foregroundStyle(.red).padding(.top, 40)
                } else if items.isEmpty && !loading {
                    Text("还没有人上架壁纸").foregroundStyle(.secondary).padding(.top, 60)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                        Button { open = it } label: { cell(it, rank: sort == "new" ? nil : i + 1) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .overlay { if loading && items.isEmpty { ProgressView() } }
            .refreshable { await reload() }
            .navigationTitle("壁纸广场").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { showUpload = true } label: { Label("上架", systemImage: "square.and.arrow.up") }
                }
            }
            .task(id: sort) { await reload() }
            .sheet(item: $open) { it in
                WallDetail(item: it, controller: controller) { updated in
                    if let i = items.firstIndex(where: { $0.id == updated.id }) { items[i] = updated }
                } onApplied: { onApplied(); dismiss() }
            }
            .sheet(isPresented: $showUpload) {
                WallUpload(controller: controller) { Task { sort = "new"; await reload() } }
            }
        }
    }

    private func cell(_ it: WallItem, rank: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(3 / 4, contentMode: .fit)   // 格子统一竖版比例，横图竖图都裁成一样大
                .overlay { WallImage(path: it.thumb) }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if let rank, rank <= 3 {
                        Text("\(rank)").font(.caption.bold()).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(Circle().fill(.orange)).padding(6)
                    }
                }
            Text(it.name).font(.subheadline.weight(.medium)).lineLimit(1)
            HStack(spacing: 10) {
                Label("\(it.likes)", systemImage: it.liked ? "heart.fill" : "heart")
                    .foregroundStyle(it.liked ? .pink : .secondary)
                Label("\(it.downloads)", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
            }
            .font(.caption).monospacedDigit()
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do { items = try await WallAPI.list(sort: sort); error = nil }
        catch { self.error = "加载失败：\(error.localizedDescription)" }
    }
}

private struct WallDetail: View {
    @State var item: WallItem
    let controller: PondController
    let onChange: (WallItem) -> Void
    let onApplied: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var msg: String?
    @State private var askReport = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                WallImage(path: item.img, fill: false)
                    .aspectRatio(CGFloat(item.w) / CGFloat(max(item.h, 1)), contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                HStack(spacing: 24) {
                    Button { Task { await like() } } label: {
                        Label("\(item.likes)", systemImage: item.liked ? "heart.fill" : "heart")
                            .foregroundStyle(item.liked ? .pink : .primary)
                    }
                    Label("\(item.downloads)", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
                }
                .font(.title3).monospacedDigit()
                Button { Task { await apply() } } label: {
                    Text(busy ? "正在下载…" : "设为池底").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
                if let msg { Text(msg).font(.footnote).foregroundStyle(.secondary) }
                Spacer()
            }
            .padding(16)
            .navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) { askReport = true } label: { Image(systemName: "exclamationmark.bubble") }
                }
            }
            .confirmationDialog("举报这张壁纸？", isPresented: $askReport, titleVisibility: .visible) {
                Button("色情 / 暴力 / 违规内容", role: .destructive) { report() }
                Button("广告 / 侵权", role: .destructive) { report() }
            }
        }
    }

    private func like() async {
        guard let (liked, n) = try? await WallAPI.like(item.id) else { return }
        item.liked = liked; item.likes = n
        onChange(item)
    }

    private func apply() async {
        busy = true
        defer { busy = false }
        guard let d = try? await WallAPI.image(item.img), PondBedStore.save(d, controller: controller) else {
            msg = "下载失败，稍后再试"; return
        }
        PondBedStore.apply(PondBedStore.custom, to: controller)
        UserDefaults.standard.set(PondBedStore.custom, forKey: PondBedStore.key)
        if let n = await WallAPI.countDownload(item.id) { item.downloads = n; onChange(item) }
        onApplied()
    }

    private func report() {
        Task { await WallAPI.report(item.id) }
        msg = "已举报，我们会尽快处理"
    }
}

/// 上架：可以直接上架当前的自定义壁纸，也可以从相册另选一张
private struct WallUpload: View {
    let controller: PondController
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var jpg: Data?
    @State private var pick: PhotosPickerItem?
    @State private var busy = false
    @State private var msg: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let jpg, let img = UIImage(data: jpg) {
                        Image(uiImage: img).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    PhotosPicker(selection: $pick, matching: .images) {
                        Label(jpg == nil ? "从相册选一张" : "换一张", systemImage: "photo")
                    }
                }
                Section { TextField("给壁纸起个名字", text: $name) }
                Section {
                    Button(busy ? "正在上架…" : "上架到壁纸广场") { Task { await upload() } }
                        .disabled(busy || jpg == nil)
                    if let msg { Text(msg).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("上架壁纸").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear {
                if jpg == nil, let u = PondBedStore.bedURL { jpg = try? Data(contentsOf: u) }   // 默认上架当前自定义壁纸
            }
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self) { jpg = PondBedStore.shrink(d) }
                    pick = nil
                }
            }
        }
    }

    private func upload() async {
        guard let jpg, let img = UIImage(data: jpg) else { return }
        busy = true
        defer { busy = false }
        let n = name.trimmingCharacters(in: .whitespaces)
        do {
            _ = try await WallAPI.upload(name: n.isEmpty ? "未命名" : n, jpg: jpg, size: img.size)
            onDone()
            dismiss()
        } catch {
            msg = error.localizedDescription
        }
    }
}
