// Light or dark, whatever the device is set to: the player's choice in Settings, for this device.
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

enum ColorTheme: String, CaseIterable {
    case system, light, dark

    /// Where the choice is kept.
    static let key = "theme"

    var label: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// The choice, in Settings.
struct ThemePicker: View {
    @AppStorage(ColorTheme.key) private var theme = ColorTheme.system

    var body: some View {
        Picker("Appearance", selection: $theme) {
            ForEach(ColorTheme.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Puts the choice on the whole window rather than on its views, so open sheets and system panels
/// follow too.
struct ThemeUpkeep: ViewModifier {
    @AppStorage(ColorTheme.key) private var theme = ColorTheme.system

    func body(content: Content) -> some View {
        #if os(iOS)
        content.background { WindowStyle(theme: theme).accessibilityHidden(true) }
        #else
        content.onChange(of: theme, initial: true) { _, theme in
            NSApplication.shared.appearance =
                switch theme {
                case .system: nil
                case .light: NSAppearance(named: .aqua)
                case .dark: NSAppearance(named: .darkAqua)
                }
        }
        #endif
    }
}

#if os(iOS)
/// An empty view that knows its window.
private struct WindowStyle: UIViewRepresentable {
    let theme: ColorTheme

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.style =
            switch theme {
            case .system: .unspecified
            case .light: .light
            case .dark: .dark
            }
    }

    final class Probe: UIView {
        var style = UIUserInterfaceStyle.unspecified {
            didSet { window?.overrideUserInterfaceStyle = style }
        }

        // Before the window is first drawn, so the app doesn't open in the other one.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
}
#endif
