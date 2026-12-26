import OSLog
import SwiftUI

/// Settings → Layout & Discovery → Voice Search.
enum VoiceSettings {
    static let modeKey = "nuvio.tv.settings.voice.mode"
    static let sameNameKey = "nuvio.tv.settings.voice.sameName"

    static let searchOnly = "Search only", commands = "Search and commands"
    static let bestKnown = "Best known", chooseInSearch = "Choose in Search"

    static let modes = [commands, searchOnly]
    static let sameNameActions = [bestKnown, chooseInSearch]

    static var mode: String { ProfileSettings.current.string(forKey: modeKey) ?? commands }
    static var picksBestKnown: Bool { ProfileSettings.current.string(forKey: sameNameKey) != chooseInSearch }
}

/// Carries spoken words from the system to the screens: an intent may run before there is any.
@MainActor
final class VoiceInbox: ObservableObject {
    static let shared = VoiceInbox()
    static let log = Logger(subsystem: "com.pyksel.nuviotvos", category: "voice")

    /// `nuvio://voice?say=…`, opened as every other link: after sign-in and the profile choice.
    @Published var link: URL?
    /// What Settings should find; nil in it opens Settings as they are.
    @Published var settings: SettingsRequest?
    /// The catalog Home should open in full.
    @Published var catalog: TVHomeSection?
    /// The day the calendar should show.
    @Published var calendar: VoiceCalendarRequest?
    /// Whether the list of commands is open, and the words it shows them for.
    @Published var showsCommands = false
    var commandsFilter = ""

    func showCommands(filter: String = "") {
        commandsFilter = filter
        showsCommands = true
    }

    struct SettingsRequest {
        let answer: VoiceSettingsSearch.Answer?
        var category: SettingsCategory?
    }

    /// The screens over the tabs close: something else was said.
    static let leaveNotification = Notification.Name("nuvio.tv.voice.leave")
    /// A `PlayerRequest` for the video on screen.
    static let playerNotification = Notification.Name("nuvio.tv.voice.player")
    /// What was heard and what it did, shown for a moment.
    @Published private(set) var note: String?
    /// Below the player's own bubble, which says what the player did.
    private(set) var isNoteLow = false

    final class PlayerRequest {
        let action: VoicePlayerAction
        /// Ends the video when nothing is open over it to close; nil leaves it on.
        let leave: (() -> Void)?
        init(_ action: VoicePlayerAction, leave: (() -> Void)?) {
            self.action = action
            self.leave = leave
        }
    }

    /// Waits for the results of a spoken title.
    var titleTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?

    private init() {}

    /// - Parameter language: what they are in, such as `cs-CZ`; nil is English.
    func receive(_ words: String, language: String? = nil) {
        Self.log.notice("heard \"\(words, privacy: .private)\"")
        var link = URLComponents()
        link.scheme = "nuvio"
        link.host = "voice"
        link.queryItems = [URLQueryItem(name: "say", value: words)]
        if let language { link.queryItems?.append(URLQueryItem(name: "lang", value: language)) }
        self.link = link.url
    }

    func show(_ text: String, low: Bool = false) {
        isNoteLow = low
        Self.log.notice("did \"\(text, privacy: .private)\"")
        note = text
        noteTask?.cancel()
        noteTask = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { note = nil }
        }
    }

    /// The screens with a page, menu or keyboard over them.
    private static var coveredControllers: [UIViewController] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .compactMap(\.rootViewController).filter { $0.presentedViewController != nil }
    }

    static var isCovered: Bool { !coveredControllers.isEmpty }

    /// Closes the pages, menus and keyboards that cover the app, whichever screen opened them.
    static func closePages() {
        for controller in coveredControllers { controller.dismiss(animated: false) }
    }

    /// The first of a request's other readings that is a title after all.
    static func firstTitle(of request: VoiceTitleRequest, within seconds: Double) async -> String? {
        let texts = request.alternatives
        let checks = texts.map { text in Task { @MainActor in await titleExists(text, within: seconds) { request.isNamed(text, in: $0) } } }
        var first: String?
        for (text, check) in zip(texts, checks) {
            if first == nil, await check.value { first = text } else if first != nil { check.cancel() }
        }
        return first
    }

    /// Whether a search for `text` finds a title called so, asked for at most `seconds`.
    static func titleExists(_ text: String, within seconds: Double, named: @escaping ([VoiceTitle.Candidate]) -> Bool) async -> Bool {
        final class Answer { var found: Bool? }
        let answer = Answer()
        let search = Task { @MainActor in
            func isNamed(_ results: [NuvioMeta], _ english: [VoiceEnglishTitles.Title]) -> Bool {
                named(VoiceEnglishTitles.matches(results, english: english).map(\.candidate))
            }
            if isNamed([], await VoiceEnglishTitles.search(text) ?? []) {
                answer.found = true
                return
            }
            do {
                for try await progress in CinemetaCatalogRepository().searchProgressively(query: text)
                where isNamed(progress.results, []) {
                    answer.found = true
                    return
                }
            } catch {}
            answer.found = false
        }
        let end = Date().addingTimeInterval(seconds)
        while answer.found == nil, Date() < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        search.cancel()
        return answer.found ?? false
    }
}

extension VoiceEnglishTitles {
    /// What the add-ons found, known by its English names too, and after it what only Cinemeta has.
    static func matches(_ results: [NuvioMeta], english: [Title]) -> [Match] {
        let ranks = ranks(english)
        return matches(results.map { meta in
            let title = english.first { meta.matches(id: $0.id) }
            return Match(
                id: meta.id, type: meta.type, name: meta.name,
                candidate: VoiceTitle.Candidate(
                    name: meta.name, isSeries: meta.isSeries, year: meta.year ?? meta.releaseInfo.flatMap { Int($0.prefix(4)) } ?? title?.year,
                    englishName: title?.name, rank: title.flatMap { ranks[$0.id] }
                ),
                englishID: title?.id
            )
        }, english: english)
    }
}

/// Opens spoken words as a link and shows what they did.
struct VoiceOpening: ViewModifier {
    let openURL: (URL) -> Void
    @ObservedObject private var inbox = VoiceInbox.shared

    func body(content: Content) -> some View {
        content
            .onReceive(inbox.$link.receive(on: RunLoop.main)) { _ in
                guard let link = inbox.link else { return }
                inbox.link = nil
                openURL(link)
            }
            .fullScreenCover(isPresented: $inbox.showsCommands) { VoiceCommandsView(filter: inbox.commandsFilter) }
            .onReceive(NotificationCenter.default.publisher(for: VoiceInbox.leaveNotification)) { _ in
                inbox.showsCommands = false
            }
            .modifier(VoiceNote())
    }
}

/// What was heard and what it did, at the top for a moment. A full-screen page covers the one
/// below it, so it has its own.
struct VoiceNote: ViewModifier {
    var top: CGFloat = 40
    @ObservedObject private var inbox = VoiceInbox.shared

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let note = inbox.note {
                    Text(note)
                        .font(.appFont(size: 24, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .padding(.horizontal, 30)
                        .padding(.vertical, 16)
                        .background(Capsule().fill(Color.black.opacity(0.8)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
                        .padding(.top, top + (inbox.isNoteLow ? 84 : 0))
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: inbox.note)
    }
}

/// Opens the catalog that was said, and gives way to whatever was said next.
struct VoiceCatalogOpening: ViewModifier {
    let isHome: Bool
    @Binding var section: TVHomeSection?

    func body(content: Content) -> some View {
        content
            .onReceive(VoiceInbox.shared.$catalog.receive(on: RunLoop.main)) { _ in
                guard isHome, let catalog = VoiceInbox.shared.catalog else { return }
                VoiceInbox.shared.catalog = nil
                section = catalog
            }
            .onReceive(NotificationCenter.default.publisher(for: VoiceInbox.leaveNotification)) { _ in
                section = nil
            }
    }
}
