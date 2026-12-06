import Foundation
import XCTest
@testable import NuvioTV

final class CollectionSourceIdDecodingTests: XCTestCase {
    private let decoder = JSONDecoder()

    func testCollectionWithIdsSavedAsTextStillLoads() throws {
        // Another client saved this collection with its ids in quotes. Reading them
        // only as numbers made the whole collection fail, so its Home row never showed.
        let json = """
        {
          "id": "collection-SPOTLIGHTS",
          "title": "Spotlight",
          "folders": [{
            "id": "headliner",
            "title": "The Headliner",
            "catalogSources": [],
            "focusGlowEnabled": true,
            "sources": [
              {
                "provider": "tmdb",
                "tmdbSourceType": "LIST",
                "title": "The Headliner",
                "tmdbId": "8687275",
                "mediaType": "MOVIE",
                "sortBy": "vote_average.desc",
                "filters": {}
              },
              {
                "provider": "trakt",
                "title": "Watchlist",
                "traktListId": "123456"
              },
              {
                "provider": "mdblist",
                "title": "Top Rated",
                "mdblistId": " 42 "
              }
            ]
          }]
        }
        """

        let collection = try decoder.decode(NuvioCollection.self, from: Data(json.utf8))
        let sources = try XCTUnwrap(collection.folders.first?.resolvedSources)

        XCTAssertEqual(collection.title, "Spotlight")
        XCTAssertEqual(sources.count, 3)
        XCTAssertEqual(sources[0].tmdbSourceType, "LIST")
        XCTAssertEqual(sources[0].tmdbId, 8687275)
        XCTAssertEqual(sources[1].traktListId, 123456)
        XCTAssertEqual(sources[2].mdblistId, 42)
    }

    func testIdsSavedAsNumbersStillLoad() throws {
        let json = """
        {"provider": "tmdb", "tmdbSourceType": "COMPANY", "title": "Pixar", "tmdbId": 3, "traktListId": 77}
        """

        let source = try decoder.decode(NuvioCollectionSource.self, from: Data(json.utf8))

        XCTAssertEqual(source.tmdbId, 3)
        XCTAssertEqual(source.traktListId, 77)
    }

    func testIdThatIsNotANumberIsLeftEmpty() throws {
        let json = """
        {"provider": "tmdb", "tmdbSourceType": "LIST", "title": "Broken", "tmdbId": "not-a-number"}
        """

        let source = try decoder.decode(NuvioCollectionSource.self, from: Data(json.utf8))

        XCTAssertNil(source.tmdbId)
        XCTAssertEqual(source.title, "Broken")
    }

    func testCollectionShowFocusedHeroDecodingDefaultsAndOverrides() throws {
        let omittedJSON = """
        {
          "id": "c1",
          "title": "Default Collection",
          "viewMode": "ROWS",
          "folders": []
        }
        """
        let defaultCollection = try decoder.decode(NuvioCollection.self, from: Data(omittedJSON.utf8))
        XCTAssertTrue(defaultCollection.showFocusedHero)

        let camelFalseJSON = """
        {
          "id": "c2",
          "title": "Compact List Collection",
          "viewMode": "ROWS",
          "showFocusedHero": false,
          "folders": []
        }
        """
        let camelCollection = try decoder.decode(NuvioCollection.self, from: Data(camelFalseJSON.utf8))
        XCTAssertFalse(camelCollection.showFocusedHero)

        let snakeFalseJSON = """
        {
          "id": "c3",
          "title": "Snake Case Collection",
          "view_mode": "FOLLOW_LAYOUT",
          "show_focused_hero": false,
          "folders": []
        }
        """
        let snakeCollection = try decoder.decode(NuvioCollection.self, from: Data(snakeFalseJSON.utf8))
        XCTAssertFalse(snakeCollection.showFocusedHero)
        XCTAssertEqual(snakeCollection.viewMode, .followLayout)
    }

    func testCollectionFolderShowsFocusedHeroMatrixAndEquatable() throws {
        let folder = try decoder.decode(
            NuvioCollectionFolder.self,
            from: Data(#"{"id":"f1","title":"Folder"}"#.utf8)
        )

        let rowsHeroOn = TVCollectionFolderItem(
            collectionId: "c",
            folder: folder,
            sources: [],
            viewMode: .rows,
            showFocusedHero: true
        )
        let rowsHeroOff = TVCollectionFolderItem(
            collectionId: "c",
            folder: folder,
            sources: [],
            viewMode: .rows,
            showFocusedHero: false
        )
        XCTAssertNotEqual(rowsHeroOn, rowsHeroOff)
        XCTAssertTrue(rowsHeroOn.showsFocusedHero(homeLayout: "Modern"))
        XCTAssertTrue(rowsHeroOn.showsFocusedHero(homeLayout: "Compact"))
        XCTAssertTrue(rowsHeroOn.showsFocusedHero(homeLayout: "Grid View"))
        XCTAssertFalse(rowsHeroOff.showsFocusedHero(homeLayout: "Modern"))
        XCTAssertFalse(rowsHeroOff.showsFocusedHero(homeLayout: "Compact"))
        XCTAssertFalse(rowsHeroOff.showsFocusedHero(homeLayout: "Grid View"))

        let followHeroOn = TVCollectionFolderItem(
            collectionId: "c",
            folder: folder,
            sources: [],
            viewMode: .followLayout,
            showFocusedHero: true
        )
        let followHeroOff = TVCollectionFolderItem(
            collectionId: "c",
            folder: folder,
            sources: [],
            viewMode: .followLayout,
            showFocusedHero: false
        )
        XCTAssertTrue(followHeroOn.showsFocusedHero(homeLayout: "Modern"))
        XCTAssertTrue(followHeroOn.showsFocusedHero(homeLayout: "Compact"))
        XCTAssertFalse(followHeroOn.showsFocusedHero(homeLayout: "Grid View"))
        XCTAssertFalse(followHeroOff.showsFocusedHero(homeLayout: "Modern"))

        let tabsHeroOn = TVCollectionFolderItem(
            collectionId: "c",
            folder: folder,
            sources: [],
            viewMode: .tabbedGrid,
            showFocusedHero: true
        )
        XCTAssertFalse(tabsHeroOn.showsFocusedHero(homeLayout: "Modern"))
        XCTAssertFalse(tabsHeroOn.showsFocusedHero(homeLayout: "Compact"))
    }
}

final class CollectionsExportFileTests: XCTestCase {
    private var root: URL!
    private var caches: URL!
    private var documents: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        caches = root.appendingPathComponent("Caches", isDirectory: true)
        documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testExportUsesCacheURLAndRoundTripsUnknownMetadata() throws {
        let data = Data(#"[{"id":"one","title":"One","extra":{"nested":[1,"keep"]}}]"#.utf8)
        let expectedURL = caches.appendingPathComponent("nuvio-collections.json")

        XCTAssertEqual(LocalCollectionsExportFile.primaryURL(cachesDirectory: caches), expectedURL)
        try LocalCollectionsExportFile.write(data, cachesDirectory: caches)
        let rows = try XCTUnwrap(LocalCollectionsExportFile.parse(LocalCollectionsExportFile.read(
            cachesDirectory: caches,
            documentsDirectory: documents
        )))

        let extra = try XCTUnwrap(rows[0]["extra"] as? [String: Any])
        let nested = try XCTUnwrap(extra["nested"] as? [Any])
        XCTAssertEqual(nested[0] as? Int, 1)
        XCTAssertEqual(nested[1] as? String, "keep")
    }

    func testLegacyDocumentsFileIsUsedOnlyWhenPrimaryIsMissing() throws {
        let legacyData = Data(#"[{"id":"legacy","title":"Legacy"}]"#.utf8)
        let legacyURL = documents.appendingPathComponent("nuvio-collections.json")
        try legacyData.write(to: legacyURL)

        XCTAssertEqual(try LocalCollectionsExportFile.read(cachesDirectory: caches, documentsDirectory: documents), legacyData)

        let currentData = Data("not-json".utf8)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try currentData.write(to: caches.appendingPathComponent("nuvio-collections.json"))
        XCTAssertEqual(try LocalCollectionsExportFile.read(cachesDirectory: caches, documentsDirectory: documents), currentData)
        XCTAssertNil(LocalCollectionsExportFile.parse(currentData))
    }
}
