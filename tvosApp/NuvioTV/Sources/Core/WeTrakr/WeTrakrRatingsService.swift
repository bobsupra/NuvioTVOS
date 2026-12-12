import Foundation

/// Reads and writes the authenticated user's personal WeTrakr ratings (1–10) for movies and shows.
@MainActor
enum WeTrakrRatingsService {
    static let changedNotification = Notification.Name("nuvio.tv.wetrakr.ratings.changed")
    private static let cacheLifetime: TimeInterval = 300
    private static let maxPages = 200

    struct UserRatingEntry: Equatable, Sendable {
        let type: String?
        let rating: Int
        let ids: WeTrakrSyncIDs
    }

    struct WriteOutcome: Equatable, Sendable {
        let succeeded: Bool
        let errorMessage: String?
    }

    private struct RatingSnapshot {
        let entries: [UserRatingEntry]
        let fetchedAt: Date
    }

    private static var cachedSnapshots: [String: RatingSnapshot] = [:]

    static func canRate(_ meta: NuvioMeta) -> Bool {
        !isEpisode(meta.type) && WeTrakrProgressService.wetrakrIDs(for: meta).hasUsableIdentifier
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
        let scope = profileScope ?? WeTrakrRuntimeSession.profileScope()
        let prefix = "\(ObjectIdentifier(store)):\(scope):"
        cachedSnapshots.keys
            .filter { $0.hasPrefix(prefix) }
            .forEach { cachedSnapshots.removeValue(forKey: $0) }
    }

    static func fetchRating(
        for meta: NuvioMeta,
        store: UserDefaults = ProfileSettings.current,
        client: WeTrakrAPIClient = WeTrakrAPIClient(),
        tokenStorage: WeTrakrTokenStorage = WeTrakrKeychainTokenStorage(),
        profileScope: String? = nil
    ) async -> Int? {
        guard !isEpisode(meta.type) else { return nil }
        let ids = WeTrakrProgressService.wetrakrIDs(for: meta)
        guard ids.hasUsableIdentifier else { return nil }

        let scope = resolvedScope(store: store, profileScope: profileScope)
        guard let initialToken = await validAccessToken(
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: scope
        ) else {
            return nil
        }

        let clientID = WeTrakrConfig.clientID(in: store)
        guard !clientID.isEmpty else { return nil }

        let isShow = meta.isSeries
        let key = cacheKey(store: store, scope: scope, isShow: isShow)
        let entries: [UserRatingEntry]
        if let cached = cachedSnapshots[key],
           Date().timeIntervalSince(cached.fetchedAt) < cacheLifetime {
            entries = cached.entries
        } else {
            guard let fetched = await fetchRatingsSection(
                isShow: isShow,
                initialToken: initialToken,
                clientID: clientID,
                store: store,
                client: client,
                tokenStorage: tokenStorage,
                profileScope: scope
            ) else {
                return nil
            }
            guard cacheKey(store: store, scope: scope, isShow: isShow) == key else { return nil }
            cachedSnapshots[key] = RatingSnapshot(entries: fetched, fetchedAt: Date())
            entries = fetched
        }

        return entries.first(where: { entry in
            if let entryType = entry.type?.lowercased() {
                if isShow && entryType != "show" && entryType != "series" { return false }
                if !isShow && entryType != "movie" { return false }
            }
            return idsMatch(ids, entry.ids)
        })?.rating
    }

    static func setRating(
        _ meta: NuvioMeta,
        rating: Int?,
        store: UserDefaults = ProfileSettings.current,
        client: WeTrakrAPIClient = WeTrakrAPIClient(),
        tokenStorage: WeTrakrTokenStorage = WeTrakrKeychainTokenStorage(),
        profileScope: String? = nil
    ) async -> Bool {
        await submitRating(
            meta,
            rating: rating,
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileScope
        ).succeeded
    }

    static func submitRating(
        _ meta: NuvioMeta,
        rating: Int?,
        store: UserDefaults = ProfileSettings.current,
        client: WeTrakrAPIClient = WeTrakrAPIClient(),
        tokenStorage: WeTrakrTokenStorage = WeTrakrKeychainTokenStorage(),
        profileScope: String? = nil
    ) async -> WriteOutcome {
        guard ProfileSettings.isActiveStore(store),
              rating == nil || (rating! >= 1 && rating! <= 10),
              !isEpisode(meta.type) else {
            return WriteOutcome(succeeded: false, errorMessage: "This title cannot be rated on WeTrakr.")
        }
        let ids = WeTrakrProgressService.wetrakrIDs(for: meta)
        guard ids.hasUsableIdentifier else {
            return WriteOutcome(succeeded: false, errorMessage: "Missing WeTrakr-compatible ID for this title.")
        }

        let scope = resolvedScope(store: store, profileScope: profileScope)
        let isShow = meta.isSeries
        let ownerKey = cacheKey(store: store, scope: scope, isShow: isShow)
        guard let initialToken = await validAccessToken(
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: scope
        ) else {
            return WriteOutcome(succeeded: false, errorMessage: "WeTrakr session expired. Reconnect WeTrakr in Settings.")
        }
        let clientID = WeTrakrConfig.clientID(in: store)
        guard !clientID.isEmpty else {
            return WriteOutcome(succeeded: false, errorMessage: "Missing WeTrakr Client ID in Settings.")
        }

        let knownWeTrakrID = ids.wetrakr ?? cachedSnapshots[ownerKey]?.entries.first(where: { idsMatch(ids, $0.ids) })?.ids.wetrakr
        let candidatePayloads = writeCandidateItems(ids: ids, knownWeTrakrID: knownWeTrakrID, rating: rating)
        let path = rating == nil ? "/sync/ratings/remove" : "/sync/ratings"

        var token = initialToken
        var lastError: String? = nil

        for candidate in candidatePayloads {
            let body = WeTrakrRatingWriteBodyDTO(
                movies: isShow ? nil : [candidate],
                shows: isShow ? [candidate] : nil
            )
            do {
                var response = try await client.postRaw(
                    path: path,
                    body: body,
                    accessToken: token,
                    clientID: clientID
                )
                if response.statusCode == 401,
                   let refreshed = await forceRefreshAccessToken(
                    store: store,
                    client: client,
                    tokenStorage: tokenStorage,
                    profileScope: scope
                   ) {
                    token = refreshed
                    response = try await client.postRaw(
                        path: path,
                        body: body,
                        accessToken: token,
                        clientID: clientID
                    )
                }

                let rejectedByPayload = writeResponseRejected(response.rawData)
                if (200..<300).contains(response.statusCode), !rejectedByPayload {
                    guard ProfileSettings.isActiveStore(store),
                          cacheKey(store: store, scope: scope, isShow: isShow) == ownerKey else {
                        return WriteOutcome(succeeded: false, errorMessage: nil)
                    }
                    let entryType = isShow ? "show" : "movie"
                    let storedIDs = WeTrakrSyncIDs(
                        wetrakr: knownWeTrakrID ?? ids.wetrakr,
                        imdb: ids.imdb,
                        tmdb: ids.tmdb,
                        tvdb: ids.tvdb
                    )
                    if let snapshot = cachedSnapshots[ownerKey] {
                        var updated = snapshot.entries.filter { !idsMatch(storedIDs, $0.ids) }
                        if let rating {
                            updated.append(UserRatingEntry(type: entryType, rating: rating, ids: storedIDs))
                        }
                        cachedSnapshots[ownerKey] = RatingSnapshot(entries: updated, fetchedAt: Date())
                    } else if let rating {
                        cachedSnapshots[ownerKey] = RatingSnapshot(
                            entries: [UserRatingEntry(type: entryType, rating: rating, ids: storedIDs)],
                            fetchedAt: Date()
                        )
                    }
                    NotificationCenter.default.post(name: changedNotification, object: nil)
                    return WriteOutcome(succeeded: true, errorMessage: nil)
                }

                let detail = responseErrorDetail(statusCode: response.statusCode, data: response.rawData, fallback: response.errorMessage)
                lastError = detail
                print("[WeTrakrRatings] POST \(path) failed status=\(response.statusCode) detail=\(detail)")

                if response.statusCode == 401 || response.statusCode == 403 || response.statusCode == 429 {
                    break
                }
            } catch {
                lastError = error.localizedDescription
                print("[WeTrakrRatings] POST \(path) error=\(error.localizedDescription)")
                break
            }
        }

        return WriteOutcome(
            succeeded: false,
            errorMessage: lastError ?? "WeTrakr rejected the rating."
        )
    }

    // MARK: - Networking & Parsing

    private static func fetchRatingsSection(
        isShow: Bool,
        initialToken: String,
        clientID: String,
        store: UserDefaults,
        client: WeTrakrAPIClient,
        tokenStorage: WeTrakrTokenStorage,
        profileScope: String
    ) async -> [UserRatingEntry]? {
        let sectionPath = isShow ? "/sync/ratings/shows" : "/sync/ratings/movies"
        var token = initialToken
        var allEntries: [UserRatingEntry] = []

        for page in 1...maxPages {
            let query = [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "limit", value: "100")
            ]
            do {
                var result = try await client.getRaw(
                    path: sectionPath,
                    accessToken: token,
                    clientID: clientID,
                    queryItems: query
                )
                if result.statusCode == 401, page == 1,
                   let refreshed = await forceRefreshAccessToken(
                    store: store,
                    client: client,
                    tokenStorage: tokenStorage,
                    profileScope: profileScope
                   ) {
                    token = refreshed
                    result = try await client.getRaw(
                        path: sectionPath,
                        accessToken: token,
                        clientID: clientID,
                        queryItems: query
                    )
                }
                if result.statusCode == 404, page == 1 {
                    return await fetchAllRatingsFallback(
                        initialToken: token,
                        clientID: clientID,
                        store: store,
                        client: client,
                        tokenStorage: tokenStorage,
                        profileScope: profileScope
                    )
                }
                guard (200..<300).contains(result.statusCode) else {
                    let detail = responseErrorDetail(statusCode: result.statusCode, data: result.rawData, fallback: result.errorMessage)
                    print("[WeTrakrRatings] GET \(sectionPath) failed status=\(result.statusCode) detail=\(detail)")
                    return nil
                }

                let pageEntries = parseRatings(from: result.rawData)
                allEntries.append(contentsOf: pageEntries)

                let pageCount = result.headers["x-pagination-page-count"].flatMap(Int.init)
                if let pageCount {
                    if page >= pageCount || pageCount <= 0 {
                        return allEntries
                    }
                } else if pageEntries.isEmpty {
                    return allEntries
                } else {
                    // Without x-pagination-page-count, a single non-empty page is complete unless < limit check says otherwise.
                    if let rawRows = try? JSONSerialization.jsonObject(with: result.rawData) as? [Any],
                       rawRows.count < 100 {
                        return allEntries
                    }
                }
            } catch {
                print("[WeTrakrRatings] GET \(sectionPath) error=\(error.localizedDescription)")
                return nil
            }
        }
        return allEntries
    }

    private static func fetchAllRatingsFallback(
        initialToken: String,
        clientID: String,
        store: UserDefaults,
        client: WeTrakrAPIClient,
        tokenStorage: WeTrakrTokenStorage,
        profileScope: String
    ) async -> [UserRatingEntry]? {
        var token = initialToken
        var cursor: String? = nil
        var seenCursors = Set<String>()
        var allEntries: [UserRatingEntry] = []

        for page in 0..<maxPages {
            var query = [
                URLQueryItem(name: "compact", value: "true"),
                URLQueryItem(name: "limit", value: "100")
            ]
            if let cursor {
                query.append(URLQueryItem(name: "after", value: cursor))
            }
            do {
                var result = try await client.getRaw(
                    path: "/sync/ratings/all",
                    accessToken: token,
                    clientID: clientID,
                    queryItems: query
                )
                if result.statusCode == 401, page == 0,
                   let refreshed = await forceRefreshAccessToken(
                    store: store,
                    client: client,
                    tokenStorage: tokenStorage,
                    profileScope: profileScope
                   ) {
                    token = refreshed
                    result = try await client.getRaw(
                        path: "/sync/ratings/all",
                        accessToken: token,
                        clientID: clientID,
                        queryItems: query
                    )
                }
                guard (200..<300).contains(result.statusCode) else { return nil }
                let pageEntries = parseRatings(from: result.rawData)
                allEntries.append(contentsOf: pageEntries)

                let next = result.headers["x-pagination-next"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !next.isEmpty, !pageEntries.isEmpty, seenCursors.insert(next).inserted else {
                    return allEntries
                }
                cursor = next
            } catch {
                return nil
            }
        }
        return allEntries
    }

    private static func writeCandidateItems(
        ids: WeTrakrSyncIDs,
        knownWeTrakrID: Int?,
        rating: Int?
    ) -> [WeTrakrRatingWriteItemDTO] {
        var candidates: [WeTrakrRatingWriteItemDTO] = []
        if let knownWeTrakrID, knownWeTrakrID > 0 {
            candidates.append(WeTrakrRatingWriteItemDTO(id: knownWeTrakrID, ids: nil, rating: rating))
        }
        // Try single-provider identifier first (matching CrossWatch & imdb-wetrakr-sync),
        // then fall back to the full ID set if needed.
        if let tmdb = ids.tmdb, tmdb > 0 {
            candidates.append(WeTrakrRatingWriteItemDTO(id: nil, ids: WeTrakrSyncIDs(tmdb: tmdb), rating: rating))
        }
        if let imdb = ids.imdb, !imdb.isEmpty {
            candidates.append(WeTrakrRatingWriteItemDTO(id: nil, ids: WeTrakrSyncIDs(imdb: imdb), rating: rating))
        }
        if let tvdb = ids.tvdb, tvdb > 0 {
            candidates.append(WeTrakrRatingWriteItemDTO(id: nil, ids: WeTrakrSyncIDs(tvdb: tvdb), rating: rating))
        }
        if candidates.count > 1 {
            candidates.append(WeTrakrRatingWriteItemDTO(id: nil, ids: ids, rating: rating))
        }
        return candidates
    }

    static func parseRatings(from data: Data) -> [UserRatingEntry] {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let rawRows: [[String: Any]]
        if let array = json as? [[String: Any]] {
            rawRows = array
        } else if let dict = json as? [String: Any] {
            var combined: [[String: Any]] = []
            for key in ["movies", "shows", "items", "data"] {
                if let rows = dict[key] as? [[String: Any]] {
                    combined.append(contentsOf: rows)
                }
            }
            rawRows = combined
        } else {
            return []
        }

        return rawRows.compactMap(parseRow)
    }

    private static func parseRow(_ row: [String: Any]) -> UserRatingEntry? {
        guard let rawRating = extractRating(from: row), rawRating.isFinite else { return nil }
        let rounded = Int(rawRating.rounded())
        guard (1...10).contains(rounded) else { return nil }

        let media = (row["movie"] as? [String: Any]) ?? (row["show"] as? [String: Any]) ?? row
        let type = (row["type"] as? String) ?? (media["type"] as? String)
        let wetrakrID = extractInt(media["id"] ?? row["id"])
        let rawIDs = (media["ids"] as? [String: Any]) ?? (row["ids"] as? [String: Any]) ?? [:]
        let parsedIDs = WeTrakrSyncIDs(
            wetrakr: extractInt(rawIDs["wetrakr"]) ?? wetrakrID,
            imdb: extractString(rawIDs["imdb"]),
            tmdb: extractInt(rawIDs["tmdb"]),
            tvdb: extractInt(rawIDs["tvdb"])
        )
        guard parsedIDs.hasUsableIdentifier else { return nil }
        return UserRatingEntry(type: type, rating: rounded, ids: parsedIDs)
    }

    private static func extractRating(from row: [String: Any]) -> Double? {
        if let interactions = row["interactions"] as? [String: Any],
           let user = interactions["user"] as? [String: Any],
           let ratingObj = user["rating"] as? [String: Any],
           let value = extractDouble(ratingObj["rating"]) {
            return value
        }
        if let value = extractDouble(row["user_rating"] ?? row["rating"]) {
            return value
        }
        if let ratingObj = row["rating"] as? [String: Any],
           let value = extractDouble(ratingObj["rating"]) {
            return value
        }
        return nil
    }

    private static func extractInt(_ value: Any?) -> Int? {
        if let object = value as? [String: Any] {
            return extractInt(object["id"])
        }
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func extractDouble(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func extractString(_ value: Any?) -> String? {
        if let object = value as? [String: Any] {
            return extractString(object["id"])
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func writeResponseContainsNotFound(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        let notFound = (root["notFound"] as? [String: Any]) ?? (root["not_found"] as? [String: Any])
        guard let notFound else { return false }
        for key in ["movies", "shows", "seasons", "episodes", "people"] {
            if let list = notFound[key] as? [Any], !list.isEmpty {
                return true
            }
        }
        return false
    }

    static func writeResponseRejected(_ data: Data) -> Bool {
        if writeResponseContainsNotFound(data) { return true }
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let errored = root["errored"] as? [String: Any] {
            for (_, value) in errored {
                if let list = value as? [Any], !list.isEmpty { return true }
            }
        } else if let erroredList = root["errored"] as? [Any], !erroredList.isEmpty {
            return true
        }
        return false
    }

    private static func responseErrorDetail(statusCode: Int, data: Data, fallback: String?) -> String {
        if !data.isEmpty,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let message = json["message"] as? String, !message.isEmpty { return message }
            if let error = json["error"] as? String, !error.isEmpty { return error }
            if let errorDict = json["error"] as? [String: Any],
               let message = (errorDict["message"] as? String) ?? (errorDict["code"] as? String),
               !message.isEmpty {
                return message
            }
        }
        if let fallback, !fallback.isEmpty { return fallback }
        return "HTTP \(statusCode)"
    }

    static func idsMatch(_ lhs: WeTrakrSyncIDs, _ rhs: WeTrakrSyncIDs) -> Bool {
        if let a = lhs.wetrakr, let b = rhs.wetrakr, a == b { return true }
        if let a = lhs.imdb, let b = rhs.imdb,
           NuvioMeta.canonicalImdbID(from: a) == NuvioMeta.canonicalImdbID(from: b) {
            return true
        }
        if let a = lhs.tmdb, let b = rhs.tmdb, a == b { return true }
        if let a = lhs.tvdb, let b = rhs.tvdb, a == b { return true }
        return false
    }

    private static func validAccessToken(
        store: UserDefaults,
        client: WeTrakrAPIClient,
        tokenStorage: WeTrakrTokenStorage,
        profileScope: String
    ) async -> String? {
        guard let state = WeTrakrRuntimeSession.authenticatedState(
            store: store,
            tokenStorage: tokenStorage,
            profileScope: profileScope
        ),
              let token = state.accessToken,
              !token.isEmpty else {
            return nil
        }
        if let expiresAt = state.tokenExpiresAt,
           expiresAt <= Date().timeIntervalSince1970 * 1000.0 + 60_000,
           let refreshed = await forceRefreshAccessToken(
            store: store,
            client: client,
            tokenStorage: tokenStorage,
            profileScope: profileScope
           ) {
            return refreshed
        }
        return token
    }

    private static func forceRefreshAccessToken(
        store: UserDefaults,
        client: WeTrakrAPIClient,
        tokenStorage: WeTrakrTokenStorage,
        profileScope: String
    ) async -> String? {
        let auth = WeTrakrAuthService(
            client: client,
            store: store,
            tokenStorage: tokenStorage,
            profileScope: profileScope
        )
        return try? await auth.refreshAccessToken()
    }

    private static func resolvedScope(store: UserDefaults, profileScope: String?) -> String {
        if let profileScope, !profileScope.isEmpty { return profileScope }
        let stored = store.string(forKey: "nuvio.tv.profile.settings.profileID")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? WeTrakrRuntimeSession.profileScope() : stored
    }

    private static func cacheKey(store: UserDefaults, scope: String, isShow: Bool) -> String {
        let accountID = WeTrakrAuthStore.accountBindingID(in: store)
        let kind = isShow ? "shows" : "movies"
        return "\(ObjectIdentifier(store)):\(scope):\(accountID):\(kind)"
    }

    private static func isEpisode(_ type: String) -> Bool {
        ["episode", "episodes", "tv_episode", "tv-episode"].contains(
            type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }
}

private struct WeTrakrRatingWriteBodyDTO: Encodable {
    let movies: [WeTrakrRatingWriteItemDTO]?
    let shows: [WeTrakrRatingWriteItemDTO]?
}

private struct WeTrakrRatingWriteItemDTO: Encodable {
    let id: Int?
    let ids: WeTrakrSyncIDs?
    let rating: Int?
}
