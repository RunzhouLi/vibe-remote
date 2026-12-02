import AppKit
import SwiftUI

/// The clickable remote, the layer pills and the selected key's gestures.
struct KeysView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    @State private var selected: RemoteButton = .ok
    @State private var recording: KeyTrigger?
    /// `nil` edits the layer for all apps.
    @State private var layerApp: String?

    init(model: BridgeAppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 24) {
                VStack(spacing: 14) {
                    RemotePhoto(
                        variant: settings.xiaomiRemoteVariant,
                        width: 230,
                        visibleHeight: 0.64,
                        highlighted: [selected],
                        marked: overriddenKeys,
                        onTap: { selected = $0 }
                    )
                    Label("点一个键", systemImage: "hand.point.up.left.fill")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(Palette.muted)
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Palette.well))
                VStack(alignment: .leading, spacing: 18) {
                    layerPills
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            section(selected.displayName) { keyRows }
                            if let app = layerApp {
                                overrideLegend(app)
                            }
                        }
                    }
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
        .sheet(item: $recording) { trigger in
            ShortcutRecorderView(
                title: trigger.displayName,
                onCancel: { recording = nil },
                onClear: {
                    clear(trigger)
                    recording = nil
                },
                onRecord: { chord in
                    model.setBinding(.shortcut(chord), for: trigger, app: layerApp)
                    recording = nil
                }
            )
        }
    }

    /// Keys the shown app layer changes in any gesture; none for all apps.
    private var overriddenKeys: Set<RemoteButton> {
        let overrides = layerApp.flatMap { settings.bindingLayers.appOverrides[$0] } ?? [:]
        return Set(overrides.keys.map(\.button))
    }

    private func section<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundColor(Palette.ink)
                .padding(.leading, 4)
            VStack(spacing: 0) { rows() }
                .card()
        }
    }

    @ViewBuilder
    private var keyRows: some View {
        if selected == .microphone {
            triggerRow(.tap(.microphone)) { Text("按住") }
        } else {
            triggerRow(.tap(selected)) { Text("单击") }
            Divider().padding(.leading, 18)
            if selected.canHold {
                triggerRow(.hold(selected)) { Text("长按") }
                Divider().padding(.leading, 18)
            }
            triggerRow(.doubleTap(selected)) { Text("双击") }
        }
    }

    /// A full-width row that opens the action menu for `trigger`.
    private func triggerRow<Title: View>(_ trigger: KeyTrigger, @ViewBuilder title: () -> Title) -> some View {
        Button { PointerMenu.show(menu(for: trigger)) } label: {
            HStack(spacing: 12) {
                title()
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(Palette.ink)
                Spacer(minLength: 8)
                bindingLabel(trigger)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Palette.muted)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// In an app layer a gesture the app does not change shows what it
    /// inherits from 所有应用 in grey; one the app changes is in ink after a dot.
    private func bindingLabel(_ trigger: KeyTrigger) -> some View {
        let override = layerApp.flatMap { settings.bindingLayers.appOverrides[$0]?[trigger] }
        let inherited = layerApp != nil && override == nil
        let binding = override ?? settings.binding(for: trigger, app: nil)
        let isOff = binding.map { $0.isDisabled && !trigger.isTap } ?? true
        return HStack(spacing: 8) {
            if override != nil {
                OverrideDot()
            }
            Text(isOff ? "无" : binding?.displayName ?? "无")
                .foregroundColor(inherited || (isOff && override == nil) ? Palette.muted : Palette.ink)
        }
    }

    private func overrideLegend(_ app: String) -> some View {
        HStack(spacing: 8) {
            OverrideDot()
            Text("只在 \(AppIdentity(bundleID: app).name) 里这样用")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Palette.muted)
        }
        .padding(.leading, 6)
    }

    /// The same choices for every trigger: the presets, recording a shortcut,
    /// and in an app layer, following the global binding again.
    private func menu(for trigger: KeyTrigger) -> [[PointerMenu.Item]] {
        let current = settings.binding(for: trigger, app: layerApp)
        let item = { (title: String, binding: ButtonBinding) in
            PointerMenu.Item(title: title, isOn: current == binding) {
                model.setBinding(binding, for: trigger, app: layerApp)
            }
        }
        let actions = trigger == .tap(.microphone)
            ? [item(ButtonBinding.hardwareFn.displayName, .hardwareFn), item("禁用", .preset(.disabled))]
            : [PointerMenu.Item(title: trigger.isTap ? "禁用" : "无", isOn: current?.isDisabled ?? true) { clear(trigger) }] +
            ButtonAction.allCases.filter { $0 != .disabled && !$0.isClaude }.map { item($0.displayName, .preset($0)) }
        let claude = ButtonAction.allCases.filter(\.isClaude).map { item("Claude：\($0.displayName)", .preset($0)) }
        let sections = [actions, claude, [PointerMenu.Item(title: "录制快捷键…") { recording = trigger }]]
        guard let app = layerApp else { return sections }
        return sections + [[
            PointerMenu.Item(title: "和所有应用一样", isOn: settings.bindingLayers.appOverrides[app]?[trigger] == nil) {
                model.clearBinding(for: trigger, app: app)
            },
        ]]
    }

    /// Switches `trigger` off. A gesture in the global layer is removed; in an app
    /// layer it is disabled so the global one stops there too.
    private func clear(_ trigger: KeyTrigger) {
        guard trigger.isTap || layerApp != nil else {
            model.clearBinding(for: trigger, app: nil)
            return
        }
        model.setBinding(.preset(.disabled), for: trigger, app: layerApp)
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
                    Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Pill().fill(Palette.card))
            .overlay(Pill().strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
            .help("给一个应用单独设置按键")
        }
    }

    private func pill(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .fixedSize()
                .foregroundColor(isOn ? Palette.onColor : Palette.ink)
                .padding(.horizontal, 18)
                .frame(height: 38)
                .background(Pill().fill(isOn ? Palette.accent : Palette.card))
                .overlay(Pill().strokeBorder(isOn ? Color.clear : Palette.line, lineWidth: 1.5))
                .contentShape(Pill())
        }
        .buttonStyle(.plain)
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

private struct OverrideDot: View {
    var body: some View {
        Circle()
            .fill(Palette.accent)
            .frame(width: 8, height: 8)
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

extension KeyTrigger: Identifiable {
    var id: String { storageKey }

    var isTap: Bool {
        guard case .tap = self else { return false }
        return true
    }
}
