import Foundation
import Darwin
import AVFoundation

struct PlaybackCacheFileIdentity: Equatable, Sendable {
    let cacheKey: String

    init?(infoHash: String?, fileIndex: Int?) {
        guard let rawHash = infoHash, let fileIndex, fileIndex >= 0 else { return nil }
        let hash = rawHash.lowercased()
        guard (hash.count == 40 || hash.count == 64),
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        self.cacheKey = "torrent:\(hash):\(fileIndex)"
    }

    /// Stable content identity parsed from a stremthru store reference embedded in the stream URL,
    /// e.g. `st:store:rd:OJLZNEPKVV7JY`. The store file id is per-file unique and does not change
    /// when the debrid service mints a fresh download link, so it survives URL churn without the
    /// collision risk of `mediaKey`. The volatile download link in the same URL is ignored.
    init?(storeRef source: String?) {
        guard let source, !source.isEmpty else { return nil }
        let candidates = [source, source.removingPercentEncoding].compactMap { $0 }
        for text in candidates {
            guard let range = text.range(
                of: "st:store:[a-z0-9]+:[A-Za-z0-9]+", options: .regularExpression
            ) else { continue }
            let parts = text[range].split(separator: ":")
            guard parts.count == 4 else { continue }
            self.cacheKey = "store:\(parts[2]):\(parts[3])"
            return
        }
        return nil
    }
}

/// Everything required to open a stream on any playback backend.
struct PlaybackLoadRequest: Equatable {
    private static func hasAnimeURLHints(_ url: URL) -> Bool {
        let decodedPath = url.path(percentEncoded: false)
        let urlText = "\(url.host ?? "") \(decodedPath)"
        let hasAnimeLabel = urlText
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains("anime")
        return hasAnimeLabel || NuvioMeta.isAnimeStream(
            filename: decodedPath,
            streamName: nil,
            streamDescription: nil
        )
    }

    var videoURL: URL
    /// Separate audio URL (YouTube trailers). Forces MPV when non-nil.
    var audioURL: URL?
    var resumePositionSeconds: Double?
    var httpHeaders: [String: String]
    /// Original header origin when videoURL is replaced by the local cache proxy.
    var httpHeaderSourceURL: URL? = nil
    var externalSubtitles: [NuvioSubtitle]
    var preferredAudioLanguages: [String]
    var preferredSubtitleLanguages: [String]
    var preferExternalSubtitles: Bool = false
    var preferredSubtitleFormat: SubtitleFormatPreference = .auto
    /// Settings → Frame Rate Matching / Match Content. `false` when Off.
    var matchContentEnabled: Bool
    var cacheProfile: PlaybackCacheProfile
    var assMode: PlaybackASSMode
    var isAnime: Bool
    var isLiveStream: Bool
    var isSports: Bool
    /// Somebody listens for the opening or the ending (see `MPVSound`; AetherEngine needs no preparing).
    var isListenedTo: Bool
    var autoplay: Bool
    /// Runtime controls that must survive an Aether → MPV handoff.
    var playbackRate: Float
    var aspectMode: PlayerAspectMode
    var subtitleDelaySeconds: Double
    var audioDelaySeconds: Double
    var audioGainDB: Double
    /// Stream card labels used only for diagnostics / hard-exception policy.
    var streamName: String?
    var streamDescription: String?
    var filename: String?
    /// Canonical content identity (SHA-256 over imdbId/season/ep/durationBucket)
    /// allowing preview caches to survive debrid URL changes and token expiration.
    var canonicalMediaKey: String?
    var cacheFileIdentity: PlaybackCacheFileIdentity?
    /// Direct storyboard/trickplay manifest URL (WebVTT) when supplied by the stream add-on.
    var trickplayURL: URL?
    /// Remote artwork URL (episode thumbnail or movie poster/backdrop) for system Now Playing publication.
    var artworkURL: URL?
    /// Content title/subtitle for system Now Playing (Remote app, Control Center).
    /// Falls back to the stream card labels when nil.
    var nowPlayingTitle: String?
    var nowPlayingSubtitle: String?
    /// Startup benchmark owner captured by the player request. Kept on the
    /// request so cache preparation and delayed backend dispatch cannot adopt a
    /// newer playback request's global benchmark token.
    var startupBenchmarkToken: UUID?
    /// Force sequential origin without byte range seeking (used to recover from origins that fabricate ranges).
    var forceSequentialOrigin: Bool = false

    init(
        videoURL: URL,
        audioURL: URL? = nil,
        resumePositionSeconds: Double? = nil,
        httpHeaders: [String: String] = [:],
        externalSubtitles: [NuvioSubtitle] = [],
        preferredAudioLanguages: [String] = [],
        preferredSubtitleLanguages: [String] = [],
        preferExternalSubtitles: Bool = false,
        preferredSubtitleFormat: SubtitleFormatPreference = .auto,
        matchContentEnabled: Bool = true,
        cacheProfile: PlaybackCacheProfile = .auto,
        assMode: PlaybackASSMode = .off,
        isAnime: Bool = false,
        isLiveStream: Bool = false,
        isSports: Bool = false,
        isListenedTo: Bool = false,
        autoplay: Bool = true,
        playbackRate: Float = 1,
        aspectMode: PlayerAspectMode = .fit,
        subtitleDelaySeconds: Double = 0,
        audioDelaySeconds: Double = 0,
        audioGainDB: Double = 0,
        streamName: String? = nil,
        streamDescription: String? = nil,
        filename: String? = nil,
        canonicalMediaKey: String? = nil,
        cacheFileIdentity: PlaybackCacheFileIdentity? = nil,
        trickplayURL: URL? = nil,
        artworkURL: URL? = nil,
        nowPlayingTitle: String? = nil,
        nowPlayingSubtitle: String? = nil,
        startupBenchmarkToken: UUID? = nil,
        forceSequentialOrigin: Bool = false
    ) {
        self.videoURL = videoURL
        self.audioURL = audioURL
        self.resumePositionSeconds = resumePositionSeconds
        self.httpHeaders = httpHeaders
        self.externalSubtitles = externalSubtitles
        self.preferredAudioLanguages = preferredAudioLanguages
        self.preferredSubtitleLanguages = preferredSubtitleLanguages
        self.preferExternalSubtitles = preferExternalSubtitles
        self.preferredSubtitleFormat = preferredSubtitleFormat
        self.matchContentEnabled = matchContentEnabled
        self.cacheProfile = cacheProfile
        self.assMode = assMode
        self.isAnime = isAnime
            || NuvioMeta.isAnimeStream(filename: filename, streamName: streamName, streamDescription: streamDescription)
            || Self.hasAnimeURLHints(videoURL)
        self.isLiveStream = isLiveStream
        self.isSports = isSports
        self.isListenedTo = isListenedTo
        self.autoplay = autoplay
        self.playbackRate = playbackRate
        self.aspectMode = aspectMode
        self.subtitleDelaySeconds = subtitleDelaySeconds
        self.audioDelaySeconds = audioDelaySeconds
        self.audioGainDB = audioGainDB
        self.streamName = streamName
        self.streamDescription = streamDescription
        self.filename = filename
        self.canonicalMediaKey = canonicalMediaKey
        self.cacheFileIdentity = cacheFileIdentity
        self.trickplayURL = trickplayURL
        self.artworkURL = artworkURL
        self.nowPlayingTitle = nowPlayingTitle
        self.nowPlayingSubtitle = nowPlayingSubtitle
        self.startupBenchmarkToken = startupBenchmarkToken
        self.forceSequentialOrigin = forceSequentialOrigin
    }
}

enum PlaybackCacheProfile: String, Equatable {
    case auto
    case conservative
    case medium
    case large
    case max
    case ultra

    /// Maps Settings → Network Cache raw value.
    static func fromSettings(_ raw: String?) -> PlaybackCacheProfile {
        switch raw {
        case "Small", "Conservative": return .conservative
        case "Medium": return .medium
        case "Large": return .large
        case "Max": return .max
        case "Ultra", "Extreme": return .ultra
        default: return .auto
        }
    }

    /// Aether `LoadOptions.forwardBufferSegments` (~4 s each) when streaming directly without local cache.
    var directForwardBufferSegments: Int {
        switch self {
        case .conservative: return 4
        case .medium: return 10
        case .large: return 18
        case .max: return 25
        case .ultra: return 25
        case .auto:
            return Self.resolveAutoSegments(
                physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
                availableMemoryBytes: os_proc_available_memory()
            )
        }
    }

    /// Aether's requested forward window, expressed in its default ~4 s segment units.
    var aetherForwardBufferSegments: Int {
        directForwardBufferSegments
    }

    /// The Hybrid Disk Cache's requested forward window, expressed in 4 s reference segments.
    /// This count sizes the disk budget; the actual Aether count is resolved against the VOD cut duration below.
    func aetherForwardBufferSegments(isBackedByHybridDiskCache: Bool) -> Int {
        if isBackedByHybridDiskCache {
            return min(10, directForwardBufferSegments)
        }
        return directForwardBufferSegments
    }

    /// Converts a 4 s reference window to the explicit Aether count needed for finer VOD cuts.
    /// Aether auto-scales its default 10-segment window when the count is nil, so let it size
    /// that window from the actual plan. Any other count is kept as given, so it is scaled here to
    /// cover the same seconds.
    static func resolvedAetherForwardBufferSegments(
        referenceSegments: Int,
        vodSegmentDuration: Double?
    ) -> Int? {
        guard let vodSegmentDuration,
              vodSegmentDuration.isFinite else {
            return referenceSegments
        }

        let boundedSegmentDuration = min(Swift.max(vodSegmentDuration, 1.0), 4.0)
        guard boundedSegmentDuration < 4.0 else { return referenceSegments }
        if referenceSegments == 10 {
            return nil
        }

        let referenceWindowSeconds = Double(referenceSegments) * 4.0
        return Int(ceil(referenceWindowSeconds / boundedSegmentDuration))
    }

    /// Target buffer lead (in seconds) for the Hybrid Disk Cache upstream fetch scheduler.
    var hybridCacheTargetLeadSeconds: Double {
        switch self {
        case .conservative: return 45.0
        case .medium: return 90.0
        case .large: return 150.0
        case .max: return 240.0
        case .ultra: return 600.0
        case .auto:
            return Self.resolveAutoLeadSeconds(
                physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
                availableMemoryBytes: os_proc_available_memory()
            )
        }
    }

    /// Dynamically scales Aether forward buffer segments based on live available memory headroom and device physical memory.
    /// Safely bounded to ensure 4K VideoToolbox decoding headroom is preserved without triggering tvOS jetsam kills.
    static func resolveAutoSegments(physicalMemoryBytes: UInt64, availableMemoryBytes: size_t) -> Int {
        let gibPhysical = Double(physicalMemoryBytes) / 1_073_741_824.0
        let mbAvailable = Double(availableMemoryBytes) / (1024.0 * 1024.0)

        if gibPhysical > 3.5 && mbAvailable >= 350 {
            return 25 // Ultra: ~100s readahead (Gen 3)
        } else if gibPhysical > 2.5 && mbAvailable >= 250 {
            return 25 // Max: ~100s readahead (Gen 1/2)
        } else if mbAvailable >= 150 {
            return 10 // Medium: ~40s readahead
        } else {
            return 4  // Conservative: ~16s readahead
        }
    }

    /// Dynamically scales Hybrid Disk Cache forward buffer lead based on device physical memory and available RAM.
    static func resolveAutoLeadSeconds(physicalMemoryBytes: UInt64, availableMemoryBytes: size_t) -> Double {
        let gibPhysical = Double(physicalMemoryBytes) / 1_073_741_824.0
        let mbAvailable = Double(availableMemoryBytes) / (1024.0 * 1024.0)

        if gibPhysical > 3.5 && mbAvailable >= 350 {
            return 600.0 // Ultra: 10 minutes ahead (Gen 3)
        } else if gibPhysical > 2.5 && mbAvailable >= 250 {
            return 240.0 // Max: 4 minutes ahead (Gen 1/2)
        } else if mbAvailable >= 150 {
            return 120.0 // 2 minutes ahead
        } else {
            return 60.0  // 1 minute ahead
        }
    }
}

struct AdaptiveVODBufferPolicy {
    private static let mib = 1024 * 1024

    var target: Double = 12
    var cooldownUntil: TimeInterval = 0

    mutating func sample(availableBytes: Int, now: TimeInterval, memoryWarning: Bool = false) -> Double {
        if memoryWarning {
            cooldownUntil = now + 60
            target = 12
        } else if now < cooldownUntil {
            target = 12
        } else if availableBytes >= 512 * Self.mib || (target == 20 && availableBytes >= 448 * Self.mib) {
            target = 20
        } else if availableBytes >= 256 * Self.mib || (target >= 16 && availableBytes >= 192 * Self.mib) {
            target = 16
        } else {
            target = 12
        }
        return target
    }

    static func isEnabled(isLocalPlaybackCache: Bool, isLive: Bool, isRemoteHLS: Bool) -> Bool {
        isLocalPlaybackCache && !isLive && !isRemoteHLS
    }
}

enum PlaybackASSMode: String, Equatable {
    case off
    case strip
    case force
    case scale

    static func fromSettings(_ raw: String?) -> PlaybackASSMode {
        switch (raw ?? "Off").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "strip": return .strip
        case "force": return .force
        case "scale": return .scale
        case "off", "no", "disabled", "native", "authored", "none": return .off
        default: return .off
        }
    }
}

/// Coordinates seamless trailer playback handoffs across Home cards,
/// Details backdrop video, and the full-screen player.
@MainActor
final class TrailerPlaybackHandoff {
    static let shared = TrailerPlaybackHandoff()

    struct Session {
        let metaId: String
        let time: Double
        let playbackSource: TrailerPlaybackSource?
        let timestamp: Date
    }

    private var currentSession: Session?

    private init() {}

    func recordHandoff(
        metaId: String,
        time: Double,
        playbackSource: TrailerPlaybackSource? = nil
    ) {
        guard time >= 0, !time.isNaN, !time.isInfinite else { return }
        currentSession = Session(
            metaId: metaId,
            time: time,
            playbackSource: playbackSource ?? (currentSession?.metaId == metaId ? currentSession?.playbackSource : nil),
            timestamp: Date()
        )
    }

    func takeHandoff(for metaId: String, maxAge: TimeInterval = 15.0) -> Session? {
        guard let session = currentSession, session.metaId == metaId else {
            return nil
        }
        if Date().timeIntervalSince(session.timestamp) > maxAge {
            currentSession = nil
            return nil
        }
        let taken = session
        currentSession = nil
        return taken
    }

    func peekHandoff(for metaId: String, maxAge: TimeInterval = 15.0) -> Session? {
        guard let session = currentSession, session.metaId == metaId else {
            return nil
        }
        if Date().timeIntervalSince(session.timestamp) > maxAge {
            currentSession = nil
            return nil
        }
        return session
    }

    func clear() {
        currentSession = nil
    }
}
