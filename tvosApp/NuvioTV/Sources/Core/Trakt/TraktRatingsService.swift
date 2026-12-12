import Foundation

/// Reads and writes the authenticated user's personal Trakt ratings (1–10) for movies and shows.
@MainActor
enum TraktRatingsService {
    static let changedNotification = Notification.Name("nuvio.tv.trakt.ratings.changed")
    private static let cacheLifetime: TimeInterval = 300

    struct UserRatingEntry: Equatable, Sendable {
        let rating: Int
        let imdb: String?
        let tmdb: Int?
        let tvdb: Int?
        let trakt: Int?
    }

    struct ProviderIDs: Codable, Equatable, Sendable {
        let trakt: Int?
        let imdb: String?
        let tmdb: Int?
        let tvdb: Int?

        var hasUsableIdentifier: Bool {
            trakt != nil || imdb != nil || tmdb != nil || tvdb != nil
        }

        func matches(_ entry: UserRatingEntry) -> Bool {
            if let imdb, let entryImdb = entry.imdb,
               NuvioMeta.canonicalImdbID(from: imdb) == NuvioMeta.canonicalImdbID(from: entryImdb) {
                return true
            }
            if let tmdb, let entryTmdb = entry.tmdb, tmdb == entryTmdb { return true }
            if let tvdb, let entryTvdb = entry.tvdb, tvdb == entryTvdb { return true }
            if let trakt, let entryTrakt = entry.trakt, trakt == entryTrakt { return true }
            return false
        }
    }

    private struct RatingSnapshot {
        let entries: [UserRatingEntry]
        let fetchedAt: Date
    }

    private static var cachedSnapshots: [String: RatingSnapshot] = [:]

    static func canRate(_ meta: NuvioMeta) -> Bool {
        !isEpisode(meta.type) && providerIDs(for: meta) != nil
    }

    nonisolated static func invalidateCache() {
        Task { @MainActor in
            cachedSnapshots.removeAll()
        }
    }

    static func invalidate(store: UserDefaults = ProfileSettings.current) {
        let prefix = "\(ObjectIdentifier(store)):"
        cachedSnapshots.keys
            .filter { $0.hasPrefix(prefix) }
            .forEach { cachedSnapshots.removeValue(forKey: $0) }
    }

    static func fetchRating(
        for meta: NuvioMeta,
        store: UserDefaults = ProfileSettings.current,
        session: URLSession = .shared
    ) async -> Int? {
        guard TraktAuthStore.isAuthenticated(in: store),
              !isEpisode(meta.type),
              let ids = providerIDs(for: meta) else {
            return nil
        }
        let isShow = meta.isSeries
        let path = isShow ? "sync/ratings/shows" : "sync/ratings/movies"
        let key = cacheKey(store: store, isShow: isShow)

        let entries: [UserRatingEntry]
        if let cached = cachedSnapshots[key],
           Date().timeIntervalSince(cached.fetchedAt) < cacheLifetime {
            entries = cached.entries
        } else {
            let service = TraktAuthService(session: session, store: store)
            do {
                let rows: [TraktRatingResponseDTO] = try await service.authorizedGet(path: path)
                let parsed = parseRatings(rows, isShow: isShow)
                if ProfileSettings.isActiveStore(store) || store != ProfileSettings.current {
                    cachedSnapshots[key] = RatingSnapshot(entries: parsed, fetchedAt: Date())
                }
                entries = parsed
            } catch {
                return nil
            }
        }

        return entries.first(where: { ids.matches($0) })?.rating
    }

    static func setRating(
        _ meta: NuvioMeta,
        rating: Int?,
        store: UserDefaults = ProfileSettings.current,
        session: URLSession = .shared
    ) async -> Bool {
        guard ProfileSettings.isActiveStore(store),
              TraktAuthStore.isAuthenticated(in: store),
              rating == nil || (rating! >= 1 && rating! <= 10),
              !isEpisode(meta.type),
              let ids = providerIDs(for: meta) else {
            return false
        }

        let isShow = meta.isSeries
        let item = TraktRatingWriteItemDTO(ids: ids, rating: rating)
        let body = TraktRatingWriteBodyDTO(
            movies: isShow ? nil : [item],
            shows: isShow ? [item] : nil
        )
        let path = rating == nil ? "sync/ratings/remove" : "sync/ratings"
        let service = TraktAuthService(session: session, store: store)

        do {
            let response: TraktRatingMutationResponseDTO = try await service.authorizedPost(path: path, body: body)
            guard response.applied(isRemoving: rating == nil),
                  ProfileSettings.isActiveStore(store) else {
                return false
            }
            let key = cacheKey(store: store, isShow: isShow)
            if var snapshot = cachedSnapshots[key] {
                var updated = snapshot.entries.filter { !ids.matches($0) }
                if let rating {
                    updated.append(UserRatingEntry(
                        rating: rating,
                        imdb: ids.imdb,
                        tmdb: ids.tmdb,
                        tvdb: ids.tvdb,
                        trakt: ids.trakt
                    ))
                }
                snapshot = RatingSnapshot(entries: updated, fetchedAt: Date())
                cachedSnapshots[key] = snapshot
            } else if let rating {
                cachedSnapshots[key] = RatingSnapshot(
                    entries: [UserRatingEntry(
                        rating: rating,
                        imdb: ids.imdb,
                        tmdb: ids.tmdb,
                        tvdb: ids.tvdb,
                        trakt: ids.trakt
                    )],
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

    static func providerIDs(for meta: NuvioMeta) -> ProviderIDs? {
        let parts = meta.id.split(separator: ":", maxSplits: 1).map(String.init)
        let prefix = parts.first?.lowercased()
        let value = parts.count > 1 ? parts[1] : nil

        let imdbCandidate: String? = {
            if let imdb = meta.imdbId { return imdb }
            if prefix == "imdb" { return value }
            if prefix?.hasPrefix("tt") == true { return prefix }
            return NuvioMeta.imdbIDAfterAddonPrefix(in: meta.id)
        }()
        let imdb = imdbCandidate.flatMap { NuvioMeta.canonicalImdbID(from: $0) }
        let tmdb = (meta.tmdbId ?? (prefix == "tmdb" ? Int(value ?? "") : nil)).flatMap { $0 > 0 ? $0 : nil }
        let tvdb = (prefix == "tvdb" ? Int(value ?? "") : nil).flatMap { $0 > 0 ? $0 : nil }
        let trakt = (prefix == "trakt" ? Int(value ?? "") : nil).flatMap { $0 > 0 ? $0 : nil }

        let ids = ProviderIDs(trakt: trakt, imdb: imdb, tmdb: tmdb, tvdb: tvdb)
        return ids.hasUsableIdentifier ? ids : nil
    }

    static func parseRatings(from data: Data, isShow: Bool) -> [UserRatingEntry] {
        guard let rows = try? JSONDecoder().decode([TraktRatingResponseDTO].self, from: data) else {
            return []
        }
        return parseRatings(rows, isShow: isShow)
    }

    private static func parseRatings(_ rows: [TraktRatingResponseDTO], isShow: Bool) -> [UserRatingEntry] {
        rows.compactMap { row in
            guard let rating = row.rating, (1...10).contains(rating) else { return nil }
            let container = isShow ? (row.show ?? row.movie) : (row.movie ?? row.show)
            guard let rawIDs = container?.ids else { return nil }
            let imdb = rawIDs.imdb.flatMap { NuvioMeta.canonicalImdbID(from: $0) }
            guard imdb != nil || rawIDs.tmdb != nil || rawIDs.tvdb != nil || rawIDs.trakt != nil else {
                return nil
            }
            return UserRatingEntry(
                rating: rating,
                imdb: imdb,
                tmdb: rawIDs.tmdb,
                tvdb: rawIDs.tvdb,
                trakt: rawIDs.trakt
            )
        }
    }

    private static func cacheKey(store: UserDefaults, isShow: Bool) -> String {
        let binding = TraktAuthStore.accountBindingID(in: store) ?? ""
        let kind = isShow ? "shows" : "movies"
        return "\(ObjectIdentifier(store)):\(binding):\(kind)"
    }

    private static func isEpisode(_ type: String) -> Bool {
        ["episode", "episodes", "tv_episode", "tv-episode"].contains(
            type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }
}

private struct TraktRatingResponseDTO: Decodable {
    let rating: Int?
    let movie: TraktMediaContainerDTO?
    let show: TraktMediaContainerDTO?

    struct TraktMediaContainerDTO: Decodable {
        let ids: TraktFlexibleIDsDTO?
    }

    struct TraktFlexibleIDsDTO: Decodable {
        let trakt: Int?
        let imdb: String?
        let tmdb: Int?
        let tvdb: Int?

        enum CodingKeys: String, CodingKey {
            case trakt, imdb, tmdb, tvdb
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            imdb = try c.decodeIfPresent(String.self, forKey: .imdb)
            trakt = Self.flexibleInt(c, forKey: .trakt)
            tmdb = Self.flexibleInt(c, forKey: .tmdb)
            tvdb = Self.flexibleInt(c, forKey: .tvdb)
        }

        private static func flexibleInt(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Int? {
            if let v = try? c.decode(Int.self, forKey: key) { return v }
            if let s = try? c.decode(String.self, forKey: key) { return Int(s) }
            return nil
        }
    }
}

private struct TraktRatingWriteBodyDTO: Encodable {
    let movies: [TraktRatingWriteItemDTO]?
    let shows: [TraktRatingWriteItemDTO]?
}

private struct TraktRatingWriteItemDTO: Encodable {
    let ids: TraktRatingsService.ProviderIDs
    let rating: Int?
}

private struct TraktRatingMutationResponseDTO: Decodable {
    let added: Counts?
    let updated: Counts?
    let existing: Counts?
    let deleted: Counts?
    let notFound: NotFound?

    enum CodingKeys: String, CodingKey {
        case added, updated, existing, deleted
        case notFound = "not_found"
    }

    struct Counts: Decodable {
        let movies: Int?
        let shows: Int?
        var total: Int { (movies ?? 0) + (shows ?? 0) }
    }

    struct NotFound: Decodable {
        let movies: [TraktNotFoundPlaceholder]?
        let shows: [TraktNotFoundPlaceholder]?
        var isEmpty: Bool { (movies?.isEmpty ?? true) && (shows?.isEmpty ?? true) }
    }

    struct TraktNotFoundPlaceholder: Decodable {}

    func applied(isRemoving: Bool) -> Bool {
        guard notFound?.isEmpty ?? true else { return false }
        if isRemoving {
            return true
        }
        return (added?.total ?? 0) + (updated?.total ?? 0) + (existing?.total ?? 0) > 0
    }
}
