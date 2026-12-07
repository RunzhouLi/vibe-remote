import SwiftUI

/// A hold's wheel laid out like the remote's arrows. Each slot offers what a
/// key's cell does, minus what a slot cannot hold, plus a short name.
/// Recording and composing take over the sheet, so no sheet opens on a sheet.
struct WheelEditorView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    let trigger: KeyTrigger
    /// `nil` edits the layer for all apps.
    let app: String?
    let onClose: () -> Void
    @State private var mode = Mode.cross

    private enum Mode {
        case cross
        case recording(WheelSlot)
        case composing(WheelSlot, app: String, editing: Recipe?)
    }

    var body: some View {
        switch mode {
        case .cross:
            cross
        case let .recording(slot):
            ShortcutRecorderView(
                title: slotTitle(slot),
                onCancel: { mode = .cross },
                onClear: {
                    set(slot, nil)
                    mode = .cross
                },
                onRecord: {
                    set(slot, .shortcut($0))
                    mode = .cross
                }
            )
        case let .composing(slot, app, editing):
            ShortcutComposerView(
                app: app,
                gesture: slotTitle(slot),
                voiceKey: false,
                editing: editing,
                settings: settings,
                onSave: { set(slot, .recipe($0)) },
                onClose: { mode = .cross }
            )
        }
    }

    private var cross: some View {
        VStack(spacing: 20) {
            HStack {
                Text(trigger.displayName)
                    .font(.title3.weight(.semibold))
                Spacer()
                if app == ButtonBindingLayers.claudeDesktopBundleID {
                    Button("套用 Claude 轮盘") {
                        model.setBinding(.wheel(ButtonBindingLayers.claudeWheel), for: trigger, app: app)
                    }
                    .buttonStyle(QuietButtonStyle())
                }
            }
            VStack(spacing: 10) {
                cell(.up)
                HStack(spacing: 10) {
                    cell(.left)
                    cell(.center)
                    cell(.right)
                }
                cell(.down)
            }
            HStack {
                // Back to a plain hold doing what the center did.
                HoldButton(title: "不用轮盘") {
                    let center = wheel.slots[.center]?.binding
                    model.setBinding(center ?? .preset(.disabled), for: trigger, app: app)
                    onClose()
                }
                Spacer()
                Button("完成", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Palette.background)
    }

    private var wheel: Wheel {
        guard case let .wheel(wheel)? = settings.binding(for: trigger, app: app) else { return Wheel() }
        return wheel
    }

    private func cell(_ slot: WheelSlot) -> some View {
        let entry = wheel.slots[slot]
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 6) {
            Button {
                PointerMenu.show(menu(for: slot, current: entry?.binding))
            } label: {
                Text(entry?.binding.displayName ?? "—")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(entry == nil ? Palette.muted.opacity(0.5) : Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
                    .frame(width: 140, height: 48)
                    .background(shape.fill(Palette.well))
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .help(entry?.binding.displayName ?? "无动作")
            TextField(entry?.binding.displayName ?? "", text: label(of: slot))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .frame(width: 140)
                .disabled(entry == nil)
        }
    }

    private func menu(for slot: WheelSlot, current: ButtonBinding?) -> [[PointerMenu.Item]] {
        BindingMenu.sections(
            leading: [PointerMenu.Item(title: "无动作", isOn: current == nil) { set(slot, nil) }],
            presets: true,
            current: current,
            app: app,
            settings: settings,
            allows: Wheel.allows,
            set: { set(slot, $0) },
            record: { mode = .recording(slot) },
            compose: { editing in
                guard let app else { return }
                mode = .composing(slot, app: app, editing: editing)
            }
        )
    }

    /// A new binding starts without a short name: the old one described the old action.
    private func set(_ slot: WheelSlot, _ binding: ButtonBinding?) {
        var slots = wheel.slots
        slots[slot] = binding.map { WheelEntry(binding: $0) }
        model.setBinding(.wheel(Wheel(slots: slots)), for: trigger, app: app)
    }

    private func label(of slot: WheelSlot) -> Binding<String> {
        Binding(
            get: { wheel.slots[slot]?.label ?? "" },
            set: { text in
                guard let entry = wheel.slots[slot] else { return }
                var slots = wheel.slots
                slots[slot] = WheelEntry(binding: entry.binding, label: text)
                model.setBinding(.wheel(Wheel(slots: slots)), for: trigger, app: app)
            }
        )
    }

    private func slotTitle(_ slot: WheelSlot) -> String {
        let names: [WheelSlot: String] = [.up: "上", .down: "下", .left: "左", .right: "右", .center: "确定"]
        return "\(trigger.displayName) · \(names[slot] ?? "")"
    }
}
