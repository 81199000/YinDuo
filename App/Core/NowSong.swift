import AVFoundation
import Foundation

// 两核共用的「正在播的那一首」与音质读取（从 Cores/YinDuo/QishuiSource.swift、PlatformSources.swift 抽回）。

/// 边下边播的音频句柄：EffectPlayer 只认这几样，具体实现（音多的 StreamingAudio）在核心里。
protocol AudioStreamHandle: AnyObject {
    /// 整首写完
    var isComplete: Bool { get }
    /// 下载失败
    var failed: Bool { get }
    /// 已写好的帧数（按文件总长 / 采样率换算）
    func availableFrames(length: AVAudioFramePosition, rate: Double) -> AVAudioFramePosition
}

/// 播放取源时序日志（Xcode 控制台 / Console 里搜「YD 」）。
enum PlayTrace {
    static func note(_ s: String) { NSLog("YD %@", s + "\n") }   // 与 StreamingAudio.note 同一格式
}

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
    var stream: AudioStreamHandle? = nil
    /// 歌词还在取：先放歌，取到再补上（不让歌词拖慢起播）
    var lyricLater: Task<PlatformLyricText, Never>? = nil
    /// 封面还在落本地：先放歌，取到再补上（Apple Music 用：封面纯属界面，不堵出声）
    var coverLater: Task<URL?, Never>? = nil
    /// 外部播放（官方核心的 Apple Music）：音频由系统播放器渲染，`audio` 只是占位，真正的歌曲 id 在这里。
    var externalID: String? = nil
    var externalDuration: TimeInterval = 0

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

/// 非汽水平台的歌词三件套 + 选用规则。纯数据，test-lyric-translation.sh 直接编这一段。
struct PlatformLyricText: Sendable, Equatable {
    var lrc: String
    var words: String
    var translation: String
    static let empty = PlatformLyricText(lrc: "", words: "", translation: "")

    /// 走统一歌词的前提（统一闸门）：歌所在平台已登录（本地 / 未知来源不算平台），
    /// 且网易云已登录——翻译主要来自网易云 tlyric，未登录的平台一律不发请求。
    static func useBridge(provider: String, active: (String) -> Bool) -> Bool {
        let own = !["qishui", "netease", "qq", "kugou", "bodian"].contains(provider) || active(provider)
        return own && active("netease")
    }

    /// 桥接结果能用就用（有 LRC 或逐字）；全空 = nil，退回普通 LRC。
    static func pick(lrc: String, words: String, translation: String) -> PlatformLyricText? {
        let blank = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !blank(lrc) || !blank(words) else { return nil }
        return PlatformLyricText(lrc: lrc, words: words, translation: translation)
    }
}
