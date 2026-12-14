import AppKit
import ApplicationServices
import Foundation

/// 向系统发送按键（需要「辅助功能」权限）。
enum Keys {
    static let fnKeyCode: CGKeyCode = 63

    private static let source = CGEventSource(stateID: .hidSystemState)

    /// 按下 / 松开 Fn（地球仪）键。豆包、Typeless、微信输入法默认都用它开始语音输入。
    static func fn(down: Bool) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: fnKeyCode, keyDown: down) else { return }
        e.type = .flagsChanged
        e.flags = down ? .maskSecondaryFn : []
        e.post(tap: .cghidEventTap)
    }

    /// 连按两下 Fn：macOS「听写」的默认快捷键（系统设置 → 键盘 → 听写 → 快捷键：按两下 Fn）
    static func fnDouble() {
        fnTap()
        usleep(80_000)
        fnTap()
    }

    static func fnTap() {
        fn(down: true)
        usleep(30_000)
        fn(down: false)
    }

    static func key(_ code: CGKeyCode, down: Bool, modifiers: CGEventFlags = []) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = modifiers
        e.post(tap: .cghidEventTap)
    }

    static func press(_ code: CGKeyCode, modifiers: CGEventFlags = []) {
        key(code, down: true, modifiers: modifiers)
        key(code, down: false, modifiers: modifiers)
    }

    static func type(_ text: String) {
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 20, units.count)])
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                chunk.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress) }
                e.post(tap: .cghidEventTap)
            }
            i += 20
        }
    }

    enum Media: String, Codable, CaseIterable {
        case volumeUp, volumeDown, mute, playPause, next, previous, brightnessUp, brightnessDown

        var nxKey: Int {
            switch self {
            case .volumeUp: return 0       // NX_KEYTYPE_SOUND_UP
            case .volumeDown: return 1     // NX_KEYTYPE_SOUND_DOWN
            case .brightnessUp: return 2
            case .brightnessDown: return 3
            case .mute: return 7
            case .playPause: return 16
            case .next: return 17
            case .previous: return 18
            }
        }
    }

    static func media(_ m: Media) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (m.nxKey << 16) | ((down ? 0xA : 0xB) << 8)
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                                        timestamp: 0, windowNumber: 0, context: nil,
                                        subtype: 8, data1: data1, data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    static func modifiers(from names: [String]) -> CGEventFlags {
        var f: CGEventFlags = []
        for n in names {
            switch n {
            case "cmd": f.insert(.maskCommand)
            case "shift": f.insert(.maskShift)
            case "ctrl": f.insert(.maskControl)
            case "opt": f.insert(.maskAlternate)
            case "fn": f.insert(.maskSecondaryFn)
            default: break
            }
        }
        return f
    }
}

/// 常用 macOS 虚拟键码
enum KeyCode {
    static let returnKey: CGKeyCode = 36
    static let tab: CGKeyCode = 48
    static let space: CGKeyCode = 49
    static let delete: CGKeyCode = 51
    static let escape: CGKeyCode = 53
    static let left: CGKeyCode = 123
    static let right: CGKeyCode = 124
    static let down: CGKeyCode = 125
    static let up: CGKeyCode = 126
    static let pageUp: CGKeyCode = 116
    static let pageDown: CGKeyCode = 121
    static let a: CGKeyCode = 0
    static let c: CGKeyCode = 8
    static let v: CGKeyCode = 9
    static let w: CGKeyCode = 13
    static let z: CGKeyCode = 6
    static let l: CGKeyCode = 37
    static let n: CGKeyCode = 45
    static let t: CGKeyCode = 17
    static let bracketLeft: CGKeyCode = 33
    static let bracketRight: CGKeyCode = 30
    static let f5: CGKeyCode = 96
}
