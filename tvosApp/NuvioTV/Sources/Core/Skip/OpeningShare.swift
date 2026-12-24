import CryptoKit
import Foundation
import os

/// What one viewer's Apple TV found out about one episode's file, for everybody else who will
/// watch it. Sent only when sharing is turned on, under the viewer's GitHub account and for
/// everybody to see. Nothing in it tells which add-on or link it came from, and the file's name is
/// there only as a hash.
struct OpeningContribution: Codable, Equatable, Sendable {
    struct Times: Codable, Equatable, Sendable {
        var start: Double
        var end: Double
        /// What told it: "sound", "chapters" or "plex".
        var source: String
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
    /// "opening" or "ending": the database's time for the file doesn't fit, and no other was found.
    var wrong: [String]?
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

    /// Without what the database has already; nil when nothing is left.
    func adding(to shared: SharedOpenings?) -> OpeningContribution? {
        var new = self
        let file = shared?.file(season: season, episode: episode, size: size, duration: duration, tracks: tracks, name: nameHash)
        // Somebody may have put it right by now.
        new.wrong = wrong?.filter { ($0 == "opening" ? file?.opening : file?.ending) != nil }
        if new.wrong?.isEmpty == true { new.wrong = nil }
        if let file {
            // Other times are sent: with enough of them the database corrects itself.
            let isKnown = { (times: Times?, known: HeardOpening?) in
                if let times, let known { HeardOpening(start: times.start, end: times.end).isSame(as: known) } else { false }
            }
            if isKnown(opening, file.opening) { new.opening = nil }
            if isKnown(ending, file.ending) { new.ending = nil }
        }
        // As many for each language.
        let known = shared?.openings.filter { $0.season == season && $0.language == audioLanguage } ?? []
        if known.count >= OpeningSoundStore.maxKnown { new.learned = nil }
        return new.isEmpty ? nil : new
    }

    /// GitHub takes 65,536 characters at once, and a theme's fingerprint is up to a half of it.
    var parts: [OpeningContribution] {
        var main = self
        main.themes = []
        let each = themes.map { theme in
            var one = self
            (one.opening, one.ending, one.wrong, one.learned, one.themes) = (nil, nil, nil, nil, [theme])
            return one
        }
        return (main.isEmpty ? [] : [main]) + each
    }

    /// What waits for a third episode; the rest goes at once.
    var onlyOpening: OpeningContribution {
        var one = self
        (one.ending, one.wrong, one.themes) = (nil, nil, [])
        return one
    }

    /// Times say nothing without a way to tell the file.
    var isEmpty: Bool {
        let isKnownFile = (size ?? 0) > 0 || nameHash != nil || tracks?.audio.isEmpty == false
        return !(isKnownFile && (opening != nil || ending != nil || wrong != nil)) && learned == nil && themes.isEmpty
    }

    /// The same finding isn't sent twice, but another time for the same file is.
    var key: String {
        let about = { (times: Times) in Int((times.start / 5).rounded()) }
        let what = [opening.map { "opening\(about($0))" }, ending.map { "ending\(about($0))" }, learned.map { _ in "sound" }].compactMap { $0 }
            + (wrong ?? []).map { "wrong-" + $0 }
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
        Task { await of(profileScope).remove() }
    }

    enum Answer: Sendable {
        case accepted
        /// It never will be.
        case refused
        case notNow
    }

    static let maxWaiting = 50
    static let maxRemembered = 500

    /// Off unless turned on, and with the recognizing, whose switch hides this one. Without an
    /// account nothing is sent either.
    static func isEnabled(in settings: UserDefaults) -> Bool {
        OpeningSound.isEnabled(in: settings) && settings.bool(forKey: SettingsKey.shareOpenings)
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
        let new = contribution.parts.filter { !known.contains($0.key) }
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
            let themes = (try? JSONDecoder().decode(OpeningContribution.self, from: data))?.themes ?? []
            sent = (sent + [file.deletingPathExtension().lastPathComponent] + themes.map(\.link.lastPathComponent)).suffix(Self.maxRemembered)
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

    /// `known` is what the database has by now of a show.
    func release(show: String, season: Int, proven: Set<Int>, known: @Sendable (String) async -> SharedOpenings?) async {
        for (file, one) in held(show: show, season: season) where proven.isSuperset(of: one.toldBy) {
            if let new = one.finding.adding(to: await known(one.finding.show)) { await add(new) }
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
        let answer = await OpeningGitHub.shared.send(data, from: profileScope)
        // GitHub asks for a second between two issues.
        if case .accepted = answer { try? await Task.sleep(for: .seconds(1)) }
        return answer
    }
}
