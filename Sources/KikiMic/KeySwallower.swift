import CoreGraphics
import Foundation

/// 小米遥控器的语音键还会发一个 F5 键。没能独占遥控器时，F5 会漏进当前窗口，
/// 按住时连发，窗口不认就「嘟嘟嘟」响。这里用事件拦截把 F5 吃掉。
/// 遥控器连着时生效（这时键盘上的 F5 也会被吃掉）。
/// 拦截点放在最前面的 HID 层：豆包等输入法自己也在监听按键，按住 Fn 时看到别的键（F5）
/// 就当成「Fn+F5」组合键、不弹语音，所以 F5 必须在它们看到之前就吃掉。
enum KeySwallower {
    /// kVK_F5
    static let swallowedKeyCodes: Set<Int64> = [96]
    static var active = false
    private static var tap: CFMachPort?

    /// 需要「辅助功能」权限；没权限时返回 false，之后再调用即可
    @discardableResult
    static func install() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
                                        options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                        callback: callback, userInfo: nil) else {
            kmLog.notice("key swallower: tap create failed (no accessibility?)")
            return false
        }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        kmLog.notice("key swallower installed")
        return true
    }

    private static let callback: CGEventTapCallBack = { _, type, event, _ in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = KeySwallower.tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if KeySwallower.active,
           KeySwallower.swallowedKeyCodes.contains(event.getIntegerValueField(.keyboardEventKeycode)) {
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                kmLog.notice("swallowed F5")
            }
            return nil
        }
        return Unmanaged.passUnretained(event)
    }
}

/// 在 macOS 键盘驱动层把小米遥控器的 F5 改成「什么键都不是」，只作用于这个遥控器。
/// 豆包等输入法读按键的位置比事件拦截还早，只有在驱动层改掉才看不到 F5。
/// 遥控器每次重新连接后设置会丢，所以每次连上都再设一次。语音键 Kiki Mic 从按键原始值和语音通道收，不受影响。
enum RemoteKeyRemap {
    static let vendorID = 0x2717   // 小米
    static let productID = 0x32B8  // 小米蓝牙语音遥控器
    static let f5: UInt64 = 0x7_0000_003E
    static let none: UInt64 = 0x7_0000_0000

    static func apply() {
        let matching = #"{"VendorID":\#(vendorID),"ProductID":\#(productID)}"#
        let mapping = #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":\#(f5),"HIDKeyboardModifierMappingDst":\#(none)}]}"#
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = ["property", "--matching", matching, "--set", mapping]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            kmLog.notice("hidutil remap F5 -> none: exit \(p.terminationStatus)")
        } catch {
            kmLog.error("hidutil failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

