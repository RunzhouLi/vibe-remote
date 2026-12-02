import AppKit
import CoreImage
import SwiftUI

/// The window's backdrop: the system's translucent material, which blurs the
/// desktop behind the window so every screen picks up the wallpaper's tone.
struct DesktopMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        // Stay translucent when the window is in the background too.
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// The hue of the current desktop picture. Palette keeps only the hue and pins
/// saturation and brightness low, so a vivid wallpaper still yields a quiet accent.
enum DesktopTint {
    /// Slate blue, for a grey or unreadable wallpaper.
    static let fallbackHue: CGFloat = 0.59

    static func currentHue() -> CGFloat {
        guard let screen = NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let image = CIImage(contentsOf: url),
              let average = CIFilter(name: "CIAreaAverage", parameters: [
                  kCIInputImageKey: image,
                  kCIInputExtentKey: CIVector(cgRect: image.extent),
              ])?.outputImage
        else { return fallbackHue }
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(
            average,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        let color = NSColor(
            srgbRed: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
        // A near-grey average has no meaningful hue.
        return color.saturationComponent < 0.08 ? fallbackHue : color.hueComponent
    }
}
