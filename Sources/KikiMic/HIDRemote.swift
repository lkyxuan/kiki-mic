import Foundation
import IOKit.hid

/// 读取遥控器的普通按键（需要「输入监控」权限）。
/// 默认「独占」遥控器，这样系统不会再执行按键原来的功能，映射才干净。
final class HIDRemote {
    /// 小米（MI RC / 小米蓝牙遥控器 2、2 Pro）和谷歌（Chromecast 遥控器）
    static let defaultVendorIDs = [0x2717, 0x18D1]

    var onButton: (_ id: String, _ down: Bool) -> Void = { _, _ in }
    var onDevicesChanged: (_ names: [String]) -> Void = { _ in }

    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []
    private(set) var seized = false
    private(set) var lastOpenResult: IOReturn = kIOReturnSuccess

    func start(vendorIDs: [Int], seize: Bool) {
        stop()
        if seize {
            let (m, r) = makeManager(vendorIDs: vendorIDs, options: IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            if r == kIOReturnSuccess {
                manager = m
                seized = true
                lastOpenResult = r
                return
            }
            // 独占失败：这个 manager 已经半开，不能再用，关掉重新建一个普通监听的
            kmLog.notice("HID seize failed: \(r)")
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        let (m, r) = makeManager(vendorIDs: vendorIDs, options: IOOptionBits(kIOHIDOptionsTypeNone))
        manager = m
        seized = false
        lastOpenResult = r
    }

    private func makeManager(vendorIDs: [Int], options: IOOptionBits) -> (IOHIDManager, IOReturn) {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = vendorIDs.map { [kIOHIDVendorIDKey: $0] as [String: Any] }
        IOHIDManagerSetDeviceMatchingMultiple(m, matches as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(m, { ctx, _, _, value in
            guard let ctx else { return }
            Unmanaged<HIDRemote>.fromOpaque(ctx).takeUnretainedValue().handle(value)
        }, ctx)
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<HIDRemote>.fromOpaque(ctx).takeUnretainedValue().deviceAdded(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<HIDRemote>.fromOpaque(ctx).takeUnretainedValue().deviceRemoved(device)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let r = IOHIDManagerOpen(m, options)
        return (m, r)
    }

    func stop() {
        if let m = manager {
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        devices.removeAll()
    }

    private func deviceAdded(_ d: IOHIDDevice) {
        let name = IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String ?? "?"
        let page = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? 0
        let usage = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int ?? 0
        kmLog.notice("HID device added: \(name, privacy: .public) page \(page) usage \(usage)")
        devices.append(d)
        onDevicesChanged(deviceNames)
    }

    private func deviceRemoved(_ d: IOHIDDevice) {
        devices.removeAll { $0 == d }
        onDevicesChanged(deviceNames)
    }

    var deviceNames: [String] {
        Array(Set(devices.compactMap { IOHIDDeviceGetProperty($0, kIOHIDProductKey as CFString) as? String })).sorted()
    }

    private func handle(_ value: IOHIDValue) {
        let el = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(el)
        let usage = IOHIDElementGetUsage(el)
        let v = IOHIDValueGetIntegerValue(value)
        if page != 0x01 || usage < 0x30 || usage > 0x38 { // 不记鼠标移动
            kmLog.debug("HID raw page \(page) usage \(usage) value \(v)")
        }
        guard Self.isButton(page: page, usage: usage), v == 0 || v == 1 else { return }
        onButton(Self.buttonID(page: page, usage: usage), v == 1)
    }

    static func isButton(page: UInt32, usage: UInt32) -> Bool {
        switch page {
        case 0x07: return (0x04...0xE7).contains(usage)          // 键盘
        case 0x0C: return (0x01...0x3FF).contains(usage)         // 消费类（音量、主页、返回…）
        case 0x01: return (0x81...0x83).contains(usage)          // 电源 / 睡眠
        case 0x09: return (0x01...0x20).contains(usage)          // 按钮
        case 0xFF00...0xFFFF: return usage > 0 && usage < 0xFFFF // 厂商自定义
        default: return false
        }
    }

    static func buttonID(page: UInt32, usage: UInt32) -> String {
        let p: String
        switch page {
        case 0x07: p = "K"
        case 0x0C: p = "C"
        case 0x01: p = "G"
        case 0x09: p = "B"
        default: p = String(format: "P%X", page)
        }
        return "\(p):0x\(String(format: "%02X", usage))"
    }

    /// 遥控器语音键可能上报的按键 ID（谷歌是「助理 / 搜索」键，小米是 F5）
    static let voiceKeyIDs: Set<String> = ["C:0x221", "K:0x3E", "K:0x0C", "C:0xCF", "C:0x22A"]

    /// 遥控器语音通道报告的语音键：开始送声音 = 按下，停止 = 松开
    static let voiceButtonID = "V:voice"

    /// 常见按键的名字（不同遥控器可能用不同 usage，认不出的显示原始 ID）
    static let knownNames: [String: String] = [
        "K:0x52": "上", "K:0x51": "下", "K:0x50": "左", "K:0x4F": "右",
        "C:0x42": "上", "C:0x43": "下", "C:0x44": "左", "C:0x45": "右",
        "K:0x28": "确定", "K:0x58": "确定", "C:0x41": "确定",
        "K:0x29": "返回", "C:0x224": "返回", "K:0xF1": "返回",
        "C:0x223": "主页", "K:0x4A": "主页",
        "C:0x40": "菜单", "K:0x65": "菜单", "K:0x76": "菜单",
        "C:0xE9": "音量 +", "C:0xEA": "音量 −", "C:0xE2": "静音",
        "C:0xCD": "播放 / 暂停", "C:0x30": "电源", "G:0x81": "电源",
        "V:voice": "语音键", "C:0x221": "语音 / 搜索", "K:0x3E": "语音（F5）", "K:0x0C": "语音（I）", "C:0xCF": "语音", "C:0x22A": "语音",
        "C:0x9C": "频道 +", "C:0x9D": "频道 −",
    ]

    /// 没有自定义映射时，按键的默认动作（独占后系统不再处理，所以要在这里补上原功能）
    static let defaultActions: [String: Action] = [
        "K:0x52": .key(KeyCode.up, [], "↑ 上", repeats: true),
        "K:0x51": .key(KeyCode.down, [], "↓ 下", repeats: true),
        "K:0x50": .key(KeyCode.left, [], "← 左", repeats: true),
        "K:0x4F": .key(KeyCode.right, [], "→ 右", repeats: true),
        "C:0x42": .key(KeyCode.up, [], "↑ 上", repeats: true),
        "C:0x43": .key(KeyCode.down, [], "↓ 下", repeats: true),
        "C:0x44": .key(KeyCode.left, [], "← 左", repeats: true),
        "C:0x45": .key(KeyCode.right, [], "→ 右", repeats: true),
        "K:0x28": .key(KeyCode.returnKey, [], "回车"),
        "K:0x58": .key(KeyCode.returnKey, [], "回车"),
        "C:0x41": .key(KeyCode.returnKey, [], "回车"),
        "K:0x29": .key(KeyCode.escape, [], "Esc"),
        "C:0x224": .key(KeyCode.escape, [], "Esc"),
        "K:0xF1": .key(KeyCode.escape, [], "Esc"),
        "C:0x223": .key(KeyCode.tab, ["cmd"], "⌘Tab 切换应用"),
        "C:0xE9": .media(.volumeUp, "音量 +", repeats: true),
        "C:0xEA": .media(.volumeDown, "音量 −", repeats: true),
        "C:0xE2": .media(.mute, "静音"),
        "C:0xCD": .media(.playPause, "播放 / 暂停"),
        // 语音键：由蓝牙语音通道处理，这里吞掉，避免系统收到 F5 / 搜索键
        "C:0x221": .none,
        "K:0x3E": .none,
        "K:0x0C": .none,
        // 电源键默认吞掉，免得误触让 Mac 睡眠
        "C:0x30": .none,
        // 语音键（语音通道报告）默认：按下点一下 Fn 开始，松开再点一下 Fn 结束（用 Mac 麦克风）
        "V:voice": Action(kind: .fnPress, title: "按住说话：按下点一下 Fn，松开再点一下 Fn"),
        "G:0x81": .none,
    ]
}

/// 单击 / 双击 / 长按识别。
final class GestureRecognizer {
    static let longPress: TimeInterval = 0.45
    static let doubleGap: TimeInterval = 0.28

    enum Gesture { case single, double, long }

    /// 返回 nil 表示这个键没有对应手势的绑定
    var bindingFor: (String) -> ButtonBinding = { _ in ButtonBinding() }
    var perform: (_ action: Action, _ id: String) -> Void = { _, _ in }
    /// 按住型动作（连发、语音）的按下 / 松开
    var holdBegan: (_ action: Action, _ id: String) -> Void = { _, _ in }
    var holdEnded: (_ action: Action, _ id: String) -> Void = { _, _ in }

    private struct PressState {
        var downAt: Date
        var longFired = false
        var holdAction: Action?
        var longTimer: DispatchWorkItem?
    }

    private var pressed: [String: PressState] = [:]
    private var waitingDouble: [String: DispatchWorkItem] = [:]

    func handle(id: String, down: Bool) {
        let b = bindingFor(id)
        if down {
            guard pressed[id] == nil else { return } // 忽略重复的按下
            // 第二次按下且在等双击
            if let w = waitingDouble.removeValue(forKey: id) {
                w.cancel()
                if let d = b.double { perform(d, id) }
                pressed[id] = PressState(downAt: Date(), longFired: true) // 吃掉这次松开
                return
            }
            var st = PressState(downAt: Date())
            // 只有单击绑定、且是按住型动作：按下立即生效，跟原生按键手感一样
            if b.long == nil, b.double == nil, let s = b.single, Self.isHoldStyle(s) {
                st.holdAction = s
                holdBegan(s, id)
                pressed[id] = st
                return
            }
            if let l = b.long {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, var cur = self.pressed[id], !cur.longFired else { return }
                    cur.longFired = true
                    if Self.isHoldStyle(l) {
                        cur.holdAction = l
                        self.holdBegan(l, id)
                    } else {
                        self.perform(l, id)
                    }
                    self.pressed[id] = cur
                }
                st.longTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.longPress, execute: work)
            }
            pressed[id] = st
        } else {
            guard let st = pressed.removeValue(forKey: id) else { return }
            st.longTimer?.cancel()
            if let h = st.holdAction {
                holdEnded(h, id)
                return
            }
            if st.longFired { return }
            if b.double != nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.waitingDouble.removeValue(forKey: id)
                    if let s = b.single { self.perform(s, id) }
                }
                waitingDouble[id] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleGap, execute: work)
            } else if let s = b.single {
                perform(s, id)
            }
        }
    }

    static func isHoldStyle(_ a: Action) -> Bool {
        a.kind == .voice || a.kind == .holdFn || a.kind == .dictation || a.kind == .fnPress || a.repeats == true || a.hold == true
    }
}
