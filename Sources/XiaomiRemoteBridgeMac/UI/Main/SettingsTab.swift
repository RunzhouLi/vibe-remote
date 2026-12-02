import SwiftUI

/// Everyday switches as full rows; the checkup stays folded away under 诊断.
struct SettingsTab: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var launchAtLogin: LaunchAtLoginManager
    @ObservedObject var updates: AppUpdateController
    @State private var recordingHotKey = false
    @State private var diagnosticsExpanded = false

    init(model: BridgeAppModel, updates: AppUpdateController) {
        self.model = model
        settings = model.settings
        launchAtLogin = model.launchAtLoginManager
        self.updates = updates
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 0) {
                    SwitchRow(title: "提示音", isOn: settings.soundEffectsEnabled) {
                        settings.soundEffectsEnabled = $0
                        model.play(.ready)
                    }
                    Divider().padding(.leading, 18)
                    SwitchRow(title: "登录时启动", isOn: settings.launchAtLoginEnabled) {
                        model.setLaunchAtLoginEnabled($0)
                    }
                    if launchAtLogin.requiresApproval {
                        Button("在系统设置里允许") { launchAtLogin.openLoginItemsSettings() }
                            .buttonStyle(QuietButtonStyle())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 14)
                    }
                    Divider().padding(.leading, 18)
                    SwitchRow(title: "遥控器作为电脑麦克风", isOn: settings.voiceDeviceIsSystemInput) {
                        model.setVoiceDeviceIsSystemInput($0)
                    }
                    Divider().padding(.leading, 18)
                    gainRow
                    Divider().padding(.leading, 18)
                    graceRow
                    Divider().padding(.leading, 18)
                    hotKeyRow
                    Divider().padding(.leading, 18)
                    SwitchRow(title: "双击 🎤 暂停遥控器", isOn: settings.doubleClickToggleEnabled) {
                        model.setDoubleClickToggleEnabled($0)
                    }
                }
                .card()

                updatesCard

                DisclosureGroup("诊断", isExpanded: $diagnosticsExpanded) {
                    DiagnosticsSection(model: model)
                        .padding(.top, 12)
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Palette.muted)
                .padding(.horizontal, 4)
            }
            .padding(.bottom, 8)
        }
        .onAppear { model.refreshLaunchAtLoginStatus() }
    }

    /// The version, Sparkle's daily check, and a manual check. Installing always
    /// waits for the user to agree in Sparkle's own window.
    private var updatesCard: some View {
        VStack(spacing: 0) {
            HStack {
                Text("版本")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Palette.ink)
                Spacer()
                Text(UpdatePolicy.displayVersion())
                    .font(.system(size: 15))
                    .foregroundColor(Palette.muted)
                Button("检查更新…") { updates.checkForUpdates() }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(!updates.canCheckForUpdates)
                    .padding(.leading, 12)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 56)
            Divider().padding(.leading, 18)
            SwitchRow(title: "每天自动检查更新", isOn: updates.automaticallyChecksForUpdates) {
                updates.setAutomaticallyChecksForUpdates($0)
            }
        }
        .card()
    }

    /// Mic gain in dB behind three plain steps. A value saved by the old slider
    /// shows as its nearest step.
    private var gainRow: some View {
        HStack {
            Text("遥控器麦克风音量")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(Palette.ink)
            Spacer()
            Picker("", selection: Binding(
                get: { Self.gainChoices.min { abs($0.dB - settings.gainDB) < abs($1.dB - settings.gainDB) }!.dB },
                set: { settings.gainDB = $0 }
            )) {
                ForEach(Self.gainChoices, id: \.dB) { Text($0.title).tag($0.dB) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 56)
    }

    private static let gainChoices: [(title: String, dB: Double)] = [("小", 4), ("中", 10), ("大", 16)]

    /// The remote stops listening at 1 minute; this is how long it waits for
    /// the user to press again and keep talking.
    private var graceRow: some View {
        HStack {
            Text("说满 1 分钟，等你再按")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(Palette.ink)
            Spacer()
            Picker("", selection: $settings.voiceContinuationGrace) {
                ForEach(VoiceContinuation.graceChoices, id: \.self) { seconds in
                    Text("\(Int(seconds)) 秒").tag(seconds)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 56)
    }

    private var hotKeyRow: some View {
        Button { recordingHotKey = true } label: {
            HStack {
                Text("切换麦克风快捷键")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Palette.ink)
                Spacer()
                Text(settings.inputToggleHotKey?.displayName ?? "未设置")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(Palette.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(Palette.background))
                    .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $recordingHotKey) {
            ShortcutRecorderView(
                title: "切换麦克风快捷键",
                onCancel: { recordingHotKey = false },
                onClear: {
                    settings.inputToggleHotKey = nil
                    recordingHotKey = false
                },
                onRecord: { chord in
                    settings.inputToggleHotKey = chord
                    recordingHotKey = false
                }
            )
        }
    }
}
