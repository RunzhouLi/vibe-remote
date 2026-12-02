import AppKit
import SwiftUI

/// Every key's gestures at once, around the remote, with a line from each card
/// to its key. A narrow window drops the lines and lists the cards beside a
/// smaller remote.
struct KeysView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    /// The key last picked on the remote or a card; its line and key stay lit.
    @State private var selected: RemoteButton?
    @State private var hovered: RemoteButton?
    @State private var recording: KeyTrigger?
    /// `nil` edits the layer for all apps.
    @State private var layerApp: String?

    /// Cards sit on the side of the remote their key is on.
    private static let leftKeys: [RemoteButton] = [.power, .up, .left, .back, .home, .menu]
    private static let rightKeys: [RemoteButton] = [.microphone, .right, .ok, .down, .volumeUp, .volumeDown, .tv]
    /// Below this width two card columns and the remote no longer fit side by side.
    private static let overviewMinWidth: CGFloat = 1040

    init(model: BridgeAppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                layerPills
                Spacer()
                if let app = layerApp {
                    overrideLegend(app)
                }
            }
            GeometryReader { proxy in
                ScrollView {
                    if proxy.size.width >= Self.overviewMinWidth {
                        overview.frame(minHeight: proxy.size.height)
                    } else {
                        list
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

    private var overview: some View {
        let keys = settings.xiaomiRemoteVariant.mappableButtons
        return HStack(alignment: .center, spacing: 64) {
            cardColumn(Self.leftKeys.filter(keys.contains))
            remote(width: 300)
                .anchorPreference(key: KeyAnchors.self, value: .bounds) { [.photo: $0] }
            cardColumn(Self.rightKeys.filter(keys.contains))
        }
        .padding(.vertical, 8)
        // Over the photo, so each line reaches its key; clicks still go to the hotspots.
        .overlayPreferenceValue(KeyAnchors.self) { anchors in
            GeometryReader { proxy in
                connectors(anchors, in: proxy)
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
    }

    private var list: some View {
        HStack(alignment: .top, spacing: 24) {
            remote(width: 200)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Palette.well))
            cardColumn(settings.xiaomiRemoteVariant.mappableButtons)
        }
    }

    private func remote(width: CGFloat) -> some View {
        RemotePhoto(
            variant: settings.xiaomiRemoteVariant,
            width: width,
            visibleHeight: 0.66,
            highlighted: Set([hovered ?? selected].compactMap { $0 }),
            marked: overriddenKeys,
            onTap: { selected = $0 }
        )
    }

    private func cardColumn(_ buttons: [RemoteButton]) -> some View {
        VStack(spacing: 10) {
            ForEach(buttons) { button in
                card(button)
                    .anchorPreference(key: KeyAnchors.self, value: .bounds) { [.card(button): $0] }
            }
        }
        .frame(maxWidth: 360)
    }

    private func card(_ button: RemoteButton) -> some View {
        let isLit = button == hovered || button == selected
        return VStack(alignment: .leading, spacing: 8) {
            Text(button.displayName)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(Palette.ink)
            HStack(spacing: 6) {
                ForEach(triggers(of: button)) { trigger in
                    cell(trigger)
                }
            }
        }
        .padding(10)
        .card()
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(isLit ? Palette.accent : Color.clear, lineWidth: 2)
        )
        .onHover { hovered = $0 ? button : (hovered == button ? nil : hovered) }
    }

    /// The voice key only holds to talk; keys without a long press get no cell for it.
    private func triggers(of button: RemoteButton) -> [KeyTrigger] {
        guard button != .microphone else { return [.tap(button)] }
        return [.tap(button), .doubleTap(button)] + (button.canHold ? [.hold(button)] : [])
    }

    private func cell(_ trigger: KeyTrigger) -> some View {
        Button {
            selected = trigger.button
            PointerMenu.show(menu(for: trigger))
        } label: {
            VStack(spacing: 3) {
                Text(trigger == .tap(.microphone) ? "按住" : gestureName(trigger))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Palette.muted)
                bindingLabel(trigger)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.well))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(bindingHelp(trigger))
    }

    private func gestureName(_ trigger: KeyTrigger) -> String {
        switch trigger {
        case .tap: return "单击"
        case .doubleTap: return "双击"
        case .hold: return "长按"
        }
    }

    /// A curve from each card's inner edge to its key on the photo; the lit key's is in accent.
    private func connectors(_ anchors: [KeyAnchor: Anchor<CGRect>], in proxy: GeometryProxy) -> some View {
        let photo = anchors[.photo].map { proxy[$0] } ?? .zero
        let variant = settings.xiaomiRemoteVariant
        let lines = anchors.compactMap { id, anchor -> (RemoteButton, CGPoint, CGPoint)? in
            guard case let .card(button) = id else { return nil }
            let card = proxy[anchor]
            let spot = RemotePhoto.frame(of: button, variant: variant)
            let end = CGPoint(
                x: photo.minX + spot.midX * photo.width,
                y: photo.minY + spot.midY * photo.width / RemotePhoto.aspect
            )
            let start = CGPoint(x: card.midX < photo.midX ? card.maxX : card.minX, y: card.midY)
            return (button, start, end)
        }
        let lit = hovered ?? selected
        return ZStack {
            ForEach(lines, id: \.0) { line in
                let isLit = line.0 == lit
                Path { path in
                    let bend = (line.2.x - line.1.x) * 0.55
                    path.move(to: line.1)
                    path.addCurve(
                        to: line.2,
                        control1: CGPoint(x: line.1.x + bend, y: line.1.y),
                        control2: CGPoint(x: line.2.x - bend * 0.4, y: line.2.y)
                    )
                }
                .stroke(isLit ? Palette.accent : Palette.muted.opacity(0.4), lineWidth: isLit ? 2 : 1)
                Circle()
                    .fill(isLit ? Palette.accent : Palette.muted.opacity(0.6))
                    .frame(width: 5, height: 5)
                    .position(line.2)
            }
        }
    }

    /// Keys the shown app layer changes in any gesture; none for all apps.
    private var overriddenKeys: Set<RemoteButton> {
        let overrides = layerApp.flatMap { settings.bindingLayers.appOverrides[$0] } ?? [:]
        return Set(overrides.keys.map(\.button))
    }

    /// In an app layer a gesture the app does not change shows what it
    /// inherits from 所有应用 in grey; one the app changes is in ink after a dot.
    private func bindingLabel(_ trigger: KeyTrigger) -> some View {
        let override = layerApp.flatMap { settings.bindingLayers.appOverrides[$0]?[trigger] }
        let inherited = layerApp != nil && override == nil
        return HStack(spacing: 5) {
            if override != nil {
                OverrideDot()
            }
            Text(bindingHelp(trigger))
                .foregroundColor(inherited || bindingIsOff(trigger) && override == nil ? Palette.muted : Palette.ink)
        }
    }

    private func bindingHelp(_ trigger: KeyTrigger) -> String {
        let binding = layerApp.flatMap { settings.bindingLayers.appOverrides[$0]?[trigger] }
            ?? settings.binding(for: trigger, app: nil)
        return bindingIsOff(trigger) ? "无" : binding?.displayName ?? "无"
    }

    private func bindingIsOff(_ trigger: KeyTrigger) -> Bool {
        let binding = layerApp.flatMap { settings.bindingLayers.appOverrides[$0]?[trigger] }
            ?? settings.binding(for: trigger, app: nil)
        return binding.map { $0.isDisabled && !trigger.isTap } ?? true
    }

    private func overrideLegend(_ app: String) -> some View {
        HStack(spacing: 8) {
            OverrideDot()
            Text("只在 \(AppIdentity(bundleID: app).name) 里这样用")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Palette.muted)
        }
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

private enum KeyAnchor: Hashable {
    case photo
    case card(RemoteButton)
}

/// Where the photo and each card are, so the connectors can be drawn between them.
private struct KeyAnchors: PreferenceKey {
    static var defaultValue: [KeyAnchor: Anchor<CGRect>] = [:]

    static func reduce(value: inout [KeyAnchor: Anchor<CGRect>], nextValue: () -> [KeyAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct OverrideDot: View {
    var body: some View {
        Circle()
            .fill(Palette.accent)
            .frame(width: 7, height: 7)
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
