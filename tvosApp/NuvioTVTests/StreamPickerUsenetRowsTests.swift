import XCTest
@testable import NuvioTV

/// The Sources list's Usenet streams, worked out once per list rebuild rather than
/// on every focus move in the overlay's body.
final class StreamPickerUsenetRowsTests: XCTestCase {

    private func usenetURL(_ name: String) -> String {
        UsenetStreamSpec(nzbURL: URL(string: "https://i.example/\(name).nzb")!).url.absoluteString
    }

    func testUsenetRowsFindUsenetStreamsOnceInListOrder() {
        let debrid = NuvioStream(url: "https://debrid.example/1.mkv", name: "Debrid", description: nil, addonName: "A")
        let first = NuvioStream(url: usenetURL("a"), name: "Usenet A", description: nil, addonName: "U")
        let second = NuvioStream(url: usenetURL("b"), name: "Usenet B", description: nil, addonName: "U")
        let third = NuvioStream(url: usenetURL("c"), name: "Usenet C", description: nil, addonName: "U")
        let picker = [first, debrid, second, third]
        let focusIDs = ["r0", "r1", "r2", "r3"]
        // The last-played row (r0) is shown above the list, not among the source rows.
        let rows = StreamPickerUsenetRows(
            pickerStreams: picker,
            pickerRowFocusIDs: focusIDs,
            sourceRows: [debrid, second, third]
        )

        XCTAssertEqual(rows.rowFocusIDs, ["r0", "r2", "r3"])
        XCTAssertEqual(rows.sourceStreams.map(\.name), ["Usenet B", "Usenet C"])
        XCTAssertEqual(rows.firstSpec, UsenetAvailabilityChecker.spec(for: second))
        XCTAssertEqual(rows.streamsToCheck(autoCheckCount: 0).map(\.name), [])
        XCTAssertEqual(rows.streamsToCheck(autoCheckCount: 1).map(\.name), ["Usenet B"])
        XCTAssertEqual(rows.streamsToCheck(autoCheckCount: 5).map(\.name), ["Usenet B", "Usenet C"])
        XCTAssertEqual(rows.streamsToCheck(autoCheckCount: -1).map(\.name), ["Usenet B", "Usenet C"])
    }

    func testUsenetRowsEmptyWithoutUsenet() {
        let debrid = NuvioStream(url: "https://debrid.example/1.mkv", name: "Debrid", description: nil, addonName: "A")
        let rows = StreamPickerUsenetRows(pickerStreams: [debrid], pickerRowFocusIDs: ["r0"], sourceRows: [debrid])
        XCTAssertTrue(rows.rowFocusIDs.isEmpty)
        XCTAssertTrue(rows.sourceStreams.isEmpty)
        XCTAssertNil(rows.firstSpec)
        XCTAssertTrue(StreamPickerUsenetRows.empty.streamsToCheck(autoCheckCount: -1).isEmpty)
    }
}
