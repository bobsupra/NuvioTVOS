import Combine
import XCTest
@testable import NuvioTV

/// `StoredFlag` publishes when its own setting changes, and not for writes to other keys
/// (which made `@AppStorage` redraw the app's root).
@MainActor
final class StoredFlagTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "StoredFlagTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testReadsTheStoredValueOrTheDefault() {
        XCTAssertFalse(StoredFlag("flag", defaults: defaults).value)
        XCTAssertTrue(StoredFlag("flag", default: true, defaults: defaults).value)
        defaults.set(true, forKey: "flag")
        XCTAssertTrue(StoredFlag("flag", defaults: defaults).value)
    }

    func testPublishesOnlyWhenItsOwnSettingChanges() {
        let flag = StoredFlag("flag", defaults: defaults)
        var published = 0
        let subscription = flag.objectWillChange.sink { published += 1 }
        defer { subscription.cancel() }

        defaults.set("x", forKey: "other")
        flag.refresh()
        XCTAssertEqual(published, 0, "another key's write doesn't redraw")

        defaults.set(true, forKey: "flag")
        flag.refresh()
        XCTAssertEqual(published, 1)
        XCTAssertTrue(flag.value)

        flag.refresh()
        XCTAssertEqual(published, 1, "same value, no redraw")
    }

    func testBackgroundUserDefaultsWriteDoesNotWaitForMainThread() {
        let flag = StoredFlag("flag", defaults: defaults)
        _ = flag

        let written = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let testDefaults = defaults!
        DispatchQueue.global().async {
            testDefaults.set(true, forKey: "flag")
            written.signal()
        }

        // The main thread stays blocked here, simulating waiting on a store lock held by the writer.
        XCTAssertEqual(
            written.wait(timeout: .now() + 2),
            .success,
            "StoredFlag's UserDefaults observer must not block background writers on the main thread"
        )
    }

    func testPublishesAsynchronouslyOnDidChangeNotification() async throws {
        let flag = StoredFlag("flag", defaults: defaults)
        XCTAssertFalse(flag.value)

        defaults.set(true, forKey: "flag")

        for _ in 0..<50 where !flag.value {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(flag.value)
    }
}
