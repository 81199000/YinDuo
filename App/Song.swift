import AVFoundation
import Combine
import CoreText
import MediaPlayer
import UIKit
import Foundation

/// 一行带时间轴的歌词。`end` = 下一条时间戳（含空行），即这一行"唱完"的时刻。
struct LyricLine: Identifiable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
    /// 汽水给的逐字时间轴（有就按它点亮，和汽水 App 唱到哪亮到哪一致）；空 = 只有整句时间，按时长均分
    var words: [LyricWord] = []
    /// 这一句的翻译（没有 = nil）
    var translation: String?

    /// 唱到哪：0…1（按字数算，跟 KaraokeText 的遮罩宽度对应）
    func progress(at t: Double) -> Double {
        guard !words.isEmpty else {
            return min(max((t - start) / max(0.6, (end - start) * 0.92), 0), 1)
        }
        var sung = 0.0, total = 0.0
        for w in words {
            let n = Double(w.text.count)
            total += n
            if t >= w.start + w.dur { sung += n } else if t > w.start { sung += n * (t - w.start) / max(w.dur, 0.01) }
        }
        return total > 0 ? min(1, sung / total) : 0
    }
}

struct LyricWord {
    let start: Double
    let dur: Double
    let text: String
}

/// 逐字歌词（YRC）：每行 `[行起ms,行长ms](字起ms,字长ms,0)字…`，毫秒都是绝对时间。
enum YRC {
    static func parse(_ src: String) -> [LyricLine] {
        let head = try! NSRegularExpression(pattern: #"^\[(\d+),(\d+)\]"#)
        let word = try! NSRegularExpression(pattern: #"\((\d+),(\d+),\d+\)([^(]*)"#)
        var rows: [(Double, Double, [LyricWord])] = []
        for raw in src.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let ns = line as NSString
            guard let h = head.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let ls = (Double(ns.substring(with: h.range(at: 1))) ?? 0) / 1000
            let ld = (Double(ns.substring(with: h.range(at: 2))) ?? 0) / 1000
            let ws = word.matches(in: line, range: NSRange(location: h.range.length, length: ns.length - h.range.length)).map {
                LyricWord(start: (Double(ns.substring(with: $0.range(at: 1))) ?? 0) / 1000,
                          dur: (Double(ns.substring(with: $0.range(at: 2))) ?? 0) / 1000,
                          text: ns.substring(with: $0.range(at: 3)))
            }
            let text = ws.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            rows.append((ls, ld, ws))
        }
        rows.sort { $0.0 < $1.0 }
        var out: [LyricLine] = []
        for (i, r) in rows.enumerated() {
            let sungOut = max(r.0 + r.1, r.2.last.map { $0.start + $0.dur } ?? r.0)
            // 最后一个字唱完就落水；下一句紧接着开唱的话最晚在它开唱时让位
            var end = sungOut + 0.12
            if i + 1 < rows.count { end = min(end, max(r.0 + 0.3, rows[i + 1].0)) }
            out.append(LyricLine(id: out.count, start: r.0, end: end,
                                 text: r.2.map(\.text).joined().trimmingCharacters(in: .whitespaces), words: r.2))
        }
        return out
    }
}

enum LRC {
    static func parse(_ src: String, duration: Double) -> [LyricLine] {
        var stamps: [(Double, String)] = []
        // 一行可以有多个时间戳（副歌复用）：[00:12.30][01:40.10]歌词；[offset:+300] 整体偏移（毫秒，正数 = 提前）
        let stampRE = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:[.:]\d+)?)\]"#)
        var offset = 0.0
        if let m = src.range(of: #"\[offset:\s*([+-]?\d+)\s*\]"#, options: .regularExpression) {
            offset = (Double(src[m].filter { "+-0123456789".contains($0) }) ?? 0) / 1000
        }
        for raw in src.split(whereSeparator: \.isNewline) {
            var rest = String(raw).trimmingCharacters(in: .whitespaces)
            var times: [Double] = []
            // 行首连续的时间戳逐个剥掉（每轮都是新 String，索引只在自己身上用）
            while let m = stampRE.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)),
                  m.range.location == 0,
                  let mm = Range(m.range(at: 1), in: rest), let ss = Range(m.range(at: 2), in: rest),
                  let whole = Range(m.range, in: rest) {
                let sec = Double(rest[ss].replacingOccurrences(of: ":", with: ".")) ?? 0
                times.append((Double(rest[mm]) ?? 0) * 60 + sec - offset)
                rest = String(rest[whole.upperBound...])
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { stamps.append((max(0, t), text)) }
        }
        stamps.sort { $0.0 < $1.0 }
        var out: [LyricLine] = []
        for (i, s) in stamps.enumerated() where !s.1.isEmpty {
            var end = i + 1 < stamps.count ? stamps[i + 1].0 : min(duration, s.0 + 6)
            // 下一句开唱前 1.2 秒这一行就开始坠落让位，下一句才能提前到位（不等唱完一半才换）
            if let next = stamps[(i + 1)...].first(where: { !$0.1.isEmpty }) {
                end = min(end, max(s.0 + 0.8, next.0 - 1.2))
            }
            out.append(LyricLine(id: out.count, start: s.0, end: end, text: s.1))
        }
        return out
    }
}

/// 翻译对行：翻译是 LRC（时间戳已由核心对到原句上），每行挂到开唱时间最接近的原句上（±0.6 秒内）。
enum LyricTranslation {
    static func attach(_ translation: String, to lines: [LyricLine]) -> [LyricLine] {
        let rows = LRC.parse(translation, duration: .greatestFiniteMagnitude)
        guard !rows.isEmpty, !lines.isEmpty else { return lines }
        var out = lines
        for row in rows {
            guard let k = out.indices.min(by: { abs(out[$0].start - row.start) < abs(out[$1].start - row.start) }),
                  abs(out[k].start - row.start) <= 0.6, out[k].translation == nil else { continue }
            out[k].translation = row.text
        }
        return out
    }
}

/// 播放器：本地 mp3 / 汽水音乐 + LRC + 播放队列。音量包络喂给鱼池做水面轻颤。
@MainActor
final class SongPlayer: NSObject, ObservableObject {
    /// 全 App 只有这一个播放器（界面、CarPlay、手表都用它）
    static let shared = SongPlayer()
    @Published private(set) var title: String
    @Published private(set) var artist: String
    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var cover: URL?
    @Published private(set) var isPlaying = false
    /// App 在前台（进后台 = 只放音频，所有画面动画停）
    @Published var onScreen = true
    /// 画面要不要动：在放歌 且 App 在前台
    var animating: Bool { isPlaying && onScreen }
    /// 正在取音源时显示的提示（nil = 空闲）。
    @Published private(set) var loadingText: String?
    @Published private(set) var errorText: String?
    /// 播放队列（汽水推荐流 / 搜索结果）；空 = 只放内置那首。
    @Published private(set) var queue: [CoreSong] = []
    @Published private(set) var index = 0
    @Published private(set) var sourceName = ""
    /// 播放方式：顺序 / 随机 / 单曲循环（底栏滚筒长按菜单里切，记住上次选的）
    @Published private(set) var playMode: PlayMode = PlayMode(rawValue: UserDefaults.standard.string(forKey: PlayMode.storageKey) ?? "") ?? .order
    /// 切到随机前后面那段的原顺序，切回顺序时还原（只还原还在队列里的）
    private var orderBeforeShuffle: [String]?
    /// 当前歌曲详情（作词作曲 / 计数 / 是否喜欢 / 分享链接），汽水歌才有。
    @Published private(set) var info: CoreTrackInfo?
    /// 当前音频文件的实际音质。
    @Published private(set) var qualityLabel = ""
    /// 从歌词里读到的作词 / 作曲（平台详情没给时兜底）。
    @Published private(set) var lyricCredits = (lyricist: "", composer: "")
    @Published var liked = false
    /// 当前这首账号能拿到的档位（含沉浸环绕声等音效档）。
    @Published private(set) var gears: [CoreGear] = []
    private var pendingSeek: Double?
    /// 当前装进播放器的是哪首（换音质重取同一首时不清空档位 / 详情，面板不闪）。
    private var loadedID: String?
    /// 换音质重取同一首中（面板里的档位列表保持不动）。
    @Published private(set) var reloading = false
    private var player: EffectPlayer?
    private let engine = EffectPlayer()
    /// 当前这首交给核心的外部播放器（官方核心的 Apple Music，系统进程渲染）；音多核心恒为 false。
    @Published private(set) var isExternal = false
    private var externalDuration: Double = 0
    /// 外部播放没有播完回调：连续几次看到停在尾巴上才算播完。
    private var externalEndSeen = 0
    /// 选中的汽水音效（"" = 关；intelligent / 360_all / bass_enhance …），同一时间只开一个。
    @Published var effectKey = UserDefaults.standard.string(forKey: "qishuiFX") ?? "" { didSet { UserDefaults.standard.set(effectKey, forKey: "qishuiFX"); applyEffects() } }
    /// 外放增强（扬声器播放时生效）。
    @Published var speakerBoost = UserDefaults.standard.bool(forKey: "speakerFX") { didSet { UserDefaults.standard.set(speakerBoost, forKey: "speakerFX"); applyEffects() } }
    /// 当前是不是扬声器外放。
    @Published private(set) var onSpeaker = true
    /// 汽水下发的全部音效 / 当前这首歌单独调校的智能音效。
    @Published private(set) var effectCatalog: CoreEffectCatalog?
    @Published private(set) var smartEffect: CoreEffectPreset?
    /// 用户均衡器（10 段 dB）与预设名。
    @Published var eqGains: [Float] = (UserDefaults.standard.array(forKey: "eqGains") as? [Float]) ?? EQPreset.flat.gains { didSet { UserDefaults.standard.set(eqGains, forKey: "eqGains"); engine.applyUserEQ(eqGains) } }
    @Published var eqPreset: String = UserDefaults.standard.string(forKey: "eqPreset") ?? EQPreset.flat.rawValue { didSet { UserDefaults.standard.set(eqPreset, forKey: "eqPreset") } }
    private var level: Float = 0
    private var feed: CoreFeedCursor?
    /// 推荐流换代计数：playFeed / playList 换来源时 +1，用来丢掉旧流迟到的结果。
    private var feedGen = 0
    private var feedLoadingGen = -1
    private var feedLoading = false
    private var prepared: [String: Task<NowSong, Error>] = [:]
    private var playTask: Task<Void, Never>?
    /// 外部播放（Apple Music）的加载任务：只留最新一个，切歌时取消旧的——否则两首同时抢系统播放器队列，互相打断后各自重试，一等就是十几秒。
    private var externalTask: Task<Void, Never>?
    /// 连续放不了几首（装上一首就清零）。到核心给的上限（failureDecision）就停下说明，不再一首首往下跳。
    private var failStreak = 0
    /// 一首因「平台已退出、别家没有」放不了时，往后一起查几首。
    private static let lookAhead = 8
    /// 一闪而过的说明（如「汽水未登录，已改用 QQ」），底栏副标题显示几秒。
    @Published private(set) var noticeText: String?
    /// 这首借了别家音源（本家没会员 / 放不了）的说明；底栏角标显示「借X」，点开看这句
    @Published private(set) var borrowedNote: String?
    /// 借了别家音源：借的是哪家（平台键，如 kugou）；角标照常显示这家
    @Published private(set) var borrowKey: String?
    /// 起播头 5 秒角标先显示「QQ无会员」，之后变回实际在放的那家
    @Published private(set) var borrowFlash: String?
    /// 播放核心（音多核心 / 官方核心，编译期按 target 选）：取源、跳歌决策、推荐流、收藏、音效都走它。
    let core: MusicCore
    /// 当前装进播放器的那份音频（秒开缓存放够 10 秒时从它复制）。
    private var loadedNow: NowSong?
    /// 这首已经交给秒开缓存了（同一首只记一次）。
    private var warmRememberedID: String?
    /// 秒开起播的这一轮：推荐流拉失败（没登录 / 断网）不报错，只放缓存里的。
    private var feedQuiet = false
    /// 冷启动只起一首：其余缓存留作「推荐没拉到」时的兜底。
    private var warmBackup: [CoreSong] = []
    /// 已经补进队列的兜底歌 id：之后推荐流到了要插在它们前面，保证下一首是推荐。
    private var warmBackupIDs: Set<String> = []

    override init() {
        self.title = "融合推荐"
        self.artist = "正在准备…"
        self.core = AppCore.make()
        super.init()
        core.onPlatformsChanged { [weak self] in self?.platformsChanged() }
        engine.onFinish = { [weak self] in self?.songFinished() }
        // 边下边播半路断了（重试也没接上）：重取这首，接着当前位置放
        engine.onStreamFailed = { [weak self] in
            guard let self, self.isCurrentTrackLoaded, let id = self.current?.id else { return }
            // 同一首 30 秒内最多重取 2 次，再断就跳下一首（防死循环）
            let now = Date()
            self.streamRetries = self.streamRetries.filter { $0.id == id && now.timeIntervalSince($0.at) < 30 }
            guard self.streamRetries.count < 2 else {
                self.core.note("断流重取超限，跳下一首")
                self.streamRetries = []
                self.nextSong()
                return
            }
            self.streamRetries.append((id, now))
            self.core.note("断流，重取当前这首")
            self.reloadCurrentQuality()
        }
        engine.applyUserEQ(eqGains)
        engine.userVolume = volume
        if volume > 0.001 { volumeBeforeMute = volume }
        updateRoute()
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateRoute() }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        // 后台 / 锁屏：来电、闹钟、Siri 打断后自动接着放；拔耳机暂停（跟系统音乐一致）。
        observeInterruptions()
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if reason == .oldDeviceUnavailable { Task { @MainActor in self?.pause() } }
        }
        // 音频硬件变了（接蓝牙 / 采样率变）引擎会被系统停掉：重启并接着放。
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engineReconfigured() }
        }
        NowPlaying.setup(self)
        startCrossfadeWatch()
    }

    /// 打断前在放，打断结束后可以接着放
    private var resumeAfterInterruption = false
    private var interruptedAt = Date.distantPast
    /// 语音输入这类短打断，系统常常不建议恢复；这么久以内结束的照样接着放
    private static let shortInterruption: TimeInterval = 60

    /// iOS 27 起旧的打断通知已弃用（对方不发结束信号就一直等不到），改用停用 / 恢复建议两个通知。
    private func observeInterruptions() {
        let center = NotificationCenter.default
        if #available(iOS 27.0, *) {
            center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] n in
                let context = n.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
                guard context?.source == .system else { return }
                Task { @MainActor in self?.interruptionBegan() }
            }
            center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main) { [weak self] n in
                let context = n.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
                let resume = context?.recommendation == .shouldResume
                Task { @MainActor in self?.interruptionEnded(resume: resume) }
            }
        } else {
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
                Task { @MainActor in
                    switch type {
                    case .began: self?.interruptionBegan()
                    case .ended: self?.interruptionEnded(resume: opts.contains(.shouldResume))
                    default: break
                    }
                }
            }
        }
    }

    private func interruptionBegan() {
        PlayTrace.note("被打断 在放=\(isPlaying)")
        guard isPlaying else { return }   // 连着来两次打断时，保留第一次记下的「在放」
        if !isExternal { player?.pause() }   // 播放器也记成暂停，不然打断后第一下点播放会被当成暂停
        isPlaying = false
        resumeAfterInterruption = true
        interruptedAt = Date()
        NowPlaying.update(self)
    }

    private func interruptionEnded(resume: Bool) {
        let seconds = Date().timeIntervalSince(interruptedAt)
        let othersPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        PlayTrace.note("打断结束 系统建议恢复=\(resume) 打断前在放=\(resumeAfterInterruption) 时长=\(Int(seconds)) 别家在放=\(othersPlaying)")
        guard resumeAfterInterruption else { return }
        resumeAfterInterruption = false
        guard resume || (seconds <= Self.shortInterruption && !othersPlaying) else { return }
        play()
        PlayTrace.note("打断后续播 在放=\(isPlaying)")
    }

    private func engineReconfigured() {
        guard !isExternal else { return }
        player?.recover()
    }

    /// 播放键以播放器的真实状态为准：引擎停了先试着接回来，接不回来就显示暂停。
    /// 取下一首的过程中（loadingText 有值）不改，装上后要靠它决定接不接着放。
    private func syncPlaying() {
        guard !isExternal, isPlaying else { return }
        player?.watch()
        guard loadingText == nil, !(player?.isPlaying ?? false) else { return }
        isPlaying = false
        NowPlaying.update(self)
    }

    /// 进 App 自动放融合推荐（已登录才放；没登录等扫码完成再放）。
    /// 秒开：队列空、秒开缓存里有歌 → **随机起一首**立刻出声，不等联网；
    /// 同时后台拉汽水推荐流，拉到的接在它后面 —— **下一首就是推荐的歌**。
    /// 推荐没拉到（汽水没登录 / 断网）才把其余缓存歌补到队尾，不报错。
    /// 设置 › 播放「启动时自动播放」关掉时：启动那一次只载入歌曲（封面、歌词、胶囊都在），不出声。
    static let autoPlayOnLaunchKey = "autoPlayOnLaunch"
    /// 下一次装上歌不自动播（一次性，装上就清）
    private var holdUntil: Date?

    func startFusionIfIdle() {
        // 自测：YD_IDLE_PLAY=1 不自动起播，6 秒后替人点一下播放；=agg 时当作没登汽水
        if let mode = ProcessInfo.processInfo.environment["YD_IDLE_PLAY"] {
            guard !idleTested else { return }
            idleTested = true
            Task {
                try? await Task.sleep(for: .seconds(6))
                NSLog("idle-play 点播放前 队列=%d", queue.count)
                toggle()
                for _ in 0..<15 where !isPlaying { try? await Task.sleep(for: .seconds(1)) }
                NSLog("idle-play mode=%@ 队列=%d 来源=%@ 在放=%d 报错=%@", mode, queue.count, sourceName, isPlaying ? 1 : 0, errorText ?? "无")
            }
            return
        }
        if !hasQueue, !UserDefaults.standard.bool(forKey: Self.autoPlayOnLaunchKey, default: true) { holdUntil = Date().addingTimeInterval(30) }
        if !hasQueue {
            if let pick = core.warmStartPick() {
                failStreak = 0
                feed = nil
                feedGen &+= 1
                feedScene = nil; feedStarting = false
                feedQuiet = true
                queue = [pick]
                sourceName = "上次听的"
                warmBackup = core.warmStartBackup(excluding: pick.id)
                warmBackupIDs = []
                jump(to: 0)
                if core.canFeed, let scene = core.defaultScene { playFeed(scene, append: true) }
                else { fillWarmBackup() }
                return
            }
        } else if feedQuiet, feed == nil, !feedStarting, core.canFeed, let scene = core.defaultScene {
            // 秒开在放缓存时汽水才登录好：推荐流接到队尾
            playFeed(scene, append: true)
            return
        }
        guard !hasQueue, core.canFeed, let scene = core.defaultScene else { return }   // 统一闸门
        playFeed(scene)
    }

    /// 推荐流没拉到时补位：把剩下的缓存歌接到队尾，别让 App 放完一首就哑了。
    /// 之后推荐流真的到了会插在这些兜底歌前面（见 `extendFeed`），所以下一首仍然是推荐。
    private func fillWarmBackup() {
        guard !warmBackup.isEmpty else { return }
        let have = Set(queue.map(\.id))
        let add = warmBackup.filter { !have.contains($0.id) }
        warmBackup = []
        guard !add.isEmpty else { return }
        warmBackupIDs.formUnion(add.map(\.id))
        queue += add
    }

    private func applyLyrics(_ song: NowSong) {
        let wordLines = YRC.parse(song.words)
        lines = LyricTranslation.attach(song.translation,
                                        to: wordLines.isEmpty ? LRC.parse(song.lrc, duration: player?.duration ?? (song.externalDuration > 0 ? song.externalDuration : 300)) : wordLines)
        lyricCredits = Self.credits(in: song.lrc)
    }

    /// 换歌：装新音频与歌词。fade > 0 = 旧歌渐出、新歌渐入（切歌过渡，见 CrossfadeCore.swift）；0 = 硬切。
    func load(_ song: NowSong, autoplay: Bool = true, fade: Double = 0) {
        if let id = song.externalID, let ext = core.external {
            loadExternal(song, id: id, ext: ext, autoplay: autoplay)
            return
        }
        if isExternal { core.external?.stop(); isExternal = false }
        do { try engine.load(song.audio, fade: fade, stream: song.stream); player = engine }
        catch {
            player = nil
            core.note("装不上 \(song.title)：\(error) 文件在 \(FileManager.default.fileExists(atPath: song.audio.path))")
        }
        loadedNow = player != nil ? song : nil
        naturalPending = false
        title = song.title
        artist = song.artist
        cover = song.coverURL
        applyLyrics(song)
        if let later = song.lyricLater {
            let audio = song.audio
            Task { [weak self] in
                let l = await later.value
                guard let self, var now = self.loadedNow, now.audio == audio else { return }
                now.lrc = l.lrc; now.words = l.words; now.translation = l.translation; now.lyricLater = nil
                self.loadedNow = now
                self.applyLyrics(now)
            }
        }
        qualityLabel = AudioFileQuality.label(song.audio)
        if let t = pendingSeek { player?.seek(t); pendingSeek = nil }
        isPlaying = false
        if autoplay { play() }
        NowPlaying.update(self)
    }

    /// 外部播放（Apple Music）：交给系统播放器。自己的引擎先停掉，免得两路同时出声。
    private func loadExternal(_ song: NowSong, id: String, ext: ExternalPlayback, autoplay: Bool) {
        player?.pause()
        player = nil
        loadedNow = nil
        isExternal = true
        externalDuration = song.externalDuration
        externalEndSeen = 0
        naturalPending = false
        title = song.title
        artist = song.artist
        cover = song.coverURL
        applyLyrics(song)
        qualityLabel = "Apple Music"
        isPlaying = false
        // 封面 / 歌词后补（Apple Music：不堵出声）。拉到时若已换歌就丢弃
        let tid = current?.trackID
        if let later = song.lyricLater {
            Task { [weak self] in
                let l = await later.value
                guard let self, self.isExternal, self.current?.trackID == tid else { return }
                var now = song; now.lrc = l.lrc; now.words = l.words; now.translation = l.translation; now.lyricLater = nil
                self.applyLyrics(now)
                NowPlaying.update(self)
            }
        }
        if let later = song.coverLater {
            Task { [weak self] in
                let c = await later.value
                guard let self, self.isExternal, self.current?.trackID == tid, let c else { return }
                self.cover = c
                NowPlaying.update(self)
            }
        }
        externalTask?.cancel()
        externalTask = Task {
            do {
                try await ext.load(id: id, autoplay: autoplay)
                guard !Task.isCancelled else { return }
                isPlaying = autoplay
                enqueueNextExternal()
            } catch {
                if error is CancellationError || Task.isCancelled { return }   // 被新的一首顶掉了：不报错、不弹横幅
                core.note("外部播放放不了 id=\(id)：\(error)")
                errorText = "「\(song.title)」放不了：\(error.localizedDescription)"
                PlayFailBanner.shared.show("「\(song.title)」放不了", error.localizedDescription)
            }
            NowPlaying.update(self)
        }
    }

    // MARK: 队列

    var hasQueue: Bool { !queue.isEmpty }
    var current: CoreSong? { queue.indices.contains(index) ? queue[index] : nil }
    var isCurrentTrackLoaded: Bool { current.map { $0.id == loadedID } ?? false }
    /// 正在放的这首当前装进播放器的本地音频文件（下载时直接存这份，不再联网重下）。
    var loadedAudioFile: URL? {
        guard isCurrentTrackLoaded, let now = loadedNow else { return nil }
        if let s = now.stream, !s.isComplete { return nil }   // 还在边下边播：没下完的不拿去存下载
        return now.audio
    }

    /// 放一组歌（搜索结果），从 start 开始；不续推荐。
    /// 本家已退出、别家也没有的歌（核心 queueFilter 判死）不进队列；点的那首本身判死就不放，给一句原因。
    func playList(_ songs: [CoreSong], start: Int, name: String) {
        guard let kept = core.queueFilter(songs, start: start) else {
            if songs.indices.contains(start) {
                errorText = "「\(songs[start].title)」放不了：\(core.blockedNote(songs[start]) ?? "没有可用音源")"
            }
            return
        }
        failStreak = 0
        feed = nil
        feedGen &+= 1
        feedScene = nil; feedStarting = false
        feedQuiet = false
        queue = kept.indices.map { songs[$0] }
        sourceName = name
        warmBackup = []; warmBackupIDs = []
        orderBeforeShuffle = nil
        if playMode == .shuffle, queue.indices.contains(kept.start) {
            // 随机模式下点开新列表：点的那首先放，其余打乱（记下原顺序，切回顺序可还原）
            var rest = queue; let first = rest.remove(at: kept.start)
            orderBeforeShuffle = rest.map(\.id)
            queue = [first] + rest.shuffled()
            jump(to: 0); return
        }
        jump(to: kept.start)
    }

    /// 当前在放的汽水推荐流场景（听歌模式 / 默认推荐）；放歌单、搜索结果时为 nil。
    /// 底栏模式名、鱼池染色跟它走。
    @Published private(set) var feedScene: CoreFeedScene?

    /// 汽水推荐流：先拉一批，播完自动续。
    /// append = 追加模式（秒开后台续推荐）：不清队列、不跳歌，拉到的接到队尾；拉不到不报错。
    func playFeed(_ scene: CoreFeedScene, append: Bool = false) {
        if append, !core.canFeed { return }   // 秒开追加：汽水没登录就只放缓存的，不提示
        guard core.canFeed else { notice(core.feedUnavailableNote); return }   // 统一闸门
        // 启动时 onAppear 与「汽水登录态就绪」会各触发一次：同一场景正在拉第一批就别再开一条，
        // 否则第二条撞上第一条的在途请求直接空手返回报「没给推荐」，第一条拿到歌又因代号过期不起播。
        if feedScene == scene, queue.isEmpty, feedStarting { return }
        if append {
            if feedScene == scene, feed != nil || feedStarting { return }
            feedStarting = true
            feed = core.startFeed(scene)
            feedGen &+= 1
            feedScene = scene
            feedQuiet = true
            let gen = feedGen
            Task {
                await extendFeed()
                while feedLoading, feedLoadingGen == gen { try? await Task.sleep(nanoseconds: 100_000_000) }
                if gen == feedGen { feedStarting = false }
                guard gen == feedGen else { return }
                prefetchAhead()
            }
            return
        }
        feedQuiet = false
        feedStarting = true
        feed = core.startFeed(scene)
        feedGen &+= 1
        feedScene = scene
        queue = []
        sourceName = scene.title
        warmBackup = []; warmBackupIDs = []
        loadingText = "正在拉取「\(scene.title)」…"
        errorText = nil
        let gen = feedGen
        Task {
            await extendFeed()
            while feedLoading, feedLoadingGen == gen { try? await Task.sleep(nanoseconds: 100_000_000) }   // 同代在途请求：等它落地
            if gen == feedGen { feedStarting = false }
            guard gen == feedGen else { return }   // 拉取途中换了别的来源：不抢播
            if queue.isEmpty { loadingText = nil; errorText = errorText ?? (CoreSlots.capabilities.contains(.qishuiEffects) ? "汽水没给推荐，换个场景试试" : "没拿到推荐，换个场景试试") } else { jump(to: 0) }
        }
    }

    /// 切到第 i 首。transition：手动（默认，短渐变防爆音）/ 自然播完提前起的交叉淡化（秒）/ 上一首已经放完（不用渐）。
    func jump(to i: Int, transition: SongTransition = .manual) {
        guard queue.indices.contains(i) else { return }
        index = i
        let song = queue[i]
        let sameTrack = loadedID == song.id
        playTask?.cancel()
        if case .natural = transition {} else { naturalPending = false }   // 手动打断了还没装上的自然交叉
        var fade: Double
        var natural = false
        switch transition {
        case .manual: fade = crossfade.manualSeconds
        case .natural(let sec): fade = sec; natural = true
        case .ended: fade = 0
        }
        core.note("jump \(transition) fade \(fade) 下一首已备好 \(readyIDs.contains(song.id))")
        // 自然交叉：旧歌接着放，等新歌装上再一起淡；手动：旧歌马上开始短渐出（下一首没取好也不会一下掐断）
        if !natural {
            if isExternal { core.external?.pause() } else if fade > 0 { player?.fadeOutForSwitch(fade) } else { player?.pause() }
            isPlaying = false
        }
        NotificationCenter.default.post(name: Self.transitionNotification, object: self,
                                        userInfo: ["seconds": fade, "natural": natural])
        let off = core.offReason(song)
        loadingText = off.map { "「\(song.title)」\($0)，正在找别家…" } ?? "正在取「\(song.title)」…"
        errorText = nil
        let tTap = Date()
        let wasReady = readyIDs.contains(song.id)
        playTask = Task {
            do {
                var now = try await prepare(song).value
                core.note(String(format: "▶︎ %@ 点下到装上 %.2fs（预取%@）", song.title, Date().timeIntervalSince(tTap), wasReady ? "已好" : "未好"))
                // 预取好的边下边播被停掉了（临时文件已删 / 下载失败）：作废重取，不然装不上就卡住
                if !FileManager.default.fileExists(atPath: now.audio.path) || (now.stream?.failed ?? false) {
                    core.note("预取作废重取 \(song.title) 文件在 \(FileManager.default.fileExists(atPath: now.audio.path)) 流失败 \(now.stream?.failed ?? false)")
                    prepared[song.id] = nil; readyIDs.remove(song.id)
                    now = try await prepare(song).value
                }
                guard !Task.isCancelled, current?.id == song.id else { return }
                loadingText = nil
                failStreak = 0
                switch core.afterLoad(song, now: now, off: off) {
                case .borrowed(let key, let flash, let note):
                    borrowKey = key
                    // 借别家音源：胶囊先按实际原因显示本家状态 5 秒（如「网易云音乐无会员」），再显示借来的平台
                    borrowFlash = flash
                    borrowedNote = note
                    Task { try? await Task.sleep(for: .seconds(5)); if current?.id == song.id, borrowFlash == flash { borrowFlash = nil } }
                case .notice(let text):
                    notice(text)
                    borrowKey = nil; borrowFlash = nil; borrowedNote = nil
                case .none:
                    borrowKey = nil; borrowFlash = nil; borrowedNote = nil
                }
                if natural {
                    // 装上这一刻按旧歌真实剩余再对一次，渐出正好在文件结尾收完（多扣一个渲染块）
                    fade = min(fade, max(0.05, (player?.renderedRemaining ?? fade) - 0.03))
                    load(now, autoplay: isPlaying, fade: isPlaying ? fade : 0)   // 起交叉那一刻用户按了暂停：装上不自动放
                } else {
                    // 只管启动那一次：30 秒内装上的第一首；之后用户自己点的歌照常播
                    let hold = holdUntil.map { $0 > Date() } ?? false
                    holdUntil = nil
                    load(now, autoplay: !hold, fade: fade)
                }
                loadedID = song.id
                warmRememberedID = nil
                reloading = false
                prefetchAhead()
                if !sameTrack { info = nil; liked = false; gears = []; smartEffect = nil }
                applyEffects()
                // 音效目录（通用音效）对所有平台的本地文件都生效。
                if effectCatalog == nil { Task { if let c = await core.effectCatalog() { effectCatalog = c; applyEffects() } } }
                // 按曲智能音效、档位：核心说这首有才拉（音多 = 汽水歌且汽水亮着）。
                if core.hasTrackExtras(song) {
                    Task { let fx = await core.smartEffect(song); if current?.id == song.id { smartEffect = fx; applyEffects() } }
                    Task { let g = await core.gears(song); if current?.id == song.id { gears = g } }
                }
                if sameTrack, info != nil { return }
                guard let detail = await core.trackInfo(song) else { return }   // 核心说这首不拉详情（如汽水已退出）
                if current?.id == song.id, !sameTrack || info == nil { info = detail; liked = detail.liked }
            } catch is CancellationError {
            } catch {
                reloading = false
                guard current?.id == song.id else { return }
                prepared[song.id] = nil
                readyIDs.remove(song.id)
                loadingText = nil
                failStreak += 1
                // 跳过已判死的（退出平台后别家也没有），连续失败到上限就停（之前一首首跳个不停）。
                let failure = core.failure(error, song: song)
                let why = failure.why
                if failure.settle {
                    // 本家退出、别家也没有：先把后面几首一起查清，判死的一次跳过。
                    errorText = "「\(song.title)」放不了：\(why)，正在查后面几首…"
                    await core.settle(Array(queue.dropFirst(index + 1).prefix(Self.lookAhead)))
                    guard !Task.isCancelled, current?.id == song.id else { return }
                }
                let snapshot = queue, at = index
                let decision = core.failureDecision(snapshot, at: at, streak: failStreak)
                switch decision {
                case .next(let j):
                    let skipped = j - at - 1
                    errorText = "「\(song.title)」放不了：\(why)，" + (skipped > 0 ? "跳过 \(skipped) 首同样放不了的，" : "") + "放下一首"
                    try? await Task.sleep(for: .seconds(1.5))
                    if current?.id == song.id { jump(to: j) }
                case .stop:
                    errorText = "连续 \(failStreak) 首放不了，已停下：\(why)"
                    failStreak = 0
                case .end:
                    if feed != nil {
                        errorText = "「\(song.title)」放不了：\(why)，跳下一首"
                        try? await Task.sleep(for: .seconds(1.5))
                        if current?.id == song.id { advance() }
                    } else {
                        errorText = "「\(song.title)」放不了：\(why)。后面没有能放的了"
                    }
                }
            }
        }
        if feed != nil, queue.count - i <= 3 { Task { await extendFeed() } }
    }

    /// 选汽水档位（空 = 自动），重取当前这首接着放。
    func selectGear(_ key: String) {
        UserDefaults.standard.set(key, forKey: "qishuiGear")
        reloadCurrentQuality()
    }

    /// 换音质后重取当前这首，接着原来的位置放。
    func reloadCurrentQuality() {
        guard let song = current else { return }
        prepared.values.forEach { $0.cancel() }
        prepared = [:]
        readyIDs = []
        pendingSeek = currentTime
        reloading = true
        core.warmSkipOnce(song.id)   // 换音质要真去取新档，不拿秒开缓存里的旧文件
        jump(to: index)
        _ = song
    }

    /// 点爱心：先改界面，失败再改回来。
    func toggleLike() {
        guard let song = current else { return }
        let target = !liked
        liked = target
        if var i = info { i.likeCount += target ? 1 : -1; i.liked = target; info = i }
        Task {
            do {
                try await core.setLiked(song, liked: target)   // 音多：同步到所有已登录平台
            }
            catch {
                guard current?.id == song.id else { return }
                liked = !target
                if var i = info { i.likeCount -= target ? 1 : -1; i.liked = !target; info = i }
                errorText = "收藏失败：\(error.localizedDescription)"
            }
        }
    }

    /// 长按爱心：只在某一家收藏 / 取消。
    func like(only platform: String, liked target: Bool) {
        guard let song = current else { return }
        Task {
            let r = await core.like(song, liked: target, only: platform)
            if r.applied, target, current?.id == song.id, !liked {
                liked = true
                if var i = info { i.likeCount += 1; i.liked = true; info = i }
            }
            if let m = r.message { SongMenuCenter.shared.say(m) }
        }
    }

    /// 歌词开头常带「作词：X」「作曲：Y」。
    static func credits(in lrc: String) -> (lyricist: String, composer: String) {
        var lyricist = "", composer = ""
        for raw in lrc.split(separator: "\n").prefix(15) {
            let text = raw.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let parts = text.split(maxSplits: 1, whereSeparator: { $0 == "：" || $0 == ":" })
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces), value = parts[1].trimmingCharacters(in: .whitespaces)
            if lyricist.isEmpty, ["作词", "词", "填词"].contains(key) { lyricist = value }
            if composer.isEmpty, ["作曲", "曲"].contains(key) { composer = value }
            if ["词曲", "作词作曲"].contains(key) { lyricist = value; composer = value }
        }
        return (lyricist, composer)
    }

    // MARK: 待播清单：规则在 PlayQueue.swift 的 PlayQueueEdit（纯函数，有单测）

    /// 正在放汽水推荐流（放到末尾几首会自动续）。
    var isFeed: Bool { feed != nil }

    /// 插到当前这首后面（别处已有就挪过来，队列里不出重复）。正在放的就是它 = 不动。队列空着就直接开放。返回给用户看的一句话。
    @discardableResult
    func playNext(_ song: CoreSong) -> String {
        if current?.id == song.id { return "「\(song.title)」正在播放" }
        let empty = !hasQueue || !queue.indices.contains(index)
        let next = PlayQueueEdit.playNext(song, in: .init(items: queue, index: index))
        queue = next.items
        index = next.index
        if empty {
            feed = nil
            sourceName = "待播清单"
            jump(to: 0)
            return "开始播放「\(song.title)」"
        }
        prefetchAhead()
        return "「\(song.title)」下一首播放"
    }

    /// 左滑删掉一首（正在放的那首不能删）。
    func removeFromQueue(at i: Int) {
        guard let next = PlayQueueEdit.remove(at: i, in: .init(items: queue, index: index)) else { return }
        queue = next.items
        index = next.index
        prefetchAhead()
    }

    /// 拖动排序；正在放的那首跟着挪，不打断播放。
    func moveQueue(fromOffsets source: IndexSet, toOffset destination: Int) {
        let next = PlayQueueEdit.move(Array(source), to: destination, in: .init(items: queue, index: index))
        queue = next.items
        index = next.index
        prefetchAhead()
    }

    /// 清空当前这首后面的（推荐流也停，不再自动续）。
    func clearUpcoming() {
        let next = PlayQueueEdit.clearAfter(.init(items: queue, index: index))
        queue = next.items
        index = next.index
        feed = nil
        prefetchAhead()
    }

    func nextSong() {
        failStreak = 0
        advance()
    }

    /// 切播放方式。随机 = 把当前这首后面的打乱（「接下来播放」看到的就是真实顺序）；切回顺序 = 还原原来的先后。
    func setPlayMode(_ m: PlayMode) {
        guard m != playMode else { return }
        let was = playMode
        playMode = m
        UserDefaults.standard.set(m.rawValue, forKey: PlayMode.storageKey)
        if m == .shuffle, queue.indices.contains(index), index + 1 < queue.count {
            let rest = Array(queue[(index + 1)...])
            orderBeforeShuffle = rest.map(\.id)
            queue = Array(queue[...index]) + rest.shuffled()
        } else if was == .shuffle, let order = orderBeforeShuffle, queue.indices.contains(index), index + 1 < queue.count {
            let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            let rest = Array(queue[(index + 1)...]).enumerated()
                .sorted { (rank[$0.element.id] ?? order.count + $0.offset) < (rank[$1.element.id] ?? order.count + $1.offset) }
                .map(\.element)
            queue = Array(queue[...index]) + rest
        }
        if m != .shuffle { orderBeforeShuffle = nil }
        if m == .repeatOne { naturalPending = false }
        prefetchAhead()
        notice(m.title)
    }

    /// 单曲循环：这首放完从头再来
    private func replayCurrent() {
        if isExternal { core.external?.seek(0); play() } else { player?.seek(0); player?.play(); isPlaying = player?.isPlaying ?? false }
        NowPlaying.update(self)
    }

    private func advance() {
        guard hasQueue else { nextLine(); return }
        if index + 1 < queue.count { jump(to: index + 1) }
        else if feed != nil { Task { await extendFeed(); if index + 1 < queue.count { jump(to: index + 1) } } }
    }

    /// 平台登录 / 退出 / 开关一变：
    /// - 灭掉的平台不再当音源：已预取的、手动指定的、正在用它的都作废，下一首重新选源；
    /// - 汽水退了：汽水推荐流（融合推荐 / 听歌模式 / 今日汽水推荐）停止续歌，已在队列里的照常走（改用别家或置灰）。
    private func platformsChanged() {
        core.platformsDidChange()
        for (id, t) in prepared where id != current?.id && !readyIDs.contains(id) {   // 已取好的是本地文件，照放
            let song = queue.first { $0.id == id }
            if song.map({ !core.isUsable($0) }) ?? true {
                t.cancel(); prepared[id] = nil
            }
        }
        // 正在取的这首走的是刚灭掉的平台：重新选源，别等它失败再跳。
        if let song = current, !isCurrentTrackLoaded, loadingText != nil, !core.isUsable(song) {
            prepared[song.id]?.cancel(); prepared[song.id] = nil
            jump(to: index)
        }
        pruneQueueAfterLogout()
        failStreak = 0
        if feed != nil, !core.canFeed {
            feed = nil
            feedGen &+= 1
            feedScene = nil
            notice(core.feedStoppedNote)
        }
        prefetchAhead()
    }

    /// 退出清痕迹：别家也没有的移出队列，正在放的不打断；其余播放时自动换到亮着的平台。
    private func pruneQueueAfterLogout() {
        guard !queue.isEmpty else { return }
        let r = core.pruneQueue(queue, current: index)
        guard r.indices.count != queue.count else { return }
        queue = r.indices.map { queue[$0] }
        index = r.current
    }

    /// 底栏副标题临时说明几秒。
    func showBorrowedNote() { if let n = borrowedNote { notice(n, seconds: 8) } }

    /// 「|」分隔的多句依次轮播，每句 seconds / 句数
    func notice(_ text: String, seconds: Double = 4) {
        let parts = text.split(separator: "|").map(String.init)
        guard parts.count > 1 else {
            noticeText = text
            Task { try? await Task.sleep(for: .seconds(seconds)); if noticeText == text { noticeText = nil } }
            return
        }
        let each = max(3, seconds / Double(parts.count))
        Task {
            for (i, part) in parts.enumerated() {
                if i > 0, noticeText != parts[i - 1] { return }   // 被别的提示顶掉了
                noticeText = part
                try? await Task.sleep(for: .seconds(each))
            }
            if noticeText == parts.last { noticeText = nil }
        }
    }

    /// strict：播放键下滑 = 明确要上一首，不走「放过 5 秒先回到开头」。
    func previousSong(strict: Bool = false) {
        guard hasQueue else { previousLine(); return }
        if index == 0 || (!strict && currentTime > 5) { seek(0) } else { jump(to: index - 1) }
    }

    /// 封面流浏览时预取的那几首（光标那首 + 左右各一首）
    private var browseWarm: Set<String> = []

    /// 封面流浏览：光标停在哪首就先把它和左右各一首取好（选源 + 下整首），往水里一拉直接放。
    /// 光标挪走了，旧的那几首（不在正常预取范围里的）取消，不占带宽。
    func warmBrowse(around i: Int) {
        guard queue.indices.contains(i) else { return }
        var ids: Set<String> = []
        for j in [i, i + 1, i - 1] where queue.indices.contains(j) && j != index {
            ids.insert(queue[j].id)
            _ = prepare(queue[j])
        }
        let keep = Set(Self.window(queue, index).map(\.id))
        for id in browseWarm.subtracting(ids).subtracting(keep) where id != current?.id {
            prepared[id]?.cancel(); prepared[id] = nil; readyIDs.remove(id)
        }
        browseWarm = ids
    }

    /// 预取后面两首（汽水取源要整首下载+解密，提前做好切歌就快）。
    /// 当前这首前一首到后两首；队列空 / 下标越界（登录换平台时队列刚清空）返回空，不越界崩
    private static func window(_ q: [CoreSong], _ i: Int) -> ArraySlice<CoreSong> {
        let lo = max(0, i - 1), hi = min(q.count - 1, i + 2)
        return lo <= hi ? q[lo...hi] : []
    }

    private func prefetchAhead() {
        // 省电：只预取下一首（少开一路下载）
        for j in index + 1...index + (PowerSaver.on ? 1 : 2) where queue.indices.contains(j) { _ = prepare(queue[j]) }
        // Apple Music 的预取很轻（只是查资料+封面+歌词），多看一首，连点下一首也命中
        if !PowerSaver.on, core.external != nil, queue.indices.contains(index + 3) { _ = prepare(queue[index + 3]) }
        let keep = Set(Self.window(queue, index).map(\.id)).union(browseWarm)
        for (k, t) in prepared where !keep.contains(k) { t.cancel(); prepared[k] = nil; readyIDs.remove(k) }
        core.keepPrefetch(keep.union(current.map { [$0.id] } ?? []))   // 预取窗口外的边下边播停掉、删临时文件
    }

    private func prepare(_ song: CoreSong) -> Task<NowSong, Error> {
        if let t = prepared[song.id] { return t }
        let core = core
        let t = Task { try await core.prepare(song) }   // 核心取源（音多：音质优先选源，放不了换下一家）
        prepared[song.id] = t
        // 取好了记一笔：自然切歌只在下一首已经到手时才提前起（没到手就等这首放完走老路）
        Task { [weak self] in
            if (try? await t.value) != nil, let self, self.prepared[song.id] == t { self.readyIDs.insert(song.id) }
        }
        return t
    }

    private var feedStarting = false
    /// 翻专辑架时离队尾不到这么多张就先续一批
    static let browseLead = 12
    private var browseAltTurn = 0
    private var fillerTurn = 0
    private var fillerGen = -1
    private var browseExtending = false

    /// 专辑架翻到第 i 张：快到头就先把推荐流后面的拉进来，不等播到最后几首。
    /// 拉不到不弹错（没影响正在放的歌），下次再翻会重试。
    func browseAhead(from i: Int) {
        guard feed != nil, !browseExtending, queue.count - 1 - i < Self.browseLead else { return }
        browseExtending = true
        Task {
            defer { browseExtending = false }
            // 一批可能全是重复的：最多连拉 6 次，够看就停
            for _ in 0..<6 {
                while feedLoading { try? await Task.sleep(for: .milliseconds(100)) }   // 别处正在拉：等它落地
                let at = FoldFlowMode.shared.browsing ? FoldFlowMode.shared.cursor : i
                guard feed != nil, queue.count - 1 - at < Self.browseLead else { return }
                let before = queue.count, gen = feedGen
                await extendFeed(quiet: true)
                // 这条流给不出新歌了（到头 / 全是重复）：先垫各家推荐，垫完再换个场景接着拉
                if queue.count == before, gen == feedGen, let scene = feedScene {
                    if fillerGen != gen { fillerGen = gen; fillerTurn = 0 }
                    var padded = false
                    while !padded, let filler = await core.feedFiller(scene, turn: fillerTurn) {
                        guard gen == feedGen, feed != nil else { return }
                        fillerTurn += 1
                        var have = Set(queue.map(Self.shelfKey))
                        let add = Array(filler.filter { have.insert(Self.shelfKey($0)).inserted }.prefix(Self.browseLead))
                        guard !add.isEmpty else { continue }
                        shelfLog("第 \(fillerTurn) 批垫 \(add.count) 首")
                        queue += add
                        padded = true
                    }
                    guard gen == feedGen, feed != nil else { return }
                    if padded { continue }
                    let alts = await core.feedAlternates(scene)
                    guard gen == feedGen, feed != nil, !alts.isEmpty else { return }
                    let pick = alts[browseAltTurn % alts.count]
                    browseAltTurn += 1
                    shelfLog("换场景 \(pick.title)")
                    if let c = core.startFeed(pick) { feed = c }
                }
            }
        }
    }

    /// 跨平台认同一首歌：歌名 + 歌手
    private static func shelfKey(_ s: CoreSong) -> String { "\(s.title)|\(s.artist)".lowercased() }

    /// YD_SHELF_WALK=1 时才打：续歌每一批的结果
    private func shelfLog(_ s: String) {
        if ProcessInfo.processInfo.environment["YD_SHELF_WALK"] == "1" { NSLog("shelf-feed %@", s) }
    }

    private func extendFeed(quiet: Bool = false) async {
        guard let cursor = feed, cursor.hasMore, core.canFeed else { return }
        // 换了推荐流（切听歌模式）后，旧流还在路上的那批作废，新流不用等它。
        if feedLoading, feedLoadingGen == feedGen { return }
        let gen = feedGen
        feedLoading = true
        feedLoadingGen = gen
        defer { if feedLoadingGen == gen { feedLoading = false } }
        do {
            let (songs, next) = try await core.nextFeed(cursor, excluding: Set(queue.map(\.trackID)))
            guard gen == feedGen else { return }
            feed = next
            let fresh = Set(WarmRules.appendDistinct(queue.map(\.id), songs.map(\.id)))
            shelfLog("拿到 \(songs.count) 首，新的 \(fresh.count) 首，还有 \(next.hasMore)")
            let add = songs.filter { fresh.contains($0.id) }   // 追加模式下队列里已有缓存歌，不重复
            guard !add.isEmpty else { fillWarmBackup(); return }   // 推荐给了空批：别让队列停在只有一首缓存上
            // 正在翻专辑架：插在光标后面，免得中间那张忽然换成别的
            let shelfFloor = FoldFlowMode.shared.browsing ? min(queue.count - 1, max(index, FoldFlowMode.shared.cursor)) : index
            // 冷启动时前面可能已经补了兜底缓存歌：推荐要插在它们前面，兜底不能挡住推荐。
            if let at = WarmRules.feedInsertIndex(queue.map(\.id), current: shelfFloor, backup: warmBackupIDs) {
                queue.insert(contentsOf: add, at: at)
            } else {
                queue += add
            }
        } catch {
            guard gen == feedGen else { return }
            shelfLog("报错 \(error)")
            // 秒开这一轮拉不到推荐：把剩下的缓存歌补上；正常播放时仍然报错给用户。
            if feedQuiet { fillWarmBackup() } else if !quiet { errorText = "推荐拉取失败：\(error.localizedDescription)" }
        }
    }

    private func songFinished() {
        guard !naturalPending else { return }     // 已经提前起了下一首（交叉淡化），旧歌的结束不算数；isPlaying 留着，装上接着放
        isPlaying = false
        if hasQueue { advanceAfterEnd(.ended) } else { player?.seek(0); NowPlaying.update(self) }
    }

    // MARK: 切歌过渡

    enum SongTransition { case manual, natural(Double), ended }
    /// 每次切歌发一条（userInfo: seconds 渐变秒数、natural 是否自然交叉），给切歌水声等跟着走。
    static let transitionNotification = Notification.Name("SongPlayer.transition")
    /// 设置 → 播放 →「切歌过渡」（CrossfadeChoice.storageKey），每次切歌现读。
    private var crossfade: CrossfadeChoice { CrossfadeChoice.current() }
    /// 已取好、能立刻装上的歌（prepare 完成）。
    private var readyIDs: Set<String> = []
    /// 断流重取记录（防死循环）
    private var streamRetries: [(id: String, at: Date)] = []
    /// 已经为自然交叉起了下一首、还没装上。
    private var naturalPending = false
    private var crossfadeTimer: Timer?

    /// 播完（或提前交叉）后往下走：队列里有下一首就切，推荐流到底先续一批。
    private func advanceAfterEnd(_ t: SongTransition) {
        if playMode == .repeatOne { replayCurrent(); return }
        if index + 1 < queue.count { jump(to: index + 1, transition: t) }
        else if feed != nil { Task { await extendFeed(); if index + 1 < queue.count { jump(to: index + 1, transition: .ended) } } }
    }

    /// 秒开缓存：这首放够 10 秒就交给 WarmCache 原样复制一份（离线下载的、缓存来的由规则挡掉）。
    private func warmTick() {
        guard isPlaying, isCurrentTrackLoaded, let song = current, warmRememberedID != song.id,
              let now = loadedNow, let player, player.currentTime >= WarmRules.minPlayed else { return }
        if let s = now.stream, !s.isComplete { return }   // 边下边播：整首下完再存（下完前每次都回来看）
        warmRememberedID = song.id
        core.warmRemember(song, now: now, played: player.currentTime)
    }

    /// 每 0.1 秒看一眼：这首快放完、下一首已取好、没在睡眠淡出 → 提前起下一首交叉淡化。
    private func startCrossfadeWatch() {
        crossfadeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.crossfadeTick() }
        }
        crossfadeTimer?.tolerance = 0.05   // 允许系统合并唤醒（判定只需 0.1s 级精度）
    }

    private func crossfadeTick() {
        warmTick()
        NowPlaying.carLyricTick(self)
        if isExternal { externalTick(); return }
        syncPlaying()
        guard isPlaying, !naturalPending, let player, hasQueue, isCurrentTrackLoaded, playMode != .repeatOne,
              index + 1 < queue.count else { return }
        let next = queue[index + 1]
        if player.renderedRemaining < 12, Int(player.renderedRemaining * 10) % 10 == 0 {
            core.note(String(format: "tick 剩 %.1f 时长 %.1f 下一首备好 %d", player.renderedRemaining, player.duration, readyIDs.contains(next.id) ? 1 : 0))
        }
        guard let sec = CrossfadePlan.naturalStart(remaining: player.renderedRemaining, songDuration: player.duration,
                                                   seconds: crossfade.naturalSeconds, nextReady: readyIDs.contains(next.id),
                                                   sleepFading: fadeGain < 0.999) else { return }
        naturalPending = true
        jump(to: index + 1, transition: .natural(sec))
    }

    /// 把队列里下一首（同是外部播放的）塞进系统播放器队列，让系统提前缓冲。
    private func enqueueNextExternal() {
        guard let ext = core.external, playMode != .repeatOne, queue.indices.contains(index + 1) else { return }
        let next = queue[index + 1]
        Task { await ext.enqueueNext(id: next.trackID) }
    }

    /// 外部播放没有播放结束回调：看系统播放器停了且进度到尾，就接下一首。
    private var userToggleAt = Date.distantPast
    private func externalTick() {
        guard let ext = core.external else { return }
        // 以系统播放器的真实状态为准：它在放，界面（歌词 / 鱼池时间轴）就必须是「在放」
        // 用户刚点暂停/播放的 1.5 秒内不采信系统状态：系统播放器状态落后一拍，会把刚设好的「已暂停」又改回「在放」
        if ext.isRunning, !isPlaying, loadingText == nil, errorText == nil, Date().timeIntervalSince(userToggleAt) > 1.5 { isPlaying = true; NowPlaying.update(self) }
        guard isPlaying, isCurrentTrackLoaded, externalDuration > 3 else { externalEndSeen = 0; return }
        // 系统自己无缝切到了队列里预缓冲好的下一首：我们跟上（load 发现系统已在这首，只更新界面/歌词）
        if let eid = ext.currentEntryID, hasQueue, queue.indices.contains(index + 1), queue[index + 1].trackID == eid,
           current?.trackID != eid {
            externalEndSeen = 0
            if playMode == .repeatOne { jump(to: index, transition: .ended); return }   // 切单曲循环前已排进系统队列的下一首：拉回这首
            jump(to: index + 1, transition: .ended)
            return
        }
        let near = ext.currentTime >= externalDuration - 1.0
        if near, !ext.isRunning { externalEndSeen += 1 } else { externalEndSeen = 0 }
        if externalEndSeen >= 3 {
            externalEndSeen = 0
            isPlaying = false
            if hasQueue { advanceAfterEnd(.ended) } else { ext.seek(0); NowPlaying.update(self) }
        }
    }

    /// 当前档位能不能叠加音效（汽水规则：全景声 / 录音室音质不叠加）。
    var effectsAllowed: Bool {
        let gear = UserDefaults.standard.string(forKey: "qishuiGear") ?? ""
        return gear.isEmpty || core.gearAllowsEffects(gear)
    }

    /// 实际生效的音效：智能音效优先用这首歌单独调校的参数，没有就用通用版。
    var activeEffect: CoreEffectPreset? {
        guard effectsAllowed, !effectKey.isEmpty else { return nil }
        if effectKey == "intelligent", let smartEffect { return smartEffect }
        return effectCatalog?.preset(effectKey)
    }

    /// 选音效；当前档位不支持音效时先退回自动档。
    func selectEffect(_ key: String) {
        effectKey = effectKey == key ? "" : key
        if !effectKey.isEmpty, !effectsAllowed { selectGear("") }
    }

    private func updateRoute() {
        engine.refreshOutputDelay()
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        onSpeaker = outputs.contains { $0.portType == .builtInSpeaker }
        applyEffects()
    }

    /// 汽水同一时间只挂一套音效配置：选了音效就只跑音效；没选音效、外放时才跑「外放增强」。
    /// （之前两套叠着跑，360 环绕 + 外放增强一起压高频又切低频，声音发闷发薄。）
    private func applyEffects() {
        let fx = activeEffect
        engine.applySmart(json: fx?.json)
        engine.applySpeaker(json: fx == nil && speakerBoost && onSpeaker ? effectCatalog?.speakerJSON : nil)
    }

    func applyPreset(_ p: EQPreset) {
        eqPreset = p.rawValue
        eqGains = p.gains
    }

    var currentTime: Double { isExternal ? (core.external?.currentTime ?? 0) : (player?.currentTime ?? 0) }
    var duration: Double { isExternal ? max(externalDuration, 1) : (player?.duration ?? 1) }
    /// 这首还剩几秒（睡眠「放完这首」用）。
    var songRemaining: Double { max(0, duration - currentTime) }
    /// 睡眠淡出音量（不改用户音量、不进均衡器链路，只乘在播放节点上）。
    var fadeGain: Float {
        get { engine.fadeGain }
        set { engine.fadeGain = newValue }
    }

    /// 播放音量（0…1，记住上次的值）。Mac 胶囊下载键右边的音量键调它；手机用系统音量键，界面上不出现。
    @Published var volume: Float = (UserDefaults.standard.object(forKey: SongPlayer.volumeKey) as? Float) ?? 1 {
        didSet {
            let v = max(0, min(1, volume))
            if v != volume { volume = v }   // didSet 里赋值不会再触发 didSet，下面照常存
            if v > 0.001 { volumeBeforeMute = v }
            UserDefaults.standard.set(v, forKey: SongPlayer.volumeKey)
            engine.userVolume = v
        }
    }
    static let volumeKey = "ydVolume"
    /// 静音前的音量（点静音再点一次回到它）
    private var volumeBeforeMute: Float = 1
    func toggleMute() { volume = volume > 0.001 ? 0 : max(volumeBeforeMute, 0.1) }

    /// 队列空着点播放 = 放融合推荐：登了汽水走默认推荐流，只登了别家就放各家日推 + 新歌热播。
    private var idleStarting = false
    private var idleTested = false
    private func playFusionFromIdle() {
        guard !idleStarting, !feedStarting else { return }
        holdUntil = nil      // 用户自己点的播放，不受「启动时自动播放」关着的影响
        if core.canFeed, ProcessInfo.processInfo.environment["YD_IDLE_PLAY"] != "agg", let scene = core.defaultScene { playFeed(scene); return }
        idleStarting = true
        loadingText = "正在拉取「融合推荐」…"
        errorText = nil
        let gen = feedGen
        Task {
            let songs = await core.idleSongs()
            idleStarting = false
            guard gen == feedGen, !hasQueue else { return }   // 等的时候已经放了别的：不抢播
            loadingText = nil
            if songs.isEmpty { notice(core.idleEmptyNote) } else { playList(songs, start: 0, name: "融合推荐") }
        }
    }

    func toggle() {
        if !hasQueue, !isExternal, CoreSlots.capabilities.contains(.aggregateToday) { playFusionFromIdle(); return }
        if isExternal { isPlaying ? pause() : play(); return }
        guard let player else { return }
        resumeAfterInterruption = false
        if player.isPlaying { player.pause() } else { player.play() }
        isPlaying = player.isPlaying
        NowPlaying.update(self)
    }

    func play() {
        if isExternal { userToggleAt = Date(); core.external?.play(); isPlaying = true; NowPlaying.update(self); return }
        player?.play(); isPlaying = player?.isPlaying ?? false; NowPlaying.update(self)
    }
    func pause() {
        resumeAfterInterruption = false   // 打断期间自己点了暂停，就不再自动接着放
        if isExternal { userToggleAt = Date(); core.external?.pause(); isPlaying = false; NowPlaying.update(self); return }
        player?.pause(); isPlaying = false; NowPlaying.update(self)
    }

    func seek(_ t: Double) {
        if isExternal { core.external?.seek(max(0, min(t, duration - 0.5))); NowPlaying.update(self); return }
        player?.seek(max(0, min(t, duration - 0.5)))
        NowPlaying.update(self)
    }

    /// 跳到下一句（开唱前 0.8 秒，给字飞进来的时间）。
    func nextLine() {
        let t = currentTime
        if let l = lines.first(where: { $0.start > t + 0.9 }) { seek(l.start - 0.8) }
    }

    func previousLine() {
        let t = currentTime
        if let l = lines.last(where: { $0.start < t - 1.5 }) { seek(l.start - 0.8) } else { seek(0) }
    }

    /// 0…1 平滑音量能量（每帧调用）。
    func energy() -> Float {
        if isExternal {
            // 系统不开放外部播放的音频数据：用缓慢的固定呼吸代替
            guard isPlaying else { level *= 0.9; return level }
            let t = Date.timeIntervalSinceReferenceDate
            level = Float(0.35 + 0.18 * sin(t * 1.4) + 0.08 * sin(t * 3.1))
            return level
        }
        guard let player, player.isPlaying else { level *= 0.9; return level }
        let db = 20 * log10(max(player.rms, 0.00001))
        let e = max(0, min(1, (db + 32) / 30))
        level += (e - level) * (e > level ? 0.35 : 0.08)
        return level
    }
}

enum AppFonts {
    static let brush = "MaShanZheng-Regular"
    static let round = "ZCOOLXiaoWei-Regular"

    static func register() {
        for name in LyricFonts.bundled.map(\.id) {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        LyricFonts.activateSelected()
    }
}

/// 锁屏 / 控制中心的播放信息和按钮。
@MainActor
enum NowPlaying {
    static func setup(_ player: SongPlayer) {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak player] _ in player?.play(); return .success }
        c.pauseCommand.addTarget { [weak player] _ in player?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak player] _ in player?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak player] _ in player?.nextSong(); return .success }
        c.previousTrackCommand.addTarget { [weak player] _ in player?.previousSong(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak player] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            player?.seek(e.positionTime); return .success
        }
    }

    /// 车载蓝牙歌词：车机（特斯拉等）只认蓝牙传过去的「歌名 / 歌手」两行，
    /// 打开后把歌名那行换成当前这句歌词、歌手那行换成「歌名 - 歌手」，唱到下一句就刷新一次。
    static let carLyricsKey = "carLyrics"
    private static var carLine: Int?
    private static var artURL: URL?
    private static var art: MPMediaItemArtwork?

    private static var carOn = false
    /// CarPlay 连着时强制走车载歌词（系统「正在播放」页不给歌词区，只能借歌名那行一句句换）
    static var carPlayLyrics = false
    private static var lyricsOn: Bool { carPlayLyrics || UserDefaults.standard.bool(forKey: carLyricsKey) }

    /// 每 0.1 秒看一眼：换句了就刷新；开关刚拨过（设置页不一定拿得到播放器）也在这里补一次刷新。
    static func carLyricTick(_ p: SongPlayer) {
        let on = lyricsOn
        if on != carOn { carOn = on; update(p); return }
        guard on, p.isPlaying else { return }
        if currentLine(p) != carLine { update(p) }
    }

    private static func currentLine(_ p: SongPlayer) -> Int? {
        let t = p.currentTime
        return p.lines.lastIndex { $0.start <= t + 0.15 && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func update(_ p: SongPlayer) {
        var title = p.title, artist = p.artist
        carLine = nil
        if lyricsOn, !p.lines.isEmpty {
            let i = currentLine(p)
            carLine = i
            if let i {
                title = p.lines[i].text
                artist = p.artist.isEmpty ? p.title : "\(p.title) - \(p.artist)"
            }
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: p.title,
            MPMediaItemPropertyPlaybackDuration: p.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: p.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: p.isPlaying ? 1.0 : 0.0,
        ]
        if let u = p.cover {
            // 封面只在换图时解码一次：车载歌词每句都会走这里，每次重解大图很费电
            if u != artURL { artURL = u; art = UIImage(contentsOfFile: u.path).map { img in MPMediaItemArtwork(boundsSize: img.size) { _ in img } } }
            if let art { info[MPMediaItemPropertyArtwork] = art }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        LiveNowPlaying.sync(p)
    }
}

extension UserDefaults {
    /// 没设置过时返回默认值（`bool(forKey:)` 没设置过是 false）。
    func bool(forKey key: String, default value: Bool) -> Bool {
        object(forKey: key) == nil ? value : bool(forKey: key)
    }
}

/// 播放方式（底栏滚筒长按菜单顶上那排）
enum PlayMode: String, CaseIterable {
    case repeatOne, shuffle, order
    static let storageKey = "playMode"
    var title: String {
        switch self { case .repeatOne: "单曲循环"; case .shuffle: "随机播放"; case .order: "顺序播放" }
    }
    var icon: String {
        switch self { case .repeatOne: "repeat.1"; case .shuffle: "shuffle"; case .order: "repeat" }
    }
}
