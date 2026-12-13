import Foundation

/// Centralized localization helper backed by `AVeryPersonalPainterCore`'s `Bundle.module`
/// (with `defaultLocalization: "es"` and synchronized `es` / `en` String Catalog resources).
///
/// Both `AVeryPersonalPainterCore` and the `AVeryPersonalPainter` macOS executable share this
/// single localization table so menus, popovers, alerts, shortcuts, and engine diagnostics stay
/// consistent across Spanish (source) and English locales.
public enum StudioL10n {
    /// Resource bundle containing the compiled `es.lproj` and `en.lproj` localization tables.
    public static let bundle: Bundle = .module

    /// Resolves a localized `String` for the user's active locale from the shared studio catalog.
    public static func string(_ key: String.LocalizationValue, comment: StaticString? = nil) -> String {
        String(localized: key, table: "Localizable", bundle: bundle)
    }

    /// Resolves a localized `String` explicitly for a given `Locale` (used by tests and diagnostics).
    public static func string(_ key: String.LocalizationValue, locale: Locale) -> String {
        let resource = LocalizedStringResource(
            key,
            table: "Localizable",
            locale: locale,
            bundle: .atURL(bundle.bundleURL)
        )
        return String(localized: resource)
    }

    /// Creates a `LocalizedStringResource` backed by the shared studio catalog for SwiftUI / `Core` APIs.
    public static func resource(_ key: String.LocalizationValue) -> LocalizedStringResource {
        LocalizedStringResource(
            key,
            table: "Localizable",
            bundle: .atURL(bundle.bundleURL)
        )
    }
}
