import AppKit
import SwiftUI

/// The clickable remote, the layer pills, the selected key's gestures and the
/// chords.
struct KeysView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    @State private var selected: RemoteButton = .ok
    @State private var recording: KeyTrigger?
    /// `nil` edits the layer for all apps.
    @State private var layerApp: String?
    /// The keys tapped so far while adding a chord; `nil` when not adding one.
    @State private var newChord: [RemoteButton]?
    @State private var chordRefusal: String?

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
                    highlighted: Set(newChord ?? [selected]),
                    dimmed: layerApp == nil ? [] : Set(settings.xiaomiRemoteVariant.mappableButtons).subtracting(overriddenKeys),
                    ringed: overriddenKeys,
                    onTap: tapKey
                )
                VStack(alignment: .leading, spacing: 14) {
                    layerPills
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            section(selected.displayName) { keyRows }
                            section("组合键") { chordRows }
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
        return Set(overrides.keys.flatMap { trigger -> [RemoteButton] in
            switch trigger {
            case let .tap(button), let .hold(button), let .doubleTap(button): return [button]
            case let .chord(pair): return [pair.first, pair.second]
            }
        })
    }

    /// Chords in the global layer or this app's overrides, on keys this remote has.
    private var chords: [ButtonPair] {
        let layers = [settings.bindingLayers.global] + [layerApp.flatMap { settings.bindingLayers.appOverrides[$0] } ?? [:]]
        let keys = settings.xiaomiRemoteVariant.mappableButtons
        let order = { (pair: ButtonPair) in [keys.firstIndex(of: pair.first)!, keys.firstIndex(of: pair.second)!] }
        return Set(layers.flatMap(\.keys).compactMap { trigger -> ButtonPair? in
            guard case let .chord(pair) = trigger, keys.contains(pair.first), keys.contains(pair.second) else { return nil }
            return pair
        })
        .sorted { order($0).lexicographicallyPrecedes(order($1)) }
    }

    private func section<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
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
            triggerRow(.hold(selected)) { Text("长按") }
            Divider().padding(.leading, 18)
            triggerRow(.doubleTap(selected)) { Text("双击") }
        }
    }

    @ViewBuilder
    private var chordRows: some View {
        ForEach(chords, id: \.self) { pair in
            triggerRow(.chord(pair)) {
                HStack(spacing: 6) {
                    keyGlyph(pair.first.shortLabel)
                    Text("+").foregroundColor(Palette.muted)
                    keyGlyph(pair.second.shortLabel)
                }
            }
            Divider().padding(.leading, 18)
        }
        if let picked = newChord {
            HStack(spacing: 6) {
                keyGlyph(picked.first?.shortLabel)
                Text("+").foregroundColor(Palette.muted)
                keyGlyph(picked.dropFirst().first?.shortLabel)
                if let chordRefusal {
                    Text(chordRefusal)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Palette.broken)
                        .padding(.leading, 6)
                }
                Spacer()
                Button("取消") {
                    newChord = nil
                    chordRefusal = nil
                }
                .buttonStyle(QuietButtonStyle())
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 56)
        } else {
            Button { newChord = [] } label: {
                Text("＋ 组合键")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Palette.accent)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .padding(.horizontal, 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// A full-width row that opens the action menu for `trigger`.
    private func triggerRow<Title: View>(_ trigger: KeyTrigger, @ViewBuilder title: () -> Title) -> some View {
        Button { PointerMenu.show(menu(for: trigger)) } label: {
            HStack(spacing: 12) {
                title()
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Palette.ink)
                Spacer(minLength: 8)
                bindingLabel(trigger)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Palette.muted)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func keyGlyph(_ label: String?) -> some View {
        Text(label ?? " ")
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(Palette.ink)
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: 30)
            .background(Capsule().fill(label == nil ? Palette.card : Palette.background))
            .overlay(
                Capsule().strokeBorder(
                    label == nil ? Palette.accent : Palette.line,
                    style: StrokeStyle(lineWidth: 1.5, dash: label == nil ? [4, 3] : [])
                )
            )
    }

    private func bindingLabel(_ trigger: KeyTrigger) -> Text {
        if let app = layerApp, settings.bindingLayers.appOverrides[app]?[trigger] == nil {
            return Text("跟随全局").foregroundColor(Palette.muted)
        }
        guard let binding = settings.binding(for: trigger, app: layerApp),
              !(binding.isDisabled && !trigger.isTap)
        else { return Text("无").foregroundColor(Palette.muted) }
        return Text(binding.displayName).foregroundColor(Palette.ink)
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
            ButtonAction.allCases.filter { $0 != .disabled }.map { item($0.displayName, .preset($0)) }
        let sections = [actions, [PointerMenu.Item(title: "录制快捷键…") { recording = trigger }]]
        guard let app = layerApp else { return sections }
        return sections + [[
            PointerMenu.Item(title: "跟随全局", isOn: settings.bindingLayers.appOverrides[app]?[trigger] == nil) {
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

    private func tapKey(_ button: RemoteButton) {
        guard let picked = newChord else {
            selected = button
            return
        }
        guard let first = picked.first else {
            guard button != .microphone else { return refuseChord("语音键不能组合") }
            newChord = [button]
            chordRefusal = nil
            return
        }
        guard first != button else {
            newChord = []
            return
        }
        guard let pair = ButtonPair(first, button) else {
            return refuseChord(Set([first, button]) == ButtonPair.pairingCombo ? "主页 + 菜单 是配对键" : "语音键不能组合")
        }
        newChord = [first, button]
        chordRefusal = nil
        let existed = settings.binding(for: .chord(pair), app: layerApp) != nil
        PointerMenu.show(menu(for: .chord(pair)))
        newChord = nil
        if !existed, settings.binding(for: .chord(pair), app: layerApp) != nil {
            model.play(.success)
        }
    }

    private func refuseChord(_ reason: String) {
        chordRefusal = reason
        model.play(.error)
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

extension KeyTrigger: Identifiable {
    var id: String { storageKey }

    var isTap: Bool {
        guard case .tap = self else { return false }
        return true
    }
}
