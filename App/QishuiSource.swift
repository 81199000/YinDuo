import AVFoundation
import CodaCore
import Foundation

/// 正在播的那一首歌（本地内置 或 汽水音乐）。
struct NowSong {
    var title: String
    var artist: String
    var coverURL: URL?
    var audio: URL
    var lrc: String
    /// 逐字时间轴（YRC），没有 = 空
    var words: String = ""
    /// 翻译（LRC），没有 = 空
    var translation: String = ""
    /// 边下边播：audio 还在写（下完前别拿去复制 / 存下载）
    var stream: StreamingAudio? = nil
    /// 歌词还在取：先放歌，取到再补上（不让歌词拖慢起播）
    var lyricLater: Task<PlatformLyricText, Never>? = nil

    /// 音频好了以后歌词最多再等这么久，过了先放歌、歌词后补
    static let lyricGrace: UInt64 = 250_000_000

    /// 等歌词：grace 内到了就用，否则返回 nil（调用方把 task 挂到 lyricLater）
    /// 注意不能用 TaskGroup：组退出要等所有子任务，`await t.value` 不响应取消 → 等于等歌词取完
    static func lyricSoon(_ t: Task<PlatformLyricText, Never>) async -> PlatformLyricText? {
        final class Once: @unchecked Sendable {
            let lock = NSLock(); var done = false
            func take() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
        }
        let once = Once()
        return await withCheckedContinuation { (c: CheckedContinuation<PlatformLyricText?, Never>) in
            Task { let v = await t.value; if once.take() { c.resume(returning: v) } }
            Task { try? await Task.sleep(nanoseconds: lyricGrace); if once.take() { c.resume(returning: nil) } }
        }
    }
}

/// 从实际下载到的音频文件读出音质（格式 / 码率 / 采样率 / 位深），不靠平台自报。
enum AudioFileQuality {
    static func label(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        guard let file = try? AVAudioFile(forReading: url) else { return ext.uppercased() }
        let fmt = file.fileFormat
        let rate = fmt.sampleRate
        let bits = (fmt.settings[AVLinearPCMBitDepthKey] as? Int) ?? 0
        let seconds = Double(file.length) / max(rate, 1)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let kbps = seconds > 0 ? Int(Double(bytes) * 8 / seconds / 1000) : 0
        let lossless = ["flac", "alac", "wav", "ape"].contains(ext) || fmt.streamDescription.pointee.mFormatID == kAudioFormatFLAC
        let khz = rate.truncatingRemainder(dividingBy: 1000) == 0 ? String(Int(rate / 1000)) : String(format: "%.1f", rate / 1000)
        if lossless {
            let hires = rate > 48_000 || bits > 16
            return (hires ? "Hi-Res " : "无损 ") + (bits > 0 ? "\(bits)bit/" : "") + "\(khz)k"
        }
        let tier = kbps >= 256 ? "极高" : kbps >= 160 ? "较高" : "标准"
        return "\(tier) \(kbps)k"
    }
}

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
                got.stream?.borrowed = (PlatformBrand.name(p), original.localizedDescription)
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
