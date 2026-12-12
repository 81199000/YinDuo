import Foundation

/// 边下边播用的音源：远程地址 + （汽水才有的）解密钥匙 + 平台报的大小。
/// App 侧按顺序下载、（需要时）边下边解密，写进一个预先占好全长的本地文件，播放器读已经写好的部分。
public struct YDStreamSource: Sendable {
    public let url: URL
    /// 汽水加密音频的 AES 钥匙；nil = 明文，直接写盘
    public let key: Data?
    /// 平台报的字节数（0 = 不知道，以响应头为准）
    public let size: Int
    public let ext: String
    /// 同一份音频的稳定标识（CDN 签名每次都变，不能拿整条地址当键）；开头缓存按它存
    public let cacheKey: String
    public let agent: String
    /// 本家官方没给（没会员 / 风控），借的是哪家的音源（显示名）；nil = 本家自己的
    public var borrowedFrom: String? = nil
    /// 本家官方没给的原因
    public var officialReason: String? = nil
}

/// 汽水边下边解密（内部 QishuiStreamDecryptor 的公开包装）。只在一个线程里顺序用。
public final class YDStreamDecryptor: @unchecked Sendable {
    private let core: QishuiStreamDecryptor
    public init(key: Data) { core = QishuiStreamDecryptor(key: key) }
    /// 喂密文，吐明文（长度与已消化的密文一致，顺序写盘即可）。头还没收齐时吐空。
    public func feed(_ chunk: Data) throws -> Data { try core.feed(chunk) }
    /// 从已解密的开头接着解（开头必须是 boundary 截出来的）。
    public func resume(plainHead: Data) throws { try core.resume(plainHead: plainHead) }
    /// ≤ n 的最大采样边界。
    public func boundary(atOrBelow n: Int) -> Int { core.boundary(atOrBelow: n) }
    /// 已消化的密文 = 已吐出的明文长度。
    public var consumed: Int { core.consumed }
    /// 已解好的采样比例（0…1）；采样时长固定，等于已可播的时长比例。
    public var progress: Double { core.progress }
    public var headerReady: Bool { core.headerReady }
}

extension YDQishui {
    private static let streamAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"

    /// 边下边播：选好档位（与整首下载同一套选档规则），只返回地址和钥匙，不下载。
    public func streamSource(trackID: String, highQuality: Bool = false) async throws -> YDStreamSource {
        let r: QishuiMusicAPI.PlaybackResource
        do { r = try await QishuiMusicAPI.shared.streamResource(trackID: trackID, quality: highQuality ? nil : .exhigh) }
        catch QishuiError.previewOnly { throw YDError.previewOnly }
        guard let url = URL(string: r.url), url.scheme == "https" else { throw YDError.unavailable }
        let key = r.playAuth.isEmpty ? nil : try QishuiAudio.key(from: r.playAuth)
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        return YDStreamSource(url: url, key: key, size: r.size, ext: "m4a",
                              cacheKey: "qishui-\(trackID)-\(r.quality)-\(r.size)-\(path.hashValueStable)", agent: Self.streamAgent)
    }

    /// 用户点名的档位。
    public func streamSource(trackID: String, gear: String) async throws -> YDStreamSource {
        guard let hit = try await gearEntries(trackID: trackID).first(where: { $0.gear.key == gear }) else { throw YDError.unavailable }
        let key = hit.auth.isEmpty ? nil : try QishuiAudio.key(from: hit.auth)
        return YDStreamSource(url: hit.url, key: key, size: hit.gear.size, ext: "m4a",
                              cacheKey: "qishui-\(trackID)-\(gear)-\(hit.gear.size)", agent: Self.streamAgent)
    }
}

extension YDPlatforms {
    /// 网易云 / QQ / 酷狗 / 波点：只取地址不下载。本地文件（核心已有缓存）直接给文件地址（key 为 nil、size 0）。
    public func streamSource(_ song: YDSong) async throws -> YDStreamSource {
        let track = try track(song)
        let t = Date()
        // QQ / 网易云账号没会员、常被风控：官方问和换源同时开跑，官方不给就直接用换源结果，不再先等官方拒绝（省 0.5～1 秒）
        let borrow = Self.autoBorrow
        let parallel = borrow && (song.provider == "qq" || song.provider == "netease")
        let spare: Task<PlaybackSourceResolver.Resolution, Never>? = parallel
            ? Task { await PlaybackSourceResolver.resolve(track, official: .init(error: YDError.unavailable)) } : nil
        // 本家最近连着拒（没会员）：10 分钟内不再问官方，直接用换源
        let skip = parallel && !ownFree(song) && YDOfficialRefusals.shared.skip(song.provider)
        let official = skip ? PlaybackSourceResolver.Official(error: YDError.unavailable) : await officialURL(track, song.provider)
        if parallel, !skip {
            let ok = official.data?.url?.isEmpty == false && official.data?.freeTrialInfo == nil
            // 官方没报错但只给试听 / 不给地址（没会员最常见）也要记下原因，否则 10 分钟内跳过官方时胶囊只能写「放不了」
            let why = official.error.map { PlaybackFailure.describe($0) }
                ?? (official.data?.freeTrialInfo != nil ? String(localized: "仅提供试听片段，需要会员")
                    : NeteaseRefusal.describe(code: official.data?.code, fee: official.data?.fee ?? 0))
            YDOfficialRefusals.shared.record(song.provider, ok: ok, reason: ok ? nil : why)
        }
        let t1 = Date().timeIntervalSince(t)
        let officialOK = official.data?.url?.isEmpty == false && official.data?.freeTrialInfo == nil
        var resolution: PlaybackSourceResolver.Resolution
        if !borrow {
            // 不自动切换：本家官方给了完整地址才放，否则带上本家原因报放不了
            guard officialOK, let u = official.data?.url.flatMap({ track.playbackURL($0) }) else {
                let why = official.error.map { PlaybackFailure.describe($0) }
                    ?? (official.data?.freeTrialInfo != nil ? String(localized: "仅提供试听片段，需要会员")
                        : NeteaseRefusal.describe(code: official.data?.code, fee: official.data?.fee ?? 0))
                throw YDPlatformError.unavailable(why)
            }
            resolution = .init(url: u, data: official.data, failure: .init(platform: PlaybackSourceResolver.platformName(track), official: nil))
        } else if let spare, !officialOK {
            resolution = await spare.value
            if resolution.url == nil { resolution = await PlaybackSourceResolver.resolve(track, official: official) }
        } else {
            spare?.cancel()
            resolution = await PlaybackSourceResolver.resolve(track, official: official)
        }
        YDTiming.mark(String(format: "  %@ 官方取地址 %.2fs%@ 换源 %.2fs %@", song.provider, t1, skip ? "(跳过)" : "", Date().timeIntervalSince(t) - t1,
                             official.error.map { String(describing: $0) } ?? "ok"))
        guard let url = resolution.url else { throw YDPlatformError.unavailable(resolution.failure.message(for: track)) }
        if resolution.isTrial { throw YDError.previewOnly }
        let ext = ["flac", "mp3", "m4a", "ogg", "wav"].first { url.path.lowercased().hasSuffix($0) } ?? "mp3"
        // 键带上格式和档位：同一首不同档（Hi-Res / 无损）是不同文件，拼错开头会断流（大小不同再由 Content-Range 兜住）
        let tier = resolution.data.map { "\($0.level ?? "-")\($0.br)" } ?? resolution.unblock.map { "u\($0.id)\($0.quality?.rawValue ?? "-")" } ?? "-"
        var src = YDStreamSource(url: url, key: nil, size: 0, ext: ext,
                                 cacheKey: "\(song.id)-\(ext)-\(tier)", agent: "Mozilla/5.0")
        if let u = resolution.unblock {
            src.borrowedFrom = u.displayName
            // 按官方实际返回说原因：报错 > 只给试听 > 网易云拒绝码；跳过官方时用上次记下的原因
            let own = official.error.flatMap { e -> String? in
                if case YDError.unavailable = e { return nil }
                return PlaybackFailure.describe(e)
            } ?? (official.data?.freeTrialInfo != nil ? String(localized: "仅提供试听片段，需要会员")
                  : official.data.map { NeteaseRefusal.describe(code: $0.code, fee: $0.fee) })
            src.officialReason = skip ? (YDOfficialRefusals.shared.lastReason(song.provider) ?? own) : (own ?? resolution.failure.official)
            NSLog("YD 借源 %@ ← %@ 原因=%@", song.provider, u.displayName, src.officialReason ?? "nil")
        }
        return src
    }
}

/// 本家官方连着拒 3 次 → 10 分钟内跳过官方直接换源（之后再问一次看会员恢复没）
final class YDOfficialRefusals: @unchecked Sendable {
    static let shared = YDOfficialRefusals()
    private let lock = NSLock()
    private var streak: [String: Int] = [:]
    private var since: [String: Date] = [:]
    func skip(_ p: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard (streak[p] ?? 0) >= 3, let d = since[p] else { return false }
        if Date().timeIntervalSince(d) > 600 { streak[p] = 2; return false }
        return true
    }
    private var reasons: [String: String] = [:]
    func lastReason(_ p: String) -> String? { lock.lock(); defer { lock.unlock() }; return reasons[p] }
    func record(_ p: String, ok: Bool, reason: String?) {
        lock.lock(); defer { lock.unlock() }
        if ok { streak[p] = 0; return }
        if let reason { reasons[p] = reason }
        streak[p, default: 0] += 1
        if streak[p]! >= 3 { since[p] = Date() }
    }
}

/// 起播计时（App 接到自己的日志文件）
public enum YDTiming {
    nonisolated(unsafe) public static var log: (@Sendable (String) -> Void)?
    static func mark(_ s: String) { log?(s) }
}

extension String {
    /// 跨进程稳定的短哈希（FNV-1a），给缓存文件名用。
    var hashValueStable: String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}
