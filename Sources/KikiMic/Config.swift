import Foundation

/// 一个按键动作。用一个扁平结构存 JSON，手改配置文件也方便。
struct Action: Codable, Hashable {
    enum Kind: String, Codable {
        case none        // 什么都不做（吞掉这个键）
        case key         // 发送一个按键或组合键
        case media       // 音量、播放暂停等
        case voice       // 语音：等同按语音键（打开遥控器麦克风并按住 Fn）
        case fnTap       // 点一下 Fn
        case holdFn      // 按住期间按住 Fn（用 Mac 自己的麦克风，遥控器没有语音通道时的备用方案）
        case fnDouble    // 连按两下 Fn（macOS 听写的默认快捷键）
        case dictation   // 按住说话：按下时 Fn Fn 开始听写，松开时再 Fn Fn 结束
        case fnPress     // 按住说话：按下时点一下 Fn 开始，松开时再点一下 Fn 结束
        case text        // 输入一段文字
        case openApp     // 打开某个 App
    }

    var kind: Kind
    var keyCode: Int?
    var modifiers: [String]?
    var media: Keys.Media?
    var text: String?
    var appPath: String?
    var title: String?
    /// 按住时是否连发（方向键之类）
    var repeats: Bool?
    /// 按住型：遥控器按下时按下这个键，松手时才松开（网页「按住说话」用）
    var hold: Bool?

    static let none = Action(kind: .none, title: "不做任何事")

    static func key(_ code: CGKeyCodeInt, _ mods: [String] = [], _ title: String, repeats: Bool = false) -> Action {
        Action(kind: .key, keyCode: Int(code), modifiers: mods.isEmpty ? nil : mods, title: title, repeats: repeats ? true : nil)
    }

    static func media(_ m: Keys.Media, _ title: String, repeats: Bool = false) -> Action {
        Action(kind: .media, media: m, title: title, repeats: repeats ? true : nil)
    }

    static func holdKey(_ code: CGKeyCodeInt, _ title: String) -> Action {
        Action(kind: .key, keyCode: Int(code), title: title, hold: true)
    }

    var displayTitle: String {
        if let title { return title }
        switch kind {
        case .none: return "不做任何事"
        case .key: return "按键 \(keyCode ?? -1) \((modifiers ?? []).joined(separator: "+"))"
        case .media: return media?.rawValue ?? "媒体键"
        case .voice: return "语音输入"
        case .fnTap: return "点一下 Fn"
        case .holdFn: return "按住 Fn（用 Mac 麦克风）"
        case .fnDouble: return "Fn Fn（开始 / 结束听写）"
        case .dictation: return "按住说话：Fn Fn 开始，松开 Fn Fn 结束"
        case .fnPress: return "按住说话：按下点一下 Fn，松开再点一下 Fn"
        case .text: return "输入「\(text ?? "")」"
        case .openApp: return "打开 \(URL(fileURLWithPath: appPath ?? "").deletingPathExtension().lastPathComponent)"
        }
    }

    /// 设置界面里可直接选的预设
    static let presets: [Action] = [
        .none,
        .key(KeyCode.up, [], "↑ 上", repeats: true),
        .key(KeyCode.down, [], "↓ 下", repeats: true),
        .key(KeyCode.left, [], "← 左", repeats: true),
        .key(KeyCode.right, [], "→ 右", repeats: true),
        .key(KeyCode.returnKey, [], "回车"),
        .holdKey(KeyCode.space, "按住空格（松手才松开）"),
        .holdKey(KeyCode.returnKey, "按住回车（松手才松开）"),
        .key(KeyCode.returnKey, ["cmd"], "⌘回车（发送）"),
        .key(KeyCode.escape, [], "Esc"),
        .key(KeyCode.space, [], "空格"),
        .key(KeyCode.tab, [], "Tab"),
        .key(KeyCode.delete, [], "删除", repeats: true),
        .key(KeyCode.pageUp, [], "上翻页", repeats: true),
        .key(KeyCode.pageDown, [], "下翻页", repeats: true),
        .key(KeyCode.tab, ["cmd"], "⌘Tab 切换应用"),
        .key(KeyCode.bracketLeft, ["cmd", "shift"], "上一个标签页"),
        .key(KeyCode.bracketRight, ["cmd", "shift"], "下一个标签页"),
        .key(KeyCode.w, ["cmd"], "⌘W 关闭"),
        .key(KeyCode.z, ["cmd"], "⌘Z 撤销"),
        .key(KeyCode.c, ["cmd"], "⌘C 复制"),
        .key(KeyCode.v, ["cmd"], "⌘V 粘贴"),
        .key(KeyCode.a, ["cmd"], "⌘A 全选"),
        .key(KeyCode.n, ["cmd"], "⌘N 新建"),
        .key(KeyCode.c, ["ctrl"], "⌃C 中断"),
        .media(.volumeUp, "音量 +", repeats: true),
        .media(.volumeDown, "音量 −", repeats: true),
        .media(.mute, "静音"),
        .media(.playPause, "播放 / 暂停"),
        .media(.next, "下一首"),
        .media(.previous, "上一首"),
        Action(kind: .voice, title: "语音输入（Fn）"),
        Action(kind: .fnTap, title: "点一下 Fn"),
        Action(kind: .holdFn, title: "按住 Fn（用 Mac 麦克风）"),
        Action(kind: .fnDouble, title: "Fn Fn（开始 / 结束听写）"),
        Action(kind: .dictation, title: "按住说话：Fn Fn 开始，松开 Fn Fn 结束"),
        Action(kind: .fnPress, title: "按住说话：按下点一下 Fn，松开再点一下 Fn"),
    ]
}

typealias CGKeyCodeInt = UInt16

/// 一个遥控器按键的三种手势
struct ButtonBinding: Codable, Hashable {
    var single: Action?
    var double: Action?
    var long: Action?
}

enum VoiceMode: String, Codable, CaseIterable {
    /// 说话期间一直按住 Fn（豆包、微信输入法默认）
    case holdFn
    /// 开始点一下 Fn、结束再点一下（Typeless 等）
    case tapFn

    var title: String {
        switch self {
        case .holdFn: return "按住 Fn（豆包、微信输入法）"
        case .tapFn: return "点按 Fn 开始 / 结束（Typeless）"
        }
    }
}

enum VoiceSource: String, Codable, CaseIterable {
    /// 用遥控器自己的麦克风（声音经蓝牙送进虚拟麦克风）
    case remote
    /// 用 Mac 的麦克风：语音键只负责按 Fn，没有蓝牙延迟
    case mac
    /// 不用麦克风：语音键当普通按键，在「按键」里给它设动作（比如让网页开始听）
    case button

    var title: String {
        switch self {
        case .remote: return "遥控器麦克风"
        case .mac: return "Mac 麦克风（零延迟）"
        case .button: return "Mac 麦克风，语音键当按钮（默认点一下 Fn）"
        }
    }
}

struct Config: Codable {
    var voiceMode: VoiceMode = .holdFn
    var voiceSource: VoiceSource = .button
    /// 按下 Fn 后先垫多少毫秒静音再送声音，给输入法打开录音的时间，避免开头丢字
    var leadInMs: Int = 200
    /// 声音全部送完后再垫多少毫秒静音才松开 Fn，避免结尾丢字
    var tailMs: Int = 300
    /// 松手后最多等多久把积压的声音送完
    var maxDrainSeconds: Double = 15
    /// 输出到哪个回环设备，空 = 自动
    var outputDevice: String = ""
    var gain: Double = 2.0
    /// 独占遥控器的按键，系统不再收到原始按键（映射才不会和原功能打架）
    var seizeButtons: Bool = true
    /// 额外匹配的 USB / 蓝牙厂商 ID
    var extraVendorIDs: [Int] = []
    /// 按键 ID（如 "C:0xE9"）→ 绑定
    var bindings: [String: ButtonBinding] = [:]
    /// 见过的按键 ID → 用户起的名字
    var buttonNames: [String: String] = [:]

    init() {}

    // 配置文件里缺的字段用默认值，以后加字段也不会读坏旧配置
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        voiceMode = (try? c.decodeIfPresent(VoiceMode.self, forKey: .voiceMode)) ?? d.voiceMode
        voiceSource = (try? c.decodeIfPresent(VoiceSource.self, forKey: .voiceSource)) ?? d.voiceSource
        leadInMs = (try? c.decodeIfPresent(Int.self, forKey: .leadInMs)) ?? d.leadInMs
        tailMs = (try? c.decodeIfPresent(Int.self, forKey: .tailMs)) ?? d.tailMs
        maxDrainSeconds = (try? c.decodeIfPresent(Double.self, forKey: .maxDrainSeconds)) ?? d.maxDrainSeconds
        outputDevice = (try? c.decodeIfPresent(String.self, forKey: .outputDevice)) ?? d.outputDevice
        gain = (try? c.decodeIfPresent(Double.self, forKey: .gain)) ?? d.gain
        seizeButtons = (try? c.decodeIfPresent(Bool.self, forKey: .seizeButtons)) ?? d.seizeButtons
        extraVendorIDs = (try? c.decodeIfPresent([Int].self, forKey: .extraVendorIDs)) ?? d.extraVendorIDs
        bindings = (try? c.decodeIfPresent([String: ButtonBinding].self, forKey: .bindings)) ?? d.bindings
        buttonNames = (try? c.decodeIfPresent([String: String].self, forKey: .buttonNames)) ?? d.buttonNames
    }

    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KikiMic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    static func load() -> Config {
        guard let data = try? Data(contentsOf: url) else { return Config() }
        return (try? JSONDecoder().decode(Config.self, from: data)) ?? Config()
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) { try? data.write(to: Config.url, options: .atomic) }
    }
}
