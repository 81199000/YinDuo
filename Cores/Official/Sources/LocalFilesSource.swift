import AVFoundation
import Foundation

/// 本地文件音源：扫描一个文件夹里的音频。
/// 文件夹来自两处：App 自己的 Documents（iTunes 文件共享 / 「文件」App 拷进来），
/// 或用户在「文件」App 里选的任意文件夹（保存为 security-scoped 书签，重启后仍可访问）。
@MainActor
final class LocalFilesSource: MusicSource {
    static let sourceID = "local"
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "caf", "opus", "ogg"]

    let id = LocalFilesSource.sourceID
    var displayName: String { "本机文件" }
    var isReady: Bool { true }

    private var cache: [Track] = []
    private var cachedFiles: [String: URL] = [:]
    private var scanned = false

    /// 用户授权的文件夹书签。
    private static let bookmarksKey = "localFolderBookmarks"

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static func addFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        var all = UserDefaults.standard.array(forKey: bookmarksKey) as? [Data] ?? []
        if !all.contains(data) { all.append(data) }
        UserDefaults.standard.set(all, forKey: bookmarksKey)
    }

    static func folders() -> [URL] {
        var out = [documents]
        for data in UserDefaults.standard.array(forKey: bookmarksKey) as? [Data] ?? [] {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) { out.append(u) }
        }
        return out
    }

    static func removeAllFolders() { UserDefaults.standard.removeObject(forKey: bookmarksKey) }

    /// 重新扫描（添加文件夹或拷了新歌后调用）。
    func rescan() async {
        let folders = Self.folders()
        let result = await Task.detached(priority: .utility) { () -> ([Track], [String: URL]) in
            var tracks: [Track] = []
            var files: [String: URL] = [:]
            for folder in folders {
                let scoped = folder.startAccessingSecurityScopedResource()
                defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let url as URL in walker where Self.audioExtensions.contains(url.pathExtension.lowercased()) {
                    let tid = WarmName.safe(url.path)
                    let meta = await Self.readMeta(url)
                    tracks.append(Track(sourceID: Self.sourceID, trackID: tid, title: meta.title, artist: meta.artist,
                                        album: meta.album, coverURL: nil, duration: meta.duration, trackNumber: meta.number))
                    files[tid] = url
                }
            }
            return (tracks, files)
        }.value
        cache = result.0.sorted { ($0.artist, $0.album, $0.trackNumber, $0.title) < ($1.artist, $1.album, $1.trackNumber, $1.title) }
        cachedFiles = result.1
        scanned = true
    }

    private func ensureScanned() async { if !scanned { await rescan() } }

    nonisolated private static func readMeta(_ url: URL) async -> (title: String, artist: String, album: String, duration: Double, number: Int) {
        let asset = AVURLAsset(url: url)
        var title = "", artist = "", album = "", number = 0
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey?.rawValue, let v = try? await item.load(.stringValue) else { continue }
                switch key {
                case "title": title = v
                case "artist": artist = v
                case "albumName": album = v
                default: break
                }
            }
        }
        if let items = try? await asset.load(.metadata) {
            for item in items where item.identifier == .id3MetadataTrackNumber || item.identifier == .iTunesMetadataTrackNumber {
                if let s = try? await item.load(.stringValue), let n = Int(s.split(separator: "/").first ?? "") { number = n }
            }
        }
        let dur = (try? await asset.load(.duration).seconds) ?? 0
        if title.isEmpty { title = url.deletingPathExtension().lastPathComponent }
        return (title, artist.isEmpty ? "未知歌手" : artist, album, dur.isFinite ? dur : 0, number)
    }

    // MARK: MusicSource

    func search(_ query: String, limit: Int) async throws -> [Track] {
        await ensureScanned()
        let q = query.lowercased()
        return Array(cache.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q) }.prefix(limit))
    }

    func randomTracks(limit: Int) async throws -> [Track] {
        await ensureScanned()
        return Array(cache.shuffled().prefix(limit))
    }

    func artists() async throws -> [ArtistRef] {
        await ensureScanned()
        return Dictionary(grouping: cache, by: \.artist).map { name, ts in
            ArtistRef(id: name, sourceID: id, name: name, coverURL: nil, albumCount: Set(ts.map(\.album)).count)
        }.sorted { $0.name < $1.name }
    }

    func albums(of artist: ArtistRef) async throws -> [AlbumRef] {
        await ensureScanned()
        return Dictionary(grouping: cache.filter { $0.artist == artist.name }, by: \.album).map { name, ts in
            AlbumRef(id: artist.name + "\u{1}" + name, sourceID: id, title: name.isEmpty ? "未知专辑" : name,
                     artist: artist.name, coverURL: nil, year: 0, trackCount: ts.count)
        }.sorted { $0.title < $1.title }
    }

    func tracks(of album: AlbumRef) async throws -> [Track] {
        await ensureScanned()
        let parts = album.id.components(separatedBy: "\u{1}")
        guard parts.count == 2 else { return [] }
        return cache.filter { $0.artist == parts[0] && $0.album == parts[1] }
    }

    func allTracks() async -> [Track] { await ensureScanned(); return cache }

    func prepare(_ track: Track) async throws -> NowSong {
        await ensureScanned()
        guard let url = cachedFiles[track.trackID] else { throw SourceError.fileMissing }
        // 沙盒外的文件夹要开着访问权限再拷一份进临时目录，播放期间不依赖权限
        let scoped = Self.folders().contains { url.path.hasPrefix($0.path) && $0.startAccessingSecurityScopedResource() }
        defer { if scoped { Self.folders().forEach { $0.stopAccessingSecurityScopedResource() } } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("PondPlayer-Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let dest = tmp.appendingPathComponent(track.trackID + "." + url.pathExtension.lowercased())
        if !FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.copyItem(at: url, to: dest) }
        async let cover = Self.embeddedCover(url: dest, key: track.trackID)
        return NowSong(title: track.title, artist: track.artist, coverURL: await cover, audio: dest, lrc: Self.sidecarLyrics(for: url))
    }

    /// 同目录同名 .lrc。
    private static func sidecarLyrics(for audio: URL) -> String {
        let lrc = audio.deletingPathExtension().appendingPathExtension("lrc")
        return (try? String(contentsOf: lrc, encoding: .utf8)) ?? ""
    }

    /// 内嵌封面 → 临时 jpg。
    nonisolated private static func embeddedCover(url: URL, key: String) async -> URL? {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(key).jpg")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in items where item.commonKey?.rawValue == "artwork" {
            if let data = try? await item.load(.dataValue), !data.isEmpty { try? data.write(to: dest); return dest }
        }
        return nil
    }
}
