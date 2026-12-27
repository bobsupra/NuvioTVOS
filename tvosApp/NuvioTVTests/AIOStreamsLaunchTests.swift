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

    /// "Test Node.js only" starts no AIOStreams: stream searches must not wait for its addon.
    func testTheNodeSelfTestIsNotAIOStreamsStarting() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["AIO_TESTS"] == "1", "AIOStreams runs in this test process")
        let standard = UserDefaults.standard
        let addon = standard.object(forKey: AIOStreamsHost.addonKey)
        // A simulator where AIOStreams was set up keeps its own configuration.
        let isSetUp = AIOStreamsHost().manifestURL != nil
        if !isSetUp {
            standard.set("http://127.0.0.1:\(AIOStreamsHost.aioPort)/stremio/12345678-1234-1234-1234-1234567890ab/p/manifest.json",
                         forKey: "aio.experiment.manifest")
        }
        let selfTest = AIOStreamsHost(phase: .starting, runKind: .nodeTest)
        let start = AIOStreamsHost(phase: .starting, runKind: .aio)
        defer {
            start.setAddonEnabled(false)
            standard.set(addon, forKey: AIOStreamsHost.addonKey)
            if !isSetUp {
                standard.removeObject(forKey: "aio.experiment.manifest")
                // Where a host moves the saved address.
                SecItemDelete([
                    kSecClass: kSecClassGenericPassword, kSecAttrService: "nuvio.aio.experiment", kSecAttrAccount: "manifest",
                ] as CFDictionary)
            }
        }
        let manifest = try XCTUnwrap(selfTest.manifestURL, "a configuration is saved")

        selfTest.setAddonEnabled(true)
        XCTAssertFalse(AIOStreamsHost.isServingAddon)
        XCTAssertNil(AIOStreamsHost.startingAddonURL(besides: []))

        start.setAddonEnabled(true)
        XCTAssertTrue(AIOStreamsHost.isServingAddon, "a real start still counts")
        XCTAssertEqual(AIOStreamsHost.startingAddonURL(besides: [])?.absoluteString, manifest)
    }

    private func hostsBuiltAtLaunch() -> Int {
        var built = 0
        AIOStreamsHost.startWithNuvioIfWanted(defaults: defaults) { built += 1 }
        return built
    }
}
