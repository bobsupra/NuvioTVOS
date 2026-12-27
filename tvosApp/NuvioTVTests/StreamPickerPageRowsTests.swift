import XCTest
@testable import NuvioTV

/// The Sources list builds a row for each source of the page shown, once per evaluation of
/// its panel, and does not hash the series' episodes again when focus moves to the next source.
final class StreamPickerPageRowsTests: XCTestCase {

    private func streams(_ count: Int, addon: String = "Torrentio") -> [NuvioStream] {
        (1...count).map {
            NuvioStream(url: "https://\(addon).example/\($0).mkv", name: "Source \($0) - 1080p", description: nil, addonName: addon)
        }
    }

    /// The page's rows, each as its source and focus id, and how many rows were built for them.
    private func page(
        _ streams: [NuvioStream], _ focusIDs: [String], without excluded: String? = nil, limit: Int
    ) -> (rows: [String], totalCount: Int, built: Int) {
        var built = 0
        let page = StreamPickerListBuilder.sourceRowsPage(
            streams: streams, rowFocusIDs: focusIDs, excludedRowFocusID: excluded, limit: limit
        ) { stream, focusID in
            built += 1
            return "\(stream.id) \(focusID)"
        }
        return (page.rows, page.totalCount, built)
    }

    func testPageOfTwentyBuildsTwentyRowsOutOfThreeHundredSources() {
        let all = streams(300)
        let focusIDs = StreamPickerListBuilder.rowFocusIDs(for: all)
        let shown = page(all, focusIDs, limit: StreamPickerListBuilder.defaultPageSize)

        XCTAssertEqual(shown.built, 20, "rows built for one evaluation of the panel")
        XCTAssertEqual(shown.rows, zip(all, focusIDs).prefix(20).map { "\($0.id) \($1)" })
        XCTAssertEqual(shown.totalCount, 300)
    }

    func testPageFilterAndOrderShowTheRowsOfTheWholeList() {
        let torrentio = streams(60)
        let mediaFusion = streams(45, addon: "MediaFusion")
        let all = torrentio + mediaFusion
        let groups = [
            AddonStreamGroup(addonId: "torrentio", displayName: "Torrentio", streams: torrentio, isLoading: false),
            AddonStreamGroup(addonId: "mediafusion", displayName: "MediaFusion", streams: mediaFusion, isLoading: false)
        ]
        func list(addon: String?, sort: StreamSortOption) -> (streams: [NuvioStream], focusIDs: [String]) {
            let displayed = StreamPickerListBuilder.displayedStreams(
                streams: all, groups: groups, selectedAddonId: addon, sortOption: sort, includeDebrid: true
            )
            let source = StreamPickerListBuilder.sourceStreams(streams: all, groups: groups, selectedAddonId: addon)
            return (displayed, StreamPickerListBuilder.rowFocusIDs(for: displayed, inSourceOrder: source))
        }
        let everything = list(addon: nil, sort: .default)
        let filtered = list(addon: "mediafusion", sort: .default)
        let byName = list(addon: nil, sort: .name)
        XCTAssertEqual(filtered.streams.count, 45)
        XCTAssertNotEqual(byName.streams.map(\.id), everything.streams.map(\.id))

        for (label, list) in [("all", everything), ("filter", filtered), ("order", byName)] {
            // An excluded row is the last-played one, which Nuvio Recommended shows above the list.
            for excluded in [nil, list.focusIDs[0], list.focusIDs[30]] {
                // What the panel did: a row for every source, and the page cut out of them.
                let everyRow = zip(list.streams, list.focusIDs).filter { $0.1 != excluded }.map { "\($0.id) \($1)" }
                for limit in [20, 40, 200] {
                    let shown = page(list.streams, list.focusIDs, without: excluded, limit: limit)
                    let context = "\(label), page of \(limit), without \(excluded ?? "none")"
                    XCTAssertEqual(shown.rows, Array(everyRow.prefix(limit)), context)
                    XCTAssertEqual(shown.totalCount, everyRow.count, context)
                    XCTAssertEqual(shown.built, shown.rows.count, context)
                }
            }
        }
    }

    func testMovingToTheNextSourceDoesNotComputeTheEpisodeSignature() {
        var computed = 0
        let memo = EpisodeVideosSignatureMemo { videos in
            computed += 1
            return AddonRatingsService.episodeVideosSignature(videos)
        }
        let videos = (1...300).map { NuvioVideo(id: "tt1:1:\($0)", title: "Episode \($0)", season: 1, episode: $0) }
        let signature = memo.signature(for: videos)
        XCTAssertEqual(signature, AddonRatingsService.episodeVideosSignature(videos))

        // A move evaluates the picker, and its task identity, again for the same title.
        computed = 0
        XCTAssertEqual(memo.signature(for: videos), signature)
        XCTAssertEqual(computed, 0, "episode signatures computed for a move to the next source")

        // Another episode list is hashed, as before.
        let longer = videos + [NuvioVideo(id: "tt1:1:301", title: "Episode 301", season: 1, episode: 301)]
        XCTAssertEqual(memo.signature(for: longer), AddonRatingsService.episodeVideosSignature(longer))
        XCTAssertEqual(computed, 1)
        XCTAssertEqual(memo.signature(for: nil), "")
    }
}
