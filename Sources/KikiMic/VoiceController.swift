import Foundation

/// 一次说话的测量结果，用来判断慢在哪里。
struct VoiceStats: Equatable {
    var active = false
    /// 从遥控器开始送声音到它说「停」的时长（≈ 按住语音键的时长）
    var streamSeconds: Double = 0
    /// 实际收到的声音时长
    var audioSeconds: Double = 0
    /// 收到的声音比真实时间落后多少秒（链路慢时会越来越大）
    var lagSeconds: Double = 0
    /// 链路速度：收到的声音秒数 ÷ 经过的真实秒数，低于 1 说明蓝牙传得比说话慢
    var speedRatio: Double = 1
    /// 遥控器说「停」之后还陆续收到的声音秒数
    var audioAfterStop: Double = 0
    /// 从遥控器说「停」到松开 Fn 的时间
    var releaseDelay: Double = 0
    var lostFrames = 0
    var kbps: Double = 0
    /// 每秒收到几个蓝牙包、平均每包多少字节（判断是连接间隔慢还是包太小）
    var packetsPerSecond: Double = 0
    var bytesPerPacket: Double = 0
}

/// 语音键的完整时序：
/// 1. 遥控器开始送声音 → 立刻按下 Fn，先垫一小段静音，让输入法有时间开始录音（开头不丢字）
/// 2. 声音一边收一边送进虚拟麦克风，不额外缓冲
/// 3. 遥控器说「停」→ 不马上松 Fn，等积压的声音全部播完、再垫一小段静音，才松开（结尾不丢字）
final class VoiceController: RemoteLinkDelegate {
    private enum State { case idle, streaming, draining }

    let link: RemoteLink
    let audio: AudioOut
    var config: () -> Config
    var onStats: (VoiceStats) -> Void = { _ in }
    var onStatus: (RemoteLink.Status) -> Void = { _ in }
    /// 「语音键当普通按键」模式下，语音键按下 / 松开时回调（主线程）。
    /// 按下 = 遥控器开始送声音，松开 = 遥控器说「停」；声音本身丢掉。
    var onVoiceButton: (_ down: Bool) -> Void = { _ in }
    private var buttonDown = false

    private var state: State = .idle
    private var fnHeld = false
    private var startedAt: Date?
    private var stoppedAt: Date?
    private var lastPacketAt = Date.distantPast
    private var samples = 0
    private var samplesAfterStop = 0
    private var bytes = 0
    private var packets = 0
    private var drainTimer: DispatchSourceTimer?
    private var statsTick = 0
    private var stats = VoiceStats()

    init(link: RemoteLink, audio: AudioOut, config: @escaping () -> Config) {
        self.link = link
        self.audio = audio
        self.config = config
        link.delegate = self
        link.shouldOpenMic = { [weak self] in self?.config().voiceSource != .mac }
    }

    // MARK: 按键动作触发（非语音键的按钮也可以绑成「语音」）

    func manualVoice(down: Bool) {
        if down { link.requestMicOpen() } else { link.requestMicClose() }
    }

    // MARK: RemoteLinkDelegate（都在 link.queue 上）

    private var macTimeout: DispatchWorkItem?
    /// 遥控器的语音键也会作为普通按键上报时，由按键那边按住 Fn，这里不再切换
    var hidVoiceKeySeen = false

    /// 选了 Mac 麦克风时：按一下语音键按下 Fn，再按一下松开（遥控器只在按下时通知一次）
    func linkVoiceKeyPressed() {
        let cfg = config()
        if cfg.voiceSource == .button { return } // 按下 / 松开由开始、停止送声音来报告
        guard cfg.voiceSource == .mac, state == .idle, !hidVoiceKeySeen else { return }
        // 有的遥控器接着会自己发「开始 / 停止送声音」，那就按住 / 松开，不在这里切换
        pendingToggle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.toggleMacFn() }
        pendingToggle = work
        link.queue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private var pendingToggle: DispatchWorkItem?
    private var macAudioHolding = false
    private var pendingRelease: DispatchWorkItem?

    private func toggleMacFn() {
        let cfg = config()
        guard !macAudioHolding else { return }
        macTimeout?.cancel()
        if fnHeld {
            kmLog.notice("mac mic: release Fn")
            releaseFn(cfg)
        } else {
            kmLog.notice("mac mic: press Fn")
            pressFn(cfg)
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.fnHeld, self.state == .idle else { return }
                self.releaseFn(self.config())
            }
            macTimeout = work
            link.queue.asyncAfter(deadline: .now() + 120, execute: work)
        }
    }

    func linkAudioStarted() {
        let cfg = config()
        if cfg.voiceSource == .button {
            guard !buttonDown else { return }
            buttonDown = true
            kmLog.notice("voice button down")
            DispatchQueue.main.async { self.onVoiceButton(true) }
            return
        }
        if cfg.voiceSource == .mac {
            // 用 Mac 麦克风：遥控器的声音不要，只把「开始 / 停止」当成按住 / 松开
            pendingToggle?.cancel()
            pendingToggle = nil
            // 刚「停止」又「开始」：当作一直按着
            if let r = pendingRelease { r.cancel(); pendingRelease = nil; return }
            // 遥控器的语音键也作为普通按键上报时，由按键那边按住 Fn
            guard !hidVoiceKeySeen, !macAudioHolding else { return }
            macTimeout?.cancel()
            macAudioHolding = true
            if !fnHeld {
                kmLog.notice("mac mic: hold Fn (remote start)")
                pressFn(cfg)
            }
            return
        }
        switch state {
        case .draining:
            // 上一句还没收尾又开始说话：接着用同一次 Fn
            cancelDrain()
            state = .streaming
            stoppedAt = nil
            return
        case .streaming:
            return
        case .idle:
            break
        }
        kmLog.notice("voice start, mode \(cfg.voiceMode.rawValue, privacy: .public)")
        state = .streaming
        startedAt = Date()
        stoppedAt = nil
        samples = 0
        samplesAfterStop = 0
        bytes = 0
        packets = 0
        stats = VoiceStats(active: true)
        audio.gain = Float(cfg.gain)
        pressFn(cfg)
        audio.enqueueSilence(seconds: Double(cfg.leadInMs) / 1000)
        publish(force: true)
    }

    func linkAudio(_ pcm: [Float], bytes n: Int) {
        guard state != .idle else { return }
        lastPacketAt = Date()
        bytes += n
        packets += 1
        samples += pcm.count
        if state == .draining { samplesAfterStop += pcm.count }
        audio.enqueue(pcm)
        publish(force: false)
    }

    func linkAudioStopped() {
        if buttonDown {
            buttonDown = false
            kmLog.notice("voice button up")
            DispatchQueue.main.async { self.onVoiceButton(false) }
            return
        }
        if macAudioHolding {
            // 遥控器按住时会一停一开，等一会儿再松开 Fn
            pendingRelease?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.macAudioHolding else { return }
                self.pendingRelease = nil
                self.macAudioHolding = false
                kmLog.notice("mac mic: release Fn (remote stop)")
                self.releaseFn(self.config())
            }
            pendingRelease = work
            link.queue.asyncAfter(deadline: .now() + 0.45, execute: work)
            return
        }
        guard state == .streaming else { return }
        state = .draining
        stoppedAt = Date()
        startDrain()
    }

    func linkStatusChanged(_ status: RemoteLink.Status) {
        if !status.isReady, state != .idle { finish() }
        if !status.isReady, macAudioHolding {
            macAudioHolding = false
            releaseFn(config())
        }
        if !status.isReady, buttonDown {
            buttonDown = false
            DispatchQueue.main.async { self.onVoiceButton(false) }
        }
        DispatchQueue.main.async { self.onStatus(status) }
    }

    // MARK: 收尾

    private func startDrain() {
        cancelDrain()
        let t = DispatchSource.makeTimerSource(queue: link.queue)
        t.schedule(deadline: .now() + 0.02, repeating: 0.02)
        t.setEventHandler { [weak self] in self?.checkDrain() }
        t.resume()
        drainTimer = t
    }

    private func cancelDrain() {
        drainTimer?.cancel()
        drainTimer = nil
    }

    private func checkDrain() {
        guard state == .draining, let stop = stoppedAt else { return }
        let cfg = config()
        let quiet = Date().timeIntervalSince(lastPacketAt) > 0.25
        let played = audio.pendingSeconds < 0.01
        let timedOut = Date().timeIntervalSince(stop) > cfg.maxDrainSeconds
        guard (quiet && played) || timedOut else { return }
        cancelDrain()
        let tail = Double(cfg.tailMs) / 1000
        audio.enqueueSilence(seconds: tail)
        link.queue.asyncAfter(deadline: .now() + tail) { [weak self] in
            guard let self, self.state == .draining else { return }
            self.finish()
        }
    }

    private func finish() {
        cancelDrain()
        kmLog.notice("voice finish: audio \(Double(self.samples) / 16000)s, after-stop \(Double(self.samplesAfterStop) / 16000)s, packets \(self.packets), bytes \(self.bytes)")
        releaseFn(config())
        if let stop = stoppedAt { stats.releaseDelay = Date().timeIntervalSince(stop) }
        state = .idle
        publish(force: true)
        stats.active = false
        let final = stats
        DispatchQueue.main.async { self.onStats(final) }
    }

    // MARK: Fn

    private func pressFn(_ cfg: Config) {
        switch cfg.voiceMode {
        case .holdFn: Keys.fn(down: true)
        case .tapFn: Keys.fnTap()
        }
        fnHeld = true
    }

    private func releaseFn(_ cfg: Config) {
        guard fnHeld else { return }
        fnHeld = false
        switch cfg.voiceMode {
        case .holdFn: Keys.fn(down: false)
        case .tapFn: Keys.fnTap()
        }
    }

    // MARK: 统计

    private func publish(force: Bool) {
        statsTick += 1
        guard force || statsTick % 8 == 0, let start = startedAt else { return }
        let now = Date()
        let streamEnd = stoppedAt ?? now
        let wall = max(0.001, streamEnd.timeIntervalSince(start))
        let audioSec = Double(samples) / 16_000
        stats.streamSeconds = wall
        stats.audioSeconds = audioSec
        stats.lagSeconds = max(0, now.timeIntervalSince(start) - audioSec)
        // 用最后一包到达的时间算：说话 5 秒、声音 10 秒才传完，速度就是 0.5 倍
        stats.speedRatio = audioSec / max(0.2, lastPacketAt.timeIntervalSince(start))
        stats.audioAfterStop = Double(samplesAfterStop) / 16_000
        stats.lostFrames = link.lostFrames
        stats.kbps = Double(bytes) * 8 / 1000 / max(0.001, now.timeIntervalSince(start))
        stats.packetsPerSecond = Double(packets) / max(0.2, lastPacketAt.timeIntervalSince(start))
        stats.bytesPerPacket = packets > 0 ? Double(bytes) / Double(packets) : 0
        let s = stats
        DispatchQueue.main.async { self.onStats(s) }
    }
}
