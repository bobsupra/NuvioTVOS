import Combine
import MediaPlayer
import Network
import UIKit

/// A phone as the remote: a web page the Apple TV hands out itself, joined to it by `PhoneLink`.
/// Everything stays in the home network. Only a page opened over https may use the phone's
/// gyroscope and microphone, so for those the same page is on GitHub; what they pick up still
/// goes straight to the Apple TV.
@MainActor
final class PhoneRemote: ObservableObject {
    static let shared = PhoneRemote()
    static let isOnKey = "nuvio.tv.phoneRemote.isOn"
    /// How to save the page on a phone and what to allow there. The page itself has the same address as `WEB`.
    static let demo = "https://david325345.github.io/nuvio-openings/remote-demo/"

    @Published private(set) var isConnected = false
    /// What the QR code holds; nil while it is off or the Apple TV has no network.
    @Published private(set) var address: String?

    let video = PhonePlayer()
    private var link: PhoneLink?
    private var pages: PhonePageServer?
    private var name: PhoneName?
    private var phone: PhoneChannel?
    private var resending: Timer?
    private var observers: [NSObjectProtocol] = []
    private var count = 0
    /// Tells when the Apple TV gets its address only after Nuvio has started, or another one.
    private var network: NWPathMonitor?
    private var starting: Task<Void, Never>?
    private var tries = 0, started = Date.distantPast
    private var soon: Task<Void, Never>?

    var isOn: Bool { UserDefaults.standard.bool(forKey: Self.isOnKey) }

    private init() {
        let center = NotificationCenter.default
        // What was open before the Apple TV slept or another app was in front is dead by now.
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneRemote.shared.restart() }
        })
        // A download woke Nuvio for a moment: a page left open on the phone gets to know how far it is.
        observers.append(center.addObserver(forName: DownloadManager.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                // Once for each time: the phone needs a moment to find it.
                guard UIApplication.shared.applicationState == .background, !PhoneRemote.shared.isConnected, PhoneRemote.shared.started.timeIntervalSinceNow < -30 else { return }
                PhoneRemote.shared.restart()
            }
        })
    }

    func setOn(_ isOn: Bool) {
        UserDefaults.standard.set(isOn, forKey: Self.isOnKey)
        isOn ? restart() : stop()
    }

    func startIfOn() {
        if isOn, link == nil { restart() }
    }

    /// Every phone has to scan the code again.
    func forget() {
        PhoneLink.forget()
        PhoneNotices.shared.forget()
        restart()
    }

    /// What a page needs in its address to find this Apple TV; nil without a network.
    var fragment: String? { address?.firstIndex(of: "#").flatMap { address?[$0...].dropFirst() }.map(String.init) }

    private func restart() {
        stop()
        guard isOn else { return }
        tries = 0
        started = .now
        let network = NWPathMonitor()
        network.pathUpdateHandler = { _ in MainActor.assumeIsolated { PhoneRemote.shared.refresh() } }
        network.start(queue: .main)
        self.network = network
        start(after: 0.05)
    }

    /// The address in the QR code is the one the Apple TV has now.
    func refresh() {
        guard isOn else { return }
        let host = SubtitleFontUploadServer.localIPv4Address()
        if let link {
            let new = host.map { "http://\($0):\(PhonePageServer.port)/#\(link.hash(address: $0))" }
            if new != address { address = new }
            if name?.name != link.name || name?.address != host {
                // The old one goes first: the network takes two under one name for a mistake.
                name = nil
                name = host.flatMap { PhoneName(link.name, address: $0) }
            }
        } else if host != nil, starting == nil {
            tries = 0
            start(after: 0.05)
        }
    }

    /// Not at once: what had the ports before lets go of them a moment later.
    private func start(after seconds: Double) {
        starting?.cancel()
        starting = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            starting = nil
            do { try open() } catch { failed(error) }
        }
    }

    private func failed(_ error: Error) {
        phoneLog.error("no link: \(String(describing: error), privacy: .public)")
        close()
        tries += 1
        if tries < 6 { start(after: Double(tries)) }
    }

    private func open() throws {
        guard isOn, link == nil, SubtitleFontUploadServer.localIPv4Address() != nil else { return }
        let files = ["index.html", "icon.png"].map { Bundle.main.url(forResource: $0, withExtension: nil, subdirectory: "PhoneRemote").flatMap { try? Data(contentsOf: $0) } }
        guard let page = files[0], let icon = files[1] else { return }
        let link = try PhoneLink()
        self.link = link
        link.quiet = { MainActor.assumeIsolated { PhoneRemote.shared.lost() } }
        link.failed = { [weak link] error in MainActor.assumeIsolated { if let link, PhoneRemote.shared.link === link { PhoneRemote.shared.failed(error) } } }
        link.made = { channel in
            channel.message = { [weak channel] data in MainActor.assumeIsolated { if let channel { PhoneRemote.shared.received(data, from: channel) } } }
            channel.closed = { [weak channel] in MainActor.assumeIsolated { if PhoneRemote.shared.phone === channel { PhoneRemote.shared.lost() } } }
        }
        let pages = try PhonePageServer(page: page, icon: icon)
        self.pages = pages
        pages.failed = { [weak pages] error in MainActor.assumeIsolated { if let pages, PhoneRemote.shared.pages === pages { PhoneRemote.shared.failed(error) } } }
        refresh()
        phoneLog.notice("waiting for a phone")
        #if targetEnvironment(simulator)
        // For trying the page out against a simulator.
        try? address?.write(to: URL.cachesDirectory.appending(path: "phone-remote.txt"), atomically: true, encoding: .utf8)
        #endif
    }

    private func stop() {
        starting?.cancel()
        starting = nil
        network?.cancel()
        network = nil
        close()
    }

    private func close() {
        lost()
        link?.stop()
        link = nil
        pages?.stop()
        pages = nil
        name = nil
        address = nil
    }

    /// Two may be open. The one that asks gets the answer, and one stays when the other goes.
    private func joined(_ channel: PhoneChannel) {
        phone = channel
        guard !isConnected else { return }
        isConnected = true
        phoneLog.notice("phone joined")
        resending = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in MainActor.assumeIsolated { PhoneRemote.shared.link?.again() } }
    }

    private func lost() {
        guard isConnected else { return }
        phoneLog.notice("phone gone")
        isConnected = false
        phone = nil
        resending?.invalidate()
        resending = nil
        PhonePointer.shared.hide()
    }

    // MARK: From the phone

    private static let keys: [String: UIPress.PressType] = [
        "up": .upArrow, "dn": .downArrow, "le": .leftArrow, "ri": .rightArrow, "ok": .select, "back": .menu, "play": .playPause,
    ]

    private func received(_ data: Data, from channel: PhoneChannel) {
        guard let link, let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let kind = message["k"] as? String else { return }
        if !channel.trusted {
            guard message["pw"] as? String == link.password else { return }
            channel.trusted = true
        }
        joined(channel)
        let value = message["v"] as? String ?? ""
        /// JSON has numbers that are too large for a time or a place on the screen.
        func number(_ key: String) -> Double { min(max(message[key] as? Double ?? 0, -1e6), 1e6) }
        if ["key", "skip", "seek", "next", "jump", "ep", "src", "sub", "load", "text"].contains(kind) { tellSoon() }
        switch kind {
        case "key":
            if value != "click" { PhonePointer.shared.hide() }
            switch value {
            case "click": PhonePointer.shared.click()
            case "home": VoiceInbox.shared.link = URL(string: "nuvio://home")
            // Only the keyboard closes; a press would close the window under it too.
            case "back" where field != nil: field?.resignFirstResponder()
            default: if let type = Self.keys[value] { PhonePresses.press(type, for: message["long"] as? Bool == true ? PhonePresses.hold : PhonePresses.tap) }
            }
        case "move": PhonePointer.shared.move(by: number("x"), number("y"))
        case "hi":
            tell()
            // The add-ons answer one after another.
            if value == "sources" { say("srcs", video.sources(opened: false)) }
            if value == "subs" { say("subs", video.subtitles()) }
            if value == "get" { say("files", PhoneDownloads.list) }
            if value == "follow" { say("follow", followed) }
            if value == "info" { say("info", video.details(similar: message["like"] as? Bool == true)) }
        case "me":
            phone?.told["look"] = nil
            phone?.told["bell"] = nil
            phoneLog.notice("page: \((message["w"] as? String ?? "").filter { $0.isLetter || $0 == " " }.prefix(24), privacy: .public)")
            say("bell", PhoneNotices.shared.state(of: value))
            guard let look = PhoneLooks.look(of: value) else { return say("look", [String: Any]()) }
            say("look", look)
        case "look": if let phone = message["me"] as? String, let look = message["v"] as? [String: Any] { PhoneLooks.keep(look, of: phone) }
        case "bell":
            guard let phone = message["me"] as? String else { return }
            if PhoneNotices.shared.keep(message["v"] as? [String: Any] ?? [:], of: phone, home: fragment ?? "") { PhoneNotices.shared.greet(phone) }
            phoneLog.notice("bell: \(PhoneNotices.shared.phones.contains { $0.id == phone } ? "on" : "off", privacy: .public)")
            self.phone?.told["bell"] = nil
            say("bell", PhoneNotices.shared.state(of: phone))
        case "follow":
            guard PhoneRemote.shared.isOn else { return }
            let items = EpisodeNoticeChoices.all().filter { value == "*" || $0.id == value }.map(\.item)
            Task { await EpisodeNoticeChoices.set(message["on"] as? Bool == true, for: items) }
        case "skip": video.skip(number("v"))
        case "seek": video.seek(number("v"))
        case "next": video.next()
        case "jump": video.jump()
        case "ep": video.play(season: message["s"] as? Int ?? 0, episode: message["e"] as? Int ?? 0)
        case "src": video.play(source: value)
        case "open": video.open(title: value)
        case "posters": video.posters(message["v"] as? [String] ?? []) { [weak channel] in PhoneRemote.shared.say("poster", ["id": $0, "src": $1], to: channel) }
        case "sub":
            video.show(subtitle: value)
            // Told again: one that couldn't be loaded isn't on.
            phone?.told["subs"] = nil
        case "list":
            phone?.told["eps"] = nil
            phone?.told["srcs"] = nil
            phone?.told["subs"] = nil
            phone?.told["files"] = nil
            phone?.told["info"] = nil
            switch value {
            case "info": say("info", video.details(similar: message["like"] as? Bool == true))
            case "get": say("files", PhoneDownloads.list)
            case "follow":
                phone?.told["follow"] = nil
                say("follow", followed)
            case "sources": say("srcs", video.sources(opened: true))
            case "subs": say("subs", video.subtitles())
            default: say("eps", video.episodes(season: message["s"] as? Int))
            }
        case "text": write(value, language: message["lang"] as? String)
        case "load":
            if let no = PhoneDownloads.act(value, on: message["id"] as? String ?? "", playing: video.address) { refuse(no) }
            phone?.told["files"] = nil
            say("files", PhoneDownloads.list)
        case "got":
            let running = Set((DownloadManager.shared.active + DownloadManager.shared.paused).map(\.id))
            gotten.formIntersection(running)
        case "ear": phoneLog.notice("speech: \(value.prefix(16), privacy: .public)")
        default: break
        }
    }

    /// Words from the phone go into the field being written in, or are done as a command. A link opens its title.
    func write(_ words: String, language: String?) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        if let field {
            field.selectAll(nil)
            field.insertText(words)
            field.resignFirstResponder()
        } else if let row = letters, !takesCommands(row) {
            row.text = words
        } else if let title = SharedTitle(words) {
            VoiceInbox.shared.titleTask?.cancel()
            VoiceInbox.shared.titleTask = Task {
                let found = await title.found()
                guard !Task.isCancelled else { return }
                if let found { video.open(id: found.id, type: found.type) } else { refuse(title.missing) }
            }
        } else if words.contains("://") {
            refuse("Nuvio opens links to films and series on IMDb and TMDB.")
        } else {
            VoiceInbox.shared.receive(words, language: language)
        }
    }

    private var field: UITextField? { PhonePresses.window?.windowScene?.windows.lazy.compactMap(\.firstResponderField).first }

    /// The row of letters of a search, while the focus is on it.
    private var letters: UISearchBar? {
        guard let window = PhonePresses.window else { return nil }
        var place: UIFocusEnvironment? = UIFocusSystem.focusSystem(for: window)?.focusedItem
        while let current = place {
            if let search = current as? UISearchController { return search.searchBar }
            if let page = current as? UISearchContainerViewController { return page.searchController.searchBar }
            place = current.parentFocusEnvironment
        }
        return nil
    }

    /// The Search screen's own: there "play The Godfather" plays it.
    private func takesCommands(_ row: UISearchBar) -> Bool { row.placeholder == L10n.string("search_placeholder", fallback: "Search movies & series") }

    // MARK: To the phone

    private func refuse(_ why: String) {
        phone?.told["no"] = nil
        say("no", why)
    }

    /// What the TV waits for words in, so that the page offers its own field; empty when there is nothing to write.
    private var asks: [String: Any] {
        guard let field else { return letters.map { ["hint": String(($0.placeholder ?? "").prefix(60))] } ?? [:] }
        return ["hint": String((field.placeholder ?? "").prefix(60)), "secret": field.isSecureTextEntry]
    }

    /// Says what has changed since it was last told; the page asks every two seconds.
    func tell() {
        guard let phone else { return }
        video.keepPicture { PhoneRemote.shared.tell() }
        for (key, value) in [("now", now), ("at", video.position ?? 0), ("buf", video.buffered), ("art", video.picture), ("marks", video.marks), ("get", downloads), ("field", asks)] as [(String, Any)] { say(key, value) }
        // An answer even when there is no news: the page takes silence for an Apple TV that sleeps.
        phone.say("{}")
    }

    private func say(_ key: String, _ value: Any, to channel: PhoneChannel? = nil) {
        guard let data = try? JSONSerialization.data(withJSONObject: [key: value], options: .sortedKeys), let phone = channel ?? phone, data != phone.told[key] else { return }
        phone.told[key] = data
        count += 1
        // Numbered: what got lost is sent again and may come after something newer.
        phone.say("{\"n\":\(count)," + String(decoding: data.dropFirst(), as: UTF8.self))
    }

    /// The page sees soon what came of its command, and not only when it asks next.
    private func tellSoon() {
        soon?.cancel()
        soon = Task {
            for wait in [0.3, 0.9] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                tell()
            }
        }
    }

    private var followed: [[String: Any]] {
        EpisodeNoticeChoices.all().map { one in
            var row: [String: Any] = ["i": one.id, "n": String(one.name.prefix(80)), "o": one.isOn]
            if let next = one.next { row["d"] = next.iso }
            return row
        }
    }

    private var now: [String: Any] {
        if let now = video.now { return now }
        guard let info = MPNowPlayingInfoCenter.default().nowPlayingInfo, let title = info[MPMediaItemPropertyTitle] as? String else { return [:] }
        let line = info[MPMediaItemPropertyArtist] as? String ?? info[MPMediaItemPropertyAlbumTitle] as? String ?? ""
        return ["title": String(title.prefix(90)), "line": String(line.prefix(90)), "plays": (info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0) > 0]
    }

    /// The downloads a phone knows about. Kept, because tvOS may have started Nuvio anew meanwhile.
    private var gotten = Set(UserDefaults.standard.stringArray(forKey: "nuvio.tv.phoneRemote.downloads") ?? []) {
        didSet { if gotten != oldValue { UserDefaults.standard.set(Array(gotten), forKey: "nuvio.tv.phoneRemote.downloads") } }
    }

    private var downloads: [[String: Any]] {
        let manager = DownloadManager.shared
        let open = manager.active + manager.paused
        // Without those deleted meanwhile.
        gotten = gotten.intersection(manager.items.map(\.id)).union(open.map(\.id))
        // One that has ended stays in the list until somebody has seen it there.
        let ended = manager.items.filter { gotten.contains($0.id) && ($0.state == .done || $0.state == .failed) }
        return (open.prefix(8) + ended.suffix(4)).map { item in
            PhoneDownloads.line(for: item, speed: manager.speeds[item.id])
        }
    }
}

private extension UIView {
    /// The text field the keyboard on screen writes into. Search has one all the time, and takes commands too.
    var firstResponderField: UITextField? {
        if self is UISearchBar { return nil }
        if let field = self as? UITextField, field.isFirstResponder { return field }
        for view in subviews { if let field = view.firstResponderField { return field } }
        return nil
    }
}

// MARK: - Over every screen

/// A window above the app's, for the arrow: pages and videos cover one below them.
/// It never takes the focus or a press.
@MainActor
final class PhoneOverlay {
    static let shared = PhoneOverlay()
    private var made: UIWindow?

    var window: UIWindow? {
        show()
        return made
    }

    func show() {
        guard made?.windowScene == nil, let scene = PhonePresses.window?.windowScene else { return }
        let window = Window(windowScene: scene)
        window.rootViewController = UIViewController()
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        window.windowLevel = .alert + 1
        window.isHidden = false
        made = window
    }

    private final class Window: UIWindow {
        override var canBecomeKey: Bool { false }
    }
}
