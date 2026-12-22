import Foundation
import AVFoundation
import OSLog
import AetherEngine

/// Local-only A/B overrides for AetherEngine's dynamic `AETHER_BITSTREAM_*` switches so remote IPA
/// testers can isolate receiver/soundbar behavior without Xcode environment variables.
/// Every mapped flag is re-read by `RemoteIOBurstOutput` on playback start.
enum BitstreamDiagnosticOverrides {
    private static let keyPrefix = "nuvio.tv.diagnostics.bitstream."
    static let mediaClockDisabledKey = keyPrefix + "mediaClockDisabled"
    static let keepMovieModeKey = keyPrefix + "keepMovieMode"
    static let rendererCopyModeKey = keyPrefix + "rendererCopyMode"
    static let useLegacyRendererKey = keyPrefix + "useLegacyRenderer"
    static let idlePauseBurstsKey = keyPrefix + "idlePauseBursts"

    static let envNoMediaClock = "AETHER_BITSTREAM_REMOTEIO_NO_MEDIA_CLOCK"
    static let envKeepMode = "AETHER_BITSTREAM_REMOTEIO_KEEP_MODE"
    static let envRendererCopy = "AETHER_BITSTREAM_REMOTEIO_RENDERER_COPY"
    static let envSilentRenderer = "AETHER_BITSTREAM_REMOTEIO_SILENT_RENDERER"
    static let envLegacyRenderer = "AETHER_BITSTREAM_RENDERER"
    static let envIdle = "AETHER_BITSTREAM_IDLE"

    static let allEnvKeys = [
        envNoMediaClock,
        envKeepMode,
        envRendererCopy,
        envSilentRenderer,
        envLegacyRenderer,
        envIdle
    ]

    enum RendererCopyMode: String, CaseIterable, Sendable {
        case none
        case mutedCopy
        case silentZeros

        var label: String {
            switch self {
            case .none: return "None (Default)"
            case .mutedCopy: return "Muted Copy"
            case .silentZeros: return "Silent Zeros"
            }
        }
    }

    private static let applyLock = NSLock()
    nonisolated(unsafe) private static var didApply = false

    static func mediaClockDisabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: mediaClockDisabledKey)
    }

    static func keepMovieMode(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: keepMovieModeKey)
    }

    static func rendererCopyMode(defaults: UserDefaults = .standard) -> RendererCopyMode {
        RendererCopyMode(rawValue: defaults.string(forKey: rendererCopyModeKey) ?? "") ?? .none
    }

    static func useLegacyRenderer(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: useLegacyRendererKey)
    }

    static func idlePauseBursts(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: idlePauseBurstsKey)
    }

    static func setMediaClockDisabled(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: mediaClockDisabledKey)
        applyStored(defaults: defaults)
    }

    static func setKeepMovieMode(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: keepMovieModeKey)
        applyStored(defaults: defaults)
    }

    static func setRendererCopyMode(_ mode: RendererCopyMode, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: rendererCopyModeKey)
        applyStored(defaults: defaults)
    }

    static func setUseLegacyRenderer(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: useLegacyRendererKey)
        applyStored(defaults: defaults)
    }

    static func setIdlePauseBursts(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: idlePauseBurstsKey)
        applyStored(defaults: defaults)
    }

    static func resetAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: mediaClockDisabledKey)
        defaults.removeObject(forKey: keepMovieModeKey)
        defaults.removeObject(forKey: rendererCopyModeKey)
        defaults.removeObject(forKey: useLegacyRendererKey)
        defaults.removeObject(forKey: idlePauseBurstsKey)
        applyStored(defaults: defaults)
    }

    static func applyStoredIfNeeded(defaults: UserDefaults = .standard) {
        applyLock.lock()
        let shouldApply = !didApply
        didApply = true
        applyLock.unlock()
        guard shouldApply else { return }
        applyStored(defaults: defaults)
    }

    static func applyStored(defaults: UserDefaults = .standard) {
        applyLock.lock()
        defer { applyLock.unlock() }
        didApply = true
        setFlag(envNoMediaClock, value: mediaClockDisabled(defaults: defaults) ? "1" : nil)
        setFlag(envKeepMode, value: keepMovieMode(defaults: defaults) ? "1" : nil)
        switch rendererCopyMode(defaults: defaults) {
        case .none:
            setFlag(envRendererCopy, value: nil)
            setFlag(envSilentRenderer, value: nil)
        case .mutedCopy:
            setFlag(envRendererCopy, value: "1")
            setFlag(envSilentRenderer, value: nil)
        case .silentZeros:
            setFlag(envRendererCopy, value: "1")
            setFlag(envSilentRenderer, value: "1")
        }
        setFlag(envLegacyRenderer, value: useLegacyRenderer(defaults: defaults) ? "1" : nil)
        setFlag(envIdle, value: idlePauseBursts(defaults: defaults) ? "pause" : nil)
    }

    static func hasActiveOverride(defaults: UserDefaults = .standard) -> Bool {
        mediaClockDisabled(defaults: defaults)
            || keepMovieMode(defaults: defaults)
            || rendererCopyMode(defaults: defaults) != .none
            || useLegacyRenderer(defaults: defaults)
            || idlePauseBursts(defaults: defaults)
    }

    static func activeEnvOverrides() -> [String: String] {
        let env = ProcessInfo.processInfo.environment
        var result: [String: String] = [:]
        for (key, value) in env where key.hasPrefix("AETHER_BITSTREAM_") {
            result[key] = value
        }
        return result
    }

    private static func setFlag(_ key: String, value: String?) {
        if let value {
            setenv(key, value, 1)
        } else {
            unsetenv(key)
        }
    }
}

enum PlaybackDiagnosticSystemLogLevel: Sendable {
    case notice
    case warning
    case error
    case fault
}

struct PlaybackDiagnosticLogEntry: Identifiable, Equatable, Sendable {
    let id: UInt64
    let timestamp: Date
    let source: String
    let message: String
}

/// Recent playback diagnostics kept in memory; selected entries are also retained by unified logging.
final class PlaybackDiagnosticLogStore: @unchecked Sendable {
    static let shared = PlaybackDiagnosticLogStore()
    private static let systemLogger = Logger(subsystem: "com.pyksel.nuviotvos", category: "playback-diagnostics")

    private let lock = NSLock()
    private let maxEntries: Int
    private let maxStoredBytes: Int
    private let maxMessageBytes: Int
    private let maxBitstreamEntries: Int
    private let maxBitstreamBytes: Int
    private var entries: [PlaybackDiagnosticLogEntry] = []
    private var bitstreamEntries: [PlaybackDiagnosticLogEntry] = []
    private var storedBytes = 0
    private var bitstreamStoredBytes = 0
    private var nextID: UInt64 = 1

    private static let aetherHandlerInstallation: Void = {
        EngineLog.handler = { line in
            PlaybackDiagnosticLogStore.shared.append(source: "AetherEngine", message: line)
        }
    }()
    private static let sensitiveHeaderExpression = try! NSRegularExpression(
        pattern: #"(?i)[\"']?\b(authorization|proxy-authorization|cookie|set-cookie|x-api-key|x-auth-token|x-access-token|referer|referrer|user-agent|http[-_ ]?header[-_ ]?fields?)\b[\"']?\s*[:=]\s*[^\r\n]*"#
    )
    private static let sensitiveParameterExpression = try! NSRegularExpression(
        pattern: #"(?i)\b(username|user|password|pass|passwd|token|play_token|access_token|auth|api[_-]?key|sig|signature|secret|mac)\b\s*[:=]\s*[^\s&;,\"'\)\]\}]+"#
    )
    private static let xtreamPathExpression = try! NSRegularExpression(
        pattern: #"(?i)/(live|movie|series)/[^/\s\"']+/[^/\s\"']+/([0-9]+\.(?:ts|m3u8|mp4|mkv))"#
    )
    private static let macAddressExpression = try! NSRegularExpression(
        pattern: #"(?i)\b(?:[0-9a-f]{2}:){5}[0-9a-f]{2}\b"#
    )
    private static let urlExpression = try! NSRegularExpression(
        pattern: #"(?i)\b[a-z][a-z0-9+.-]*://[^\s\"']+"#
    )

    init(
        maxEntries: Int = 500,
        maxStoredBytes: Int = 256 * 1024,
        maxMessageBytes: Int = 4 * 1024,
        maxBitstreamEntries: Int = 80,
        maxBitstreamBytes: Int = 64 * 1024
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxStoredBytes = max(1, maxStoredBytes)
        self.maxMessageBytes = max(1, min(maxMessageBytes, maxStoredBytes))
        self.maxBitstreamEntries = max(1, maxBitstreamEntries)
        self.maxBitstreamBytes = max(1, maxBitstreamBytes)
    }

    /// Installs the engine's single host handler once, before its first load.
    static func installAetherEngineHandlerIfNeeded() {
        _ = aetherHandlerInstallation
    }

    func append(
        source: String,
        message: String,
        timestamp: Date = Date(),
        systemLogLevel: PlaybackDiagnosticSystemLogLevel? = nil
    ) {
        let safeSource = Self.truncate(source, toUTF8Bytes: 64)
        let safeMessage = Self.truncate(Self.sanitize(message), toUTF8Bytes: maxMessageBytes)
        let byteCount = safeSource.utf8.count + safeMessage.utf8.count
        guard byteCount <= maxStoredBytes else { return }

        lock.lock()

        while !entries.isEmpty,
              entries.count >= maxEntries || storedBytes + byteCount > maxStoredBytes {
            let removed = entries.removeFirst()
            storedBytes -= removed.source.utf8.count + removed.message.utf8.count
        }

        let entry = PlaybackDiagnosticLogEntry(
            id: nextID,
            timestamp: timestamp,
            source: safeSource,
            message: safeMessage
        )
        entries.append(entry)
        nextID &+= 1
        storedBytes += byteCount

        if Self.isBitstreamDiagnosticLine(safeMessage), byteCount <= maxBitstreamBytes {
            while !bitstreamEntries.isEmpty,
                  bitstreamEntries.count >= maxBitstreamEntries || bitstreamStoredBytes + byteCount > maxBitstreamBytes {
                let removed = bitstreamEntries.removeFirst()
                bitstreamStoredBytes -= removed.source.utf8.count + removed.message.utf8.count
            }
            bitstreamEntries.append(entry)
            bitstreamStoredBytes += byteCount
        }
        lock.unlock()

        if self === Self.shared,
           let httpError = PlaybackDiagnosticHTTPError.extract(
               from: safeMessage,
               source: safeSource,
               timestamp: timestamp
           ) {
            PlaybackDiagnosticsSnapshotStore.shared.recordHTTPError(httpError)
        }

        guard let systemLogLevel else { return }
        let consoleSafeMessage = Self.truncate(Self.sanitizeURLs(safeMessage), toUTF8Bytes: maxMessageBytes)
        switch systemLogLevel {
        case .notice:
            Self.systemLogger.notice("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        case .warning:
            Self.systemLogger.warning("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        case .error:
            Self.systemLogger.error("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        case .fault:
            Self.systemLogger.fault("[\(safeSource, privacy: .public)] \(consoleSafeMessage, privacy: .public)")
        }
    }

    func snapshot() -> [PlaybackDiagnosticLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func bitstreamSnapshot() -> [PlaybackDiagnosticLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return bitstreamEntries
    }

    func clear() {
        lock.lock()
        entries.removeAll(keepingCapacity: true)
        bitstreamEntries.removeAll(keepingCapacity: true)
        storedBytes = 0
        bitstreamStoredBytes = 0
        lock.unlock()
    }

    static func isBitstreamDiagnosticLine(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("[passthrough]")
            || lower.contains("[remoteioburst]")
            || lower.contains("audioroute")
            || lower.contains("ae#1302")
            || lower.contains("iec 61937")
            || lower.contains("media clock")
            || lower.contains("session mode")
            || lower.contains("enhance dialogue")
            || lower.contains("bitstream")
            || lower.contains("output not ready")
            || lower.contains("output ready")
            || lower.contains("8-channel check")
    }

    static func sanitize(_ message: String) -> String {
        let redacted = EngineLog.redacted(message)
        let headerRange = NSRange(location: 0, length: (redacted as NSString).length)
        let headersSanitized = sensitiveHeaderExpression.stringByReplacingMatches(
            in: redacted,
            range: headerRange,
            withTemplate: "$1: [redacted]"
        )

        let mutable = NSMutableString(string: headersSanitized)
        let urlRange = NSRange(location: 0, length: mutable.length)
        for match in urlExpression.matches(in: headersSanitized, range: urlRange).reversed() {
            guard let swiftRange = Range(match.range, in: headersSanitized) else { continue }
            var token = String(headersSanitized[swiftRange])
            var punctuation = ""
            while let last = token.last, ".,;:!?)]}".contains(last) {
                punctuation.insert(last, at: punctuation.startIndex)
                token.removeLast()
            }
            let replacement = safeURLLabel(token) + punctuation
            mutable.replaceCharacters(in: match.range, with: replacement)
        }

        let afterURLs = mutable as String
        let pathRange = NSRange(location: 0, length: (afterURLs as NSString).length)
        let pathsSanitized = xtreamPathExpression.stringByReplacingMatches(
            in: afterURLs,
            range: pathRange,
            withTemplate: "/$1/[redacted]/[redacted]/$2"
        )
        let paramRange = NSRange(location: 0, length: (pathsSanitized as NSString).length)
        let paramsSanitized = sensitiveParameterExpression.stringByReplacingMatches(
            in: pathsSanitized,
            range: paramRange,
            withTemplate: "$1=[redacted]"
        )
        let macRange = NSRange(location: 0, length: (paramsSanitized as NSString).length)
        return macAddressExpression.stringByReplacingMatches(
            in: paramsSanitized,
            range: macRange,
            withTemplate: "[redacted-mac]"
        )
    }

    private static func sanitizeURLs(_ message: String) -> String {
        let range = NSRange(location: 0, length: (message as NSString).length)
        return urlExpression.stringByReplacingMatches(
            in: message,
            range: range,
            withTemplate: "[URL redacted]"
        )
    }

    private static func safeURLLabel(_ token: String) -> String {
        guard let components = URLComponents(string: token),
              let scheme = components.scheme,
              let host = components.host,
              !host.isEmpty else {
            return "[URL redacted]"
        }
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)/…"
    }

    private static func truncate(_ value: String, toUTF8Bytes limit: Int) -> String {
        guard value.utf8.count > limit else { return value }
        var bytes = Array(value.utf8.prefix(limit))
        while !bytes.isEmpty {
            if let completeString = String(bytes: bytes, encoding: .utf8) {
                return completeString
            }
            bytes.removeLast()
        }
        return ""
    }
}

/// Sanitized HTTP or player-transport error entry extracted for exportable diagnostics.
struct PlaybackDiagnosticHTTPError: Codable, Sendable, Equatable {
    let timestamp: Date
    let statusCode: Int?
    let domain: String?
    let code: Int?
    let source: String
    let summary: String

    private static let statusPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?i)\b(?:http(?:\s+status)?|status(?:code)?|answered|playlistUnreachable\(status:\s*|httpStatus\()\s*[:=]?\s*([45][0-9]{2})\b"#),
        try! NSRegularExpression(pattern: #"(?i)\b([45][0-9]{2})\s+(?:bandwidth limit|too many requests|service unavailable|forbidden|not found|unauthorized|gone|bad gateway|gateway timeout)\b"#)
    ]
    private static let errorLogPattern = try! NSRegularExpression(
        pattern: #"(?i)errorLog(?:\[\d+\])?\s+code=(-?\d+)\s+domain=([^\s]+)"#
    )

    /// Every pattern above needs either a 4xx/5xx number
    /// (`[45][0-9]{2}`) or the word "errorLog", so a line with neither can't match. Most log lines
    /// (the `AetherState` line every 5 s) have neither and skip the three regex passes. One pass
    /// over the UTF-8 bytes plus one case-insensitive search; a superset of what the regexes match.
    static func mayContainHTTPError(_ message: String) -> Bool {
        var twoBack: UInt8 = 0
        var oneBack: UInt8 = 0
        for byte in message.utf8 {
            if (twoBack == 0x34 || twoBack == 0x35),
               oneBack >= 0x30 && oneBack <= 0x39,
               byte >= 0x30 && byte <= 0x39 {
                return true
            }
            twoBack = oneBack
            oneBack = byte
        }
        return message.range(of: "errorlog", options: .caseInsensitive) != nil
    }

    /// `sanitizedMessage` has been through `PlaybackDiagnosticLogStore.sanitize` already (both
    /// callers pass stored entries), so the summary is not sanitized a second time.
    static func extract(from sanitizedMessage: String, source: String, timestamp: Date) -> PlaybackDiagnosticHTTPError? {
        guard mayContainHTTPError(sanitizedMessage) else { return nil }
        let ns = sanitizedMessage as NSString
        let range = NSRange(location: 0, length: ns.length)

        var matchedStatus: Int?
        for regex in statusPatterns {
            if let match = regex.firstMatch(in: sanitizedMessage, range: range),
               match.numberOfRanges > 1,
               let swiftRange = Range(match.range(at: 1), in: sanitizedMessage),
               let value = Int(sanitizedMessage[swiftRange]) {
                matchedStatus = value
                break
            }
        }

        var matchedCode: Int?
        var matchedDomain: String?
        if let match = errorLogPattern.firstMatch(in: sanitizedMessage, range: range),
           match.numberOfRanges > 2,
           let codeRange = Range(match.range(at: 1), in: sanitizedMessage),
           let domainRange = Range(match.range(at: 2), in: sanitizedMessage) {
            matchedCode = Int(sanitizedMessage[codeRange])
            matchedDomain = String(sanitizedMessage[domainRange])
        }

        guard matchedStatus != nil || matchedCode != nil else { return nil }
        let safeSummary = String(sanitizedMessage.prefix(240))
        return PlaybackDiagnosticHTTPError(
            timestamp: timestamp,
            statusCode: matchedStatus,
            domain: matchedDomain,
            code: matchedCode,
            source: String(source.prefix(64)),
            summary: safeSummary
        )
    }
}

/// Sanitized snapshot of the active or most recent playback session's engine, codec, and buffer state.
struct PlaybackDiagnosticSessionSnapshot: Codable, Sendable, Equatable {
    let updatedAt: Date
    let engine: String
    let route: String?
    let isLive: Bool
    let transportPreference: String?
    let playbackPhase: String?
    let videoCodec: String?
    let audioCodec: String?
    let resolution: String?
    let frameRate: Double?
    let hdrFormat: String?
    let decoder: String?
    let positionSeconds: Double?
    let durationSeconds: Double?
    let bufferedAheadSeconds: Double?
    let isBuffering: Bool
    let stallCount: Int?
    let droppedFrames: Int?
    let lastErrorSummary: String?
}

/// Live `AVAudioSession` and audio/bitstream settings state captured at export time (off main actor).
struct PlaybackDiagnosticAudioSessionSnapshot: Codable, Sendable, Equatable {
    let category: String
    let mode: String
    let routeSharingPolicy: String
    let sampleRate: Double
    let preferredSampleRate: Double
    let outputNumberOfChannels: Int
    let preferredOutputNumberOfChannels: Int
    let maximumOutputNumberOfChannels: Int
    let outputLatencyMs: Double
    let outputs: [String]
    let hdmiBitstreamPassthrough: String
    let hdmiBitstreamDTSHDHighBitRate: Bool
    let losslessAudioBridge: Bool
    let trueHDSpatialAudio: Bool
    let trueHDSpatialAudioLayout: String
    let binauralAudio: String
    let loudnessNormalizer: Bool
    let preserveSubwooferBassInStereo: Bool
    let envOverrides: [String: String]

    static func captureCurrent(settings: UserDefaults = ProfileSettings.current) -> PlaybackDiagnosticAudioSessionSnapshot {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map { output in
            if output.portType == .HDMI {
                let name = PlaybackDiagnosticLogStore.sanitize(output.portName)
                return "\(output.portType.rawValue):\(String(name.prefix(64)))"
            }
            return output.portType.rawValue
        }
        let category = session.category.rawValue
        let mode = session.mode.rawValue
        let policy = String(describing: session.routeSharingPolicy.rawValue)
        let sampleRate = session.sampleRate.isFinite ? session.sampleRate : 0
        let preferredSampleRate = session.preferredSampleRate.isFinite ? session.preferredSampleRate : 0
        let outputChannels = session.outputNumberOfChannels
        let preferredChannels = session.preferredOutputNumberOfChannels
        let maxChannels = session.maximumOutputNumberOfChannels
        let latencyMs = session.outputLatency.isFinite ? session.outputLatency * 1000.0 : 0
        #else
        let outputs: [String] = []
        let category = "unknown"
        let mode = "unknown"
        let policy = "unknown"
        let sampleRate = 0.0
        let preferredSampleRate = 0.0
        let outputChannels = 0
        let preferredChannels = 0
        let maxChannels = 0
        let latencyMs = 0.0
        #endif
        return PlaybackDiagnosticAudioSessionSnapshot(
            category: category,
            mode: mode,
            routeSharingPolicy: policy,
            sampleRate: sampleRate,
            preferredSampleRate: preferredSampleRate,
            outputNumberOfChannels: outputChannels,
            preferredOutputNumberOfChannels: preferredChannels,
            maximumOutputNumberOfChannels: maxChannels,
            outputLatencyMs: latencyMs,
            outputs: outputs,
            hdmiBitstreamPassthrough: settings.string(forKey: SettingsKey.hdmiBitstreamPassthrough) ?? "off",
            hdmiBitstreamDTSHDHighBitRate: settings.bool(forKey: SettingsKey.hdmiBitstreamDTSHDHighBitRate),
            losslessAudioBridge: settings.bool(forKey: SettingsKey.losslessAudioBridge),
            trueHDSpatialAudio: settings.object(forKey: SettingsKey.trueHDSpatialAudio) as? Bool ?? SpatialAudioSettings.defaultEnabled,
            trueHDSpatialAudioLayout: settings.string(forKey: SettingsKey.trueHDSpatialAudioLayout) ?? SpatialAudioSettings.defaultLayout.rawValue,
            binauralAudio: settings.string(forKey: SettingsKey.binauralAudio) ?? AetherPlaybackController.defaultBinauralMode,
            loudnessNormalizer: settings.bool(forKey: SettingsKey.loudnessNormalizer),
            preserveSubwooferBassInStereo: settings.bool(forKey: SettingsKey.preserveSubwooferBassInStereo),
            envOverrides: BitstreamDiagnosticOverrides.activeEnvOverrides()
        )
    }
}

/// Exportable redacted playback diagnostics bundle (served locally via PlaybackDiagnosticExportServer).
struct PlaybackDiagnosticsExportReport: Codable, Sendable, Equatable {
    struct LogLine: Codable, Sendable, Equatable {
        let timestamp: Date
        let source: String
        let message: String
    }

    var schemaVersion: Int = 3
    let exportedAt: Date
    let appVersion: String
    let build: String
    let osVersion: String
    let playback: PlaybackDiagnosticSessionSnapshot?
    let audioSession: PlaybackDiagnosticAudioSessionSnapshot?
    var httpErrors: [PlaybackDiagnosticHTTPError]
    var bitstreamLogs: [LogLine]?
    var recentLogs: [LogLine]
    let timeline: PlaybackDiagnosticTimeline?

    func encoded(maxBytes: Int = PlaybackDiagnosticTimeline.maximumBytes) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]

        var candidate = self
        if let data = try? encoder.encode(candidate), data.count <= maxBytes {
            return data
        }
        while !candidate.recentLogs.isEmpty {
            let dropCount = max(1, candidate.recentLogs.count / 3)
            candidate.recentLogs.removeFirst(min(dropCount, candidate.recentLogs.count))
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        while !candidate.httpErrors.isEmpty {
            candidate.httpErrors.removeFirst()
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        while var logs = candidate.bitstreamLogs, !logs.isEmpty {
            let dropCount = max(1, logs.count / 3)
            logs.removeFirst(min(dropCount, logs.count))
            candidate.bitstreamLogs = logs
            if let data = try? encoder.encode(candidate), data.count <= maxBytes {
                return data
            }
        }
        return nil
    }
}

/// Thread-safe store capturing redacted engine, codec, buffer state, and HTTP errors for local export.
final class PlaybackDiagnosticsSnapshotStore: @unchecked Sendable {
    static let shared = PlaybackDiagnosticsSnapshotStore()
    static let maximumHTTPErrors = 40
    static let maximumExportedLogs = 120

    private let lock = NSLock()
    private var latestSession: PlaybackDiagnosticSessionSnapshot?
    private var activeTransportPreference: String?
    private var recordedHTTPErrors: [PlaybackDiagnosticHTTPError] = []

    func setActiveTransportPreference(_ preference: String?) {
        lock.withLock {
            activeTransportPreference = preference
        }
    }

    func currentTransportPreference() -> String? {
        lock.withLock { activeTransportPreference }
    }

    func updateSession(_ snapshot: PlaybackDiagnosticSessionSnapshot) {
        let sanitizedError = snapshot.lastErrorSummary.map {
            String(PlaybackDiagnosticLogStore.sanitize($0).prefix(240))
        }
        let cleaned = PlaybackDiagnosticSessionSnapshot(
            updatedAt: snapshot.updatedAt,
            engine: snapshot.engine,
            route: snapshot.route,
            isLive: snapshot.isLive,
            transportPreference: snapshot.transportPreference ?? currentTransportPreference(),
            playbackPhase: snapshot.playbackPhase,
            videoCodec: snapshot.videoCodec,
            audioCodec: snapshot.audioCodec,
            resolution: snapshot.resolution,
            frameRate: snapshot.frameRate.flatMap { $0.isFinite ? $0 : nil },
            hdrFormat: snapshot.hdrFormat,
            decoder: snapshot.decoder,
            positionSeconds: snapshot.positionSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            durationSeconds: snapshot.durationSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            bufferedAheadSeconds: snapshot.bufferedAheadSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            isBuffering: snapshot.isBuffering,
            stallCount: snapshot.stallCount,
            droppedFrames: snapshot.droppedFrames,
            lastErrorSummary: sanitizedError
        )
        lock.withLock {
            latestSession = cleaned
        }
    }

    func recordHTTPError(_ error: PlaybackDiagnosticHTTPError) {
        let sanitized = PlaybackDiagnosticHTTPError(
            timestamp: error.timestamp,
            statusCode: error.statusCode,
            domain: error.domain,
            code: error.code,
            source: String(error.source.prefix(64)),
            summary: String(PlaybackDiagnosticLogStore.sanitize(error.summary).prefix(240))
        )
        lock.withLock {
            recordedHTTPErrors.append(sanitized)
            if recordedHTTPErrors.count > Self.maximumHTTPErrors {
                recordedHTTPErrors.removeFirst(recordedHTTPErrors.count - Self.maximumHTTPErrors)
            }
        }
    }

    func latestPlayback() -> PlaybackDiagnosticSessionSnapshot? {
        lock.withLock { latestSession }
    }

    func httpErrors() -> [PlaybackDiagnosticHTTPError] {
        lock.withLock { recordedHTTPErrors }
    }

    func clear() {
        lock.withLock {
            latestSession = nil
            activeTransportPreference = nil
            recordedHTTPErrors.removeAll()
        }
    }

    func makeExportReport(
        timeline: PlaybackDiagnosticTimeline? = nil,
        logStore: PlaybackDiagnosticLogStore = .shared,
        audioSession: PlaybackDiagnosticAudioSessionSnapshot? = .captureCurrent(),
        exportedAt: Date = Date()
    ) -> PlaybackDiagnosticsExportReport {
        let (session, storedErrors) = lock.withLock { (latestSession, recordedHTTPErrors) }
        let entries = logStore.snapshot()
        let logLines = entries.suffix(Self.maximumExportedLogs).map {
            PlaybackDiagnosticsExportReport.LogLine(
                timestamp: $0.timestamp,
                source: $0.source,
                message: PlaybackDiagnosticLogStore.sanitize($0.message)
            )
        }
        let bitstreamLines = logStore.bitstreamSnapshot().map {
            PlaybackDiagnosticsExportReport.LogLine(
                timestamp: $0.timestamp,
                source: $0.source,
                message: PlaybackDiagnosticLogStore.sanitize($0.message)
            )
        }
        let errors: [PlaybackDiagnosticHTTPError]
        if !storedErrors.isEmpty {
            errors = storedErrors
        } else {
            errors = Array(entries.compactMap {
                PlaybackDiagnosticHTTPError.extract(from: $0.message, source: $0.source, timestamp: $0.timestamp)
            }.suffix(Self.maximumHTTPErrors))
        }
        let bundle = Bundle.main
        let appVersion = String((bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown").prefix(32))
        let build = String((bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown").prefix(32))
        let osVersion = String(ProcessInfo.processInfo.operatingSystemVersionString.prefix(128))
        return PlaybackDiagnosticsExportReport(
            exportedAt: exportedAt,
            appVersion: appVersion,
            build: build,
            osVersion: osVersion,
            playback: session,
            audioSession: audioSession,
            httpErrors: errors,
            bitstreamLogs: bitstreamLines.isEmpty ? nil : bitstreamLines,
            recentLogs: logLines,
            timeline: timeline
        )
    }
}
