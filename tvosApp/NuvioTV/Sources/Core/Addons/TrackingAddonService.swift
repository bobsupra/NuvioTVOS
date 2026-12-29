import Foundation

/// Stremio "tracking" add-ons: add-ons that declare the `player` or `library`
/// resource receive the user's activity instead of providing content, so a
/// tracking service can follow along.
///
/// Protocol (stremio-addon-sdk docs/protocol.md):
/// - `/player/{type}/{videoID}/action={start|pause|stop}&currentTime={ms}&duration={ms}.json`
/// - `/library/{type}/{id}/action={libraryAdd|libraryRemove|watched|unwatched}[&videoId=a,b].json`
/// Each event is sent once to every add-on that declares the resource and
/// matches its `types` / `idPrefixes`. The response is not used.
///
/// Sharing is opt-in per add-on: nothing is sent until the user turns an
/// add-on on in Settings > Add-ons > Tracking Add-ons.
enum TrackingAddonService {
    enum PlayerAction: String {
        case start
        case pause
        case stop
    }

    enum LibraryAction: String {
        case libraryAdd
        case libraryRemove
        case watched
        case unwatched
    }

    /// Per-profile list of manifest URLs the user allowed to receive activity.
    /// Kept on this Apple TV only: consent is not synced to other devices.
    static let approvedManifestsKey = "nuvio.tv.trackingAddons.approvedManifestURLs"

    /// Per-profile list of manifest URLs with periodic playback heartbeats enabled.
    /// Kept on this Apple TV only alongside `approvedManifestsKey`.
    static let playbackHeartbeatManifestsKey = "nuvio.tv.trackingAddons.playbackHeartbeatManifestURLs"

    /// Interval between periodic playback state heartbeats while enabled.
    static let playbackHeartbeatInterval: TimeInterval = 30

    /// HTTP header advertising the playback heartbeat interval (in seconds) on
    /// `player` requests when heartbeat is enabled for an add-on.
    static let playbackHeartbeatHeaderField = "X-Nuvio-Playback-Heartbeat"

    /// Posted whenever tracking add-on consent, heartbeat settings, or installed
    /// add-on enabled states change so active playback reporters can react immediately.
    static let configurationDidChangeNotification = Notification.Name("nuvio.tv.trackingAddons.configurationDidChange")

    /// Stremio splits long `videoId` lists into events of up to 100 videos.
    static let maxVideoIdsPerEvent = 100

    // MARK: - Consent

    static func approvedManifestURLs(in defaults: UserDefaults = ProfileSettings.current) -> Set<String> {
        Set(defaults.stringArray(forKey: approvedManifestsKey) ?? [])
    }

    static func isApproved(_ manifestURL: URL, in defaults: UserDefaults = ProfileSettings.current) -> Bool {
        approvedManifestURLs(in: defaults).contains(manifestURL.absoluteString)
    }

    static func setApproved(_ approved: Bool, manifestURL: URL, in defaults: UserDefaults = ProfileSettings.current) {
        let previous = approvedManifestURLs(in: defaults)
        var urls = previous
        if approved {
            urls.insert(manifestURL.absoluteString)
        } else {
            urls.remove(manifestURL.absoluteString)
        }
        guard urls != previous else { return }
        defaults.set(urls.sorted(), forKey: approvedManifestsKey)
        NotificationCenter.default.post(name: configurationDidChangeNotification, object: nil)
    }

    // MARK: - Playback Heartbeat

    static func playbackHeartbeatManifestURLs(in defaults: UserDefaults = ProfileSettings.current) -> Set<String> {
        Set(defaults.stringArray(forKey: playbackHeartbeatManifestsKey) ?? [])
    }

    static func isPlaybackHeartbeatEnabled(_ manifestURL: URL, in defaults: UserDefaults = ProfileSettings.current) -> Bool {
        playbackHeartbeatManifestURLs(in: defaults).contains(manifestURL.absoluteString)
    }

    static func setPlaybackHeartbeatEnabled(_ enabled: Bool, manifestURL: URL, in defaults: UserDefaults = ProfileSettings.current) {
        let previous = playbackHeartbeatManifestURLs(in: defaults)
        var urls = previous
        if enabled {
            urls.insert(manifestURL.absoluteString)
        } else {
            urls.remove(manifestURL.absoluteString)
        }
        guard urls != previous else { return }
        defaults.set(urls.sorted(), forKey: playbackHeartbeatManifestsKey)
        NotificationCenter.default.post(name: configurationDidChangeNotification, object: nil)
    }

    // MARK: - URLs

    static func playerExtra(action: PlayerAction, currentTimeMs: Int64, durationMs: Int64) -> String {
        "action=\(action.rawValue)&currentTime=\(max(0, currentTimeMs))&duration=\(max(0, durationMs))"
    }

    static func libraryExtras(action: LibraryAction, videoIds: [String]) -> [String] {
        let base = "action=\(action.rawValue)"
        guard action == .watched || action == .unwatched, !videoIds.isEmpty else { return [base] }
        return stride(from: 0, to: videoIds.count, by: maxVideoIdsPerEvent).map { start in
            let chunk = videoIds[start..<min(start + maxVideoIdsPerEvent, videoIds.count)]
            let encoded = chunk.map(AddonTransportUrls.encodePathSegment).joined(separator: ",")
            return "\(base)&videoId=\(encoded)"
        }
    }

    static func playerURL(
        manifestURL: URL,
        type: String,
        videoId: String,
        action: PlayerAction,
        currentTimeMs: Int64,
        durationMs: Int64
    ) -> URL? {
        AddonTransportUrls.buildResourceURL(
            manifestURL: manifestURL,
            resource: "player",
            type: type,
            id: videoId,
            extraPathSegment: TrackingAddonService.playerExtra(action: action, currentTimeMs: currentTimeMs, durationMs: durationMs)
        )
    }

    static func libraryURLs(
        manifestURL: URL,
        type: String,
        id: String,
        action: LibraryAction,
        videoIds: [String] = []
    ) -> [URL] {
        TrackingAddonService.libraryExtras(action: action, videoIds: videoIds).compactMap { extra in
            AddonTransportUrls.buildResourceURL(
                manifestURL: manifestURL,
                resource: "library",
                type: type,
                id: id,
                extraPathSegment: extra
            )
        }
    }

    // MARK: - Sending

    static func sendPlayerEvent(
        _ action: PlayerAction,
        type: String,
        videoId: String,
        currentTime: TimeInterval,
        duration: TimeInterval,
        isHeartbeat: Bool = false
    ) {
        if isHeartbeat, action == .stop { return }
        guard currentTime.isFinite, duration.isFinite, duration > 0 else { return }
        let currentMs = Int64((max(0, currentTime) * 1000).rounded())
        let durationMs = Int64((duration * 1000).rounded())
        dispatch(
            resource: "player",
            type: type,
            id: videoId,
            requiresPlaybackHeartbeat: isHeartbeat
        ) { manifestURL in
            TrackingAddonService.playerURL(
                manifestURL: manifestURL,
                type: type,
                videoId: videoId,
                action: action,
                currentTimeMs: currentMs,
                durationMs: durationMs
            ).map { [$0] } ?? []
        }
    }

    /// `profileID` is the profile the event belongs to: the active one unless
    /// the change was started on another and confirmed later.
    static func sendLibraryEvent(
        _ action: LibraryAction,
        type: String,
        id: String,
        videoIds: [String] = [],
        profileID: String?? = nil
    ) {
        dispatch(resource: "library", type: type, id: id, profileID: profileID) { manifestURL in
            TrackingAddonService.libraryURLs(manifestURL: manifestURL, type: type, id: id, action: action, videoIds: videoIds)
        }
    }

    /// A user added or removed a title from their library or watchlist.
    /// `profileID` as in `sendLibraryEvent`.
    static func sendLibraryMembership(_ isInLibrary: Bool, meta: NuvioMeta, profileID: String?? = nil) {
        sendLibraryEvent(isInLibrary ? .libraryAdd : .libraryRemove, type: meta.type, id: meta.id, profileID: profileID)
    }

    /// A user marked a whole title watched or unwatched.
    static func sendWatched(_ isWatched: Bool, meta: NuvioMeta) {
        PlexWatched.markTitle(meta: meta, watched: isWatched)
        sendLibraryEvent(isWatched ? .watched : .unwatched, type: meta.type, id: meta.id)
    }

    /// One queue per add-on, so its events arrive in the order they happened.
    static let eventQueue = TrackingEventQueue()

    /// Sends to every approved, installed and enabled add-on whose manifest
    /// declares `resource` for this type and id. Fire and forget, but in
    /// order per add-on: a quick start, pause and stop must not reach it as
    /// stop before start.
    ///
    /// An event can wait in its add-on's queue behind a slow request. When it
    /// runs, the add-on must still be approved and installed for the profile
    /// that produced the event: turning an add-on off withdraws consent, so
    /// what is still waiting for it is dropped. Switching profiles doesn't
    /// drop anything; those events belong to the profile that approved them.
    ///
    /// `profileID` (when given) is the profile the event belongs to; its
    /// consent and add-ons decide where it goes, even if another is active now.
    private static func dispatch(
        resource: String,
        type: String,
        id: String,
        profileID requestedProfileID: String?? = nil,
        requiresPlaybackHeartbeat: Bool = false,
        urls: @escaping @Sendable (URL) -> [URL]
    ) {
        let (profileID, manifestURLs) = requiresPlaybackHeartbeat
            ? heartbeatTargets(profileID: requestedProfileID)
            : eventTargets(profileID: requestedProfileID)
        guard !manifestURLs.isEmpty else { return }
        let defaults = ProfileSettings.store(for: profileID)
        for manifestURL in manifestURLs {
            let work: @Sendable () async -> Void = {
                await deliver(
                    to: manifestURL,
                    resource: resource, type: type, id: id,
                    defaults: defaults,
                    requiresPlaybackHeartbeat: requiresPlaybackHeartbeat,
                    urls: urls,
                    send: { request in _ = try? await TrackingAddonService.session.data(for: request) }
                )
            }
            if requiresPlaybackHeartbeat {
                eventQueue.enqueueIfIdle(key: manifestURL.absoluteString, work)
            } else {
                eventQueue.enqueue(key: manifestURL.absoluteString, work)
            }
        }
    }

    /// The profile an event belongs to and the add-ons it may go to: the ones
    /// that profile approved and has installed and enabled. `profileID` nil
    /// means the active profile.
    static func eventTargets(profileID requestedProfileID: String?? = nil) -> (profileID: String?, manifestURLs: [URL]) {
        let profileID = requestedProfileID ?? ProfileSettings.activeProfileID
        let defaults = requestedProfileID == nil ? ProfileSettings.current : ProfileSettings.store(for: profileID)
        let approved = approvedManifestURLs(in: defaults)
        guard !approved.isEmpty else { return (profileID, []) }
        let manifestURLs = CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults)
            .filter { approved.contains($0.absoluteString) }
        return (profileID, manifestURLs)
    }

    /// Subset of `eventTargets` with Playback Heartbeat enabled.
    static func heartbeatTargets(profileID requestedProfileID: String?? = nil) -> (profileID: String?, manifestURLs: [URL]) {
        let (profileID, approvedURLs) = eventTargets(profileID: requestedProfileID)
        guard !approvedURLs.isEmpty else { return (profileID, []) }
        let defaults = requestedProfileID == nil ? ProfileSettings.current : ProfileSettings.store(for: profileID)
        let enabled = playbackHeartbeatManifestURLs(in: defaults)
        guard !enabled.isEmpty else { return (profileID, []) }
        return (profileID, approvedURLs.filter { enabled.contains($0.absoluteString) })
    }

    static func hasPlaybackHeartbeatTargets(profileID requestedProfileID: String?? = nil) -> Bool {
        !heartbeatTargets(profileID: requestedProfileID).manifestURLs.isEmpty
    }

    /// Whether `manifestURL` may still receive events for the profile whose
    /// settings are `defaults`: approved, and installed and enabled.
    static func mayReceiveEvents(_ manifestURL: URL, in defaults: UserDefaults) -> Bool {
        isApproved(manifestURL, in: defaults)
            && CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults).contains(manifestURL)
    }

    /// Whether `manifestURL` may receive periodic playback heartbeats for `defaults`.
    static func mayReceiveHeartbeat(_ manifestURL: URL, in defaults: UserDefaults) -> Bool {
        mayReceiveEvents(manifestURL, in: defaults)
            && isPlaybackHeartbeatEnabled(manifestURL, in: defaults)
    }

    /// One queued event for one add-on, checked again when it runs.
    static func deliver(
        to manifestURL: URL,
        resource: String,
        type: String,
        id: String,
        defaults: UserDefaults,
        requiresPlaybackHeartbeat: Bool = false,
        urls: @Sendable (URL) -> [URL],
        send: @Sendable (URLRequest) async -> Void,
        manifest: @Sendable (URL) async -> TrackingAddonManifest? = { await TrackingAddonService.manifest(for: $0) }
    ) async {
        func isEligible() -> Bool {
            requiresPlaybackHeartbeat
                ? mayReceiveHeartbeat(manifestURL, in: defaults)
                : mayReceiveEvents(manifestURL, in: defaults)
        }
        guard isEligible(),
              let manifest = await manifest(manifestURL),
              manifest.supports(resource, type: type, id: id) else { return }
        for url in urls(manifestURL) {
            // Turned off, disabled, uninstalled, or heartbeat disabled while its
            // manifest was loading or an earlier request to it was still running.
            guard isEligible() else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            if resource.caseInsensitiveCompare("player") == .orderedSame,
               isPlaybackHeartbeatEnabled(manifestURL, in: defaults) {
                request.setValue(
                    String(Int(playbackHeartbeatInterval)),
                    forHTTPHeaderField: playbackHeartbeatHeaderField
                )
            }
            await send(request)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    // MARK: - Manifest

    static func manifest(for manifestURL: URL) async -> TrackingAddonManifest? {
        guard let data = await StremioManifestDataCache.shared.data(for: manifestURL) else { return nil }
        return try? JSONDecoder().decode(TrackingAddonManifest.self, from: data)
    }
}

/// The part of a Stremio manifest that tracking needs.
struct TrackingAddonManifest: Decodable, Equatable {
    struct Resource: Decodable, Equatable {
        let name: String
        let types: [String]?
        let idPrefixes: [String]?

        enum CodingKeys: String, CodingKey { case name, types, idPrefixes }

        init(name: String, types: [String]? = nil, idPrefixes: [String]? = nil) {
            self.name = name
            self.types = types
            self.idPrefixes = idPrefixes
        }

        init(from decoder: Decoder) throws {
            if let value = try? decoder.singleValueContainer().decode(String.self) {
                self.init(name: value)
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                name: (try? container.decode(String.self, forKey: .name)) ?? "",
                types: try? container.decode([String].self, forKey: .types),
                idPrefixes: try? container.decode([String].self, forKey: .idPrefixes)
            )
        }
    }

    let id: String?
    let name: String?
    let types: [String]?
    let idPrefixes: [String]?
    let resources: [Resource]

    enum CodingKeys: String, CodingKey { case id, name, types, idPrefixes, resources }

    init(id: String? = nil, name: String? = nil, types: [String]? = nil, idPrefixes: [String]? = nil, resources: [Resource]) {
        self.id = id
        self.name = name
        self.types = types
        self.idPrefixes = idPrefixes
        self.resources = resources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try? container.decode(String.self, forKey: .id)
        name = try? container.decode(String.self, forKey: .name)
        types = try? container.decode([String].self, forKey: .types)
        idPrefixes = try? container.decode([String].self, forKey: .idPrefixes)
        resources = (try? container.decode([Resource].self, forKey: .resources)) ?? []
    }

    var tracksPlayback: Bool { declares("player") }
    var tracksLibrary: Bool { declares("library") }
    var isTrackingAddon: Bool { tracksPlayback || tracksLibrary }

    private func declares(_ resource: String) -> Bool {
        resources.contains { $0.name.caseInsensitiveCompare(resource) == .orderedSame }
    }

    func supports(_ resourceName: String, type: String, id: String) -> Bool {
        resources.contains { resource in
            guard resource.name.caseInsensitiveCompare(resourceName) == .orderedSame else { return false }
            let supportedTypes = (resource.types?.isEmpty == false ? resource.types : types) ?? []
            let typeMatches = supportedTypes.isEmpty
                || supportedTypes.contains { AddonTransportUrls.isTypeEquivalent($0, type) }
            let prefixes = (resource.idPrefixes?.isEmpty == false ? resource.idPrefixes : idPrefixes) ?? []
            let idMatches = prefixes.isEmpty
                || prefixes.contains { id.lowercased().hasPrefix($0.lowercased()) }
            return typeMatches && idMatches
        }
    }
}

/// Turns the player's state changes into Stremio player events: `start` when
/// playback starts or resumes, `pause`, `stop` when the player closes or the
/// video changes, the current state again after a seek, and optional periodic
/// heartbeats while enabled for at least one approved add-on.
@MainActor
final class TrackingAddonPlaybackReporter {
    struct Item: Equatable {
        let type: String
        let videoId: String
    }

    typealias Send = (TrackingAddonService.PlayerAction, Item, TimeInterval, TimeInterval) -> Void
    typealias Scheduler = @MainActor (_ interval: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> (() -> Void)

    private final class HeartbeatLifecycle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelHeartbeat: (() -> Void)?
        private var configObserver: NSObjectProtocol?

        var isScheduled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelHeartbeat != nil
        }

        func setCancel(_ cancel: (() -> Void)?) {
            lock.lock()
            let previous = cancelHeartbeat
            cancelHeartbeat = cancel
            lock.unlock()
            previous?()
        }

        func setObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = configObserver
            configObserver = observer
            lock.unlock()
            if let previous {
                NotificationCenter.default.removeObserver(previous)
            }
        }

        func cancelAll() {
            setCancel(nil)
            setObserver(nil)
        }

        deinit {
            cancelAll()
        }
    }

    private let send: Send
    private let sendHeartbeat: Send
    private let heartbeatInterval: TimeInterval
    private let hasHeartbeatTargets: () -> Bool
    private let scheduleHeartbeat: Scheduler
    private let lifecycle = HeartbeatLifecycle()

    private var item: Item?
    private var lastAction: TrackingAddonService.PlayerAction?
    private var lastTime: TimeInterval = 0
    private var lastDuration: TimeInterval = 0
    private var isForegroundActive = true
    private var didPauseForBackground = false
    /// Events that happened before the duration was known (players often report
    /// playing before it), in order, for `pendingItem`. Sent once it is known.
    private var pending: [TrackingAddonService.PlayerAction] = []
    private var pendingItem: Item?

    convenience init(send: @escaping Send) {
        self.init(
            heartbeatInterval: TrackingAddonService.playbackHeartbeatInterval,
            hasHeartbeatTargets: { false },
            send: send,
            sendHeartbeat: send,
            schedule: TrackingAddonPlaybackReporter.defaultScheduler,
            observeConfigurationChanges: false
        )
    }

    init(
        heartbeatInterval: TimeInterval = TrackingAddonService.playbackHeartbeatInterval,
        hasHeartbeatTargets: @escaping () -> Bool = { TrackingAddonService.hasPlaybackHeartbeatTargets() },
        send: @escaping Send = { action, item, currentTime, duration in
            TrackingAddonService.sendPlayerEvent(
                action,
                type: item.type,
                videoId: item.videoId,
                currentTime: currentTime,
                duration: duration,
                isHeartbeat: false
            )
        },
        sendHeartbeat: @escaping Send = { action, item, currentTime, duration in
            TrackingAddonService.sendPlayerEvent(
                action,
                type: item.type,
                videoId: item.videoId,
                currentTime: currentTime,
                duration: duration,
                isHeartbeat: true
            )
        },
        schedule: @escaping Scheduler = TrackingAddonPlaybackReporter.defaultScheduler,
        observeConfigurationChanges: Bool = true
    ) {
        self.heartbeatInterval = heartbeatInterval
        self.hasHeartbeatTargets = hasHeartbeatTargets
        self.send = send
        self.sendHeartbeat = sendHeartbeat
        self.scheduleHeartbeat = schedule
        if observeConfigurationChanges {
            let observer = NotificationCenter.default.addObserver(
                forName: TrackingAddonService.configurationDidChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.syncHeartbeatTimer()
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.syncHeartbeatTimer()
                    }
                }
            }
            lifecycle.setObserver(observer)
        }
    }

    deinit {
        lifecycle.cancelAll()
    }

    static func defaultScheduler(interval: TimeInterval, fire: @escaping @MainActor () -> Void) -> (() -> Void) {
        let task = Task { @MainActor in
            let nanoseconds = UInt64(max(interval, 0.1) * 1_000_000_000)
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: nanoseconds)
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                fire()
            }
        }
        return { task.cancel() }
    }

    /// Reports `start` or `pause`. Repeats of the current state are dropped.
    /// Without a duration yet, the event waits (see `durationAvailable`).
    func report(_ action: TrackingAddonService.PlayerAction, item: Item, currentTime: TimeInterval, duration: TimeInterval) {
        guard currentTime.isFinite else { return }
        guard duration.isFinite, duration > 0 else {
            hold(action, item: item)
            return
        }
        // Only this item's timing may send what waited for it; another item's
        // can't, and that item's duration was never known, so its events go.
        releasePending(for: item, currentTime: currentTime, duration: duration)
        if let previous = self.item, previous != item {
            stop()
        }
        if action == .stop {
            self.item = item
            remember(currentTime, duration)
            stop()
            return
        }
        guard self.item != item || lastAction != action else {
            remember(currentTime, duration)
            ensureHeartbeatTimer()
            return
        }
        self.item = item
        lastAction = action
        remember(currentTime, duration)
        send(action, item, currentTime, duration)
        restartHeartbeatTimer()
    }

    /// A seek re-sends the current state with the new position.
    /// `seekedItem` is the item the seek happened in. A seek in another item
    /// (the next video, before its first status was reported) is not progress
    /// for the reported one and is ignored.
    func seeked(_ seekedItem: Item?, to currentTime: TimeInterval, duration: TimeInterval) {
        guard let item, seekedItem == item, let lastAction, lastAction != .stop,
              currentTime.isFinite, duration.isFinite, duration > 0 else { return }
        remember(currentTime, duration)
        send(lastAction, item, currentTime, duration)
        restartHeartbeatTimer()
    }

    /// The player now knows the duration of `item` (the one playing): send
    /// what waited for that item, in order. What waited for another item is
    /// dropped, since its duration was never known. Also refreshes the stored
    /// position for the active reported item so periodic heartbeats stay current.
    func durationAvailable(item: Item?, currentTime: TimeInterval, duration: TimeInterval) {
        guard currentTime.isFinite, duration.isFinite, duration > 0 else { return }
        if !pending.isEmpty {
            guard let item else { dropPending(); return }
            releasePending(for: item, currentTime: currentTime, duration: duration)
            return
        }
        if let item, self.item == item, let lastAction, lastAction != .stop {
            remember(currentTime, duration)
        }
    }

    /// Suspends heartbeat scheduling while the app is backgrounded (unless PiP
    /// keeps playback active). Returning to foreground after a background pause
    /// sends one immediate state update to recover external trackers and resumes
    /// the periodic cadence.
    func setForegroundActive(_ isActive: Bool) {
        guard isForegroundActive != isActive else { return }
        isForegroundActive = isActive
        if !isActive {
            if canSendHeartbeatForCurrentState {
                didPauseForBackground = true
            }
            cancelHeartbeat()
            return
        }
        let shouldRecover = didPauseForBackground
        didPauseForBackground = false
        guard canSendHeartbeatForCurrentState, hasHeartbeatTargets() else {
            cancelHeartbeat()
            return
        }
        if shouldRecover {
            fireHeartbeat()
        }
        restartHeartbeatTimer()
    }

    /// Cancels any scheduled heartbeat without emitting a `stop` event.
    func cancelHeartbeat() {
        lifecycle.setCancel(nil)
    }

    /// Re-evaluates whether the heartbeat timer should run after settings change.
    func syncHeartbeatTimer() {
        guard canScheduleHeartbeat else {
            cancelHeartbeat()
            return
        }
        ensureHeartbeatTimer()
    }

    /// Player closed, video changed or ended: stops the item events were sent
    /// for (`item`), if any.
    ///
    /// `currentTime` and `duration` belong to `timingItem`, the one playing;
    /// nil means they belong to the reported item. They are applied only to an
    /// item they belong to, so another item's position never reaches it.
    func stop(timingFor timingItem: Item? = nil, currentTime: TimeInterval? = nil, duration: TimeInterval? = nil) {
        didPauseForBackground = false
        cancelHeartbeat()
        let hasTiming = currentTime.map(\.isFinite) == true && duration.map { $0.isFinite && $0 > 0 } == true
        func timingBelongs(to candidate: Item?) -> Bool {
            guard let candidate else { return false }
            return timingItem == nil || timingItem == candidate
        }
        if !pending.isEmpty {
            if hasTiming, timingBelongs(to: pendingItem), let currentTime, let duration {
                // Known by now: what waited goes out first, then the stop.
                flushPending(currentTime: currentTime, duration: duration)
                cancelHeartbeat()
            } else {
                // Closed before its duration was known (or with another item's
                // timing): nothing of it was sent, so nothing is stopped for it.
                dropPending()
            }
        }
        guard let reported = item, let lastAction, lastAction != .stop else { return }
        if timingBelongs(to: reported) {
            if let currentTime, currentTime.isFinite { lastTime = currentTime }
            if let duration, duration.isFinite, duration > 0 { lastDuration = duration }
        }
        self.lastAction = .stop
        send(.stop, reported, lastTime, lastDuration)
    }

    private var canSendHeartbeatForCurrentState: Bool {
        guard item != nil, let lastAction, lastAction != .stop else { return false }
        return lastTime.isFinite && lastDuration.isFinite && lastDuration > 0
    }

    private var canScheduleHeartbeat: Bool {
        isForegroundActive && heartbeatInterval > 0 && canSendHeartbeatForCurrentState && hasHeartbeatTargets()
    }

    private func ensureHeartbeatTimer() {
        guard canScheduleHeartbeat else {
            cancelHeartbeat()
            return
        }
        guard !lifecycle.isScheduled else { return }
        scheduleNewHeartbeatTimer()
    }

    private func restartHeartbeatTimer() {
        guard canScheduleHeartbeat else {
            cancelHeartbeat()
            return
        }
        scheduleNewHeartbeatTimer()
    }

    private func scheduleNewHeartbeatTimer() {
        lifecycle.setCancel(nil)
        let cancel = scheduleHeartbeat(heartbeatInterval) { [weak self] in
            self?.fireHeartbeat()
        }
        lifecycle.setCancel(cancel)
    }

    private func fireHeartbeat() {
        guard isForegroundActive,
              let item,
              let lastAction,
              lastAction != .stop,
              lastTime.isFinite,
              lastDuration.isFinite,
              lastDuration > 0 else {
            cancelHeartbeat()
            return
        }
        guard hasHeartbeatTargets() else {
            cancelHeartbeat()
            return
        }
        sendHeartbeat(lastAction, item, lastTime, lastDuration)
    }

    private func remember(_ currentTime: TimeInterval, _ duration: TimeInterval) {
        lastTime = currentTime
        lastDuration = duration
    }

    private func hold(_ action: TrackingAddonService.PlayerAction, item: Item) {
        if pendingItem != item {
            // Another video before the first one's duration was known: nothing of
            // it was sent, so it is dropped.
            pending = []
            pendingItem = item
        }
        if action == .stop {
            // Ended before the duration was known.
            pending = []
            pendingItem = nil
            return
        }
        if pending.last != action { pending.append(action) }
    }

    /// Sends what waited if it belongs to `item`; drops it if it belongs to another.
    private func releasePending(for item: Item, currentTime: TimeInterval, duration: TimeInterval) {
        guard !pending.isEmpty else { return }
        guard pendingItem == item else { dropPending(); return }
        flushPending(currentTime: currentTime, duration: duration)
    }

    private func dropPending() {
        pending = []
        pendingItem = nil
    }

    private func flushPending(currentTime: TimeInterval, duration: TimeInterval) {
        guard let item = pendingItem else { pending = []; return }
        let actions = pending
        pending = []
        pendingItem = nil
        for action in actions {
            report(action, item: item, currentTime: currentTime, duration: duration)
        }
    }
}

/// Runs work for each key strictly one after another, in the order it was
/// enqueued, while different keys run independently. Enqueueing is
/// synchronous, so the order is the order of the calls, not of whichever task
/// the system happens to start first.
final class TrackingEventQueue: @unchecked Sendable {
    private struct Entry {
        let id: UInt64
        let task: Task<Void, Never>
    }

    private let lock = NSLock()
    private var nextID: UInt64 = 0
    private var tails: [String: Entry] = [:]

    @discardableResult
    func enqueue(key: String, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        lock.lock()
        defer { lock.unlock() }
        return enqueueLocked(key: key, work)
    }

    /// Enqueues `work` only when `key` has no pending or running work,
    /// preventing overlapping or backlogged periodic heartbeats.
    @discardableResult
    func enqueueIfIdle(key: String, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        guard tails[key] == nil else { return nil }
        return enqueueLocked(key: key, work)
    }

    private func enqueueLocked(key: String, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let previous = tails[key]?.task
        nextID &+= 1
        let id = nextID
        let task = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            await work()
            self?.finish(key: key, id: id)
        }
        tails[key] = Entry(id: id, task: task)
        return task
    }

    private func finish(key: String, id: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if tails[key]?.id == id {
            tails.removeValue(forKey: key)
        }
    }
}
