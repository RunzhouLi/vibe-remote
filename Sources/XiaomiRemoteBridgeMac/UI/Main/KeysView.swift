import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Every key's gestures at once, around the remote; the card under the pointer
/// is linked to its key by a line. A narrow window drops the line and lists the
/// cards beside a smaller remote.
struct KeysView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    /// A key picked on the photo, or whose action menu is open. It stays lit only
    /// that long: until the menu closes or the pointer moves onto a card.
    @State private var selected: RemoteButton?
    @State private var hovered: RemoteButton?
    @State private var recording: KeyTrigger?
    /// The gesture being dragged onto another, and the one it would land on.
    @State private var dragging: KeyTrigger?
    @State private var dropTarget: KeyTrigger?
    /// The gesture a voice shortcut is being written for, and the recipe being reworked.
    @State private var composing: Composing?
    /// The hold whose wheel is being edited.
    @State private var wheelEditing: KeyTrigger?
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
            // A second sheet on the same view as the recorder's would never show on macOS 11.
            .sheet(item: $composing) { composing in
                ShortcutComposerView(
                    app: composing.app,
                    gesture: composing.trigger.displayName,
                    voiceKey: composing.trigger == .tap(.microphone),
                    editing: composing.editing,
                    settings: settings,
                    onSave: { model.setBinding(.recipe($0), for: composing.trigger, app: composing.app) },
                    onClose: { self.composing = nil }
                )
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
            .sheet(item: $wheelEditing) { trigger in
                WheelEditorView(model: model, settings: settings, trigger: trigger, app: layerApp) {
                    wheelEditing = nil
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
        .onHover { isIn in
            hovered = isIn ? button : (hovered == button ? nil : hovered)
            if isIn { selected = nil }
        }
    }

    /// The voice key only holds to talk; keys without a long press get no cell for it.
    private func triggers(of button: RemoteButton) -> [KeyTrigger] {
        guard button != .microphone else { return [.tap(button)] }
        return [.tap(button), .doubleTap(button)] + (button.canHold ? [.hold(button)] : [])
    }

    private func cell(_ trigger: KeyTrigger) -> some View {
        Button {
            if case .wheel? = shownBinding(trigger) {
                wheelEditing = trigger
                return
            }
            selected = trigger.button
            // Blocks until the menu closes.
            PointerMenu.show(menu(for: trigger))
            selected = nil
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
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(dropTarget == trigger ? Palette.accent : Color.clear, lineWidth: 2)
        )
        .modifier(Movable(trigger: trigger, isOn: trigger != .tap(.microphone), dragging: $dragging, dropTarget: $dropTarget) {
            swapBindings(trigger, $0)
        })
    }

    /// Dropping one gesture on another trades what they do; onto an empty one it
    /// moves. In an app layer a gesture handed what 所有应用 already gives it
    /// follows 所有应用 again rather than keeping a copy.
    private func swapBindings(_ target: KeyTrigger, _ source: KeyTrigger) {
        let moved = shownBinding(source)
        let displaced = shownBinding(target)
        let fits = { (binding: ButtonBinding?, trigger: KeyTrigger) in
            guard case .wheel? = binding else { return true }
            return trigger.canBeWheel
        }
        guard fits(moved, target), fits(displaced, source) else { return }
        [(target, moved), (source, displaced)].forEach { trigger, binding in
            let global = settings.binding(for: trigger, app: nil)
            if let app = layerApp, binding == (global?.isDisabled == true ? nil : global) {
                model.clearBinding(for: trigger, app: app)
                return
            }
            guard let binding else {
                clear(trigger)
                return
            }
            model.setBinding(binding, for: trigger, app: layerApp)
        }
    }

    private func gestureName(_ trigger: KeyTrigger) -> String {
        switch trigger {
        case .tap: return "单击"
        case .doubleTap: return "双击"
        case .hold: return "长按"
        }
    }

    /// A curve from the card under the pointer to its key on the photo. Only that
    /// one is drawn: thirteen at once read as a tangle.
    @ViewBuilder
    private func connectors(_ anchors: [KeyAnchor: Anchor<CGRect>], in proxy: GeometryProxy) -> some View {
        if let button = hovered, let card = anchors[.card(button)].map({ proxy[$0] }),
           let photo = anchors[.photo].map({ proxy[$0] }) {
            let spot = RemotePhoto.frame(of: button, variant: settings.xiaomiRemoteVariant)
            let end = CGPoint(
                x: photo.minX + spot.midX * photo.width,
                y: photo.minY + spot.midY * photo.width / RemotePhoto.aspect
            )
            let start = CGPoint(x: card.midX < photo.midX ? card.maxX : card.minX, y: card.midY)
            let bend = (end.x - start.x) * 0.55
            ZStack {
                Path { path in
                    path.move(to: start)
                    path.addCurve(
                        to: end,
                        control1: CGPoint(x: start.x + bend, y: start.y),
                        control2: CGPoint(x: end.x - bend * 0.4, y: end.y)
                    )
                }
                .stroke(Palette.accent, lineWidth: 2)
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 6, height: 6)
                    .position(end)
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
    /// A gesture that does nothing is a faint dash, so the bound ones stand out.
    private func bindingLabel(_ trigger: KeyTrigger) -> some View {
        let override = layerApp.flatMap { settings.bindingLayers.appOverrides[$0]?[trigger] }
        let inherited = layerApp != nil && override == nil
        let shown = shownBinding(trigger)
        return HStack(spacing: 5) {
            if override != nil {
                OverrideDot()
            }
            if case let .wheel(wheel)? = shown {
                Image(systemName: "dpad")
                Text("\(wheel.slots.count)")
            } else {
                Text(shown?.displayName ?? "—")
            }
        }
        .foregroundColor(shown == nil ? Palette.muted.opacity(0.5) : inherited ? Palette.muted : Palette.ink)
    }

    private func bindingHelp(_ trigger: KeyTrigger) -> String {
        shownBinding(trigger)?.displayName ?? "无动作"
    }

    /// What `trigger` does in the shown layer; `nil` when it does nothing, whether
    /// it was never bound or was switched off.
    private func shownBinding(_ trigger: KeyTrigger) -> ButtonBinding? {
        let binding = layerApp.flatMap { settings.bindingLayers.appOverrides[$0]?[trigger] }
            ?? settings.binding(for: trigger, app: nil)
        return binding?.isDisabled == true ? nil : binding
    }

    private func overrideLegend(_ app: String) -> some View {
        HStack(spacing: 8) {
            OverrideDot()
            Text("只在 \(AppIdentity(bundleID: app).name) 里这样用")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Palette.muted)
        }
    }

    /// The same choices for every trigger, plus turning a hold into a wheel
    /// and, in an app layer, following the global binding again.
    private func menu(for trigger: KeyTrigger) -> [[PointerMenu.Item]] {
        let current = settings.binding(for: trigger, app: layerApp)
        let set = { (binding: ButtonBinding) in model.setBinding(binding, for: trigger, app: layerApp) }
        let leading = trigger == .tap(.microphone)
            ? [ButtonBinding.hardwareFn, .preset(.disabled)].map { binding in
                PointerMenu.Item(title: binding.isDisabled ? "无动作" : binding.displayName, isOn: current == binding) { set(binding) }
            }
            : [PointerMenu.Item(title: "无动作", isOn: current?.isDisabled ?? true) { clear(trigger) }]
        let sections = BindingMenu.sections(
            leading: leading,
            presets: trigger != .tap(.microphone),
            current: current,
            app: layerApp,
            settings: settings,
            set: set,
            record: { recording = trigger },
            compose: { editing in composing = layerApp.map { Composing(trigger: trigger, app: $0, editing: editing) } }
        )
        let wheel = trigger.canBeWheel ? [[PointerMenu.Item(title: "设为轮盘…") { makeWheel(trigger) }]] : []
        guard let app = layerApp else { return sections + wheel }
        return sections + wheel + [[
            PointerMenu.Item(title: "和所有应用一样", isOn: settings.bindingLayers.appOverrides[app]?[trigger] == nil) {
                model.clearBinding(for: trigger, app: app)
            },
        ]]
    }

    /// What the hold did moves to the wheel's center, so nothing is lost.
    private func makeWheel(_ trigger: KeyTrigger) {
        let center = shownBinding(trigger).map { [WheelSlot.center: WheelEntry(binding: $0)] } ?? [:]
        model.setBinding(.wheel(Wheel(slots: center)), for: trigger, app: layerApp)
        wheelEditing = trigger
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

/// Lets a gesture cell be dragged onto another; the voice key's hold-to-talk
/// cell takes no part, since nothing else can do its job.
private struct Movable: ViewModifier {
    let trigger: KeyTrigger
    let isOn: Bool
    @Binding var dragging: KeyTrigger?
    @Binding var dropTarget: KeyTrigger?
    let onDrop: (KeyTrigger) -> Void

    func body(content: Content) -> some View {
        guard isOn else { return AnyView(content) }
        return AnyView(
            content
                .onDrag {
                    dragging = trigger
                    return NSItemProvider(object: trigger.storageKey as NSString)
                }
                .onDrop(of: [UTType.plainText], delegate: Delegate(modifier: self))
        )
    }

    private struct Delegate: DropDelegate {
        let modifier: Movable

        func validateDrop(info: DropInfo) -> Bool {
            modifier.dragging.map { $0 != modifier.trigger } ?? false
        }

        func dropEntered(info: DropInfo) {
            guard validateDrop(info: info) else { return }
            modifier.dropTarget = modifier.trigger
        }

        func dropExited(info: DropInfo) {
            if modifier.dropTarget == modifier.trigger { modifier.dropTarget = nil }
        }

        func performDrop(info: DropInfo) -> Bool {
            defer {
                modifier.dragging = nil
                modifier.dropTarget = nil
            }
            guard let source = modifier.dragging, source != modifier.trigger else { return false }
            modifier.onDrop(source)
            return true
        }
    }
}

/// The choices a binding cell offers, for a key's gesture or a wheel's slot:
/// `leading`, the presets, the shipped recipes, recording a shortcut, and in an
/// app layer its voice shortcuts. `allows` drops what the target cannot hold.
enum BindingMenu {
    static func sections(
        leading: [PointerMenu.Item],
        presets: Bool,
        current: ButtonBinding?,
        app: String?,
        settings: AppSettings,
        allows: (ButtonBinding) -> Bool = { _ in true },
        set: @escaping (ButtonBinding) -> Void,
        record: @escaping () -> Void,
        compose: @escaping (Recipe?) -> Void
    ) -> [[PointerMenu.Item]] {
        let item = { (title: String, binding: ButtonBinding) in
            PointerMenu.Item(title: title, isOn: current == binding) { set(binding) }
        }
        let actions = leading + (presets ? ButtonAction.allCases.filter { $0 != .disabled }.map { item($0.displayName, .preset($0)) } : [])
        let shipped = BuiltinRecipes.all.filter { allows(.builtinRecipe($0.id)) }.map { entry in
            item("\(AppIdentity(bundleID: entry.recipe.app).name)：\(entry.recipe.name)", .builtinRecipe(entry.id))
        }
        let sections = [actions, shipped, [PointerMenu.Item(title: "录制快捷键…", run: record)]]
        guard let app else { return sections }
        return sections + [voiceShortcuts(app: app, current: current, settings: settings, allows: allows, item: item, compose: compose)]
    }

    /// Voice shortcuts work inside one app, so only an app layer offers them:
    /// writing a new one, reusing one this app already has, or reworking the current one.
    private static func voiceShortcuts(
        app: String,
        current: ButtonBinding?,
        settings: AppSettings,
        allows: (ButtonBinding) -> Bool,
        item: (String, ButtonBinding) -> PointerMenu.Item,
        compose: @escaping (Recipe?) -> Void
    ) -> [PointerMenu.Item] {
        // Recipes saved in this app's wheels count too.
        let saved = (settings.bindingLayers.appOverrides[app] ?? [:]).values.flatMap { binding -> [ButtonBinding] in
            guard case let .wheel(wheel) = binding else { return [binding] }
            return wheel.slots.values.map(\.binding)
        }
        .compactMap { binding -> Recipe? in
            guard case let .recipe(recipe) = binding, allows(binding) else { return nil }
            return recipe
        }
        let unique = saved.reduce(into: [Recipe]()) { list, recipe in
            if !list.contains(where: { $0.id == recipe.id }) { list.append(recipe) }
        }
        // A shipped recipe is read-only: reworking it starts the user's own copy.
        let rework: [PointerMenu.Item] = {
            guard let recipe = current?.recipe, recipe.app == app else { return [] }
            let title = current?.isShipped == true ? "复制「\(recipe.name)」为我的捷径…" : "重新调试「\(recipe.name)」…"
            return [PointerMenu.Item(title: title) { compose(recipe) }]
        }()
        return [PointerMenu.Item(title: "用一句话生成捷径…") { compose(nil) }]
            + rework
            + unique.sorted { $0.name < $1.name }.map { item("捷径：\($0.name)", .recipe($0)) }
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

private struct Composing: Identifiable {
    let trigger: KeyTrigger
    let app: String
    let editing: Recipe?

    var id: String { trigger.storageKey }
}

private struct OverrideDot: View {
    var body: some View {
        Circle()
            .fill(Palette.accent)
            .frame(width: 7, height: 7)
    }
}

struct AppIdentity: Identifiable {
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
