import SwiftUI

/// One step per screen. The shown step follows `SetupStep.next(from:)`: it
/// skips what is already done and advances by itself, with a check and a
/// sound, the moment the current step's condition becomes true.
struct SetupView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    let onFinish: () -> Void

    @State private var shown: SetupStep
    @State private var celebrating = false
    @State private var stepStartedAt = Date()
    @State private var now = Date()
    @State private var sentToSystem = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(model: BridgeAppModel, onFinish: @escaping () -> Void) {
        RemoteImageCatalog.prewarm()
        self.model = model
        settings = model.settings
        self.onFinish = onFinish
        _shown = State(initialValue: SetupStep.next(from: model.snapshot) ?? .done)
    }

    private var target: SetupStep { SetupStep.next(from: model.snapshot) ?? .done }

    var body: some View {
        VStack(spacing: 0) {
            SegmentedProgressBar(count: SetupStep.allCases.count, filled: shown.rawValue)
            Spacer(minLength: 24)
            ZStack {
                stepBody
                    .opacity(celebrating ? 0.15 : 1)
                if celebrating {
                    StateBadge(glyph: "checkmark", color: Palette.ok, size: 110)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            Spacer(minLength: 24)
            primaryButton
        }
        .padding(32)
        .frame(width: 560, height: 700)
        .background(Palette.background)
        .onChange(of: target) { advance(to: $0) }
        .onChange(of: model.snapshot.voiceChannel) { _ in adoptVoiceChannelIfShown() }
        .onAppear(perform: adoptVoiceChannelIfShown)
        .onReceive(ticker) { date in
            now = date
            model.refreshPermissionGrants()
        }
    }

    @ViewBuilder
    private var stepBody: some View {
        switch shown {
        case .remote:
            StepLayout(title: remoteMissing ? "同时按住 主页 + 菜单" : "连接遥控器") {
                RemotePhoto(
                    variant: settings.xiaomiRemoteVariant,
                    width: 220,
                    visibleHeight: 0.66,
                    highlighted: remoteMissing ? [.home, .menu] : []
                )
            }
        case .listen:
            StepLayout(
                title: "让 Vibe Remote 听到遥控器按键",
                hint: sentToSystem ? "在列表里打开 Vibe Remote" : nil
            ) {
                StepSymbol(name: "dot.radiowaves.left.and.right")
            }
        case .inject:
            StepLayout(
                title: "让 Vibe Remote 替你按键",
                hint: sentToSystem ? "在列表里打开 Vibe Remote" : nil
            ) {
                StepSymbol(name: "hand.point.up.left.fill")
            }
        case .voiceChannel:
            StepLayout(
                title: model.snapshot.voiceChannel == .missing ? "安装声音通道" : "声音通道",
                hint: sentToSystem && model.snapshot.voiceChannel == .missing ? "装好后回到这里" : nil
            ) {
                StepSymbol(name: "waveform")
            }
        case .tryIt:
            StepLayout(title: "按住遥控器上的 🎤\n说一句话") {
                VStack(spacing: 28) {
                    VStack(spacing: 6) {
                        MicWaves(active: model.isStreaming)
                        RemotePhoto(
                            variant: settings.xiaomiRemoteVariant,
                            width: 240,
                            visibleHeight: 0.22,
                            highlighted: [.microphone],
                            highlightColor: model.isStreaming ? Palette.ok : Palette.accent
                        )
                    }
                    LevelMeter(level: model.audioPathSnapshot.decoded.meterValue)
                }
            }
        case .done:
            DoneSummary(
                variant: settings.xiaomiRemoteVariant,
                microphoneKeys: [settings.inputToggleHotKey?.displayName, microphoneGesture].compactMap { $0 }
            )
        }
    }

    /// The global gesture that switches the microphone, when this remote has its key.
    private var microphoneGesture: String? {
        let keys = settings.xiaomiRemoteVariant.mappableButtons
        return settings.bindingLayers.global.compactMap { trigger, binding -> String? in
            guard binding == .preset(.toggleMicrophone), keys.contains(trigger.button) else { return nil }
            return trigger.displayName
        }.sorted().first
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch shown {
        case .remote where !remoteMissing:
            Button("正在找遥控器…") {}
                .buttonStyle(PrimaryButtonStyle())
                .disabled(true)
        case .remote, .listen, .inject, .voiceChannel:
            Button(shown.fixTitle(voiceChannel: model.snapshot.voiceChannel)) {
                sentToSystem = true
                model.fix(shown)
            }
            .buttonStyle(PrimaryButtonStyle())
        case .tryIt:
            Button(model.isStreaming ? "正在听…" : "等你说话") {}
                .buttonStyle(PrimaryButtonStyle())
                .disabled(true)
        case .done:
            Button("开始使用", action: onFinish)
                .buttonStyle(PrimaryButtonStyle(color: Palette.ok))
                .keyboardShortcut(.defaultAction)
        }
    }

    /// The remote is reported missing after a few quiet seconds, or at once
    /// when Bluetooth itself is off or refused.
    private var remoteMissing: Bool {
        switch model.bluetoothState {
        case .bluetoothUnavailable, .failed: return true
        default: return now.timeIntervalSince(stepStartedAt) > 8
        }
    }

    private func advance(to next: SetupStep) {
        guard next != shown else { return }
        guard next > shown else {
            model.play(.error)
            show(next)
            return
        }
        model.play(.success)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { celebrating = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            withAnimation(.easeOut(duration: 0.2)) { celebrating = false }
            show(target)
        }
    }

    private func show(_ step: SetupStep) {
        shown = step
        stepStartedAt = Date()
        sentToSystem = false
        adoptVoiceChannelIfShown()
    }

    /// Once the voice channel exists it is selected without asking.
    private func adoptVoiceChannelIfShown() {
        guard shown == .voiceChannel, model.snapshot.voiceChannel == .available else { return }
        model.useVoiceChannel()
    }
}

private struct StepLayout<Illustration: View>: View {
    let title: String
    var hint: String?
    @ViewBuilder let illustration: () -> Illustration

    var body: some View {
        VStack(spacing: 28) {
            illustration()
            Text(title)
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .foregroundColor(Palette.ink)
                .lineSpacing(4)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let hint {
                Text(hint)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Palette.muted)
            }
        }
    }
}

private struct StepSymbol: View {
    let name: String

    var body: some View {
        ZStack {
            Circle()
                .fill(Palette.accent.opacity(0.10))
                .frame(width: 200, height: 200)
            Circle()
                .fill(Palette.accent)
                .frame(width: 140, height: 140)
                .shadow(color: Palette.accent.opacity(0.4), radius: 14, y: 6)
            Image(systemName: name)
                .font(.system(size: 60, weight: .bold))
                .foregroundColor(Palette.onColor)
        }
    }
}

/// Twelve bars lit by the remote's decoded speech level.
/// Sound waves rising from the remote's top edge, where its microphone sits
/// (measured: about 20 dB louder at the top end than at the bottom).
private struct MicWaves: View {
    let active: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { index in
                Arc(radius: CGFloat(14 + index * 11))
                    .stroke(active ? Palette.ok : Palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .opacity(active && pulse ? 1 - Double(index) * 0.25 : 0.35 + Double(2 - index) * 0.15)
            }
        }
        .frame(width: 80, height: 40, alignment: .bottom)
        .animation(active ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true) : .default, value: pulse)
        .onAppear { pulse = true }
    }

    private struct Arc: Shape {
        let radius: CGFloat

        func path(in rect: CGRect) -> Path {
            Path { path in
                path.addArc(
                    center: CGPoint(x: rect.midX, y: rect.maxY),
                    radius: radius,
                    startAngle: .degrees(-140),
                    endAngle: .degrees(-40),
                    clockwise: false
                )
            }
        }
    }
}

struct LevelMeter: View {
    let level: Double

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(0..<12, id: \.self) { index in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Double(index) < level * 12 ? Palette.ok : Palette.line)
                    .frame(width: 18, height: 18 + CGFloat(index) * 4)
            }
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("音量"))
        .accessibilityValue(Text("\(Int(level * 100))%"))
    }
}

private struct DoneSummary: View {
    let variant: XiaomiRemoteVariant
    let microphoneKeys: [String]

    var body: some View {
        VStack(spacing: 28) {
            StateBadge(glyph: "checkmark", color: Palette.ok, size: 72)
            Text("好了")
                .font(.system(size: 34, weight: .heavy, design: .rounded))
                .foregroundColor(Palette.ink)
            HStack(alignment: .center, spacing: 28) {
                RemotePhoto(
                    variant: variant,
                    width: 180,
                    visibleHeight: 0.42,
                    highlighted: [.microphone, .power],
                    highlightColor: Palette.ok
                )
                VStack(alignment: .leading, spacing: 22) {
                    tip(Image(systemName: "mic.fill"), "按住说话")
                    tip(Image(systemName: "power"), "停下 Claude")
                    if !microphoneKeys.isEmpty {
                        tip(Text(microphoneKeys.joined(separator: " 或 ")), "切换麦克风")
                    }
                }
            }
        }
    }

    private func tip<Key: View>(_ key: Key, _ text: String) -> some View {
        HStack(spacing: 14) {
            key
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(Palette.ok)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minWidth: 72, minHeight: 40)
                .background(Capsule().fill(Palette.ok.opacity(0.15)))
            Text(text)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(Palette.ink)
                .fixedSize()
        }
    }
}
