import XCTest
@testable import NuvioTV

/// YouTube's visionOS client is refused without a visitor ID, so the trailer resolver reads
/// one from Innertube responses (`/youtubei/v1/visitor_id`, or a refused player response).
final class YouTubeTrailerVisitorDataTests: XCTestCase {
    func testVisitorDataIsReadFromResponseContext() {
        let response: [String: Any] = [
            "responseContext": [
                "visitorData": "CgtVaXRvcklkMTIzKOWs",
                "serviceTrackingParams": []
            ],
            "playabilityStatus": ["status": "LOGIN_REQUIRED"]
        ]
        XCTAssertEqual(YouTubeTrailerResolver.visitorData(in: response), "CgtVaXRvcklkMTIzKOWs")
    }

    func testSurroundingWhitespaceIsTrimmed() {
        let response: [String: Any] = ["responseContext": ["visitorData": "  CgtVaXRvcklk\n"]]
        XCTAssertEqual(YouTubeTrailerResolver.visitorData(in: response), "CgtVaXRvcklk")
    }

    func testMissingOrEmptyVisitorDataGivesNil() {
        XCTAssertNil(YouTubeTrailerResolver.visitorData(in: [:]))
        XCTAssertNil(YouTubeTrailerResolver.visitorData(in: ["responseContext": [:]]))
        XCTAssertNil(YouTubeTrailerResolver.visitorData(in: ["responseContext": ["visitorData": "   "]]))
        XCTAssertNil(YouTubeTrailerResolver.visitorData(in: ["responseContext": ["visitorData": 42]]))
        XCTAssertNil(YouTubeTrailerResolver.visitorData(in: ["visitorData": "CgtVaXRvcklk"]))
    }
}
