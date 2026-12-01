import SwiftUI

/// One big status card with at most one fix, then the microphone switch.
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
        VStack(spacing: 20) {
            if settings.selectedDeviceProfile == .xiaomiRC003 {
                remoteCard
                if model.snapshot.voiceChannel == .inUse {
                    microphoneSwitch
                }
            } else {
                djiCard
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var remoteCard: some View {
        switch BridgeHealth(model.snapshot) {
        case .ready:
            StatusCard(symbol: "checkmark.circle.fill", color: Palette.ok, title: "可以用了")
        case .paused:
            StatusCard(symbol: "pause.circle.fill", color: Palette.paused, title: "遥控器已暂停") {
                Button("恢复遥控器") { model.setBridgeEnabled(true, source: "home") }
                    .buttonStyle(PrimaryButtonStyle())
            }
        case .attention(let step):
            problemCard(step, color: Palette.attention, symbol: "exclamationmark.circle.fill")
        case .broken(let step):
            problemCard(step, color: Palette.broken, symbol: "xmark.circle.fill")
        }
    }

    private func problemCard(_ step: SetupStep, color: Color, symbol: String) -> some View {
        let voiceChannel = model.snapshot.voiceChannel
        return StatusCard(symbol: symbol, color: color, title: step.problemTitle(voiceChannel: voiceChannel)) {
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

    private var djiCard: some View {
        Group {
            if model.djiMic2InputDevices.isEmpty {
                StatusCard(symbol: "xmark.circle.fill", color: Palette.broken, title: "没找到 DJI Mic 2") {
                    Button("打开声音设置") { model.openSoundInputSettings() }
                        .buttonStyle(PrimaryButtonStyle())
                }
            } else {
                StatusCard(symbol: "checkmark.circle.fill", color: Palette.ok, title: "可以用了")
            }
        }
    }

    private var microphoneSwitch: some View {
        HStack(spacing: 16) {
            Text("麦克风")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Palette.ink)
            Spacer()
            HStack(spacing: 4) {
                micOption("遥控器", symbol: "dot.radiowaves.left.and.right", remote: true)
                micOption("电脑", symbol: "laptopcomputer", remote: false)
            }
            .padding(4)
            .background(Capsule().fill(Palette.background))
        }
        .padding(.horizontal, 22)
        .frame(minHeight: 76)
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
            .font(.system(size: 17, weight: .semibold))
            .foregroundColor(selected ? .white : Palette.muted)
            .frame(width: 132, height: 48)
            .background(Capsule().fill(selected ? Palette.accent : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(settings.inputToggleHotKey.map { "快捷键 \($0.displayName)" } ?? "")
    }
}

private struct StatusCard<Action: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let action: Action

    init(symbol: String, color: Color, title: String, @ViewBuilder action: () -> Action) {
        self.symbol = symbol
        self.color = color
        self.title = title
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: symbol)
                .font(.system(size: 96, weight: .bold))
                .foregroundColor(color)
            Text(title)
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(Palette.ink)
                .multilineTextAlignment(.center)
            action
                .frame(maxWidth: 360)
        }
        .padding(.vertical, 40)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
        .card()
    }
}

extension StatusCard where Action == EmptyView {
    init(symbol: String, color: Color, title: String) {
        self.init(symbol: symbol, color: color, title: title) { EmptyView() }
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
