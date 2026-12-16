import XCTest
@testable import NuvioTV

@MainActor
final class CollectionHomeModelTests: XCTestCase {

    func testCollectionSidebarPreferencesProfileIsolation() {
        let profileA = "profile-a-\(UUID().uuidString)"
        let profileB = "profile-b-\(UUID().uuidString)"
        let col1 = "collection-1"
        let col2 = "collection-2"

        CollectionSidebarPreferences.setEnabled(true, collectionID: col1, profileID: profileA)
        CollectionSidebarPreferences.setEnabled(true, collectionID: col2, profileID: profileB)

        let aIDs = CollectionSidebarPreferences.collectionIDs(profileID: profileA)
        let bIDs = CollectionSidebarPreferences.collectionIDs(profileID: profileB)

        XCTAssertTrue(aIDs.contains(col1))
        XCTAssertFalse(aIDs.contains(col2))

        XCTAssertTrue(bIDs.contains(col2))
        XCTAssertFalse(bIDs.contains(col1))

        CollectionSidebarPreferences.setEnabled(false, collectionID: col1, profileID: profileA)
        XCTAssertFalse(CollectionSidebarPreferences.collectionIDs(profileID: profileA).contains(col1))
    }

    func testCollectionHomeIDKeyConsistency() {
        let id1 = CollectionHomeID(profileID: "prof1", collectionID: "col1", folderID: "fold1")
        let id2 = CollectionHomeID(profileID: "prof1", collectionID: "col1", folderID: "fold1")
        let id3 = CollectionHomeID(profileID: "prof1", collectionID: "col2", folderID: "fold1")

        XCTAssertEqual(id1, id2)
        XCTAssertEqual(id1.key, id2.key)
        XCTAssertNotEqual(id1, id3)
        XCTAssertNotEqual(id1.key, id3.key)
    }

    func testCollectionDestinationRoutingUsesFullIDAndFindsTransientAndConfigured() throws {
        let transient = try makeDestination(profile: "p", collection: "browse:1:child", folder: "child")
        let parent = try makeDestination(profile: "p", collection: "browse:0:parent", folder: "parent")
        let pinned = try makeDestination(profile: "p", collection: "pinned", folder: "root")
        let transientStack = [parent, transient]

        guard case .transient(let routedTransient)? = collectionDestinationRoute(
            for: transient.id, transient: transientStack, configured: [pinned]
        ) else { return XCTFail("Expected transient destination") }
        XCTAssertEqual(routedTransient.id, transient.id)

        guard case .configured(let routedPinned)? = collectionDestinationRoute(
            for: pinned.id, transient: transientStack, configured: [pinned]
        ) else { return XCTFail("Expected configured destination") }
        XCTAssertEqual(routedPinned.id, pinned.id)

        let sameFolderDifferentCollection = CollectionHomeID(
            profileID: "p", collectionID: "another", folderID: "child"
        )
        XCTAssertNil(collectionDestinationRoute(
            for: sameFolderDifferentCollection, transient: transientStack, configured: [pinned]
        ))
    }

    private func makeDestination(profile: String, collection: String, folder folderID: String) throws -> CollectionHomeDestination {
        let json = Data("{\"id\": \"\(folderID)\", \"title\": \"Folder\"}".utf8)
        let folder = try JSONDecoder().decode(NuvioCollectionFolder.self, from: json)
        return CollectionHomeDestination(
            id: CollectionHomeID(profileID: profile, collectionID: collection, folderID: folderID),
            collectionTitle: "Collection",
            folder: TVCollectionFolderItem(
                collectionId: collection, folder: folder, sources: [], viewMode: .followLayout,
                showAllTab: false
            )
        )
    }

    func testCollectionHomeModelLifecycle() {
        let profileID = "test-profile-\(UUID().uuidString)"
        let folderJSON = """
        {"id": "fold1", "title": "Folder 1"}
        """.data(using: .utf8)!
        let folder = try! JSONDecoder().decode(NuvioCollectionFolder.self, from: folderJSON)
        let destination = CollectionHomeDestination(
            id: CollectionHomeID(profileID: profileID, collectionID: "col1", folderID: "fold1"),
            collectionTitle: "Test Collection",
            folder: TVCollectionFolderItem(
                collectionId: "col1",
                folder: folder,
                sources: [],
                viewMode: .followLayout,
                showAllTab: false
            )
        )
        let repository = CinemetaCatalogRepository()
        let model = CollectionHomeModel(destination: destination, repository: repository)

        XCTAssertTrue(model.failures.isEmpty)
        XCTAssertTrue(model.retryingRows.isEmpty)
        XCTAssertNil(model.store.hero)
        XCTAssertTrue(model.store.sections.isEmpty)

        model.releaseCatalogs()
        XCTAssertTrue(model.failures.isEmpty)
        XCTAssertTrue(model.store.sections.isEmpty)
    }

    func testMdbListCollectionSourceDecodingAndRouteKey() throws {
        // CamelCase decoding
        let camelJSON = """
        {
            "provider": "mdblist",
            "title": "Top Sci-Fi",
            "mdblistId": 12345,
            "mdblistSlug": "linaspurinis/top-sci-fi",
            "mdblistUrl": "https://mdblist.com/lists/linaspurinis/top-sci-fi",
            "mediaType": "movie",
            "sortBy": "score"
        }
        """.data(using: .utf8)!
        let camelSource = try JSONDecoder().decode(NuvioCollectionSource.self, from: camelJSON)
        XCTAssertEqual(camelSource.provider, "mdblist")
        XCTAssertEqual(camelSource.title, "Top Sci-Fi")
        XCTAssertEqual(camelSource.mdblistId, 12345)
        XCTAssertEqual(camelSource.mdblistSlug, "linaspurinis/top-sci-fi")
        XCTAssertEqual(camelSource.mdblistUrl, "https://mdblist.com/lists/linaspurinis/top-sci-fi")
        XCTAssertEqual(camelSource.mediaType, "movie")
        XCTAssertEqual(camelSource.sortBy, "score")
        XCTAssertEqual(camelSource.routeKey, "mdblist_12345_movie_score_")

        // Snake_case decoding (Android parity)
        let snakeJSON = """
        {
            "provider": "mdblist",
            "title": "Staff Picks",
            "mdblist_id": 98765,
            "mdblist_slug": "staff/picks",
            "mdblist_url": "https://mdblist.com/lists/staff/picks",
            "media_type": "series"
        }
        """.data(using: .utf8)!
        let snakeSource = try JSONDecoder().decode(NuvioCollectionSource.self, from: snakeJSON)
        XCTAssertEqual(snakeSource.provider, "mdblist")
        XCTAssertEqual(snakeSource.title, "Staff Picks")
        XCTAssertEqual(snakeSource.mdblistId, 98765)
        XCTAssertEqual(snakeSource.mdblistSlug, "staff/picks")
        XCTAssertEqual(snakeSource.mdblistUrl, "https://mdblist.com/lists/staff/picks")
        XCTAssertEqual(snakeSource.mediaType, "series")

        // Route key with slug fallback when url is absent
        let slugOnlySource = NuvioCollectionSource(
            provider: "mdblist",
            mdblistSlug: "curator/hidden-gems"
        )
        XCTAssertEqual(slugOnlySource.routeKey, "mdblist_curator/hidden-gems___")

        // Route key with id fallback when url and slug are absent
        let idOnlySource = NuvioCollectionSource(
            provider: "mdblist",
            mdblistId: 4421
        )
        XCTAssertEqual(idOnlySource.routeKey, "mdblist_4421___")
    }

    func testTmdbCollectionCustomFiltersDecodingAndEncoding() throws {
        // CamelCase decoding with custom inclusions/exclusions
        let camelJSON = """
        {
            "withGenres": "28,878",
            "withoutGenres": "27,53",
            "withOriginalLanguage": "en",
            "withoutOriginalLanguage": "es",
            "withOriginCountry": "US",
            "withoutOriginCountry": "CN",
            "withKeywords": "123,456",
            "withoutKeywords": "789",
            "withCompanies": "33",
            "withoutCompanies": "420",
            "voteAverageGte": 7.5,
            "voteAverageLte": 9.5,
            "voteCountGte": 1000,
            "voteCountLte": 50000,
            "releaseDateGte": "2020-01-01",
            "releaseDateLte": "2024-12-31",
            "year": 2023,
            "withWatchProviders": "8",
            "withoutWatchProviders": "9",
            "watchRegion": "US"
        }
        """.data(using: .utf8)!
        let filters = try JSONDecoder().decode(NuvioTmdbCollectionFilters.self, from: camelJSON)
        XCTAssertEqual(filters.withGenres, "28,878")
        XCTAssertEqual(filters.withoutGenres, "27,53")
        XCTAssertEqual(filters.withOriginalLanguage, "en")
        XCTAssertEqual(filters.withoutOriginalLanguage, "es")
        XCTAssertEqual(filters.withOriginCountry, "US")
        XCTAssertEqual(filters.withoutOriginCountry, "CN")
        XCTAssertEqual(filters.withKeywords, "123,456")
        XCTAssertEqual(filters.withoutKeywords, "789")
        XCTAssertEqual(filters.withCompanies, "33")
        XCTAssertEqual(filters.withoutCompanies, "420")
        XCTAssertEqual(filters.voteAverageGte, 7.5)
        XCTAssertEqual(filters.voteAverageLte, 9.5)
        XCTAssertEqual(filters.voteCountGte, 1000)
        XCTAssertEqual(filters.voteCountLte, 50000)
        XCTAssertEqual(filters.releaseDateGte, "2020-01-01")
        XCTAssertEqual(filters.releaseDateLte, "2024-12-31")
        XCTAssertEqual(filters.year, 2023)
        XCTAssertEqual(filters.withWatchProviders, "8")
        XCTAssertEqual(filters.withoutWatchProviders, "9")
        XCTAssertEqual(filters.watchRegion, "US")

        // Snake_case decoding (Android parity)
        let snakeJSON = """
        {
            "with_genres": "35",
            "without_genres": "18",
            "with_original_language": "ko",
            "without_original_language": "ja",
            "with_origin_country": "KR",
            "without_origin_country": "JP",
            "with_keywords": "99",
            "without_keywords": "88",
            "with_companies": "10",
            "without_companies": "20",
            "vote_average.gte": 8.0,
            "vote_average.lte": 10.0,
            "vote_count.gte": 500,
            "vote_count.lte": 10000,
            "primary_release_date.gte": "2022-01-01",
            "primary_release_date.lte": "2023-12-31",
            "with_watch_providers": "8",
            "without_watch_providers": "15"
        }
        """.data(using: .utf8)!
        let snakeFilters = try JSONDecoder().decode(NuvioTmdbCollectionFilters.self, from: snakeJSON)
        XCTAssertEqual(snakeFilters.withGenres, "35")
        XCTAssertEqual(snakeFilters.withoutGenres, "18")
        XCTAssertEqual(snakeFilters.withOriginalLanguage, "ko")
        XCTAssertEqual(snakeFilters.withoutOriginalLanguage, "ja")
        XCTAssertEqual(snakeFilters.withOriginCountry, "KR")
        XCTAssertEqual(snakeFilters.withoutOriginCountry, "JP")
        XCTAssertEqual(snakeFilters.withKeywords, "99")
        XCTAssertEqual(snakeFilters.withoutKeywords, "88")
        XCTAssertEqual(snakeFilters.withCompanies, "10")
        XCTAssertEqual(snakeFilters.withoutCompanies, "20")
        XCTAssertEqual(snakeFilters.voteAverageGte, 8.0)
        XCTAssertEqual(snakeFilters.voteAverageLte, 10.0)
        XCTAssertEqual(snakeFilters.voteCountGte, 500)
        XCTAssertEqual(snakeFilters.voteCountLte, 10000)
        XCTAssertEqual(snakeFilters.releaseDateGte, "2022-01-01")
        XCTAssertEqual(snakeFilters.releaseDateLte, "2023-12-31")
        XCTAssertEqual(snakeFilters.withWatchProviders, "8")
        XCTAssertEqual(snakeFilters.withoutWatchProviders, "15")

        // Roundtrip encoding and decoding
        let encodedData = try JSONEncoder().encode(filters)
        let roundtripFilters = try JSONDecoder().decode(NuvioTmdbCollectionFilters.self, from: encodedData)
        XCTAssertEqual(roundtripFilters, filters)

        // Route key distinctiveness for TMDB source
        let sourceA = NuvioCollectionSource(
            provider: "tmdb",
            tmdbSourceType: "DISCOVER",
            filters: NuvioTmdbCollectionFilters(withGenres: "28", withoutGenres: "27")
        )
        let sourceB = NuvioCollectionSource(
            provider: "tmdb",
            tmdbSourceType: "DISCOVER",
            filters: NuvioTmdbCollectionFilters(withGenres: "28", withoutGenres: "35")
        )
        XCTAssertNotEqual(sourceA.routeKey, sourceB.routeKey)
    }

    func testTmdbDateNormalizerFormatsAndRanges() {
        // Direct ISO date format
        XCTAssertEqual(TmdbDateNormalizer.normalize("2000-01-01"), "2000-01-01")
        XCTAssertEqual(TmdbDateNormalizer.normalize("2010-12-31", isEndDate: true), "2010-12-31")

        // Human-readable dates (user issue #391: e.g. from 01 January 2000 to 31 December 2010)
        XCTAssertEqual(TmdbDateNormalizer.normalize("01 January 2000"), "2000-01-01")
        XCTAssertEqual(TmdbDateNormalizer.normalize("31 December 2010", isEndDate: true), "2010-12-31")
        XCTAssertEqual(TmdbDateNormalizer.normalize("January 1, 2000"), "2000-01-01")
        XCTAssertEqual(TmdbDateNormalizer.normalize("December 31, 2010", isEndDate: true), "2010-12-31")

        // Compound date range strings
        let compound = "01 January 2000 to 31 December 2010"
        XCTAssertEqual(TmdbDateNormalizer.normalize(compound, isEndDate: false), "2000-01-01")
        XCTAssertEqual(TmdbDateNormalizer.normalize(compound, isEndDate: true), "2010-12-31")

        // Hyphenated range
        let hyphenated = "2000-01-01 - 2010-12-31"
        XCTAssertEqual(TmdbDateNormalizer.normalize(hyphenated, isEndDate: false), "2000-01-01")
        XCTAssertEqual(TmdbDateNormalizer.normalize(hyphenated, isEndDate: true), "2010-12-31")

        // Year only
        XCTAssertEqual(TmdbDateNormalizer.normalize("2000", isEndDate: false), "2000-01-01")
        XCTAssertEqual(TmdbDateNormalizer.normalize("2010", isEndDate: true), "2010-12-31")

        // Blank input
        XCTAssertNil(TmdbDateNormalizer.normalize(""))
        XCTAssertNil(TmdbDateNormalizer.normalize("   "))
    }

    func testTmdbCollectionFiltersDateNormalization() throws {
        let json = """
        {
            "releaseDateGte": "01 January 2000",
            "releaseDateLte": "31 December 2010"
        }
        """.data(using: .utf8)!
        let filters = try JSONDecoder().decode(NuvioTmdbCollectionFilters.self, from: json)
        XCTAssertEqual(filters.releaseDateGte, "2000-01-01")
        XCTAssertEqual(filters.releaseDateLte, "2010-12-31")

        let programmatic = NuvioTmdbCollectionFilters(
            releaseDateGte: "01 January 2000",
            releaseDateLte: "31 December 2010"
        )
        XCTAssertEqual(programmatic.releaseDateGte, "2000-01-01")
        XCTAssertEqual(programmatic.releaseDateLte, "2010-12-31")
    }

    func testCollectionSourceResolverMdbListLabels() {
        // Title precedence
        let withTitle = NuvioCollectionSource(
            provider: "mdblist",
            title: "My Custom Sci-Fi",
            mdblistSlug: "user/cyberpunk"
        )
        XCTAssertEqual(CollectionSourceResolver.label(for: withTitle), "My Custom Sci-Fi")

        // Slug fallback formatted
        let withSlug = NuvioCollectionSource(
            provider: "mdblist",
            mdblistSlug: "user/space-western"
        )
        XCTAssertEqual(CollectionSourceResolver.label(for: withSlug), "Space Western")

        // ID fallback
        let withId = NuvioCollectionSource(
            provider: "mdblist",
            mdblistId: 9912
        )
        XCTAssertEqual(CollectionSourceResolver.label(for: withId), "MDBList #9912")

        // Fallback
        let generic = NuvioCollectionSource(provider: "mdblist")
        XCTAssertEqual(CollectionSourceResolver.label(for: generic), "MDBList")
    }

    func testCollectionFolderWithMdbListAndCustomTmdbSourcesDecoding() throws {
        let folderJSON = """
        {
            "id": "folder_mixed",
            "title": "Mixed Catalogs",
            "sources": [
                {
                    "provider": "mdblist",
                    "title": "Top Anime",
                    "mdblistSlug": "animelist/top-50",
                    "mdblistUrl": "https://mdblist.com/lists/animelist/top-50",
                    "mediaType": "series"
                },
                {
                    "provider": "tmdb",
                    "tmdbSourceType": "DISCOVER",
                    "title": "Filtered Sci-Fi",
                    "mediaType": "movie",
                    "filters": {
                        "withGenres": "878",
                        "withoutGenres": "27",
                        "voteAverageGte": 7.0,
                        "withoutOriginalLanguage": "fr"
                    }
                }
            ]
        }
        """.data(using: .utf8)!

        let decodedFolder = try JSONDecoder().decode(NuvioCollectionFolder.self, from: folderJSON)

        XCTAssertEqual(decodedFolder.id, "folder_mixed")
        XCTAssertEqual(decodedFolder.title, "Mixed Catalogs")
        XCTAssertEqual(decodedFolder.resolvedSources.count, 2)

        let mdbSource = decodedFolder.resolvedSources[0]
        XCTAssertEqual(mdbSource.provider, "mdblist")
        XCTAssertEqual(mdbSource.title, "Top Anime")
        XCTAssertEqual(mdbSource.mdblistSlug, "animelist/top-50")
        XCTAssertEqual(mdbSource.mdblistUrl, "https://mdblist.com/lists/animelist/top-50")
        XCTAssertEqual(mdbSource.mediaType, "series")

        let tmdbSource = decodedFolder.resolvedSources[1]
        XCTAssertEqual(tmdbSource.provider, "tmdb")
        XCTAssertEqual(tmdbSource.title, "Filtered Sci-Fi")
        XCTAssertEqual(tmdbSource.filters?.withGenres, "878")
        XCTAssertEqual(tmdbSource.filters?.withoutGenres, "27")
        XCTAssertEqual(tmdbSource.filters?.withoutOriginalLanguage, "fr")
        XCTAssertEqual(tmdbSource.filters?.voteAverageGte, 7.0)
    }

    // MARK: - Pagination (relocated to CollectionHomeModel in the transient-tab refactor)
    // Addon-branch coverage lives in CollectionFolderPaginationTests (SearchHistoryTests.swift).
    // These cover the non-addon branch (now shared via the relocated helper) + empty short-circuit.

    private func makeMetas(_ count: Int) -> [NuvioMeta] {
        (0..<count).map { NuvioMeta(id: "m\($0)", name: "Meta \($0)", type: "movie") }
    }

    func testCalculatePaginationNonAddonUsesNextSkipAndKeepsAllItems() {
        // Non-addon (e.g. tmdb) does not truncate and cursors by server nextSkip.
        let source = NuvioCollectionSource(provider: "tmdb")
        let page = CatalogPage(items: makeMetas(5), hasMore: true, page: 1, nextSkip: 100)
        let result = CollectionHomeModel.calculatePagination(
            page: page, source: source, requestedCursor: 20, pageSize: 3
        )
        XCTAssertEqual(result.displayItems.count, 5) // no truncation
        XCTAssertEqual(result.nextCursor, 100)       // page.nextSkip
        XCTAssertTrue(result.hasMore)
    }

    func testCalculatePaginationNonAddonFallsBackToRequestedCursorWhenNoNextSkip() {
        let source = NuvioCollectionSource(provider: "tmdb")
        let page = CatalogPage(items: makeMetas(2), hasMore: false, page: 1, nextSkip: nil)
        let result = CollectionHomeModel.calculatePagination(
            page: page, source: source, requestedCursor: 20, pageSize: 3
        )
        XCTAssertEqual(result.displayItems.count, 2)
        XCTAssertEqual(result.nextCursor, 20) // fallback to requestedCursor
        XCTAssertFalse(result.hasMore)
    }

    func testCalculatePaginationNonAddonEmptyHasNoMore() {
        let source = NuvioCollectionSource(provider: "tmdb")
        let page = CatalogPage(items: [], hasMore: true, page: 0, nextSkip: 50)
        let result = CollectionHomeModel.calculatePagination(
            page: page, source: source, requestedCursor: 0, pageSize: 3
        )
        XCTAssertTrue(result.displayItems.isEmpty)
        XCTAssertFalse(result.hasMore) // empty short-circuits even with page.hasMore
    }

    // MARK: - Nested transient-tab identity

    /// The transient folder stack depth-tags collectionID ("browse:<depth>:<folderID>") so two
    /// folders sharing a folderID at different nesting depths map to distinct Tab values.
    func testDepthTaggedCollectionIDsAreDistinctForSameFolder() {
        let profileID = "prof"
        let folderID = "shared-folder"
        let depth0 = CollectionHomeID(
            profileID: profileID, collectionID: "browse:0:\(folderID)", folderID: folderID
        )
        let depth1 = CollectionHomeID(
            profileID: profileID, collectionID: "browse:1:\(folderID)", folderID: folderID
        )
        XCTAssertNotEqual(depth0, depth1)
        XCTAssertNotEqual(depth0.key, depth1.key)
    }

    // MARK: - Host/provider lane batch loading & rate-limit retry regressions

    private actor ConcurrencyRecorder {
        private var activeByKey: [String: Int] = [:]
        private var maxByKey: [String: Int] = [:]
        private var totalActive = 0
        private var maxTotalActive = 0
        private var attemptsByIndex: [Int: Int] = [:]

        func begin(key: String, index: Int) -> (keyActive: Int, attempt: Int) {
            totalActive += 1
            maxTotalActive = max(maxTotalActive, totalActive)
            let keyActive = (activeByKey[key] ?? 0) + 1
            activeByKey[key] = keyActive
            maxByKey[key] = max(maxByKey[key] ?? 0, keyActive)
            let attempt = (attemptsByIndex[index] ?? 0) + 1
            attemptsByIndex[index] = attempt
            return (keyActive, attempt)
        }

        func end(key: String) {
            totalActive = max(0, totalActive - 1)
            activeByKey[key] = max(0, (activeByKey[key] ?? 0) - 1)
        }

        func maxConcurrency(for key: String) -> Int { maxByKey[key] ?? 0 }
        func overallMaxConcurrency() -> Int { maxTotalActive }
        func attempts(for index: Int) -> Int { attemptsByIndex[index] ?? 0 }
    }

    private final class BurstRejectingRepository: CatalogRepository, @unchecked Sendable {
        private let lock = NSLock()
        private var activeByAddon: [String: Int] = [:]
        private var maxByAddon: [String: Int] = [:]

        func getHomeCatalogs() async throws -> [NuvioCatalog] { [] }
        func getMetadata(id: String, type: String) async throws -> NuvioMeta {
            NuvioMeta(id: id, name: id, type: type)
        }
        func getStreams(id: String, type: String) async throws -> [NuvioStream] { [] }
        func search(query: String) async throws -> [NuvioMeta] { [] }
        func browseCatalog(contentType: String, catalogId: String, page: Int, genre: String?, year: Int?, sort: String?) async throws -> CatalogPage {
            CatalogPage(items: [], hasMore: false, page: page)
        }
        func browseCatalog(contentType: String, catalogId: String, skip: Int, genre: String?) async throws -> CatalogPage {
            CatalogPage(items: [], hasMore: false, page: 0, nextSkip: skip)
        }
        func getGenres(contentType: String) async throws -> [String] { [] }
        func getCollectionFolderItems(sources: [NuvioCollectionCatalogSource], limit: Int) async -> [NuvioMeta] { [] }

        func browseCatalog(
            addonId: String?,
            contentType: String,
            catalogId: String,
            skip: Int,
            genre: String?
        ) async throws -> CatalogPage {
            let key = addonId ?? "default"
            let concurrentCount: Int = lock.withLock {
                let next = (activeByAddon[key] ?? 0) + 1
                activeByAddon[key] = next
                maxByAddon[key] = max(maxByAddon[key] ?? 0, next)
                return next
            }
            defer {
                lock.withLock {
                    activeByAddon[key] = max(0, (activeByAddon[key] ?? 0) - 1)
                }
            }
            if concurrentCount > 1 {
                throw URLError(.badServerResponse)
            }
            try await Task.sleep(nanoseconds: 25_000_000)
            let item = NuvioMeta(id: "tt-\(catalogId)", name: "Item \(catalogId)", type: contentType)
            return CatalogPage(items: [item], hasMore: false, page: 1, nextSkip: nil)
        }

        func maxConcurrency(for addonId: String) -> Int {
            lock.withLock { maxByAddon[addonId] ?? 0 }
        }
    }

    private final class RetryStubProtocol: URLProtocol, @unchecked Sendable {
        struct Reply {
            let status: Int
            let headers: [String: String]
            let body: Data
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var queues: [String: [Reply]] = [:]
        nonisolated(unsafe) private static var requestCountByPath: [String: Int] = [:]

        static func reset() {
            lock.withLock {
                queues = [:]
                requestCountByPath = [:]
            }
        }

        static func enqueue(_ replies: [Reply], for path: String) {
            lock.withLock {
                queues[path] = replies
            }
        }

        static func requestCount(for path: String) -> Int {
            lock.withLock { requestCountByPath[path] ?? 0 }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            let path = "\(url.host ?? "")\(url.path)"
            let reply: Reply = Self.lock.withLock {
                Self.requestCountByPath[path, default: 0] += 1
                if var list = Self.queues[path], !list.isEmpty {
                    let next = list.removeFirst()
                    Self.queues[path] = list
                    return next
                }
                return Reply(status: 404, headers: [:], body: Data())
            }
            var headers = reply.headers
            headers["Content-Type"] = "application/json"
            let response = HTTPURLResponse(
                url: url,
                statusCode: reply.status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    func testCollectionSourceBatchLoaderSerializesSameAddonAndRetriesRateLimitedFailures() async {
        let sources = (0..<4).map { idx in
            NuvioCollectionSource(
                provider: "addon",
                addonId: "shared-addon",
                type: "movie",
                catalogId: "cat-\(idx)",
                title: "Catalog \(idx)"
            )
        }
        let recorder = ConcurrencyRecorder()
        let result = await CollectionSourceResolver.loadBatch(
            sources: sources,
            maxConcurrentLanes: 3,
            retryDelayNanoseconds: 10_000_000,
            laneForSource: { index, source in
                CollectionSourceResolver.concurrencyLane(for: source, index: index)
            },
            fetch: { index, source in
                let lane = CollectionSourceResolver.concurrencyLane(for: source, index: index)
                let state = await recorder.begin(key: lane, index: index)
                try await Task.sleep(nanoseconds: 15_000_000)
                await recorder.end(key: lane)
                if index == 2 && state.attempt == 1 {
                    throw URLError(.badServerResponse)
                }
                return CatalogPage(
                    items: [NuvioMeta(id: "tt\(index)", name: "Title \(index)", type: "movie")],
                    hasMore: false,
                    page: 1
                )
            }
        )

        let maxConcurrent = await recorder.maxConcurrency(for: "addon-id:shared-addon")
        let attemptsFor2 = await recorder.attempts(for: 2)
        XCTAssertEqual(maxConcurrent, 1)
        XCTAssertEqual(attemptsFor2, 2)
        XCTAssertEqual(result.pages.count, 4)
        XCTAssertTrue(result.errorMessages.isEmpty)
    }

    func testCollectionSourceBatchLoaderRunsDistinctHostsConcurrentlyWithinCap() async {
        let sources = [
            NuvioCollectionSource(provider: "addon", addonId: "https://host-a.invalid/manifest.json", type: "movie", catalogId: "a", title: "A"),
            NuvioCollectionSource(provider: "addon", addonId: "https://host-b.invalid/manifest.json", type: "movie", catalogId: "b", title: "B"),
            NuvioCollectionSource(provider: "addon", addonId: "https://host-c.invalid/manifest.json", type: "movie", catalogId: "c", title: "C"),
            NuvioCollectionSource(provider: "addon", addonId: "https://host-d.invalid/manifest.json", type: "movie", catalogId: "d", title: "D")
        ]
        let recorder = ConcurrencyRecorder()
        let result = await CollectionSourceResolver.loadBatch(
            sources: sources,
            maxConcurrentLanes: 3,
            retryDelayNanoseconds: 10_000_000,
            laneForSource: { index, source in
                CollectionSourceResolver.concurrencyLane(for: source, index: index)
            },
            fetch: { index, source in
                let lane = CollectionSourceResolver.concurrencyLane(for: source, index: index)
                _ = await recorder.begin(key: lane, index: index)
                try await Task.sleep(nanoseconds: 50_000_000)
                await recorder.end(key: lane)
                return CatalogPage(
                    items: [NuvioMeta(id: "tt\(index)", name: "Title \(index)", type: "movie")],
                    hasMore: false,
                    page: 1
                )
            }
        )

        let maxOverall = await recorder.overallMaxConcurrency()
        XCTAssertGreaterThan(maxOverall, 1)
        XCTAssertLessThanOrEqual(maxOverall, 3)
        XCTAssertEqual(result.pages.count, 4)
        XCTAssertTrue(result.errorMessages.isEmpty)
    }

    func testCollectionSourceBatchLoaderSkipsRetryForConfigErrors() async {
        let sources = [
            NuvioCollectionSource(provider: "tmdb", tmdbSourceType: "DISCOVER", title: "Missing Key")
        ]
        let recorder = ConcurrencyRecorder()
        let result = await CollectionSourceResolver.loadBatch(
            sources: sources,
            maxConcurrentLanes: 3,
            retryDelayNanoseconds: 10_000_000,
            laneForSource: { index, source in
                CollectionSourceResolver.concurrencyLane(for: source, index: index)
            },
            fetch: { index, source in
                let lane = CollectionSourceResolver.concurrencyLane(for: source, index: index)
                _ = await recorder.begin(key: lane, index: index)
                await recorder.end(key: lane)
                throw CollectionSourceError.missingTmdbAPIKey
            }
        )

        let attempts = await recorder.attempts(for: 0)
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(result.pages.isEmpty)
        XCTAssertNotNil(result.errorMessages[0])
    }

    func testCollectionHomeModelLoadSucceedsWhenAddonRejectsConcurrentBursts() async {
        let previousProfileID = CollectionsStore.activeProfileId
        let profileID = "test-profile-\(UUID().uuidString)"
        CollectionsStore.setActiveProfile(profileID)
        defer { CollectionsStore.setActiveProfile(previousProfileID) }

        let sources = (0..<4).map { idx in
            NuvioCollectionSource(
                provider: "addon",
                addonId: "rate-limited-addon",
                type: "movie",
                catalogId: "cat-\(idx)",
                title: "Catalog \(idx)"
            )
        }
        let folderJSON = """
        {"id": "fold-burst", "title": "Burst Folder"}
        """.data(using: .utf8)!
        let folder = try! JSONDecoder().decode(NuvioCollectionFolder.self, from: folderJSON)
        let destination = CollectionHomeDestination(
            id: CollectionHomeID(profileID: profileID, collectionID: "col-burst", folderID: "fold-burst"),
            collectionTitle: "Burst Collection",
            folder: TVCollectionFolderItem(
                collectionId: "col-burst",
                folder: folder,
                sources: sources,
                viewMode: .followLayout,
                showAllTab: false
            )
        )

        let repository = BurstRejectingRepository()
        let model = CollectionHomeModel(destination: destination, repository: repository)
        let identity = TVHomeContentIdentity(
            profileId: profileID,
            catalogRevision: 1,
            collectionScope: destination.id.key
        )

        let error = await model.load(identity: identity, force: true)
        XCTAssertNil(error)
        XCTAssertTrue(model.failures.isEmpty)
        XCTAssertEqual(repository.maxConcurrency(for: "rate-limited-addon"), 1)
        XCTAssertEqual(model.store.sections.count, 4)
        XCTAssertEqual(model.store.sections.map(\.title), ["Catalog 0", "Catalog 1", "Catalog 2", "Catalog 3"])
    }

    func testCollectionSourceResolverRetriesHTTP429WithRetryAfter() async throws {
        RetryStubProtocol.reset()
        defer { RetryStubProtocol.reset() }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RetryStubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let listPath = "mdblist.com/lists/curator/top-scifi/json"
        let okJSON = """
        [
            {"id": 603, "title": "The Matrix", "mediatype": "movie", "release_year": 1999, "imdb_id": "tt0133093"}
        ]
        """.data(using: .utf8)!
        RetryStubProtocol.enqueue([
            RetryStubProtocol.Reply(status: 429, headers: ["Retry-After": "0.05"], body: Data()),
            RetryStubProtocol.Reply(status: 200, headers: [:], body: okJSON)
        ], for: listPath)

        let resolver = CollectionSourceResolver(
            repository: BurstRejectingRepository(),
            session: session
        )
        let source = NuvioCollectionSource(
            provider: "mdblist",
            title: "Top Sci-Fi",
            mdblistUrl: "https://mdblist.com/lists/curator/top-scifi"
        )

        let page = try await resolver.browse(source)
        XCTAssertEqual(RetryStubProtocol.requestCount(for: listPath), 2)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items.first?.id, "tt0133093")
    }

    private final class GatedCatalogRepository: CatalogRepository, @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [String: CheckedContinuation<Void, Never>] = [:]
        private var released: Set<String> = []
        private var startedCallbacks: [String: CheckedContinuation<Void, Never>] = [:]
        private var started: Set<String> = []

        func getHomeCatalogs() async throws -> [NuvioCatalog] { [] }
        func getMetadata(id: String, type: String) async throws -> NuvioMeta {
            NuvioMeta(id: id, name: id, type: type)
        }
        func getStreams(id: String, type: String) async throws -> [NuvioStream] { [] }
        func search(query: String) async throws -> [NuvioMeta] { [] }
        func browseCatalog(contentType: String, catalogId: String, page: Int, genre: String?, year: Int?, sort: String?) async throws -> CatalogPage {
            CatalogPage(items: [], hasMore: false, page: page)
        }
        func browseCatalog(contentType: String, catalogId: String, skip: Int, genre: String?) async throws -> CatalogPage {
            CatalogPage(items: [], hasMore: false, page: 0, nextSkip: skip)
        }
        func getGenres(contentType: String) async throws -> [String] { [] }
        func getCollectionFolderItems(sources: [NuvioCollectionCatalogSource], limit: Int) async -> [NuvioMeta] { [] }

        func waitUntilStarted(_ catalogId: String) async {
            await withCheckedContinuation { continuation in
                let alreadyStarted: Bool = lock.withLock {
                    if started.contains(catalogId) {
                        return true
                    }
                    startedCallbacks[catalogId] = continuation
                    return false
                }
                if alreadyStarted {
                    continuation.resume()
                }
            }
        }

        func release(_ catalogId: String) {
            let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
                released.insert(catalogId)
                return continuations.removeValue(forKey: catalogId)
            }
            continuation?.resume()
        }

        func browseCatalog(
            addonId: String?,
            contentType: String,
            catalogId: String,
            skip: Int,
            genre: String?
        ) async throws -> CatalogPage {
            let startedContinuation: CheckedContinuation<Void, Never>? = lock.withLock {
                started.insert(catalogId)
                return startedCallbacks.removeValue(forKey: catalogId)
            }
            startedContinuation?.resume()

            await withCheckedContinuation { continuation in
                let shouldResumeNow: Bool = lock.withLock {
                    if released.contains(catalogId) {
                        return true
                    }
                    continuations[catalogId] = continuation
                    return false
                }
                if shouldResumeNow {
                    continuation.resume()
                }
            }

            let item = NuvioMeta(id: "tt-\(catalogId)", name: "Item \(catalogId)", type: contentType)
            return CatalogPage(items: [item], hasMore: false, page: 1, nextSkip: nil)
        }
    }

    func testCollectionHomeModelPublishesPlaceholdersAndUpdatesProgressively() async {
        let previousProfileID = CollectionsStore.activeProfileId
        let profileID = "test-profile-\(UUID().uuidString)"
        CollectionsStore.setActiveProfile(profileID)
        defer { CollectionsStore.setActiveProfile(previousProfileID) }

        let sources = [
            NuvioCollectionSource(provider: "addon", addonId: "host-a", type: "movie", catalogId: "fast", title: "Fast Row"),
            NuvioCollectionSource(provider: "addon", addonId: "host-b", type: "movie", catalogId: "slow", title: "Slow Row")
        ]
        let folderJSON = """
        {"id": "fold-prog", "title": "Progressive Folder"}
        """.data(using: .utf8)!
        let folder = try! JSONDecoder().decode(NuvioCollectionFolder.self, from: folderJSON)
        let destination = CollectionHomeDestination(
            id: CollectionHomeID(profileID: profileID, collectionID: "col-prog", folderID: "fold-prog"),
            collectionTitle: "Progressive Collection",
            folder: TVCollectionFolderItem(
                collectionId: "col-prog",
                folder: folder,
                sources: sources,
                viewMode: .followLayout,
                showAllTab: false
            )
        )

        let repository = GatedCatalogRepository()
        let model = CollectionHomeModel(destination: destination, repository: repository)
        let identity = TVHomeContentIdentity(
            profileId: profileID,
            catalogRevision: 1,
            collectionScope: destination.id.key
        )

        let loadTask = Task { @MainActor in
            await model.load(identity: identity, force: true)
        }

        await repository.waitUntilStarted("fast")
        await repository.waitUntilStarted("slow")

        // Before either source resolves, both rows are seeded as loading placeholders.
        XCTAssertEqual(model.store.sections.count, 2)
        XCTAssertEqual(model.store.sections.map(\.title), ["Fast Row", "Slow Row"])
        XCTAssertEqual(model.store.sections.map(\.isLoadingPlaceholder), [true, true])
        XCTAssertNil(model.store.hero)

        // Release only the fast row; it replaces its placeholder while slow stays loading.
        repository.release("fast")
        for _ in 0..<50 where model.store.sections.first?.isLoadingPlaceholder == true {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.store.sections.map(\.isLoadingPlaceholder), [false, true])
        XCTAssertEqual(model.store.sections[0].items.map(\.id), ["tt-fast"])
        XCTAssertEqual(model.store.hero?.id, "tt-fast")

        repository.release("slow")
        let error = await loadTask.value
        XCTAssertNil(error)
        XCTAssertEqual(model.store.sections.map(\.isLoadingPlaceholder), [false, false])
        XCTAssertEqual(model.store.sections[1].items.map(\.id), ["tt-slow"])
    }
}
