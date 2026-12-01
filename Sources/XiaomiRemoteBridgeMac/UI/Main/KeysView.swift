import AppKit
import SwiftUI

/// The clickable remote, the layer pills and one row per key.
struct KeysView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    @State private var selected: RemoteButton = .microphone
    @State private var recording: RemoteButton?
    /// `nil` edits the layer for all apps.
    @State private var layerApp: String?

    init(model: BridgeAppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        VStack(spacing: 16) {
            if !settings.customMappingEnabled {
                SwitchRow(title: "使用这些按键", isOn: false) { model.setCustomMappingEnabled($0) }
                    .card()
            }
            HStack(alignment: .top, spacing: 24) {
                RemotePhoto(
                    variant: settings.xiaomiRemoteVariant,
                    width: 210,
                    visibleHeight: 0.64,
                    highlighted: [selected],
                    badged: overriddenKeys,
                    onTap: { selected = $0 }
                )
                VStack(alignment: .leading, spacing: 14) {
                    layerPills
                    keyList
                    HStack {
                        Spacer()
                        if let app = layerApp {
                            HoldButton(title: "移除这个应用") {
                                layerApp = nil
                                model.removeAppLayer(app)
                                model.play(.success)
                            }
                        }
                        HoldButton(title: "恢复默认") {
                            model.resetBindings(app: layerApp)
                            model.play(.success)
                        }
                    }
                }
            }
        }
        .sheet(item: $recording) { button in
            ShortcutRecorderView(
                title: button.displayName,
                onCancel: { recording = nil },
                onClear: {
                    setBinding(.preset(.disabled), for: button)
                    recording = nil
                },
                onRecord: { chord in
                    setBinding(.shortcut(chord), for: button)
                    recording = nil
                }
            )
        }
    }

    /// In an app layer: the keys it changes. For all apps: keys that some app
    /// layer changes.
    private var overriddenKeys: Set<RemoteButton> {
        guard let layerApp else {
            return Set(settings.bindingLayers.appOverrides.values.flatMap(\.keys).compactMap(\.tapButton))
        }
        return Set(settings.bindingLayers.appOverrides[layerApp]?.keys.compactMap(\.tapButton) ?? [])
    }

    private var layerPills: some View {
        HStack(spacing: 8) {
            pill("所有应用", isOn: layerApp == nil) { layerApp = nil }
            ForEach(
                settings.bindingLayers.appOverrides.keys.map(AppIdentity.init).sorted { $0.name < $1.name }
            ) { app in
                pill(app.name, isOn: layerApp == app.id) { layerApp = app.id }
            }
            Menu {
                ForEach(addableApps) { app in
                    Button {
                        settings.addAppLayer(app.id)
                        layerApp = app.id
                    } label: { app.label }
                }
            } label: {
                Text("＋")
                    .font(.system(size: 16, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().strokeBorder(Palette.line, lineWidth: 1.5))
        }
    }

    private func pill(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(isOn ? .white : Palette.ink)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Capsule().fill(isOn ? Palette.accent : Palette.card))
                .overlay(Capsule().strokeBorder(isOn ? Color.clear : Palette.line, lineWidth: 1.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var keyList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(settings.xiaomiRemoteVariant.mappableButtons) { button in
                        keyRow(button)
                            .id(button.id)
                        if button != settings.xiaomiRemoteVariant.mappableButtons.last {
                            Divider().padding(.leading, 16)
                        }
                    }
                }
                .card()
            }
            .onChange(of: selected) { button in
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(button.id, anchor: .center)
                }
            }
        }
    }

    private func keyRow(_ button: RemoteButton) -> some View {
        HStack(spacing: 12) {
            Text(button.displayName)
                .font(.system(size: 15, weight: selected == button ? .bold : .medium))
                .foregroundColor(Palette.ink)
            if overriddenKeys.contains(button) {
                Circle().fill(Palette.attention).frame(width: 8, height: 8)
            }
            Spacer(minLength: 8)
            Menu {
                if button == .microphone {
                    Button(ButtonBinding.hardwareFn.displayName) { setBinding(.hardwareFn, for: button) }
                    Button("禁用") { setBinding(.preset(.disabled), for: button) }
                } else {
                    ForEach(ButtonAction.allCases) { action in
                        Button(action.displayName) { setBinding(.preset(action), for: button) }
                    }
                }
                Divider()
                Button("录制快捷键…") { recording = button }
                if let app = layerApp {
                    Button("跟随所有应用") { model.clearBinding(for: .tap(button), app: app) }
                }
            } label: {
                bindingLabel(button)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .background(selected == button ? Palette.accent.opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { selected = button }
    }

    private func bindingLabel(_ button: RemoteButton) -> Text {
        guard let app = layerApp else {
            return Text((settings.binding(for: .tap(button), app: nil) ?? .preset(.disabled)).displayName)
        }
        guard let override = settings.bindingLayers.appOverrides[app]?[.tap(button)] else {
            return Text("跟随所有应用").foregroundColor(Palette.muted)
        }
        return Text(override.displayName)
    }

    private func setBinding(_ binding: ButtonBinding, for button: RemoteButton) {
        model.setBinding(binding, for: .tap(button), app: layerApp)
        selected = button
    }

    private var addableApps: [AppIdentity] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .filter { $0 != Bundle.main.bundleIdentifier && settings.bindingLayers.appOverrides[$0] == nil }
            .map(AppIdentity.init)
            .sorted { $0.name < $1.name }
    }
}

private struct AppIdentity: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?

    init(bundleID: String) {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        id = bundleID
        name = url?.deletingPathExtension().lastPathComponent ?? bundleID
        icon = url.map { url in
            let image = NSWorkspace.shared.icon(forFile: url.path)
            image.size = NSSize(width: 16, height: 16)
            return image
        }
    }

    var label: some View {
        Label {
            Text(name)
        } icon: {
            if let icon { Image(nsImage: icon) }
        }
    }
}

private extension KeyTrigger {
    var tapButton: RemoteButton? {
        guard case let .tap(button) = self else { return nil }
        return button
    }
}
