import SwiftUI
import UIKit

/// One row of Settings as the phone draws it. The television's own rows describe themselves with it, so the phone
/// has the same groups, values and choices, and what can't be used now is off there too.
struct PhoneSetting: Equatable {
    enum Kind: String { case group, toggle, option, stepper, text, action, page, info, note, colors, icons }

    struct Option: Equatable {
        let id: String
        let name: String
        var color: String?
        var asset: String?
    }

    let kind: Kind
    var title: String
    var subtitle = ""
    var value = ""
    var isOn = false
    var picked = ""
    var options: [Option] = []
    var isEnabled = true
    var symbol: String?
    var asset: String?
    var isGlyph = false
    /// The page it opens.
    var page: String?
    /// Nil where the order can't be changed.
    var canMoveUp: Bool?
    var canMoveDown: Bool?
    var children: [PhoneSetting] = []
    /// "flip", "up", "down", "+", "-" or the option's id.
    var act: (String) -> Void = { _ in }

    static func == (a: Self, b: Self) -> Bool {
        a.kind == b.kind && a.title == b.title && a.subtitle == b.subtitle && a.value == b.value && a.isOn == b.isOn && a.picked == b.picked
            && a.options == b.options && a.isEnabled == b.isEnabled && a.symbol == b.symbol && a.asset == b.asset && a.page == b.page
            && a.canMoveUp == b.canMoveUp && a.canMoveDown == b.canMoveDown && a.children == b.children
    }
}

struct PhoneSettingsKey: PreferenceKey {
    static let defaultValue: [PhoneSetting] = []
    static func reduce(value: inout [PhoneSetting], nextValue: () -> [PhoneSetting]) { value += nextValue() }
}

private struct PhoneSettingsFlag: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// These rows are for the phone. They are never seen, so they aren't drawn either.
    var phoneSettings: Bool {
        get { self[PhoneSettingsFlag.self] }
        set { self[PhoneSettingsFlag.self] = newValue }
    }
}

private struct PhoneSettingReport: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone
    @Environment(\.isEnabled) private var isEnabled
    let make: () -> PhoneSetting

    func body(content: Content) -> some View {
        if isForPhone {
            Color.clear.frame(width: 1, height: 1).preference(key: PhoneSettingsKey.self, value: [setting])
        } else {
            content
        }
    }

    private var setting: PhoneSetting {
        var setting = make()
        setting.isEnabled = setting.isEnabled && isEnabled
        // As on the television, where a switch that can't be used shows off.
        if setting.kind == .toggle, !setting.isEnabled { setting.isOn = false }
        return setting
    }
}

extension View {
    func phoneSetting(_ make: @escaping () -> PhoneSetting) -> some View { modifier(PhoneSettingReport(make: make)) }

    /// The rows inside open a page.
    func phoneSettingsPage(_ place: String) -> some View {
        transformPreference(PhoneSettingsKey.self) { rows in for index in rows.indices { rows[index].page = place } }
    }

    /// The rows inside belong together under a heading.
    func phoneSettingsGroup(_ title: String, _ subtitle: String = "") -> some View {
        transformPreference(PhoneSettingsKey.self) { rows in
            if !rows.isEmpty { rows = [PhoneSetting(kind: .group, title: title, subtitle: subtitle, children: rows)] }
        }
    }
}

/// The page of Settings that the phone has open. It lives out of sight from the moment it is opened there until it is left.
@MainActor
final class PhoneSettings {
    static let shared = PhoneSettings()
    static let pagePrefix = "page."

    /// What the television opens over Settings and the phone as another page.
    enum Sheet: String {
        case tmdb, mdbList, anime

        init?(place: String) {
            guard place.hasPrefix("sheet."), let sheet = Self(rawValue: String(place.dropFirst(6))) else { return nil }
            self = sheet
        }

        var place: String { "sheet." + rawValue }

        var head: (title: String, subtitle: String, symbol: String) {
            switch self {
            case .tmdb: (L10n.string("settings_tmdb_enrichment_title", fallback: "TMDB Enrichment"), L10n.string("settings_tmdb_enrichment_subtitle", fallback: "Metadata enrichment controls"), "film")
            case .mdbList: (L10n.string("settings_mdblist_ratings_page_title", fallback: "MDBList Ratings"), L10n.string("settings_mdblist_ratings_page_subtitle", fallback: "External ratings providers"), "star")
            case .anime: (L10n.string("settings_anime_integrations", fallback: "Anime Integrations"), L10n.string("settings_anime_integrations_subtitle", fallback: "AniList and MyAnimeList"), "sparkles.tv")
            }
        }
    }

    /// Settings as the app shows them, with only the rows of a page.
    var make: ((_ place: String) -> AnyView)?
    private(set) var place: String?
    private var store: UserDefaults?
    private var host: UIHostingController<AnyView>?
    private var rows: [PhoneSetting]?
    private var known: [String: PhoneSetting] = [:]
    private var leaves: Task<Void, Never>?

    /// - Parameter place: a category, or `pagePrefix` and a page of it. Nil when the phone shows something else.
    func show(_ place: String?) {
        leaves?.cancel()
        if place != nil {
            // The phone asks every two seconds; one that is gone doesn't say goodbye.
            leaves = Task {
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { PhoneSettings.shared.show(nil) }
            }
        }
        // The settings are those of the profile that is on: another one gets a page of its own.
        let store = ProfileSettings.current
        guard place != self.place || place != nil && store !== self.store else { return }
        self.store = store
        host?.view.removeFromSuperview()
        host = nil
        rows = nil
        known = [:]
        self.place = place
        guard let place, let make, let window = PhonePresses.window else { return }
        let page = make(place)
            .defaultAppStorage(store)
            .environment(\.phoneSettings, true)
            .onPreferenceChange(PhoneSettingsKey.self) { rows in
                MainActor.assumeIsolated {
                    guard PhoneSettings.shared.place == place else { return }
                    PhoneSettings.shared.rows = rows
                    PhoneRemote.shared.tellSettings()
                }
            }
        let host = UIHostingController(rootView: AnyView(page))
        host.view.frame = CGRect(x: 0, y: 0, width: 1300, height: 1000)
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        host.view.alpha = 0
        window.insertSubview(host.view, at: 0)
        self.host = host
    }

    // MARK: To the phone

    func tell(_ say: (String, Any) -> Void) {
        guard let place, let rows else { return }
        known = [:]
        var lines: [[String: Any]] = []
        add(rows, under: place, to: &lines)
        let head = Self.head(of: place)
        // A message for the phone holds at most 64 KB.
        var parts: [[[String: Any]]] = [[]], size = 0
        for line in lines {
            let length = (try? JSONSerialization.data(withJSONObject: line).count) ?? 0
            if size + length > 30_000 { parts.append([]); size = 0 }
            parts[parts.count - 1].append(line)
            size += length
        }
        var at = 0
        for (index, part) in parts.enumerated() {
            say("set:\(index)", ["c": place, "at": at, "of": lines.count, "l": part, "t": head.title, "s": head.subtitle, "p": head.symbol] as [String: Any])
            at += part.count
        }
    }

    private static func head(of place: String) -> (title: String, subtitle: String, symbol: String) {
        if let head = Sheet(place: place)?.head { return (head.title, head.subtitle, PhoneStreams.shared.symbol(head.symbol)) }
        if let leaf = leaf(of: place) { return (leaf.title, leaf.subtitle, PhoneStreams.shared.symbol(leaf.iconName)) }
        guard let category = SettingsCategory(rawValue: place) else { return ("", "", "") }
        return (category.title, category.subtitle, PhoneStreams.shared.symbol(category.iconName))
    }

    static func leaf(of place: String) -> SettingsLeaf? {
        place.hasPrefix(pagePrefix) ? SettingsLeaf(rawValue: String(place.dropFirst(pagePrefix.count))) : nil
    }

    private func add(_ rows: [PhoneSetting], under path: String, to lines: inout [[String: Any]]) {
        for row in rows {
            var id = PhonePlayer.mark(path + "|" + row.title), number = 0
            while known[id] != nil { number += 1; id = PhonePlayer.mark("\(path)|\(row.title)|\(number)") }
            known[id] = row
            var line: [String: Any] = ["i": id, "k": row.kind.rawValue, "n": Self.told(row.title, 90)]
            if !row.subtitle.isEmpty { line["s"] = Self.told(row.subtitle, 320) }
            if !row.value.isEmpty { line["v"] = Self.told(row.value, 160) }
            if !row.isEnabled { line["off"] = true }
            if row.kind == .toggle { line["o"] = row.isOn }
            if let symbol = row.symbol { line["p"] = PhoneStreams.shared.symbol(symbol) }
            if let asset = row.asset { line["p"] = PhoneStreams.shared.asset(asset, isGlyph: row.isGlyph) }
            if let page = row.page { line["to"] = page }
            if let up = row.canMoveUp, let down = row.canMoveDown { line["m"] = [up, down] }
            if !row.options.isEmpty {
                line["l"] = row.options.map { option in
                    var one: [String: Any] = ["i": option.id, "n": Self.told(option.name, 80)]
                    if option.id == row.picked { one["on"] = true }
                    if let color = option.color { one["c"] = color }
                    if let asset = option.asset { one["p"] = PhoneStreams.shared.asset(asset, isGlyph: false) }
                    return one
                }
            }
            lines.append(line)
            if row.kind == .group { add(row.children, under: path + "|" + row.title, to: &lines); lines.append(["k": "end"]) }
        }
    }

    /// Without addresses: they may hold a key.
    private static func told(_ text: String, _ most: Int) -> String {
        let text = text.contains("://") ? text.split(separator: " ").map { $0.contains("://") ? URL(string: String($0))?.host ?? "…" : String($0) }.joined(separator: " ") : text
        return text.count > most ? text.prefix(most) + "…" : text
    }

    /// What the search found, each with the page it is on.
    static func found(_ query: String) -> [[String: Any]] {
        let index = SettingsSearchIndex.shared
        return SettingsSearchEngine.results(for: query, in: index).prefix(40).compactMap { result in
            guard let place = place(of: result.entry) else { return nil }
            return ["n": told(result.entry.localizedTitle, 90), "s": told(result.entry.localizedSubtitle ?? "", 200), "w": result.path.joined(separator: " › "), "c": place]
        }
    }

    static func place(of entry: SettingsSearchEntry) -> String? {
        if let leaf = entry.settingsLeaf, let route = SettingsLeaf.classicRoute(to: leaf), route.pages.allSatisfy(\.isListed) { return pagePrefix + leaf.rawValue }
        return entry.settingsCategory?.rawValue
    }

    // MARK: From the phone

    /// - Returns: the setting to open on the television, for what has a window of its own.
    func act(_ way: String, on id: String) -> SettingsSearchEntry?? {
        guard let place, let row = known[id], row.isEnabled else { return .some(nil) }
        switch row.kind {
        case .toggle where way == "flip", .stepper where way == "+" || way == "-": row.act(way)
        case _ where way == "up" && row.canMoveUp == true || way == "down" && row.canMoveDown == true: row.act(way)
        case .option, .colors, .icons: if row.options.contains(where: { $0.id == way }) { row.act(way) }
        case .action where place == SettingsCategory.whatsNew.rawValue: row.act("")
        case .action, .text:
            let entries = SettingsSearchIndex.shared.entries.filter { $0.localizedTitle == row.title }
            let leaf = Self.leaf(of: place)
            // One that the search doesn't know: at least the page that has it.
            return entries.first { leaf != nil ? $0.settingsLeaf == leaf : $0.category == place } ?? entries.first
                ?? SettingsSearchIndex.shared.entries.first { leaf != nil ? $0.settingsLeaf == leaf : $0.category == (Sheet(place: place) == nil ? place : SettingsCategory.integrations.rawValue) }
        default: break
        }
        return .some(nil)
    }
}

/// Keeps the way to Settings of the profile that is signed in now.
struct PhoneSettingsSource: View {
    @EnvironmentObject private var updates: ReleaseUpdateService
    @EnvironmentObject private var atvloadly: AtvloadlyService
    @EnvironmentObject private var announcements: AnnouncementService
    let who: (name: String, avatar: String)
    let make: (String) -> AnyView

    var body: some View {
        let _ = { PhoneMenu.shared.who = who }()
        // Out of the app's own screens a page gets nothing by itself.
        let _ = { PhoneSettings.shared.make = { AnyView(make($0).environmentObject(updates).environmentObject(atvloadly).environmentObject(announcements)) } }()
        Color.clear
    }
}

extension Color {
    /// For a page: "#54cc78".
    var phoneHex: String {
        var red: CGFloat = 1, green: CGFloat = 1, blue: CGFloat = 1, alpha: CGFloat = 1
        UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02x%02x%02x", Int(min(max(red, 0), 1) * 255), Int(min(max(green, 0), 1) * 255), Int(min(max(blue, 0), 1) * 255))
    }
}
