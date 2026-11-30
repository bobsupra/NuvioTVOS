import XCTest
@testable import NuvioTV

/// Stream List › Badge Spacing: the space between two badges on a card.
final class StreamListBadgeSpacingTests: XCTestCase {
    func testBadgeSpacingIsReadFromSettings() throws {
        let suite = "StreamListBadgeSpacingTests.\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }

        let standard = StreamListStyle.current(in: settings)
        XCTAssertEqual(standard.badgeSpacing, .standard)
        XCTAssertEqual(standard.badgeGapFactor, 1, "the default keeps today's spacing")

        settings.set(StreamListStyle.Spacing.tight.rawValue, forKey: SettingsKey.streamListBadgeSpacing)
        let tight = StreamListStyle.current(in: settings)
        XCTAssertEqual(tight.badgeSpacing, .tight)
        XCTAssertLessThan(tight.badgeGapFactor, 1)
        XCTAssertNotEqual(tight, standard, "a card redraws when the spacing changes")

        settings.set(StreamListStyle.Spacing.loose.rawValue, forKey: SettingsKey.streamListBadgeSpacing)
        XCTAssertGreaterThan(StreamListStyle.current(in: settings).badgeGapFactor, 1)

        settings.set("unknown", forKey: SettingsKey.streamListBadgeSpacing)
        XCTAssertEqual(StreamListStyle.current(in: settings).badgeSpacing, .standard)
    }
}
