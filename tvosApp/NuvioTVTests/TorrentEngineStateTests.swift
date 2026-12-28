import Network
import XCTest
@testable import NuvioTV

final class TorrentEngineStateTests: XCTestCase {
    /// An engine that is busy with its own work: each answer takes 100 ms.
    private final class BusyEngine: TorrentEngine, @unchecked Sendable {
        static let answer: TimeInterval = 0.1
        private let lock = NSLock()
        private var asked: [Int] = []
        private var pieces: Set<Int> = []
        var questions: [Int] { lock.withLock { asked } }

        func finish(_ piece: Int) { lock.withLock { _ = pieces.insert(piece) } }

        override func hasPiece(_ pieceIndex: Int) -> Bool {
            Thread.sleep(forTimeInterval: Self.answer)
            return lock.withLock {
                asked.append(pieceIndex)
                return pieces.contains(pieceIndex)
            }
        }

        override func setPiecePriority(_ pieceIndex: Int, priority: Int) {}
        override func setPieceDeadline(_ pieceIndex: Int, milliseconds ms: Int) {}
        override func clearPieceDeadline(_ pieceIndex: Int) {}
    }

    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func engine() -> BusyEngine { BusyEngine(saveDirectory: folder.path, maxPeers: 1, extraTrackers: []) }

    private func state(of engine: BusyEngine, finished: @escaping (Int) -> Void = { _ in }) -> TorrentEngineState {
        TorrentEngineState(hasPiece: { engine.hasPiece($0) }, swarm: { .init() }, finished: finished)
    }

    func testWhatIsKnownIsToldAtOnce() {
        let engine = engine(), state = state(of: engine)
        state.pieceFinished(3)
        let start = Date()
        state.check(0..<50)
        XCTAssertTrue(state.has(3))
        XCTAssertFalse((0..<50).allSatisfy { state.has($0) })
        XCTAssertLessThan(Date().timeIntervalSince(start), BusyEngine.answer / 2)
    }

    func testTheLastQuestionIsAskedFirstAndEachPieceIsToldOnce() async {
        let engine = engine(), told = expectation(description: "told")
        told.expectedFulfillmentCount = 2
        told.assertForOverFulfill = true
        let state = state(of: engine) { _ in told.fulfill() }
        engine.finish(9)
        engine.finish(2)
        state.check(0..<4)
        state.check([9, 2])
        state.pieceFinished(2)
        await fulfillment(of: [told], timeout: 5)
        XCTAssertTrue(state.has(9))
        await state.close {}
        XCTAssertEqual(engine.questions.filter { $0 == 9 }.count, 1)
        XCTAssertLessThan(engine.questions.firstIndex(of: 9) ?? .max, 2, "\(engine.questions)")
    }

    func testNothingIsAskedAfterTheEnd() async {
        let engine = engine(), state = state(of: engine)
        state.check(0..<100)
        await state.close {}
        let count = engine.questions.count
        state.check(100..<110)
        _ = await state.currentSwarm()
        XCTAssertEqual(engine.questions.count, count)
        XCTAssertLessThan(count, 4)
    }

    /// The player's requests waited for minutes while the server asked a busy engine about its
    /// whole window, over and over.
    func testAPlayerIsAnsweredWhileTheEngineIsBusy() async throws {
        let engine = engine(), waiters = PieceWaiterRegistry()
        let state = state(of: engine) { waiters.fulfill($0) }
        let length = 1 << 20, film = folder.appendingPathComponent("film.mp4")
        let bytes = Data((0..<4 * length).map { UInt8(truncatingIfNeeded: $0 / 7) })
        try bytes.write(to: film)
        let size = Int64(400 * length)
        let server = TorrentStreamServer(engine: engine, state: state, filePath: film.path, fileOffset: 0,
                                         fileLength: size, waiters: waiters, pieceLength: length, port: 0)
        await server.primeHeadAndTail()
        let url = try await server.start()

        let start = Date(), queue = DispatchQueue(label: "player")
        let player = NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(try XCTUnwrap(url.port)))!, using: .tcp)
        defer { player.cancel() }
        try await NetworkIO.start(player, on: queue)
        try await NetworkIO.send(player, Data("GET \(url.path) HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=0-\(length - 1)\r\n\r\n".utf8))
        var got = Data()
        let end = Data("\r\n\r\n".utf8)
        while got.range(of: end) == nil { got.append(try await NetworkIO.receive(player, atMost: 65536)) }
        XCTAssertTrue(String(decoding: got.prefix(20), as: UTF8.self).contains("206"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "the player waited for its headers")

        got.removeSubrange(..<got.range(of: end)!.upperBound)
        state.pieceFinished(0)
        while got.count < length { got.append(try await NetworkIO.receive(player, atMost: 1 << 20)) }
        XCTAssertEqual(got, bytes.prefix(length))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        await server.stop()
        await state.close {}
    }
}
