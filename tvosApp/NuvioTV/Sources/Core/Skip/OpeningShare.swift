import CryptoKit
import Foundation
import os

/// What one viewer's Apple TV found out about one episode's file, for everybody else who will
/// watch it. Sent only when sharing is turned on, for everybody to see: under the viewer's GitHub
/// account, or without any. Nothing in it tells which add-on or link it came from, and the file's
/// name is there only as a hash.
struct OpeningContribution: Codable, Equatable, Sendable {
    struct Times: Codable, Equatable, Sendable {
        var start: Double
        var end: Double
        /// What told it: "sound", "chapters" or "plex".
        var source: String
    }

    /// A time the viewer said doesn't fit, as it was: with it the mistake can be made again and looked into.
    /// It is no voice about the right time, that's what `wrong` is for.
    struct Refusal: Codable, Equatable, Sendable {
        /// "opening", "ending", "recap", "preview" or "credits".
        var kind: String
        var start: Double
        var end: Double
        /// What told it: "sound", "chapters", "introdb", "picture"…
        var source: String
        /// What the sound went by, `OpeningMatcher.Basis`: a known opening, two episodes that sound the same…
        var basis: String?
        /// Where in the video the viewer was.
        var at: Double
        /// The player's engine: each counts a file's time its own way.
        var engine: String

        init(_ wrong: SkipInterval, basis: String? = nil, at time: Double, engine: String) {
            let round = { (seconds: Double) in (seconds * 100).rounded() / 100 }
            // An episode's ending the picture told is there with the credits it told, not with the endings.
            kind = wrong.provider == FilmCredits.provider ? "credits" : wrong.kindName
            (start, end, at) = (round(max(wrong.startTime, 0)), round(wrong.endTime), round(max(time, 0)))
            (source, self.basis, self.engine) = (wrong.provider, basis, engine)
        }
    }

    /// A theme of AnimeThemes the database doesn't have a fingerprint of yet.
    struct Theme: Codable, Equatable, Sendable {
        var kind: AnimeTheme.Kind
        var link: URL
        var episodes: [String]
        var seconds: Double
        var signature: Data
    }

    var format = 1
    var app: String
    /// What kind of device it comes from: Nuvio for Android shares into the same database. Nil only in what waits from before.
    var platform: String? = "tvos"
    /// The database's file and the episode in it (`OpeningEpisode`).
    var show: String
    var season: Int
    var episode: Int
    /// "season" and "episode" as Nuvio shows them, and the show at "imdb", "tmdb", "mal"; for an anime
    /// also "anilist", "anidb", "kitsu", "tvdb", and TheTVDB's own "tvdbSeason" and "tvdbEpisode".
    var ids: [String: String]
    var title: String
    /// Together they tell the same file again.
    var size: Int64?
    var duration: Double
    var tracks: FileTracks?
    /// `SharedOpenings.nameHash`.
    var nameHash: String?
    /// Of the sound that played: a dub can have an opening of its own.
    var audioLanguage: String?
    var opening: Times?
    var ending: Times?
    /// It is a chapter's, and it begins with the first card: the pictures before it were looked at.
    var endingSeen: Bool?
    /// "Previously on…", where the file's chapters or Plex tell it.
    var recap: Times?
    /// How that one sounds, to find it in another release of the same episode. No other episode has it.
    var recapSound: HeardEpisode?
    /// The closing credits, seen in the picture. A film's are sent on their own.
    var credits: SharedCredits?
    /// "opening", "ending" or "recap": the database's time for the file doesn't fit, and no other was found.
    /// "credits": the credits aren't where `refusedCredits` says.
    var wrong: [String]?
    var refusedCredits: SharedCredits?
    var refused: [Refusal]?
    /// What the viewer set by hand, by "opening", "ending" or a film's "credits": an ending with a scene in it has more
    /// parts. None take back what they said before.
    var byHand: [String: [HeardOpening]]?
    /// ["opening"]: the viewer says this season has none, [] that it has one after all.
    var without: [String]?
    /// The same about this episode alone.
    var withoutEpisode: [String]?
    /// With refused credits, what the rule saw in the film's pictures (`FilmCreditsPictures.summary`): the search
    /// can be run again on it by whoever looks into the mistake, without the film.
    var looks: String?
    /// How the opening sounds, when no AnimeThemes has it.
    var learned: HeardEpisode?
    var themes: [Theme] = []

    /// Times measured on the file itself. IntroDB's are its own, and may come from another release.
    static let sources: Set<String> = [OpeningSound.provider, "chapters", PlexSkipMarkers.provider]

    static func times(_ interval: SkipInterval?, duration: Double) -> Times? {
        guard let interval, sources.contains(interval.provider), interval.startTime >= 0,
              interval.endTime <= duration + 1, interval.endTime - interval.startTime >= OpeningSound.shortestSkip else { return nil }
        let round = { (seconds: Double) in (seconds * 100).rounded() / 100 }
        return Times(start: round(interval.startTime), end: round(min(interval.endTime, duration)), source: interval.provider)
    }

    /// An anime's numbers elsewhere, by the tables Nuvio keeps offline. Its title often has only one of them.
    static func animeIDs(malID: Int, episode: Int, tables: AniListOfflineMaps = .shared) async -> [String: String] {
        var ids = ["mal": "\(malID)"]
        guard let aniListID = await tables.aniListID(mal: malID) else { return ids }
        ids["anilist"] = "\(aniListID)"
        ids["imdb"] = await tables.imdb(aniListID: aniListID)
        if let entry = await tables.entry(aniListID: aniListID) {
            for (key, number) in [("anidb", entry.anidb), ("kitsu", entry.kitsu), ("tmdb", entry.tmdbTV), ("tvdb", entry.tvdb)] {
                ids[key] = number.map(String.init)
            }
        }
        if let place = await tables.seasonEpisode(aniListID: aniListID, episode: episode) {
            ids["tvdbSeason"] = "\(place.season)"
            ids["tvdbEpisode"] = "\(place.episode)"
        }
        return ids
    }

    /// Without what the database has already; nil when nothing is left. `others` is what those who
    /// share the other way told: no need to say it again, but it can't be corrected from here.
    func adding(to shared: SharedOpenings?, others: SharedOpenings? = nil) -> OpeningContribution? {
        var new = self
        let files = [shared, others].map {
            $0?.file(season: season, episode: episode, size: size, duration: duration, tracks: tracks, name: nameHash)
        }
        // Somebody may have put it right by now.
        new.wrong = wrong?.filter { kind in
            // Its own Apple TV may have found them, and the next one shouldn't.
            guard kind != "credits" else { return refusedCredits.map { refused in files[0]?.wrongCredits.map { $0.rule < refused.rule || !$0.isSame(as: refused) } ?? true } ?? false }
            return (kind == "opening" ? files[0]?.opening : kind == "recap" ? files[0]?.recap : files[0]?.ending) != nil
        }
        if new.wrong?.isEmpty == true { new.wrong = nil }
        for case let file? in files {
            // Other times are sent: with enough of them the database corrects itself.
            let isKnown = { (times: Times?, known: HeardOpening?) in
                if let times, let known { HeardOpening(start: times.start, end: times.end).isSame(as: known) } else { false }
            }
            if isKnown(opening, file.opening) { new.opening = nil }
            if isKnown(ending, file.ending), endingSeen != true || file.endingSeen == true { new.ending = nil }
            if isKnown(recap, file.recap) { new.recap = nil }
            if let credits, let known = file.credits, known.rule >= credits.rule, known.isSame(as: credits) { new.credits = nil }
        }
        if new.ending == nil { new.endingSeen = nil }
        // As many for each language.
        let known = [shared, others].flatMap { $0?.known() ?? [] }.filter { $0.season == season && $0.language == audioLanguage }
        if known.count >= OpeningSoundStore.maxKnown { new.learned = nil }
        let recaps = [shared, others].flatMap { $0?.recaps ?? [] }
        if recaps.contains(.init(season: season, episode: episode, language: audioLanguage)) { new.recapSound = nil }
        return new.isEmpty ? nil : new
    }

    /// GitHub takes 65,536 characters at once, and the fingerprint of a theme or a recap is up to a half of it.
    var parts: [OpeningContribution] {
        var main = self, recap = withoutFindings
        (main.themes, main.recapSound, recap.recapSound) = ([], nil, recapSound)
        let each = themes.map { theme in
            var one = withoutFindings
            one.themes = [theme]
            return one
        }
        return [main, recap].filter { !$0.isEmpty } + each
    }

    /// Only which episode and file it is about.
    private var withoutFindings: OpeningContribution {
        var one = self
        (one.opening, one.ending, one.endingSeen, one.recap, one.recapSound, one.learned, one.themes) = (nil, nil, nil, nil, nil, nil, [])
        (one.wrong, one.credits, one.refusedCredits, one.refused, one.looks, one.byHand) = (nil, nil, nil, nil, nil, nil)
        (one.without, one.withoutEpisode) = (nil, nil)
        return one
    }

    /// What waits for a third episode; the rest goes at once.
    var onlyOpening: OpeningContribution {
        var one = withoutFindings
        (one.opening, one.learned) = (opening, learned)
        return one
    }

    /// Times say nothing without a way to tell the file.
    var isEmpty: Bool {
        let isKnownFile = (size ?? 0) > 0 || nameHash != nil || tracks?.audio.isEmpty == false
        return !(isKnownFile && (opening != nil || ending != nil || recap != nil || wrong != nil || credits != nil || refused?.isEmpty == false || byHand?.isEmpty == false))
            && learned == nil && recapSound == nil && themes.isEmpty && without == nil && withoutEpisode == nil
    }

    private func creditsKey(_ credits: SharedCredits) -> String {
        "\(credits.rule)-" + credits.parts.map { "\(Int($0.start.rounded()))-\(Int($0.end.rounded()))" }.joined(separator: "+")
    }

    /// What this one takes back: credits that don't fit after all, or do.
    var takenBack: OpeningContribution? {
        guard credits != nil || refusedCredits != nil else { return nil }
        var other = self
        (other.refused, other.looks) = (nil, nil)
        (other.credits, other.refusedCredits, other.wrong) = (refusedCredits, credits, credits == nil ? nil : ["credits"])
        return other
    }

    /// The same finding isn't sent twice, but another time for the same file is.
    var key: String {
        let about = { (times: Times) in Int((times.start / 5).rounded()) }
        let what = [opening.map { "opening\(about($0))" }, ending.map { "ending\(about($0))" + (endingSeen == true ? "-seen" : "") }, learned.map { _ in "sound" },
                    recap.map { "recap\(about($0))" }, recapSound.map { _ in "recap-sound" }].compactMap { $0 }
            + (wrong ?? []).map { "wrong-" + $0 }
            + [credits.map { "credits" + creditsKey($0) }, refusedCredits.map { "refused" + creditsKey($0) }].compactMap { $0 }
            // Refused credits are there already, and can be taken back.
            + (refused ?? []).filter { refusedCredits == nil || $0.kind != "credits" }.map { "refused-\($0.kind)\(Int($0.start.rounded()))" }
            + (byHand ?? [:]).sorted { $0.key < $1.key }.map { kind, parts in "hand-\(kind)" + parts.map { "\(Int($0.start))-\(Int($0.end))" }.joined(separator: "+") }
            + [without.map { "without-" + $0.joined(separator: "+") }, withoutEpisode.map { "without-episode-" + $0.joined(separator: "+") }].compactMap { $0 }
            + themes.map(\.link.lastPathComponent).sorted()
        let text = "\(show):\(season):\(episode):\(size ?? 0):\(Int(duration)):" + what.joined(separator: ",")
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// Sends one profile's findings, and keeps those that can't be sent now.
actor OpeningShare {
    private static let all = OSAllocatedUnfairLock(initialState: [String: OpeningShare]())

    /// Each profile has a GitHub account of its own, so what waits in one never goes out from another.
    static func of(_ profileScope: String) -> OpeningShare {
        all.withLock { known in
            if let one = known[profileScope] { return one }
            let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OpeningShare", isDirectory: true).appendingPathComponent(profileScope, isDirectory: true)
            let one = OpeningShare(folder: folder) { await post($0, from: profileScope) }
            known[profileScope] = one
            return one
        }
    }

    /// The profile's login and all that waits for it. Its id can come back with somebody else.
    static func removeProfile(_ profileScope: String) {
        OpeningGitHub.signOut(profileScope)
        OpeningInbox.stop(for: profileScope)
        Task { await of(profileScope).remove() }
    }

    /// How a profile shares. It chooses when it turns sharing on, on each Apple TV.
    enum Way: Equatable, Sendable {
        case gitHub(userName: String)
        case anonymous

        /// Each kind corrects only its own: neither can take back what the other one told.
        var kind: SharedOpenings.Kind { self == .anonymous ? .anonymous : .accounts }
    }

    /// Nil when it hasn't chosen here, or GitHub ended the login: then nothing is sent, and the other
    /// way isn't taken without asking.
    static func way(of profileScope: String, site: URL? = OpeningInbox.site) -> Way? {
        if let login = OpeningGitHub.login(for: profileScope) { return .gitHub(userName: login.userName) }
        return site != nil && OpeningInbox.sender(of: profileScope) != nil ? .anonymous : nil
    }

    /// With a GitHub account it has signed in to already, or without one. The Keychain outlives a deleted
    /// app, so a login can be left from before: chosen without an account, nothing may go under its name.
    static func start(for profileScope: String, anonymously: Bool = false) {
        if anonymously {
            OpeningGitHub.signOut(profileScope)
            OpeningInbox.start(for: profileScope)
        } else {
            OpeningInbox.stop(for: profileScope)
        }
        ProfileSettings.store(for: profileScope).set(true, forKey: SettingsKey.shareOpenings)
    }

    /// Neither the window was closed on this Apple TV, nor sharing turned off on another one.
    static func isUndecided(_ settings: UserDefaults) -> Bool {
        !settings.bool(forKey: SettingsKey.askedToShareOpenings) && settings.object(forKey: SettingsKey.shareOpenings) as? Bool != false
    }

    /// Sharing is on unless it is turned off, but nothing goes out before the viewer saw the window that says so.
    /// Closing that window without choosing leaves it on, without an account.
    static func windowClosed(for profileScope: String, site: URL? = OpeningInbox.site) {
        guard site != nil else { return }
        let settings = ProfileSettings.store(for: profileScope), isUndecided = isUndecided(settings)
        settings.set(true, forKey: SettingsKey.askedToShareOpenings)
        if isUndecided { start(for: profileScope, anonymously: true) }
    }

    /// Off, and what waits is thrown away.
    static func stop(for profileScope: String) {
        OpeningGitHub.signOut(profileScope)
        OpeningInbox.stop(for: profileScope)
        ProfileSettings.store(for: profileScope).set(false, forKey: SettingsKey.shareOpenings)
        Task { await of(profileScope).forget() }
    }

    /// Something was found by its sound since the app started, so there is something to ask about.
    @MainActor static var hasFound = false

    /// Once for each profile, and only where sharing without an account is possible.
    static func shouldAsk(profile: String, settings: UserDefaults, site: URL? = OpeningInbox.site) -> Bool {
        site != nil && isAnythingLookedFor(settings) && !settings.bool(forKey: SettingsKey.askedToShareOpenings)
            && !isSharing(profile, settings: settings, site: site)
    }

    /// Once on Home after updating, if the profile hasn't been asked on update or answered yet.
    static func shouldAskOnUpdate(profile: String, settings: UserDefaults, site: URL? = OpeningInbox.site) -> Bool {
        shouldAsk(profile: profile, settings: settings, site: site)
            && !settings.bool(forKey: SettingsKey.askedToShareOpeningsOnUpdate)
    }

    /// Turned on, and the profile chose how.
    static func isSharing(_ profile: String, settings: UserDefaults, site: URL? = OpeningInbox.site) -> Bool {
        isEnabled(in: settings) && way(of: profile, site: site) != nil
    }

    /// What the database lacks by now, whoever told the rest.
    static func news(in finding: OpeningContribution, way: Way) async -> OpeningContribution? {
        let database = OpeningDatabase.shared, other: SharedOpenings.Kind = way.kind == .accounts ? .anonymous : .accounts
        let own = await database.shared(finding.show, by: way.kind)
        // An account says it even when somebody without one has: only so it counts as an account's.
        return finding.adding(to: own, others: other == .accounts ? await database.shared(finding.show, by: other) : nil)
    }

    enum Answer: Sendable {
        case accepted
        /// It never will be.
        case refused
        case notNow
    }

    static let maxWaiting = 50
    static let maxRemembered = 500

    /// Not before the viewer saw the window about it, see `windowClosed`, and not with nothing looked for.
    static func isEnabled(in settings: UserDefaults) -> Bool {
        isAnythingLookedFor(settings) && settings.bool(forKey: SettingsKey.shareOpenings)
    }

    /// Openings and endings by the sound, or a film's credits by the picture.
    private static func isAnythingLookedFor(_ settings: UserDefaults) -> Bool {
        OpeningSound.isEnabled(in: settings) || FilmCredits.isEnabled(in: settings)
    }

    private let folder: URL
    private let send: @Sendable (Data) async -> Answer
    private var isSending = false

    init(folder: URL, send: @escaping @Sendable (Data) async -> Answer) {
        self.folder = folder
        self.send = send
    }

    /// Nil when an episode told nothing new; what waits from before is tried again even then.
    func add(_ contribution: OpeningContribution?) async {
        if let contribution { keep(contribution) }
        await flush()
    }

    private func keep(_ contribution: OpeningContribution) {
        // The season's other episodes have the same themes.
        let known = Set(sent)
        var contribution = contribution
        contribution.themes.removeAll { known.contains($0.link.lastPathComponent) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // What the viewer set by hand, took back and set again is there again.
        let new = contribution.parts.filter { $0.byHand != nil || $0.without != nil || $0.withoutEpisode != nil || !known.contains($0.key) }
        guard !new.isEmpty else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for part in new { try? encoder.encode(part).write(to: folder.appendingPathComponent(part.key + ".json"), options: .atomic) }
        for old in waiting.dropLast(Self.maxWaiting) { try? FileManager.default.removeItem(at: old) }
    }

    func flush() async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        for file in waiting {
            guard let data = try? Data(contentsOf: file) else { continue }
            let answer = await send(data)
            if case .notNow = answer { return }
            try? FileManager.default.removeItem(at: file)
            let told = try? JSONDecoder().decode(OpeningContribution.self, from: data), themes = told?.themes ?? [], back = told?.takenBack?.key
            sent = (sent.filter { $0 != back } + [file.deletingPathExtension().lastPathComponent] + themes.map(\.link.lastPathComponent)).suffix(Self.maxRemembered)
        }
    }

    /// Sharing was turned off: what waits is thrown away.
    func forget() {
        for file in waiting { try? FileManager.default.removeItem(at: file) }
        try? FileManager.default.removeItem(at: heldFolder)
    }

    private func remove() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Until a third episode has it too

    /// An opening only two episodes told, by the show and season Nuvio keeps their sound under.
    struct Held: Codable, Equatable, Sendable {
        var show: String
        var season: Int
        var episode: Int
        /// `HeardEpisode.sameIn`.
        var toldBy: [Int]
        var finding: OpeningContribution
    }

    private var heldFolder: URL { folder.appendingPathComponent("held", isDirectory: true) }

    func hold(_ finding: OpeningContribution, of show: String, season: Int, episode: Int, toldBy: [Int]) {
        guard !finding.isEmpty,
              let data = try? JSONEncoder().encode(Held(show: show, season: season, episode: episode, toldBy: toldBy, finding: finding)) else { return }
        try? FileManager.default.createDirectory(at: heldFolder, withIntermediateDirectories: true)
        try? data.write(to: heldFolder.appendingPathComponent(finding.key + ".json"), options: .atomic)
        for old in files(in: heldFolder).dropLast(Self.maxWaiting) { try? FileManager.default.removeItem(at: old) }
    }

    /// `news` leaves out what the database has by now.
    func release(show: String, season: Int, proven: Set<Int>, news: @Sendable (OpeningContribution) async -> OpeningContribution?) async {
        for (file, one) in held(show: show, season: season) where proven.isSuperset(of: one.toldBy) {
            if let new = await news(one.finding) { await add(new) }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// It wasn't the opening. Nil means none of the season's was.
    func drop(show: String, season: Int, episode: Int?) {
        for (file, one) in held(show: show, season: season) where episode == nil || one.episode == episode {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func held(show: String, season: Int) -> [(URL, Held)] {
        files(in: heldFolder).compactMap { file in
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Held.self, from: $0) }.map { (file, $0) }
        }.filter { $0.1.show == show && $0.1.season == season }
    }

    /// The oldest first.
    var waiting: [URL] { files(in: folder) }

    private func files(in folder: URL) -> [URL] {
        let key = URLResourceKey.contentModificationDateKey
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key])) ?? []
        return files.filter { $0.pathExtension == "json" }
            .map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 < $1.1 }.map(\.0)
    }

    private var sentFile: URL { folder.appendingPathComponent("sent.plist") }

    private var sent: [String] {
        get { (try? Data(contentsOf: sentFile)).flatMap { try? PropertyListDecoder().decode([String].self, from: $0) } ?? [] }
        set { try? PropertyListEncoder().encode(newValue).write(to: sentFile, options: .atomic) }
    }

    private static func post(_ data: Data, from profileScope: String) async -> Answer {
        let answer: Answer
        switch way(of: profileScope) {
        case .gitHub: answer = await OpeningGitHub.shared.send(data, from: profileScope)
        case .anonymous:
            guard let site = OpeningInbox.site, let sender = OpeningInbox.sender(of: profileScope) else { return .notNow }
            answer = await OpeningInbox(site: site).send(data, from: sender)
        case nil: return .notNow
        }
        // GitHub asks for a second between two issues.
        if case .accepted = answer { try? await Task.sleep(for: .seconds(1)) }
        return answer
    }
}
