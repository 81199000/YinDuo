import AVFoundation
import AudioToolbox

/// 带音效链的播放器（替代 AVAudioPlayer）：
/// 播放槽 ×4（播放节点 → 切歌渐变增益）→ 合流 → 汽水音效内核（所选音效）→ 汽水音效内核（外放增强）→ 用户 10 段均衡器 → 输出。
/// 汽水音效由汽水自己的 byte_audio_tuner 内核执行（Packages/QishuiTuner），输出与汽水逐采样一致；
/// 内核是可选依赖：没带 Packages/QishuiTuner 时两个音效节点换成直通混音节点，汽水音效自动关闭（见 QishuiTunerNode.swift）；
/// 没选音效时内核整段直通，等于原声。
/// 切歌过渡：新歌装进空槽从 0 渐入，旧歌所在槽渐出到 0 后停（CrossfadeCore.swift 的等功率曲线，逐采样）；
/// 渐变都在合流之前，音效 / 均衡器链路一条不变；睡眠淡出乘在合流节点上，管所有槽。
@MainActor
final class EffectPlayer {
    /// 一个播放槽：播放节点 + 逐采样增益。
    /// 只在主线程用（完成回调也是回主线程才碰），标 @unchecked Sendable 免得闭包捕获报警。
    private final class Deck: @unchecked Sendable {
        let node = AVAudioPlayerNode()
        let fader = CrossfadeFaderNode.make()
        var file: AVAudioFile?
        var startFrame: AVAudioFramePosition = 0
        var duration: Double = 0
        /// 每次装歌 / 停都 +1：旧的完成回调、延时停一律作废。
        var token = 0
        /// 正在渐出、到点会被停掉的旧歌。
        var retiring = false
        /// play() 时要从 0 渐入多少秒（装歌时还没开放，坡先不起，免得没出声就走完了）。
        var pendingFadeIn: Double = 0
        var later: DispatchWorkItem?
        /// 边下边播：文件还在写，按已写好的部分分段排（见 topUp）
        var stream: AudioStreamHandle?
        /// 下一段从哪一帧排起
        var nextFrame: AVAudioFramePosition = 0
        /// 已排、还没放完的段数
        var queued = 0
        /// 数据没跟上：节点暂停等下载
        var stalled = false
        /// 卡住那一刻的位置（节点暂停后拿不到 playerTime，进度停在这）
        var stallTime: Double = 0
        /// 整首已放完、节点里没有排着的音频了：再点播放要从头排
        var ended = false
        var unit: CrossfadeFaderUnit? { CrossfadeFaderNode.unit(fader) }
        var busy: Bool { file != nil }
    }

    private let engine = AVAudioEngine()
    private let decks = (0..<4).map { _ in Deck() }
    private var active: Deck
    /// 各槽合流（睡眠淡出乘在这里）。
    private let bus = AVAudioMixerNode()
    /// 汽水音效（智能音效 / 360 环绕 Pro / … 九选一）。
    private let effect = QishuiTunerNode.make()
    /// 外放增强（扬声器播放时叠加，汽水同样是单独一条链）。
    private let speaker = QishuiTunerNode.make()
    /// 用户均衡器。
    private let userEQ = AVAudioUnitEQ(numberOfBands: EQPreset.frequencies.count)

    private(set) var isPlaying = false
    var duration: Double { active.duration }
    /// 播完一首（自然结束）时回调。
    var onFinish: (() -> Void)?
    /// 边下边播的下载失败了（数据断在半路）：交给 SongPlayer 重新取这首，接着当前位置放。
    var onStreamFailed: (() -> Void)?
    /// 输出电平（0…1 粗略 RMS），给鱼池水面用。
    nonisolated(unsafe) private(set) var rms: Float = 0
    /// App 在后台：音频线程据此跳过只给画面用的活
    nonisolated(unsafe) static var background = false

    init() {
        active = decks[0]
        for unit in [bus, effect, speaker, userEQ] as [AVAudioNode] { engine.attach(unit) }
        for (i, d) in decks.enumerated() {
            engine.attach(d.node)
            engine.attach(d.fader)
            engine.connect(d.node, to: d.fader, format: nil)
            engine.connect(d.fader, to: bus, fromBus: 0, toBus: AVAudioNodeBus(i), format: nil)
        }
        let chain: [AVAudioNode] = [bus, effect, speaker, userEQ, engine.mainMixerNode]
        for (a, b) in zip(chain, chain.dropFirst()) { engine.connect(a, to: b, format: nil) }
        for (i, band) in userEQ.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = EQPreset.frequencies[i]
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let ch = buffer.floatChannelData else { return }
            let data = ch[0]
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in stride(from: 0, to: n, by: 4) { sum += data[i] * data[i] }
            self?.rms = sqrt(sum / Float(max(1, n / 4))) / max(EffectPlayer.tapVolume, 0.05)
            // 鱼池节拍：这里只把样本拷进环（不做 FFT），频谱在鱼池帧里算（App/PondBeat.swift）
            let right: UnsafePointer<Float>? = buffer.format.channelCount > 1 && !buffer.format.isInterleaved ? UnsafePointer(ch[1]) : nil
            if buffer.format.isInterleaved && buffer.format.channelCount > 1 { return }
            guard !EffectPlayer.background else { return }   // 后台鱼池不画，不喂节拍
            PondBeat.ring.write(left: data, right: right, frames: n, sampleRate: buffer.format.sampleRate)
        }
        engine.prepare()
    }

    // MARK: 播放控制

    /// 装一首歌。fade > 0：正在出声的旧歌在 fade 秒内渐出（接着它现在的增益往下走），新歌在 play() 时从 0 渐入 fade 秒；
    /// fade = 0 = 跟以前一样硬切。
    func load(_ url: URL, fade: Double = 0, stream: AudioStreamHandle? = nil) throws {
        let f: AVAudioFile
        do { f = try AVAudioFile(forReading: url) } catch { stopAll(); throw error }
        // 还在出声的槽：要渐就渐出（已经在渐出的接着它自己的坡走，不重起）；不出声的直接停。
        // 不渐（关）= 跟以前一样全停硬切。
        var anyAudible = false
        PlayTrace.note("切歌 fade \(String(format: "%.2f", fade)) 槽：" + decks.map { d in
            d.busy ? "[\(d === active ? "当前" : "旧")\(d.node.isPlaying ? "在响" : "停")\(d.stalled ? "卡" : "")\(d.retiring ? "渐出" : "")\(d.stream != nil ? "流" : "")]" : "[空]"
        }.joined())
        for d in decks where d.busy {
            if fade > 0 && d.node.isPlaying {
                anyAudible = true
                if !d.retiring || d === active { retire(d, over: fade) }
            } else {
                stopDeck(d)
            }
        }
        if !anyAudible { flushEffects() }
        let d = freeDeck()
        d.file = f
        d.stream = stream
        d.duration = Double(f.length) / f.processingFormat.sampleRate
        d.startFrame = 0
        d.retiring = false
        d.unit?.ramp(to: fade > 0 ? 0 : 1, seconds: 0)
        d.pendingFadeIn = fade
        active = d
        schedule(d)
        isPlaying = false
    }

    /// 引擎起不来时 isPlaying 为 false：按钮跟着它走，不能没声音还显示在放。
    func play() {
        if !resume() { pause() }
    }

    /// 真正起播，返回有没有起来。引擎被系统停过的，节点里排好的音频已经丢了，只重启引擎不会出声，要从停下的位置重排。
    private func resume() -> Bool {
        guard active.busy else { return false }
        if isPlaying, !engine.isRunning { scheduleLost = true }
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch {
                PlayTrace.note("音频引擎起不来：\(error)")
                return false
            }
        }
        let d = active
        if scheduleLost || d.ended {
            let at = d.ended ? 0 : resumePoint(d)
            for o in decks where o !== d && o.busy { stopDeck(o) }
            flushEffects()
            d.token += 1
            d.node.stop()
            if let file = d.file {
                d.startFrame = AVAudioFramePosition(max(0, min(at, d.duration - 0.3)) * file.processingFormat.sampleRate)
            }
            schedule(d)
            scheduleLost = false
        }
        d.later?.cancel(); d.later = nil
        if d.pendingFadeIn > 0 {
            d.unit?.ramp(to: 1, seconds: d.pendingFadeIn, from: 0)
            d.pendingFadeIn = 0
        } else if d.retiring {
            // 切歌渐出到一半又点了播放（或下一首取失败退回来）：从当前增益渐回来
            d.unit?.ramp(to: 1, seconds: CrossfadeChoice.shortSeconds)
        }
        d.retiring = false
        if !d.stalled { d.node.play() }
        pausedAt = nil
        deadTicks = 0
        isPlaying = true
        return true
    }

    /// 引擎被系统停掉过（切输出设备 / 采样率变 / 打断），排好的音频作废，下次起播要重排
    private var scheduleLost = false
    /// 最近一次读到的渲染位置：引擎停了以后节点报不出位置，靠它接着放
    private var lastRendered: (deck: ObjectIdentifier, token: Int, time: Double)?
    private var deadTicks = 0

    private func resumePoint(_ d: Deck) -> Double {
        if let p = pausedAt, p.deck == ObjectIdentifier(d), p.token == d.token { return p.time }
        if let p = lastRendered, p.deck == ObjectIdentifier(d), p.token == d.token { return p.time }
        return d.file.map { Double(d.startFrame) / $0.processingFormat.sampleRate } ?? 0
    }

    /// 音频硬件变了、引擎被系统停掉：在放就接着放；这次没起来由 watch() 再试。
    func recover() {
        guard active.busy, !engine.isRunning else { return }
        scheduleLost = true
        if isPlaying { _ = resume() }
    }

    /// 每 0.1 秒核一次：说在放、引擎却停了 → 每 1 秒重试，3 次都起不来就如实变成暂停。
    /// 等 1 秒再动手：来电等打断的通知会先到，由打断流程处理。
    func watch() {
        guard isPlaying else { deadTicks = 0; return }
        if engine.isRunning { deadTicks = 0; _ = position(heard: false); return }
        deadTicks += 1
        guard deadTicks % 10 == 0 else { return }
        if !resume(), deadTicks >= 30 { pause() }
    }

    func pause() {
        if isPlaying, !engine.isRunning { scheduleLost = true }
        // 暂停后节点不再渲染、拿不到 playerTime，会退回段首：先记下此刻位置，暂停期间就报这个
        if active.busy, active.stalled { pausedAt = (ObjectIdentifier(active), active.token, active.stallTime) }
        if active.busy, active.node.isPlaying { pausedAt = (ObjectIdentifier(active), active.token, position(heard: true)) }
        for d in decks where d.busy { d.node.pause() }
        // 引擎也停：只停节点时引擎还在往外送静音，系统按「还在出声」判断，控制中心按钮一直显示在播放
        if engine.isRunning { engine.pause() }
        isPlaying = false
    }

    /// 暂停时冻结的位置（按槽的 token 认，换歌 / 跳转后作废）
    private var pausedAt: (deck: ObjectIdentifier, token: Int, time: Double)?

    func stop() { stopAll() }

    /// 手动切歌：下一首还没取好时，先把当前这首在 seconds 秒内渐出再暂停（不再一下掐断）。
    /// 位置停在原处；在这期间又点了播放就渐回来。
    func fadeOutForSwitch(_ seconds: Double) {
        let d = active
        guard d.busy, d.node.isPlaying, seconds > 0 else { pause(); return }
        d.retiring = true
        d.unit?.ramp(to: 0, seconds: seconds)
        let tok = d.token
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, d.token == tok, d.retiring else { return }
                d.node.pause()
                if d === self.active { self.isPlaying = false }
            }
        }
        d.later?.cancel(); d.later = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.03, execute: w)
        isPlaying = false
    }

    /// 睡眠定时淡出用的音量系数（0…1，乘在合流节点上，所有槽一起）。换歌不重置；由 SleepMode 每 0.25 秒小步调。
    var fadeGain: Float = 1 { didSet { bus.outputVolume = max(0, min(1, fadeGain)) } }

    /// 用户音量（0…1，Mac 胶囊上的音量键调）：乘在总输出上，在音效 / 均衡器之后，不影响睡眠淡出。
    /// 鱼池电平按音量折回去，调小音量鱼池不跟着变安静。
    var userVolume: Float = 1 {
        didSet {
            let v = max(0, min(1, userVolume))
            engine.mainMixerNode.outputVolume = v
            EffectPlayer.tapVolume = v
        }
    }
    nonisolated(unsafe) private static var tapVolume: Float = 1

    /// 耳朵此刻听到的位置。
    /// - playerTime 的采样数按播放节点自己的采样率算（不一定等于文件采样率，Hi-Res 96k 文件按 44.1k 除会越走越偏）；
    /// - 渲染出来的声音还要过 IO 缓冲 + 输出延迟（蓝牙耳机 0.2 秒上下）才进耳朵，歌词按听到的时间走。
    var currentTime: Double { position(heard: true) }

    /// 已经渲染到的位置（不扣输出延迟）：自然切歌按这个算还剩多少，渐出才能正好在文件结尾收完。
    var renderedRemaining: Double { max(0, active.duration - position(heard: false)) }

    private func position(heard: Bool) -> Double {
        let d = active
        guard let file = d.file else { return 0 }
        let base = Double(d.startFrame) / file.processingFormat.sampleRate
        if !isPlaying, let p = pausedAt, p.deck == ObjectIdentifier(d), p.token == d.token, !d.node.isPlaying { return p.time }
        if d.stalled { return max(base, d.stallTime) }
        guard let nodeTime = d.node.lastRenderTime, nodeTime.isSampleTimeValid,
              let t = d.node.playerTime(forNodeTime: nodeTime), t.sampleRate > 0 else { return resumePoint(d) }
        let rendered = Double(t.sampleTime) / t.sampleRate
        if engine.isRunning, !scheduleLost {
            lastRendered = (ObjectIdentifier(d), d.token, min(d.duration, max(base, base + rendered)))
        }
        let played = rendered - (heard && isPlaying ? outputDelay : 0)
        return min(d.duration, max(base, base + played))
    }

    /// 从渲染到出声的延迟（秒）；换耳机 / 蓝牙时刷新。
    private(set) var outputDelay: Double = 0
    func refreshOutputDelay() {
        let s = AVAudioSession.sharedInstance()
        outputDelay = max(0, min(0.6, s.outputLatency + s.ioBufferDuration))
    }

    func seek(_ seconds: Double) {
        let d = active
        guard let file = d.file else { return }
        let wasPlaying = isPlaying
        let othersAudible = decks.contains { $0 !== d && $0.busy && $0.node.isPlaying }
        if !othersAudible { flushEffects() }      // 还有旧歌在渐出时不清音效内核（清了旧歌那半截会咔一下）
        d.token += 1
        d.node.stop()
        d.startFrame = AVAudioFramePosition(max(0, min(seconds, d.duration - 0.3)) * file.processingFormat.sampleRate)
        schedule(d)
        isPlaying = false
        if wasPlaying { play() }
    }

    // MARK: 槽位

    /// 旧歌渐出：完成回调作废（不算「播完」），渐完再停。
    private func retire(_ d: Deck, over seconds: Double) {
        d.token += 1
        d.retiring = true
        d.pendingFadeIn = 0
        d.unit?.ramp(to: 0, seconds: seconds)
        let tok = d.token
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, d.token == tok, d !== self.active else { return }
                self.stopDeck(d)
            }
        }
        d.later?.cancel(); d.later = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1, execute: w)
    }

    /// 找个空槽；连点切歌把槽占满时，挪用最早开始渐出的那个（它已经最安静）。
    private func freeDeck() -> Deck {
        if let d = decks.first(where: { $0 !== active && !$0.busy }) { return d }
        let d = decks.first { $0 !== active && $0.retiring } ?? decks.first { $0 !== active }!
        stopDeck(d)
        return d
    }

    private func stopDeck(_ d: Deck) {
        d.token += 1
        d.later?.cancel(); d.later = nil
        d.node.stop()
        d.file = nil
        d.stream = nil
        d.queued = 0
        d.stalled = false
        d.duration = 0
        d.retiring = false
        d.pendingFadeIn = 0
        d.unit?.ramp(to: 1, seconds: 0)
    }

    private func stopAll() {
        for d in decks { stopDeck(d) }
        flushEffects()
        isPlaying = false
    }

    private func flushEffects() {
        QishuiTunerNode.unit(effect)?.flush()
        QishuiTunerNode.unit(speaker)?.flush()
    }

    private func schedule(_ d: Deck) {
        guard let file = d.file else { return }
        d.queued = 0
        d.stalled = false
        d.ended = false
        if let stream = d.stream, !stream.isComplete {
            d.nextFrame = d.startFrame
            topUp(d)
            return
        }
        let frames = AVAudioFrameCount(max(0, file.length - d.startFrame))
        guard frames > 0 else { return }
        let tok = d.token
        d.node.scheduleSegment(file, startingFrame: d.startFrame, frameCount: frames, at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, d.token == tok, d === self.active else { return }
                d.ended = true
                self.isPlaying = false
                self.onFinish?()
            }
        }
    }

    /// 边下边播：按已写好的部分往前排，最多压两段（每段 ≤6 秒）；数据没到就暂停节点等，到了再接着放。
    /// 每段新开一个 AVAudioFile：读到还没写的地方出过错的文件对象会一直坏（flac 实测），新开的不受影响。
    private func topUp(_ d: Deck) {
        guard let file = d.file, let stream = d.stream else { return }
        let length = file.length, rate = file.processingFormat.sampleRate
        let tok = d.token
        while d.queued < 2, d.nextFrame < length {
            let avail = stream.availableFrames(length: length, rate: rate)
            let n = min(avail - d.nextFrame, AVAudioFramePosition(rate * 6))
            // 没下完时攒够 1 秒再排，免得排一堆零碎小段
            guard n > 0, n >= AVAudioFramePosition(rate) || avail >= length else { break }
            let f = (try? AVAudioFile(forReading: file.url)) ?? file
            let from = d.nextFrame
            d.nextFrame += n
            d.queued += 1
            d.node.scheduleSegment(f, startingFrame: from, frameCount: AVAudioFrameCount(n), at: nil,
                                   completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, d.token == tok else { return }
                    d.queued -= 1
                    if d.nextFrame >= length && d.queued == 0 {
                        guard d === self.active else { return }
                        d.ended = true
                        self.isPlaying = false
                        self.onFinish?()
                        return
                    }
                    self.topUp(d)
                }
            }
        }
        if d.queued > 0 {
            if d.stalled {
                d.stalled = false
                if isPlaying && (d === active || d.retiring) { d.node.play() }
            }
            return
        }
        guard d.nextFrame < length else { return }
        // 一段都没排上：数据没跟上。暂停节点（进度停住、歌词不跑），隔 0.3 秒再看
        if !d.stalled {
            if d === active { d.stallTime = position(heard: false) }
            d.stalled = true
            if d.node.isPlaying { d.node.pause() }
        }
        if stream.failed {
            if d === active { onStreamFailed?() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, d.token == tok, d.stream === stream else { return }
                self.topUp(d)
            }
        }
    }

    /// 正在放的这首是不是边下边播、还没下完（缓存 / 下载要等下完再存）。
    var activeStreamPending: Bool { active.stream.map { !$0.isComplete } ?? false }

    // MARK: 音效

    /// 套用（或清掉）汽水音效。
    func applySmart(json: String?) { QishuiTunerNode.unit(effect)?.setConfig(json) }

    /// 外放增强：传 nil 关闭。
    func applySpeaker(json: String?) { QishuiTunerNode.unit(speaker)?.setConfig(json) }

    /// 用户均衡器（每段 dB，-12…+12）。
    func applyUserEQ(_ gains: [Float]) {
        for (i, band) in userEQ.bands.enumerated() { band.gain = i < gains.count ? gains[i] : 0 }
        // 全部提升时整体压一点，避免削波
        userEQ.globalGain = -max(0, gains.max() ?? 0) * 0.5
    }
}

/// 均衡器预设（10 段，dB）。
enum EQPreset: String, CaseIterable, Identifiable {
    case flat = "原声", pop = "流行", rock = "摇滚", vocal = "人声", bass = "重低音", classical = "古典", electronic = "电子", soft = "柔和"
    var id: String { rawValue }

    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let labels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    var gains: [Float] {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .pop: return [-1, 1, 3, 4, 3, 0, -1, 1, 2, 3]
        case .rock: return [5, 4, 2, -1, -2, -1, 2, 4, 5, 5]
        case .vocal: return [-3, -2, -1, 1, 3, 4, 4, 2, 0, -1]
        case .bass: return [7, 6, 5, 3, 1, 0, 0, 0, 0, 0]
        case .classical: return [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]
        case .electronic: return [6, 5, 1, 0, -2, 1, 0, 1, 5, 6]
        case .soft: return [1, 1, 0, 0, 0, 0, -1, -2, -3, -4]
        }
    }
}
