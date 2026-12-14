import AppKit
import SwiftUI

enum Kiki {
    static let orange = Color(red: 0xFD / 255, green: 0x89 / 255, blue: 0x0C / 255)
    static let ink = Color(red: 0x13 / 255, green: 0x14 / 255, blue: 0x19 / 255)
}

@main
struct KikiMicApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuPanel()
                .environmentObject(model)
        } label: {
            MenuBarLabel(active: model.stats.active, ready: model.linkStatus.isReady)
        }
        .menuBarExtraStyle(.window)

        Window("Kiki Mic 设置", id: "settings") {
            SettingsView()
                .environmentObject(model)
                .frame(minWidth: 640, minHeight: 520)
                .tint(Kiki.orange)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // MenuBarExtra 的内容要点开才创建，所以在这里就把蓝牙、按键、声音都启动
        AppModel.shared.start()
    }
}

extension AppModel {
    /// App 和菜单共用一个实例
    @MainActor static let shared = AppModel()
}

// MARK: 菜单栏图标

struct MenuBarLabel: View {
    let active: Bool
    let ready: Bool

    /// Resources/MenuBarIcon.png：长着 Kiki 眼睛的麦克风，模板图，自动适配深浅色
    static let icon: NSImage? = {
        let img = NSImage(named: "MenuBarIcon")
        img?.isTemplate = true
        return img
    }()

    var body: some View {
        if active {
            Image(systemName: "waveform")
        } else if let img = Self.icon {
            Image(nsImage: img).opacity(ready ? 1 : 0.45)
        } else {
            Image(systemName: ready ? "mic" : "mic.slash")
        }
    }
}

// MARK: 菜单栏面板

struct MenuPanel: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Kiki Mic").font(.headline)
                Spacer()
                if let b = model.battery { Label("\(b)%", systemImage: "battery.75").font(.caption) }
            }
            StatusRow(ok: model.linkStatus.isReady, text: model.linkStatus.text)
            StatusRow(ok: model.currentOutput != nil,
                      text: model.currentOutput.map { "声音送到：\($0)" } ?? "没找到虚拟麦克风（BlackHole 2ch 等）")
            if model.linkStatus.isReady && model.hidDevices.isEmpty {
                HStack {
                    StatusRow(ok: false, text: "系统还没把遥控器当键盘（没配对），普通按键用不了")
                    Button("配对") { model.link.forcePair() }
                }
            }
            if !model.accessibilityOK {
                StatusRow(ok: false, text: "需要「辅助功能」权限才能按 Fn 和映射按键")
            }
            if !model.inputMonitoringOK {
                StatusRow(ok: false, text: "需要「输入监控」权限才能读遥控器按键")
            }

            Picker("语音用", selection: $model.config.voiceSource) {
                ForEach(VoiceSource.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            if model.config.voiceSource == .mac {
                Text("按一下语音键开始，再按一下结束。").font(.caption).foregroundStyle(.secondary)
            } else if model.config.voiceSource == .button {
                Text("按下语音键 = 点一下 Fn 开始，松开 = 再点一下 Fn 结束。声音用 Mac 麦克风。可在「设置 → 按键」里改。").font(.caption).foregroundStyle(.secondary)
            }

            Divider()
            LiveStats(stats: model.stats.active ? model.stats : (model.lastSession ?? model.stats),
                      live: model.stats.active)

            Divider()
            HStack {
                Button("设置…") {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
        .tint(Kiki.orange)
    }
}

struct StatusRow: View {
    let ok: Bool
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(ok ? Color.green : Kiki.orange).frame(width: 8, height: 8).padding(.top, 5)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LiveStats: View {
    let stats: VoiceStats
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(live ? "正在说话" : "上一句").font(.caption).foregroundStyle(.secondary)
            if stats.audioSeconds == 0 && !live {
                Text("按住遥控器语音键说一句话试试").font(.callout)
            } else {
                grid
                if !live, stats.speedRatio < 0.9 {
                    Text("蓝牙传得比说话慢（\(String(format: "%.0f", stats.speedRatio * 100))%），所以会卡。插 USB 蓝牙棒直连能解决。")
                        .font(.caption).foregroundStyle(Kiki.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
            GridRow { Text("收到声音"); Text(String(format: "%.1f 秒", stats.audioSeconds)) }
            GridRow { Text("传输速度"); Text(String(format: "%.0f%% 实时", stats.speedRatio * 100)) }
            if live {
                GridRow { Text("落后"); Text(String(format: "%.1f 秒", stats.lagSeconds)) }
            } else {
                GridRow { Text("松手后还收到"); Text(String(format: "%.1f 秒声音", stats.audioAfterStop)) }
                GridRow { Text("松手到松开 Fn"); Text(String(format: "%.1f 秒", stats.releaseDelay)) }
            }
            GridRow { Text("丢帧"); Text("\(stats.lostFrames)") }
            GridRow { Text("蓝牙包"); Text(String(format: "%.0f 个/秒 × %.0f 字节", stats.packetsPerSecond, stats.bytesPerPacket)) }
        }
        .font(.callout.monospacedDigit())
    }
}
