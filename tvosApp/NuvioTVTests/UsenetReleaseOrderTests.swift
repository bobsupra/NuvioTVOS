import XCTest
@testable import NuvioTV

/// The stream list puts Usenet releases known incomplete after their add-on's other streams,
/// and played ones before them with Played Releases First (`UsenetAvailabilityChecker.ordered`).
final class UsenetReleaseOrderTests: XCTestCase {
    private func stream(_ name: String, addon: String) -> NuvioStream {
        NuvioStream(url: "https://\(addon.lowercased()).example/\(name)", name: name, description: nil, addonName: addon)
    }

    private let normal = UsenetAvailabilityChecker.normalRank
    private let played = UsenetAvailabilityChecker.playedRank
    private let incomplete = UsenetAvailabilityChecker.incompleteRank

    func testAnIncompleteReleaseGoesAfterItsAddonsOtherStreams() {
        let streams = [stream("a1", addon: "A"), stream("a2", addon: "A"), stream("a3", addon: "A"),
                       stream("b1", addon: "B")]
        let ordered = UsenetAvailabilityChecker.ordered(streams, ranks: [incomplete, normal, normal, normal])
        XCTAssertEqual(ordered.map(\.name), ["a2", "a3", "a1", "b1"])
    }

    func testOtherAddonsKeepTheirPlacesWhenTheListMixesAddons() {
        // Sorted by quality across add-ons: A's streams take places 0, 2 and 4.
        let streams = [stream("a1", addon: "A"), stream("b1", addon: "B"), stream("a2", addon: "A"),
                       stream("b2", addon: "B"), stream("a3", addon: "A")]
        let ordered = UsenetAvailabilityChecker.ordered(streams, ranks: [incomplete, normal, normal, incomplete, normal])
        XCTAssertEqual(ordered.map(\.name), ["a2", "b1", "a3", "b2", "a1"])
    }

    func testPlayedReleasesComeFirstAndTheRestKeepTheirOrder() {
        let streams = [stream("a1", addon: "A"), stream("a2", addon: "A"), stream("a3", addon: "A"),
                       stream("a4", addon: "A")]
        let ordered = UsenetAvailabilityChecker.ordered(streams, ranks: [incomplete, normal, normal, played])
        XCTAssertEqual(ordered.map(\.name), ["a4", "a2", "a3", "a1"])
    }

    func testNothingKnownChangesNothing() {
        let streams = [stream("a1", addon: "A"), stream("b1", addon: "B")]
        XCTAssertEqual(UsenetAvailabilityChecker.ordered(streams, ranks: [normal, normal]).map(\.name), ["a1", "b1"])
    }
}
