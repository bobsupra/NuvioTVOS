import XCTest
@testable import NuvioTV

final class StreamPickerInitialFocusTests: XCTestCase {
    private func stream(_ path: String, addon: String) -> NuvioStream {
        NuvioStream(url: "https://example.test/\(path)", name: "1080p", description: nil, addonName: addon)
    }

    private func group(_ id: String, _ streams: [NuvioStream], loading: Bool) -> AddonStreamGroup {
        AddonStreamGroup(addonId: id, displayName: id, streams: streams, isLoading: loading)
    }

    private func waits(
        _ groups: [AddonStreamGroup],
        firstRow: NuvioStream?,
        sort: StreamSortOption = .default,
        selectedAddonId: String? = nil
    ) -> Bool {
        StreamPickerListBuilder.higherRankedAddonStillLoading(
            sortOption: sort,
            selectedAddonId: selectedAddonId,
            groups: groups,
            firstRow: firstRow
        )
    }

    func testWaitsWhileAnAddonRankedAboveTheFirstRowIsLoading() {
        let late = stream("late", addon: "C")
        let groups = [group("A", [], loading: true), group("B", [], loading: false), group("C", [late], loading: false)]
        XCTAssertTrue(waits(groups, firstRow: late))
    }

    func testDoesNotWaitOnceEveryAddonAboveHasAnswered() {
        let first = stream("first", addon: "A")
        let late = stream("late", addon: "C")
        let groups = [group("A", [first], loading: false), group("B", [], loading: false), group("C", [late], loading: false)]
        XCTAssertFalse(waits(groups, firstRow: first))
    }

    func testAddonsRankedBelowTheFirstRowDoNotDelayIt() {
        let first = stream("first", addon: "A")
        let groups = [group("A", [first], loading: false), group("B", [], loading: true), group("C", [], loading: true)]
        XCTAssertFalse(waits(groups, firstRow: first))
    }

    func testAnAddonAboveThatAnsweredWithNothingDoesNotDelayIt() {
        let late = stream("late", addon: "B")
        let groups = [group("A", [], loading: false), group("B", [late], loading: false), group("C", [], loading: true)]
        XCTAssertFalse(waits(groups, firstRow: late))
    }

    func testOtherSortsDoNotWait() {
        let late = stream("late", addon: "B")
        let groups = [group("A", [], loading: true), group("B", [late], loading: false)]
        for sort in [StreamSortOption.quality, .size, .name, .recommended] {
            XCTAssertFalse(waits(groups, firstRow: late, sort: sort), "\(sort)")
        }
    }

    func testASingleAddonFilterDoesNotWait() {
        let late = stream("late", addon: "B")
        let groups = [group("A", [], loading: true), group("B", [late], loading: false)]
        XCTAssertFalse(waits(groups, firstRow: late, selectedAddonId: "B"))
    }

    func testNoRowsDoesNotWait() {
        XCTAssertFalse(waits([group("A", [], loading: true)], firstRow: nil))
    }
}
