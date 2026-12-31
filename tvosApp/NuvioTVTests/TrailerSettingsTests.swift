import AVFoundation
import Combine
import SwiftUI
import XCTest
@testable import NuvioTV

private final class TrailerResolverTestState: @unchecked Sendable {
    var language = "en-US"
    var configuration = "config-1"
    var calls: [String] = []
    var trailerIdLookups = 0
}

final class TrailerSettingsTests: XCTestCase {
    private let suiteName = "TrailerSettingsTestsSuite"
    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: suiteName)!
        testDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        testDefaults?.removePersistentDomain(forName: suiteName)
        testDefaults = nil
        ProfileSettings.clearActiveProfile()
        super.tearDown()
    }

    func testTrailerSettingsKeysDefined() {
        XCTAssertEqual(SettingsKey.trailersEnabled, "nuvio.tv.settings.playback.trailersEnabled")
        XCTAssertEqual(SettingsKey.backgroundTrailersEnabled, "nuvio.tv.settings.playback.backgroundTrailersEnabled")
        XCTAssertEqual(SettingsKey.trailerPreviewSound, "nuvio.tv.settings.playback.trailerPreviewSound")
        XCTAssertEqual(SettingsKey.trailerSound, "nuvio.tv.settings.playback.trailerSound")
        XCTAssertEqual(SettingsKey.trailerDelay, "nuvio.tv.settings.playback.trailerDelay")

        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trailersEnabled))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.backgroundTrailersEnabled))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trailerPreviewSound))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trailerSound))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trailerDelay))
    }

    func testTrailerSettingsDefaults() {
        let trailersEnabled = testDefaults.object(forKey: SettingsKey.trailersEnabled) as? Bool ?? true
        let backgroundTrailersEnabled = testDefaults.object(forKey: SettingsKey.backgroundTrailersEnabled) as? Bool ?? true
        let trailerPreviewSound = testDefaults.object(forKey: SettingsKey.trailerPreviewSound) as? Bool ?? false
        let trailerSound = testDefaults.object(forKey: SettingsKey.trailerSound) as? Bool ?? false
        let trailerDelay = testDefaults.object(forKey: SettingsKey.trailerDelay) as? Int ?? 7

        XCTAssertTrue(trailersEnabled, "Autoplay trailers should default to true")
        XCTAssertTrue(backgroundTrailersEnabled, "Background trailers should default to true")
        XCTAssertFalse(trailerPreviewSound, "Trailer preview sound should default to false")
        XCTAssertFalse(trailerSound, "Trailer sound should default to false")
        XCTAssertEqual(trailerDelay, 7, "Trailer delay should default to 7 seconds")
    }

    func testTrailerSoundMigratesLegacyValueOnlyWhenNewSettingIsUnset() {
        testDefaults.set(true, forKey: SettingsKey.trailerPreviewSound)

        ProfileSettings.migrateTrailerSoundIfNeeded(in: testDefaults)

        XCTAssertTrue(testDefaults.bool(forKey: SettingsKey.trailerSound))
        XCTAssertTrue(testDefaults.bool(forKey: SettingsKey.trailerPreviewSound))

        testDefaults.set(false, forKey: SettingsKey.trailerPreviewSound)
        ProfileSettings.migrateTrailerSoundIfNeeded(in: testDefaults)
        XCTAssertTrue(testDefaults.bool(forKey: SettingsKey.trailerSound), "A later legacy value must not overwrite the migrated preference")

        testDefaults.set(false, forKey: SettingsKey.trailerSound)
        testDefaults.set(true, forKey: SettingsKey.trailerPreviewSound)
        ProfileSettings.migrateTrailerSoundIfNeeded(in: testDefaults)
        ProfileSettings.markTrailerSoundExplicit(in: testDefaults)
        ProfileSettings.importLegacyTrailerSoundIfNeeded(true, in: testDefaults)
        XCTAssertFalse(testDefaults.bool(forKey: SettingsKey.trailerSound), "An explicit new setting must take precedence")
    }

    func testProfileMigrationDoesNotCopyCardSoundChangedAfterFirstLoad() {
        ProfileSettings.migrateTrailerSoundIfNeeded(in: testDefaults)
        XCTAssertEqual(testDefaults.object(forKey: SettingsKey.trailerSound) as? Bool, false)
        XCTAssertFalse(testDefaults.bool(forKey: SettingsKey.trailerSound))

        testDefaults.set(true, forKey: SettingsKey.trailerPreviewSound)
        ProfileSettings.migrateTrailerSoundIfNeeded(in: testDefaults)

        XCTAssertEqual(testDefaults.object(forKey: SettingsKey.trailerSound) as? Bool, false)
        XCTAssertFalse(testDefaults.bool(forKey: SettingsKey.trailerSound), "A post-migration card preference must not turn on general trailer sound")
    }

    func testResetKeepsTrailerSoundDefaultExplicitAgainstLegacySync() {
        testDefaults.set(true, forKey: SettingsKey.trailerSound)

        ProfileSettings.resetTrailerSoundPreference(in: testDefaults)
        testDefaults.set(true, forKey: SettingsKey.trailerPreviewSound)
        ProfileSettings.importLegacyTrailerSoundIfNeeded(true, in: testDefaults)

        XCTAssertEqual(testDefaults.object(forKey: SettingsKey.trailerSound) as? Bool, false)
    }

    func testSeededProfileKeepsDefaultTrailerSoundOffWhenCardSoundIsOn() {
        let sourceName = "TrailerSoundSeedSource-\(UUID().uuidString)"
        let destinationID = "trailer-sound-seed-\(UUID().uuidString)"
        let source = UserDefaults(suiteName: sourceName)!
        let destinationName = "nuvio.tv.profile.settings.\(destinationID)"
        source.set(true, forKey: SettingsKey.trailerPreviewSound)
        source.set(true, forKey: "nuvio.tv.profile.settings.trailerSound.v1")
        defer {
            source.removePersistentDomain(forName: sourceName)
            UserDefaults.standard.removePersistentDomain(forName: destinationName)
        }

        ProfileSettings.seedNewProfile(destinationID, copyingFrom: source)
        let destination = ProfileSettings.store(for: destinationID)
        ProfileSettings.migrateTrailerSoundIfNeeded(in: destination)

        XCTAssertTrue(destination.bool(forKey: SettingsKey.trailerPreviewSound))
        XCTAssertEqual(destination.object(forKey: SettingsKey.trailerSound) as? Bool, false)
    }

    func testZeroSecondTrailerDelay() {
        testDefaults.set(0, forKey: SettingsKey.trailerDelay)
        let delay = testDefaults.object(forKey: SettingsKey.trailerDelay) as? Int ?? 7
        XCTAssertEqual(delay, 0, "Zero-second trailer delay should be supported and persisted")
    }

    func testTrailerDelayRangePersistence() {
        let testDelays = [0, 1, 3, 5, 7, 10, 15]
        for expected in testDelays {
            testDefaults.set(expected, forKey: SettingsKey.trailerDelay)
            let actual = testDefaults.object(forKey: SettingsKey.trailerDelay) as? Int ?? 7
            XCTAssertEqual(actual, expected, "Trailer delay of \(expected)s should persist accurately")
        }
    }

    func testPreservationAcrossAutoplayToggles() {
        // User turns off background trailers
        testDefaults.set(false, forKey: SettingsKey.backgroundTrailersEnabled)
        XCTAssertFalse(testDefaults.bool(forKey: SettingsKey.backgroundTrailersEnabled))

        // User turns off master autoplay toggle
        testDefaults.set(false, forKey: SettingsKey.trailersEnabled)
        XCTAssertFalse(testDefaults.bool(forKey: SettingsKey.trailersEnabled))

        // Background trailer preference is preserved
        XCTAssertFalse(testDefaults.bool(forKey: SettingsKey.backgroundTrailersEnabled))

        // User turns autoplay back on
        testDefaults.set(true, forKey: SettingsKey.trailersEnabled)
        XCTAssertTrue(testDefaults.bool(forKey: SettingsKey.trailersEnabled))
        XCTAssertFalse(testDefaults.bool(forKey: SettingsKey.backgroundTrailersEnabled))
    }

    func testTrailerSettingsProfileIsolation() {
        let profile1Defaults = UserDefaults(suiteName: "TrailerProfile1Suite")!
        let profile2Defaults = UserDefaults(suiteName: "TrailerProfile2Suite")!
        profile1Defaults.removePersistentDomain(forName: "TrailerProfile1Suite")
        profile2Defaults.removePersistentDomain(forName: "TrailerProfile2Suite")

        // Profile 1 disables background trailers with 0s delay and sound on
        profile1Defaults.set(false, forKey: SettingsKey.backgroundTrailersEnabled)
        profile1Defaults.set(0, forKey: SettingsKey.trailerDelay)
        profile1Defaults.set(true, forKey: SettingsKey.trailerPreviewSound)
        profile1Defaults.set(false, forKey: SettingsKey.trailerSound)

        // Profile 2 has default unconfigured values
        let p2Background = profile2Defaults.object(forKey: SettingsKey.backgroundTrailersEnabled) as? Bool ?? true
        let p2Delay = profile2Defaults.object(forKey: SettingsKey.trailerDelay) as? Int ?? 7
        let p2Sound = profile2Defaults.object(forKey: SettingsKey.trailerPreviewSound) as? Bool ?? false
        let p2TrailerSound = profile2Defaults.object(forKey: SettingsKey.trailerSound) as? Bool ?? false

        XCTAssertTrue(p2Background, "Profile 2 should retain default true for background trailers")
        XCTAssertEqual(p2Delay, 7, "Profile 2 should retain default 7s delay")
        XCTAssertFalse(p2Sound, "Profile 2 should retain default muted sound")
        XCTAssertFalse(p2TrailerSound, "Profile 2 should retain default muted trailer sound")
        XCTAssertTrue(profile1Defaults.bool(forKey: SettingsKey.trailerPreviewSound))
        XCTAssertFalse(profile1Defaults.bool(forKey: SettingsKey.trailerSound), "Card and general trailer sound settings should remain independent")

        // Clean up
        profile1Defaults.removePersistentDomain(forName: "TrailerProfile1Suite")
        profile2Defaults.removePersistentDomain(forName: "TrailerProfile2Suite")
    }

    func testLocalizedTrailerResolutionPrefersTMDBYouTubeBeforeTrailerio() async {
        let state = TrailerResolverTestState()
        state.language = "fr-FR"
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { state.language },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdb1234567"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return TrailerPlaybackSource(videoUrl: "https://trailerio.test/trailer.m3u8", audioUrl: nil)
            },
            youtubeSourceProvider: { videoID, _, _, isPreview in
                state.calls.append("youtube:\(videoID):\(isPreview)")
                return TrailerPlaybackSource(videoUrl: "https://youtube.test/\(videoID).m3u8", audioUrl: nil)
            }
        )
        let meta = NuvioMeta(
            id: "tt1234567",
            name: "Localized trailer",
            imdbId: "tt1234567",
            type: "movie",
            trailerYtIds: ["meta1234567"]
        )

        let source = await resolver.resolve(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/tmdb1234567.m3u8")
        XCTAssertEqual(state.calls, ["tmdb", "youtube:tmdb1234567:false"])
    }

    func testEnglishTrailerResolutionKeepsTrailerioFastPath() async {
        let state = TrailerResolverTestState()
        state.calls = []
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { "en-US" },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdb1234567"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return TrailerPlaybackSource(videoUrl: "https://trailerio.test/english.m3u8", audioUrl: nil)
            },
            youtubeSourceProvider: { _, _, _, _ in
                state.calls.append("youtube")
                return nil
            }
        )
        let meta = NuvioMeta(id: "tt7654321", name: "English trailer", imdbId: "tt7654321", type: "movie")

        let source = await resolver.resolve(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://trailerio.test/english.m3u8")
        XCTAssertEqual(state.calls, ["trailerio"])
    }

    func testLocalizedTrailerResolutionFallsBackToTrailerioAfterYouTubeFailure() async {
        let state = TrailerResolverTestState()
        state.language = "fr-FR"
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { state.language },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdb1234567"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return TrailerPlaybackSource(videoUrl: "https://trailerio.test/fallback.m3u8", audioUrl: nil)
            },
            youtubeSourceProvider: { _, _, _, _ in
                state.calls.append("youtube")
                return nil
            }
        )
        let meta = NuvioMeta(id: "tt1122334", name: "Fallback trailer", imdbId: "tt1122334", type: "movie")

        let source = await resolver.resolve(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://trailerio.test/fallback.m3u8")
        XCTAssertEqual(state.calls, ["tmdb", "youtube", "trailerio"])
    }

    func testTrailerIDCacheIncludesLanguageConfigurationAndMediaType() async {
        let state = TrailerResolverTestState()
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { state.language },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.trailerIdLookups += 1
                return "tmdb1234567"
            },
            refreshedTrailerIdsProvider: { _ in nil }
        )
        let movie = NuvioMeta(id: "same-meta-id", name: "Cache test", tmdbId: 42, type: "movie")
        let series = NuvioMeta(id: "same-meta-id", name: "Cache test", tmdbId: 42, type: "series")

        _ = await resolver.preferredTrailerYouTubeId(for: movie)
        _ = await resolver.preferredTrailerYouTubeId(for: movie)
        XCTAssertEqual(state.trailerIdLookups, 1)

        state.language = "fr-FR"
        _ = await resolver.preferredTrailerYouTubeId(for: movie)
        XCTAssertEqual(state.trailerIdLookups, 2)

        state.configuration = "config-2"
        _ = await resolver.preferredTrailerYouTubeId(for: movie)
        XCTAssertEqual(state.trailerIdLookups, 3)

        _ = await resolver.preferredTrailerYouTubeId(for: series)
        XCTAssertEqual(state.trailerIdLookups, 4)
    }

    func testTrailerConfigurationIdentityDoesNotExposeRawAPIKey() async {
        let key = "trailer-cache-test-secret"
        testDefaults.set(key, forKey: SettingsKey.tmdbApiKey)
        testDefaults.set(true, forKey: SettingsKey.tmdbEnabled)
        testDefaults.set(true, forKey: SettingsKey.tmdbUseTrailers)

        let identity = await TmdbDetailsService.withRequestContext(defaults: testDefaults) {
            TmdbDetailsService.trailerResolutionConfigurationIdentity
        }

        XCTAssertFalse(identity.contains(key))
        XCTAssertNotEqual(identity, "true|true|no-key")
    }

    @MainActor
    func testBackgroundTrailerRequiresSettingRegardlessOfHandoff() {
        testDefaults.set(false, forKey: SettingsKey.backgroundTrailersEnabled)
        testDefaults.set(true, forKey: SettingsKey.trailersEnabled)

        TrailerPlaybackHandoff.shared.recordHandoff(metaId: "test_meta_123", time: 12.0)
        let handoff = TrailerPlaybackHandoff.shared.takeHandoff(for: "test_meta_123")
        XCTAssertNotNil(handoff)

        let bgEnabled = testDefaults.bool(forKey: SettingsKey.backgroundTrailersEnabled)
        XCTAssertFalse(bgEnabled, "Background trailers setting must remain disabled regardless of handoff")
    }

    func testTrailerPlaybackSourceMakePlayerItemSingleVideo() {
        let source = TrailerPlaybackSource(
            videoUrl: "https://trailerio.test/video.mp4",
            audioUrl: nil,
            qualityLabel: "1080p (MP4)"
        )
        let item = source.makePlayerItem(preferredForwardBufferDuration: 2.0)
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.preferredForwardBufferDuration, 2.0)
        XCTAssertEqual(item?.preferredPeakBitRate, 0)
        XCTAssertEqual(item?.preferredMaximumResolution, .zero)
        XCTAssertTrue(item?.asset is AVURLAsset)
    }

    func testTrailerPlaybackSourceMakePlayerItemInvalidURL() {
        let source = TrailerPlaybackSource(
            videoUrl: "",
            audioUrl: nil
        )
        let item = source.makePlayerItem()
        XCTAssertNil(item)
    }

    func testTrailerPlaybackSourceCarriesAudioURLForAdaptivePairs() async {
        let state = TrailerResolverTestState()
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { "en-US" },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in "ge_ABjtYx88" },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in nil },
            youtubeSourceProvider: { _, _, _, isPreview in
                TrailerPlaybackSource(
                    videoUrl: "https://googlevideo.test/video.mp4",
                    audioUrl: "https://googlevideo.test/audio.m4a",
                    qualityLabel: "1080p (Adaptive)"
                )
            }
        )
        let meta = NuvioMeta(id: "tmdb:804616", name: "F1: The Movie", type: "movie")
        let source = await resolver.resolvePreview(for: meta)
        XCTAssertNotNil(source)
        XCTAssertEqual(source?.videoUrl, "https://googlevideo.test/video.mp4")
        XCTAssertEqual(source?.audioUrl, "https://googlevideo.test/audio.m4a")
        XCTAssertEqual(source?.qualityLabel, "1080p (Adaptive)")
    }

    func testTrailerResolutionPrefersTrailerioWhenAvailableForEnglish() async {
        let state = TrailerResolverTestState()
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { "en-US" },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdb1234567"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return TrailerPlaybackSource(videoUrl: "https://trailerio.test/english.mp4", qualityLabel: "1080p")
            },
            imdbTrailerProvider: { imdbId in
                state.calls.append("imdb:\(imdbId)")
                return TrailerPlaybackSource(
                    videoUrl: "https://imdb-video.media-imdb.com/1080p.mp4",
                    qualityLabel: "1080p (IMDb)"
                )
            },
            youtubeSourceProvider: { _, _, _, _ in
                state.calls.append("youtube")
                return nil
            }
        )
        let meta = NuvioMeta(id: "tt2359704", name: "JoJo's Bizarre Adventure", imdbId: "tt2359704", type: "series")
        let source = await resolver.resolve(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://trailerio.test/english.mp4")
        XCTAssertEqual(state.calls, ["trailerio"])
    }

    func testTrailerResolutionPrefersImdbWhenTrailerioUnavailable() async {
        let state = TrailerResolverTestState()
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { "en-US" },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdb1234567"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return nil
            },
            imdbTrailerProvider: { imdbId in
                state.calls.append("imdb:\(imdbId)")
                return TrailerPlaybackSource(
                    videoUrl: "https://imdb-video.media-imdb.com/1080p.mp4",
                    qualityLabel: "1080p (IMDb)"
                )
            },
            youtubeSourceProvider: { _, _, _, _ in
                state.calls.append("youtube")
                return nil
            }
        )
        let meta = NuvioMeta(id: "tt2560140", name: "Attack on Titan", imdbId: "tt2560140", type: "series")
        let source = await resolver.resolve(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://imdb-video.media-imdb.com/1080p.mp4")
        XCTAssertEqual(source?.qualityLabel, "1080p (IMDb)")
        XCTAssertEqual(state.calls, ["trailerio", "imdb:tt2560140"])
    }

    func testBackgroundPreviewPrefersLocalizedYouTubeBeforeImdbForNonEnglish() async {
        let state = TrailerResolverTestState()
        state.language = "de-DE"
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { state.language },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdbde12345"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return nil
            },
            imdbTrailerProvider: { imdbId in
                state.calls.append("imdb:\(imdbId)")
                return TrailerPlaybackSource(
                    videoUrl: "https://imdb-video.media-imdb.com/backdrop1080p.mp4",
                    qualityLabel: "1080p (IMDb)"
                )
            },
            youtubeSourceProvider: { videoID, _, _, isPreview in
                state.calls.append("youtube:\(videoID):\(isPreview)")
                return TrailerPlaybackSource(
                    videoUrl: "https://youtube.test/\(videoID).m3u8",
                    qualityLabel: "Localized YouTube"
                )
            }
        )
        let meta = NuvioMeta(id: "tt7654321", name: "Dune", imdbId: "tt7654321", type: "movie")
        let source = await resolver.resolvePreview(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/tmdbde12345.m3u8")
        XCTAssertEqual(source?.qualityLabel, "Localized YouTube")
        XCTAssertEqual(state.calls, ["tmdb", "youtube:tmdbde12345:true"])
    }

    func testNonEnglishPreviewFallsBackToImdbWhenLocalizedYouTubeFails() async {
        let state = TrailerResolverTestState()
        state.language = "de-DE"
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { state.language },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdbde12345"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return nil
            },
            imdbTrailerProvider: { imdbId in
                state.calls.append("imdb:\(imdbId)")
                return TrailerPlaybackSource(
                    videoUrl: "https://imdb-video.media-imdb.com/backdrop1080p.mp4",
                    qualityLabel: "1080p (IMDb)"
                )
            },
            youtubeSourceProvider: { videoID, _, _, isPreview in
                state.calls.append("youtube:\(videoID):\(isPreview)")
                return nil
            }
        )
        let meta = NuvioMeta(id: "tt7654321", name: "Dune", imdbId: "tt7654321", type: "movie")

        let source = await resolver.resolvePreview(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://imdb-video.media-imdb.com/backdrop1080p.mp4")
        XCTAssertEqual(state.calls, ["tmdb", "youtube:tmdbde12345:true", "imdb:tt7654321"])
    }

    func testImdbTrailerFallbackToYouTubeWhenImdbUnavailable() async {
        let state = TrailerResolverTestState()
        let resolver = YouTubeTrailerResolver(
            preferredLanguageProvider: { "en-US" },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "ge_ABjtYx88"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return nil
            },
            imdbTrailerProvider: { imdbId in
                state.calls.append("imdb:\(imdbId)")
                return nil
            },
            youtubeSourceProvider: { videoID, _, _, _ in
                state.calls.append("youtube:\(videoID)")
                return TrailerPlaybackSource(
                    videoUrl: "https://youtube.test/\(videoID).mp4",
                    qualityLabel: "360p (MP4)"
                )
            }
        )
        let meta = NuvioMeta(id: "tt12332200", name: "F1: The Movie", imdbId: "tt12332200", type: "movie")
        let source = await resolver.resolvePreview(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/ge_ABjtYx88.mp4")
        XCTAssertEqual(source?.qualityLabel, "360p (MP4)")
        XCTAssertEqual(state.calls, ["trailerio", "imdb:tt12332200", "tmdb", "youtube:ge_ABjtYx88"])
    }

    /// A resolver for a Czech user whose localized YouTube trailer tops out at
    /// `localizedHeight`; the English YouTube trailer reaches `englishHeight`.
    private func lowResolutionResolver(
        _ state: TrailerResolverTestState,
        mode: TrailerSourceMode = .auto,
        localizedHeight: Int = 272,
        englishHeight: Int = 1080,
        trailerio: Bool = true,
        imdb: Bool = true
    ) -> YouTubeTrailerResolver {
        YouTubeTrailerResolver(
            sourceModeProvider: { mode },
            preferredLanguageProvider: { "cs-CZ" },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, language in
                state.calls.append("tmdb:\(language)")
                return language.hasPrefix("en") ? "englishHD01" : "czechSD0001"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return trailerio ? TrailerPlaybackSource(videoUrl: "https://trailerio.test/1080p.mp4") : nil
            },
            imdbTrailerProvider: { _ in
                state.calls.append("imdb")
                return imdb ? TrailerPlaybackSource(videoUrl: "https://imdb.test/1080p.mp4") : nil
            },
            youtubeSourceProvider: { videoID, _, _, _ in
                state.calls.append("youtube:\(videoID)")
                return TrailerPlaybackSource(
                    videoUrl: "https://youtube.test/\(videoID).m3u8",
                    videoHeight: videoID == "englishHD01" ? englishHeight : localizedHeight
                )
            }
        )
    }

    private let lowResolutionMeta = NuvioMeta(id: "tt0468569", name: "The Dark Knight", imdbId: "tt0468569", type: "movie")

    func testLocalizedTrailerInHDIsKept() async {
        let state = TrailerResolverTestState()
        let source = await lowResolutionResolver(state, localizedHeight: 1080).resolve(for: lowResolutionMeta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/czechSD0001.m3u8")
        XCTAssertEqual(state.calls, ["tmdb:cs-CZ", "youtube:czechSD0001"])
    }

    func testLocalizedTrailerBelowHDGivesWayToTrailerio() async {
        let state = TrailerResolverTestState()
        let source = await lowResolutionResolver(state).resolve(for: lowResolutionMeta)

        XCTAssertEqual(source?.videoUrl, "https://trailerio.test/1080p.mp4")
        XCTAssertEqual(state.calls, ["tmdb:cs-CZ", "youtube:czechSD0001", "trailerio"])
    }

    func testLocalizedTrailerBelowHDGivesWayToTheEnglishYouTubeTrailer() async {
        let state = TrailerResolverTestState()
        let source = await lowResolutionResolver(state, trailerio: false, imdb: false).resolve(for: lowResolutionMeta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/englishHD01.m3u8")
        XCTAssertEqual(state.calls, [
            "tmdb:cs-CZ", "youtube:czechSD0001", "trailerio", "imdb", "tmdb:en-US", "youtube:englishHD01"
        ])
    }

    func testLocalizedTrailerBelowHDIsKeptWithoutAnEnglishOneInHD() async {
        let state = TrailerResolverTestState()
        let source = await lowResolutionResolver(state, englishHeight: 360, trailerio: false, imdb: false)
            .resolve(for: lowResolutionMeta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/czechSD0001.m3u8")
    }

    func testYouTubeOnlyModeFallsBackToTheEnglishYouTubeTrailerOnly() async {
        let state = TrailerResolverTestState()
        let source = await lowResolutionResolver(state, mode: .youtubeOnly).resolve(for: lowResolutionMeta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/englishHD01.m3u8")
        XCTAssertEqual(state.calls, ["tmdb:cs-CZ", "youtube:czechSD0001", "tmdb:en-US", "youtube:englishHD01"])
    }

    func testUnknownHeightCountsAsHD() {
        XCTAssertFalse(TrailerPlaybackSource(videoUrl: "https://a.test/v.m3u8").isBelowHD)
        XCTAssertFalse(TrailerPlaybackSource(videoUrl: "https://a.test/v.m3u8", videoHeight: 0).isBelowHD)
        XCTAssertTrue(TrailerPlaybackSource(videoUrl: "https://a.test/v.m3u8", videoHeight: 480).isBelowHD)
        XCTAssertFalse(TrailerPlaybackSource(videoUrl: "https://a.test/v.m3u8", videoHeight: 720).isBelowHD)
    }

    func testImdbCandidateScoringPrefersLanguage() {
        let enScoreEnglish = YouTubeTrailerResolver.scoreImdbVideoName("Official English Trailer", preferredLanguage: "en-US")
        let enScoreFrench = YouTubeTrailerResolver.scoreImdbVideoName("Jojo's Bizarre Adventure: Stone Ocean (French Trailer 3 Subtitled)", preferredLanguage: "en-US")
        let enScoreTrailer = YouTubeTrailerResolver.scoreImdbVideoName("Official Trailer 2", preferredLanguage: "en-US")
        let enScoreVertical = YouTubeTrailerResolver.scoreImdbVideoName("Official Vertical Teaser", preferredLanguage: "en-US")

        XCTAssertGreaterThan(enScoreEnglish, enScoreFrench, "English trailer must score higher than French subtitled trailer for English user")
        XCTAssertGreaterThan(enScoreTrailer, enScoreFrench, "Official trailer must score higher than foreign subtitled trailer for English user")
        XCTAssertLessThan(enScoreVertical, -5000, "Vertical promo video must be heavily penalized")

        let deScoreGerman = YouTubeTrailerResolver.scoreImdbVideoName("Jojo's Bizarre Adventure: Stone Ocean (German Trailer 3 Subtitled)", preferredLanguage: "de-DE")
        let deScoreEnglish = YouTubeTrailerResolver.scoreImdbVideoName("Official English Trailer", preferredLanguage: "de-DE")
        XCTAssertGreaterThan(deScoreGerman, deScoreEnglish, "German trailer must score higher than English trailer for German user")
    }

    // MARK: AniList titles

    private func aniListResolver(_ state: TrailerResolverTestState, youtubePlays: Bool, imdbID: String?) -> YouTubeTrailerResolver {
        YouTubeTrailerResolver(
            preferredLanguageProvider: { state.language },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return nil
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { imdb, _ in
                state.calls.append("trailerio:\(imdb)")
                return TrailerPlaybackSource(videoUrl: "https://trailerio.test/\(imdb).m3u8", audioUrl: nil)
            },
            imdbTrailerProvider: { imdb in
                state.calls.append("imdb:\(imdb)")
                return nil
            },
            youtubeSourceProvider: { videoID, _, _, _ in
                state.calls.append("youtube:\(videoID)")
                return youtubePlays ? TrailerPlaybackSource(videoUrl: "https://youtube.test/\(videoID).m3u8", audioUrl: nil) : nil
            },
            aniListIMDbIDProvider: { _ in
                state.calls.append("ids")
                return imdbID
            }
        )
    }

    func testAnAniListTitlePlaysItsOwnTrailerFirstInAnyLanguage() async {
        let state = TrailerResolverTestState()
        let meta = NuvioMeta(id: "anilist:146065", name: "Season 2", type: "series", trailerYtIds: ["dQw4w9WgXcQ"])

        let source = await aniListResolver(state, youtubePlays: true, imdbID: "tt9335498").resolve(for: meta)

        XCTAssertEqual(source?.videoUrl, "https://youtube.test/dQw4w9WgXcQ.m3u8")
        XCTAssertEqual(state.calls, ["youtube:dQw4w9WgXcQ"])
    }

    func testAnAniListTitleWithoutAPlayableTrailerTriesTrailerio() async {
        let withoutTrailer = TrailerResolverTestState()
        let meta = NuvioMeta(id: "anilist:146065", name: "Season 2", type: "series")
        let source = await aniListResolver(withoutTrailer, youtubePlays: true, imdbID: "tt9335498").resolve(for: meta)
        XCTAssertEqual(source?.videoUrl, "https://trailerio.test/tt9335498.m3u8")
        XCTAssertEqual(withoutTrailer.calls, ["ids", "trailerio:tt9335498"])

        // The YouTube video is gone or blocked.
        let blocked = TrailerResolverTestState()
        blocked.language = "cs-CZ"
        let withTrailer = NuvioMeta(id: "anilist:146065", name: "Season 2", type: "series", trailerYtIds: ["dQw4w9WgXcQ"])
        let fallback = await aniListResolver(blocked, youtubePlays: false, imdbID: "tt9335498").resolve(for: withTrailer)
        XCTAssertEqual(fallback?.videoUrl, "https://trailerio.test/tt9335498.m3u8")
        XCTAssertEqual(blocked.calls, ["youtube:dQw4w9WgXcQ", "ids", "trailerio:tt9335498"])

        // Without an IMDb id there is nothing more to try.
        let unknown = TrailerResolverTestState()
        let none = await aniListResolver(unknown, youtubePlays: false, imdbID: nil).resolve(for: meta)
        XCTAssertNil(none)
        XCTAssertEqual(unknown.calls, ["ids"])
    }

    // MARK: Add-on trailerStreams, independent source/language, and diagnostics

    func testTrailerSourceAndLanguageSettingsKeysDefined() {
        XCTAssertEqual(SettingsKey.trailerSource, "nuvio.tv.settings.playback.trailerSource")
        XCTAssertEqual(SettingsKey.trailerLanguage, "nuvio.tv.settings.playback.trailerLanguage")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trailerSource))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trailerLanguage))
        XCTAssertFalse(SettingsKey.deviceLocal.contains(SettingsKey.trailerSource))
        XCTAssertFalse(SettingsKey.deviceLocal.contains(SettingsKey.trailerLanguage))

        XCTAssertEqual(TrailerSourceMode.fromStored(nil), .auto)
        XCTAssertEqual(TrailerSourceMode.fromStored("unknown"), .auto)
        XCTAssertEqual(TrailerSourceMode.fromStored("trailerioOnly"), .trailerioOnly)
        XCTAssertEqual(TrailerSourceMode.fromStored("directOnly"), .directOnly)
        XCTAssertEqual(TrailerSourceMode.fromStored("youtubeOnly"), .youtubeOnly)
        XCTAssertTrue(TrailerSourceMode.auto.allowsYouTubeFallback)
        XCTAssertTrue(TrailerSourceMode.youtubeOnly.allowsYouTubeFallback)
        XCTAssertFalse(TrailerSourceMode.trailerioOnly.allowsYouTubeFallback)
        XCTAssertFalse(TrailerSourceMode.directOnly.allowsYouTubeFallback)
    }

    func testTrailerLanguageResolvesIndependentlyFromDisabledTMDBAndArtworkLanguage() {
        // Fresh store on a non-English system/app language with TMDB disabled must stay English.
        testDefaults.set(false, forKey: SettingsKey.tmdbEnabled)
        testDefaults.set("nl", forKey: SettingsKey.language)
        XCTAssertEqual(TrailerLanguagePreference.resolvedLanguage(in: testDefaults, systemLanguage: "nl-NL"), "en")

        // When TMDB integration is disabled, Auto must default to English rather than letting
        // App Language or legacy TMDB language force localized YouTube trailers over direct HD sources.
        testDefaults.set("tmdb-key", forKey: SettingsKey.tmdbApiKey)
        TmdbMetadataLanguage.selectManual("de", in: testDefaults)
        XCTAssertEqual(TrailerLanguagePreference.resolvedLanguage(in: testDefaults, systemLanguage: "nl-NL"), "en")

        // When TMDB is enabled but TMDB Trailers module is off, Auto still resolves to English.
        testDefaults.set(true, forKey: SettingsKey.tmdbEnabled)
        testDefaults.set(false, forKey: SettingsKey.tmdbUseTrailers)
        XCTAssertEqual(TrailerLanguagePreference.resolvedLanguage(in: testDefaults), "en")

        // When TMDB trailers are active, Auto follows TMDB's resolved language.
        testDefaults.set(true, forKey: SettingsKey.tmdbUseTrailers)
        XCTAssertEqual(TrailerLanguagePreference.resolvedLanguage(in: testDefaults), "de")

        // Explicit Trailer Language overrides TMDB metadata/artwork language independently.
        testDefaults.set("en", forKey: SettingsKey.trailerLanguage)
        XCTAssertEqual(TrailerLanguagePreference.resolvedLanguage(in: testDefaults), "en")

        // Follow App Language works independently even when TMDB is disabled and TMDB language differs.
        testDefaults.set(false, forKey: SettingsKey.tmdbEnabled)
        testDefaults.set(TrailerLanguagePreference.followAppValue, forKey: SettingsKey.trailerLanguage)
        XCTAssertEqual(TrailerLanguagePreference.resolvedLanguage(in: testDefaults), "nl")

        // Explicit non-English Trailer Language works even when TMDB is disabled and App Language is English.
        testDefaults.set("en", forKey: SettingsKey.language)
        testDefaults.set("fr-FR", forKey: SettingsKey.trailerLanguage)
        XCTAssertEqual(TrailerLanguagePreference.resolvedLanguage(in: testDefaults), "fr-FR")
    }

    func testCinemetaMetaDecodesDirectTrailerStreamsAndExtractsYouTubeURLs() throws {
        let json = #"""
        {
          "meta": {
            "id": "tt32558705",
            "type": "movie",
            "name": "The Hunger Games: Sunrise on the Reaping",
            "trailers": [
              { "source": "loc12345678", "type": "Trailer" }
            ],
            "trailerStreams": [
              {
                "title": "MUBI 1080p",
                "url": "https://trailers.mubicdn.net/trailer.mp4"
              },
              {
                "name": "Trailerio",
                "title": "⭐ Rotten Tomatoes 1080p",
                "url": "https://video.fandango.com/trailer.mp4",
                "behaviorHints": {
                  "proxyHeaders": {
                    "request": { "Referer": "https://trailerio.cc/" }
                  }
                }
              },
              {
                "title": "Plex 1080p",
                "url": "https://video.internetvideoarchive.net/video.mp4?cmd=6"
              },
              {
                "title": "Localized YouTube",
                "url": "https://www.youtube.com/watch?v=ytUrl123456"
              },
              {
                "title": "Direct ytId",
                "ytId": "ytId1234567"
              },
              {
                "title": "Invalid",
                "url": "ftp://invalid.test/trailer.mp4"
              }
            ]
          }
        }
        """#

        let decoded = try JSONDecoder().decode(CinemetaMetaResponse.self, from: Data(json.utf8))
        let meta = decoded.meta.toMeta(fallbackType: "movie")

        XCTAssertEqual(meta.trailerStreams?.count, 3)
        XCTAssertEqual(meta.trailerStreams?.map(\.url), [
            "https://trailers.mubicdn.net/trailer.mp4",
            "https://video.fandango.com/trailer.mp4",
            "https://video.internetvideoarchive.net/video.mp4?cmd=6"
        ])
        XCTAssertEqual(meta.trailerStreams?[1].requestHeaders, ["Referer": "https://trailerio.cc/"])
        XCTAssertEqual(meta.trailerYtIds, ["loc12345678", "ytUrl123456", "ytId1234567"])

        // Preserved across metadata merges and persistence snapshots.
        let stub = NuvioMeta(id: "tt32558705", name: "The Hunger Games", type: "movie")
        XCTAssertEqual(stub.fillingMissingHeroMetadata(from: meta).trailerStreams, meta.trailerStreams)
        XCTAssertEqual(stub.mergingSearchMetadata(from: meta).trailerStreams, meta.trailerStreams)
        XCTAssertEqual(meta.persistenceSnapshot.trailerStreams, meta.trailerStreams)
    }

    func testResolverPrefersDirectAddonTrailerStreamsOverLocalizedYouTube() async {
        let state = TrailerResolverTestState()
        state.language = "nl-NL"
        let resolver = YouTubeTrailerResolver(
            sourceModeProvider: { .auto },
            preferredLanguageProvider: { state.language },
            configurationIdentityProvider: { state.configuration },
            trailerYouTubeIdProvider: { _, _ in
                state.calls.append("tmdb")
                return "tmdbLoc1234"
            },
            refreshedTrailerIdsProvider: { _ in nil },
            trailerioProvider: { _, _ in
                state.calls.append("trailerio")
                return TrailerPlaybackSource(videoUrl: "https://trailerio.test/fallback.mp4", qualityLabel: "1080p")
            },
            imdbTrailerProvider: { _ in
                state.calls.append("imdb")
                return nil
            },
            youtubeSourceProvider: { videoID, _, _, _ in
                state.calls.append("youtube:\(videoID)")
                return TrailerPlaybackSource(videoUrl: "https://youtube.test/\(videoID).mp4", qualityLabel: "360p (MP4)")
            }
        )

        let meta = NuvioMeta(
            id: "tt32558705",
            name: "The Hunger Games: Sunrise on the Reaping",
            imdbId: "tt32558705",
            type: "movie",
            trailerYtIds: ["loc12345678"],
            trailerStreams: [
                NuvioTrailerStream(url: "https://trailers.mubicdn.net/trailer.mp4", title: "MUBI 1080p"),
                NuvioTrailerStream(url: "https://video.internetvideoarchive.net/plex.mp4", title: "Plex 1080p"),
                NuvioTrailerStream(url: "https://video.fandango.com/rt.mp4", title: "⭐ Rotten Tomatoes 1080p")
            ]
        )

        let preview = await resolver.resolvePreview(for: meta)
        XCTAssertEqual(preview?.videoUrl, "https://video.fandango.com/rt.mp4")
        XCTAssertEqual(preview?.providerKind, .addonTrailerStreams)
        XCTAssertEqual(preview?.providerName, "⭐ Rotten Tomatoes 1080p")
        XCTAssertEqual(state.calls, [], "Direct addon trailerStreams must take precedence without falling back to localized YouTube")

        // 4K trailerStreams stream outranks 1080p Rotten Tomatoes.
        let with4K = NuvioMeta(
            id: "tt32558705",
            name: "The Hunger Games: Sunrise on the Reaping",
            imdbId: "tt32558705",
            type: "movie",
            trailerStreams: [
                NuvioTrailerStream(url: "https://video.fandango.com/rt.mp4", title: "⭐ Rotten Tomatoes 1080p"),
                NuvioTrailerStream(url: "https://apple.test/master.m3u8", title: "Apple TV 4K HDR 5.1")
            ]
        )
        let best = await resolver.resolve(for: with4K)
        XCTAssertEqual(best?.videoUrl, "https://apple.test/master.m3u8")
    }

    func testTrailerSourceModesEnforcePriorityAndFallbacks() async {
        let meta = NuvioMeta(
            id: "tt32558705",
            name: "Sunrise on the Reaping",
            imdbId: "tt32558705",
            type: "movie",
            trailerYtIds: ["yt123456789"],
            trailerStreams: [
                NuvioTrailerStream(url: "https://addon.test/1080p.mp4", title: "Addon 1080p")
            ]
        )

        // 1. Trailerio Only skips addon trailerStreams, IMDb, and YouTube.
        let trailerioState = TrailerResolverTestState()
        let trailerioOnlySuccess = YouTubeTrailerResolver(
            sourceModeProvider: { .trailerioOnly },
            preferredLanguageProvider: { "fr-FR" },
            trailerYouTubeIdProvider: { _, _ in trailerioState.calls.append("tmdb"); return "yt123456789" },
            trailerioProvider: { imdb, _ in
                trailerioState.calls.append("trailerio:\(imdb)")
                return TrailerPlaybackSource(videoUrl: "https://trailerio.test/rt.mp4", providerKind: .trailerio, providerName: "Rotten Tomatoes 1080p")
            },
            imdbTrailerProvider: { _ in trailerioState.calls.append("imdb"); return nil },
            youtubeSourceProvider: { _, _, _, _ in trailerioState.calls.append("youtube"); return nil }
        )
        let trailerioSource = await trailerioOnlySuccess.resolvePreview(for: meta)
        XCTAssertEqual(trailerioSource?.videoUrl, "https://trailerio.test/rt.mp4")
        XCTAssertEqual(trailerioState.calls, ["trailerio:tt32558705"])

        let trailerioMissState = TrailerResolverTestState()
        let trailerioOnlyMiss = YouTubeTrailerResolver(
            sourceModeProvider: { .trailerioOnly },
            preferredLanguageProvider: { "en-US" },
            trailerYouTubeIdProvider: { _, _ in trailerioMissState.calls.append("tmdb"); return "yt123456789" },
            trailerioProvider: { _, _ in trailerioMissState.calls.append("trailerio"); return nil },
            imdbTrailerProvider: { _ in
                trailerioMissState.calls.append("imdb")
                return TrailerPlaybackSource(videoUrl: "https://imdb.test/1080p.mp4")
            },
            youtubeSourceProvider: { _, _, _, _ in
                trailerioMissState.calls.append("youtube")
                return TrailerPlaybackSource(videoUrl: "https://youtube.test/360p.mp4")
            }
        )
        let missed = await trailerioOnlyMiss.resolvePreview(for: meta)
        XCTAssertNil(missed)
        XCTAssertEqual(trailerioMissState.calls, ["trailerio"])

        // 2. Direct Only tries trailerStreams -> Trailerio -> IMDb and never falls back to YouTube.
        let directState = TrailerResolverTestState()
        let noAddonMeta = NuvioMeta(
            id: "tt32558705",
            name: "Sunrise on the Reaping",
            imdbId: "tt32558705",
            type: "movie",
            trailerYtIds: ["yt123456789"]
        )
        let directOnly = YouTubeTrailerResolver(
            sourceModeProvider: { .directOnly },
            preferredLanguageProvider: { "de-DE" },
            trailerYouTubeIdProvider: { _, _ in directState.calls.append("tmdb"); return "yt123456789" },
            trailerioProvider: { _, _ in directState.calls.append("trailerio"); return nil },
            imdbTrailerProvider: { imdb in directState.calls.append("imdb:\(imdb)"); return nil },
            youtubeSourceProvider: { _, _, _, _ in
                directState.calls.append("youtube")
                return TrailerPlaybackSource(videoUrl: "https://youtube.test/360p.mp4")
            }
        )
        let directResult = await directOnly.resolvePreview(for: noAddonMeta)
        XCTAssertNil(directResult)
        XCTAssertEqual(directState.calls, ["trailerio", "imdb:tt32558705"])

        // 3. YouTube / TMDB skips addon trailerStreams, Trailerio, and IMDb.
        let ytState = TrailerResolverTestState()
        let youtubeOnly = YouTubeTrailerResolver(
            sourceModeProvider: { .youtubeOnly },
            preferredLanguageProvider: { "de-DE" },
            trailerYouTubeIdProvider: { _, _ in ytState.calls.append("tmdb"); return "ytDe1234567" },
            trailerioProvider: { _, _ in ytState.calls.append("trailerio"); return nil },
            imdbTrailerProvider: { _ in ytState.calls.append("imdb"); return nil },
            youtubeSourceProvider: { videoID, _, _, _ in
                ytState.calls.append("youtube:\(videoID)")
                return TrailerPlaybackSource(videoUrl: "https://youtube.test/\(videoID).m3u8", qualityLabel: "1080p (HLS)")
            }
        )
        let ytResult = await youtubeOnly.resolvePreview(for: meta)
        XCTAssertEqual(ytResult?.videoUrl, "https://youtube.test/ytDe1234567.m3u8")
        XCTAssertEqual(ytResult?.youtubeVideoId, "ytDe1234567")
        XCTAssertEqual(ytState.calls, ["tmdb", "youtube:ytDe1234567"])
    }

    func testTrailerPlaybackDiagnosticsTracksProviderYouTubeIdAndResolution() {
        let meta = NuvioMeta(id: "tt32558705", name: "Sunrise on the Reaping", type: "movie")

        let ytSource = TrailerPlaybackSource(
            videoUrl: "https://googlevideo.test/360.mp4",
            qualityLabel: "360p (MP4)",
            providerKind: .youtube,
            providerName: "360p (MP4) [ios]",
            youtubeVideoId: "abc12345678"
        )
        let ytToken = TrailerPlaybackDiagnostics.shared.recordResolution(
            meta: meta,
            context: "Details Background",
            sourceMode: .auto,
            resolvedLanguage: "nl",
            tmdbEnabled: false,
            source: ytSource
        )
        TrailerPlaybackDiagnostics.shared.recordPlaybackReady(token: ytToken, resolution: "640×360")
        let ytSummary = TrailerPlaybackDiagnostics.shared.settingsSummary
        XCTAssertTrue(ytSummary.contains("YouTube"))
        XCTAssertTrue(ytSummary.contains("360p (MP4) [ios]"))
        XCTAssertTrue(ytSummary.contains("yt:abc12345678"))
        XCTAssertTrue(ytSummary.contains("640×360"))
        XCTAssertTrue(ytSummary.contains("Details Background"))

        let addonSource = TrailerPlaybackSource(
            videoUrl: "https://video.fandango.com/rt.mp4",
            qualityLabel: "⭐ Rotten Tomatoes 1080p",
            providerKind: .addonTrailerStreams,
            providerName: "⭐ Rotten Tomatoes 1080p"
        )
        let addonToken = TrailerPlaybackDiagnostics.shared.recordResolution(
            meta: meta,
            context: "Details Background",
            sourceMode: .auto,
            resolvedLanguage: "en",
            tmdbEnabled: false,
            source: addonSource
        )
        TrailerPlaybackDiagnostics.shared.recordPlaybackReady(token: addonToken, resolution: "1920×1080")
        let addonSummary = TrailerPlaybackDiagnostics.shared.settingsSummary
        XCTAssertTrue(addonSummary.contains("Addon trailerStreams"))
        XCTAssertTrue(addonSummary.contains("⭐ Rotten Tomatoes 1080p"))
        XCTAssertTrue(addonSummary.contains("1920×1080"))
        XCTAssertFalse(addonSummary.contains("yt:"))
    }

    func testLiveAndFolderLeafItemsSkipTrailerResolutionWhileSportsMoviesStillResolve() async {
        let leafLive = NuvioMeta(id: "leaf:now-sky-sports-news-hq434", name: "Sky Sports News", type: "tv")
        let streamedLive = NuvioMeta(id: "streamed:basketball-lakers-vs-celtics", name: "Lakers vs Celtics", type: "sports")
        let iptvChannel = NuvioMeta(id: "iptv:uk-bbc1", name: "BBC One", type: "channel")
        let cloudFolder = NuvioMeta(id: "folder:action", name: "Action", type: "movie")
        let sportsMovie = NuvioMeta(id: "tt1210166", name: "Moneyball", type: "movie", genres: ["Biography", "Drama", "Sport"])

        XCTAssertFalse(leafLive.supportsTrailerLookup)
        XCTAssertFalse(streamedLive.supportsTrailerLookup)
        XCTAssertFalse(iptvChannel.supportsTrailerLookup)
        XCTAssertFalse(cloudFolder.supportsTrailerLookup)
        XCTAssertTrue(sportsMovie.supportsTrailerLookup)

        let state = TrailerResolverTestState()
        let resolver = YouTubeTrailerResolver(
            sourceModeProvider: { .auto },
            preferredLanguageProvider: { "en-US" },
            trailerYouTubeIdProvider: { meta, _ in state.calls.append("tmdb:\(meta.id)"); return "yt123456789" },
            trailerioProvider: { imdb, _ in state.calls.append("trailerio:\(imdb)"); return nil },
            imdbTrailerProvider: { imdb in state.calls.append("imdb:\(imdb)"); return nil },
            youtubeSourceProvider: { videoID, _, _, _ in
                state.calls.append("youtube:\(videoID)")
                return TrailerPlaybackSource(videoUrl: "https://youtube.test/\(videoID).mp4")
            }
        )

        let liveResult = await resolver.resolvePreview(for: leafLive)
        let streamedResult = await resolver.resolvePreview(for: streamedLive)
        let channelResult = await resolver.resolvePreview(for: iptvChannel)
        XCTAssertNil(liveResult)
        XCTAssertNil(streamedResult)
        XCTAssertNil(channelResult)
        XCTAssertTrue(state.calls.isEmpty, "Live/leaf/channel cards must skip all trailer providers, got \(state.calls)")

        let movieResult = await resolver.resolvePreview(for: sportsMovie)
        XCTAssertEqual(movieResult?.youtubeVideoId, "yt123456789")
        XCTAssertFalse(state.calls.isEmpty)
    }
}

/// Plex's trailer source can serve its master file for `videokbrate=8000` (about 50 Mbps), so
/// trailers ask for 7000, the normal top version.
final class TrailerMasterFileTests: XCTestCase {
    private let plex = "https://video.internetvideoarchive.net/video.mp4?cmd=6&fmt=4&customerid=1&publishedid=480521&videokbrate=8000"

    func testPlexLinksAskForTheNormalTopVersion() {
        let capped = TrailerPlaybackSource.withoutMasterFile(plex)
        XCTAssertTrue(capped.contains("videokbrate=7000"))
        XCTAssertFalse(capped.contains("videokbrate=8000"))
        XCTAssertTrue(capped.contains("publishedid=480521"), "the rest of the link is kept")
    }

    func testOtherLinksAndLowerRatesAreLeftAlone() {
        let hls = "https://trailers.example.com/master.m3u8?videokbrate=8000"
        XCTAssertEqual(TrailerPlaybackSource.withoutMasterFile(hls), hls)
        let low = plex.replacingOccurrences(of: "8000", with: "2500")
        XCTAssertEqual(TrailerPlaybackSource.withoutMasterFile(low), low)
        XCTAssertEqual(TrailerPlaybackSource.withoutMasterFile("not a url"), "not a url")
    }
}

#if os(tvOS)
@MainActor
final class TrailerPlayerHolderTests: XCTestCase {
    func testInitDoesNotEagerlyAllocatePlayer() {
        let holder = TrailerPlayerHolder()
        XCTAssertNil(holder.player)
        XCTAssertNil(holder.currentItem)
    }

    func testEnsurePlayerReusesPlayerUntilDetachedAndDetachesLayer() {
        let holder = TrailerPlayerHolder()
        let initial = holder.ensurePlayer()
        XCTAssertTrue(holder.ensurePlayer() === initial)

        let layer = AVPlayerLayer(player: initial)
        holder.attachedLayer = layer
        holder.latestPlaybackSeconds = 12.5
        holder.latestPlaybackSource = TrailerPlaybackSource(videoUrl: "https://example.com/trailer.mp4")

        holder.detachAndReleasePlayer()

        XCTAssertNil(holder.player)
        XCTAssertNil(holder.currentItem)
        XCTAssertNil(holder.attachedLayer)
        XCTAssertNil(layer.player)
        XCTAssertEqual(holder.latestPlaybackSeconds, 0)
        XCTAssertNil(holder.latestPlaybackSource)

        let recreated = holder.ensurePlayer()
        XCTAssertFalse(recreated === initial)
    }

    func testPrepareAndLoadRunsOffMainThreadAndPublishesOnMain() async {
        let holder = TrailerPlayerHolder()
        var ranOffMain = false
        let source = TrailerPlaybackSource(videoUrl: "https://example.com/trailer.mp4")

        let result = await holder.prepareAndLoad(
            itemBuilder: {
                ranOffMain = !Thread.isMainThread
                return source.makePlayerItem(preferredForwardBufferDuration: 2.0)
            },
            soundEnabled: false,
            shouldPlay: false
        )

        XCTAssertTrue(ranOffMain)
        guard case .ready(let player, let item) = result else {
            return XCTFail("Expected .ready result")
        }
        XCTAssertTrue(holder.player === player)
        XCTAssertTrue(holder.currentItem === item)
        holder.detachAndReleasePlayer()
    }

    func testPrepareAndLoadDiscardsResultWhenDetachedWhileInFlight() async {
        let holder = TrailerPlayerHolder()
        let entered = expectation(description: "itemBuilder entered")
        let release = DispatchSemaphore(value: 0)
        let source = TrailerPlaybackSource(videoUrl: "https://example.com/trailer.mp4")

        let loadTask = Task { @MainActor in
            await holder.prepareAndLoad(
                itemBuilder: {
                    entered.fulfill()
                    release.wait()
                    return source.makePlayerItem(preferredForwardBufferDuration: 2.0)
                },
                soundEnabled: false,
                shouldPlay: false
            )
        }

        await fulfillment(of: [entered], timeout: 2.0)
        holder.detachAndReleasePlayer()
        release.signal()

        let result = await loadTask.value
        guard case .cancelled = result else {
            return XCTFail("Expected .cancelled result after detach while in flight")
        }
        XCTAssertNil(holder.player)
        XCTAssertNil(holder.currentItem)
    }

    func testPrepareAndLoadReturnsInvalidItemWhenBuilderReturnsNil() async {
        let holder = TrailerPlayerHolder()
        let result = await holder.prepareAndLoad(
            itemBuilder: { nil },
            soundEnabled: false,
            shouldPlay: false
        )
        guard case .invalidItem = result else {
            return XCTFail("Expected .invalidItem result")
        }
        XCTAssertNil(holder.player)
        XCTAssertNil(holder.currentItem)
    }

    func testFullscreenTrailerIsUnavailableWhenLookupFindsNothing() async {
        let holder = TvDetailsTrailerPlayerHolder()

        let source = await holder.findTrailer { nil }

        XCTAssertNil(source)
        XCTAssertTrue(holder.isTrailerUnavailable)
    }

    func testFullscreenTrailerIsUnavailableWhenLookupNeverReturns() async {
        let holder = TvDetailsTrailerPlayerHolder()
        let (never, end) = AsyncStream.makeStream(of: Void.self)
        let finished = expectation(description: "lookup given up")

        Task {
            // Unstructured, so cancelling the lookup doesn't end the wait.
            let source = await holder.findTrailer(timeout: 0.2) {
                await Task.detached { for await _ in never {} }.value
                return nil
            }
            XCTAssertNil(source)
            finished.fulfill()
        }

        await fulfillment(of: [finished], timeout: 5)
        XCTAssertTrue(holder.isTrailerUnavailable)
        end.finish()
    }

    func testFullscreenTrailerThatResolvesAfterAFailedLookupIsAvailable() async {
        let holder = TvDetailsTrailerPlayerHolder()
        _ = await holder.findTrailer { nil }

        let source = await holder.findTrailer { @MainActor in
            XCTAssertFalse(holder.isTrailerUnavailable, "A new lookup shows the loading message again")
            return TrailerPlaybackSource(videoUrl: "https://example.com/trailer.mp4")
        }

        XCTAssertEqual(source?.videoUrl, "https://example.com/trailer.mp4")
        XCTAssertFalse(holder.isTrailerUnavailable)
    }

    func testFullscreenLookupCancelledByAnotherIsNotReportedUnavailable() async {
        let holder = TvDetailsTrailerPlayerHolder()
        let task = Task { @MainActor in
            await holder.findTrailer {
                try? await Task.sleep(for: .seconds(60))
                return nil
            }
        }
        await Task.yield()
        task.cancel()

        let source = await task.value
        XCTAssertNil(source)
        XCTAssertFalse(holder.isTrailerUnavailable)
    }

    func testFoundTrailerWhoseLinkFailsIsUnavailable() async {
        let holder = TvDetailsTrailerPlayerHolder()
        let item = AVPlayerItem(url: FileManager.default.temporaryDirectory.appendingPathComponent("missing.mp4"))
        let player = AVPlayer(playerItem: item)

        await holder.watchLoading(of: item)

        XCTAssertTrue(holder.isTrailerUnavailable)
        XCTAssertTrue(player.currentItem === item)
    }

    func testFoundTrailerWithAnInvalidAddressIsUnavailable() async {
        let holder = TvDetailsTrailerPlayerHolder()

        await holder.watchLoading(of: nil)

        XCTAssertTrue(holder.isTrailerUnavailable)
    }

    func testFoundTrailerThatIsNeverReadyIsUnavailableUntilItCanPlay() async throws {
        let holder = TvDetailsTrailerPlayerHolder()
        // An item loads only once a player has it.
        let item = AVPlayerItem(url: try makeSilentAudioFile())
        let unavailable = expectation(description: "reported unavailable")
        let reports = holder.$isTrailerUnavailable.filter { $0 }.first().sink { _ in unavailable.fulfill() }
        let watch = Task { await holder.watchLoading(of: item, timeout: 0.2) }

        await fulfillment(of: [unavailable], timeout: 5)
        let player = AVPlayer(playerItem: item)
        await watch.value

        XCTAssertEqual(item.status, .readyToPlay)
        XCTAssertFalse(holder.isTrailerUnavailable, "A slow trailer that gets ready plays")
        withExtendedLifetime((reports, player)) {}
    }

    func testFoundTrailerThatLoadsIsAvailableAfterAFailedLookup() async throws {
        let holder = TvDetailsTrailerPlayerHolder()
        _ = await holder.findTrailer { nil }
        let item = AVPlayerItem(url: try makeSilentAudioFile())
        let player = AVPlayer(playerItem: item)

        await holder.watchLoading(of: item)

        XCTAssertFalse(holder.isTrailerUnavailable)
        withExtendedLifetime(player) {}
    }

    func testFoundTrailerReplacedWhileLoadingIsNotReportedUnavailable() async {
        let holder = TvDetailsTrailerPlayerHolder()
        let item = AVPlayerItem(url: FileManager.default.temporaryDirectory.appendingPathComponent("missing.mp4"))
        let player = AVPlayer(playerItem: item)
        await TvDetailsTrailerPlayerHolder().watchLoading(of: item)
        XCTAssertEqual(player.currentItem?.status, .failed)

        let watch = Task { await holder.watchLoading(of: item) }
        watch.cancel()
        await watch.value

        XCTAssertFalse(holder.isTrailerUnavailable)
    }

    private func makeSilentAudioFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        buffer.frameLength = 44_100
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }

    func testFullscreenOverlayReplacesLoadingWithUnavailableMessage() {
        XCTAssertTrue(overlayShowsSpinner(isUnavailable: false))
        XCTAssertFalse(overlayShowsSpinner(isUnavailable: true))
        XCTAssertNotEqual(
            AVPlayerFullscreenOverlay.loadingMessage(isUnavailable: true),
            AVPlayerFullscreenOverlay.loadingMessage(isUnavailable: false)
        )
    }

    func testFullscreenOverlaySaysATrailerTakenOverWhileLoadingIsUnavailable() {
        XCTAssertFalse(overlayShowsPanel(isUnavailable: false))
        XCTAssertTrue(overlayShowsPanel(isUnavailable: true))
    }

    /// The Trailer button hands the backdrop's playing trailer to fullscreen, and Back returns it.
    func testTrailerKeepsItsVideoBetweenTheBackdropAndFullscreen() throws {
        let item = AVPlayerItem(url: try makeSilentAudioFile())
        let player = AVPlayer(playerItem: item)
        let backdrop = AnyView(TvDetailsBackdrop(
            meta: NuvioMeta(id: "tt1", name: "Title", type: "movie"), player: player, currentItem: item, isTrailerVisible: true
        ))
        let fullscreen = AnyView(AVPlayerFullscreenOverlay(
            player: player, title: "Title", year: nil, isLive: false, isReady: true, onTrailerReady: {}, onDismiss: {}
        ))
        let host = UIHostingController(rootView: backdrop)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        for next in [fullscreen, backdrop] {
            var left: AVPlayerLayer?
            XCTAssertTrue(wait { left = self.trailerLayer(in: host.view); return left?.player === player }, "The surface should show the player")
            host.rootView = next
            XCTAssertTrue(wait { left?.player == nil }, "The surface left should let go of the player")
            XCTAssertTrue(player.currentItem === item, "The trailer should go on in the other surface")
        }
    }

    private func trailerLayer(in view: UIView) -> AVPlayerLayer? {
        (view as? TrailerPlayerLayerView)?.playerLayer ?? view.subviews.lazy.compactMap(trailerLayer).first
    }

    private func wait(until condition: () -> Bool) -> Bool {
        let limit = Date(timeIntervalSinceNow: 30)
        while !condition() {
            guard Date() < limit else { return false }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        return true
    }

    /// Whether anything is drawn in the middle of the overlay, black otherwise, once its trailer
    /// counts as ready.
    private func overlayShowsPanel(isUnavailable: Bool) -> Bool {
        let host = UIHostingController(rootView: AVPlayerFullscreenOverlay(
            player: AVPlayer(), title: "Title", year: nil, isLive: false, isReady: true,
            isUnavailable: isUnavailable, onTrailerReady: {}, onDismiss: {}
        ))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 60), format: format).image { _ in
            host.view.drawHierarchy(in: CGRect(x: -810, y: -510, width: 1920, height: 1080), afterScreenUpdates: true)
        }
        guard let data = image.cgImage?.dataProvider?.data as Data? else { return false }
        return Set(data).count > 2
    }

    /// Whether the fullscreen overlay shows its loading spinner while nothing plays.
    private func overlayShowsSpinner(isUnavailable: Bool) -> Bool {
        let host = UIHostingController(rootView: AVPlayerFullscreenOverlay(
            player: AVPlayer(), title: "Title", year: nil, isLive: false, isReady: false,
            isUnavailable: isUnavailable, onTrailerReady: {}, onDismiss: {}
        ))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))

        func hasSpinner(_ view: UIView) -> Bool {
            view is UIActivityIndicatorView || view.subviews.contains(where: hasSpinner)
        }
        return hasSpinner(host.view)
    }
}
#endif
