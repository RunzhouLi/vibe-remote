import SwiftUI

/// The app's only colors. Windows are pinned to the light appearance, so these
/// are plain values. State colors are spaced in lightness (broken < ok <
/// paused < attention) so they stay apart without relying on hue.
enum Palette {
    static let background = Color(red: 0.980, green: 0.973, blue: 0.957)
    static let card = Color.white
    static let line = Color(red: 0.902, green: 0.894, blue: 0.875)
    static let ink = Color(red: 0.122, green: 0.122, blue: 0.129)
    static let muted = Color(red: 0.420, green: 0.420, blue: 0.443)
    static let accent = Color(red: 0.110, green: 0.486, blue: 0.957)
    static let accentPressed = Color(red: 0.078, green: 0.396, blue: 0.808)
    static let disabled = Color(red: 0.827, green: 0.827, blue: 0.839)

    static let ok = Color(red: 0.247, green: 0.639, blue: 0.302)
    static let attention = Color(red: 0.961, green: 0.722, blue: 0.239)
    static let broken = Color(red: 0.784, green: 0.216, blue: 0.176)
    static let paused = Color(red: 0.639, green: 0.678, blue: 0.722)
}
