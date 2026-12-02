import AppKit
import SwiftUI

/// Loads each bundled remote photo once for the process lifetime. SwiftUI may
/// evaluate a view body many times during AppKit layout; doing synchronous
/// ImageIO work from that body can turn an otherwise idle window into a
/// continuous layout/render loop.
enum RemoteImageCatalog {
    private static let rc003Pro = load(.rc003Pro)
    private static let arn9 = load(.arn9)

    static func image(for variant: XiaomiRemoteVariant) -> NSImage? {
        switch variant {
        case .rc003Pro: return rc003Pro
        case .arn9: return arn9
        }
    }

    /// Forces the two tiny bundled images to decode before SwiftUI evaluates a
    /// view body. This keeps even the one-time ImageIO cost out of layout.
    static func prewarm() {
        _ = rc003Pro
        _ = arn9
    }

    private static func load(_ variant: XiaomiRemoteVariant) -> NSImage? {
        guard let url = Bundle.main.url(
            forResource: variant.imageResourceName,
            withExtension: "png"
        ) else { return nil }
        return NSImage(contentsOf: url)
    }
}

/// The real remote photo with its keys as optional hotspots. Key frames are
/// fractions of the photo, which has a 210 : 426 aspect ratio.
struct RemotePhoto: View {
    static let aspect: CGFloat = 210.0 / 426.0

    let variant: XiaomiRemoteVariant
    let width: CGFloat
    /// The share of the photo's height to show, from the top. The keys all sit
    /// in the upper part.
    var visibleHeight: CGFloat = 1
    var highlighted: Set<RemoteButton> = []
    var highlightColor = Palette.accent
    /// Keys circled with a dashed line, such as the keys an app changes.
    var marked: Set<RemoteButton> = []
    var onTap: ((RemoteButton) -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    private var height: CGFloat { width / Self.aspect }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let photo = RemoteImageCatalog.image(for: variant) {
                // The photo is shot on white; in dark mode it is toned down so
                // it reads as a lit product shot instead of a glaring hole.
                Image(nsImage: photo)
                    .resizable()
                    .frame(width: width, height: height)
                    .brightness(colorScheme == .dark ? -0.14 : 0)
            } else {
                Palette.line.frame(width: width, height: height)
            }
            ForEach(variant.mappableButtons) { button in
                hotspot(button)
            }
        }
        .frame(width: width, height: height * visibleHeight, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Palette.line, lineWidth: colorScheme == .dark ? 0 : 1)
        )
    }

    @ViewBuilder
    private func hotspot(_ button: RemoteButton) -> some View {
        let frame = Self.frame(of: button, variant: variant)
        let isOn = highlighted.contains(button)
        let shape = Pill()
        let spot = shape
            .fill(isOn ? highlightColor.opacity(0.25) : Color.clear)
            .overlay(
                shape.strokeBorder(
                    isOn || marked.contains(button) ? highlightColor : Color.clear,
                    style: StrokeStyle(lineWidth: isOn ? 3 : 2, dash: isOn ? [] : [4, 3])
                )
            )
            .shadow(color: isOn ? highlightColor.opacity(0.6) : .clear, radius: 6)
            .contentShape(shape)
            .frame(width: frame.width * width, height: frame.height * height)
            .position(x: frame.midX * width, y: frame.midY * height)
        if let onTap {
            Button { onTap(button) } label: { spot }
                .buttonStyle(.plain)
                .help(button.displayName)
                .accessibilityLabel(Text(button.displayName))
        } else {
            spot.accessibilityHidden(true)
        }
    }

    /// Calibrated against the bundled photos.
    static func frame(of button: RemoteButton, variant: XiaomiRemoteVariant) -> CGRect {
        guard let (x, y, w, h) = (variant == .arn9 ? arn9Spots : rc003Spots)[button] else { return .zero }
        return CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
    }

    private static let rc003Spots: [RemoteButton: (CGFloat, CGFloat, CGFloat, CGFloat)] = [
        .power: (0.386, 0.099, 0.15, 0.072),
        .microphone: (0.630, 0.099, 0.15, 0.072),
        .up: (0.502, 0.179, 0.18, 0.065),
        .left: (0.362, 0.246, 0.15, 0.080),
        .ok: (0.502, 0.246, 0.19, 0.095),
        .right: (0.638, 0.246, 0.15, 0.080),
        .down: (0.502, 0.317, 0.18, 0.065),
        .back: (0.406, 0.389, 0.17, 0.080),
        .volumeUp: (0.604, 0.390, 0.16, 0.080),
        .home: (0.406, 0.479, 0.17, 0.080),
        .volumeDown: (0.604, 0.480, 0.16, 0.080),
        .menu: (0.406, 0.569, 0.17, 0.080),
        .tv: (0.604, 0.569, 0.17, 0.080),
    ]

    private static let arn9Spots: [RemoteButton: (CGFloat, CGFloat, CGFloat, CGFloat)] = [
        .power: (0.511, 0.087, 0.11, 0.055),
        .microphone: (0.509, 0.153, 0.11, 0.055),
        .up: (0.510, 0.235, 0.24, 0.070),
        .left: (0.345, 0.304, 0.15, 0.090),
        .ok: (0.509, 0.302, 0.17, 0.085),
        .right: (0.675, 0.304, 0.15, 0.090),
        .down: (0.510, 0.366, 0.24, 0.070),
        .home: (0.367, 0.450, 0.12, 0.060),
        .back: (0.510, 0.450, 0.12, 0.060),
        .menu: (0.656, 0.450, 0.12, 0.060),
        .volumeUp: (0.510, 0.531, 0.11, 0.055),
        .volumeDown: (0.510, 0.603, 0.11, 0.055),
    ]
}
