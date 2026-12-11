import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            VoiceTab().tabItem { Label("语音", systemImage: "mic") }
            ButtonsTab().tabItem { Label("按键", systemImage: "av.remote") }
            PermissionsTab().tabItem { Label("权限", systemImage: "lock.shield") }
        }
        .padding()
    }
}

// MARK: 语音

struct VoiceTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("遥控器") {
                LabeledContent("语音通道", value: model.linkStatus.text)
                if let b = model.battery { LabeledContent("电量", value: "\(b)%") }
            }

            Section("语音用哪个麦克风") {
                Picker("麦克风", selection: $model.config.voiceSource) {
                    ForEach(VoiceSource.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("蓝牙传得慢时选 Mac 麦克风：语音键只负责按 Fn，按一下开始、再按一下结束。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("怎么触发语音输入法") {
                Picker("方式", selection: $model.config.voiceMode) {
                    ForEach(VoiceMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("输入法保持默认设置即可，Kiki Mic 只是替你按 Fn。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("声音送到哪里") {
                Picker("虚拟麦克风", selection: $model.config.outputDevice) {
                    Text("自动（\(model.currentOutput ?? "未找到")）").tag("")
                    ForEach(model.outputDevices) { Text($0.name).tag($0.name) }
                }
                .onChange(of: model.config.outputDevice) { _, _ in model.restartAudio() }
                Text("在豆包 / Typeless 的麦克风设置里选同一个设备，或者选「自动检测」。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("音量增益")
                    Slider(value: $model.config.gain, in: 0.5...6, step: 0.5)
                    Text(String(format: "%.1f×", model.config.gain)).monospacedDigit().frame(width: 40)
                }
            }

            Section("防止丢字") {
                Stepper(value: $model.config.leadInMs, in: 0...1000, step: 50) {
                    LabeledContent("开头预留", value: "\(model.config.leadInMs) 毫秒")
                }
                Text("按下 Fn 后先送一小段静音，等输入法开始录音，开头就不会被吃掉。")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper(value: $model.config.tailMs, in: 0...2000, step: 50) {
                    LabeledContent("结尾预留", value: "\(model.config.tailMs) 毫秒")
                }
                Text("松手后先把积压的声音全部送完，再多送这么长的静音才松开 Fn。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("上一句的测速") {
                LiveStats(stats: model.lastSession ?? VoiceStats(), live: false)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: 按键

struct ButtonsTab: View {
    @EnvironmentObject var model: AppModel

    private var ids: [String] {
        var all = model.seenButtons
        for id in model.config.bindings.keys where !all.contains(id) { all.append(id) }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("按一下遥控器上的键，它就会出现在下面。")
                Spacer()
                Toggle("独占遥控器按键", isOn: $model.config.seizeButtons)
                    .onChange(of: model.config.seizeButtons) { _, _ in model.restartHID() }
                    .help("打开后系统不再执行按键原来的功能，只按这里的映射来")
            }
            if !model.hidDevices.isEmpty {
                Text("已识别：\(model.hidDevices.joined(separator: "、"))\(model.buttonsSeized ? "（已独占）" : "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if ids.isEmpty {
                Spacer()
                Text("还没有按过任何键").frame(maxWidth: .infinity).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            Text("按键"); Text("单击"); Text("双击"); Text("长按")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        Divider()
                        ForEach(ids, id: \.self) { id in
                            GridRow {
                                HStack(spacing: 4) {
                                    Circle().fill(id == model.lastButton ? Kiki.orange : .clear).frame(width: 6, height: 6)
                                    Text(model.name(for: id))
                                    Text(id).font(.caption2).foregroundStyle(.tertiary)
                                }
                                ActionPicker(id: id, gesture: .single)
                                ActionPicker(id: id, gesture: .double)
                                ActionPicker(id: id, gesture: .long)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            Text("配置文件：\(Config.url.path)").font(.caption2).foregroundStyle(.tertiary).textSelection(.enabled)
        }
    }
}

struct ActionPicker: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let gesture: GestureRecognizer.Gesture

    private var current: Action? {
        let b = model.binding(for: id)
        switch gesture {
        case .single: return b.single
        case .double: return b.double
        case .long: return b.long
        }
    }

    var body: some View {
        Menu(current?.displayTitle ?? "—") {
            Button("—（不设置）") { model.setBinding(id, gesture, nil) }
            Divider()
            ForEach(Action.presets, id: \.self) { a in
                Button(a.displayTitle) { model.setBinding(id, gesture, a) }
            }
            Divider()
            Button("打开 App…") { pickApp() }
            Button("输入一段文字…") { askText() }
            if gesture == .single {
                Divider()
                Button("恢复默认") { model.resetBinding(id) }
            }
        }
        .menuStyle(.borderlessButton)
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        if panel.runModal() == .OK, let url = panel.url {
            model.setBinding(id, gesture, Action(kind: .openApp, appPath: url.path))
        }
    }

    private func askText() {
        let alert = NSAlert()
        alert.messageText = "按下这个键时输入的文字"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            model.setBinding(id, gesture, Action(kind: .text, text: field.stringValue))
        }
    }
}

// MARK: 权限

struct PermissionsTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                row("辅助功能", ok: model.accessibilityOK, why: "用来按 Fn 和发送映射的按键") {
                    model.promptAccessibility()
                    model.openPrivacyPane("Privacy_Accessibility")
                }
                row("输入监控", ok: model.inputMonitoringOK, why: "用来读取遥控器的按键") {
                    model.openPrivacyPane("Privacy_ListenEvent")
                }
                row("蓝牙", ok: model.linkStatus != .unauthorized, why: "用来接收遥控器麦克风的声音") {
                    model.openPrivacyPane("Privacy_Bluetooth")
                }
            } footer: {
                Text("Kiki Mic 不联网、不录音存档、不上传任何东西。声音只在本机从遥控器转到虚拟麦克风。")
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ title: String, ok: Bool, why: String, open: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : Kiki.orange)
            VStack(alignment: .leading) {
                Text(title)
                Text(why).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok { Button("去开启", action: open) }
        }
    }
}
