import Foundation

// 音多 → 池音 的歌单中转：一份「歌名 + 歌手 + 专辑」的 JSON 文件，用户经系统分享存到「文件」（可选 iCloud Drive），
// 池音用系统文件选择器读入。只放歌曲信息，不放任何平台的登录凭据；跟两个 App 谁签名无关。

/// 清单里的一首歌（只记「是什么」，不记怎么播放）
struct TasteSong: Codable, Hashable, Sendable {
    var title: String
    var artist: String
    var album: String = ""
    var isrc: String?

    enum CodingKeys: String, CodingKey { case title, artist, album, isrc }
    init(title: String, artist: String, album: String = "", isrc: String? = nil) {
        self.title = title; self.artist = artist; self.album = album; self.isrc = isrc
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        artist = (try? c.decode(String.self, forKey: .artist)) ?? ""
        album = (try? c.decode(String.self, forKey: .album)) ?? ""
        isrc = try? c.decode(String.self, forKey: .isrc)
    }
}

/// 一份歌单（喜欢 / 创建 / 收藏）
struct TasteList: Codable, Hashable, Sendable, Identifiable {
    /// 来源标识，如 "喜欢·网易云"，同名覆盖
    var id: String
    var name: String
    var songs: [TasteSong]
    /// 分组，导出页和导入页都按它分段：我的 / 融合推荐 / 各平台推荐 / 排行榜。旧文件没有这一项，读成「歌单」
    var group: String = "歌单"
    /// 来自哪个平台（网易云 / QQ 音乐 / 汽水 …），融合类没有
    var platform: String = ""

    enum CodingKeys: String, CodingKey { case id, name, songs, group, platform }
    init(id: String, name: String, songs: [TasteSong], group: String = "歌单", platform: String = "") {
        self.id = id; self.name = name; self.songs = songs; self.group = group; self.platform = platform
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        songs = try c.decode([TasteSong].self, forKey: .songs)
        group = (try? c.decode(String.self, forKey: .group)) ?? "歌单"
        platform = (try? c.decode(String.self, forKey: .platform)) ?? ""
    }
}

/// 分组的固定顺序（导出页、导入页一致）
enum TasteGroup {
    static let order = ["我的喜欢", "我的歌单", "收藏专辑", "融合推荐", "各平台推荐", "排行榜"]
    static func rank(_ g: String) -> Int { order.firstIndex(of: g) ?? order.count }
}

struct TasteSnapshot: Codable, Sendable {
    var lists: [TasteList]
    var updatedAt: Date
    /// 写入方（音多 / 池音），排错用
    var writer: String
}

enum TasteSync {
    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { "这个文件读不了，请选音多导出的「音多歌单-….json」" }
    }

    /// 写成临时文件，返回路径，供系统分享。
    /// 文件名带来源和导出时间（如「音多歌单-汽水音乐-20261215-1130.json」），每次导出各是各的，不互相覆盖。
    static func export(_ lists: [TasteList], writer: String, source: String = "") throws -> URL {
        let snap = TasteSnapshot(lists: lists, updatedAt: Date(), writer: writer)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(snap)
        let name = fileName(source: source, date: snap.updatedAt)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        // 同时存一份到 App 自己的文档目录：「文件 › 我的 iPhone › 音多」里随时能找到，不依赖分享面板
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? data.write(to: docs.appendingPathComponent(name), options: .atomic)
        }
        return url
    }

    static func fileName(source: String, date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmm"
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|")
        let src = source.components(separatedBy: bad).joined().trimmingCharacters(in: .whitespaces)
        return (src.isEmpty ? "音多歌单-" : "音多歌单-\(src)-") + f.string(from: date) + ".json"
    }

    /// 读用户选的文件（来自文件选择器，需要安全作用域）
    static func read(_ url: URL) throws -> TasteSnapshot {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let snap = try? dec.decode(TasteSnapshot.self, from: data) else { throw Failure.unreadable }
        return snap
    }
}
