import Foundation

enum IntroDBConfig {
    static var apiURL: String {
        value("INTRODB_API_URL", fallback: "https://api.introdb.app")
    }

    private static func value(_ key: String, fallback: String) -> String {
        if let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
           let resolved = resolvedValue(value) {
            return resolved
        }
        if let value = ProcessInfo.processInfo.environment[key],
           let resolved = resolvedValue(value) {
            return resolved
        }
        return fallback
    }

    private static func resolvedValue(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !(trimmed.hasPrefix("$(") && trimmed.hasSuffix(")")) else { return nil }
        return trimmed
    }
}

struct SkipInterval: Identifiable, Equatable, Codable {
    /// Credits with a scene after them (Plex marks these): skippable, but not
    /// the ending.
    static let creditsBeforeSceneType = "credits-before-scene"
    static let previewType = "preview"

    var id: String { "\(provider):\(type):\(startTime):\(endTime)" }
    let startTime: Double
    let endTime: Double
    let type: String
    let provider: String

    /// Outro / credits / ending — paired with the Next Episode card.
    var isEnding: Bool {
        switch type.lowercased() {
        case "outro", "ed", "credits", "ending", "mixed-ed":
            return true
        default:
            return false
        }
    }

    /// Movie credits
    var isMovieCredits: Bool {
        type.lowercased() == "movie-credits"
    }

    /// Post-credits scene
    var isPostCredits: Bool {
        type.lowercased() == "post-credits"
    }

    /// Opening / intro / OP
    var isIntro: Bool {
        switch type.lowercased() {
        case "intro", "op", "opening", "mixed-op":
            return true
        default:
            return false
        }
    }

    /// Recap sequence
    var isRecap: Bool {
        switch type.lowercased() {
        case "recap":
            return true
        default:
            return false
        }
    }

    /// A look at the next episode.
    var isPreview: Bool { type == Self.previewType }

    /// "opening", "ending", "recap", "preview" or "credits", whatever its source calls it.
    var kindName: String {
        if isIntro { return "opening" }
        if isMovieCredits { return "credits" }
        return isRecap ? "recap" : isPreview ? "preview" : "ending"
    }

    /// Whether nothing but a last moment comes after it.
    func reachesEnd(of duration: Double) -> Bool {
        duration > 0 && duration - endTime <= Self.lastMoment
    }

    /// Less than this after the credits is no scene.
    private static let lastMoment: Double = 5

    func label(targetsPostCredits: Bool = false) -> String {
        switch type.lowercased() {
        case "intro", "op", "opening", "mixed-op":
            return L10n.string("skip_intro", fallback: "Skip Intro")
        case "recap":
            return L10n.string("skip_recap", fallback: "Skip Recap")
        case Self.previewType:
            return L10n.string("skip_preview", fallback: "Skip Preview")
        case "credits-before-scene":
            return L10n.string("skip_movie_credits", fallback: "Skip Credits")
        case "movie-credits":
            return targetsPostCredits
                ? L10n.string("skip_to_post_credits", fallback: "Skip to Post-Credits")
                : L10n.string("skip_movie_credits", fallback: "Skip Credits")
        case "outro", "ed", "credits", "ending", "mixed-ed":
            return targetsPostCredits
                ? L10n.string("skip_to_post_credits", fallback: "Skip to Post-Credits")
                : L10n.string("skip_ending", fallback: "Skip Ending")
        default:
            return L10n.string("skip", fallback: "Skip")
        }
    }

    var label: String {
        label(targetsPostCredits: false)
    }

    /// Short human-readable source name for the optional Show Skip Source diagnostic toggle.
    var sourceLabel: String? {
        switch provider {
        case OpeningSound.provider, OpeningSound.keptProvider, OpeningSound.unsureProvider:
            return "Sound"
        case OpeningSound.sharedProvider, OpeningSound.anonymousProvider:
            return "Shared"
        case FilmCredits.provider:
            return "Picture"
        case SkipMarking.provider:
            return "You"
        case SkipMarking.sharedProvider, SkipMarking.anonymousProvider:
            return "By Hand"
        case "chapters":
            return "Chapters"
        case PlexSkipMarkers.provider:
            return "Plex"
        case "introdb":
            return "IntroDB"
        case "introdb-season":
            return "IntroDB (Est.)"
        case "animeskip":
            return "AnimeSkip"
        default:
            return nil
        }
    }

    /// What to go on with after the credits: a scene, or the preview of the next episode.
    func followingPostCreditsScene(intervals: [SkipInterval], duration: Double) -> SkipInterval? {
        guard isMovieCredits || isEnding else { return nil }
        // Explicit post-credits scene from IntroDb
        let explicit = intervals.filter {
            $0.isPostCredits && $0.startTime.isFinite && $0.endTime.isFinite &&
                $0.startTime >= endTime && $0.endTime > $0.startTime &&
                (duration <= 0 || $0.startTime < duration)
        }.min { $0.startTime < $1.startTime }
        if let explicit { return explicit }
        // Only the preview comes after them: that is no scene.
        if let preview = intervals.first(where: {
            $0.isPreview && abs($0.startTime - endTime) <= Self.lastMoment && $0.reachesEnd(of: duration)
        }) { return preview }
        // Heuristic: significant content after credits/outro suggests a post-credits scene (> 5 seconds).
        if duration > 0 {
            let gap = duration - endTime
            if gap > Self.lastMoment {
                return SkipInterval(
                    startTime: endTime,
                    endTime: duration,
                    type: "post-credits",
                    provider: "heuristic"
                )
            }
        }
        return nil
    }
}

private struct IntroDBSegmentsResponse: Decodable {
    let intro: IntroDBSegment?
    let recap: IntroDBSegment?
    let outro: IntroDBSegment?
    let postCredits: IntroDBSegment?

    enum CodingKeys: String, CodingKey {
        case intro
        case recap
        case outro
        case postCredits = "post_credits"
    }
}

private struct IntroDBSegment: Decodable {
    let startSec: FlexibleSeconds?
    let endSec: FlexibleSeconds?
    let startMs: Double?
    let endMs: Double?

    enum CodingKeys: String, CodingKey {
        case startSec = "start_sec"
        case endSec = "end_sec"
        case startMs = "start_ms"
        case endMs = "end_ms"
    }
}

private struct FlexibleSeconds: Decodable {
    let value: Double

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let double = try? container.decode(Double.self) {
            value = double
            return
        }
        let string = try container.decode(String.self)
        if let double = Double(string) {
            value = double
            return
        }
        let parts = string.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 2:
            value = parts[0] * 60 + parts[1]
        case 3:
            value = parts[0] * 3600 + parts[1] * 60 + parts[2]
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported time value"
            )
        }
    }
}

final class IntroDBSkipService: @unchecked Sendable {
    static let shared = IntroDBSkipService(storageURL: defaultStorageURL)

    private static let maxStoredSeasons = 64
    private static let maxSamplesPerSeason = 12
    private static var defaultStorageURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("IntroDBSeasonSamples.json")
    }

    private struct StoredSeason: Codable {
        var updatedAt: TimeInterval
        var samples: [Int: SeasonSample]
    }

    private let session: URLSession
    private let storageURL: URL?
    private let persistenceQueue = DispatchQueue(label: "com.nuvio.introdb.persistence", qos: .utility)
    private let stateLock = NSLock()
    /// One per episode, kept once answered. A failed one is removed, to be asked again.
    private var lookups: [String: Task<[SkipInterval]?, Never>] = [:]
    struct SeasonSample: Codable {
        let episode: Int
        let intervals: [SkipInterval]
        let duration: Double
    }
    private var seasonSamples: [String: [Int: SeasonSample]] = [:]
    private var seasonUpdatedAt: [String: TimeInterval] = [:]

    init(session: URLSession? = nil, storageURL: URL? = nil) {
        self.session = session ?? .shared
        self.storageURL = storageURL
        if let storageURL,
           let data = try? Data(contentsOf: storageURL),
           let stored = try? JSONDecoder().decode([String: StoredSeason].self, from: data) {
            for (key, value) in stored {
                seasonSamples[key] = value.samples
                seasonUpdatedAt[key] = value.updatedAt
            }
        }
    }

    func waitForPersistence() {
        persistenceQueue.sync {}
    }

    private func persistLockedSnapshot() {
        guard let storageURL else { return }
        if seasonSamples.count > Self.maxStoredSeasons {
            let overflow = seasonSamples.keys
                .sorted { (seasonUpdatedAt[$0] ?? 0) < (seasonUpdatedAt[$1] ?? 0) }
                .prefix(seasonSamples.count - Self.maxStoredSeasons)
            for key in overflow {
                seasonSamples.removeValue(forKey: key)
                seasonUpdatedAt.removeValue(forKey: key)
            }
        }
        var payload: [String: StoredSeason] = [:]
        payload.reserveCapacity(seasonSamples.count)
        for (key, samples) in seasonSamples {
            let capped: [Int: SeasonSample]
            if samples.count > Self.maxSamplesPerSeason {
                let kept = samples.keys.sorted(by: >).prefix(Self.maxSamplesPerSeason)
                capped = Dictionary(uniqueKeysWithValues: kept.compactMap { ep in samples[ep].map { (ep, $0) } })
                seasonSamples[key] = capped
            } else {
                capped = samples
            }
            payload[key] = StoredSeason(
                updatedAt: seasonUpdatedAt[key] ?? Date().timeIntervalSince1970,
                samples: capped
            )
        }
        persistenceQueue.async {
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: storageURL, options: .atomic)
        }
    }

    func intervals(
        imdbId: String?,
        season: Int? = nil,
        episode: Int? = nil,
        duration: Double? = nil,
        isMovie: Bool = false
    ) async -> [SkipInterval] {
        guard let imdbId = normalizedImdbId(imdbId) else {
            return []
        }

        let cacheKey: String
        var queryItems: [URLQueryItem] = [URLQueryItem(name: "imdb_id", value: imdbId)]
        if let season, let episode {
            cacheKey = "\(imdbId):\(season):\(episode)"
            queryItems.append(URLQueryItem(name: "season", value: "\(season)"))
            queryItems.append(URLQueryItem(name: "episode", value: "\(episode)"))
        } else {
            cacheKey = isMovie ? "movie:\(imdbId)" : imdbId
            if isMovie {
                queryItems.append(URLQueryItem(name: "is_movie", value: "true"))
            }
        }

        guard var components = URLComponents(string: normalizedBase + "/segments") else {
            return []
        }
        components.queryItems = queryItems
        guard let url = components.url else { return [] }

        guard let intervals = await lookup(url, key: cacheKey, isMovie: isMovie), !Task.isCancelled else {
            // A failed request is transient; do not turn it into an
            // authoritative empty result. A same-season template is a safe
            // fallback only when the target duration is known.
            return inferredSeasonIntervals(imdbId: imdbId, season: season, episode: episode, duration: duration)
        }
        if let season, let episode, let duration, duration > 0 {
            seedSeasonTemplate(imdbId: imdbId, season: season, episode: episode, intervals: intervals, duration: duration)
        }
        if !isMovie, let season, season >= 0, let episode, episode >= 2, let duration, duration > 0,
           !intervals.contains(where: { $0.isIntro }) {
            await backfillPriorEpisodesIfNeeded(imdbId: imdbId, season: season, episode: episode)
        }
        return mergedWithSeasonInference(intervals, imdbId: imdbId, season: season, episode: episode, duration: duration)
    }

    /// The player asks twice per episode and cancels its first caller, so the
    /// request is shared and belongs to neither. If it fails, the caller that
    /// joined it asks for itself: no other lookup of the episode follows.
    private func lookup(_ url: URL, key: String, isMovie: Bool) async -> [SkipInterval]? {
        let (lookup, isOwn) = stateLock.withLock {
            if let lookup = lookups[key] { return (lookup, false) }
            let lookup = Task {
                let intervals = await fetchIntervals(from: url, isMovie: isMovie)
                if intervals == nil { stateLock.withLock { lookups[key] = nil } }
                return intervals
            }
            lookups[key] = lookup
            return (lookup, true)
        }
        if let intervals = await lookup.value { return intervals }
        guard !isOwn, !Task.isCancelled else { return nil }
        return await self.lookup(url, key: key, isMovie: isMovie)
    }

    /// Nil when the request failed.
    private func fetchIntervals(from url: URL, isMovie: Bool) async -> [SkipInterval]? {
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(IntroDBSegmentsResponse.self, from: data)
            let intervals: [SkipInterval]
            if isMovie {
                let credits = decoded.outro?.interval(type: "movie-credits")
                let postCredits = decoded.postCredits?.interval(type: "post-credits")
                let safeCredits: SkipInterval?
                if let credits, let postCredits,
                   postCredits.startTime < credits.endTime, postCredits.endTime > credits.startTime {
                    if postCredits.startTime > credits.startTime {
                        safeCredits = SkipInterval(
                            startTime: credits.startTime,
                            endTime: postCredits.startTime,
                            type: credits.type,
                            provider: credits.provider
                        )
                    } else {
                        safeCredits = nil
                    }
                } else {
                    safeCredits = credits
                }
                intervals = [safeCredits, postCredits].compactMap { $0 }.sorted { $0.startTime < $1.startTime }
            } else {
                let outro = decoded.outro?.interval(type: "outro")
                let postCredits = decoded.postCredits?.interval(type: "post-credits")
                intervals = [
                    decoded.recap?.interval(type: "recap"),
                    decoded.intro?.interval(type: "intro"),
                    outro,
                    postCredits
                ]
                .compactMap { $0 }
                .sorted { $0.startTime < $1.startTime }
            }
            return intervals
        } catch {
            return nil
        }
    }

    private func inferredSeasonIntervals(imdbId: String, season: Int?, episode: Int?, duration: Double?) -> [SkipInterval] {
        guard let season, episode != nil, let duration, duration > 0,
              let samples = seasonSampleSnapshot(imdbId: imdbId, season: season) else { return [] }
        return Self.consensusIntervals(samples: Array(samples.values), targetDuration: duration)
    }

    private func mergedWithSeasonInference(_ exact: [SkipInterval], imdbId: String, season: Int?, episode: Int?, duration: Double?) -> [SkipInterval] {
        guard let season, episode != nil, let duration, duration > 0,
              let samples = seasonSampleSnapshot(imdbId: imdbId, season: season) else { return exact }
        let inferred = Self.consensusIntervals(samples: Array(samples.values), targetDuration: duration)
        return Self.mergingExactIntervals(exact, with: inferred)
    }

    /// Seeds a same-season template after an exact episode response and after
    /// the player has learned the media duration.
    func seedSeasonTemplate(imdbId: String?, season: Int?, episode: Int? = nil, intervals: [SkipInterval], duration: Double) {
        guard let imdbId = normalizedImdbId(imdbId), let season, let episode, season >= 0,
              duration > 0, !intervals.isEmpty, !intervals.contains(where: { $0.provider == "introdb-season" }) else { return }
        let key = "\(imdbId):\(season)"
        stateLock.lock()
        seasonSamples[key, default: [:]][episode] = SeasonSample(
            episode: episode,
            intervals: intervals,
            duration: duration
        )
        seasonUpdatedAt[key] = Date().timeIntervalSince1970
        persistLockedSnapshot()
        stateLock.unlock()
    }

    private func seedBackfillSample(imdbId: String, season: Int, episode: Int, intervals: [SkipInterval]) {
        let startRelative = intervals.filter { !$0.isEnding && $0.provider != "introdb-season" }
        guard !startRelative.isEmpty else { return }
        let key = "\(imdbId):\(season)"
        stateLock.lock()
        if let existing = seasonSamples[key]?[episode], existing.duration > 0 {
            stateLock.unlock()
            return
        }
        seasonSamples[key, default: [:]][episode] = SeasonSample(
            episode: episode,
            intervals: startRelative,
            duration: 0
        )
        seasonUpdatedAt[key] = Date().timeIntervalSince1970
        persistLockedSnapshot()
        stateLock.unlock()
    }

    private func backfillPriorEpisodesIfNeeded(imdbId: String, season: Int, episode: Int) async {
        let snapshot = seasonSampleSnapshot(imdbId: imdbId, season: season) ?? [:]
        let introSampleCount = snapshot.values.filter { $0.intervals.contains(where: \.isIntro) }.count
        guard introSampleCount < 2 else { return }
        let candidates = [episode - 1, episode - 2].filter { $0 >= 1 && snapshot[$0] == nil }
        guard !candidates.isEmpty else { return }
        let results = await withTaskGroup(of: (Int, [SkipInterval]?).self) { group in
            for prev in candidates {
                guard var components = URLComponents(string: normalizedBase + "/segments") else { continue }
                components.queryItems = [
                    URLQueryItem(name: "imdb_id", value: imdbId),
                    URLQueryItem(name: "season", value: "\(season)"),
                    URLQueryItem(name: "episode", value: "\(prev)")
                ]
                guard let prevURL = components.url else { continue }
                let cacheKey = "\(imdbId):\(season):\(prev)"
                group.addTask {
                    (prev, await self.lookup(prevURL, key: cacheKey, isMovie: false))
                }
            }
            var collected: [(Int, [SkipInterval])] = []
            for await (prev, intervals) in group {
                if let intervals { collected.append((prev, intervals)) }
            }
            return collected
        }
        for (prev, prevIntervals) in results {
            seedBackfillSample(imdbId: imdbId, season: season, episode: prev, intervals: prevIntervals)
        }
    }

    private func seasonSampleSnapshot(imdbId: String, season: Int) -> [Int: SeasonSample]? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return seasonSamples["\(imdbId):\(season)"]
    }

    /// Exact episode markers always win; a season template only fills segment
    /// types that the episode response omitted.
    static func mergingExactIntervals(
        _ exact: [SkipInterval],
        with inferred: [SkipInterval]
    ) -> [SkipInterval] {
        let exactTypes = Set(exact.map { $0.type.lowercased() })
        return (exact + inferred.filter { !exactTypes.contains($0.type.lowercased()) })
            .sorted { $0.startTime < $1.startTime }
    }

    static func consensusIntervals(samples: [SeasonSample], targetDuration: Double) -> [SkipInterval] {
        guard samples.count >= 2 else { return [] }
        let types = Set(samples.flatMap { $0.intervals.map { $0.type.lowercased() } })
            .filter { $0 != "post-credits" }
        return types.compactMap { type -> SkipInterval? in
            var values = samples.compactMap { sample -> (sample: SeasonSample, interval: SkipInterval)? in
                guard let interval = sample.intervals.first(where: { $0.type.lowercased() == type }) else { return nil }
                return (sample, interval)
            }
            guard values.count >= 2 else { return nil }
            let ending = values[0].interval.isEnding
            if ending {
                values = values.filter { $0.sample.duration > 0 }
                guard values.count >= 2 else { return nil }
            }
            func anchor(_ value: (sample: SeasonSample, interval: SkipInterval)) -> (Double, Double) {
                if ending {
                    return (value.sample.duration - value.interval.startTime, value.sample.duration - value.interval.endTime)
                }
                return (value.interval.startTime, value.interval.endTime)
            }
            let candidates = values.map { candidate in
                let center = anchor(candidate)
                var cluster = values.filter {
                    let point = anchor($0)
                    return abs(point.0 - center.0) <= 5 && abs(point.1 - center.1) <= 5
                }
                let med = (median(cluster.map { anchor($0).0 }), median(cluster.map { anchor($0).1 }))
                cluster = cluster.filter {
                    let point = anchor($0)
                    return abs(point.0 - med.0) <= 5 && abs(point.1 - med.1) <= 5
                }
                let spread = cluster.map { let p = anchor($0); return abs(p.0 - med.0) + abs(p.1 - med.1) }.max() ?? .infinity
                return (cluster, spread, med)
            }
            guard let cluster = candidates.sorted(by: {
                if $0.0.count != $1.0.count { return $0.0.count > $1.0.count }
                if $0.1 != $1.1 { return $0.1 < $1.1 }
                return $0.2.0 != $1.2.0 ? $0.2.0 < $1.2.0 : $0.2.1 < $1.2.1
            }).first?.0 else { return nil }
            guard cluster.count >= 2 else { return nil }
            let points = cluster.map { anchor($0) }
            let start = median(points.map { $0.0 }), endValue = median(points.map { $0.1 })
            if ending {
                let inferredStart = targetDuration - start
                let inferredEnd = targetDuration - endValue
                guard inferredStart >= 0, inferredEnd > inferredStart, inferredEnd <= targetDuration else { return nil }
                return SkipInterval(startTime: inferredStart, endTime: inferredEnd, type: cluster[0].interval.type, provider: "introdb-season")
            }
            guard start >= 0, endValue > start, endValue <= targetDuration else { return nil }
            return SkipInterval(startTime: start, endTime: endValue, type: cluster[0].interval.type, provider: "introdb-season")
        }.sorted { $0.startTime < $1.startTime }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        if sorted.count.isMultiple(of: 2) {
            return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        return sorted[sorted.count / 2]
    }

    private var normalizedBase: String {
        var base = IntroDBConfig.apiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    private func normalizedImdbId(_ value: String?) -> String? {
        guard let value else { return nil }
        let pattern = #"tt\d{6,}"#
        guard let range = value.range(of: pattern, options: .regularExpression) else {
            return nil
        }
        return String(value[range])
    }
}

private extension IntroDBSegment {
    func interval(type: String) -> SkipInterval? {
        let start = startSec?.value ?? startMs.map { $0 / 1000.0 }
        let end = endSec?.value ?? endMs.map { $0 / 1000.0 }
        guard let start, let end, end > start else { return nil }
        return SkipInterval(startTime: start, endTime: end, type: type, provider: "introdb")
    }
}

// MARK: - Anime Skip

/// Settings → Skip Segments → Anime Skip and AnimeSkip Client ID.
enum AnimeSkipSettings {
    /// The client ID as typed, trimmed. Empty until the user enters one:
    /// the app ships none.
    static func clientID(in settings: UserDefaults = ProfileSettings.current) -> String {
        (settings.string(forKey: SettingsKey.animeSkipClientID) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// On, and a client ID is entered. Without both nothing is asked.
    static func isActive(in settings: UserDefaults = ProfileSettings.current) -> Bool {
        (settings.object(forKey: SettingsKey.animeSkipEnabled) as? Bool ?? false) && !clientID(in: settings).isEmpty
    }
}

/// Skip timestamps from anime-skip.com for one episode of an AniList entry.
/// Every failure (no network, a refused client ID, an unknown show) is an
/// empty answer. The client ID goes only into the request's header.
final class AnimeSkipService: @unchecked Sendable {
    static let shared = AnimeSkipService()

    private static let endpoint = URL(string: "https://api.anime-skip.com/graphql")!
    private static let requestTimeout: TimeInterval = 10

    private struct Response: Decodable {
        let data: Payload?
    }

    private struct Payload: Decodable {
        let findShowsByExternalId: [Show]?
        let findEpisodesByShowId: [Episode]?
    }

    private struct Show: Decodable {
        let id: String
    }

    struct Episode: Decodable {
        let season: String?
        let number: String?
        let baseDuration: Double?
        let timestamps: [Timestamp]?
    }

    struct Timestamp: Decodable {
        struct Kind: Decodable {
            let name: String
        }
        let at: Double
        let type: Kind
    }

    private let session: URLSession
    private let stateLock = NSLock()
    /// The anime-skip show ids of an AniList entry, one lookup per entry and
    /// client ID, kept once answered. A failed one is removed, to be asked again.
    private var showIDLookups: [String: Task<[String]?, Never>] = [:]
    /// A show's episodes, kept the same way.
    private var episodeLookups: [String: Task<[Episode]?, Never>] = [:]

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = Self.requestTimeout
            configuration.timeoutIntervalForResource = Self.requestTimeout * 2
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    /// The segments of episode `episode` of AniList entry `aniListID`.
    /// `duration` is the playing file's length when known: an ending with no
    /// marked end runs to it.
    func intervals(aniListID: Int, episode: Int, duration: Double?, clientID: String) async -> [SkipInterval] {
        guard aniListID > 0, episode > 0, !clientID.isEmpty else { return [] }
        for showID in await showIDs(aniListID: aniListID, clientID: clientID) {
            guard let list = await episodes(showID: showID, clientID: clientID) else { continue }
            let matching = list.filter { $0.number.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } == episode }
            let result = Self.bestIntervals(matching, duration: duration)
            if !result.isEmpty { return result }
        }
        return []
    }

    private func showIDs(aniListID: Int, clientID: String) async -> [String] {
        let query = "{ findShowsByExternalId(service: ANILIST, serviceId: \"\(aniListID)\") { id } }"
        return await answer(of: "\(aniListID):\(clientID)", in: \.showIDLookups) {
            guard let payload = await self.send(query, clientID: clientID) else { return nil }
            // Ids go back into a query, so anything but a plain id is dropped.
            return (payload.findShowsByExternalId ?? []).map(\.id).filter(Self.isPlainID)
        } ?? []
    }

    private func episodes(showID: String, clientID: String) async -> [Episode]? {
        let query = "{ findEpisodesByShowId(showId: \"\(showID)\") { season number baseDuration timestamps { at type { name } } } }"
        // A few shows at most are kept.
        return await answer(of: "\(showID):\(clientID)", in: \.episodeLookups, limit: 6) {
            await self.send(query, clientID: clientID)?.findEpisodesByShowId
        }
    }

    /// The player asks twice per episode and cancels its first caller, so a
    /// request is shared and belongs to neither. A cancelled caller starts none.
    /// If the request fails, the caller that joined it asks for itself.
    private func answer<Answer>(
        of key: String,
        in lookups: ReferenceWritableKeyPath<AnimeSkipService, [String: Task<Answer?, Never>]>,
        limit: Int = .max,
        request: @escaping () async -> Answer?
    ) async -> Answer? {
        guard !Task.isCancelled else { return nil }
        let (lookup, isOwn) = stateLock.withLock {
            if let lookup = self[keyPath: lookups][key] { return (lookup, false) }
            if self[keyPath: lookups].count >= limit { self[keyPath: lookups].removeAll() }
            let lookup = Task {
                let answer = await request()
                if answer == nil { stateLock.withLock { self[keyPath: lookups][key] = nil } }
                return answer
            }
            self[keyPath: lookups][key] = lookup
            return (lookup, true)
        }
        if let answer = await lookup.value { return answer }
        guard !isOwn else { return nil }
        return await answer(of: key, in: lookups, limit: limit, request: request)
    }

    private static func isPlainID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private func send(_ query: String, clientID: String) async -> Payload? {
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query]) else { return nil }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(clientID, forHTTPHeaderField: "X-Client-ID")
        request.httpBody = body
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return (try? JSONDecoder().decode(Response.self, from: data))?.data
    }

    // MARK: Timestamps to segments

    /// "opening", "ending" or "recap" for the types that are one of them.
    static func category(of interval: SkipInterval) -> String? {
        if interval.isIntro { return "opening" }
        if interval.isEnding { return "ending" }
        if interval.isRecap { return "recap" }
        return nil
    }

    /// A show can hold several entries for the same episode number, some of
    /// them incomplete: the one covering the most kinds of segment is used,
    /// then the one with the most segments. On a tie the earlier entry wins.
    static func bestIntervals(_ episodes: [Episode], duration: Double?) -> [SkipInterval] {
        var best: [SkipInterval] = []
        var bestKinds = 0
        for episode in episodes {
            let intervals = self.intervals(from: episode.timestamps ?? [], baseDuration: episode.baseDuration, duration: duration)
            guard !intervals.isEmpty else { continue }
            let kinds = Set(intervals.compactMap(category(of:))).count
            if kinds > bestKinds || (kinds == bestKinds && intervals.count > best.count) {
                best = intervals
                bestKinds = kinds
            }
        }
        return best
    }

    /// A timestamp only marks where a segment starts: it ends where the next
    /// one begins. The last one has no known end. Only an ending may run to
    /// the end of the episode, and only when it starts in its second half.
    /// An open-ended opening or recap is dropped, as stretching it would skip
    /// the whole episode.
    static func intervals(from timestamps: [Timestamp], baseDuration: Double?, duration: Double?) -> [SkipInterval] {
        let sorted = timestamps.filter { $0.at.isFinite && $0.at >= 0 }.sorted { $0.at < $1.at }
        let length = [duration, baseDuration].compactMap { $0 }.first { $0.isFinite && $0 > 0 }
        var result: [SkipInterval] = []
        for (index, timestamp) in sorted.enumerated() {
            let type: String
            switch timestamp.type.name.lowercased() {
            case "intro", "new intro": type = "op"
            case "credits", "new credits": type = "ed"
            case "mixed intro": type = "mixed-op"
            case "mixed credits": type = "mixed-ed"
            case "recap": type = "recap"
            default: continue
            }
            let end: Double
            if index + 1 < sorted.count {
                end = sorted[index + 1].at
            } else if type == "ed" || type == "mixed-ed", let length, timestamp.at >= length / 2 {
                end = length
            } else {
                continue
            }
            guard end > timestamp.at else { continue }
            result.append(SkipInterval(startTime: timestamp.at, endTime: end, type: type, provider: "animeskip"))
        }
        return result
    }

    /// IntroDB's segments with anime-skip's added for the kinds IntroDB has
    /// no exact segment of, as on the other apps. A segment IntroDB only
    /// guessed from the rest of the season gives way to anime-skip's.
    static func merging(introDB: [SkipInterval], animeSkip: [SkipInterval]) -> [SkipInterval] {
        guard !animeSkip.isEmpty else { return introDB }
        let exactKinds = Set(introDB.filter { $0.provider != "introdb-season" }.compactMap(category(of:)))
        let added = animeSkip.filter { interval in
            category(of: interval).map { !exactKinds.contains($0) } ?? false
        }
        let addedKinds = Set(added.compactMap(category(of:)))
        let kept = introDB.filter { interval in
            guard interval.provider == "introdb-season", let kind = category(of: interval) else { return true }
            return !addedKinds.contains(kind)
        }
        return (kept + added).sorted { $0.startTime < $1.startTime }
    }
}
