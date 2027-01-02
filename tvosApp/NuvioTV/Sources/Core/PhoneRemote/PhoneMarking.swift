import Combine
import CoreGraphics
import Foundation

/// What plays and lets its times be set by hand: the TV's player, or a phone that plays by itself.
@MainActor
protocol SkipMarker: AnyObject {
    var didShutdown: Bool { get }
    var marking: SkipMarking? { get }
    var markingNote: String? { get }
    var markingPictures: MarkingPictures? { get }
    var markedSkipIntervals: [SkipInterval] { get }
    var canMark: Bool { get }
    var isMarkingFilm: Bool { get }
    var unfound: [SkipMarking.What] { get }
    var unfoundLabel: String { get }
    var canMarkScene: Bool { get }
    var areCreditsRefused: Bool? { get }
    /// A film's credits as the picture told them.
    var pictureSkipIntervals: [SkipInterval] { get }
    /// What the Skip button skips now.
    var skipsNow: SkipInterval? { get }
    func markDetail(of what: SkipMarking.What) -> String
    func isThemeprintOn(for interval: SkipInterval) -> Bool
    func isRefused(_ kind: PlaybackChapters.Kind) -> Bool?
    func segment(_ kind: PlaybackChapters.Kind) -> SkipInterval?
    func startMarking(_ what: SkipMarking.What, onPhone: Bool)
    func chooseMark(_ what: SkipMarking.What)
    func moveMark(to second: Int)
    func setMarkingJump(_ jump: Int)
    func markToTheEnd()
    func markingSelect()
    func markingBack()
    func changeMark()
    func tryMark()
    func saveMark()
    func removeAllMarks()
    func endMarking()
    func refuseActiveInterval(_ other: SkipInterval?)
    func refuse(_ kind: PlaybackChapters.Kind)
    func refuseCredits()
    func canSayWithoutOpening(ofSeason: Bool) -> Bool
    func isWithoutOpening(ofSeason: Bool) -> Bool
    func sayWithoutOpening(ofSeason: Bool)
}

extension PlayerViewModel: SkipMarker {
    var skipsNow: SkipInterval? { segmentToSkip(at: clock.position) }
    func isWithoutOpening(ofSeason: Bool) -> Bool { ofSeason ? isSeasonWithoutOpening : isEpisodeWithoutOpening }
}

/// The Skip button and the marking by hand as the phone shows them. The player does all of it, the same as for the TV's
/// own screen; started on the phone, that screen stays away and the video goes on.
@MainActor
final class PhoneMarking {
    /// Who hears of it.
    struct Listener {
        var changed: @MainActor () -> Void = { PhoneRemote.shared.tellMarking() }
        var picture: @MainActor ([String: Any]) -> Void = { PhoneRemote.shared.tellMarking(picture: $0) }
        var words: @MainActor (String) -> Void = { PhoneRemote.shared.tell($0) }
        var hasRoom: @MainActor () -> Bool = { PhoneRemote.shared.hasRoom }
        var isThere: @MainActor () -> Bool = { PhoneRemote.shared.isConnected }
    }

    private let listener: Listener
    private weak var player: (any SkipMarker)?
    private var watched: Set<AnyCancellable> = []
    private var pictures: AnyCancellable?
    private weak var source: MarkingPictures?
    /// What the phone has: which picture of a second, and whether the large one.
    private var sent: [Int: (picture: CGImage, isLarge: Bool)] = [:]
    private var sending: Task<Void, Never>?
    /// The TV's words about what the phone did go to the phone as well.
    private var hearsUntil = Date.distantPast

    private static let large = 768, small = 300

    init(_ listener: Listener = Listener()) { self.listener = listener }

    /// One that tells by itself when something changes (`changed`).
    func watch(own player: any SkipMarker) { self.player = player }

    func watch(_ player: PlayerViewModel?) {
        self.player = player
        (watched, pictures, sent) = ([], nil, [:])
        guard let player else { return }
        // Told a moment later, when the value is there.
        player.$marking.combineLatest(player.$markingNote).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.changed() } }.store(in: &watched)
        player.$playerToast.compactMap { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] toast in MainActor.assumeIsolated { self?.heard(toast.message) } }.store(in: &watched)
    }

    // MARK: To the phone

    /// "Ends at 1:32 · Sound", what a held button offers, and whether it says that it can be held.
    func button(for interval: SkipInterval, of player: any SkipMarker) -> [String: Any] {
        var button: [String: Any] = ["r": interval.refusalLabel, "h": player.isThemeprintOn(for: interval), "w": Self.name(of: interval.isIntro ? .opening : interval.isRecap ? .recap : .ending), "p": sign("hand.thumbsdown")]
        button["d"] = SkipSegmentOverlay.detailText(for: interval, showSource: showsSource)
        return button
    }

    /// What stands in the Skip button's place when nobody knows the times; otherwise only that they can be set.
    func offer(of player: any SkipMarker) -> [String: Any]? {
        guard player.canMark else { return nil }
        guard let first = player.unfound.first else {
            return ["t": L10n.string("player_mark_by_hand", fallback: "Mark by Hand"), "d": player.isMarkingFilm ? L10n.string("player_mark_row_movie", fallback: "Credits or a scene in them") : L10n.string("player_mark_row_episode", fallback: "Opening, ending or a scene"), "w": "", "p": sign("slider.horizontal.below.rectangle")]
        }
        return ["t": player.unfoundLabel, "d": L10n.string("player_mark_not_found", fallback: "Not found"), "w": Self.name(of: first), "p": sign("slider.horizontal.below.rectangle"), "find": true]
    }

    private func sign(_ name: String) -> String { PhoneStreams.shared.symbol(name) }

    private var showsSource: Bool { ProfileSettings.current.bool(forKey: SettingsKey.showSkipSource) }

    /// The same page as on the TV.
    var state: [String: Any] {
        guard let player, !player.didShutdown, let made = player.marking else { return [:] }
        var state: [String: Any] = ["len": Int(made.duration), "last": made.last, "at": made.shown, "w": Self.name(of: made.what), "film": made.isFilm, "tv": !made.isOnPhone]
        switch made.step {
        case .choose:
            state["p"] = "choose"
            state["q"] = L10n.string("player_mark_what", fallback: "What do you want to mark?")
            state["l"] = cards(player, made)
            state["mine"] = !player.markedSkipIntervals.isEmpty
            state["no"] = refusals(player)
            (state["bin"], state["thumb"]) = (sign("trash"), sign("hand.thumbsdown"))
        case .start, .end:
            state["p"] = made.step == .start ? "start" : "end"
            state["q"] = SkipMarkingView.question(made)
            state["j"] = made.jump
            state["a"] = made.start
            if made.step == .end, let end = made.end { state["z"] = end }
            state["over"] = made.step == .end && made.end == nil
            if made.step == .end, made.what == .ending { state["fin"] = SkipMarkingView.endName(made) }
            if let ending = made.ending { state["in"] = [ending.from, ending.to] }
        case .check, .trying:
            state["p"] = made.step == .check ? "check" : "trying"
            state["q"] = made.intervals.last?.label ?? ""
            state["parts"] = made.intervals.map { part in
                ["a": part.startTime, "z": part.endTime, "e": part.reachesEnd(of: made.duration) ? SkipMarkingView.endName(made) : ""] as [String: Any]
            }
            state["signs"] = [sign("play.fill"), sign("checkmark"), sign("arrow.uturn.backward")]
            state["note"] = made.step == .check ? SkipMarkingView.note(made) : player.markingNote ?? ""
        }
        return state
    }

    private func cards(_ player: any SkipMarker, _ made: SkipMarking) -> [[String: Any]] {
        let all: [(SkipMarking.What, String, String)] = made.isFilm ? [(.ending, L10n.string("player_mark_credits", fallback: "Credits"), "text.alignleft"), (.scene, L10n.string("player_mark_scene_in_credits", fallback: "Scene in the Credits"), "film")]
            : [(.recap, L10n.string("player_mark_recap", fallback: "Recap"), "clock.arrow.circlepath"), (.opening, L10n.string("player_mark_opening", fallback: "Opening"), "music.note"), (.ending, L10n.string("player_mark_ending", fallback: "Ending"), "text.alignleft"), (.scene, L10n.string("player_mark_scene_in_ending", fallback: "Scene in the Ending"), "film")]
        return all.map { what, name, icon in
            ["i": Self.name(of: what), "n": name, "p": sign(icon), "d": player.markDetail(of: what), "off": what == .scene && !player.canMarkScene] as [String: Any]
        }
    }

    /// The rows of the TV's Options that say a time doesn't fit.
    private func refusals(_ player: any SkipMarker) -> [[String: Any]] {
        var rows: [[String: Any]] = []
        func add(_ mark: String, _ name: String, _ isRefused: Bool?, _ interval: SkipInterval?) {
            guard let isRefused else { return }
            var row: [String: Any] = ["i": mark, "n": name, "on": isRefused]
            row["d"] = SkipSegmentOverlay.optionSubtitle(for: interval, showSource: true)
            rows.append(row)
        }
        add("opening", L10n.string("player_opening_does_not_fit", fallback: "Opening Doesn't Fit"), player.isRefused(.opening), player.segment(.opening))
        add("ending", L10n.string("player_ending_does_not_fit", fallback: "Ending Doesn't Fit"), player.isRefused(.ending), player.segment(.ending))
        add("credits", L10n.string("player_credits_do_not_fit", fallback: "Credits Don't Fit"), player.areCreditsRefused, player.pictureSkipIntervals.first)
        if player.canSayWithoutOpening(ofSeason: false) { add("none", L10n.string("player_mark_without_opening_episode", fallback: "This Episode Has No Opening"), player.isWithoutOpening(ofSeason: false), nil) }
        if player.canSayWithoutOpening(ofSeason: true) { add("nones", L10n.string("player_mark_without_opening", fallback: "This Season Has No Opening"), player.isWithoutOpening(ofSeason: true), nil) }
        return rows
    }

    nonisolated static func name(of what: SkipMarking.What) -> String {
        switch what {
        case .opening: "opening"
        case .recap: "recap"
        case .ending: "ending"
        case .scene: "scene"
        }
    }

    func changed() {
        listener.changed()
        guard let made = player?.marking, let source = player?.markingPictures else {
            (pictures, self.source, sent) = (nil, nil, [:])
            return
        }
        if self.source !== source {
            (self.source, sent) = (source, [:])
            pictures = source.$pictures.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.send() } }
        }
        if made.step != .trying { send() }
    }

    /// The one looked at first and large, those beside it small, each a message of its own.
    private func send() {
        guard sending == nil else { return }
        sending = Task { [weak self] in
            while let self, let (second, picture, isLarge) = self.next {
                if !self.listener.hasRoom() {
                    guard self.listener.isThere() else { break }
                    try? await Task.sleep(for: .milliseconds(60))
                    continue
                }
                self.sent[second] = (picture, isLarge)
                if let made = await PhonePicture.jpeg(picture, width: isLarge ? Self.large : Self.small) {
                    self.listener.picture(["at": second, "src": made, "big": isLarge])
                }
            }
            self?.sending = nil
        }
    }

    private var next: (Int, CGImage, Bool)? {
        guard let made = player?.marking, let all = source?.pictures else { return nil }
        let shown = made.shown
        if let picture = all[shown], sent[shown].map({ $0.picture !== picture || !$0.isLarge }) ?? true { return (shown, picture, true) }
        let near = all.keys.filter { abs($0 - shown) <= MarkingPictures.around * made.jump }.sorted { abs($0 - shown) < abs($1 - shown) }
        return near.lazy.compactMap { second in
            guard let picture = all[second], self.sent[second].map({ $0.picture !== picture }) ?? true else { return nil }
            return (second, picture, false)
        }.first
    }

    private func heard(_ words: String) {
        if Date() < hearsUntil { listener.words(words) }
    }

    // MARK: From the phone

    func act(_ what: String, on mark: String, _ second: Int) {
        guard let player, !player.didShutdown else { return }
        let kind: SkipMarking.What? = switch mark {
        case "opening": .opening
        case "recap": .recap
        case "ending": .ending
        case "scene": .scene
        default: nil
        }
        if ["save", "remove", "refuse", "no"].contains(what) { hearsUntil = Date() + 6 }
        switch what {
        case "open":
            guard player.marking == nil else { break }
            guard player.canMark else { return listener.words(L10n.string("phone_nothing_to_mark", fallback: "Nothing can be marked here")) }
            player.startMarking(kind ?? .ending, onPhone: true)
        case "what": if let kind { player.chooseMark(kind) }
        case "to": player.moveMark(to: second)
        case "jump": player.setMarkingJump(second)
        case "fin": player.markToTheEnd()
        case "ok": player.markingSelect()
        case "back": player.markingBack()
        case "change": player.changeMark()
        case "try": player.tryMark()
        case "save": player.saveMark()
        case "remove": player.removeAllMarks()
        case "close": player.endMarking()
        case "pics": sent = [:]
        // What the Skip button skips now.
        case "refuse": if let interval = player.skipsNow { player.refuseActiveInterval(interval) }
        case "no":
            switch mark {
            case "opening": player.refuse(.opening)
            case "ending": player.refuse(.ending)
            case "credits": player.refuseCredits()
            case "none", "nones": player.sayWithoutOpening(ofSeason: mark == "nones")
            default: break
            }
        default: break
        }
        changed()
    }

    /// The phone is gone, maybe only locked. Not for long are the pictures kept open for it.
    func phoneLeft() {
        guard player?.marking?.isOnPhone == true else { return }
        if player?.marking?.step == .trying { player?.markingBack() }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard let self, !self.listener.isThere(), self.player?.marking?.isOnPhone == true else { return }
            self.player?.endMarking()
        }
    }
}
