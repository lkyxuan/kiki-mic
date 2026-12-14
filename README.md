<p align="center"><img src="Resources/logo-256.png" width="128" alt="Kiki Mic"></p>

# Kiki Mic

把蓝牙语音遥控器变成 Mac 的语音输入键和快捷键底座。Kiki 家族的一员。

- **语音**：按住遥控器语音键说话，声音实时送进虚拟麦克风，同时替你按住 Fn。豆包、微信输入法、Typeless 这些语音输入法**保持默认设置**就能用。
- **按键**：遥控器上每个键都能设单击、双击、长按，比如方向键、回车、⌘Tab、音量、打开 App、输入一段文字。
- **不丢字**：开头先垫一小段静音等输入法开始录音；松手后先把积压的声音全部送完，再松开 Fn。
- **测速**：菜单栏实时显示「蓝牙传输速度」和「落后几秒」，一眼看出卡在哪。
- 不联网、不自动更新、不上传、不存录音。

## 支持的遥控器

| 遥控器 | 状态 |
|---|---|
| 小米蓝牙遥控器 2 / 2 Pro（系统里叫 MI RC，`2717:32B8`） | 主要目标，待实机验证 |
| Chromecast 语音遥控器 G9N9N（`18D1:9450`） | 协议相同，应该能用，待验证 |

两者语音都走谷歌公开的 ATV Voice（ATVV）蓝牙协议，16 kHz IMA-ADPCM。

## 为什么别的方案会慢

遥控器麦克风的数据量大约 8 KB/秒。Mac 自带蓝牙和遥控器的连接间隔通常在 15–30 毫秒，App 改不了，如果每秒收不完这么多包，声音就积压在遥控器里，越说越落后。小米遥控器一松开语音键就不再发送，没传完的部分就丢了。

Kiki Mic 第一版先把这个过程量出来（菜单栏的「传输速度」低于 100% 就是链路慢），并在软件这一侧尽量不丢字。之后计划加 **USB 蓝牙棒直连**，把连接间隔固定在 7.5 毫秒，从根上解决。

## 安装

需要 macOS 14 或更新，以及 Xcode 命令行工具（`xcode-select --install`）。

```bash
git clone https://github.com/lkyxuan/kiki-mic
cd kiki-mic
./build.sh install     # 打包并装到 /Applications，然后打开
./build.sh release     # 发布用：通用版 + Developer ID 签名 + 苹果公证 → out/KikiMic-macOS.zip（需要钥匙串里有 Developer ID 证书和 kiki-notary 公证凭据）
```

还需要一个虚拟麦克风（回环设备）。已经装过 SayAll 或遥控搭子的话，直接用它们带的就行（MiRemoteV 2ch、Remote Buddy Mic）；没有的话装 BlackHole：

```bash
brew install blackhole-2ch
```

## 第一次使用

1. 在「系统设置 → 蓝牙」里配对遥控器（小米：同时按住主页和菜单键）。
2. 打开 Kiki Mic，按提示开启**辅助功能**、**输入监控**和**蓝牙**权限。
3. 在豆包（或其他语音输入法）的麦克风设置里选「自动检测」，或者选 BlackHole 2ch。
4. 点进一个输入框，按住遥控器语音键说话，松手。

如果你同时开着 SayAll，请先退出它，两个 App 会抢同一只遥控器。

## 用 Mac 麦克风 + 语音键当 Fn（默认）

遥控器的蓝牙麦克风传得慢、会丢字，所以默认**只把遥控器当按钮**，声音用 Mac 自己的麦克风：

- 按住语音键 → Kiki Mic 按住 Fn，语音输入开始（豆包、微信输入法等「按住 Fn 说话」）
- 松开语音键 → 松开 Fn，语音输入结束

想换成「点一下 Fn」（Typeless）、macOS 听写（连按两下 Fn）或其他按键，在「设置 → 按键」里给「语音键」选别的动作。

## 设置

菜单栏图标 → 设置：

- **语音**：触发方式（按住 Fn / 点按 Fn），选哪个虚拟麦克风，音量增益，开头和结尾各预留多少毫秒。
- **按键**：按一下遥控器上的键，它就出现在列表里，然后给它选单击 / 双击 / 长按动作。「独占遥控器按键」打开后，系统不再执行按键原来的功能。
- 配置都存在 `~/Library/Application Support/KikiMic/config.json`，可以手改。

## 代码结构

```
Sources/KikiMic/
  ATVV.swift            协议常量、ADPCM 解码、拼帧
  RemoteLink.swift      CoreBluetooth：找到已配对的遥控器，打开语音通道
  VoiceController.swift 语音时序：按 Fn → 送声音 → 等送完 → 松 Fn，并测速
  AudioOut.swift        把声音送进虚拟麦克风
  HIDRemote.swift       读遥控器按键，识别单击 / 双击 / 长按
  Keys.swift            发送按键、Fn、媒体键
  AppModel.swift        把以上串起来
  KikiMicApp.swift      菜单栏面板
  SettingsView.swift    设置窗口
```

## 致谢

研究时参考了这些开源项目的思路和实测记录：[10RemoteHub](https://github.com/yizhixiaoheigou/10RemoteHub)（MIT）、[remote-buddy](https://github.com/zfdang/remote-buddy)、[SayAll](https://github.com/HD838A/remote-mic-app)、[ChromecastRemote](https://github.com/wherexml/ChromecastRemote)、[Vibote](https://github.com/pankan/vibote)。本仓库代码为独立编写，MIT 许可。
