import AppKit
import CoreText
import SwiftUI

/// The web app's reading palettes (src/styles.css). The Mac app keeps the
/// system's own chrome (sidebar material, toolbar, lists) and uses these for
/// the reading surface, where the theme is the point.
struct Palette: Equatable {
    var name: String
    var bg: NSColor
    var surface: NSColor
    var fg: NSColor
    var secondary: NSColor
    var muted: NSColor
    var accent: NSColor
    var border: NSColor
    var note: NSColor
    var isDark: Bool

    static let light = Palette(
        name: "light", bg: NSColor(hex: 0xFFFFFF), surface: NSColor(hex: 0xF7F7FA),
        fg: NSColor(hex: 0x34363A), secondary: NSColor(hex: 0x686D78), muted: NSColor(hex: 0x6E7380),
        accent: NSColor(hex: 0x3445FD), border: NSColor(hex: 0xE5E7EC), note: NSColor(hex: 0x9D3B22), isDark: false)

    static let warm = Palette(
        name: "warm", bg: NSColor(hex: 0xF8F2E2), surface: NSColor(hex: 0xEFE7D2),
        fg: NSColor(hex: 0x302B24), secondary: NSColor(hex: 0x686052), muted: NSColor(hex: 0x6F6656),
        accent: NSColor(hex: 0x8A4B2B), border: NSColor(hex: 0xE1D7BD), note: NSColor(hex: 0x8E351F), isDark: false)

    static let dark = Palette(
        name: "dark", bg: NSColor(hex: 0x19181F), surface: NSColor(hex: 0x24232C),
        fg: NSColor(hex: 0xE7E7EA), secondary: NSColor(hex: 0xAAAAB3), muted: NSColor(hex: 0x8F8F9B),
        accent: NSColor(hex: 0x7C86FF), border: NSColor(hex: 0x302F39), note: NSColor(hex: 0xFFC49F), isDark: true)

    /// "auto" is Warm in light mode and Dark in dark mode, like the web app.
    static func named(_ name: String, systemDark: Bool) -> Palette {
        switch name {
        case "light": return .light
        case "dark": return .dark
        case "auto": return systemDark ? .dark : .warm
        default: return .warm
        }
    }

    /// One hue, three depths: the sidebar is the deepest shade, the list a
    /// step lighter, and the reader the page itself.
    var sidebar: NSColor { surface }
    var list: NSColor { bg.blended(withFraction: 0.5, of: surface) ?? bg }

    var appearance: NSAppearance? { NSAppearance(named: isDark ? .darkAqua : .aqua) }
    var colorScheme: ColorScheme { isDark ? .dark : .light }

    // MARK: Highlights

    struct Marker {
        var fill: NSColor
        var edge: NSColor
    }

    /// The web app's highlight colors. The fill is softened on the page,
    /// more so in the dark theme, as in styles.css.
    static func marker(_ color: String) -> Marker {
        switch color {
        case "coral": return Marker(fill: NSColor(hex: 0xEFB0A1), edge: NSColor(hex: 0xBD705F))
        case "sage": return Marker(fill: NSColor(hex: 0xB9D2B3), edge: NSColor(hex: 0x789B70))
        case "lavender": return Marker(fill: NSColor(hex: 0xC9B9DD), edge: NSColor(hex: 0x9279AE))
        case "plum": return Marker(fill: NSColor(hex: 0xD8A8BD), edge: NSColor(hex: 0xA76483))
        default: return Marker(fill: NSColor(hex: 0xF3D38A), edge: NSColor(hex: 0xC28A32))
        }
    }

    func highlightFill(_ color: String) -> NSColor {
        Self.marker(color).fill.withAlphaComponent(isDark ? 0.30 : 0.72)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }
}

extension Color {
    init(_ palette: Palette, _ path: KeyPath<Palette, NSColor>) {
        self.init(nsColor: palette[keyPath: path])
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

/// The bundled typefaces: Bitter for titles, Geist Mono for metadata, and
/// the web app's reading fonts. Charter ships with macOS.
enum Typography {
    static let titleFamily = "Bitter"
    static let monoFamily = "Geist Mono"

    /// Registers the .ttf files in Resources/Fonts for this process.
    static func registerBundledFonts() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    private static func has(_ family: String) -> Bool {
        NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
    }

    /// SwiftUI title type: Bitter, else New York.
    static func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        if has(titleFamily) { return .custom(titleFamily, size: size).weight(weight) }
        return .system(size: size, weight: weight, design: .serif)
    }

    static func mono(_ size: CGFloat = 11) -> Font {
        if has(monoFamily) { return .custom(monoFamily, size: size) }
        return .system(size: size, design: .monospaced)
    }

    // MARK: Reading fonts

    /// The family for a reading-font preference id.
    static func readingFamily(_ id: String) -> String? {
        switch id {
        case "charter": return "Charter"
        case "newsreader": return "Newsreader 16pt"
        case "lora": return "Lora"
        case "bitter": return "Bitter"
        case "inter": return "Inter"
        case "atkinson": return "Atkinson Hyperlegible Next"
        default: return nil
        }
    }

    static func label(_ id: String) -> String {
        switch id {
        case "atkinson": return "Atkinson"
        default: return id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    /// A reading font at a size, weight and slant. Variable fonts get their
    /// weight on the "wght" axis, since a weight trait doesn't pick a
    /// variation; anything missing falls back to the system serif or sans.
    static func reading(_ id: String, size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        let family = readingFamily(id) ?? "Charter"
        var font: NSFont?
        if has(family) {
            var traits: [NSFontDescriptor.TraitKey: Any] = [.weight: weight.rawValue]
            if italic { traits[.symbolic] = NSFontDescriptor.SymbolicTraits.italic.rawValue }
            var attributes: [NSFontDescriptor.AttributeName: Any] = [.family: family, .traits: traits]
            if let axis = wghtAxis(for: weight), family != "Charter" {
                attributes[NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)] = [0x7767_6874: axis]
            }
            font = NSFont(descriptor: NSFontDescriptor(fontAttributes: attributes), size: size)
            if italic, let base = font {
                font = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
            }
            if weight.rawValue >= NSFont.Weight.semibold.rawValue, family == "Charter", let base = font {
                font = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
            }
        }
        if let font { return font }
        let sans = id == "inter" || id == "atkinson"
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        var descriptor = system.fontDescriptor
        if !sans, let serif = descriptor.withDesign(.serif) { descriptor = serif }
        if italic { descriptor = descriptor.withSymbolicTraits(.italic) }
        return NSFont(descriptor: descriptor, size: size) ?? system
    }

    static func mono(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        if has(monoFamily), let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [
            .family: monoFamily,
            .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
        ]), size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func title(size: CGFloat) -> NSFont {
        if has(titleFamily) {
            let attributes: [NSFontDescriptor.AttributeName: Any] = [
                .family: titleFamily,
                NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [0x7767_6874: 680],
            ]
            if let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: attributes), size: size) { return font }
        }
        let system = NSFont.systemFont(ofSize: size, weight: .bold)
        return system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? system
    }

    private static func wghtAxis(for weight: NSFont.Weight) -> Int? {
        switch weight {
        case .regular: return 400
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        case .heavy: return 800
        default: return nil
        }
    }
}

extension View {
    /// Gives a toolbar Menu the side margins plain toolbar buttons have.
    /// Goes on the Menu: toolbar menus ignore padding inside their label.
    func toolbarMenuMargins() -> some View { padding(.horizontal, 3.5) }
}
