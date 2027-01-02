import Nudge
import SwiftUI

/// Tide's colours: a quiet page with the robot's two colours on it. A look may have any colours, so
/// those that text is written in, or on, move until it can be read.
struct TidePalette: Equatable {
    /// Text, and text that matters less.
    let ink: Color
    let dim: Color
    /// Outlines, and the soft ground of buttons and of what others wrote.
    let faint: Color
    let fill: Color
    let hairline: Color
    /// What to press, and what is written on it.
    let accent: Color
    let onAccent: Color
    /// Icons and words in the robot's colour.
    let accentText: Color
    let page: Color
    let card: Color
    /// Laid over the glass, so the text on it stands out from what is behind.
    let glass: Color
    /// The reader's own messages.
    let bubble: Color
    let dark: Bool

    init(look: RobotLook, dark: Bool) {
        let (from, to) = look.body
        let ink = dark ? "#f1f5fb" : "#0d1524"
        let page = dark ? "#05080f" : "#fbfcfe"
        let accent = readable(dark ? blend(from, to, 0.45) : from, on: page, towards: ink, contrast: 3)
        self.dark = dark
        self.ink = Color(hex: ink)
        self.page = Color(hex: page)
        dim = Color(hex: dark ? "#a0abbd" : "#5a6577")
        faint = dark ? .white.opacity(0.17) : Color(hex: ink).opacity(0.14)
        fill = dark ? .white.opacity(0.1) : Color(hex: "#1b3154").opacity(0.07)
        hairline = dark ? .white.opacity(0.09) : Color(hex: "#1b3154").opacity(0.07)
        card = Color(hex: dark ? "#111927" : page)
        glass = Color(hex: dark ? "#111b2c" : "#ffffff")
        self.accent = Color(hex: accent)
        onAccent = Color(hex: ["#ffffff", "#050912"].max { contrast($0, accent) < contrast($1, accent) }!)
        accentText = Color(hex: readable(dark ? blend(to, "#ffffff", 0.25) : from, on: page, towards: ink))
        bubble = Color(hex: readable(dark ? blend(page, from, 0.55) : blend(page, to, 0.24), on: ink, towards: page))
    }
}

extension EnvironmentValues {
    /// Set on the iPhone, where the app wears Tide's colours; nil in the layout with a sidebar.
    @Entry var tide: TidePalette?
}

/// Tide's colours for everything in it. `flipped` is the other of light and dark, which the composer
/// turns to for a private message.
struct TideStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let look: RobotLook
    var flipped = false

    func body(content: Content) -> some View {
        let dark = (scheme == .dark) != flipped
        let palette = TidePalette(look: look, dark: dark)
        content
            .foregroundStyle(palette.ink, palette.dim, palette.dim.opacity(0.6))
            .tint(palette.accent)
            .environment(\.tide, palette)
            .environment(\.colorScheme, dark ? .dark : .light)
    }
}
