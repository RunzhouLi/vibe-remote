<p align="center">
  <img src="Resources/AppIcon.svg" width="112" alt="Vibe Remote 图标">
</p>

<h1 align="center">Vibe Remote</h1>

<p align="center">
  用小米蓝牙语音遥控器在沙发上驱动 Claude Code：按住说话、方向键选菜单、一键切模型。
</p>

<p align="center">
  <a href="https://github.com/RunzhouLi/vibe-remote/releases/latest"><img src="https://img.shields.io/github/v/release/RunzhouLi/vibe-remote?label=release" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="GPL-3.0-only"></a>
</p>

<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

Vibe Remote 是一个 macOS 菜单栏应用。它通过蓝牙连接小米遥控器，把遥控器的麦克风变成 Mac 上的一路麦克风，把每个按键变成你想要的快捷键，并且会根据前台应用切换按键含义。默认配置是为 Claude Code（终端 CLI 和 Claude 桌面版的 Code 标签）调好的。

<p align="center">
  <img src="docs/images/keys-claude.png" alt="按键页：遥控器居中，每个键的单击、双击、长按一次铺开，Claude 图层改写的手势带圆点">
</p>

## 为什么做它

我现在大部分代码是和 Claude 一起写的。用久了发现，我其实很少在打字：说清楚要做什么，看它改了什么，然后同意、打断或者换个方向。真正用到的输入只有两类，一是说话，二是十来个按键：方向键选菜单、`Return` 确认、`Esc` 打断。

可我还是一直弓着背坐在键盘前。Claude 跑一个长任务的时候，我想往椅子上一靠，等它停下来再说一句、按个确认；手腕和颈椎也希望我少打点字。这时候需要的不是一把键盘，而是一只手里的遥控器：一个麦克风键，一组方向键和确认键，几个功能键，正好够用。

一开始我只是 fork 了 [Open Voice Bridge](https://github.com/nijez/open-voice-bridge) 自己用，给小米遥控器加了几个 Claude 的快捷键。后来越改越多：按应用分层的按键、Claude 桌面版的专属操作、60 秒后接着录、一键切换麦克风……就成了现在的 Vibe Remote。

## 和其他方案比

### 通用工具：都要回到桌前

语音听写工具（[Claude Code `/voice`](https://code.claude.com/docs/en/voice-dictation)、Wispr Flow、Superwhisper）负责转文字，但要按键盘快捷键开始，用的是电脑自带的麦克风。Stream Deck 插件（如 [claude-deck](https://github.com/carlpayne/claude-deck)）和脚踏板只能摆在桌上。手机上的 [Remote Control](https://code.claude.com/docs/en/remote-control) 适合人不在电脑旁的时候，人在屏幕前时低头点手机反而慢。Siri Remote 一类遥控器的麦克风在 Mac 上用不了。

### 小米遥控器桥接：已经有很多，Vibe Remote 专做 Claude

2026 年小米蓝牙遥控器 2 Pro（RC003）因为能在电脑上「按住说话」，被不少人当成 vibe coding 的输入设备，社区里已经有几十个开源桥接项目。「把遥控器变成 Mac 麦克风」本身不是 Vibe Remote 独有的，下面这些项目都做到了：

| 项目 | 平台 | 侧重 |
| --- | --- | --- |
| [无线麦 SayAll](https://github.com/HD838A/remote-mic-app) | macOS、Windows | 通用语音输入，社区最成熟。安装包经过 Apple 公证，支持组合动作；常用语、Siri Remote 等是会员功能 |
| [Axonkey](https://github.com/leowzz/axonkey) | macOS、Windows | 把遥控器、鼠标、手柄变成快捷控制器，支持常用提示词和组合动作 |
| [米遥 MI-AO](https://github.com/fanxeon/mi-ao) | macOS | 专为 Codex：本地 Whisper 转写后直接发给 Codex |
| [MiVibe Remote](https://github.com/wyuzhi/MiVibe-Remote) | macOS、Windows | Codex、WorkBuddy、微信预设 |
| [mi-remote-helper](https://github.com/ericyangpan/mi-remote-helper) | macOS | 按应用映射，默认配置面向 Codex |
| [Open Voice Bridge](https://github.com/nijez/open-voice-bridge) | macOS | 通用语音外设框架，Vibe Remote 的上游 |

Vibe Remote 的不同在于，它只为 Claude 做，并且把 Claude 这一侧做深：

1. **Claude 桌面版专属操作。** 长按菜单键切换模型，双击调推理强度，长按 OK 开侧聊，长按主页键后用左右键挑最近会话。长按返回键新建会话并直接打开目录菜单：Claude 的目录菜单没有快捷键，Vibe Remote 通过辅助功能把它点开。
2. **默认按键对准 Claude Code CLI。** 不用自己配置：电源键是 `Esc` 打断，方向键和 OK 键选菜单、确认，音量键用来翻页。
3. **处理遥控器 60 秒上限。** 固件每段语音最长 60 秒，到点后屏幕提示，再按一下就能接着说。在我们查看的其他项目说明里，没有看到对这个限制的处理。
4. **随时切换麦克风。** 长按 TV 键或按 `⌃⌥M`，系统默认输入在遥控器和电脑麦克风之间切换。有的项目固定使用虚拟麦克风，有的不碰系统默认输入，Vibe Remote 让你自己随时切。
5. **全部功能免费开源，几乎不联网。** 没有会员功能，也没有统计；只会每天向 GitHub 检查一次新版本（可关闭），以及你主动用「一句话生成捷径」时请求你选的模型。

### 什么时候该选别的

- 主要用 Codex：米遥 MI-AO 或 MiVibe Remote 为它做了专门适配。
- 想要一个通用、成熟、经过公证的语音输入工具：选无线麦 SayAll。
- 用 Windows：[SayAll Windows 版](https://github.com/GetSayAll/remote-mic-app-windows)、[MoteDeck](https://github.com/HZDavy/MoteDeck)、Axonkey 都支持，Vibe Remote 只支持 macOS。

## 能做什么

- **按住说话**：按住遥控器语音键说话，松开结束。声音进入系统默认输入，Claude 的语音输入、macOS 听写和第三方输入法都能直接用。
- **按应用分层的按键**：全局一套映射，Claude 桌面版在前台时叠加一层专用映射。每个键都能分别设置单击、长按、双击，按键页一屏看完所有映射。
- **Claude 快捷操作**：长按菜单键切换模型，双击菜单键调推理强度，长按主页键翻最近会话，长按返回键新建会话并选目录。
- **麦克风一键切换**：长按 TV 键或按 `⌃⌥M`，在遥控器和 Mac 自带麦克风之间切换系统默认输入。
- **超过 60 秒接着说**：遥控器固件每段语音最长 60 秒。到点后屏幕会提示，再按一下语音键就能接着录。
- **菜单栏看电量**：菜单里显示遥控器电量，电量低时标红。
- **长按轮盘**：一个键的长按可以设成十字形轮盘，长按后用方向键和确定键在五个动作里选一个，按键不够用时不用再挤。详见 [规格](docs/HOLD_WHEEL.md)。
- **语音操作**：在任意应用里单击 TV 键，按住语音键说要做什么，松开后它就在当前应用里一步步做，做完看界面确认。随时按语音键纠正，按返回键停下；发送、删除、付款前会先问你。做过几次的操作可以存到按键上。需要本机 Claude Code，默认用 Sonnet。详见 [规格](docs/VOICE_SHORTCUTS.md)。
- **一句话生成捷径**：很多应用操作没有快捷键。在某个应用的按键图层里，说出想让手势做什么，Vibe Remote 用本机 Claude Code、Magpie 或任意 OpenAI 兼容端点上的模型，根据这个应用的界面结构写出捷径，先框出要点的元素、试一次，不对就接着说哪里不对，满意再保存。详见 [规格](docs/VOICE_SHORTCUTS.md)。

<p align="center">
  <img src="docs/images/home.png" width="80%" alt="主页：连接状态、遥控器电量、麦克风切换、按住说话">
</p>

## 支持的设备

| 遥控器 | 状态 |
| --- | --- |
| 小米蓝牙遥控器 2 Pro（RC003） | 主力设备，日常使用 |
| 小米蓝牙语音遥控器普通款（ARN9） | 沿用上游适配，本分叉未单独验证 |

需要 macOS 14 或更高版本。Release 只提供 Apple Silicon 版本；在 Intel Mac 上，安装脚本会自动改为从源码构建（需要 Command Line Tools），这样装的版本不会收到应用内更新，更新时重新运行安装命令即可。暂不支持同时连接两只小米遥控器。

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

### 推荐搭配的语音输入

Vibe Remote 只负责把遥控器变成麦克风和按键，转文字交给语音输入工具。我日常搭配的是腾讯的 **Chatterfly**：它默认用 Fn 键触发，而遥控器语音键默认就是按住 Fn，所以装好就能直接用遥控器说话；它还会对口述内容做 AI 润色，口语化的需求说出来也能整理成通顺的文字，适合直接发给 Claude。Chatterfly 目前在内测，需要申请邀请码。

其他选择：
- 在 Claude 桌面版里，Claude 层的语音键是 `⌘D`，直接用 Claude 自带的语音输入。
- macOS 自带听写、豆包输入法、微信输入法等，只要麦克风用的是系统默认输入就行。

### 更新与卸载

更新：应用每天检查一次新版本，发现后弹窗显示更新说明，点「安装」才会下载，校验签名后自动重启，系统权限保持不变。也可以在菜单栏或「设置」里点「检查更新…」，或者在设置里关掉自动检查。0.5.x 及更早版本没有应用内更新，需要重新运行一次上面的安装命令。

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

所有映射都在应用的「按键」页：遥控器居中，每个键一张卡片，单击、双击、长按一次铺开；指针停在卡片上，会连线到遥控器上对应的键。点任意格子选动作，或录制任意组合键。空着的手势显示为淡色「—」，在应用图层里，改写过的手势前面有圆点。

### 全局

单击这一列在 Claude Code CLI 里各有用处，括号里写了对应的作用。

| 按键 | 单击 | 长按 |
| --- | --- | --- |
| 语音 | 按住说话 | |
| 电源 | `Esc`（打断 Claude） | |
| 方向 / OK | 方向键 / `Return` | |
| 返回 | `Delete` | |
| 音量 + / − | 向上 / 向下滚动（长按连续滚动） | |
| 主页 | `⌘Tab` 切换应用，按住期间用左右键挑选 | |
| 菜单 | 无 | |
| TV | 语音操作 | 切换麦克风 |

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
- 没有统计。每天向 GitHub 请求一次发布信息检查更新，不上传任何数据、不发送系统信息，可在设置里关闭；有新版本时由你确认才安装，更新包必须带有本项目的签名。
- 只有使用「语音操作」或「一句话生成捷径」时，才会把目标应用窗口里可操作元素的类型和标题发给你选的模型（本机 Claude Code、Magpie 或你填写的端点）。不发送文档和对话内容，路径、邮箱和长数字会被替换；每个应用第一次发送前会先征求同意，生成捷径时还会给你看样例。生成捷径时的对话只存在内存里，空闲 30 分钟或最长 2 小时后清除。
- 「语音操作」的会话由 Claude Code 保存在本机，重启后接着用。做成的请求和步骤记在本机；装了 `ov` 命令行工具时，也会写到你自己的 OpenViking，不含你输入的文字。只有它看不清界面、并且你同意时才截一张窗口图发给 Claude，图片不存盘。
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
gh release create v<版本号> dist/VibeRemote-macOS.zip dist/VibeRemote-macOS.zip.sha256 dist/appcast.xml --title "Vibe Remote <版本号>" --notes-file release-notes/v<版本号>.md
```

打包脚本要求工作区干净，会先跑测试，构建通用二进制，并检查签名证书是否和安装脚本里固定的一致。资产名不带版本号，这样 `releases/latest/download/VibeRemote-macOS.zip` 始终指向最新版。更换签名证书时，要同时更新两个脚本里的 `SIGNING_CERT`。

## 来源与许可

Vibe Remote 分叉自 [Open Voice Bridge](https://github.com/nijez/open-voice-bridge)。上游是一个更通用的语音外设桥接框架，覆盖 Windows 构建和 DJI Mic 2 等设备；本分叉专注于小米遥控器 + Claude Code，改用本项目自己的 Sparkle 更新源与签名密钥，并使用独立的应用标识 `io.github.runzhouli.VibeRemote`。

RC003 的 ATVV 协议细节参考了 [remote-bridge-hub](https://github.com/xxb26553663-star/remote-bridge-hub)。

代码按 [GPL-3.0-only](LICENSE) 发布，版权与修改说明见 [COPYRIGHT](COPYRIGHT) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。遥控器图片和 Xiaomi 商标不随代码许可证授权。
