import AppKit
import SwiftUI

/// The window's background: Liquid Glass on macOS 26 and later under a wash of
/// the window color, so the desktop shows as soft color and shapes that shift as
/// the window moves, never as readable detail. Earlier systems get the standard
/// behind-window blur. Needs a non-opaque, clear window.
struct WindowBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Glass()
            Palette.background.opacity(reduceTransparency ? 1 : 0.55)
        }
    }

    private struct Glass: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.style = .regular
                return glass
            }
            return Frosted.makeView(material: .underWindowBackground)
        }

        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}

/// Frosted glass for the surfaces that hold controls and text: a heavy blur of
/// the desktop, so they read as solid panes against the window background.
struct Frosted: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        Self.makeView(material: .popover)
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}

    static func makeView(material: NSVisualEffectView.Material) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        // Stay translucent when the window is in the background too.
        view.state = .active
        return view
    }
}
