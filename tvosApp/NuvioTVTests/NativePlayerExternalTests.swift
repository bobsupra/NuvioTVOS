import XCTest
@testable import NuvioTV

/// Native Player external-player handoff: deep-link building, x-callback progress
/// form, and best-complete-subtitle-first ordering. Lives in its own file because
/// StreamQualityTagsTests.swift is excluded from the test target's Sources.
final class NativePlayerExternalTests: XCTestCase {
    func testNativePlayerLaunchURLCarriesPercentEncodedName() {
        let stream = URL(string: "https://cdn.example/movie.mkv?token=a&b=c")!
        let sub = URL(string: "https://subs.example/en.srt")!
        let launch = ExternalPlayer.nativePlayer.launchURL(
            for: stream,
            subtitleURLs: [sub],
            title: "Lawrence of Arabia"
        )!

        XCTAssertTrue(launch.absoluteString.starts(with: "nativeplayer://play?url="))
        XCTAssertTrue(launch.absoluteString.contains("name=Lawrence%20of%20Arabia"))
        XCTAssertTrue(launch.absoluteString.contains("sub=https%3A%2F%2Fsubs.example%2Fen.srt"))
        XCTAssertFalse(launch.absoluteString.contains("movie.mkv?token"))
    }

    func testNativePlayerLaunchURLCarriesResumePosition() {
        // Native Player resumes an externally-launched URL only if the caller sends
        // the start time, the same `position=<seconds>` Infuse takes.
        let stream = URL(string: "https://cdn.example/movie.mkv")!
        let launch = ExternalPlayer.nativePlayer.launchURL(
            for: stream,
            position: 754.0,
            title: "Movie"
        )!
        XCTAssertTrue(launch.absoluteString.contains("position=754"))
    }

    func testNativePlayerLaunchURLOmitsZeroPosition() {
        let stream = URL(string: "https://cdn.example/movie.mkv")!
        let launch = ExternalPlayer.nativePlayer.launchURL(
            for: stream,
            position: 0,
            title: "Movie"
        )!
        XCTAssertFalse(launch.absoluteString.contains("position="))
    }

    func testTheTitleNamesTheEpisode() {
        XCTAssertEqual(
            ExternalPlayer.displayTitle(name: "Severance", season: 2, episode: 3, episodeTitle: "Who Is Alive?"),
            "Severance · S2 · E3 · Who Is Alive?"
        )
        // The episode line Nuvio passes can already carry the code.
        XCTAssertEqual(
            ExternalPlayer.displayTitle(name: "Severance", season: 2, episode: 3, episodeTitle: "S2 · E3 · Who Is Alive?"),
            "Severance · S2 · E3 · Who Is Alive?"
        )
        XCTAssertEqual(
            ExternalPlayer.displayTitle(name: "Severance", season: 2, episode: 3, episodeTitle: "Episode 3"),
            "Severance · S2 · E3"
        )
        XCTAssertEqual(
            ExternalPlayer.displayTitle(name: "Severance", season: 2, episode: 3, episodeTitle: nil),
            "Severance · S2 · E3"
        )
        XCTAssertEqual(
            ExternalPlayer.displayTitle(name: "Arrival", season: nil, episode: nil, episodeTitle: nil),
            "Arrival"
        )
    }

    func testNativePlayerGetsTheEpisodeInItsTitle() {
        let launch = ExternalPlayer.nativePlayer.launchURL(
            for: URL(string: "https://cdn.example/episode.mkv")!,
            title: ExternalPlayer.displayTitle(name: "Severance", season: 2, episode: 3, episodeTitle: "Who Is Alive?")
        )!
        let name = URLComponents(url: launch, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "name" }?.value
        XCTAssertEqual(name, "Severance · S2 · E3 · Who Is Alive?")
    }

    func testNativePlayerFallsBackForUnsupportedVideoURLs() {
        let file = URL(fileURLWithPath: "/tmp/movie.mp4")
        let magnet = URL(string: "magnet:?xt=urn:btih:0123456789")!
        let dash = URL(string: "https://cdn.example/manifest.mpd?token=abc")!

        XCTAssertNil(ExternalPlayer.nativePlayer.launchURL(for: file, title: "Movie"))
        XCTAssertNil(ExternalPlayer.nativePlayer.launchURL(for: magnet, title: "Movie"))
        XCTAssertNil(ExternalPlayer.nativePlayer.launchURL(for: dash, title: "Movie"))
        XCTAssertNotNil(ExternalPlayer.infuse.launchURL(for: magnet, title: "Movie"), "other player URLs retain existing behavior")
    }

    func testNativePlayerUsesXCallbackFormWhenCallbacksPresent() {
        let stream = URL(string: "https://cdn.example/movie.mkv")!
        let success = URL(string: "nuvio-tv://external-playback/ABC-123")!
        let error = URL(string: "nuvio-tv://external-playback/error/ABC-123")!

        let plain = ExternalPlayer.nativePlayer.launchURL(for: stream, title: "Movie")!
        XCTAssertTrue(plain.absoluteString.starts(with: "nativeplayer://play?url="))
        XCTAssertFalse(plain.absoluteString.contains("x-success"))

        let cb = ExternalPlayer.nativePlayer.launchURL(
            for: stream,
            title: "Movie",
            successURL: success,
            errorURL: error
        )!
        XCTAssertTrue(cb.absoluteString.starts(with: "nativeplayer://x-callback-url/play?url="))
        XCTAssertTrue(cb.absoluteString.contains("x-success=nuvio-tv%3A%2F%2Fexternal-playback%2FABC-123"))
        XCTAssertTrue(cb.absoluteString.contains("x-error=nuvio-tv%3A%2F%2Fexternal-playback%2Ferror%2FABC-123"))
        XCTAssertFalse(cb.absoluteString.contains("x-success=nuvio-tv://"))
    }

    func testBestCompleteSubtitleFirstSinksForcedAndPrefersLanguage() {
        let subs = [
            NuvioSubtitle(url: "u1", language: "English", label: "English (Forced)"),
            NuvioSubtitle(url: "u2", language: "Spanish", label: "Español"),
            NuvioSubtitle(url: "u3", language: "en", label: "English"),
            NuvioSubtitle(url: "u4", language: "English", label: "Foreign Parts Only"),
        ]
        let ordered = SubtitleLanguagePreferences.bestCompleteFirst(subs, preferredLanguages: ["English"])

        XCTAssertEqual(ordered.count, 4, "nothing dropped; forced sinks, not removed")
        XCTAssertEqual(ordered.first?.url, "u3", "first = complete English (preferred language)")
        XCTAssertTrue(["u1", "u4"].contains(ordered.last?.url ?? ""), "a forced track is last")
        let completeSpanish = ordered.firstIndex { $0.url == "u2" }!
        let forcedEnglish = ordered.firstIndex { $0.url == "u1" }!
        XCTAssertLessThan(completeSpanish, forcedEnglish, "complete (any lang) beats forced")
    }

    func testBestCompleteSubtitleFirstDedupsAndKeepsSingletons() {
        let dup = [
            NuvioSubtitle(url: "same", language: "en", label: "English"),
            NuvioSubtitle(url: "same", language: "en", label: "English"),
        ]
        XCTAssertEqual(SubtitleLanguagePreferences.bestCompleteFirst(dup, preferredLanguages: ["English"]).count, 1)
        let one = [NuvioSubtitle(url: "only", language: "en", label: "English")]
        XCTAssertEqual(SubtitleLanguagePreferences.bestCompleteFirst(one, preferredLanguages: []).map(\.url), ["only"])
    }

    func testBestCompleteSubtitleFirstKeepsExplicitNonForcedLabelsComplete() {
        let subs = [
            NuvioSubtitle(url: "https://subs.example/forced.srt", language: "English", label: "English (Not Forced)"),
            NuvioSubtitle(url: "https://subs.example/en.srt", language: "English", label: "English"),
            NuvioSubtitle(url: "https://subs.example/en-unforced.srt", language: "English", label: "English (Unforced)"),
        ]

        let ordered = SubtitleLanguagePreferences.bestCompleteFirst(subs, preferredLanguages: ["English"])
        XCTAssertEqual(ordered.map(\.url), subs.map(\.url))
    }

    func testBestCompleteSubtitleFirstIgnoresForcedTokensOutsideFilename() {
        let forced = NuvioSubtitle(url: "https://cdn.example/subs/english-forced.srt", language: "English", label: "English")
        let queryToken = NuvioSubtitle(
            url: "https://forced.example/forced-folder/english.srt?token=forced",
            language: "English",
            label: "English"
        )

        let ordered = SubtitleLanguagePreferences.bestCompleteFirst([forced, queryToken], preferredLanguages: ["English"])
        XCTAssertEqual(ordered.first?.url, queryToken.url)
        XCTAssertEqual(ordered.last?.url, forced.url)
    }

    func testNativePlayerFiltersUnsupportedSubtitleFormatsBeforeTheEightSubtitleLimit() {
        let video = URL(string: "https://cdn.example/movie.mkv")!
        let subtitles = [
            URL(string: "https://subs.example/unsupported.vtt")!,
            URL(string: "https://subs.example/unsupported.ass")!,
            URL(string: "https://subs.example/unsupported.ssa")!,
        ] + (0..<5).map { URL(string: "https://subs.example/track-\($0).srt")! }
            + [URL(string: "https://subs.example/late-track.srt")!]

        let launch = ExternalPlayer.nativePlayer.launchURL(for: video, subtitleURLs: subtitles, title: "Movie")!
        let forwarded = URLComponents(url: launch, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { $0.name == "sub" }.compactMap(\.value) ?? []

        XCTAssertEqual(forwarded.count, 6)
        XCTAssertTrue(forwarded.contains { $0.hasSuffix("late-track.srt") })
        XCTAssertFalse(forwarded.contains { $0.hasSuffix(".vtt") || $0.hasSuffix(".ass") || $0.hasSuffix(".ssa") })
    }

    func testNativePlayerKeepsExtensionlessSubtitleAndOtherPlayersKeepVTT() {
        let video = URL(string: "https://cdn.example/movie.mkv")!
        let extensionless = URL(string: "https://subs.example/export?id=7&format=vtt")!
        let vtt = URL(string: "https://subs.example/captions.vtt")!

        let native = ExternalPlayer.nativePlayer.launchURL(for: video, subtitleURLs: [extensionless], title: "Movie")!
        let nativeSubtitle = URLComponents(url: native, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "sub" }?.value
        XCTAssertEqual(nativeSubtitle, extensionless.absoluteString, "unknown and extensionless URLs may serve SRT; query tokens do not determine format")

        let vlc = ExternalPlayer.vlc.launchURL(for: video, subtitleURLs: [vtt])!
        let vlcSubtitle = URLComponents(url: vlc, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "sub" }?.value
        XCTAssertEqual(vlcSubtitle, vtt.absoluteString)
    }

    // MARK: - Return links

    private func link(_ query: String, listed: Double? = 4_080, start: Double? = nil) -> ExternalPlaybackReport? {
        ExternalPlaybackCallback.parse(URL(string: "nuvio-tv://external-playback/id?\(query)")!)?
            .report(listedDuration: listed, startPosition: start)
    }

    private func routingDecision(
        _ query: String,
        listed: Double? = 4_080,
        start: Double? = nil,
        completionFraction: Double = 0.85,
        selectedSource: TraktWatchProgressSource = .nuvioSync,
        scrobbleSources: [TraktWatchProgressSource] = [.trakt],
        shouldSaveNuvioSync: Bool = true
    ) -> ExternalPlaybackCallbackDecision? {
        guard let callback = ExternalPlaybackCallback.parse(
            URL(string: "nuvio-tv://external-playback/id?\(query)")!
        ) else { return nil }
        let report = callback.report(listedDuration: listed, startPosition: start)
        let positionOnlySeconds = listed == nil && callback.progress == nil && callback.duration == nil
            ? callback.position
            : nil
        return ExternalPlaybackCallbackDecision.resolve(
            report: report,
            positionOnlySeconds: positionOnlySeconds,
            startPosition: start,
            completionFraction: completionFraction,
            selectedSource: selectedSource,
            scrobbleSources: scrobbleSources,
            shouldSaveNuvioSync: shouldSaveNuvioSync
        )
    }

    func testExternalCallbackRoutesNuvioPrimaryAndOptInTrakt() throws {
        let decision = try XCTUnwrap(routingDecision(
            "position=1200",
            selectedSource: .nuvioSync,
            scrobbleSources: [.trakt],
            shouldSaveNuvioSync: true
        ))

        XCTAssertEqual(decision.outcome, .progress)
        XCTAssertTrue(decision.shouldReportRemoteProgress)
        XCTAssertTrue(decision.shouldSaveNuvioSync)
        XCTAssertFalse(decision.shouldNotifyRemoteCheckpoint)
        XCTAssertEqual(decision.position, 1_200)
        XCTAssertEqual(decision.duration, 4_080)
    }

    func testExternalCallbackRespectsTraktOnlyAndNuvioMirrorPolicy() throws {
        let traktOnly = try XCTUnwrap(routingDecision(
            "position=1200",
            selectedSource: .trakt,
            scrobbleSources: [.trakt],
            shouldSaveNuvioSync: false
        ))
        XCTAssertTrue(traktOnly.shouldReportRemoteProgress)
        XCTAssertFalse(traktOnly.shouldSaveNuvioSync)
        XCTAssertTrue(traktOnly.shouldNotifyRemoteCheckpoint)

        let mirrored = try XCTUnwrap(routingDecision(
            "position=1200",
            selectedSource: .trakt,
            scrobbleSources: [.trakt],
            shouldSaveNuvioSync: true
        ))
        XCTAssertTrue(mirrored.shouldReportRemoteProgress)
        XCTAssertTrue(mirrored.shouldSaveNuvioSync)
    }

    func testExternalCallbackIgnoresZeroProgressAndCloseAtResume() throws {
        let zero = try XCTUnwrap(routingDecision("position=0&progress=0"))
        XCTAssertEqual(zero.outcome, .ignored)
        XCTAssertFalse(zero.shouldReportRemoteProgress)

        let resumed = try XCTUnwrap(routingDecision("position=3600", start: 3_600))
        XCTAssertEqual(resumed.outcome, .ignored)
        XCTAssertFalse(resumed.shouldSaveNuvioSync)
    }

    func testExternalCallbackCompletionUsesOneCompletionRoute() throws {
        let decision = try XCTUnwrap(routingDecision("position=4150", start: 100))
        XCTAssertEqual(decision.outcome, .complete)
        XCTAssertFalse(decision.shouldReportRemoteProgress, "completion is finalized through history, not a stop scrobble")
        XCTAssertEqual(decision.providerPosition, decision.providerDuration)
        XCTAssertTrue(decision.shouldSaveNuvioSync)
    }

    func testDurationlessExternalProgressReportsPercentWithoutSavingAFakeDuration() throws {
        let decision = try XCTUnwrap(routingDecision(
            "progress=0.25",
            listed: nil,
            selectedSource: .trakt,
            scrobbleSources: [.trakt],
            shouldSaveNuvioSync: false
        ))

        XCTAssertEqual(decision.outcome, .progress)
        XCTAssertTrue(decision.shouldReportRemoteProgress)
        XCTAssertEqual(decision.providerPosition, 25)
        XCTAssertEqual(decision.providerDuration, 100)
        XCTAssertNil(decision.position)
        XCTAssertNil(decision.duration)
    }

    func testInfuseUnknownRuntimeKeepsOnlyMovedSanePosition() throws {
        let moved = try XCTUnwrap(routingDecision(
            "position=1200",
            listed: nil,
            start: 600,
            selectedSource: .nuvioSync,
            scrobbleSources: [.trakt],
            shouldSaveNuvioSync: true
        ))
        XCTAssertEqual(moved.outcome, .progress)
        XCTAssertEqual(moved.position, 1_200)
        XCTAssertNil(moved.duration)
        XCTAssertTrue(moved.shouldSaveNuvioSync)
        XCTAssertFalse(moved.shouldReportRemoteProgress, "position alone has no honest provider percentage")

        let closedAtResume = try XCTUnwrap(routingDecision("position=1200", listed: nil, start: 1_200))
        XCTAssertEqual(closedAtResume.outcome, .ignored)
        let insane = try XCTUnwrap(routingDecision("position=90000", listed: nil))
        XCTAssertEqual(insane.outcome, .ignored)
        let noProgress = try XCTUnwrap(routingDecision("", listed: nil))
        XCTAssertEqual(noProgress.outcome, .ignored)
    }

    func testInfuseRecoversOnlyAnExactEpisodeRuntimeWhenListingIsMissing() {
        let meta = NuvioMeta(id: "tt123", name: "Show", type: "series")
        let exactRecord = WatchProgressRecord(
            progressKey: "tt123_s1e3", contentId: "tt123", contentType: "series",
            videoId: "tt123:1:3", season: 1, episode: 3, position: 1_200,
            duration: 2_400, lastWatchedAt: Date()
        )
        XCTAssertEqual(
            ExternalPlaybackDuration.resolve(
                player: .infuse, plexDuration: nil, listedDuration: nil,
                meta: meta, season: 1, episode: 3, ledgerRecord: exactRecord
            ),
            2_400
        )
        XCTAssertNil(ExternalPlaybackDuration.resolve(
            player: .infuse, plexDuration: nil, listedDuration: nil,
            meta: meta, season: 1, episode: nil, ledgerRecord: exactRecord
        ))

        let anotherEpisode = WatchProgressRecord(
            progressKey: "tt123_s1e2", contentId: "tt123", contentType: "series",
            videoId: "tt123:1:2", season: 1, episode: 2, position: 1_000,
            duration: 1_800, lastWatchedAt: Date()
        )
        XCTAssertNil(ExternalPlaybackDuration.resolve(
            player: .infuse, plexDuration: nil, listedDuration: nil,
            meta: meta, season: 1, episode: 3, ledgerRecord: anotherEpisode
        ))
        XCTAssertEqual(ExternalPlaybackDuration.resolve(
            player: .infuse, plexDuration: 3_000, listedDuration: 4_080,
            meta: meta, season: 1, episode: 3, ledgerRecord: exactRecord
        ), 3_000)
        XCTAssertEqual(ExternalPlaybackDuration.resolve(
            player: .infuse, plexDuration: nil, listedDuration: 4_080,
            meta: meta, season: 1, episode: 3, ledgerRecord: exactRecord
        ), 4_080)
    }

    func testContinueWatchingCanResumeUnknownRuntimeRows() {
        let item = ContinueWatchingItem(
            meta: NuvioMeta(id: "tt123", name: "Title", type: "movie"),
            streamUrl: "https://example.com/video",
            position: 1_200,
            duration: 0,
            lastWatchedAt: Date()
        )
        XCTAssertEqual(item.resumePosition, 1_200)
    }

    func testNativePlayerKeepsItsPositionAndGivesTheRealLength() {
        // An episode listed at 68 minutes that runs 75, stopped halfway. Native
        // Player sends position and progress but no duration.
        let report = link("lastPlayedUrl=https%3A%2F%2Fhost%2Fepisode.mkv&position=2250&progress=0.5")
        XCTAssertEqual(report?.position, 2_250)
        XCTAssertEqual(report?.duration, 4_500)
        XCTAssertEqual(report?.progress, 0.5)
        XCTAssertEqual(report?.durationIsFromPlayer, true)
    }

    func testNativePlayersDocumentedExample() throws {
        let report = try XCTUnwrap(link(
            "lastPlayedUrl=https%3A%2F%2Fhost%2Fmovie.mkv&position=3612&progress=0.5237",
            listed: nil
        ))
        XCTAssertEqual(report.position, 3_612)
        XCTAssertEqual(try XCTUnwrap(report.duration), 3_612 / 0.5237, accuracy: 0.001)
    }

    func testNativePlayerPlayedToTheEnd() {
        let report = link("position=4500&progress=1")
        XCTAssertEqual(report?.progress, 1)
        XCTAssertEqual(report?.position, 4_500)
        XCTAssertEqual(report?.duration, 4_500)
    }

    func testATinyProgressKeepsTheListedRuntime() {
        // Rounded to four places, 0.49% can't give the length to the minute.
        let report = link("position=20&progress=0.0049")
        XCTAssertEqual(report?.position, 20)
        XCTAssertEqual(report?.duration, 4_080)
        XCTAssertEqual(report?.durationIsFromPlayer, false)
    }

    func testAProgressAloneUsesTheListedRuntime() {
        let report = link("progress=0.25", listed: 4_000)
        XCTAssertEqual(report?.position, 1_000)
        XCTAssertEqual(report?.duration, 4_000)
    }

    func testInfusePositionWithinTheListedRuntime() {
        let report = link("lastPlayedUrl=https%3A%2F%2Fhost%2Fepisode.mkv&position=1020")
        XCTAssertEqual(report?.progress, 0.25)
        XCTAssertEqual(report?.position, 1_020)
        XCTAssertEqual(report?.duration, 4_080)
        XCTAssertEqual(report?.durationIsFromPlayer, false)
    }

    func testInfuseJustPastTheListedRuntimeCountsAsWatched() {
        // Infuse sends only a position. This one is 70 seconds past the 68
        // listed minutes, after playing on from 20:00.
        let report = link("position=4150", start: 1_200)
        XCTAssertEqual(report?.progress, 1)
        XCTAssertEqual(report?.position, 4_150)
        XCTAssertEqual(report?.duration, 4_150)
    }

    func testFarPastTheListedRuntimeSaysNothing() {
        // A 45-minute listing for a 70-minute finale, stopped at 50:00: how
        // much is left can't be known, so it doesn't count as watched.
        XCTAssertNil(link("position=3000", listed: 2_700, start: 1_200))
    }

    func testAPlayerClosedWhereItStartedPastTheListedRuntimeSaysNothing() {
        XCTAssertNil(link("position=4150", start: 4_150))
    }

    func testAPlayerClosedWhereItStartedIsMarked() {
        // Native Player sends the start position when it closes before playing.
        XCTAssertEqual(link("position=1200&progress=0.2941", start: 1_200)?.isAtStart, true)
        XCTAssertEqual(link("position=1260&progress=0.3088", start: 1_200)?.isAtStart, false)
        XCTAssertEqual(link("position=1&progress=0.0002")?.isAtStart, true)
    }

    func testASentDurationAllowsOneSecondPastTheEnd() {
        XCTAssertEqual(link("position=101&duration=100")?.progress, 1)
        XCTAssertEqual(link("position=101&duration=100")?.position, 100)
        XCTAssertNil(link("position=102&duration=100"))
    }

    func testAPositionWithNoLengthAtAllSaysNothing() {
        XCTAssertNil(link("position=100", listed: nil))
    }

    func testTheStartPositionIsSavedAndOlderSessionsStillLoad() throws {
        let suite = "NativePlayerExternalTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = ExternalPlaybackSession(
            id: "session", meta: NuvioMeta(id: "tt123", name: "Title", type: "movie"),
            sourceURL: "https://example.com/video", season: nil, episode: nil,
            duration: 100, profileID: "a", startPosition: 42
        )
        ExternalPlaybackSessionStore.save(session, defaults: defaults)
        XCTAssertEqual(ExternalPlaybackSessionStore.load(defaults: defaults)?.startPosition, 42)

        var older = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any]
        )
        older.removeValue(forKey: "startPosition")
        let decoded = try JSONDecoder().decode(
            ExternalPlaybackSession.self, from: JSONSerialization.data(withJSONObject: older)
        )
        XCTAssertNil(decoded.startPosition)
    }
}
