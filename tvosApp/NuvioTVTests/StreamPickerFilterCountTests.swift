import XCTest
@testable import NuvioTV

/// The Sources filter pills show how many streams each add-on returned (#948).
final class StreamPickerFilterCountTests: XCTestCase {

    private func stream(_ name: String, addon: String) -> NuvioStream {
        NuvioStream(url: "https://\(addon.lowercased()).example/\(name).mkv", name: name, description: nil, addonName: addon)
    }

    func testFilterTitleAddsTheCount() {
        XCTAssertEqual(StreamPickerListBuilder.filterTitle("Torrentio", count: 393), "Torrentio (393)")
        XCTAssertEqual(StreamPickerListBuilder.filterTitle("All", count: 726), "All (726)")
    }

    func testFilterTitleShowsZeroForAnAddonThatReturnedNothing() {
        XCTAssertEqual(StreamPickerListBuilder.filterTitle("Comet", count: 0), "Comet (0)")
    }

    func testFilterTitleKeepsTheEllipsisWithoutACountWhileLoading() {
        XCTAssertEqual(StreamPickerListBuilder.filterTitle("MediaFusion", count: 12, isLoading: true), "MediaFusion…")
    }

    func testFilterTitleIsTheNameAloneWithCountsOff() {
        XCTAssertEqual(StreamPickerListBuilder.filterTitle("Torrentio", count: 393, showsCount: false), "Torrentio")
        XCTAssertEqual(StreamPickerListBuilder.filterTitle("MediaFusion", count: 12, isLoading: true, showsCount: false), "MediaFusion…")
    }

    func testCountsAreOnUnlessTurnedOffInSettings() {
        let settings = UserDefaults(suiteName: "StreamPickerFilterCountTests")!
        settings.removePersistentDomain(forName: "StreamPickerFilterCountTests")
        XCTAssertTrue(StreamListStyle.current(in: settings).showFilterCounts)
        settings.set(false, forKey: SettingsKey.streamListFilterCounts)
        XCTAssertFalse(StreamListStyle.current(in: settings).showFilterCounts)
        settings.removePersistentDomain(forName: "StreamPickerFilterCountTests")
    }

    func testAllCountIsEveryAddonsStreams() {
        let groups = [
            AddonStreamGroup(addonId: "a", displayName: "A", streams: [stream("1", addon: "A"), stream("2", addon: "A")], isLoading: false),
            AddonStreamGroup(addonId: "b", displayName: "B", streams: [stream("3", addon: "B")], isLoading: false),
            AddonStreamGroup(addonId: "c", displayName: "C", streams: [], isLoading: true),
        ]
        let all = StreamPickerListBuilder.sourceStreams(streams: [], groups: groups, selectedAddonId: nil)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(groups.map(\.streams.count), [2, 1, 0])
    }
}
