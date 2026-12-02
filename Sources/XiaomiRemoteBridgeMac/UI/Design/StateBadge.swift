import SwiftUI

/// A big round state mark: a filled disc with a soft halo and a bold glyph.
struct StateBadge: View {
    let glyph: String
    let color: Color
    var size: CGFloat = 96

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.18))
                .frame(width: size * 1.3, height: size * 1.3)
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .shadow(color: color.opacity(0.45), radius: 10, y: 4)
            Image(systemName: glyph)
                .font(.system(size: size * 0.44, weight: .heavy))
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
