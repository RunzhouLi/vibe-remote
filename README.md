<p align="center">
  <img src="Resources/AppIcon.svg" width="112" alt="Vibe Remote 图标">
</p>

<h1 align="center">Vibe Remote</h1>

<p align="center">
  用小米蓝牙语音遥控器在沙发上驱动 Claude Code：按住说话、方向键选菜单、一键切模型。
</p>

<p align="center">
  <a href="https://github.com/RunzhouLi/vibe-remote/releases/latest"><img src="https://img.shields.io/github/v/release/RunzhouLi/vibe-remote?label=release" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-11%2B-black" alt="macOS 11+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="GPL-3.0-only"></a>
</p>

Vibe Remote 是一个 macOS 菜单栏应用。它通过蓝牙连接小米遥控器，把遥控器的麦克风变成 Mac 上的一路麦克风，把每个按键变成你想要的快捷键，并且会根据前台应用切换按键含义。默认配置是为 Claude Code（终端 CLI 和 Claude 桌面版的 Code 标签）调好的。

<p align="center">
  <img src="docs/images/home.png" width="49%" alt="主页：连接状态、遥控器电量、麦克风切换">
  <img src="docs/images/keys-claude.png" width="49%" alt="按键页：Claude 图层里菜单键的单击、长按、双击">
</p>

## 为什么做它

用 Claude Code 写代码，大部分时间不在打字：你描述要做什么，看它改了什么，然后同意、打断或者换个方向。真正要用到的输入只有两类，一是说话，二是十来个按键：方向键选菜单、`Return` 确认、`Esc` 打断、`⇧Tab` 切换权限模式。

一只电视遥控器正好就是这些：一个麦克风键，一组方向键和确认键，几个功能键，一只手就能握住，一节电池用几个月。有了它，你可以靠在椅子上、站起来走两步，或者把 Mac 接到大屏幕上，在离桌子几米远的地方继续和 Claude 一起工作，不用每次都回到键盘前面。

Vibe Remote 做的就是把这只遥控器完整接进 Mac：麦克风真的能当麦克风用，每个键按你在哪个应用里有不同的含义。

## 和现有方案有什么不同

现在已经有很多「对 Claude Code 说话」或者「用硬件控制 Claude Code」的工具。它们各自解决了一部分问题，但没有一个能让你离开桌子：

| 方案 | 代表 | 离开桌子 | 麦克风在手里 | 用实体键操作 Claude |
| --- | --- | :---: | :---: | :---: |
| 语音听写 | [Claude Code `/voice`](https://code.claude.com/docs/en/voice-dictation)、Wispr Flow、Superwhisper、VoiceInk | ✗ | ✗ | ✗ |
| 桌面控制器 | Stream Deck 插件（[claude-deck](https://github.com/carlpayne/claude-deck)、[agentsd](https://github.com/paultyng/agentsd)）、脚踏板 | ✗ | ✗ | ✓ |
| 手机远程 | [Claude Code Remote Control](https://code.claude.com/docs/en/remote-control) | ✓ | 手机 | ✗（触屏） |
| Apple 遥控器工具 | Remote Buddy、SiriMote、BetterTouchTool | ✓ | ✗ | 需自己配置 |
| 键位改写 | Karabiner-Elements | ✓ | ✗ | 需自己配置 |
| **Vibe Remote** | 小米蓝牙语音遥控器 | ✓ | ✓ | ✓ 开箱即用 |

具体来说：

- **语音听写工具**负责把声音转成文字，做得很好，但都要按键盘上的快捷键开始说话，用的也是电脑自己的麦克风。Vibe Remote 不做转写，它把遥控器变成一路系统麦克风，然后交给这些工具：Claude 自带的语音输入、macOS 听写、Wispr Flow 或 Superwhisper 都可以接着用。
- **Stream Deck 和脚踏板**能给 Claude Code 加实体按键，但它们是桌面设备，用的时候人还得坐在桌前，也不带麦克风。
- **手机上的 Remote Control** 适合人不在电脑旁边的时候。人就在屏幕前时，低头看手机、在触屏上点选，比按一下实体键慢。
- **Apple Siri Remote 一类的工具**能把遥控器按键映射到 Mac，但 Siri Remote 的麦克风在 Mac 上用不了。Karabiner 能改写按键，但同样拿不到遥控器的声音。

在我们调研的范围内，Vibe Remote 有几件事是别的工具没有做的：

1. **遥控器麦克风变成 Mac 麦克风。** 小米遥控器的语音走的是 Android TV 的 ATVV 协议，跑在蓝牙低功耗上，不是标准的蓝牙麦克风。Vibe Remote 实现了这个协议，把声音解码后送进系统默认输入。
2. **为 Claude Code 预设、按应用分层的按键。** 终端里的单击键对应 Claude Code CLI 的常用操作；Claude 桌面版在前台时，长按、双击再叠加切换模型、推理强度、侧聊、最近会话、新建会话等动作。装好就能用，不用自己从零配置。
3. **专门处理遥控器的限制。** 固件每段语音最长 60 秒，到点后屏幕提示，再按一下就能接着说；长按 TV 键可以在遥控器和电脑麦克风之间切换系统输入；菜单里显示遥控器电量。
4. **便宜、开源、不联网。** 用的是常见的电视遥控器，不需要专门买控制器。代码以 GPL-3.0 开源，应用本身不联网，语音不落盘。

## 能做什么

- **按住说话**：按住遥控器语音键说话，松开结束。声音进入系统默认输入，Claude 的语音输入、macOS 听写和第三方输入法都能直接用。
- **按应用分层的按键**：全局一套映射，Claude 桌面版在前台时叠加一层专用映射。每个键都能分别设置单击、长按、双击。
- **Claude 快捷操作**：长按菜单键切换模型，双击菜单键调推理强度，长按主页键翻最近会话，长按返回键新建会话并选目录。
- **麦克风一键切换**：长按 TV 键或按 `⌃⌥M`，在遥控器和 Mac 自带麦克风之间切换系统默认输入。
- **超过 60 秒接着说**：遥控器固件每段语音最长 60 秒。到点后屏幕会提示，再按一下语音键就能接着录。
- **菜单栏看电量**：菜单里显示遥控器电量，电量低时标红。

## 支持的设备

| 遥控器 | 状态 |
| --- | --- |
| 小米蓝牙遥控器 2 Pro（RC003） | 主力设备，日常使用 |
| 小米蓝牙语音遥控器普通款（ARN9） | 沿用上游适配，本分叉未单独验证 |

需要 macOS 11 或更高版本，Apple Silicon 和 Intel 都可以。暂不支持同时连接两只小米遥控器。

## 安装

### 让 AI agent 帮你装

把下面这段完整复制给你的 agent（Claude Code、Codex、Cursor 等都行）：

```text
帮我在这台 Mac 上安装 Vibe Remote（https://github.com/RunzhouLi/vibe-remote）。

1. 先读仓库的 README.md 和 scripts/install.sh，弄清楚它会安装什么。
2. 运行：curl -fsSL https://raw.githubusercontent.com/RunzhouLi/vibe-remote/main/scripts/install.sh | zsh
   - 脚本会下载最新 Release 里的应用，校验签名后装到 /Applications，并安装 BlackHole 2ch 虚拟声卡。
   - 装 BlackHole 需要我的 Mac 密码。如果你的 shell 没有可以输密码的终端，脚本会跳过它并在结尾提示；
     这时请让我在「终端」里自己运行同一条命令，不要尝试其他方式获取密码。
3. 脚本最后的 "Left for you" 列出了只能由我本人完成的步骤（配对遥控器、在系统设置里授权）。
   请用中文一步一步带我做完，每一步等我确认后再继续。系统权限弹窗只能我自己点，不要尝试绕过。
4. 完成后读 ~/Library/Logs/VibeRemote/runtime.log 的最后 50 行，确认遥控器已连接、语音输出已选好，
   然后让我把光标放进一个输入框，按住语音键说一句话试试。
```

### 自己用一条命令装

```bash
curl -fsSL https://raw.githubusercontent.com/RunzhouLi/vibe-remote/main/scripts/install.sh | zsh
```

[安装脚本](scripts/install.sh)会做三件事，已经装好的会跳过：

1. 安装 [BlackHole 2ch](https://existential.audio/blackhole/)。它是一个虚拟声卡，遥控器的声音经由它变成 Mac 上的麦克风。有 Homebrew 时用 Homebrew 装，没有时直接下载官方安装包并校验哈希和签名。这一步会要你的 Mac 密码。
2. 下载最新 Release 里的应用，校验 SHA-256 和签名证书后装到 `/Applications/Vibe Remote.app`。
3. 打开应用。

脚本不会修改系统设置，也不会替你授予任何权限。可用的环境变量写在脚本开头，例如 `VIBE_REMOTE_FROM_SOURCE=1` 改为从源码构建。

### 首次设置

应用第一次打开时会弹出引导窗口，一步一屏：

1. **配对遥控器**：同时长按遥控器的 **主页键 + 菜单键**，直到它出现在「系统设置 → 蓝牙」里，点连接。
2. **授权**：按提示允许蓝牙、输入监控和辅助功能。输入监控用来读遥控器按键，辅助功能用来发送快捷键。
3. **声音通道**：语音输出选 `BlackHole 2ch`。
4. **试说一句**：把光标放进任意输入框，按住语音键说话。

### 更新与卸载

更新：重新运行上面那条安装命令。应用里没有自动更新。

卸载：

```bash
osascript -e 'quit app id "io.github.runzhouli.VibeRemote"'
```

```bash
rm -rf "/Applications/Vibe Remote.app" ~/Library/Logs/VibeRemote
```

```bash
defaults delete io.github.runzhouli.VibeRemote
```

```bash
tccutil reset All io.github.runzhouli.VibeRemote
```

BlackHole 可以用 `brew uninstall --cask blackhole-2ch` 卸载，或者按 [BlackHole 官方说明](https://github.com/ExistentialAudio/BlackHole)删除。

## 默认按键

所有映射都能在应用的「按键」页修改：点遥控器图上的键，分别设置单击、长按、双击，也可以录制任意组合键。

### 全局

单击这一列在 Claude Code CLI 里各有用处，括号里写了对应的作用。

| 按键 | 单击 | 长按 |
| --- | --- | --- |
| 语音 | 按住说话 | |
| 电源 | `Esc`（打断 Claude） | |
| 方向 / OK | 方向键 / `Return` | |
| 返回 | `Delete` | |
| 音量 + / − | `Page Up` / `Page Down`（翻页） | |
| 主页 | `⌘Tab` 切换应用，按住期间用左右键挑选 | |
| 菜单 | `⇧Tab`（切换权限模式） | |
| TV | `⌃O`（展开详细输出） | 切换麦克风 |

### Claude 桌面版在前台时

没有列出的键沿用全局映射。

| 手势 | 动作 |
| --- | --- |
| 单击语音键 | `⌘D` 开始 / 结束 Claude 语音输入 |
| 长按菜单 | 切换模型 |
| 双击菜单 | 推理强度 |
| 长按 OK | By the way 侧聊 |
| 长按主页 | 最近会话，按住期间用左右键挑选 |
| 长按返回 | 新建会话并选目录 |

### 暂停遥控器

在设置里打开「双击 🎤 暂停遥控器」（默认关）后，快速双击语音键，遥控器暂时不再向 Mac 发送任何按键和声音，再双击或在菜单栏点「恢复遥控器」即可恢复。蓝牙不会断开，重开应用也会自动恢复。

## 常见问题

**按键没反应。** 到「系统设置 → 隐私与安全性」确认「输入监控」和「辅助功能」里 Vibe Remote 都已打开，然后从菜单栏退出应用再重新打开。

**按键有反应，但说话没有文字。** 先看应用「设置 → 诊断」里的一键检查。最常见的原因是语音输出没选 BlackHole 2ch，或者输入法、听写用的麦克风不是 BlackHole。长按 TV 键可以把系统默认输入切到遥控器。

**权限开关明明开着，应用还是说没权限。** macOS 记录权限时认的是应用签名。运行一次上面的 `tccutil reset All io.github.runzhouli.VibeRemote`，重开应用后重新授权。

**从网页下载 Release 后提示「无法打开」。** Release 用维护者自己的证书签名，没有经过 Apple 公证，所以浏览器下载的副本会被拦截。到「系统设置 → 隐私与安全性」底部点「仍要打开」。用安装脚本装不会遇到这个问题。

**应用的日志在哪？** `~/Library/Logs/VibeRemote/runtime.log`。日志不包含语音内容。

## 隐私

- 语音只在内存里从遥控器流到你选的音频设备，不录音、不落盘、不上传。
- 应用不联网。没有统计，也没有自动更新检查。
- 只在你按住语音键时传输声音。

## 开发

需要 Xcode 16 或更高版本的 Command Line Tools（Swift 6）。

```bash
./scripts/test.sh
```

```bash
./scripts/build-app.sh
```

构建产物在 `dist/Vibe Remote.app`。如果钥匙串里有名为 `Vibe Remote Local Code Signing` 的代码签名证书就用它签名，否则用 ad-hoc 签名；ad-hoc 签名每次构建都会变，系统权限需要重新授予。

架构说明见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)，接入新设备见 [docs/ADDING_A_DEVICE.md](docs/ADDING_A_DEVICE.md)。

### 发布

```bash
./scripts/package-release.sh
```

```bash
gh release create v<版本号> dist/VibeRemote-macOS.zip dist/VibeRemote-macOS.zip.sha256 --notes-file release-notes/v<版本号>.md
```

打包脚本要求工作区干净，会先跑测试，构建通用二进制，并检查签名证书是否和安装脚本里固定的一致。资产名不带版本号，这样 `releases/latest/download/VibeRemote-macOS.zip` 始终指向最新版。更换签名证书时，要同时更新两个脚本里的 `SIGNING_CERT`。

## 来源与许可

Vibe Remote 分叉自 [Open Voice Bridge](https://github.com/nijez/open-voice-bridge)。上游是一个更通用的语音外设桥接框架，覆盖 Windows 构建和 DJI Mic 2 等设备；本分叉专注于小米遥控器 + Claude Code，移除了 Sparkle 自动更新，并改用独立的应用标识 `io.github.runzhouli.VibeRemote`。

RC003 的 ATVV 协议细节参考了 [remote-bridge-hub](https://github.com/xxb26553663-star/remote-bridge-hub)。

代码按 [GPL-3.0-only](LICENSE) 发布，版权与修改说明见 [COPYRIGHT](COPYRIGHT) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。遥控器图片和 Xiaomi 商标不随代码许可证授权。
