import AVFoundation
import AudioToolbox
import CodaCore
import Foundation

/// 设置 → 播放 →「边下边播」。
enum StreamPlay {
    static let key = "streamPlay"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}

/// 来源是本地文件（核心已有缓存），不用边下边播。
struct StreamLocalFile: Error { let url: URL }

/// 边下边播：按顺序下载（汽水边下边解密），写进一个预先占好全长的本地文件；
/// 播放器只读已经写好的那段（EffectPlayer 按 availableFrames 分段排）。
/// 下到约 12 秒就把开头存进「开头缓存」（StreamHead），下次再放同一首先用开头起播、后面接着下；
/// 整首文件只放在临时目录，切走就删（放够 10 秒的整首仍由秒开缓存 WarmCache 另存）。
final class StreamingAudio: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let songID: String
    let url: URL
    private let seconds: Double
    private let headKey: String
    private let lock = NSLock()
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; return q }()

    // 以下只在 queue 上改（读的时候加锁）
    private var source: YDStreamSource?
    private var decryptor: YDStreamDecryptor?
    private var handle: FileHandle?
    private var total = 0
    private var received = 0
    private var written = 0
    private var complete = false
    private var failure: Error?
    private var cancelled = false
    private var retries = 0
    private var skipBody = 0
    private var headSaved = false
    /// 文件头已经能打开（ExtAudioFile 认得）；没下够头（大封面 / 长 ID3）前不算 ready
    private var openable = false
    /// 音频数据在文件里的起点（封面 / ID3 / moov 之后）：按字节估可播比例时扣掉它
    private var dataOffset = 0
    private var lastProbe = 0
    /// 计时：开始 / 拿到地址 / 首字节（日志看慢在哪）
    private let t0 = Date()
    private var tResolved: Double = 0, tFirstByte: Double = 0
    private var loggedReady = false
    private var session: URLSession?
    private var waiters: [(complete: Bool, c: CheckedContinuation<Void, Error>)] = []

    private init(songID: String, url: URL, seconds: Double, headKey: String) {
        self.songID = songID
        self.url = url
        self.seconds = seconds
        self.headKey = headKey
    }

    // MARK: 状态（任意线程）

    var isComplete: Bool { lock.withLock { complete } }
    var failed: Bool { lock.withLock { failure != nil } }

    /// 已经能放的帧数（扣余量，免得读到还没写的地方）；下完 = 全长。
    /// 汽水边解密按采样精确计数，余量 1 秒；按字节比例估的（flac 码率起伏大）留 4 秒。
    func availableFrames(length: AVAudioFramePosition, rate: Double) -> AVAudioFramePosition {
        lock.withLock {
            if complete { return length }
            return max(0, AVAudioFramePosition(playableRatio * Double(length)) - AVAudioFramePosition(margin * rate))
        }
    }

    /// 调用方已持锁
    private var exact: Bool { decryptor?.headerReady ?? false }
    private var margin: Double { exact ? 1 : 4 }
    private var playableRatio: Double {
        if let decryptor, decryptor.headerReady { return decryptor.progress }
        guard total > dataOffset else { return 0 }
        return max(0, Double(written - dataOffset) / Double(total - dataOffset))
    }

    /// 调用方已持锁：攒够 3 秒能放（或下完）
    private var ready: Bool {
        if complete { return true }
        guard total > 0, written > 0, openable else { return false }
        if seconds > 0 { return playableRatio * seconds - margin >= 3 }
        return written >= 768 * 1024
    }

    // MARK: 打开

    /// 取一首的边下边播文件：开头缓存命中 = 立刻能放（后台再取地址接着下）；否则取地址、下到够 3 秒再返回。
    /// 来源是本地文件 → 抛 StreamLocalFile；下不动 / 不支持 → 抛错，调用方退回整首下载。
    @MainActor
    static func open(song: YDSong, variant: String,
                     resolve: @escaping @Sendable () async throws -> YDStreamSource) async throws -> StreamingAudio {
        _ = installTiming
        let ownerID = owner ?? song.id
        let headKey = WarmRules.safeName(song.id + "|" + variant)
        if let live = registry[headKey], !live.failed { try await live.waitReady(); return live }
        let tr = Date()
        let src = try await resolve()
        // 开头缓存：先取地址核对是同一份文件（酷狗等同一首时而给 Hi-Res 时而给无损，拼错版本会断流）
        if let head = StreamHead.load(headKey) {
            let same = head.meta.sourceKey == src.cacheKey && (src.size == 0 || src.size == head.meta.total)
            let s = StreamingAudio(songID: ownerID, url: newFile(head.meta.ext), seconds: song.duration, headKey: headKey)
            if same, (try? s.startFromHead(head)) != nil, s.probeNow() {
                note("\(song.id) 开头缓存命中 \(head.data.count / 1024)KB/\(head.meta.total / 1024)KB \(src.url.host ?? "-") 借\(src.borrowedFrom ?? "-")")
                registry[headKey] = s
                if let b = src.borrowedFrom { s.borrowed = (b, src.officialReason) }
                s.queue.addOperation { s.attach(src, expectedKey: head.meta.sourceKey) }
                return s
            }
            StreamHead.remove(headKey)
            s.cancel()
        }
        note(String(format: "%@ 取地址总计 %.2fs", song.id, Date().timeIntervalSince(tr)))
        if src.url.isFileURL { throw StreamLocalFile(url: src.url) }
        try Task.checkCancellation()
        let s = StreamingAudio(songID: ownerID, url: newFile(src.ext), seconds: song.duration, headKey: headKey)
        registry[headKey] = s
        if let b = src.borrowedFrom { s.borrowed = (b, src.officialReason) }
        s.queue.addOperation { s.attach(src, expectedKey: nil) }
        do {
            try await s.waitReady()   // ready = 够 3 秒且文件头打得开（moov 在尾的 m4a 等于等整首）
        } catch {
            if registry[headKey] === s { registry[headKey] = nil }
            s.cancel()
            throw error
        }
        return s
    }

    func waitReady() async throws { try await wait(complete: false) }

    func wait(complete needComplete: Bool) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let failure { lock.unlock(); c.resume(throwing: failure); return }
                if needComplete ? complete : ready { lock.unlock(); c.resume(); return }
                waiters.append((needComplete, c))
                lock.unlock()
            }
        } onCancel: { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let w = self.waiters; self.waiters = []
            self.lock.unlock()
            w.forEach { $0.c.resume(throwing: CancellationError()) }
        }
    }

    func cancel() {
        queue.addOperation { [self] in
            cancelled = true
            session?.invalidateAndCancel(); session = nil
            try? handle?.close(); handle = nil
            try? FileManager.default.removeItem(at: url)
            fail(CancellationError())
        }
    }

    // MARK: 下载（全部在 queue 上）

    private func startFromHead(_ head: StreamHead.Entry) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw YDError.unavailable }
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: UInt64(head.meta.total))
        try h.seek(toOffset: 0)
        try h.write(contentsOf: head.data)
        handle = h
        lock.withLock {
            total = head.meta.total
            written = head.data.count
        }
        received = head.data.count
        headSaved = true
        lastProbe = 0
        // 汽水的开头是解密后的明文：拿到钥匙后用它把解密器续上（钥匙到之前能放的比例按字节估）
        encryptedHead = head.meta.encrypted ? head.data : nil
    }

    /// 开头缓存刚铺好时同步探一次（还没开始下载，不会和下载队列抢）
    fileprivate func probeNow() -> Bool {
        lastProbe = -1_000_000
        probeIfDue()
        return lock.withLock { openable }
    }

    /// 开头缓存是密文源解出来的：拿到钥匙后用它续解
    private var encryptedHead: Data?

    private func attach(_ src: YDStreamSource, expectedKey: String?) {
        guard !cancelled else { return }
        if let expectedKey, expectedKey != src.cacheKey || (src.size > 0 && src.size != total) {
            StreamHead.remove(headKey)
            fail(StreamChanged())
            return
        }
        source = src
        tResolved = Date().timeIntervalSince(t0)
        if let key = src.key {
            let d = YDStreamDecryptor(key: key)
            if let head = encryptedHead {
                do { try d.resume(plainHead: head) } catch { StreamHead.remove(headKey); fail(error); return }
            }
            lock.withLock { decryptor = d }
        }
        encryptedHead = nil
        if src.size > 0, total == 0 { lock.withLock { total = src.size } }
        request()
    }

    private var src0Host: String { source?.url.host ?? "-" }

    private func request() {
        guard let src = source, !cancelled else { return }
        var r = URLRequest(url: src.url)
        r.setValue(src.agent, forHTTPHeaderField: "User-Agent")
        if received > 0 { r.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        r.timeoutInterval = 20
        if session == nil { session = URLSession(configuration: .default, delegate: self, delegateQueue: queue) }
        session?.dataTask(with: r).resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, !cancelled else { completionHandler(.cancel); return }
        let rangeTotal = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) }
        switch http.statusCode {
        case 206:
            skipBody = 0
            if total == 0, let rangeTotal { lock.withLock { total = rangeTotal } }
            // 接着开头缓存下：服务器那份换了（大小对不上）就不能拼
            if let rangeTotal, rangeTotal != total {
                completionHandler(.cancel); StreamHead.remove(headKey); fail(StreamChanged()); return
            }
        case 200:
            skipBody = received          // 服务器不认断点：从头来，前面已有的丢掉
            if total == 0 { lock.withLock { total = Int(http.expectedContentLength) } }
        default:
            Self.note("流 HTTP \(http.statusCode) \(songID) \(src0Host)")
            completionHandler(.cancel)
            fail(YDError.unavailable)
            return
        }
        guard total > 0, total <= 512 * 1024 * 1024 else { completionHandler(.cancel); fail(YDError.unavailable); return }
        if handle == nil {
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let h = try? FileHandle(forWritingTo: url), (try? h.truncate(atOffset: UInt64(total))) != nil else {
                completionHandler(.cancel); fail(YDError.unavailable); return
            }
            handle = h
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !cancelled, let handle else { return }
        var chunk = data
        if skipBody > 0 {
            let n = min(skipBody, chunk.count)
            chunk = chunk.dropFirst(n); skipBody -= n
            if chunk.isEmpty { return }
        }
        if received == 0 || tFirstByte == 0 { tFirstByte = Date().timeIntervalSince(t0) }
        received += chunk.count
        do {
            let plain = try decryptor.map { try $0.feed(Data(chunk)) } ?? Data(chunk)
            if !plain.isEmpty {
                try handle.seek(toOffset: UInt64(written))
                try handle.write(contentsOf: plain)
                lock.withLock { written += plain.count }
            }
        } catch {
            dataTask.cancel()
            fail(error)
            return
        }
        wakeIfReady()
        saveHeadIfDue()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !cancelled, failure == nil else { return }
        if received >= total, total > 0 {
            try? handle?.synchronize()
            try? handle?.close(); handle = nil
            lock.withLock { complete = written == total }
            if !complete { fail(YDError.unavailable); return }
            saveHeadIfDue(force: true)
            session.finishTasksAndInvalidate(); self.session = nil
            wakeIfReady()
            return
        }
        // 断了：从已收到的位置接着下，最多 4 次
        retries += 1
        Self.note("流断 \(songID) 第\(retries)次 已收 \(received)/\(total) \(error.map { String(describing: $0) } ?? "-") \(src0Host)")
        guard retries <= 4 else { fail(error ?? YDError.unavailable); return }
        let delay = Double(retries)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.queue.addOperation { self?.request() }
        }
    }

    /// 下到约 12 秒：把开头（汽水截在采样边界）存进开头缓存
    private func saveHeadIfDue(force: Bool = false) {
        guard !headSaved, total > 0, let src = source, lock.withLock({ openable }) else { return }
        let audioBytes = total - dataOffset
        let target = seconds > 0 ? min(total, dataOffset + Int(Double(audioBytes) * 12 / seconds) + 96 * 1024)
                                 : min(total, dataOffset + 1024 * 1024)
        guard written >= target || force else { return }
        let cut = decryptor.map { $0.boundary(atOrBelow: min(written, target)) } ?? min(written, target)
        guard cut > 0 else { return }
        headSaved = true
        guard let r = try? FileHandle(forReadingFrom: url), let data = try? r.read(upToCount: cut), data.count == cut else { return }
        try? r.close()
        StreamHead.save(headKey, data: data, meta: .init(total: total, ext: src.ext, sourceKey: src.cacheKey, encrypted: src.key != nil))
    }

    /// 在下载队列上：攒够字节后试着打开文件头，打得开才放行；打不开每多下 256KB 再试
    private func probeIfDue() {
        guard !lock.withLock({ openable }), written > 0, written - lastProbe >= 256 * 1024 || complete else { return }
        lastProbe = written
        var id: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &id) == noErr, let id else { return }
        defer { AudioFileClose(id) }
        var off: Int64 = 0
        var size = UInt32(MemoryLayout<Int64>.size)
        AudioFileGetProperty(id, kAudioFilePropertyDataOffset, &size, &off)
        guard (try? AVAudioFile(forReading: url)) != nil else { return }
        lock.withLock {
            dataOffset = Int(max(0, min(off, Int64(total))))
            openable = true
        }
    }

    private func wakeIfReady() {
        probeIfDue()
        lock.lock()
        guard !waiters.isEmpty else { lock.unlock(); return }
        let isReady = ready, isComplete = complete
        let go = waiters.filter { $0.complete ? isComplete : isReady }
        waiters.removeAll { $0.complete ? isComplete : isReady }
        lock.unlock()
        go.forEach { $0.c.resume() }
        if isReady && !loggedReady {
            loggedReady = true
            let line = String(format: "%@ 取地址 %.2fs 首字节 %.2fs 能放 %.2fs 已下 %dKB/%dKB 头 %dKB %@\n",
                              songID, tResolved, tFirstByte, Date().timeIntervalSince(t0), written / 1024, total / 1024,
                              dataOffset / 1024, source?.url.host ?? "-")
            Self.timingLog(line)
        }
    }

    private func fail(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        let w = waiters; waiters = []
        lock.unlock()
        w.forEach { $0.c.resume(throwing: error) }
        if !(error is CancellationError) {
            // 坏了的开头缓存别留着：下次再命中又是同样的断流（曾因此反复重取死循环）
            StreamHead.remove(headKey)
            Self.note("流失败 \(songID)：\(error)")
        }
    }

    struct StreamChanged: LocalizedError { var errorDescription: String? { "音源换了版本" } }

    // MARK: 登记 / 清理

    static func note(_ s: String) { timingLog(s + "\n") }
    static let installTiming: Void = { YDTiming.log = { StreamingAudio.note($0) } }()

    /// 起播计时：只进系统日志，不落文件
    private static func timingLog(_ line: String) { NSLog("YD %@", line) }

    /// 队列里那首歌的 id（汽水换源到酷狗等时，下载的是别家那首，清理按队列 id 认）
    @TaskLocal static var owner: String?

    /// 本家没会员 / 放不了，借的别家音源：(借谁, 本家原因)
    var borrowed: (from: String, reason: String?)?

    @MainActor private static var registry: [String: StreamingAudio] = [:]

    /// 只留这些歌的边下边播文件（当前 + 预取窗口），其余停下载、删临时文件。
    @MainActor static func keep(_ ids: Set<String>) {
        for (k, s) in registry where !ids.contains(s.songID) {
            note("清理流 \(s.songID)")
            registry[k] = nil
            s.cancel()
        }
    }

    private static let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("YinDuo-Stream", isDirectory: true)
        try? FileManager.default.removeItem(at: d)   // 上次留下的整首临时文件不留
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func newFile(_ ext: String) -> URL {
        dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext.isEmpty ? "m4a" : ext)
    }
}

/// 开头缓存：每首只存开头约 12 秒（Library/Caches/StreamHead），LRU 最多 400 首 / 200MB。
enum StreamHead {
    struct Meta: Codable { let total: Int; let ext: String; let sourceKey: String; let encrypted: Bool }
    struct Entry { let meta: Meta; let data: Data }

    static let dir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("StreamHead", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func load(_ key: String) -> Entry? {
        let b = dir.appendingPathComponent(key + ".bin"), j = dir.appendingPathComponent(key + ".json")
        guard let m = try? Data(contentsOf: j), let meta = try? JSONDecoder().decode(Meta.self, from: m),
              let data = try? Data(contentsOf: b), !data.isEmpty, data.count <= meta.total else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: b.path)
        return Entry(meta: meta, data: data)
    }

    static func save(_ key: String, data: Data, meta: Meta) {
        guard let m = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: dir.appendingPathComponent(key + ".bin"), options: .atomic)
        try? m.write(to: dir.appendingPathComponent(key + ".json"), options: .atomic)
        prune()
    }

    static func remove(_ key: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(key + ".bin"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(key + ".json"))
    }

    static var totalBytes: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private static func prune() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let bins = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.pathExtension == "bin" }
            .map { u -> (URL, Date, Int64) in
                let v = try? u.resourceValues(forKeys: keys)
                return (u, v?.contentModificationDate ?? .distantPast, Int64(v?.fileSize ?? 0))
            }
            .sorted { $0.1 > $1.1 }
        var count = 0, bytes: Int64 = 0
        for (u, _, size) in bins {
            count += 1; bytes += size
            if count > 400 || bytes > 200 * 1024 * 1024 { remove(u.deletingPathExtension().lastPathComponent) }
        }
    }
}


/// 没会员时的提示：借别家音源要明说（别让人以为破解了会员），放不了要指去官方 App 开会员
enum MembershipHint {
    static func needsVIP(_ reason: String?) -> Bool {
        guard let r = reason, !needsLogin(r) else { return false }
        return ["会员", "权限", "VIP", "vip", "购买", "付费", "试听"].contains { r.contains($0) }
    }
    /// 登录过期/没被认出：充了会员也会被当成没登录，要提示重新登录而不是开会员
    static func needsLogin(_ reason: String?) -> Bool {
        guard let r = reason else { return false }
        return ["登录已失效", "重新登录", "登录未被识别", "登录已过期", "需要登录"].contains { r.contains($0) }
    }
    /// 胶囊上 5 秒的本家状态短语：按官方实际给的原因说，不笼统写「放不了」
    static func chip(_ reason: String?) -> String {
        guard let r = reason, !r.isEmpty else { return "官方没给音源" }
        if needsLogin(r) { return "登录过期" }
        let rules: [([String], String)] = [
            (["试听"], "无会员"),
            (["没有播放权限（需会员、购买专辑或无版权）"], "无播放权限"),
            (["会员", "VIP", "vip"], "无会员"),
            (["购买", "付费专辑", "付费"], "需购买"),
            (["权限"], "无播放权限"),
            (["版权", "下架"], "无版权"),
            (["风险", "-460", "风控", "验证"], "被风控"),
            (["超时"], "超时"),
            (["没有网络", "网络连接", "无法连接", "找不到服务器"], "连不上"),
            (["没有返回播放地址", "没有地址", "暂时拿不到音源"], "没给地址"),
            (["被拒绝"], "被拒绝"),
        ]
        for (keys, label) in rules where keys.contains(where: { r.contains($0) }) { return label }
        return "官方没给音源"
    }
    static func borrowed(own: String, from: String, reason: String?) -> String {
        let name = PlatformBrand.name(own)
        // 底栏只放得下一行：用「|」分两句轮播
        let short = name.replacingOccurrences(of: "音乐", with: "")
        let from = from.replacingOccurrences(of: "音乐", with: "")
        if needsLogin(reason) { return "\(short)登录过期了，借\(from)的音源在放|去 设置 › 账号 重新登录\(short)" }
        if needsVIP(reason) { return "\(short)没会员，借\(from)的音源在放|听正版请去\(short) App 开会员" }
        return "\(short)\(chip(reason))，借\(from)音源在放"
    }
    /// 缓存 / 已下载的歌也要照实说：记住这首当初是借谁的
    private static let store = "yd.borrowedFrom"
    static func remember(_ songID: String, from: String?, reason: String?) {
        var d = UserDefaults.standard.dictionary(forKey: store) as? [String: [String]] ?? [:]
        if let from { d[songID] = [from, reason ?? ""] } else { d[songID] = nil }
        if d.count > 3000 { d = Dictionary(uniqueKeysWithValues: d.suffix(2000).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(d, forKey: store)
    }
    static func recalled(_ songID: String) -> (from: String, reason: String?)? {
        guard let v = (UserDefaults.standard.dictionary(forKey: store) as? [String: [String]])?[songID], v.count == 2 else { return nil }
        return (v[0], v[1].isEmpty ? nil : v[1])
    }
    static func failed(_ why: String, provider: String) -> String {
        if needsLogin(why) { return "\(PlatformBrand.name(provider))登录过期了，请到 设置 › 账号 重新登录" }
        return needsVIP(why) ? "\(why)。请去\(PlatformBrand.name(provider)) App 开通会员后再听" : why
    }
}

extension StreamingAudio: AudioStreamHandle {}
