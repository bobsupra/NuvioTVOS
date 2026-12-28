import XCTest
@testable import NuvioTV

private final class RecapITunesStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requestedURLs: [String] = []
    private static let lock = NSLock()

    static func reset() {
        lock.lock()
        requestedURLs = []
        lock.unlock()
    }

    static func recordedURLs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return requestedURLs
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        Self.requestedURLs.append(url.absoluteString)
        Self.lock.unlock()
        let payload = #"{"results":[{"trackName":"Main Title","previewUrl":"https://audio-ssl.itunes.apple.com/preview.m4a"}]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class YearRecapTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func makeMeta(
        id: String,
        name: String,
        type: String,
        year: Int? = 2024,
        genres: [String]? = nil,
        runtime: String? = nil
    ) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: nil,
            posterUrl: "https://example.com/\(id).jpg",
            backgroundUrl: "https://example.com/\(id)-bg.jpg",
            logoUrl: nil,
            imdbId: id.hasPrefix("tt") ? id : nil,
            tmdbId: nil,
            type: type,
            year: year,
            genres: genres,
            rating: nil,
            releaseInfo: nil,
            runtime: runtime,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
    }

    // MARK: - WatchSessionLogStore & ActiveWatchSessionRecorder

    func testWatchSessionLogStorePersistsPerProfileAndCleansUp() {
        let profileA = "recap-test-a-\(UUID().uuidString)"
        let profileB = "recap-test-b-\(UUID().uuidString)"
        defer {
            WatchSessionLogStore.removeProfile(profileA)
            WatchSessionLogStore.removeProfile(profileB)
        }

        let start = date("2026-11-10T20:00:00Z")
        let tooShort = WatchSessionEvent(
            kind: .liveTV,
            contentId: "iptv:ch1",
            title: "Channel One",
            startedAt: start,
            endedAt: start.addingTimeInterval(5),
            watchedSeconds: 5
        )
        XCTAssertFalse(WatchSessionLogStore.record(tooShort, profileId: profileA))

        let validLive = WatchSessionEvent(
            kind: .liveTV,
            contentId: "iptv:ch1",
            title: "ESPN",
            episodeTitle: "Monday Night Football",
            genres: ["Sports"],
            startedAt: start,
            endedAt: start.addingTimeInterval(3600),
            watchedSeconds: 3600
        )
        XCTAssertTrue(WatchSessionLogStore.record(validLive, profileId: profileA))

        XCTAssertEqual(WatchSessionLogStore.load(profileId: profileA).count, 1)
        XCTAssertTrue(WatchSessionLogStore.load(profileId: profileB).isEmpty)

        WatchSessionLogStore.removeProfile(profileA)
        XCTAssertTrue(WatchSessionLogStore.load(profileId: profileA).isEmpty)
    }

    func testActiveWatchSessionRecorderExcludesPausedTimeAndSplitsEPGProgramme() {
        let profileId = "recap-recorder-\(UUID().uuidString)"
        defer { WatchSessionLogStore.removeProfile(profileId) }

        let recorder = ActiveWatchSessionRecorder()
        let t0 = date("2026-12-01T19:00:00Z")
        let descriptor = ActiveWatchSessionRecorder.Descriptor(
            kind: .liveTV,
            contentId: "iptv:bbc",
            title: "BBC One",
            episodeTitle: "Evening News",
            season: nil,
            episode: nil,
            genres: ["News"],
            posterUrl: nil,
            backgroundUrl: nil,
            year: nil,
            durationSeconds: 0,
            profileId: profileId
        )

        recorder.beginSession(descriptor, isPlaying: true, now: t0)
        // 30s playing, then 60s paused, then 30s playing -> 60s total for Evening News
        recorder.setPlaying(false, now: t0.addingTimeInterval(30))
        recorder.setPlaying(true, now: t0.addingTimeInterval(90))
        recorder.updateProgress(
            playbackPosition: 60,
            isPlaying: true,
            liveProgrammeTitle: "Evening News",
            now: t0.addingTimeInterval(120)
        )
        // EPG programme switches to Prime Documentary for 45s
        recorder.updateProgress(
            playbackPosition: 61,
            isPlaying: true,
            liveProgrammeTitle: "Prime Documentary",
            now: t0.addingTimeInterval(121)
        )
        let flushed = recorder.flush(now: t0.addingTimeInterval(166))

        XCTAssertEqual(flushed?.episodeTitle, "Prime Documentary")
        XCTAssertEqual(flushed?.watchedSeconds ?? 0, 45, accuracy: 0.1)

        let stored = WatchSessionLogStore.load(profileId: profileId)
        XCTAssertEqual(stored.count, 2)
        let news = stored.first { $0.episodeTitle == "Evening News" }
        XCTAssertNotNil(news)
        XCTAssertEqual(news?.watchedSeconds ?? 0, 61, accuracy: 0.1)
    }

    // MARK: - YearRecapBuilder

    func testYearRecapBuilderAggregatesMoviesSeriesLiveTVAndDeduplicates() {
        let watchedItems: [WatchedStoreItem] = [
            // 2026 movie present ONLY in WatchedStore (120 min = 7200s)
            WatchedStoreItem(
                meta: makeMeta(id: "tt100", name: "Dune Part Two", type: "movie", year: 2024, genres: ["Sci-Fi", "Action"], runtime: "120 min"),
                watchedAt: date("2026-02-14T21:00:00Z"),
                sources: [TraktWatchProgressSource.nuvioSync.rawValue],
                watchCountsBySource: [TraktWatchProgressSource.nuvioSync.rawValue: 1]
            ),
            // 2026 movie ALSO present in WatchSessionEvent -> must NOT double count
            WatchedStoreItem(
                meta: makeMeta(id: "tt200", name: "Arrival", type: "movie", year: 2016, genres: ["Sci-Fi", "Drama"], runtime: "116 min"),
                watchedAt: date("2026-03-01T22:30:00Z"),
                sources: [TraktWatchProgressSource.nuvioSync.rawValue],
                watchCountsBySource: [TraktWatchProgressSource.nuvioSync.rawValue: 1]
            ),
            // 2025 movie -> excluded from 2026 recap, keeps 2025 in availableYears
            WatchedStoreItem(
                meta: makeMeta(id: "tt050", name: "Old Watch", type: "movie", year: 2020, genres: ["Drama"], runtime: "90 min"),
                watchedAt: date("2025-12-20T20:00:00Z"),
                sources: [TraktWatchProgressSource.nuvioSync.rawValue]
            ),
            // 2026 series episodes
            WatchedStoreItem(
                meta: makeMeta(id: "tt300", name: "Severance", type: "series", year: 2022, genres: ["Sci-Fi", "Thriller"], runtime: "50 min"),
                watchedAt: date("2026-04-02T22:00:00Z"),
                season: 1,
                episode: 1,
                sources: [TraktWatchProgressSource.nuvioSync.rawValue]
            ),
            WatchedStoreItem(
                meta: makeMeta(id: "tt300", name: "Severance", type: "series", year: 2022, genres: ["Sci-Fi", "Thriller"], runtime: "50 min"),
                watchedAt: date("2026-04-03T22:00:00Z"),
                season: 1,
                episode: 2,
                sources: [TraktWatchProgressSource.nuvioSync.rawValue]
            )
        ]

        let ledgerRecords: [WatchProgressRecord] = [
            // In-progress episode not in WatchedStore -> contributes 1800s (30m)
            WatchProgressRecord(
                progressKey: "tt300_s1e3",
                contentId: "tt300",
                contentType: "series",
                videoId: "tt300:1:3",
                season: 1,
                episode: 3,
                position: 1800,
                duration: 3000,
                lastWatchedAt: date("2026-04-04T22:00:00Z")
            ),
            // Known regression fixture -> must be ignored
            WatchProgressRecord(
                progressKey: "tt-playback-completion",
                contentId: "tt-playback-completion",
                contentType: "movie",
                videoId: "tt-playback-completion",
                season: nil,
                episode: nil,
                position: 5000,
                duration: 5400,
                lastWatchedAt: date("2026-05-01T12:00:00Z")
            )
        ]

        let sessionEvents: [WatchSessionEvent] = [
            // Two logged sessions (rewatch!) for Arrival in 2026: 3600s + 3000s = 6600s
            WatchSessionEvent(
                kind: .movie,
                contentId: "tt200",
                title: "Arrival",
                genres: ["Sci-Fi", "Drama"],
                year: 2016,
                startedAt: date("2026-03-01T21:00:00Z"),
                endedAt: date("2026-03-01T22:00:00Z"),
                watchedSeconds: 3600,
                durationSeconds: 6960
            ),
            WatchSessionEvent(
                kind: .movie,
                contentId: "tt200",
                title: "Arrival",
                genres: ["Sci-Fi", "Drama"],
                year: 2016,
                startedAt: date("2026-06-15T23:00:00Z"),
                endedAt: date("2026-06-15T23:50:00Z"),
                watchedSeconds: 3000,
                durationSeconds: 6960
            ),
            // Live TV sessions
            WatchSessionEvent(
                kind: .liveTV,
                contentId: "iptv:sky-sports",
                title: "Sky Sports Main Event",
                episodeTitle: "Premier League Live",
                genres: ["Sports"],
                startedAt: date("2026-04-05T15:00:00Z"),
                endedAt: date("2026-04-05T17:00:00Z"),
                watchedSeconds: 7200
            )
        ]

        let recap = YearRecapBuilder.build(
            year: 2026,
            watchedItems: watchedItems,
            ledgerRecords: ledgerRecords,
            sessionEvents: sessionEvents,
            activeSource: .nuvioSync,
            now: date("2026-12-10T17:00:00Z"),
            calendar: utcCalendar
        )

        XCTAssertEqual(recap.availableYears, [2026, 2025])
        // Movies: Dune (7200) + Arrival (3600 + 3000 = 6600) = 13800s; 3 movie plays across 2 unique movies
        XCTAssertEqual(recap.movieWatchSeconds, 13800, accuracy: 0.1)
        XCTAssertEqual(recap.moviesWatchedCount, 3)
        XCTAssertEqual(recap.uniqueMoviesCount, 2)
        XCTAssertEqual(recap.topMovies.first?.title, "Arrival")
        XCTAssertEqual(recap.topMovies.first?.watchCount, 2)

        // Series: Severance S1E1 (3000) + S1E2 (3000) + S1E3 partial (1800) = 7800s
        XCTAssertEqual(recap.seriesWatchSeconds, 7800, accuracy: 0.1)
        XCTAssertEqual(recap.episodesWatchedCount, 2)
        XCTAssertEqual(recap.uniqueSeriesCount, 1)
        XCTAssertEqual(recap.topSeries.first?.title, "Severance")

        // Live TV
        XCTAssertTrue(recap.hasLiveTVActivity)
        XCTAssertEqual(recap.liveTVWatchSeconds, 7200, accuracy: 0.1)
        XCTAssertEqual(recap.uniqueLiveChannelsCount, 1)
        XCTAssertEqual(recap.topLiveChannels.first?.name, "Sky Sports Main Event")
        XCTAssertEqual(recap.topLiveChannels.first?.topProgrammeTitle, "Premier League Live")
        XCTAssertEqual(recap.topLiveCategories.first?.name, "Sports")
        XCTAssertEqual(recap.topLiveProgrammes.first?.title, "Premier League Live")

        // Genres & totals
        XCTAssertEqual(recap.topGenres.first?.name, "Sci-Fi")
        XCTAssertEqual(recap.totalWatchSeconds, 13800 + 7800 + 7200, accuracy: 0.1)
        // April had S1E1 (3000) + S1E2 (3000) + S1E3 (1800) + Sky Sports (7200) = 15000s (peak month)
        XCTAssertEqual(recap.peakMonth?.month, 4)
        // Streak: Apr 2, 3, 4, 5 -> 4 consecutive days
        XCTAssertEqual(recap.longestStreakDays, 4)
        XCTAssertEqual(recap.averageReleaseYear, 2021)
    }

    func testYearRecapBuilderUsesCustomPosterWithCinemetaFallback() {
        let watchedItems = [
            WatchedStoreItem(
                meta: makeMeta(id: "tt15239678", name: "Dune: Part Two", type: "movie", year: 2024, runtime: "166 min"),
                watchedAt: date("2026-08-10T20:00:00Z"),
                sources: [TraktWatchProgressSource.nuvioSync.rawValue]
            )
        ]
        // Ledger-only series with no meta posterUrl -> should synthesize Cinemeta fallback URL
        let ledgerRecords = [
            WatchProgressRecord(
                progressKey: "tt11280740_s1e1",
                contentId: "tt11280740",
                contentType: "series",
                videoId: "tt11280740:1:1",
                season: 1,
                episode: 1,
                position: 2400,
                duration: 2800,
                lastWatchedAt: date("2026-08-12T21:00:00Z")
            )
        ]

        let defaultRecap = YearRecapBuilder.build(
            year: 2026,
            watchedItems: watchedItems,
            ledgerRecords: ledgerRecords,
            sessionEvents: [],
            activeSource: .nuvioSync,
            now: date("2026-12-10T17:00:00Z"),
            calendar: utcCalendar
        )
        XCTAssertEqual(defaultRecap.topMovies.first?.posterUrl, "https://example.com/tt15239678.jpg")
        XCTAssertEqual(
            defaultRecap.topSeries.first?.posterUrl,
            "https://images.metahub.space/poster/medium/tt11280740/img"
        )

        let customRecap = YearRecapBuilder.build(
            year: 2026,
            watchedItems: watchedItems,
            ledgerRecords: ledgerRecords,
            sessionEvents: [],
            activeSource: .nuvioSync,
            customPosterPattern: "https://api.ratingposterdb.com/my-key/imdb/poster-default/{imdb_id}.jpg",
            customPosterEnabledScreens: "all",
            now: date("2026-12-10T17:00:00Z"),
            calendar: utcCalendar
        )
        XCTAssertEqual(
            customRecap.topMovies.first?.posterUrl,
            "https://api.ratingposterdb.com/my-key/imdb/poster-default/tt15239678.jpg"
        )
        XCTAssertEqual(customRecap.topMovies.first?.fallbackPosterUrl, "https://example.com/tt15239678.jpg")
        XCTAssertEqual(
            customRecap.topSeries.first?.posterUrl,
            "https://api.ratingposterdb.com/my-key/imdb/poster-default/tt11280740.jpg"
        )
        XCTAssertEqual(
            customRecap.topSeries.first?.fallbackPosterUrl,
            "https://images.metahub.space/poster/medium/tt11280740/img"
        )
    }

    func testRecapSoundtrackServiceMapsSlidesAndParsesITunesPreview() throws {
        let watchedItems = [
            WatchedStoreItem(
                meta: makeMeta(id: "tt11280740", name: "Severance", type: "series", year: 2022, runtime: "50 min"),
                watchedAt: date("2026-04-02T22:00:00Z"),
                season: 1,
                episode: 1,
                sources: [TraktWatchProgressSource.nuvioSync.rawValue]
            ),
            WatchedStoreItem(
                meta: makeMeta(id: "tt15239678", name: "Dune: Part Two", type: "movie", year: 2024, runtime: "166 min"),
                watchedAt: date("2026-05-02T22:00:00Z"),
                sources: [TraktWatchProgressSource.nuvioSync.rawValue]
            ),
            WatchedStoreItem(
                meta: makeMeta(id: "tt2543164", name: "Arrival", type: "movie", year: 2016, runtime: "116 min"),
                watchedAt: date("2026-06-02T22:00:00Z"),
                sources: [TraktWatchProgressSource.nuvioSync.rawValue]
            )
        ]
        let liveEvents = [
            WatchSessionEvent(
                kind: .liveTV,
                contentId: "iptv:sky",
                title: "Sky Sports Main Event",
                episodeTitle: "Premier League Live",
                genres: ["Sports"],
                startedAt: date("2026-04-05T15:00:00Z"),
                endedAt: date("2026-04-05T16:00:00Z"),
                watchedSeconds: 3600
            )
        ]

        let recap = YearRecapBuilder.build(
            year: 2026,
            watchedItems: watchedItems,
            ledgerRecords: [],
            sessionEvents: liveEvents,
            activeSource: .nuvioSync,
            now: date("2026-12-10T17:00:00Z"),
            calendar: utcCalendar
        )

        let queries = RecapSoundtrackService.slideTrackQueries(for: recap)
        XCTAssertEqual(queries.first { $0.slideID == "overview" }?.title, "Dune: Part Two")
        XCTAssertEqual(queries.first { $0.slideID == "series" }?.title, "Severance")
        XCTAssertEqual(queries.first { $0.slideID == "movies" }?.title, "Dune: Part Two")
        XCTAssertEqual(queries.first { $0.slideID == "genres" }?.title, "Arrival")
        XCTAssertEqual(queries.first { $0.slideID == "liveTV" }?.title, "Premier League Live")

        let sampleJSON = """
        {
          "results": [
            {
              "trackId": 1001,
              "trackName": "Random Cover",
              "artistName": "Someone",
              "collectionName": "Random Hits",
              "previewUrl": "https://audio-ssl.itunes.apple.com/preview1.m4a",
              "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"
            },
            {
              "trackId": 2002,
              "trackName": "Main Titles",
              "artistName": "Theodore Shapiro",
              "collectionName": "Severance (Original Soundtrack)",
              "previewUrl": "https://audio-ssl.itunes.apple.com/severance.m4a",
              "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/b/100x100bb.jpg"
            }
          ]
        }
        """
        let parsed = RecapSoundtrackService.parseITunesTrack(
            from: try XCTUnwrap(sampleJSON.data(using: .utf8)),
            sourceTitle: "Severance"
        )
        XCTAssertEqual(parsed?.trackTitle, "Main Titles")
        XCTAssertEqual(parsed?.artist, "Theodore Shapiro")
        XCTAssertEqual(parsed?.previewURL?.absoluteString, "https://audio-ssl.itunes.apple.com/severance.m4a")
        XCTAssertEqual(parsed?.artworkURL?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/b/600x600bb.jpg")
    }

    func testRecapSoundtrackSearchSendsWholeTitleContainingAmpersand() async {
        RecapITunesStubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecapITunesStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            RecapITunesStubURLProtocol.reset()
        }

        let recap = YearRecapBuilder.build(
            year: 2026,
            watchedItems: [
                WatchedStoreItem(
                    meta: makeMeta(id: "tt0356910", name: "Mr. & Mrs. Smith", type: "movie", year: 2005, runtime: "120 min"),
                    watchedAt: date("2026-05-02T22:00:00Z"),
                    sources: [TraktWatchProgressSource.nuvioSync.rawValue]
                ),
                WatchedStoreItem(
                    meta: makeMeta(id: "tt2543164", name: "Arrival", type: "movie", year: 2016, runtime: "116 min"),
                    watchedAt: date("2026-06-02T22:00:00Z"),
                    sources: [TraktWatchProgressSource.nuvioSync.rawValue]
                )
            ],
            ledgerRecords: [],
            sessionEvents: [],
            activeSource: .nuvioSync,
            now: date("2026-12-10T17:00:00Z"),
            calendar: utcCalendar
        )

        let tracks = await RecapSoundtrackService(urlSession: session).resolveSoundtracks(for: recap)

        XCTAssertEqual(tracks["movies"]?.sourceTitle, "Mr. & Mrs. Smith")
        XCTAssertEqual(
            RecapITunesStubURLProtocol.recordedURLs().sorted(),
            [
                "https://itunes.apple.com/search?term=Arrival%20soundtrack&entity=song&limit=6",
                "https://itunes.apple.com/search?term=Mr.%20%26%20Mrs.%20Smith%20soundtrack&entity=song&limit=6"
            ]
        )
    }
}
