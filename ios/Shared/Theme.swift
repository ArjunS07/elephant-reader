import SwiftUI
import UIKit

/// The web app's palettes (src/styles.css), as SwiftUI colors.
struct Palette: Equatable, Sendable {
    var name: String
    var bg: Color
    var surface: Color
    var raised: Color
    var fg: Color
    var secondary: Color
    var muted: Color
    var accent: Color
    var accentSoft: Color
    var border: Color
    var danger: Color
    var scheme: ColorScheme

    static let light = Palette(
        name: "light", bg: Color(hex: 0xFFFFFF), surface: Color(hex: 0xF7F7FA), raised: Color(hex: 0xFFFFFF),
        fg: Color(hex: 0x34363A), secondary: Color(hex: 0x686D78), muted: Color(hex: 0x9298A5),
        accent: Color(hex: 0x3445FD), accentSoft: Color(hex: 0xEAEDFC), border: Color(hex: 0xE5E7EC),
        danger: Color(hex: 0xBF3F44), scheme: .light)

    static let warm = Palette(
        name: "warm", bg: Color(hex: 0xF8F2E2), surface: Color(hex: 0xEFE7D2), raised: Color(hex: 0xFBF6E9),
        fg: Color(hex: 0x302B24), secondary: Color(hex: 0x686052), muted: Color(hex: 0x8F8573),
        accent: Color(hex: 0x8A4B2B), accentSoft: Color(hex: 0xEADFCA), border: Color(hex: 0xE1D7BD),
        danger: Color(hex: 0xBF3F44), scheme: .light)

    static let dark = Palette(
        name: "dark", bg: Color(hex: 0x19181F), surface: Color(hex: 0x24232C), raised: Color(hex: 0x292832),
        fg: Color(hex: 0xE7E7EA), secondary: Color(hex: 0xAAAAB3), muted: Color(hex: 0x797985),
        accent: Color(hex: 0x7C86FF), accentSoft: Color(hex: 0x2C304F), border: Color(hex: 0x302F39),
        danger: Color(hex: 0xF07B7F), scheme: .dark)

    /// "auto" follows the device: Warm in light mode, Dark in dark mode, like
    /// the web app. Pass systemDark where the caller tracks it; otherwise the
    /// screen's own appearance decides.
    @MainActor
    static func named(_ name: String, systemDark: Bool? = nil) -> Palette {
        switch name {
        case "light": return .light
        case "dark": return .dark
        case "auto": return (systemDark ?? systemIsDark) ? .dark : .warm
        default: return .warm
        }
    }

    /// The device's light or dark setting. The screen's traits ignore the
    /// app's own preferredColorScheme, so this is the system's choice.
    /// (UIScreen.main rather than a window scene: this file is also built
    /// into the share extension, where UIApplication.shared is unavailable.)
    @MainActor
    static var systemIsDark: Bool {
        UIScreen.main.traitCollection.userInterfaceStyle == .dark
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.warm
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Type styles. Titles use Bitter like the web app's headings, and metadata
/// uses Geist Mono, both bundled in Elephant/Resources/Fonts. Where they are
/// missing (the share extension) they fall back to the iOS serif (New York)
/// and SF Mono. Body text stays San Francisco, which is the iOS half of the blend.
enum Typography {
    static let titleFamily = "Bitter"
    static let monoFamily = "Geist Mono"

    private static func has(_ family: String) -> Bool {
        !UIFont.fontNames(forFamilyName: family).isEmpty
    }

    static func display(_ size: CGFloat, weight: Font.Weight = .bold, relativeTo style: Font.TextStyle = .title) -> Font {
        if has(titleFamily) { return .custom(titleFamily, size: size, relativeTo: style).weight(weight) }
        return .system(style, design: .serif, weight: weight)
    }

    /// Scales with Dynamic Type like the rest of the text.
    static func mono(_ size: CGFloat = 11, relativeTo style: Font.TextStyle? = nil) -> Font {
        let style = style ?? (size <= 11 ? .caption2 : size <= 12 ? .caption : .footnote)
        if has(monoFamily) { return .custom(monoFamily, size: size, relativeTo: style) }
        return .system(style, design: .monospaced)
    }

    /// UIKit fonts for navigation bar titles.
    static func uiDisplay(_ size: CGFloat, style: UIFont.TextStyle) -> UIFont {
        let base: UIFont
        if has(titleFamily) {
            base = bitter(size: size, weight: 700)
        } else {
            let descriptor = UIFont.systemFont(ofSize: size, weight: .bold).fontDescriptor.withDesign(.serif)
            base = descriptor.map { UIFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size, weight: .bold)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }

    /// Bitter is a variable font, so its weight is set on the "wght" axis;
    /// UIKit's weight trait doesn't select a variation.
    private static func bitter(size: CGFloat, weight: Int) -> UIFont {
        let wght = 0x7767_6874 // 'wght'
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: titleFamily,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: weight],
        ])
        return UIFont(descriptor: descriptor, size: size)
    }
}

extension View {
    /// Paints the tab bar in the palette's background. Navigation bars are
    /// styled by `Chrome.apply(_:)`.
    func paletteBars(_ palette: Palette) -> some View {
        toolbarBackground(palette.bg, for: .tabBar)
    }
}
