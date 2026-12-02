import SwiftUI

/// The one big action on a screen. Pressing sinks the button; there is no 3D
/// bottom border.
struct PrimaryButtonStyle: ButtonStyle {
    var color = Palette.accent

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, color: color)
    }
}

private struct PrimaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let color: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        configuration.label
            .font(.system(size: 18, weight: .semibold, design: .rounded))
            .foregroundColor(isEnabled ? Palette.onColor : Palette.muted)
            .frame(maxWidth: .infinity, minHeight: 58)
            // Solid, not glass: tinted glass washes the label out on a plain page.
            .background(
                shape
                    .fill(isEnabled ? color : Palette.disabled)
                    .brightness(configuration.isPressed ? -0.06 : 0)
            )
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .offset(y: configuration.isPressed ? 2 : 0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// A text-only companion to the primary button.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundColor(Palette.accent)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

/// Fills `count` equal segments up to and including `filled`.
struct SegmentedProgressBar: View {
    let count: Int
    let filled: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index <= filled ? Palette.ok : Palette.line)
                    .frame(height: 10)
            }
        }
        .animation(.easeOut(duration: 0.25), value: filled)
    }
}

/// A whole-row switch, about 56 pt tall. Clicking anywhere on the row flips it.
struct SwitchRow: View {
    let title: String
    let isOn: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Button { onChange(!isOn) } label: {
            HStack {
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Palette.ink)
                Spacer()
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Palette.ok : Palette.disabled)
                        .frame(width: 50, height: 30)
                    Circle()
                        .fill(Palette.onColor)
                        .frame(width: 24, height: 24)
                        .padding(3)
                        .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                }
                .animation(.easeOut(duration: 0.15), value: isOn)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(isOn ? "开" : "关"))
    }
}

/// The rounded container used for cards and row groups: frosted glass with a
/// wash of the card color, so text keeps a steady ground over the clear window
/// background. Opaque when the system asks for reduced transparency. A `tint`
/// washes the card in a state color.
struct CardBackground: ViewModifier {
    var tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        content
            .background(
                ZStack {
                    Frosted()
                    Palette.card.opacity(reduceTransparency ? 1 : 0.88)
                    tint?.opacity(0.07)
                }
            )
            .clipShape(shape)
            .overlay(shape.strokeBorder(tint?.opacity(0.22) ?? Palette.line, lineWidth: 1))
    }
}

extension View {
    /// Liquid Glass on macOS 26 and later, shaped by `shape` and washed with
    /// `tint`; earlier systems draw `fallback` behind the view instead. Only for
    /// controls floating over content: glass needs something behind it to bend.
    @ViewBuilder
    func liquidGlass<S: Shape, Fallback: View>(
        tint: Color?,
        in shape: S,
        @ViewBuilder fallback: () -> Fallback
    ) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            background(fallback())
        }
    }
}

extension View {
    func card(tint: Color? = nil) -> some View { modifier(CardBackground(tint: tint)) }
}
