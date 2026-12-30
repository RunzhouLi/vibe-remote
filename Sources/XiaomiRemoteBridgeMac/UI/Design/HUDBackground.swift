import AppKit

/// The rounded glass behind every floating panel; set it as the panel's content
/// view. Rounding goes through `maskImage`: a layer's corner radius clips only
/// what the app draws, while the window server shapes the glass and the shadow,
/// which then keep square corners around the rounded ones.
final class HUDBackground: NSVisualEffectView {
    var cornerRadius: CGFloat {
        didSet { if cornerRadius != oldValue { maskImage = Self.mask(cornerRadius) } }
    }

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        material = .hudWindow
        state = .active
        maskImage = Self.mask(cornerRadius)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// A rounded square whose one-point middle stretches to the view's size.
    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
