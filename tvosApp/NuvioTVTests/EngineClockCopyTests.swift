import Combine
import XCTest
@testable import NuvioTV

/// The engine publishes several clock values for one tick: the app copies them in one go.
final class EngineClockCopyTests: XCTestCase {
    /// Publishes as the engine's clock does: once per value, before the value is set.
    private final class Clock: ObservableObject {
        @Published var currentTime: Double = 0
        @Published var bufferedPosition: Double = 0
        @Published var sourceTime: Double = 0
        @Published var liveEdgeTime: Double = 0

        var values: [Double] { [currentTime, bufferedPosition, sourceTime, liveEdgeTime] }

        func tick(_ seconds: Double) {
            currentTime = seconds
            bufferedPosition = seconds + 30
            sourceTime = seconds
            liveEdgeTime = seconds + 60
        }
    }

    private let clock = Clock()
    private var copies: [[Double]] = []
    private var observation: AnyCancellable?

    @MainActor
    private func observeClock() {
        observation = AetherClockCopy.observe(clock.objectWillChange) { [unowned self] in
            copies.append(clock.values)
        }
    }

    /// Lets the copies already on the main queue run: the queue is first in, first out.
    @MainActor
    private func drainMainQueue() {
        let drained = expectation(description: "The main queue ran what it held")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
    }

    @MainActor
    func testTenTicksOfFourValuesAreCopiedTenTimes() {
        observeClock()
        for tick in 1...10 {
            clock.tick(Double(tick))
            drainMainQueue()
        }
        XCTAssertEqual(copies.count, 10, "One copy per tick, not one per published value")
    }

    @MainActor
    func testTheCopyOfATickHoldsItsLastValues() {
        observeClock()
        clock.tick(42)
        drainMainQueue()
        XCTAssertEqual(copies.last, [42, 72, 42, 102])
    }

    @MainActor
    func testThePositionCopiedAfterASeekIsTheLatestOne() {
        observeClock()
        clock.tick(10)
        clock.currentTime = 500
        drainMainQueue()
        XCTAssertEqual(copies.last?.first, 500, "A seek landing before the tick's copy ran")

        clock.currentTime = 20
        drainMainQueue()
        clock.tick(21)
        drainMainQueue()
        XCTAssertEqual(copies.last?.first, 21, "The tick that follows a seek")
    }
}
