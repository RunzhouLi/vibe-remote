import AppKit
import SwiftUI

/// The open hold wheel on screen, shaped like the remote's arrows. Like
/// `TransientHUD` it never takes focus, so keys keep going to the app in front.
final class WheelOverlay {
    private let panel = NSPanel(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
    )
    private let host = NSHostingView(rootView: WheelCross(wheel: Wheel(), picked: nil, hint: false))
    private var hideWork: DispatchWorkItem?

    init() {
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 24
        background.layer?.masksToBounds = true
        background.addSubview(host)
        panel.contentView = background
    }

    func show(_ wheel: Wheel, hint: Bool) {
        guard let screen = NSScreen.main else { return }
        hideWork?.cancel()
        host.rootView = WheelCross(wheel: wheel, picked: nil, hint: hint)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let frame = screen.visibleFrame
        panel.setFrame(
            NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height),
            display: true
        )
        panel.orderFrontRegardless()
    }

    /// Lights the picked slot for a moment when the wheel is on screen. The
    /// binding has already run; this is only so the eye can follow.
    func pick(_ slot: WheelSlot) {
        guard panel.isVisible else { return }
        let shown = host.rootView
        host.rootView = WheelCross(wheel: shown.wheel, picked: slot, hint: shown.hint)
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        panel.orderOut(nil)
    }
}

/// Five slots in a cross. An empty slot keeps its place so positions stay
/// where the thumb expects them.
private struct WheelCross: View {
    let wheel: Wheel
    let picked: WheelSlot?
    let hint: Bool

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                cell(.up)
                HStack(spacing: 8) {
                    cell(.left)
                    cell(.center)
                    cell(.right)
                }
                cell(.down)
            }
            if hint {
                Text("按返回键取消")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Palette.muted)
            }
        }
        .padding(20)
    }

    private func cell(_ slot: WheelSlot) -> some View {
        let title = wheel.slots[slot]?.title
        let isPicked = slot == picked
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Text(title ?? "")
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .foregroundColor(isPicked ? Palette.onColor : Palette.ink)
            .padding(.horizontal, 8)
            .frame(width: 104, height: 58)
            .background(shape.fill(isPicked ? Palette.accent : title == nil ? Color.clear : Palette.well))
            .overlay(shape.strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1.5, dash: title == nil ? [4, 3] : [])))
    }
}
