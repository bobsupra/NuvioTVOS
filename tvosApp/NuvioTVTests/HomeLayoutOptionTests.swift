import XCTest
@testable import NuvioTV

/// Settings > Layout > Home Layout: the layouts' shown names and order (`HomeLayoutOption`).
final class HomeLayoutOptionTests: XCTestCase {
    func testLayoutsAreShownByWhatTheyShow() {
        XCTAssertEqual(HomeLayoutOption.label("Modern"), "Default")
        XCTAssertEqual(HomeLayoutOption.label("Grid View"), "Poster Grid")
        XCTAssertEqual(HomeLayoutOption.label("Compact"), "Compact")
    }

    func testLayoutsAreListedByShownName() {
        XCTAssertEqual(HomeLayoutOption.sorted.map(HomeLayoutOption.label), ["Compact", "Default", "Desktop", "Poster Grid", "TV App"])
    }

    func testStoredValuesAreUnchanged() {
        // A profile keeps its layout: only the shown names change.
        XCTAssertEqual(Set(HomeLayoutOption.stored), ["Modern", "Grid View", "Compact", "Desktop", TVAppHome.layout])
        XCTAssertEqual(HomeLayoutOption.sorted, ["Compact", "Modern", "Desktop", "Grid View", TVAppHome.layout])
    }

    func testAnUnknownStoredValueKeepsItsOwnLabel() {
        XCTAssertEqual(HomeLayoutOption.label("Classic"), L10n.optionLabel("Classic"))
    }
}
