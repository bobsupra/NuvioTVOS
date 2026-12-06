import Foundation

/// One playable file for a Jellyfin title. For a movie this is the title's
/// only item; for a series it's one episode. The `episode*` fields are the
/// per-episode display data `meta(forContentId:)` turns into `NuvioVideo`
/// entries — nil for a movie's single item.
struct JellyfinIndexedItem: Codable, Equatable, Sendable {
    let itemId: String
    let container: String?
    let size: Int64?
    var mediaSourceId: String? = nil
    var season: Int?
    var episode: Int?
    var episodeName: String?
    var episodeOverview: String?
    var episodePremiereDate: String?
    var episodeImageTag: String?

    /// Direct-play stream URL for Jellyfin or Emby — plain HTTP(S), no
    /// `AetherEngine` transport needed.
    func streamURL(
        baseURL: URL,
        accessToken: String,
        serverKind: JellyfinServerKind = .jellyfin
    ) -> URL? {
        switch serverKind {
        case .jellyfin:
            var components = URLComponents(url: baseURL.appendingPathComponent("Videos/\(itemId)/stream"), resolvingAgainstBaseURL: false)
            var query = [URLQueryItem(name: "static", value: "true"), URLQueryItem(name: "api_key", value: accessToken)]
            if let container { query.append(URLQueryItem(name: "container", value: container)) }
            components?.queryItems = query
            return components?.url
        case .emby:
            let ext = Self.cleanContainerExtension(container)
            let path = ext.map { "Videos/\(itemId)/stream.\($0)" } ?? "Videos/\(itemId)/stream"
            var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
            var query = [
                URLQueryItem(name: "Static", value: "true"),
                URLQueryItem(name: "MediaSourceId", value: mediaSourceId ?? itemId),
                URLQueryItem(name: "api_key", value: accessToken)
            ]
            if let ext {
                query.append(URLQueryItem(name: "container", value: ext))
            }
            components?.queryItems = query
            return components?.url
        }
    }

    private static func cleanContainerExtension(_ container: String?) -> String? {
        guard let trimmed = container?.trimmingCharacters(in: .whitespacesAndNewlines),
              (2...5).contains(trimmed.count),
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        return trimmed.lowercased()
    }
}

struct JellyfinServerAccess: Sendable {
    let baseURL: URL
    let accessToken: String
}

/// One Jellyfin title (a `Movie` or a `Series`), carrying every field needed
/// to build its own `NuvioMeta` locally — no lookup against Cinemeta/TMDB/
/// MDBList. `contentId` is synthetic (`jellyfin-<serverID>-<itemId>`), not an
/// IMDb id: matching a title to Cinemeta only made sense when Cinemeta was
/// where the metadata came from, and it isn't anymore. `imdbId`/`tmdbId` are
/// still captured when Jellyfin's own metadata agent found one, purely as an
/// identifier other integrations (Trakt/Simkl scrobbling) could use later.
struct JellyfinIndexedTitle: Codable, Equatable, Sendable {
    let contentId: String
    let serverID: String
    /// Optional for compatibility with titles persisted before Home rows were
    /// split by library.
    let libraryID: String?
    let libraryName: String?
    /// The Jellyfin item id itself (Series id, or the Movie's own id) —
    /// needed to build image URLs, kept explicit rather than re-parsed out
    /// of `contentId`.
    let itemId: String
    let type: String
    let name: String
    let overview: String?
    let year: Int?
    let genres: [String]?
    let communityRating: Double?
    let officialRating: String?
    let premiereDate: String?
    let runTimeTicks: Int64?
    let imdbId: String?
    let tmdbId: Int?
    let primaryImageTag: String?
    var primaryImageAspectRatio: Double? = nil
    let backdropImageTag: String?
    let cast: [String]?
    let directors: [String]?
    /// Stable server result order for BoxSet cards in their collection view.
    var collectionOrder: Int? = nil
    var items: [JellyfinIndexedItem]
}

/// Persisted record of every server's sync results: `contentId → title`.
/// Mirrors `SMBLibraryIndex`'s storage shape, but — unlike SMB, which only
/// ever indexes ids and file paths and re-fetches metadata through the
/// ordinary `getMetadata` path — this is also the metadata store: everything
/// `meta(forContentId:)` needs is already here after a sync, so Home and
/// Details never hit the network for a Jellyfin title's display data. Stored
/// as JSON in the active profile's `UserDefaults`, alongside the server list.
@MainActor
final class JellyfinLibraryIndex: ObservableObject {
    static let shared = JellyfinLibraryIndex()

    static let changedNotification = Notification.Name("nuvio.tv.jellyfin.library.changed")

    /// `"jellyfin-<serverID>-<itemId>"` — has no `:`, so it survives
    /// `StreamsRepository`'s `contentId:season:episode` videoId embedding
    /// unmangled. `nonisolated`: pure string formatting, called from
    /// `JellyfinLibraryResolver`'s synchronous background grouping.
    nonisolated static func contentId(serverID: String, itemId: String) -> String {
        "jellyfin-\(serverID)-\(itemId)"
    }

    @Published private(set) var titlesByServerID: [String: [JellyfinIndexedTitle]] = [:]
    private var onDemandTitlesByServerID: [String: [JellyfinIndexedTitle]] = [:]
    private var onDemandIdentityByServerID: [String: OnDemandIdentity] = [:]
    private var loadedProfileID: String

    private struct OnDemandIdentity: Equatable {
        let baseURLString: String
        let userID: String
        let profileScope: String
        let accessToken: String
    }

    enum IndexError: LocalizedError {
        case persistenceFailed

        var errorDescription: String? {
            switch self {
            case .persistenceFailed:
                return "The Jellyfin library index could not be saved."
            }
        }
    }

    private init() {
        loadedProfileID = ProfileSettings.activeProfileID ?? "default"
        titlesByServerID = Self.load()
    }

    func reload() {
        loadedProfileID = ProfileSettings.activeProfileID ?? "default"
        titlesByServerID = Self.load()
        onDemandTitlesByServerID = [:]
    }

    private func ensureActiveProfile() {
        let profileID = ProfileSettings.activeProfileID ?? "default"
        guard loadedProfileID != profileID else { return }
        loadedProfileID = profileID
        titlesByServerID = Self.load()
        onDemandTitlesByServerID = [:]
        onDemandIdentityByServerID = [:]
    }

    /// All indexed titles across every server, ordered by
    /// `JellyfinServerStore.servers` when possible — same fallback rationale
    /// as `SMBLibraryIndex.titles()`.
    func titles(includeBoxSets: Bool = false) -> [JellyfinIndexedTitle] {
        ensureActiveProfile()
        let orderedServerIDs = JellyfinServerStore.shared.servers.map(\.id)
        let ordered = orderedServerIDs.flatMap { titlesByServerID[$0] ?? [] }
        let knownIDs = Set(orderedServerIDs)
        let unordered = titlesByServerID
            .filter { !knownIDs.contains($0.key) }
            .values
            .flatMap { $0 }
        let all = ordered + unordered
        return includeBoxSets ? all : all.filter { $0.type != "boxset" }
    }

    private func onDemandTitles() -> [JellyfinIndexedTitle] {
        ensureActiveProfile()
        guard !onDemandTitlesByServerID.isEmpty else { return [] }
        let indexedIDs = Set(titlesByServerID.values.flatMap { $0 }.filter { $0.type != "boxset" }.map(\.contentId))
        let orderedServerIDs = JellyfinServerStore.shared.servers.map(\.id).filter {
            onDemandTitlesByServerID[$0] != nil
        }
        let ordered = orderedServerIDs.flatMap { serverID -> [JellyfinIndexedTitle] in
            guard onDemandIdentityByServerID[serverID] == currentOnDemandIdentity(serverID: serverID) else {
                onDemandTitlesByServerID.removeValue(forKey: serverID)
                onDemandIdentityByServerID.removeValue(forKey: serverID)
                return []
            }
            return onDemandTitlesByServerID[serverID] ?? []
        }
        let knownIDs = Set(orderedServerIDs)
        let unordered = onDemandTitlesByServerID
            .filter { !knownIDs.contains($0.key) }
            .values
            .flatMap { $0 }
        let validUnordered = unordered.filter { title in
            guard onDemandIdentityByServerID[title.serverID] == currentOnDemandIdentity(serverID: title.serverID) else {
                onDemandTitlesByServerID.removeValue(forKey: title.serverID)
                onDemandIdentityByServerID.removeValue(forKey: title.serverID)
                return false
            }
            return true
        }
        return (ordered + validUnordered).filter { !indexedIDs.contains($0.contentId) }
    }

    private func currentOnDemandIdentity(serverID: String) -> OnDemandIdentity? {
        guard let server = JellyfinServerStore.shared.server(id: serverID),
              let baseURL = server.baseURL else { return nil }
        let profileScope = ProfileSettings.activeProfileScope
        let token = JellyfinCredentialStore.token(forServerID: serverID, profileScope: profileScope)
        guard !token.isEmpty else { return nil }
        return OnDemandIdentity(
            baseURLString: baseURL.absoluteString,
            userID: server.userId,
            profileScope: profileScope,
            accessToken: token
        )
    }

    /// Finds all indexed titles matching the given content ID (synthetic Jellyfin ID,
    /// raw Jellyfin item ID, canonical IMDb ID, or TMDB ID).
    func titles(matching contentId: String) -> [JellyfinIndexedTitle] {
        var trimmed = contentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.prefix(5).caseInsensitiveCompare("imdb:") == .orderedSame {
            trimmed = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let targetImdb: String? = {
            let candidate = trimmed.lowercased().hasPrefix("tt") ? trimmed : "tt\(trimmed)"
            return NuvioMeta.canonicalImdbID(from: candidate)
        }()

        let targetTmdb: Int? = {
            if trimmed.hasPrefix("tmdb:") {
                return Int(trimmed.dropFirst("tmdb:".count))
            }
            return nil
        }()

        return (titles() + onDemandTitles()).filter { title in
            if title.contentId == trimmed || title.contentId == contentId {
                return true
            }
            if title.itemId == trimmed || trimmed == "jellyfin:\(title.itemId)" || trimmed == "emby:\(title.itemId)" {
                return true
            }
            if let targetImdb, let rawImdb = title.imdbId {
                let candidate = rawImdb.lowercased().hasPrefix("tt") ? rawImdb : "tt\(rawImdb)"
                if let titleImdb = NuvioMeta.canonicalImdbID(from: candidate), targetImdb == titleImdb {
                    return true
                }
            }
            if let targetTmdb,
               let titleTmdb = title.tmdbId,
               targetTmdb == titleTmdb {
                return true
            }
            return false
        }
    }

    /// Builds a `NuvioMeta` straight from the synced title — this is the
    /// only metadata Home or Details ever show for a Jellyfin-sourced id.
    /// `nil` only when the title isn't indexed or its server has since been
    /// removed (so there's nowhere to point an image URL).
    func meta(forContentId contentId: String) -> NuvioMeta? {
        ensureActiveProfile()
        guard let title = (titles() + onDemandTitles()).first(where: {
            $0.contentId == contentId || $0.itemId == contentId
        }) else {
            return nil
        }
        return meta(for: title, requestedContentId: contentId)
    }

    /// Details may open a folder-only series that has no locally synced
    /// episodes. Load those episodes on demand before returning its metadata.
    func metaForDetails(forContentId contentId: String) async -> NuvioMeta? {
        ensureActiveProfile()
        guard let title = (titles() + onDemandTitles()).first(where: {
            $0.contentId == contentId || $0.itemId == contentId
        }),
        let detailTitle = await titleWithEpisodesForDetailsIfNeeded(title) else {
            return nil
        }
        return meta(for: detailTitle, requestedContentId: contentId)
    }

    /// Builds metadata from an already indexed title without searching the
    /// full index. Home uses this after it has grouped the indexed titles.
    func meta(for title: JellyfinIndexedTitle) -> NuvioMeta? {
        meta(for: title, requestedContentId: title.contentId)
    }

    func serverAccessSnapshot(for serverIDs: Set<String>? = nil) -> [String: JellyfinServerAccess] {
        ensureActiveProfile()
        var result: [String: JellyfinServerAccess] = [:]
        for server in JellyfinServerStore.shared.servers {
            if let serverIDs, !serverIDs.contains(server.id) { continue }
            guard let baseURL = server.baseURL else { continue }
            result[server.id] = JellyfinServerAccess(
                baseURL: baseURL,
                accessToken: JellyfinCredentialStore.token(forServerID: server.id)
            )
        }
        return result
    }

    /// `requestedContentId` preserves `meta(forContentId:)`'s episode IDs when
    /// the lookup matched through a raw Jellyfin item ID or another alias.
    func meta(for title: JellyfinIndexedTitle, requestedContentId: String) -> NuvioMeta? {
        let accessByID = serverAccessSnapshot(for: [title.serverID])
        return Self.meta(
            for: title,
            requestedContentId: requestedContentId,
            serverAccessByID: accessByID,
            episodeTitleTemplate: L10n.resolvedFormatTemplate("jellyfin_episode_fallback_title", fallback: "Episode %d"),
            locale: AppLocaleManager.shared.locale
        )
    }

    nonisolated static func meta(
        for title: JellyfinIndexedTitle,
        requestedContentId: String,
        serverAccessByID: [String: JellyfinServerAccess],
        artworkTitle: JellyfinIndexedTitle? = nil,
        episodeTitleTemplate: String = "Episode %d",
        locale: Locale = .current
    ) -> NuvioMeta? {
        guard let access = serverAccessByID[title.serverID] else { return nil }
        let baseURL = access.baseURL
        let token = access.accessToken
        let artwork = artworkTitle ?? title

        func imageURL(itemId: String, type: String, tag: String?) -> String? {
            guard let tag else { return nil }
            return JellyfinClient.imageURL(baseURL: baseURL, itemId: itemId, imageType: type, tag: tag, accessToken: token)?.absoluteString
        }

        let isSeries = title.type == "series"
        let videos: [NuvioVideo]? = isSeries
            ? title.items
                .compactMap { file -> NuvioVideo? in
                    guard let season = file.season, let episode = file.episode else { return nil }
                    return NuvioVideo(
                        id: "\(requestedContentId):\(season):\(episode)",
                        title: file.episodeName ?? String(format: episodeTitleTemplate, locale: locale, episode),
                        season: season,
                        episode: episode,
                        thumbnail: imageURL(itemId: file.itemId, type: "Primary", tag: file.episodeImageTag),
                        overview: file.episodeOverview,
                        released: file.episodePremiereDate,
                        rating: nil
                    )
                }
                .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
            : nil

        return NuvioMeta(
            id: title.contentId,
            name: title.name,
            description: title.overview,
            posterUrl: imageURL(itemId: artwork.itemId, type: "Primary", tag: artwork.primaryImageTag),
            backgroundUrl: imageURL(itemId: artwork.itemId, type: "Backdrop", tag: artwork.backdropImageTag),
            logoUrl: nil,
            imdbId: title.imdbId,
            tmdbId: title.tmdbId,
            type: title.type,
            year: title.year,
            genres: title.genres,
            rating: title.communityRating,
            releaseInfo: title.year.map(String.init),
            runtime: title.runTimeTicks.map(Self.formattedRuntime),
            cast: title.cast,
            director: title.directors,
            writer: nil,
            certification: title.officialRating,
            country: nil,
            released: title.premiereDate,
            status: nil,
            videos: videos,
            trailerYtIds: nil,
            externalRatings: nil,
            posterShape: artwork.primaryImageAspectRatio.map {
                CollectionTileShape.fromAspectRatio($0).rawValue
            }
        )
    }

    /// Adds summaries returned when a collection folder is opened. This
    /// profile-scoped in-memory cache keeps folder-only items out of synced
    /// Home rows and is repopulated when a folder is browsed again.
    func storeOnDemandTitles(
        _ incoming: [JellyfinIndexedTitle],
        forServerID serverID: String,
        baseURL: URL,
        userID: String,
        profileScope: String,
        accessToken: String
    ) {
        ensureActiveProfile()
        let identity = OnDemandIdentity(
            baseURLString: baseURL.absoluteString,
            userID: userID,
            profileScope: profileScope,
            accessToken: accessToken
        )
        guard currentOnDemandIdentity(serverID: serverID) == identity else {
            onDemandTitlesByServerID.removeValue(forKey: serverID)
            onDemandIdentityByServerID.removeValue(forKey: serverID)
            return
        }
        if onDemandIdentityByServerID[serverID] != identity {
            onDemandTitlesByServerID.removeValue(forKey: serverID)
            onDemandIdentityByServerID[serverID] = identity
        }
        let syncedIDs = Set((titlesByServerID[serverID] ?? []).map(\.contentId))
        var updated = onDemandTitlesByServerID[serverID] ?? []
        for title in incoming where title.serverID == serverID && !syncedIDs.contains(title.contentId) {
            if let index = updated.firstIndex(where: { $0.contentId == title.contentId }) {
                let existing = updated[index]
                var replacement = title
                if replacement.items.isEmpty && !existing.items.isEmpty {
                    replacement.items = existing.items
                }
                updated[index] = replacement
            } else {
                updated.append(title)
            }
        }
        onDemandTitlesByServerID[serverID] = updated
    }

    private func titleWithEpisodesForDetailsIfNeeded(_ title: JellyfinIndexedTitle) async -> JellyfinIndexedTitle? {
        guard title.type == "series", title.items.isEmpty else { return title }
        let profileID = loadedProfileID
        let profileScope = ProfileSettings.activeProfileScope
        guard let server = JellyfinServerStore.shared.server(id: title.serverID),
              let baseURL = server.baseURL,
              !server.userId.isEmpty else { return title }
        let token = JellyfinCredentialStore.token(forServerID: server.id, profileScope: profileScope)
        guard !token.isEmpty else { return nil }

        let fetched: [JellyfinMediaItem]
        do {
            fetched = try await JellyfinClient(baseURL: baseURL, accessToken: token, serverKind: server.serverKind)
                .episodes(seriesId: title.itemId, userId: server.userId)
        } catch {
            guard !Task.isCancelled,
                  isCurrentDetailContext(profileID: profileID, profileScope: profileScope, server: server, token: token) else {
                return nil
            }
            return title
        }
        guard !Task.isCancelled,
              isCurrentDetailContext(profileID: profileID, profileScope: profileScope, server: server, token: token) else {
            return nil
        }

        var updated = title
        updated.items = fetched.compactMap { episode in
            guard let season = episode.parentIndexNumber,
                  let episodeNumber = episode.indexNumber else { return nil }
            return JellyfinIndexedItem(
                itemId: episode.id,
                container: episode.container,
                size: episode.sizeBytes,
                mediaSourceId: episode.mediaSourceId,
                season: season,
                episode: episodeNumber,
                episodeName: episode.name,
                episodeOverview: episode.overview,
                episodePremiereDate: episode.premiereDate,
                episodeImageTag: episode.primaryImageTag
            )
        }
        guard !updated.items.isEmpty else { return title }

        if var synced = titlesByServerID[server.id],
           let index = synced.firstIndex(where: { $0.contentId == title.contentId }) {
            synced[index] = updated
            var updatedByServer = titlesByServerID
            updatedByServer[server.id] = synced
            guard persist(updatedByServer) else { return title }
            titlesByServerID = updatedByServer
        } else {
            storeOnDemandTitles(
                [updated],
                forServerID: server.id,
                baseURL: baseURL,
                userID: server.userId,
                profileScope: profileScope,
                accessToken: token
            )
        }
        return updated
    }

    private func isCurrentDetailContext(
        profileID: String,
        profileScope: String,
        server: JellyfinServerConfig,
        token: String
    ) -> Bool {
        ensureActiveProfile()
        guard loadedProfileID == profileID,
              (ProfileSettings.activeProfileID ?? "default") == profileID,
              ProfileSettings.activeProfileScope == profileScope,
              let currentServer = JellyfinServerStore.shared.server(id: server.id),
              currentServer.baseURLString == server.baseURLString,
              currentServer.userId == server.userId,
              JellyfinSessionManager.shared.isConnectedToActiveProfile(for: server.id) else { return false }
        return JellyfinCredentialStore.token(forServerID: server.id, profileScope: profileScope) == token
    }

    nonisolated private static func formattedRuntime(ticks: Int64) -> String {
        let minutes = Int(ticks / 10_000_000 / 60)
        guard minutes > 0 else { return "" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return hours > 0 ? "\(hours)h \(remainder)m" : "\(minutes)m"
    }

    func replace(titles: [JellyfinIndexedTitle], forServerID serverID: String) throws {
        ensureActiveProfile()
        var updatedTitles = titlesByServerID
        updatedTitles[serverID] = titles
        guard persist(updatedTitles) else {
            throw IndexError.persistenceFailed
        }
        titlesByServerID = updatedTitles
        let syncedIDs = Set(titles.filter { $0.type != "boxset" }.map(\.contentId))
        onDemandTitlesByServerID[serverID]?.removeAll { syncedIDs.contains($0.contentId) }
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    func removeAll(forServerID serverID: String) {
        ensureActiveProfile()
        var updatedTitles = titlesByServerID
        updatedTitles.removeValue(forKey: serverID)
        guard persist(updatedTitles) else {
            print("Nuvio Jellyfin library index write failed")
            return
        }
        titlesByServerID = updatedTitles
        onDemandTitlesByServerID.removeValue(forKey: serverID)
        onDemandIdentityByServerID.removeValue(forKey: serverID)
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    private static let storageDirectoryName = "jellyfinLibraryIndex"
    private static var storageKey: String {
        let profileId = ProfileSettings.activeProfileID ?? "default"
        return "jellyfinLibraryIndex.\(profileId)"
    }

    private func persist(_ titles: [String: [JellyfinIndexedTitle]]) -> Bool {
        guard let data = try? JSONEncoder().encode(titles),
              LargePayloadStore.write(data, key: Self.storageKey, directory: Self.storageDirectoryName) else {
            return false
        }
        ProfileSettings.current.removeObject(forKey: SettingsKey.jellyfinLibraryIndex)
        UserDefaults.standard.removeObject(forKey: SettingsKey.jellyfinLibraryIndex)
        return true
    }

    private static func load() -> [String: [JellyfinIndexedTitle]] {
        let key = storageKey
        let data: Data? = {
            if let fileData = LargePayloadStore.read(key: key, directory: storageDirectoryName) {
                return fileData
            }
            guard let legacy = ProfileSettings.current.data(forKey: SettingsKey.jellyfinLibraryIndex) ?? UserDefaults.standard.data(forKey: SettingsKey.jellyfinLibraryIndex) else {
                return nil
            }
            if LargePayloadStore.write(legacy, key: key, directory: storageDirectoryName) {
                ProfileSettings.current.removeObject(forKey: SettingsKey.jellyfinLibraryIndex)
                UserDefaults.standard.removeObject(forKey: SettingsKey.jellyfinLibraryIndex)
            }
            return legacy
        }()
        guard let data,
              let decoded = try? JSONDecoder().decode([String: [JellyfinIndexedTitle]].self, from: data) else {
            return [:]
        }
        return decoded
    }

}
