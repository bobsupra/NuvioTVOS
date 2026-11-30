import XCTest
@testable import NuvioTV

/// Manage Badges: badges from several packs, their groups in the mix's order, groups and
/// badges turned off, a badge two packs both have shown once, and a limit per card.
final class StreamBadgeMixTests: XCTestCase {
    private let packA = "https://raw.githubusercontent.com/a/badges/main/a.json"
    private let packB = "https://raw.githubusercontent.com/b/badges/main/b.json"

    private func filter(_ id: String, group: String, name: String, pattern: String, image: String) -> StreamBadgeFilter {
        StreamBadgeFilter(id: id, groupId: group, name: name, pattern: pattern, imageURL: "https://example.com/\(image).png")
    }

    /// A: Resolution (1080), Source (WEB-DL), Audio (ATMOS). B: Language (ENG), Resolution (1080p), Audio (Atmos).
    private var rules: StreamBadgeRules {
        StreamBadgeRules(imports: [
            StreamBadgeImport(
                sourceUrl: packA,
                filters: [
                    filter("a-1080", group: "res", name: "1080", pattern: #"(?i)\b1080p?\b"#, image: "a-1080"),
                    filter("a-web", group: "src", name: "WEB-DL", pattern: #"(?i)\bweb-?dl\b"#, image: "a-web"),
                    filter("a-atmos", group: "audio", name: "ATMOS", pattern: #"(?i)\batmos\b"#, image: "a-atmos"),
                ],
                groups: [
                    StreamBadgeGroup(id: "res", name: "Resolution"),
                    StreamBadgeGroup(id: "src", name: "Source"),
                    StreamBadgeGroup(id: "audio", name: "Audio"),
                ],
                isActive: true
            ),
            StreamBadgeImport(
                sourceUrl: packB,
                filters: [
                    filter("b-eng", group: "lang", name: "ENG", pattern: #"(?i)\b(eng|english)\b"#, image: "b-eng"),
                    filter("b-1080", group: "res", name: "1080p", pattern: #"(?i)\b1080p\b"#, image: "b-1080"),
                    filter("b-atmos", group: "audio", name: "Atmos", pattern: #"(?i)\batmos\b"#, image: "b-atmos"),
                ],
                groups: [
                    StreamBadgeGroup(id: "lang", name: "Language"),
                    StreamBadgeGroup(id: "res", name: "Resolution"),
                    StreamBadgeGroup(id: "audio", name: "Audio"),
                ],
                isActive: false
            ),
        ])
    }

    private let stream = NuvioStream(
        url: "https://cdn.example/a.mkv",
        name: "1080p",
        description: "Show.S01E02.1080p.WEB-DL.DDP5.1.Atmos.English",
        addonName: "Torrentio",
        filename: "Show.S01E02.1080p.WEB-DL.DDP5.1.Atmos.English.mkv"
    )

    private func key(_ pack: String, _ group: String) -> String {
        StreamBadgeMix.groupKey(pack: pack, groupId: group)
    }

    private func matched(_ mix: StreamBadgeMix?) -> [String] {
        var rules = rules
        rules.mix = mix
        return StreamBadgeMatcher.matchedBadges(for: stream, rules: rules).map(\.id)
    }

    func testGroupsFollowTheMixThenEachPacksOwnOrder() {
        let mix = StreamBadgeMix(packs: [packA, packB], groupOrder: [key(packB, "lang")])
        let groups = StreamBadgeLayout.groups(rules: rules, mix: mix)
        XCTAssertEqual(groups.map(\.key), [
            key(packB, "lang"), key(packA, "res"), key(packA, "src"), key(packA, "audio"),
            key(packB, "res"), key(packB, "audio"),
        ])
        XCTAssertEqual(groups.first?.name, "Language")

        let onlyA = StreamBadgeLayout.groups(rules: rules, mix: StreamBadgeMix(packs: [packA]))
        XCTAssertEqual(onlyA.map(\.packURL), [packA, packA, packA], "a pack that is off has no groups")
    }

    func testBadgesFromSeveralPacksInTheGroupsOrder() {
        let mix = StreamBadgeMix(packs: [packA, packB], groupOrder: [key(packB, "lang")])
        XCTAssertEqual(matched(mix), ["b-eng", "a-1080", "a-web", "a-atmos"])
    }

    func testABadgeTwoPacksHaveIsShownOnceFromTheHigherGroup() {
        let mix = StreamBadgeMix(
            packs: [packA, packB],
            groupOrder: [key(packB, "audio"), key(packB, "res"), key(packA, "res"), key(packA, "audio")]
        )
        let ids = matched(mix)
        XCTAssertEqual(ids.filter { $0.hasSuffix("atmos") }, ["b-atmos"])
        XCTAssertEqual(ids.filter { $0.hasSuffix("1080") }, ["b-1080"])
        XCTAssertEqual(StreamBadgeLayout.sameBadgeName("1080p"), StreamBadgeLayout.sameBadgeName("1080"))
        XCTAssertEqual(StreamBadgeLayout.sameBadgeName("DTS-HD MA"), "dtshdma")
    }

    func testGroupsAndBadgesTurnedOffAreLeftOut() {
        let mix = StreamBadgeMix(
            packs: [packA, packB],
            hiddenGroups: [key(packB, "lang")],
            hiddenBadges: [StreamBadgeMix.hiddenBadgeKey(group: key(packA, "src"), badge: "id:a-web")]
        )
        XCTAssertEqual(matched(mix), ["a-1080", "a-atmos"])

        let groups = StreamBadgeLayout.groups(rules: rules, mix: mix)
        XCTAssertEqual(groups.first { $0.key == key(packB, "lang") }?.isOn, false)
        XCTAssertEqual(groups.first { $0.key == key(packA, "src") }?.onCount, 0)
    }

    func testBadgesKeepTheirOrderInTheGroup() {
        var rules = rules
        rules.imports[0].filters.append(
            filter("a-dd", group: "audio", name: "DD+", pattern: #"(?i)\bddp?5\.1\b"#, image: "a-dd")
        )
        rules.mix = StreamBadgeMix(packs: [packA], badgeOrder: [key(packA, "audio"): ["id:a-dd", "id:a-atmos"]])
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: stream, rules: rules).map(\.id), ["a-1080", "a-web", "a-dd", "a-atmos"])
    }

    func testAtMostPerCardTheLastGroupsGoFirst() {
        let mix = StreamBadgeMix(packs: [packA, packB], groupOrder: [key(packB, "lang")], perCard: 2)
        XCTAssertEqual(matched(mix), ["b-eng", "a-1080"])
    }

    func testWithoutAMixTheActivePackIsUsedAsBefore() {
        XCTAssertEqual(matched(nil), ["a-1080", "a-web", "a-atmos"])
        XCTAssertEqual(StreamBadgeSettingsStore.seededMix(for: rules).packs, [packA])
    }

    func testTheMixIsNotInTheSyncedRules() throws {
        var rules = rules
        rules.mix = StreamBadgeMix(packs: [packA, packB], perCard: 4)
        let json = try XCTUnwrap(String(data: try JSONEncoder().encode(rules), encoding: .utf8))
        XCTAssertFalse(json.contains("perCard"))
        XCTAssertFalse(json.contains("\"mix\""))
        let decoded = try JSONDecoder().decode(StreamBadgeRules.self, from: Data(json.utf8))
        XCTAssertNil(decoded.mix)
        XCTAssertEqual(decoded.imports.count, 2)
    }

    func testAMixReadsWhatItCanAndRemovesAPacksChoices() throws {
        let odd = try JSONDecoder().decode(StreamBadgeMix.self, from: Data(#"{"packs": ["x"], "perCard": -3, "hiddenGroups": 5}"#.utf8))
        XCTAssertEqual(odd.packs, ["x"])
        XCTAssertEqual(odd.perCard, 0)
        XCTAssertEqual(odd.hiddenGroups, [])

        let mix = StreamBadgeMix(
            packs: [packA, packB],
            groupOrder: [key(packA, "res"), key(packB, "lang")],
            hiddenGroups: [key(packA, "src")],
            badgeOrder: [key(packA, "audio"): ["id:a-atmos"]],
            hiddenBadges: [StreamBadgeMix.hiddenBadgeKey(group: key(packB, "res"), badge: "id:b-1080")]
        ).removingPack(packA.uppercased())
        XCTAssertEqual(mix.packs, [packB])
        XCTAssertEqual(mix.groupOrder, [key(packB, "lang")])
        XCTAssertEqual(mix.hiddenGroups, [])
        XCTAssertEqual(mix.badgeOrder, [:])
        XCTAssertEqual(mix.hiddenBadges.count, 1)
    }

    func testAStreamsBadgesAreKeptForTheSameRules() {
        var rules = rules
        rules.imports[0].filters = [
            filter("a-remux", group: "src", name: "REMUX", pattern: #"(?is)^.*(?:\bremux\b)"#, image: "a-remux")
        ]
        rules.mix = StreamBadgeMix(packs: [packA])
        let remux = NuvioStream(
            url: "https://cdn.example/b.mkv",
            name: "2160p",
            description: "Size 60 GB\nShow.S01E02.2160p.BluRay.REMUX.HEVC",
            addonName: "Torrentio"
        )
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: remux, rules: rules).map(\.id), ["a-remux"])
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: stream, rules: rules).map(\.id), [])
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: remux, rules: rules).map(\.id), ["a-remux"], "the same again, from the cache")

        rules.mix?.hiddenBadges = [StreamBadgeMix.hiddenBadgeKey(group: key(packA, "src"), badge: "id:a-remux")]
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: remux, rules: rules).map(\.id), [], "new rules, new matches")
    }

    func testAPackOnBesideAnotherComesWithItsGroupsOffAndOnlyPickedGroupsAreMatched() {
        let rules = rules
        let packB = rules.imports[1]
        var mix = StreamBadgeMix(packs: [packA]).turningOn(pack: packB)
        XCTAssertTrue(mix.isOn(pack: packB.sourceUrl))
        let groups = StreamBadgeLayout.groups(rules: rules, mix: mix)
        XCTAssertEqual(groups.filter { $0.packURL == packB.sourceUrl }.map(\.isOn), [false, false, false])
        XCTAssertEqual(groups.filter { $0.packURL == packA }.map(\.isOn), [true, true, true])

        // Only Language from B: B's Atmos and 1080p aren't matched at all.
        mix.hiddenGroups.removeAll { $0 == key(packB.sourceUrl, "lang") }
        var withMix = rules
        withMix.mix = mix
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: stream, rules: withMix).map(\.id), ["a-1080", "a-web", "a-atmos", "b-eng"])

        // Off and on again, its groups stay as they were.
        mix.packs.removeAll { $0 == packB.sourceUrl }
        let again = mix.turningOn(pack: packB)
        XCTAssertEqual(again.hiddenGroups, mix.hiddenGroups)

        // The first pack on comes with all its groups.
        let first = StreamBadgeMix().turningOn(pack: packB)
        XCTAssertEqual(first.hiddenGroups, [])
        XCTAssertEqual(first.seenPacks, [packB.sourceUrl])

        let allOff = first.settingAllGroups(of: packB, isOn: false)
        XCTAssertEqual(allOff.hiddenGroups.count, 3)
        XCTAssertEqual(allOff.settingAllGroups(of: packB, isOn: true).hiddenGroups, [])
    }

    func testFiltersWithTheSameIdStayApart() {
        var rules = rules
        rules.imports[0].filters.append(
            filter("a-web", group: "src", name: "WEBRIP", pattern: #"(?i)\bwebrip\b"#, image: "a-webrip")
        )
        let groups = StreamBadgeLayout.groups(rules: rules, mix: StreamBadgeMix(packs: [packA]))
        XCTAssertEqual(groups.first { $0.groupId == "src" }?.badges.map(\.key), ["id:a-web", "id:a-web#2"])
    }
}
