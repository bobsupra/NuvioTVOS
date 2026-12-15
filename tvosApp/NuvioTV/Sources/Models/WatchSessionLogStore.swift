import Foundation

enum WatchSessionKind: String, Codable, Hashable, Sendable {
    case movie
    case series
    case liveTV
}

/// Append-only playback session record capturing watch duration, exact timestamps,
/// rewatches, and Live TV channel/EPG history for Year Recap analytics.
struct WatchSessionEvent: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let kind: WatchSessionKind
    let contentId: String
    let title: String
    let episodeTitle: String?
    let season: Int?
    let episode: Int?
    let genres: [String]
    let posterUrl: String?
    let backgroundUrl: String?
    let year: Int?
    let startedAt: Date
    let endedAt: Date
    let watchedSeconds: Double
    let durationSeconds: Double

    init(
        id: UUID = UUID(),
        kind: WatchSessionKind,
        contentId: String,
        title: String,
        episodeTitle: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        genres: [String] = [],
        posterUrl: String? = nil,
        backgroundUrl: String? = nil,
        year: Int? = nil,
        startedAt: Date,
        endedAt: Date,
        watchedSeconds: Double,
        durationSeconds: Double = 0
    ) {
        self.id = id
        self.kind = kind
        self.contentId = contentId
        self.title = title
        self.episodeTitle = episodeTitle
        self.season = season
        self.episode = episode
        self.genres = genres
        self.posterUrl = posterUrl
        self.backgroundUrl = backgroundUrl
        self.year = year
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.watchedSeconds = watchedSeconds
        self.durationSeconds = durationSeconds
    }
}

/// Durable, per-profile append-only store of completed playback sessions
/// across movies, series episodes, and Live TV channels.
enum WatchSessionLogStore {
    static let changedNotification = Notification.Name("nuvio.tv.watchSessionLog.changed")
    static let minimumTrackableSeconds: Double = 10.0

    private static let baseKey = "nuvio.tv.watchSessionLog.v1"
    private static let storageDirectoryName = "WatchSessionLog"
    private static let maxEvents = 5000

    private(set) static var activeProfileId: String?
    private static var cachedEvents: [WatchSessionEvent]?
    private static var cachedKey: String?
    private static let cacheLock = NSRecursiveLock()

    static func setActiveProfile(_ profileId: String?) {
        cacheLock.lock()
        activeProfileId = profileId
        cachedEvents = nil
        cachedKey = nil
        cacheLock.unlock()
        postChangedNotification()
    }

    static func removeProfile(_ profileId: String) {
        guard !profileId.isEmpty else { return }
        let key = storageKey(for: profileId)
        cacheLock.lock()
        if cachedKey == key {
            cachedEvents = nil
            cachedKey = nil
        }
        cacheLock.unlock()
        LargePayloadStore.remove(key: key, directory: storageDirectoryName)
    }

    static func load(profileId: String? = nil) -> [WatchSessionEvent] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let key = storageKey(for: profileId)
        if cachedKey == key, let cachedEvents {
            return cachedEvents
        }
        guard let data = LargePayloadStore.read(key: key, directory: storageDirectoryName),
              let decoded = try? JSONDecoder().decode([WatchSessionEvent].self, from: data) else {
            cachedEvents = []
            cachedKey = key
            return []
        }
        let sorted = decoded.sorted { $0.endedAt > $1.endedAt }
        cachedEvents = sorted
        cachedKey = key
        return sorted
    }

    /// Appends a playback session if its watched duration meets the trackable minimum.
    @discardableResult
    static func record(_ event: WatchSessionEvent, profileId: String? = nil) -> Bool {
        guard event.watchedSeconds.isFinite,
              event.watchedSeconds >= minimumTrackableSeconds,
              !event.contentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        cacheLock.lock()
        defer { cacheLock.unlock() }
        var events = load(profileId: profileId)
        events.insert(event, at: 0)
        if events.count > maxEvents {
            events = Array(events.prefix(maxEvents))
        }
        return persistLocked(events, profileId: profileId)
    }

    static func clear(profileId: String? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let key = storageKey(for: profileId)
        if cachedKey == key {
            cachedEvents = []
        }
        LargePayloadStore.remove(key: key, directory: storageDirectoryName)
        postChangedNotification()
    }

    private static func storageKey(for profileId: String?) -> String {
        guard let id = profileId ?? activeProfileId, !id.isEmpty else { return baseKey }
        return "\(baseKey).\(id)"
    }

    private static func persistLocked(_ events: [WatchSessionEvent], profileId: String?) -> Bool {
        guard let data = try? JSONEncoder().encode(events) else { return false }
        let key = storageKey(for: profileId)
        guard LargePayloadStore.write(data, key: key, directory: storageDirectoryName) else {
            return false
        }
        cachedEvents = events
        cachedKey = key
        postChangedNotification()
        return true
    }

    private static func postChangedNotification() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: changedNotification, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changedNotification, object: nil)
            }
        }
    }
}

/// Tracks active playing time for a single playback session (VOD or Live TV)
/// so paused/buffering idle time is excluded and channel zaps or episode
/// advances flush cleanly to `WatchSessionLogStore`.
final class ActiveWatchSessionRecorder {
    struct Descriptor: Equatable {
        let kind: WatchSessionKind
        let contentId: String
        let title: String
        let episodeTitle: String?
        let season: Int?
        let episode: Int?
        let genres: [String]
        let posterUrl: String?
        let backgroundUrl: String?
        let year: Int?
        let durationSeconds: Double
        let profileId: String?
    }

    private var activeDescriptor: Descriptor?
    private var sessionStartedAt: Date?
    private var activeSegmentStartedAt: Date?
    private var accumulatedPlayingSeconds: Double = 0
    private var maxObservedPlaybackPosition: Double = 0
    private var lastObservedPlaybackPosition: Double?
    private var observedDurationSeconds: Double = 0
    private var currentLiveProgrammeTitle: String?

    var hasActiveSession: Bool { activeDescriptor != nil }

    func beginSession(_ descriptor: Descriptor, isPlaying: Bool, now: Date = Date()) {
        if activeDescriptor == descriptor {
            setPlaying(isPlaying, now: now)
            return
        }
        flush(now: now)
        activeDescriptor = descriptor
        sessionStartedAt = now
        accumulatedPlayingSeconds = 0
        maxObservedPlaybackPosition = 0
        lastObservedPlaybackPosition = nil
        observedDurationSeconds = descriptor.durationSeconds
        currentLiveProgrammeTitle = descriptor.episodeTitle
        activeSegmentStartedAt = isPlaying ? now : nil
    }

    func setPlaying(_ isPlaying: Bool, now: Date = Date()) {
        guard activeDescriptor != nil else { return }
        if isPlaying {
            if activeSegmentStartedAt == nil {
                activeSegmentStartedAt = now
            }
        } else if let segmentStart = activeSegmentStartedAt {
            accumulatedPlayingSeconds += max(0, now.timeIntervalSince(segmentStart))
            activeSegmentStartedAt = nil
        }
    }

    /// Updates observed playback progress and detects Live TV EPG programme changes.
    func updateProgress(
        playbackPosition: Double,
        durationSeconds: Double? = nil,
        isPlaying: Bool,
        liveProgrammeTitle: String? = nil,
        now: Date = Date()
    ) {
        guard let descriptor = activeDescriptor else { return }
        if let durationSeconds, durationSeconds.isFinite, durationSeconds > observedDurationSeconds {
            observedDurationSeconds = durationSeconds
        }
        if playbackPosition.isFinite && playbackPosition > maxObservedPlaybackPosition {
            maxObservedPlaybackPosition = playbackPosition
        }
        if isPlaying,
           let previous = lastObservedPlaybackPosition,
           playbackPosition.isFinite,
           previous.isFinite,
           playbackPosition > previous,
           playbackPosition - previous < 30 {
            // Keep wall-clock timer authoritative; position validates forward motion.
        }
        if playbackPosition.isFinite {
            lastObservedPlaybackPosition = playbackPosition
        }
        setPlaying(isPlaying, now: now)

        if descriptor.kind == .liveTV,
           let nextProg = normalizedNonEmpty(liveProgrammeTitle),
           nextProg != currentLiveProgrammeTitle {
            // If a prior EPG programme was already watched for a trackable interval,
            // flush that programme's slice before starting the next show on the channel.
            let elapsedSoFar = currentAccumulatedSeconds(now: now)
            if currentLiveProgrammeTitle != nil && elapsedSoFar >= WatchSessionLogStore.minimumTrackableSeconds {
                flush(now: now)
                let continuedDescriptor = Descriptor(
                    kind: descriptor.kind,
                    contentId: descriptor.contentId,
                    title: descriptor.title,
                    episodeTitle: nextProg,
                    season: descriptor.season,
                    episode: descriptor.episode,
                    genres: descriptor.genres,
                    posterUrl: descriptor.posterUrl,
                    backgroundUrl: descriptor.backgroundUrl,
                    year: descriptor.year,
                    durationSeconds: descriptor.durationSeconds,
                    profileId: descriptor.profileId
                )
                activeDescriptor = continuedDescriptor
                sessionStartedAt = now
                accumulatedPlayingSeconds = 0
                currentLiveProgrammeTitle = nextProg
                activeSegmentStartedAt = isPlaying ? now : nil
            } else {
                currentLiveProgrammeTitle = nextProg
            }
        }
    }

    @discardableResult
    func flush(now: Date = Date()) -> WatchSessionEvent? {
        guard let descriptor = activeDescriptor else { return nil }
        setPlaying(false, now: now)

        let effectiveDuration = observedDurationSeconds > 0 ? observedDurationSeconds : descriptor.durationSeconds
        let watched = min(
            max(accumulatedPlayingSeconds, 0),
            effectiveDuration > 0 && descriptor.kind != .liveTV
                ? max(effectiveDuration * 1.25, accumulatedPlayingSeconds)
                : accumulatedPlayingSeconds
        )
        let startedAt = sessionStartedAt ?? now
        let resolvedEpisodeTitle = descriptor.kind == .liveTV
            ? (currentLiveProgrammeTitle ?? descriptor.episodeTitle)
            : descriptor.episodeTitle

        activeDescriptor = nil
        sessionStartedAt = nil
        activeSegmentStartedAt = nil
        accumulatedPlayingSeconds = 0
        maxObservedPlaybackPosition = 0
        lastObservedPlaybackPosition = nil
        observedDurationSeconds = 0
        currentLiveProgrammeTitle = nil

        guard watched >= WatchSessionLogStore.minimumTrackableSeconds else { return nil }

        let event = WatchSessionEvent(
            kind: descriptor.kind,
            contentId: descriptor.contentId,
            title: descriptor.title,
            episodeTitle: resolvedEpisodeTitle,
            season: descriptor.season,
            episode: descriptor.episode,
            genres: descriptor.genres,
            posterUrl: descriptor.posterUrl,
            backgroundUrl: descriptor.backgroundUrl,
            year: descriptor.year,
            startedAt: startedAt,
            endedAt: max(now, startedAt),
            watchedSeconds: watched,
            durationSeconds: effectiveDuration
        )
        WatchSessionLogStore.record(event, profileId: descriptor.profileId)
        return event
    }

    private func currentAccumulatedSeconds(now: Date) -> Double {
        let openSegment = activeSegmentStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return accumulatedPlayingSeconds + openSegment
    }

    private func normalizedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
