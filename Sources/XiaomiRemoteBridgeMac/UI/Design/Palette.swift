import AppKit
import SwiftUI

/// The app's only colors. Each one has a light and a dark value and follows the
/// system appearance. A tool you glance at many times a day: low contrast and
/// desaturated, so state reads from shape and words before color. State colors
/// are still spaced in lightness so they stay apart without relying on hue.
enum Palette {
    /// Surfaces are opaque so text always reads, and take the desktop picture's
    /// hue at a saturation too low to name: the window matches the desktop's
    /// tone without showing the desktop through.
    static let background = Color(windowBackground)
    static let card = Color(surface(light: (0.015, 0.995), dark: (0.07, 0.155)))
    /// A recessed well inside a card, like the track of a segmented control.
    static let well = Color(surface(light: (0.045, 0.925), dark: (0.09, 0.095)))
    static let line = adaptive(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.09)
    static let ink = adaptive(light: 0x2E2D2B, dark: 0xE4E2DD)
    static let muted = adaptive(light: 0x8C8983, dark: 0x8D8A85)
    /// Text and symbols drawn on a filled accent or state color.
    static let onColor = Color.white
    /// Takes its hue from the desktop picture (`desktopHue`) at fixed, low
    /// saturation and brightness.
    static let accent = tinted(light: (0.30, 0.55), dark: (0.30, 0.66))
    static let accentPressed = tinted(light: (0.32, 0.47), dark: (0.32, 0.58))
    /// Set from `DesktopTint` whenever a window is built; colors resolve it at draw time.
    static var desktopHue = DesktopTint.fallbackHue
    static let disabled = adaptive(light: 0xE0DEDA, dark: 0x3A3937)

    static let ok = adaptive(light: 0x6F9A74, dark: 0x7AA37F)
    static let attention = adaptive(light: 0xCDA65E, dark: 0xC9A468)
    static let broken = adaptive(light: 0xB05D50, dark: 0xBF6A5E)
    static let paused = adaptive(light: 0xA8AAAD, dark: 0x7D8085)

    /// The AppKit window behind every SwiftUI screen.
    static let windowBackground = surface(light: (0.04, 0.955), dark: (0.08, 0.115))

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(dynamic(light: light, dark: dark))
    }

    private static func adaptive(light: Int, lightAlpha: CGFloat, dark: Int, darkAlpha: CGFloat) -> Color {
        Color(NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light).withAlphaComponent(isDark ? darkAlpha : lightAlpha)
        })
    }

    private static func surface(
        light: (saturation: CGFloat, brightness: CGFloat),
        dark: (saturation: CGFloat, brightness: CGFloat)
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let tone = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(hue: desktopHue, saturation: tone.saturation, brightness: tone.brightness, alpha: 1)
        }
    }

    private static func tinted(
        light: (saturation: CGFloat, brightness: CGFloat),
        dark: (saturation: CGFloat, brightness: CGFloat)
    ) -> Color {
        Color(NSColor(name: nil) { appearance in
            let tone = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(hue: desktopHue, saturation: tone.saturation, brightness: tone.brightness, alpha: 1)
        })
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    private static func dynamic(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        }
    }
}
