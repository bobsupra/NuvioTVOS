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
    /// The one that pressed something in Settings last.
    private weak var setting: PhoneChannel?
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
        for own in owns.values { own.stop() }
        owns = [:]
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
        PhoneMenu.shared.leaveStreams()
        isConnected = false
        phone = nil
        resending?.invalidate()
        resending = nil
        PhonePointer.shared.hide()
        video.marking.phoneLeft()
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
        channel.heard = ProcessInfo.processInfo.systemUptime
        let value = message["v"] as? String ?? ""
        /// JSON has numbers that are too large for a time or a place on the screen.
        func number(_ key: String) -> Double { min(max(message[key] as? Double ?? 0, -1e6), 1e6) }
        guard playsAlone(channel, message) else { return }
        if kind == "faces" {
            let phone = message["me"] as? String ?? "", pin = message["p"] as? String ?? "", isForTelevision = message["w"] as? String == "tv"
            Task { [weak channel] in
                let refusal = await PhoneProfiles.shared.open(value, pin: pin, on: phone, isForTelevision: isForTelevision)
                if let channel { PhoneRemote.shared.say("faced", ["i": value, "n": message["n"] as? Int ?? 0, "no": refusal ?? "", "ok": refusal == nil] as [String: Any], to: channel) }
            }
            return
        }
        if let own = channel.own, !["me", "look", "bell", "follow", "got", "ear"].contains(kind) { return received(kind, value, message, for: own, from: channel) }
        if ["key", "skip", "seek", "next", "jump", "ep", "src", "sub", "load", "text", "strm", "stop", "mark", "quick", "stay"].contains(kind) { tellSoon() }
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
            channel.rows = message["rows"] as? Int
            // Another phone may have the list open.
            if !showsStreams { PhoneMenu.shared.leaveStreams() }
            tellStreams()
            if value == "subs" { say("subs", video.subtitles()) }
            if value == "get" { say("files", PhoneDownloads.list) }
            if value == "follow" { say("follow", followed) }
            channel.showsFilm = message["film"] as? Bool == true
            if channel.showsFilm { showFilm() }
            let menu = message["m"] as? String
            let hadSettings = channel.showsSettings
            channel.showsSettings = menu == "settings" && message["c"] != nil
            if !link.open.contains(where: \.showsSettings) { hadSettings ? PhoneSettings.shared.show(nil) : PhoneSettings.shared.lose() }
            if let menu { tellMenu(menu, category: message["c"] as? String) }
            if value == "info" { say("info", video.details(similar: message["like"] as? Bool == true)) }
        case "me":
            video.menu.act("shut", on: "")
            phone?.told["look"] = nil
            phone?.told["bell"] = nil
            phone?.told["whole"] = nil
            phoneLog.notice("page: \((message["w"] as? String ?? "").filter { $0.isLetter || $0 == " " }.prefix(24), privacy: .public)")
            // The page from the internet serves older versions too, which have no menu.
            say("whole", 1)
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
        case "mark": video.marking.act(value, on: message["i"] as? String ?? "", Int(number("s")))
        case "stop": video.stop()
        case "stay": video.stay()
        case "quick": video.menu.act(value, on: message["i"] as? String ?? "")
        case "ep": video.play(season: message["s"] as? Int ?? 0, episode: message["e"] as? Int ?? 0)
        case "src": video.play(source: value)
        case "strm":
            guard let list = video.choice?.list() else { return }
            if let no = PhoneStreams.shared.act(value, on: message["i"] as? String ?? "", item: message["with"] as? String ?? "", list: list) { refuse(no) }
        case "open" where PhoneMenu.shared.knows(value): PhoneMenu.shared.open(value, plays: message["play"] as? Bool == true)
        case "open": video.open(title: value)
        case "parts": if let season = message["s"] as? Int { PhoneMenu.shared.season(season) { PhoneRemote.shared.say($0, $1) } }
        case "turn": PhoneMenu.shared.turn(value) { PhoneRemote.shared.say($0, $1) }
        case "streams":
            phone?.told["srcs"] = nil
            forgetStreams()
            PhoneMenu.shared.streams(value, season: message["s"] as? Int, episode: message["e"] as? Int)
        case "film":
            channel.showsFilm = true
            showFilm()
        case "peek": video.peek(at: number("v")) { PhoneRemote.shared.say("peek", $0) }
        case "menu":
            if value == "livetv" { phone?.told["tv"] = nil }
            tellMenu(value, category: message["c"] as? String)
        case "tvs":
            phone?.told["tvs"] = nil
            PhoneMenu.shared.live?.channels(value, message["q"] as? String ?? "", from: message["n"] as? Int ?? 0) { PhoneRemote.shared.say($0, $1) }
        case "tune": PhoneMenu.shared.tune(value)
        case "tvf": PhoneMenu.shared.live?.favor(value, message["on"] as? Bool == true)
        case "find": PhoneMenu.shared.find(value) { PhoneRemote.shared.say($0, $1) }
        case "page":
            phone?.told["page"] = nil
            phone?.told["parts"] = nil
            PhoneMenu.shared.show(value, anew: message["new"] as? Bool == true) { PhoneRemote.shared.say($0, $1) }
        case "who":
            phone?.told["person"] = nil
            PhoneMenu.shared.person(value) { PhoneRemote.shared.say($0, $1) }
        case "hold":
            phone?.told["held"] = nil
            PhoneMenu.shared.hold(value, on: message["i"] as? String ?? "") { PhoneRemote.shared.say($0, $1) }
        case "held": PhoneMenu.shared.act(value, on: message["i"] as? String ?? "", page: message["of"] as? String ?? "")
        case "top": PhoneMenu.shared.top(value) { PhoneRemote.shared.say($0, $1) }
        case "pick": PhoneMenu.shared.pick(message["i"] as? String ?? "", value) { PhoneRemote.shared.say($0, $1) }
        case "cal": PhoneMenu.shared.calendar(value, message["i"] as? String ?? "") { PhoneRemote.shared.say($0, $1) }
        case "unfind": PhoneMenu.shared.forgetSearches { PhoneRemote.shared.say($0, $1) }
        case "place": PhoneMenu.shared.open(place: value, message["i"] as? String ?? "")
        case "set":
            setting = channel
            switch PhoneSettings.shared.act(value, on: message["i"] as? String ?? "") {
            case .done: break
            case .unknown: refuse(L10n.string("phone_only_on_tv", fallback: "This one can be changed only on the Apple TV."))
            case .television(let entry):
                if let entry { PhoneMenu.shared.open(entry) }
                say("no", L10n.string("phone_opened_on_tv", fallback: "Opened on the Apple TV"))
            }
        case "seekset": say("setsf", ["q": value, "l": PhoneSettings.found(value)] as [String: Any])
        case "pics":
            let marks = message["v"] as? [String] ?? []
            PhoneMenu.shared.pictures(marks) { [weak channel] in PhoneRemote.shared.say("poster", $0, to: channel) }
            PhoneStreams.shared.pictures(marks) { [weak channel] in PhoneRemote.shared.say("poster", $0, to: channel) }
        case "posters": video.posters(message["v"] as? [String] ?? []) { [weak channel] in PhoneRemote.shared.say("poster", ["id": $0, "src": $1], to: channel) }
        case "sub":
            video.show(subtitle: value)
            // Told again: one that couldn't be loaded isn't on.
            phone?.told["subs"] = nil
        case "list":
            phone?.told["eps"] = nil
            phone?.told["srcs"] = nil
            forgetStreams()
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
            let id = message["id"] as? String ?? ""
            if let no = (value == "delete" ? refusal(toDelete: id) : nil) ?? PhoneDownloads.act(value, on: id, playing: nil) { refuse(no) }
            phone?.told["files"] = nil
            if message["m"] as? String == "downloads" { tellMenu("downloads", category: nil) } else { say("files", PhoneDownloads.list) }
        case "loads":
            if value == "play" { PhoneMenu.shared.open(place: "download", message["i"] as? String ?? "") } else { PhoneDownloads.set(value, message["i"] as? String ?? "") }
            tellMenu("downloads", category: nil)
        case "party":
            if value == "make" {
                PhoneMenu.shared.host(message["i"] as? String ?? "", season: message["s"] as? Int, episode: message["e"] as? Int)
            } else if PhoneParty.shared.act(value, message["i"] as? String ?? "") {
                if value == "source" {
                    phone?.told["srcs"] = nil
                    forgetStreams()
                }
                PhoneMenu.shared.open(place: "party", value)
            }
            tellParty()
        case "got":
            let running = Set((DownloadManager.shared.active + DownloadManager.shared.paused).map(\.id))
            gotten.formIntersection(running)
        case "ear": phoneLog.notice("speech: \(value.prefix(16), privacy: .public)")
        default: break
        }
    }

    /// Words from the phone go into the field being written in, or are done as a command. A link opens its title.
    // MARK: From a phone that plays for itself

    private var owns: [String: PhoneOwn] = [:]

    /// Every message says for whom the phone plays. What it was told for somebody else doesn't hold any more.
    private func playsAlone(_ channel: PhoneChannel, _ message: [String: Any]) -> Bool {
        let wanted = message["o"] as? String ?? "", before = channel.own, since = message["os"] as? Double ?? 0
        // One that got lost before the switch and was sent again after it.
        guard since >= channel.since else { return false }
        let hasSwitched = since > channel.since
        channel.since = since
        if wanted.isEmpty {
            if let phone = owns.first(where: { $0.value === channel.own })?.key { PhoneProfiles.shared.close(phone) }
            channel.own = nil
        } else {
            // Said every time: a page that asks again needs an answer again.
            func refuse(_ reason: String) -> Bool {
                channel.told["alone"] = nil
                say("alone", reason, to: channel)
                return false
            }
            guard let phone = message["me"] as? String, phone.count < 80, let profile = PhoneMenu.shared.profiles.first(where: { PhonePlayer.mark($0.id) == wanted }),
                  PhoneProfiles.shared.mayPlay(profile, on: phone) else { return refuse("") }
            if owns[phone] == nil, owns.count > 3 {
                guard let gone = owns.filter({ $0.value.hasLeft }).min(by: { $0.value.heard < $1.value.heard }) else { return refuse("Four devices play already") }
                gone.value.stop()
                gone.value.pages.leave()
                owns[gone.key] = nil
            }
            let own = owns[phone] ?? PhoneOwn(profile: profile)
            owns[phone] = own
            own.change(to: profile)
            own.isHeard()
            channel.own = own
        }
        // The page forgets everything then, from one profile to another too, where much is the same.
        if hasSwitched || before !== channel.own {
            channel.told = [:]
            channel.rows = nil
        }
        if before !== channel.own {
            if channel.own == nil {
                before?.stop()
                before?.pages.leave()
                owns = owns.filter { $0.value !== before }
            } else { PhoneMenu.shared.leaveStreams() }
        }
        return true
    }

    private func received(_ kind: String, _ value: String, _ message: [String: Any], for own: PhoneOwn, from channel: PhoneChannel) {
        func number(_ key: String) -> Double { min(max(message[key] as? Double ?? 0, -1e6), 1e6) }
        let say: PhoneMenu.Say = { [weak channel] key, value in if let channel { PhoneRemote.shared.say(key, value, to: channel) } }
        func forget(_ keys: String...) { for key in keys { channel.told[key] = nil } }
        let id = message["i"] as? String ?? "", season = message["s"] as? Int, episode = message["e"] as? Int
        own.under {
        switch kind {
        case "hi":
            channel.rows = message["rows"] as? Int
            channel.showsFilm = true
            if channel.rows == nil { own.leaveList() }
            if value == "sources" { say("srcs", own.sources()) }
            if let menu = message["m"] as? String { own.pages.tell(menu, category: message["c"] as? String, say: say) }
            tell(own)
            tellStreams(of: own)
            if value == "info" { say("info", own.details()) }
        case "spot", "stop":
            if let film = message["f"] as? Int { own.isAt(number("v"), plays: message["r"] as? Bool == true, hasEnded: message["end"] as? Bool == true, of: film) }
            if kind == "stop" { own.stop() }
            tell(own)
        case "film": tell(own)
        case "peek": own.peek(at: number("v")) { say("peek", $0) }
        case "next": own.playNext(); tell(own)
        case "ep": own.play(season: season ?? 0, episode: episode ?? 0); tell(own)
        case "src": own.play(source: value); tell(own)
        case "quick": own.act(value, on: id)
        case "stay": own.stay(value); tell(own)
        case "mark": own.byHand.act(value, on: id, Int(number("s")))
        case "strm":
            if let list = own.list(), let no = own.streams.act(value, on: id, item: "", list: list) { tell(own, no) }
            tellStreams(of: own)
        case "streams":
            forget("srcs")
            forgetStreams()
            own.pages.streams(value, season: season, episode: episode, fromStart: message["new"] as? Bool == true)
            if message["best"] as? Bool == true { own.playBest() }
            tell(own)
        case "list":
            forgetStreams()
            forget("eps", "srcs", "subs", "info")
            switch value {
            case "sources": say("srcs", own.sources())
            case "episodes": say("eps", own.episodes(season: season))
            case "info": say("info", own.details())
            default: break
            }
        case "menu":
            if value == "livetv" { forget("tv") }
            own.pages.tell(value, category: message["c"] as? String, say: say)
        case "tvs":
            forget("tvs")
            own.pages.live?.channels(value, message["q"] as? String ?? "", from: message["n"] as? Int ?? 0, say: say)
        case "tune": own.play(channel: value)
        case "tvf": own.pages.live?.favor(value, message["on"] as? Bool == true)
        case "zap": own.zap(by: value == "-1" ? -1 : 1)
        case "row":
            if message["new"] as? Bool == true { for key in channel.told.keys where key.hasPrefix("whole") { channel.told[key] = nil } }
            own.pages.whole(value, tab: message["tab"] as? Int, more: message["more"] as? Bool == true, say: say)
        case "pick": own.pages.pick(id, value, say: say)
        case "load":
            if value == "delete", let no = refusal(toDelete: id) { return tell(own, no) }
            if let no = PhoneDownloads.act(value, on: id, playing: nil) { tell(own, no) }
            own.pages.tell("downloads", category: nil, say: say)
        case "loads":
            if value == "play" { own.play(download: id) } else { PhoneDownloads.set(value, id) }
            own.pages.tell("downloads", category: nil, say: say)
        case "set":
            setting = channel
            guard own.otherProfile == nil, case .done = PhoneSettings.shared.act(value, on: id, mayOpen: false) else {
                return tell(own, L10n.string("phone_only_on_tv", fallback: "This one can be changed only on the Apple TV"))
            }
        case "seekset": say("setsf", ["q": value, "l": own.otherProfile == nil ? PhoneSettings.found(value) : []] as [String: Any])
        case "find": own.pages.find(value, say: say)
        case "page":
            forget("page", "parts")
            own.pages.show(value, anew: message["new"] as? Bool == true, say: say)
        case "parts": if let season { own.pages.season(season, say: say) }
        case "turn": own.pages.turn(value, say: say)
        case "who":
            forget("person")
            own.pages.person(value, say: say)
        case "hold":
            forget("held")
            own.pages.hold(value, on: id, say: say)
        case "held": own.pages.act(value, on: id, page: message["of"] as? String ?? "")
        case "top": own.pages.top(value, say: say)
        case "cal": own.pages.calendar(value, id, say: say)
        case "unfind": own.pages.forgetSearches(say: say)
        case "pics":
            let marks = message["v"] as? [String] ?? []
            own.pages.pictures(marks) { say("poster", $0) }
            own.streams.pictures(marks) { say("poster", $0) }
            PhoneStreams.shared.pictures(marks) { say("poster", $0) }
        case "party", "place", "text": tell(own, "This one belongs to the Apple TV. Choose it under your profile first.")
        // The keys and the arrow of the television are left alone.
        default: break
        }
        }
    }

    private func phones(of own: PhoneOwn) -> [PhoneChannel] { link?.open.filter { $0.own === own } ?? [] }

    /// What the phone plays by itself, and where its page gets it from.
    func tell(_ own: PhoneOwn) {
        let phones = phones(of: own)
        guard !phones.isEmpty else { return }
        let (now, film, menu, mark) = own.under { (own.now, own.video(anew: phones.contains { $0.told["film"] == nil }), own.menuState, own.markState) }
        for phone in phones {
            for (key, value) in [("now", now), ("art", own.picture), ("marks", own.marks), ("get", [[String: Any]]()), ("field", [String: Any]()), ("quick", menu), ("mark", mark), ("film", film.at)] as [(String, Any)] {
                say(key, value, to: phone)
            }
            if let lines = film.lines { tell(lines, film.pictures, to: phone) }
            phone.say("{}")
        }
    }

    /// The lines over the video, and those of them that are pictures.
    private func tell(_ lines: [String: Any], _ pictures: [String: String], to phone: PhoneChannel) {
        say("cues", lines, to: phone)
        for key in phone.told.keys where key.hasPrefix("cue:") && pictures[String(key.dropFirst(4))] == nil { phone.told[key] = nil }
        for (mark, picture) in pictures where !picture.isEmpty { say("cue:" + mark, picture, to: phone) }
    }

    /// - Parameter picture: one of the pictures the times are set by, nil when something else of it changed.
    func tellMarking(of own: PhoneOwn, picture: [String: Any]? = nil) {
        guard picture == nil else { return phones(of: own).forEach { say("still", picture ?? [:], to: $0) } }
        tell(own)
    }

    func hasRoom(for own: PhoneOwn) -> Bool { phones(of: own).allSatisfy { $0.unconfirmed < 60 } }

    func tell(_ own: PhoneOwn, _ words: String) {
        for phone in phones(of: own) {
            phone.told["no"] = nil
            say("no", words, to: phone)
        }
    }

    func tellStreams(of own: PhoneOwn) {
        let phones = phones(of: own).filter { $0.rows != nil }
        guard !phones.isEmpty, let list = own.under({ own.list() }) else { return }
        for phone in phones { own.streams.tell(list, wanted: phone.rows) { say($0, $1, to: phone) } }
    }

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
        guard let phone, phone.own == nil else { return }
        video.keepPicture { PhoneRemote.shared.tell() }
        for (key, value) in [("now", now), ("at", video.position ?? 0), ("buf", video.buffered), ("art", video.picture), ("marks", video.marks), ("get", downloads), ("field", asks), ("mark", video.marking.state)] as [(String, Any)] { say(key, value) }
        // An answer even when there is no news: the page takes silence for an Apple TV that sleeps.
        phone.say("{}")
    }

    private func say(_ key: String, _ value: Any, to channel: PhoneChannel? = nil) {
        guard let data = try? JSONSerialization.data(withJSONObject: [key: value], options: .sortedKeys), let phone = channel ?? phone, data != phone.told[key] else { return }
        phone.told[key] = data
        count += 1
        // Numbered: what got lost is sent again and may come after something newer.
        phone.say("{\"n\":\(count)," + String(decoding: data.dropFirst(), as: UTF8.self), isPicture: key == "poster" || key.hasPrefix("cue:"))
    }

    /// The page sees soon what came of its command, and not only when it asks next.
    private func tellSoon() {
        if beating != nil { tellFilm() }
        soon?.cancel()
        soon = Task {
            for wait in [0.3, 0.9] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                tell()
                if beating != nil { tellFilm() }
            }
        }
    }

    private var filmAsked = ContinuousClock.now - .seconds(60)
    private var beating: Task<Void, Never>?
    private var ending: Task<Void, Never>?

    /// Whether a phone has the list of streams open; nothing is put together for it otherwise.
    var showsStreams: Bool { link?.open.contains { $0.own == nil && $0.rows != nil } == true }

    /// The list of streams on the TV, at once when anything in it changes.
    func tellStreams() {
        guard showsStreams, let list = video.choice?.list() else { return }
        for phone in link?.open ?? [] where phone.own == nil {
            guard let rows = phone.rows else { continue }
            PhoneStreams.shared.tell(list, wanted: rows) { say($0, $1, to: phone) }
        }
    }

    private func forgetStreams() {
        guard let phone else { return }
        for key in phone.told.keys where key.hasPrefix("str") { phone.told[key] = nil }
    }

    /// The video itself, which the page plays along: where it gets it from, and every second where the television is in it.
    private func showFilm() {
        filmAsked = .now
        ending?.cancel()
        tellFilm()
        guard beating == nil else { return }
        beating = Task {
            while !Task.isCancelled, ContinuousClock.now - filmAsked < .seconds(5) {
                try? await Task.sleep(for: .seconds(1))
                tellFilm()
            }
            beating = nil
            // Nothing is sent now. Kept for a moment, so that whoever comes back to it doesn't wait until it is opened again.
            ending = Task {
                for _ in 0..<30 where video.keepsFilm {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                }
                video.endFilm()
            }
        }
    }

    private func tellFilm() {
        let phones = link?.open.filter { $0.own == nil && $0.showsFilm } ?? []
        guard !phones.isEmpty else { return }
        let film = video.film()
        for phone in phones {
            let before = phone.told["film"]
            say("film", film.at, to: phone)
            // The page forgets the place in the last video, so the first of the next one is told even when it is the same.
            if phone.told["film"] != before { (phone.told["beat"], phone.told["cues"]) = (nil, nil) }
            if let beat = film.beat { say("beat", beat, to: phone) }
            guard let lines = film.lines else { continue }
            tell(lines, film.pictures, to: phone)
        }
    }

    /// The page of Settings that the phone has open, at once when anything on it changes.
    /// Neither what the television plays nor what any of the phones does.
    private func refusal(toDelete mark: String) -> String? {
        ([video.address] + owns.values.map(\.address)).lazy.compactMap { PhoneDownloads.refusal(of: mark, playing: $0) }.first
    }

    func tellSettings() {
        for phone in link?.open ?? [] where phone.own?.pages.isInSettings == true { PhoneSettings.shared.tell { say($0, $1, to: phone) } }
        guard let phone, phone.own == nil else { return }
        PhoneSettings.shared.tell { say($0, $1) }
    }

    /// Another page of Settings, on the phone.
    func openSettings(_ place: String, _ title: String) {
        setting?.told["setto"] = nil
        say("setto", ["c": place, "n": title], to: setting)
    }

    /// The player's menu that the phone has open, at once when anything in it changes.
    func tellPlayerMenu() { if phone?.own == nil { say("quick", video.menu.state) } }

    /// The times being marked by hand, at once when they change.
    func tellMarking() { if phone?.own == nil { say("mark", video.marking.state) } }

    func tellMarking(picture: [String: Any]) { say("still", picture) }

    /// Whether another picture may go: about two are on their way.
    var hasRoom: Bool { (phone?.unconfirmed ?? .max) < 60 }

    /// What the TV says about something done on the phone.
    func tell(_ words: String) { refuse(words) }

    func tellParty() { PhoneMenu.shared.party { PhoneRemote.shared.say($0, $1) } }

    private func tellMenu(_ page: String, category: String?) {
        PhoneMenu.shared.tell(page, category: category) { PhoneRemote.shared.say($0, $1) }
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
