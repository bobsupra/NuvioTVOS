import Combine
import Foundation

enum PlexConnectionState: Equatable {
    case disconnected
    case connecting
    case connected(libraries: [PlexLibrary])
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

struct PlexSyncReport: Equatable {
    struct OversizedLibrary: Equatable {
        let name: String
        /// 0 when the server didn't say.
        let itemCount: Int
    }

    struct LibraryFailure: Equatable {
        let name: String
        let reason: String
    }

    let titles: Int
    let episodes: Int
    /// Libraries too large to sync. Stream lists ask the server about each
    /// title in them instead.
    var oversizedLibraries: [OversizedLibrary] = []
    /// Libraries whose listing failed. Their titles from the last sync stay.
    var failedLibraries: [LibraryFailure] = []
}

/// What a sync found, library by library (`PlexSessionManager.syncLibraries`).
struct PlexLibrarySyncOutcome {
    var titles: [PlexIndexedTitle] = []
    var states: [String: PlexWatchState] = [:]
    var markers: [String: String] = [:]
    /// Libraries too large to sync, by id, with their item counts.
    var oversized: [String: Int] = [:]
    var oversizedLibraries: [PlexSyncReport.OversizedLibrary] = []
    var failures: [PlexSyncReport.LibraryFailure] = []
    var firstFailure: Error?
    /// Libraries listed, or kept because they hadn't changed.
    var syncedLibraries = 0
    /// Every library not too large to sync was listed in full, so `states`
    /// is complete for those libraries.
    var listedEverything = true

    /// Whether `states` can replace the server's watch state. Not when a
    /// library was kept, failed or was too large to sync: those keep the
    /// states read before (titles looked up in an oversized library among
    /// them), and the new states are merged in.
    var replacesWatchStates: Bool { listedEverything && oversized.isEmpty }
}

enum PlexSyncState: Equatable {
    case idle
    case syncing(found: Int, library: String)
    case done(PlexSyncReport)
    case failed(String)
}

/// Resumes a wait once, whichever of the work or the time limit ends first.
@MainActor
private final class PlexWaitGate<Value> {
    private var resumed = false

    func resume(_ continuation: CheckedContinuation<Value, Never>, returning value: Value) {
        guard !resumed else { return }
        resumed = true
        continuation.resume(returning: value)
    }
}

/// Owns the live connection for each added Plex server and drives Connect /
/// Sync, mirroring `JellyfinSessionManager`. Plex returns a whole section per
/// item type in a few large pages, so a sync is three paged listings per
/// library and needs no per-show requests or resumable checkpoints.
@MainActor
final class PlexSessionManager: ObservableObject {
    static let shared = PlexSessionManager()

    /// A library that hasn't changed costs one small request to check, so a
    /// return to the app looks for new titles often.
    nonisolated static let foregroundAutoSyncInterval: TimeInterval = 15 * 60
    /// Opening a stream list syncs first when the last sync is older than this,
    /// so a title added since then offers its Plex copy on the first open.
    nonisolated static let streamListAutoSyncInterval: TimeInterval = 5 * 60
    /// How long a stream list waits for that sync before it shows what it has.
    nonisolated static let streamListSyncWait: TimeInterval = 2
    nonisolated static let launchAutoSyncCooldown: TimeInterval = 60
    nonisolated static let collectionAutoSyncInterval: TimeInterval = 2 * 60

    @Published private(set) var connectionStates: [String: PlexConnectionState] = [:]
    @Published private(set) var syncStates: [String: PlexSyncState] = [:]
    @Published private(set) var isSyncingCollections: [String: Bool] = [:]
    /// Plex refused the saved token: Settings offers to sign in again.
    @Published private(set) var needsSignIn = false

    private var clients: [String: PlexClient] = [:]
    private var syncTasks: [String: Task<Void, Never>] = [:]
    private var collectionSyncTasks: [String: Task<Void, Never>] = [:]
    private var lastCollectionSyncDate: [String: Date] = [:]
    private var connectionGenerations: [String: Int] = [:]
    private var connectionProfileIDs: [String: String] = [:]
    private var lastReconnectAttempt: [String: Date] = [:]
    private let player: FullScreenPlayback
    private var playbackObserver: AnyCancellable?
    private var playbackEvictionTask: Task<Void, Never>?
    private var syncQueueTail: (token: UUID, serverID: String, task: Task<Void, Never>)?
    var playbackEvictionDelay: Duration = .milliseconds(1500)

    var isPlaybackActive: Bool { player.isOpen }

    nonisolated static let reconnectInterval: TimeInterval = 30

    private init(player: FullScreenPlayback? = nil) {
        let resolvedPlayer = player ?? FullScreenPlayback.shared
        self.player = resolvedPlayer
        playbackObserver = resolvedPlayer.$isOpen
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] isOpen in
                self?.handlePlaybackStateChange(isOpen: isOpen)
            }
    }

    func handlePlaybackStateChange(isOpen: Bool) {
        if isOpen {
            for task in syncTasks.values { task.cancel() }
            syncTasks.removeAll()
            for task in collectionSyncTasks.values { task.cancel() }
            collectionSyncTasks.removeAll()
            syncQueueTail = nil
            for (serverID, state) in syncStates {
                if case .syncing = state { syncStates[serverID] = .idle }
            }
            for serverID in Array(isSyncingCollections.keys) {
                isSyncingCollections[serverID] = false
            }
            playbackEvictionTask?.cancel()
            playbackEvictionTask = Task { @MainActor [weak self] in
                let delay = self?.playbackEvictionDelay ?? .milliseconds(1500)
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, self?.isPlaybackActive == true else { return }
                PlexLibraryIndex.shared.evictTitlesForPlayback()
            }
        } else {
            playbackEvictionTask?.cancel()
            playbackEvictionTask = nil
            PlexLibraryIndex.shared.restoreTitlesAfterPlayback()
        }
    }

    private var activeProfileID: String { ProfileSettings.activeProfileID ?? "default" }

    func connectionState(for serverID: String) -> PlexConnectionState {
        guard connectionProfileIDs[serverID] == nil || connectionProfileIDs[serverID] == activeProfileID else {
            return .disconnected
        }
        return connectionStates[serverID] ?? .disconnected
    }

    func syncState(for serverID: String) -> PlexSyncState {
        syncStates[serverID] ?? .idle
    }

    /// A connected client for building playback and progress requests.
    func client(forServerID serverID: String) -> PlexClient? {
        guard connectionProfileIDs[serverID] == activeProfileID else { return nil }
        return clients[serverID]
    }

    /// Waits until `serverID` has a connected client, or `timeout` passes.
    /// True when there is one.
    func waitForClient(serverID: String, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while client(forServerID: serverID) == nil {
            guard Date() < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return true
    }

    // MARK: - Account

    /// Re-reads the account's servers from plex.tv, adding new ones.
    func refreshServers() async throws {
        let token = PlexCredentialStore.accountToken()
        guard !token.isEmpty else { return }
        let resources = try await servers(accountToken: token)
        PlexServerStore.shared.merge(resources)
    }

    /// The account's servers, noting when plex.tv refuses the token.
    private func servers(accountToken: String) async throws -> [PlexResource] {
        do {
            let resources = try await PlexClient.servers(accountToken: accountToken)
            needsSignIn = false
            return resources
        } catch let error as PlexClient.ClientError where error.isUnauthorized {
            needsSignIn = true
            throw error
        }
    }

    /// Completes a sign-in (or a repeat one after the token expired).
    func signedIn(name: String, token: String) async throws {
        PlexServerStore.shared.signedIn(name: name, token: token)
        needsSignIn = false
        try await refreshServers()
        for server in PlexServerStore.shared.servers { disconnect(server) }
        await connectAll(autoSync: true)
    }

    // MARK: - Plex Home

    func homeUsers() async throws -> [PlexClient.HomeUser] {
        try await PlexClient.homeUsers(accountToken: PlexCredentialStore.ownerToken())
    }

    /// Acts as another member of the Plex Home from now on: their library
    /// access, their watch state, and their resume positions.
    func switchHomeUser(_ user: PlexClient.HomeUser, pin: String?) async throws {
        let token = try await PlexClient.switchHomeUser(user, pin: pin, accountToken: PlexCredentialStore.ownerToken())
        let store = PlexServerStore.shared
        for server in store.servers {
            disconnect(server)
            // Server tokens and watch state belong to the previous user.
            PlexCredentialStore.remove(forServerID: server.id)
            PlexLibraryIndex.shared.removeAll(forServerID: server.id)
            PlexCollectionStore.shared.clearItems(forServerID: server.id)
            var reset = server
            reset.watchStateReadAt = nil
            reset.libraryChangeMarkers = nil
            reset.lastSyncDate = nil
            reset.lastSyncAttemptDate = nil
            reset.oversizedLibraries = nil
            store.upsert(reset)
        }
        store.setAccount(name: user.name, token: token)
        try await refreshServers()
        await connectAll(autoSync: true)
    }

    /// After a failed request to a server: try to reach it again, at most
    /// every `reconnectInterval` seconds. Covers a server that slept, moved
    /// address, or restarted while the app stayed open.
    func reconnectIfNeeded(serverID: String) async {
        guard let server = PlexServerStore.shared.server(id: serverID) else { return }
        if case .connecting = connectionState(for: serverID) { return }
        if let last = lastReconnectAttempt[serverID], Date().timeIntervalSince(last) < Self.reconnectInterval { return }
        lastReconnectAttempt[serverID] = Date()
        if let client = client(forServerID: serverID),
           await PlexClient.isServer(client.baseURL, machineIdentifier: serverID) {
            return
        }
        await connect(server)
    }

    func signOut() {
        for server in PlexServerStore.shared.servers {
            disconnect(server)
        }
        PlexServerStore.shared.signOut()
    }

    // MARK: - Connect

    /// Best-effort connect to every added server at launch and on profile
    /// switch, then a background sync for servers that are due.
    func connectAll(autoSync: Bool = true) async {
        guard PlexServerStore.shared.isSignedIn else { return }
        let resources = try? await servers(accountToken: PlexCredentialStore.accountToken())
        if let resources { PlexServerStore.shared.merge(resources) }
        await withTaskGroup(of: Void.self) { group in
            for server in PlexServerStore.shared.servers {
                if server.isDisabled {
                    clients[server.id] = nil
                    connectionStates[server.id] = .disconnected
                    continue
                }
                if connectionProfileIDs[server.id] != activeProfileID {
                    clients[server.id] = nil
                    connectionStates[server.id] = .disconnected
                }
                switch connectionState(for: server.id) {
                case .connecting, .connected:
                    continue
                case .disconnected, .failed:
                    let resource = resources?.first { $0.clientIdentifier == server.id }
                    group.addTask { [weak self] in
                        await self?.connect(server, resource: resource)
                    }
                }
            }
        }
        if autoSync, NSClassFromString("XCTestCase") == nil {
            autoSyncConnectedServers(minimumInterval: Self.launchAutoSyncCooldown)
        }
    }

    func handleForegroundSession() async {
        let alreadyConnected = PlexServerStore.shared.servers
            .filter { !$0.isDisabled }
            .map(\.id)
            .filter { connectionState(for: $0).isConnected }
        await connectAll(autoSync: false)
        // Newly connected servers read their watch state while connecting.
        for serverID in alreadyConnected {
            await refreshWatchStates(forServerID: serverID)
        }
        if NSClassFromString("XCTestCase") == nil {
            autoSyncConnectedServers(minimumInterval: Self.foregroundAutoSyncInterval)
            syncDueCollections(minimumInterval: Self.collectionAutoSyncInterval)
        }
    }

    func autoSyncConnectedServers(minimumInterval: TimeInterval) {
        guard !isPlaybackActive else { return }
        for var server in PlexServerStore.shared.servers {
            guard !server.isDisabled,
                  server.syncAutomatically,
                  case .connected(let libraries) = connectionState(for: server.id) else { continue }
            if case .syncing = syncState(for: server.id) { continue }
            // A server just added: its movie and TV libraries, so the Library's
            // Servers tab fills without a trip to Settings.
            if Self.picksVideoLibrariesOnFirstSync(server) {
                let video = Self.videoLibraryIDs(libraries)
                guard !video.isEmpty else { continue }
                server.selectedLibraryIDs = video
                PlexServerStore.shared.upsert(server)
            }
            guard !server.selectedLibraryIDs.isEmpty else { continue }
            if Self.needsFirstSyncHere(
                server,
                indexedTitles: PlexLibraryIndex.shared.titleCount(forServerID: server.id)
            ) {
                sync(server, force: true)
                continue
            }
            guard Self.isSyncDue(
                lastSyncDate: server.lastSyncDate,
                lastAttemptDate: server.lastSyncAttemptDate,
                minimumInterval: minimumInterval
            ) else { continue }
            sync(server)
        }
    }

    /// A server added since its last sync anywhere, with no library picked yet.
    /// Disabled servers and ones whose library choices were customized keep
    /// their selection.
    nonisolated static func picksVideoLibrariesOnFirstSync(_ server: PlexServerConfig) -> Bool {
        !server.isDisabled
            && !server.hasCustomizedLibraries
            && server.selectedLibraryIDs.isEmpty
            && server.lastSyncDate == nil
            && server.lastSyncAttemptDate == nil
    }

    /// Remaining global item budget available to `serverID` after subtracting
    /// items synced by all other servers.
    static func remainingSyncBudget(
        forServerID serverID: String,
        totalBudget: Int = PlexClient.syncItemLimit
    ) -> Int {
        max(0, totalBudget - PlexLibraryIndex.shared.itemCount(excludingServerID: serverID))
    }

    /// The movie and TV libraries; music and photos are never synced.
    nonisolated static func videoLibraryIDs(_ libraries: [PlexLibrary]) -> [String] {
        libraries.filter { $0.type == "movie" || $0.type == "show" }.map(\.id)
    }

    /// Nothing indexed on this Apple TV for a server that never synced, or that
    /// had titles when it last did, as after a fresh install with the servers
    /// restored by settings sync. The restored change markers describe another
    /// index, so this sync lists every library again.
    nonisolated static func needsFirstSyncHere(_ server: PlexServerConfig, indexedTitles: Int) -> Bool {
        indexedTitles == 0 && (server.lastSyncDate == nil || (server.lastSyncTitleCount ?? 0) > 0)
    }

    /// Due once `minimumInterval` has passed since the later of the last
    /// finished sync and the last attempt, so a failed sync waits as long as
    /// a finished one.
    nonisolated static func isSyncDue(
        lastSyncDate: Date?,
        lastAttemptDate: Date? = nil,
        minimumInterval: TimeInterval,
        now: Date = Date()
    ) -> Bool {
        guard let last = [lastSyncDate, lastAttemptDate].compactMap({ $0 }).max() else { return true }
        return now.timeIntervalSince(last) >= minimumInterval
    }

    /// Before a stream list reads the Plex titles: syncs the servers that are
    /// due and waits for them, at most `timeout`. A slower sync carries on in
    /// the background and its titles show the next time the list opens.
    func syncDueServersBeforeStreamList(
        minimumInterval: TimeInterval = PlexSessionManager.streamListAutoSyncInterval,
        timeout: TimeInterval = PlexSessionManager.streamListSyncWait
    ) async {
        guard NSClassFromString("XCTestCase") == nil else { return }
        autoSyncConnectedServers(minimumInterval: minimumInterval)
        let running = PlexServerStore.shared.servers.compactMap { server -> Task<Void, Never>? in
            guard case .syncing = syncState(for: server.id) else { return nil }
            return syncTasks[server.id]
        }
        guard !running.isEmpty else { return }
        let gate = PlexWaitGate<Void>()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                for task in running { await task.value }
                gate.resume(continuation, returning: ())
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                gate.resume(continuation, returning: ())
            }
        }
    }

    /// Finds an address that answers as this server, preferring local ones,
    /// then lists its libraries. Without a fresh plex.tv listing it falls back
    /// to the last address that worked.
    func connect(_ server: PlexServerConfig, resource: PlexResource? = nil) async {
        guard !server.isDisabled else { return }
        let profileID = activeProfileID
        let generation = (connectionGenerations[server.id] ?? 0) &+ 1
        connectionGenerations[server.id] = generation
        connectionProfileIDs[server.id] = profileID
        clients[server.id] = nil
        connectionStates[server.id] = .connecting

        func isCurrent() -> Bool {
            connectionGenerations[server.id] == generation && activeProfileID == profileID && !Task.isCancelled
        }

        var resource = resource
        if resource == nil {
            resource = try? await PlexClient.servers(accountToken: PlexCredentialStore.accountToken())
                .first { $0.clientIdentifier == server.id }
            guard isCurrent() else { return }
        }

        var baseURL: URL?
        if let resource {
            baseURL = await PlexClient.reachableBaseURL(for: resource)
        }
        if baseURL == nil, let saved = server.baseURL,
           await PlexClient.isServer(saved, machineIdentifier: server.id) {
            baseURL = saved
        }
        guard isCurrent() else { return }
        guard let baseURL else {
            connectionStates[server.id] = .failed(L10n.string(
                "plex_unreachable",
                fallback: "No address for this server answered. Check that it's running and on the same network."
            ))
            return
        }

        let client = PlexClient(baseURL: baseURL, token: PlexCredentialStore.token(forServerID: server.id))
        do {
            let libraries = try await client.libraries()
            guard isCurrent() else { return }
            if server.baseURLString != baseURL.absoluteString,
               var updated = PlexServerStore.shared.server(id: server.id) {
                updated.baseURLString = baseURL.absoluteString
                PlexServerStore.shared.upsert(updated)
            }
            clients[server.id] = client
            connectionStates[server.id] = .connected(libraries: libraries)
            await refreshWatchStates(forServerID: server.id)
            if !isPlaybackActive,
               NSClassFromString("XCTestCase") == nil,
               PlexCollectionStore.shared.collections.contains(where: { $0.serverID == server.id }) {
                Task { @MainActor [weak self] in
                    await self?.syncCollections(forServerID: server.id, force: false, libraries: libraries)
                }
            }
        } catch {
            guard isCurrent() else { return }
            if (error as? PlexClient.ClientError)?.isUnauthorized == true { needsSignIn = true }
            connectionStates[server.id] = .failed(error.localizedDescription)
        }
    }

    func disconnect(_ server: PlexServerConfig) {
        connectionGenerations[server.id] = (connectionGenerations[server.id] ?? 0) &+ 1
        syncTasks[server.id]?.cancel()
        syncTasks[server.id] = nil
        collectionSyncTasks[server.id]?.cancel()
        collectionSyncTasks[server.id] = nil
        isSyncingCollections[server.id] = false
        clients[server.id] = nil
        connectionProfileIDs[server.id] = nil
        connectionStates[server.id] = .disconnected
        syncStates[server.id] = .idle
    }

    /// Explicitly disables a server, removes its indexed titles from memory
    /// and disk, and persists `isDisabled` so launches won't reconnect it.
    func disable(_ server: PlexServerConfig) {
        disconnect(server)
        PlexLibraryIndex.shared.removeAll(forServerID: server.id)
        var updated = PlexServerStore.shared.server(id: server.id) ?? server
        updated.isDisabled = true
        updated.libraryChangeMarkers = nil
        updated.oversizedLibraries = nil
        updated.lastSyncTitleCount = nil
        PlexServerStore.shared.upsert(updated)
    }

    /// Re-enables a previously disabled server and connects to it.
    func enableAndConnect(_ server: PlexServerConfig) async {
        var updated = PlexServerStore.shared.server(id: server.id) ?? server
        updated.isDisabled = false
        PlexServerStore.shared.upsert(updated)
        await connect(updated)
    }

    /// Persists library choices and `syncAutomatically` immediately. Clearing
    /// all libraries cancels any active sync and removes the server's index.
    func applyLibrarySelection(serverID: String, selectedLibraryIDs: [String], syncAutomatically: Bool) {
        guard var updated = PlexServerStore.shared.server(id: serverID) else { return }
        let selectedSet = Set(selectedLibraryIDs)
        updated.selectedLibraryIDs = selectedLibraryIDs
        updated.syncAutomatically = syncAutomatically
        updated.hasCustomizedLibraries = true
        if selectedLibraryIDs.isEmpty {
            syncTasks[serverID]?.cancel()
            syncTasks[serverID] = nil
            if case .syncing = syncStates[serverID] {
                syncStates[serverID] = .idle
            }
            PlexLibraryIndex.shared.removeAll(forServerID: serverID)
            updated.oversizedLibraries = nil
            updated.libraryChangeMarkers = nil
            updated.lastSyncTitleCount = nil
        } else {
            updated.oversizedLibraries = updated.oversizedLibraries?.filter { selectedSet.contains($0.key) }
            if updated.oversizedLibraries?.isEmpty == true { updated.oversizedLibraries = nil }
            updated.libraryChangeMarkers = updated.libraryChangeMarkers?.filter { selectedSet.contains($0.key) }
            if updated.libraryChangeMarkers?.isEmpty == true { updated.libraryChangeMarkers = nil }
        }
        PlexServerStore.shared.upsert(updated)
    }

    /// Prunes unchecked libraries from memory and disk when no sync is active.
    func pruneDeselectedLibrariesIfIdle(serverID: String, selectedLibraryIDs: Set<String>) {
        if case .syncing = syncState(for: serverID) { return }
        PlexLibraryIndex.shared.retainLibraries(selectedLibraryIDs, forServerID: serverID)
        guard var updated = PlexServerStore.shared.server(id: serverID) else { return }
        let remainingCount = PlexLibraryIndex.shared.titleCount(forServerID: serverID)
        if selectedLibraryIDs.isEmpty && remainingCount == 0 {
            updated.lastSyncTitleCount = nil
            PlexServerStore.shared.upsert(updated)
        } else if updated.lastSyncTitleCount != nil && updated.lastSyncTitleCount != remainingCount {
            updated.lastSyncTitleCount = remainingCount
            PlexServerStore.shared.upsert(updated)
        }
    }

    func setClientForTesting(_ client: PlexClient, forServerID serverID: String) {
        clients[serverID] = client
        connectionProfileIDs[serverID] = activeProfileID
    }

    func setConnectionStateForTesting(_ state: PlexConnectionState, forServerID serverID: String) {
        connectionStates[serverID] = state
    }

    // MARK: - Watch state

    /// Reads what was played on the server since the last read: one small
    /// request per selected library and type. Runs on every connect, so a
    /// position saved by another Plex app is known before anything plays here.
    func refreshWatchStates(forServerID serverID: String) async {
        guard let server = PlexServerStore.shared.server(id: serverID),
              !server.isDisabled,
              let since = server.watchStateReadAt,
              let client = client(forServerID: serverID),
              case .connected(let libraries) = connectionState(for: serverID) else { return }
        let readAt = Int64(Date().timeIntervalSince1970)
        var states: [String: PlexWatchState] = [:]
        do {
            for library in libraries where server.selectedLibraryIDs.contains(library.id) {
                let type: PlexClient.ItemType = library.type == "movie" ? .movie : .episode
                // A minute of overlap covers clock differences with the server.
                for item in try await client.items(libraryID: library.id, type: type, viewedSince: since - 60) {
                    states[item.ratingKey] = PlexWatchState(item)
                }
            }
        } catch {
            return
        }
        PlexLibraryIndex.shared.setWatchStates(states, forServerID: serverID, merging: true)
        if var updated = PlexServerStore.shared.server(id: serverID) {
            updated.watchStateReadAt = readAt
            PlexServerStore.shared.upsert(updated)
        }
    }

    // MARK: - Sync

    /// Lists the selected libraries and stores their titles. A library whose
    /// contents haven't changed since its last sync is kept as it is, so a
    /// routine sync of a large, unchanged library is one small request.
    /// `force` lists everything again (the Sync button).
    ///
    /// Each library stands alone: one whose listing fails keeps its titles
    /// from the last sync while the others sync, and one too large to sync
    /// is skipped and looked up a title at a time by stream lists
    /// (`lookUpInOversizedLibraries`). The sync fails only when no library
    /// synced.
    func sync(_ server: PlexServerConfig, force: Bool = false) {
        if !force, isPlaybackActive { return }
        guard !server.isDisabled,
              !server.selectedLibraryIDs.isEmpty,
              let client = client(forServerID: server.id),
              case .connected(let connectedLibraries) = connectionState(for: server.id) else { return }
        let profileID = activeProfileID
        syncTasks[server.id]?.cancel()
        let priorSyncTask = (syncQueueTail?.serverID != server.id) ? syncQueueTail?.task : nil
        let syncToken = UUID()
        syncStates[server.id] = .syncing(found: 0, library: "")
        if var attempted = PlexServerStore.shared.server(id: server.id) {
            attempted.lastSyncAttemptDate = Date()
            PlexServerStore.shared.upsert(attempted)
        }

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.syncQueueTail?.token == syncToken {
                    self.syncQueueTail = nil
                }
                // Given up for a profile switch: left as syncing, the server
                // would be skipped by every automatic sync from then on.
                if !Task.isCancelled, case .syncing = self.syncStates[server.id] {
                    self.syncStates[server.id] = .idle
                }
            }
            if let priorSyncTask {
                await priorSyncTask.value
            }
            do {
                try Task.checkCancellation()
                guard self.activeProfileID == profileID else { return }
                if !force, self.isPlaybackActive { return }
                let currentServer = PlexServerStore.shared.server(id: server.id) ?? server
                guard !currentServer.isDisabled, !currentServer.selectedLibraryIDs.isEmpty else { return }
                // Fresh change markers; the connected list can be hours old.
                let libraries = (try? await client.libraries()) ?? connectedLibraries
                let selected = libraries.filter { currentServer.selectedLibraryIDs.contains($0.id) }
                let previousTitles = PlexLibraryIndex.shared.titles(forServerID: server.id)
                let readAt = Int64(Date().timeIntervalSince1970)
                let serverID = server.id
                let budget = Self.remainingSyncBudget(forServerID: serverID)
                let outcome = try await Self.syncLibraries(
                    selected,
                    client: client,
                    serverID: serverID,
                    previousTitles: previousTitles,
                    previousMarkers: currentServer.libraryChangeMarkers ?? [:],
                    knownOversized: currentServer.oversizedLibraries ?? [:],
                    force: force,
                    budget: budget,
                    onProgress: { [weak self] found, libraryName in
                        Task { @MainActor [weak self] in
                            guard let self, case .syncing = self.syncStates[serverID] else { return }
                            self.syncStates[serverID] = .syncing(found: found, library: libraryName)
                        }
                    }
                )
                try Task.checkCancellation()
                guard self.activeProfileID == profileID else { return }
                // Nothing synced: report why, and leave the index as it was.
                if let failure = outcome.firstFailure, outcome.syncedLibraries == 0, outcome.oversized.isEmpty {
                    throw failure
                }
                let titles = outcome.titles
                let (titlesChanged, episodeCount) = await Task.detached(priority: .utility) {
                    let changed = titles != previousTitles
                    let episodes = titles.reduce(0) { count, title in
                        title.type == "series" ? count + title.items.count : count
                    }
                    return (changed, episodes)
                }.value
                try Task.checkCancellation()
                guard self.activeProfileID == profileID else { return }
                if titlesChanged {
                    try await PlexLibraryIndex.shared.replace(titles: titles, forServerID: server.id)
                    // Saving can take seconds: a disconnect, a Plex Home
                    // switch or a profile switch may have come in meanwhile.
                    try Task.checkCancellation()
                    guard self.activeProfileID == profileID else { return }
                }
                // Kept, failed and oversized libraries keep their states; what
                // was played in them since the last read arrives through
                // `refreshWatchStates`.
                PlexLibraryIndex.shared.setWatchStates(outcome.states, forServerID: server.id, merging: !outcome.replacesWatchStates)
                if !outcome.replacesWatchStates { await self.refreshWatchStates(forServerID: server.id) }
                if var updated = PlexServerStore.shared.server(id: server.id) {
                    updated.lastSyncDate = Date()
                    updated.lastSyncTitleCount = titles.count
                    updated.libraryChangeMarkers = outcome.markers
                    updated.oversizedLibraries = outcome.oversized.isEmpty ? nil : outcome.oversized
                    if outcome.listedEverything { updated.watchStateReadAt = readAt }
                    PlexServerStore.shared.upsert(updated)
                }
                self.syncStates[server.id] = .done(PlexSyncReport(
                    titles: titles.count,
                    episodes: episodeCount,
                    oversizedLibraries: outcome.oversizedLibraries,
                    failedLibraries: outcome.failures
                ))
                if !self.isPlaybackActive,
                   PlexCollectionStore.shared.collections.contains(where: { $0.serverID == server.id }) {
                    await self.syncCollections(forServerID: server.id, force: force, libraries: libraries)
                }
            } catch is CancellationError {
                // Superseded by a newer sync or a disconnect.
            } catch {
                if self.activeProfileID == profileID {
                    if (error as? PlexClient.ClientError)?.isUnauthorized == true { self.needsSignIn = true }
                    self.syncStates[server.id] = .failed(error.localizedDescription)
                }
            }
        }
        syncTasks[server.id] = task
        syncQueueTail = (token: syncToken, serverID: server.id, task: task)
    }

    /// Lists each library that changed since the last sync and keeps the rest
    /// as they were. A library whose listing fails keeps its titles and
    /// marker from the last sync; one too large to sync is skipped, and one
    /// already known to be too large isn't asked again unless `force`.
    ///
    /// `budget` is shared by every library: each one listed or kept uses up
    /// its items, and a library that would pass what is left is too large to
    /// sync. A per-library limit let several libraries just under it add up to
    /// more than the Apple TV could hold.
    /// Throws only for cancellation and a refused token.
    nonisolated static func syncLibraries(
        _ libraries: [PlexLibrary],
        client: PlexClient,
        serverID: String,
        previousTitles: [PlexIndexedTitle],
        previousMarkers: [String: String],
        knownOversized: [String: Int],
        force: Bool,
        budget: Int = PlexClient.syncItemLimit,
        onProgress: @escaping (_ found: Int, _ library: String) -> Void = { _, _ in }
    ) async throws -> PlexLibrarySyncOutcome {
        var outcome = PlexLibrarySyncOutcome()
        var found = 0
        var remaining = budget
        func markOversized(_ library: PlexLibrary, itemCount: Int) {
            outcome.oversized[library.id] = itemCount
            outcome.oversizedLibraries.append(PlexSyncReport.OversizedLibrary(name: library.name, itemCount: itemCount))
        }
        for library in libraries {
            try Task.checkCancellation()
            // Only the Sync button checks again: a library past the limit
            // rarely drops under it, and each check downloads a page of it.
            if !force, let count = knownOversized[library.id] {
                markOversized(library, itemCount: count)
                continue
            }
            let kept = previousTitles.filter { $0.libraryID == library.id }
            // Titles synced before file formats were kept are listed once more,
            // and so is a library with nothing kept: its titles may be missing
            // from disk, and an empty library costs one request.
            let hasFileDetails = kept.contains { $0.items.contains { $0.details != nil } }
            // About as a listing counts it: each show and each playable item.
            let keptItems = kept.reduce(0) { $0 + $1.items.count + ($1.type == "series" ? 1 : 0) }
            if !force, hasFileDetails, let marker = library.changeMarker, previousMarkers[library.id] == marker {
                if keptItems > remaining {
                    markOversized(library, itemCount: keptItems)
                    continue
                }
                remaining -= keptItems
                outcome.markers[library.id] = marker
                outcome.titles += kept
                found += kept.reduce(0) { $0 + $1.items.count }
                outcome.listedEverything = false
                outcome.syncedLibraries += 1
                continue
            }
            let foundBefore = found
            let progress: (Int, Int?) -> Void = { count, _ in onProgress(foundBefore + count, library.name) }
            // Episodes listed before the shows turned out too many.
            var listedEpisodes = 0
            do {
                if library.type == "movie" {
                    let movies = try await client.items(libraryID: library.id, type: .movie, maxItems: remaining, onPageFetched: progress)
                    remaining -= movies.count
                    found += movies.count
                    for movie in movies { outcome.states[movie.ratingKey] = PlexWatchState(movie) }
                    outcome.titles += PlexLibraryResolver.resolve(movies: movies, shows: [], episodes: [], serverID: serverID, library: library)
                } else {
                    // Episodes first: in a library too large to sync they are
                    // what passes the limit, and the first page says so.
                    let episodes = try await client.items(libraryID: library.id, type: .episode, maxItems: remaining, onPageFetched: progress)
                    listedEpisodes = episodes.count
                    let shows = try await client.items(
                        libraryID: library.id,
                        type: .show,
                        maxItems: remaining - episodes.count,
                        onPageFetched: { count, total in progress(episodes.count + count, total) }
                    )
                    remaining -= episodes.count + shows.count
                    found += episodes.count + shows.count
                    for episode in episodes { outcome.states[episode.ratingKey] = PlexWatchState(episode) }
                    outcome.titles += PlexLibraryResolver.resolve(movies: [], shows: shows, episodes: episodes, serverID: serverID, library: library)
                }
                outcome.markers[library.id] = library.changeMarker
                outcome.syncedLibraries += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as PlexClient.ClientError where error.isUnauthorized {
                throw error
            } catch let error as PlexClient.ClientError where error.isLibraryTooLarge {
                markOversized(library, itemCount: error.itemCount.map { $0 + listedEpisodes } ?? 0)
            } catch {
                if let count = knownOversized[library.id] {
                    // The Sync button couldn't check it again: still too large.
                    markOversized(library, itemCount: count)
                    continue
                }
                // Its titles from the last sync use up the limit like any others;
                // past it they go, and the next sync lists the library again.
                if keptItems <= remaining {
                    remaining -= keptItems
                    outcome.titles += kept
                    if let marker = previousMarkers[library.id] { outcome.markers[library.id] = marker }
                }
                outcome.failures.append(PlexSyncReport.LibraryFailure(name: library.name, reason: error.localizedDescription))
                outcome.firstFailure = outcome.firstFailure ?? error
                outcome.listedEverything = false
            }
        }
        return outcome
    }

    // MARK: - Libraries too large to sync

    /// How long the answer for one title in a library too large to sync is
    /// used before the server is asked again.
    nonisolated static let oversizedLookupInterval: TimeInterval = 15 * 60

    /// How long a stream list waits for that lookup, counted from when it
    /// starts, before it shows what it has.
    nonisolated static let streamListLookupWait: TimeInterval = 2.5

    /// Starts looking a stream list's title up in libraries too large to
    /// sync. Nil when no connected server has one.
    func startOversizedLookup(contentId: String, type: String) -> Task<Bool, Never>? {
        guard hasOversizedLibraries, NSClassFromString("XCTestCase") == nil else { return nil }
        return Task { await self.lookUpInOversizedLibraries(contentId: contentId, type: type) }
    }

    /// Whether `lookup` finished within `timeout`. It keeps running either way.
    func waitForLookup(_ lookup: Task<Bool, Never>, timeout: TimeInterval) async -> Bool {
        let gate = PlexWaitGate<Bool>()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            Task { @MainActor in
                _ = await lookup.value
                gate.resume(continuation, returning: true)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                gate.resume(continuation, returning: false)
            }
        }
    }

    /// Whether a connected server has a selected library too large to sync.
    var hasOversizedLibraries: Bool {
        PlexServerStore.shared.servers.contains { server in
            guard !server.isDisabled,
                  let oversized = server.oversizedLibraries,
                  server.selectedLibraryIDs.contains(where: { oversized[$0] != nil }) else { return false }
            return connectionState(for: server.id).isConnected
        }
    }

    /// Asks each connected server about one title in its libraries too large
    /// to sync, and adds what it finds to `PlexLibraryIndex` for stream lists
    /// and playback, with Plex's watch state for each movie or episode found.
    /// The name and year come from the metadata cache, filled when the
    /// title's details load; without them nothing is asked.
    /// - Returns: whether anything was found.
    @discardableResult
    func lookUpInOversizedLibraries(contentId: String, type: String) async -> Bool {
        guard let meta = CinemetaCatalogRepository.cachedMetadata(for: contentId) else { return false }
        let target = PlexLargeLibraryLookup.Target(contentId: contentId, meta: meta)
        let wantsShows = type == "series" || meta.isSeries
        let index = PlexLibraryIndex.shared
        var requests: [(serverID: String, library: PlexLibrary, client: PlexClient)] = []
        for server in PlexServerStore.shared.servers {
            guard !server.isDisabled,
                  let oversized = server.oversizedLibraries,
                  let client = client(forServerID: server.id),
                  case .connected(let libraries) = connectionState(for: server.id) else { continue }
            for library in libraries where oversized[library.id] != nil
                && server.selectedLibraryIDs.contains(library.id)
                && (library.type == "show") == wantsShows {
                if index.wasLookedUp(contentId: contentId, serverID: server.id, libraryID: library.id, within: Self.oversizedLookupInterval) {
                    continue
                }
                requests.append((server.id, library, client))
            }
        }
        guard !requests.isEmpty else { return false }
        let profileID = activeProfileID
        let results = await withTaskGroup(of: (serverID: String, library: PlexLibrary, found: PlexLargeLibraryLookup.Found?).self) { group in
            for request in requests {
                group.addTask {
                    let found = try? await PlexLargeLibraryLookup.find(
                        target, in: request.library, serverID: request.serverID, client: request.client
                    )
                    return (request.serverID, request.library, found)
                }
            }
            var results: [(serverID: String, library: PlexLibrary, found: PlexLargeLibraryLookup.Found?)] = []
            for await result in group { results.append(result) }
            return results
        }
        guard activeProfileID == profileID else { return false }
        // A failed request is asked again on the next stream list.
        let answered = results.compactMap { result -> (serverID: String, libraryID: String, found: PlexLargeLibraryLookup.Found)? in
            result.found.map { (serverID: result.serverID, libraryID: result.library.id, found: $0) }
        }
        guard !answered.isEmpty else { return false }
        for (serverID, lookups) in Dictionary(grouping: answered, by: { $0.serverID }) {
            let states = lookups.reduce(into: [String: PlexWatchState]()) { all, lookup in
                all.merge(lookup.found.states) { _, new in new }
            }
            if !states.isEmpty { index.setWatchStates(states, forServerID: serverID, merging: true) }
        }
        let titles = answered.flatMap { $0.found.titles }
        index.recordLookup(
            contentId: contentId,
            libraries: answered.map { (serverID: $0.serverID, libraryID: $0.libraryID) },
            found: titles
        )
        return !titles.isEmpty
    }

    // MARK: - Personal Collections

    /// Fetches every collection across a connected server's movie and show libraries.
    func fetchCollections(forServerID serverID: String) async throws -> [PlexCollection] {
        guard let client = client(forServerID: serverID) else {
            throw PlexClient.ClientError(message: L10n.string(
                "plex_unreachable",
                fallback: "No address for this server answered. Check that it's running and on the same network."
            ))
        }
        do {
            let libraries = try await client.libraries()
            var all: [PlexCollection] = []
            try await withThrowingTaskGroup(of: [PlexCollection].self) { group in
                for library in libraries {
                    group.addTask {
                        try await client.collections(libraryID: library.id, libraryName: library.name)
                    }
                }
                for try await batch in group {
                    all.append(contentsOf: batch)
                }
            }
            return all.sorted {
                if $0.libraryName != $1.libraryName {
                    return $0.libraryName.localizedCaseInsensitiveCompare($1.libraryName) == .orderedAscending
                }
                let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.ratingKey < $1.ratingKey
            }
        } catch let error as PlexClient.ClientError where error.isUnauthorized {
            needsSignIn = true
            throw error
        }
    }

    /// Lightweight foreground / Home-appear check that refreshes any server with
    /// selected collections once `minimumInterval` has elapsed.
    func syncDueCollections(
        minimumInterval: TimeInterval = PlexSessionManager.collectionAutoSyncInterval,
        runsInTests: Bool = false
    ) {
        guard !isPlaybackActive else { return }
        guard runsInTests || NSClassFromString("XCTestCase") == nil else { return }
        let configsByServer = Dictionary(grouping: PlexCollectionStore.shared.collections, by: \.serverID)
        let now = Date()
        for (serverID, configs) in configsByServer where !configs.isEmpty {
            guard let server = PlexServerStore.shared.server(id: serverID),
                  !server.isDisabled,
                  server.syncAutomatically,
                  connectionState(for: serverID).isConnected,
                  isSyncingCollections[serverID] != true else { continue }
            if let last = lastCollectionSyncDate[serverID],
               now.timeIntervalSince(last) < minimumInterval {
                continue
            }
            collectionSyncTasks[serverID]?.cancel()
            collectionSyncTasks[serverID] = Task { @MainActor [weak self] in
                await self?.syncCollections(forServerID: serverID, force: false)
            }
        }
    }

    /// Immediately syncs a newly added collection so its row populates on Home.
    func syncCollection(serverID: String, ratingKey: String) async {
        let id = PlexHomeCollectionConfig.configID(serverID: serverID, ratingKey: ratingKey)
        guard let config = PlexCollectionStore.shared.config(forID: id),
              let client = client(forServerID: serverID) else { return }
        let profileID = activeProfileID
        let libraries = (try? await client.libraries()) ?? {
            if case .connected(let connected) = connectionState(for: serverID) { return connected }
            return []
        }()
        let library = libraries.first(where: { $0.id == config.libraryID })
            ?? PlexLibrary(id: config.libraryID, name: config.libraryName, type: config.subtype == "show" ? "show" : "movie")
        let remote = (try? await client.collections(libraryID: library.id, libraryName: library.name))?
            .first(where: { $0.ratingKey == ratingKey })
        let existingByRatingKey = Dictionary(
            uniqueKeysWithValues: PlexLibraryIndex.shared.titles(forServerID: serverID).map { ($0.ratingKey, $0) }
        )
        do {
            let mediaItems = try await client.collectionItems(ratingKey: ratingKey, key: remote?.key ?? config.key)
            let resolved = try await Self.resolveCollectionItems(
                mediaItems,
                serverID: serverID,
                library: library,
                client: client,
                existingTitlesByRatingKey: existingByRatingKey
            )
            guard !Task.isCancelled, activeProfileID == profileID else { return }
            if !resolved.states.isEmpty {
                PlexLibraryIndex.shared.setWatchStates(resolved.states, forServerID: serverID, merging: true)
            }
            PlexCollectionStore.shared.updateSyncedItems(
                resolved.titles,
                forID: id,
                changeMarker: remote?.changeMarker ?? config.lastKnownChangeMarker,
                libraryChangeMarker: library.changeMarker,
                remote: remote
            )
        } catch let error as PlexClient.ClientError where error.isUnauthorized {
            if activeProfileID == profileID { needsSignIn = true }
        } catch {
            // Keep any previously cached items if a sync fails.
        }
    }

    /// Checks every selected collection on `serverID` and re-fetches items for any
    /// whose metadata, item count, or parent library marker changed on Plex.
    func syncCollections(
        forServerID serverID: String,
        force: Bool = false,
        libraries preloadedLibraries: [PlexLibrary]? = nil
    ) async {
        let store = PlexCollectionStore.shared
        let configs = store.collections.filter { $0.serverID == serverID }
        guard !configs.isEmpty,
              let client = client(forServerID: serverID) else { return }
        let profileID = activeProfileID
        isSyncingCollections[serverID] = true
        defer {
            // The flag is the server's, not the profile's: a sync given up for a
            // profile switch would otherwise hold back the next ones.
            isSyncingCollections[serverID] = false
            if activeProfileID == profileID {
                lastCollectionSyncDate[serverID] = Date()
            }
        }

        let libraries: [PlexLibrary]
        do {
            libraries = try await client.libraries()
        } catch let error as PlexClient.ClientError where error.isUnauthorized {
            if activeProfileID == profileID { needsSignIn = true }
            return
        } catch {
            guard let preloadedLibraries else { return }
            libraries = preloadedLibraries
        }
        guard !Task.isCancelled, activeProfileID == profileID else { return }

        let libraryByID = Dictionary(uniqueKeysWithValues: libraries.map { ($0.id, $0) })
        let existingByRatingKey = Dictionary(
            uniqueKeysWithValues: PlexLibraryIndex.shared.titles(forServerID: serverID).map { ($0.ratingKey, $0) }
        )
        let configsByLibrary = Dictionary(grouping: configs, by: \.libraryID)
        var mergedWatchStates: [String: PlexWatchState] = [:]

        for (libraryID, libraryConfigs) in configsByLibrary {
            guard !Task.isCancelled, activeProfileID == profileID else { return }
            let library = libraryByID[libraryID]
                ?? PlexLibrary(id: libraryID, name: libraryConfigs.first?.libraryName ?? "", type: "movie")
            let remoteCollections: [PlexCollection]
            do {
                remoteCollections = try await client.collections(libraryID: libraryID, libraryName: library.name)
            } catch let error as PlexClient.ClientError where error.isUnauthorized {
                if activeProfileID == profileID { needsSignIn = true }
                return
            } catch {
                continue
            }
            let remoteByKey = Dictionary(uniqueKeysWithValues: remoteCollections.map { ($0.ratingKey, $0) })

            for config in libraryConfigs {
                guard !Task.isCancelled, activeProfileID == profileID else { return }
                guard let remote = remoteByKey[config.ratingKey] else {
                    // Collection was deleted on the Plex server.
                    store.remove(id: config.id)
                    continue
                }

                let hasCachedItems = !store.items(forID: config.id).isEmpty
                guard Self.shouldSyncCollection(
                    config: config,
                    remote: remote,
                    libraryMarker: library.changeMarker,
                    hasCachedItems: hasCachedItems,
                    force: force
                ) else {
                    store.updateMetadata(from: remote, serverID: serverID)
                    continue
                }

                do {
                    let mediaItems = try await client.collectionItems(ratingKey: remote.ratingKey, key: remote.key)
                    let resolved = try await Self.resolveCollectionItems(
                        mediaItems,
                        serverID: serverID,
                        library: library,
                        client: client,
                        existingTitlesByRatingKey: existingByRatingKey
                    )
                    guard !Task.isCancelled, activeProfileID == profileID else { return }
                    mergedWatchStates.merge(resolved.states) { _, new in new }
                    store.updateSyncedItems(
                        resolved.titles,
                        forID: config.id,
                        changeMarker: remote.changeMarker,
                        libraryChangeMarker: library.changeMarker,
                        remote: remote
                    )
                } catch let error as PlexClient.ClientError where error.isUnauthorized {
                    if activeProfileID == profileID { needsSignIn = true }
                    return
                } catch {
                    continue
                }
            }
        }

        if !mergedWatchStates.isEmpty, activeProfileID == profileID {
            PlexLibraryIndex.shared.setWatchStates(mergedWatchStates, forServerID: serverID, merging: true)
        }
    }

    nonisolated static func shouldSyncCollection(
        config: PlexHomeCollectionConfig,
        remote: PlexCollection,
        libraryMarker: String?,
        hasCachedItems: Bool,
        force: Bool
    ) -> Bool {
        if force || !hasCachedItems { return true }
        if config.lastKnownChangeMarker != remote.changeMarker { return true }
        if let libraryMarker, config.lastLibraryChangeMarker != libraryMarker { return true }
        return false
    }

    /// Resolves collection children into `PlexIndexedTitle`s while preserving the
    /// collection's exact order from Plex.
    nonisolated static func resolveCollectionItems(
        _ mediaItems: [PlexMediaItem],
        serverID: String,
        library: PlexLibrary,
        client: PlexClient,
        existingTitlesByRatingKey: [String: PlexIndexedTitle]
    ) async throws -> (titles: [PlexIndexedTitle], states: [String: PlexWatchState]) {
        var states: [String: PlexWatchState] = [:]
        var showsNeedingEpisodes: [PlexMediaItem] = []
        for item in mediaItems where item.type == "show" {
            if let existing = existingTitlesByRatingKey[item.ratingKey], !existing.items.isEmpty {
                continue
            }
            showsNeedingEpisodes.append(item)
        }

        var fetchedEpisodesByShow: [String: [PlexMediaItem]] = [:]
        if !showsNeedingEpisodes.isEmpty {
            var iterator = showsNeedingEpisodes.makeIterator()
            try await withThrowingTaskGroup(of: (String, [PlexMediaItem]).self) { group in
                func enqueueNext() {
                    guard let show = iterator.next() else { return }
                    group.addTask {
                        let episodes = try await client.episodes(showRatingKey: show.ratingKey)
                        return (show.ratingKey, episodes)
                    }
                }
                for _ in 0..<4 { enqueueNext() }
                while let (showKey, episodes) = try await group.next() {
                    fetchedEpisodesByShow[showKey] = episodes
                    enqueueNext()
                }
            }
        }

        var resolvedTitles: [PlexIndexedTitle] = []
        var seenRatingKeys = Set<String>()
        for item in mediaItems {
            guard seenRatingKeys.insert(item.ratingKey).inserted else { continue }
            if item.type == "movie" {
                states[item.ratingKey] = PlexWatchState(item)
                if let resolved = PlexLibraryResolver.resolve(
                    movies: [item],
                    shows: [],
                    episodes: [],
                    serverID: serverID,
                    library: library
                ).first {
                    resolvedTitles.append(resolved)
                } else if let existing = existingTitlesByRatingKey[item.ratingKey] {
                    resolvedTitles.append(existing)
                }
            } else if item.type == "show" {
                if let existing = existingTitlesByRatingKey[item.ratingKey], !existing.items.isEmpty {
                    let showLibrary = PlexLibrary(id: existing.libraryID, name: existing.libraryName, type: "show")
                    let updated = PlexIndexedTitle(
                        contentId: PlexLibraryIndex.contentId(serverID: serverID, ratingKey: item.ratingKey),
                        serverID: serverID,
                        libraryID: showLibrary.id,
                        libraryName: showLibrary.name,
                        ratingKey: item.ratingKey,
                        type: "series",
                        name: item.title.isEmpty ? existing.name : item.title,
                        overview: item.summary ?? existing.overview,
                        year: item.year ?? existing.year,
                        genres: item.genres ?? existing.genres,
                        rating: item.rating ?? existing.rating,
                        contentRating: item.contentRating ?? existing.contentRating,
                        premiereDate: item.originallyAvailableAt ?? existing.premiereDate,
                        durationMs: item.durationMs ?? existing.durationMs,
                        imdbId: item.imdbId ?? existing.imdbId,
                        tmdbId: item.tmdbId ?? existing.tmdbId,
                        thumb: item.thumb ?? existing.thumb,
                        art: item.art ?? existing.art,
                        cast: item.cast ?? existing.cast,
                        directors: item.directors ?? existing.directors,
                        items: existing.items
                    )
                    resolvedTitles.append(updated)
                } else {
                    let episodes = fetchedEpisodesByShow[item.ratingKey] ?? []
                    for episode in episodes {
                        states[episode.ratingKey] = PlexWatchState(episode)
                    }
                    if let resolved = PlexLibraryResolver.resolve(
                        movies: [],
                        shows: [item],
                        episodes: episodes,
                        serverID: serverID,
                        library: library
                    ).first {
                        resolvedTitles.append(resolved)
                    }
                }
            }
        }
        return (resolvedTitles, states)
    }
}
