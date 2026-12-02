import AppKit
import SwiftUI

/// The app's only colors. Each one has a light and a dark value and follows the
/// system appearance. State colors are spaced in lightness (broken < ok <
/// paused < attention) so they stay apart without relying on hue.
enum Palette {
    static let background = Color(windowBackground)
    static let card = adaptive(light: 0xFFFFFF, dark: 0x2A2724)
    /// A recessed well inside a card, like the track of a segmented control.
    static let well = adaptive(light: 0xF2EEE7, dark: 0x1F1D1B)
    static let line = adaptive(light: 0xE9E4DB, dark: 0x3A3632)
    static let ink = adaptive(light: 0x1F1E1D, dark: 0xF4F1EC)
    static let muted = adaptive(light: 0x75716B, dark: 0x9E9890)
    /// Text and symbols drawn on a filled accent or state color.
    static let onColor = Color.white
    static let accent = adaptive(light: 0x1B7CF5, dark: 0x3D8FFF)
    static let accentPressed = adaptive(light: 0x1465CE, dark: 0x2F78DD)
    static let disabled = adaptive(light: 0xDAD6CF, dark: 0x45413C)

    static let ok = adaptive(light: 0x3FA34D, dark: 0x4FB85C)
    static let attention = adaptive(light: 0xF5B83D, dark: 0xF2BE4E)
    static let broken = adaptive(light: 0xC8372D, dark: 0xE0493E)
    static let paused = adaptive(light: 0xA3ADB8, dark: 0x8D96A1)

    /// The AppKit window behind every SwiftUI screen.
    static let windowBackground = dynamic(light: 0xFAF7F2, dark: 0x1C1A18)

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(dynamic(light: light, dark: dark))
    }

    private static func dynamic(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}
