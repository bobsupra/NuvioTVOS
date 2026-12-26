import UIKit
import XCTest
@testable import NuvioTV

@MainActor
final class AIOStreamsLaunchTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AIOStreamsLaunchTests"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testLaunchBuildsNoHostWhenStartWithNuvioIsOff() {
        XCTAssertEqual(hostsBuiltAtLaunch(), 0, "never set: off")

        defaults.set(false, forKey: AIOStreamsHost.autoStartKey)
        XCTAssertEqual(hostsBuiltAtLaunch(), 0, "turned off")
    }

    func testLaunchBuildsAndStartsTheHostWhenStartWithNuvioIsOn() {
        defaults.set(true, forKey: AIOStreamsHost.autoStartKey)
        XCTAssertEqual(hostsBuiltAtLaunch(), 1)
    }

    /// Settings builds the host long after Nuvio became active.
    func testAHostBuiltAfterLaunchKnowsTheLastRunAndThatNuvioIsOnScreen() throws {
        try XCTSkipUnless(UIApplication.shared.applicationState == .active, "The test app is not on screen")
        let caches = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let log = caches.appendingPathComponent("AIOStreams-logs/run.log")
        let earlier = try? Data(contentsOf: log)
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[nuvio] CRASH: signal 6\n".utf8).write(to: log)
        addTeardownBlock {
            if let earlier { try earlier.write(to: log) } else { try FileManager.default.removeItem(at: log) }
        }

        let host = AIOStreamsHost()

        XCTAssertEqual(host.previousRun?.lines.first, "[nuvio] CRASH: signal 6")
        XCTAssertTrue(AIOStreamsHost.isOnScreen, "the run record would say Nuvio was not on screen")
    }

    private func hostsBuiltAtLaunch() -> Int {
        var built = 0
        AIOStreamsHost.startWithNuvioIfWanted(defaults: defaults) { built += 1 }
        return built
    }
}
