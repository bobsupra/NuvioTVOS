import Foundation
import XCTest
@testable import NuvioTV

final class LibraryStatusAndPartyTests: XCTestCase {

    // MARK: - LibraryListStatus

    func testWireValuesMatchAndroidTrackingListStatus() {
        XCTAssertEqual(LibraryListStatus.watching.rawValue, "watching")
        XCTAssertEqual(LibraryListStatus.planToWatch.rawValue, "plantowatch")
        XCTAssertEqual(LibraryListStatus.onHold.rawValue, "hold")
        XCTAssertEqual(LibraryListStatus.completed.rawValue, "completed")
        XCTAssertEqual(LibraryListStatus.dropped.rawValue, "dropped")

        XCTAssertEqual(LibraryListStatus.fromWireValue("WATCHING"), .watching)
        XCTAssertEqual(LibraryListStatus.fromWireValue("plantowatch"), .planToWatch)
        XCTAssertEqual(LibraryListStatus.fromWireValue("hold"), .onHold)
        XCTAssertNil(LibraryListStatus.fromWireValue("  "))
        XCTAssertNil(LibraryListStatus.fromWireValue("unknown"))
    }

    func testSupportedContentTypes() {
        XCTAssertEqual(
            LibraryListStatus.available(for: "movie"),
            [.planToWatch, .completed, .dropped]
        )
        XCTAssertEqual(
            LibraryListStatus.available(for: "series"),
            [.watching, .planToWatch, .onHold, .completed, .dropped]
        )
    }

    // MARK: - LibraryStatusAutomation

    func testMovieAndSeriesAutomationRules() {
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)

        let movieCompleted = LibraryStatusAutomation.suggestedStatus(
            contentType: "movie",
            currentStatus: .planToWatch,
            statusUpdatedAt: t1,
            lastCompletedAt: t2,
            lastInProgressAt: t1,
            isSeriesFullyWatched: false
        )
        XCTAssertEqual(movieCompleted?.status, .completed)

        let seriesWatching = LibraryStatusAutomation.suggestedStatus(
            contentType: "series",
            currentStatus: .planToWatch,
            statusUpdatedAt: t1,
            lastCompletedAt: nil,
            lastInProgressAt: t2,
            isSeriesFullyWatched: false
        )
        XCTAssertEqual(seriesWatching?.status, .watching)

        let seriesCompleted = LibraryStatusAutomation.suggestedStatus(
            contentType: "series",
            currentStatus: .watching,
            statusUpdatedAt: t2,
            lastCompletedAt: t2,
            lastInProgressAt: t1,
            isSeriesFullyWatched: true
        )
        XCTAssertEqual(seriesCompleted?.status, .completed)
    }

    // MARK: - Backward-compatible LibraryStoreItem coding

    func testLegacyLibraryStoreItemDecodesWithoutStatusFields() throws {
        let meta = NuvioMeta(id: "tt1234567", name: "Example", type: "movie")
        let legacy: [String: Any] = [
            "meta": try JSONSerialization.jsonObject(with: JSONEncoder().encode(meta)),
            "addedAt": Date(timeIntervalSince1970: 1_700_000_000).timeIntervalSinceReferenceDate
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let decoded = try JSONDecoder().decode(LibraryStoreItem.self, from: data)
        XCTAssertNil(decoded.status)
        XCTAssertEqual(decoded.effectiveStatus, .planToWatch)
        XCTAssertNil(decoded.statusUpdatedAt)
    }

    func testLibraryStorePersistsStatusChangesPerProfile() {
        let profile = "test-status-\(UUID().uuidString)"
        let previousProfile = LibraryStore.activeProfileId
        LibraryStore.setActiveProfile(profile)
        defer {
            LibraryStore.replaceAll([])
            LibraryStore.setActiveProfile(previousProfile)
        }

        let show = NuvioMeta(id: "tt9876543", name: "Test Show", type: "series")
        LibraryStore.add(show)
        XCTAssertEqual(LibraryStore.status(metaId: show.id, type: show.type), .planToWatch)

        LibraryStore.setStatus(.watching, for: show)
        XCTAssertEqual(LibraryStore.status(metaId: show.id, type: show.type), .watching)

        LibraryStore.setStatus(.completed, for: show)
        XCTAssertEqual(LibraryStore.status(metaId: show.id, type: show.type), .completed)
    }

    // MARK: - WatchPartyResponseHeadersAdapter blank cookie guard

    func testResponseHeadersAdapterIgnoresBlankSetCookie() throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.test/video.m3u8"))
        var stream = WatchPartyStream(
            mediaKey: "movie|tt42||",
            url: url.absoluteString,
            headers: ["Referer": "https://origin.example.test"]
        )
        stream.responseHeaders = ["Set-Cookie": "   \n  ", "X-Custom": "value"]

        let adapted = WatchPartyResponseHeadersAdapter.adapt(stream: stream, targetURL: url)
        XCTAssertNil(adapted.headers["Cookie"])
        XCTAssertEqual(adapted.headers["Referer"], "https://origin.example.test")
        XCTAssertTrue(adapted.responseHeaders.isEmpty)
    }
}
