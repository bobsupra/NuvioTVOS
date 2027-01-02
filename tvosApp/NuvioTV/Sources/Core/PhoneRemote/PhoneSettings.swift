import SwiftUI
import UIKit

/// One row of Settings as the phone draws it. The television's own rows describe themselves with it, so the phone
/// has the same groups, values and choices, and what can't be used now is off there too.
struct PhoneSetting: Equatable {
    /// `window` is what the television opens over the page, `question` what it asks there and `head` its title.
    /// `picks` are options of which any number can be on, each a `chip` on the television, and `code` is one to be typed in elsewhere.
    enum Kind: String { case group, toggle, option, stepper, text, action, page, info, note, colors, icons, picks, chip, code, heading, head, window, question, log }

    struct Option: Equatable {
        let id: String
        let name: String
        var color: String?
        var asset: String?
        var picture: URL?
        /// Of `picks`.
        var isOn = false
        var isRed = false
        var isCancel = false
    }

    /// What can be written in a row.
    struct Field: Equatable {
        enum Keys: String { case text, url, number }
        var text = ""
        var hint = ""
        /// What is in it stays on the television.
        var isSecret = false
        var keys = Keys.text
        static let prefix = "text:"

        /// What the phone sent for it.
        static func written(_ way: String) -> String? { way.hasPrefix(prefix) ? String(way.dropFirst(prefix.count)) : nil }
    }

    let kind: Kind
    var title: String
    var subtitle = ""
    var value = ""
    /// The phone gets the whole value, an address too, and copies it.
    var isForCopying = false
    var isOn = false
    var picked = ""
    var options: [Option] = []
    var isEnabled = true
    var symbol: String?
    var asset: String?
    var picture: URL?
    var isGlyph = false
    /// The page it opens.
    var page: String?
    /// Nil where the order can't be changed.
    var canMoveUp: Bool?
    var canMoveDown: Bool?
    var children: [PhoneSetting] = []
    var field: Field?
    /// Opened on the phone itself.
    var link: URL?
    /// With its QR code, as the television shows it, for one more device.
    var isLinkAsCode = false
    /// How the television colors it.
    enum Tone: String { case good, bad, warning }
    var tone: Tone?
    /// What holding Select offers on the television.
    var more: [Option] = []
    /// What it opens is for the television's screen: a press does it there, or only shows the row there. The phone has the profiles itself.
    enum Television { case does, shows, profiles }
    var television: Television?

    /// A text without its Markdown.
    static func plain(_ text: String) -> String {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? text
    }

    /// "flip", "up", "down", "+", "-", the option's id, "no" to a question without one for it, or `Field.prefix` and what was written.
    var act: (String) -> Void = { _ in }

    static func == (a: Self, b: Self) -> Bool {
        a.kind == b.kind && a.title == b.title && a.subtitle == b.subtitle && a.value == b.value && a.isForCopying == b.isForCopying && a.isOn == b.isOn && a.picked == b.picked
            && a.options == b.options && a.isEnabled == b.isEnabled && a.symbol == b.symbol && a.asset == b.asset && a.page == b.page
            && a.canMoveUp == b.canMoveUp && a.canMoveDown == b.canMoveDown && a.children == b.children && a.field == b.field && a.link == b.link && a.isLinkAsCode == b.isLinkAsCode && a.tone == b.tone
            && a.more == b.more && a.picture == b.picture && a.television == b.television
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
    private var lastAsked = Date.distantPast
    /// The row that was pressed last, and the names of the open windows that have none of their own: those of the rows that opened them.
    private var pressed = ""
    private var names: [String] = []

    /// The phone that had the page doesn't ask for it any more, which it does every two seconds.
    func lose() {
        // A page on the web that was opened from here stops this one meanwhile, and what waits for it has to go on waiting.
        guard isUsedOnTheWeb, lastAsked.timeIntervalSinceNow > -600 else { return show(nil) }
        leaves?.cancel()
        leaves = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { lose() }
        }
    }

    private var isUsedOnTheWeb: Bool {
        func has(_ rows: [PhoneSetting]) -> Bool { rows.contains { $0.link != nil || has($0.children) } }
        return has(windows.last?.children ?? rows ?? [])
    }

    /// - Parameter place: a category, or `pagePrefix` and a page of it. Nil when the phone shows something else.
    func show(_ place: String?) {
        leaves?.cancel()
        if place != nil {
            lastAsked = .now
            leaves = Task {
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { lose() }
            }
        }
        // The settings are those of the profile that is on: another one gets a page of its own.
        let store = ProfileSettings.current
        guard place != self.place || place != nil && store !== self.store else { return }
        self.store = store
        if let host {
            // Its windows close first: some save what was set in them as they do.
            for window in windows.reversed() { window.act("") }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                host.view.removeFromSuperview()
            }
        }
        host = nil
        rows = nil
        known = [:]
        (pressed, names) = ("", [])
        self.place = place
        guard let place, let make, let window = PhonePresses.window else { return }
        weak var shown: UIHostingController<AnyView>?
        let page = make(place)
            .defaultAppStorage(store)
            .environment(\.phoneSettings, true)
            .onPreferenceChange(PhoneSettingsKey.self) { rows in
                MainActor.assumeIsolated {
                    let settings = PhoneSettings.shared
                    guard settings.place == place, settings.host === shown else { return }
                    settings.rows = rows
                    let open = settings.windows.count
                    if open > settings.names.count { settings.names += Array(repeating: settings.pressed, count: open - settings.names.count) } else { settings.names.removeLast(settings.names.count - open) }
                    PhoneRemote.shared.tellSettings()
                }
            }
        let host = UIHostingController(rootView: AnyView(page))
        shown = host
        host.view.frame = CGRect(x: 0, y: 0, width: 1300, height: 1000)
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        host.view.alpha = 0
        window.insertSubview(host.view, at: 0)
        self.host = host
    }

    // MARK: Windows

    /// What is open over the page, outermost first.
    private var windows: [PhoneSetting] { Self.all(.window, in: rows ?? []) }

    private static func all(_ kind: PhoneSetting.Kind, in rows: [PhoneSetting]) -> [PhoneSetting] {
        rows.flatMap { ($0.kind == kind ? [$0] : []) + all(kind, in: $0.children) }
    }

    // MARK: To the phone

    func tell(_ say: (String, Any) -> Void) {
        guard let place, let rows else { return }
        known = [:]
        var lines: [[String: Any]] = []
        let windows = windows, inside = windows.last?.children ?? rows
        add(inside, under: ([place] + names).joined(separator: "|") + "|\(windows.count)", to: &lines)
        var head = Self.head(of: place)
        if let window = windows.last {
            head = (window.title.isEmpty ? names.last ?? "" : window.title, window.subtitle, "")
        }
        var question: [String: Any]?
        if let asked = Self.all(.question, in: rows).last {
            let id = "ask:" + PhonePlayer.mark(asked.title + "|\(windows.count)|" + asked.subtitle)
            known[id] = asked
            question = ["i": id, "t": Self.told(asked.title, 120), "s": Self.told(asked.subtitle, 900), "l": asked.options.map(Self.line)]
        }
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
            var page: [String: Any] = ["c": place, "at": at, "of": lines.count, "l": part, "t": head.title, "s": head.subtitle, "p": head.symbol, "w": windows.count]
            if let question { page["q"] = question }
            say("set:\(index)", page)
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

    private static func line(_ option: PhoneSetting.Option) -> [String: Any] {
        var one: [String: Any] = ["i": option.id, "n": told(option.name, 80)]
        if let color = option.color { one["c"] = color }
        if let asset = option.asset { one["p"] = PhoneStreams.shared.asset(asset, isGlyph: false) }
        if let picture = option.picture { one["p"] = PhoneStreams.shared.logo(picture) }
        if option.isOn { one["on"] = true }
        if option.isRed { one["red"] = true }
        if option.isCancel { one["no"] = true }
        return one
    }

    /// What follows a heading is a group of its own.
    private static func grouped(_ rows: [PhoneSetting]) -> [PhoneSetting] {
        guard rows.contains(where: { $0.kind == .heading }) else { return rows }
        var all: [PhoneSetting] = [], isOpen = false
        for row in rows {
            if row.kind == .heading {
                all.append(PhoneSetting(kind: .group, title: row.title, subtitle: row.subtitle))
                isOpen = true
            } else if isOpen, row.kind != .group {
                all[all.count - 1].children.append(row)
            } else {
                all.append(row)
                isOpen = false
            }
        }
        return all
    }

    private func add(_ rows: [PhoneSetting], under path: String, to lines: inout [[String: Any]]) {
        for row in Self.grouped(rows) where ![.window, .question, .head].contains(row.kind) {
            if row.kind == .note, (row.title + row.subtitle).allSatisfy(\.isWhitespace) { continue }
            // All that it had is a window.
            if row.kind == .group, !row.children.contains(where: { ![.window, .question, .head].contains($0.kind) }) { continue }
            var id = PhonePlayer.mark(path + "|" + row.title), number = 0
            while known[id] != nil { number += 1; id = PhonePlayer.mark("\(path)|\(row.title)|\(number)") }
            known[id] = row
            var line: [String: Any] = ["i": id, "k": (row.kind == .chip ? .toggle : row.kind).rawValue, "n": Self.told(row.title, row.kind == .note ? 2_000 : 90)]
            if !row.subtitle.isEmpty { line["s"] = Self.told(row.subtitle, row.kind == .note ? 4_000 : 320) }
            // The example in an empty field is the app's own.
            if !row.value.isEmpty { line["v"] = row.isForCopying || row.field?.text.isEmpty == true ? row.value : Self.told(row.value, row.kind == .info ? 600 : 160) }
            if row.kind == .log { line["v"] = Self.logged(row.value, isLive: row.isOn); line["o"] = row.isOn }
            if row.isForCopying { line["cp"] = true }
            if !row.isEnabled { line["off"] = true }
            if [.toggle, .chip].contains(row.kind) { line["o"] = row.isOn }
            if row.kind == .chip { line["c"] = true }
            if let symbol = row.symbol { line["p"] = PhoneStreams.shared.symbol(symbol) }
            if let asset = row.asset { line["p"] = PhoneStreams.shared.asset(asset, isGlyph: row.isGlyph) }
            if let picture = row.picture { line["p"] = PhoneStreams.shared.logo(picture); line["pic"] = true }
            if let link = row.link { line["u"] = link.absoluteString }
            if row.isLinkAsCode, let link = row.link { line["qr"] = SettingsQRCode.picture(for: link.absoluteString)?.base64EncodedString() }
            if let tone = row.tone { line["tone"] = tone.rawValue }
            if let television = row.television { line["tv"] = television == .profiles ? "who" : true }
            if let field = row.field {
                // An address may hold a key as well.
                let isSecret = field.isSecret || field.text.contains("://")
                line["f"] = ["v": isSecret ? "" : field.text, "h": field.hint, "has": !field.text.isEmpty, "x": isSecret, "k": field.keys.rawValue] as [String: Any]
            }
            if !row.more.isEmpty { line["r"] = row.more.map(Self.line) }
            if let page = row.page { line["to"] = page }
            if let up = row.canMoveUp, let down = row.canMoveDown { line["m"] = [up, down] }
            if !row.options.isEmpty {
                line["l"] = row.options.map { option in
                    var one = Self.line(option)
                    if row.kind != .picks, option.id == row.picked { one["on"] = true }
                    return one
                }
            }
            lines.append(line)
            if row.kind == .group { add(row.children, under: path + "|" + row.title, to: &lines); lines.append(["k": "end"]) }
        }
    }

    /// Without addresses: they may hold a key.
    static func told(_ text: String, _ most: Int) -> String {
        let text = text.contains("://") ? text.replacing(/\S+:\/\/\S+/) { URL(string: String($0.output))?.host ?? "…" } : text
        return text.count > most ? text.prefix(most) + "…" : text
    }

    static let mostLines = 80

    /// As much of a log as a message takes: its end where that is the newest, else its start.
    static func logged(_ text: String, isLive: Bool) -> String {
        var lines: [String] = [], size = 0
        let all = text.components(separatedBy: "\n")
        for line in isLive ? all.reversed() : all {
            let line = told(line, 300)
            size += line.utf8.count
            guard size <= 16_000 else { break }
            lines.append(line)
        }
        return (isLive ? lines.reversed() : lines).joined(separator: "\n")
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

    enum Answer { case done, unknown, television(SettingsSearchEntry?) }

    /// - Parameter mayOpen: what is for the television's screen. Not from a phone that plays for itself.
    func act(_ way: String, on id: String, mayOpen: Bool = true) -> Answer {
        if way == "shut" {
            windows.last?.act("")
            return .done
        }
        // A row that isn't there any more: the phone has the new page in a moment.
        guard let place, let row = known[id], row.isEnabled else { return .done }
        pressed = row.title
        if let television = row.television {
            if television == .profiles { return .done }
            guard mayOpen else { return .unknown }
            if television == .shows { return .television(entry(for: row, on: place)) }
            row.act(way)
            return .television(nil)
        }
        switch row.kind {
        case .chip: row.act(way)
        case .toggle where way == "flip", .stepper where way == "+" || way == "-": row.act(way)
        case _ where way == "up" && row.canMoveUp == true || way == "down" && row.canMoveDown == true: row.act(way)
        case _ where row.more.contains { $0.id == way }: row.act(way)
        case .question where way == "no": row.act(way)
        case .option, .colors, .icons, .picks, .question: if row.options.contains(where: { $0.id == way }) { row.act(way) }
        case .text where way.hasPrefix(PhoneSetting.Field.prefix): row.act(way)
        case .action where way.isEmpty: row.act("")
        default: break
        }
        return .done
    }

    /// Where the television has it.
    private func entry(for row: PhoneSetting, on place: String) -> SettingsSearchEntry? {
        let entries = SettingsSearchIndex.shared.entries.filter { $0.localizedTitle == row.title }
        let leaf = Self.leaf(of: place)
        // One that the search doesn't know: at least the page that has it.
        return entries.first { leaf != nil ? $0.settingsLeaf == leaf : $0.category == place } ?? entries.first
            ?? SettingsSearchIndex.shared.entries.first { leaf != nil ? $0.settingsLeaf == leaf : $0.category == (Sheet(place: place) == nil ? place : SettingsCategory.integrations.rawValue) }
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
