//
//  AddonRatingsService.swift
//  NuvioTV
//
//  External ratings resolution and provider discovery from Stremio add-ons,
//  supporting the 'ratings' resource and 'ratingSources' manifest declarations.
//

import Foundation
import CryptoKit

/// An external rating source defined in an add-on manifest's `ratingSources` array.
struct AddonRatingSource: Codable, Hashable, Identifiable, Sendable {
    let source: String
    let name: String?
    let icon: String?
    let max: Double?
    let episodes: Bool?

    var id: String { source }
    var displayName: String { name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? source.capitalized }

    init(source: String, name: String? = nil, icon: String? = nil, max: Double? = nil, episodes: Bool? = nil) {
        self.source = source
        self.name = name
        self.icon = icon
        self.max = max
        self.episodes = episodes
    }
}

/// Discovered rating source with add-on context and current user settings for the Settings UI.
struct AddonRatingSourceSummary: Identifiable, Equatable {
    let source: String
    let name: String
    let addonName: String
    let manifestIcon: String?
    let userIconOverride: String?
    let max: Double?
    var isEnabled: Bool
    let episodes: Bool?

    var id: String { source }

    var effectiveIconUrl: String? {
        if let userIconOverride = userIconOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !userIconOverride.isEmpty {
            return userIconOverride
        }
        return manifestIcon
    }

    init(
        source: String,
        name: String,
        addonName: String,
        manifestIcon: String? = nil,
        userIconOverride: String? = nil,
        max: Double? = nil,
        isEnabled: Bool = true,
        episodes: Bool? = nil
    ) {
        self.source = source
        self.name = name
        self.addonName = addonName
        self.manifestIcon = manifestIcon
        self.userIconOverride = userIconOverride
        self.max = max
        self.isEnabled = isEnabled
        self.episodes = episodes
    }
}

/// The portion of a Stremio manifest needed for ratings resolution.
struct AddonRatingsManifest: Decodable, Sendable {
    let id: String
    let name: String?
    let types: [String]?
    let idPrefixes: [String]?
    let resources: [AddonRatingsManifestResource]?
    let ratingSources: [AddonRatingSource]?

    var displayName: String? {
        name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    init(
        id: String,
        name: String? = nil,
        types: [String]? = nil,
        idPrefixes: [String]? = nil,
        resources: [AddonRatingsManifestResource]? = nil,
        ratingSources: [AddonRatingSource]? = nil
    ) {
        self.id = id
        self.name = name
        self.types = types
        self.idPrefixes = idPrefixes
        self.resources = resources
        self.ratingSources = ratingSources
    }

    func supportsRatings(type: String, id: String) -> Bool {
        guard let resources, !resources.isEmpty else { return false }
        let fallbackTypes = types ?? []
        let fallbackPrefixes = idPrefixes ?? []
        for resource in resources {
            if resource.name.caseInsensitiveCompare("ratings") == .orderedSame,
               resource.supportsType(type, fallbackTypes: fallbackTypes),
               resource.supportsId(id, fallbackPrefixes: fallbackPrefixes) {
                return true
            }
        }
        return false
    }
}

struct AddonRatingsManifestResource: Decodable, Sendable {
    let name: String
    let types: [String]
    let idPrefixes: [String]?

    enum CodingKeys: String, CodingKey {
        case name, types, idPrefixes
    }

    init(name: String, types: [String] = [], idPrefixes: [String]? = nil) {
        self.name = name
        self.types = types
        self.idPrefixes = idPrefixes
    }

    init(from decoder: Decoder) throws {
        let singleValue = try decoder.singleValueContainer()
        if let value = try? singleValue.decode(String.self) {
            name = value
            types = []
            idPrefixes = nil
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        types = (try? container.decode([String].self, forKey: .types)) ?? []
        idPrefixes = try? container.decode([String].self, forKey: .idPrefixes)
    }

    func supportsType(_ type: String, fallbackTypes: [String]) -> Bool {
        let supportedTypes = types.isEmpty ? fallbackTypes : types
        guard !supportedTypes.isEmpty else { return true }
        if supportedTypes.contains(where: { AddonTransportUrls.isTypeEquivalent($0, type) }) {
            return true
        }
        if CinemetaCatalogRepository.isLiveContentType(type) {
            return supportedTypes.contains(where: { CinemetaCatalogRepository.isLiveContentType($0) })
        }
        return false
    }

    func supportsId(_ id: String, fallbackPrefixes: [String]) -> Bool {
        let prefixes = (idPrefixes?.isEmpty == false) ? (idPrefixes ?? []) : fallbackPrefixes
        guard !prefixes.isEmpty else { return true }
        return prefixes.contains { id.lowercased().hasPrefix($0.lowercased()) }
    }
}

struct AddonRatingsResponse: Decodable {
    let ratings: [AddonRatingItem]?

    init(ratings: [AddonRatingItem]?) {
        self.ratings = ratings
    }
}

struct AddonRatingItem: Decodable {
    let source: String
    let value: Double
    let url: String?

    enum CodingKeys: String, CodingKey {
        case source, value, url
    }

    init(source: String, value: Double, url: String? = nil) {
        self.source = source
        self.value = value
        self.url = url
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(String.self, forKey: .source)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        if let doubleVal = try? container.decode(Double.self, forKey: .value) {
            value = doubleVal
        } else if let stringVal = try? container.decode(String.self, forKey: .value),
                  let doubleVal = Double(stringVal) {
            value = doubleVal
        } else {
            value = 0.0
        }
    }
}

enum AddonRatingsService {
    /// UserDefaults supports concurrent access. Keep the caller's profile store
    /// when the shared cache runs its fetch closure in a detached task.
    private struct SendableDefaultsStore: @unchecked Sendable {
        let value: UserDefaults
    }

    /// Built-in providers that cannot be spoofed by add-ons.
    static let builtInProviders: Set<String> = [
        "imdb", "tmdb", "tomatoes", "metacritic", "trakt",
        "letterboxd", "audience", "myanimelist", "mal", MALEpisodeRatings.source, "tvdb"
    ]

    static func deduplicatedRatings(_ ratings: [NuvioExternalRating]) -> [NuvioExternalRating] {
        var seenSources = Set<String>()
        return ratings.filter { rating in
            let source = normalizedSourceKey(rating.source)
            return !builtInProviders.contains(source) && seenSources.insert(source).inserted
        }
    }

    static func formatRating(value: Double, max: Double?) -> String {
        guard value.isFinite else { return "—" }
        if let max, max.isFinite, max > 10 {
            let fraction = value / max
            let percent = fraction * 100
            guard fraction.isFinite, percent.isFinite else {
                return "\(formattedRatingNumber(value))/\(formattedRatingNumber(max))"
            }
            return formattedRatingPercent(percent)
        }
        if max == nil, value > 10 {
            return formattedRatingPercent(value)
        }
        return String(format: "%.1f", value)
    }

    private static func formattedRatingPercent(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if abs(value) >= 1_000_000_000 {
            return String(format: "%.3g%%", value)
        }
        return String(format: "%.0f%%", value)
    }

    private static func formattedRatingNumber(_ value: Double) -> String {
        if abs(value) >= 1_000_000_000 || (value != 0 && abs(value) < 0.001) {
            return String(format: "%.3g", value)
        }
        return String(format: "%.1f", value)
    }

    private static let enabledKeyPrefix = "nuvio.tv.settings.ratings.addon_enabled."
    private static let iconOverrideKeyPrefix = "nuvio.tv.settings.ratings.addon_icon_override."
    private static let ratingOrderKey = "nuvio.tv.settings.ratings.order"
    static let ratingOrderChangedNotification = Notification.Name("nuvio.tv.settings.ratings.orderChanged")
    static let ratingsConfigurationChangedNotification = Notification.Name("nuvio.tv.settings.ratings.configurationChanged")

    static let episodeRatingsOptions = ["All", "TMDB", "IMDb", "None"]
    static let defaultEpisodeRatingsOption = "All"

    static func episodeRatingsChoice(defaults: UserDefaults = ProfileSettings.current) -> String {
        let raw = defaults.object(forKey: SettingsKey.continueWatchingEpisodeRatings)
        if let str = raw as? String {
            switch str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "all": return "All"
            case "tmdb": return "TMDB"
            case "imdb": return "IMDb"
            case "none": return "None"
            default: return "All"
            }
        }
        if let boolVal = raw as? Bool {
            return boolVal ? "All" : "None"
        }
        return defaultEpisodeRatingsOption
    }

    static func setEpisodeRatingsChoice(_ choice: String, defaults: UserDefaults = ProfileSettings.current) {
        let normalized: String
        switch choice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tmdb": normalized = "TMDB"
        case "imdb": normalized = "IMDb"
        case "none": normalized = "None"
        default: normalized = "All"
        }
        defaults.set(normalized, forKey: SettingsKey.continueWatchingEpisodeRatings)
        NotificationCenter.default.post(name: ratingsConfigurationChangedNotification, object: nil)
    }

    static func isSourceEnabled(_ source: String, defaults: UserDefaults = ProfileSettings.current) -> Bool {
        let key = enabledKeyPrefix + source.lowercased()
        return defaults.object(forKey: key) as? Bool ?? true
    }

    static func setSourceEnabled(_ source: String, enabled: Bool, defaults: UserDefaults = ProfileSettings.current) {
        let key = enabledKeyPrefix + source.lowercased()
        defaults.set(enabled, forKey: key)
        NotificationCenter.default.post(name: ratingsConfigurationChangedNotification, object: nil)
    }

    static func iconOverride(for source: String, defaults: UserDefaults = ProfileSettings.current) -> String? {
        let key = iconOverrideKeyPrefix + source.lowercased()
        return defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    static func setIconOverride(for source: String, urlString: String?, defaults: UserDefaults = ProfileSettings.current) {
        let key = iconOverrideKeyPrefix + source.lowercased()
        let trimmed = urlString?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let trimmed {
            defaults.set(trimmed, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: ratingsConfigurationChangedNotification, object: nil)
    }

    static let defaultRatingOrder: [String] = [
        "imdb", "tmdb", "tomatoes", "metacritic", "trakt",
        "letterboxd", "audience", "myanimelist", "anilist", "tvdb"
    ]

    static func savedRatingOrder(defaults: UserDefaults = ProfileSettings.current) -> [String] {
        guard let data = defaults.string(forKey: ratingOrderKey)?.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data),
              !list.isEmpty else {
            return defaultRatingOrder
        }
        let clean = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        return clean.isEmpty ? defaultRatingOrder : clean
    }

    static func setRatingOrder(_ order: [String], defaults: UserDefaults = ProfileSettings.current) {
        let clean = order.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return }
        if let data = try? JSONEncoder().encode(clean), let str = String(data: data, encoding: .utf8) {
            defaults.set(str, forKey: ratingOrderKey)
            NotificationCenter.default.post(name: ratingOrderChangedNotification, object: nil)
            NotificationCenter.default.post(name: ratingsConfigurationChangedNotification, object: nil)
        }
    }

    static func normalizedSourceKey(_ source: String) -> String {
        let lower = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "mal" || lower == MALEpisodeRatings.source {
            return "myanimelist"
        }
        return lower
    }

    /// In the saved order; AniList's score left out while it is switched off (Settings → Rating
    /// Providers & Order), unless `includesDisabled` (the settings list itself).
    static func sortRatings<T>(
        _ items: [T],
        by sourceGetter: (T) -> String,
        defaults: UserDefaults = ProfileSettings.current,
        includesDisabled: Bool = false
    ) -> [T] {
        var items = items
        if !includesDisabled, !isSourceEnabled(AniListMetaBuilder.ratingSource, defaults: defaults) {
            items = items.filter { normalizedSourceKey(sourceGetter($0)) != AniListMetaBuilder.ratingSource }
        }
        if !includesDisabled, !isSourceEnabled(AniListMetaBuilder.kitsuRatingSource, defaults: defaults) {
            items = items.filter { normalizedSourceKey(sourceGetter($0)) != AniListMetaBuilder.kitsuRatingSource }
        }
        let order = savedRatingOrder(defaults: defaults)
        guard !order.isEmpty else { return items }
        let orderMap = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element.lowercased(), $0.offset) })

        return items.enumerated().sorted { a, b in
            let sourceA = normalizedSourceKey(sourceGetter(a.element))
            let sourceB = normalizedSourceKey(sourceGetter(b.element))
            let rankA = orderMap[sourceA] ?? Int.max
            let rankB = orderMap[sourceB] ?? Int.max
            if rankA != rankB {
                return rankA < rankB
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    static func loadManifestsConcurrently(urls: [URL]) async -> [URL: AddonRatingsManifest] {
        await withTaskGroup(of: (URL, AddonRatingsManifest?).self) { group in
            for url in urls {
                group.addTask {
                    guard let data = await StremioManifestDataCache.shared.data(for: url) else {
                        return (url, nil)
                    }
                    let manifest = try? JSONDecoder().decode(AddonRatingsManifest.self, from: data)
                    return (url, manifest)
                }
            }
            var result: [URL: AddonRatingsManifest] = [:]
            for await (url, manifest) in group {
                if let manifest {
                    result[url] = manifest
                }
            }
            return result
        }
    }

    static func availableRatingSources(
        manifestURLs: [URL]? = nil,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> [AddonRatingSourceSummary] {
        let urls = manifestURLs ?? CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults)
        let manifests = await loadManifestsConcurrently(urls: urls)
        var summaries: [AddonRatingSourceSummary] = []
        var seenSources = Set<String>()

        for url in urls {
            guard let manifest = manifests[url],
                  let sources = manifest.ratingSources, !sources.isEmpty else { continue }
            let addonName = CinemetaCatalogRepository.streamAddonDisplayName(for: url, manifestName: manifest.displayName)
            for source in sources {
                let lower = normalizedSourceKey(source.source)
                guard !builtInProviders.contains(lower) else { continue }
                guard seenSources.insert(lower).inserted else { continue }
                summaries.append(
                    AddonRatingSourceSummary(
                        source: source.source,
                        name: source.displayName,
                        addonName: addonName,
                        manifestIcon: source.icon,
                        userIconOverride: iconOverride(for: source.source, defaults: defaults),
                        max: source.max,
                        isEnabled: isSourceEnabled(source.source, defaults: defaults),
                        episodes: source.episodes
                    )
                )
            }
        }
        return summaries
    }

    static func hasEpisodeRatingProviders(
        manifestURLs: [URL]? = nil,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> Bool {
        let urls = manifestURLs ?? CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults)
        guard !urls.isEmpty else { return false }
        let manifests = await loadManifestsConcurrently(urls: urls)
        for url in urls {
            guard let manifest = manifests[url],
                  let sources = manifest.ratingSources, !sources.isEmpty else { continue }
            for source in sources {
                let lower = normalizedSourceKey(source.source)
                guard !builtInProviders.contains(lower) else { continue }
                guard isSourceEnabled(source.source, defaults: defaults) else { continue }
                if source.episodes == true {
                    return true
                }
            }
        }
        return false
    }

    static func fetchRatings(
        for meta: NuvioMeta,
        manifestURLs: [URL]? = nil,
        session: URLSession = .shared,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> [NuvioExternalRating] {
        let urls = manifestURLs ?? CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults)
        guard !urls.isEmpty else { return [] }

        let mediaType = meta.isSeries ? "series" : "movie"
        let contentID = meta.id

        let manifests = await loadManifestsConcurrently(urls: urls)
        var eligible: [(url: URL, manifest: AddonRatingsManifest)] = []
        for url in urls {
            guard let manifest = manifests[url],
                  manifest.supportsRatings(type: mediaType, id: contentID) else { continue }
            eligible.append((url, manifest))
        }
        guard !eligible.isEmpty else { return [] }

        return await withTaskGroup(of: (Int, [NuvioExternalRating]).self) { group in
            for (index, item) in eligible.enumerated() {
                group.addTask {
                    (
                        index,
                        await fetchRatingsFromAddon(
                            manifestURL: item.url,
                            manifest: item.manifest,
                            type: mediaType,
                            id: contentID,
                            session: session,
                            defaults: defaults
                        )
                    )
                }
            }
            var ratingsByAddon: [Int: [NuvioExternalRating]] = [:]
            for await (index, ratings) in group {
                ratingsByAddon[index] = ratings
            }
            let orderedRatings = eligible.indices.flatMap { ratingsByAddon[$0] ?? [] }
            return deduplicatedRatings(orderedRatings)
        }
    }

    /// `fetchRatings(for:)`, or nothing without a title to ask about.
    static func fetchRatings(
        forOptional meta: NuvioMeta?,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> [NuvioExternalRating] {
        guard let meta else { return [] }
        return await fetchRatings(for: meta, defaults: defaults)
    }

    /// The add-ons' ratings of an episode, and an anime episode's MyAnimeList score
    /// (Settings → Integrations → AniList → MAL Episode Ratings).
    static func fetchRatingsForEpisode(
        episodeId: String,
        seriesType: String = "series",
        manifestURLs: [URL]? = nil,
        seriesVideos: [NuvioVideo]? = nil,
        session: URLSession = .shared,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> [NuvioExternalRating] {
        let cleanId = episodeId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return [] }
        async let malRating = MALEpisodeRatings.rating(forEpisodeID: cleanId)
        let ratings = await addonRatingsForEpisode(
            episodeId: cleanId,
            seriesType: seriesType,
            manifestURLs: manifestURLs,
            seriesVideos: seriesVideos,
            session: session,
            defaults: defaults
        )
        guard let mal = await malRating else { return ratings }
        return ratings + [mal]
    }

    private static func addonRatingsForEpisode(
        episodeId: String,
        seriesType: String,
        manifestURLs: [URL]?,
        seriesVideos: [NuvioVideo]?,
        session: URLSession,
        defaults: UserDefaults
    ) async -> [NuvioExternalRating] {
        let cleanId = episodeId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return [] }
        let cacheKey = episodeRatingsCacheKey(for: cleanId, seriesVideos: seriesVideos, defaults: defaults)

        if let cached = await AddonEpisodeRatingsCache.shared.cachedRatings(for: cacheKey) {
            return cached
        }

        // An AniList episode is asked by the IMDb episode it maps to (TheTVDB's numbering), and
        // kept under its own id.
        let askedId: String
        if AniListMetaBuilder.isAniListID(cleanId) || AnimeSource.isOtherSourceTitle(cleanId) {
            guard let mapped = await AniListStreamIds.imdbEpisodeID(for: cleanId) else {
                await AddonEpisodeRatingsCache.shared.setRatings([], for: cacheKey)
                return []
            }
            askedId = mapped
        } else {
            askedId = cleanId
        }

        var addonRatings: [NuvioExternalRating] = []
        let urls = manifestURLs ?? CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults)
        if !urls.isEmpty {
            let manifests = await loadManifestsConcurrently(urls: urls)
            var eligible: [(url: URL, manifest: AddonRatingsManifest)] = []
            for url in urls {
                guard let manifest = manifests[url],
                      manifest.supportsRatings(type: seriesType, id: askedId),
                      let sources = manifest.ratingSources,
                      sources.contains(where: { ($0.episodes == true) && isSourceEnabled($0.source, defaults: defaults) && !builtInProviders.contains(normalizedSourceKey($0.source)) })
                else { continue }
                eligible.append((url, manifest))
            }

            if !eligible.isEmpty {
                addonRatings = await withTaskGroup(of: (Int, [NuvioExternalRating]).self) { group in
                    for (index, item) in eligible.enumerated() {
                        group.addTask {
                            (
                                index,
                                await fetchRatingsFromAddon(
                                    manifestURL: item.url,
                                    manifest: item.manifest,
                                    type: seriesType,
                                    id: askedId,
                                    session: session,
                                    defaults: defaults,
                                    episodesOnly: true
                                )
                            )
                        }
                    }
                    var ratingsByAddon: [Int: [NuvioExternalRating]] = [:]
                    for await (index, ratings) in group {
                        ratingsByAddon[index] = ratings
                    }
                    let ordered = eligible.indices.flatMap { ratingsByAddon[$0] ?? [] }
                    return deduplicatedRatings(ordered)
                }
            }
        }

        // If no IMDb rating from addons, enrich via SeriesGraph (the same backend used by Android TV)
        var combined = addonRatings
        // Only for sources on in Settings → Ratings, as for the hero's ratings.
        if !combined.contains(where: { $0.source.lowercased() == "imdb" }),
           isHeroRatingSourceEnabled(MdbListDetailsService.providerIMDb, defaults: defaults) {
            if let sgRating = await SeriesGraphRatingsService.shared.rating(
                forEpisodeIdentifier: askedId,
                seriesVideos: askedId == cleanId ? seriesVideos : nil,
                session: session
            ) {
                combined.append(
                    NuvioExternalRating(
                        source: "imdb",
                        value: sgRating.rating,
                        max: 10
                    )
                )
            }
        }

        // If no TMDB rating from addons, enrich via TMDB
        if !combined.contains(where: { $0.source.lowercased() == "tmdb" }),
           isHeroRatingSourceEnabled(MdbListDetailsService.providerTMDB, defaults: defaults) {
            if let tmdbScore = await fetchTmdbEpisodeRating(forEpisodeIdentifier: askedId, session: session, defaults: defaults) {
                combined.append(NuvioExternalRating(source: MdbListDetailsService.providerTMDB, value: tmdbScore, max: 10))
            }
        }

        var seen = Set<String>()
        let result = combined.filter { seen.insert($0.source.lowercased()).inserted }
        await AddonEpisodeRatingsCache.shared.setRatings(result, for: cacheKey)
        return result
    }

    /// `fetchRatingsForEpisode` for a season's cards: MyAnimeList's scores come a page of 100
    /// episodes per request.
    static func fetchRatingsForEpisodes(
        episodeIds: [String],
        seriesType: String = "series",
        manifestURLs: [URL]? = nil,
        seriesVideos: [NuvioVideo]? = nil,
        session: URLSession = .shared,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> [String: [NuvioExternalRating]] {
        guard !episodeIds.isEmpty else { return [:] }
        let cleanIds = episodeIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        async let malRatings = MALEpisodeRatings.ratings(forEpisodeIDs: cleanIds)
        var results = await addonRatingsForEpisodes(
            episodeIds: cleanIds,
            seriesType: seriesType,
            manifestURLs: manifestURLs,
            seriesVideos: seriesVideos,
            session: session,
            defaults: defaults
        )
        for (id, rating) in await malRatings {
            results[id, default: []].append(rating)
        }
        return results
    }

    private static func addonRatingsForEpisodes(
        episodeIds: [String],
        seriesType: String,
        manifestURLs: [URL]?,
        seriesVideos: [NuvioVideo]?,
        session: URLSession,
        defaults: UserDefaults
    ) async -> [String: [NuvioExternalRating]] {
        guard !episodeIds.isEmpty else { return [:] }

        var missing: [String] = []
        var results: [String: [NuvioExternalRating]] = [:]

        for id in episodeIds {
            let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanId.isEmpty else { continue }
            let cacheKey = episodeRatingsCacheKey(for: cleanId, seriesVideos: seriesVideos, defaults: defaults)
            if let cached = await AddonEpisodeRatingsCache.shared.cachedRatings(for: cacheKey) {
                results[cleanId] = cached
            } else {
                missing.append(cleanId)
            }
        }

        guard !missing.isEmpty else { return results }

        // Pre-warm SeriesGraph cache for parent series IDs to resolve in one single batch HTTP call
        var parentIds = Set<String>()
        // (AniList episodes are asked by their IMDb episode one by one, see `addonRatingsForEpisode`.)
        for id in missing where !AniListMetaBuilder.isAniListID(id) && !AnimeSource.isOtherSourceTitle(id) {
            let parts = id.split(separator: ":")
            if parts.count >= 3 {
                parentIds.insert(String(parts[0]))
            }
        }
        for parentId in parentIds {
            if let tmdbId = await SeriesGraphRatingsService.shared.resolveTmdbId(forParentId: parentId, session: session) {
                _ = await SeriesGraphRatingsService.shared.fetchRatings(forTmdbId: tmdbId, session: session)
            }
        }

        await withTaskGroup(of: (String, [NuvioExternalRating]).self) { group in
            for id in missing {
                group.addTask {
                    let ratings = await addonRatingsForEpisode(
                        episodeId: id,
                        seriesType: seriesType,
                        manifestURLs: manifestURLs,
                        seriesVideos: seriesVideos,
                        session: session,
                        defaults: defaults
                    )
                    return (id, ratings)
                }
            }
            for await (id, ratings) in group {
                results[id] = ratings
            }
        }

        return results
    }

    static func parseEpisodeIdentifier(_ id: String) -> (parentId: String, tmdbId: Int?, season: Int, episode: Int)? {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        let parts = clean.split(separator: ":")
        if parts.count >= 4, parts[0].lowercased() == "tmdb",
           let tmdbId = Int(parts[1]),
           let season = Int(parts[2]),
           let episode = Int(parts[3]) {
            return ("tmdb:\(tmdbId)", tmdbId, season, episode)
        }
        if parts.count >= 3,
           let season = Int(parts[1]),
           let episode = Int(parts[2]) {
            let parentId = String(parts[0])
            let directTmdb = Int(parentId)
            return (parentId, directTmdb, season, episode)
        }
        return nil
    }

    static func fetchTmdbEpisodeRating(
        forEpisodeIdentifier id: String,
        session: URLSession = .shared,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> Double? {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = parseEpisodeIdentifier(clean) else { return nil }

        let tmdbId: Int
        if let direct = parsed.tmdbId {
            tmdbId = direct
        } else if let resolved = await SeriesGraphRatingsService.shared.resolveTmdbId(forParentId: parsed.parentId, session: session) {
            tmdbId = resolved
        } else {
            return nil
        }

        return await TmdbDetailsService.fetchEpisodeRating(
            tmdbId: tmdbId,
            season: parsed.season,
            episode: parsed.episode,
            session: session,
            defaults: defaults
        )
    }

    static func fetchRatingsFromAddon(
        manifestURL: URL,
        manifest: AddonRatingsManifest,
        type: String,
        id: String,
        session: URLSession = .shared,
        defaults: UserDefaults = ProfileSettings.current,
        episodesOnly: Bool = false
    ) async -> [NuvioExternalRating] {
        guard let endpointURL = AddonTransportUrls.buildResourceURL(
            manifestURL: manifestURL,
            resource: "ratings",
            type: type,
            id: id
        ) else { return [] }

        var request = URLRequest(url: endpointURL)
        request.timeoutInterval = 8
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return []
            }
            let payload = try JSONDecoder().decode(AddonRatingsResponse.self, from: data)
            guard let items = payload.ratings, !items.isEmpty else { return [] }

            let sourceLookup = Dictionary(
                (manifest.ratingSources ?? []).map { (normalizedSourceKey($0.source), $0) },
                uniquingKeysWith: { first, _ in first }
            )

            var results: [NuvioExternalRating] = []
            for item in items {
                let lower = normalizedSourceKey(item.source)
                // Anti-spoofing: prevent overriding built-in providers
                guard !builtInProviders.contains(lower) else { continue }
                // User disabled toggle check
                guard isSourceEnabled(item.source, defaults: defaults) else { continue }

                let declared = sourceLookup[lower]
                if episodesOnly {
                    guard declared?.episodes == true else { continue }
                }

                let displayName = declared?.name ?? item.source
                let manifestIcon = declared?.icon
                let overrideIcon = iconOverride(for: item.source, defaults: defaults)
                let effectiveIcon = (overrideIcon?.isEmpty == false) ? overrideIcon : manifestIcon
                let max = declared?.max

                results.append(
                    NuvioExternalRating(
                        source: item.source,
                        value: item.value,
                        url: item.url,
                        name: displayName,
                        iconUrl: effectiveIcon,
                        max: max
                    )
                )
            }
            return results
        } catch {
            return []
        }
    }

    // MARK: - Home Hero Rating Source & Resolution

    /// Hero rating source that shows the full Details ratings row (icons, up
    /// to five providers) instead of a single "IMDb 7.4" label.
    static let heroAllRatingsSource = "all"

    /// Computed so the "All" label follows an in-app language change.
    static var builtInHeroRatingSources: [HeroRatingSourceOption] {
        [
            HeroRatingSourceOption(
                id: heroAllRatingsSource,
                displayName: L10n.string("tvos_layout_hero_rating_all", fallback: "All (as in Details)"),
                addonName: nil
            ),
            HeroRatingSourceOption(id: "imdb", displayName: "IMDb", addonName: nil),
            HeroRatingSourceOption(id: "tmdb", displayName: "TMDB", addonName: nil),
            HeroRatingSourceOption(id: "tomatoes", displayName: "Rotten Tomatoes", addonName: nil),
            HeroRatingSourceOption(id: "metacritic", displayName: "Metacritic", addonName: nil),
            HeroRatingSourceOption(id: "trakt", displayName: "Trakt", addonName: nil),
            HeroRatingSourceOption(id: "letterboxd", displayName: "Letterboxd", addonName: nil),
            HeroRatingSourceOption(id: "audience", displayName: "Audience Score", addonName: nil),
            HeroRatingSourceOption(id: "myanimelist", displayName: "MyAnimeList", addonName: nil),
            HeroRatingSourceOption(id: AniListMetaBuilder.ratingSource, displayName: "AniList", addonName: nil),
            HeroRatingSourceOption(id: AniListMetaBuilder.kitsuRatingSource, displayName: "Kitsu", addonName: nil),
            HeroRatingSourceOption(id: "tvdb", displayName: "TVDB", addonName: nil)
        ]
    }

    static func availableHeroRatingSources(
        defaults: UserDefaults = ProfileSettings.current
    ) async -> [HeroRatingSourceOption] {
        var options = builtInHeroRatingSources
        let addonSources = await availableRatingSources(defaults: defaults)
        for addon in addonSources {
            let id = addon.source.lowercased()
            if !options.contains(where: { $0.id == id }) {
                options.append(
                    HeroRatingSourceOption(
                        id: id,
                        displayName: addon.name,
                        addonName: addon.addonName
                    )
                )
            }
        }
        return options
    }

    static func heroRatingDisplayName(for sourceId: String, customName: String? = nil) -> String {
        switch sourceId.lowercased() {
        case "imdb": return "IMDb"
        case "tmdb": return "TMDB"
        case "tomatoes", "rotten_tomatoes": return "Rotten Tomatoes"
        case "metacritic": return "Metacritic"
        case "trakt": return "Trakt"
        case "letterboxd": return "Letterboxd"
        case "audience": return "Audience"
        case "myanimelist", "mal": return "MAL"
        case AniListMetaBuilder.ratingSource: return "AniList"
        case AniListMetaBuilder.kitsuRatingSource: return "Kitsu"
        case "tvdb": return "TVDB"
        default: return customName ?? sourceId.capitalized
        }
    }

    static func heroRatingString(
        for meta: NuvioMeta,
        source: String,
        ratings: [NuvioExternalRating]? = nil
    ) -> String? {
        let cleanSource = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedRatings = (ratings ?? meta.externalRatings ?? []).filter(isDisplayableRating)

        let validMetaRating = meta.rating.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }

        if cleanSource.isEmpty || cleanSource == "imdb" {
            if let match = resolvedRatings.first(where: { $0.source.lowercased() == "imdb" }) {
                return "IMDb \(formatRating(value: match.value, max: match.max))"
            }
            return validMetaRating.map { String(format: "IMDb %.1f", $0) }
        }

        if let match = resolvedRatings.first(where: { isSourceMatch(requested: cleanSource, actual: $0.source) }) {
            let label = heroRatingDisplayName(for: match.source, customName: match.name)
            let formatted = formatRating(value: match.value, max: match.max)
            return "\(label) \(formatted)"
        }

        if cleanSource == "tmdb", let rating = validMetaRating, meta.tmdbId != nil, meta.imdbId == nil {
            return String(format: "TMDB %.1f", rating)
        }

        return validMetaRating.map { String(format: "IMDb %.1f", $0) }
    }

    static func heroEpisodeRatingString(
        for meta: NuvioMeta,
        video: NuvioVideo?,
        source: String,
        ratings: [NuvioExternalRating]? = nil
    ) -> String? {
        let cleanSource = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedRatings = (ratings ?? []).filter(isDisplayableRating)
        let episodeNumericRating = displayableEpisodeIMDbRating(from: video?.rating)

        if cleanSource.isEmpty || cleanSource == "imdb" {
            if let match = resolvedRatings.first(where: { $0.source.lowercased() == "imdb" }) {
                return "IMDb \(formatRating(value: match.value, max: match.max))"
            }
            if let rating = episodeNumericRating {
                return String(format: "IMDb %.1f", rating)
            }
            return heroRatingString(for: meta, source: source, ratings: nil)
        }

        if let match = resolvedRatings.first(where: { isSourceMatch(requested: cleanSource, actual: $0.source) }) {
            let label = heroRatingDisplayName(for: match.source, customName: match.name)
            let formatted = formatRating(value: match.value, max: match.max)
            return "\(label) \(formatted)"
        }

        if let rating = episodeNumericRating {
            return String(format: "IMDb %.1f", rating)
        }

        return heroRatingString(for: meta, source: source, ratings: nil)
    }

    static func displayableEpisodeIMDbRating(from raw: String?) -> Double? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let parsed = Double(raw),
              parsed.isFinite,
              parsed > 0 else { return nil }
        return parsed
    }

    static func sampleRatingString(for source: String) -> String {
        switch source.lowercased() {
        case heroAllRatingsSource: return "IMDb 8.6  ·  TMDB 86  ·  RT 92%"
        case "tmdb": return "TMDB 8.6"
        case "tomatoes", "rotten_tomatoes": return "Rotten Tomatoes 92%"
        case "metacritic": return "Metacritic 79"
        case "trakt": return "Trakt 8.4"
        case "letterboxd": return "Letterboxd 4.2"
        case "audience": return "Audience 95%"
        case "myanimelist", "mal": return "MAL 8.7"
        case AniListMetaBuilder.ratingSource: return "AniList 84%"
        case AniListMetaBuilder.kitsuRatingSource: return "Kitsu 82%"
        case "tvdb": return "TVDB 8.8"
        case "csfd": return "ČSFD 86%"
        case "douban": return "Douban 8.4"
        case "kinopoisk": return "Кинопоиск 8.3"
        default:
            if source.lowercased() == "imdb" || source.isEmpty {
                return "IMDb 8.6"
            }
            return "\(heroRatingDisplayName(for: source)) 8.6"
        }
    }

    static func fetchHomeHeroRatings(
        for meta: NuvioMeta,
        defaults: UserDefaults = ProfileSettings.current
    ) async -> [NuvioExternalRating] {
        let key = homeHeroRatingsKey(for: meta)
        if let cached = HomeHeroRatingsCache.shared.cachedRatings(for: key) {
            return cached
        }

        // The hero, a prefetch of the next slide and Details can ask for the
        // same title at once; they share one request.
        let defaultsStore = SendableDefaultsStore(value: defaults)
        let combined = await HomeHeroRatingsCache.shared.load(key: key) {
            // AniList's score first (an AniList title's own, which Continue Watching doesn't
            // keep, or a Cinemeta anime's); MDBList and the add-ons ask about an AniList title
            // by the IMDb id it maps to.
            async let aniListRatingsTask = AniListService.ratings(for: meta)
            let asked = await AniListService.ratingsMeta(for: meta)
            async let addonRatingsTask = fetchRatings(forOptional: asked, defaults: defaultsStore.value)
            async let mdbRatingsTask = MdbListDetailsService.fetchRatings(forOptional: asked)
            let (addonRatings, mdbRatings, aniListRatings) = await (addonRatingsTask, mdbRatingsTask, aniListRatingsTask)

            var seen = Set<String>()
            return (aniListRatings + mdbRatings + addonRatings).filter { seen.insert($0.source.lowercased()).inserted }
        }
        return combined
    }

    /// A Home hero's rating cache is scoped to the active profile and the settings that affect
    /// which providers can contribute. Details and Top Shelf keep using their existing title-only
    /// cache through `fetchHomeHeroRatings`.
    static func heroRatingsConfigurationIdentity(
        defaults: UserDefaults = ProfileSettings.current,
        apiKeyOverride: String? = nil
    ) -> String {
        if let apiKeyOverride {
            return computeHeroRatingsConfigurationIdentity(defaults: defaults, apiKeyOverride: apiKeyOverride)
        }
        return HeroRatingsIdentityMemo.shared.value(
            defaults: defaults,
            profileID: ProfileSettings.activeProfileID ?? "default"
        ) {
            computeHeroRatingsConfigurationIdentity(defaults: defaults)
        }
    }

    /// Remembers `heroRatingsConfigurationIdentity` between settings changes.
    ///
    /// The identity copies the whole defaults domain (`dictionaryRepresentation`), filters and
    /// sorts it and hashes the result twice. The Home hero asks for it several times in one body
    /// pass (its cache key and its cached ratings, each twice) and again on every settle, on the
    /// main thread, in the frame the hero crossfades. The answer only changes when a setting, a
    /// provider credential or the active profile does, and each of those posts a notification.
    ///
    /// `UserDefaults.didChangeNotification` does not say which setting was written, so after one
    /// the ratings settings are read and compared before the whole domain is walked again.
    final class HeroRatingsIdentityMemo: @unchecked Sendable {
        static let shared = HeroRatingsIdentityMemo()

        /// Upper bound on how long an answer is reused without a look at the settings, for a change
        /// that posts nothing.
        private static let maximumAgeSeconds: TimeInterval = 5

        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var writes: UInt64 = 0
        private var entry: (
            defaults: ObjectIdentifier, profileID: String, generation: UInt64, writes: UInt64,
            settings: [String: Any], at: TimeInterval, value: String
        )?
        private var observers: [NSObjectProtocol] = []

        init() {
            let names: [Notification.Name] = [
                AddonRatingsService.ratingsConfigurationChangedNotification,
                ProviderCredentialStore.changedNotification,
                ProfileSettings.activeProfileChangedNotification
            ]
            // `queue: nil` runs the block on the posting thread, so the answer is dropped before
            // the code that changed the setting goes on to read the identity.
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.invalidate()
                }
            }
            observers.append(NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: nil
            ) { [weak self] _ in
                self?.noteWrite()
            })
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        func invalidate() {
            lock.lock()
            generation &+= 1
            entry = nil
            lock.unlock()
        }

        private func noteWrite() {
            lock.lock()
            writes &+= 1
            lock.unlock()
        }

        func value(defaults: UserDefaults, profileID: String, compute: () -> String) -> String {
            let store = ObjectIdentifier(defaults)
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            let startedAt = generation
            let startedWrites = writes
            var written: (settings: [String: Any], value: String)?
            if let entry, entry.defaults == store, entry.profileID == profileID, entry.generation == startedAt {
                if entry.writes != startedWrites {
                    written = (entry.settings, entry.value)
                } else if now - entry.at < Self.maximumAgeSeconds {
                    lock.unlock()
                    return entry.value
                }
            }
            lock.unlock()

            let settings = AddonRatingsService.heroRatingsSettings(in: defaults)
            let value: String
            if let written, ProfileSettingsSnapshot.areEqual(written.settings, settings) {
                value = written.value
            } else {
                // Computed outside the lock: reading a credential can migrate it, which posts a change.
                value = compute()
            }

            lock.lock()
            if generation == startedAt {
                entry = (store, profileID, startedAt, startedWrites, settings, now, value)
            }
            lock.unlock()
            return value
        }
    }

    private static let ratingPrefixes = [
        "nuvio.tv.settings.integrations.mdbList",
        "nuvio.tv.settings.integrations.aniList",
        "nuvio.tv.settings.integrations.mal",
        "nuvio.tv.settings.integrations.kitsu",
        "nuvio.tv.settings.integrations.tmdb"
    ]

    private static func isHeroRatingsSetting(_ key: String) -> Bool {
        key.hasPrefix(enabledKeyPrefix)
            || key.hasPrefix(iconOverrideKeyPrefix)
            || key == ratingOrderKey
            || key == SettingsKey.continueWatchingEpisodeRatings
            || key == SettingsKey.streamAddonManifestURL
            || key == SettingsKey.streamAddonManifestURLs
            || key == SettingsKey.streamAddonManifestStates
            || ratingPrefixes.contains(where: { key.hasPrefix($0) })
    }

    /// The ratings settings that can be written without `ratingsConfigurationChangedNotification`.
    /// The order, and a provider's switch and icon (their keys end with its name), are not in
    /// `SettingsKey.all`: only the setters above write them, and they post it.
    private static let heroRatingsSettingKeys = SettingsKey.all.filter(isHeroRatingsSetting)

    private static func heroRatingsSettings(in defaults: UserDefaults) -> [String: Any] {
        heroRatingsSettingKeys.reduce(into: [:]) { $0[$1] = defaults.object(forKey: $1) }
    }

    private static func computeHeroRatingsConfigurationIdentity(
        defaults: UserDefaults,
        apiKeyOverride: String? = nil
    ) -> String {
        let relevantSettings = defaults.dictionaryRepresentation()
            .filter { key, _ in key != SettingsKey.mdbListApiKey && isHeroRatingsSetting(key) }
            .sorted { $0.key < $1.key }
            .map { key, value in "\(key)=\(String(reflecting: value))" }

        // Keep credentials out of task/cache identifiers while still invalidating them when a key
        // changes. The final signature is a SHA-256 digest of the profile and relevant settings.
        let apiKey = apiKeyOverride ?? ProviderCredentialStore.string(forKey: SettingsKey.mdbListApiKey, in: defaults) ?? ""
        let apiKeyDigest = SHA256.hash(data: Data(apiKey.utf8)).map { String(format: "%02x", $0) }.joined()
        let profileID = ProfileSettings.activeProfileID ?? "default"
        let payload = (["profile=\(profileID)", "mdbListApiKey=\(apiKeyDigest)"] + relevantSettings)
            .joined(separator: "\n")
        return SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func heroRatingsCacheKey(
        for meta: NuvioMeta,
        defaults: UserDefaults = ProfileSettings.current,
        apiKeyOverride: String? = nil
    ) -> String {
        "\(homeHeroRatingsKey(for: meta))|hero:\(heroRatingsConfigurationIdentity(defaults: defaults, apiKeyOverride: apiKeyOverride))"
    }

    static func heroEpisodeRatingsCacheKey(
        for episodeID: String,
        defaults: UserDefaults = ProfileSettings.current
    ) -> String {
        "episode:\(episodeID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|hero:\(heroRatingsConfigurationIdentity(defaults: defaults))"
    }

    static func episodeVideosSignature(_ seriesVideos: [NuvioVideo]?) -> String {
        guard let seriesVideos, !seriesVideos.isEmpty else { return "" }
        var hasher = Hasher()
        hasher.combine(seriesVideos.count)
        for video in seriesVideos {
            hasher.combine(video.id)
            hasher.combine(video.season)
            hasher.combine(video.episode)
            hasher.combine(video.released)
        }
        return String(hasher.finalize(), radix: 16)
    }

    static func episodeRatingsCacheKey(
        for episodeID: String,
        seriesVideos: [NuvioVideo]?,
        defaults: UserDefaults = ProfileSettings.current
    ) -> String {
        let base = heroEpisodeRatingsCacheKey(for: episodeID, defaults: defaults)
        let signature = episodeVideosSignature(seriesVideos)
        guard !signature.isEmpty else { return base }
        return "\(base)|sv:\(signature)"
    }

    static func cachedHeroRatings(for meta: NuvioMeta, defaults: UserDefaults = ProfileSettings.current) -> [NuvioExternalRating]? {
        HomeHeroRatingsCache.shared.cachedRatings(for: heroRatingsCacheKey(for: meta, defaults: defaults))
    }

    static func fetchHeroRatings(
        for meta: NuvioMeta,
        defaults: UserDefaults = ProfileSettings.current,
        expectedProfileID: String? = nil
    ) async -> [NuvioExternalRating] {
        let activeProfileID = ProfileSettings.activeProfileID
        guard expectedProfileID == nil || expectedProfileID == activeProfileID else { return [] }
        guard isHomeHeroRatingsEnabled(defaults: defaults) else { return [] }
        let profileID = activeProfileID
        let configuration = heroRatingsConfigurationIdentity(defaults: defaults)
        guard ProfileSettings.activeProfileID == profileID else { return [] }
        let key = "\(homeHeroRatingsKey(for: meta))|hero:\(configuration)"
        let defaultsStore = SendableDefaultsStore(value: defaults)
        let contextIsCurrent: @Sendable () -> Bool = {
            ProfileSettings.activeProfileID == profileID
                && isHomeHeroRatingsEnabled(defaults: defaultsStore.value)
                && heroRatingsConfigurationIdentity(defaults: defaultsStore.value) == configuration
        }

        return await HomeHeroRatingsCache.shared.load(key: key, shouldCache: contextIsCurrent) {
            guard contextIsCurrent() else { return [] }
            async let aniListRatings = AniListService.ratings(for: meta)
            let askedMeta = await AniListService.ratingsMeta(for: meta)
            async let addonRatings = fetchRatings(forOptional: askedMeta, defaults: defaultsStore.value)
            async let mdbRatings = MdbListDetailsService.fetchRatings(forOptional: askedMeta)
            let (addons, mdblist, aniList) = await (addonRatings, mdbRatings, aniListRatings)
            guard contextIsCurrent() else { return [] }
            var seen = Set<String>()
            return (aniList + mdblist + addons).filter { seen.insert(normalizedSourceKey($0.source)).inserted }
        }
    }

    @discardableResult
    static func prefetchHeroRatings(
        for metas: [NuvioMeta],
        defaults: UserDefaults = ProfileSettings.current,
        maxConcurrent: Int = 2
    ) -> Task<Void, Never>? {
        guard isHomeHeroRatingsEnabled(defaults: defaults) else { return nil }
        let originatingProfileID = ProfileSettings.activeProfileID
        let defaultsStore = SendableDefaultsStore(value: defaults)
        var seen = Set<String>()
        let uncached = metas.filter { meta in
            let key = homeHeroRatingsKey(for: meta)
            return seen.insert(key).inserted
                && cachedHeroRatings(for: meta, defaults: defaults) == nil
        }
        guard !uncached.isEmpty else { return nil }
        let concurrencyLimit = max(1, maxConcurrent)
        return Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var iterator = uncached.makeIterator()
                func enqueueNext() {
                    guard !Task.isCancelled,
                          ProfileSettings.activeProfileID == originatingProfileID,
                          let meta = iterator.next() else { return }
                    group.addTask {
                        _ = await fetchHeroRatings(
                            for: meta,
                            defaults: defaultsStore.value,
                            expectedProfileID: originatingProfileID
                        )
                    }
                }
                for _ in 0..<min(concurrencyLimit, uncached.count) {
                    enqueueNext()
                }
                while await group.next() != nil {
                    enqueueNext()
                }
            }
        }
    }

    /// Prefetches row-level MDBList ratings via batched HTTP POST requests without
    /// querying per-title Stremio rating add-ons across entire rows.
    @discardableResult
    static func prefetchMDBListRowBatch(
        for metas: [NuvioMeta],
        defaults: UserDefaults = ProfileSettings.current
    ) -> Task<Void, Never>? {
        guard isHomeHeroRatingsEnabled(defaults: defaults), !metas.isEmpty else { return nil }
        let originatingProfileID = ProfileSettings.activeProfileID
        let defaultsStore = SendableDefaultsStore(value: defaults)
        return Task.detached(priority: .utility) {
            guard !Task.isCancelled,
                  ProfileSettings.activeProfileID == originatingProfileID else { return }
            await MdbListDetailsService.prefetchBatchRatings(
                for: metas,
                defaults: defaultsStore.value
            )
        }
    }

    static func isHomeHeroRatingsEnabled(defaults: UserDefaults = ProfileSettings.current) -> Bool {
        defaults.object(forKey: SettingsKey.homeHeroRatingsEnabled) == nil
            || defaults.bool(forKey: SettingsKey.homeHeroRatingsEnabled)
    }

    /// Cache key shared by the hero and Details for one title.
    static func homeHeroRatingsKey(for meta: NuvioMeta) -> String {
        // An AniList season has its own AniList score, though IMDb has one title for the show.
        if AnimeSource.isAnimeTitleID(meta.id) { return meta.id.lowercased() }
        return NuvioMeta.canonicalImdbID(from: meta.imdbId ?? meta.id) ?? meta.id
    }

    /// Ratings already fetched for this title, read synchronously so a view
    /// can show them in the same frame it switches to the title.
    static func cachedHomeHeroRatings(for meta: NuvioMeta) -> [NuvioExternalRating]? {
        HomeHeroRatingsCache.shared.cachedRatings(for: homeHeroRatingsKey(for: meta))
    }

    /// Details fetches the same providers; keep its result for the hero.
    static func storeHomeHeroRatings(_ ratings: [NuvioExternalRating], for meta: NuvioMeta) {
        guard !ratings.isEmpty else { return }
        var seen = Set<String>()
        let unique = ratings.filter { seen.insert($0.source.lowercased()).inserted }
        HomeHeroRatingsCache.shared.setRatings(unique, for: homeHeroRatingsKey(for: meta))
    }

    /// Warms the cache for titles about to be shown (the next hero slide).
    static func prefetchHomeHeroRatings(for metas: [NuvioMeta]) {
        for meta in metas where cachedHomeHeroRatings(for: meta) == nil {
            Task.detached(priority: .utility) {
                _ = await fetchHomeHeroRatings(for: meta)
            }
        }
    }

    static func heroShowsAllRatings(_ source: String) -> Bool {
        source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == heroAllRatingsSource
    }

    /// Whether the hero needs MDBList/add-on ratings for this title, beyond
    /// the IMDb score every catalog item carries.
    static func heroNeedsFetchedRatings(source: String, meta: NuvioMeta) -> Bool {
        let clean = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean == heroAllRatingsSource { return true }
        guard !clean.isEmpty, clean != "imdb" else { return false }
        return meta.externalRatings?.isEmpty ?? true
    }

    /// The ratings the hero's "All" row shows: fetched ones first, then any
    /// the catalog item carried, then the catalog IMDb score so the row is
    /// never empty while the rest load.
    private static func isDisplayableRating(_ rating: NuvioExternalRating) -> Bool {
        guard rating.value.isFinite else { return false }
        let source = normalizedSourceKey(rating.source)
        if source == "tomatoes" || source == "rotten_tomatoes" || source == "audience" || source == "metacritic" {
            return rating.value >= 0
        }
        return rating.value > 0
    }

    static func heroDisplayRatings(
        for meta: NuvioMeta,
        fetched: [NuvioExternalRating]?,
        defaults: UserDefaults = ProfileSettings.current
    ) -> [NuvioExternalRating] {
        var result: [NuvioExternalRating] = []
        var seen = Set<String>()
        func add(_ rating: NuvioExternalRating) {
            guard isDisplayableRating(rating),
                  seen.insert(normalizedSourceKey(rating.source)).inserted else { return }
            result.append(rating)
        }
        (fetched ?? []).forEach(add)
        (meta.externalRatings ?? []).forEach(add)
        if let imdb = meta.rating, imdb > 0 {
            add(NuvioExternalRating(source: MdbListDetailsService.providerIMDb, value: imdb, max: 10))
        }
        return filteredAndOrderedHeroRatings(result, defaults: defaults)
    }

    /// The ratings the title's page shows. The IMDb score a title brings itself stands in, as in
    /// the hero, when neither MDBList nor an add-on sends one.
    static func detailsDisplayRatings(
        for meta: NuvioMeta,
        defaults: UserDefaults = ProfileSettings.current
    ) -> [NuvioExternalRating] {
        let ratings = (meta.externalRatings ?? []).filter(isDisplayableRating)
        let imdb = MdbListDetailsService.providerIMDb
        guard let score = meta.rating, score.isFinite, score > 0,
              // Without an IMDb id the score is another site's, such as TMDB's or AniList's.
              !AniListMetaBuilder.isAniListID(meta.id), !AnimeSource.isOtherSourceTitle(meta.id),
              NuvioMeta.canonicalImdbID(from: meta.imdbId ?? meta.id) != nil,
              !ratings.contains(where: { normalizedSourceKey($0.source) == imdb }),
              isHeroRatingSourceEnabled(imdb, defaults: defaults) else { return ratings }
        return ratings + [NuvioExternalRating(source: imdb, value: score, max: 10)]
    }

    /// The ratings the hero's "All" row shows for an in-progress or upcoming episode.
    static func heroEpisodeDisplayRatings(
        for meta: NuvioMeta,
        video: NuvioVideo?,
        fetched: [NuvioExternalRating]?,
        fallbackRatings: [NuvioExternalRating]? = nil,
        choice: String? = nil,
        defaults: UserDefaults = ProfileSettings.current
    ) -> [NuvioExternalRating] {
        let selectedChoice = choice ?? episodeRatingsChoice(defaults: defaults)
        if selectedChoice == "None" {
            return heroDisplayRatings(for: meta, fetched: fallbackRatings, defaults: defaults)
        }

        var result: [NuvioExternalRating] = []
        var seen = Set<String>()
        func add(_ rating: NuvioExternalRating) {
            guard isDisplayableRating(rating),
                  seen.insert(normalizedSourceKey(rating.source)).inserted else { return }
            result.append(rating)
        }
        (fetched ?? []).forEach { rating in
            guard isDisplayableRating(rating) else { return }
            if rating.source.caseInsensitiveCompare(MdbListDetailsService.providerTMDB) == .orderedSame,
               rating.max == 10 {
                add(
                    NuvioExternalRating(
                        source: rating.source,
                        value: rating.value * 10,
                        url: rating.url,
                        name: rating.name,
                        iconUrl: rating.iconUrl,
                        max: 100
                    )
                )
            } else {
                add(rating)
            }
        }
        if let parsed = displayableEpisodeIMDbRating(from: video?.rating) {
            add(NuvioExternalRating(source: MdbListDetailsService.providerIMDb, value: parsed, max: 10))
        }
        var filtered = filteredAndOrderedHeroRatings(result, defaults: defaults)
        if selectedChoice == "TMDB" {
            filtered = filtered.filter { normalizedSourceKey($0.source) == "tmdb" }
        } else if selectedChoice == "IMDb" {
            filtered = filtered.filter { normalizedSourceKey($0.source) == "imdb" }
        }

        return filtered.isEmpty
            ? heroDisplayRatings(for: meta, fetched: fallbackRatings, defaults: defaults)
            : filtered
    }

    static func heroHasEnabledEpisodeRatings(
        video: NuvioVideo?,
        fetched: [NuvioExternalRating]?,
        choice: String? = nil,
        defaults: UserDefaults = ProfileSettings.current
    ) -> Bool {
        let selectedChoice = choice ?? episodeRatingsChoice(defaults: defaults)
        guard selectedChoice != "None" else { return false }

        var episodeRatings = (fetched ?? []).filter(isDisplayableRating)
        if let parsed = displayableEpisodeIMDbRating(from: video?.rating) {
            episodeRatings.append(NuvioExternalRating(source: MdbListDetailsService.providerIMDb, value: parsed, max: 10))
        }
        var filtered = filteredAndOrderedHeroRatings(episodeRatings, defaults: defaults)
        if selectedChoice == "TMDB" {
            filtered = filtered.filter { normalizedSourceKey($0.source) == "tmdb" }
        } else if selectedChoice == "IMDb" {
            filtered = filtered.filter { normalizedSourceKey($0.source) == "imdb" }
        }
        return !filtered.isEmpty
    }

    /// The ratings an episode card shows: those of the sources on in Settings → Ratings, as for
    /// the hero's ratings (an add-on or a cache can still hold others).
    static func episodeCardRatings(
        _ ratings: [NuvioExternalRating],
        defaults: UserDefaults = ProfileSettings.current
    ) -> [NuvioExternalRating] {
        ratings.filter { isDisplayableRating($0) && isHeroRatingSourceEnabled($0.source, defaults: defaults) }
    }

    static func filteredAndOrderedHeroRatings(
        _ ratings: [NuvioExternalRating],
        defaults: UserDefaults = ProfileSettings.current
    ) -> [NuvioExternalRating] {
        let enabled = ratings.filter { isHeroRatingSourceEnabled($0.source, defaults: defaults) }
        return sortRatings(enabled, by: { $0.source }, defaults: defaults)
    }

    static func isHeroRatingSourceEnabled(_ source: String, defaults: UserDefaults = ProfileSettings.current) -> Bool {
        let raw = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalized = normalizedSourceKey(raw)
        let mdblistSettings: [String: String] = [
            MdbListDetailsService.providerIMDb: SettingsKey.mdbListUseImdb,
            MdbListDetailsService.providerTMDB: SettingsKey.mdbListUseTmdb,
            MdbListDetailsService.providerTomatoes: SettingsKey.mdbListUseTomatoes,
            MdbListDetailsService.providerMetacritic: SettingsKey.mdbListUseMetacritic,
            MdbListDetailsService.providerTrakt: SettingsKey.mdbListUseTrakt,
            MdbListDetailsService.providerLetterboxd: SettingsKey.mdbListUseLetterboxd,
            MdbListDetailsService.providerAudience: SettingsKey.mdbListUseAudience,
            MdbListDetailsService.providerMyAnimeList: SettingsKey.mdbListUseMyAnimeList,
            MdbListDetailsService.providerTVDB: SettingsKey.mdbListUseTvdb
        ]
        if raw == MALEpisodeRatings.source {
            let malEpisodesEnabled = defaults.object(forKey: SettingsKey.malEpisodeRatings) == nil
                ? MALSettings.isEnabled(in: defaults)
                : defaults.bool(forKey: SettingsKey.malEpisodeRatings)
            guard malEpisodesEnabled else { return false }
        }
        if normalized == AniListMetaBuilder.ratingSource {
            let scoreEnabled = defaults.object(forKey: SettingsKey.aniListScore) == nil
                ? AniListSettings.isEnabled(in: defaults)
                : defaults.bool(forKey: SettingsKey.aniListScore)
            return scoreEnabled && isSourceEnabled(normalized, defaults: defaults)
        }
        if normalized == AniListMetaBuilder.kitsuRatingSource {
            return KitsuSettings.showsScore(in: defaults) && isSourceEnabled(normalized, defaults: defaults)
        }
        guard isSourceEnabled(normalized, defaults: defaults) else { return false }
        if let key = mdblistSettings[normalized] {
            return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
        }
        return true
    }

    private static func isSourceMatch(requested: String, actual: String) -> Bool {
        let req = requested.lowercased()
        let act = actual.lowercased()
        if req == act { return true }
        if (req == "myanimelist" || req == "mal") && (act == "myanimelist" || act == "mal") { return true }
        if (req == "tomatoes" || req == "rotten_tomatoes") && (act == "tomatoes" || act == "rotten_tomatoes") { return true }
        return false
    }
}

/// An option representing a rating source selectable for the Home hero info.
struct HeroRatingSourceOption: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let addonName: String?

    var selectionLabel: String {
        if let addonName, !addonName.isEmpty {
            return "\(displayName) (\(addonName))"
        }
        return displayName
    }
}

/// Thread-safe in-memory cache for Home Hero external ratings, shared with
/// Details. A lock instead of an actor so views read it synchronously while
/// they render; entries expire so scores do not go stale over a long session.
final class HomeHeroRatingsCache: @unchecked Sendable {
    static let shared = HomeHeroRatingsCache()

    private static let timeToLive: TimeInterval = 30 * 60
    /// A title with no ratings may simply have hit a timeout; retry sooner.
    private static let emptyTimeToLive: TimeInterval = 2 * 60
    private static let maxEntries = 400

    private struct Entry {
        let ratings: [NuvioExternalRating]
        let storedAt: Date
    }

    private let lock = NSLock()
    private var cache: [String: Entry] = [:]
    private var inFlight: [String: Task<[NuvioExternalRating], Never>] = [:]

    func cachedRatings(for key: String) -> [NuvioExternalRating]? {
        let key = key.lowercased()
        return lock.withLock {
            guard let entry = cache[key] else { return nil }
            let lifetime = entry.ratings.isEmpty ? Self.emptyTimeToLive : Self.timeToLive
            guard Date().timeIntervalSince(entry.storedAt) < lifetime else {
                cache[key] = nil
                return nil
            }
            return entry.ratings
        }
    }

    func setRatings(_ ratings: [NuvioExternalRating], for key: String) {
        let key = key.lowercased()
        lock.withLock {
            if cache[key] == nil, cache.count >= Self.maxEntries {
                // Drop the oldest quarter rather than one entry per insert.
                let oldest = cache.sorted { $0.value.storedAt < $1.value.storedAt }
                    .prefix(Self.maxEntries / 4)
                    .map(\.key)
                oldest.forEach { cache[$0] = nil }
            }
            cache[key] = Entry(ratings: ratings, storedAt: Date())
        }
    }

    /// Runs `fetch` once per key at a time; later callers wait for the same
    /// result. The result is stored before anyone is answered.
    func load(
        key: String,
        shouldCache: @escaping @Sendable () -> Bool = { true },
        fetch: @escaping @Sendable () async -> [NuvioExternalRating]
    ) async -> [NuvioExternalRating] {
        let key = key.lowercased()
        let task: Task<[NuvioExternalRating], Never> = lock.withLock {
            if let existing = inFlight[key] { return existing }
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> [NuvioExternalRating] in
                let ratings = await fetch()
                self?.finish(key: key, ratings: ratings, shouldCache: shouldCache())
                return ratings
            }
            inFlight[key] = task
            return task
        }
        return await task.value
    }

    private func finish(key: String, ratings: [NuvioExternalRating], shouldCache: Bool) {
        if shouldCache { setRatings(ratings, for: key) }
        lock.withLock { inFlight[key] = nil }
    }

    func clear() {
        lock.withLock { cache.removeAll() }
    }
}

private extension Dictionary {
    /// Drops the entries past `lifetime`, then the oldest one when a write went over `limit`.
    mutating func trimAfterWrite(limit: Int, lifetime: TimeInterval, now: Date, storedAt: KeyPath<Value, Date>) {
        for (key, entry) in self where now.timeIntervalSince(entry[keyPath: storedAt]) >= lifetime {
            self[key] = nil
        }
        if count > limit, let oldest = self.min(by: { $0.value[keyPath: storedAt] < $1.value[keyPath: storedAt] }) {
            self[oldest.key] = nil
        }
    }
}

/// Thread-safe in-memory cache for per-episode external ratings. Bounded, and
/// entries expire as in `HomeHeroRatingsCache`: a long session opens many series.
actor AddonEpisodeRatingsCache {
    static let shared = AddonEpisodeRatingsCache()

    private struct Entry {
        let ratings: [NuvioExternalRating]
        let storedAt: Date
    }

    private var cache: [String: Entry] = [:]
    private let limit: Int
    private let timeToLive: TimeInterval = 30 * 60

    init(limit: Int = 1_000) {
        self.limit = limit
    }

    func cachedRatings(for episodeId: String, now: Date = Date()) -> [NuvioExternalRating]? {
        guard let entry = cache[episodeId.lowercased()],
              now.timeIntervalSince(entry.storedAt) < timeToLive else { return nil }
        return entry.ratings
    }

    func setRatings(_ ratings: [NuvioExternalRating], for episodeId: String, now: Date = Date()) {
        cache[episodeId.lowercased()] = Entry(ratings: ratings, storedAt: now)
        cache.trimAfterWrite(limit: limit, lifetime: timeToLive, now: now, storedAt: \.storedAt)
    }

    func clear() {
        cache.removeAll()
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - SeriesGraph Ratings

struct SeriesGraphEpisodeRating: Sendable, Equatable {
    let season: Int
    let episode: Int
    let rating: Double
    let voteCount: Int?
    let imdbEpisodeId: String?
    let title: String?
    let airDate: String?

    init(
        season: Int,
        episode: Int,
        rating: Double,
        voteCount: Int? = nil,
        imdbEpisodeId: String? = nil,
        title: String? = nil,
        airDate: String? = nil
    ) {
        self.season = season
        self.episode = episode
        self.rating = rating
        self.voteCount = voteCount
        self.imdbEpisodeId = imdbEpisodeId
        self.title = title
        self.airDate = airDate
    }
}

/// Aligns SeriesGraph episode ratings to add-on episode entries when season
/// numbering differs (for example split anime seasons). Mirrors Android TV's
/// `EpisodeRatingsAlignment`, preferring air-date (±1 day) matching before
/// falling back to aired-count order.
enum SeriesGraphEpisodeRatingsAlignment {
    static func align(
        videos: [NuvioVideo],
        ratings: [String: SeriesGraphEpisodeRating],
        today: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [String: SeriesGraphEpisodeRating] {
        let validRatings = ratings.filter { $0.value.rating.isFinite && $0.value.rating > 0 }
        guard !videos.isEmpty, !validRatings.isEmpty else { return validRatings }

        let videoRegular = deduplicatedRegular(
            videos.filter { $0.season > 0 }.map {
                (season: $0.season, episode: $0.episode, day: parseAirDay($0.released))
            }
        )
        let externalRegular = deduplicatedRegularRatings(validRatings.values.filter { $0.season > 0 })

        if videoRegular.isEmpty || externalRegular.isEmpty {
            return validRatings
        }
        if Set(videoRegular.map(\.season)) == Set(externalRegular.map(\.rating.season)) {
            return validRatings
        }

        var aligned: [String: SeriesGraphEpisodeRating] = [:]
        for (key, value) in validRatings where value.season == 0 {
            aligned[key] = value
        }
        var matchedVideoKeys = Set<String>()
        var matchedExternalKeys = Set<String>()

        let videosByDay = Dictionary(grouping: videoRegular.compactMap { entry -> (Int, (season: Int, episode: Int, day: Int?))? in
            guard let day = entry.day else { return nil }
            return (day, entry)
        }, by: \.0).mapValues { $0.map(\.1) }

        let externalByDay = Dictionary(grouping: externalRegular.compactMap { entry -> (Int, (rating: SeriesGraphEpisodeRating, day: Int?))? in
            guard let day = entry.day else { return nil }
            return (day, entry)
        }, by: \.0).mapValues { $0.map(\.1) }

        if !videosByDay.isEmpty, !externalByDay.isEmpty {
            var claimedExternalDays = Set<Int>()
            var unmatchedVideoDays: [Int] = []

            // Exact-day matches take priority so a ±1 day neighbor can never steal them.
            for day in videosByDay.keys.sorted() {
                guard let sameDayVideos = videosByDay[day] else { continue }
                if let sameDayExternal = externalByDay[day],
                   sameDayExternal.count == sameDayVideos.count {
                    claimedExternalDays.insert(day)
                    for (video, external) in zip(sameDayVideos, sameDayExternal) {
                        let videoKey = "\(video.season):\(video.episode)"
                        aligned[videoKey] = external.rating
                        matchedVideoKeys.insert(videoKey)
                        matchedExternalKeys.insert(episodeKey(external.rating))
                    }
                } else {
                    unmatchedVideoDays.append(day)
                }
            }

            for day in unmatchedVideoDays {
                guard let sameDayVideos = videosByDay[day],
                      let matchedDay = [day - 1, day + 1].first(where: { candidate in
                          !claimedExternalDays.contains(candidate)
                              && externalByDay[candidate]?.count == sameDayVideos.count
                      }),
                      let sameDayExternal = externalByDay[matchedDay] else {
                    continue
                }
                claimedExternalDays.insert(matchedDay)
                for (video, external) in zip(sameDayVideos, sameDayExternal) {
                    let videoKey = "\(video.season):\(video.episode)"
                    aligned[videoKey] = external.rating
                    matchedVideoKeys.insert(videoKey)
                    matchedExternalKeys.insert(episodeKey(external.rating))
                }
            }
        }

        // Keep direct season/episode matches when dates are absent or agree. A
        // known date conflict is evidence against using the same key after a
        // season-number shift, so it cannot be rescued by order-based fallback.
        let videosByKey = Dictionary(uniqueKeysWithValues: videoRegular.map {
            ("\($0.season):\($0.episode)", $0)
        })
        for external in externalRegular where !matchedExternalKeys.contains(episodeKey(external.rating)) {
            let key = episodeKey(external.rating)
            guard !matchedVideoKeys.contains(key),
                  let video = videosByKey[key],
                  datesAreCompatible(video.day, external.day) else { continue }
            aligned[key] = external.rating
            matchedVideoKeys.insert(key)
            matchedExternalKeys.insert(key)
        }

        // Exact and ±1 day matches claim their entries first. For the remaining
        // aired episodes, order is safe only when counts line up and no pair has
        // two known, conflicting dates. Unknown dates can then fill the gaps.
        let todayDay = calendarDay(from: today, timeZone: timeZone)
        let airedVideos = videoRegular.filter {
            !matchedVideoKeys.contains("\($0.season):\($0.episode)") && ($0.day == nil || $0.day! <= todayDay)
        }
        let airedExternal = externalRegular.filter {
            !matchedExternalKeys.contains(episodeKey($0.rating)) && ($0.day == nil || $0.day! <= todayDay)
        }
        if !airedVideos.isEmpty, airedVideos.count == airedExternal.count {
            for (video, external) in zip(airedVideos, airedExternal) {
                guard datesAreCompatible(video.day, external.day) else { continue }
                let videoKey = "\(video.season):\(video.episode)"
                aligned[videoKey] = external.rating
                matchedVideoKeys.insert(videoKey)
                matchedExternalKeys.insert(episodeKey(external.rating))
            }
        }

        return aligned
    }

    private static func episodeKey(_ rating: SeriesGraphEpisodeRating) -> String {
        "\(rating.season):\(rating.episode)"
    }

    private static func datesAreCompatible(_ first: Int?, _ second: Int?) -> Bool {
        guard let first, let second else { return true }
        return abs(first - second) <= 1
    }

    private static func deduplicatedRegular(
        _ entries: [(season: Int, episode: Int, day: Int?)]
    ) -> [(season: Int, episode: Int, day: Int?)] {
        var seen = Set<String>()
        return entries
            .filter { seen.insert("\($0.season):\($0.episode)").inserted }
            .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
    }

    private static func deduplicatedRegularRatings(
        _ ratings: [SeriesGraphEpisodeRating]
    ) -> [(rating: SeriesGraphEpisodeRating, day: Int?)] {
        var seen = Set<String>()
        return ratings
            .filter { seen.insert("\($0.season):\($0.episode)").inserted }
            .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
            .map { (rating: $0, day: parseAirDay($0.airDate)) }
    }

    private static func parseAirDay(_ value: String?) -> Int? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), raw.count >= 10 else {
            return nil
        }
        let prefix = String(raw.prefix(10))
        let parts = prefix.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 0, (1...12).contains(parts[1]) else {
            return nil
        }
        let year = parts[0]
        let month = parts[1]
        let day = parts[2]
        let maxDay: Int
        switch month {
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = isLeap ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        guard (1...maxDay).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return nil }
        return Int(floor(date.timeIntervalSince1970 / 86_400))
    }

    private static func calendarDay(from date: Date, timeZone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let dayDate = utc.date(from: DateComponents(year: comps.year, month: comps.month, day: comps.day)) ?? date
        return Int(floor(dayDate.timeIntervalSince1970 / 86_400))
    }
}

actor SeriesGraphRatingsService {
    static let shared = SeriesGraphRatingsService()

    private struct CacheEntry {
        let ratingsBySeasonEpisode: [String: SeriesGraphEpisodeRating] // "season:episode"
        let ratingsByImdbId: [String: SeriesGraphEpisodeRating]        // "tt..."
        let timestamp: Date
    }

    private var cache: [Int: CacheEntry] = [:]
    private var inFlight: [Int: Task<[String: SeriesGraphEpisodeRating], Never>] = [:]
    private var imdbToTmdbCache: [String: Int] = [:]
    private let ttl: TimeInterval = 1800 // 30 minutes
    private let limit: Int

    /// - Parameter limit: series kept at once, each with the ratings of all its episodes.
    init(limit: Int = 50) {
        self.limit = limit
    }

    func cachedRating(forTmdbId tmdbId: Int, season: Int, episode: Int) -> SeriesGraphEpisodeRating? {
        guard let entry = cache[tmdbId],
              Date().timeIntervalSince(entry.timestamp) < ttl else { return nil }
        return entry.ratingsBySeasonEpisode["\(season):\(episode)"]
    }

    func cachedRatings(forTmdbId tmdbId: Int) -> [String: SeriesGraphEpisodeRating]? {
        guard let entry = cache[tmdbId],
              Date().timeIntervalSince(entry.timestamp) < ttl else { return nil }
        return entry.ratingsBySeasonEpisode
    }

    func setCachedRatings(_ ratings: [String: SeriesGraphEpisodeRating], forTmdbId tmdbId: Int, now: Date = Date()) {
        var byImdb: [String: SeriesGraphEpisodeRating] = [:]
        for rating in ratings.values {
            if let imdbId = rating.imdbEpisodeId?.lowercased(), !imdbId.isEmpty {
                byImdb[imdbId] = rating
            }
        }
        cache[tmdbId] = CacheEntry(
            ratingsBySeasonEpisode: ratings,
            ratingsByImdbId: byImdb,
            timestamp: now
        )
        cache.trimAfterWrite(limit: limit, lifetime: ttl, now: now, storedAt: \.timestamp)
    }

    func registerTmdbId(_ tmdbId: Int, forImdbId imdbId: String) {
        let clean = imdbId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, tmdbId > 0 else { return }
        imdbToTmdbCache[clean] = tmdbId
    }

    func resolveTmdbId(forParentId parentId: String, session: URLSession = .shared) async -> Int? {
        let clean = parentId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return nil }

        if clean.hasPrefix("tmdb:") {
            let stripped = clean.dropFirst(5)
            let idPart = stripped.split(separator: ":").first.map(String.init) ?? String(stripped)
            if let id = Int(idPart), id > 0 { return id }
        }

        if let direct = Int(clean), direct > 0 {
            return direct
        }

        let imdbId = clean.hasPrefix("tt") ? (clean.split(separator: ":").first.map(String.init) ?? clean) : clean
        guard imdbId.hasPrefix("tt") else { return nil }

        if let cached = imdbToTmdbCache[imdbId] {
            return cached
        }

        // Query Cinemeta meta endpoint which includes moviedb_id without needing an API key
        if let url = URL(string: "https://v3-cinemeta.strem.io/meta/series/\(imdbId).json") {
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            if let (data, response) = try? await session.data(for: request),
               let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let meta = json["meta"] as? [String: Any],
               let moviedbId = meta["moviedb_id"] as? Int, moviedbId > 0 {
                imdbToTmdbCache[imdbId] = moviedbId
                return moviedbId
            }
        }

        return nil
    }

    func resolveTmdbId(for meta: NuvioMeta, session: URLSession = .shared) async -> Int? {
        if let tmdbId = meta.tmdbId, tmdbId > 0 {
            if let imdb = meta.imdbId { registerTmdbId(tmdbId, forImdbId: imdb) }
            registerTmdbId(tmdbId, forImdbId: meta.id)
            return tmdbId
        }

        let parentId = meta.imdbId ?? meta.id
        let resolved = await resolveTmdbId(forParentId: parentId, session: session)
        if let resolved {
            if let imdb = meta.imdbId { registerTmdbId(resolved, forImdbId: imdb) }
            registerTmdbId(resolved, forImdbId: meta.id)
        }
        return resolved
    }

    func fetchRatings(for meta: NuvioMeta, session: URLSession = .shared) async -> [String: SeriesGraphEpisodeRating] {
        guard meta.isSeries || NuvioMeta.isSeriesType(meta.type) else { return [:] }
        guard let tmdbId = await resolveTmdbId(for: meta, session: session) else { return [:] }
        return await fetchRatings(forTmdbId: tmdbId, session: session)
    }

    func fetchRatings(forTmdbId tmdbId: Int, session: URLSession = .shared) async -> [String: SeriesGraphEpisodeRating] {
        if let entry = cache[tmdbId], Date().timeIntervalSince(entry.timestamp) < ttl {
            return entry.ratingsBySeasonEpisode
        }

        if let running = inFlight[tmdbId] {
            return await running.value
        }

        let task = Task<[String: SeriesGraphEpisodeRating], Never> {
            defer {
                self.clearInFlight(tmdbId)
            }
            guard let url = URL(string: "https://seriesgraph.com/api/shows/\(tmdbId)/season-ratings") else {
                return [:]
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return [:]
            }
            guard let seasons = try? JSONDecoder().decode([SeriesGraphSeasonResponse].self, from: data) else {
                return [:]
            }

            var bySE: [String: SeriesGraphEpisodeRating] = [:]
            var byImdb: [String: SeriesGraphEpisodeRating] = [:]

            for season in seasons {
                for ep in season.episodes ?? [] {
                    guard let s = ep.seasonNumber ?? season.seasonNumber,
                          let e = ep.episodeNumber,
                          let rating = ep.resolvedRating else { continue }
                    let item = SeriesGraphEpisodeRating(
                        season: s,
                        episode: e,
                        rating: rating,
                        voteCount: ep.resolvedVotes,
                        imdbEpisodeId: ep.tconst,
                        title: ep.name,
                        airDate: ep.airDate
                    )
                    bySE["\(s):\(e)"] = item
                    if let tconst = ep.tconst?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !tconst.isEmpty {
                        byImdb[tconst] = item
                    }
                }
            }

            self.cache[tmdbId] = CacheEntry(
                ratingsBySeasonEpisode: bySE,
                ratingsByImdbId: byImdb,
                timestamp: Date()
            )
            self.cache.trimAfterWrite(limit: self.limit, lifetime: self.ttl, now: Date(), storedAt: \.timestamp)
            return bySE
        }

        inFlight[tmdbId] = task
        return await task.value
    }

    func rating(
        forEpisodeIdentifier id: String,
        seriesVideos: [NuvioVideo]? = nil,
        session: URLSession = .shared
    ) async -> SeriesGraphEpisodeRating? {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        if let parsed = AddonRatingsService.parseEpisodeIdentifier(clean) {
            let tmdbId: Int?
            if let direct = parsed.tmdbId {
                tmdbId = direct
            } else {
                tmdbId = await resolveTmdbId(forParentId: parsed.parentId, session: session)
            }
            if let tmdbId {
                let showRatings = await fetchRatings(forTmdbId: tmdbId, session: session)
                let lookupRatings = (seriesVideos?.isEmpty == false)
                    ? SeriesGraphEpisodeRatingsAlignment.align(videos: seriesVideos!, ratings: showRatings)
                    : showRatings
                if let match = lookupRatings["\(parsed.season):\(parsed.episode)"] {
                    return match
                }
            }
        }

        // Direct IMDb episode ID lookup (e.g. "tt23134204")
        let lower = clean.lowercased()
        for entry in cache.values {
            if let match = entry.ratingsByImdbId[lower] {
                return match
            }
        }
        return nil
    }

    private func clearInFlight(_ tmdbId: Int) {
        inFlight[tmdbId] = nil
    }

    func clear() {
        cache.removeAll()
        inFlight.removeAll()
        imdbToTmdbCache.removeAll()
    }
}

private struct SeriesGraphSeasonResponse: Decodable, Sendable {
    let seasonNumber: Int?
    let episodes: [SeriesGraphEpisodeItem]?

    enum CodingKeys: String, CodingKey {
        case seasonNumber = "season_number"
        case episodes
    }
}

private struct SeriesGraphEpisodeItem: Decodable, Sendable {
    let voteAverage: Double?
    let numVotes: Int?
    let episodeNumber: Int?
    let name: String?
    let seasonNumber: Int?
    let tconst: String?
    let imdbRating: Double?
    let imdbVotes: Int?
    let airDate: String?

    enum CodingKeys: String, CodingKey {
        case voteAverage = "vote_average"
        case numVotes = "num_votes"
        case episodeNumber = "episode_number"
        case name
        case seasonNumber = "season_number"
        case tconst
        case imdbRating = "imdb_rating"
        case imdbVotes = "imdb_votes"
        case airDate = "air_date"
    }

    var resolvedRating: Double? {
        if let v = voteAverage, v > 0 { return v }
        if let v = imdbRating, v > 0 { return v }
        return nil
    }

    var resolvedVotes: Int? {
        numVotes ?? imdbVotes
    }
}


