import SwiftUI

// 设置 →「储存空间」：看占用、设缓存上限、一键清缓存（照抖多 DYStorageScreen / DYCacheLimit 的做法，两核共用）。
// 缓存 = Library/Caches + tmp（秒开缓存、开头缓存、封面、歌词、边下边播临时文件、网络缓存）；下载的歌不算缓存、不会被清。

enum CacheLimit {
    static let key = "cacheLimitMB"
    /// 0 = 不限制
    static let options = [512, 1024, 2048, 5120, 0]
    static let defaultMB = 1024
    /// 后台每隔几秒查一次
    static let interval: UInt64 = 300

    static var storedMB: Int { UserDefaults.standard.object(forKey: key) as? Int ?? defaultMB }
    static var limitBytes: Int64? { storedMB > 0 ? Int64(storedMB) << 20 : nil }

    static func title(_ mb: Int) -> String {
        switch mb {
        case 0: "不限制"
        case let m where m % 1024 == 0: "\(m / 1024) GB"
        default: "\(mb) MB"
        }
    }

    // MARK: 目录

    static var cachesDir: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }
    static var tmpDir: URL { FileManager.default.temporaryDirectory }
    /// 下载的歌（音多离线目录），只统计不清理
    static var downloadsDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YinDuoOffline", isDirectory: true)
    }
    /// 正在播放的歌可能还在写的临时文件：刚动过的不删
    static let busyWindow: TimeInterval = 120

    struct FileInfo { let url: URL; let bytes: Int64; let date: Date }

    nonisolated static func files(in dir: URL) -> [FileInfo] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: []) else { return [] }
        var out: [FileInfo] = []
        for case let u as URL in e {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            out.append(FileInfo(url: u, bytes: Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0),
                                date: v.contentModificationDate ?? .distantPast))
        }
        return out
    }

    nonisolated static func bytes(in dir: URL) -> Int64 { files(in: dir).reduce(0) { $0 + $1.bytes } }

    /// 缓存总占用
    nonisolated static func cacheBytes() -> Int64 { bytes(in: cachesDir) + bytes(in: tmpDir) }

    // MARK: 清理

    /// 全部清掉（刚在写的除外），核心自己记账的缓存（秒开缓存等）走核心的清理，账和文件一起清。
    @MainActor static func clearAll() async {
        CoreSlots.clearCoreCaches()
        URLCache.shared.removeAllCachedResponses()
        await Task.detached(priority: .userInitiated) {
            let now = Date()
            for f in files(in: cachesDir) + files(in: tmpDir) where now.timeIntervalSince(f.date) > busyWindow {
                try? FileManager.default.removeItem(at: f.url)
            }
        }.value
    }

    private static var running = false

    /// 超上限：先删最久没动过的散文件（封面 / 歌词 / 临时文件 / 开头缓存），还超就清核心的秒开缓存。
    @MainActor static func enforce() async {
        guard let limit = limitBytes, !running else { return }
        running = true
        defer { running = false }
        let used = await Task.detached(priority: .utility) { cacheBytes() }.value
        guard used > limit else { return }
        let left = await Task.detached(priority: .utility) { () -> Int64 in
            var need = used - limit
            let now = Date()
            let warm = cachesDir.appendingPathComponent("WarmCache").path
            let all = (files(in: cachesDir) + files(in: tmpDir))
                .filter { !$0.url.path.hasPrefix(warm) && now.timeIntervalSince($0.date) > busyWindow }
                .sorted { $0.date < $1.date }
            for f in all where need > 0 {
                if (try? FileManager.default.removeItem(at: f.url)) != nil { need -= f.bytes }
            }
            return need
        }.value
        if left > 0 { CoreSlots.clearCoreCaches() }
        CoreSlots.diag("缓存上限 \(limit >> 20)MB：清前 \(used >> 20)MB，散文件清完还超 \(max(0, left) >> 20)MB")
    }

    /// 启动后 15 秒查一次，之后每 5 分钟查一次
    @MainActor static func startMonitoring() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            while !Task.isCancelled {
                await enforce()
                try? await Task.sleep(nanoseconds: interval * 1_000_000_000)
            }
        }
    }
}

struct StorageSettingsPage: View {
    struct Usage { var cache: Int64; var downloads: Int64; var app: Int64; var free: Int64? }

    @AppStorage(CacheLimit.key) private var limitMB = CacheLimit.defaultMB
    @State private var usage: Usage?
    @State private var clearing = false
    @State private var confirming = false
    @State private var done: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                overview
                group("缓存上限") {
                    HStack(spacing: 6) {
                        ForEach(CacheLimit.options, id: \.self) { mb in
                            let on = limitMB == mb
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.snappy(duration: 0.2)) { limitMB = mb }
                            } label: {
                                Text(CacheLimit.title(mb))
                                    .font(.system(size: 13, weight: on ? .semibold : .regular))
                                    .foregroundStyle(.white.opacity(on ? 1 : 0.6))
                                    .frame(maxWidth: .infinity).frame(height: 36)
                                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(.white.opacity(on ? 0.18 : 0.05)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("storage.limit.\(mb)")
                        }
                    }
                    .padding(10)
                }
                Text("缓存合计超过上限时，自动从最久没听的开始清；下载的歌不算缓存，不会被清。")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)).padding(.horizontal, 8).padding(.top, -10)

                Button { confirming = true } label: {
                    HStack(spacing: 8) {
                        if clearing { ProgressView().tint(.white) } else { Image(systemName: "trash") }
                        Text(clearing ? "正在清理…" : "清理缓存")
                    }
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 50)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.red.opacity(0.75)))
                }
                .buttonStyle(.plain)
                .disabled(clearing || (usage?.cache ?? 0) == 0)
                .accessibilityIdentifier("storage.clear")
                if let done { Text(done).font(.system(size: 12)).foregroundStyle(.green).frame(maxWidth: .infinity) }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .task { await refresh() }
        .refreshable { await refresh() }
        .onChange(of: limitMB) { _, _ in Task { await CacheLimit.enforce(); await refresh() } }
        .alert("清理缓存？", isPresented: $confirming) {
            Button("清理缓存", role: .destructive) { Task { await clear() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清掉封面、歌词、秒开缓存和临时文件，下次播放会重新加载；下载的歌保留。")
        }
    }

    // MARK: 占用

    private var overview: some View {
        VStack(spacing: 14) {
            if let u = usage {
                let total = max(u.cache + u.downloads + u.app, 1)
                VStack(spacing: 4) {
                    Text(size(u.cache + u.downloads + u.app)).font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(u.free.map { "共占用 · 手机还剩 \(size($0))" } ?? "共占用")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                }
                GeometryReader { g in
                    HStack(spacing: 2) {
                        bar(.orange, u.cache, total, g.size.width)
                        bar(.cyan, u.downloads, total, g.size.width)
                        bar(.white.opacity(0.35), u.app, total, g.size.width)
                    }
                }
                .frame(height: 10).clipShape(Capsule())
                VStack(spacing: 0) {
                    line(.orange, "缓存", u.cache, note: limitMB > 0 ? "上限 \(CacheLimit.title(limitMB))" : nil)
                    if u.downloads > 0 { line(.cyan, "下载的歌", u.downloads) }
                    line(.white.opacity(0.35), "App 本身", u.app)
                }
            } else {
                ProgressView("正在统计").tint(.white).frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        }
        .padding(16)
        .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func bar(_ c: Color, _ v: Int64, _ total: Int64, _ w: CGFloat) -> some View {
        Rectangle().fill(c).frame(width: v > 0 ? max(3, w * CGFloat(Double(v) / Double(total))) : 0)
    }

    private func line(_ c: Color, _ title: String, _ v: Int64, note: String? = nil) -> some View {
        HStack(spacing: 10) {
            Circle().fill(c).frame(width: 8, height: 8)
            Text(title).font(.system(size: 14))
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4)) }
            Spacer()
            Text(size(v)).font(.system(size: 14, design: .monospaced)).foregroundStyle(.white.opacity(0.7))
        }
        .padding(.vertical, 7)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
            VStack(spacing: 0) { content() }.liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    private func refresh() async {
        usage = await Task.detached(priority: .userInitiated) { () -> Usage in
            let free = (try? URL(fileURLWithPath: NSHomeDirectory())
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            return Usage(cache: CacheLimit.cacheBytes(), downloads: CacheLimit.bytes(in: CacheLimit.downloadsDir),
                         app: CacheLimit.bytes(in: Bundle.main.bundleURL), free: free)
        }.value
    }

    private func clear() async {
        clearing = true; done = nil
        let before = usage?.cache ?? 0
        await CacheLimit.clearAll()
        await refresh()
        clearing = false
        done = "已清理 \(size(max(0, before - (usage?.cache ?? 0))))"
    }
}
