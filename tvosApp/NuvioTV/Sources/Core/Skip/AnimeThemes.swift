import AVFAudio
import Foundation
import ShazamKit

/// An opening or an ending as AnimeThemes.moe lists it.
struct AnimeTheme: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case opening = "OP", ending = "ED" }

    let kind: Kind
    /// Where its sound is.
    let link: URL
    /// "1-", "1-13", "1-3, 5-6"; empty when it isn't tied to any.
    var episodes: [String]

    func plays(in episode: Int) -> Bool {
        guard !episodes.isEmpty else { return true }
        return episodes.contains { Self.range($0, holds: episode) }
    }

    /// Distance in episodes from `episode` to the closest range this theme covers (0 when it plays there).
    func distance(to episode: Int) -> Int {
        guard !episodes.isEmpty else { return 0 }
        return episodes.map { Self.distance(in: $0, to: episode) }.min() ?? .max
    }

    private static func range(_ text: String, holds episode: Int) -> Bool {
        distance(in: text, to: episode) == 0
    }

    private static func distance(in text: String, to episode: Int) -> Int {
        text.split(separator: ",").map { part -> Int in
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard ends.count <= 2, let first = Int(ends[0]) else { return .max }
            guard ends.count == 2 else { return abs(episode - first) }
            let last = Int(ends[1]) ?? .max
            if episode < first { return first - episode }
            if episode > last { return episode - last }
            return 0
        }.min() ?? .max
    }
}

/// Knows the openings and endings of the anime being played by their sound: ready-made from Nuvio's
/// database, and what isn't there yet taken from AnimeThemes.moe. From there only the ones the
/// episode needs are downloaded, once, and nothing but their signatures is kept. That recognizes
/// them in the first episode already.
actor AnimeThemes {
    static let shared = AnimeThemes()

    static let endpoint = URL(string: "https://rs.animethemes.moe/graphql")!
    /// A season's second opening is listed a few days after it first plays.
    static let maxAge: TimeInterval = 7 * 24 * 3600
    static let retryAfter: TimeInterval = 12 * 3600
    static let maxSoundBytes = 12 * 1024 * 1024
    static let shortest: Double = 15
    /// Nearest same-anime themes from other episode ranges tried as a fallback when addons misnumber episodes.
    static let maxFallbackThemes = 4

    struct Sound: Codable, Equatable, Sendable {
        let seconds: Double
        let signature: Data
    }

    /// One anime on disk.
    struct Saved: Codable, Equatable, Sendable {
        var asked: Date
        var themes: [AnimeTheme]
        /// By the theme's link.
        var sounds: [String: Sound] = [:]
        /// The links of those made here, which the database doesn't have.
        var madeHere: Set<String>?

        func isOutdated(for episode: Int, now: Date) -> Bool {
            let age = now.timeIntervalSince(asked)
            // The clock went back: ask again.
            if age < 0 || age > AnimeThemes.maxAge { return true }
            return age > AnimeThemes.retryAfter && !themes.contains { $0.plays(in: episode) }
        }
    }

    private let folder: URL
    private let database: OpeningDatabase
    private let fetch: @Sendable (URLRequest) async throws -> Data

    init(
        folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AnimeThemes", isDirectory: true),
        database: OpeningDatabase = .shared,
        fetch: @escaping @Sendable (URLRequest) async throws -> Data = AnimeThemes.download
    ) {
        self.folder = folder
        self.database = database
        self.fetch = fetch
    }

    /// What an episode's sound is compared with: each theme is an "episode" that is all opening.
    func references(malID: Int, episode: Int, kind: AnimeTheme.Kind) async -> [HeardEpisode] {
        var saved = load(malID)
        if saved?.isOutdated(for: episode, now: Date()) ?? true, let new = await newList(malID, episode: episode) {
            saved = Saved(
                asked: Date(), themes: new.themes, sounds: (saved?.sounds ?? [:]).merging(new.sounds) { _, ready in ready },
                madeHere: saved?.madeHere?.subtracting(new.sounds.keys)
            )
            save(saved, malID)
        }
        guard var saved, !Task.isCancelled else { return [] }
        let wantedThemes = Self.wanted(saved.themes, episode: episode, kind: kind)
        var primarySounds: [Sound] = []
        var usedLinks: Set<String> = []
        for theme in wantedThemes {
            let link = theme.link.absoluteString
            if saved.sounds[link] == nil, let sound = try? await sound(of: theme) {
                // The other half of the episode may have saved a sound of its own meanwhile.
                let now = load(malID)
                saved.sounds.merge(now?.sounds ?? [:]) { mine, _ in mine }
                saved.sounds[link] = sound
                saved.madeHere = (saved.madeHere ?? []).union(now?.madeHere ?? []).union([link])
                save(saved, malID)
            }
            guard !Task.isCancelled else { return [] }
            if let sound = saved.sounds[link], usedLinks.insert(link).inserted { primarySounds.append(sound) }
        }
        if kind == .ending {
            // The first and the last episode often end with the opening: it helps if it is here already.
            for theme in saved.themes where theme.kind == .opening {
                let link = theme.link.absoluteString
                if let sound = saved.sounds[link], usedLinks.insert(link).inserted { primarySounds.append(sound) }
            }
        }
        // Already-cached themes from other episode ranges of the same anime handle cour-split or
        // off-by-N addon numbering without downloading anything extra.
        var fallbackSounds: [Sound] = []
        for theme in Self.fallbacks(saved.themes, episode: episode, kind: kind, excluding: wantedThemes) {
            let link = theme.link.absoluteString
            if let sound = saved.sounds[link], usedLinks.insert(link).inserted { fallbackSounds.append(sound) }
        }
        return primarySounds.map { sound in
            HeardEpisode(
                episode: 0,
                pieces: [.init(start: 0, duration: sound.seconds, signature: sound.signature)],
                opening: HeardOpening(start: 0, end: sound.seconds)
            )
        } + fallbackSounds.map { sound in
            HeardEpisode(
                episode: 0,
                pieces: [.init(start: 0, duration: sound.seconds, signature: sound.signature)],
                opening: HeardOpening(start: 0, end: sound.seconds),
                isOtherEpisodeTheme: true
            )
        }
    }

    /// What was made here for the episode, for the others who will watch it.
    func madeHere(malID: Int, episode: Int) -> [(theme: AnimeTheme, sound: Sound)] {
        guard let saved = load(malID), let made = saved.madeHere else { return [] }
        return saved.themes.compactMap { theme in
            guard theme.plays(in: episode), made.contains(theme.link.absoluteString),
                  let sound = saved.sounds[theme.link.absoluteString] else { return nil }
            return (theme, sound)
        }
    }

    func knowsOpening(malID: Int, episode: Int) -> Bool {
        load(malID)?.themes.contains { $0.kind == .opening && $0.plays(in: episode) } ?? false
    }

    /// The database's file when it has something for the episode, else AnimeThemes' own list: a new
    /// season's openings are there first.
    private func newList(_ malID: Int, episode: Int) async -> (themes: [AnimeTheme], sounds: [String: Sound])? {
        let ready = await database.anime(malID: malID).flatMap { try? Self.ready(from: $0) }
        if let ready, ready.themes.contains(where: { $0.plays(in: episode) }) { return ready }
        if let themes = try? await list(malID) { return (themes, ready?.sounds ?? [:]) }
        return ready
    }

    static func wanted(_ themes: [AnimeTheme], episode: Int, kind: AnimeTheme.Kind) -> [AnimeTheme] {
        // An opening listed from the second episode on often plays somewhere in the first one too.
        themes.filter { $0.kind == kind && ($0.plays(in: episode) || (episode == 1 && $0.plays(in: 2))) }
    }

    /// Nearest same-kind themes from other episode ranges of the same anime, capped to keep the
    /// ShazamKit catalog small on long-running series.
    static func fallbacks(
        _ themes: [AnimeTheme], episode: Int, kind: AnimeTheme.Kind, excluding wanted: [AnimeTheme]
    ) -> [AnimeTheme] {
        let excluded = Set(wanted.map(\.link.absoluteString))
        return themes.enumerated()
            .filter { $0.element.kind == kind && !excluded.contains($0.element.link.absoluteString) }
            .sorted { a, b in
                let distA = a.element.distance(to: episode), distB = b.element.distance(to: episode)
                return distA != distB ? distA < distB : a.offset < b.offset
            }
            .prefix(maxFallbackThemes)
            .map(\.element)
    }

    // MARK: AnimeThemes

    private struct Reply: Decodable {
        struct Body: Decodable { let filterAnimeByExternalSite: [Anime]? }
        struct Anime: Decodable { let themes: [Theme] }
        struct Theme: Decodable { let type: String; let group: Group?; let entries: [Entry] }
        struct Group: Decodable { let name: String? }
        struct Entry: Decodable { let episodes: String?; let videos: Videos }
        struct Videos: Decodable { let nodes: [Video] }
        struct Video: Decodable { let audio: Audio? }
        struct Audio: Decodable { let id: Int?; let link: String }
        let data: Body?
    }

    /// One anime in the database: AnimeThemes' own answer, with the fingerprints by the sounds' numbers.
    private struct Ready: Decodable {
        struct Sound: Decodable { let seconds: Double; let signature: Data }
        let format: Int
        let anime: Reply.Anime
        let sounds: [String: Sound]
    }

    private static func lengths(_ kind: AnimeTheme.Kind) -> ClosedRange<Double> {
        shortest...(kind == .opening ? PlaybackChapters.maxOpeningSeconds : OpeningSound.longestEndingOfFilm)
    }

    static func ready(from data: Data) throws -> (themes: [AnimeTheme], sounds: [String: Sound]) {
        let file = try JSONDecoder().decode(Ready.self, from: data)
        guard file.format == 2 else { throw URLError(.cannotParseResponse) }
        let known = Set(file.sounds.keys.compactMap(Int.init))
        var sounds: [String: Sound] = [:]
        for audio in file.anime.themes.flatMap(\.entries).flatMap(\.videos.nodes).compactMap(\.audio) {
            guard let id = audio.id, let sound = file.sounds["\(id)"] else { continue }
            sounds[audio.link] = Sound(seconds: sound.seconds, signature: sound.signature)
        }
        // A song that lasts too long for a skip isn't asked for at AnimeThemes either.
        let themes = themes(of: [file.anime], ready: known).filter { theme in
            sounds[theme.link.absoluteString].map { lengths(theme.kind).contains($0.seconds) } ?? true
        }
        let used = Set(themes.map(\.link.absoluteString))
        return (themes, sounds.filter { used.contains($0.key) })
    }

    static func themes(from data: Data) throws -> [AnimeTheme] {
        guard let anime = try JSONDecoder().decode(Reply.self, from: data).data?.filterAnimeByExternalSite else {
            throw URLError(.cannotParseResponse)
        }
        return themes(of: anime)
    }

    /// `ready` are the sounds there is a fingerprint of: any of an entry's sounds will do.
    private static func themes(of anime: [Reply.Anime], ready: Set<Int> = []) -> [AnimeTheme] {
        var themes: [AnimeTheme] = []
        // A group is a dub's or a cinema's version, with a sound of its own.
        for theme in anime.flatMap(\.themes) where theme.group == nil {
            guard let kind = AnimeTheme.Kind(rawValue: theme.type) else { continue }
            for entry in theme.entries {
                let audios = entry.videos.nodes.compactMap(\.audio)
                let audio = audios.first { $0.id.map(ready.contains) ?? false } ?? audios.first
                guard let link = audio.flatMap({ URL(string: $0.link) }),
                      link.scheme == "https", link.host?.hasSuffix(".animethemes.moe") == true else { continue }
                let episodes = entry.episodes.flatMap { $0.isEmpty ? nil : $0 }
                if let index = themes.firstIndex(where: { $0.link == link && $0.kind == kind }) {
                    // The same sound under another picture; no range at all covers every episode.
                    if let episodes, !themes[index].episodes.isEmpty {
                        themes[index].episodes.append(episodes)
                    } else {
                        themes[index].episodes = []
                    }
                } else {
                    themes.append(AnimeTheme(kind: kind, link: link, episodes: episodes.map { [$0] } ?? []))
                }
            }
        }
        return themes
    }

    private func list(_ malID: Int) async throws -> [AnimeTheme] {
        let query = """
        query($id:[Int!]){filterAnimeByExternalSite(site:MAL,id:$id){themes{type group{name} \
        entries{episodes videos{nodes{audio{link}}}}}}}
        """
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": ["id": [malID]]])
        return try Self.themes(from: try await fetch(request))
    }

    private func sound(of theme: AnimeTheme) async throws -> Sound {
        let data = try await fetch(URLRequest(url: theme.link))
        try Task.checkCancellation()
        guard data.count <= Self.maxSoundBytes else { throw URLError(.dataLengthExceedsMaximum) }
        // The extension says what is inside.
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(theme.link.pathExtension)
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        let sound = try Self.sound(in: file)
        guard Self.lengths(theme.kind).contains(sound.seconds) else { throw URLError(.cannotDecodeContentData) }
        return sound
    }

    /// The signature of a whole file, mixed down to one channel as an episode's sound is.
    static func sound(in file: URL) throws -> Sound {
        let input = try AVAudioFile(forReading: file)
        let format = input.processingFormat
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1),
              let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)),
              let mixed = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: part.frameCapacity),
              let output = mixed.floatChannelData?[0] else { throw URLError(.cannotDecodeContentData) }
        let generator = SHSignatureGenerator()
        let channels = Int(format.channelCount)
        var frames = 0
        // Reading past the end throws, and so does a file cut short: what came before still counts.
        while (try? input.read(into: part)) != nil, part.frameLength > 0, let samples = part.floatChannelData {
            for index in 0..<Int(part.frameLength) {
                var sum: Float = 0
                for channel in 0..<channels { sum += samples[channel][index] }
                output[index] = sum / Float(channels)
            }
            mixed.frameLength = part.frameLength
            try generator.append(mixed, at: nil)
            frames += Int(part.frameLength)
        }
        guard frames > 0 else { throw URLError(.cannotDecodeContentData) }
        return Sound(seconds: Double(frames) / format.sampleRate, signature: generator.signature().dataRepresentation)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.httpAdditionalHeaders = ["User-Agent": "NuvioTV/1.0"]
        return URLSession(configuration: configuration)
    }()

    @Sendable static func download(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: Disk

    private func file(_ malID: Int) -> URL { folder.appendingPathComponent("\(malID).plist") }

    private func load(_ malID: Int) -> Saved? {
        guard let data = try? Data(contentsOf: file(malID)) else { return nil }
        return try? PropertyListDecoder().decode(Saved.self, from: data)
    }

    private func save(_ saved: Saved?, _ malID: Int) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let saved, let data = try? encoder.encode(saved) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(malID), options: .atomic)
        OpeningSoundStore.prune(folder)
    }
}
