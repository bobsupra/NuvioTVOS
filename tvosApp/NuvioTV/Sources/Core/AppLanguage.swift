//
//  AppLanguage.swift
//  NuvioTV
//
//  In-app language selection matching Android TV's supported locales.
//

import Combine
import CoreText
import Foundation
import SwiftUI
import UIKit

/// Languages available for the app UI, matching Android TV `locale_config` /
/// ThemeSettingsScreen (plus System default).
enum AppLanguage: String, CaseIterable, Identifiable, Hashable {
    case system = ""
    case english = "en"
    case russian = "ru"
    case arabic = "ar"
    case bulgarian = "bg"
    case bosnian = "bs"
    case danish = "da"
    case german = "de"
    case greek = "el"
    case spanish = "es"
    case spanishLatinAmerica = "es-419"
    case hungarian = "hu"
    case french = "fr"
    case indonesian = "in"
    case italian = "it"
    case norwegian = "no"
    case polish = "pl"
    case portuguesePortugal = "pt-PT"
    case portugueseBrazil = "pt-BR"
    case turkish = "tr"
    case ukrainian = "uk"
    case czech = "cs"
    case slovak = "sk"
    case slovenian = "sl"
    case swedish = "sv"
    case tamil = "ta"
    case romanian = "ro"
    case japanese = "ja"
    case dutch = "nl"
    case vietnamese = "vi"
    case hindi = "hi"
    case lithuanian = "lt"
    case hebrew = "he"
    case chineseSimplified = "zh-CN"
    case chineseTraditional = "zh-TW"
    case bengali = "bn"
    case croatian = "hr"
    case albanian = "sq"
    case serbianLatin = "sr-Latn"

    var id: String { rawValue.isEmpty ? "system" : rawValue }

    /// BCP-47 tag stored in settings, or empty string for system default.
    var tag: String { rawValue }

    /// Native endonym shown in the picker (e.g. "Deutsch", "日本語").
    var nativeDisplayName: String {
        if self == .system {
            return L10n.string("appearance_language_system", fallback: "System default")
        }
        let locale = Locale(identifier: tag)
        let name = locale.localizedString(forIdentifier: tag)
            ?? Locale(identifier: "en").localizedString(forIdentifier: tag)
            ?? tag
        guard let first = name.first else { return name }
        return String(first).uppercased() + name.dropFirst()
    }

    /// English name used by subtitle/audio preference matching.
    var audioLanguageName: String? {
        switch self {
        case .system: return nil
        case .english: return "English"
        case .russian: return "Russian"
        case .arabic: return "Arabic"
        case .bulgarian: return "Bulgarian"
        case .bosnian: return "Bosnian"
        case .danish: return "Danish"
        case .german: return "German"
        case .greek: return "Greek"
        case .spanish, .spanishLatinAmerica: return "Spanish"
        case .hungarian: return "Hungarian"
        case .french: return "French"
        case .indonesian: return "Indonesian"
        case .italian: return "Italian"
        case .norwegian: return "Norwegian"
        case .polish: return "Polish"
        case .portugueseBrazil: return "Portuguese (Brazil)"
        case .portuguesePortugal: return "Portuguese (Portugal)"
        case .turkish: return "Turkish"
        case .ukrainian: return "Ukrainian"
        case .czech: return "Czech"
        case .slovak: return "Slovak"
        case .slovenian: return "Slovenian"
        case .swedish: return "Swedish"
        case .tamil: return "Tamil"
        case .romanian: return "Romanian"
        case .japanese: return "Japanese"
        case .dutch: return "Dutch"
        case .vietnamese: return "Vietnamese"
        case .hindi: return "Hindi"
        case .lithuanian: return "Lithuanian"
        case .hebrew: return "Hebrew"
        case .chineseSimplified, .chineseTraditional: return "Chinese"
        case .bengali: return "Bengali"
        case .croatian: return "Croatian"
        case .albanian: return "Albanian"
        case .serbianLatin: return "Serbian"
        }
    }

    /// Foundation locale used for dates, numbers, and layout direction.
    var locale: Locale {
        if self == .system {
            return .autoupdatingCurrent
        }
        return Locale(identifier: tag)
    }

    static func fromStored(_ value: String?) -> AppLanguage {
        let raw = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw.caseInsensitiveCompare("System") == .orderedSame
            || raw.caseInsensitiveCompare("system") == .orderedSame
            || raw.caseInsensitiveCompare("device") == .orderedSame {
            return .system
        }
        // Legacy display-name values from the audio-fallback placeholder.
        if let byName = legacyDisplayNameMap[raw] {
            return byName
        }
        if let exact = AppLanguage(rawValue: raw) {
            return exact
        }
        // Tolerate underscore / case variants (pt_BR, ZH-cn, id for Indonesian).
        let normalized = raw.replacingOccurrences(of: "_", with: "-")
        if let exact = AppLanguage(rawValue: normalized) {
            return exact
        }
        if normalized.caseInsensitiveCompare("id") == .orderedSame {
            return .indonesian
        }
        if normalized.caseInsensitiveCompare("nb") == .orderedSame
            || normalized.caseInsensitiveCompare("nn") == .orderedSame {
            return .norwegian
        }
        if normalized.caseInsensitiveCompare("iw") == .orderedSame {
            return .hebrew
        }
        if normalized.caseInsensitiveCompare("sr") == .orderedSame {
            return .serbianLatin
        }
        if let match = allCases.first(where: { $0.tag.caseInsensitiveCompare(normalized) == .orderedSame }) {
            return match
        }
        return .system
    }

    /// Languages offered in the picker (System first, then alphabetical by native name).
    static var pickerLanguages: [AppLanguage] {
        let rest = allCases
            .filter { $0 != .system }
            .sorted {
                $0.nativeDisplayName.localizedCaseInsensitiveCompare($1.nativeDisplayName) == .orderedAscending
            }
        return [.system] + rest
    }

    private static let legacyDisplayNameMap: [String: AppLanguage] = [
        "English": .english,
        "Albanian": .albanian,
        "Arabic": .arabic,
        "Bengali": .bengali,
        "Bosnian": .bosnian,
        "Bulgarian": .bulgarian,
        "Chinese": .chineseSimplified,
        "Croatian": .croatian,
        "Czech": .czech,
        "Danish": .danish,
        "Dutch": .dutch,
        "Finnish": .system,
        "French": .french,
        "German": .german,
        "Greek": .greek,
        "Hebrew": .hebrew,
        "Hindi": .hindi,
        "Hungarian": .hungarian,
        "Indonesian": .indonesian,
        "Italian": .italian,
        "Japanese": .japanese,
        "Korean": .system,
        "Lithuanian": .lithuanian,
        "Norwegian": .norwegian,
        "Polish": .polish,
        "Portuguese": .portuguesePortugal,
        "Portuguese (Brazil)": .portugueseBrazil,
        "Portuguese (Portugal)": .portuguesePortugal,
        "Romanian": .romanian,
        "Russian": .russian,
        "Serbian": .serbianLatin,
        "Slovak": .slovak,
        "Slovenian": .slovenian,
        "Spanish": .spanish,
        "Swedish": .swedish,
        "Tamil": .tamil,
        "Thai": .system,
        "Turkish": .turkish,
        "Ukrainian": .ukrainian,
        "Vietnamese": .vietnamese,
    ]
}

// MARK: - Locale manager

/// Loads, persists, and applies the selected app language.
final class AppLocaleManager: ObservableObject {
    static let shared = AppLocaleManager()

    static let storageKey = SettingsKey.language

    @Published private(set) var language: AppLanguage
    @Published private(set) var revision: UInt = 0

    private init() {
        // Prefer the active profile store (matches @AppStorage), then standard.
        let stored = ProfileSettings.current.string(forKey: Self.storageKey)
            ?? UserDefaults.standard.string(forKey: Self.storageKey)
        language = AppLanguage.fromStored(stored)
        applyToProcess(language, bumpRevision: false)
    }

    var locale: Locale { language.locale }

    var currentDisplayName: String { language.nativeDisplayName }

    /// Updates language from a stored tag (settings UI / profile switch).
    func applyStoredTag(_ raw: String?) {
        let next = AppLanguage.fromStored(raw)
        guard next != language else { return }
        setLanguage(next, persist: true)
    }

    func setLanguage(_ next: AppLanguage, persist: Bool = true) {
        let previous = language
        if persist {
            // Profile-scoped setting (synced) and a standard fallback for cold start.
            ProfileSettings.current.set(next.tag, forKey: Self.storageKey)
            UserDefaults.standard.set(next.tag, forKey: Self.storageKey)
        }
        guard next != previous || persist else { return }
        language = next
        applyToProcess(next, bumpRevision: previous != next)
    }

    /// Re-read from the current profile store (call on profile switch).
    func reloadFromProfileStore() {
        let stored = ProfileSettings.current.string(forKey: Self.storageKey)
        setLanguage(AppLanguage.fromStored(stored), persist: false)
    }

    /// Call as early as possible at process start.
    static func bootstrap() {
        _ = shared
        _ = AppFontManager.shared
    }

    private func applyToProcess(_ language: AppLanguage, bumpRevision: Bool) {
        let defaults = UserDefaults.standard
        if language == .system {
            defaults.removeObject(forKey: "AppleLanguages")
            defaults.removeObject(forKey: "AppleLocale")
        } else {
            defaults.set([language.tag], forKey: "AppleLanguages")
            defaults.set(language.tag, forKey: "AppleLocale")
        }
        L10n.reload(languageTag: language == .system ? nil : language.tag)
        if bumpRevision {
            revision &+= 1
        }
    }
}

// MARK: - L10n

/// Lightweight string table backed by `AppLanguageCatalog.json` (ported from Android).
enum L10n {
    private static var catalog = Catalog()
    private static var explicitLanguageTag: String?
    private static var activeTable: [String: String] = [:]

    static var activeLocale: Locale {
        if let explicitLanguageTag {
            return Locale(identifier: explicitLanguageTag)
        }
        return AppLocaleManager.shared.locale
    }

    /// The languages whose table is decoded, for tests.
    static var loadedLanguageTags: Set<String> { Set(catalog.tables.keys) }

    static func reload(languageTag: String?) {
        explicitLanguageTag = languageTag
        if catalog.tables[tableTag(for: languageTag, in: catalog.tags)] == nil {
            catalog = loadCatalog(languageTag: languageTag)
        }
        let english = catalog.tables["en"] ?? [:]
        let selected = catalog.tables[tableTag(for: languageTag, in: catalog.tags)] ?? english
        // English underlay so partial locales (and tvOS-only keys) still resolve.
        var merged = english
        for (key, value) in selected where !value.isEmpty {
            merged[key] = value
        }
        activeTable = merged
        // After the table is in place: a label formatted during the load caches the previous language.
        formatTemplates.removeAllObjects()
    }

    private static func loadIfNeeded() {
        if activeTable.isEmpty {
            reload(languageTag: AppLocaleManager.shared.language == .system
                ? nil
                : AppLocaleManager.shared.language.tag)
        }
    }

    static func string(_ key: String, fallback: String) -> String {
        loadIfNeeded()
        if let value = activeTable[key], !value.isEmpty {
            return value
        }
        return fallback
    }

    /// The English text of `key`, whatever the app's language (Search in Settings matches both).
    static func englishString(_ key: String, fallback: String) -> String {
        loadIfNeeded()
        if let value = catalog.tables["en"]?[key], !value.isEmpty {
            return value
        }
        return fallback
    }

    /// Formats Android-style templates (`%1$s`, `%d`) with the active locale.
    static func format(_ key: String, fallback: String, _ args: CVarArg...) -> String {
        String(format: formatTemplate(key, fallback: fallback), locale: activeLocale, arguments: args)
    }

    /// Returns a resolved Objective-C/Foundation format string suitable for formatting off the main thread.
    static func resolvedFormatTemplate(_ key: String, fallback: String) -> String {
        formatTemplate(key, fallback: fallback)
    }

    /// Converted templates by key, for the active table. Cards format their labels ("12m left")
    /// every time they redraw; the nine replacements per call showed up in main-thread samples
    /// on an Apple TV.
    private static let formatTemplates = NSCache<NSString, NSString>()

    private static func formatTemplate(_ key: String, fallback: String) -> String {
        let cacheKey = (key + "\u{1}" + fallback) as NSString
        if let cached = formatTemplates.object(forKey: cacheKey) { return cached as String }
        var template = string(key, fallback: fallback)
        for index in 1...9 {
            // Keep positional indices so translators can reorder arguments for
            // languages whose grammar requires it. Foundation accepts `%1$@`
            // for objects, while Android's `%1$s` is not a valid Swift object
            // conversion specifier.
            template = template.replacingOccurrences(of: "%\(index)$s", with: "%\(index)$@")
        }
        formatTemplates.setObject(template as NSString, forKey: cacheKey)
        return template
    }

    /// Localized *display* label for stored settings option values.
    /// Storage stays English (e.g. `"Modern"`) so preferences keep working.
    static func optionLabel(_ stored: String) -> String {
        switch stored {
        case "System":
            return string("tvos_common_system", fallback: "System")
        case "None":
            return string("action_none", fallback: "None")
        case "Off":
            return string("tvos_common_off", fallback: "Off")
        case "On":
            return string("tvos_common_on", fallback: "On")
        case "Auto":
            return string("tvos_settings_option_auto", fallback: "Auto")
        case "Modern":
            return string("tvos_settings_option_modern", fallback: "Modern")
        case "Compact":
            return string("tvos_settings_option_compact", fallback: "Compact")
        case "Grid View":
            return string("tvos_settings_option_grid_view", fallback: "Grid View")
        case "Desktop":
            return string("tvos_settings_option_desktop", fallback: "Desktop")
        case "TV App":
            return string("tvos_settings_option_tv_app", fallback: "TV App")
        case "Search":
            return string("nav_search", fallback: "Search")
        case "Home":
            return string("nav_home", fallback: "Home")
        case "Library":
            return string("nav_library", fallback: "Library")
        case "Default":
            return string("tvos_settings_option_default", fallback: "Default")
        case "Streaming Style":
            return string("layout_cw_sort_streaming", fallback: "Streaming Style")
        case "Separate Upcoming Row":
            return string("layout_cw_sort_separate_upcoming", fallback: "Separate Upcoming Row")
        case "Recently watched":
            return string("tvos_settings_option_recently_watched", fallback: "Recently watched")
        case "Release order":
            return string("tvos_settings_option_release_order", fallback: "Release order")
        case "Next up":
            return string("tvos_settings_option_next_up", fallback: "Next up")
        case "Highest":
            return string("tvos_settings_option_highest", fallback: "Highest")
        case "Smallest":
            return string("tvos_settings_option_smallest", fallback: "Smallest")
        case "On start/stop":
            return string("tvos_settings_option_on_start_stop", fallback: "On start/stop")
        case "Always":
            return string("tvos_settings_option_always", fallback: "Always")
        case "Conservative":
            return string("tvos_settings_option_conservative", fallback: "Conservative")
        case "Medium":
            return string("tvos_settings_option_medium", fallback: "Medium")
        case "Large":
            return string("tvos_settings_option_large", fallback: "Large")
        case "Max":
            return string("tvos_settings_option_max", fallback: "Max")
        case "Strip":
            return string("tvos_settings_option_strip", fallback: "Strip")
        case "Scale":
            return string("tvos_settings_option_scale", fallback: "Scale")
        case "Force":
            return string("tvos_settings_option_force", fallback: "Force")
        case "Movie":
            return string("type_movie", fallback: "Movie")
        case "TV", "Series":
            return string("type_series", fallback: "Series")
        case "Built-in":
            return string("tvos_settings_option_built_in", fallback: "Built-in")
        case "Top":
            return string("tvos_settings_option_top", fallback: "Top")
        case "Bottom":
            return string("tvos_settings_option_bottom", fallback: "Bottom")
        case "Quality":
            return string("tvos_settings_option_quality", fallback: "Quality")
        case "Size":
            return string("tvos_settings_option_size", fallback: "Size")
        case "Name":
            return string("tvos_settings_option_name", fallback: "Name")
        case "Focused Only", "focused":
            return string("tvos_settings_option_focused_only", fallback: "Focused Only")
        case "Hidden", "hidden":
            return string("tvos_settings_option_hidden", fallback: "Hidden")
        case "Sharp (0pt)":
            return string("tvos_settings_option_sharp", fallback: "Sharp (0pt)")
        case "Subtle (8pt)":
            return string("tvos_settings_option_subtle", fallback: "Subtle (8pt)")
        case "Classic (16pt)":
            return string("tvos_settings_option_classic", fallback: "Classic (16pt)")
        case "Rounded (22pt)":
            return string("tvos_settings_option_rounded", fallback: "Rounded (22pt)")
        case "Pill (28pt)":
            return string("tvos_settings_option_pill", fallback: "Pill (28pt)")
        case "Small":
            return string("tvos_settings_option_small", fallback: "Small")
        case "Wide":
            return string("tvos_settings_option_wide", fallback: "Wide")
        case "Full":
            return string("tvos_settings_option_full", fallback: "Full")
        case "Tall":
            return string("tvos_settings_option_tall", fallback: "Tall")
        case "Tight":
            return string("tvos_settings_option_tight", fallback: "Tight")
        case "Loose":
            return string("tvos_settings_option_loose", fallback: "Loose")
        case "Regular":
            return string("tvos_settings_option_regular", fallback: "Regular")
        case "Semibold":
            return string("tvos_settings_option_semibold", fallback: "Semibold")
        case "Match Details":
            return string("tvos_settings_option_match_details", fallback: "Match Details")
        case "Classic":
            return string("tvos_settings_search_style_classic", fallback: "Classic")
        case "Native":
            return string("tvos_settings_search_style_native", fallback: "Native")
        case "Grid":
            return string("tvos_settings_search_style_grid", fallback: "Grid")
        case "All":
            return string("action_all", fallback: "All")
        case "Software Host":
            return string("tvos_settings_option_software_host", fallback: "Software Host")
        case "Native Pipeline":
            return string("tvos_settings_option_native_pipeline", fallback: "Native Pipeline")
        case "Custom":
            return string("subtitle_style_custom", fallback: "Custom")
        case "Large Text":
            return string("subtitle_style_large_text", fallback: "Large Text")
        case "Outline Text":
            return string("subtitle_style_outline_text", fallback: "Outline Text")
        case "Solid Black":
            return string("subtitle_style_solid_black", fallback: "Solid Black")
        case "Transparent Background":
            return string("subtitle_style_transparent_bg", fallback: "Transparent Background")
        case "Yellow on Black":
            return string("subtitle_style_yellow_on_black", fallback: "Yellow on Black")
        case "Featured Card & Posters":
            return string("tvos_settings_topshelf_style_featured_cards", fallback: "Featured Card & Posters")
        case "Just Carousel":
            return string("tvos_settings_topshelf_style_carousel_details", fallback: "Just Carousel")
        case "Landscape Posters":
            return string("tvos_settings_topshelf_style_rows", fallback: "Landscape Posters")
        case "Posters":
            return string("tvos_settings_topshelf_style_posters", fallback: "Posters")
        default:
            return stored
        }
    }

    /// The catalog tag of the language in use: the one asked for, or the best match for the system's.
    private static func tableTag(for languageTag: String?, in tags: Set<String>) -> String {
        if let languageTag, tags.contains(languageTag) { return languageTag }
        guard let preferred = Locale.preferredLanguages.first else { return "en" }
        return resolveCatalogTag(for: preferred, in: tags)
    }

    private static func resolveCatalogTag(for preferred: String, in tags: Set<String>) -> String {
        let preferred = preferred.replacingOccurrences(of: "_", with: "-")
        if tags.contains(preferred) { return preferred }
        // Try language-region variants used by Android.
        let lower = preferred.lowercased()
        if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower == "zh-hk" {
            return "zh-TW"
        }
        if lower.hasPrefix("zh") {
            return "zh-CN"
        }
        if lower.hasPrefix("pt-br") || lower == "pt-br" {
            return "pt-BR"
        }
        if lower.hasPrefix("pt") {
            return "pt-PT"
        }
        if lower.hasPrefix("es-419") || lower.hasPrefix("es-mx") || lower.hasPrefix("es-ar")
            || lower.hasPrefix("es-co") || lower.hasPrefix("es-cl") {
            return "es-419"
        }
        if lower.hasPrefix("nb") || lower.hasPrefix("nn") || lower.hasPrefix("no") {
            return "no"
        }
        if lower.hasPrefix("id") || lower.hasPrefix("in") {
            return "in"
        }
        if lower.hasPrefix("he") || lower.hasPrefix("iw") {
            return "he"
        }
        if lower.hasPrefix("sr") {
            return "sr-Latn"
        }
        let lang = String(preferred.split(separator: "-").first ?? Substring(preferred))
        if tags.contains(lang) { return lang }
        // Indonesian stored as "in" in Android resources.
        if lang == "id", tags.contains("in") { return "in" }
        return "en"
    }

    /// The catalog's languages, with only the tables of English and the language in use decoded:
    /// nothing reads the others.
    private struct Catalog: DecodableWithConfiguration {
        private struct LanguageKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        var tags: Set<String> = []
        var tables: [String: [String: String]] = [:]

        init() {}

        init(from decoder: Decoder, configuration languageTag: String?) throws {
            let container = try decoder.container(keyedBy: LanguageKey.self)
            tags = Set(container.allKeys.map(\.stringValue))
            for tag in ["en", L10n.tableTag(for: languageTag, in: tags)] where tables[tag] == nil {
                tables[tag] = try container.decodeIfPresent([String: String].self, forKey: LanguageKey(stringValue: tag))
            }
        }
    }

    private static func loadCatalog(languageTag: String?) -> Catalog {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "AppLanguageCatalog", withExtension: "json"),
            Bundle.main.url(forResource: "AppLanguageCatalog", withExtension: "json", subdirectory: "Resources"),
        ]
        for url in candidates.compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(Catalog.self, from: data, configuration: languageTag) {
                return decoded
            }
        }
        return Catalog()
    }
}

// MARK: - SwiftUI helpers

private struct AppLocaleKey: EnvironmentKey {
    static let defaultValue: Locale = AppLocaleManager.shared.locale
}

extension EnvironmentValues {
    var appLocale: Locale {
        get { self[AppLocaleKey.self] }
        set { self[AppLocaleKey.self] = newValue }
    }
}

extension View {
    /// Applies the selected app language locale and forces redraw on change.
    func appliesAppLocale() -> some View {
        modifier(AppLocaleViewModifier())
    }
}

private struct AppLocaleViewModifier: ViewModifier {
    @ObservedObject private var manager = AppLocaleManager.shared
    @ObservedObject private var fontManager = AppFontManager.shared

    func body(content: Content) -> some View {
        content
            .environment(\.locale, manager.locale)
            .environment(\.layoutDirection, layoutDirection(for: manager.language))
            .environment(\.appLocale, manager.locale)
            .id("\(manager.revision)-\(fontManager.revision)")
    }

    private func layoutDirection(for language: AppLanguage) -> LayoutDirection {
        switch language {
        case .arabic, .hebrew:
            return .rightToLeft
        case .system:
            return Locale.Language(identifier: Locale.preferredLanguages.first ?? "en").characterDirection == .rightToLeft
                ? .rightToLeft
                : .leftToRight
        default:
            return .leftToRight
        }
    }
}

// MARK: - AppFont

/// Typefaces available for the app UI, matching Android TV font selection plus native options.
enum AppFont: String, CaseIterable, Identifiable, Hashable {
    case inter = "Inter"
    case system = "System"
    case rounded = "Rounded"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .inter: return "Inter"
        case .system: return L10n.string("tvos_settings_font_system_sf", fallback: "System (San Francisco)")
        case .rounded: return L10n.string("tvos_settings_font_system_rounded", fallback: "System (Rounded)")
        }
    }

    static func fromStored(_ value: String?) -> AppFont {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return .inter
        }
        return AppFont(rawValue: value) ?? (value.caseInsensitiveCompare("system") == .orderedSame ? .system : .inter)
    }
}

final class AppFontManager: ObservableObject {
    static let shared = AppFontManager()
    static let storageKey = SettingsKey.font

    @Published private(set) var currentFont: AppFont
    @Published private(set) var revision: UInt = 0

    private init() {
        let stored = ProfileSettings.current.string(forKey: Self.storageKey)
            ?? UserDefaults.standard.string(forKey: Self.storageKey)
        currentFont = AppFont.fromStored(stored)
    }

    func setFont(_ next: AppFont, persist: Bool = true) {
        let previous = currentFont
        if persist {
            ProfileSettings.current.set(next.rawValue, forKey: Self.storageKey)
            UserDefaults.standard.set(next.rawValue, forKey: Self.storageKey)
            ProfileSettings.notifySettingsChanged()
        }
        guard next != previous || persist else { return }
        currentFont = next
        revision &+= 1
    }

    func reloadFromProfileStore() {
        let stored = ProfileSettings.current.string(forKey: Self.storageKey)
        setFont(AppFont.fromStored(stored), persist: false)
    }

    func font(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        switch currentFont {
        case .inter:
            return Self.inter(size: size, weight: weight)
        case .system:
            return .system(size: size, weight: weight, design: design == .default ? .default : design)
        case .rounded:
            return .system(size: size, weight: weight, design: .rounded)
        }
    }

    /// Inter at `weight`. The bundled font is a single variable font whose only
    /// PostScript name is "Inter-Regular"; its Medium, SemiBold and Bold styles
    /// have no names of their own, so asking for "Inter-Bold" found nothing and
    /// fell back to another font at regular weight. Set the weight axis instead.
    private static func inter(size: CGFloat, weight: Font.Weight) -> Font {
        let key = "\(size)|\(interWeight(for: weight))"
        if let cached = interCache[key] { return cached }
        let font = Font(interUIFont(size: size, weight: weight) as CTFont)
        interCache[key] = font
        return font
    }

    static func interUIFont(size: CGFloat, weight: Font.Weight) -> UIFont {
        let descriptor = UIFontDescriptor(fontAttributes: [
            .name: "Inter-Regular",
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtAxis: interWeight(for: weight)]
        ])
        return UIFont(descriptor: descriptor, size: size)
    }

    /// The weight axis of a variable font, 'wght'.
    static let wghtAxis = 0x7767_6874

    private static var interCache: [String: Font] = [:]

    /// Inter's weight-axis value for a SwiftUI weight (100 Thin ... 900 Black).
    static func interWeight(for weight: Font.Weight) -> CGFloat {
        switch weight {
        case .ultraLight: return 200
        case .thin: return 100
        case .light: return 300
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        case .heavy: return 800
        case .black: return 900
        default: return 400
        }
    }
}

extension Font {
    static func appFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        AppFontManager.shared.font(size: size, weight: weight, design: design)
    }

    static func appFont(_ weightName: String, size: CGFloat) -> Font {
        let weight: Font.Weight
        switch weightName.lowercased() {
        case "bold", "heavy", "black": weight = .bold
        case "semibold", "semi-bold": weight = .semibold
        case "medium": weight = .medium
        default: weight = .regular
        }
        return AppFontManager.shared.font(size: size, weight: weight)
    }
}
