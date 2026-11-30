import XCTest
@testable import NuvioTV

@MainActor
final class CollectionSectionsSignatureTests: XCTestCase {
    func testADifferentTMDBListChangesTheSignature() throws {
        let before = try section(sources: [NuvioCollectionSource(provider: "tmdb", tmdbSourceType: "LIST", tmdbId: 1)])
        let after = try section(sources: [NuvioCollectionSource(provider: "tmdb", tmdbSourceType: "LIST", tmdbId: 2)])

        XCTAssertNotEqual(
            TVHomeView.collectionSectionsSignature([before]),
            TVHomeView.collectionSectionsSignature([after])
        )
    }

    func testTraktMDBListAndAddonGenreChangesAlsoChangeTheSignature() throws {
        let pairs: [(NuvioCollectionSource, NuvioCollectionSource)] = [
            (NuvioCollectionSource(provider: "trakt", traktListId: 10),
             NuvioCollectionSource(provider: "trakt", traktListId: 11)),
            (NuvioCollectionSource(provider: "mdblist", mdblistId: 20),
             NuvioCollectionSource(provider: "mdblist", mdblistId: 21)),
            (NuvioCollectionSource(addonId: "addon", type: "movie", catalogId: "top", genre: "Action"),
             NuvioCollectionSource(addonId: "addon", type: "movie", catalogId: "top", genre: "Comedy"))
        ]

        for (old, new) in pairs {
            XCTAssertNotEqual(
                TVHomeView.collectionSectionsSignature([try section(sources: [old])]),
                TVHomeView.collectionSectionsSignature([try section(sources: [new])]),
                old.routeKey
            )
        }
    }

    func testTheSameSourcesKeepTheSignature() throws {
        let sources = [
            NuvioCollectionSource(provider: "tmdb", tmdbSourceType: "LIST", tmdbId: 1),
            NuvioCollectionSource(addonId: "addon", type: "series", catalogId: "top")
        ]

        XCTAssertEqual(
            TVHomeView.collectionSectionsSignature([try section(sources: sources)]),
            TVHomeView.collectionSectionsSignature([try section(sources: sources)])
        )
    }

    private func section(sources: [NuvioCollectionSource]) throws -> TVHomeSection {
        let folder = try JSONDecoder().decode(
            NuvioCollectionFolder.self,
            from: Data(#"{"id":"folder","title":"Folder"}"#.utf8)
        )
        let item = TVCollectionFolderItem(collectionId: "collection", folder: folder, sources: sources)
        return TVHomeSection(id: "collection_collection", title: "Collection", items: [], collectionFolders: [item])
    }
}
