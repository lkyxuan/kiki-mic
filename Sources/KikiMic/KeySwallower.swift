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
