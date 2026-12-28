import XCTest
@testable import NuvioTV

final class IPTVFailureKindTests: XCTestCase {
    func testCommonFailuresMapToUsefulCategories() {
        XCTAssertEqual(IPTVFailureKind.classify(IPTVPlaylistLoadError.httpStatus(403)), .authentication)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVXtreamError.authenticationFailed), .authentication)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVStalkerError.tooLarge), .tooLarge)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVAddonError.invalidManifestURL), .invalidAddress)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVAddonError.catalogNotFound), .invalidContent)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVAddonError.rateLimited), .rateLimited)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVXtreamError.httpStatus(429)), .rateLimited)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVXtreamError.blockedRedirect(status: 302, detail: "https://other.test (different host; credentials: yes)")), .blockedRedirect)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVPlaylistLoadError.httpStatus(429)), .rateLimited)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVAddonError.httpStatus(401)), .authentication)
        XCTAssertEqual(IPTVFailureKind.classify(IPTVPlaylistParser.ParserError.hlsPlaylist), .invalidContent)
        XCTAssertEqual(IPTVFailureKind.classify(URLError(.timedOut)), .network)
        XCTAssertEqual(IPTVFailureKind.invalidContent.localizationKey, "iptv_error_content")
        XCTAssertEqual(IPTVFailureKind.authentication.localizationKey, "iptv_error_auth")
        XCTAssertEqual(IPTVFailureKind.rateLimited.localizationKey, "iptv_error_rate_limited")
        XCTAssertEqual(IPTVFailureKind.blockedRedirect.localizationKey, "iptv_error_redirect")
        XCTAssertEqual(
            IPTVFailureKind.detailMessage(for: IPTVXtreamError.blockedRedirect(status: 302, detail: "https://other.test (different host; credentials: yes)")),
            "Blocked HTTP 302 redirect to https://other.test (different host; credentials: yes). Enter that server URL directly if you trust it."
        )
        XCTAssertNil(IPTVFailureKind.detailMessage(for: IPTVXtreamError.httpStatus(500)))
        XCTAssertEqual(IPTVFailureKind.network.localizationKey, "iptv_error_network")
        XCTAssertEqual(IPTVFailureKind.tooLarge.localizationKey, "iptv_error_size")
        XCTAssertEqual(IPTVFailureKind.storage.localizationKey, "iptv_error_storage")
        XCTAssertEqual(IPTVFailureKind.invalidAddress.localizationKey, "iptv_error_address")
        XCTAssertEqual(IPTVFailureKind.other.localizationKey, "iptv_load_error")
    }
}
