import XCTest
@testable import NuvioTV

/// What an account pull leaves to push once it ends. Every pull used to choose everything, so each
/// return to the app sent the settings, the library and the watched list again.
final class AccountPushScopeTests: XCTestCase {
    private let key = "user:1"
    private var unsent = NuvioSyncManager.UnsentPushes()

    /// The first pull chooses everything, and all of it is sent.
    override func setUp() {
        super.setUp()
        let scopes = unsent.scopesToPush(afterPullFor: key, isFirst: true)
        XCTAssertEqual(scopes, .all)
        unsent.add(scopes, for: key)
        unsent.markSent(scopes, for: key, queued: [])
    }

    func testAPullWithNothingWaitingChoosesNothing() {
        XCTAssertEqual(chosenAfterALaterPull(), [])
    }

    func testAChangeSinceTheLastPushIsChosenAlone() {
        unsent.add(.library, for: key)
        XCTAssertEqual(chosenAfterALaterPull(), [.library])
        XCTAssertEqual(unsent.scopesToPush(afterPullFor: "user:2", isFirst: false), [], "another profile")
    }

    func testWhatAPushDidNotSendIsChosenAgain() {
        // The library was sent, then the watched list failed.
        unsent.add([.library, .watched], for: key)
        unsent.markSent(.library, for: key, queued: [])
        XCTAssertEqual(chosenAfterALaterPull(), [.watched])
        XCTAssertEqual(chosenAfterALaterPull(), [.watched], "until it is sent")
    }

    func testAChangeMadeDuringItsUploadIsChosen() {
        unsent.add([.library, .progress], for: key)
        unsent.markSent([.library, .progress], for: key, queued: .library)
        XCTAssertEqual(chosenAfterALaterPull(), [.library])
    }

    private func chosenAfterALaterPull() -> NuvioSyncManager.SyncPushScope {
        unsent.scopesToPush(afterPullFor: key, isFirst: false)
    }
}
