import Foundation

/// Reads and writes the authenticated user's personal Simkl ratings (1–10) for movies, shows, and anime.
@MainActor
enum SimklRatingsService {
    static let changedNotification = Notification.Name("nuvio.tv.simkl.ratings.changed")
    private static let cacheLifetime: TimeInterval = 300

    struct UserRatingEntry: Equatable, Sendable {
        let rating: Int
        let ids: SimklSyncIDs
    }

    private struct RatingSnapshot {
        let entries: [UserRatingEntry]
        let fetchedAt: Date
    }

    private static var cachedSnapshots: [String: RatingSnapshot] = [:]

    static func canRate(_ meta: NuvioMeta) -> Bool {
        !isEpisode(meta.type) && simklSyncIDs(for: meta) != nil
    }

    nonisolated static func invalidateCache() {
        Task { @MainActor in
            cachedSnapshots.removeAll()
        }
    }

    static func invalidate(
        store: UserDefaults = ProfileSettings.current,
        profileScope: String? = nil
    ) {
        let scope = profileScope ?? SimklRuntimeSession.profileScope()
        let prefix = "\(ObjectIdentifier(store)):\(scope):"
        cachedSnapshots.keys
            .filter { $0.hasPrefix(prefix) }
            .forEach { cachedSnapshots.removeValue(forKey: $0) }
    }

    static func fetchRating(
        for meta: NuvioMeta,
        store: UserDefaults = ProfileSettings.current,
        client: SimklAPIClient = SimklAPIClient(),
        tokenStorage: SimklTokenStorage = SimklKeychainTokenStorage(),
        profileScope: String? = nil
    ) async -> Int? {
        guard !isEpisode(meta.type),
              let ids = simklSyncIDs(for: meta),
              let authorized = SimklAuthorizedClient(
                store: store,
                client: client,
                tokenStorage: tokenStorage,
                profileScope: profileScope
              ) else {
            return nil
        }

        let isShow = meta.isSeries
        let key = cacheKey(store: store, scope: authorized.profileScope, isShow: isShow)

        let entries: [UserRatingEntry]
        if let cached = cachedSnapshots[key],
           Date().timeIntervalSince(cached.fetchedAt) < cacheLifetime {
            entries = cached.entries
        } else {
            var collected: [UserRatingEntry] = []
            if isShow {
                // Fetch shows first so an expired token triggers a single 401 refresh before anime.
                guard let showsPage = await authorized.getOptional(
                    SimklRatingsPayloadDecoder.self,
                    path: "sync/ratings/shows",
                    noContentValue: SimklRatingsPayloadDecoder(entries: [])
                ) else {
                    return nil
                }
                collected.append(contentsOf: showsPage.entries)
                guard authorized.isCurrentAuthorization(),
                      let animePage = await authorized.getOptional(
                        SimklRatingsPayloadDecoder.self,
                        path: "sync/ratings/anime",
                        noContentValue: SimklRatingsPayloadDecoder(entries: [])
                      ) else {
                    return nil
                }
                collected.append(contentsOf: animePage.entries)
            } else {
                guard let moviesPage = await authorized.getOptional(
                    SimklRatingsPayloadDecoder.self,
                    path: "sync/ratings/movies",
                    noContentValue: SimklRatingsPayloadDecoder(entries: [])
                ) else {
                    return nil
                }
                collected.append(contentsOf: moviesPage.entries)
            }
            guard authorized.isCurrentAuthorization() else { return nil }
            cachedSnapshots[key] = RatingSnapshot(entries: collected, fetchedAt: Date())
            entries = collected
        }

        return entries.first(where: { idsMatch(ids, $0.ids) })?.rating
    }

    static func setRating(
        _ meta: NuvioMeta,
        rating: Int?,
        store: UserDefaults = ProfileSettings.current,
        client: SimklAPIClient = SimklAPIClient(),
        tokenStorage: SimklTokenStorage = SimklKeychainTokenStorage(),
        profileScope: String? = nil
    ) async -> Bool {
        guard ProfileSettings.isActiveStore(store),
              rating == nil || (rating! >= 1 && rating! <= 10),
              !isEpisode(meta.type),
              let ids = simklSyncIDs(for: meta),
              let authorized = SimklAuthorizedClient(
                store: store,
                client: client,
                tokenStorage: tokenStorage,
                profileScope: profileScope
              ) else {
            return false
        }

        let isShow = meta.isSeries
        let item = SimklRatingWriteItemDTO(rating: rating, ids: ids)
        let body = SimklRatingWriteBodyDTO(
            movies: isShow ? nil : [item],
            shows: isShow ? [item] : nil
        )
        let path = rating == nil ? "sync/ratings/remove" : "sync/ratings"

        do {
            let result = try await authorized.postReturningBody(path: path, body: body)
            guard (200..<300).contains(result.status),
                  !writeResponseContainsNotFound(result.data),
                  authorized.isCurrentAuthorization() else {
                return false
            }
            let key = cacheKey(store: store, scope: authorized.profileScope, isShow: isShow)
            if let snapshot = cachedSnapshots[key] {
                var updated = snapshot.entries.filter { !idsMatch(ids, $0.ids) }
                if let rating {
                    updated.append(UserRatingEntry(rating: rating, ids: ids))
                }
                cachedSnapshots[key] = RatingSnapshot(entries: updated, fetchedAt: Date())
            } else if let rating {
                cachedSnapshots[key] = RatingSnapshot(
                    entries: [UserRatingEntry(rating: rating, ids: ids)],
                    fetchedAt: Date()
                )
            }
            NotificationCenter.default.post(name: changedNotification, object: nil)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Helpers & Parsing

    static func parseRatings(from data: Data) -> [UserRatingEntry] {
        (try? JSONDecoder().decode(SimklRatingsPayloadDecoder.self, from: data).entries) ?? []
    }

    static func writeResponseContainsNotFound(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let notFound = root["not_found"] as? [String: Any] else {
            return false
        }
        for key in ["movies", "shows", "anime"] {
            if let list = notFound[key] as? [Any], !list.isEmpty {
                return true
            }
        }
        return false
    }

    static func idsMatch(_ lhs: SimklSyncIDs, _ rhs: SimklSyncIDs) -> Bool {
        if let a = lhs.simkl, let b = rhs.simkl, a == b { return true }
        if let a = lhs.imdb, let b = rhs.imdb,
           NuvioMeta.canonicalImdbID(from: a) == NuvioMeta.canonicalImdbID(from: b) {
            return true
        }
        if let a = lhs.tmdb, let b = rhs.tmdb, a == b { return true }
        if let a = lhs.tvdb, let b = rhs.tvdb, a == b { return true }
        if let a = lhs.mal, let b = rhs.mal, a == b { return true }
        if let a = lhs.anidb, let b = rhs.anidb, a == b { return true }
        if let a = lhs.anilist, let b = rhs.anilist, a == b { return true }
        if let a = lhs.kitsu, let b = rhs.kitsu, a == b { return true }
        return false
    }

    private static func cacheKey(store: UserDefaults, scope: String, isShow: Bool) -> String {
        let accountID = SimklAuthStore.accountBindingID(in: store)
        let kind = isShow ? "shows" : "movies"
        return "\(ObjectIdentifier(store)):\(scope):\(accountID):\(kind)"
    }

    private static func isEpisode(_ type: String) -> Bool {
        ["episode", "episodes", "tv_episode", "tv-episode"].contains(
            type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }
}

private struct SimklRatingsPayloadDecoder: Decodable {
    let entries: [SimklRatingsService.UserRatingEntry]

    init(entries: [SimklRatingsService.UserRatingEntry]) {
        self.entries = entries
    }

    init(from decoder: Decoder) throws {
        if let array = try? [SimklRatingRowDTO](from: decoder) {
            entries = array.compactMap { $0.toEntry() }
            return
        }
        let container = try decoder.container(keyedBy: BucketKeys.self)
        var collected: [SimklRatingsService.UserRatingEntry] = []
        for key in [BucketKeys.movies, .shows, .anime] {
            if let rows = try? container.decodeIfPresent([SimklRatingRowDTO].self, forKey: key) {
                collected.append(contentsOf: rows.compactMap { $0.toEntry() })
            }
        }
        entries = collected
    }

    private enum BucketKeys: String, CodingKey {
        case movies, shows, anime
    }
}

private struct SimklRatingRowDTO: Decodable {
    let userRating: Double?
    let rating: Double?
    let ids: SimklSyncIDs?
    let movie: MediaContainer?
    let show: MediaContainer?
    let anime: MediaContainer?

    struct MediaContainer: Decodable {
        let ids: SimklSyncIDs?
    }

    enum CodingKeys: String, CodingKey {
        case userRating = "user_rating"
        case rating, ids, movie, show, anime
    }

    func toEntry() -> SimklRatingsService.UserRatingEntry? {
        let rawRating = userRating ?? rating
        guard let rawRating, rawRating.isFinite else { return nil }
        let rounded = Int(rawRating.rounded())
        guard (1...10).contains(rounded) else { return nil }
        let resolvedIDs = movie?.ids ?? show?.ids ?? anime?.ids ?? ids
        guard let resolvedIDs, resolvedIDs.hasUsableIdentifier else { return nil }
        return SimklRatingsService.UserRatingEntry(rating: rounded, ids: resolvedIDs)
    }
}

private struct SimklRatingWriteBodyDTO: Encodable {
    let movies: [SimklRatingWriteItemDTO]?
    let shows: [SimklRatingWriteItemDTO]?
}

private struct SimklRatingWriteItemDTO: Encodable {
    let rating: Int?
    let ids: SimklSyncIDs
}
