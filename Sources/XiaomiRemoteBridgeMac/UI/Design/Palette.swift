import AppKit
import SwiftUI

/// The app's only colors. Each one has a light and a dark value and follows the
/// system appearance. A tool you glance at many times a day: low contrast and
/// desaturated, so state reads from shape and words before color. State colors
/// are still spaced in lightness so they stay apart without relying on hue.
enum Palette {
    static let background = Color(windowBackground)
    static let card = adaptive(light: 0xFCFCFB, dark: 0x232322)
    /// A recessed well inside a card, like the track of a segmented control.
    static let well = adaptive(light: 0xEFEEEB, dark: 0x1D1D1C)
    static let line = adaptive(light: 0xE5E3DF, dark: 0x302F2E)
    static let ink = adaptive(light: 0x2E2D2B, dark: 0xE4E2DD)
    static let muted = adaptive(light: 0x8C8983, dark: 0x8D8A85)
    /// Text and symbols drawn on a filled accent or state color.
    static let onColor = Color.white
    static let accent = adaptive(light: 0x566E8C, dark: 0x6F88A6)
    static let accentPressed = adaptive(light: 0x4A6079, dark: 0x627A97)
    static let disabled = adaptive(light: 0xE0DEDA, dark: 0x3A3937)

    static let ok = adaptive(light: 0x6F9A74, dark: 0x7AA37F)
    static let attention = adaptive(light: 0xCDA65E, dark: 0xC9A468)
    static let broken = adaptive(light: 0xB05D50, dark: 0xBF6A5E)
    static let paused = adaptive(light: 0xA8AAAD, dark: 0x7D8085)

    /// The AppKit window behind every SwiftUI screen.
    static let windowBackground = dynamic(light: 0xF5F4F2, dark: 0x1A1A19)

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
