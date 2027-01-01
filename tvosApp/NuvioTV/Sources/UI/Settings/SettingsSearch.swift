import SwiftUI

// MARK: - The list of settings

/// A page Settings opens from one of its categories: a sheet or full-screen page a search can
/// open. The presenting view carries `.settingsSearchPage(_:isPresented:)` for it.
enum SettingsSearchPage: String, CaseIterable, Codable, Sendable {
    case customPosters
    case cardDepth
    case streamList
    case streamBadges
    case trakt
    case simkl
    case mdbListAccount
    case weTrakr
    case tmdb
    case animeIntegrations
    case aniList
    case mal
    case kitsu
    case mdbList
    case settingsAssistant
    case customFonts
    case subtitlePresets
    case sideloadUpdates
    case usenetSettings
    case themeprint
}

/// One setting (or group of settings) a search finds, as `scripts/generate_settings_search_index.py`
/// read it from `SettingsView.swift`.
struct SettingsSearchEntry: Decodable, Hashable, Sendable, Identifiable {
    enum Kind: String, Decodable, Sendable {
        /// `info` is a value shown (a version, a status), not focusable: a search lands on its group.
        case toggle, option, choice, stepper, text, action, feature, group, info
    }

    /// The row a search lands on in an editor's place: the one that adds an item.
    struct Focus: Decodable, Hashable, Sendable {
        let title: String?
        let titleText: String
        let group: String?
        let groupText: String?

        var localizedTitle: String { SettingsSearchEntry.text(title, titleText) }
        var localizedGroup: String? { groupText.map { SettingsSearchEntry.text(group, $0) } }
    }

    let kind: Kind
    /// Localization key of the title; nil for a title that isn't translated.
    let title: String?
    let titleText: String
    let subtitle: String?
    let subtitleText: String?
    let group: String?
    let groupText: String?
    let category: String
    let pages: [SettingsSearchPage]
    /// For a switch: its settings key and default, to show it On or Off.
    let valueKey: String?
    let valueDefault: SettingsSearchValue?
    /// The switch can be flipped from the results: nothing else reacts to it or gates it.
    let quickToggle: Bool?
    /// The grouped Settings page (a `SettingsLeaf` case) the setting is placed on, and its
    /// section there. A setting on a page Settings opens has the place of what opens it.
    let leaf: String?
    let section: String?
    /// The editor of one item (a server, a collection) the setting is in, which a search
    /// can't open: it lands on `focus` (or the page) and says so.
    let editor: SettingsSearchPageInfo?
    let focus: Focus?
    /// Synonyms, abbreviations, and related terms that don't appear in the visible text.
    let keywords: [String]?

    var id: String {
        [kind.rawValue, title ?? titleText, group ?? "", category, pages.map(\.rawValue).joined(separator: ">"),
         editor?.title ?? editor?.titleText ?? "", focus?.groupText ?? ""]
            .joined(separator: "|")
    }

    var settingsCategory: SettingsCategory? { SettingsCategory(rawValue: category) }
    var settingsLeaf: SettingsLeaf? { leaf.flatMap(SettingsLeaf.init(rawValue:)) }
    var isAside: Bool { kind == .group || kind == .info }

    /// The title as the row shows it, in the app's language.
    var localizedTitle: String { Self.text(title, titleText) }
    var localizedSubtitle: String? { subtitleText.map { Self.text(subtitle, $0) } }
    var localizedGroup: String? { groupText.map { Self.text(group, $0) } }

    /// The title of the row that takes the focus: a feature card's is its Manage row, an
    /// editor's setting's the row that adds an item. A group and an info row have none.
    var anchorTitle: String? {
        if editor != nil { return focus?.localizedTitle }
        switch kind {
        case .group, .info: return nil
        case .feature: return L10n.format("tvos_settings_manage_feature", fallback: "Manage %@", localizedTitle)
        default: return localizedTitle
        }
    }

    /// The group of the row that takes the focus.
    var anchorGroup: String? {
        if editor != nil { return focus?.localizedGroup }
        return kind == .feature ? nil : localizedGroup
    }

    static func text(_ key: String?, _ fallback: String) -> String {
        guard let key else { return fallback }
        return L10n.string(key, fallback: fallback)
    }
}

/// A default value in the list: a switch's Bool or an option's text.
enum SettingsSearchValue: Decodable, Hashable, Sendable {
    case bool(Bool)
    case text(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let flag = try? container.decode(Bool.self) {
            self = .bool(flag)
        } else {
            self = .text(try container.decode(String.self))
        }
    }
}

/// The row that opens a page, for the page's name in a result's path.
struct SettingsSearchPageInfo: Decodable, Hashable, Sendable {
    let title: String?
    let titleText: String
    let kind: String?

    var localizedTitle: String { SettingsSearchEntry.text(title, titleText) }
}

/// `SettingsSearchIndex.json`, built from `SettingsView.swift` by
/// `scripts/generate_settings_search_index.py`.
struct SettingsSearchIndex: Decodable, Sendable {
    let entries: [SettingsSearchEntry]
    let pages: [String: SettingsSearchPageInfo]
    /// Titled rows in views a search doesn't open (one server's editor, a sign-in flow).
    let excluded: [String]

    static let shared: SettingsSearchIndex = load(from: .main) ?? SettingsSearchIndex(entries: [], pages: [:], excluded: [])

    static func load(from bundle: Bundle) -> SettingsSearchIndex? {
        guard let url = bundle.url(forResource: "SettingsSearchIndex", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SettingsSearchIndex.self, from: data)
    }

    init(entries: [SettingsSearchEntry], pages: [String: SettingsSearchPageInfo], excluded: [String]) {
        self.entries = entries
        self.pages = pages
        self.excluded = excluded
    }

    func pageInfo(_ page: SettingsSearchPage) -> SettingsSearchPageInfo? {
        pages[page.rawValue]
    }

    /// Where a result's setting is. A setting placed on a grouped Settings page: group › pages ›
    /// section, as the pages show them. Any other: its category. Then the pages a row opens,
    /// the editor of one item with the section it is opened from, and the group the setting is
    /// in, which a grouped page shows only on pages a row opens.
    func path(of entry: SettingsSearchEntry) -> [String] {
        var parts: [String] = []
        let route = entry.settingsLeaf.flatMap(SettingsPageGroup.route(to:))
        if let route {
            parts.append(route.group.title)
            parts += route.pages.map(\.title)
            if let section = entry.section {
                // A page draws its section headings in capitals.
                let heading = L10n.string(SettingsLeaf.sectionKey(section), fallback: section).uppercased()
                if heading != parts.last?.uppercased() { parts.append(heading) }
            }
        } else if let category = entry.settingsCategory {
            parts.append(category.title)
        }
        for page in entry.pages {
            if let info = pageInfo(page) { parts.append(info.localizedTitle) }
        }
        if let editor = entry.editor {
            // The page may already be named after the group the row is in.
            if let section = entry.focus?.localizedGroup, !parts.contains(section) { parts.append(section) }
            parts.append(editor.localizedTitle)
        }
        // A grouped page shows its groups as sections, so the group is named only for a setting
        // on a page a row opens or in an editor.
        if entry.kind != .group, route == nil || !entry.pages.isEmpty || entry.editor != nil,
           let group = entry.localizedGroup, parts.last != group {
            parts.append(group)
        }
        return parts
    }
}

// MARK: - Matching

/// What a search found, best first.
struct SettingsSearchResult: Identifiable, Hashable, Sendable {
    let entry: SettingsSearchEntry
    let path: [String]
    let score: Int

    var id: String { entry.id }
}

/// Matches a query against the settings: every word of the query must be found in a
/// setting's title, description, group, page or category, in the app's language or in
/// English. Case and diacritics don't count, and a longer word may be one letter off.
enum SettingsSearchEngine {
    static let maxResults = 60

    static func results(for query: String, in index: SettingsSearchIndex) -> [SettingsSearchResult] {
        let words = SearchText.words(query)
        guard !words.isEmpty else { return [] }
        var found: [SettingsSearchResult] = []
        for entry in index.entries {
            let path = index.path(of: entry)
            let fields = SearchFields(entry: entry, path: path)
            guard let score = fields.score(words) else { continue }
            found.append(SettingsSearchResult(entry: entry, path: path, score: score))
        }
        found.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            // A setting before its group or a value shown, then the shorter title.
            let lhsAside = $0.entry.isAside
            let rhsAside = $1.entry.isAside
            if lhsAside != rhsAside { return rhsAside }
            return $0.entry.localizedTitle.count < $1.entry.localizedTitle.count
        }
        return Array(found.prefix(maxResults))
    }

    /// A setting's searchable text, in words.
    struct SearchFields {
        let title: [String]
        let description: [String]
        let place: [String]
        let keywords: [String]
        let isAside: Bool

        init(entry: SettingsSearchEntry, path: [String]) {
            func both(_ key: String?, _ fallback: String?) -> String {
                guard let fallback else { return "" }
                let localized = SettingsSearchEntry.text(key, fallback)
                let english = key.map { L10n.englishString($0, fallback: fallback) } ?? fallback
                return localized == english ? localized : localized + " " + english
            }
            title = SearchText.words(both(entry.title, entry.titleText))
            description = SearchText.words(both(entry.subtitle, entry.subtitleText))
            place = SearchText.words(path.joined(separator: " ") + " " + both(entry.group, entry.groupText))
            keywords = SearchText.words((entry.keywords ?? []).joined(separator: " "))
            isAside = entry.isAside
        }

        /// The score of a match, or nil when one of the words isn't found.
        func score(_ words: [String]) -> Int? {
            var total = 0
            for (index, word) in words.enumerated() {
                var best = 0
                if title.first?.hasPrefix(word) == true, index == 0 {
                    // Groups and info rows tie with keyword matches so actionable settings rank ahead.
                    best = isAside ? 60 : 120
                } else if title.contains(where: { $0.hasPrefix(word) }) {
                    best = isAside ? 60 : 100
                } else if keywords.contains(where: { $0.hasPrefix(word) }) {
                    best = 60
                } else if description.contains(where: { $0.hasPrefix(word) }) {
                    best = 45
                } else if place.contains(where: { $0.hasPrefix(word) }) {
                    best = 35
                } else if word.count >= 3, (title + description + keywords).contains(where: { $0.contains(word) }) {
                    best = 25
                } else if word.count >= 5, (title + description + keywords).contains(where: { SearchText.oneOff(word, $0) }) {
                    best = 15
                }
                guard best > 0 else { return nil }
                total += best
            }
            return total
        }
    }
}

enum SearchText {
    /// Lowercased words without diacritics.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// `word` matches the start of `candidate` with one letter added, missing, swapped or changed.
    static func oneOff(_ word: String, _ candidate: String) -> Bool {
        let a = Array(word)
        let b = Array(candidate)
        for length in [a.count, a.count - 1, a.count + 1] where length > 0 && length <= b.count {
            if distance(a, Array(b.prefix(length))) <= 1 { return true }
        }
        return false
    }

    /// Edit distance, with swapped neighbours counting once.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }
}

// MARK: - Going to a setting

/// Takes Settings to a setting found by a search: the category is opened by Settings, the
/// pages by their presenters (`.settingsSearchPage`), and the row takes the focus itself
/// (`.settingsSearchAnchor`). When the row isn't shown (another setting hides it), the first
/// shown row of its group takes the focus instead, with a note.
@MainActor
final class SettingsSearchNavigator: ObservableObject {
    static let shared = SettingsSearchNavigator()

    /// A settings row: its title and the group it's in.
    struct Row: Hashable {
        let title: String
        let group: String?

        func matches(title other: String, group otherGroup: String?) -> Bool {
            title == other && (group == nil || group == otherGroup)
        }
    }

    struct Target: Equatable {
        let id = UUID()
        let entry: SettingsSearchEntry
        /// The row to focus; nil for a group, whose first shown row takes it.
        let row: Row?
        let group: String?
        var pages: [SettingsSearchPage] { entry.pages }
    }

    /// Where Settings is going; nil once a row has the focus.
    @Published private(set) var target: Target?
    /// The row asked to take the focus in the target's place.
    @Published private(set) var standIn: Row?
    /// The row just reached, outlined for a moment.
    @Published private(set) var highlighted: Row?
    /// A short note under the page: why the setting itself isn't there.
    @Published private(set) var notice: String?
    /// The last jump came from the results, so Back goes to them.
    @Published var returnsToResults = false
    /// A page the jump opened, asked to close: Back closed the one it opened inside it.
    @Published private(set) var closingPage: SettingsSearchPage?
    /// The setting just changed builds the Settings page again: the new page goes back to it.
    /// Nil once its row has the focus.
    @Published private(set) var settingToReturnTo: SettingsSearchEntry?
    /// Counts the returns: a row still asking for the focus for an earlier one leaves the new one alone.
    private(set) var returnCount = 0
    /// The new page is under tvOS's sidebar: as it closes, the category list takes the focus once, just
    /// after the row got it.
    var listWillTakeFocus = false
    /// Counts up when Back closed the pages the jump opened: Settings shows the results.
    @Published private(set) var resultsRequest = 0

    private var shown: [Row] = []
    /// The pages the jump opened, outermost first.
    private var openPages: [SettingsSearchPage] = []
    private var fallbackTask: Task<Void, Never>?
    private var highlightTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var pageCloseTask: Task<Void, Never>?
    private var landingTask: Task<Void, Never>?
    /// A target given up on too early: its row still takes the focus if it shows soon after.
    private var lateTarget: (target: Target, until: Date)?
    /// The row was reached and is about to take the focus: the rows stay unlocked till then.
    @Published private(set) var isLanding = false
    /// Counts up to ask every row on screen whether it's the one, as `onAppear` alone
    /// misses rows that were already there, or that tvOS showed before the jump began.
    @Published private(set) var checkRequest = 0
    private var recheckTask: Task<Void, Never>?

    /// How long the target's category may take to show its rows before the jump gives up.
    static let categoryWait: TimeInterval = 5
    /// How long a row given up on may still show and take the focus.
    static let lateWait: TimeInterval = 3

    var isNavigating: Bool { target != nil || standIn != nil || isLanding }

    /// A row that shows now may still be the one to focus.
    var isWaitingForRow: Bool {
        target != nil || (lateTarget.map { $0.until > Date() } ?? false)
    }

    func go(to entry: SettingsSearchEntry, returnsToResults: Bool = true) {
        fallbackTask?.cancel()
        let row = entry.anchorTitle.map { Row(title: $0, group: entry.anchorGroup) }
        let group = entry.editor != nil ? entry.focus?.localizedGroup
            : entry.kind == .group ? entry.localizedTitle : entry.localizedGroup
        shown = []
        standIn = nil
        notice = nil
        lateTarget = nil
        forgetPages()
        self.returnsToResults = returnsToResults
        target = Target(entry: entry, row: row, group: group)
        // The wait for the row starts once its category shows (`categoryShown`): a big
        // category, or Settings built again as the keyboard goes, can take a while.
        // A category already on screen never reports, so the jump gives up after a while.
        startWait(Self.categoryWait)
        askRowsAgain()
    }

    /// The setting with this title key is changing, and Settings is built again for it.
    func returnAfterRebuild(to title: String) {
        settingToReturnTo = WhatsNewSettings.searchEntry(title: title)
        returnCount += 1
    }

    func isReturning(_ count: Int) -> Bool {
        settingToReturnTo != nil && count == returnCount
    }

    func returned() {
        settingToReturnTo = nil
    }

    /// The rows on screen say whether they're the one, a few times while the page settles.
    private func askRowsAgain() {
        recheckTask?.cancel()
        recheckTask = Task { [weak self] in
            for delay in [0.25, 0.6, 1.2] as [TimeInterval] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.target != nil else { return }
                self.checkRequest &+= 1
            }
        }
    }

    /// A jump is on its way into `category`.
    func isGoing(into category: SettingsCategory) -> Bool {
        target?.entry.settingsCategory == category
    }

    /// The rows of `category` are on screen (it opened, or Settings was built again).
    func categoryShown(_ category: SettingsCategory) {
        guard let target, target.entry.settingsCategory == category else { return }
        // A group has no row of its own: its first row takes the focus sooner.
        startWait((target.row == nil ? 0.5 : 0.9) + 0.8 * Double(target.pages.count))
        askRowsAgain()
    }

    private func startWait(_ seconds: TimeInterval) {
        fallbackTask?.cancel()
        fallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.fallBack()
        }
    }

    /// A row is on screen. True when it's the one to focus.
    func rowShown(title: String, group: String?) -> Bool {
        let row = Row(title: title, group: group)
        guard let target else {
            // Given up on a moment ago: the row showed after all.
            guard let late = lateTarget, late.until > Date(), let wanted = late.target.row,
                  wanted.matches(title: title, group: group) else { return false }
            lateTarget = nil
            noticeTask?.cancel()
            notice = nil
            reached(row)
            return true
        }
        if let wanted = target.row, wanted.matches(title: title, group: group) {
            reached(row)
            if target.entry.editor != nil { showEditorNotice(for: target.entry) }
            return true
        }
        if !shown.contains(row) { shown.append(row) }
        return false
    }

    /// A page the target is on can't be opened (its account isn't connected).
    func pageUnavailable(_ page: SettingsSearchPage) {
        pageUnavailable(named: SettingsSearchIndex.shared.pageInfo(page)?.localizedTitle ?? "")
    }

    /// The same for a page that isn't listed now, named by the account's page above it.
    func pageUnavailable(named name: String) {
        guard target != nil else { return }
        fallbackTask?.cancel()
        target = nil
        show(notice: L10n.format("tvos_settings_search_page_unavailable", fallback: "Connect %@ first to see this setting", name))
    }

    func cancel() {
        fallbackTask?.cancel()
        target = nil
        settingToReturnTo = nil
        standIn = nil
        lateTarget = nil
        forgetPages()
        returnsToResults = false
    }

    /// The jump opened `page`. False when it had opened it already: grouped Settings draws a
    /// view once for each section of a page, and only one of them presents the page.
    @discardableResult
    func pageOpened(_ page: SettingsSearchPage) -> Bool {
        guard !openPages.contains(page) else { return false }
        openPages.append(page)
        return true
    }

    /// A page closed. When the jump opened it, Back goes on: the page the jump opened
    /// around it closes too, then the results show. Each step waits for the closing
    /// page to be gone, as a page can't close while another one is still closing.
    func pageClosed(_ page: SettingsSearchPage) {
        guard let index = openPages.firstIndex(of: page) else { return }
        openPages.remove(at: index)
        if closingPage == page { closingPage = nil }
        guard returnsToResults else { return }
        pageCloseTask?.cancel()
        pageCloseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self, self.returnsToResults else { return }
            if let outer = self.openPages.last {
                self.closingPage = outer
            } else {
                self.resultsRequest &+= 1
            }
        }
    }

    private func forgetPages() {
        pageCloseTask?.cancel()
        openPages = []
        closingPage = nil
    }

    private func reached(_ row: Row) {
        fallbackTask?.cancel()
        target = nil
        standIn = nil
        land()
        highlighted = row
        highlightTask?.cancel()
        highlightTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.highlighted = nil
        }
    }

    /// The target row never showed: its group's first shown row takes the focus.
    private func fallBack() {
        guard let target else { return }
        let index = SettingsSearchIndex.shared
        let inGroup = index.entries.filter {
            $0.kind != .group && $0.category == target.entry.category && $0.pages == target.pages
                && $0.localizedGroup == target.group
        }
        // In the group's order, as the list has it; else the first of the group that showed.
        var first: Row?
        for title in inGroup.compactMap(\.anchorTitle) {
            if let row = shown.first(where: { $0.title == title }) {
                first = row
                break
            }
        }
        if first == nil, target.group != nil {
            first = shown.first(where: { $0.group == target.group })
        }
        self.target = nil
        settingToReturnTo = nil
        if target.row != nil, target.entry.editor == nil {
            lateTarget = (target, Date().addingTimeInterval(Self.lateWait))
        }
        if let first {
            standIn = first
        }
        if target.entry.editor != nil {
            showEditorNotice(for: target.entry)
        } else if first != nil, target.row != nil {
            show(notice: L10n.string("tvos_settings_search_hidden", fallback: "This setting appears once the setting it depends on is on"))
        } else if first == nil, target.row != nil {
            show(notice: L10n.string("tvos_settings_search_not_shown", fallback: "This setting isn't shown right now"))
        }
    }

    /// The rows stay unlocked while the reached row takes the focus (`focusSoon`).
    private func land() {
        isLanding = true
        landingTask?.cancel()
        landingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.isLanding = false
        }
    }

    /// A setting in each item's own editor: say where it is.
    private func showEditorNotice(for entry: SettingsSearchEntry) {
        show(notice: L10n.format(
            "tvos_settings_search_in_editor",
            fallback: "“%@” is set for each one on its own: open the one to change from this list",
            entry.localizedTitle
        ))
    }

    /// The stand-in row took the focus.
    func standInReached(_ row: Row) {
        guard standIn == row else { return }
        standIn = nil
        land()
        highlighted = row
        highlightTask?.cancel()
        highlightTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.highlighted = nil
        }
    }

    private func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}

// MARK: - Modifiers

private struct SettingsSearchGroupKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct SettingsSearchTargetKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// The title of the `SettingsGroup` a row is in.
    var settingsSearchGroup: String? {
        get { self[SettingsSearchGroupKey.self] }
        set { self[SettingsSearchGroupKey.self] = newValue }
    }

    /// False on What's New: its rows have the titles of settings on other pages, and a jump
    /// from there must not land on the row it started from.
    var isSettingsSearchTarget: Bool {
        get { self[SettingsSearchTargetKey.self] }
        set { self[SettingsSearchTargetKey.self] = newValue }
    }
}

extension View {
    /// A settings row a search can land on: it takes the focus when it's the one searched for.
    func settingsSearchAnchor(title: String, focus: FocusState<Bool>.Binding) -> some View {
        modifier(SettingsSearchAnchor(title: title, takeFocus: { focus.wrappedValue = true }, hasFocus: { focus.wrappedValue }))
    }

    /// A row of several buttons (colors, icons): `takeFocus` focuses the one to land on.
    func settingsSearchAnchor(title: String, takeFocus: @escaping () -> Void, hasFocus: @escaping () -> Bool = { true }) -> some View {
        modifier(SettingsSearchAnchor(title: title, takeFocus: takeFocus, hasFocus: hasFocus))
    }

    /// Opens `page` (sets `isPresented`) when a search goes to a setting on it. A page that
    /// can't open now (`available` false) shows a note instead.
    func settingsSearchPage(_ page: SettingsSearchPage, isPresented: Binding<Bool>, available: Bool = true) -> some View {
        modifier(SettingsSearchPagePresenter(page: page, isPresented: isPresented, available: available))
    }
}

private struct SettingsSearchAnchor: ViewModifier {
    let title: String
    let takeFocus: () -> Void
    let hasFocus: () -> Bool

    @Environment(\.settingsSearchGroup) private var group
    @Environment(\.isSettingsSearchTarget) private var isTarget
    @ObservedObject private var navigator = SettingsSearchNavigator.shared

    private var row: SettingsSearchNavigator.Row { .init(title: title, group: group) }

    func body(content: Content) -> some View {
        content
            .overlay {
                if navigator.highlighted == row {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 4)
                        .shadow(color: .white.opacity(0.55), radius: 14)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: navigator.highlighted == row)
            .onAppear { check() }
            .onChange(of: navigator.target?.id) { _, _ in check() }
            .onChange(of: navigator.checkRequest) { _, _ in check() }
            .onChange(of: navigator.standIn) { _, standIn in
                guard let standIn, standIn.title == title, standIn.group == nil || standIn.group == group else { return }
                focusSoon { navigator.standInReached(standIn) }
            }
    }

    private func check() {
        guard isTarget, navigator.isWaitingForRow, navigator.rowShown(title: title, group: group) else { return }
        let count = navigator.returnCount
        focusSoon { keepFocus(tries: 8, for: count, held: 0) }
    }

    /// While Settings is built again, the old page or tvOS's bar can take the focus after the row
    /// asked for it: a few tries until the row has it. Before the list took it, that takes three checks.
    private func keepFocus(tries: Int, for count: Int, held: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard navigator.isReturning(count) else { return }
            let hasFocus = hasFocus()
            guard tries > 0, !hasFocus || (navigator.listWillTakeFocus && held < 2) else { return navigator.returned() }
            if !hasFocus { takeFocus() }
            keepFocus(tries: tries - 1, for: count, held: hasFocus ? held + 1 : held)
        }
    }

    /// After the page has settled: its own focus handling runs first.
    private func focusSoon(_ then: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            takeFocus()
            then()
        }
    }
}

/// A category's column of groups, built lazily as it scrolls. A jump into it builds it
/// whole: a row far down is otherwise never built, so it can't show and take the focus.
struct SettingsSearchStack<Content: View>: View {
    let category: SettingsCategory
    let spacing: CGFloat
    let content: Content

    @ObservedObject private var navigator = SettingsSearchNavigator.shared
    /// Once whole, it stays whole: built lazily again, it would lose the focus.
    @State private var isWhole: Bool

    init(category: SettingsCategory, spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.category = category
        self.spacing = spacing
        self.content = content()
        _isWhole = State(initialValue: SettingsSearchNavigator.shared.isGoing(into: category))
    }

    var body: some View {
        Group {
            if isWhole {
                VStack(alignment: .leading, spacing: spacing) { content }
            } else {
                LazyVStack(alignment: .leading, spacing: spacing) { content }
            }
        }
        // A jump into the category already on screen.
        .onChange(of: navigator.target?.id) { _, _ in
            if !isWhole, navigator.isGoing(into: category) { isWhole = true }
        }
    }
}

private struct SettingsSearchPagePresenter: ViewModifier {
    let page: SettingsSearchPage
    @Binding var isPresented: Bool
    let available: Bool

    @ObservedObject private var navigator = SettingsSearchNavigator.shared

    func body(content: Content) -> some View {
        content
            .onAppear { open() }
            .onChange(of: navigator.target?.id) { _, _ in open() }
            // Back from a page the search opened goes on to the results.
            .onChange(of: isPresented) { _, presented in
                if !presented { navigator.pageClosed(page) }
            }
            .onChange(of: navigator.closingPage) { _, closing in
                if closing == page, isPresented { isPresented = false }
            }
    }

    private func open() {
        guard let target = navigator.target, target.pages.contains(page), !isPresented else { return }
        guard available else {
            navigator.pageUnavailable(page)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard navigator.target?.id == target.id, navigator.pageOpened(page) else { return }
            isPresented = true
        }
    }
}
