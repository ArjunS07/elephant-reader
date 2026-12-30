import CoreText
import Foundation

/// Registers any .ttf/.otf files bundled under Fonts/. Runtime registration
/// means the build does not fail when the optional fonts are absent; see
/// apple/scripts/fetch-fonts.sh.
enum Fonts {
    static func registerBundled() {
        let bundle = Bundle.main
        let urls = (bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
            + (bundle.urls(forResourcesWithExtension: "otf", subdirectory: nil) ?? [])
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
