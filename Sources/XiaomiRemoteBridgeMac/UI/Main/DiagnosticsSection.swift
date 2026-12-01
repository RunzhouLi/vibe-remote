import SwiftUI

/// The technical status and controls that used to fill four tabs. Jargon is
/// allowed here and nowhere else.
struct DiagnosticsSection: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var launchAtLogin: LaunchAtLoginManager

    init(model: BridgeAppModel) {
        self.model = model
        settings = model.settings
        launchAtLogin = model.launchAtLoginManager
    }

    private static let versionText: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        return "\(version)（\(build)）"
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("设备", selection: Binding(get: { workspace }, set: selectWorkspace)) {
                ForEach(Workspace.allCases) { Text($0.title).tag($0) }
            }

            if settings.selectedDeviceProfile == .xiaomiRC003 {
                rc003Rows
            } else {
                row("DJI Mic 2", model.djiMic2Status)
                Button("打开系统声音输入设置") { model.openSoundInputSettings() }
            }

            Divider()
            row("登录启动", launchAtLogin.statusText)
            row("版本", Self.versionText)
            Button("在 Finder 中显示日志") { model.openLogFolder() }
        }
        .font(.system(size: 13))
        .foregroundColor(Palette.ink)
        .padding(16)
        .card()
        .onAppear {
            model.refreshAudioDevices()
            model.refreshMicrophonePermission()
        }
    }

    @ViewBuilder
    private var rc003Rows: some View {
        row("蓝牙", model.connectionStatus)
        row("HID", model.hidStatus)
        row("F5 / Fn", model.voiceShortcutStatus)
        row("输入监控", model.inputMonitoringGranted ? "已授权" : "未授权")
        row("辅助功能", model.accessibilityGranted ? "已授权" : "未授权")
        HStack {
            row("桥接", model.bridgeRuntimeStatus)
            Button(model.bridgeEnabled ? "暂停" : "恢复") { model.toggleBridgeEnabled(source: "diagnostics") }
        }
        HStack {
            Button("立即重新连接") { model.reconnect() }
            Button("刷新音频设备") { model.refreshAudioDevices() }
        }
        Toggle("启用 \(settings.xiaomiRemoteVariant.shortName) 自定义按键映射", isOn: Binding(
            get: { settings.customMappingEnabled },
            set: { model.setCustomMappingEnabled($0) }
        ))

        Divider()
        Picker("语音输出设备", selection: Binding(
            get: { settings.selectedAudioDeviceUID },
            set: { value in
                settings.selectedAudioDeviceUID = value
                model.applyAudioSettings()
            }
        )) {
            Text("不输出语音").tag("")
            ForEach(model.audioDevices) { Text($0.name).tag($0.uid) }
        }
        row("CoreAudio", model.audioStatus)
        row("系统默认输入", model.currentSystemInputName ?? "无")
        HStack {
            Text("增益")
            Slider(value: Binding(get: { settings.gainDB }, set: { settings.gainDB = $0 }), in: 0...24, step: 1)
            Text("\(Int(settings.gainDB)) dB")
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 48, alignment: .trailing)
        }
        HStack {
            Button("发送 1 秒测试音") { model.sendTestTone() }
                .disabled(!model.canSendTestTone)
            Text(model.testToneStatus).foregroundColor(Palette.muted)
        }
        meter("遥控器 PCM（已解码）", model.audioPathSnapshot.decoded, model.audioPathSnapshot.decodedStatusText)
        meter("输出设备（已排队）", model.audioPathSnapshot.queued, model.audioPathSnapshot.queuedStatusText)
        row("播放节点", model.audioPathSnapshot.playbackState.displayText)

        Divider()
        Toggle("按住 Mac 键盘 Fn 时使用本机麦克风", isOn: Binding(
            get: { settings.localFnMicEnabled },
            set: { model.setLocalFnMicEnabled($0) }
        ))
        if settings.localFnMicEnabled {
            Picker("本机输入源", selection: Binding(
                get: { settings.localMicInputUID },
                set: { model.setLocalMicInput($0) }
            )) {
                Text("系统默认输入").tag("")
                ForEach(model.audioInputDevices) { Text($0.name).tag($0.uid) }
            }
            row("Mac Fn", model.localMicStatus)
            HStack {
                row("麦克风权限", model.microphonePermission.statusText)
                if model.microphonePermission != .authorized {
                    Button("请求") { model.requestMicrophonePermission() }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(Palette.muted)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func meter(_ title: String, _ level: AudioLevelSnapshot, _ status: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            row(title, status)
            ProgressView(value: level.meterValue)
                .progressViewStyle(.linear)
        }
    }

    private enum Workspace: String, CaseIterable, Identifiable {
        case rc003Pro
        case arn9
        case djiMic2

        var id: String { rawValue }

        var title: String {
            switch self {
            case .rc003Pro: return XiaomiRemoteVariant.rc003Pro.displayName
            case .arn9: return XiaomiRemoteVariant.arn9.displayName
            case .djiMic2: return MacDeviceProfile.djiMic2.displayName
            }
        }
    }

    private var workspace: Workspace {
        guard settings.selectedDeviceProfile == .xiaomiRC003 else { return .djiMic2 }
        return settings.xiaomiRemoteVariant == .arn9 ? .arn9 : .rc003Pro
    }

    private func selectWorkspace(_ selection: Workspace) {
        switch selection {
        case .rc003Pro:
            settings.xiaomiRemoteVariant = .rc003Pro
            model.selectDeviceProfile(.xiaomiRC003)
        case .arn9:
            settings.xiaomiRemoteVariant = .arn9
            model.selectDeviceProfile(.xiaomiRC003)
        case .djiMic2:
            model.selectDeviceProfile(.djiMic2)
        }
    }
}
