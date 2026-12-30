<p align="center">
  <img src="Resources/AppIcon.svg" width="112" alt="Vibe Remote icon">
</p>

<h1 align="center">Vibe Remote</h1>

<p align="center">
  Drive Claude Code from your couch with a Xiaomi Bluetooth voice remote: hold to talk, pick menu items with the D-pad, switch models with one press.
</p>

<p align="center">
  <a href="https://github.com/RunzhouLi/vibe-remote/releases/latest"><img src="https://img.shields.io/github/v/release/RunzhouLi/vibe-remote?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="GPL-3.0-only"></a>
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

Vibe Remote is a macOS menu bar app. It connects to a Xiaomi remote over Bluetooth, turns the remote's microphone into a microphone on your Mac, maps every button to whatever shortcut you want, and changes what the buttons do based on the frontmost app. The defaults are tuned for Claude Code (both the terminal CLI and the Code tab in the Claude desktop app).

> The app's interface is currently Chinese only. UI labels in this README are given in English with the original Chinese in parentheses, so you can find them in the app.

<p align="center">
  <img src="docs/images/keys-claude.png" alt="Keys page: the remote in the middle, with single press, double press and long press for every button laid out at once; gestures overridden by the Claude layer are marked with a dot">
</p>

## Why I built it

Most of my code is now written together with Claude. After a while I noticed I barely type anymore: I say what I want, look at what it changed, then approve, interrupt or steer it somewhere else. The only input I really use is my voice plus a dozen keys: arrows to pick menu items, `Return` to confirm, `Esc` to interrupt.

Yet I was still hunched over the keyboard. While Claude runs a long task I want to lean back, then say one more thing or press confirm when it stops, and my wrists and neck would like me to type less. What I need there isn't a keyboard but a remote in one hand: a mic button, a D-pad with an OK button, and a few function keys. That's exactly enough.

It started as a personal fork of [Open Voice Bridge](https://github.com/nijez/open-voice-bridge), where I added a few Claude shortcuts for the Xiaomi remote. Then it kept growing: per-app key layers, Claude desktop actions, continuing a recording past 60 seconds, one-press mic switching... and it became Vibe Remote.

## Compared with other options

### General-purpose tools: all of them need you at the desk

Voice dictation tools ([Claude Code `/voice`](https://code.claude.com/docs/en/voice-dictation), Wispr Flow, Superwhisper) handle speech-to-text, but you start them with a keyboard shortcut and they use the computer's built-in mic. Stream Deck plugins (such as [claude-deck](https://github.com/carlpayne/claude-deck)) and foot pedals have to sit on the desk. [Remote Control](https://code.claude.com/docs/en/remote-control) on your phone is great when you're away from the computer, but when you're in front of the screen, looking down to tap a phone is slower. The mic on remotes like the Siri Remote can't be used on a Mac.

### Xiaomi remote bridges: there are many, Vibe Remote focuses on Claude

In 2026 the Xiaomi Bluetooth Remote 2 Pro (RC003) became a popular vibe coding input device because it supports "hold to talk" on a computer, and the community already has dozens of open source bridges. "Turning the remote into a Mac microphone" isn't unique to Vibe Remote; all of these projects do it:

| Project | Platform | Focus |
| --- | --- | --- |
| [SayAll (无线麦)](https://github.com/HD838A/remote-mic-app) | macOS, Windows | General voice input, the most mature in the community. Apple-notarized installer, supports combo actions; saved phrases, Siri Remote and more are paid features |
| [Axonkey](https://github.com/leowzz/axonkey) | macOS, Windows | Turns remotes, mice and gamepads into shortcut controllers, with saved prompts and combo actions |
| [MI-AO (米遥)](https://github.com/fanxeon/mi-ao) | macOS | Built for Codex: transcribes locally with Whisper and sends straight to Codex |
| [MiVibe Remote](https://github.com/wyuzhi/MiVibe-Remote) | macOS, Windows | Presets for Codex, WorkBuddy and WeChat |
| [mi-remote-helper](https://github.com/ericyangpan/mi-remote-helper) | macOS | Per-app mappings, defaults aimed at Codex |
| [Open Voice Bridge](https://github.com/nijez/open-voice-bridge) | macOS | General voice peripheral framework, Vibe Remote's upstream |

What sets Vibe Remote apart is that it is built only for Claude, and goes deep on the Claude side:

1. **Claude desktop actions.** Long-press Menu to switch models, double-press to change reasoning effort, long-press OK to open a side chat, long-press Home and use Left/Right to pick a recent session. Long-press Back to start a new session with the folder menu already open: Claude's folder menu has no keyboard shortcut, so Vibe Remote clicks it open through Accessibility.
2. **Defaults aimed at Claude Code CLI.** No setup needed: Power is `Esc` to interrupt, the D-pad and OK pick and confirm menu items, the volume keys scroll.
3. **Handles the remote's 60-second limit.** The firmware caps each voice clip at 60 seconds. When it hits the limit you get an on-screen prompt; press again to keep talking. None of the other projects' docs we looked at mention handling this limit.
4. **Switch microphones any time.** Long-press TV or press `⌃⌥M` to toggle the system default input between the remote and the Mac's mic. Some projects always use the virtual mic, some never touch the system default input; Vibe Remote lets you switch whenever you like.
5. **Everything free and open source, almost no network access.** No paid tier, no analytics. It only checks GitHub for a new version once a day (can be turned off), and calls the model you chose when you use "Shortcut from a sentence".

### When to pick something else

- You mainly use Codex: MI-AO or MiVibe Remote are tailored for it.
- You want a general, mature, notarized voice input tool: pick SayAll.
- You're on Windows: [SayAll for Windows](https://github.com/GetSayAll/remote-mic-app-windows), [MoteDeck](https://github.com/HZDavy/MoteDeck) and Axonkey support it. Vibe Remote is macOS only.

## What it does

- **Hold to talk**: hold the remote's voice button and speak, release to stop. Audio goes into the system default input, so Claude's voice input, macOS Dictation and third-party input methods all work as is.
- **Per-app key layers**: one global mapping, plus a dedicated layer on top when the Claude desktop app is frontmost. Each button has separate single press, long press and double press actions, and the Keys page shows every mapping on one screen.
- **Claude quick actions**: long-press Menu to switch models, double-press Menu to change reasoning effort, long-press Home to browse recent sessions, long-press Back to start a new session and pick a folder.
- **One-press mic switching**: long-press TV or press `⌃⌥M` to toggle the system default input between the remote and the Mac's built-in mic.
- **Keep talking past 60 seconds**: the remote's firmware caps each voice clip at 60 seconds. When it hits the limit an on-screen prompt appears; press the voice button again to keep recording.
- **Battery in the menu bar**: the menu shows the remote's battery level, in red when it's low.
- **Hold wheel**: set a key's long press to a cross-shaped wheel, then pick one of five actions with the arrows and OK, so a few keys go further. See the [spec](docs/HOLD_WHEEL.md).
- **Voice operation**: in any app, press TV, hold the voice button and say what you want done. When you let go it works through the steps in that app and checks the screen before it says it's done. Press the voice button to correct it at any time, or Back to stop; it asks before sending, deleting or paying. Things you do often can be saved to a key. Needs Claude Code on this Mac and uses Sonnet by default. See the [spec](docs/VOICE_SHORTCUTS.md).
- **Shortcut from a sentence**: many app actions have no keyboard shortcut. In an app's key layer, say what you want a gesture to do, and Vibe Remote uses a model on local Claude Code, Magpie or any OpenAI-compatible endpoint to write a shortcut from that app's UI structure. It highlights the element it will click and tries it once; if it's wrong, say what's off and it tries again; save it when you're happy. See the [spec](docs/VOICE_SHORTCUTS.md).

<p align="center">
  <img src="docs/images/home.png" width="80%" alt="Home: connection status, remote battery, mic switch, hold to talk">
</p>

## Supported devices

| Remote | Status |
| --- | --- |
| Xiaomi Bluetooth Remote 2 Pro (RC003) | Main device, used daily |
| Xiaomi Bluetooth Voice Remote, standard (ARN9) | Inherited from upstream, not separately verified in this fork |

Requires macOS 14 or later. Releases ship for Apple Silicon only; on an Intel Mac the install script builds from source instead (needs Command Line Tools). A build installed that way won't get in-app updates; rerun the install command to update. Connecting two Xiaomi remotes at once isn't supported yet.

## Install

### Let an AI agent install it

Copy the whole block below to your agent (Claude Code, Codex, Cursor, etc.):

```text
Install Vibe Remote (https://github.com/RunzhouLi/vibe-remote) on this Mac for me.

1. First read the repo's README.en.md and scripts/install.sh to understand what it installs.
2. Run: curl -fsSL https://raw.githubusercontent.com/RunzhouLi/vibe-remote/main/scripts/install.sh | zsh
   - The script downloads the app from the latest Release, verifies its signature, installs it to /Applications,
     and installs the BlackHole 2ch virtual audio driver.
   - Installing BlackHole needs my Mac password. If your shell has no terminal where I can type a password, the
     script skips it and says so at the end; in that case ask me to run the same command myself in Terminal.
     Do not try any other way to get the password.
3. The "Left for you" section at the end of the script lists steps only I can do (pairing the remote, granting
   permissions in System Settings). Walk me through them one at a time in English, and wait for my confirmation
   before each next step. Only I can click system permission prompts; don't try to bypass them.
   The app's UI is in Chinese; tell me the Chinese label of each button or page I need.
4. When done, read the last 50 lines of ~/Library/Logs/VibeRemote/runtime.log to confirm the remote is connected
   and the voice output is set, then have me put the cursor in a text field and hold the voice button to say
   something as a test.
```

### Install it yourself with one command

```bash
curl -fsSL https://raw.githubusercontent.com/RunzhouLi/vibe-remote/main/scripts/install.sh | zsh
```

The [install script](scripts/install.sh) does three things, skipping anything already installed:

1. Installs [BlackHole 2ch](https://existential.audio/blackhole/). It's a virtual audio device; the remote's audio passes through it to become a microphone on your Mac. It uses Homebrew if you have it, otherwise it downloads the official installer and verifies its hash and signature. This step asks for your Mac password.
2. Downloads the app from the latest Release, verifies its SHA-256 and signing certificate, and installs it to `/Applications/Vibe Remote.app`.
3. Opens the app.

The script doesn't change system settings and doesn't grant any permissions for you. Available environment variables are listed at the top of the script, for example `VIBE_REMOTE_FROM_SOURCE=1` to build from source.

### First-time setup

The first time the app opens, a setup guide walks you through one step per screen:

1. **Pair the remote**: hold **Home + Menu** on the remote together until it shows up in System Settings → Bluetooth, then click Connect.
2. **Grant permissions**: allow Bluetooth, Input Monitoring and Accessibility when prompted. Input Monitoring reads the remote's buttons; Accessibility sends shortcuts.
3. **Audio route**: set the voice output to `BlackHole 2ch`.
4. **Try a sentence**: put the cursor in any text field, hold the voice button and speak.

### Recommended voice input

Vibe Remote only turns the remote into a microphone and keys; speech-to-text is the job of a voice input tool. My daily pairing is Tencent's **Chatterfly**: it triggers on Fn by default, and the remote's voice button holds Fn by default, so it works with the remote right after install. It also polishes dictation with AI, turning casual spoken requests into clean text that's ready to send to Claude. Chatterfly is in closed beta and needs an invite code.

Other options:
- In the Claude desktop app, the voice button in the Claude layer is `⌘D`, which uses Claude's own voice input.
- macOS Dictation, Doubao IME, WeChat IME and others work too, as long as they use the system default input as the microphone.

### Update and uninstall

Update: the app checks for a new version once a day. When it finds one it shows the release notes, and only downloads after you click Install (安装). It verifies the signature, restarts automatically, and keeps your system permissions. You can also click Check for Updates… (检查更新…) in the menu bar or in Settings (设置), or turn off automatic checks in Settings. Versions 0.5.x and earlier have no in-app updates; rerun the install command above once.

Uninstall:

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

Uninstall BlackHole with `brew uninstall --cask blackhole-2ch`, or follow [BlackHole's official instructions](https://github.com/ExistentialAudio/BlackHole).

## Default keys

All mappings live on the app's Keys (按键) page: the remote sits in the middle, each button gets a card, and single press, double press and long press are laid out at once. Hover a card and a line connects it to the matching button on the remote. Click any cell to choose an action or record any key combo. Empty gestures show as a faint "—"; in an app layer, overridden gestures are marked with a dot.

### Global

Each single press is useful in Claude Code CLI; what it does there is in parentheses.

| Button | Single press | Long press |
| --- | --- | --- |
| Voice | Hold to talk | |
| Power | `Esc` (interrupt Claude) | |
| D-pad / OK | Arrow keys / `Return` | |
| Back | `Delete` | |
| Volume + / − | Scroll up / down (hold to keep scrolling) | |
| Home | `⌘Tab` app switcher; while holding, use Left/Right to choose | |
| Menu | None | |
| TV | Voice operation | Switch microphone |

### When the Claude desktop app is frontmost

Buttons not listed keep their global mapping.

| Gesture | Action |
| --- | --- |
| Press Voice | `⌘D` start / stop Claude voice input |
| Long-press Menu | Switch model |
| Double-press Menu | Reasoning effort |
| Long-press OK | By the way side chat |
| Long-press Home | Recent sessions; while holding, use Left/Right to choose |
| Long-press Back | New session and pick a folder |

### Pause the remote

After you turn on "Double-press 🎤 to pause the remote" (双击 🎤 暂停遥控器) in Settings (off by default), quickly double-press the voice button and the remote stops sending any keys or audio to the Mac. Double-press again, or click Resume Remote (恢复遥控器) in the menu bar, to resume. Bluetooth stays connected, and reopening the app also resumes it.

## FAQ

**Buttons don't do anything.** In System Settings → Privacy & Security, make sure Vibe Remote is turned on under both Input Monitoring and Accessibility, then quit the app from the menu bar and reopen it.

**Buttons work, but speaking produces no text.** First run the one-click check in Settings → Diagnostics (设置 → 诊断). The most common cause is that the voice output isn't set to BlackHole 2ch, or that your input method or Dictation isn't using BlackHole as its microphone. Long-press TV to switch the system default input to the remote.

**The permission toggle is on, but the app still says it has no permission.** macOS ties permissions to the app's signature. Run the `tccutil reset All io.github.runzhouli.VibeRemote` command above once, reopen the app and grant permissions again.

**A Release downloaded from the web says it "can't be opened".** Releases are signed with the maintainer's own certificate and aren't notarized by Apple, so copies downloaded in a browser get blocked. Go to the bottom of System Settings → Privacy & Security and click Open Anyway. Installing with the script avoids this.

**Where are the app's logs?** `~/Library/Logs/VibeRemote/runtime.log`. Logs never contain what you said.

## Privacy

- Audio flows from the remote to the audio device you chose, in memory only. Nothing is recorded, written to disk or uploaded.
- No analytics. Once a day it requests release info from GitHub to check for updates, uploading no data and sending no system information; you can turn this off in Settings. New versions install only after you confirm, and update packages must carry this project's signature.
- Only when you use voice operation or "Shortcut from a sentence" does it send the types and titles of actionable elements in the target app's window to the model you chose (local Claude Code, Magpie or the endpoint you entered). It doesn't send document or conversation content, and paths, email addresses and long numbers are replaced. Before the first send for each app it asks for consent, and when writing a shortcut it also shows you a sample. The conversation while writing a shortcut lives only in memory and is cleared after 30 minutes idle or 2 hours at most.
- Claude Code keeps the voice-operation conversation on this Mac and resumes it after a restart. Requests that worked and their steps are kept locally and, if the `ov` command line tool is installed, written to your own OpenViking, without the text you typed. A picture of the window is sent to Claude only when the element list isn't enough and you agree; it is never written to disk.
- Audio is only transmitted while you hold the voice button.

## Development

Requires Command Line Tools from Xcode 16 or later (Swift 6).

```bash
./scripts/test.sh
```

```bash
./scripts/build-app.sh
```

The build ends up at `dist/Vibe Remote.app`. If your keychain has a code signing certificate named `Vibe Remote Local Code Signing`, it signs with that; otherwise it uses ad-hoc signing. Ad-hoc signatures change with every build, so system permissions have to be granted again.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the architecture and [docs/ADDING_A_DEVICE.md](docs/ADDING_A_DEVICE.md) for adding a new device (both in Chinese).

### Release

```bash
./scripts/package-release.sh
```

```bash
gh release create v<version> dist/VibeRemote-macOS.zip dist/VibeRemote-macOS.zip.sha256 dist/appcast.xml --title "Vibe Remote <version>" --notes-file release-notes/v<version>.md
```

The packaging script requires a clean working tree. It runs the tests first, builds a universal binary, and checks that the signing certificate matches the one pinned in the install script. Asset names carry no version number, so `releases/latest/download/VibeRemote-macOS.zip` always points to the latest release. When you change the signing certificate, update `SIGNING_CERT` in both scripts.

## Origins and license

Vibe Remote is forked from [Open Voice Bridge](https://github.com/nijez/open-voice-bridge). Upstream is a more general voice peripheral bridge framework that covers Windows builds and devices like the DJI Mic 2. This fork focuses on Xiaomi remotes + Claude Code, uses its own Sparkle update feed and signing key, and has its own app identifier `io.github.runzhouli.VibeRemote`.

The RC003 ATVV protocol details draw on [remote-bridge-hub](https://github.com/xxb26553663-star/remote-bridge-hub).

The code is released under [GPL-3.0-only](LICENSE); see [COPYRIGHT](COPYRIGHT) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for copyright and modification notes. The remote images and the Xiaomi trademark are not licensed under the code license.
