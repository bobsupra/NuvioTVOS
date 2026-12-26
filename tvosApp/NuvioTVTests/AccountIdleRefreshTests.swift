import XCTest
@testable import NuvioTV

/// When a return to the foreground or a Home refresh pulls the account again.
final class AccountIdleRefreshTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testAFailedFirstPullIsTriedAgainAfterTheRefreshFloor() {
        XCTAssertTrue(shouldRefresh(completed: false, lastPullAge: 31))
        XCTAssertFalse(shouldRefresh(completed: false, lastPullAge: 29))
    }

    func testAFirstPullIsLeftAloneWhileItRunsOrShowsItsError() {
        XCTAssertFalse(shouldRefresh(completed: false, isPulling: true, lastPullAge: 31))
        // The profile picker shows this error with its own Retry.
        XCTAssertFalse(shouldRefresh(completed: false, hasVisibleError: true, lastPullAge: 31))
        // No attempt has ended yet: startup owns the first one.
        XCTAssertFalse(shouldRefresh(completed: false, lastPullAge: nil))
    }

    func testACompletedAccountKeepsRefreshingOnTheSameFloor() {
        XCTAssertTrue(shouldRefresh(completed: true, lastPullAge: 31))
        XCTAssertTrue(shouldRefresh(completed: true, hasVisibleError: true, lastPullAge: 31))
        XCTAssertTrue(shouldRefresh(completed: true, lastPullAge: nil))
        XCTAssertFalse(shouldRefresh(completed: true, lastPullAge: 29))
        XCTAssertFalse(shouldRefresh(completed: true, isPulling: true, lastPullAge: 31))
    }

    private func shouldRefresh(
        completed: Bool,
        isPulling: Bool = false,
        hasVisibleError: Bool = false,
        lastPullAge: TimeInterval?
    ) -> Bool {
        NuvioSyncManager.shouldRefreshIdleAccount(
            completedInitialPull: completed,
            isPulling: isPulling,
            hasVisibleError: hasVisibleError,
            lastPulledAt: lastPullAge.map { now.addingTimeInterval(-$0) },
            now: now
        )
    }
}
