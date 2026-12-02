import SwiftUI

/// Confirms an easy-to-misfire action by holding: the fill runs for
/// `duration`, releasing early cancels.
struct HoldButton: View {
    static let duration = 1.5

    let title: String
    let action: () -> Void
    @State private var progress: CGFloat = 0

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(Palette.broken)
            .padding(.horizontal, 16)
            .frame(minHeight: 38)
            .background(
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Palette.broken.opacity(0.12)
                        Palette.broken.opacity(0.22)
                            .frame(width: geometry.size.width * progress)
                    }
                }
            )
            .clipShape(Capsule())
            .contentShape(Capsule())
            .onLongPressGesture(
                minimumDuration: Self.duration,
                maximumDistance: 40,
                pressing: { pressing in
                    withAnimation(pressing ? .linear(duration: Self.duration) : .easeOut(duration: 0.15)) {
                        progress = pressing ? 1 : 0
                    }
                },
                perform: {
                    progress = 0
                    action()
                }
            )
            .help("按住确认")
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}
