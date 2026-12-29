import UIKit
import XCTest
@testable import NuvioTV

/// A push that starts when the app leaves the front needs time from the system: without a background
/// task the app may be suspended with the last position still unsent.
@MainActor
final class SyncPushBackgroundTaskTests: XCTestCase {
    func testBackgroundTaskCoversThePush() async {
        let manager = NuvioSyncManager()
        let system = BackgroundTaskRecorder()
        manager.backgroundTasks = system
        manager.pendingPushScopes = [.progress]
        // An upload already under way: the position leaves once it has ended.
        manager.isPushExecuting = true

        manager.flushPendingPushes()

        XCTAssertEqual(system.begun, 1, "The task begins before the push, not once it runs")
        XCTAssertEqual(manager.pendingPushScopes, [.progress])
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(system.ended, [], "The task is held while the push is under way")

        manager.isPushExecuting = false
        await waitUntil { !system.ended.isEmpty }

        XCTAssertEqual(system.ended, [system.identifier])
        XCTAssertTrue(manager.pendingPushScopes.isEmpty, "The task ends after the push has returned")
        XCTAssertFalse(manager.isPushExecuting)
    }

    func testTaskEndedByTheSystemIsNotEndedAgainByThePush() async {
        let manager = NuvioSyncManager()
        let system = BackgroundTaskRecorder()
        manager.backgroundTasks = system
        manager.pendingPushScopes = [.progress]
        manager.isPushExecuting = true
        manager.flushPendingPushes()

        system.expire()
        XCTAssertEqual(system.ended, [system.identifier], "The system closes an app that keeps an expired task")

        manager.isPushExecuting = false
        await waitUntil { manager.pendingPushScopes.isEmpty }
        // Leaves the flush the time to return after its last push.
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(system.ended, [system.identifier])
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private final class BackgroundTaskRecorder: BackgroundTaskHost {
    let identifier = UIBackgroundTaskIdentifier(rawValue: 85)
    private(set) var begun = 0
    private(set) var ended: [UIBackgroundTaskIdentifier] = []
    private var expirationHandler: (@MainActor @Sendable () -> Void)?

    func beginBackgroundTask(
        withName taskName: String?,
        expirationHandler handler: (@MainActor @Sendable () -> Void)?
    ) -> UIBackgroundTaskIdentifier {
        begun += 1
        expirationHandler = handler
        return identifier
    }

    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
        ended.append(identifier)
    }

    @MainActor
    func expire() {
        expirationHandler?()
    }
}
