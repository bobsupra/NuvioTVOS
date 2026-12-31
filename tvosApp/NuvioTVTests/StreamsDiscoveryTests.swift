//
//  StreamsDiscoveryTests.swift
//  NuvioTVTests
//
//  Regression coverage for stream discovery behavior aligned with Android
//  StreamsRepository (stable instance ids, metadata preservation, request keys).
//

import Network
import XCTest
@testable import NuvioTV

private enum TestStreamError: Error { case failed }

final class StreamsDiscoveryTests: XCTestCase {

    func testManualPickerPreservesNamesContainingPromotionalWordsAcrossAddonFilters() {
        let trailer = NuvioStream(
            url: "https://example.com/episode-a.mkv",
            name: "Debridio 1080p",
            description: "Trailer.Park.Boys.The.Animated.Series.S01E01.1080p.mkv",
            addonName: "Debridio"
        )
        let other = NuvioStream(
            url: "https://example.com/episode-b.mkv",
            name: "1080p",
            description: "ARK.The.Animated.Series.S01E01.1080p.mkv",
            addonName: "Another Addon"
        )
        let groups = [
            AddonStreamGroup(addonId: "debridio", displayName: "Debridio", streams: [trailer], isLoading: false),
            AddonStreamGroup(addonId: "other", displayName: "Another Addon", streams: [other], isLoading: false)
        ]

        for preserve in [false, true] {
            let all = StreamPickerListBuilder.displayedStreams(
                streams: [trailer, other], groups: groups, selectedAddonId: nil,
                sortOption: .default, includeDebrid: false, preserveAddonStreams: preserve
            )
            let addon = StreamPickerListBuilder.displayedStreams(
                streams: [trailer, other], groups: groups, selectedAddonId: "debridio",
                sortOption: .default, includeDebrid: false, preserveAddonStreams: preserve
            )
            XCTAssertEqual(Set(all.map(\.id)), Set([trailer.id, other.id]))
            XCTAssertEqual(addon.map(\.id), [trailer.id])
        }
    }

    func testManualPickerDoesNotTreatAddonNameOrURLAsPromotionalEvidence() {
        let first = NuvioStream(
            url: "https://example.com/preview/episode.mkv", name: "1080p",
            description: "Episode 1080p", addonName: "Preview Addon"
        )
        let second = NuvioStream(
            url: "https://example.com/other.mkv", name: "1080p",
            description: "Episode 1080p", addonName: "Other"
        )
        let result = StreamPickerListBuilder.displayedStreams(
            streams: [first, second], groups: [], selectedAddonId: nil,
            sortOption: .default, includeDebrid: false, preserveAddonStreams: true
        )
        XCTAssertEqual(Set(result.map(\.id)), Set([first.id, second.id]))
    }

    func testManualPickerRespectsQualityAndPreserveSettings() {
        let unknown = NuvioStream(
            url: "https://example.com/one.mkv", name: "Unknown quality",
            description: nil, addonName: "Addon"
        )
        let low = NuvioStream(
            url: "https://example.com/two.mkv", name: "Movie 360",
            description: nil, addonName: "Addon"
        )
        let hd = NuvioStream(
            url: "https://example.com/three.mkv", name: "1080p",
            description: nil, addonName: "Addon"
        )
        let sortOptions: [StreamSortOption] = [.default, .quality, .recommended]
        for preserve in [false, true] {
            for sort in sortOptions {
                let result = StreamPickerListBuilder.displayedStreams(
                    streams: [unknown, low, hd], groups: [], selectedAddonId: nil,
                    sortOption: sort, includeDebrid: false, preserveAddonStreams: preserve
                )
                let expected = preserve || sort == .recommended ? [unknown.id, low.id, hd.id] : [hd.id]
                XCTAssertEqual(Set(result.map(\.id)), Set(expected))
            }
        }
        let automatic = StreamPickerListBuilder.displayedStreams(
            streams: [unknown, low, hd], groups: [], selectedAddonId: nil,
            sortOption: .quality, includeDebrid: false, selectionMode: .automatic
        )
        XCTAssertEqual(automatic.map(\.id), [hd.id])
    }

    func testManualPickerPreservesTitleWithTrailerForEitherCachePreference() {
        let cached = NuvioStream(
            url: "https://example.com/cached.mkv", name: "1080p",
            description: "Trailer.Park.Boys.S01E01.1080p.mkv", addonName: "Debridio", isCached: true
        )
        let uncached = NuvioStream(
            url: "https://example.com/uncached.mkv", name: "720p",
            description: "Trailer.Park.Boys.S01E01.720p.mkv", addonName: "Debridio", isCached: false
        )
        let unrelated = NuvioStream(
            url: "https://example.com/other.mkv", name: "1080p",
            description: "Other.S01E01.1080p.mkv", addonName: "Another Addon", isCached: true
        )
        for preserve in [false, true] {
            for cachedOnly in [false, true] {
                let result = StreamPickerListBuilder.displayedStreams(
                    streams: [cached, uncached, unrelated], groups: [], selectedAddonId: nil,
                    sortOption: .default, includeDebrid: false, cachedOnly: cachedOnly,
                    preserveAddonStreams: preserve
                )
                let expected = cachedOnly ? [cached.id, unrelated.id] : [cached.id, uncached.id, unrelated.id]
                XCTAssertEqual(Set(result.map(\.id)), Set(expected))
            }
        }
    }

    func testAutomaticSelectionStillExcludesPromotionalStreamsWhenAlternativesExist() {
        let trailer = NuvioStream(
            url: "https://example.com/trailer.mkv", name: "Official trailer 1080p",
            description: nil, addonName: "Addon"
        )
        let movie = NuvioStream(
            url: "https://example.com/movie.mkv", name: "Movie 1080p",
            description: nil, addonName: "Addon"
        )
        let candidates = SmartPlaybackSelector.playableStreams(
            from: [trailer, movie], preserveAddonStreams: true
        )
        XCTAssertEqual(candidates.map(\.id), [movie.id])
        let automaticList = StreamPickerListBuilder.displayedStreams(
            streams: [trailer, movie], groups: [], selectedAddonId: nil,
            sortOption: .default, includeDebrid: false, preserveAddonStreams: true,
            selectionMode: .automatic
        )
        XCTAssertEqual(automaticList.map(\.id), [movie.id])
    }

    func testAutomaticCachedOnlyFallsBackAfterCacheFiltering() {
        let cachedEpisode = NuvioStream(
            url: "https://example.com/one.mkv", name: "Official trailer 1080p",
            description: "Trailer.Park.Boys.S01E01.1080p", addonName: "Debridio", isCached: true
        )
        let other = NuvioStream(
            url: "https://example.com/two.mkv", name: "1080p",
            description: "Other.1080p", addonName: "Debridio"
        )
        let pool = SmartPlaybackSelector.playableStreams(
            from: [cachedEpisode, other], cachedOnly: true, preserveAddonStreams: true
        )
        XCTAssertEqual(pool.map(\.id), [cachedEpisode.id])
        let ranked = SmartPlaybackSelector.rankedStreams(
            from: [cachedEpisode, other], qualityPreference: "Highest", subtitleLanguages: [],
            shouldMatchSubtitles: false, cachedOnly: true
        )
        XCTAssertEqual(ranked.map(\.id), [cachedEpisode.id])
    }

    func testAutomaticSelectionKeepsEpisodeWhenTitleContainsTrailer() {
        let episode = NuvioStream(
            url: "https://example.com/preview/video.mkv", name: "1080p",
            description: "Trailer.Park.Boys.The.Animated.Series.S01E01.1080p.mkv",
            addonName: "Preview Addon"
        )
        let other = NuvioStream(
            url: "https://example.com/other.mkv", name: "1080p",
            description: "Other.1080p", addonName: "Addon"
        )
        let pool = SmartPlaybackSelector.playableStreams(
            from: [episode, other], preserveAddonStreams: true
        )
        XCTAssertEqual(Set(pool.map(\.id)), Set([episode.id, other.id]))
        let ranked = SmartPlaybackSelector.rankedStreams(
            from: [episode, other], qualityPreference: "Highest", subtitleLanguages: [],
            shouldMatchSubtitles: false
        )
        XCTAssertEqual(Set(ranked.map(\.id)), Set([episode.id, other.id]))
    }

    func testAutomaticSelectionPreservesPromotionalWordsInsideTitles() {
        let titles = ["Trailer Park Boys", "Sample of Life", "Preview Night", "Promo Story", "Teaser Town", "Featurette House"]
        let other = NuvioStream(
            url: "https://example.com/other.mkv", name: "1080p",
            description: "Other.1080p", addonName: "Debridio", isCached: true
        )
        for (index, title) in titles.enumerated() {
            let stream = NuvioStream(
                url: "https://example.com/episode-\(index).mkv", name: "1080p",
                description: "\(title) S01E01 1080p", addonName: "Debridio", isCached: true
            )
            for cachedOnly in [false, true] {
                let result = SmartPlaybackSelector.playableStreams(
                    from: [stream, other], cachedOnly: cachedOnly, preserveAddonStreams: true
                )
                XCTAssertEqual(Set(result.map(\.id)), Set([stream.id, other.id]), title)
            }
        }
    }

    func testAutomaticSelectionRecognizesExplicitPromotionalLabels() {
        let labels = ["Trailer", "Official Trailer 1080p", "Official Trailer 2", "Final Trailer", "Teaser Trailer", "Trailer #2", "Teaser", "Preview", "Promo", "Sample", "Featurette"]
        let episode = NuvioStream(
            url: "https://example.com/episode.mkv", name: "1080p",
            description: "Episode 1080p", addonName: "Addon"
        )
        for (index, label) in labels.enumerated() {
            let promotional = NuvioStream(
                url: "https://example.com/clip-\(index).mkv", name: label,
                description: nil, addonName: "Addon"
            )
            let result = SmartPlaybackSelector.playableStreams(
                from: [promotional, episode], preserveAddonStreams: true
            )
            XCTAssertEqual(result.map(\.id), [episode.id], label)
        }
    }

    func testAutomaticSelectionUsesYouTubeHostNotURLSubstring() {
        let youtube = NuvioStream(
            url: "https://www.youtube.com/watch?v=example", name: "1080p",
            description: nil, addonName: "Addon"
        )
        let ordinary = NuvioStream(
            url: "https://example.com/youtube.com/video.mkv", name: "1080p",
            description: nil, addonName: "Addon"
        )
        let pool = SmartPlaybackSelector.playableStreams(
            from: [youtube, ordinary], preserveAddonStreams: true
        )
        XCTAssertEqual(pool.map(\.id), [ordinary.id])
    }

    func testActionDoesNotSuppressAutomaticPlayableFallback() {
        let action = NuvioStream(
            url: "https://example.com/action", name: "Action",
            description: nil, addonName: "Addon", notPlayable: true
        )
        let episode = NuvioStream(
            url: "https://example.com/episode.mkv", name: "480p",
            description: "Trailer.Park.Boys.S01E01", addonName: "Addon"
        )
        for preserve in [false, true] {
            let result = SmartPlaybackSelector.playableStreams(
                from: [action, episode], preserveAddonStreams: preserve
            )
            XCTAssertEqual(Set(result.map(\.id)), Set([action.id, episode.id]))
        }
    }

    func testManualPickerStillHonorsCachedOnly() {
        let cached = NuvioStream(
            url: "https://example.com/cached.mkv", name: "1080p cached",
            description: "Trailer.Park.Boys.S01E01.1080p", addonName: "Debridio", isCached: true
        )
        let unknown = NuvioStream(
            url: "https://example.com/other.mkv", name: "1080p",
            description: "Other.1080p", addonName: "Debridio"
        )
        let result = StreamPickerListBuilder.displayedStreams(
            streams: [cached, unknown], groups: [], selectedAddonId: nil,
            sortOption: .default, includeDebrid: false, cachedOnly: true, preserveAddonStreams: true
        )
        XCTAssertEqual(result.map(\.id), [cached.id])
    }

    func testManualPickerDoesNotFilterNamesForCachedOrUncachedDirectStreams() {
        let cached = NuvioStream(
            url: "https://example.com/a.mkv", name: "1080p",
            description: "Trailer.Park.Boys.S01E01.1080p", addonName: "Debridio", isCached: true
        )
        let uncached = NuvioStream(
            url: "https://example.com/b.mkv", name: "1080p",
            description: "Trailer.Park.Boys.S01E01.1080p", addonName: "Debridio", isCached: false
        )
        for preserve in [false, true] {
            let allCacheStates = StreamPickerListBuilder.displayedStreams(
                streams: [cached, uncached], groups: [], selectedAddonId: nil,
                sortOption: .default, includeDebrid: false, cachedOnly: false, preserveAddonStreams: preserve
            )
            XCTAssertEqual(Set(allCacheStates.map(\.id)), Set([cached.id, uncached.id]))

            let cachedOnly = StreamPickerListBuilder.displayedStreams(
                streams: [cached, uncached], groups: [], selectedAddonId: nil,
                sortOption: .default, includeDebrid: false, cachedOnly: true, preserveAddonStreams: preserve
            )
            XCTAssertEqual(cachedOnly.map(\.id), [cached.id])
        }
    }

    func testManualPickerKeepsUnknownTorrentCacheStatusWhenRequested() {
        let unknown = NuvioStream(
            url: nil, name: "1080p",
            description: "Trailer.Park.Boys.S01E01.1080p", addonName: "Torrentio",
            infoHash: "0123456789abcdef0123456789abcdef01234567",
            debridCacheStatusUnavailable: true
        )
        let other = NuvioStream(
            url: "https://example.com/other.mkv", name: "1080p",
            description: "Other.1080p", addonName: "Torrentio", isCached: true
        )
        let result = StreamPickerListBuilder.displayedStreams(
            streams: [unknown, other], groups: [], selectedAddonId: nil,
            sortOption: .default, includeDebrid: true, cachedOnly: true,
            preserveAddonStreams: true, includeUnknownCacheStatus: true
        )
        XCTAssertEqual(Set(result.map(\.id)), Set([unknown.id, other.id]))
    }

    func testStreamRequestRetryPolicyRetriesTransientErrorsOnly() {
        XCTAssertFalse(StreamsRepository.StreamRequestRetryPolicy.shouldRetry(URLError(.timedOut)))
        XCTAssertTrue(StreamsRepository.StreamRequestRetryPolicy.shouldRetry(URLError(.networkConnectionLost)))
        XCTAssertTrue(StreamsRepository.StreamRequestRetryPolicy.shouldRetry(URLError(.cannotConnectToHost)))
        XCTAssertFalse(StreamsRepository.StreamRequestRetryPolicy.shouldRetry(URLError(.cancelled)))
        XCTAssertFalse(StreamsRepository.StreamRequestRetryPolicy.shouldRetry(URLError(.badServerResponse)))
        XCTAssertFalse(StreamsRepository.StreamRequestRetryPolicy.shouldRetry(TestStreamError.failed))
    }

    func testMergingExternalSubtitlesPreservesTorrentMetadata() {
        let torrent = NuvioStream(
            url: nil,
            name: "1080p WEB-DL",
            description: "Torrentio\n12 GB",
            addonName: "Torrentio",
            subtitles: [
                NuvioSubtitle(url: "https://example.com/a.srt", language: "en", label: "English")
            ],
            addonLogoURL: "https://example.com/logo.png",
            infoHash: "abcdef0123456789abcdef0123456789abcdef01",
            fileIdx: 2,
            sources: ["tracker:udp://tracker.example/announce"],
            filename: "Show.S01E01.1080p.mkv",
            httpHeaders: [
                "Referer": "https://portal.example/",
                "User-Agent": "ExamplePlayer/1.0"
            ]
        )

        let external = [
            NuvioSubtitle(url: "https://example.com/b.srt", language: "es", label: "Spanish", source: "OpenSubtitles")
        ]
        let merged = torrent.mergingExternalSubtitles(external)

        XCTAssertNil(merged.url)
        XCTAssertEqual(merged.infoHash, torrent.infoHash)
        XCTAssertEqual(merged.fileIdx, 2)
        XCTAssertEqual(merged.sources, torrent.sources)
        XCTAssertEqual(merged.filename, torrent.filename)
        XCTAssertEqual(merged.addonLogoURL, torrent.addonLogoURL)
        XCTAssertEqual(merged.addonName, "Torrentio")
        XCTAssertEqual(merged.httpHeaders, torrent.httpHeaders)
        XCTAssertEqual(merged.subtitles.count, 2)
        XCTAssertTrue(merged.subtitles.contains { $0.url == "https://example.com/b.srt" })
    }

    func testMergingExternalSubtitlesDedupesByURL() {
        let stream = NuvioStream(
            url: "https://cdn.example/video.mp4",
            name: "Stream",
            description: nil,
            addonName: "AIO",
            subtitles: [
                NuvioSubtitle(url: "https://example.com/same.srt", language: "en", label: "EN")
            ]
        )
        let external = [
            NuvioSubtitle(url: "https://example.com/same.srt", language: "en", label: "EN2"),
            NuvioSubtitle(url: "https://example.com/new.srt", language: "fr", label: "FR")
        ]
        let merged = stream.mergingExternalSubtitles(external)
        XCTAssertEqual(merged.subtitles.count, 2)
        XCTAssertEqual(merged.url, stream.url)
    }

    func testRequestKeyIncludesTypeIdSeasonEpisode() {
        let key = StreamsRepository.requestKey(type: "series", videoId: "tt1:1:2", season: 1, episode: 2)
        XCTAssertEqual(key, "series::tt1:1:2::1::2")

        let movieKey = StreamsRepository.requestKey(type: "movie", videoId: "tt99")
        XCTAssertEqual(movieKey, "movie::tt99::::")
    }

    func testConfiguredSubtitleManifestURLsIncludeOnlyEnabledInstalledAddons() throws {
        let suiteName = "NuvioTVTests.SubtitleAddonPreferences.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let openSubtitlesURL = "https://opensubtitles-v3.strem.io/manifest.json"

        XCTAssertTrue(CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults).isEmpty)

        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            [StreamAddonPreference(url: openSubtitlesURL, enabled: false)], in: defaults)
        XCTAssertTrue(CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults).isEmpty)

        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            [StreamAddonPreference(url: openSubtitlesURL, enabled: true)], in: defaults)
        XCTAssertEqual(
            CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults),
            [try XCTUnwrap(URL(string: openSubtitlesURL))]
        )

        // Removing the installed preference removes it from the next request snapshot.
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([], in: defaults)
        XCTAssertTrue(CinemetaCatalogRepository.configuredStreamAddonManifestURLs(in: defaults).isEmpty)
    }

    func testConfiguredSubtitleSearchDoesNotAddAnUninstalledProvider() async {
        let repository = CinemetaCatalogRepository()
        let addons = await repository.configuredSubtitleAddons(
            id: "tt1234567", type: "movie", manifestURLs: [])
        XCTAssertTrue(addons.isEmpty)
    }

    func testExternalSubtitleProvidersRequireConfiguredCompatibleManifest() throws {
        let providerURL = try XCTUnwrap(URL(string: "https://example-subs.strem.io/manifest.json"))
        let unconfiguredURL = try XCTUnwrap(URL(string: "https://other.example/manifest.json"))
        let compatible = try JSONDecoder().decode(StreamAddonManifest.self, from: Data(
            #"{"id":"com.example.subtitles","name":"Example Subs","types":["movie"],"idPrefixes":["tt"],"resources":[{"name":"subtitles","types":["movie"]}]}"#.utf8
        ))
        let streamOnly = try JSONDecoder().decode(StreamAddonManifest.self, from: Data(
            #"{"id":"com.example.streams","name":"Streams Only","types":["movie"],"resources":["stream"]}"#.utf8
        ))
        let manifests = [providerURL: compatible, unconfiguredURL: streamOnly]

        let absent = StreamsRepository.compatibleExternalSubtitleProviders(
            manifestURLs: [], manifests: manifests, type: "movie", id: "tt1234567")
        XCTAssertTrue(absent.isEmpty)

        let disabledOrDeleted = StreamsRepository.compatibleExternalSubtitleProviders(
            manifestURLs: [unconfiguredURL], manifests: manifests, type: "movie", id: "tt1234567")
        XCTAssertTrue(disabledOrDeleted.isEmpty)

        let enabled = StreamsRepository.compatibleExternalSubtitleProviders(
            manifestURLs: [providerURL, unconfiguredURL], manifests: manifests,
            type: "movie", id: "tt1234567")
        XCTAssertEqual(enabled.map(\.manifestURL), [providerURL])
        XCTAssertEqual(enabled.map(\.name), ["Example Subs"])
    }

    func testSameTitleDiscoveryDoesNotReuseResultsAfterAddonConfigurationChanges() {
        let key = StreamsRepository.requestKey(type: "movie", videoId: "tt1234567")
        let providerURL = URL(string: "https://opensubtitles-v3.strem.io/manifest.json")!

        XCTAssertTrue(StreamsRepository.requestConfigurationMatches(
            activeRequestKey: key, requestKey: key,
            activeAddonManifestURLs: [providerURL], configuredAddonManifestURLs: [providerURL]))
        XCTAssertFalse(StreamsRepository.requestConfigurationMatches(
            activeRequestKey: key, requestKey: key,
            activeAddonManifestURLs: [providerURL], configuredAddonManifestURLs: []))
        XCTAssertFalse(StreamsRepository.requestConfigurationMatches(
            activeRequestKey: key, requestKey: key,
            activeAddonManifestURLs: [], configuredAddonManifestURLs: [providerURL]))
    }

    func testSeasonEpisodeParsedFromVideoId() {
        let se = StreamsRepository.seasonEpisode(fromVideoId: "tt0944947:2:5")
        XCTAssertEqual(se.season, 2)
        XCTAssertEqual(se.episode, 5)

        let movie = StreamsRepository.seasonEpisode(fromVideoId: "tt0111161")
        XCTAssertNil(movie.season)
        XCTAssertNil(movie.episode)
    }

    func testStableAddonIdIncludesManifestURLLikeAndroid() {
        let urlA = URL(string: "https://torrentio.strem.fun/manifest.json")!
        let urlB = URL(string: "https://torrentio.strem.fun/qualityfilter=480p/manifest.json")!
        let idA = StreamsRepository.stableAddonId(manifestId: "com.stremio.torrentio.addon", manifestURL: urlA)
        let idB = StreamsRepository.stableAddonId(manifestId: "com.stremio.torrentio.addon", manifestURL: urlB)

        XCTAssertEqual(idA, "addon:com.stremio.torrentio.addon:https://torrentio.strem.fun/manifest.json")
        XCTAssertEqual(idB, "addon:com.stremio.torrentio.addon:https://torrentio.strem.fun/qualityfilter=480p/manifest.json")
        XCTAssertNotEqual(idA, idB, "Same manifest.id with different URLs must not collide")
    }

    func testAddonDiagnosticsOmitCredentialsFromURLAndErrorText() {
        let url = URL(string: "https://user:password@example.com:8443/%7B%22auth_token%22%3A%22path-secret%22%7D/manifest.json?token=query-secret#fragment-secret")!
        let error = NSError(
            domain: NSURLErrorDomain, code: URLError.cancelled.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Request failed: \(url.absoluteString)"]
        )
        let diagnostic = AddonTransportUrls.diagnosticDescription(for: url, error: error)
        XCTAssertTrue(diagnostic.contains("https://example.com:8443"))
        XCTAssertTrue(diagnostic.contains("code=-999"))
        for credential in ["user:", "password", "auth_token", "path-secret", "query-secret", "fragment-secret", "manifest.json"] {
            XCTAssertFalse(diagnostic.contains(credential), "Diagnostics exposed \(credential)")
        }
    }

    func testAddonStreamGroupUsesStableIdNotDisplayName() {
        let group = AddonStreamGroup(
            addonId: "addon:com.stremio.torrentio.addon:https://example.com/manifest.json",
            displayName: "Torrentio",
            streams: [],
            isLoading: true
        )
        XCTAssertEqual(group.id, group.addonId)
        XCTAssertNotEqual(group.id, group.displayName)
    }

    func testManifestCacheStoresSuccessOnly() async {
        let cache = StreamManifestCache()
        let url = URL(string: "https://example.com/manifest.json")!
        let missing = await cache.success(for: url)
        XCTAssertNil(missing)

        let manifest = StreamAddonManifest(
            id: "com.example.addon",
            name: "Example",
            logo: nil,
            types: ["movie"],
            idPrefixes: ["tt"],
            resources: nil
        )
        await cache.storeSuccess(manifest, for: url)
        let cached = await cache.success(for: url)
        XCTAssertEqual(cached?.id, "com.example.addon")
        XCTAssertEqual(cached?.name, "Example")
    }

    func testTMDBMetadataUsesImdbIDForCanonicalStreamIdentity() throws {
        let data = Data(
            #"{"id":"tmdb:687163","name":"Example","type":"movie","imdb_id":" tt12042730 "}"#.utf8
        )
        let decoded = try JSONDecoder().decode(CinemetaMeta.self, from: data)
        let meta = decoded.toMeta(fallbackType: "movie")

        XCTAssertEqual(meta.imdbId, "tt12042730")
        XCTAssertEqual(meta.streamId, "tt12042730")
    }

    func testFullMetadataRequiresCanonicalImdbIdentityForMovies() {
        let tmdbOnly = makeMeta(id: "tmdb:687163", imdbId: nil)
        let canonical = makeMeta(id: "tmdb:687163", imdbId: "tt12042730")
        let canonicalId = makeMeta(id: "tt12042730", imdbId: nil)

        XCTAssertFalse(CinemetaCatalogRepository.isFullMetadata(tmdbOnly))
        XCTAssertTrue(CinemetaCatalogRepository.isFullMetadata(canonical))
        XCTAssertTrue(CinemetaCatalogRepository.isFullMetadata(canonicalId))
    }

    func testSeriesWithEmptyVideosIsNotFullMetadata() {
        let meta = makeMeta(id: "tt12042730", imdbId: "tt12042730", type: "series", videos: [])

        XCTAssertFalse(CinemetaCatalogRepository.isFullMetadata(meta))
    }

    func testVideoInferredMovieWithCanonicalIdentityIsFullMetadata() {
        let meta = NuvioMeta(
            id: "tt12042730",
            name: "Example",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt12042730",
            tmdbId: nil,
            type: "movie",
            year: nil,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            status: nil,
            videos: [NuvioVideo(id: "tt12042730:1:1", title: "Episode", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil)],
            trailerYtIds: nil,
            externalRatings: nil
        )

        XCTAssertTrue(meta.isSeries)
        XCTAssertTrue(CinemetaCatalogRepository.isFullMetadata(meta))
    }

    func testUnicodeDigitIMDbIDIsRejected() {
        XCTAssertNil(NuvioMeta.canonicalImdbID(from: "tt१२३४५६७"))
    }

    func testCanonicalIMDbMetadataUsesSeriesFirstFallbackOrdering() {
        XCTAssertEqual(
            CinemetaCatalogRepository.cinemetaMetadataTypesToTry(
                primaryType: "series",
                canonicalImdbID: NuvioMeta.canonicalImdbID(from: " rpdb:TT12042730 ")
            ),
            ["series", "movie"]
        )
        XCTAssertEqual(
            CinemetaCatalogRepository.cinemetaMetadataTypesToTry(
                primaryType: "series",
                canonicalImdbID: "tmdb:123"
            ),
            ["series"]
        )
    }

    func testRPDBWrappedMetadataUsesCanonicalImdbIdentity() throws {
        let data = Data(
            #"{"id":" rpdb:TT1234567 ","name":"Example","type":"movie"}"#.utf8
        )
        let decoded = try JSONDecoder().decode(CinemetaMeta.self, from: data)
        let meta = decoded.toMeta(fallbackType: "movie")

        XCTAssertEqual(meta.imdbId, "tt1234567")
        XCTAssertEqual(meta.streamId, "tt1234567")
    }

    func testProxyRequestHeadersAreRetainedForPlayback() throws {
        let data = Data(
            #"""
            {
              "url": "https://media.example/stream.m3u8",
              "name": "KhmerAve",
              "behaviorHints": {
                "proxyHeaders": {
                  "request": {
                    "Referer": "https://ok.ru/",
                    "User-Agent": "Mozilla/5.0"
                  },
                  "response": { "Set-Cookie": "must-not-be-forwarded" }
                }
              }
            }
            """#.utf8
        )

        let raw = try JSONDecoder().decode(StreamAddonStreamDTO.self, from: data)
        let stream = try XCTUnwrap(raw.toNuvioStream(addonName: "KhmerDub"))

        XCTAssertEqual(
            stream.httpHeaders,
            ["Referer": "https://ok.ru/", "User-Agent": "Mozilla/5.0"]
        )
    }

    // MARK: - Stream picker list derivation / focus isolation

    func testDisplayedStreamsUpdateWhenFilterOrSortChanges() {
        let torrentio = makeStream(url: "https://cdn.example/a.mkv", name: "4K HDR", addon: "Torrentio")
        let aio = makeStream(url: "https://cdn.example/b.mkv", name: "1080p", addon: "AIOStreams")
        let groups = [
            AddonStreamGroup(addonId: "addon:torrentio", displayName: "Torrentio", streams: [torrentio], isLoading: false),
            AddonStreamGroup(addonId: "addon:aio", displayName: "AIOStreams", streams: [aio], isLoading: false)
        ]
        let flat = [torrentio, aio]

        let allDefault = StreamPickerListBuilder.displayedStreams(
            streams: flat, groups: groups, selectedAddonId: nil, sortOption: .default, includeDebrid: false
        )
        XCTAssertEqual(allDefault.map(\.id), [torrentio.id, aio.id])

        let onlyTorrentio = StreamPickerListBuilder.displayedStreams(
            streams: flat, groups: groups, selectedAddonId: "addon:torrentio", sortOption: .default, includeDebrid: false
        )
        XCTAssertEqual(onlyTorrentio.map(\.id), [torrentio.id])

        let byName = StreamPickerListBuilder.displayedStreams(
            streams: flat, groups: groups, selectedAddonId: nil, sortOption: .name, includeDebrid: false
        )
        XCTAssertEqual(byName.map(\.id), [aio.id, torrentio.id], "Name sort is alphabetical by stream name")

        let byQuality = StreamPickerListBuilder.displayedStreams(
            streams: flat, groups: groups, selectedAddonId: nil, sortOption: .quality, includeDebrid: false
        )
        XCTAssertEqual(byQuality.first?.id, torrentio.id, "4K should rank above 1080p")
    }

    func testUnknownDebridCacheStatusIsOptInForCachedOnlyLists() {
        let stream = NuvioStream(
            url: nil,
            name: "Torrentio 1080p",
            description: nil,
            addonName: "Torrentio",
            infoHash: String(repeating: "a", count: 40),
            debridCacheStatusUnavailable: true
        )

        let automaticCandidates = StreamPickerListBuilder.displayedStreams(
            streams: [stream],
            groups: [],
            selectedAddonId: nil,
            sortOption: .quality,
            includeDebrid: true,
            cachedOnly: true
        )
        let manualPickerCandidates = StreamPickerListBuilder.displayedStreams(
            streams: [stream],
            groups: [],
            selectedAddonId: nil,
            sortOption: .quality,
            includeDebrid: true,
            cachedOnly: true,
            includeUnknownCacheStatus: true
        )

        XCTAssertTrue(automaticCandidates.isEmpty)
        XCTAssertEqual(manualPickerCandidates.map(\.id), [stream.id])
    }

    func testFocusChangeDoesNotChangeDerivedStreamList() {
        let streams = [
            makeStream(url: "https://cdn.example/1.mkv", name: "1080p", addon: "A"),
            makeStream(url: "https://cdn.example/2.mkv", name: "720p", addon: "B")
        ]
        let groups = [
            AddonStreamGroup(addonId: "a", displayName: "A", streams: [streams[0]], isLoading: false),
            AddonStreamGroup(addonId: "b", displayName: "B", streams: [streams[1]], isLoading: false)
        ]

        let cacheKeyA = StreamPickerListBuilder.cacheKey(
            revision: 7, selectedAddonId: nil, sortOption: .default, includeDebrid: false
        )
        let listA = StreamPickerListBuilder.displayedStreams(
            streams: streams, groups: groups, selectedAddonId: nil, sortOption: .default, includeDebrid: false
        )
        // Simulate a focus-only re-render: the repository revision and list
        // options are unchanged, so the constant-size cache key stays equal.
        let cacheKeyB = StreamPickerListBuilder.cacheKey(
            revision: 7, selectedAddonId: nil, sortOption: .default, includeDebrid: false
        )
        let listB = StreamPickerListBuilder.displayedStreams(
            streams: streams, groups: groups, selectedAddonId: nil, sortOption: .default, includeDebrid: false
        )

        XCTAssertEqual(cacheKeyA, cacheKeyB)
        XCTAssertEqual(listA.map(\.id), listB.map(\.id))
        XCTAssertEqual(listA.map(\.id), streams.map(\.id))
    }

    func testRevisionInvalidatesCacheWhenSubtitlesChangeWithoutIdentityChange() {
        let original = makeStream(
            url: "https://cdn.example/same.mkv",
            name: "1080p",
            addon: "AIOStreams"
        )
        let decorated = original.mergingExternalSubtitles([
            NuvioSubtitle(
                url: "https://subs.example/external.srt",
                language: "en",
                label: "English",
                source: "OpenSubtitles"
            )
        ])

        XCTAssertEqual(original.id, decorated.id)

        let before = StreamPickerListBuilder.cacheKey(
            revision: 20, selectedAddonId: nil, sortOption: .default, includeDebrid: false
        )
        let after = StreamPickerListBuilder.cacheKey(
            revision: 21, selectedAddonId: nil, sortOption: .default, includeDebrid: false
        )
        XCTAssertNotEqual(before, after, "Every repository publication must invalidate the picker cache")

        let refreshed = StreamPickerListBuilder.displayedStreams(
            streams: [decorated],
            groups: [
                AddonStreamGroup(
                    addonId: "aio",
                    displayName: "AIOStreams",
                    streams: [decorated],
                    isLoading: false
                )
            ],
            selectedAddonId: nil,
            sortOption: .default,
            includeDebrid: false
        )
        XCTAssertEqual(refreshed.first?.subtitles.map(\.url), ["https://subs.example/external.srt"])
    }

    func testAV1DetectionIgnoresSubtitleData() {
        let av1InName = makeStream(
            url: "https://cdn.example/av1.mkv",
            name: "Title AV1 1080p",
            addon: "Torrentio",
            subtitles: []
        )
        let av1OnlyInSubtitle = makeStream(
            url: "https://cdn.example/h264.mkv",
            name: "Title 1080p x264",
            addon: "Torrentio",
            subtitles: [
                NuvioSubtitle(
                    url: "https://example.com/track-av1-metadata.srt",
                    language: "av1",
                    label: "AV1 Forced"
                )
            ]
        )
        let av01InFilename = NuvioStream(
            url: "https://cdn.example/file.mkv",
            name: "Title",
            description: nil,
            addonName: "Torrentio",
            filename: "Show.S01E01.AV01.mkv"
        )

        XCTAssertTrue(SmartPlaybackSelector.isAV1LabeledStream(av1InName))
        XCTAssertFalse(
            SmartPlaybackSelector.isAV1LabeledStream(av1OnlyInSubtitle),
            "Subtitle language/label/URL must not trigger AV1 filtering"
        )
        XCTAssertTrue(SmartPlaybackSelector.isAV1LabeledStream(av01InFilename))
    }

    func testStableStreamOrderingAndIdentities() {
        let a = makeStream(url: "https://cdn.example/a.mkv", name: "A", addon: "Torrentio")
        let b = makeStream(url: "https://cdn.example/b.mkv", name: "B", addon: "AIO")
        let debridOnly = NuvioStream(
            url: nil,
            name: "C debrid",
            description: "12 GB",
            addonName: "Torrentio",
            infoHash: "abcdef0123456789abcdef0123456789abcdef01",
            fileIdx: 0
        )
        let shell = NuvioStream(url: nil, name: "Shell", description: "x", addonName: "X")

        // URL / infoHash identities are stable across repeated access.
        XCTAssertEqual(a.id, a.id)
        XCTAssertEqual(a.id, "https://cdn.example/a.mkv")
        XCTAssertEqual(debridOnly.id, "abcdef0123456789abcdef0123456789abcdef01:0")
        XCTAssertEqual(shell.id, shell.id)
        XCTAssertFalse(shell.id.contains("-"), "Fallback id must not be a fresh UUID")

        let groups = [
            AddonStreamGroup(addonId: "t", displayName: "Torrentio", streams: [a, debridOnly], isLoading: false),
            AddonStreamGroup(addonId: "aio", displayName: "AIO", streams: [b], isLoading: false)
        ]
        // "All" preserves add-on group order (Android-style), not alphabetical addon names.
        let all = StreamPickerListBuilder.displayedStreams(
            streams: [a, debridOnly, b],
            groups: groups,
            selectedAddonId: nil,
            sortOption: .default,
            includeDebrid: true
        )
        XCTAssertEqual(all.map(\.id), [a.id, debridOnly.id, b.id])

        // Without debrid, torrent-only streams drop out; order of remaining stays.
        let noDebrid = StreamPickerListBuilder.displayedStreams(
            streams: [a, debridOnly, b],
            groups: groups,
            selectedAddonId: nil,
            sortOption: .default,
            includeDebrid: false
        )
        XCTAssertEqual(noDebrid.map(\.id), [a.id, b.id])
    }

    // MARK: - Helpers

    private func makeStream(
        url: String,
        name: String,
        addon: String,
        subtitles: [NuvioSubtitle] = []
    ) -> NuvioStream {
        NuvioStream(
            url: url,
            name: name,
            description: nil,
            addonName: addon,
            subtitles: subtitles
        )
    }

    private func makeMeta(
        id: String,
        imdbId: String?,
        type: String = "movie",
        videos: [NuvioVideo]? = nil
    ) -> NuvioMeta {
        return NuvioMeta(
            id: id,
            name: "Example",
            description: "Description",
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: imdbId,
            tmdbId: 687163,
            type: type,
            year: 2024,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: ["Director"],
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            status: nil,
            videos: videos,
            trailerYtIds: nil,
            externalRatings: nil
        )
    }

    // MARK: - Addon Transport URLs & Type Equivalence Tests

    func testAddonTransportUrlsPreservesQueryAndEncodesIds() {
        let manifestWithQuery = URL(string: "https://penguplay.com/stremio/manifest.json?token=secret123&profile=main")!
        let streamURL = AddonTransportUrls.buildResourceURL(
            manifestURL: manifestWithQuery,
            resource: "stream",
            type: "series",
            id: "tt1234567:1:5"
        )
        XCTAssertEqual(
            streamURL?.absoluteString,
            "https://penguplay.com/stremio/stream/series/tt1234567%3A1%3A5.json?token=secret123&profile=main"
        )

        let simpleManifest = URL(string: "https://v3-cinemeta.strem.io/manifest.json")!
        let metaURL = AddonTransportUrls.buildResourceURL(
            manifestURL: simpleManifest,
            resource: "meta",
            type: "movie",
            id: "tt9876543"
        )
        XCTAssertEqual(
            metaURL?.absoluteString,
            "https://v3-cinemeta.strem.io/meta/movie/tt9876543.json"
        )

        let pathConfiguredManifest = URL(string: "https://comet.example.com/eyJmb28iOiJiYXIifQ==/manifest.json")!
        let cometStreamURL = AddonTransportUrls.buildResourceURL(
            manifestURL: pathConfiguredManifest,
            resource: "stream",
            type: "series",
            id: "tt1234567:2:3"
        )
        XCTAssertEqual(
            cometStreamURL?.absoluteString,
            "https://comet.example.com/eyJmb28iOiJiYXIifQ==/stream/series/tt1234567%3A2%3A3.json"
        )
    }

    func testSupportsResourceNormalizesTvAndSeriesTypes() throws {
        let manifestJson = """
        {
            "id": "org.pengu.stream",
            "name": "PenguPlay",
            "resources": [
                {
                    "name": "stream",
                    "types": ["tv", "movie"],
                    "idPrefixes": ["tt"]
                }
            ]
        }
        """.data(using: .utf8)!

        let manifest = try JSONDecoder().decode(StreamAddonManifest.self, from: manifestJson)

        // "series" should match "tv"
        XCTAssertTrue(manifest.supportsResource("stream", type: "series", id: "tt1234567:1:1"))
        // "tv" matches "tv"
        XCTAssertTrue(manifest.supportsResource("stream", type: "tv", id: "tt1234567:1:1"))
        // "movie" matches "movie"
        XCTAssertTrue(manifest.supportsResource("stream", type: "movie", id: "tt1234567"))
        // "movies" matches "movie"
        XCTAssertTrue(manifest.supportsResource("stream", type: "movies", id: "tt1234567"))
        // Non-matching id prefix should fail
        XCTAssertFalse(manifest.supportsResource("stream", type: "series", id: "kitsu:1234"))
    }

    // MARK: - Stream Picker Pagination & Lazy Slicing

    private func makePaginationTestStreams(count: Int, addon: String = "Torrentio") -> [NuvioStream] {
        (1...count).map { i in
            NuvioStream(
                url: "https://example.com/stream\(i).mp4",
                name: "Stream \(i) - 1080p",
                description: "\(addon)\n\(i) GB",
                addonName: addon
            )
        }
    }

    func testPaginatedSliceWithEmptyStreamsReturnsEmpty() {
        let empty: [NuvioStream] = []
        let slice = StreamPickerListBuilder.paginatedSlice(streams: empty, limit: 20)
        XCTAssertTrue(slice.isEmpty)
        XCTAssertFalse(StreamPickerListBuilder.hasMorePages(totalCount: 0, currentLimit: 20))
    }

    func testPaginatedSliceWithZeroOrNegativeLimitReturnsEmpty() {
        let streams = makePaginationTestStreams(count: 10)
        XCTAssertTrue(StreamPickerListBuilder.paginatedSlice(streams: streams, limit: 0).isEmpty)
        XCTAssertTrue(StreamPickerListBuilder.paginatedSlice(streams: streams, limit: -5).isEmpty)
    }

    func testPaginatedSliceWithinFirstPage() {
        let streams = makePaginationTestStreams(count: 50)
        let page1 = StreamPickerListBuilder.paginatedSlice(streams: streams, limit: 20)
        XCTAssertEqual(page1.count, 20)
        XCTAssertEqual(page1.first?.name, "Stream 1 - 1080p")
        XCTAssertEqual(page1.last?.name, "Stream 20 - 1080p")
        XCTAssertTrue(StreamPickerListBuilder.hasMorePages(totalCount: streams.count, currentLimit: 20))
    }

    func testPaginatedSliceExpandingLimitLoadsNextPages() {
        let streams = makePaginationTestStreams(count: 50)

        let page1 = StreamPickerListBuilder.paginatedSlice(streams: streams, limit: 20)
        XCTAssertEqual(page1.count, 20)

        let page2 = StreamPickerListBuilder.paginatedSlice(streams: streams, limit: 40)
        XCTAssertEqual(page2.count, 40)
        XCTAssertEqual(page2.first?.name, "Stream 1 - 1080p")
        XCTAssertEqual(page2[19].name, "Stream 20 - 1080p")
        XCTAssertEqual(page2[20].name, "Stream 21 - 1080p")
        XCTAssertEqual(page2.last?.name, "Stream 40 - 1080p")
        XCTAssertTrue(StreamPickerListBuilder.hasMorePages(totalCount: streams.count, currentLimit: 40))

        let page3 = StreamPickerListBuilder.paginatedSlice(streams: streams, limit: 60)
        XCTAssertEqual(page3.count, 50)
        XCTAssertEqual(page3.last?.name, "Stream 50 - 1080p")
        XCTAssertFalse(StreamPickerListBuilder.hasMorePages(totalCount: streams.count, currentLimit: 60))
    }

    func testPaginatedSliceWithLimitExceedingTotalCount() {
        let streams = makePaginationTestStreams(count: 7)
        let slice = StreamPickerListBuilder.paginatedSlice(streams: streams, limit: 20)
        XCTAssertEqual(slice.count, 7)
        XCTAssertFalse(StreamPickerListBuilder.hasMorePages(totalCount: streams.count, currentLimit: 20))
    }

    func testPaginationWithDisplayedStreamsAndAddonFilter() {
        let addon1Streams = makePaginationTestStreams(count: 30, addon: "Torrentio")
        let addon2Streams = makePaginationTestStreams(count: 15, addon: "MediaFusion")
        let allStreams = addon1Streams + addon2Streams

        let group1 = AddonStreamGroup(
            addonId: "torrentio",
            displayName: "Torrentio",
            streams: addon1Streams,
            isLoading: false
        )
        let group2 = AddonStreamGroup(
            addonId: "mediafusion",
            displayName: "MediaFusion",
            streams: addon2Streams,
            isLoading: false
        )

        // All streams: 45 items total, 20 on first page
        let allDisplayed = StreamPickerListBuilder.displayedStreams(
            streams: allStreams,
            groups: [group1, group2],
            selectedAddonId: nil,
            sortOption: .default,
            includeDebrid: true
        )
        XCTAssertEqual(allDisplayed.count, 45)
        let allPage1 = StreamPickerListBuilder.paginatedSlice(streams: allDisplayed, limit: 20)
        XCTAssertEqual(allPage1.count, 20)
        XCTAssertTrue(StreamPickerListBuilder.hasMorePages(totalCount: allDisplayed.count, currentLimit: 20))

        // Filter by MediaFusion: 15 items total, 15 on first page (hasMore is false)
        let filteredDisplayed = StreamPickerListBuilder.displayedStreams(
            streams: allStreams,
            groups: [group1, group2],
            selectedAddonId: "mediafusion",
            sortOption: .default,
            includeDebrid: true
        )
        XCTAssertEqual(filteredDisplayed.count, 15)
        let filteredPage1 = StreamPickerListBuilder.paginatedSlice(streams: filteredDisplayed, limit: 20)
        XCTAssertEqual(filteredPage1.count, 15)
        XCTAssertFalse(StreamPickerListBuilder.hasMorePages(totalCount: filteredDisplayed.count, currentLimit: 20))
    }

    func testSmartPlaybackSelectorEvaluatesFullStreamPool() {
        // Construct 50 streams where only stream 48 has a 4K resolution
        let streams = (1...50).map { i in
            NuvioStream(
                url: "https://example.com/stream\(i).mp4",
                name: i == 48 ? "Movie 4K UHD Remux" : "Movie 720p WEB-DL",
                description: "Size \(i) GB",
                addonName: "Torrentio"
            )
        }

        // Auto-play selector must be able to select the 4K stream regardless of UI page limit
        let best = SmartPlaybackSelector.bestStream(
            from: streams,
            qualityPreference: "Highest",
            subtitleLanguages: [],
            shouldMatchSubtitles: false,
            includeDebrid: true,
            cachedOnly: false
        )
        XCTAssertNotNil(best)
        XCTAssertEqual(best?.name, "Movie 4K UHD Remux")
    }

    func testUnavailableNoticesAreNarrowAndExcludeSmartCandidates() {
        let scheduled = NuvioStream(
            url: "https://example.com/scheduled-4k.mkv",
            name: "Movie 4K UHD",
            description: "Note: Starts in 19 min",
            addonName: "Addon"
        )
        let locked = NuvioStream(
            url: "https://example.com/locked-4k.mkv",
            name: "Movie 2160p",
            description: "🔒\u{FE0F} Locked",
            addonName: "Addon"
        )
        let available = makeStream(
            url: "https://example.com/movie-720p.mkv",
            name: "Movie 720p",
            addon: "Addon"
        )
        let lockedNote = NuvioStream(
            url: "https://example.com/locked-note.mkv",
            name: "Movie",
            description: "Note: Locked",
            addonName: "Addon"
        )
        let upgradeNotice = NuvioStream(
            url: "https://example.com/upgrade.mkv",
            name: "CDN (Premium)",
            description: "🔒 Upgrade to watch",
            addonName: "Premium"
        )
        let signInNotice = NuvioStream(
            url: "https://example.com/login.mkv",
            name: "Stream",
            description: "Sign in required",
            addonName: "Addon"
        )

        XCTAssertEqual(scheduled.unavailabilityReason, "Starts in 19 min.")
        XCTAssertEqual(locked.unavailabilityReason, "This source is locked.")
        XCTAssertEqual(lockedNote.unavailabilityReason, "This source is locked.")
        XCTAssertEqual(upgradeNotice.unavailabilityReason, "This source requires an upgrade to watch.")
        XCTAssertNotNil(signInNotice.unavailabilityReason)

        let lockedTitle = makeStream(url: "https://example.com/locked-title.mkv", name: "Locked", addon: "Addon")
        let lockedInTitle = makeStream(url: "https://example.com/locked-in.mkv", name: "Locked In", addon: "Addon")
        let futureProse = NuvioStream(
            url: "https://example.com/prose.mkv",
            name: "Movie",
            description: "The movie starts in 19 minutes after the recap.",
            addonName: "Addon",
            filename: "Note: Starts in 19 min"
        )
        let premiumNameOnly = makeStream(
            url: "https://example.com/premium.mkv",
            name: "CDN (Premium)",
            addon: "Premium"
        )
        XCTAssertNil(lockedTitle.unavailabilityReason)
        XCTAssertNil(lockedInTitle.unavailabilityReason)
        XCTAssertNil(futureProse.unavailabilityReason)
        XCTAssertNil(premiumNameOnly.unavailabilityReason)

        let best = SmartPlaybackSelector.bestStream(
            from: [scheduled, locked, available],
            qualityPreference: "Highest",
            subtitleLanguages: [],
            shouldMatchSubtitles: false
        )
        XCTAssertEqual(best?.id, available.id, "Smart playback should skip notices and use the next available source")
        XCTAssertNil(SmartPlaybackSelector.bestStream(
            from: [scheduled, locked],
            qualityPreference: "Highest",
            subtitleLanguages: [],
            shouldMatchSubtitles: false
        ), "An all-unavailable pool has no smart candidate")
    }

    func testUnavailableCardsStayManualAndDoNotDisplaceLowQualityFallback() {
        let scheduled = NuvioStream(
            url: "https://example.com/scheduled.mkv",
            name: "Movie 4K",
            description: "Note: Starts in 19 min",
            addonName: "Addon"
        )
        let preview = NuvioStream(
            url: "https://example.com/preview-480p.mkv",
            name: "Movie 480p",
            description: nil,
            addonName: "Preview Addon"
        )

        let automatic = SmartPlaybackSelector.playableStreams(
            from: [scheduled, preview],
            preserveAddonStreams: true
        )
        XCTAssertEqual(automatic.map(\.id), [preview.id], "Top-result pools must exclude the notice and retain the real 480p fallback")

        for preserveAddonStreams in [false, true] {
            let manual = StreamPickerListBuilder.displayedStreams(
                streams: [scheduled, preview],
                groups: [],
                selectedAddonId: nil,
                sortOption: .default,
                includeDebrid: false,
                preserveAddonStreams: preserveAddonStreams
            )
            XCTAssertEqual(Set(manual.map(\.id)), Set([scheduled.id, preview.id]))
        }

        let upgradeShell = NuvioStream(
            url: nil,
            name: "CDN (Premium)",
            description: "🔒 Upgrade to watch",
            addonName: "Premium"
        )
        let manualShells = StreamPickerListBuilder.displayedStreams(
            streams: [upgradeShell],
            groups: [],
            selectedAddonId: nil,
            sortOption: .default,
            includeDebrid: false
        )
        XCTAssertEqual(manualShells.map(\.id), [upgradeShell.id], "URL-less notice shells remain selectable in the manual list")
        XCTAssertTrue(SmartPlaybackSelector.playableStreams(from: [upgradeShell]).isEmpty)
    }

    // MARK: - AIOStreams Heterogeneous Decoding Resilience (#105)

    func testAIOStreamsHeterogeneousResponseDecodesResiliently() throws {
        let json = """
        {
            "streams": [
                {
                    "name": "AIOStream 1",
                    "title": "Movie.2024.1080p.WEBRip",
                    "url": "https://aiostreams.example/playback/rd/stream1.mkv",
                    "fileIdx": "0",
                    "sources": ["tracker:udp://tracker.example:6969", null],
                    "behaviorHints": {
                        "cached": 1,
                        "videoSize": "2147483648",
                        "proxyHeaders": {
                            "request": {
                                "User-Agent": "Nuvio/1.0",
                                "Content-Length": 1024
                            }
                        },
                        "storyboard": {
                            "url": "https://aiostreams.example/storyboard.vtt"
                        }
                    }
                },
                {
                    "name": "AIOStream 2",
                    "title": "Movie.2024.2160p.HDR",
                    "url": "https://aiostreams.example/playback/rd/stream2.mkv",
                    "fileIdx": 2,
                    "behaviorHints": {
                        "isCached": "true",
                        "videoSize": 5368709120.0,
                        "storyboard": "https://aiostreams.example/storyboard2.vtt"
                    }
                }
            ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let streams = decoded.streams
        XCTAssertNotNil(streams)
        XCTAssertEqual(streams?.count, 2)

        let s1 = try XCTUnwrap(streams?.first)
        XCTAssertEqual(s1.fileIdx, 0)
        XCTAssertEqual(s1.sources, ["tracker:udp://tracker.example:6969"])
        XCTAssertEqual(s1.behaviorHints?.cached, true)
        XCTAssertEqual(s1.behaviorHints?.videoSize, 2147483648)
        XCTAssertEqual(s1.behaviorHints?.proxyHeaders?.request?["User-Agent"], "Nuvio/1.0")
        XCTAssertEqual(s1.behaviorHints?.proxyHeaders?.request?["Content-Length"], "1024")
        XCTAssertEqual(s1.behaviorHints?.storyboard, "https://aiostreams.example/storyboard.vtt")

        let s2 = try XCTUnwrap(streams?.last)
        XCTAssertEqual(s2.fileIdx, 2)
        XCTAssertEqual(s2.behaviorHints?.isCached, true)
        XCTAssertEqual(s2.behaviorHints?.videoSize, 5368709120)
        XCTAssertEqual(s2.behaviorHints?.storyboard, "https://aiostreams.example/storyboard2.vtt")

        let nuvio1 = s1.toNuvioStream(addonName: "AIOStreams")
        XCTAssertNotNil(nuvio1)
        XCTAssertEqual(nuvio1?.isCached, true)
        XCTAssertEqual(nuvio1?.fileIdx, 0)
        XCTAssertEqual(nuvio1?.trickplayURL?.absoluteString, "https://aiostreams.example/storyboard.vtt")
    }

    func testLossyStreamListDropsCorruptStreamWithoutFailingArray() throws {
        let json = """
        {
            "streams": [
                {
                    "name": "Valid Stream 1",
                    "url": "https://aiostreams.example/1.mkv"
                },
                "completely-invalid-non-object-stream",
                {
                    "name": "Valid Stream 2",
                    "url": "https://aiostreams.example/2.mkv"
                }
            ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let streams = decoded.streams
        XCTAssertNotNil(streams)
        XCTAssertEqual(streams?.count, 2)
        XCTAssertEqual(streams?.first?.name, "Valid Stream 1")
        XCTAssertEqual(streams?.last?.name, "Valid Stream 2")
    }

    func testBlankAndZeroWidthStreamNamesRemainNilInsteadOfFallingBackToStream() throws {
        let json = """
        {
            "streams": [
                {
                    "name": "",
                    "description": "4K REMUX | 42 GB",
                    "url": "https://aiostreams.example/blank.mkv"
                },
                {
                    "name": "\u{200B}\u{FEFF}",
                    "description": "1080p WEB-DL",
                    "url": "https://aiostreams.example/zwsp.mkv"
                }
            ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let rawStreams = try XCTUnwrap(decoded.streams)
        let streams = rawStreams.compactMap { $0.toNuvioStream(addonName: "AIOStreams") }
        XCTAssertEqual(streams.count, 2)
        XCTAssertNil(streams[0].name)
        XCTAssertEqual(streams[0].description, "4K REMUX | 42 GB")
        XCTAssertNil(streams[1].name)
        XCTAssertEqual(streams[1].description, "1080p WEB-DL")
    }

    func testAddonTransportUrlsSubtitleExtraFormatting() {
        let segment = AddonTransportUrls.buildSubtitleExtraPathSegment(
            videoHash: "8e245d9679d31e12",
            videoSize: 734003200,
            filename: "The Matrix (1999) 1080p.mkv"
        )
        XCTAssertEqual(
            segment,
            "videoHash=8e245d9679d31e12&videoSize=734003200&filename=The%20Matrix%20%281999%29%201080p.mkv"
        )

        let segmentNil = AddonTransportUrls.buildSubtitleExtraPathSegment(
            videoHash: nil,
            videoSize: nil,
            filename: nil
        )
        XCTAssertNil(segmentNil)

        let segmentFilenameOnly = AddonTransportUrls.buildSubtitleExtraPathSegment(
            videoHash: nil,
            videoSize: nil,
            filename: "movie.mp4"
        )
        XCTAssertEqual(segmentFilenameOnly, "filename=movie.mp4")
    }

    func testAddonTransportUrlsBuildSubtitleURL() {
        let manifestURL = URL(string: "https://opensubtitles-v3.strem.io/manifest.json")!
        let urlWithExtras = AddonTransportUrls.buildSubtitleURL(
            manifestURL: manifestURL,
            type: "movie",
            id: "tt0133093",
            videoHash: "8e245d9679d31e12",
            videoSize: 734003200,
            filename: "The Matrix 1999.mkv"
        )
        XCTAssertEqual(
            urlWithExtras?.absoluteString,
            "https://opensubtitles-v3.strem.io/subtitles/movie/tt0133093/videoHash=8e245d9679d31e12&videoSize=734003200&filename=The%20Matrix%201999.mkv.json"
        )

        let urlWithoutExtras = AddonTransportUrls.buildSubtitleURL(
            manifestURL: manifestURL,
            type: "movie",
            id: "tt0133093"
        )
        XCTAssertEqual(
            urlWithoutExtras?.absoluteString,
            "https://opensubtitles-v3.strem.io/subtitles/movie/tt0133093.json"
        )
    }

    func testStreamAddonDecodesVideoHashAndMapsToNuvioStream() throws {
        let json = """
        {
            "streams": [
                {
                    "name": "OpenSubtitles Match",
                    "url": "https://debrid.example/stream.mkv",
                    "behaviorHints": {
                        "videoHash": "8e245d9679d31e12",
                        "videoSize": 1073741824,
                        "filename": "Movie.2024.1080p.mkv"
                    }
                }
            ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let streamDTO = try XCTUnwrap(response.streams?.first)
        XCTAssertEqual(streamDTO.behaviorHints?.videoHash, "8e245d9679d31e12")
        XCTAssertEqual(streamDTO.behaviorHints?.videoSize, 1073741824)
        XCTAssertEqual(streamDTO.behaviorHints?.filename, "Movie.2024.1080p.mkv")

        let stream = try XCTUnwrap(streamDTO.toNuvioStream(addonName: "DebridAddon"))
        XCTAssertEqual(stream.videoHash, "8e245d9679d31e12")
        XCTAssertEqual(stream.videoSize, 1073741824)
        XCTAssertEqual(stream.filename, "Movie.2024.1080p.mkv")
    }

    @MainActor
    func testDMMOpaquePlayRouteInfersShortDiscFilenameForRouting() throws {
        let opaqueURL = "https://selfhost.example/api/stremio/user-123/play/file-token?auth=opaque"
        let json = """
        {
            "streams": [{
                "name": "DMM Cast for Real-Debrid",
                "title": "Movie.2024.1080p.BluRay.iso\\n12.34 GB",
                "url": "\(opaqueURL)"
            }]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let dto = try XCTUnwrap(response.streams?.first)
        let stream = try XCTUnwrap(dto.toNuvioStream(addonName: "DMM Cast for Real-Debrid"))
        XCTAssertEqual(stream.filename, "Movie.2024.1080p.BluRay.iso")
        XCTAssertEqual(stream.url, opaqueURL)

        let url = try XCTUnwrap(URL(string: opaqueURL))
        let request = PlaybackLoadRequest(videoURL: url, filename: stream.filename)
        let policy = PlaybackBackendPolicy.resolve(.init(
            urlString: opaqueURL,
            filename: stream.filename,
            engineSetting: .mpv,
            requiresMPVAudioControls: false,
            assMode: .off
        ))
        XCTAssertEqual(policy.backend, .aether)
        XCTAssertFalse(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: request))
    }

    func testDMMOpaquePlayRouteReconstructsLongWrappedDiscFilename() throws {
        let expectedMidpointFilename = "The.Wonderful.World.Of.Dune.Part.Two.2024.2160p.UHD.BluRay.HEVC.DV.TrueHD.Atmos.Remux.iso"
        let expectedExtensionEdgeFilename = "The.Wonderful.World.Of.Dune.Part.Two.2024.2160p.UHD.BluRay.HEVC.DV.TrueHD.Atmos.Remux.iso"
        XCTAssertGreaterThan(expectedMidpointFilename.count, 60)
        let json = """
        {
            "streams": [
                {
                    "name": "DMM Cast for Real-Debrid",
                    "title": "The.Wonderful.World.Of.Dune.Part.Two.2024.21-\\n60p.UHD.BluRay.HEVC.DV.TrueHD.Atmos.Remux.iso\\nAudio: TrueHD Atmos\\nCredits: DMM",
                    "url": "https://dmm.home.example/api/stremio/user-123/play/midpoint-token?auth=opaque"
                },
                {
                    "name": "DMM Cast for Real-Debrid",
                    "title": "The.Wonderful.World.Of.Dune.Part.Two.2024.2160p.UHD.BluRay.HEVC.DV.TrueHD.Atmos.Remux.i-\\nso\\nAudio: TrueHD Atmos\\nCredits: DMM",
                    "url": "https://dmm.home.example/api/stremio/user-123/play/extension-edge-token?auth=opaque"
                }
            ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let dtos = try XCTUnwrap(response.streams)
        let midpointStream = try XCTUnwrap(dtos[0].toNuvioStream(addonName: "DMM Cast for Real-Debrid"))
        let extensionEdgeStream = try XCTUnwrap(dtos[1].toNuvioStream(addonName: "DMM Cast for Real-Debrid"))
        XCTAssertEqual(midpointStream.filename, expectedMidpointFilename)
        XCTAssertEqual(extensionEdgeStream.filename, expectedExtensionEdgeFilename)
    }

    func testDMMExplicitBehaviorHintAndClientResolveFilenamesPrecedeTitleInference() throws {
        let json = """
        {
            "streams": [
                {
                    "name": "DMM Cast for Real-Debrid",
                    "title": "Inferred.behavior.iso",
                    "url": "https://dmm.example/api/stremio/user/play/behavior-token",
                    "behaviorHints": { "filename": "Behavior.filename.mkv" },
                    "clientResolve": { "filename": "Resolve.filename.iso" }
                },
                {
                    "name": "DMM Cast for Real-Debrid",
                    "title": "Inferred.resolve.iso",
                    "url": "https://dmm.example/api/stremio/user/play/resolve-token",
                    "clientResolve": { "filename": "Resolve.filename.mkv" }
                }
            ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let dtos = try XCTUnwrap(response.streams)
        let behaviorHintStream = try XCTUnwrap(dtos[0].toNuvioStream(addonName: "DMM Cast for Real-Debrid"))
        let resolveStream = try XCTUnwrap(dtos[1].toNuvioStream(addonName: "DMM Cast for Real-Debrid"))
        XCTAssertEqual(behaviorHintStream.filename, "Behavior.filename.mkv")
        XCTAssertEqual(resolveStream.filename, "Resolve.filename.mkv")
    }

    func testDMMFilenameInferenceRequiresDiscFirstLineExactAddonAndExactPlayPath() throws {
        let json = """
        {
            "streams": [
                {
                    "title": "Movie.2024.1080p.WEB-DL.mkv\\nAudio: DTS-HD MA.iso\\nCredits: backup.iso",
                    "url": "https://dmm.example/api/stremio/user/play/valid-token"
                },
                {
                    "title": "Movie.iso",
                    "url": "https://dmm.example/api/stremio/user/play"
                },
                {
                    "title": "Movie.iso",
                    "url": "https://dmm.example/api/stremio//play/empty-user"
                },
                {
                    "title": "Movie.iso",
                    "url": "https://dmm.example/api/stremio/user/play/"
                },
                {
                    "title": "Movie.iso",
                    "url": "https://dmm.example/api/stremio/user/play/extra/path"
                },
                {
                    "title": "Movie.iso",
                    "url": "https://dmm.example/api/stremio/user/stream/not-play"
                },
                {
                    "title": "Movie.iso",
                    "url": "https://dmm.example/api/stremio/user/play/other-addon"
                }
            ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(StreamAddonResponse.self, from: json)
        let dtos = try XCTUnwrap(response.streams)
        let dmmFilenames = dtos.prefix(6).map {
            $0.toNuvioStream(addonName: "DMM Cast for Real-Debrid")?.filename
        }
        XCTAssertEqual(dmmFilenames, [nil, nil, nil, nil, nil, nil])
        XCTAssertNil(dtos[6].toNuvioStream(addonName: "Some Other Addon")?.filename)
    }

    func testOpenSubtitlesHasherComputesDeterministicChecksum() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let fileURL = tempDir.appendingPathComponent("test_hasher_\\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        // Create a 131072-byte (128 KB) buffer with known contents:
        // first 64KB filled with 0x01, second 64KB filled with 0x02.
        var data = Data(count: 131072)
        data.withUnsafeMutableBytes { ptr in
            ptr.baseAddress!.initializeMemory(as: UInt8.self, repeating: 0x01, count: 65536)
            (ptr.baseAddress! + 65536).initializeMemory(as: UInt8.self, repeating: 0x02, count: 65536)
        }
        try data.write(to: fileURL)

        let result = OpenSubtitlesHasher.computeHashAndSize(for: fileURL)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.size, 131072)
        XCTAssertEqual(result?.hash.count, 16)

        let hashOnly = OpenSubtitlesHasher.computeHash(for: fileURL)
        XCTAssertEqual(hashOnly, result?.hash)

        // File under 64KB should return nil
        let smallFileURL = tempDir.appendingPathComponent("test_small_\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: smallFileURL) }
        try Data(count: 1024).write(to: smallFileURL)
        XCTAssertNil(OpenSubtitlesHasher.computeHash(for: smallFileURL))
    }

    func testCachedOnlyFilterPreservesDirectPenguStreams() {
        let penguStream = NuvioStream(
            url: "https://penguplay.com/stremio/stream/series/tt1234567%3A1%3A1.json?token=secret123",
            name: "1080p WEB-DL",
            description: "PenguPlay Direct",
            addonName: "PenguPlay"
        )
        let uncachedTorrentio = NuvioStream(
            url: "https://cdn.example/u.mkv",
            name: "1080p WEB-DL",
            description: "12 GB",
            addonName: "Torrentio"
        )

        let playable = SmartPlaybackSelector.playableStreams(
            from: [penguStream, uncachedTorrentio],
            includeDebrid: false,
            cachedOnly: true
        )

        XCTAssertTrue(playable.contains(where: { $0.id == penguStream.id }))
        XCTAssertFalse(playable.contains(where: { $0.id == uncachedTorrentio.id }))
        XCTAssertTrue(penguStream.isLikelyCached)
        XCTAssertFalse(uncachedTorrentio.isLikelyCached)
    }

    func testFetchStreamsReturnsEmptyOn404NotFound() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockStreamHTTPURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { MockStreamHTTPURLProtocol.handler = nil }

        MockStreamHTTPURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 404,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data("{\"streams\":[]}".utf8))
        }

        let streams = try await StreamsRepository.fetchStreams(
            from: URL(string: "https://peerflix.example/stream/movie/tt31349844.json")!,
            addonName: "Peerflix",
            logo: nil,
            session: session
        )
        XCTAssertEqual(streams, [])
    }

    func testFetchStreamsThrowsOn500InternalServerError() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockStreamHTTPURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { MockStreamHTTPURLProtocol.handler = nil }

        MockStreamHTTPURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 500,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data("private response body should not appear".utf8))
        }

        do {
            _ = try await StreamsRepository.fetchStreams(
                from: URL(string: "https://peerflix.example/stream/movie/tt31349844.json")!,
                addonName: "Peerflix",
                logo: nil,
                session: session
            )
            XCTFail("Expected URLError to be thrown on 500 status code")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
            XCTAssertTrue(error.localizedDescription.contains("HTTP 500"))
            XCTAssertFalse(error.localizedDescription.contains("peerflix.example"))
            XCTAssertFalse(error.localizedDescription.contains("private response body"))
        }
    }

    // MARK: - AIOStreams Custom Name Sync & Display (#395)

    func testStreamAddonPreferenceCodingBackwardCompatibility() throws {
        // Legacy JSON without "name" field
        let legacyJSON = """
        [{"url":"https://aiostreams.elfhosted.com/1/manifest.json","enabled":true}]
        """
        let decodedLegacy = try JSONDecoder().decode([StreamAddonPreference].self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.count, 1)
        XCTAssertEqual(decodedLegacy[0].url, "https://aiostreams.elfhosted.com/1/manifest.json")
        XCTAssertTrue(decodedLegacy[0].enabled)
        XCTAssertNil(decodedLegacy[0].name)

        // Modern JSON with custom "name" field
        let modernPref = StreamAddonPreference(
            url: "https://aiostreams.elfhosted.com/1/manifest.json",
            enabled: true,
            name: "AIOStreams - 4K Remux"
        )
        let modernData = try JSONEncoder().encode([modernPref])
        let decodedModern = try JSONDecoder().decode([StreamAddonPreference].self, from: modernData)
        XCTAssertEqual(decodedModern.count, 1)
        XCTAssertEqual(decodedModern[0].name, "AIOStreams - 4K Remux")
    }

    func testAIOStreamsDisplayNamePriority() throws {
        let suiteName = "NuvioTVTests.AIOStreamsNameSync.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let aioURL1 = try XCTUnwrap(URL(string: "https://aiostreams.elfhosted.com/movies/manifest.json"))
        let aioURL2 = try XCTUnwrap(URL(string: "https://aiostreams.elfhosted.com/shows/manifest.json"))
        let aioURLDefault = try XCTUnwrap(URL(string: "https://aiostreams.elfhosted.com/default/manifest.json"))

        let preferences = [
            StreamAddonPreference(url: aioURL1.absoluteString, enabled: true, name: "AIOStreams Movies"),
            StreamAddonPreference(url: aioURL2.absoluteString, enabled: true, name: "AIOStreams Shows"),
            StreamAddonPreference(url: aioURLDefault.absoluteString, enabled: true, name: nil)
        ]
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(preferences, in: defaults)

        // Custom names override generic manifest name "AIOStreams"
        let name1 = CinemetaCatalogRepository.streamAddonDisplayName(for: aioURL1, manifestName: "AIOStreams", in: defaults)
        let name2 = CinemetaCatalogRepository.streamAddonDisplayName(for: aioURL2, manifestName: "AIOStreams", in: defaults)
        XCTAssertEqual(name1, "AIOStreams Movies")
        XCTAssertEqual(name2, "AIOStreams Shows")

        // Without custom name, falls back to manifest displayName
        let nameManifest = CinemetaCatalogRepository.streamAddonDisplayName(for: aioURLDefault, manifestName: "Custom Manifest Name", in: defaults)
        XCTAssertEqual(nameManifest, "Custom Manifest Name")

        // Without custom name or manifest displayName, falls back to host-based streamAddonName
        let nameFallback = CinemetaCatalogRepository.streamAddonDisplayName(for: aioURLDefault, manifestName: nil, in: defaults)
        XCTAssertEqual(nameFallback, "AIOStreams")
    }

    func testNormalizedPreferencesPreservesAndMergesNames() throws {
        let suiteName = "NuvioTVTests.NormalizedPrefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = [
            StreamAddonPreference(url: "https://aiostreams.example/manifest.json", enabled: true, name: "AIO 1"),
            StreamAddonPreference(url: "https://aiostreams.example/manifest.json", enabled: false, name: "AIO Updated")
        ]
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(prefs, in: defaults)
        let configured = CinemetaCatalogRepository.configuredStreamAddonPreferences(in: defaults)

        XCTAssertEqual(configured.count, 1)
        XCTAssertEqual(configured[0].name, "AIO 1")
    }

    func testBaseContentIdExtractsExpectedRoot() {
        XCTAssertEqual(StreamsRepository.baseContentId(from: "tt1856101"), "tt1856101")
        XCTAssertEqual(StreamsRepository.baseContentId(from: "tt0903747:1:2"), "tt0903747")
        XCTAssertEqual(StreamsRepository.baseContentId(from: "tmdb:335984"), "tmdb:335984")
        XCTAssertEqual(StreamsRepository.baseContentId(from: "tmdb:1396:1:2"), "tmdb:1396")
        XCTAssertEqual(StreamsRepository.baseContentId(from: "jellyfin-server1-item1"), "jellyfin-server1-item1")
        XCTAssertEqual(StreamsRepository.baseContentId(from: "jellyfin-server1-series1:2:3"), "jellyfin-server1-series1")
    }

    @MainActor
    func testJellyfinLibraryIndexTitlesMatching() throws {
        let serverID = "srv-\(UUID().uuidString)"
        let title = JellyfinIndexedTitle(
            contentId: "jellyfin-\(serverID)-item42",
            serverID: serverID,
            libraryID: "lib1",
            libraryName: "Movies",
            itemId: "item42",
            type: "movie",
            name: "Blade Runner 2049",
            overview: "A young blade runner...",
            year: 2017,
            genres: ["Sci-Fi"],
            communityRating: 8.0,
            officialRating: "R",
            premiereDate: "2017-10-06",
            runTimeTicks: 164 * 60 * 10_000_000,
            imdbId: "tt1856101",
            tmdbId: 335984,
            primaryImageTag: "tag1",
            backdropImageTag: "tag2",
            cast: ["Ryan Gosling"],
            directors: ["Denis Villeneuve"],
            items: [
                JellyfinIndexedItem(
                    itemId: "item42",
                    container: "mkv",
                    size: 15_000_000_000,
                    season: nil,
                    episode: nil,
                    episodeName: nil,
                    episodeOverview: nil,
                    episodePremiereDate: nil,
                    episodeImageTag: nil
                )
            ]
        )

        try JellyfinLibraryIndex.shared.replace(titles: [title], forServerID: serverID)
        defer { JellyfinLibraryIndex.shared.removeAll(forServerID: serverID) }

        // Match by synthetic contentId
        XCTAssertEqual(JellyfinLibraryIndex.shared.titles(matching: "jellyfin-\(serverID)-item42").count, 1)
        // Match by raw itemId
        XCTAssertEqual(JellyfinLibraryIndex.shared.titles(matching: "item42").count, 1)
        // Match by canonical IMDb ID (what NuvioMeta.streamId outputs for Blade Runner 2049)
        XCTAssertEqual(JellyfinLibraryIndex.shared.titles(matching: "tt1856101").count, 1)
        XCTAssertEqual(JellyfinLibraryIndex.shared.titles(matching: "imdb:1856101").count, 1)
        XCTAssertEqual(JellyfinLibraryIndex.shared.titles(matching: "1856101").count, 1)
        // Match by TMDB ID
        XCTAssertEqual(JellyfinLibraryIndex.shared.titles(matching: "tmdb:335984").count, 1)
        // Non-matches
        XCTAssertTrue(JellyfinLibraryIndex.shared.titles(matching: "tt9999999").isEmpty)
        XCTAssertTrue(JellyfinLibraryIndex.shared.titles(matching: "tmdb:9999999").isEmpty)
        XCTAssertTrue(JellyfinLibraryIndex.shared.titles(matching: "").isEmpty)
    }

    @MainActor
    func testJellyfinCredentialStoreScopesOverwritesAndDeletesTokens() {
        let previousStorage = JellyfinCredentialStore.storage
        JellyfinCredentialStore.storage = MemoryJellyfinCredentialStorage()
        defer { JellyfinCredentialStore.storage = previousStorage }

        XCTAssertTrue(JellyfinCredentialStore.save("first", forServerID: "server-a", profileScope: "profile-a"))
        XCTAssertTrue(JellyfinCredentialStore.save("other-profile", forServerID: "server-a", profileScope: "profile-b"))
        XCTAssertTrue(JellyfinCredentialStore.save("other-server", forServerID: "server-b", profileScope: "profile-a"))
        XCTAssertEqual(JellyfinCredentialStore.token(forServerID: "server-a", profileScope: "profile-a"), "first")
        XCTAssertEqual(JellyfinCredentialStore.token(forServerID: "server-a", profileScope: "profile-b"), "other-profile")
        XCTAssertEqual(JellyfinCredentialStore.token(forServerID: "server-b", profileScope: "profile-a"), "other-server")

        XCTAssertTrue(JellyfinCredentialStore.save("replacement", forServerID: "server-a", profileScope: "profile-a"))
        XCTAssertEqual(JellyfinCredentialStore.token(forServerID: "server-a", profileScope: "profile-a"), "replacement")
        XCTAssertTrue(JellyfinCredentialStore.remove(forServerID: "server-a", profileScope: "profile-a"))
        XCTAssertEqual(JellyfinCredentialStore.token(forServerID: "server-a", profileScope: "profile-a"), "")
        XCTAssertEqual(JellyfinCredentialStore.token(forServerID: "server-a", profileScope: "profile-b"), "other-profile")

        XCTAssertTrue(JellyfinCredentialStore.save("", forServerID: "server-a", profileScope: "profile-b"))
        XCTAssertEqual(JellyfinCredentialStore.token(forServerID: "server-a", profileScope: "profile-b"), "")
    }

    @MainActor
    func testJellyfinMetadataCanUseAnAlreadyIndexedTitle() async throws {
        let previousCredentialStorage = JellyfinCredentialStore.storage
        JellyfinCredentialStore.storage = MemoryJellyfinCredentialStorage()
        defer { JellyfinCredentialStore.storage = previousCredentialStorage }

        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        ProfileSettings.setActiveProfile("jellyfin-meta-\(UUID().uuidString)", isPrimary: false)
        defer {
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
        }

        let firstServerID = "srv-\(UUID().uuidString)"
        let secondServerID = "srv-\(UUID().uuidString)"
        for (serverID, name) in [(firstServerID, "First server"), (secondServerID, "Second server")] {
            JellyfinServerStore.shared.upsert(JellyfinServerConfig(
                id: serverID,
                displayName: name,
                baseURLString: "http://127.0.0.1:8096",
                userId: "user-\(serverID)",
                syncAutomatically: false
            ))
            JellyfinCredentialStore.save("test-token-\(serverID)", forServerID: serverID)
        }
        defer {
            JellyfinServerStore.shared.remove(secondServerID)
            JellyfinServerStore.shared.remove(firstServerID)
        }

        func indexedTitle(serverID: String, name: String, contentId: String? = nil) -> JellyfinIndexedTitle {
            JellyfinIndexedTitle(
                contentId: contentId ?? JellyfinLibraryIndex.contentId(serverID: serverID, itemId: "shared-item"),
                serverID: serverID,
                libraryID: "movies",
                libraryName: "Movies",
                itemId: "shared-item",
                type: "series",
                name: name,
                overview: nil,
                year: nil,
                genres: nil,
                communityRating: nil,
                officialRating: nil,
                premiereDate: nil,
                runTimeTicks: nil,
                imdbId: nil,
                tmdbId: nil,
                primaryImageTag: nil,
                backdropImageTag: nil,
                cast: nil,
                directors: nil,
                items: [
                    JellyfinIndexedItem(
                        itemId: "episode-\(serverID)",
                        container: "mkv",
                        size: 1_000,
                        season: 1,
                        episode: 1,
                        episodeName: "Pilot",
                        episodeOverview: nil,
                        episodePremiereDate: nil,
                        episodeImageTag: nil
                    )
                ]
            )
        }

        let firstTitle = indexedTitle(serverID: firstServerID, name: "First title")
        let secondTitle = indexedTitle(serverID: secondServerID, name: "Second title")
        try JellyfinLibraryIndex.shared.replace(titles: [firstTitle], forServerID: firstServerID)
        try JellyfinLibraryIndex.shared.replace(titles: [secondTitle], forServerID: secondServerID)

        let firstMeta = try XCTUnwrap(JellyfinLibraryIndex.shared.meta(for: firstTitle))
        let secondMeta = try XCTUnwrap(JellyfinLibraryIndex.shared.meta(for: secondTitle))
        XCTAssertEqual(firstMeta.name, "First title")
        XCTAssertEqual(secondMeta.name, "Second title")
        XCTAssertEqual(firstMeta.videos?.first?.id, "\(firstTitle.contentId):1:1")
        XCTAssertEqual(secondMeta.videos?.first?.id, "\(secondTitle.contentId):1:1")

        let rawIDResult = await JellyfinLibraryIndex.shared.meta(forContentId: "shared-item")
        let rawIDMeta = try XCTUnwrap(rawIDResult)
        XCTAssertEqual(rawIDMeta.name, "First title")
        XCTAssertEqual(rawIDMeta.videos?.first?.id, "shared-item:1:1")
        let secondMetaByID = await JellyfinLibraryIndex.shared.meta(forContentId: secondTitle.contentId)
        XCTAssertEqual(secondMetaByID?.name, "Second title")

        let duplicateContentIDTitle = indexedTitle(
            serverID: secondServerID,
            name: "Duplicate content ID",
            contentId: firstTitle.contentId
        )
        let firstTitleByID = TVHomeView.jellyfinFirstTitleByID([firstTitle, secondTitle, duplicateContentIDTitle])
        XCTAssertEqual(firstTitleByID[firstTitle.contentId]?.name, "First title")
        XCTAssertEqual(firstTitleByID["shared-item"]?.name, "First title")
    }

    @MainActor
    func testJellyfinStreamGroupResolvesWhenPlayUsesImdbStreamId() async throws {
        let previousCredentialStorage = JellyfinCredentialStore.storage
        JellyfinCredentialStore.storage = MemoryJellyfinCredentialStorage()
        defer { JellyfinCredentialStore.storage = previousCredentialStorage }

        let suiteName = "NuvioTVTests.JellyfinPlay.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "jellyfin-play-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        let credentialProfileScope = ProfileSettings.activeProfileScope
        defer {
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            }
        }

        // Configure Jellyfin server
        let serverID = "srv-\(UUID().uuidString)"
        let server = JellyfinServerConfig(
            id: serverID,
            displayName: "Home Jellyfin",
            baseURLString: "http://127.0.0.1:8096",
            authKind: .apiKey,
            username: "user",
            userId: "uid-1",
            selectedLibraryIDs: ["lib-1"],
            lastSyncDate: Date(),
            lastSyncTitleCount: 1,
            syncAutomatically: false
        )
        JellyfinServerStore.shared.upsert(server)
        let testToken = "test-token-123"
        XCTAssertTrue(JellyfinCredentialStore.save(
            testToken,
            forServerID: serverID,
            profileScope: credentialProfileScope
        ), "Jellyfin API key should be saved for the active profile")
        XCTAssertEqual(
            JellyfinCredentialStore.token(forServerID: serverID, profileScope: credentialProfileScope),
            testToken,
            "Jellyfin API key should be readable from the active profile scope"
        )
        defer {
            JellyfinCredentialStore.remove(forServerID: serverID, profileScope: credentialProfileScope)
            JellyfinServerStore.shared.remove(serverID)
        }

        // Index Blade Runner 2049 with IMDb id tt1856101
        let title = JellyfinIndexedTitle(
            contentId: "jellyfin-\(serverID)-item42",
            serverID: serverID,
            libraryID: "lib-1",
            libraryName: "Movies",
            itemId: "item42",
            type: "movie",
            name: "Blade Runner 2049",
            overview: "A young blade runner...",
            year: 2017,
            genres: ["Sci-Fi"],
            communityRating: 8.0,
            officialRating: "R",
            premiereDate: "2017-10-06",
            runTimeTicks: 164 * 60 * 10_000_000,
            imdbId: "tt1856101",
            tmdbId: 335984,
            primaryImageTag: "tag1",
            backdropImageTag: "tag2",
            cast: ["Ryan Gosling"],
            directors: ["Denis Villeneuve"],
            items: [
                JellyfinIndexedItem(
                    itemId: "item42",
                    container: "mkv",
                    size: 15_000_000_000,
                    season: nil,
                    episode: nil,
                    episodeName: nil,
                    episodeOverview: nil,
                    episodePremiereDate: nil,
                    episodeImageTag: nil
                )
            ]
        )
        try JellyfinLibraryIndex.shared.replace(titles: [title], forServerID: serverID)

        // Clear any external add-ons so only local sources are evaluated (matching #401 reproduction)
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([], in: ProfileSettings.current)

        // When user plays, NuvioMeta.streamId substitutes IMDb ID "tt1856101"
        let streams = await StreamsRepository.shared.collectStreams(type: "movie", videoId: "tt1856101", forceRefresh: true)

        XCTAssertFalse(streams.isEmpty, "Jellyfin stream should be resolved for IMDb ID tt1856101")
        XCTAssertEqual(streams.first?.addonName, "Jellyfin")
        XCTAssertEqual(streams.first?.name, "Home Jellyfin")
        let streamURL = try XCTUnwrap(streams.first?.url)
        let streamURLComponents = try XCTUnwrap(URLComponents(string: streamURL))
        XCTAssertTrue(streamURLComponents.path.contains("Videos/item42/stream"))
        XCTAssertEqual(
            streamURLComponents.queryItems?.first(where: { $0.name == "api_key" })?.value,
            testToken
        )

        // Verify discovery state does not report "No compatible add-ons"
        let state = StreamsRepository.shared.state
        XCTAssertNil(state.emptyStateReason, "Empty state reason should be nil when Jellyfin stream is present")
        let jellyfinGroup = state.groups.first(where: { $0.addonId == "local.jellyfin" })
        XCTAssertNotNil(jellyfinGroup)
        XCTAssertEqual(jellyfinGroup?.streams.count, 1)
    }

    @MainActor
    func testJellyfinStreamGroupResolvesSeriesEpisodeWhenUsingCanonicalEpisodeStreamId() async throws {
        let previousCredentialStorage = JellyfinCredentialStore.storage
        JellyfinCredentialStore.storage = MemoryJellyfinCredentialStorage()
        defer { JellyfinCredentialStore.storage = previousCredentialStorage }

        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "jellyfin-series-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        defer {
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            }
        }

        let serverID = "srv-\(UUID().uuidString)"
        let server = JellyfinServerConfig(
            id: serverID,
            displayName: "Home Jellyfin",
            baseURLString: "http://127.0.0.1:8096",
            authKind: .apiKey,
            username: "user",
            userId: "uid-1",
            selectedLibraryIDs: ["lib-shows"],
            lastSyncDate: Date(),
            lastSyncTitleCount: 1,
            syncAutomatically: false
        )
        JellyfinServerStore.shared.upsert(server)
        let testToken = "test-token-series"
        XCTAssertTrue(JellyfinCredentialStore.save(testToken, forServerID: serverID))
        defer {
            JellyfinCredentialStore.remove(forServerID: serverID)
            JellyfinServerStore.shared.remove(serverID)
        }

        let seriesTitle = JellyfinIndexedTitle(
            contentId: "jellyfin-\(serverID)-series100",
            serverID: serverID,
            libraryID: "lib-shows",
            libraryName: "TV Shows",
            itemId: "series100",
            type: "series",
            name: "Breaking Bad",
            overview: "Chemistry teacher...",
            year: 2008,
            genres: ["Drama"],
            communityRating: 9.5,
            officialRating: "TV-MA",
            premiereDate: "2008-01-20",
            runTimeTicks: 48 * 60 * 10_000_000,
            imdbId: "tt0903747",
            tmdbId: 1396,
            primaryImageTag: "tag1",
            backdropImageTag: "tag2",
            cast: ["Bryan Cranston"],
            directors: ["Vince Gilligan"],
            items: [
                JellyfinIndexedItem(
                    itemId: "ep-s1e1",
                    container: "mp4",
                    size: 2_000_000_000,
                    season: 1,
                    episode: 1,
                    episodeName: "Pilot",
                    episodeOverview: nil,
                    episodePremiereDate: nil,
                    episodeImageTag: nil
                ),
                JellyfinIndexedItem(
                    itemId: "ep-s1e2",
                    container: "mp4",
                    size: 2_100_000_000,
                    season: 1,
                    episode: 2,
                    episodeName: "Cat's in the Bag...",
                    episodeOverview: nil,
                    episodePremiereDate: nil,
                    episodeImageTag: nil
                )
            ]
        )
        try JellyfinLibraryIndex.shared.replace(titles: [seriesTitle], forServerID: serverID)
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([], in: ProfileSettings.current)

        // Episode play uses canonicalEpisodeStreamId e.g. "tt0903747:1:2"
        let streams = await StreamsRepository.shared.collectStreams(type: "series", videoId: "tt0903747:1:2", forceRefresh: true)

        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(streams.first?.addonName, "Jellyfin")
        let streamURL = try XCTUnwrap(streams.first?.url)
        let streamURLComponents = try XCTUnwrap(URLComponents(string: streamURL))
        XCTAssertTrue(streamURLComponents.path.contains("Videos/ep-s1e2/stream"))
        XCTAssertEqual(
            streamURLComponents.queryItems?.first(where: { $0.name == "api_key" })?.value,
            testToken
        )
    }

    @MainActor
    func testEmbyStreamGroupResolvesUnderLocalEmbyWhenPlayUsesImdbStreamId() async throws {
        let previousCredentialStorage = JellyfinCredentialStore.storage
        JellyfinCredentialStore.storage = MemoryJellyfinCredentialStorage()
        defer { JellyfinCredentialStore.storage = previousCredentialStorage }

        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "emby-play-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        defer {
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            }
        }

        let serverID = "emby-srv-\(UUID().uuidString)"
        let server = JellyfinServerConfig(
            id: serverID,
            displayName: "Living Room Emby",
            baseURLString: "http://192.168.1.90:8096/emby",
            serverKind: .emby,
            authKind: .login,
            username: "alice",
            userId: "emby-user-1",
            selectedLibraryIDs: ["lib-movies"]
        )
        JellyfinServerStore.shared.upsert(server)
        let testToken = "emby-token-movie"
        XCTAssertTrue(JellyfinCredentialStore.save(testToken, forServerID: serverID))
        defer {
            JellyfinCredentialStore.remove(forServerID: serverID)
            JellyfinServerStore.shared.remove(serverID)
        }

        let movieTitle = JellyfinIndexedTitle(
            contentId: JellyfinLibraryIndex.contentId(serverID: serverID, itemId: "emby-item-99"),
            serverID: serverID,
            libraryID: "lib-movies",
            libraryName: "Movies",
            itemId: "emby-item-99",
            type: "movie",
            name: "Fight Club",
            overview: nil,
            year: 1999,
            genres: ["Drama"],
            communityRating: 8.8,
            officialRating: "R",
            premiereDate: "1999-10-15",
            runTimeTicks: 139 * 60 * 10_000_000,
            imdbId: "tt0137523",
            tmdbId: 550,
            primaryImageTag: nil,
            backdropImageTag: nil,
            cast: nil,
            directors: nil,
            items: [
                JellyfinIndexedItem(
                    itemId: "emby-item-99",
                    container: "mkv",
                    size: 5_000_000_000,
                    mediaSourceId: "emby-ms-99"
                )
            ]
        )
        try JellyfinLibraryIndex.shared.replace(titles: [movieTitle], forServerID: serverID)
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([], in: ProfileSettings.current)

        let streams = await StreamsRepository.shared.collectStreams(type: "movie", videoId: "tt0137523", forceRefresh: true)

        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(streams.first?.addonName, "Emby")
        XCTAssertEqual(streams.first?.name, "Living Room Emby")
        XCTAssertEqual(streams.first?.addonLogoURL, IntegrationLogo.emby.streamLogoReference)

        let streamURL = try XCTUnwrap(streams.first?.url)
        let components = try XCTUnwrap(URLComponents(string: streamURL))
        XCTAssertEqual(components.path, "/emby/Videos/emby-item-99/stream.mkv")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["Static"], "true")
        XCTAssertEqual(query["MediaSourceId"], "emby-ms-99")
        XCTAssertEqual(query["api_key"], testToken)

        let state = StreamsRepository.shared.state
        XCTAssertNil(state.emptyStateReason)
        let embyGroup = state.groups.first(where: { $0.addonId == "local.emby" })
        XCTAssertEqual(embyGroup?.displayName, "Emby")
        XCTAssertEqual(embyGroup?.streams.count, 1)
        XCTAssertNil(state.groups.first(where: { $0.addonId == "local.jellyfin" }))
    }

    func testAddonPrefixedIMDbIDIsTheIMDbIDWithTheEpisodeKept() {
        XCTAssertEqual(StreamsRepository.imdbRequestID(forAddonPrefixed: "addon:tt0944947"), "tt0944947")
        XCTAssertEqual(StreamsRepository.imdbRequestID(forAddonPrefixed: "addon:tt0944947:1:2"), "tt0944947:1:2")
        XCTAssertEqual(StreamsRepository.imdbRequestID(forAddonPrefixed: "addon:TT0944947:0:3"), "tt0944947:0:3")
        // An IMDb id without a prefix, other id schemes and anything that isn't an episode stay as they are.
        XCTAssertNil(StreamsRepository.imdbRequestID(forAddonPrefixed: "tt0944947"))
        XCTAssertNil(StreamsRepository.imdbRequestID(forAddonPrefixed: "tt0944947:1:2"))
        XCTAssertNil(StreamsRepository.imdbRequestID(forAddonPrefixed: "kitsu:47759:1"))
        XCTAssertNil(StreamsRepository.imdbRequestID(forAddonPrefixed: "tmdb:1399:1:1"))
        XCTAssertNil(StreamsRepository.imdbRequestID(forAddonPrefixed: "addon:tt0944947:special"))
        XCTAssertNil(StreamsRepository.imdbRequestID(forAddonPrefixed: "addon:tt0944947:1:0"))
        XCTAssertNil(StreamsRepository.imdbRequestID(forAddonPrefixed: ":tt0944947"))
    }

    func testAddOnsThatTakeIMDbIDsAreAskedByTheIMDbIDOfAnAddonPrefixedTitle() async throws {
        func manifest(_ json: String) throws -> StreamAddonManifest {
            try JSONDecoder().decode(StreamAddonManifest.self, from: Data(json.utf8))
        }
        let imdbOnly = try manifest(#"{"id":"imdb","resources":["stream","subtitles"],"types":["movie","series"],"idPrefixes":["tt"]}"#)
        let ownPrefix = try manifest(#"{"id":"own","resources":["stream"],"types":["movie","series"],"idPrefixes":["addon:"]}"#)

        for (type, videoId, imdbID) in [("series", "addon:tt0944947:1:2", "tt0944947:1:2"), ("movie", "addon:tt0133093", "tt0133093")] {
            for resource in ["stream", "subtitles"] {
                let alternatives = await StreamsRepository.aniListAlternatives(
                    for: videoId, type: type, resource: resource, manifests: [imdbOnly, ownPrefix]
                )
                XCTAssertEqual(alternatives.first, imdbID, "\(videoId) \(resource)")
                XCTAssertEqual(
                    AniListStreamIds.requestID(for: imdbOnly, resource: resource, type: type, videoId: videoId, alternatives: alternatives),
                    imdbID
                )
            }
            // An add-on that takes the prefixed id is still asked by it.
            let alternatives = await StreamsRepository.aniListAlternatives(
                for: videoId, type: type, resource: "stream", manifests: [imdbOnly, ownPrefix]
            )
            XCTAssertEqual(
                AniListStreamIds.requestID(for: ownPrefix, resource: "stream", type: type, videoId: videoId, alternatives: alternatives),
                videoId
            )
            let pluginID = await StreamsRepository.pluginVideoId(for: videoId)
            XCTAssertEqual(pluginID, imdbID)
        }

        // An IMDb id is asked as it is, and needs no other id.
        let plain = await StreamsRepository.aniListAlternatives(
            for: "tt0944947:1:2", type: "series", resource: "stream", manifests: [imdbOnly]
        )
        XCTAssertEqual(plain, [])
    }

    // MARK: - Library & Cloud Subtitle ID Resolution

    func testMetaSubtitleContentIdResolvesCanonicalLibraryAndEpisodeIDs() {
        let plexMovie = makeMeta(id: "plex-srv-1", imdbId: "tt0133093", type: "movie")
        XCTAssertEqual(plexMovie.subtitleContentId(currentEpisode: nil), "tt0133093")

        let ep2 = NuvioVideo(id: "plex-srv-2:1:2", title: "Cat's in the Bag...", season: 1, episode: 2)
        let plexSeries = makeMeta(id: "plex-srv-2", imdbId: "tt0903747", type: "series", videos: [ep2])
        XCTAssertEqual(plexSeries.subtitleContentId(currentEpisode: ep2), "tt0903747:1:2")
        XCTAssertEqual(
            plexSeries.subtitleContentId(currentEpisode: nil, subtitle: "S1 · E2"),
            "tt0903747:1:2"
        )

        let jellyfinNoImdb = makeMeta(id: "jellyfin-srv-3", imdbId: nil, type: "series")
        XCTAssertEqual(
            jellyfinNoImdb.subtitleContentId(currentEpisode: nil, subtitle: "S2 · E5"),
            "jellyfin-srv-3:2:5"
        )
        XCTAssertEqual(
            jellyfinNoImdb.subtitleContentId(
                currentEpisode: nil,
                subtitle: "",
                streamURL: "https://nas.example/Shows/Show.S03E07.1080p.mkv"
            ),
            "jellyfin-srv-3:3:7"
        )

        let anilistEp = NuvioVideo(id: "anilist:21:1:3", title: "Ep 3", season: 1, episode: 3)
        let anilistSeries = makeMeta(id: "anilist:21", imdbId: nil, type: "series", videos: [anilistEp])
        XCTAssertEqual(anilistSeries.subtitleContentId(currentEpisode: anilistEp), "anilist:21:1:3")
    }

    func testSubtitleLookupResolverPlansAndRequestIDsForLibraryAndCloudTitles() async throws {
        func manifest(_ json: String) throws -> StreamAddonManifest {
            try JSONDecoder().decode(StreamAddonManifest.self, from: Data(json.utf8))
        }
        let imdbOnly = try manifest(#"{"id":"imdb","resources":["subtitles"],"types":["movie","series"],"idPrefixes":["tt"]}"#)
        let tmdbAndImdb = try manifest(#"{"id":"multi","resources":["subtitles"],"types":["movie","series"],"idPrefixes":["tt","tmdb:"]}"#)
        let unrestricted = try manifest(#"{"id":"any","resources":["subtitles"],"types":["movie","series"]}"#)
        let addonPrefixedOnly = try manifest(#"{"id":"ownsub","resources":["subtitles"],"types":["movie","series"],"idPrefixes":["addon:"]}"#)

        // Plex/Jellyfin series without IMDb ID resolves via TMDB ID -> IMDb + episode suffix.
        let plexPlan = await SubtitleLookupResolver.resolvePlan(
            id: "plex-srv-1:1:2",
            type: "series",
            context: SubtitleLookupContext(tmdbId: 1396, title: "Breaking Bad", year: 2008, season: 1, episode: 2),
            manifests: [imdbOnly, tmdbAndImdb],
            resolveTmdbToImdb: { tmdbId, type in
                XCTAssertEqual(tmdbId, 1396)
                XCTAssertEqual(type, "series")
                return "tt0903747"
            },
            resolveTitleToImdb: { _, _, _ in XCTFail("Should not search title when TMDB resolved"); return nil }
        )
        XCTAssertEqual(plexPlan.requestID(for: imdbOnly), "tt0903747:1:2")
        XCTAssertEqual(plexPlan.requestID(for: tmdbAndImdb), "tt0903747:1:2")
        XCTAssertEqual(plexPlan.pluginVideoID, "tt0903747:1:2")

        // When TMDB -> IMDb returns nil, tmdb-capable addon still receives tmdb:1396:1:2,
        // while IMDb-only skips it.
        let tmdbFallbackPlan = await SubtitleLookupResolver.resolvePlan(
            id: "tmdb:1396:1:2",
            type: "series",
            manifests: [imdbOnly, tmdbAndImdb],
            resolveTmdbToImdb: { _, _ in nil },
            resolveTitleToImdb: { _, _, _ in nil }
        )
        XCTAssertNil(tmdbFallbackPlan.requestID(for: imdbOnly))
        XCTAssertEqual(tmdbFallbackPlan.requestID(for: tmdbAndImdb), "tmdb:1396:1:2")
        XCTAssertEqual(tmdbFallbackPlan.pluginVideoID, "tmdb:1396:1:2")

        // Cloud movie resolves title/year parsed from release filename.
        let cloudMoviePlan = await SubtitleLookupResolver.resolvePlan(
            id: "cloud:file-1",
            type: "movie",
            filename: "Inception.2010.1080p.BluRay.mkv",
            context: SubtitleLookupContext(title: "Inception", year: 2010, filename: "Inception.2010.1080p.BluRay.mkv"),
            manifests: [imdbOnly],
            resolveTitleToImdb: { title, year, isSeries in
                XCTAssertEqual(title, "Inception")
                XCTAssertEqual(year, 2010)
                XCTAssertFalse(isSeries)
                return "tt1375666"
            }
        )
        XCTAssertEqual(cloudMoviePlan.subtitleType, "movie")
        XCTAssertEqual(cloudMoviePlan.requestID(for: imdbOnly), "tt1375666")
        XCTAssertEqual(cloudMoviePlan.pluginVideoID, "tt1375666")

        // Cloud episode starting with type "movie" promotes to series and keeps S/E.
        let cloudSeriesPlan = await SubtitleLookupResolver.resolvePlan(
            id: "cloud:file-2",
            type: "movie",
            filename: "Breaking.Bad.S01E02.1080p.mkv",
            context: SubtitleLookupContext(title: "Breaking Bad", filename: "Breaking.Bad.S01E02.1080p.mkv"),
            manifests: [imdbOnly],
            resolveTitleToImdb: { title, _, isSeries in
                XCTAssertEqual(title, "Breaking Bad")
                XCTAssertTrue(isSeries)
                return "tt0903747"
            }
        )
        XCTAssertEqual(cloudSeriesPlan.subtitleType, "series")
        XCTAssertEqual(cloudSeriesPlan.requestID(for: imdbOnly), "tt0903747:1:2")

        // Unresolved synthetic library ID is withheld from Stremio subtitle addons unless
        // file extras (hash/size/filename) opt in.
        let unresolvedSynthetic = await SubtitleLookupResolver.resolvePlan(
            id: "plex-srv-9",
            type: "movie",
            manifests: [unrestricted],
            resolveTitleToImdb: { _, _, _ in nil }
        )
        XCTAssertNil(unresolvedSynthetic.requestID(for: unrestricted, allowSyntheticExtrasFallback: false))
        XCTAssertEqual(unresolvedSynthetic.requestID(for: unrestricted, allowSyntheticExtrasFallback: true), "plex-srv-9")
        XCTAssertNil(unresolvedSynthetic.pluginVideoID)

        // Simkl / Trakt / addon:tt IDs resolve cleanly.
        let simklPlan = await SubtitleLookupResolver.resolvePlan(
            id: "simkl:12345",
            type: "movie",
            manifests: [imdbOnly],
            resolveSimklToImdb: { simklID, _ in
                XCTAssertEqual(simklID, "12345")
                return "tt0133093"
            }
        )
        XCTAssertEqual(simklPlan.requestID(for: imdbOnly), "tt0133093")

        let traktPlan = await SubtitleLookupResolver.resolvePlan(
            id: "trakt:breaking-bad:1:2",
            type: "series",
            manifests: [imdbOnly],
            resolveTraktToImdb: { slug, isSeries in
                XCTAssertEqual(slug, "breaking-bad")
                XCTAssertTrue(isSeries)
                return "tt0903747"
            }
        )
        XCTAssertEqual(traktPlan.requestID(for: imdbOnly), "tt0903747:1:2")

        let addonPrefixedPlan = await SubtitleLookupResolver.resolvePlan(
            id: "addon:tt0944947:1:2",
            type: "series",
            manifests: [imdbOnly, addonPrefixedOnly]
        )
        XCTAssertEqual(addonPrefixedPlan.requestID(for: imdbOnly), "tt0944947:1:2")
        XCTAssertEqual(addonPrefixedPlan.requestID(for: addonPrefixedOnly), "addon:tt0944947:1:2")
    }

    func testBestScoredImdbMatchPrefersExactYearAndMediaType() {
        let wrongYear = makeMeta(id: "tt1111111", imdbId: "tt1111111", type: "movie")
        let exact = NuvioMeta(
            id: "tt2222222", name: "Dune", description: nil, posterUrl: nil, backgroundUrl: nil,
            logoUrl: nil, imdbId: "tt2222222", tmdbId: nil, type: "movie", year: 2021,
            genres: nil, rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        )
        let mismatchTitle = NuvioMeta(
            id: "tt3333333", name: "Dune Messiah", description: nil, posterUrl: nil, backgroundUrl: nil,
            logoUrl: nil, imdbId: "tt3333333", tmdbId: nil, type: "movie", year: 2021,
            genres: nil, rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        )
        let other = NuvioMeta(
            id: wrongYear.id, name: "Dune", description: nil, posterUrl: nil, backgroundUrl: nil,
            logoUrl: nil, imdbId: "tt1111111", tmdbId: nil, type: "movie", year: 1984,
            genres: nil, rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        )
        XCTAssertEqual(
            CinemetaCatalogRepository.bestScoredImdbMatch(
                in: [other, mismatchTitle, exact],
                title: "Dune",
                year: 2021,
                isSeries: false
            ),
            "tt2222222"
        )
    }

    func testOwnedLibraryWithSubtitleOnlyAddonFetchesExternalSubtitles() async throws {
        let subAddonURL = URL(string: "https://subs.example/manifest.json")!
        let subtitleOnlyManifest = try JSONDecoder().decode(
            StreamAddonManifest.self,
            from: Data(#"{"id":"subs.example","name":"OpenSubtitles","resources":["subtitles"],"types":["movie","series"],"idPrefixes":["tt"]}"#.utf8)
        )
        let streamOnlyManifest = try JSONDecoder().decode(
            StreamAddonManifest.self,
            from: Data(#"{"id":"streams.example","name":"Streams","resources":["stream"],"types":["movie","series"],"idPrefixes":["tt"]}"#.utf8)
        )
        let plexGroup = AddonStreamGroup(
            addonId: "local.plex",
            displayName: "Plex",
            streams: [NuvioStream(url: "http://nas.local/ep.mkv", name: "Plex Direct", description: nil, addonName: "Plex")],
            isLoading: false
        )

        XCTAssertTrue(
            StreamsRepository.hasExternalSubtitleCandidates(
                ownedGroups: [plexGroup],
                manifests: [subtitleOnlyManifest]
            )
        )
        XCTAssertFalse(
            StreamsRepository.hasExternalSubtitleCandidates(
                ownedGroups: [],
                manifests: [subtitleOnlyManifest]
            )
        )
        XCTAssertFalse(
            StreamsRepository.hasExternalSubtitleCandidates(
                ownedGroups: [plexGroup],
                manifests: [streamOnlyManifest]
            )
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockStreamHTTPURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { MockStreamHTTPURLProtocol.handler = nil }

        var requestedPaths: [String] = []
        MockStreamHTTPURLProtocol.handler = { request in
            requestedPaths.append(request.url?.path ?? "")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = """
            {"subtitles":[{"id":"sub-1","url":"https://subs.example/en.srt","lang":"eng","title":"English External"}]}
            """
            return (response, Data(payload.utf8))
        }

        let subtitles = await StreamsRepository.fetchExternalSubtitles(
            type: "series",
            videoId: "tt0903747:1:2",
            manifestURLs: [subAddonURL],
            preloadedManifests: [subAddonURL: subtitleOnlyManifest],
            session: session
        )
        XCTAssertEqual(requestedPaths, ["/subtitles/series/tt0903747:1:2.json"])
        XCTAssertEqual(subtitles.map(\.url), ["https://subs.example/en.srt"])
        XCTAssertEqual(subtitles.first?.source, "OpenSubtitles")
    }

    func testManifestLoadReusesTheResponseHomeAlreadyHolds() async {
        // Nothing answers this host: the manifest can only come from Home's copy.
        let manifestURL = URL(string: "https://home-held-addon.invalid/manifest.json")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockStreamHTTPURLProtocol.self]
        let session = URLSession(configuration: configuration)

        var requestedPaths: [String] = []
        MockStreamHTTPURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.append(path)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = path == "/manifest.json"
                ? #"{"id":"home.held","name":"Home Held","resources":["subtitles"],"types":["movie","series"],"idPrefixes":["tt"],"catalogs":[]}"#
                : #"{"subtitles":[{"id":"sub-1","url":"https://subs.example/en.srt","lang":"eng"}]}"#
            return (response, Data(payload.utf8))
        }
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        let homeCopy = await StremioManifestDataCache.shared.data(for: manifestURL)

        let subtitles = await StreamsRepository.fetchExternalSubtitles(
            type: "series",
            videoId: "tt0903747:1:2",
            manifestURLs: [manifestURL],
            session: session
        )
        let reused = await StreamsRepository.cachedManifest(for: manifestURL)

        MockStreamHTTPURLProtocol.handler = nil
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StreamsRepository.clearManifestCache()

        XCTAssertNotNil(homeCopy)
        XCTAssertEqual(reused?.id, "home.held")
        XCTAssertEqual(requestedPaths, ["/manifest.json", "/subtitles/series/tt0903747:1:2.json"])
        XCTAssertEqual(subtitles.map(\.url), ["https://subs.example/en.srt"])
    }

    func testAddonSubtitlesKeepTheAddonOrderWhicheverAddonAnswersFirst() async throws {
        let manifestURLs = ["first", "second"].compactMap { URL(string: "https://\($0)-subs.invalid/manifest.json") }
        let manifestJSON = { (addon: String) in
            #"{"id":"subs.\#(addon)","name":"\#(addon)","resources":["subtitles"],"types":["movie"],"idPrefixes":["tt"]}"#
        }
        let manifests = try Dictionary(uniqueKeysWithValues: zip(manifestURLs, ["First", "Second"]).map {
            ($0, try JSONDecoder().decode(StreamAddonManifest.self, from: Data(manifestJSON($1).utf8)))
        })
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "subtitle-order-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            manifestURLs.map { StreamAddonPreference(url: $0.absoluteString, enabled: true) },
            in: ProfileSettings.current,
            isLocalEdit: false
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockStreamHTTPURLProtocol.self]
        let session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        // Each add-on returns a subtitle of its own and one the other returns too, all English,
        // and names them after the file when it is asked with the file's hash.
        MockStreamHTTPURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let addon = url.host == "first-subs.invalid" ? "First" : "Second"
            let title = url.path.contains("videoHash=") ? "file" : "id"
            let payload = url.path == "/manifest.json"
                ? manifestJSON(addon)
                : #"{"subtitles":[{"url":"https://subs.example/\#(addon).srt","lang":"eng","title":"\#(title)"},{"url":"https://subs.example/shared.srt","lang":"eng","title":"\#(title)"}]}"#
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(payload.utf8))
        }

        var lists: [String: [NuvioSubtitle]] = [:]
        for slowHost in ["first-subs.invalid", "second-subs.invalid"] {
            // Half a second apart: the order of the two answers is the thing tested.
            MockStreamHTTPURLProtocol.delay = { $0.url?.host == slowHost && $0.url?.path != "/manifest.json" ? 0.5 : 0 }
            lists["discovery, slow \(slowHost)"] = await StreamsRepository.fetchExternalSubtitles(
                type: "movie", videoId: "tt1234567", manifestURLs: manifestURLs, videoHash: "8e245d9679d31e12",
                preloadedManifests: manifests, session: session)
            for await subtitles in CinemetaCatalogRepository().subtitlesProgressively(
                id: "tt1234567", type: "movie", videoHash: "8e245d9679d31e12") {
                lists["player, slow \(slowHost)"] = subtitles
            }
        }

        MockStreamHTTPURLProtocol.handler = nil
        MockStreamHTTPURLProtocol.delay = nil
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
        if let previousProfileID {
            ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileID)")

        XCTAssertEqual(lists.count, 4)
        for (path, subtitles) in lists {
            // On discovery's list, the automatic choice for a language is its first entry.
            XCTAssertEqual(subtitles.map(\.url), ["First", "shared", "Second"].map { "https://subs.example/\($0).srt" }, path)
            XCTAssertEqual(subtitles.map(\.source), ["First", "First", "Second"], path)
            XCTAssertEqual(subtitles.map(\.label), ["file", "file", "file"], path)
        }
    }

    func testCachedOnlyFilteredOutAllStreamsDetectsHiddenUncachedTorrentStreams() {
        let cometStream = NuvioStream(
            url: "https://comet.example/resolve/torbox/hash123",
            name: "[TORRENT 🧲] Comet 2160p",
            description: "You.Can.See.Everything.2026.2160p.WEB-DL.H.265\n💾 31.0 GB 🔎 DebridAccount|torbox",
            addonName: "Comet"
        )
        let group = AddonStreamGroup(
            addonId: "addon:comet:https://comet.example/manifest.json",
            displayName: "Comet",
            streams: [cometStream],
            isLoading: false
        )

        XCTAssertTrue(
            StreamPickerListBuilder.cachedOnlyFilteredOutAllStreams(
                streams: [cometStream],
                groups: [group],
                selectedAddonId: nil,
                includeDebrid: true,
                cachedOnly: true,
                preserveAddonStreams: false,
                displayedCount: 0
            )
        )
        XCTAssertFalse(
            StreamPickerListBuilder.cachedOnlyFilteredOutAllStreams(
                streams: [cometStream],
                groups: [group],
                selectedAddonId: nil,
                includeDebrid: true,
                cachedOnly: false,
                preserveAddonStreams: false,
                displayedCount: 0
            )
        )
        XCTAssertFalse(
            StreamPickerListBuilder.cachedOnlyFilteredOutAllStreams(
                streams: [cometStream],
                groups: [group],
                selectedAddonId: nil,
                includeDebrid: true,
                cachedOnly: true,
                preserveAddonStreams: false,
                displayedCount: 1
            )
        )
        XCTAssertFalse(
            StreamPickerListBuilder.cachedOnlyFilteredOutAllStreams(
                streams: [],
                groups: [],
                selectedAddonId: nil,
                includeDebrid: true,
                cachedOnly: true,
                preserveAddonStreams: false,
                displayedCount: 0
            )
        )
    }

    func testShowsCachedOnlyFilterRemainsVisibleWhenActiveWithoutBuiltInDebrid() {
        XCTAssertTrue(
            StreamPickerListBuilder.showsCachedOnlyFilter(
                debridEnabled: false,
                cachedOnlyPreference: true,
                contentType: "movie"
            )
        )
        XCTAssertFalse(
            StreamPickerListBuilder.showsCachedOnlyFilter(
                debridEnabled: false,
                cachedOnlyPreference: false,
                contentType: "movie"
            )
        )
        XCTAssertTrue(
            StreamPickerListBuilder.showsCachedOnlyFilter(
                debridEnabled: true,
                cachedOnlyPreference: false,
                contentType: "series"
            )
        )
        XCTAssertFalse(
            StreamPickerListBuilder.showsCachedOnlyFilter(
                debridEnabled: true,
                cachedOnlyPreference: true,
                contentType: "tv"
            )
        )
    }

    func testSameTitleDiscoveryDoesNotReuseResultsAfterProfileChanges() {
        let key = StreamsRepository.requestKey(type: "movie", videoId: "tt1234567")
        let providerURL = URL(string: "https://opensubtitles-v3.strem.io/manifest.json")!

        XCTAssertTrue(StreamsRepository.requestConfigurationMatches(
            activeRequestKey: key,
            requestKey: key,
            activeAddonManifestURLs: [providerURL],
            configuredAddonManifestURLs: [providerURL],
            activeProfileID: "1",
            currentProfileID: "1"
        ))
        XCTAssertFalse(StreamsRepository.requestConfigurationMatches(
            activeRequestKey: key,
            requestKey: key,
            activeAddonManifestURLs: [providerURL],
            configuredAddonManifestURLs: [providerURL],
            activeProfileID: "1",
            currentProfileID: "2"
        ))
    }

    @MainActor
    func testStreamsRepositoryResetForProfileChangeClearsCachedState() {
        let profileID = "streams-reset-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        defer {
            StreamsRepository.shared.resetForProfileChange()
            ProfileSettings.clearActiveProfile()
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        }

        StreamsRepository.shared.load(type: "movie", videoId: "tt1234567")
        XCTAssertEqual(StreamsRepository.shared.state.requestKey, "movie::tt1234567::::")

        StreamsRepository.shared.resetForProfileChange()
        XCTAssertNil(StreamsRepository.shared.state.requestKey)
        XCTAssertTrue(StreamsRepository.shared.state.groups.isEmpty)
        XCTAssertFalse(StreamsRepository.shared.state.isAnyLoading)
    }

    func testIPTVPortalStreamDoesNotStartCollectGracePeriod() {
        let iptvStream = NuvioStream(
            url: "https://iptv.example.test/movie/u/p/501.mp4",
            name: "Portal Prime (VOD)",
            description: "Arrival · MP4 · Sci-Fi",
            addonName: "IPTV Portal"
        )
        let actionStream = NuvioStream(
            url: nil,
            name: "Configure add-on",
            description: nil,
            addonName: "Slow Addon",
            notPlayable: true
        )
        let addonStream = NuvioStream(
            url: "https://addon.example.test/2160p.mkv",
            name: "addon 2160p",
            description: "Arrival 2160p",
            addonName: "Slow Addon"
        )
        let ownedStream = NuvioStream(
            url: "http://127.0.0.1:8096/Videos/1/stream",
            name: "Home Jellyfin",
            description: nil,
            addonName: "Jellyfin"
        )

        let iptvGroup = AddonStreamGroup(
            addonId: StreamsRepository.iptvVODGroupID,
            displayName: "IPTV Portal",
            streams: [iptvStream],
            isLoading: false
        )
        let loadingGroup = AddonStreamGroup(
            addonId: "addon.slow",
            displayName: "Slow Addon",
            streams: [],
            isLoading: true
        )
        let actionOnlyGroup = AddonStreamGroup(
            addonId: "addon.action",
            displayName: "Action Addon",
            streams: [actionStream],
            isLoading: false
        )
        let addonGroup = AddonStreamGroup(
            addonId: "addon.slow",
            displayName: "Slow Addon",
            streams: [addonStream],
            isLoading: false
        )
        let ownedGroup = AddonStreamGroup(
            addonId: "local.jellyfin",
            displayName: "Jellyfin",
            streams: [ownedStream],
            isLoading: false
        )

        XCTAssertFalse(StreamsRepository.hasGraceTriggeringStream(in: [iptvGroup]))
        XCTAssertFalse(StreamsRepository.hasGraceTriggeringStream(in: [loadingGroup, iptvGroup]))
        XCTAssertFalse(StreamsRepository.hasGraceTriggeringStream(in: [actionOnlyGroup, iptvGroup]))
        XCTAssertTrue(StreamsRepository.hasGraceTriggeringStream(in: [addonGroup, iptvGroup]))
        XCTAssertTrue(StreamsRepository.hasGraceTriggeringStream(in: [ownedGroup, iptvGroup]))
    }

    @MainActor
    func testCollectStreamsWaitsForSlowAddonAndOrdersIPTVPortalLast() async throws {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "iptv-order-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        defer {
            IPTVVODLibraryIndex.shared.removeProfile(testProfileID)
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            }
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileID)")
        }

        let sourceID = UUID()
        let source = IPTVSource(
            id: sourceID,
            name: "Portal Prime",
            playlistURL: "https://iptv.example.test",
            kind: .xtream,
            username: "u",
            password: "p"
        )
        let tmdbID = 329865
        let movie = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: sourceID, kind: .movie, providerID: "501"),
            sourceID: sourceID,
            sourceName: source.name,
            sourceKind: .xtream,
            kind: .movie,
            providerID: "501",
            name: "Arrival (2016)",
            normalizedTitle: "arrival",
            year: 2016,
            tmdbID: tmdbID,
            posterURL: nil,
            backdropURL: nil,
            category: "Sci-Fi",
            rating: nil,
            plot: nil,
            containerExtension: "mp4",
            streamURL: URL(string: "https://iptv.example.test/movie/u/p/501.mp4"),
            stalkerCommand: nil
        )
        IPTVVODLibraryIndex.shared.store(items: [movie], kind: .movie, for: source, profileID: testProfileID)

        let manifestJSON = """
        {"id":"test.slow.addon","version":"1.0.0","name":"Slow Addon","resources":["stream"],"types":["movie"],"idPrefixes":["tmdb:"]}
        """
        let streamsJSON = """
        {"streams":[
          {"url":"https://addon.example.test/2160p.mkv","name":"addon 2160p","description":"Arrival 2160p"},
          {"url":"https://addon.example.test/1080p.mkv","name":"addon 1080p","description":"Arrival 1080p"}
        ]}
        """
        let server = try LocalDelayedStreamAddonServer(
            manifestJSON: manifestJSON,
            streamsJSON: streamsJSON,
            streamDelaySeconds: 3.1
        )
        defer { server.stop() }
        let manifestURL = try await server.start()

        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            [StreamAddonPreference(url: manifestURL.absoluteString, enabled: true)],
            in: ProfileSettings.current
        )

        let started = Date()
        let collected = await StreamsRepository.shared.collectStreams(
            type: "movie",
            videoId: "tmdb:\(tmdbID)",
            forceRefresh: true
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertGreaterThanOrEqual(elapsed, 3.0, "collectStreams must not cut off a slow add-on after the 2.5 s grace period on an IPTV Portal copy")
        XCTAssertEqual(collected.map(\.name), ["addon 2160p", "addon 1080p", "Portal Prime (VOD)"])
        XCTAssertEqual(
            StreamsRepository.shared.state.groups.map(\.addonId),
            [
                StreamsRepository.stableAddonId(manifestId: "test.slow.addon", manifestURL: manifestURL),
                StreamsRepository.iptvVODGroupID
            ]
        )

        let automatic = StreamPickerListBuilder.automaticStreams(
            streams: collected,
            sortOption: .default,
            includeDebrid: false,
            cachedOnly: false,
            preserveAddonStreams: true
        )
        XCTAssertEqual(automatic.first?.name, "addon 2160p")
    }

    @MainActor
    func testCollectStreamsFallsBackToIPTVPortalWhenAddonReturnsNoStreams() async throws {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "iptv-fallback-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        defer {
            IPTVVODLibraryIndex.shared.removeProfile(testProfileID)
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            }
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileID)")
        }

        let sourceID = UUID()
        let source = IPTVSource(
            id: sourceID,
            name: "Portal Prime",
            playlistURL: "https://iptv.example.test",
            kind: .xtream,
            username: "u",
            password: "p"
        )
        let tmdbID = 329866
        let movie = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: sourceID, kind: .movie, providerID: "502"),
            sourceID: sourceID,
            sourceName: source.name,
            sourceKind: .xtream,
            kind: .movie,
            providerID: "502",
            name: "Fallback Movie (2020)",
            normalizedTitle: "fallback movie",
            year: 2020,
            tmdbID: tmdbID,
            posterURL: nil,
            backdropURL: nil,
            category: "Drama",
            rating: nil,
            plot: nil,
            containerExtension: "mp4",
            streamURL: URL(string: "https://iptv.example.test/movie/u/p/502.mp4"),
            stalkerCommand: nil
        )
        IPTVVODLibraryIndex.shared.store(items: [movie], kind: .movie, for: source, profileID: testProfileID)

        let manifestJSON = """
        {"id":"test.empty.addon","version":"1.0.0","name":"Empty Addon","resources":["stream"],"types":["movie"],"idPrefixes":["tmdb:"]}
        """
        let server = try LocalDelayedStreamAddonServer(
            manifestJSON: manifestJSON,
            streamsJSON: #"{"streams":[]}"#,
            streamDelaySeconds: 0
        )
        defer { server.stop() }
        let manifestURL = try await server.start()

        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            [StreamAddonPreference(url: manifestURL.absoluteString, enabled: true)],
            in: ProfileSettings.current
        )

        let collected = await StreamsRepository.shared.collectStreams(
            type: "movie",
            videoId: "tmdb:\(tmdbID)",
            forceRefresh: true
        )

        XCTAssertEqual(collected.map(\.name), ["Portal Prime (VOD)"])
        XCTAssertNil(StreamsRepository.shared.state.emptyStateReason)
        XCTAssertEqual(
            StreamsRepository.shared.state.groups.map(\.addonId),
            [
                StreamsRepository.stableAddonId(manifestId: "test.empty.addon", manifestURL: manifestURL),
                StreamsRepository.iptvVODGroupID
            ]
        )
    }

    /// The add-ons let their answers be reused for an hour. Only Refresh asks them again.
    @MainActor
    func testRefreshAsksEveryAddonAgainWhileItsStoredAnswerIsFresh() async throws {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "refresh-sources-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        defer {
            StreamsRepository.shared.resetForProfileChange()
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileID)")
        }

        let servers = try ["first", "second"].map { name in
            try LocalDelayedStreamAddonServer(
                manifestJSON: #"{"id":"test.\#(name)","version":"1.0.0","name":"\#(name)","resources":["stream"],"types":["movie"],"idPrefixes":["tt"]}"#,
                streamsJSON: #"{"streams":[{"url":"https://addon.example.test/\#(name).mkv","name":"\#(name)"}]}"#,
                streamDelaySeconds: 0,
                cacheControl: "max-age=3600, public"
            )
        }
        defer { servers.forEach { $0.stop() } }
        var manifestURLs: [URL] = []
        for server in servers { manifestURLs.append(try await server.start()) }
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            manifestURLs.map { StreamAddonPreference(url: $0.absoluteString, enabled: true) },
            in: ProfileSettings.current
        )

        let viewModel = DetailsViewModel(repository: MockCatalogRepository())
        defer { viewModel.cancelAllTasks() }
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(10)
            while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(condition())
        }

        viewModel.prepareStreams(forId: "tt1234567", type: "movie")
        try await waitUntil { !viewModel.uiState.isLoadingStreams }
        XCTAssertEqual(servers.map(\.streamRequestCount), [1, 1])
        try await waitUntil {
            manifestURLs.allSatisfy {
                let url = $0.deletingLastPathComponent().appendingPathComponent("stream/movie/tt1234567.json")
                return URLCache.shared.cachedResponse(for: URLRequest(url: url)) != nil
            }
        }

        viewModel.prepareStreams(forId: "tt1234567", type: "movie", forceRefresh: true)
        try await waitUntil { !viewModel.uiState.isLoadingStreams }
        XCTAssertEqual(servers.map(\.streamRequestCount), [1, 1], "a search restarted without Refresh keeps the default cache policy")

        viewModel.prepareStreams(forId: "tt1234567", type: "movie", forceRefresh: true, ignoresStoredAnswers: true)
        try await waitUntil { !viewModel.uiState.isLoadingStreams }
        XCTAssertEqual(servers.map(\.streamRequestCount), [2, 2], "Refresh asks each add-on again")
        XCTAssertEqual(viewModel.uiState.streams.map(\.name), ["first", "second"])
    }

    /// An add-on that did not answer was never asked for the title: it can't be said not to support it.
    @MainActor
    func testAnAddonThatCannotBeReachedIsNotSaidToNotSupportTheTitle() async throws {
        let unreachable = StreamAddonPreference(url: "http://127.0.0.1:9/manifest.json", name: "Unreachable")

        let alone = try await discover(besides: [unreachable])
        XCTAssertEqual(alone.emptyStateReason, .addonsUnreachable(["Unreachable"]))
        let besideAnother = try await discover(answeringIdPrefix: "kitsu:", besides: [unreachable])
        XCTAssertEqual(besideAnother.emptyStateReason, .addonsUnreachable(["Unreachable"]))

        XCTAssertEqual(
            StreamPickerListBuilder.unreachableAddonsDetail(["First", "Second"]),
            "First could not be reached\nSecond could not be reached"
        )
    }

    @MainActor
    func testAddonsThatAnswerKeepTheirEmptyState() async throws {
        let unsupported = try await discover(answeringIdPrefix: "kitsu:")
        XCTAssertEqual(unsupported.emptyStateReason, .noCompatibleAddons)

        let unreachable = StreamAddonPreference(url: "http://127.0.0.1:9/manifest.json", name: "Unreachable")
        let supported = try await discover(answeringIdPrefix: "tt", besides: [unreachable])
        XCTAssertEqual(supported.emptyStateReason, .noStreamsFound)
        XCTAssertEqual(supported.groups.map(\.displayName), ["Answering"])
    }

    /// The end of a search for a film by the add-ons in `others` and, with an id prefix, one that answers without a stream.
    @MainActor
    private func discover(
        answeringIdPrefix: String? = nil,
        besides others: [StreamAddonPreference] = []
    ) async throws -> StreamsDiscoveryState {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "unreachable-addon-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        defer {
            StreamsRepository.shared.resetForProfileChange()
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileID)")
        }

        var preferences = others
        var server: LocalDelayedStreamAddonServer?
        defer { server?.stop() }
        if let answeringIdPrefix {
            let answering = try LocalDelayedStreamAddonServer(
                manifestJSON: #"{"id":"test.answering","version":"1.0.0","name":"Answering","resources":["stream"],"types":["movie"],"idPrefixes":["\#(answeringIdPrefix)"]}"#,
                streamsJSON: #"{"streams":[]}"#,
                streamDelaySeconds: 0
            )
            server = answering
            preferences.append(StreamAddonPreference(url: try await answering.start().absoluteString))
        }
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(preferences, in: ProfileSettings.current)

        _ = await StreamsRepository.shared.collectStreams(type: "movie", videoId: "tt1234567", forceRefresh: true)
        return StreamsRepository.shared.state
    }
}

private final class MemoryJellyfinCredentialStorage: JellyfinCredentialStorage {
    private struct Key: Hashable {
        let serverID: String
        let profileScope: String
    }

    private var tokens: [Key: String] = [:]

    func token(forServerID serverID: String, profileScope: String) -> String? {
        tokens[Key(serverID: serverID, profileScope: profileScope)]
    }

    func save(_ token: String, forServerID serverID: String, profileScope: String) -> Bool {
        tokens[Key(serverID: serverID, profileScope: profileScope)] = token
        return true
    }

    func remove(forServerID serverID: String, profileScope: String) -> Bool {
        tokens.removeValue(forKey: Key(serverID: serverID, profileScope: profileScope))
        return true
    }
}

private final class MockStreamHTTPURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    /// Seconds to hold a request's answer back, so a test decides which of two answers comes first.
    static var delay: ((URLRequest) -> TimeInterval)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            if let delay = Self.delay?(request), delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                }
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class NextEpisodeEarlyMatchTests: XCTestCase {
    func testStaleRequestActionHandlesTimedOutInFlightRequests() {
        XCTAssertEqual(
            StreamsRepository.staleRequestAction(
                requestMatchesKey: true,
                isAnyLoading: true,
                hasTimedOut: true,
                hasPlayableStream: true,
                forceRefresh: false
            ),
            .returnExistingPlayable
        )
        XCTAssertEqual(
            StreamsRepository.staleRequestAction(
                requestMatchesKey: true,
                isAnyLoading: true,
                hasTimedOut: true,
                hasPlayableStream: false,
                forceRefresh: false
            ),
            .forceRefresh
        )
        XCTAssertEqual(
            StreamsRepository.staleRequestAction(
                requestMatchesKey: true,
                isAnyLoading: true,
                hasTimedOut: false,
                hasPlayableStream: false,
                forceRefresh: false
            ),
            .reuseCurrent
        )
        XCTAssertEqual(
            StreamsRepository.staleRequestAction(
                requestMatchesKey: true,
                isAnyLoading: false,
                hasTimedOut: true,
                hasPlayableStream: false,
                forceRefresh: false
            ),
            .reuseCurrent
        )
        XCTAssertEqual(
            StreamsRepository.staleRequestAction(
                requestMatchesKey: false,
                isAnyLoading: true,
                hasTimedOut: true,
                hasPlayableStream: false,
                forceRefresh: false
            ),
            .reuseCurrent
        )
        XCTAssertEqual(
            StreamsRepository.staleRequestAction(
                requestMatchesKey: true,
                isAnyLoading: true,
                hasTimedOut: true,
                hasPlayableStream: true,
                forceRefresh: true
            ),
            .reuseCurrent
        )
    }

    func testStreamMatchesPreferredBingeGroupFiltersIneligibleCandidates() {
        let target = StreamEpisodeTarget(season: 1, episode: 2, allowsMismatch: true)
        let matchingDirect = NuvioStream(
            url: "https://cdn.example.com/Show.S01E02.2160p.mkv",
            name: "Torrentio 4K",
            description: nil,
            addonName: "Torrentio",
            filename: "Show.S01E02.2160p.mkv",
            bingeGroup: "torrentio|4k|hdr"
        )
        XCTAssertTrue(
            ContentView.streamMatchesPreferredBingeGroup(
                matchingDirect,
                preferredBingeGroup: "TORRENTIO|4K|HDR",
                episodeTarget: target,
                includeDebridOrTorrent: false,
                cachedOnly: false
            )
        )
        XCTAssertFalse(
            ContentView.streamMatchesPreferredBingeGroup(
                matchingDirect,
                preferredBingeGroup: "other|group",
                episodeTarget: target,
                includeDebridOrTorrent: false,
                cachedOnly: false
            )
        )
        XCTAssertFalse(
            ContentView.streamMatchesPreferredBingeGroup(
                matchingDirect,
                preferredBingeGroup: "torrentio|4k|hdr",
                episodeTarget: target,
                includeDebridOrTorrent: false,
                cachedOnly: false,
                excludingURLs: ["https://cdn.example.com/Show.S01E02.2160p.mkv"]
            )
        )

        let mismatchedEpisode = NuvioStream(
            url: "https://cdn.example.com/Show.S01E03.2160p.mkv",
            name: "Torrentio 4K",
            description: nil,
            addonName: "Torrentio",
            filename: "Show.S01E03.2160p.mkv",
            bingeGroup: "torrentio|4k|hdr"
        )
        XCTAssertFalse(
            ContentView.streamMatchesPreferredBingeGroup(
                mismatchedEpisode,
                preferredBingeGroup: "torrentio|4k|hdr",
                episodeTarget: target,
                includeDebridOrTorrent: false,
                cachedOnly: false
            )
        )

        let uncachedTorrent = NuvioStream(
            url: nil,
            name: "Torrentio 4K",
            description: nil,
            addonName: "Torrentio",
            infoHash: "0123456789abcdef0123456789abcdef01234567",
            filename: "Show.S01E02.2160p.mkv",
            bingeGroup: "torrentio|4k|hdr",
            isCached: false
        )
        XCTAssertFalse(
            ContentView.streamMatchesPreferredBingeGroup(
                uncachedTorrent,
                preferredBingeGroup: "torrentio|4k|hdr",
                episodeTarget: target,
                includeDebridOrTorrent: true,
                cachedOnly: true
            )
        )
        XCTAssertFalse(
            ContentView.streamMatchesPreferredBingeGroup(
                uncachedTorrent,
                preferredBingeGroup: "torrentio|4k|hdr",
                episodeTarget: target,
                includeDebridOrTorrent: false,
                cachedOnly: false
            )
        )
        XCTAssertTrue(
            ContentView.streamMatchesPreferredBingeGroup(
                uncachedTorrent,
                preferredBingeGroup: "torrentio|4k|hdr",
                episodeTarget: target,
                includeDebridOrTorrent: true,
                cachedOnly: false
            )
        )
    }

    func testCachedDiscoveryExpiresAfterLifetime() {
        let now = Date()
        let fresh = now.addingTimeInterval(-(StreamsRepository.cachedResultLifetime - 10))
        let expired = now.addingTimeInterval(-StreamsRepository.cachedResultLifetime)
        let future = now.addingTimeInterval(10)

        XCTAssertTrue(
            StreamsRepository.shouldReuseCachedDiscovery(
                requestConfigurationMatches: true,
                hasResolvedTargets: true,
                isAnyLoading: false,
                hasEmptyStateReason: false,
                completedAt: fresh,
                now: now,
                forceRefresh: false
            )
        )
        XCTAssertFalse(
            StreamsRepository.shouldReuseCachedDiscovery(
                requestConfigurationMatches: true,
                hasResolvedTargets: true,
                isAnyLoading: false,
                hasEmptyStateReason: false,
                completedAt: expired,
                now: now,
                forceRefresh: false
            )
        )
        XCTAssertFalse(
            StreamsRepository.shouldReuseCachedDiscovery(
                requestConfigurationMatches: true,
                hasResolvedTargets: true,
                isAnyLoading: false,
                hasEmptyStateReason: false,
                completedAt: future,
                now: now,
                forceRefresh: false
            )
        )
        XCTAssertTrue(
            StreamsRepository.shouldReuseCachedDiscovery(
                requestConfigurationMatches: true,
                hasResolvedTargets: false,
                isAnyLoading: true,
                hasEmptyStateReason: false,
                completedAt: expired,
                now: now,
                forceRefresh: false
            )
        )
        XCTAssertFalse(
            StreamsRepository.shouldReuseCachedDiscovery(
                requestConfigurationMatches: true,
                hasResolvedTargets: true,
                isAnyLoading: false,
                hasEmptyStateReason: false,
                completedAt: fresh,
                now: now,
                forceRefresh: true
            )
        )
    }

    @MainActor
    func testInvalidateForFreshReloadClearsReuseAndIgnoresStoredAnswers() async throws {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let testProfileID = "streams-invalidate-fresh-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(testProfileID, isPrimary: false)
        URLCache.shared.removeAllCachedResponses()
        defer {
            StreamsRepository.shared.resetForProfileChange()
            URLCache.shared.removeAllCachedResponses()
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileID)")
        }

        let server = try LocalDelayedStreamAddonServer(
            manifestJSON: #"{"id":"test.fresh","version":"1.0.0","name":"fresh","resources":["stream"],"types":["movie"],"idPrefixes":["tt"]}"#,
            streamsJSON: #"{"streams":[{"url":"https://addon.example.test/fresh.mkv","name":"fresh"}]}"#,
            streamDelaySeconds: 0,
            cacheControl: "max-age=3600, public"
        )
        defer { server.stop() }
        let manifestURL = try await server.start()
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            [StreamAddonPreference(url: manifestURL.absoluteString, enabled: true)],
            in: ProfileSettings.current
        )

        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(10)
            while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(condition())
        }

        StreamsRepository.shared.load(type: "movie", videoId: "tt7654321")
        try await waitUntil { !StreamsRepository.shared.state.isAnyLoading }
        XCTAssertEqual(server.streamRequestCount, 1)

        // Regular load reuses cached discovery.
        StreamsRepository.shared.load(type: "movie", videoId: "tt7654321")
        try await waitUntil { !StreamsRepository.shared.state.isAnyLoading }
        XCTAssertEqual(server.streamRequestCount, 1)

        // Wait for URLCache entry to be stored.
        let streamURL = manifestURL.deletingLastPathComponent().appendingPathComponent("stream/movie/tt7654321.json")
        try await waitUntil { URLCache.shared.cachedResponse(for: URLRequest(url: streamURL)) != nil }

        // invalidateForFreshReload forces the next load to bypass both in-memory reuse and URLCache.
        StreamsRepository.shared.invalidateForFreshReload(type: "movie", videoId: "tt7654321")
        StreamsRepository.shared.load(type: "movie", videoId: "tt7654321")
        try await waitUntil { !StreamsRepository.shared.state.isAnyLoading }
        XCTAssertEqual(server.streamRequestCount, 2)
    }
}

private final class LocalDelayedStreamAddonServer: @unchecked Sendable {
    private let manifestData: Data
    private let streamsData: Data
    private let streamDelaySeconds: TimeInterval
    private let cacheControl: String?
    private var streamRequests = 0
    private let queue = DispatchQueue(label: "LocalDelayedStreamAddonServer")
    private let stateLock = NSLock()
    private var didResumeStart = false
    private let listener: NWListener

    var streamRequestCount: Int { queue.sync { streamRequests } }

    init(manifestJSON: String, streamsJSON: String, streamDelaySeconds: TimeInterval, cacheControl: String? = nil) throws {
        self.manifestData = Data(manifestJSON.utf8)
        self.streamsData = Data(streamsJSON.utf8)
        self.streamDelaySeconds = streamDelaySeconds
        self.cacheControl = cacheControl
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        self.listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard self.claimStartResume() else { return }
                    let port = self.listener.port?.rawValue ?? 0
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port)/manifest.json")!)
                case .failed(let error):
                    guard self.claimStartResume() else { return }
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        }
    }

    private func claimStartResume() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !didResumeStart else { return false }
        didResumeStart = true
        return true
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let requestLine = data.flatMap { String(data: $0, encoding: .utf8) }?
                .components(separatedBy: "\r\n").first ?? ""
            let isManifest = requestLine.contains("/manifest.json")
            let body = isManifest ? self.manifestData : self.streamsData
            let delay = isManifest ? 0 : self.streamDelaySeconds
            if !isManifest { self.streamRequests += 1 }
            let cacheHeader = self.cacheControl.map { "Cache-Control: \($0)\r\n" } ?? ""
            let send = {
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\(cacheHeader)Connection: close\r\n\r\n"
                var payload = Data(header.utf8)
                payload.append(body)
                connection.send(content: payload, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
            if delay > 0 {
                self.queue.asyncAfter(deadline: .now() + delay, execute: send)
            } else {
                send()
            }
        }
    }
}



