import XCTest
@testable import NuvioTV

/// Saving a title's last-played quality removed its legacy key from the profile's settings
/// without testing that it was there, and removing an absent key still tells every observer
/// (`UserDefaults.didChangeNotification`, `@AppStorage`) that settings changed.
final class LastStreamQualityStoreTests: XCTestCase {
    private var profileID = ""
    private var store: UserDefaults!
    private var notices = 0
    private var observer: NSObjectProtocol?

    override func setUp() {
        super.setUp()
        profileID = "last-quality-\(UUID().uuidString)"
        store = ProfileSettings.store(for: profileID)
        notices = 0
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: store,
            queue: nil
        ) { [weak self] _ in
            self?.notices += 1
        }
    }

    override func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        LargePayloadStore.remove(key: "lastStreamQuality.\(profileID)", directory: "lastStreamQuality")
        LargePayloadStore.remove(key: "bingeGroups.\(profileID)", directory: "bingeGroups")
        store.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        super.tearDown()
    }

    func testSavingAQualityWithNoLegacyValueTellsNobody() {
        LastStreamQualityStore.save(metaId: "tt0000001", tags: StreamQualityTags(resolution: 1080), profileId: profileID)

        XCTAssertEqual(notices, 0, "no legacy value to remove: the profile's settings did not change")
        XCTAssertEqual(LastStreamQualityStore.load(metaId: "tt0000001", profileId: profileID)?.resolution, 1080)
    }

    func testSavingAQualityRemovesItsLegacyValue() throws {
        // The store's file exists, so the first read's migration does not take the legacy value.
        LastStreamQualityStore.save(metaId: "tt0000001", tags: StreamQualityTags(resolution: 1080), profileId: profileID)
        let legacyKey = "nuvio.tv.lastStreamQuality.tt0000002"
        store.set(try JSONEncoder().encode(StreamQualityTags(resolution: 720)), forKey: legacyKey)

        LastStreamQualityStore.save(metaId: "tt0000002", tags: StreamQualityTags(resolution: 2160), profileId: profileID)

        XCTAssertNil(store.object(forKey: legacyKey))
        XCTAssertEqual(LastStreamQualityStore.load(metaId: "tt0000002", profileId: profileID)?.resolution, 2160)
    }

    // MARK: - The source group of a started source

    func testStartingAnHDSourceWritesItsGroupOnceAndTellsNobody() {
        XCTAssertEqual(groupFileWrites(starting: source("1080p")), 1, "writes of the group store's file")
        XCTAssertEqual(notices, 0, "no legacy value to remove: the profile's settings did not change")
        XCTAssertEqual(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID)?.resolution, 1080)
        XCTAssertEqual(BingeGroupStore.load(seriesId: seriesID, profileId: profileID)?.bingeGroup, "Torrentio|1080p|NTb")
    }

    func testStartingASourceUnder720pStillSavesItsGroupOnce() {
        XCTAssertEqual(groupFileWrites(starting: source("480p")), 1, "writes of the group store's file")
        XCTAssertEqual(notices, 0, "no legacy value to remove: the profile's settings did not change")
        XCTAssertEqual(BingeGroupStore.load(seriesId: seriesID, profileId: profileID)?.resolution, 480)
        XCTAssertNil(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID))
    }

    func testStartingASourceWithNoResolutionSavesNothing() {
        XCTAssertEqual(groupFileWrites(starting: source("WEB")), 0)
        XCTAssertNil(groupFile())
        XCTAssertNil(LargePayloadStore.read(key: "lastStreamQuality.\(profileID)", directory: "lastStreamQuality"))
    }

    func testSavingAGroupRemovesItsLegacyValue() throws {
        // The store's file exists, so the first read's migration does not take the legacy value.
        BingeGroupStore.save(seriesId: "tt0000001", stream: source("1080p"), profileId: profileID)
        let legacyKey = "nuvio.tv.bingeGroup.\(seriesID)"
        store.set(try JSONEncoder().encode(BingeGroupRecord(bingeGroup: "old")), forKey: legacyKey)

        BingeGroupStore.save(seriesId: seriesID, stream: source("1080p"), profileId: profileID)

        XCTAssertNil(store.object(forKey: legacyKey))
        XCTAssertEqual(BingeGroupStore.load(seriesId: seriesID, profileId: profileID)?.bingeGroup, "Torrentio|1080p|NTb")
    }

    // MARK: - Reads of the store while a title's sources arrive

    func testFiveAnswersReadTheStoreFileOnce() throws {
        // As an earlier launch left it: nothing of this profile is in memory.
        let saved = try JSONEncoder().encode([seriesID: StreamQualityTags(resolution: 1080)])
        LargePayloadStore.write(saved, key: "lastStreamQuality.\(profileID)", directory: "lastStreamQuality")

        let reads = storageReads {
            for _ in 0..<5 {
                XCTAssertEqual(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID)?.resolution, 1080)
            }
        }

        XCTAssertEqual(reads, 1, "reads of the store's file")
    }

    func testFiveAnswersWalkTheSettingsOnceWhenNoFileIsStored() {
        // With no file, a read from storage walks the profile's whole settings for legacy values.
        let reads = storageReads {
            for _ in 0..<5 {
                XCTAssertNil(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID))
            }
        }

        XCTAssertEqual(reads, 1, "walks of the profile's settings")
    }

    func testASavedQualityIsReadAtOnceAndReachesTheFile() throws {
        XCTAssertNil(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID))

        LastStreamQualityStore.save(metaId: seriesID, tags: StreamQualityTags(resolution: 2160), profileId: profileID)

        XCTAssertEqual(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID)?.resolution, 2160)
        let file = try XCTUnwrap(LargePayloadStore.read(key: "lastStreamQuality.\(profileID)", directory: "lastStreamQuality"))
        XCTAssertEqual(try JSONDecoder().decode([String: StreamQualityTags].self, from: file)[seriesID]?.resolution, 2160)
    }

    func testWhatWasReadForOneProfileIsNotServedToAnother() {
        let otherProfileID = "last-quality-other-\(UUID().uuidString)"
        defer { LargePayloadStore.remove(key: "lastStreamQuality.\(otherProfileID)", directory: "lastStreamQuality") }
        LastStreamQualityStore.save(metaId: seriesID, tags: StreamQualityTags(resolution: 1080), profileId: profileID)
        XCTAssertEqual(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID)?.resolution, 1080)

        XCTAssertNil(LastStreamQualityStore.load(metaId: seriesID, profileId: otherProfileID))
        LastStreamQualityStore.save(metaId: seriesID, tags: StreamQualityTags(resolution: 2160), profileId: otherProfileID)

        XCTAssertEqual(LastStreamQualityStore.load(metaId: seriesID, profileId: profileID)?.resolution, 1080)
        XCTAssertEqual(LastStreamQualityStore.load(metaId: seriesID, profileId: otherProfileID)?.resolution, 2160)
    }

    /// Counts the reads of this profile's records from storage.
    private func storageReads(during body: () throws -> Void) rethrows -> Int {
        var reads = 0
        let key = "lastStreamQuality.\(profileID)"
        LastStreamQualityStore.onStorageReadForTesting = { if $0 == key { reads += 1 } }
        defer { LastStreamQualityStore.onStorageReadForTesting = nil }
        try body()
        return reads
    }

    private let seriesID = "tt0000003"

    private func source(_ quality: String) -> NuvioStream {
        NuvioStream(
            url: "https://example.com/\(quality)",
            name: "\(quality) NTb",
            description: "Torrentio",
            addonName: "Torrentio",
            filename: "Series.S01E01.\(quality)-NTb.mkv",
            bingeGroup: "Torrentio|\(quality)|NTb"
        )
    }

    private func groupFile() -> Data? {
        LargePayloadStore.read(key: "bingeGroups.\(profileID)", directory: "bingeGroups")
    }

    /// Does what each place that starts a source does, the quality save then the group save,
    /// and counts how many of the two changed the group store's file. Every write of that
    /// file changes it: a saved record carries the time of its save.
    private func groupFileWrites(starting stream: NuvioStream) -> Int {
        var writes = 0
        var file = groupFile()
        LastStreamQualityStore.save(metaId: seriesID, stream: stream, profileId: profileID)
        if groupFile() != file { writes += 1 }
        file = groupFile()
        BingeGroupStore.save(seriesId: seriesID, stream: stream, profileId: profileID)
        if groupFile() != file { writes += 1 }
        return writes
    }
}
