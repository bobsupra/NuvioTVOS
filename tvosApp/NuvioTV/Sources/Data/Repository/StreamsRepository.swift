//
//  StreamsRepository.swift
//  NuvioTV
//
//  App-lifetime stream discovery, modeled after Android StreamsRepository:
//  one stateful group per compatible add-on, concurrent fetches, request-key
//  caching so returning from playback reuses results without re-querying.
//

import Foundation

/// Shared stream discovery used by Details and player source switching.
/// Jobs outlive DetailsViewModel so playback / leaving details never cancel
/// an in-flight search.
@MainActor
final class StreamsRepository: ObservableObject {
    static let shared = StreamsRepository()

    /// Bounded per-add-on stream request timeout (seconds), matching Android TV's
    /// 60 s OkHttp read timeout so slow cold searches (e.g. uncached scrapers)
    /// can finish instead of timing out at 15 s.
    nonisolated static let streamRequestTimeout: TimeInterval = 60
    /// The AIOStreams running here waits up to 20 s for its own add-ons (the
    /// "Nuvio plugins" card); Nuvio waits a little longer, so AIOStreams' answer
    /// with what it has still arrives instead of nothing.
    nonisolated static let builtInAIORequestTimeout: TimeInterval = 25
    /// A hosted AIOStreams (an instance somewhere else) waits for its own
    /// add-ons as long as its owner set, Usenet indexers included, and caches
    /// what it finds, so allow extra headroom beyond `streamRequestTimeout`.
    nonisolated static let hostedAIORequestTimeout: TimeInterval = 75

    @Published private(set) var state = StreamsDiscoveryState()

    private var activeJob: Task<Void, Never>?
    private var activeRequestKey: String?
    private var activeAddonManifestURLs: [URL]?
    private var activeProfileID: String?
    private var activeRequestTimedOut = false
    private var activeRequestCompletedAt: Date?
    private var pendingFreshReloadKey: String?
    nonisolated static let cachedResultLifetime: TimeInterval = 900
    nonisolated(unsafe) private var profileChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var downloadsObserver: NSObjectProtocol?
    private var activeVideoID: String?
    private var activeTmdbIDHint: Int?
    /// Counts discovery runs, so work left over from an earlier run of the
    /// same request key can't change a newer one.
    private var discoveryRun = 0
    /// The current run's add-on subtitles once fetched, for Plex streams
    /// that arrive after them.
    private var runExternalSubtitles: (run: Int, subtitles: [NuvioSubtitle])?

    /// Actor-backed success-only cache (no permanent failure entries).
    private static let manifestCache = StreamManifestCache()

    /// Its own for a phone that plays by itself (`PhoneOwn`); everything else shares one.
    init() {
        profileChangeObserver = NotificationCenter.default.addObserver(
            forName: ProfileSettings.activeProfileChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resetForProfileChange()
            }
        }
        downloadsObserver = NotificationCenter.default.addObserver(
            forName: DownloadManager.changed,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDownloads()
            }
        }
    }

    deinit {
        if let profileChangeObserver {
            NotificationCenter.default.removeObserver(profileChangeObserver)
        }
        if let downloadsObserver {
            NotificationCenter.default.removeObserver(downloadsObserver)
        }
    }

    func resetForProfileChange() {
        activeJob?.cancel()
        activeJob = nil
        activeRequestKey = nil
        activeAddonManifestURLs = nil
        activeProfileID = nil
        activeRequestTimedOut = false
        activeRequestCompletedAt = nil
        pendingFreshReloadKey = nil
        activeVideoID = nil
        activeTmdbIDHint = nil
        runExternalSubtitles = nil
        discoveryRun &+= 1
        state = StreamsDiscoveryState()
    }

    // MARK: - Request key

    nonisolated static func requestKey(
        type: String,
        videoId: String,
        season: Int? = nil,
        episode: Int? = nil
    ) -> String {
        "\(type)::\(videoId)::\(season.map(String.init) ?? "")::\(episode.map(String.init) ?? "")"
    }

    nonisolated static func requestConfigurationMatches(
        activeRequestKey: String?,
        requestKey: String,
        activeAddonManifestURLs: [URL]?,
        configuredAddonManifestURLs: [URL],
        activeProfileID: String? = nil,
        currentProfileID: String? = nil
    ) -> Bool {
        activeRequestKey == requestKey
            && activeAddonManifestURLs == configuredAddonManifestURLs
            && activeProfileID == currentProfileID
    }

    /// Parse `tt1234567:1:5`-style series episode ids into season/episode.
    nonisolated static func seasonEpisode(fromVideoId videoId: String) -> (season: Int?, episode: Int?) {
        let parts = videoId.split(separator: ":")
        guard parts.count >= 3,
              let season = Int(parts[parts.count - 2]),
              let episode = Int(parts[parts.count - 1]) else {
            return (nil, nil)
        }
        return (season, episode)
    }

    nonisolated static func baseContentId(from videoId: String) -> String {
        let parts = videoId.split(separator: ":")
        guard parts.count >= 3,
              Int(parts[parts.count - 2]) != nil,
              Int(parts[parts.count - 1]) != nil else {
            return videoId
        }
        return parts.dropLast(2).joined(separator: ":")
    }

    /// Sent once `state` has the downloads that came or went. The title's page reads `state` only
    /// while add-ons still answer.
    nonisolated static let downloadsChanged = Notification.Name("nuvio.tv.streams.downloadsChanged")
    static let downloadsGroupID = "local.downloads"
    nonisolated static let iptvVODGroupID = "local.iptv.vod"

    /// Groups from the viewer's own libraries, which come before the add-ons.
    private static let libraryGroupIDs: Set<String> = [downloadsGroupID, "local.smb", "local.jellyfin", "local.emby"]

    private func downloadsStreamGroup(videoId: String) -> AddonStreamGroup? {
        let streams = DownloadManager.shared.streams(for: videoId)
        guard !streams.isEmpty else { return nil }
        return AddonStreamGroup(addonId: Self.downloadsGroupID, displayName: DownloadItem.sourceName, streams: streams, isLoading: false)
    }

    /// A download that arrived or went while its title's list is open, or since: the list is
    /// kept for the title, and not built again when it is opened next.
    private func updateDownloads() {
        guard let activeVideoID, let activeRequestKey, state.requestKey == activeRequestKey else { return }
        var groups = state.groups
        let shown = groups.firstIndex { $0.addonId == Self.downloadsGroupID }
        let downloads = downloadsStreamGroup(videoId: activeVideoID)
        guard downloads?.streams.map(\.id) != shown.map({ groups[$0].streams.map(\.id) }) else { return }
        if let shown { groups.remove(at: shown) }
        if var downloads {
            if let external = runExternalSubtitles, external.run == discoveryRun {
                downloads.streams = downloads.streams.map { $0.mergingExternalSubtitles(external.subtitles) }
            }
            groups.insert(downloads, at: 0)
        }
        let isEmpty = groups.allSatisfy(\.streams.isEmpty)
        state = StreamsDiscoveryState(
            requestKey: activeRequestKey,
            revision: state.revision &+ 1,
            groups: groups,
            isAnyLoading: state.isAnyLoading,
            emptyStateReason: isEmpty ? state.emptyStateReason ?? (state.isAnyLoading ? nil : .noStreamsFound) : nil,
            hasResolvedTargets: state.hasResolvedTargets
        )
        NotificationCenter.default.post(name: Self.downloadsChanged, object: nil)
    }

    private func localStreamGroup(videoId: String) -> AddonStreamGroup? {
        let contentId = Self.baseContentId(from: videoId)
        let episode = Self.seasonEpisode(fromVideoId: videoId)
        let servers = Dictionary(uniqueKeysWithValues: SMBServerStore.shared.servers.map { ($0.id, $0) })
        let streams = SMBLibraryIndex.shared.files(
            forContentId: contentId,
            season: episode.season,
            episode: episode.episode
        ).compactMap { file -> NuvioStream? in
            guard let server = servers[file.serverID] else { return nil }
            return NuvioStream(
                url: file.streamPath(hostAndPort: server.hostAndPort),
                name: server.displayName,
                description: ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file),
                addonName: "Local (SMB)",
                addonLogoURL: IntegrationLogo.smb.streamLogoReference,
                filename: file.filename,
                videoSize: file.size
            )
        }
        guard !streams.isEmpty else { return nil }
        return AddonStreamGroup(
            addonId: "local.smb",
            displayName: "Local (SMB)",
            streams: streams,
            isLoading: false
        )
    }

    private func jellyfinStreamGroup(videoId: String) -> AddonStreamGroup? {
        mediaBrowserStreamGroup(videoId: videoId, serverKind: .jellyfin)
    }

    private func embyStreamGroup(videoId: String) -> AddonStreamGroup? {
        mediaBrowserStreamGroup(videoId: videoId, serverKind: .emby)
    }

    private func mediaBrowserStreamGroup(videoId: String, serverKind: JellyfinServerKind) -> AddonStreamGroup? {
        let contentId = Self.baseContentId(from: videoId)
        let episode = Self.seasonEpisode(fromVideoId: videoId)
        let matchingTitles = JellyfinLibraryIndex.shared.titles(matching: contentId)
        guard !matchingTitles.isEmpty else { return nil }

        let servers = Dictionary(uniqueKeysWithValues: JellyfinServerStore.shared.servers
            .filter { $0.serverKind == serverKind }
            .map { ($0.id, $0) })
        guard !servers.isEmpty else { return nil }

        let logoReference: String = serverKind == .emby
            ? IntegrationLogo.emby.streamLogoReference
            : IntegrationLogo.jellyfin.streamLogoReference
        var streams: [NuvioStream] = []

        for title in matchingTitles {
            guard let server = servers[title.serverID],
                  let baseURL = server.baseURL else { continue }
            let token = JellyfinCredentialStore.token(forServerID: server.id)
            let matchingItems = title.items
                .filter { $0.season == episode.season && $0.episode == episode.episode }
            for item in matchingItems {
                guard let url = item.streamURL(baseURL: baseURL, accessToken: token, serverKind: serverKind) else { continue }
                streams.append(
                    NuvioStream(
                        url: url.absoluteString,
                        name: server.displayName,
                        description: item.size.map {
                            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                        },
                        addonName: serverKind.displayName,
                        addonLogoURL: logoReference,
                        videoSize: item.size
                    )
                )
            }
        }
        guard !streams.isEmpty else { return nil }
        return AddonStreamGroup(
            addonId: serverKind.addonID,
            displayName: serverKind.displayName,
            streams: streams,
            isLoading: false
        )
    }

    /// Sidecar subtitle files for the items about to be offered, read from the
    /// server with a short limit so a slow server never holds up the list.
    private func plexTracks(videoId: String) async -> [String: PlexOfferedTracks] {
        let contentId = Self.baseContentId(from: videoId)
        let episode = Self.seasonEpisode(fromVideoId: videoId)
        var requests: [(ratingKey: String, client: PlexClient, baseURL: URL, token: String)] = []
        for title in PlexLibraryIndex.shared.titles(matching: contentId) {
            guard let client = PlexSessionManager.shared.client(forServerID: title.serverID) else { continue }
            for item in title.items where item.season == episode.season && item.episode == episode.episode {
                requests.append((item.ratingKey, client, client.baseURL, client.token))
            }
        }
        guard !requests.isEmpty else { return [:] }
        return await withTaskGroup(of: (String, PlexOfferedTracks).self) { group in
            for request in requests {
                group.addTask {
                    let found = (try? await request.client.tracks(ratingKey: request.ratingKey)) ?? PlexClient.ItemTracks()
                    let subtitles = found.externalSubtitles.compactMap { subtitle in
                        PlexClient.subtitleURL(baseURL: request.baseURL, key: subtitle.key, token: request.token).map {
                            NuvioSubtitle(url: $0.absoluteString, language: subtitle.languageCode, label: subtitle.title)
                        }
                    }
                    return (request.ratingKey, PlexOfferedTracks(subtitles: subtitles, parts: found.parts))
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return ("", PlexOfferedTracks())
            }
            var result: [String: PlexOfferedTracks] = [:]
            for await (ratingKey, tracks) in group {
                if ratingKey.isEmpty { group.cancelAll(); break }
                result[ratingKey] = tracks
                if result.count == requests.count { group.cancelAll(); break }
            }
            return result
        }
    }

    private func plexStreamGroup(videoId: String, tracks: [String: PlexOfferedTracks] = [:]) -> AddonStreamGroup? {
        let contentId = Self.baseContentId(from: videoId)
        let episode = Self.seasonEpisode(fromVideoId: videoId)
        let matchingTitles = PlexLibraryIndex.shared.titles(matching: contentId)
        guard !matchingTitles.isEmpty else { return nil }

        var streams: [NuvioStream] = []
        for title in matchingTitles {
            guard let server = PlexServerStore.shared.server(id: title.serverID),
                  let baseURL = server.baseURL else { continue }
            let token = PlexCredentialStore.token(forServerID: server.id)
            for item in title.items where item.season == episode.season && item.episode == episode.episode {
                PlexPlaybackSync.shared.streamOffered(
                    PlexPlaybackSync.Item(serverID: server.id, ratingKey: item.ratingKey, durationMs: item.durationMs)
                )
                let itemTracks = tracks[item.ratingKey]
                let itemSubtitles = itemTracks?.subtitles ?? []
                // One stream per file: other versions and parts of a split file.
                for file in item.files {
                    guard let url = PlexClient.streamURL(baseURL: baseURL, partKey: file.partKey) else { continue }
                    let label = PlexStreamLabel.label(
                        for: file,
                        tracks: itemTracks?.parts[file.partKey],
                        serverName: server.displayName
                    )
                    streams.append(
                        NuvioStream(
                            url: url.absoluteString,
                            name: label.name,
                            description: label.description,
                            addonName: "Plex",
                            subtitles: itemSubtitles,
                            addonLogoURL: IntegrationLogo.plex.streamLogoReference,
                            videoSize: file.sizeBytes,
                            httpHeaders: [PlexClient.tokenHeader: token]
                        )
                    )
                }
                // Last, for files the player can't decode: the server converts it.
                if let url = PlexClient.transcodeURL(baseURL: baseURL, ratingKey: item.ratingKey, session: UUID().uuidString) {
                    streams.append(
                        NuvioStream(
                            url: url.absoluteString,
                            name: PlexStreamLabel.convertName,
                            description: PlexStreamLabel.convertDescription(
                                L10n.string("plex_stream_convert", fallback: "Convert on server (1080p) · use if the file won't play"),
                                serverName: server.displayName
                            ),
                            addonName: "Plex",
                            subtitles: itemSubtitles,
                            addonLogoURL: IntegrationLogo.plex.streamLogoReference,
                            httpHeaders: [PlexClient.tokenHeader: token]
                        )
                    )
                }
            }
        }
        guard !streams.isEmpty else { return nil }
        return AddonStreamGroup(
            addonId: "local.plex",
            displayName: "Plex",
            streams: streams,
            isLoading: false
        )
    }

    /// For a lookup in a Plex library too large to sync that outlasted the
    /// wait: adds its streams to the list if the same run of it is still
    /// open, after the other owned groups (SMB, Jellyfin) and before the
    /// add-ons.
    private func addPlexStreams(whenFinished lookup: Task<Bool, Never>, requestKey: String, videoId: String, run: Int) {
        Task { [weak self] in
            guard await lookup.value, let self, self.isCurrentRun(run, requestKey: requestKey) else { return }
            let tracks = await self.plexTracks(videoId: videoId)
            guard self.isCurrentRun(run, requestKey: requestKey),
                  var plex = self.plexStreamGroup(videoId: videoId, tracks: tracks) else { return }
            // Arriving after the add-on subtitles were merged into the list.
            if let external = self.runExternalSubtitles, external.run == run {
                plex.streams = plex.streams.map { $0.mergingExternalSubtitles(external.subtitles) }
            }
            var groups = self.state.groups
            if let index = groups.firstIndex(where: { $0.addonId == plex.addonId }) {
                groups[index] = plex
            } else {
                groups.insert(plex, at: groups.prefix { Self.libraryGroupIDs.contains($0.addonId) }.count)
            }
            // Only the groups change. The loading and resolved-targets flags
            // stay as they are: the in-player picker stops once targets are
            // resolved and no group is loading.
            self.state = StreamsDiscoveryState(
                requestKey: requestKey,
                revision: self.state.revision &+ 1,
                groups: groups,
                isAnyLoading: self.state.isAnyLoading,
                emptyStateReason: nil,
                hasResolvedTargets: self.state.hasResolvedTargets
            )
        }
    }

    private func isCurrentRun(_ run: Int, requestKey: String) -> Bool {
        discoveryRun == run && activeRequestKey == requestKey && state.requestKey == requestKey
    }

    // MARK: - Public API

    /// CloudStream stream searches of the current request were stopped as Details was left
    /// (CS3Bridge): the next load of it looks for its streams again, rather than skipping a
    /// request that hasn't really finished. Its groups still arriving aren't shown.
    func forgetUnfinishedRequest() {
        activeRequestKey = nil
        activeRequestTimedOut = false
        activeRequestCompletedAt = nil
    }

    /// Invalidates cached discovery for the given key and guarantees the next
    /// `load` for that key bypasses both in-memory reuse and `URLCache`.
    func invalidateForFreshReload(
        type: String,
        videoId: String,
        season: Int? = nil,
        episode: Int? = nil
    ) {
        let se = (season == nil && episode == nil)
            ? Self.seasonEpisode(fromVideoId: videoId)
            : (season, episode)
        let key = Self.requestKey(type: type, videoId: videoId, season: se.0, episode: se.1)
        pendingFreshReloadKey = key
        if activeRequestKey == key {
            activeJob?.cancel()
            activeJob = nil
            activeRequestKey = nil
            activeRequestTimedOut = false
            activeRequestCompletedAt = nil
        }
    }

    nonisolated static func shouldReuseCachedDiscovery(
        requestConfigurationMatches: Bool,
        hasResolvedTargets: Bool,
        isAnyLoading: Bool,
        hasEmptyStateReason: Bool,
        completedAt: Date?,
        now: Date = Date(),
        forceRefresh: Bool,
        lifetime: TimeInterval = cachedResultLifetime
    ) -> Bool {
        guard !forceRefresh, requestConfigurationMatches else { return false }
        if isAnyLoading { return true }
        guard hasResolvedTargets || hasEmptyStateReason else { return false }
        guard let completedAt else { return true }
        let age = now.timeIntervalSince(completedAt)
        return age >= 0 && age < lifetime
    }

    /// `ignoresStoredAnswers` (the source picker's Refresh) asks the add-ons again even
    /// while they let their last answer be reused; `forceRefresh` alone only restarts the search.
    func load(
        type: String,
        videoId: String,
        season: Int? = nil,
        episode: Int? = nil,
        forceRefresh: Bool = false,
        ignoresStoredAnswers: Bool = false,
        titleHint: String? = nil,
        yearHint: Int? = nil,
        tmdbIDHint: Int? = nil
    ) {
        let se = (season == nil && episode == nil)
            ? Self.seasonEpisode(fromVideoId: videoId)
            : (season, episode)
        let key = Self.requestKey(type: type, videoId: videoId, season: se.0, episode: se.1)
        let addonManifestURLs = CinemetaCatalogRepository.configuredStreamAddonManifestURLs
        let currentProfileID = ProfileSettings.activeProfileID ?? "default"
        let current = state
        let consumedPendingFreshReload = pendingFreshReloadKey == key
        if consumedPendingFreshReload {
            pendingFreshReloadKey = nil
        }
        let configMatches = Self.requestConfigurationMatches(
            activeRequestKey: activeRequestKey,
            requestKey: key,
            activeAddonManifestURLs: activeAddonManifestURLs,
            configuredAddonManifestURLs: addonManifestURLs,
            activeProfileID: activeProfileID,
            currentProfileID: currentProfileID
        )
        let effectiveForceRefresh = forceRefresh || consumedPendingFreshReload
        let isExpiredCompletedCache = !effectiveForceRefresh
            && configMatches
            && !current.isAnyLoading
            && (current.hasResolvedTargets || current.emptyStateReason != nil)
            && activeRequestCompletedAt.map { Date().timeIntervalSince($0) >= Self.cachedResultLifetime } == true

        if Self.shouldReuseCachedDiscovery(
            requestConfigurationMatches: configMatches,
            hasResolvedTargets: current.hasResolvedTargets,
            isAnyLoading: current.isAnyLoading,
            hasEmptyStateReason: current.emptyStateReason != nil,
            completedAt: activeRequestCompletedAt,
            forceRefresh: effectiveForceRefresh
        ) {
            print("[StreamsRepo] skip reload key=\(key) groups=\(current.groups.count) loading=\(current.isAnyLoading)")
            return
        }

        let effectiveIgnoresStoredAnswers = ignoresStoredAnswers || consumedPendingFreshReload || isExpiredCompletedCache
        activeRequestKey = key
        activeVideoID = videoId
        activeTmdbIDHint = tmdbIDHint
        activeAddonManifestURLs = addonManifestURLs
        activeProfileID = currentProfileID
        activeRequestTimedOut = false
        activeRequestCompletedAt = nil
        state = StreamsDiscoveryState(
            requestKey: key,
            revision: state.revision &+ 1,
            groups: [],
            isAnyLoading: true,
            hasResolvedTargets: false
        )
        activeJob?.cancel()
        activeJob = Task { [weak self] in
            await self?.runDiscovery(
                requestKey: key,
                type: type,
                videoId: videoId,
                addonManifestURLs: addonManifestURLs,
                ignoresStoredAnswers: effectiveIgnoresStoredAnswers,
                titleHint: titleHint,
                yearHint: yearHint,
                tmdbIDHint: tmdbIDHint
            )
        }
    }

    func reload(
        type: String,
        videoId: String,
        season: Int? = nil,
        episode: Int? = nil
    ) {
        load(type: type, videoId: videoId, season: season, episode: episode, forceRefresh: true)
    }

    /// Action for `collectStreams` when inspecting a previously timed-out in-flight request.
    nonisolated enum StaleRequestAction: Equatable {
        case reuseCurrent
        case returnExistingPlayable
        case forceRefresh
    }

    nonisolated static func staleRequestAction(
        requestMatchesKey: Bool,
        isAnyLoading: Bool,
        hasTimedOut: Bool,
        hasPlayableStream: Bool,
        forceRefresh: Bool
    ) -> StaleRequestAction {
        guard !forceRefresh, requestMatchesKey, isAnyLoading, hasTimedOut else {
            return .reuseCurrent
        }
        return hasPlayableStream ? .returnExistingPlayable : .forceRefresh
    }

    nonisolated static func hasPlayableStream(in streams: [NuvioStream]) -> Bool {
        streams.contains { !$0.isNotPlayable && ($0.url != nil || $0.infoHash != nil) }
    }

    /// Whether any group's playable streams should start `collectStreams`'s grace
    /// countdown. The IPTV Portal copy is resolved locally right away and sits after
    /// add-ons as a fallback, so it must not cut off slower add-ons after 2.5 s.
    nonisolated static func hasGraceTriggeringStream(in groups: [AddonStreamGroup]) -> Bool {
        groups.contains { group in
            group.addonId != iptvVODGroupID && hasPlayableStream(in: group.streams)
        }
    }

    /// One-shot collect for player source switching / next-episode resolve.
    /// Reuses an in-flight or completed request for the same key.
    ///
    /// `waitRule` is Settings → Stream Selection → Stream Selection Timeout
    /// for a caller that auto-selects. `sourceFilter` is that caller's
    /// Auto-play Source Scope: only streams it may pick count as playable
    /// while waiting. `isPickable` narrows them further to what the caller's
    /// other rules would pick. Every stream is still returned.
    ///
    /// When `earlyMatch` returns true for the accumulated streams, returns immediately
    /// instead of waiting for the playable grace period or slower add-ons.
    func collectStreams(
        type: String,
        videoId: String,
        season: Int? = nil,
        episode: Int? = nil,
        forceRefresh: Bool = false,
        ignoresStoredAnswers: Bool? = nil,
        waitRule: StreamSelectionTimeout.Rule = .automatic,
        sourceFilter: StreamAutoPlaySources.Filter? = nil,
        isPickable: ((NuvioStream) -> Bool)? = nil,
        earlyMatch: (([NuvioStream]) -> Bool)? = nil
    ) async -> [NuvioStream] {
        let se = (season == nil && episode == nil)
            ? Self.seasonEpisode(fromVideoId: videoId)
            : (season, episode)
        let key = Self.requestKey(type: type, videoId: videoId, season: se.0, episode: se.1)
        let existingSnapshot = state
        let staleAction = Self.staleRequestAction(
            requestMatchesKey: existingSnapshot.requestKey == key && activeRequestKey == key,
            isAnyLoading: existingSnapshot.isAnyLoading,
            hasTimedOut: activeRequestTimedOut,
            hasPlayableStream: Self.hasPlayableStream(in: existingSnapshot.allStreams),
            forceRefresh: forceRefresh
        )
        if staleAction == .returnExistingPlayable {
            print("[StreamsRepo] Returning \(existingSnapshot.allStreams.count) streams immediately for previously timed-out key=\(key).")
            return existingSnapshot.allStreams
        }

        let effectiveForceRefresh = forceRefresh || staleAction == .forceRefresh
        let effectiveIgnoresStoredAnswers = ignoresStoredAnswers ?? effectiveForceRefresh
        if staleAction == .forceRefresh {
            print("[StreamsRepo] Forcing refresh for previously timed-out empty key=\(key).")
        }
        load(
            type: type,
            videoId: videoId,
            season: se.0,
            episode: se.1,
            forceRefresh: effectiveForceRefresh,
            ignoresStoredAnswers: effectiveIgnoresStoredAnswers
        )

        var firstPlayableTime: Date?
        var matchedRevision: UInt64?
        var hasPlayable = false
        var startsGracePeriod = false
        let playableGracePeriod: TimeInterval = 2.5
        let maxWaitTimeout: TimeInterval
        switch waitRule {
        case .automatic: maxWaitTimeout = 12.0
        // A longer chosen wait is honoured while nothing playable has come.
        case .seconds(let seconds): maxWaitTimeout = max(12.0, Double(seconds))
        // Every add-on, with the hard stop the other apps use.
        case .unlimited: maxWaitTimeout = 60.0
        }
        let startTime = Date()

        // Wait until this key is no longer loading (or a newer key took over).
        while !Task.isCancelled {
            let snapshot = state
            if snapshot.requestKey == key, snapshot.hasResolvedTargets {
                if !snapshot.isAnyLoading {
                    return snapshot.allStreams
                }

                // This runs on the main actor every 50 ms: the filters and the match read every stream, so only
                // for new results.
                if matchedRevision != snapshot.revision {
                    matchedRevision = snapshot.revision
                    var groups = snapshot.groups
                    if let sourceFilter {
                        groups = sourceFilter.candidateGroups(from: groups)
                    }
                    if let isPickable {
                        for index in groups.indices {
                            groups[index].streams = groups[index].streams.filter(isPickable)
                        }
                    }
                    let pickable = groups.flatMap(\.streams)
                    // Main's early return, for a stream this caller may pick.
                    if let earlyMatch, earlyMatch(pickable) {
                        print("[StreamsRepo] Early return for key=\(key) with \(snapshot.allStreams.count) streams (preferred match arrived).")
                        return snapshot.allStreams
                    }
                    hasPlayable = Self.hasPlayableStream(in: pickable)
                    startsGracePeriod = Self.hasGraceTriggeringStream(in: groups)
                }

                if hasPlayable {
                    switch waitRule {
                    // Only the IPTV Portal's copy so far, a fallback that is there right away.
                    case .automatic where !startsGracePeriod:
                        break
                    case .automatic:
                        if firstPlayableTime == nil {
                            firstPlayableTime = Date()
                        } else if let first = firstPlayableTime, Date().timeIntervalSince(first) >= playableGracePeriod {
                            print("[StreamsRepo] Early return for key=\(key) with \(snapshot.allStreams.count) streams (grace period elapsed, avoiding hung providers).")
                            return snapshot.allStreams
                        }
                    case .seconds(let seconds):
                        // The chosen wait is over: pick from what has arrived.
                        if Date().timeIntervalSince(startTime) >= Double(seconds) {
                            return snapshot.allStreams
                        }
                    case .unlimited:
                        break
                    }
                }
            }
            if Date().timeIntervalSince(startTime) >= maxWaitTimeout {
                if snapshot.requestKey == key && snapshot.isAnyLoading {
                    activeRequestTimedOut = true
                }
                print("[StreamsRepo] Max wait timeout reached for key=\(key) (\(snapshot.allStreams.count) streams).")
                return snapshot.requestKey == key ? snapshot.allStreams : []
            }
            if activeRequestKey != key, snapshot.requestKey != key {
                // A different search replaced ours mid-wait; return whatever
                // we still hold for the original key if any, else empty.
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return state.requestKey == key ? state.allStreams : []
    }

    /// Whether anything has a stream for this title or episode: the viewer's
    /// own libraries, the add-ons, and the plugins when none of those does
    /// (one plugin's search can take many requests). Leaves the shared search
    /// that Details and the player use alone (the calendar's "Available" tag
    /// asks this), and stops at the first source that has one.
    static func hasAnyStream(type: String, videoId: String) async -> Bool {
        if isInOwnLibrary(videoId: videoId) { return true }
        if await hasAnyAddonStream(type: type, videoId: videoId) { return true }
        guard !Task.isCancelled else { return false }
        return await hasAnyPluginStream(type: type, videoId: videoId)
    }

    /// On a network share, Jellyfin, Emby or Plex, by the indexes already on
    /// this Apple TV: no request.
    private static func isInOwnLibrary(videoId: String) -> Bool {
        let contentId = baseContentId(from: videoId)
        let (season, episode) = seasonEpisode(fromVideoId: videoId)
        let shares = Set(SMBServerStore.shared.servers.map(\.id))
        if SMBLibraryIndex.shared.files(forContentId: contentId, season: season, episode: episode)
            .contains(where: { shares.contains($0.serverID) }) { return true }
        let mediaServers = Set(JellyfinServerStore.shared.servers.map(\.id))
        if JellyfinLibraryIndex.shared.titles(matching: contentId).contains(where: { title in
            mediaServers.contains(title.serverID)
                && title.items.contains { $0.season == season && $0.episode == episode }
        }) { return true }
        return PlexLibraryIndex.shared.titles(matching: contentId).contains { title in
            PlexServerStore.shared.server(id: title.serverID) != nil
                && title.items.contains { $0.season == season && $0.episode == episode }
        }
    }

    /// Plugins asked at once for one title or episode.
    private static let pluginProbeConcurrency = 3

    private static func hasAnyPluginStream(type: String, videoId: String) async -> Bool {
        guard !PluginStreamDiscovery.targets(type: type).isEmpty else { return false }
        let pluginId = await pluginVideoId(for: videoId)
        var targets = PluginStreamDiscovery.targets(type: type, videoID: pluginId)[...]
        guard !targets.isEmpty, !Task.isCancelled else { return false }
        return await withTaskGroup(of: Bool?.self) { group in
            func askNext() {
                guard let target = targets.popFirst() else { return }
                group.addTask {
                    let found = await PluginStreamDiscovery.fetchGroup(target: target, type: type, videoID: pluginId)
                    return found.streams.contains { !$0.isNotPlayable }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(pluginProbeTimeout))
                return nil
            }
            var running = 0
            for _ in 0..<pluginProbeConcurrency where !targets.isEmpty {
                askNext()
                running += 1
            }
            for await answer in group {
                // nil: time is up.
                guard let found = answer, !found else {
                    group.cancelAll()
                    return answer == true
                }
                running -= 1
                if !targets.isEmpty {
                    askNext()
                    running += 1
                }
                if running == 0 { break }
            }
            group.cancelAll()
            return false
        }
    }

    /// Whether any enabled add-on has a stream for this title or episode.
    static func hasAnyAddonStream(type: String, videoId: String) async -> Bool {
        let manifestURLs = CinemetaCatalogRepository.configuredStreamAddonManifestURLs
        guard !manifestURLs.isEmpty else { return false }
        let manifests = await loadManifestsConcurrently(urls: manifestURLs)
        let streamURLs: [URL] = manifestURLs.compactMap { manifestURL in
            guard let manifest = manifests[manifestURL],
                  manifest.supportsResource("stream", type: type, id: videoId) else { return nil }
            return AddonTransportUrls.buildResourceURL(
                manifestURL: manifestURL, resource: "stream", type: type, id: videoId
            )
        }
        guard !streamURLs.isEmpty else { return false }
        return await withTaskGroup(of: Bool.self) { group in
            for url in streamURLs {
                group.addTask { await Self.hasPlayableStream(at: url) }
            }
            for await found in group where found {
                group.cancelAll()
                return true
            }
            return false
        }
    }

    /// A shorter wait than a real search: a slow add-on only delays the tag.
    nonisolated static let availabilityProbeTimeout: TimeInterval = 12
    /// For all plugins together: some search several sites one after another.
    nonisolated static let pluginProbeTimeout: TimeInterval = 25

    /// One add-on's answer, fetched and decoded off the main actor. Message
    /// rows ("no results", "configure me") don't count. A 404 that still
    /// lists streams counts, as in `fetchStreams` (Peerflix answers so).
    nonisolated private static func hasPlayableStream(at url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.timeoutInterval = availabilityProbeTimeout
        request.setValue("Mozilla/5.0 (AppleTV; tvOS 18.0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode || http.statusCode == 404,
              let decoded = try? JSONDecoder().decode(StreamAddonResponse.self, from: data) else { return false }
        return (decoded.streams ?? []).contains { raw in
            guard let stream = raw.toNuvioStream(addonName: "") else { return false }
            return !stream.isNotPlayable
        }
    }

    // MARK: - Discovery

    private func iptvVODStreamGroup(
        videoId: String,
        type: String,
        titleHint: String?,
        yearHint: Int?,
        tmdbIDHint: Int?
    ) async -> AddonStreamGroup? {
        let streams: [NuvioStream] = await withTaskGroup(of: [NuvioStream]?.self) { group in
            group.addTask {
                await IPTVVODLibraryIndex.shared.resolveStreams(
                    videoId: videoId,
                    type: type,
                    titleHint: titleHint,
                    yearHint: yearHint,
                    tmdbIDHint: tmdbIDHint
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
        guard !streams.isEmpty else { return nil }
        return AddonStreamGroup(
            addonId: Self.iptvVODGroupID,
            displayName: L10n.string("iptv_vod_stream_group_title", fallback: "IPTV Portal"),
            streams: streams,
            isLoading: false
        )
    }

    private func runDiscovery(requestKey: String, type: String, videoId: String,
                              addonManifestURLs: [URL],
                              ignoresStoredAnswers: Bool,
                              titleHint: String? = nil,
                              yearHint: Int? = nil,
                              tmdbIDHint: Int? = nil) async {
        guard !Task.isCancelled else { return }
        discoveryRun &+= 1
        let run = discoveryRun
        // A title in a Plex library too large to sync is looked up while due
        // syncs run. A lookup slower than the wait adds its streams later.
        let lookupStarted = Date()
        let plexLookup = PlexSessionManager.shared.startOversizedLookup(contentId: Self.baseContentId(from: videoId), type: type)
        await PlexSessionManager.shared.syncDueServersBeforeStreamList()
        guard !Task.isCancelled else { return }
        if let plexLookup {
            let remaining = PlexSessionManager.streamListLookupWait - Date().timeIntervalSince(lookupStarted)
            if !(await PlexSessionManager.shared.waitForLookup(plexLookup, timeout: remaining)) {
                addPlexStreams(whenFinished: plexLookup, requestKey: requestKey, videoId: videoId, run: run)
            }
            guard !Task.isCancelled else { return }
        }
        let plexTracks = await plexTracks(videoId: videoId)
        guard !Task.isCancelled else { return }
        let iptvGroup = await iptvVODStreamGroup(
            videoId: videoId,
            type: type,
            titleHint: titleHint,
            yearHint: yearHint,
            tmdbIDHint: tmdbIDHint
        )
        guard !Task.isCancelled else { return }
        let ownedGroups = [
            downloadsStreamGroup(videoId: videoId),
            localStreamGroup(videoId: videoId),
            jellyfinStreamGroup(videoId: videoId),
            embyStreamGroup(videoId: videoId),
            plexStreamGroup(videoId: videoId, tracks: plexTracks)
        ]
            .compactMap { $0 }
        let trailingGroups = iptvGroup.map { [$0] } ?? []
        // The owned groups as shown now, with Plex streams a slow lookup added.
        func currentOwnedGroups() -> [AddonStreamGroup] {
            (state.requestKey == requestKey ? state.groups : ownedGroups)
                .filter { $0.addonId != Self.iptvVODGroupID }
        }
        state = StreamsDiscoveryState(
            requestKey: requestKey,
            revision: state.revision &+ 1,
            groups: ownedGroups + trailingGroups,
            isAnyLoading: true
        )

        let enabledURLs = addonManifestURLs
        // AIOStreams is still starting: its group waits for it.
        let startingAIO = AIOStreamsHost.startingAddonURL(besides: enabledURLs) != nil
        // Plugin scrapers run beside the add-ons, one group each (Android parity); an AniList
        // title is asked by its IMDb id, as add-ons that don't take anilist: ids are, and so is
        // an anime id no integration converts, when a plugin is on to ask.
        let pluginVideoId = await Self.pluginVideoId(for: videoId, hasPlugins: !PluginStreamDiscovery.targets(type: type).isEmpty)
        guard !Task.isCancelled else { return }
        let pluginTargets = PluginStreamDiscovery.targets(type: type, videoID: pluginVideoId)
        // One group per scraper, or per repository with Settings → Plugins →
        // Group plugin providers by repository.
        let pluginGroups = PluginStreamDiscovery.providerGroups(for: pluginTargets)

        guard !enabledURLs.isEmpty || !pluginTargets.isEmpty || startingAIO else {
            let finalGroups = currentOwnedGroups() + trailingGroups
            activeRequestCompletedAt = Date()
            recordQualityBadges(groups: finalGroups, videoId: videoId, tmdbIDHint: tmdbIDHint, profileID: activeProfileID)
            state = StreamsDiscoveryState(
                requestKey: requestKey,
                revision: state.revision &+ 1,
                groups: finalGroups,
                isAnyLoading: false,
                emptyStateReason: finalGroups.isEmpty ? .noAddonsConfigured : nil,
                hasResolvedTargets: true
            )
            return
        }

        // Load missing manifests concurrently (app-lifetime cache).
        var manifestsByURL: [URL: StreamAddonManifest] = [:]
        if !enabledURLs.isEmpty {
            manifestsByURL = await Self.loadManifestsConcurrently(urls: enabledURLs)
        }
        guard !Task.isCancelled else { return }

        // An AniList title: add-ons that don't take anilist: ids are asked by Kitsu or IMDb.
        let alternatives = await Self.aniListAlternatives(
            for: videoId, type: type, resource: "stream", manifests: enabledURLs.compactMap { manifestsByURL[$0] })
        // The AIOStreams addon may be asked by the converted id as well.
        let aioAlternatives = await Self.aioAlternatives(
            for: videoId, have: alternatives, aioPresent: enabledURLs.contains(where: AIOStreamsHost.isAIOAddon))
        guard !Task.isCancelled else { return }

        // Preserve configured order; only include stream-capable, id-compatible add-ons.
        var targets: [StreamAddonTarget] = []
        for url in enabledURLs {
            guard let manifest = manifestsByURL[url] else { continue }
            let requestIds: [String]
            if AIOStreamsHost.isAIOAddon(url) {
                // The AIOStreams addon may be asked by two ids (an AniList title).
                requestIds = AIOStreamsHost.requestIDs(videoId: videoId, alternatives: aioAlternatives) {
                    manifest.supportsResource("stream", type: type, id: $0)
                }
            } else {
                requestIds = AniListStreamIds.requestID(
                    for: manifest, resource: "stream", type: type, videoId: videoId, alternatives: alternatives
                ).map { [$0] } ?? []
            }
            guard !requestIds.isEmpty else { continue }
            let displayName = CinemetaCatalogRepository.streamAddonDisplayName(
                for: url,
                manifestName: manifest.displayName
            )
            targets.append(
                StreamAddonTarget(
                    addonId: Self.stableAddonId(manifest: manifest, manifestURL: url),
                    displayName: displayName,
                    manifestURL: url,
                    logo: manifest.logo,
                    requestIds: requestIds,
                    ignoresStoredAnswers: ignoresStoredAnswers
                )
            )
        }

        let resolvedLocalGroups = currentOwnedGroups() + trailingGroups
        let hasExternalSubtitleCandidates = Self.hasExternalSubtitleCandidates(
            ownedGroups: resolvedLocalGroups,
            manifests: Array(manifestsByURL.values)
        )
        guard !targets.isEmpty || !pluginTargets.isEmpty || startingAIO || hasExternalSubtitleCandidates else {
            let unreachable = enabledURLs.filter { manifestsByURL[$0] == nil }
                .map { CinemetaCatalogRepository.streamAddonDisplayName(for: $0) }
            activeRequestCompletedAt = Date()
            recordQualityBadges(groups: resolvedLocalGroups, videoId: videoId, tmdbIDHint: tmdbIDHint, profileID: activeProfileID)
            state = StreamsDiscoveryState(
                requestKey: requestKey,
                revision: state.revision &+ 1,
                groups: resolvedLocalGroups,
                isAnyLoading: false,
                emptyStateReason: !resolvedLocalGroups.isEmpty ? nil
                    : unreachable.isEmpty ? .noCompatibleAddons : .addonsUnreachable(unreachable),
                hasResolvedTargets: true
            )
            return
        }

        // Create every group as loading *before* any request so chips appear immediately.
        var addonGroups = targets.map {
            AddonStreamGroup(
                addonId: $0.addonId,
                displayName: $0.displayName,
                streams: [],
                isLoading: true,
                error: nil
            )
        }
        var lastGroups: [AddonStreamGroup] = []
        if startingAIO {
            // The group waiting for AIOStreams goes where its addon was placed among
            // the add-ons (Settings → Add-ons); never moved, last as before.
            let waiting = AddonStreamGroup(addonId: Self.startingAIOGroupID, displayName: "AIOStreams", streams: [], isLoading: true, error: nil)
            if let index = Self.startingAIOIndex(targets: targets) {
                addonGroups.insert(waiting, at: index)
            } else {
                lastGroups = [waiting]
            }
        }
        let initialGroups = currentOwnedGroups() + addonGroups + pluginGroups.map {
            AddonStreamGroup(addonId: $0.groupID, displayName: $0.displayName, streams: [], isLoading: true, error: nil)
        } + lastGroups + trailingGroups
        state = StreamsDiscoveryState(
            requestKey: requestKey,
            revision: state.revision &+ 1,
            groups: initialGroups,
            isAnyLoading: true,
            emptyStateReason: nil,
            hasResolvedTargets: true
        )

        await withTaskGroup(of: GroupUpdate.self) { group in
            for target in targets {
                group.addTask { [weak self] in
                    await Self.fetchAddonGroup(target: target, type: type, videoId: videoId) { [weak self] partial in
                        await self?.applyPartial(partial, requestKey: requestKey)
                    }
                }
            }
            if startingAIO {
                group.addTask { [weak self] in
                    await Self.fetchStartingAIOGroup(type: type, videoId: videoId, ignoresStoredAnswers: ignoresStoredAnswers) { [weak self] partial in
                        await self?.applyPartial(partial, requestKey: requestKey)
                    }
                }
            }
            for target in pluginGroups {
                group.addTask { [weak self] in
                    let result = await PluginStreamDiscovery.fetchGroup(
                        target,
                        type: type,
                        videoID: pluginVideoId,
                        onPartial: { [weak self] partial in
                            await self?.applyPartial(partial, requestKey: requestKey)
                        }
                    )
                    return GroupUpdate(addonId: target.groupID, group: result)
                }
            }

            for await update in group {
                guard !Task.isCancelled else { break }
                guard self.activeRequestKey == requestKey else { break }
                // Keep isAnyLoading true for the whole stream phase so the last
                // group completing cannot drop observers before external subtitles.
                apply(update: update, requestKey: requestKey, forceLoading: true)
            }
        }

        guard !Task.isCancelled, activeRequestKey == requestKey else { return }

        // Stream groups are done, but smart subtitle matching must not run until
        // external subtitle decoration finishes. Stay "loading" through that step.
        publish(groups: state.groups, requestKey: requestKey, forceLoading: true)

        let episodeSE = Self.seasonEpisode(fromVideoId: videoId)
        let subtitleContext = (tmdbIDHint != nil || titleHint != nil || yearHint != nil || episodeSE.season != nil)
            ? SubtitleLookupContext(
                tmdbId: tmdbIDHint,
                title: titleHint,
                year: yearHint,
                season: episodeSE.season,
                episode: episodeSE.episode
            )
            : nil
        let externalSubtitles = await Self.fetchExternalSubtitles(
            type: type,
            videoId: videoId,
            manifestURLs: enabledURLs,
            context: subtitleContext
        )
        guard !Task.isCancelled, activeRequestKey == requestKey else { return }
        runExternalSubtitles = (run, externalSubtitles)

        let groupsSnapshot = state.groups
        var finalGroups: [AddonStreamGroup]
        if externalSubtitles.isEmpty {
            finalGroups = groupsSnapshot
        } else {
            finalGroups = await Task.detached(priority: .userInitiated) {
                Self.mergingExternalSubtitles(externalSubtitles, into: groupsSnapshot)
            }.value
            guard !Task.isCancelled, activeRequestKey == requestKey else { return }
            let mergedIDs = Set(finalGroups.map(\.addonId))
            let addedDuringMerge = state.groups.filter { !mergedIDs.contains($0.addonId) }
            if !addedDuringMerge.isEmpty {
                let mergedAdditions = Self.mergingExternalSubtitles(externalSubtitles, into: addedDuringMerge)
                for addition in mergedAdditions {
                    let insertIndex = finalGroups.prefix { Self.libraryGroupIDs.contains($0.addonId) }.count
                    finalGroups.insert(addition, at: insertIndex)
                }
            }
        }
        publish(groups: finalGroups, requestKey: requestKey, forceLoading: false)
        recordQualityBadges(groups: finalGroups, videoId: videoId, tmdbIDHint: tmdbIDHint, profileID: activeProfileID)
        print(
            "[StreamsRepo] done key=\(requestKey) groups=\(finalGroups.count) streams=\(finalGroups.flatMap(\.streams).count) empty=\(String(describing: state.emptyStateReason)) subtitles=\(externalSubtitles.count)"
        )
    }

    /// Streams a group got while it still searches — a plugin's, or the first
    /// of the AIOStreams addon's two answers; ignored once the
    /// group has finished (the final list wins).
    private func applyPartial(_ partial: AddonStreamGroup, requestKey: String) {
        guard activeRequestKey == requestKey,
              state.requestKey == requestKey,
              let index = state.groups.firstIndex(where: { $0.addonId == partial.addonId }),
              state.groups[index].isLoading else { return }
        var groups = state.groups
        groups[index] = partial
        publish(groups: groups, requestKey: requestKey, forceLoading: true)
    }

    private func apply(update: GroupUpdate, requestKey: String, forceLoading: Bool) {
        var groups = state.groups
        guard let index = groups.firstIndex(where: { $0.addonId == update.addonId }) else { return }
        groups[index] = update.group
        publish(groups: groups, requestKey: requestKey, forceLoading: forceLoading)
        if !update.group.streams.isEmpty, let videoId = activeVideoID {
            recordQualityBadges(groups: [update.group], videoId: videoId, tmdbIDHint: activeTmdbIDHint, profileID: activeProfileID)
        }
    }

    private func recordQualityBadges(
        groups: [AddonStreamGroup],
        videoId: String,
        tmdbIDHint: Int?,
        profileID: String?
    ) {
        let streams = groups.flatMap(\.streams)
        guard !streams.isEmpty else { return }
        Task.detached(priority: .utility) {
            guard let summary = CatalogQualityParser.summary(from: streams) else { return }
            await MainActor.run {
                CatalogQualityBadgeStore.shared.recordSummary(
                    summary,
                    forVideoId: videoId,
                    tmdbIDHint: tmdbIDHint,
                    profileID: profileID
                )
            }
        }
    }

    private func publish(groups: [AddonStreamGroup], requestKey: String, forceLoading: Bool) {
        let groupLoading = groups.contains(where: \.isLoading)
        let anyLoading = forceLoading || groupLoading
        if !anyLoading && activeRequestKey == requestKey {
            activeRequestTimedOut = false
            activeRequestCompletedAt = Date()
        }
        let emptyReason: StreamsEmptyStateReason? = {
            if anyLoading { return nil }
            if groups.contains(where: { !$0.streams.isEmpty }) { return nil }
            if groups.isEmpty { return .noCompatibleAddons }
            return .noStreamsFound
        }()
        state = StreamsDiscoveryState(
            requestKey: requestKey,
            revision: state.revision &+ 1,
            groups: groups,
            isAnyLoading: anyLoading,
            emptyStateReason: emptyReason,
            hasResolvedTargets: true
        )
    }

    // MARK: - Per-add-on fetch

    private struct StreamAddonTarget {
        let addonId: String
        let displayName: String
        let manifestURL: URL
        let logo: String?
        /// The ids it is asked by; [] = the title's own. One: the title's own, or for an
        /// AniList title an add-on doesn't take, its Kitsu or IMDb id. Two (the
        /// AIOStreams addon for an AniList title): asked by both at once, merged.
        var requestIds: [String] = []
        let ignoresStoredAnswers: Bool
    }

    /// Other ids of a title for add-ons that don't take its own but offer `resource`: an AniList
    /// title's Kitsu, MAL, AniDB, IMDb and TMDB ids; a Cinemeta anime's AniList, Kitsu, MAL and
    /// AniDB ones; the IMDb id of a title whose id has an add-on's prefix.
    nonisolated static func aniListAlternatives(
        for videoId: String,
        type: String,
        resource: String,
        manifests: [StreamAddonManifest]
    ) async -> [String] {
        let someoneNeeds = manifests.contains { manifest in
            !manifest.supportsResource(resource, type: type, id: videoId)
                && (manifest.resources ?? []).contains { $0.name.caseInsensitiveCompare(resource) == .orderedSame }
        }
        guard someoneNeeds else { return [] }
        if AniListMetaBuilder.isAniListID(videoId) || AnimeSource.isOtherSourceTitle(videoId) {
            return await AniListStreamIds.alternatives(for: videoId)
        }
        // An add-on's prefix before the IMDb id: add-ons that take IMDb ids are asked by the
        // IMDb id, and add-ons that take only anime ids as for the Cinemeta title.
        if let imdbID = imdbRequestID(forAddonPrefixed: videoId) {
            return [imdbID] + (await AniListStreamIds.cinemetaAlternatives(for: imdbID))
        }
        // A Cinemeta anime, for add-ons that take only anime ids (kitsu:, anilist:, mal:, anidb:).
        return await AniListStreamIds.cinemetaAlternatives(for: videoId)
    }

    /// The IMDb id in a title id that has an add-on's prefix before it, with the episode kept:
    /// "addon:tt0944947" gives "tt0944947", and "addon:tt0944947:1:2" gives "tt0944947:1:2".
    /// nil for any other id, an IMDb id without a prefix included.
    nonisolated static func imdbRequestID(forAddonPrefixed videoId: String) -> String? {
        let parts = videoId.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 4,
              !parts[0].isEmpty,
              NuvioMeta.canonicalImdbID(from: parts[0]) == nil,
              let imdbID = NuvioMeta.canonicalImdbID(from: parts[1]) else { return nil }
        guard parts.count == 4 else { return imdbID }
        guard let season = Int(parts[2]), season >= 0,
              let episode = Int(parts[3]), episode > 0 else { return nil }
        return "\(imdbID):\(season):\(episode)"
    }

    /// The id plugins are asked by: the title's own; an AniList title's IMDb id (plugins take
    /// IMDb and TMDB ids), as add-ons that don't take anilist: ids are asked by it; the IMDb id
    /// of an anime id no anime integration converts (the Kitsu add-on's titles: Usenet Direct
    /// searches by IMDb), when there are plugins to ask; or the IMDb id of a title whose id has
    /// an add-on's prefix.
    nonisolated static func pluginVideoId(for videoId: String, hasPlugins: Bool = true) async -> String {
        if let imdbID = imdbRequestID(forAddonPrefixed: videoId) { return imdbID }
        if AniListMetaBuilder.isAniListID(videoId) || AnimeSource.isOtherSourceTitle(videoId),
           let converted = await AniListStreamIds.alternatives(for: videoId).first(where: { $0.hasPrefix("tt") }) {
            return converted
        }
        guard hasPlugins else { return videoId }
        return await AniListStreamIds.pluginIMDbID(for: videoId) ?? videoId
    }

    /// The converted ids of an AniList title for the AIOStreams addon
    /// (AIOStreams' "Anime searches"), also when no other add-on needs them or "Ask Other
    /// Add-ons" is off: that setting decides for AIOStreams.
    nonisolated static func aioAlternatives(for videoId: String, have alternatives: [String], aioPresent: Bool) async -> [String] {
        guard aioPresent, AniListMetaBuilder.isAniListID(videoId) || AnimeSource.isOtherSourceTitle(videoId),
              AIOStreamsHost.animeRequestSetting != .aniList else { return alternatives }
        guard alternatives.isEmpty else { return alternatives }
        return await AniListStreamIds.convertedIDs(for: videoId)
    }

    typealias PartialGroupHandler = @Sendable (AddonStreamGroup) async -> Void

    private struct GroupUpdate {
        let addonId: String
        let group: AddonStreamGroup
    }

    // The AIOStreams addon while AIOStreams starts.
    private static let startingAIOGroupID = "aio.experiment.starting"

    /// Where the group waiting for AIOStreams goes among `targets`: before the
    /// first one at or after the add-on AIOStreams was placed before; nil when
    /// it was never moved (or that add-on is gone), so it stays last.
    private static func startingAIOIndex(targets: [StreamAddonTarget]) -> Int? {
        let defaults = ProfileSettings.current
        guard let placedBefore = AIOStreamsHost.addonPlacedBefore(in: defaults) else { return nil }
        let configured = CinemetaCatalogRepository.configuredStreamAddonPreferences(in: defaults)
            .compactMap { CinemetaCatalogRepository.normalizedManifestURL(from: $0.url)?.absoluteString }
        guard let position = configured.firstIndex(of: placedBefore) else { return nil }
        let atOrAfter = Set(configured[position...])
        if let index = targets.firstIndex(where: { atOrAfter.contains($0.manifestURL.absoluteString) }) {
            return index
        }
        // Every add-on from there on gives no group: after the last add-on that does.
        let installed = Set(configured)
        return targets.lastIndex(where: { installed.contains($0.manifestURL.absoluteString) }).map { $0 + 1 } ?? 0
    }

    /// Waits (up to 20 s) for AIOStreams to start, then asks its addon like
    /// any other; the group replaces the waiting one.
    private static func fetchStartingAIOGroup(
        type: String,
        videoId: String,
        ignoresStoredAnswers: Bool,
        onPartial: PartialGroupHandler? = nil
    ) async -> GroupUpdate {
        let waiting = AddonStreamGroup(addonId: startingAIOGroupID, displayName: "AIOStreams", streams: [], isLoading: false, error: nil)
        guard let url = await AIOStreamsHost.waitForAddon(seconds: 20) else {
            return GroupUpdate(addonId: startingAIOGroupID, group: waiting)
        }
        let manifests = await loadManifestsConcurrently(urls: [url])
        guard let manifest = manifests[url] else {
            return GroupUpdate(addonId: startingAIOGroupID, group: waiting)
        }
        let alternatives = await aioAlternatives(for: videoId, have: [], aioPresent: true)
        let requestIds = AIOStreamsHost.requestIDs(videoId: videoId, alternatives: alternatives) {
            manifest.supportsResource("stream", type: type, id: $0)
        }
        guard !requestIds.isEmpty else {
            return GroupUpdate(addonId: startingAIOGroupID, group: waiting)
        }
        let target = StreamAddonTarget(
            addonId: stableAddonId(manifest: manifest, manifestURL: url),
            displayName: CinemetaCatalogRepository.streamAddonDisplayName(for: url, manifestName: manifest.displayName),
            manifestURL: url,
            logo: manifest.logo,
            requestIds: requestIds,
            ignoresStoredAnswers: ignoresStoredAnswers
        )
        // The first of two answers goes in the waiting group's place.
        let waitingID = startingAIOGroupID
        let partial: PartialGroupHandler? = onPartial.map { handler -> PartialGroupHandler in
            { group in
                await handler(AddonStreamGroup(addonId: waitingID, displayName: group.displayName, streams: group.streams, isLoading: true, error: nil))
            }
        }
        let update = await fetchAddonGroup(target: target, type: type, videoId: videoId, onPartial: partial)
        return GroupUpdate(addonId: startingAIOGroupID, group: update.group)
    }

    /// Stable instance id matching Android: `addon:<manifestId>:<manifestUrl>`.
    /// Multiple installs of the same add-on (Torrentio/AIO configs) share
    /// `manifest.id` but must remain distinct groups and SwiftUI identities.
    nonisolated static func stableAddonId(manifestId: String, manifestURL: URL) -> String {
        let id = manifestId.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedId = id.isEmpty ? "unknown" : id
        return "addon:\(resolvedId):\(manifestURL.absoluteString)"
    }

    nonisolated private static func stableAddonId(manifest: StreamAddonManifest, manifestURL: URL) -> String {
        stableAddonId(manifestId: manifest.id, manifestURL: manifestURL)
    }

    /// Off the main thread (as `fetchStreams`): as static members of this main-actor class they
    /// ran on it, so every add-on's answer was decoded, turned into streams and its titles
    /// parsed there, holding Details up for 200-330 ms as it opened.
    nonisolated private static func fetchAddonGroup(
        target: StreamAddonTarget,
        type: String,
        videoId: String,
        onPartial: PartialGroupHandler? = nil
    ) async -> GroupUpdate {
        // AIOStreams listening again after the Home screen.
        await AIOStreamsHost.waitWhileWaking(for: target.manifestURL)
        let ids = target.requestIds.isEmpty ? [videoId] : target.requestIds
        if ids.count > 1 {
            return await fetchMergedAddonGroup(target: target, type: type, ids: ids, onPartial: onPartial)
        }
        guard let streamURL = AddonTransportUrls.buildResourceURL(
            manifestURL: target.manifestURL,
            resource: "stream",
            type: type,
            id: ids[0]
        ) else {
            return GroupUpdate(
                addonId: target.addonId,
                group: AddonStreamGroup(
                    addonId: target.addonId,
                    displayName: target.displayName,
                    streams: [],
                    isLoading: false,
                    error: "Invalid stream URL"
                )
            )
        }

        do {
            let streams = try await fetchStreamsRetrying(from: streamURL, target: target)
            let presentedStreams = await DebridStreamPresentation.present(streams: streams)
            return GroupUpdate(
                addonId: target.addonId,
                group: AddonStreamGroup(
                    addonId: target.addonId,
                    displayName: target.displayName,
                    streams: presentedStreams,
                    isLoading: false,
                    error: nil
                )
            )
        } catch {
            let message = (error as? URLError)?.code == .timedOut
                ? "Timed out"
                : error.localizedDescription
            print("[StreamsRepo] failed \(AddonTransportUrls.diagnosticDescription(for: target.manifestURL, error: error))")
            return GroupUpdate(
                addonId: target.addonId,
                group: AddonStreamGroup(
                    addonId: target.addonId,
                    displayName: target.displayName,
                    streams: [],
                    isLoading: false,
                    error: message
                )
            )
        }
    }

    /// One retry for a connection that broke off before an answer.
    nonisolated private static func fetchStreamsRetrying(from streamURL: URL, target: StreamAddonTarget) async throws -> [NuvioStream] {
        var attempt = 0
        while true {
            do {
                return try await fetchStreams(
                    from: streamURL, addonName: target.displayName, logo: target.logo,
                    ignoresStoredAnswers: target.ignoresStoredAnswers)
            } catch {
                guard attempt == 0, StreamRequestRetryPolicy.shouldRetry(error) else { throw error }
                attempt += 1
            }
        }
    }

    /// The AIOStreams addon asked by two ids at once (an
    /// AniList title, AIOStreams' "Anime searches"). The first answer shows
    /// at once; the group is the streams of both, in the order of the ids,
    /// each once. The times go to the AIOStreams log and sheet.
    nonisolated private static func fetchMergedAddonGroup(
        target: StreamAddonTarget,
        type: String,
        ids: [String],
        onPartial: PartialGroupHandler?
    ) async -> GroupUpdate {
        let begin = Date()
        var results: [Int: Result<[NuvioStream], Error>] = [:]
        var seconds: [Int: TimeInterval] = [:]
        await withTaskGroup(of: (Int, Result<[NuvioStream], Error>, TimeInterval).self) { group in
            for (index, id) in ids.enumerated() {
                group.addTask {
                    let start = Date()
                    guard let url = AddonTransportUrls.buildResourceURL(
                        manifestURL: target.manifestURL, resource: "stream", type: type, id: id
                    ) else {
                        return (index, .failure(URLError(.badURL)), 0)
                    }
                    do {
                        let streams = try await fetchStreamsRetrying(from: url, target: target)
                        return (index, .success(streams), Date().timeIntervalSince(start))
                    } catch {
                        return (index, .failure(error), Date().timeIntervalSince(start))
                    }
                }
            }
            for await (index, result, took) in group {
                results[index] = result
                seconds[index] = took
                if results.count < ids.count, let onPartial, case .success(let streams) = result, !streams.isEmpty {
                    let presented = await DebridStreamPresentation.present(streams: streams)
                    await onPartial(AddonStreamGroup(addonId: target.addonId, displayName: target.displayName, streams: presented, isLoading: true, error: nil))
                }
            }
        }
        let lists = ids.indices.compactMap { try? results[$0]?.get() }
        let merged = mergeStreamLists(lists)
        let parts = ids.indices.map { index -> String in
            let id = ids[index]
            let took = String(format: "%.1f s", seconds[index] ?? 0)
            switch results[index] {
            case .success(let streams): return "\(id) \(streams.count) in \(took)"
            case .failure(let error): return "\(id) failed (\((error as? URLError)?.code == .timedOut ? "timed out" : error.localizedDescription)) after \(took)"
            case .none: return "\(id) -"
            }
        }
        let summary = parts.joined(separator: " · ")
            + " · together \(merged.count) in \(String(format: "%.1f s", Date().timeIntervalSince(begin)))"
        await MainActor.run {
            AIOStreamsHost.shared.noteAnimeSearch(summary)
        }

        guard !lists.isEmpty else {
            var message = "No answer"
            if case .failure(let error) = results[0] {
                message = (error as? URLError)?.code == .timedOut ? "Timed out" : error.localizedDescription
            }
            return GroupUpdate(
                addonId: target.addonId,
                group: AddonStreamGroup(addonId: target.addonId, displayName: target.displayName, streams: [], isLoading: false, error: message)
            )
        }
        let presented = await DebridStreamPresentation.present(streams: merged)
        return GroupUpdate(
            addonId: target.addonId,
            group: AddonStreamGroup(addonId: target.addonId, displayName: target.displayName, streams: presented, isLoading: false, error: nil)
        )
    }

    /// Answers of one add-on to several requests as one list, in order: a
    /// stream a later answer repeats is left out — the same address, or the
    /// same torrent file or file (name and size) under the same name (so the
    /// same file through two debrid services stays twice). Within one answer
    /// nothing is left out.
    nonisolated static func mergeStreamLists(_ lists: [[NuvioStream]]) -> [NuvioStream] {
        var seen = Set<String>()
        var merged: [NuvioStream] = []
        for list in lists {
            var added = Set<String>()
            for stream in list {
                let keys = streamIdentityKeys(stream)
                if keys.contains(where: seen.contains) { continue }
                merged.append(stream)
                added.formUnion(keys)
            }
            seen.formUnion(added)
        }
        return merged
    }

    nonisolated private static func streamIdentityKeys(_ stream: NuvioStream) -> [String] {
        let label = stream.name ?? ""
        var keys: [String] = []
        if let url = stream.url, !url.isEmpty {
            keys.append("url:\(url)")
        }
        if let hash = stream.infoHash?.lowercased(), !hash.isEmpty {
            keys.append("hash:\(hash):\(stream.fileIdx ?? -1):\(label)")
        }
        if let file = stream.filename?.lowercased(), !file.isEmpty, let size = stream.videoSize, size > 0 {
            keys.append("file:\(file):\(size):\(label)")
        }
        return keys
    }

    enum StreamRequestRetryPolicy {
        static func shouldRetry(_ error: Error) -> Bool {
            guard let urlError = error as? URLError else { return false }
            // A timed-out request has already spent its wait; do not start a second one.
            return [.networkConnectionLost, .cannotConnectToHost].contains(urlError.code)
        }
    }

    /// How long a stream request to `url` may take.
    nonisolated static func requestTimeout(forStreamURL url: URL) -> TimeInterval {
        if AIOStreamsHost.isAIOAddon(url) { return builtInAIORequestTimeout }
        return isHostedAIOStreams(url) ? hostedAIORequestTimeout : streamRequestTimeout
    }

    /// Whether `url` belongs to an AIOStreams instance: its install address,
    /// and so each of its resources, runs `/stremio/<user UUID>/<password>/…`.
    nonisolated static func isHostedAIOStreams(_ url: URL) -> Bool {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "stremio"), index + 2 < parts.count else { return false }
        return UUID(uuidString: parts[index + 1]) != nil
    }

    nonisolated static func fetchStreams(
        from url: URL,
        addonName: String,
        logo: String?,
        ignoresStoredAnswers: Bool = false,
        session: URLSession = .shared
    ) async throws -> [NuvioStream] {
        var request = URLRequest(url: url)
        if ignoresStoredAnswers { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.timeoutInterval = requestTimeout(forStreamURL: url)
        request.setValue("Mozilla/5.0 (AppleTV; tvOS 18.0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 404 {
            // Some Stremio add-on hosts (e.g. Peerflix) return HTTP 404 when no streams exist
            // for the requested title rather than 200 with an empty list. Match Android StreamRepositoryImpl
            // and treat 404 as an empty stream result instead of a network failure.
            if let decoded = try? JSONDecoder().decode(StreamAddonResponse.self, from: data),
               let streams = decoded.streams, !streams.isEmpty {
                return streams.compactMap { raw in
                    guard let stream = raw.toNuvioStream(addonName: addonName) else { return nil }
                    return logo.map { stream.withAddonLogoURL($0) } ?? stream
                }
            }
            return []
        }
        guard 200..<300 ~= http.statusCode else {
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "Stream request failed (HTTP \(http.statusCode))."
            ])
        }
        let decoded = try JSONDecoder().decode(StreamAddonResponse.self, from: data)
        return (decoded.streams ?? []).compactMap { raw in
            guard let stream = raw.toNuvioStream(addonName: addonName) else { return nil }
            return logo.map { stream.withAddonLogoURL($0) } ?? stream
        }
    }

    /// The enabled add-ons that offer streams, by the name their streams
    /// carry, in the configured order. Plugins are not included. For
    /// Settings → Stream Selection → Allowed Addons.
    static func streamAddonDisplayNames() async -> [String] {
        let urls = CinemetaCatalogRepository.configuredStreamAddonManifestURLs
            .filter { !PluginAddonRegistry.isVirtualAddon($0) }
        let manifests = await loadManifestsConcurrently(urls: urls)
        var names: [String] = []
        for url in urls {
            guard let manifest = manifests[url],
                  (manifest.resources ?? []).contains(where: { $0.name.caseInsensitiveCompare("stream") == .orderedSame }) else { continue }
            let name = CinemetaCatalogRepository.streamAddonDisplayName(for: url, manifestName: manifest.displayName)
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    // MARK: - Manifest cache

    nonisolated private static func loadManifestsConcurrently(urls: [URL]) async -> [URL: StreamAddonManifest] {
        var result: [URL: StreamAddonManifest] = [:]
        var missing: [URL] = []

        for url in urls {
            if let cached = await manifestCache.success(for: url) {
                result[url] = cached
            } else if let entry = await StremioManifestDataCache.shared.cachedDataEntry(for: url),
                      let manifest = try? JSONDecoder().decode(StreamAddonManifest.self, from: entry.data) {
                // Home already holds this add-on's manifest response: the first
                // source search after a launch need not download it again.
                await manifestCache.storeSuccess(manifest, for: url)
                result[url] = manifest
            } else {
                missing.append(url)
            }
        }

        guard !missing.isEmpty else { return result }

        await withTaskGroup(of: (URL, StreamAddonManifest?).self) { group in
            for url in missing {
                group.addTask {
                    await AIOStreamsHost.waitWhileWaking(for: url)
                    let manifest = await fetchManifest(url)
                    return (url, manifest)
                }
            }
            for await (url, manifest) in group {
                // Success-only: a temporary failure must not block retries on the
                // next open (that recreated the "only Meteor" missing-addons case).
                if let manifest {
                    await manifestCache.storeSuccess(manifest, for: url)
                    result[url] = manifest
                } else {
                    print("[StreamsRepo] manifest fetch failed origin=\(AddonTransportUrls.diagnosticDescription(for: url)) (not cached)")
                }
            }
        }
        return result
    }

    private static let manifestSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        // Plugins with catalogs, metadata or ratings (virtual add-ons).
        PluginAddonURLProtocol.install(in: config)
        return URLSession(configuration: config)
    }()

    nonisolated private static func fetchManifest(_ url: URL) async -> StreamAddonManifest? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, response) = try? await manifestSession.data(for: request),
              let http = response as? HTTPURLResponse,
              200..<300 ~= http.statusCode,
              let manifest = try? JSONDecoder().decode(StreamAddonManifest.self, from: data) else {
            return nil
        }
        return manifest
    }

    /// Prefetch / reuse for CatalogRepository home rows when available.
    static func cachedManifest(for url: URL) async -> StreamAddonManifest? {
        await manifestCache.success(for: url)
    }

    static func storeManifest(_ manifest: StreamAddonManifest, for url: URL) async {
        await manifestCache.storeSuccess(manifest, for: url)
    }

    static func clearManifestCache() async {
        await manifestCache.removeAll()
    }

    // MARK: - External subtitles

    nonisolated private static func mergingExternalSubtitles(
        _ externalSubtitles: [NuvioSubtitle],
        into groups: [AddonStreamGroup]
    ) -> [AddonStreamGroup] {
        groups.map { group in
            var copy = group
            copy.streams = group.streams.map { $0.mergingExternalSubtitles(externalSubtitles) }
            return copy
        }
    }

    nonisolated static func hasExternalSubtitleCandidates(
        ownedGroups: [AddonStreamGroup],
        manifests: [any SubtitleManifestCapable]
    ) -> Bool {
        !ownedGroups.isEmpty && manifests.contains(where: \.hasSubtitlesResource)
    }

    nonisolated static func fetchExternalSubtitles(
        type: String,
        videoId: String,
        manifestURLs: [URL],
        videoHash: String? = nil,
        videoSize: Int64? = nil,
        filename: String? = nil,
        context: SubtitleLookupContext? = nil,
        preloadedManifests: [URL: StreamAddonManifest]? = nil,
        session: URLSession = .shared
    ) async -> [NuvioSubtitle] {
        guard !Task.isCancelled else { return [] }
        let hasExtras = (videoHash != nil && !videoHash!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (videoSize != nil && videoSize! > 0)
            || (filename != nil && !filename!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        var endpoints: [(name: String, subtitleURL: URL)] = []

        let manifests: [URL: StreamAddonManifest]
        if let preloadedManifests {
            manifests = preloadedManifests
        } else {
            manifests = await Self.loadManifestsConcurrently(urls: manifestURLs)
        }
        guard !Task.isCancelled else { return [] }
        let plan = await SubtitleLookupResolver.resolvePlan(
            id: videoId,
            type: type,
            filename: filename,
            context: context,
            manifests: manifestURLs.compactMap { manifests[$0] }
        )
        guard !Task.isCancelled else { return [] }
        let subtitleType = plan.subtitleType
        for url in manifestURLs {
            guard let manifest = manifests[url],
                  let requestId = plan.requestID(
                    for: manifest,
                    allowSyntheticExtrasFallback: hasExtras
                  ) else { continue }
            let name = CinemetaCatalogRepository.streamAddonDisplayName(
                for: url,
                manifestName: manifest.displayName
            )
            if let baseURL = AddonTransportUrls.buildResourceURL(
                manifestURL: url,
                resource: "subtitles",
                type: subtitleType,
                id: requestId
            ) {
                endpoints.append((name, baseURL))
            }
            if let extraURL = AddonTransportUrls.buildSubtitleURL(
                manifestURL: url,
                type: subtitleType,
                id: requestId,
                videoHash: videoHash,
                videoSize: videoSize,
                filename: filename
            ), !endpoints.contains(where: { $0.subtitleURL == extraURL }) {
                endpoints.append((name, extraURL))
            }
        }

        // Merged in the add-ons' order once all have answered: the order the answers come in
        // changes from one play to the next, and the automatic choice goes by position.
        var batches = [[NuvioSubtitle]](repeating: [], count: endpoints.count)
        await withTaskGroup(of: (Int, [NuvioSubtitle]).self) { group in
            for (position, endpoint) in endpoints.enumerated() {
                group.addTask {
                    guard !Task.isCancelled else { return (position, []) }
                    return (position, await Self.fetchSubtitles(from: endpoint.subtitleURL, source: endpoint.name, session: session))
                }
            }
            for await (position, batch) in group {
                batches[position] = batch
            }
        }
        guard !Task.isCancelled else { return [] }
        var accumulated: [NuvioSubtitle] = []
        var indexByURL: [String: Int] = [:]
        for subtitle in batches.joined() {
            if let index = indexByURL[subtitle.url] {
                // An add-on's second answer updates its own entry; an earlier add-on's entry is kept.
                if accumulated[index].source == subtitle.source {
                    accumulated[index] = subtitle
                }
            } else {
                indexByURL[subtitle.url] = accumulated.count
                accumulated.append(subtitle)
            }
        }
        return accumulated
    }

    nonisolated static func compatibleExternalSubtitleProviders(
        manifestURLs: [URL],
        manifests: [URL: StreamAddonManifest],
        type: String,
        id: String
    ) -> [(name: String, manifestURL: URL)] {
        externalSubtitleProviders(manifestURLs: manifestURLs, manifests: manifests, type: type, id: id, alternatives: [])
            .map { ($0.name, $0.manifestURL) }
    }

    /// Subtitle add-ons for `id`, each with the id it is asked by (an AniList title's Kitsu or
    /// IMDb id for one that doesn't take anilist: ids).
    nonisolated static func externalSubtitleProviders(
        manifestURLs: [URL],
        manifests: [URL: StreamAddonManifest],
        type: String,
        id: String,
        alternatives: [String]
    ) -> [(name: String, manifestURL: URL, id: String)] {
        manifestURLs.compactMap { url in
            guard let manifest = manifests[url],
                  let requestId = AniListStreamIds.requestID(
                    for: manifest, resource: "subtitles", type: type, videoId: id, alternatives: alternatives
                  ) else { return nil }
            let displayName = CinemetaCatalogRepository.streamAddonDisplayName(
                for: url,
                manifestName: manifest.displayName
            )
            return (displayName, url, requestId)
        }
    }

    nonisolated private static func fetchSubtitles(
        from url: URL,
        source: String,
        session: URLSession = .shared
    ) async -> [NuvioSubtitle] {
        await AIOStreamsHost.waitWhileWaking(for: url)
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue("Mozilla/5.0 (AppleTV; tvOS 18.0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
                return []
            }
            let decoded = try JSONDecoder().decode(StreamSubtitleResponse.self, from: data)
            return (decoded.subtitles ?? []).compactMap { $0.toNuvioSubtitle(source: source) }
        } catch {
            print("[StreamsRepo] subtitles failed \(AddonTransportUrls.diagnosticDescription(for: url, error: error))")
            return []
        }
    }

    nonisolated private static func isSeriesType(_ type: String) -> Bool {
        ["series", "show", "tv", "tvshow"].contains(type.lowercased())
    }
}

// MARK: - Actor-backed success-only manifest cache

/// App-lifetime cache of successfully decoded manifests.
/// Failures are never stored, so a flaky host is retried on the next discovery.
actor StreamManifestCache {
    private static let tracker = SimpleCountTracker()

    static func telemetryCount() -> Int {
        tracker.count
    }

    private var successes: [URL: StreamAddonManifest] = [:]

    func success(for url: URL) -> StreamAddonManifest? {
        successes[url]
    }

    func storeSuccess(_ manifest: StreamAddonManifest, for url: URL) {
        successes[url] = manifest
        Self.tracker.set(count: successes.count)
    }

    /// Test / diagnostics helper.
    func removeAll() {
        successes.removeAll()
        Self.tracker.reset()
    }
}

// MARK: - Manifest / response models (stream discovery)

struct StreamAddonManifest: Decodable, SubtitleManifestCapable {
    let id: String
    let name: String?
    let logo: String?
    let types: [String]?
    let idPrefixes: [String]?
    let resources: [StreamAddonManifestResource]?

    var displayName: String? {
        guard let name else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var hasSubtitlesResource: Bool {
        (resources ?? []).contains { $0.name.caseInsensitiveCompare("subtitles") == .orderedSame }
    }

    @_optimize(none)
    func supportsResource(_ name: String, type: String, id: String) -> Bool {
        guard let resources, !resources.isEmpty else { return false }
        let fallbackTypes = types ?? []
        let fallbackPrefixes = idPrefixes ?? []
        for resource in resources {
            if resource.name.caseInsensitiveCompare(name) == .orderedSame,
               resource.supportsType(type, fallbackTypes: fallbackTypes),
               resource.supportsId(id, fallbackPrefixes: fallbackPrefixes) {
                return true
            }
        }
        return false
    }

    @_optimize(none)
    func hasExplicitSubtitlePrefix(for id: String, type: String) -> Bool {
        guard let resources, !resources.isEmpty else { return false }
        let fallbackTypes = types ?? []
        let fallbackPrefixes = idPrefixes ?? []
        for resource in resources where resource.name.caseInsensitiveCompare("subtitles") == .orderedSame {
            guard resource.supportsType(type, fallbackTypes: fallbackTypes) else { continue }
            if resource.matchesExplicitPrefix(id, fallbackPrefixes: fallbackPrefixes) {
                return true
            }
        }
        return false
    }
}

struct StreamAddonManifestResource: Decodable {
    let name: String
    let types: [String]
    let idPrefixes: [String]?

    enum CodingKeys: String, CodingKey {
        case name, types, idPrefixes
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

    func matchesExplicitPrefix(_ id: String, fallbackPrefixes: [String]) -> Bool {
        let prefixes = (idPrefixes?.isEmpty == false) ? (idPrefixes ?? []) : fallbackPrefixes
        guard !prefixes.isEmpty else { return false }
        return prefixes.contains { id.lowercased().hasPrefix($0.lowercased()) }
    }
}

struct StreamAddonResponse: Decodable {
    let streams: [StreamAddonStreamDTO]?

    enum CodingKeys: String, CodingKey {
        case streams
    }

    init(streams: [StreamAddonStreamDTO]? = nil) {
        self.streams = streams
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let lossy = try? container.decodeIfPresent(LossyStreamList.self, forKey: .streams) {
            self.streams = lossy.elements
        } else if let direct = try? container.decodeIfPresent([StreamAddonStreamDTO].self, forKey: .streams) {
            self.streams = direct
        } else {
            self.streams = nil
        }
    }
}

private struct LossyStreamList: Decodable {
    var elements: [StreamAddonStreamDTO] = []

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            if let item = try? container.decode(StreamAddonStreamDTO.self) {
                elements.append(item)
                continue
            }
            if (try? container.decode(DiscardedStreamItem.self)) == nil,
               (try? container.decode([DiscardedStreamItem].self)) == nil,
               (try? container.decode(String.self)) == nil,
               (try? container.decode(Double.self)) == nil,
               (try? container.decode(Bool.self)) == nil,
               (try? container.decodeNil()) != true {
                break
            }
        }
    }

    private struct DiscardedStreamItem: Decodable {}
}

struct StreamSubtitleResponse: Decodable {
    let subtitles: [StreamAddonSubtitleDTO]?

    enum CodingKeys: String, CodingKey {
        case subtitles
    }

    init(subtitles: [StreamAddonSubtitleDTO]? = nil) {
        self.subtitles = subtitles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let lossy = try? container.decodeIfPresent(LossySubtitleList.self, forKey: .subtitles) {
            self.subtitles = lossy.elements
        } else if let direct = try? container.decodeIfPresent([StreamAddonSubtitleDTO].self, forKey: .subtitles) {
            self.subtitles = direct
        } else {
            self.subtitles = nil
        }
    }
}

private struct LossySubtitleList: Decodable {
    var elements: [StreamAddonSubtitleDTO] = []

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            if let item = try? container.decode(StreamAddonSubtitleDTO.self) {
                elements.append(item)
                continue
            }
            if (try? container.decode(DiscardedSubtitleItem.self)) == nil,
               (try? container.decode([DiscardedSubtitleItem].self)) == nil,
               (try? container.decode(String.self)) == nil,
               (try? container.decode(Double.self)) == nil,
               (try? container.decode(Bool.self)) == nil,
               (try? container.decodeNil()) != true {
                break
            }
        }
    }

    private struct DiscardedSubtitleItem: Decodable {}
}

struct StreamAddonStreamDTO: Decodable {
    let url: String?
    let externalUrl: String?
    let name: String?
    let title: String?
    let description: String?
    let subtitles: [StreamAddonSubtitleDTO]?
    let behaviorHints: StreamAddonBehaviorHints?
    let infoHash: String?
    let fileIdx: Int?
    let sources: [String]?
    let clientResolve: StreamAddonClientResolveDTO?
    let notPlayable: Bool?
    let action: Bool?
    /// Stremio Usenet stream fields: the NZB, the add-on's NNTP servers
    /// (`nntps://user:pass@host:563/5`) and the file to pick in a multi-file NZB.
    var nzbUrl: String? = nil
    var servers: [String]? = nil
    var fileMustInclude: [String]? = nil
    /// AIOStreams' own reading of the release (Nuvio's built-in AIOStreams sends it).
    var streamData: StreamAddonStreamDataDTO? = nil

    enum CodingKeys: String, CodingKey {
        case url, externalUrl, name, title, description, subtitles, behaviorHints, infoHash, fileIdx, sources, clientResolve, notPlayable, action
        case nzbUrl, servers, fileMustInclude, streamData
    }

    init(
        url: String? = nil,
        externalUrl: String? = nil,
        name: String? = nil,
        title: String? = nil,
        description: String? = nil,
        subtitles: [StreamAddonSubtitleDTO]? = nil,
        behaviorHints: StreamAddonBehaviorHints? = nil,
        infoHash: String? = nil,
        fileIdx: Int? = nil,
        sources: [String]? = nil,
        clientResolve: StreamAddonClientResolveDTO? = nil,
        notPlayable: Bool? = nil,
        action: Bool? = nil
    ) {
        self.url = url
        self.externalUrl = externalUrl
        self.name = name
        self.title = title
        self.description = description
        self.subtitles = subtitles
        self.behaviorHints = behaviorHints
        self.infoHash = infoHash
        self.fileIdx = fileIdx
        self.sources = sources
        self.clientResolve = clientResolve
        self.notPlayable = notPlayable
        self.action = action
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try? container.decodeIfPresent(String.self, forKey: .url)
        self.externalUrl = try? container.decodeIfPresent(String.self, forKey: .externalUrl)
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
        self.title = try? container.decodeIfPresent(String.self, forKey: .title)
        self.description = try? container.decodeIfPresent(String.self, forKey: .description)
        if let lossySubs = try? container.decodeIfPresent(LossySubtitleList.self, forKey: .subtitles) {
            self.subtitles = lossySubs.elements
        } else {
            self.subtitles = try? container.decodeIfPresent([StreamAddonSubtitleDTO].self, forKey: .subtitles)
        }
        self.behaviorHints = try? container.decodeIfPresent(StreamAddonBehaviorHints.self, forKey: .behaviorHints)
        self.infoHash = try? container.decodeIfPresent(String.self, forKey: .infoHash)
        if let intVal = try? container.decodeIfPresent(Int.self, forKey: .fileIdx) {
            self.fileIdx = intVal
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .fileIdx) {
            self.fileIdx = Int(strVal)
        } else {
            self.fileIdx = nil
        }
        self.sources = (try? container.decodeIfPresent([String?].self, forKey: .sources))?.compactMap { $0 }
        self.clientResolve = try? container.decodeIfPresent(StreamAddonClientResolveDTO.self, forKey: .clientResolve)
        self.nzbUrl = try? container.decodeIfPresent(String.self, forKey: .nzbUrl)
        self.servers = (try? container.decodeIfPresent([String?].self, forKey: .servers))?.compactMap { $0 }
        if let list = try? container.decodeIfPresent([String].self, forKey: .fileMustInclude) {
            self.fileMustInclude = list
        } else if let single = try? container.decodeIfPresent(String.self, forKey: .fileMustInclude) {
            self.fileMustInclude = [single]
        }
        self.streamData = try? container.decodeIfPresent(StreamAddonStreamDataDTO.self, forKey: .streamData)

        if let b = try? container.decodeIfPresent(Bool.self, forKey: .notPlayable) {
            self.notPlayable = b
        } else if let i = try? container.decodeIfPresent(Int.self, forKey: .notPlayable) {
            self.notPlayable = (i != 0)
        } else if let s = try? container.decodeIfPresent(String.self, forKey: .notPlayable) {
            self.notPlayable = (s.lowercased() == "true" || s == "1")
        } else {
            self.notPlayable = nil
        }

        if let b = try? container.decodeIfPresent(Bool.self, forKey: .action) {
            self.action = b
        } else if let i = try? container.decodeIfPresent(Int.self, forKey: .action) {
            self.action = (i != 0)
        } else if let s = try? container.decodeIfPresent(String.self, forKey: .action) {
            self.action = (s.lowercased() == "true" || s == "1")
        } else {
            self.action = nil
        }
    }

    /// A Usenet stream, carried as a `nuvio-usenet://` URL until playback.
    var usenetSpec: UsenetStreamSpec? {
        guard let raw = nzbUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let nzb = URL(string: raw), let scheme = nzb.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        let patterns = (fileMustInclude ?? []).map(UsenetReleaseResolver.normalizedPattern).filter { !$0.isEmpty }
        return UsenetStreamSpec(
            nzbURL: nzb,
            servers: (servers ?? []).compactMap(UsenetServerConfig.init(url:)),
            fileMustInclude: patterns.isEmpty ? nil : patterns.map { "(?:\($0))" }.joined(separator: "|"),
            fileIdx: fileIdx,
            filename: UsenetReleaseResolver.videoName(behaviorHints?.filename)
        )
    }

    func toNuvioStream(addonName: String) -> NuvioStream? {
        let resolve = clientResolve
        let usenet = usenetSpec
        let parsed = TorrentSourceParser.parse(
            urls: [usenet?.url.absoluteString ?? url, externalUrl, resolve?.magnetUri],
            infoHash: usenet == nil ? (infoHash ?? resolve?.infoHash) : nil,
            fileIdx: fileIdx ?? resolve?.fileIdx
        )
        guard parsed.directURL != nil || parsed.infoHash != nil else { return nil }

        let displayName = cleaned(name) ?? cleaned(title)
        var detailLines: [String] = []
        if let title = cleaned(title), title != displayName {
            detailLines.append(title)
        }
        if let description = cleaned(description) {
            detailLines.append(description)
        } else if let size = behaviorHints?.videoSize {
            detailLines.append("Size \(Self.sizeFormatter.string(fromByteCount: size))")
        }

        // An entry with only an `externalUrl` is a link to open, not media
        // (Stremio protocol), e.g. AIOStreams' "no streams found", statistics
        // and error entries pointing at github.com. Playing that URL failed
        // with "Stream Source Invalid".
        let isExternalLinkOnly = cleaned(url) == nil && usenet == nil
            && resolve == nil && infoHash == nil && cleaned(externalUrl) != nil
        let isNotPlayable = (behaviorHints?.isNotPlayable == true)
            || (notPlayable == true)
            || (action == true)
            || isExternalLinkOnly

        return NuvioStream(
            url: parsed.directURL,
            name: displayName,
            description: detailLines.joined(separator: "\n"),
            addonName: addonName,
            subtitles: subtitles?.compactMap { $0.toNuvioSubtitle(source: addonName) } ?? [],
            infoHash: parsed.infoHash,
            fileIdx: parsed.fileIdx,
            sources: (sources ?? []) + (resolve?.sources ?? []),
            filename: cleaned(behaviorHints?.filename)
                ?? cleaned(resolve?.filename)
                ?? inferredDMMDiscFilename(addonName: addonName, url: url, title: title),
            videoSize: behaviorHints?.videoSize,
            videoHash: cleaned(behaviorHints?.videoHash),
            bingeGroup: cleaned(behaviorHints?.bingeGroup),
            isCached: behaviorHints?.cached ?? behaviorHints?.isCached,
            httpHeaders: behaviorHints?.proxyHeaders?.request,
            trickplayURL: (cleaned(behaviorHints?.trickplayUrl)
                ?? cleaned(behaviorHints?.storyboard)
                ?? cleaned(behaviorHints?.trickplay)).flatMap(URL.init(string:)),
            notPlayable: isNotPlayable ? true : nil,
            releaseInfo: streamData?.releaseInfo
        )
    }

    private static let invisibleTitleCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}"))

    private func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.trimmingCharacters(in: Self.invisibleTitleCharacters).isEmpty else {
            return nil
        }
        return trimmed
    }

    private func inferredDMMDiscFilename(addonName: String, url rawURL: String?, title: String?) -> String? {
        guard addonName == "DMM Cast for Real-Debrid",
              let rawURL,
              let parsedURL = URL(string: rawURL),
              let scheme = parsedURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsedURL.host, !host.isEmpty,
              let path = URLComponents(url: parsedURL, resolvingAgainstBaseURL: false)?.percentEncodedPath else {
            return nil
        }
        let pathParts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard pathParts.count == 6,
              pathParts[0].isEmpty,
              pathParts[1] == "api",
              pathParts[2] == "stremio",
              !pathParts[3].isEmpty,
              pathParts[4] == "play",
              !pathParts[5].isEmpty else {
            return nil
        }

        let titleLines = title?.split(whereSeparator: \.isNewline) ?? []
        guard let firstLine = titleLines.first else { return nil }
        var filename = String(firstLine)
        if filename.hasSuffix("-"), titleLines.count > 1 {
            filename.removeLast()
            filename.append(contentsOf: titleLines[1])
        }
        guard let filename = cleaned(filename) else { return nil }
        let lowercasedFilename = filename.lowercased()
        guard [".iso", ".img", ".udf"].contains(where: { lowercasedFilename.hasSuffix($0) }) else {
            return nil
        }
        return filename
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter
    }()
}

/// Optional resolver metadata emitted by newer add-ons/plugins. tvOS does not
/// need the Android service-specific fields, but it can use the common torrent
/// identity and tracker/file hints to stream the raw source locally.
struct StreamAddonClientResolveDTO: Decodable {
    let infoHash: String?
    let fileIdx: Int?
    let magnetUri: String?
    let sources: [String]?
    let filename: String?

    enum CodingKeys: String, CodingKey {
        case infoHash, fileIdx, magnetUri, sources, filename
    }

    init(
        infoHash: String? = nil,
        fileIdx: Int? = nil,
        magnetUri: String? = nil,
        sources: [String]? = nil,
        filename: String? = nil
    ) {
        self.infoHash = infoHash
        self.fileIdx = fileIdx
        self.magnetUri = magnetUri
        self.sources = sources
        self.filename = filename
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.infoHash = try? container.decodeIfPresent(String.self, forKey: .infoHash)
        if let intVal = try? container.decodeIfPresent(Int.self, forKey: .fileIdx) {
            self.fileIdx = intVal
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .fileIdx) {
            self.fileIdx = Int(strVal)
        } else {
            self.fileIdx = nil
        }
        self.magnetUri = try? container.decodeIfPresent(String.self, forKey: .magnetUri)
        self.sources = (try? container.decodeIfPresent([String?].self, forKey: .sources))?.compactMap { $0 }
        self.filename = try? container.decodeIfPresent(String.self, forKey: .filename)
    }
}

struct StreamAddonSubtitleDTO: Decodable {
    let url: String?
    let language: String?
    let lang: String?
    let title: String?
    let name: String?
    let id: String?
    let label: String?

    enum CodingKeys: String, CodingKey {
        case url, language, lang, title, name, id, label
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try? container.decodeIfPresent(String.self, forKey: .url)
        self.language = try? container.decodeIfPresent(String.self, forKey: .language)
        self.lang = try? container.decodeIfPresent(String.self, forKey: .lang)
        self.title = try? container.decodeIfPresent(String.self, forKey: .title)
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
        if let str = try? container.decodeIfPresent(String.self, forKey: .id) {
            self.id = str
        } else if let num = try? container.decodeIfPresent(Int.self, forKey: .id) {
            self.id = String(num)
        } else if let dbl = try? container.decodeIfPresent(Double.self, forKey: .id) {
            self.id = String(Int(dbl))
        } else {
            self.id = nil
        }
        self.label = try? container.decodeIfPresent(String.self, forKey: .label)
    }

    init(url: String?, language: String?, lang: String?, title: String?, name: String?, id: String?, label: String?) {
        self.url = url
        self.language = language
        self.lang = lang
        self.title = title
        self.name = name
        self.id = id
        self.label = label
    }

    func toNuvioSubtitle(source: String? = nil) -> NuvioSubtitle? {
        guard let subtitleURL = cleaned(url) else { return nil }
        let subtitleLanguage = cleaned(language) ?? cleaned(lang) ?? "Unknown"
        return NuvioSubtitle(
            url: subtitleURL,
            language: subtitleLanguage,
            label: cleaned(label) ?? cleaned(title) ?? cleaned(name) ?? cleaned(id),
            source: source
        )
    }

    private static let invisibleTitleCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}"))

    private func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.trimmingCharacters(in: Self.invisibleTitleCharacters).isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// AIOStreams' `streamData` (`PROVIDE_STREAM_DATA`): its own reading of the release.
/// Only the words badge rules look for are kept, each field read on its own.
struct StreamAddonStreamDataDTO: Decodable {
    struct ParsedFile: Decodable {
        var releaseGroup: String?
        var resolution: String?
        var quality: String?
        var encode: String?
        var network: String?
        var visualTags: [String]?
        var audioTags: [String]?
        var audioChannels: [String]?
        var languages: [String]?
        var subtitles: [String]?
        var editions: [String]?
        var dubbed: Bool?
        var uncensored: Bool?

        enum CodingKeys: String, CodingKey {
            case releaseGroup, resolution, quality, encode, network, visualTags, audioTags
            case audioChannels, languages, subtitles, editions, dubbed, uncensored
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String? { try? container.decodeIfPresent(String.self, forKey: key) }
            func list(_ key: CodingKeys) -> [String]? {
                (try? container.decodeIfPresent([String?].self, forKey: key))?.compactMap { $0 }
            }
            func flag(_ key: CodingKeys) -> Bool? { try? container.decodeIfPresent(Bool.self, forKey: key) }
            releaseGroup = text(.releaseGroup)
            resolution = text(.resolution)
            quality = text(.quality)
            encode = text(.encode)
            network = text(.network)
            visualTags = list(.visualTags)
            audioTags = list(.audioTags)
            audioChannels = list(.audioChannels)
            languages = list(.languages)
            subtitles = list(.subtitles)
            editions = list(.editions)
            dubbed = flag(.dubbed)
            uncensored = flag(.uncensored)
        }
    }

    var parsedFile: ParsedFile?

    enum CodingKeys: String, CodingKey {
        case parsedFile
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        parsedFile = try? container.decodeIfPresent(ParsedFile.self, forKey: .parsedFile)
    }

    /// The words, such as "SubsPlease 1080p WEB-DL AVC Crunchyroll AAC 2.0 Japanese English".
    var releaseInfo: String? {
        guard let file = parsedFile else { return nil }
        var words = [file.releaseGroup, file.resolution, file.quality, file.encode, file.network].compactMap { $0 }
        for list in [file.visualTags, file.audioTags, file.audioChannels, file.languages, file.subtitles, file.editions] {
            words += list ?? []
        }
        if file.dubbed == true { words.append("Dubbed") }
        if file.uncensored == true { words.append("Uncensored") }
        let text = words
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}

struct StreamAddonBehaviorHints: Decodable {
    let videoSize: Int64?
    let filename: String?
    let videoHash: String?
    let bingeGroup: String?
    let cached: Bool?
    let isCached: Bool?
    let proxyHeaders: StreamAddonProxyHeaders?
    let trickplay: String?
    let trickplayUrl: String?
    let storyboard: String?
    let notPlayable: Bool?
    let action: Bool?

    var isNotPlayable: Bool {
        notPlayable == true || action == true
    }

    enum CodingKeys: String, CodingKey {
        case videoSize, filename, videoHash, bingeGroup, cached, isCached, proxyHeaders, trickplay, trickplayUrl, storyboard, notPlayable, action
    }

    init(
        videoSize: Int64? = nil,
        filename: String? = nil,
        videoHash: String? = nil,
        bingeGroup: String? = nil,
        cached: Bool? = nil,
        isCached: Bool? = nil,
        proxyHeaders: StreamAddonProxyHeaders? = nil,
        trickplay: String? = nil,
        trickplayUrl: String? = nil,
        storyboard: String? = nil,
        notPlayable: Bool? = nil,
        action: Bool? = nil
    ) {
        self.videoSize = videoSize
        self.filename = filename
        self.videoHash = videoHash
        self.bingeGroup = bingeGroup
        self.cached = cached
        self.isCached = isCached
        self.proxyHeaders = proxyHeaders
        self.trickplay = trickplay
        self.trickplayUrl = trickplayUrl
        self.storyboard = storyboard
        self.notPlayable = notPlayable
        self.action = action
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let num = try? container.decodeIfPresent(Int64.self, forKey: .videoSize) {
            self.videoSize = num
        } else if let dbl = try? container.decodeIfPresent(Double.self, forKey: .videoSize) {
            self.videoSize = Int64(dbl)
        } else if let str = try? container.decodeIfPresent(String.self, forKey: .videoSize) {
            self.videoSize = Int64(str) ?? Double(str).map(Int64.init)
        } else {
            self.videoSize = nil
        }
        self.filename = try? container.decodeIfPresent(String.self, forKey: .filename)
        self.videoHash = try? container.decodeIfPresent(String.self, forKey: .videoHash)
        self.bingeGroup = try? container.decodeIfPresent(String.self, forKey: .bingeGroup)

        if let b = try? container.decodeIfPresent(Bool.self, forKey: .cached) {
            self.cached = b
        } else if let i = try? container.decodeIfPresent(Int.self, forKey: .cached) {
            self.cached = (i != 0)
        } else if let s = try? container.decodeIfPresent(String.self, forKey: .cached) {
            self.cached = (s.lowercased() == "true" || s == "1")
        } else {
            self.cached = nil
        }

        if let b = try? container.decodeIfPresent(Bool.self, forKey: .isCached) {
            self.isCached = b
        } else if let i = try? container.decodeIfPresent(Int.self, forKey: .isCached) {
            self.isCached = (i != 0)
        } else if let s = try? container.decodeIfPresent(String.self, forKey: .isCached) {
            self.isCached = (s.lowercased() == "true" || s == "1")
        } else {
            self.isCached = nil
        }

        self.proxyHeaders = try? container.decodeIfPresent(StreamAddonProxyHeaders.self, forKey: .proxyHeaders)
        self.trickplay = try? container.decodeIfPresent(String.self, forKey: .trickplay)
        self.trickplayUrl = try? container.decodeIfPresent(String.self, forKey: .trickplayUrl)

        if let s = try? container.decodeIfPresent(String.self, forKey: .storyboard) {
            self.storyboard = s
        } else if let dict = try? container.decodeIfPresent([String: String].self, forKey: .storyboard),
                  let url = dict["url"] {
            self.storyboard = url
        } else {
            self.storyboard = nil
        }

        if let b = try? container.decodeIfPresent(Bool.self, forKey: .notPlayable) {
            self.notPlayable = b
        } else if let i = try? container.decodeIfPresent(Int.self, forKey: .notPlayable) {
            self.notPlayable = (i != 0)
        } else if let s = try? container.decodeIfPresent(String.self, forKey: .notPlayable) {
            self.notPlayable = (s.lowercased() == "true" || s == "1")
        } else {
            self.notPlayable = nil
        }

        if let b = try? container.decodeIfPresent(Bool.self, forKey: .action) {
            self.action = b
        } else if let i = try? container.decodeIfPresent(Int.self, forKey: .action) {
            self.action = (i != 0)
        } else if let s = try? container.decodeIfPresent(String.self, forKey: .action) {
            self.action = (s.lowercased() == "true" || s == "1")
        } else {
            self.action = nil
        }
    }
}

/// Stremio stream add-ons can require request headers for the media host.
/// Response headers describe proxy behavior and are not sent by clients.
struct StreamAddonProxyHeaders: Decodable {
    let request: [String: String]?

    enum CodingKeys: String, CodingKey {
        case request
    }

    init(request: [String: String]? = nil) {
        self.request = request
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let dict = try? container.decodeIfPresent([String: String].self, forKey: .request) {
            self.request = dict
        } else if let rawDict = try? container.decodeIfPresent([String: LossyPrimitiveString].self, forKey: .request) {
            self.request = rawDict.compactMapValues(\.value)
        } else {
            self.request = nil
        }
    }
}

private struct LossyPrimitiveString: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let s = try? container.decode(String.self) {
            value = s
        } else if let i = try? container.decode(Int.self) {
            value = String(i)
        } else if let d = try? container.decode(Double.self) {
            value = String(d)
        } else if let b = try? container.decode(Bool.self) {
            value = String(b)
        } else {
            value = nil
        }
    }
}

/// The subtitle files and per-file tracks of one Plex item being offered.
struct PlexOfferedTracks {
    var subtitles: [NuvioSubtitle] = []
    var parts: [String: PlexClient.PartTracks] = [:]
}
