import XCTest
@testable import NuvioTV

/// The source picker's empty panel offers the add-on settings only when no add-on beyond the built-in ones is on.
final class StreamPickerAddonSettingsButtonTests: XCTestCase {
    func testOffersTheAddonSettingsWhenNoAddonIsConfigured() {
        XCTAssertTrue(StreamPickerListBuilder.offersAddonSettings(emptyReason: .noAddonsConfigured))
    }

    func testKeepsTheSamePanelWhenConfiguredAddonsFoundNothing() {
        for reason in [StreamsEmptyStateReason.noCompatibleAddons, .noStreamsFound, nil] {
            XCTAssertFalse(StreamPickerListBuilder.offersAddonSettings(emptyReason: reason))
        }
    }
}
