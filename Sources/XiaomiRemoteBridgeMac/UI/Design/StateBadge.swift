import SwiftUI

/// A big round state mark: a filled disc with a faint halo and a glyph.
struct StateBadge: View {
    let glyph: String
    let color: Color
    var size: CGFloat = 96

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.10))
                .frame(width: size * 1.3, height: size * 1.3)
            Circle()
                .fill(color)
                .frame(width: size, height: size)
            Image(systemName: glyph)
                .font(.system(size: size * 0.42, weight: .semibold))
                // The light attention yellow needs dark ink to stay readable.
                .foregroundColor(color == Palette.attention ? Color.black.opacity(0.72) : Palette.onColor)
        }
        .accessibilityHidden(true)
    }
}

/// A capsule with true half-circle ends. SwiftUI's `Capsule` draws its stroke
/// with flattened sides on recent macOS, which shows as small ticks on thin
/// outlines.
struct Pill: InsettableShape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        return RoundedRectangle(cornerRadius: rect.height / 2, style: .circular).path(in: rect)
    }

    func inset(by amount: CGFloat) -> Pill {
        Pill(inset: inset + amount)
    }
}
