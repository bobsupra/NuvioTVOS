import CryptoKit
import Foundation

/// The episode a database file knows: an anime's by its MyAnimeList entry and the number there, so
/// it is the same one whatever numbers the add-on uses; any other show's by its IMDb id.
struct OpeningEpisode: Hashable, Sendable {
    let show: String
    let season: Int
    let episode: Int

    init(malID: Int, episode: Int) {
        (show, season, self.episode) = ("mal-\(malID)", 1, episode)
    }

    init?(imdbID: String, season: Int, episode: Int) {
        let id = imdbID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard id.hasPrefix("tt"), id.count > 2, id.dropFirst(2).allSatisfy(\.isNumber), season > 0, episode > 0 else { return nil }
        (show, self.season, self.episode) = (id, season, episode)
    }

    var malID: Int? { show.hasPrefix("mal-") ? Int(show.dropFirst(4)) : nil }
}

/// The languages of the file's own tracks in their order, one for each track. With the length they
/// tell a file whose size isn't known.
struct FileTracks: Codable, Hashable, Sendable {
    var audio: [String]
    var subtitles: [String]

    init(audio: [String], subtitles: [String]) {
        func code(_ language: String) -> String {
            let plain = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return plain.isEmpty ? "und" : plain
        }
        (self.audio, self.subtitles) = (audio.map(code), subtitles.map(code))
    }
}

/// What viewers shared about a show: `data/shared/<show>.json`, and `data/anonymous/<show>.json` for
/// those without an account. The two are never mixed, so that the second can be cleaned on its own.
struct SharedOpenings: Codable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case accounts = "shared"
        case anonymous

        var provider: String { self == .accounts ? OpeningSound.sharedProvider : OpeningSound.anonymousProvider }
        /// For what one of them set by hand.
        var providerByHand: String { self == .accounts ? SkipMarking.sharedProvider : SkipMarking.anonymousProvider }
    }

    /// Where the opening and the ending are in one file.
    struct File: Codable, Equatable, Sendable {
        var season: Int
        var episode: Int
        var size: Int64?
        var duration: Double
        var tracks: FileTracks?
        /// What it is called at different places, as `nameHash`.
        var names: [String]?
        var opening: HeardOpening?
        var ending: HeardOpening?
        /// The ending is the file's chapter, and somebody's Nuvio looked whether the credits begin before it.
        var endingSeen: Bool?
        var recap: HeardOpening?
        /// Times the viewer said don't fit, whoever told them. Only in what is kept here; nil is not known.
        var wrongOpenings: [HeardOpening]?
        var wrongEndings: [HeardOpening]?
        /// A film's closing credits, or those somebody said don't fit: the same rule would find them again.
        var credits: SharedCredits?
        var wrongCredits: SharedCredits?
        /// Which of these a viewer set by hand ("opening", "recap", "ending", "credits"), and how many set the same. An ending
        /// with a scene in it is where the credits are.
        var byHand: [String: Int]?

        /// What was set by hand, as the player skips it: it goes before whatever Nuvio finds itself.
        func marks(isFilm: Bool, by kind: Kind) -> [SkipInterval] {
            var marks: [SkipInterval] = []
            if byHand?["opening"] != nil, let opening {
                marks.append(SkipInterval(startTime: opening.start, endTime: opening.end, type: "intro", provider: kind.providerByHand))
            }
            if byHand?["recap"] != nil, let recap {
                marks.append(SkipInterval(startTime: recap.start, endTime: recap.end, type: "recap", provider: kind.providerByHand))
            }
            if byHand?["ending"] != nil || byHand?["credits"] != nil {
                let parts = credits?.parts ?? ending.map { [$0] } ?? []
                marks += SkipMarking.endings(parts, isFilm: isFilm, by: kind.providerByHand)
            }
            return marks.filter { $0.startTime >= 0 && $0.startTime < $0.endTime && $0.endTime <= duration + 1 }
        }
    }

    /// A file's whole name as a hash: enough to tell the same name again, but it can't be read from it.
    /// Nil for names like "video.mkv", which many files have.
    static func nameHash(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping,
              (name as NSString).deletingPathExtension.count >= 10 else { return nil }
        return SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// An opening's fingerprint learned from an episode.
    struct Learned: Codable, Equatable, Sendable {
        var season: Int
        var sound: HeardEpisode
        /// Of the audio it was heard in: a dub can have a song of its own. Nil in the older ones.
        var language: String?
    }

    /// An episode whose recap somebody sent the sound of: a file of its own (`OpeningDatabase.recaps`).
    struct Recap: Codable, Equatable, Sendable {
        var season: Int
        var episode: Int
        var language: String?
    }

    static let format = 1

    var format = SharedOpenings.format
    var files: [File] = []
    /// As ShazamKit made them, which Nuvio used first.
    var openings: [Learned] = []
    /// Themeprint's own, and ShazamKit's written over for it: the newer files have them beside the originals.
    var prints: [Learned]?
    var recaps: [Recap]?
    /// How many viewers say that a season ("2") or an episode ("2:7") has no opening. Only where none is known.
    var without: [String: Int]?

    /// The openings this program reads.
    func known(to program: SoundProgram = .current) -> [Learned] { program == .themeprint ? prints ?? openings : openings }

    /// One may be mistaken.
    static let enoughToBelieve = 2

    /// Whether to stop asking for an opening there, by what both ways of sharing brought. The voices for the season and for
    /// the episode aren't added up: one viewer can say both.
    static func isWithoutOpening(season: Int, episode: Int, in shared: [SharedOpenings]) -> Bool {
        let voices = { (place: String) in shared.reduce(0) { $0 + ($1.without?[place] ?? 0) } }
        let withOpening = shared.flatMap(\.files).filter { $0.season == season && $0.opening != nil }
        if withOpening.isEmpty, !shared.contains(where: { $0.known().contains { $0.season == season } }), voices("\(season)") >= enoughToBelieve { return true }
        return !withOpening.contains { $0.episode == episode } && voices("\(season):\(episode)") >= enoughToBelieve
    }

    /// The same size and length is the same file, unless its sounds differ: some add-ons only say
    /// about how big a file is, so the same name and length will do as well. Without the size, the
    /// very same length and tracks are.
    func file(season: Int, episode: Int, size: Int64?, duration: Double, tracks: FileTracks?, name: String? = nil) -> File? {
        guard duration > 0 else { return nil }
        let size = size ?? 0, ofEpisode = files.filter { $0.season == season && $0.episode == episode }
        // Subtitles can be added to the list a moment later than the sounds.
        let hasOtherSounds = { (file: File) in
            if let mine = tracks?.audio, let its = file.tracks?.audio { mine != its } else { false }
        }
        let same = ofEpisode.first { file in
            let difference = abs(file.duration - duration)
            if size > 0, let other = file.size { return other == size && difference < 1 && !hasOtherSounds(file) }
            guard let tracks, !tracks.audio.isEmpty else { return false }
            return file.tracks == tracks && difference < 0.05
        }
        guard same == nil, let name else { return same }
        return ofEpisode.first { $0.names?.contains(name) == true && abs($0.duration - duration) < 1 && !hasOtherSounds($0) }
    }

    /// Told by nobody but the viewer, who took it back.
    mutating func forgetOpening(like times: HeardOpening, season: Int, episode: Int) {
        for index in files.indices where files[index].season == season && files[index].episode == episode {
            if files[index].opening.map(times.isSame) == true { files[index].opening = nil }
        }
    }

    /// Adds a file's times, or puts them in place of its older ones.
    mutating func keep(_ new: File, atMost most: Int) {
        var new = new
        if let old = file(
            season: new.season, episode: new.episode, size: new.size, duration: new.duration, tracks: new.tracks, name: new.names?.first
        ) {
            let isWrong = { (times: HeardOpening?, wrong: [HeardOpening]?) in
                times.map { one in wrong?.contains { $0.isSame(as: one) } == true } == true
            }
            new.wrongOpenings = new.wrongOpenings ?? old.wrongOpenings
            new.wrongEndings = new.wrongEndings ?? old.wrongEndings
            new.opening = new.opening ?? (isWrong(old.opening, new.wrongOpenings) ? nil : old.opening)
            new.ending = new.ending ?? (isWrong(old.ending, new.wrongEndings) ? nil : old.ending)
            new.names = new.names ?? old.names
            files.removeAll { $0 == old }
        }
        files = (files + [new]).suffix(most)
    }

    /// Openings to compare the season with. Only whole ones: these know where they are.
    func sounds(season: Int) -> [HeardEpisode] {
        known().filter { one in
            one.season == season && one.sound.opening.map { $0.end - $0.start <= PlaybackChapters.maxOpeningSeconds } == true
        }.map(\.sound)
    }
}

/// Ready-made fingerprints and times, one small file for each show: what an episode needs is
/// here before its opening plays, and AnimeThemes is asked only for what is missing.
actor OpeningDatabase {
    static let shared = OpeningDatabase(site: site)

    /// The database's repository at GitHub, which also takes what viewers share (`OpeningGitHub`).
    static let repository = "david325345/nuvio-openings"

    /// Where the files are. Without it nothing is asked.
    static var site: URL? { address("nuvio.openings.site", published: "https://raw.githubusercontent.com/\(repository)/main") }

    static let maxAge: TimeInterval = 24 * 3600
    /// An answer without what the episode needs: somebody may have shared it since.
    static let maxAgeOfNothing: TimeInterval = 60
    static let maxBytes = 8 * 1024 * 1024

    private let site: URL?
    private let folder: URL
    private let fetch: @Sendable (URL) async throws -> Data?
    private var asking: [String: Task<SharedOpenings?, Never>] = [:]

    /// A site's name → an entry's number there → its MyAnimeList number.
    typealias Numbers = [String: [String: Int]]
    private var numbersKnown: (numbers: Numbers?, until: Date)?
    private var askingNumbers: Task<Numbers?, Never>?

    /// `fetch` answers nil when there is no such file.
    init(
        site: URL?,
        folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpeningDatabase", isDirectory: true),
        fetch: @escaping @Sendable (URL) async throws -> Data? = OpeningDatabase.download
    ) {
        self.site = site
        self.folder = folder
        self.fetch = fetch
    }

    /// For trying it out, an app started from a Mac can be told another place: `-nuvio.openings.site '"http://…"'`.
    static func address(_ key: String, published: String?) -> URL? {
        let told = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key] as? String
        return (told ?? published).flatMap(URL.init)
    }

    /// An anime's openings and endings with their fingerprints; nil when the database doesn't have it.
    func anime(malID: Int) async -> Data? {
        guard let site else { return nil }
        return try? await fetch(site.appendingPathComponent("data/mal/\(malID).json"))
    }

    /// The MyAnimeList episode of `anilist:ENTRY:EPISODE`, `kitsu:…` or `anidb:…` by the numbers
    /// AnimeThemes itself has for its anime. Nil for any other id and for an entry that isn't listed.
    func malEpisode(of id: String) async -> MALEpisodeRatings.Target? {
        let parts = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, Self.numberedSites.contains(parts[0]), let episode = Int(parts[2]), episode > 0,
              let malID = await numbers()?[parts[0]]?[parts[1]] else { return nil }
        return MALEpisodeRatings.Target(malID: malID, episode: episode)
    }

    static let numberedSites: Set<String> = ["anilist", "kitsu", "anidb"]
    static let maxAgeOfNumbers: TimeInterval = 7 * 24 * 3600

    /// The database's list of them, small and kept for a week; an older one does when it can't be asked.
    private func numbers() async -> Numbers? {
        if let known = numbersKnown, known.until > Date() { return known.numbers }
        guard let site else { return nil }
        if let asked = askingNumbers { return await asked.value }
        let file = folder.appendingPathExtension("ids.json")
        let task = Task { [fetch] () -> Numbers? in
            let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Numbers.self, from: $0) }
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if let kept, (0..<Self.maxAgeOfNumbers).contains(Date().timeIntervalSince(written)) { return kept }
            guard let data = try? await fetch(site.appendingPathComponent("data/ids.json")),
                  let found = try? JSONDecoder().decode(Numbers.self, from: data) else { return kept }
            try? data.write(to: file, options: .atomic)
            return found
        }
        askingNumbers = task
        let found = await task.value
        askingNumbers = nil
        numbersKnown = (found, Date().addingTimeInterval(found == nil ? Self.maxAgeOfNothing : Self.maxAge))
        return found
    }

    /// What viewers shared about a show, kept for a day. An answer that isn't `enough` is kept only
    /// for a moment, so the next time an episode is played the database is asked again.
    func shared(
        _ show: String, by kind: SharedOpenings.Kind = .accounts, enough: @Sendable (SharedOpenings) -> Bool = { _ in true }
    ) async -> SharedOpenings? {
        guard let site else { return nil }
        let name = kind == .accounts ? show : "\(show).\(kind.rawValue)"
        let file = folder.appendingPathComponent("\(name).json")
        let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SharedOpenings.self, from: $0) }
        let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if let kept, (0..<(enough(kept) ? Self.maxAge : Self.maxAgeOfNothing)).contains(Date().timeIntervalSince(written)) { return kept }
        // The times and the season's openings are looked up at the same moment.
        if let asked = asking[name] { return await asked.value }
        let task = Task { [fetch, folder] () -> SharedOpenings? in
            do {
                var found = SharedOpenings()
                if let data = try await fetch(site.appendingPathComponent("data/\(kind.rawValue)/\(show).json")) {
                    found = try JSONDecoder().decode(SharedOpenings.self, from: data)
                }
                // Nothing shared is an answer too.
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? JSONEncoder().encode(found).write(to: file, options: .atomic)
                OpeningSoundStore.prune(folder)
                return found
            } catch {
                return kept
            }
        }
        asking[name] = task
        defer { asking[name] = nil }
        return await task.value
    }

    /// What both ways of sharing know about a show, for what viewers set by hand and said about a season. While neither
    /// has the season's opening, their answers are as young as those for its sounds, which are looked up at the same moment.
    func both(_ show: String, season: Int?) async -> [(kind: SharedOpenings.Kind, shared: SharedOpenings)] {
        var all: [(kind: SharedOpenings.Kind, shared: SharedOpenings)] = [], isKnown = season == nil
        for kind in SharedOpenings.Kind.allCases {
            let isEnough = isKnown
            guard let one = await shared(show, by: kind, enough: { one in isEnough || season.map { !one.sounds(season: $0).isEmpty } ?? true }) else { continue }
            if let season, !one.sounds(season: season).isEmpty { isKnown = true }
            all.append((kind, one))
        }
        return all
    }

    /// A season's openings learned by viewers. Those without an account are asked only when the others have none.
    func sounds(_ show: String, season: Int) async -> [HeardEpisode] {
        for kind in SharedOpenings.Kind.allCases {
            if let found = await shared(show, by: kind, enough: { !$0.sounds(season: season).isEmpty })?.sounds(season: season), !found.isEmpty { return found }
        }
        return []
    }

    /// The same of its other seasons, for a season that has none.
    func sounds(_ show: String, otherSeasons seasons: [Int]) async -> [HeardEpisode] {
        for kind in SharedOpenings.Kind.allCases {
            guard let shared = await shared(show, by: kind) else { continue }
            let found = OpeningSoundStore.ofOtherSeasons(seasons, openings: shared.sounds)
            if !found.isEmpty { return found }
        }
        return []
    }

    private struct RecapSounds: Decodable {
        struct Sound: Decodable { let sound: HeardEpisode }
        let sounds: [Sound]
        /// The same as in `SharedOpenings`.
        let prints: [Sound]?
    }

    /// How the recap of this very episode sounds in the releases viewers played, in any language: another dub simply doesn't match.
    func recaps(_ show: String, season: Int, episode: Int) async -> [HeardEpisode] {
        guard let site else { return [] }
        var found: [HeardEpisode] = []
        for kind in SharedOpenings.Kind.allCases {
            guard await shared(show, by: kind)?.recaps?.contains(where: { $0.season == season && $0.episode == episode }) == true,
                  let data = try? await fetch(site.appendingPathComponent("data/recaps/\(kind.rawValue)/\(show)-\(season)-\(episode).json")),
                  let recaps = try? JSONDecoder().decode(RecapSounds.self, from: data) else { continue }
            found += (SoundProgram.current == .themeprint ? recaps.prints ?? recaps.sounds : recaps.sounds).map(\.sound)
        }
        return found
    }

    // MARK: Found here

    static let maxOwnFiles = 500

    /// Where the opening and the ending are in the files of a title played here, so that they are
    /// marked from the start the next time. Never sent from here: sharing them is another matter.
    func own(_ title: String) -> SharedOpenings {
        (try? Data(contentsOf: ownFile(title))).flatMap { try? JSONDecoder().decode(SharedOpenings.self, from: $0) } ?? SharedOpenings()
    }

    func keep(_ file: SharedOpenings.File, of title: String) {
        var kept = own(title)
        kept.keep(file, atMost: Self.maxOwnFiles)
        save(kept, of: title)
    }

    /// The viewer took back the times this one was learned from.
    func forgetOpening(like times: HeardOpening, season: Int, episode: Int, of title: String) {
        var kept = own(title)
        kept.forgetOpening(like: times, season: season, episode: episode)
        save(kept, of: title)
    }

    private func save(_ kept: SharedOpenings, of title: String) {
        try? FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(kept).write(to: ownFile(title), options: .atomic)
        OpeningSoundStore.prune(ownFolder)
    }

    private var ownFolder: URL { folder.appendingPathExtension("own") }

    private func ownFile(_ title: String) -> URL {
        let digest = SHA256.hash(data: Data(title.utf8))
        return ownFolder.appendingPathComponent(digest.prefix(12).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = ["User-Agent": "NuvioTV/1.0"]
        return URLSession(configuration: configuration)
    }()

    @Sendable static func download(_ url: URL) async throws -> Data? {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode), data.count <= maxBytes else { throw URLError(.badServerResponse) }
        return data
    }
}
