import AVFoundation
import CoreAudio
import Foundation

/// 把遥控器的声音实时送进虚拟麦克风（BlackHole 2ch、MiRemoteV 2ch 等回环设备），
/// 豆包 / Typeless 等语音输入法从这个设备收音。
final class AudioOut {
    struct Device: Hashable, Identifiable {
        let id: AudioDeviceID
        let name: String
    }

    /// 自动选择时按这个顺序找回环设备
    static let preferredNames = ["Kiki Mic", "BlackHole 2ch", "MiRemoteV 2ch", "Remote Buddy Mic", "BlackHole"]

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let lock = NSLock()
    private var pendingSamples = 0
    private var configObserver: NSObjectProtocol?
    private var lastStart = Date.distantPast
    private var requestedDevice: String?

    private(set) var currentDevice: Device?
    var gain: Float = 2.0

    /// 已排队、还没播完的秒数
    var pendingSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(pendingSamples) / 16_000
    }

    init() {
        engine.attach(player)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            // 设备变化（比如虚拟声卡重装）后引擎会停，重新接上；刚重启过的不再触发，避免循环
            guard let self, Date().timeIntervalSince(self.lastStart) > 1 else { return }
            self.start(deviceName: self.requestedDevice)
        }
    }

    /// 选好输出设备并保持引擎常开，这样按下语音键时不用等引擎启动。
    @discardableResult
    func start(deviceName: String?) -> Bool {
        lastStart = Date()
        requestedDevice = deviceName
        engine.stop()
        let devices = Self.outputDevices()
        let target: Device? = {
            if let n = deviceName, !n.isEmpty, let d = devices.first(where: { $0.name == n }) { return d }
            for n in Self.preferredNames {
                if let d = devices.first(where: { $0.name.hasPrefix(n) }) { return d }
            }
            return nil
        }()
        guard let target, let au = engine.outputNode.audioUnit else {
            currentDevice = nil
            return false
        }
        var id = target.id
        AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                             &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            engine.prepare()
            try engine.start()
            player.play()
            currentDevice = target
            return true
        } catch {
            currentDevice = nil
            return false
        }
    }

    func enqueue(_ samples: [Float]) {
        guard !samples.isEmpty, engine.isRunning,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        let ch = buf.floatChannelData![0]
        let g = gain
        for i in 0..<samples.count { ch[i] = max(-1, min(1, samples[i] * g)) }
        lock.lock(); pendingSamples += samples.count; lock.unlock()
        let n = samples.count
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.pendingSamples = max(0, self.pendingSamples - n); self.lock.unlock()
        }
    }

    func enqueueSilence(seconds: Double) {
        let n = Int(seconds * 16_000)
        if n > 0 { enqueue([Float](repeating: 0, count: n)) }
    }

    /// 丢掉还没播的声音（取消时用）
    func flush() {
        player.stop()
        lock.lock(); pendingSamples = 0; lock.unlock()
        if engine.isRunning { player.play() }
    }

    // MARK: CoreAudio 设备列表

    static func outputDevices() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard hasOutput(id), let name = name(of: id) else { return nil }
            return Device(id: id, name: name)
        }
    }

    private static func hasOutput(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                              mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func name(of id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let n = name else { return nil }
        return n.takeRetainedValue() as String
    }
}
