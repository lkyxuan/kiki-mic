import CoreBluetooth
import Foundation

protocol RemoteLinkDelegate: AnyObject {
    /// 以下回调都在 RemoteLink.queue 上
    func linkVoiceKeyPressed()
    func linkAudioStarted()
    func linkAudio(_ pcm: [Float], bytes: Int)
    func linkAudioStopped()
    func linkStatusChanged(_ status: RemoteLink.Status)
}

/// 通过 Mac 自带蓝牙连接遥控器的语音服务（ATVV）。
/// 遥控器本身由系统配对并当作键盘使用，这里只是在已连接的设备上额外打开语音通道。
final class RemoteLink: NSObject {
    enum Status: Equatable {
        case bluetoothOff
        case unauthorized
        case searching
        case connecting(String)
        case ready(name: String, version: UInt16, frameSize: Int)
        case failed(String)

        var text: String {
            switch self {
            case .bluetoothOff: return "蓝牙未打开"
            case .unauthorized: return "没有蓝牙权限"
            case .searching: return "正在找遥控器…（请先在系统蓝牙里配对）"
            case .connecting(let n): return "正在连接 \(n)…"
            case .ready(let n, let v, let f): return "\(n) 已就绪（ATVV \(String(format: "%X.%02X", v >> 8, v & 0xFF))，帧 \(f) 字节）"
            case .failed(let m): return "出错：\(m)"
            }
        }

        var isReady: Bool { if case .ready = self { return true } else { return false } }
    }

    let queue = DispatchQueue(label: "kiki.mic.ble", qos: .userInteractive)
    weak var delegate: RemoteLinkDelegate?
    /// 按下语音键时要不要打开遥控器麦克风（选 Mac 麦克风时不开）
    var shouldOpenMic: () -> Bool = { true }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var caps: ATVVCaps = .fallback
    private var capsConfirmed = false
    private var assembler = ATVVFrameAssembler()
    private var streaming = false
    private var micRequested = false
    private var streamID: UInt8 = 0
    private var openFallback: DispatchWorkItem?
    private var pollTimer: DispatchSourceTimer?

    private(set) var status: Status = .searching {
        didSet {
            if status != oldValue {
                kmLog.notice("link status: \(self.status.text, privacy: .public)")
                delegate?.linkStatusChanged(status)
            }
        }
    }
    private(set) var battery: Int?
    var lostFrames: Int { assembler.lostFrames }

    func start() {
        central = CBCentralManager(delegate: self, queue: queue)
    }

    // MARK: 开麦 / 关麦

    func requestMicOpen() {
        queue.async { self._openMic() }
    }

    func requestMicClose() {
        queue.async { self._closeMic() }
    }

    private func _openMic() {
        guard capsConfirmed, !micRequested, !streaming else { return }
        micRequested = true
        write(ATVV.micOpen(version: caps.version))
        // 有的固件只认 capture 模式，1 秒没回音再试一次
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.micRequested, !self.streaming, self.caps.version >= 0x0100 else { return }
            self.write(ATVV.micOpen(version: self.caps.version, captureMode: true))
        }
        openFallback = work
        queue.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func _closeMic() {
        guard micRequested || streaming else { return }
        write(ATVV.micClose(version: caps.version, streamID: streamID))
        micRequested = false
    }

    private func write(_ data: Data) {
        guard let p = peripheral, let c = txChar else { return }
        let type: CBCharacteristicWriteType = c.properties.contains(.write) ? .withResponse : .withoutResponse
        p.writeValue(data, for: c, type: type)
    }

    // MARK: 触发系统配对

    private var pairing = false

    /// 读一遍遥控器所有可读的特征值。读到需要加密的特征时，macOS 会自动发起配对（绑定），
    /// 配对完成后系统才会把遥控器当成键盘，普通按键才能用。
    func forcePair() {
        queue.async {
            guard let p = self.peripheral else { return }
            self.pairing = true
            kmLog.notice("force pair: discovering all services")
            p.discoverServices(nil)
        }
    }

    // MARK: 找设备

    private func attach() {
        guard central.state == .poweredOn, peripheral == nil else { return }
        let found = central.retrieveConnectedPeripherals(withServices: [ATVV.service])
        if pollTimer == nil {
            let hid = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: "1812")])
            kmLog.notice("connected ATVV peripherals: \(found.map { $0.name ?? "?" }, privacy: .public); HID peripherals: \(hid.map { $0.name ?? "?" }, privacy: .public)")
        }
        if let p = found.first {
            stopPolling()
            peripheral = p
            p.delegate = self
            status = .connecting(p.name ?? "遥控器")
            central.connect(p, options: nil)
        } else {
            status = .searching
            startPolling()
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.attach() }
        t.resume()
        pollTimer = t
    }

    private func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func resetLink() {
        if streaming { streaming = false; delegate?.linkAudioStopped() }
        peripheral = nil
        txChar = nil
        capsConfirmed = false
        micRequested = false
        assembler.reset()
    }

    // MARK: 控制消息

    private func handleControl(_ data: Data) {
        let b = [UInt8](data)
        guard let op = b.first else { return }
        kmLog.notice("control: \(b.map { String(format: "%02X", $0) }.joined(separator: " "), privacy: .public)")
        switch op {
        case ATVV.opCapsResponse:
            if let c = ATVVCaps.parse(data) {
                caps = c
                assembler.caps = c
            }
            capsConfirmed = true
            status = .ready(name: peripheral?.name ?? "遥控器", version: caps.version, frameSize: caps.frameSize)
        case ATVV.opStartSearch:
            delegate?.linkVoiceKeyPressed()
            if shouldOpenMic() { _openMic() }
        case ATVV.opAudioStart:
            openFallback?.cancel()
            if b.count >= 4 { streamID = b[3] }
            beginStream()
        case ATVV.opAudioStop:
            endStream()
        case ATVV.opAudioSync:
            if b.count >= 7 {
                let pred = Int32(Int16(bitPattern: UInt16(b[4]) << 8 | UInt16(b[5])))
                assembler.sync(predictor: pred, index: Int(b[6]))
            }
        default:
            break
        }
    }

    private func beginStream() {
        assembler.reset()
        guard !streaming else { return }
        streaming = true
        delegate?.linkAudioStarted()
    }

    private func endStream() {
        micRequested = false
        guard streaming else { return }
        streaming = false
        delegate?.linkAudioStopped()
    }

    private func handleAudio(_ data: Data) {
        // 有的遥控器不发 AUDIO_START 直接送音频
        if !streaming { beginStream() }
        let pcm = assembler.push(data)
        if !pcm.isEmpty || !data.isEmpty { delegate?.linkAudio(pcm, bytes: data.count) }
    }
}

extension RemoteLink: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: attach()
        case .unauthorized: status = .unauthorized
        default:
            resetLink()
            status = .bluetoothOff
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([ATVV.service, ATVV.batteryService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        resetLink()
        status = .failed(error?.localizedDescription ?? "连接失败")
        startPolling()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        resetLink()
        status = .searching
        startPolling()
    }
}

extension RemoteLink: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if pairing {
            for s in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: s) }
        }
        kmLog.notice("services: \((peripheral.services ?? []).map { $0.uuid.uuidString }, privacy: .public) error: \(String(describing: error), privacy: .public)")
        for s in peripheral.services ?? [] {
            if s.uuid == ATVV.service {
                peripheral.discoverCharacteristics([ATVV.transmit, ATVV.audio, ATVV.control], for: s)
            } else if s.uuid == ATVV.batteryService {
                peripheral.discoverCharacteristics([ATVV.batteryLevel], for: s)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if pairing {
            for c in service.characteristics ?? [] where c.properties.contains(.read) {
                if ![ATVV.audio, ATVV.control, ATVV.transmit].contains(c.uuid) { peripheral.readValue(for: c) }
            }
        }
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case ATVV.transmit: txChar = c
            case ATVV.audio, ATVV.control: peripheral.setNotifyValue(true, for: c)
            case ATVV.batteryLevel:
                peripheral.readValue(for: c)
                if c.properties.contains(.notify) { peripheral.setNotifyValue(true, for: c) }
            default: break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == ATVV.control, characteristic.isNotifying {
            write(ATVV.getCaps)
            // 老固件可能不回 CAPS，3 秒后按默认参数就绪
            queue.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.capsConfirmed, self.peripheral != nil else { return }
                self.capsConfirmed = true
                self.status = .ready(name: self.peripheral?.name ?? "遥控器", version: self.caps.version, frameSize: self.caps.frameSize)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if pairing, let error {
            kmLog.notice("force pair: read \(characteristic.uuid.uuidString, privacy: .public) error \(error.localizedDescription, privacy: .public)")
        }
        guard let data = characteristic.value else { return }
        switch characteristic.uuid {
        case ATVV.audio: handleAudio(data)
        case ATVV.control: handleControl(data)
        case ATVV.batteryLevel:
            battery = data.first.map(Int.init)
            delegate?.linkStatusChanged(status)
        default: break
        }
    }
}
