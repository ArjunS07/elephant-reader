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

    static func named(_ name: String) -> Palette {
        switch name {
        case "light": return .light
        case "dark": return .dark
        default: return .warm
        }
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
/// uses Geist Mono. Both fall back to the iOS serif (New York) and SF Mono
/// when the fonts are not bundled (see ios/scripts/fetch-fonts.sh). Body text
/// stays San Francisco, which is the iOS half of the blend.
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
        if let name = UIFont.fontNames(forFamilyName: titleFamily).first, let bitter = UIFont(name: name, size: size) {
            base = bitter.withWeight(.bold)
        } else {
            let descriptor = UIFont.systemFont(ofSize: size, weight: .bold).fontDescriptor.withDesign(.serif)
            base = descriptor.map { UIFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size, weight: .bold)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

/// Title fonts for UIKit navigation bars, which SwiftUI does not reach.
/// Colors adapt to light or dark; each screen sets its bar background with
/// `.paletteBars(_:)`.
@MainActor
enum Chrome {
    static func applyFonts() {
        let ink = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(Palette.dark.fg) : UIColor(Palette.light.fg)
        }
        let nav = UINavigationBarAppearance()
        nav.configureWithDefaultBackground()
        nav.largeTitleTextAttributes = [.font: Typography.uiDisplay(32, style: .largeTitle), .foregroundColor: ink]
        nav.titleTextAttributes = [.font: Typography.uiDisplay(17, style: .headline), .foregroundColor: ink]
        let edge = UINavigationBarAppearance()
        edge.configureWithTransparentBackground()
        edge.largeTitleTextAttributes = nav.largeTitleTextAttributes
        edge.titleTextAttributes = nav.titleTextAttributes
        let bar = UINavigationBar.appearance()
        bar.standardAppearance = nav
        bar.compactAppearance = nav
        bar.scrollEdgeAppearance = edge
    }
}

extension View {
    /// Paints the navigation and tab bars in the palette's background.
    func paletteBars(_ palette: Palette) -> some View {
        self
            .toolbarBackground(palette.bg, for: .navigationBar)
            .toolbarBackground(palette.bg, for: .tabBar)
    }
}
