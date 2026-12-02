import SwiftUI

/// One big status card with at most one fix, then the remote's battery and
/// the microphone switch, then how to talk once everything works.
struct HomeView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    let openSetup: () -> Void

    init(model: BridgeAppModel, openSetup: @escaping () -> Void) {
        self.model = model
        settings = model.settings
        self.openSetup = openSetup
    }

    var body: some View {
        VStack(spacing: 18) {
            remoteCard
            let showsMicrophone = model.snapshot.voiceChannel == .inUse
            if model.batteryLevel != nil || showsMicrophone {
                HStack(spacing: 18) {
                    if let percent = model.batteryLevel {
                        BatteryTile(percent: percent)
                    }
                    if showsMicrophone {
                        microphoneSwitch
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if BridgeHealth(model.snapshot) == .ready {
                howToTalk
            }
        }
    }

    @ViewBuilder
    private var remoteCard: some View {
        switch BridgeHealth(model.snapshot) {
        case .ready:
            StatusCard(glyph: "checkmark", color: Palette.ok, title: "可以用了")
        case .paused:
            StatusCard(glyph: "pause.fill", color: Palette.paused, title: "遥控器已暂停") {
                Button("恢复遥控器") { model.setBridgeEnabled(true, source: "home") }
                    .buttonStyle(PrimaryButtonStyle())
            }
        case .attention(let step):
            problemCard(step, color: Palette.attention, glyph: "exclamationmark")
        case .broken(let step):
            problemCard(step, color: Palette.broken, glyph: "xmark")
        }
    }

    private func problemCard(_ step: SetupStep, color: Color, glyph: String) -> some View {
        let voiceChannel = model.snapshot.voiceChannel
        return StatusCard(glyph: glyph, color: color, title: step.problemTitle(voiceChannel: voiceChannel)) {
            Button(step.fixTitle(voiceChannel: voiceChannel)) {
                guard step != .tryIt else {
                    openSetup()
                    return
                }
                model.fix(step)
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private var microphoneSwitch: some View {
        VStack(alignment: .leading, spacing: 10) {
            TileTitle(symbol: "mic.fill", title: "麦克风")
            HStack(spacing: 4) {
                micOption("遥控器", symbol: "dot.radiowaves.left.and.right", remote: true)
                micOption("电脑", symbol: "laptopcomputer", remote: false)
            }
            .padding(4)
            .background(Capsule().fill(Palette.well))
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .card()
    }

    private func micOption(_ title: String, symbol: String, remote: Bool) -> some View {
        let selected = model.systemInputIsVoice == remote
        return Button {
            guard !selected else { return }
            model.setMicrophoneIsRemote(remote)
            model.play(.ready)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.system(size: 16, weight: .bold, design: .rounded))
            .foregroundColor(selected ? Palette.onColor : Palette.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Capsule().fill(selected ? Palette.accent : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: selected)
        .help(settings.inputToggleHotKey.map { "快捷键 \($0.displayName)" } ?? "")
    }

    /// The two everyday keys, drawn like the remote's own round buttons.
    private var howToTalk: some View {
        HStack(spacing: 18) {
            HowToTile(symbol: "mic.fill", text: "按住说话")
            if settings.binding(for: .tap(.power), app: nil) == .preset(.escape) {
                HowToTile(symbol: "power", text: "停下 Claude")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StatusCard<Action: View>: View {
    let glyph: String
    let color: Color
    let title: String
    let action: Action

    init(glyph: String, color: Color, title: String, @ViewBuilder action: () -> Action) {
        self.glyph = glyph
        self.color = color
        self.title = title
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 20) {
            StateBadge(glyph: glyph, color: color)
            Text(title)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .foregroundColor(Palette.ink)
                .multilineTextAlignment(.center)
            action
                .frame(maxWidth: 360)
        }
        .padding(.vertical, 30)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card(tint: color)
    }
}

extension StatusCard where Action == EmptyView {
    init(glyph: String, color: Color, title: String) {
        self.init(glyph: glyph, color: color, title: title) { EmptyView() }
    }
}

private struct BatteryTile: View {
    let percent: Int

    private var color: Color {
        percent <= 20 ? Palette.broken : percent <= 40 ? Palette.attention : Palette.ok
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TileTitle(symbol: "dot.radiowaves.left.and.right", title: "遥控器电量")
            HStack(spacing: 12) {
                BatteryGlyph(fraction: CGFloat(percent) / 100, color: color)
                Text("\(percent)%")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundColor(Palette.ink)
            }
            .frame(minHeight: 52)
        }
        .padding(18)
        .frame(width: 230, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .card()
        .accessibilityElement(children: .combine)
    }
}

/// A chunky battery drawn in place: the system's battery symbols only come
/// in four steps on older macOS.
private struct BatteryGlyph: View {
    let fraction: CGFloat
    let color: Color

    var body: some View {
        HStack(spacing: 2) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Palette.muted.opacity(0.6), lineWidth: 2.5)
                .overlay(
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(color)
                            .frame(width: max(6, (geometry.size.width) * min(1, max(0, fraction))))
                    }
                    .padding(5)
                )
                .frame(width: 52, height: 28)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Palette.muted.opacity(0.6))
                .frame(width: 4, height: 11)
        }
    }
}

private struct TileTitle: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
            Text(title)
                .font(.system(size: 14, weight: .bold, design: .rounded))
        }
        .foregroundColor(Palette.muted)
    }
}

private struct HowToTile: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 16) {
            // The remote's keys are dark discs with a light glyph.
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(Color.white)
                .frame(width: 52, height: 52)
                .background(
                    Circle()
                        .fill(Color(white: 0.16))
                        .overlay(Circle().strokeBorder(Palette.ok, lineWidth: 3).padding(-5))
                )
                .padding(5)
            Text(text)
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .foregroundColor(Palette.ink)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .card()
    }
}

/// How each unfinished step reads outside the setup window: on the home card
/// and in the menu bar.
extension SetupStep {
    func problemTitle(voiceChannel: VoiceChannelState) -> String {
        switch self {
        case .remote: return "遥控器没连上"
        case .listen: return "还听不到遥控器按键"
        case .inject: return "还不能替你按键"
        case .voiceChannel: return voiceChannel == .missing ? "还没装声音通道" : "声音通道没打开"
        case .tryIt: return "还没试过说话"
        case .done: return "可以用了"
        }
    }

    func fixTitle(voiceChannel: VoiceChannelState) -> String {
        switch self {
        case .remote: return "打开蓝牙设置"
        case .listen, .inject: return "打开系统设置"
        case .voiceChannel: return voiceChannel == .missing ? "下载声音通道" : "使用声音通道"
        case .tryIt: return "试一试"
        case .done: return "开始使用"
        }
    }
}
