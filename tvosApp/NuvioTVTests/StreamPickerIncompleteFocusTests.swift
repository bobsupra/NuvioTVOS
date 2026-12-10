import XCTest
@testable import NuvioTV

/// A Usenet release the availability check finds incomplete while it's focused goes last in the
/// stream list; the focus stays at its place, on the stream that moves up into it.
final class StreamPickerIncompleteFocusTests: XCTestCase {
    func testTheStreamMovingUpTakesTheFocus() {
        let replacement = StreamPickerListBuilder.rowTakingPlace(
            of: "b",
            wasAt: 1,
            in: ["a", "c", "d", "b"],
            isIncomplete: { $0 == "b" }
        )
        XCTAssertEqual(replacement, "c")
    }

    func testAStreamThatIsntIncompleteKeepsTheFocus() {
        let replacement = StreamPickerListBuilder.rowTakingPlace(
            of: "b",
            wasAt: 1,
            in: ["new", "a", "b"],
            isIncomplete: { _ in false }
        )
        XCTAssertNil(replacement)
    }

    func testAStreamThatMovedUpOrStayedKeepsTheFocus() {
        XCTAssertNil(StreamPickerListBuilder.rowTakingPlace(of: "b", wasAt: 1, in: ["a", "b", "c"], isIncomplete: { _ in true }))
        XCTAssertNil(StreamPickerListBuilder.rowTakingPlace(of: "b", wasAt: 2, in: ["b", "a", "c"], isIncomplete: { _ in true }))
    }

    func testNothingFocusedOrGoneKeepsItAsItIs() {
        XCTAssertNil(StreamPickerListBuilder.rowTakingPlace(of: nil, wasAt: 0, in: ["a"], isIncomplete: { _ in true }))
        XCTAssertNil(StreamPickerListBuilder.rowTakingPlace(of: "b", wasAt: nil, in: ["a", "b"], isIncomplete: { _ in true }))
        XCTAssertNil(StreamPickerListBuilder.rowTakingPlace(of: "x", wasAt: 0, in: ["a", "b"], isIncomplete: { _ in true }))
    }
}
