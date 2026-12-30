import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit.hid

@MainActor
final class AppModel: ObservableObject {
    @Published var config: Config { didSet { config.save(); configSnapshot.value = config } }
    @Published var linkStatus: RemoteLink.Status = .searching
    @Published var battery: Int?
    @Published var stats = VoiceStats()
    @Published var lastSession: VoiceStats?
    @Published var hidDevices: [String] = []
    @Published var seenButtons: [String] = []
    @Published var lastButton: String?
    @Published var outputDevices: [AudioOut.Device] = []
    @Published var currentOutput: String?
    @Published var accessibilityOK = false
    @Published var inputMonitoringOK = false
    @Published var buttonsSeized = false

    let link = RemoteLink()
    let audio = AudioOut()
    let hid = HIDRemote()
    let gestures = GestureRecognizer()
    private(set) var voice: VoiceController!
    /// 给蓝牙线程读配置用
    private let configSnapshot: LockedBox<Config>
    private var repeatTimers: [String: Timer] = [:]
    private var permissionTimer: Timer?

    init() {
        let cfg = Config.load()
        config = cfg
        configSnapshot = LockedBox(cfg)
        let snap = configSnapshot
        voice = VoiceController(link: link, audio: audio, config: { snap.value })
        voice.onStats = { [weak self] s in
            guard let self else { return }
            self.stats = s
            if !s.active { self.lastSession = s }
        }
        voice.onStatus = { [weak self] st in
            guard let self else { return }
            self.linkStatus = st
            self.updateSwallower()
            self.battery = self.link.battery
        }
        gestures.bindingFor = { [weak self] id in self?.binding(for: id) ?? ButtonBinding() }
        gestures.perform = { [weak self] a, _ in self?.run(a) }
        gestures.holdBegan = { [weak self] a, id in self?.beginHold(a, id: id) }
        gestures.holdEnded = { [weak self] a, id in self?.endHold(a, id: id) }
        hid.onButton = { [weak self] id, down in
            guard let self else { return }
            kmLog.notice("button \(id, privacy: .public) \(down ? "down" : "up", privacy: .public)")
            if HIDRemote.voiceKeyIDs.contains(id) {
                self.voice.hidVoiceKeySeen = true
                // 按住语音键时，小米遥控器有时会每 0.2~0.3 秒松开再按下一次。
                // 松开后等一会儿，期间又按下就当没松开过，免得 Fn 被切成一下一下的。
                if down, let pending = self.pendingVoiceUp.removeValue(forKey: id) {
                    pending.cancel()
                    return
                }
                if !down {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.pendingVoiceUp.removeValue(forKey: id)
                        self.gestures.handle(id: id, down: false)
                    }
                    self.pendingVoiceUp[id] = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.voiceUpGrace, execute: work)
                    return
                }
            }
            if down {
                self.lastButton = id
                if !self.seenButtons.contains(id) { self.seenButtons.append(id) }
            }
            self.gestures.handle(id: id, down: down)
        }
        hid.onDevicesChanged = { [weak self] names in
            self?.hidDevices = names
            self?.updateSwallower()
        }
        voice.onVoiceButton = { [weak self] down in
            guard let self else { return }
            let id = HIDRemote.voiceButtonID
            kmLog.notice("button \(id, privacy: .public) \(down ? "down" : "up", privacy: .public)")
            if down {
                self.lastButton = id
                if !self.seenButtons.contains(id) { self.seenButtons.append(id) }
            }
            self.gestures.handle(id: id, down: down)
        }
    }

    func start() {
        refreshPermissions()
        if !accessibilityOK { promptAccessibility() }
        if !inputMonitoringOK { IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
        restartAudio()
        kmLog.notice("audio output: \(self.currentOutput ?? "none", privacy: .public)")
        restartHID()
        link.start()
        // 用户在系统设置里授权后自动生效
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let hadInput = self.inputMonitoringOK
                self.refreshPermissions()
                if !hadInput, self.inputMonitoringOK { self.restartHID() }
                self.updateSwallower()
            }
        }
    }

    func restartAudio() {
        audio.start(deviceName: config.outputDevice)
        outputDevices = AudioOut.outputDevices()
        currentOutput = audio.currentDevice?.name
    }

    func restartHID() {
        hid.start(vendorIDs: HIDRemote.defaultVendorIDs + config.extraVendorIDs, seize: config.seizeButtons)
        buttonsSeized = hid.seized
        hidDevices = hid.deviceNames
        updateSwallower()
        kmLog.notice("HID open result \(self.hid.lastOpenResult), seized \(self.hid.seized), devices \(self.hid.deviceNames, privacy: .public)")
    }

    /// 没独占遥控器时，把语音键顺带发出的 F5 吃掉，免得按住时一直「嘟嘟」响
    /// 语音键松开后等多久才算真的松开
    static let voiceUpGrace: TimeInterval = 0.45
    private var pendingVoiceUp: [String: DispatchWorkItem] = [:]
    private var remapApplied = false

    func updateSwallower() {
        // 遥控器的按键通道（重新）连上时，在驱动层把 F5 改掉
        let hidNow = !hidDevices.isEmpty
        if hidNow, !remapApplied { RemoteKeyRemap.apply() }
        remapApplied = hidNow
        // 不看「独占成功」与否：独占报成功、F5 照样漏的情况也有；
        // 也不只看按键通道：权限丢了读不到按键时，系统照样收到 F5。遥控器任一通道连着就拦。
        let want = !hidDevices.isEmpty || linkStatus.isReady
        if want, accessibilityOK { KeySwallower.install() }
        if KeySwallower.active != want {
            KeySwallower.active = want
            kmLog.notice("swallow F5: \(want)")
        }
    }

    func refreshPermissions() {
        let ax = AXIsProcessTrusted()
        let im = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        if ax != accessibilityOK || im != inputMonitoringOK {
            kmLog.notice("permissions: accessibility \(ax), input monitoring \(im)")
        }
        accessibilityOK = ax
        inputMonitoringOK = im
    }

    func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 按键映射

    func binding(for id: String) -> ButtonBinding {
        if let b = config.bindings[id] { return b }
        // 遥控器的语音通道没连上时，语音键退回成「按住 Fn + Mac 麦克风」，至少能用
        if HIDRemote.voiceKeyIDs.contains(id), config.voiceSource != .button, !linkStatus.isReady || config.voiceSource == .mac {
            return ButtonBinding(single: Action(kind: .holdFn, title: "按住 Fn（用 Mac 麦克风）"))
        }
        // 没能独占时，系统本来就会执行按键原来的功能，这里再补一次会重复（比如回车按两次）
        guard buttonsSeized || id == HIDRemote.voiceButtonID else { return ButtonBinding() }
        return ButtonBinding(single: HIDRemote.defaultActions[id])
    }

    func setBinding(_ id: String, _ gesture: GestureRecognizer.Gesture, _ action: Action?) {
        var b = binding(for: id)
        switch gesture {
        case .single: b.single = action
        case .double: b.double = action
        case .long: b.long = action
        }
        config.bindings[id] = b
    }

    func resetBinding(_ id: String) {
        config.bindings.removeValue(forKey: id)
    }

    func name(for id: String) -> String {
        config.buttonNames[id] ?? HIDRemote.knownNames[id] ?? id
    }

    func run(_ a: Action) {
        switch a.kind {
        case .none: break
        case .key:
            if let c = a.keyCode { Keys.press(CGKeyCode(c), modifiers: Keys.modifiers(from: a.modifiers ?? [])) }
        case .media:
            if let m = a.media { Keys.media(m) }
        case .voice:
            // 单击绑定成语音：点一下开始，再点一下结束
            voiceToggle()
        case .fnTap, .holdFn, .fnPress:
            Keys.fnTap()
        case .fnDouble, .dictation:
            Keys.fnDouble()
        case .text:
            if let t = a.text { Keys.type(t) }
        case .openApp:
            if let p = a.appPath {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: .init())
            }
        }
    }

    private var manualVoiceOn = false
    private func voiceToggle() {
        manualVoiceOn.toggle()
        voice.manualVoice(down: manualVoiceOn)
    }

    private func beginHold(_ a: Action, id: String) {
        if a.kind == .fnPress {
            kmLog.notice("voice start (Fn)")
            Keys.fnTap()
            return
        }
        if a.kind == .dictation {
            kmLog.notice("dictation start (Fn Fn)")
            Keys.fnDouble()
            return
        }
        if a.kind == .key, a.hold == true, let c = a.keyCode {
            Keys.key(CGKeyCode(c), down: true, modifiers: Keys.modifiers(from: a.modifiers ?? []))
            return
        }
        if a.kind == .holdFn {
            kmLog.notice("Fn down (\(id, privacy: .public))")
            Keys.fn(down: true)
            return
        }
        if a.kind == .voice {
            voice.manualVoice(down: true)
            return
        }
        run(a)
        // 0.4 秒后开始连发
        let t = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.run(a) }
        }
        t.fireDate = Date().addingTimeInterval(0.4)
        RunLoop.main.add(t, forMode: .common)
        repeatTimers[id] = t
    }

    private func endHold(_ a: Action, id: String) {
        if a.kind == .fnPress {
            kmLog.notice("voice stop (Fn)")
            Keys.fnTap()
            return
        }
        if a.kind == .dictation {
            kmLog.notice("dictation stop (Fn Fn)")
            Keys.fnDouble()
            return
        }
        if a.kind == .key, a.hold == true, let c = a.keyCode {
            Keys.key(CGKeyCode(c), down: false, modifiers: Keys.modifiers(from: a.modifiers ?? []))
            return
        }
        if a.kind == .holdFn {
            kmLog.notice("Fn up (\(id, privacy: .public))")
            Keys.fn(down: false)
            return
        }
        if a.kind == .voice {
            voice.manualVoice(down: false)
            return
        }
        repeatTimers.removeValue(forKey: id)?.invalidate()
    }
}

/// 线程安全地读写一个值
final class LockedBox<T> {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
