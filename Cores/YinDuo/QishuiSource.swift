import AVFoundation
import CodaCore
import Foundation

/// 汽水音乐：搜歌 → 拿解密好的本地音频 + 歌词。
@MainActor
enum QishuiSource {
    /// true = 要平台给的最高音质（无损 / Hi-Res，起播慢）；false = 极高 320k（起播快）。
    static var highQuality: Bool { UserDefaults.standard.bool(forKey: "qishuiHQ") }

    /// 用户点名的汽水档位（medium/higher/highest/lossless/hi_res/spatial…）；空 = 自动（极高或最高）。
    static var gear: String { UserDefaults.standard.string(forKey: "qishuiGear") ?? "" }

    static func audioFile(_ song: YDSong) async throws -> StreamPick {
        let gear = gear, hq = highQuality, id = song.trackID
        if StreamPlay.enabled {
            do {
                if !gear.isEmpty, let s = try? await StreamingAudio.open(song: song, variant: "g-" + gear,
                                                                          resolve: { try await YDQishui.shared.streamSource(trackID: id, gear: gear) }) {
                    return .init(url: s.url, stream: s)
                }
                let s = try await StreamingAudio.open(song: song, variant: hq ? "hq" : "320",
                                                      resolve: { try await YDQishui.shared.streamSource(trackID: id, highQuality: hq) })
                return .init(url: s.url, stream: s)
            } catch is CancellationError { throw CancellationError() }
            catch YDError.previewOnly { throw YDError.previewOnly }
            catch { StreamingAudio.note("qishui \(song.title) 退回整首：\(error)") }
        }
        if !gear.isEmpty, let file = try? await YDQishui.shared.playableFile(trackID: song.trackID, gear: gear) { return .init(url: file) }
        return .init(url: try await YDQishui.shared.playableFile(trackID: song.trackID, highQuality: highQuality))
    }

    static func load(_ song: YDSong) async throws -> NowSong {
        let lyricTask = Task { () -> PlatformLyricText in
            let b = await YDLyrics.load(song)
            return PlatformLyricText(lrc: b.lrc, words: b.words, translation: b.translation)
        }
        async let audio = StreamingAudio.$owner.withValue(StreamingAudio.owner ?? song.id) { try await qishuiFallbackAudio(song) }
        let t0 = Date()
        let cover = await cacheCover(song.coverURL)
        let tc = Date().timeIntervalSince(t0)
        defer { StreamingAudio.note(String(format: "  qishui 封面 %.2fs 总 %.2fs", tc, Date().timeIntervalSince(t0))) }
        let a: StreamPick
        do { a = try await audio } catch { lyricTask.cancel(); throw error }
        let l = await NowSong.lyricSoon(lyricTask)
        return NowSong(title: song.title, artist: song.artist, coverURL: cover, audio: a.url,
                       lrc: l?.lrc ?? "", words: l?.words ?? "", translation: l?.translation ?? "",
                       stream: a.stream, lyricLater: l == nil ? lyricTask : nil)
    }

    /// 汽水拿不到整曲（无完整音频 / 只给试听 / 请求被拒）时，去已登录的网易云、QQ、酷狗、波点找同一首。
    /// 必须「歌名 + 歌手」都对上才用，宁可放不了也不放成别人唱的版本（翻唱多，同名不同歌手很常见）。
    static func qishuiFallbackAudio(_ song: YDSong) async throws -> StreamPick {
        let tFallback = Date()
        do { return try await audioFile(song) } catch is CancellationError { throw CancellationError() } catch {
            let original = error
            StreamingAudio.note(String(format: "%@ 汽水失败 %.2fs：%@", song.title, Date().timeIntervalSince(tFallback), String(describing: error)))
            let others = PlatformBrand.order.filter { $0 != "qishui" && YDAggCore.shared.isActive($0) }
            NSLog("YD qishuiFallback %@ - %@ 汽水失败：%@，试 %@", song.title, song.artist, String(describing: error), others.joined(separator: ","))
            let title = qishuiFallbackKey(song.title)
            let artists = song.artist.split(whereSeparator: { "/,&、，".contains($0) }).map { qishuiFallbackKey(String($0)) }.filter { !$0.isEmpty }
            for p in others {
                try Task.checkCancellation()
                let ts = Date()
                guard let hits = try? await YDPlatforms.shared.search(p, "\(song.title) \(song.artist)", limit: 8) else { continue }
                StreamingAudio.note(String(format: "  搜%@ %.2fs", p, Date().timeIntervalSince(ts)))
                let same = hits.filter { qishuiFallbackKey($0.title) == title }
                let pick = same.first { h in let a = qishuiFallbackKey(h.artist); return artists.contains { a.contains($0) } }
                guard let pick, let got = try? await PlatformSources.audio(pick) else { continue }
                (got.stream as? StreamingAudio)?.borrowed = (PlatformBrand.name(p), original.localizedDescription)
                StreamingAudio.note(String(format: "%@ 汽水换源到%@ 总计 %.2fs", song.title, p, Date().timeIntervalSince(tFallback)))
                NSLog("YD qishuiFallback 用%@：%@ - %@", p, pick.title, pick.artist)
                return got
            }
            throw original
        }
    }

    /// 比对用：去括号注释、空白、大小写。
    static func qishuiFallbackKey(_ s: String) -> String {
        var t = s.lowercased()
        for (o, c) in [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")] {
            while let a = t.range(of: o), let b = t.range(of: c, range: a.upperBound..<t.endIndex) { t.removeSubrange(a.lowerBound..<b.upperBound) }
        }
        return t.filter { !$0.isWhitespace && !"-·・.'’".contains($0) }
    }

    /// 封面落到本地（上半屏虚化背景只读本地文件）。
    private static func cacheCover(_ url: URL?) async -> URL? {
        guard let url else { return nil }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(abs(url.absoluteString.hashValue)).jpg")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let (data, _) = try? await URLSession.shared.data(from: CoverHD.url(url)) else { return nil }
        try? data.write(to: dest)
        return dest
    }
}
