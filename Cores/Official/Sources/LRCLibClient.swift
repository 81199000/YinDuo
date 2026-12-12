import Foundation

/// 开放歌词库 LRCLIB（https://lrclib.net）客户端：只用来给「自己没有歌词」的来源（Apple Music）补带时间轴的歌词。
/// 免费、无需密钥；按文档要求带 User-Agent 标明客户端，请求一首一发、结果缓存在本机，不会批量抓取。
enum LRCLibClient {
    private static let userAgent = "PondPlayer/0.1 (iOS)"
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 8
        c.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: c)
    }()

    struct Result: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    /// 取同步歌词（LRC 文本）。没有时间轴的纯文本歌词不用（无法对时，显示出来会错位）。
    static func syncedLyrics(title: String, artist: String, album: String, duration: TimeInterval) async -> String {
        let key = "lrclib-\(WarmName.safe("\(artist)|\(title)|\(Int(duration))"))"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key + ".lrc")
        if let cached = try? String(contentsOf: file, encoding: .utf8) { return simplified(cached) }

        // 1) 精确匹配：歌名 + 歌手 + 专辑 + 时长（库里同一首歌常有多个版本，时长能挑对）
        if let r = await get("/api/get", [("track_name", title), ("artist_name", artist),
                                           ("album_name", album), ("duration", String(Int(duration.rounded())))]),
           let lrc = r.syncedLyrics, !lrc.isEmpty {
            try? lrc.write(to: file, atomically: true, encoding: .utf8)
            return simplified(lrc)
        }
        // 2) 搜索兜底：挑时长最接近（±3 秒内）且有同步歌词的一条
        if let list = await search(title: title, artist: artist) {
            let hit = list
                .filter { ($0.syncedLyrics?.isEmpty == false) && abs(($0.duration ?? 0) - duration) <= 3 }
                .min { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
            if let lrc = hit?.syncedLyrics {
                try? lrc.write(to: file, atomically: true, encoding: .utf8)
                return simplified(lrc)
            }
        }
        return ""
    }


    /// 只按歌名搜（歌手名对不上时用：中国区把外国歌手显示成中文译名）。
    /// 防错配：歌名规整后必须一致、时长 ±2 秒、歌手名至少和其中一个写法对得上。
    static func byTitle(titles: [String], artists: [String], duration: TimeInterval) async -> String {
        guard duration > 0 else { return "" }
        let key = "lrclib-t-\(WarmName.safe("\(artists.joined(separator: "/"))|\(titles.joined(separator: "/"))|\(Int(duration))"))"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key + ".lrc")
        if let cached = try? String(contentsOf: file, encoding: .utf8) { return simplified(cached) }
        let wantArtists = Set(artists.flatMap(artistParts).filter { !$0.isEmpty })
        var queries: [String] = []
        for t in titles { for q in [t, stripBrackets(t)] where !q.isEmpty && !queries.contains(q) { queries.append(q) } }
        let wantTitles = Set(queries.map(norm))
        for q in queries {
            guard let data = await fetch("/api/search", [("track_name", q)]),
                  let list = try? JSONDecoder().decode([Result].self, from: data) else { continue }
            let hit = list.filter { r in
                guard let lrc = r.syncedLyrics, !lrc.isEmpty, let d = r.duration, abs(d - duration) <= 2 else { return false }
                guard wantTitles.contains(norm(r.trackName ?? "")) || wantTitles.contains(norm(stripBrackets(r.trackName ?? ""))) else { return false }
                let got = Set(artistParts(r.artistName ?? ""))
                return got.contains { g in wantArtists.contains { w in g == w || (min(g.count, w.count) >= 3 && (g.contains(w) || w.contains(g))) } }
            }.min { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
            if let lrc = hit?.syncedLyrics {
                try? lrc.write(to: file, atomically: true, encoding: .utf8)
                return simplified(lrc)
            }
        }
        return ""
    }

    /// 简体 → 繁体（查社区歌词库用；含假名的不动）。
    static func traditional(_ s: String) -> String {
        if s.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) { return s }
        return s.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? s
    }

    /// 去掉「(Live)」「[Remastered]」「（伴奏）」这类后缀。
    static func stripBrackets(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*[\(\[（【][^\)\]）】]*[\)\]）】]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+-\s+.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// 比较用：小写、繁转简、去空格和标点。
    static func norm(_ s: String) -> String {
        let t = (s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s).lowercased()
        return String(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// 「谭咏麟 & 刘德华」「A feat. B」→ 每个人一项。
    static func artistParts(_ s: String) -> [String] {
        s.replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.?|with|and|x)\s+"#, with: "&", options: .regularExpression)
            .split(whereSeparator: { "&,，、/;".contains($0) }).map { norm(String($0)) }.filter { !$0.isEmpty }
    }

    /// 社区歌词里中文多是繁体：转成简体显示。含日文假名的不动（汉字转了会改坏日文），纯外文本来就不受影响。
    static func simplified(_ lrc: String) -> String {
        let hasKana = lrc.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        if hasKana { return lrc }
        return lrc.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? lrc
    }

    private static func get(_ path: String, _ q: [(String, String)]) async -> Result? {
        guard let data = await fetch(path, q) else { return nil }
        return try? JSONDecoder().decode(Result.self, from: data)
    }

    private static func search(title: String, artist: String) async -> [Result]? {
        guard let data = await fetch("/api/search", [("track_name", title), ("artist_name", artist)]) else { return nil }
        return try? JSONDecoder().decode([Result].self, from: data)
    }

    private static func fetch(_ path: String, _ q: [(String, String)]) async -> Data? {
        var c = URLComponents(string: "https://lrclib.net" + path)
        c?.queryItems = q.filter { !$0.1.isEmpty }.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = c?.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
