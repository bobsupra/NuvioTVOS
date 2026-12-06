import XCTest
@testable import NuvioTV

/// CloudStream work nobody waits for stops: an engine call's answer ends at the first of its
/// response, its timeout and its task's cancellation, and a search is told by its words.
final class CS3StopTests: XCTestCase {
    func testTheFirstEndOfAnAnswerCounts() async throws {
        let answer = CS3PendingAnswer()
        let task = Task {
            try await withCheckedThrowingContinuation { continuation in
                XCTAssertTrue(answer.wait(continuation))
                answer.finish(.success("first"))
                answer.finish(.success("second"))
            }
        }
        let value = try await task.value
        XCTAssertEqual(value, "first")
    }

    func testAnAnswerCancelledBeforeItsWaitEndsTheWait() async {
        let answer = CS3PendingAnswer()
        answer.finish(.failure(CancellationError()))
        do {
            let _: String = try await withCheckedThrowingContinuation { continuation in
                XCTAssertFalse(answer.wait(continuation))
            }
            XCTFail("the wait should have ended cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testASearchIsToldByItsWords() {
        XCTAssertEqual(CS3Work.Purpose.words("  Naruto "), CS3Work.Purpose.words("naruto"))
        XCTAssertEqual(CS3Work.Purpose.words("Pokémon"), CS3Work.Purpose.words("pokemon"))
        XCTAssertNotEqual(CS3Work.Purpose.search("naruto"), CS3Work.Purpose.search("naruto shippuden"))
        XCTAssertEqual(CS3Work.Purpose.search("x").kind, .search)
        XCTAssertEqual(CS3Work.Purpose.streams.kind, .streams)
    }
}
