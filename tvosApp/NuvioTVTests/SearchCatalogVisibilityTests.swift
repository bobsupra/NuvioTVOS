import Foundation
import XCTest
@testable import NuvioTV

final class SearchCatalogVisibilityTests: XCTestCase {
    private func catalog(_ json: String) throws -> AddonManifestCatalog {
        try JSONDecoder().decode(AddonManifestCatalog.self, from: Data(json.utf8))
    }

    func testBrowseableCatalogWithOptionalSearchExtraQualifiesForSearch() throws {
        let popular = try catalog(
            #"{"type":"movie","id":"popular","extra":[{"name":"search","isRequired":false}]}"#
        )

        XCTAssertTrue(popular.eligibleForHome)
        XCTAssertTrue(popular.supportsSearch)
    }

    func testSearchOnlyMovieAndSeriesEndpointsQualify() throws {
        let movie = try catalog(
            #"{"type":"movie","id":"search.movie","extra":[{"name":"search","isRequired":true}]}"#
        )
        let series = try catalog(
            #"{"type":"series","id":"search.series","extra":[{"name":"search","isRequired":true}]}"#
        )

        XCTAssertFalse(movie.eligibleForHome)
        XCTAssertFalse(series.eligibleForHome)
        XCTAssertTrue(movie.supportsSearch)
        XCTAssertTrue(series.supportsSearch)
    }

    func testSearchRequiresStructuredExtraAndNoOtherRequiredExtra() throws {
        let legacySupportedOnly = try catalog(
            #"{"type":"movie","id":"legacy","extraSupported":["search"]}"#
        )
        let legacyRequiredOnly = try catalog(
            #"{"type":"movie","id":"legacy-required","extraRequired":["search"]}"#
        )
        let blockedByRequiredGenre = try catalog(
            #"{"type":"movie","id":"genre-search","extra":[{"name":"search"},{"name":"genre","isRequired":true,"options":["Drama"]}]}"#
        )
        let mixedCaseSearchName = try catalog(
            #"{"type":"movie","id":"mixed-case","extra":[{"name":"Search","isRequired":true}]}"#
        )
        let malformedLegacyExtraSupported = try catalog(
            #"{"type":"movie","id":"search","extra":[{"name":"search","isRequired":false}],"extraSupported":{"malformed":true}}"#
        )

        XCTAssertFalse(legacySupportedOnly.supportsSearch)
        XCTAssertFalse(legacyRequiredOnly.supportsSearch)
        XCTAssertFalse(blockedByRequiredGenre.supportsSearch)
        XCTAssertFalse(mixedCaseSearchName.supportsSearch)
        XCTAssertTrue(malformedLegacyExtraSupported.supportsSearch)
    }

    func testOptionsThatAreNotTextAreSkipped() throws {
        let mixed = try catalog(
            #"{"type":"movie","id":"mixed","extra":[{"name":"genre","isRequired":true,"options":[2026,"Drama",null,{"name":"War"},"Comedy"]}]}"#
        )
        let onlyNumbers = try catalog(
            #"{"type":"movie","id":"years","extra":[{"name":"genre","isRequired":true,"options":[2025,2026]}]}"#
        )

        XCTAssertEqual(mixed.extra?.first?.options, ["Drama", "Comedy"])
        XCTAssertTrue(mixed.supportsDiscover)
        XCTAssertEqual(onlyNumbers.extra?.first?.options, [])
        XCTAssertFalse(onlyNumbers.supportsDiscover)
    }

    func testAValidCatalogKeepsEveryExtraAndOption() throws {
        let valid = try catalog(
            #"{"type":"movie","id":"top","extra":[{"name":"genre","isRequired":true,"options":["Drama","","Drama"]},{"name":"skip"},{"name":"search","isRequired":false,"options":null}]}"#
        )

        XCTAssertEqual(valid.extra?.map(\.name), ["genre", "skip", "search"])
        XCTAssertEqual(valid.extra?.map(\.isRequired), [true, nil, false])
        XCTAssertEqual(valid.extra?.map(\.options), [["Drama", "", "Drama"], nil, nil])
    }
}
