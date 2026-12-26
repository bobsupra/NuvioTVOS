import XCTest
@testable import NuvioTV

/// Past its limit the last-played quality store kept the first elements of a dictionary, an
/// arbitrary set, so the title just saved could be the one left out.
final class LastStreamQualityStoreLimitTests: XCTestCase {
    private let limit = LastStreamQualityStore.maxEntries
    /// A save past the limit left out one title in 201 at random: 50 saves would lose one of
    /// their own about once in five runs, 1,000 saves lose one in more than 99 runs in 100.
    private let trials = 1_000
    private var profileID = ""
    private var store: UserDefaults!

    override func setUp() {
        super.setUp()
        profileID = "quality-limit-\(UUID().uuidString)"
        store = ProfileSettings.store(for: profileID)
        for title in 0..<limit { save(title) }
    }

    override func tearDown() {
        LargePayloadStore.remove(key: "lastStreamQuality.\(profileID)", directory: "lastStreamQuality")
        store.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        super.tearDown()
    }

    func testNothingIsDroppedUpToTheLimit() {
        XCTAssertEqual((0..<limit).filter { load($0) == nil }, [])
    }

    func testFullStoreKeepsTheTitleJustSaved() {
        for title in limit..<(limit + trials) {
            save(title)
            guard load(title) != nil else {
                return XCTFail("title \(title - limit + 1) saved past the limit was dropped by its own save")
            }
        }
        XCTAssertEqual(storedTitles(), limit)
    }

    func testFullStoreKeepsTheLegacyValueJustMoved() throws {
        let legacy = try JSONEncoder().encode(StreamQualityTags(resolution: 2160))
        for title in limit..<(limit + trials) {
            // The first read moves a legacy value into the store's file and removes it from settings.
            store.set(legacy, forKey: "nuvio.tv.lastStreamQuality.\(titleID(title))")
            XCTAssertNotNil(load(title))
            guard load(title) != nil else {
                return XCTFail("legacy value \(title - limit + 1) moved past the limit was dropped by its own move")
            }
        }
        XCTAssertEqual(storedTitles(), limit)
    }

    private func titleID(_ title: Int) -> String { String(format: "tt-quality-limit-%05d", title) }

    private func save(_ title: Int) {
        LastStreamQualityStore.save(metaId: titleID(title), tags: StreamQualityTags(resolution: 1080), profileId: profileID)
    }

    private func load(_ title: Int) -> StreamQualityTags? {
        LastStreamQualityStore.load(metaId: titleID(title), profileId: profileID)
    }

    private func storedTitles() -> Int? {
        LargePayloadStore.read(key: "lastStreamQuality.\(profileID)", directory: "lastStreamQuality")
            .flatMap { try? JSONDecoder().decode([String: StreamQualityTags].self, from: $0) }?
            .count
    }
}
