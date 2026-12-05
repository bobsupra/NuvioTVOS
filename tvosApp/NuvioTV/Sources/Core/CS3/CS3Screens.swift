import Foundation

// A CloudStream extension's own screens (its settings, as its gear opens them in CloudStream):
// the engine runs the extension's views and describes each window as a tree of meaning (texts,
// controls, structure); Nuvio draws that tree with its own rows and sends what the person does
// back (`openSettings`, `uiAction`, `closeUi`; the `ui` and `uiClosed` events).

/// One view of an extension's window, as the engine's `ui` event describes it.
struct CS3UiNode: Equatable, Identifiable {
    enum Kind: String {
        case column, row, list
        case text, button, iconButton, image
        case checkbox, toggle = "switch", radio
        case field, dropdown, slider, progress
        /// A web view: Apple TV can't show it.
        case page
        case other
    }

    /// The engine's number for the view: actions name it.
    let id: Int
    let kind: Kind
    var text: String?
    var hint: String?
    /// The view's content description.
    var label: String?
    var heading = false
    var checked = false
    var enabled = true
    var tappable = false
    /// Fields: `text`, `number`, `password`, `email`, `url` or `multiline`.
    var input = "text"
    var options: [String] = []
    var selected: Int?
    var value: Int?
    var max: Int?
    var weight: Double?
    var children: [CS3UiNode] = []

    init(id: Int, kind: Kind, text: String? = nil, label: String? = nil, tappable: Bool = false, children: [CS3UiNode] = []) {
        self.id = id
        self.kind = kind
        self.text = text
        self.label = label
        self.tappable = tappable
        self.children = children
    }

    init?(json: Any?) {
        guard let object = json as? [String: Any], let id = (object["id"] as? NSNumber)?.intValue else { return nil }
        self.id = id
        kind = Kind(rawValue: object["kind"] as? String ?? "") ?? .other
        text = object["text"] as? String
        hint = object["hint"] as? String
        label = object["label"] as? String
        heading = (object["heading"] as? Bool) == true
        checked = (object["checked"] as? Bool) == true
        enabled = (object["enabled"] as? Bool) != false
        tappable = (object["tappable"] as? Bool) == true
        input = object["input"] as? String ?? "text"
        options = (object["options"] as? [Any])?.map { "\($0)" } ?? []
        selected = (object["selected"] as? NSNumber)?.intValue
        value = (object["value"] as? NSNumber)?.intValue
        max = (object["max"] as? NSNumber)?.intValue
        weight = (object["weight"] as? NSNumber)?.doubleValue
        children = (object["children"] as? [Any])?.compactMap { CS3UiNode(json: $0) } ?? []
    }

    var isToggle: Bool { kind == .checkbox || kind == .toggle || kind == .radio }
    var isContainer: Bool { kind == .column || kind == .row || kind == .list }

    /// Its text, or else its content description; nil when it has neither.
    var words: String? {
        if let own = text?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty { return own }
        if let described = label?.trimmingCharacters(in: .whitespacesAndNewlines), !described.isEmpty { return described }
        return nil
    }

    // MARK: - Patterns drawn as one row (as SkyStream's sheet draws them)

    /// A toggle with one or two texts and nothing else (a checkbox and its label): one row.
    /// Its buttons beside it (a provider's "TEST") are [extras], drawn after the row.
    var toggleRow: (toggle: CS3UiNode, title: String, subtitle: String?, extras: [CS3UiNode])? {
        guard kind == .row || kind == .column else { return nil }
        // A column holding only words counts as those words: a title and subtitle beside the toggle.
        let parts = children.flatMap { child -> [CS3UiNode] in
            if child.kind == .column, !child.children.isEmpty, child.children.allSatisfy({ $0.kind == .text && !$0.tappable }) {
                return child.children
            }
            return [child]
        }
        let toggles = parts.filter(\.isToggle)
        let texts = parts.filter { $0.kind == .text && !$0.tappable && $0.words != nil }
        let extras = kind == .row ? parts.filter(Self.isAction) : []
        guard toggles.count == 1, !texts.isEmpty, texts.count <= 2, toggles.count + texts.count + extras.count == parts.count else { return nil }
        let toggle = toggles[0]
        if let own = toggle.words { return (toggle, own, texts[0].words, extras) }
        return (toggle, texts[0].words ?? "", texts.count > 1 ? texts[1].words : nil, extras)
    }

    /// Something a row offers beside its toggle: a button, an icon button, a tappable text or card.
    static func isAction(_ node: CS3UiNode) -> Bool {
        switch node.kind {
        case .button, .iconButton: return true
        case .text, .image: return node.tappable
        case .row, .column: return node.tappable
        default: return false
        }
    }

    /// A tappable group of texts and pictures (a card): its first text the title, its second the subtitle.
    var tappableTile: (title: String, subtitle: String?)? {
        guard tappable, kind == .row || kind == .column else { return nil }
        var texts: [String] = []
        func readable(_ node: CS3UiNode) -> Bool {
            if node.isContainer { return node.children.allSatisfy(readable) }
            if node.kind == .text {
                if let words = node.words { texts.append(words) }
                return true
            }
            return node.kind == .image || node.kind == .other
        }
        guard children.allSatisfy(readable) else { return nil }
        // Marks (an arrow, "›", "▼") go; a leading picture (an emoji, a tick) goes before the title.
        let words = texts.filter(Self.hasWords)
        guard let first = words.first else { return nil }
        var title = first
        if let mark = texts.first, !Self.hasWords(mark), Self.isPicture(mark) { title = "\(mark) \(first)" }
        return (title, words.count > 1 ? words[1] : nil)
    }

    /// Whether [text] has letters or digits (and isn't only a mark or an emoji).
    static func hasWords(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    /// An emoji or a tick: a picture that says something beside a title, unlike an arrow.
    static func isPicture(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value >= 0x2100 && (scalar.properties.isEmojiPresentation || scalar.properties.isEmoji)
                || ["\u{2713}", "\u{2714}", "\u{2611}"].contains(Character(scalar))
        }
    }

    /// The SF Symbol of a tappable text that's only an arrow (a page's "‹" back), if it is one.
    static func arrowSymbol(_ text: String?) -> String? {
        switch text?.trimmingCharacters(in: .whitespaces) {
        case "\u{2039}", "<", "\u{2190}", "\u{25C0}", "\u{276E}": return "chevron.left"
        case "\u{203A}", ">", "\u{2192}", "\u{25B6}", "\u{276F}": return "chevron.right"
        case "\u{00D7}", "\u{2715}", "\u{2716}", "x", "X": return "xmark"
        default: return nil
        }
    }

    /// A tappable group holding only pictures, one of them labelled ("Save and Reload"): its label.
    var tappableImage: String? {
        guard tappable, isContainer, !children.isEmpty else { return nil }
        var label: String?
        func pictures(_ node: CS3UiNode) -> Bool {
            if node.isContainer { return node.children.allSatisfy(pictures) }
            guard node.kind == .image else { return false }
            if label == nil { label = node.words }
            return true
        }
        guard children.allSatisfy(pictures) else { return nil }
        return label ?? ""
    }

    /// One of a column's children, with the words that label it.
    struct Item: Identifiable {
        let node: CS3UiNode
        let label: String?
        var id: Int { node.id }
    }

    /// A column's children in order; a plain text right before a field, dropdown or slider becomes its label.
    static func column(_ nodes: [CS3UiNode]) -> [Item] {
        var out: [Item] = []
        var index = 0
        while index < nodes.count {
            let node = nodes[index]
            if index + 1 < nodes.count {
                let next = nodes[index + 1]
                if next.kind == .field || next.kind == .dropdown || next.kind == .slider,
                   node.kind == .text, !node.tappable, !node.heading, let words = node.words {
                    out.append(Item(node: next, label: words))
                    index += 2
                    continue
                }
            }
            out.append(Item(node: node, label: nil))
            index += 1
        }
        return out
    }

    /// The SF Symbol an icon button's words name, if any: by whole words ("Feedback" isn't "back").
    static func symbol(for words: String?) -> String? {
        let found = Set((words ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        for (key, symbol) in symbols where found.contains(key) || found.contains(key + "s") {
            return symbol
        }
        return nil
    }

    private static let symbols: [(String, String)] = [
        ("save", "square.and.arrow.down"),
        ("close", "xmark"),
        ("dismiss", "xmark"),
        ("refresh", "arrow.clockwise"),
        ("reload", "arrow.clockwise"),
        ("delete", "trash"),
        ("remove", "trash"),
        ("clear", "xmark.circle"),
        ("add", "plus"),
        ("edit", "pencil"),
        ("search", "magnifyingglass"),
        ("setting", "gearshape"),
        ("info", "info.circle"),
        ("help", "questionmark.circle"),
        ("back", "chevron.left"),
        ("done", "checkmark"),
        ("copy", "doc.on.doc"),
        ("share", "square.and.arrow.up")
    ]
}

/// One window an extension shows: its screen, or a dialog over it.
struct CS3UiWindow: Equatable, Identifiable {
    let id: String
    let kind: String
    let title: String?
    /// Whether Back may close it.
    let cancelable: Bool
    let root: CS3UiNode

    init?(json: Any?) {
        guard let object = json as? [String: Any], let id = object["id"] as? String,
              let root = CS3UiNode(json: object["root"]) else { return nil }
        self.id = id
        kind = object["kind"] as? String ?? "dialog"
        title = (object["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        cancelable = (object["cancelable"] as? Bool) != false
        self.root = root
    }
}

/// One extension screen open in the engine: its windows as they change, and the person's actions,
/// sent one after another. It ends when the engine says so (`uiClosed`).
@MainActor
final class CS3Screen: ObservableObject {
    let id: Int
    /// The extension's file.
    let plugin: String
    let name: String

    /// Bottom to top.
    @Published private(set) var windows: [CS3UiWindow] = []
    /// Why the engine closed it (`closed`, `restart`, `error`…); nil while it's open.
    @Published private(set) var closedReason: String?
    /// What the extension's crash said, when it closed the screen (`error`).
    private(set) var closedError: String?
    /// A toast of the extension's, a link it opened, or why an action failed.
    @Published private(set) var notice: String?
    /// The windows as the engine sent them, for the page on a computer.
    private(set) var rawWindows: [Any] = []
    /// Counts the screen's changes, so the page on a computer redraws only when there's one.
    private(set) var version = 0

    /// Actions the person sent, closing aside: none means nothing to apply after.
    private(set) var actionsSent = 0
    /// The extension asked to restart the app: it's reloaded instead.
    private(set) var restartRequested = false

    var closed: Bool { closedReason != nil }
    /// Whether the extension is reloaded once the screen ends, so what it saved applies.
    var changed: Bool { actionsSent > 0 || restartRequested }

    var onEnd: (() -> Void)?

    private var queue: Task<Void, Never>?
    private var typing: [Int: String] = [:]
    private var typed: Task<Void, Never>?
    private var noticeTimer: Task<Void, Never>?

    init(id: Int, plugin: String, name: String) {
        self.id = id
        self.plugin = plugin
        self.name = name
    }

    // MARK: Events

    func receive(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "ui":
            rawWindows = event["windows"] as? [Any] ?? []
            windows = rawWindows.compactMap { CS3UiWindow(json: $0) }
            version += 1
        case "uiClosed":
            guard !closed else { return }
            closedError = event["error"] as? String
            windows = []
            rawWindows = []
            version += 1
            closedReason = event["reason"] as? String ?? "closed"
            typed?.cancel()
            onEnd?()
        default:
            break
        }
    }

    func noteRestart() {
        restartRequested = true
    }

    func show(_ text: String) {
        notice = text
        noticeTimer?.cancel()
        noticeTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: Actions

    /// Sends `action` after every action before it; text being typed goes first.
    func act(_ node: Int, _ action: String, _ value: Any? = nil) {
        flushText()
        send(node, action, value)
    }

    /// The person typed `text` into a field: sent once they pause, or before any other action.
    func type(_ node: Int, _ text: String) {
        typing[node] = text
        typed?.cancel()
        typed = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            self?.flushText()
        }
    }

    /// Back: the top window closes as Back closes it on Android, or, when it won't (it isn't
    /// cancelable), the whole screen goes.
    func back() {
        guard !closed else { return }
        guard let top = windows.last, top.cancelable else {
            forceClose()
            return
        }
        flushText()
        send(top.root.id, "close", nil)
    }

    /// Every window goes at once.
    func forceClose() {
        flushText()
        let id = self.id
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            guard self?.closed == false else { return }
            _ = try? await CS3Runtime.shared.call("closeUi", ["session": id, "force": true], timeout: 15)
        }
    }

    /// Waits until the engine has ended the screen, at most `seconds`.
    func waitUntilClosed(seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !closed, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func flushText() {
        typed?.cancel()
        let pending = typing
        typing.removeAll()
        for (node, text) in pending.sorted(by: { $0.key < $1.key }) {
            send(node, "text", text)
        }
    }

    private func send(_ node: Int, _ action: String, _ value: Any?) {
        if action != "close" { actionsSent += 1 }
        var params: [String: Any] = ["session": id, "node": node, "action": action]
        if let value { params["value"] = value }
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !self.closed else { return }
            do {
                let result = try await CS3Runtime.shared.call("uiAction", params, timeout: 30)
                if (result["restarted"] as? Bool) == true { self.restartRequested = true }
            } catch {
                CS3Log.shared.add("\(self.name): \(action) on its screen failed: \(error.localizedDescription)", level: .error)
                self.show(error.localizedDescription)
            }
        }
    }
}

/// The open extension screens, and the engine's events about them.
@MainActor
final class CS3Screens {
    static let shared = CS3Screens()

    private var screens: [Int: CS3Screen] = [:]
    /// Events heard while a screen opens: its first windows can come before the engine answers.
    private var early: [[String: Any]]?
    /// Screens the engine opened by itself (a window the person waits on), already logged.
    private var logged: Set<Int> = []

    /// Opens the extension's own settings screen (loading the extension first when it isn't).
    func openSettings(_ scraper: PluginScraperRecord) async throws -> CS3Screen {
        early = []
        defer { early = nil }
        let (session, path) = try await CS3Plugins.shared.openSettings(scraper)
        let screen = CS3Screen(id: session, plugin: path, name: scraper.name)
        screens[session] = screen
        for event in early ?? [] where (event["session"] as? NSNumber)?.intValue == session {
            screen.receive(event)
        }
        if screen.closed { screens[session] = nil }
        CS3Log.shared.add("\(scraper.name): settings screen opened", scraperID: scraper.id)
        return screen
    }

    /// Handles an engine event about extension screens; false when it's about something else.
    func handle(_ event: [String: Any]) -> Bool {
        let kind = event["event"] as? String ?? ""
        let session = (event["session"] as? NSNumber)?.intValue
        let plugin = event["plugin"] as? String
        switch kind {
        case "ui", "uiClosed":
            if let session, let screen = screens[session] {
                screen.receive(event)
                if screen.closed { screens[session] = nil }
            } else if early != nil {
                early?.append(event)
            } else if let session {
                logOther(kind, session: session, plugin: plugin, event: event)
            }
            return true
        case "uiOpened":
            if let session { logOther(kind, session: session, plugin: plugin, event: event) }
            return true
        case "restartRequested":
            let matching = screens.values.filter { $0.plugin == plugin }
            matching.forEach { $0.noteRestart() }
            CS3Log.shared.add("\(name(of: plugin)): asked to restart the app\(matching.isEmpty ? "" : ", reloaded once its screen closes")")
            return true
        case "toast", "openUrl", "copy":
            let text: String
            switch kind {
            case "openUrl": text = L10n.format("cs3_screen_open_url", fallback: "The plugin wants to open %@ (not possible on Apple TV)", event["url"] as? String ?? "")
            case "copy": text = L10n.format("cs3_screen_copy", fallback: "Copied by the plugin: %@", event["text"] as? String ?? "")
            default: text = event["text"] as? String ?? ""
            }
            CS3Log.shared.add("\(name(of: plugin)): \(kind) \(text.prefix(200))")
            let target = session.flatMap { screens[$0] }
                ?? screens.values.first { $0.plugin == plugin }
                ?? (screens.count == 1 ? screens.values.first : nil)
            if !text.isEmpty { target?.show(text) }
            return true
        default:
            return false
        }
    }

    /// A screen no settings sheet shows (one the extension opened while a search waited on it): its words in the log.
    private func logOther(_ kind: String, session: Int, plugin: String?, event: [String: Any]) {
        if kind == "uiClosed" {
            if logged.remove(session) != nil {
                CS3Log.shared.add("\(name(of: plugin)): its window closed (\(event["reason"] as? String ?? "closed"))")
            }
            return
        }
        if kind == "uiOpened" {
            CS3Log.shared.add("\(name(of: plugin)): showed a window while Nuvio waited on it (not shown on Apple TV)")
            return
        }
        guard !logged.contains(session) else { return }
        let windows = (event["windows"] as? [Any])?.compactMap { CS3UiWindow(json: $0) } ?? []
        guard !windows.isEmpty else { return }
        logged.insert(session)
        let words = windows.flatMap { Self.words(of: $0.root) }.prefix(6).joined(separator: " · ")
        CS3Log.shared.add("\(name(of: plugin)): its window says: \(words.prefix(300))")
    }

    private func name(of plugin: String?) -> String {
        guard let plugin else { return "A plugin" }
        return CS3Runtime.shared.fileName(plugin) ?? URL(fileURLWithPath: plugin).deletingPathExtension().lastPathComponent
    }

    static func words(of node: CS3UiNode) -> [String] {
        var words: [String] = []
        if let own = node.words { words.append(own) }
        for child in node.children { words += Self.words(of: child) }
        return words
    }
}

/// A CloudStream extension's settings, from opening its screen to applying what it saved: once the
/// screen closes, the extension is reloaded when the person changed anything (its `load()` reads its
/// settings), as CloudStream restarts for it.
@MainActor
final class CS3SettingsFlow: ObservableObject {
    enum Phase: Equatable {
        case opening
        case open
        case applying
        /// Applied (the extension reloaded), or the screen stopped with the extension's error.
        case finished(applied: Bool, problem: String?)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .opening
    @Published private(set) var screen: CS3Screen?
    let scraper: PluginScraperRecord
    private var left = false

    init(scraper: PluginScraperRecord) {
        self.scraper = scraper
    }

    func start() async {
        guard screen == nil, phase == .opening else { return }
        do {
            let screen = try await CS3Screens.shared.openSettings(scraper)
            self.screen = screen
            phase = .open
            screen.onEnd = { [weak self] in Task { @MainActor in await self?.ended() } }
            if screen.closed {
                await ended()
            } else if left {
                // The sheet went while the extension loaded.
                screen.forceClose()
            }
        } catch {
            let noSettings = (error as? CS3Error)?.message.contains("has no settings screen") == true
            phase = .failed(noSettings
                ? L10n.string("cs3_settings_none", fallback: "This plugin has no settings of its own.")
                : error.localizedDescription)
        }
    }

    /// The sheet went: an open screen closes, and what was changed in it still applies.
    func leave() {
        left = true
        guard let screen, !screen.closed else { return }
        screen.forceClose()
    }

    private func ended() async {
        guard phase == .open, let screen else { return }
        let problem = screen.closedReason == "error" ? (screen.closedError ?? "") : nil
        if let problem {
            CS3Log.shared.add("\(scraper.name): its settings screen stopped: \(problem)", scraperID: scraper.id, level: .error)
        }
        guard screen.changed else {
            phase = .finished(applied: false, problem: problem)
            unloadIfOff()
            return
        }
        phase = .applying
        do {
            try await CS3Plugins.shared.reload(scraper)
            CS3Log.shared.add("\(scraper.name): settings applied (reloaded)", scraperID: scraper.id)
            phase = .finished(applied: true, problem: problem)
        } catch {
            phase = .failed(L10n.format("cs3_settings_apply_failed", fallback: "The settings could not be applied: %@", error.localizedDescription))
        }
        unloadIfOff()
    }

    /// Opened for an extension that's off: it doesn't stay loaded after.
    private func unloadIfOff() {
        if PluginStore.shared.scraper(id: scraper.id)?.enabled != true {
            CS3Plugins.shared.unload(scraper.id)
        }
    }
}

/// The extension settings screens open on the page on a computer ("Set Up from a Computer"): each one
/// runs as on the TV (`CS3SettingsFlow`, applied once it closes), and the page asks for its windows
/// while it's open and sends what the person does.
@MainActor
enum CS3WebSettings {
    private static var flows: [String: (flow: CS3SettingsFlow, opened: Date)] = [:]

    /// Starts opening the extension's settings screen; the page follows it by the returned token.
    static func open(_ scraper: PluginScraperRecord) -> String {
        // Ones that ended, or were left open long ago, go.
        let now = Date()
        flows = flows.filter { _, entry in
            switch entry.flow.phase {
            case .finished, .failed: return now.timeIntervalSince(entry.opened) < 120
            default: return now.timeIntervalSince(entry.opened) < 3_600
            }
        }
        let token = UUID().uuidString
        let flow = CS3SettingsFlow(scraper: scraper)
        flows[token] = (flow, now)
        Task { @MainActor in await flow.start() }
        return token
    }

    static func flow(_ token: String) -> CS3SettingsFlow? {
        flows[token]?.flow
    }

    /// What the page shows: the phase, the windows (when they changed since `version`) and any notice.
    static func json(_ token: String, since version: Int?) -> [String: Any] {
        guard let flow = flows[token]?.flow else { return ["ok": false, "error": "This settings screen is no longer open."] }
        var out: [String: Any] = ["ok": true, "token": token, "name": flow.scraper.name]
        switch flow.phase {
        case .opening:
            out["phase"] = "opening"
        case .open:
            out["phase"] = "open"
        case .applying:
            out["phase"] = "applying"
        case .finished(let applied, let problem):
            out["phase"] = "finished"
            out["applied"] = applied
            out["problem"] = problem.map { $0 as Any } ?? NSNull()
        case .failed(let message):
            out["phase"] = "failed"
            out["message"] = message
        }
        if let screen = flow.screen {
            out["version"] = screen.version
            if version != screen.version { out["windows"] = screen.rawWindows }
            out["notice"] = screen.notice ?? ""
        }
        if let activity = CS3Runtime.shared.activity {
            out["activity"] = "\(activity.title) — \(activity.detail)"
        }
        return out
    }

    private static let actions: Set<String> = ["click", "longClick", "check", "text", "submit", "select", "slide"]

    /// An action of the person's on the page: `close` closes the top window (Back), `done` the whole screen.
    static func act(_ token: String, node: Int?, action: String, value: Any?) -> String? {
        guard let flow = flows[token]?.flow else { return "This settings screen is no longer open." }
        guard let screen = flow.screen, !screen.closed else { return nil }
        switch action {
        case "close":
            screen.back()
        case "done":
            screen.forceClose()
        case _ where actions.contains(action):
            guard let node else { return "Missing node" }
            if action == "text" {
                screen.type(node, value as? String ?? "")
            } else {
                screen.act(node, action, value is NSNull ? nil : value)
            }
        default:
            return "Unknown action"
        }
        return nil
    }

    /// The page went: its screen closes (what was changed applies).
    static func leave(_ token: String) {
        flows[token]?.flow.leave()
    }
}
