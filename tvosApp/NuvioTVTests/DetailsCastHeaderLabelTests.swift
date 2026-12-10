import XCTest
@testable import NuvioTV

final class DetailsCastHeaderLabelTests: XCTestCase {
    func testMovieAndSeriesUseTheirRespectiveLabels() {
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: " Movie "), "details_director_and_cast")
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: "FILM"), "details_director_and_cast")
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: "movies"), "details_director_and_cast")
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: "Films"), "details_director_and_cast")
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: "series"), "details_creator_and_cast")
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: "tv_show"), "details_creator_and_cast")
    }

    func testUnknownTypeUsesNeutralLabel() {
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: "channel"), "details_cast_and_crew")
        XCTAssertEqual(DetailsCastHeaderLabel.localizationKey(for: ""), "details_cast_and_crew")
    }

    func testCastPeopleBuilderPreservesFullPeopleListWithoutLimit() {
        let people = (1...25).map { index in
            TmdbPersonMetadata(
                name: "Actor \(index)",
                role: "Role \(index)",
                profileURL: nil,
                tmdbId: index,
                credit: .cast
            )
        }

        let resolved = DetailsCastPeopleBuilder.resolve(people: people, meta: nil)
        XCTAssertEqual(resolved.count, 25)
        XCTAssertEqual(resolved.map(\.name), people.map(\.name))
    }

    func testCastPeopleBuilderFallsBackToFullMetaCastAndCrewWithoutLimit() {
        let castNames = (1...14).map { "Cast Member \($0)" }
        let metaWithCast = NuvioMeta(
            id: "tt0133093",
            name: "The Matrix",
            type: "movie",
            cast: castNames,
            director: ["Lana Wachowski"],
            writer: ["Lilly Wachowski"]
        )

        let resolvedCast = DetailsCastPeopleBuilder.resolve(people: [], meta: metaWithCast)
        XCTAssertEqual(resolvedCast.count, 14)
        XCTAssertEqual(resolvedCast.map(\.name), castNames)

        let crewOnlyMeta = NuvioMeta(
            id: "tt0133094",
            name: "Crew Only",
            type: "movie",
            cast: [],
            director: (1...5).map { "Director \($0)" },
            writer: (1...6).map { "Writer \($0)" }
        )

        let resolvedCrew = DetailsCastPeopleBuilder.resolve(people: [], meta: crewOnlyMeta)
        XCTAssertEqual(resolvedCrew.count, 11)
        XCTAssertEqual(
            resolvedCrew.map(\.name),
            (1...5).map { "Director \($0)" } + (1...6).map { "Writer \($0)" }
        )
    }

    func testCastWindowKeepsPreviousCardsMaterializedForBackwardNavigation() {
        XCTAssertEqual(
            DetailsCastWindow.materializedRange(totalCount: 50, scrollIndex: 1, builtAfter: 12),
            0..<14
        )
        XCTAssertEqual(
            DetailsCastWindow.materializedRange(totalCount: 50, scrollIndex: 20, builtAfter: 12),
            12..<33
        )
        XCTAssertEqual(
            DetailsCastWindow.materializedRange(totalCount: 50, scrollIndex: 49, builtAfter: 12),
            41..<50
        )
        XCTAssertEqual(
            DetailsCastWindow.materializedRange(totalCount: 0, scrollIndex: 0, builtAfter: 12),
            0..<0
        )
    }
}
