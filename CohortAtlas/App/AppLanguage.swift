// OiOi Cohort Atlas · in-app language (Settings › Language): follow the system or one of
// 简体中文 / English / 日本語 / Deutsch / 繁體中文. Same mechanism as OiOi Earth Watch:
//  • L()/LF() read from the chosen language's .lproj (compiled from Localizable.xcstrings);
//  • the root view sets \.locale from `locale`, so dates and numbers follow too;
//  • `AppLanguage` is @Observable, so every body that called L() re-renders when `code` changes;
//  • the choice is mirrored into AppleLanguages so system UI (share sheet, file picker, camera prompt) agrees
//    from the next launch; "Follow system" removes that override.

import Foundation
import Observation
import SwiftUI
import CohortCore

@MainActor
@Observable
final class AppLanguage {
    static let shared = AppLanguage()
    static let storeKey = "ca.language"

    /// nil = follow the system.
    private(set) var selection: String?
    private(set) var code: String
    private(set) var locale: Locale
    @ObservationIgnored private var bundles: [String: Bundle] = [:]
    private(set) var bundle: Bundle

    private init() {
        let d = UserDefaults.standard
        // UI tests start from the system language given on the command line (-AppleLanguages).
        if ProcessInfo.processInfo.arguments.contains("-CA_UITEST") { d.removeObject(forKey: Self.storeKey) }
        let stored = d.string(forKey: Self.storeKey).flatMap { AppLanguages.all.contains($0) ? $0 : nil }
        selection = stored
        let c = stored ?? Self.systemCode()
        code = c
        locale = Self.makeLocale(c)
        bundle = Bundle.main
        bundle = loadBundle(c)
    }

    func select(_ newValue: String?) {
        let d = UserDefaults.standard
        if let v = newValue, AppLanguages.all.contains(v) {
            d.set(v, forKey: Self.storeKey)
            d.set([v], forKey: "AppleLanguages")
            selection = v
        } else {
            d.removeObject(forKey: Self.storeKey)
            d.removeObject(forKey: "AppleLanguages")
            selection = nil
        }
        let c = selection ?? Self.systemCode()
        bundle = loadBundle(c)
        locale = Self.makeLocale(c)
        code = c   // last: observers re-render with bundle and locale in place
    }

    func string(_ key: String) -> String {
        let s = bundle.localizedString(forKey: key, value: "\u{1}", table: "Localizable")
        if s != "\u{1}" { return s }
        // Missing (tools/build_strings.py --check prevents this) → Simplified Chinese → key.
        return loadBundle("zh-Hans").localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func systemCode() -> String {
        let prefs = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        return Bundle.preferredLocalizations(from: AppLanguages.all, forPreferences: prefs).first
            .flatMap { AppLanguages.all.contains($0) ? $0 : nil } ?? "zh-Hans"
    }

    private func loadBundle(_ code: String) -> Bundle {
        if let b = bundles[code] { return b }
        for c in [code, code.lowercased(), code.replacingOccurrences(of: "-", with: "_")] {
            if let p = Bundle.main.path(forResource: c, ofType: "lproj"), let b = Bundle(path: p) {
                bundles[code] = b
                return b
            }
        }
        return Bundle.main
    }

    /// The chosen language with the user's region (keeps their calendar / units).
    static func makeLocale(_ code: String) -> Locale {
        if let region = Locale.current.region?.identifier { return Locale(identifier: "\(code)_\(region)") }
        return Locale(identifier: code)
    }
}

/// Localised string for `key` in the in-app language.
@MainActor func L(_ key: String) -> String { AppLanguage.shared.string(key) }

/// Localised format string with arguments (%@, %d, %lld, %.1f, positional %1$@ …).
@MainActor func LF(_ key: String, _ args: any CVarArg...) -> String {
    String(format: AppLanguage.shared.string(key), locale: AppLanguage.shared.locale, arguments: args)
}

/// Localised format string with string arguments built at run time (all placeholders %@ / %n$@).
@MainActor func LFA(_ key: String, _ args: [String]) -> String {
    String(format: AppLanguage.shared.string(key), locale: AppLanguage.shared.locale, arguments: args.map { NSString(string: $0) as CVarArg })
}

extension View {
    /// Locale of the in-app language. Applied at the root and again on each sheet (sheets are hosted separately).
    @MainActor func appLanguage() -> some View {
        environment(\.locale, AppLanguage.shared.locale)
    }
}
