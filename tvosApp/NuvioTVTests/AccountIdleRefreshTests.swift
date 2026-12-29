import XCTest
@testable import NuvioTV

/// When a return to the foreground or a Home refresh pulls the account again.
@MainActor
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

    func testAPartlyFailedFirstPullIsTriedAgainAfterTheRefreshFloor() {
        // Home shows neither this error nor its Retry.
        XCTAssertTrue(shouldRefresh(completed: false, hasVisibleError: true, hasAccountProfiles: true, lastPullAge: 31))
        XCTAssertFalse(shouldRefresh(completed: false, hasVisibleError: true, hasAccountProfiles: true, lastPullAge: 29))
        XCTAssertFalse(
            shouldRefresh(completed: false, isPulling: true, hasVisibleError: true, hasAccountProfiles: true, lastPullAge: 31)
        )
    }

    func testACompletedAccountKeepsRefreshingOnTheSameFloor() {
        XCTAssertTrue(shouldRefresh(completed: true, lastPullAge: 31))
        XCTAssertTrue(shouldRefresh(completed: true, hasVisibleError: true, lastPullAge: 31))
        XCTAssertTrue(shouldRefresh(completed: true, lastPullAge: nil))
        XCTAssertFalse(shouldRefresh(completed: true, lastPullAge: 29))
        XCTAssertFalse(shouldRefresh(completed: true, isPulling: true, lastPullAge: 31))
    }

    func testAPullThatComesDueUnderThePlayerRunsOnceWhenItCloses() {
        let account = PulledAccount(completed: true, lastPulledAt: now)
        account.player.update(isOpen: true)
        for age: TimeInterval in [40, 80, 120] {
            account.becomeActive(at: now.addingTimeInterval(age))
        }
        XCTAssertEqual(account.pullCount, 0)

        account.player.update(isOpen: false)
        XCTAssertEqual(account.pullCount, 1)

        // The next film has nothing left to run.
        account.player.update(isOpen: true)
        account.player.update(isOpen: false)
        XCTAssertEqual(account.pullCount, 1)
    }

    func testAReturnUnderThePlayerThatIsNotDueHoldsNothing() {
        let account = PulledAccount(completed: true, lastPulledAt: now)
        account.player.update(isOpen: true)
        account.becomeActive(at: now.addingTimeInterval(20))
        account.now = now.addingTimeInterval(7_200)
        account.player.update(isOpen: false)
        XCTAssertEqual(account.pullCount, 0)
    }

    func testAHeldPullIsDroppedWhenAnotherOneRanMeanwhile() {
        let account = PulledAccount(completed: true, lastPulledAt: now)
        account.player.update(isOpen: true)
        account.becomeActive(at: now.addingTimeInterval(40))
        account.lastPulledAt = now.addingTimeInterval(110)
        account.now = now.addingTimeInterval(120)
        account.player.update(isOpen: false)
        XCTAssertEqual(account.pullCount, 0)
    }

    func testAReturnOutsideThePlayerPullsAtOnce() {
        let account = PulledAccount(completed: true, lastPulledAt: now)
        account.becomeActive(at: now.addingTimeInterval(31))
        XCTAssertEqual(account.pullCount, 1)
    }

    func testAFailedFirstPullIsTriedAgainUnderThePlayer() {
        let account = PulledAccount(completed: false, lastPulledAt: now)
        account.player.update(isOpen: true)
        account.becomeActive(at: now.addingTimeInterval(31))
        XCTAssertEqual(account.pullCount, 1)
    }

    private func shouldRefresh(
        completed: Bool,
        isPulling: Bool = false,
        hasVisibleError: Bool = false,
        hasAccountProfiles: Bool = false,
        lastPullAge: TimeInterval?
    ) -> Bool {
        NuvioSyncManager.shouldRefreshIdleAccount(
            completedInitialPull: completed,
            isPulling: isPulling,
            hasVisibleError: hasVisibleError,
            hasAccountProfiles: hasAccountProfiles,
            isPlayerOpen: false,
            lastPulledAt: lastPullAge.map { now.addingTimeInterval(-$0) },
            now: now
        )
    }
}

/// An account whose pulls are counted instead of run, with its own player and clock.
@MainActor
private final class PulledAccount {
    let player = FullScreenPlayback()
    var now: Date
    var lastPulledAt: Date
    private(set) var pullCount = 0
    private let completed: Bool
    private let refresh: IdleAccountRefresh

    init(completed: Bool, lastPulledAt: Date) {
        self.completed = completed
        self.lastPulledAt = lastPulledAt
        now = lastPulledAt
        refresh = IdleAccountRefresh(player: player)
    }

    func becomeActive(at date: Date) {
        now = date
        refresh.request(isDue: { [unowned self] isPlayerOpen in
            NuvioSyncManager.shouldRefreshIdleAccount(
                completedInitialPull: completed,
                isPulling: false,
                hasVisibleError: false,
                hasAccountProfiles: true,
                isPlayerOpen: isPlayerOpen,
                lastPulledAt: lastPulledAt,
                now: now
            )
        }, pull: { [unowned self] in
            pullCount += 1
            lastPulledAt = now
        })
    }
}
