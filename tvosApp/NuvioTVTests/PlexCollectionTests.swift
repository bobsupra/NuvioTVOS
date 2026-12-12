import Foundation
import XCTest
@testable import NuvioTV

private final class PlexCollectionMockURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class PlexCollectionTests: XCTestCase {
    private var session: URLSession!
    private let baseURL = URL(string: "http://192.168.1.25:32400")!
    private var testProfileID: String?

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlexCollectionMockURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        PlexCollectionMockURLProtocol.requestHandler = nil
        session = nil
        if let profileID = testProfileID {
            let suiteName = "nuvio.tv.profile.settings.\(profileID)"
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            Task { @MainActor in
                for col in PlexCollectionStore.shared.collections {
                    PlexCollectionStore.shared.remove(id: col.id)
                }
                PlexCollectionStore.waitForPendingWrites()
                for server in PlexServerStore.shared.servers {
                    PlexServerStore.shared.remove(server.id)
                }
                PlexLibraryIndex.waitForPendingWrites()
            }
            ProfileSettings.clearActiveProfile()
            testProfileID = nil
        }
        super.tearDown()
    }

    private func activateTestProfile() {
        let id = "plex-col-\(UUID().uuidString)"
        testProfileID = id
        ProfileSettings.setActiveProfile(id, isPrimary: false)
    }

    private func respond(_ request: URLRequest, json: String, status: Int = 200) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    // MARK: - PlexClient collections API

    func testCollectionsEndpointDecodesStandardAndSmartCollectionsWithPagination() async throws {
        var starts: [String] = []
        PlexCollectionMockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/library/sections/1/collections")
            let q = self.query(request)
            starts.append(q["X-Plex-Container-Start"] ?? "")
            let start = Int(q["X-Plex-Container-Start"] ?? "0") ?? 0
            if start == 0 {
                return self.respond(request, json: """
                {"MediaContainer":{"totalSize":2,"Metadata":[{
                  "ratingKey":"9001","key":"/library/collections/9001/children",
                  "title":"Marvel Collection","childCount":12,"updatedAt":1700000100,"smart":false,"subtype":"movie"
                }]}}
                """)
            }
            return self.respond(request, json: """
            {"MediaContainer":{"totalSize":2,"Metadata":[{
              "ratingKey":9002,"key":"/library/sections/1/all?type=1&genre=12",
              "title":"Studio Ghibli","childCount":"8","updatedAt":"1700000200","smart":1,"subtype":"movie"
            }]}}
            """)
        }

        let client = PlexClient(baseURL: baseURL, token: "token", session: session)
        let collections = try await client.collections(libraryID: "1", libraryName: "Movies")
        XCTAssertEqual(starts, ["0", "1"])
        XCTAssertEqual(collections.count, 2)
        XCTAssertEqual(collections[0].ratingKey, "9001")
        XCTAssertEqual(collections[0].title, "Marvel Collection")
        XCTAssertEqual(collections[0].childCount, 12)
        XCTAssertFalse(collections[0].smart)
        XCTAssertEqual(collections[1].ratingKey, "9002")
        XCTAssertEqual(collections[1].title, "Studio Ghibli")
        XCTAssertEqual(collections[1].childCount, 8)
        XCTAssertTrue(collections[1].smart)
        XCTAssertEqual(collections[1].libraryID, "1")
        XCTAssertEqual(collections[1].libraryName, "Movies")
    }

    func testCollectionItemsPreservesOrderAndFallsBackToSmartKey() async throws {
        var paths: [String] = []
        PlexCollectionMockURLProtocol.requestHandler = { request in
            paths.append(request.url?.path ?? "")
            let q = self.query(request)
            if request.url?.path == "/library/collections/9002/children" {
                return self.respond(request, json: #"{"MediaContainer":{"totalSize":0,"Metadata":[]}}"#)
            }
            XCTAssertEqual(request.url?.path, "/library/sections/1/all")
            XCTAssertEqual(q["genre"], "12")
            XCTAssertEqual(q["includeGuids"], "1")
            return self.respond(request, json: """
            {"MediaContainer":{"totalSize":2,"Metadata":[
              {"ratingKey":"55","type":"movie","title":"Spirited Away","year":2001,
               "Guid":[{"id":"tmdb://129"}],
               "Media":[{"container":"mkv","Part":[{"key":"/library/parts/55/1/spirited.mkv","size":4000}]}]},
              {"ratingKey":"12","type":"movie","title":"My Neighbor Totoro","year":1988,
               "Guid":[{"id":"tmdb://8392"}],
               "Media":[{"container":"mkv","Part":[{"key":"/library/parts/12/1/totoro.mkv","size":3000}]}]}
            ]}}
            """)
        }

        let client = PlexClient(baseURL: baseURL, token: "token", session: session)
        let items = try await client.collectionItems(
            ratingKey: "9002",
            key: "/library/sections/1/all?type=1&genre=12"
        )
        XCTAssertEqual(paths, ["/library/collections/9002/children", "/library/sections/1/all"])
        XCTAssertEqual(items.map(\.title), ["Spirited Away", "My Neighbor Totoro"])
    }

    // MARK: - Sync detection & resolution

    func testShouldSyncCollectionDetectsMarkerAndLibraryChanges() {
        let config = PlexHomeCollectionConfig(
            serverID: "srv1",
            ratingKey: "10",
            libraryID: "1",
            libraryName: "Movies",
            plexTitle: "Favorites",
            lastKnownChangeMarker: "100-50-5",
            lastLibraryChangeMarker: "200-200"
        )
        let unchanged = PlexCollection(
            ratingKey: "10", key: nil, title: "Favorites", summary: nil, thumb: nil, art: nil,
            childCount: 5, addedAt: 50, updatedAt: 100, smart: false, subtype: "movie",
            libraryID: "1", libraryName: "Movies"
        )
        XCTAssertFalse(PlexSessionManager.shouldSyncCollection(
            config: config, remote: unchanged, libraryMarker: "200-200", hasCachedItems: true, force: false
        ))
        XCTAssertTrue(PlexSessionManager.shouldSyncCollection(
            config: config, remote: unchanged, libraryMarker: "200-200", hasCachedItems: false, force: false
        ))
        XCTAssertTrue(PlexSessionManager.shouldSyncCollection(
            config: config, remote: unchanged, libraryMarker: "200-200", hasCachedItems: true, force: true
        ))
        XCTAssertTrue(PlexSessionManager.shouldSyncCollection(
            config: config, remote: unchanged, libraryMarker: "201-201", hasCachedItems: true, force: false
        ))

        let updatedRemote = PlexCollection(
            ratingKey: "10", key: nil, title: "Favorites", summary: nil, thumb: nil, art: nil,
            childCount: 6, addedAt: 50, updatedAt: 105, smart: false, subtype: "movie",
            libraryID: "1", libraryName: "Movies"
        )
        XCTAssertTrue(PlexSessionManager.shouldSyncCollection(
            config: config, remote: updatedRemote, libraryMarker: "200-200", hasCachedItems: true, force: false
        ))
    }

    func testResolveCollectionItemsPreservesOrderAndFetchesEpisodesForUnsyncedShows() async throws {
        PlexCollectionMockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/library/metadata/300/allLeaves")
            return self.respond(request, json: """
            {"MediaContainer":{"totalSize":1,"Metadata":[{
              "ratingKey":"301","type":"episode","title":"Episode One",
              "grandparentRatingKey":"300","parentIndex":1,"index":1,"duration":1800000,
              "Media":[{"container":"mp4","Part":[{"key":"/library/parts/301/1/ep1.mp4","size":900}]}]
            }]}}
            """)
        }

        let client = PlexClient(baseURL: baseURL, token: "token", session: session)
        let library = PlexLibrary(id: "1", name: "Mixed", type: "movie")
        let movie = PlexMediaItem(
            ratingKey: "200", type: "movie", title: "Z Movie", summary: nil, year: 2020,
            originallyAvailableAt: nil, rating: nil, contentRating: nil, durationMs: 6000000,
            thumb: "/thumb/200", art: nil, genres: nil, cast: nil, directors: nil,
            imdbId: "tt1111111", tmdbId: nil, showRatingKey: nil, seasonNumber: nil,
            episodeNumber: nil, partKey: "/library/parts/200/1/z.mkv", container: "mkv",
            sizeBytes: 1000, viewOffsetMs: 30000, viewCount: 0, lastViewedAt: 1700000000,
            files: []
        )
        let show = PlexMediaItem(
            ratingKey: "300", type: "show", title: "A Show", summary: nil, year: 2022,
            originallyAvailableAt: nil, rating: nil, contentRating: nil, durationMs: nil,
            thumb: "/thumb/300", art: nil, genres: nil, cast: nil, directors: nil,
            imdbId: nil, tmdbId: 999, showRatingKey: nil, seasonNumber: nil,
            episodeNumber: nil, partKey: nil, container: nil, sizeBytes: nil,
            files: []
        )

        let resolved = try await PlexSessionManager.resolveCollectionItems(
            [movie, show],
            serverID: "srv1",
            library: library,
            client: client,
            existingTitlesByRatingKey: [:]
        )

        XCTAssertEqual(resolved.titles.map(\.name), ["Z Movie", "A Show"])
        XCTAssertEqual(resolved.titles[1].items.count, 1)
        XCTAssertEqual(resolved.titles[1].items[0].ratingKey, "301")
        XCTAssertEqual(resolved.states["200"]?.viewOffsetMs, 30000)
    }

    // MARK: - Store, custom titles, ordering, Home & TVHomeCatalogOrder

    @MainActor
    func testStoreRenameReorderPersistenceAndHomeSectionGeneration() throws {
        activateTestProfile()
        let store = PlexCollectionStore.shared
        PlexLibraryIndex.shared.reload()
        store.reload()

        PlexServerStore.shared.merge([
            PlexResource(
                name: "Home Server",
                clientIdentifier: "srv1",
                accessToken: "tok",
                isOwned: true,
                connections: []
            )
        ])
        if var server = PlexServerStore.shared.server(id: "srv1") {
            server.baseURLString = "http://192.168.1.25:32400"
            PlexServerStore.shared.upsert(server)
        }

        let marvel = PlexCollection(
            ratingKey: "c1", key: nil, title: "Marvel Collection", summary: nil, thumb: nil, art: nil,
            childCount: 2, addedAt: 1, updatedAt: 2, smart: false, subtype: "movie",
            libraryID: "1", libraryName: "Movies"
        )
        let ghibli = PlexCollection(
            ratingKey: "c2", key: nil, title: "Studio Ghibli", summary: nil, thumb: nil, art: nil,
            childCount: 1, addedAt: 1, updatedAt: 2, smart: false, subtype: "movie",
            libraryID: "1", libraryName: "Movies"
        )

        store.add(marvel, serverID: "srv1")
        store.add(ghibli, serverID: "srv1")

        let item1 = PlexIndexedTitle(
            contentId: "plex-srv1-m1", serverID: "srv1", libraryID: "1", libraryName: "Movies",
            ratingKey: "m1", type: "movie", name: "Iron Man", overview: nil, year: 2008,
            genres: nil, rating: nil, contentRating: nil, premiereDate: nil, durationMs: nil,
            imdbId: "tt0371746", tmdbId: 1726, thumb: "/m1", art: nil, cast: nil, directors: nil,
            items: [PlexIndexedItem(ratingKey: "m1", partKey: "/library/parts/1/1/m1.mkv", container: "mkv", size: 100, durationMs: nil)]
        )
        let item2 = PlexIndexedTitle(
            contentId: "plex-srv1-m2", serverID: "srv1", libraryID: "1", libraryName: "Movies",
            ratingKey: "m2", type: "movie", name: "Avengers", overview: nil, year: 2012,
            genres: nil, rating: nil, contentRating: nil, premiereDate: nil, durationMs: nil,
            imdbId: nil, tmdbId: nil, thumb: "/m2", art: nil, cast: nil, directors: nil,
            items: [PlexIndexedItem(ratingKey: "m2", partKey: "/library/parts/2/1/m2.mkv", container: "mkv", size: 100, durationMs: nil)]
        )
        let item3 = PlexIndexedTitle(
            contentId: "plex-srv1-g1", serverID: "srv1", libraryID: "1", libraryName: "Movies",
            ratingKey: "g1", type: "movie", name: "Totoro", overview: nil, year: 1988,
            genres: nil, rating: nil, contentRating: nil, premiereDate: nil, durationMs: nil,
            imdbId: nil, tmdbId: nil, thumb: "/g1", art: nil, cast: nil, directors: nil,
            items: [PlexIndexedItem(ratingKey: "g1", partKey: "/library/parts/3/1/g1.mkv", container: "mkv", size: 100, durationMs: nil)]
        )

        store.updateSyncedItems([item2, item1], forID: "srv1:c1", changeMarker: "2-1-2", libraryChangeMarker: "99")
        store.updateSyncedItems([item3], forID: "srv1:c2", changeMarker: "2-1-1", libraryChangeMarker: "99")

        // Rename & reorder
        store.setCustomTitle("MCU Rewatch", forID: "srv1:c1")
        store.move(at: 1, up: true)

        let sections = store.homeSections()
        XCTAssertEqual(sections.map(\.id), ["plex_collection_srv1:c2", "plex_collection_srv1:c1"])
        XCTAssertEqual(sections.map(\.title), ["Studio Ghibli", "MCU Rewatch"])
        XCTAssertEqual(sections[0].addonName, "Plex · Home Server")
        // Exact collection order preserved (item2 before item1)
        XCTAssertEqual(sections[1].items.map(\.id), ["plex-srv1-m2", "plex-srv1-m1"])

        // Fallback metadata & stream lookup from PlexLibraryIndex without polluting `titles()`
        XCTAssertTrue(PlexLibraryIndex.shared.titles().isEmpty)
        XCTAssertEqual(PlexLibraryIndex.shared.meta(forContentId: "plex-srv1-m1")?.name, "Iron Man")
        XCTAssertEqual(PlexLibraryIndex.shared.titles(matching: "tt0371746").map(\.ratingKey), ["m1"])
        XCTAssertEqual(PlexLibraryIndex.shared.locate(partPath: "/library/parts/2/1/m2.mkv")?.item.ratingKey, "m2")

        // Persistence across reload()
        store.reload()
        XCTAssertEqual(store.collections.map(\.displayTitle), ["Studio Ghibli", "MCU Rewatch"])
        XCTAssertEqual(store.items(forID: "srv1:c1").map(\.ratingKey), ["m2", "m1"])

        // Reset custom title back to Plex title
        store.setCustomTitle("   ", forID: "srv1:c1")
        XCTAssertEqual(store.config(forID: "srv1:c1")?.displayTitle, "Marvel Collection")

        // TVHomeCatalogOrder visibility, ordering, syncItems exclusion, and delete/re-add
        TVHomeCatalogOrder.save(["plex_collection_srv1:c1", "plex_collection_srv1:c2"])
        let composed = TVHomeStore.composeMainHomePublication(
            catalogSections: [],
            collectionSections: [],
            plexCollectionSections: store.homeSections(),
            aiInput: nil,
            deferredAddonRowOrder: [],
            deferredAddonRowsByID: [:],
            deferredReadyRowsByID: [:],
            mainLoadingPlaceholders: [],
            currentSections: []
        )
        XCTAssertEqual(composed.visibleSections.map(\.id), ["plex_collection_srv1:c1", "plex_collection_srv1:c2"])

        let snapshotRow1 = TVHomeCatalogOrder.SnapshotRow(
            id: "plex_collection_srv1:c1",
            title: "Marvel Collection",
            addonName: "Plex · Home Server",
            settingsKey: "plex_collection_srv1:c1"
        )
        TVHomeCatalogOrder.writeSnapshotRows([snapshotRow1])
        TVHomeCatalogOrder.waitForSnapshotPersistenceForTesting()
        XCTAssertTrue(TVHomeCatalogOrder.isRowEnabled(snapshotRow1))
        XCTAssertTrue(TVHomeCatalogOrder.syncItems().isEmpty)

        TVHomeCatalogOrder.setRowEnabled(snapshotRow1, isEnabled: false)
        XCTAssertFalse(TVHomeCatalogOrder.isRowEnabled(snapshotRow1))
        XCTAssertEqual(store.homeSections().map(\.id), ["plex_collection_srv1:c2"])

        TVHomeCatalogOrder.deleteRow(snapshotRow1)
        XCTAssertNil(store.config(forID: "srv1:c1"))
        // Can be re-added cleanly after deletion
        store.add(marvel, serverID: "srv1")
        XCTAssertNotNil(store.config(forID: "srv1:c1"))
        XCTAssertTrue(store.config(forID: "srv1:c1")?.isEnabledOnHome == true)
    }
}
