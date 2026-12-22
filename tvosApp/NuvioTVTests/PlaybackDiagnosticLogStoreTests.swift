import XCTest
@testable import NuvioTV
import AetherEngine

final class PlaybackDiagnosticLogStoreTests: XCTestCase {
    func testEntryAndByteBoundsEvictOldestLogs() {
        let store = PlaybackDiagnosticLogStore(maxEntries: 10, maxStoredBytes: 12, maxMessageBytes: 4)

        store.append(source: "S", message: "first-message")
        store.append(source: "S", message: "second-message")
        store.append(source: "S", message: "third-message")

        let entries = store.snapshot()
        XCTAssertEqual(entries.map(\.message), ["seco", "thir"])
        XCTAssertLessThanOrEqual(entries.count, 10)
        XCTAssertLessThanOrEqual(entries.reduce(0) { $0 + $1.source.utf8.count + $1.message.utf8.count }, 12)
        XCTAssertTrue(entries.allSatisfy { $0.message.utf8.count <= 4 })
    }

    func testLineBoundClearAndChronologicalIDs() {
        let store = PlaybackDiagnosticLogStore(maxEntries: 2, maxStoredBytes: 1024, maxMessageBytes: 64)
        let base = Date(timeIntervalSince1970: 1_000)
        store.append(source: "Test", message: "one", timestamp: base)
        store.append(source: "Test", message: "two", timestamp: base.addingTimeInterval(1))
        store.append(source: "Test", message: "three", timestamp: base.addingTimeInterval(2))

        let entries = store.snapshot()
        XCTAssertEqual(entries.map(\.message), ["two", "three"])
        XCTAssertEqual(entries.map(\.id), [2, 3])
        XCTAssertLessThan(entries[0].timestamp, entries[1].timestamp)

        store.clear()
        XCTAssertTrue(store.snapshot().isEmpty)
        store.append(source: "Test", message: "four")
        XCTAssertEqual(store.snapshot().map(\.id), [4])
    }

    func testRedactsSignedURLPathsQueriesAndCredentialHeaders() {
        let store = PlaybackDiagnosticLogStore()
        store.append(
            source: "Test",
            message: "GET https://cdn.example/live/opaque-account-secret/master.m3u8?token=opaque-token&sig=opaque-signature Authorization: Bearer header-secret"
        )

        let message = try! XCTUnwrap(store.snapshot().first?.message)
        XCTAssertTrue(message.contains("https://cdn.example/…"))
        XCTAssertFalse(message.contains("opaque-account-secret"))
        XCTAssertFalse(message.contains("opaque-token"))
        XCTAssertFalse(message.contains("opaque-signature"))
        XCTAssertFalse(message.contains("header-secret"))
        XCTAssertTrue(message.contains("Authorization: [redacted]"))
    }

    func testTruncationDoesNotRetainPartialUTF8() {
        let store = PlaybackDiagnosticLogStore(maxEntries: 2, maxStoredBytes: 64, maxMessageBytes: 5)
        store.append(source: "Test", message: "ab😀xy")

        let message = try! XCTUnwrap(store.snapshot().first?.message)
        XCTAssertEqual(message, "ab")
        XCTAssertLessThanOrEqual(message.utf8.count, 5)
    }

    func testRedactsBeforeTruncatingLongMessages() {
        let secret = "diagnostic-opaque-secret"
        XCTAssertTrue(EngineLog.registerSecret(secret))
        defer { EngineLog.unregisterSecret(secret) }
        let store = PlaybackDiagnosticLogStore(maxEntries: 2, maxStoredBytes: 64, maxMessageBytes: 8)
        store.append(source: "Test", message: "\(secret) in a longer message")

        let retained = try! XCTUnwrap(store.snapshot().first?.message)
        XCTAssertFalse(retained.contains("diagnostic"))
        XCTAssertLessThanOrEqual(retained.utf8.count, 8)
    }

    func testInstalledEngineHandlerCapturesRedactedLineInSharedStore() {
        let store = PlaybackDiagnosticLogStore.shared
        store.clear()
        defer { store.clear() }
        PlaybackDiagnosticLogStore.installAetherEngineHandlerIfNeeded()
        let marker = "diagnostic-log-\(UUID().uuidString)"

        EngineLog.emit("\(marker) https://logs.example/signed/opaque-path?token=recognized-secret&sig=opaque-tail")

        let entry = store.snapshot().first {
            $0.source == "AetherEngine" && $0.message.contains(marker)
        }
        XCTAssertNotNil(entry)
        XCTAssertFalse(entry?.message.contains("opaque-path") ?? true)
        XCTAssertFalse(entry?.message.contains("recognized-secret") ?? true)
        XCTAssertFalse(entry?.message.contains("opaque-tail") ?? true)
    }

    func testConcurrentWritersProduceUniqueChronologicalIDs() {
        let store = PlaybackDiagnosticLogStore(maxEntries: 500, maxStoredBytes: 1_000_000, maxMessageBytes: 4096)

        DispatchQueue.concurrentPerform(iterations: 400) { index in
            store.append(source: "Concurrent", message: "event-\(index)")
        }

        let ids = store.snapshot().map(\.id)
        XCTAssertEqual(ids.count, 400)
        XCTAssertEqual(ids, ids.sorted())
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testRedactsInlineCredentialsXtreamPathsAndMACAddresses() {
        let store = PlaybackDiagnosticLogStore()
        store.append(
            source: "IPTV",
            message: "GET /live/mySecretUser/mySecretPass/42.m3u8 username=portalUser password=portalPass play_token=tok999 mac=00:1A:79:AA:BB:CC"
        )

        let message = try! XCTUnwrap(store.snapshot().first?.message)
        XCTAssertFalse(message.contains("mySecretUser"))
        XCTAssertFalse(message.contains("mySecretPass"))
        XCTAssertFalse(message.contains("portalUser"))
        XCTAssertFalse(message.contains("portalPass"))
        XCTAssertFalse(message.contains("tok999"))
        XCTAssertFalse(message.contains("00:1A:79:AA:BB:CC"))
        XCTAssertTrue(message.contains("/live/[redacted]/[redacted]/42.m3u8"))
    }

    func testExportablePlaybackDiagnosticsCapturesEngineCodecBufferAndRedactedHTTPErrors() throws {
        let logStore = PlaybackDiagnosticLogStore()
        logStore.append(
            source: "AetherEngine",
            message: "[HLSIngest] playlist refresh failed (attempt 1: playlistUnreachable(status: 509)) url=http://portal.example/live/secretUser/secretPass/123.m3u8?token=abc123"
        )
        logStore.append(
            source: "AetherEngine",
            message: "[NativeAVPlayerHost] #4 errorLog code=-12642 domain=CoreMediaErrorDomain uri=http://edge.example/hls/tok_xyz/index.m3u8 'HTTP 509 Bandwidth Limit Exceeded'"
        )

        let snapshotStore = PlaybackDiagnosticsSnapshotStore()
        snapshotStore.setActiveTransportPreference(IPTVTransportPreference.hls.rawValue)
        snapshotStore.updateSession(
            PlaybackDiagnosticSessionSnapshot(
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                engine: "aether",
                route: "loopback",
                isLive: true,
                transportPreference: nil,
                playbackPhase: "playing",
                videoCodec: "h264",
                audioCodec: "aac",
                resolution: "1920x1080",
                frameRate: 50.0,
                hdrFormat: "SDR",
                decoder: "videotoolbox",
                positionSeconds: 12.5,
                durationSeconds: nil,
                bufferedAheadSeconds: 4.2,
                isBuffering: false,
                stallCount: 1,
                droppedFrames: 0,
                lastErrorSummary: "HTTP 509 for http://portal.example/live/secretUser/secretPass/123.m3u8?token=abc123"
            )
        )

        let report = snapshotStore.makeExportReport(timeline: nil, logStore: logStore)
        XCTAssertEqual(report.playback?.engine, "aether")
        XCTAssertEqual(report.playback?.route, "loopback")
        XCTAssertEqual(report.playback?.videoCodec, "h264")
        XCTAssertEqual(report.playback?.audioCodec, "aac")
        XCTAssertEqual(report.playback?.bufferedAheadSeconds, 4.2)
        XCTAssertEqual(report.playback?.transportPreference, "hls")
        XCTAssertEqual(report.httpErrors.count, 2)
        XCTAssertEqual(report.httpErrors[0].statusCode, 509)
        XCTAssertEqual(report.httpErrors[1].code, -12642)
        XCTAssertEqual(report.httpErrors[1].domain, "CoreMediaErrorDomain")

        let data = try XCTUnwrap(report.encoded())
        XCTAssertLessThanOrEqual(data.count, PlaybackDiagnosticTimeline.maximumBytes)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("secretUser"))
        XCTAssertFalse(json.contains("secretPass"))
        XCTAssertFalse(json.contains("abc123"))
        XCTAssertFalse(json.contains("tok_xyz"))
        XCTAssertTrue(json.contains("\"h264\""))
        XCTAssertTrue(json.contains("\"aether\""))
        XCTAssertTrue(json.contains("509"))
    }

    /// Lines that can't hold an HTTP error skip the regexes; the ones that
    /// can still extract as before, and the summary is the sanitized line, not sanitized again.
    func testHTTPErrorPreCheckSkipsOrdinaryLinesAndKeepsMatches() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let ordinary = "[AetherState] playing pos=123.4 buffered=38.1s segments=9/25 rate=1.0"
        XCTAssertFalse(PlaybackDiagnosticHTTPError.mayContainHTTPError(ordinary))
        XCTAssertNil(PlaybackDiagnosticHTTPError.extract(from: ordinary, source: "AetherEngine", timestamp: date))

        // A 4xx/5xx-looking number alone passes the pre-check but still needs a regex match.
        let numberOnly = "[AetherState] bitrate=48213 kbps"
        XCTAssertTrue(PlaybackDiagnosticHTTPError.mayContainHTTPError(numberOnly))
        XCTAssertNil(PlaybackDiagnosticHTTPError.extract(from: numberOnly, source: "AetherEngine", timestamp: date))

        let status = PlaybackDiagnosticHTTPError.extract(
            from: "segment fetch answered 503 Service Unavailable", source: "AetherEngine", timestamp: date)
        XCTAssertEqual(status?.statusCode, 503)
        XCTAssertEqual(status?.summary, "segment fetch answered 503 Service Unavailable")

        let tooMany = PlaybackDiagnosticHTTPError.extract(
            from: "debrid said 429 too many requests", source: "AetherEngine", timestamp: date)
        XCTAssertEqual(tooMany?.statusCode, 429)

        let errorLog = PlaybackDiagnosticHTTPError.extract(
            from: "[NativeAVPlayerHost] #2 ERRORLOG code=-1100 domain=NSURLErrorDomain", source: "AetherEngine", timestamp: date)
        XCTAssertTrue(PlaybackDiagnosticHTTPError.mayContainHTTPError("x errorLog y"))
        XCTAssertEqual(errorLog?.code, -1100)
        XCTAssertEqual(errorLog?.domain, "NSURLErrorDomain")
        XCTAssertNil(errorLog?.statusCode)
    }

    func testStickyBitstreamLogsSurviveEvictionAndBytePressure() throws {
        let logStore = PlaybackDiagnosticLogStore(maxEntries: 3, maxStoredBytes: 64 * 1024, maxMessageBytes: 4096)
        logStore.append(source: "AetherEngine", message: "[Passthrough] 8-channel check: tvOS grants 8")
        logStore.append(source: "AetherEngine", message: "[RemoteIOBurst] AE#1302 started: 8 ch 192000 Hz Int16 in")
        for i in 0..<10 {
            logStore.append(source: "AetherEngine", message: "[AetherState] filler line \(i) " + String(repeating: "x", count: 80))
        }

        XCTAssertEqual(logStore.snapshot().count, 3)
        XCTAssertEqual(logStore.bitstreamSnapshot().count, 2)

        let sessionSnapshot = PlaybackDiagnosticAudioSessionSnapshot(
            category: "AVAudioSessionCategoryPlayback",
            mode: "AVAudioSessionModeDefault",
            routeSharingPolicy: "0",
            sampleRate: 192_000,
            preferredSampleRate: 192_000,
            outputNumberOfChannels: 8,
            preferredOutputNumberOfChannels: 0,
            maximumOutputNumberOfChannels: 8,
            outputLatencyMs: 22.5,
            outputs: ["HDMI:Q990C"],
            hdmiBitstreamPassthrough: "lossless",
            hdmiBitstreamDTSHDHighBitRate: true,
            losslessAudioBridge: true,
            trueHDSpatialAudio: false,
            trueHDSpatialAudioLayout: "9.1.6",
            binauralAudio: "off",
            loudnessNormalizer: false,
            preserveSubwooferBassInStereo: false,
            envOverrides: ["AETHER_BITSTREAM_REMOTEIO_MEDIA_CLOCK": "1"]
        )
        let snapshotStore = PlaybackDiagnosticsSnapshotStore()
        let report = snapshotStore.makeExportReport(
            timeline: nil,
            logStore: logStore,
            audioSession: sessionSnapshot
        )
        XCTAssertEqual(report.schemaVersion, 3)
        XCTAssertEqual(report.bitstreamLogs?.count, 2)
        XCTAssertEqual(report.audioSession?.sampleRate, 192_000)
        XCTAssertEqual(report.audioSession?.outputs, ["HDMI:Q990C"])

        let encoded = try XCTUnwrap(report.encoded(maxBytes: 1_500))
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(json.contains("8-channel check"))
        XCTAssertTrue(json.contains("RemoteIOBurst"))
        XCTAssertTrue(json.contains("AETHER_BITSTREAM_REMOTEIO_MEDIA_CLOCK"))
    }

    func testBitstreamDiagnosticOverridesSetAndClearEnvVars() {
        let suiteName = "nuvio.tests.bitstream-overrides.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            BitstreamDiagnosticOverrides.resetAll(defaults: defaults)
            defaults.removePersistentDomain(forName: suiteName)
        }

        BitstreamDiagnosticOverrides.resetAll(defaults: defaults)
        XCTAssertFalse(BitstreamDiagnosticOverrides.hasActiveOverride(defaults: defaults))
        XCTAssertFalse(BitstreamDiagnosticOverrides.mediaClockDisabled(defaults: defaults))

        BitstreamDiagnosticOverrides.setMediaClockDisabled(true, defaults: defaults)
        BitstreamDiagnosticOverrides.setKeepMovieMode(true, defaults: defaults)
        BitstreamDiagnosticOverrides.setRendererCopyMode(.silentZeros, defaults: defaults)
        BitstreamDiagnosticOverrides.setUseLegacyRenderer(true, defaults: defaults)
        BitstreamDiagnosticOverrides.setIdlePauseBursts(true, defaults: defaults)

        XCTAssertTrue(BitstreamDiagnosticOverrides.hasActiveOverride(defaults: defaults))
        XCTAssertTrue(BitstreamDiagnosticOverrides.mediaClockDisabled(defaults: defaults))
        XCTAssertEqual(ProcessInfo.processInfo.environment[BitstreamDiagnosticOverrides.envKeepMode], "1")
        XCTAssertEqual(ProcessInfo.processInfo.environment[BitstreamDiagnosticOverrides.envRendererCopy], "1")
        XCTAssertEqual(ProcessInfo.processInfo.environment[BitstreamDiagnosticOverrides.envSilentRenderer], "1")
        XCTAssertEqual(ProcessInfo.processInfo.environment[BitstreamDiagnosticOverrides.envLegacyRenderer], "1")
        XCTAssertEqual(ProcessInfo.processInfo.environment[BitstreamDiagnosticOverrides.envIdle], "pause")

        BitstreamDiagnosticOverrides.resetAll(defaults: defaults)
        XCTAssertFalse(BitstreamDiagnosticOverrides.hasActiveOverride(defaults: defaults))
        XCTAssertFalse(BitstreamDiagnosticOverrides.mediaClockDisabled(defaults: defaults))
        for key in BitstreamDiagnosticOverrides.allEnvKeys {
            XCTAssertNil(ProcessInfo.processInfo.environment[key])
        }
    }
}
