import Foundation
import Network
import OSLog

struct TorrentPieceSchedule: Equatable, Sendable {
    let priority: Int
    let deadlineMs: Int?
}

struct TorrentPiecePriorityUpdate: Equatable, Sendable {
    let piece: Int
    let priority: Int
}

struct TorrentPieceDeadlineUpdate: Equatable, Sendable {
    let piece: Int
    let deadlineMs: Int
}

struct TorrentPiecePriorityDiff: Equatable, Sendable {
    var clearedDeadlines: [Int] = []
    var clearedPriorities: [Int] = []
    var updatedPriorities: [TorrentPiecePriorityUpdate] = []
    var updatedDeadlines: [TorrentPieceDeadlineUpdate] = []
}

struct TorrentPiecePriorityPlanner: Sendable {
    struct ReaderState: Sendable {
        let id: UUID
        let order: UInt64
        var currentOffset: Int64
        let rangeEndOffset: Int64
        let isOpenEnded: Bool
        let isTailRead: Bool
    }

    static let urgentBytes: Int64 = 8 * 1024 * 1024
    static let readaheadBytes: Int64 = 96 * 1024 * 1024
    static let minCorePieces = 2
    static let minReadaheadPieces = 16
    static let tailBytes: Int64 = 16 * 1024 * 1024
    /// The end of the film the player reads before it shows anything: the index is there.
    static let indexBytes: Int64 = 1024 * 1024

    static let secondaryUrgentBytes: Int64 = 2 * 1024 * 1024
    static let secondaryReadaheadBytes: Int64 = 8 * 1024 * 1024

    static let topPriority = 7
    static let nextPriority = 6
    static let secondaryUrgentPriority = 6
    static let readaheadPriority = 5
    static let secondaryReadaheadPriority = 4
    /// What the rest of the film has from `prepareStreaming`. Not 0: the pieces left behind by a skip
    /// would never come, and once the engine has everything else it takes the torrent for finished
    /// and drops all seeds, so that going back waits for good.
    static let backgroundPriority = 1

    let fileOffset: Int64
    let fileLength: Int64
    let pieceLength: Int64
    let fileEnd: Int64
    let firstPiece: Int
    let lastPiece: Int
    let headEndPiece: Int
    let tailStartOffset: Int64
    let tailStartPiece: Int
    let indexStartPiece: Int

    var headAndTailPrimingActive: Bool = true
    private(set) var lastPlayheadOffset: Int64?
    private var nextOrder: UInt64 = 0
    private(set) var activeReaders: [UUID: ReaderState] = [:]
    private(set) var appliedSchedule: [Int: TorrentPieceSchedule] = [:]

    init(fileOffset: Int64, fileLength: Int64, pieceLength: Int64) {
        let safePieceLength = max(1, pieceLength)
        let safeLength = max(0, fileLength)
        let computedEnd = safeLength > 0 ? fileOffset + safeLength - 1 : fileOffset
        self.fileOffset = fileOffset
        self.fileLength = safeLength
        self.pieceLength = safePieceLength
        self.fileEnd = computedEnd
        self.firstPiece = Int(fileOffset / safePieceLength)
        self.lastPiece = Int(computedEnd / safePieceLength)
        let headBytes = min(2 * 1024 * 1024, safeLength)
        let headEndOffset = headBytes > 0 ? min(fileOffset + headBytes - 1, computedEnd) : fileOffset
        self.headEndPiece = Int(headEndOffset / safePieceLength)
        self.tailStartOffset = safeLength > 0 ? max(fileOffset, computedEnd + 1 - Self.tailBytes) : fileOffset
        self.tailStartPiece = Int(self.tailStartOffset / safePieceLength)
        self.indexStartPiece = Int(max(fileOffset, computedEnd + 1 - Self.indexBytes) / safePieceLength)
    }

    func isTailOffset(_ absoluteOffset: Int64) -> Bool {
        guard fileLength > Self.tailBytes else { return false }
        return absoluteOffset >= tailStartOffset && absoluteOffset <= fileEnd
    }

    var primaryReaderID: UUID? {
        if let openEnded = activeReaders.values
            .filter({ !$0.isTailRead && $0.isOpenEnded })
            .max(by: { $0.order < $1.order }) {
            return openEnded.id
        }
        return activeReaders.values
            .filter { !$0.isTailRead }
            .max(by: { $0.order < $1.order })?
            .id
    }

    @discardableResult
    mutating func registerReader(rangeStart: Int64, rangeEnd: Int64) -> UUID {
        guard fileLength > 0 else {
            let id = UUID()
            nextOrder &+= 1
            activeReaders[id] = ReaderState(
                id: id,
                order: nextOrder,
                currentOffset: fileOffset,
                rangeEndOffset: fileOffset,
                isOpenEnded: true,
                isTailRead: false
            )
            return id
        }
        let clampedStart = max(0, min(rangeStart, fileLength - 1))
        let clampedEnd = max(clampedStart, min(rangeEnd, fileLength - 1))
        let absoluteStart = fileOffset + clampedStart
        let absoluteEnd = fileOffset + clampedEnd
        let isOpenEnded = clampedEnd >= fileLength - 1
        let isTailRead = isTailOffset(absoluteStart)

        let id = UUID()
        nextOrder &+= 1
        activeReaders[id] = ReaderState(
            id: id,
            order: nextOrder,
            currentOffset: absoluteStart,
            rangeEndOffset: absoluteEnd,
            isOpenEnded: isOpenEnded,
            isTailRead: isTailRead
        )
        if primaryReaderID == id {
            lastPlayheadOffset = absoluteStart
        }
        return id
    }

    mutating func advanceReader(_ id: UUID, rangePosition: Int64) -> Bool {
        guard var reader = activeReaders[id] else { return false }
        let previousPiece = Int(min(reader.currentOffset, fileEnd) / pieceLength)
        let newOffset = fileOffset + max(0, rangePosition)
        reader.currentOffset = newOffset
        activeReaders[id] = reader
        if primaryReaderID == id {
            lastPlayheadOffset = min(newOffset, fileEnd)
        }
        let newPiece = Int(min(newOffset, fileEnd) / pieceLength)
        return newPiece != previousPiece || appliedSchedule[newPiece] == nil
    }

    mutating func unregisterReader(_ id: UUID) {
        activeReaders.removeValue(forKey: id)
    }

    @discardableResult
    mutating func setPlayhead(absoluteOffset: Int64) -> Bool {
        guard fileLength > 0 else { return false }
        if isTailOffset(absoluteOffset) { return false }
        lastPlayheadOffset = min(max(absoluteOffset, fileOffset), fileEnd)
        return true
    }

    /// The film's beginning and its index, without which there is no picture.
    func canStart(hasPiece: (Int) -> Bool) -> Bool {
        (firstPiece...max(firstPiece, headEndPiece)).allSatisfy(hasPiece)
            && (min(indexStartPiece, lastPiece)...lastPiece).allSatisfy(hasPiece)
    }

    /// The engine gives a piece with a deadline its highest priority, and takes from all of those at once.
    /// Of large pieces, 16 MB each, a few such are too many: the one the player waits for comes last.
    func desiredSchedule(hasPiece: (Int) -> Bool) -> [Int: TorrentPieceSchedule] {
        guard fileLength > 0 else { return [:] }
        var desired: [Int: TorrentPieceSchedule] = [:]

        func merge(piece: Int, priority: Int, deadlineMs: Int?) {
            guard piece >= firstPiece, piece <= lastPiece, !hasPiece(piece) else { return }
            if let existing = desired[piece] {
                let mergedPriority = max(existing.priority, priority)
                let mergedDeadline: Int?
                switch (existing.deadlineMs, deadlineMs) {
                case let (.some(a), .some(b)): mergedDeadline = min(a, b)
                case let (.some(a), .none): mergedDeadline = a
                case let (.none, .some(b)): mergedDeadline = b
                case (.none, .none): mergedDeadline = nil
                }
                desired[piece] = TorrentPieceSchedule(priority: mergedPriority, deadlineMs: mergedDeadline)
            } else {
                desired[piece] = TorrentPieceSchedule(priority: priority, deadlineMs: deadlineMs)
            }
        }

        let isStarting = headAndTailPrimingActive && !canStart(hasPiece: hasPiece)
        let primaryID = primaryReaderID
        let primaryAnchor = primaryID.flatMap { activeReaders[$0]?.currentOffset } ?? lastPlayheadOffset
        if let anchor = primaryAnchor {
            let clamped = min(max(anchor, fileOffset), fileEnd)
            let playPiece = Int(clamped / pieceLength)
            let urgentEnd = isStarting ? playPiece : Int(min(clamped + Self.urgentBytes, fileEnd) / pieceLength)
            let coreEnd = isStarting ? playPiece : min(lastPiece, max(urgentEnd, playPiece + Self.minCorePieces))
            var readaheadEnd = min(
                lastPiece,
                max(Int(min(clamped + Self.readaheadBytes, fileEnd) / pieceLength), playPiece + Self.minReadaheadPieces)
            )
            if lastPiece - playPiece <= Self.minReadaheadPieces {
                readaheadEnd = lastPiece
            }
            if readaheadEnd >= playPiece {
                for (step, p) in (playPiece...readaheadEnd).enumerated() {
                    let isUrgent = p <= urgentEnd
                    merge(
                        piece: p,
                        priority: isUrgent ? Self.topPriority : p <= coreEnd ? Self.nextPriority : Self.readaheadPriority,
                        deadlineMs: isUrgent ? step * 80 : nil
                    )
                }
            }
        }

        for reader in activeReaders.values where reader.id != primaryID {
            guard reader.currentOffset <= reader.rangeEndOffset else { continue }
            let clampedStart = min(max(reader.currentOffset, fileOffset), reader.rangeEndOffset)
            let startPiece = Int(clampedStart / pieceLength)
            let rangeEndPiece = min(lastPiece, Int(reader.rangeEndOffset / pieceLength))
            guard startPiece <= rangeEndPiece else { continue }
            let secCoreEnd = min(
                rangeEndPiece,
                Int(min(clampedStart + Self.secondaryUrgentBytes, reader.rangeEndOffset) / pieceLength)
            )
            let secReadaheadEnd = min(
                rangeEndPiece,
                Int(min(clampedStart + Self.secondaryReadaheadBytes, reader.rangeEndOffset) / pieceLength)
            )
            for p in startPiece...secReadaheadEnd {
                // The player reads the end of the film only when it can't go on without it.
                if reader.isTailRead, p == startPiece {
                    merge(piece: p, priority: Self.topPriority, deadlineMs: 0)
                    continue
                }
                let isCore = p <= secCoreEnd
                let deadline = isCore ? 600 + (p - startPiece) * 150 : nil
                merge(
                    piece: p,
                    priority: isCore ? Self.secondaryUrgentPriority : Self.secondaryReadaheadPriority,
                    deadlineMs: deadline
                )
            }
        }

        if headAndTailPrimingActive {
            if firstPiece <= headEndPiece {
                for p in firstPiece...headEndPiece {
                    merge(piece: p, priority: Self.topPriority, deadlineMs: 0)
                }
            }
            if tailStartPiece <= lastPiece {
                for p in tailStartPiece...lastPiece {
                    let isIndex = p >= indexStartPiece
                    merge(
                        piece: p,
                        priority: isIndex ? Self.topPriority : Self.readaheadPriority,
                        deadlineMs: isIndex ? 500 : nil
                    )
                }
            }
        }

        return desired
    }

    mutating func reconcile(hasPiece: (Int) -> Bool, force: Bool = false) -> TorrentPiecePriorityDiff {
        let desired = desiredSchedule(hasPiece: hasPiece)
        var diff = TorrentPiecePriorityDiff()

        for piece in appliedSchedule.keys.sorted() where desired[piece] == nil {
            if let old = appliedSchedule[piece], old.deadlineMs != nil {
                diff.clearedDeadlines.append(piece)
            }
            if !hasPiece(piece) {
                diff.clearedPriorities.append(piece)
            }
        }

        for piece in desired.keys.sorted() {
            guard let new = desired[piece] else { continue }
            let old = appliedSchedule[piece]
            if force || old != new {
                // Taking a deadline away also leaves the piece with the engine's lowest priority.
                let losesDeadline = new.deadlineMs == nil && old?.deadlineMs != nil
                if force || old?.priority != new.priority || losesDeadline {
                    diff.updatedPriorities.append(TorrentPiecePriorityUpdate(piece: piece, priority: new.priority))
                }
                if force || old?.deadlineMs != new.deadlineMs {
                    if let ms = new.deadlineMs {
                        diff.updatedDeadlines.append(TorrentPieceDeadlineUpdate(piece: piece, deadlineMs: ms))
                    } else if losesDeadline {
                        diff.clearedDeadlines.append(piece)
                    }
                }
            }
        }

        appliedSchedule = desired
        return diff
    }
}

private final class DisconnectLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var activeTask: Task<Void, Error>?

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func setActiveTask(_ task: Task<Void, Error>) {
        lock.lock()
        if closed {
            lock.unlock()
            task.cancel()
            return
        }
        activeTask = task
        lock.unlock()
    }

    func clearActiveTask() {
        lock.lock()
        activeTask = nil
        lock.unlock()
    }

    func markClosed() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        let task = activeTask
        activeTask = nil
        lock.unlock()
        task?.cancel()
    }
}

private actor BufferedConnectionReader {
    private let connection: NWConnection
    private var buffer = Data()
    private var inFlightReceive: Task<Result<Data, Error>, Never>?
    private var closed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func readRequestHead() async throws -> String {
        let terminator = Data("\r\n\r\n".utf8)
        while true {
            if let end = buffer.range(of: terminator) {
                let head = String(data: buffer[..<end.lowerBound], encoding: .utf8) ?? ""
                buffer.removeSubrange(..<end.upperBound)
                return head
            }
            if closed { throw NetworkIO.Failure.closed }
            guard buffer.count < 64 * 1024 else { throw NetworkIO.Failure.closed }
            let task = ensureReceiveTask()
            let result = await task.value
            switch result {
            case .success(let chunk):
                consumeReceive(task, chunk: chunk)
            case .failure(let error):
                markReceiveFailed(task)
                throw error
            }
        }
    }

    func armDisconnectWatch(latch: DisconnectLatch) {
        if closed {
            latch.markClosed()
            return
        }
        let task = ensureReceiveTask()
        Task {
            let result = await task.value
            switch result {
            case .success(let chunk):
                self.consumeReceive(task, chunk: chunk)
            case .failure:
                self.markReceiveFailed(task)
                latch.markClosed()
            }
        }
    }

    func cancel() {
        closed = true
        inFlightReceive?.cancel()
        inFlightReceive = nil
    }

    private func ensureReceiveTask() -> Task<Result<Data, Error>, Never> {
        if let existing = inFlightReceive { return existing }
        let conn = connection
        let task = Task<Result<Data, Error>, Never> {
            do {
                let data = try await NetworkIO.receive(conn, atMost: 8192)
                return .success(data)
            } catch {
                return .failure(error)
            }
        }
        inFlightReceive = task
        return task
    }

    private func consumeReceive(_ task: Task<Result<Data, Error>, Never>, chunk: Data) {
        guard inFlightReceive == task else { return }
        inFlightReceive = nil
        buffer.append(chunk)
    }

    private func markReceiveFailed(_ task: Task<Result<Data, Error>, Never>) {
        if inFlightReceive == task {
            inFlightReceive = nil
        }
        closed = true
    }
}

actor TorrentStreamServer {
    private let engine: TorrentEngine
    private let state: TorrentEngineState
    private let filePath: String
    private let fileOffset: Int64
    private let fileLength: Int64
    private let pieceLength: Int64
    private let waiters: PieceWaiterRegistry

    private let preferredPort: UInt16
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "nuvio.torrent.stream.http")
    private var task: Task<Void, Never>?
    private var reprimeTask: Task<Void, Never>?

    private var planner: TorrentPiecePriorityPlanner
    private static let streamChunkBytes = 256 * 1024

    private(set) var port: UInt16 = 0
    nonisolated let token = UUID().uuidString
    nonisolated var path: String { "/torrent/\(token)" }
    /// A second reader reads here, for the phone's picture of what plays: the pieces around the playhead come first as before.
    nonisolated var asidePath: String { path + "/aside" }
    var url: URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    nonisolated static func isStreamURL(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1"].contains(host) else { return false }
        return url.path.hasPrefix("/torrent/")
    }

    nonisolated static func asideURL(for url: URL) -> URL? {
        isStreamURL(url) && url.pathComponents.count == 3 ? url.appendingPathComponent("aside") : nil
    }

    init(
        engine: TorrentEngine,
        state: TorrentEngineState,
        filePath: String,
        fileOffset: Int64,
        fileLength: Int64,
        waiters: PieceWaiterRegistry,
        pieceLength: Int,
        port: UInt16 = 8888
    ) {
        self.engine = engine
        self.state = state
        self.filePath = filePath
        self.fileOffset = fileOffset
        self.fileLength = fileLength
        self.pieceLength = Int64(pieceLength)
        self.waiters = waiters
        self.preferredPort = port
        self.planner = TorrentPiecePriorityPlanner(
            fileOffset: fileOffset,
            fileLength: fileLength,
            pieceLength: Int64(pieceLength)
        )
    }

    func start() async throws -> URL {
        if let listener, listener.state == .ready { return url }
        var bound: (NWListener, AsyncStream<NWConnection>)?
        for candidate in [preferredPort, 0] {
            let listener = try Self.makeListener(port: candidate)
            let incoming = AsyncStream<NWConnection> { continuation in
                listener.newConnectionHandler = { continuation.yield($0) }
                continuation.onTermination = { _ in listener.cancel() }
            }
            if await Self.bind(listener, on: queue) {
                bound = (listener, incoming)
                break
            }
            listener.cancel()
            torrentLog.notice("stream: port \(candidate) unavailable, trying ephemeral port")
        }
        guard let (listener, incoming) = bound, let actual = listener.port?.rawValue else {
            throw TorrentEngineError.failedToStart
        }
        self.listener = listener
        self.port = actual
        torrentLog.notice("stream: listening on 127.0.0.1:\(actual)")

        task = Task { await self.acceptLoop(incoming) }
        reprimeTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await self.reprimeUntilHeadLands() { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        return url
    }

    private nonisolated static func makeListener(port: UInt16) throws -> NWListener {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = false
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        return try NWListener(using: params)
    }

    private nonisolated static func bind(_ listener: NWListener, on queue: DispatchQueue) async -> Bool {
        let gate = OnceGate<Bool>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.arm(continuation)
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: gate.resume(true)
                    case .failed, .cancelled: gate.resume(false)
                    default: break
                    }
                }
                listener.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 3) { gate.resume(false) }
            }
        } onCancel: {
            gate.resume(false)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        reprimeTask?.cancel()
        reprimeTask = nil
        listener?.cancel()
        listener = nil
    }

    private func reconcilePriorities(force: Bool) {
        let diff = planner.reconcile(hasPiece: { [state] in state.has($0) }, force: force)
        applyDiff(diff)
        // Each once, in case the engine has one it didn't tell of.
        state.check(diff.updatedPriorities.sorted { $0.priority > $1.priority }.map(\.piece))
    }

    private func applyDiff(_ diff: TorrentPiecePriorityDiff) {
        for p in diff.clearedDeadlines {
            engine.clearPieceDeadline(p)
        }
        for p in diff.clearedPriorities {
            engine.setPiecePriority(p, priority: TorrentPiecePriorityPlanner.backgroundPriority)
        }
        for update in diff.updatedPriorities {
            engine.setPiecePriority(update.piece, priority: update.priority)
        }
        for update in diff.updatedDeadlines {
            engine.setPieceDeadline(update.piece, milliseconds: update.deadlineMs)
        }
    }

    private func registerReader(rangeStart: Int64, rangeEnd: Int64) -> UUID {
        let readerID = planner.registerReader(rangeStart: rangeStart, rangeEnd: rangeEnd)
        reconcilePriorities(force: false)
        return readerID
    }

    private func unregisterReader(_ readerID: UUID) {
        planner.unregisterReader(readerID)
        reconcilePriorities(force: false)
    }

    @discardableResult
    func updatePlayhead(absoluteOffset: Int64) -> Bool {
        guard planner.setPlayhead(absoluteOffset: absoluteOffset) else { return false }
        reconcilePriorities(force: false)
        return true
    }

    private func reprimeUntilHeadLands() -> Bool {
        let headDone = (planner.firstPiece...max(planner.firstPiece, planner.headEndPiece))
            .allSatisfy { state.has($0) }
        let tailDone = (min(planner.tailStartPiece, planner.lastPiece)...planner.lastPiece)
            .allSatisfy { state.has($0) }
        if headDone && tailDone {
            planner.headAndTailPrimingActive = false
            reconcilePriorities(force: false)
            torrentLog.notice("[Watchdog:Prebuffer:Ready] Head and tail pieces verified on disk.")
            return true
        }
        let stats = state.lastSwarm.stats
        torrentLog.notice("[Watchdog:Prebuffer] Head done: \(headDone), Tail done: \(tailDone) | Swarm: \(stats.connectedSeeds) seeds, \(stats.connectedPeers) peers, \(String(format: "%.1f", stats.downloadRate / 1024)) KB/s")
        planner.headAndTailPrimingActive = true
        reconcilePriorities(force: true)
        return false
    }

    func primeHeadAndTail() {
        planner.headAndTailPrimingActive = true
        reconcilePriorities(force: true)
    }

    private func acceptLoop(_ incoming: AsyncStream<NWConnection>) async {
        await withDiscardingTaskGroup { group in
            for await connection in incoming {
                group.addTask { await self.serve(connection) }
            }
        }
    }

    private func serve(_ connection: NWConnection) async {
        let latch = DisconnectLatch()
        let reader = BufferedConnectionReader(connection: connection)
        defer {
            connection.stateUpdateHandler = nil
            Task { await reader.cancel() }
            connection.cancel()
        }
        do {
            try await NetworkIO.start(connection, on: queue)
            connection.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled:
                    latch.markClosed()
                default:
                    break
                }
            }
            while !Task.isCancelled && !latch.isClosed {
                let head = try await reader.readRequestHead()
                guard try await respond(to: head, on: connection, reader: reader, latch: latch) else { return }
            }
        } catch {
        }
    }

    private func respond(
        to request: String,
        on connection: NWConnection,
        reader: BufferedConnectionReader,
        latch: DisconnectLatch
    ) async throws -> Bool {
        let lines = request.components(separatedBy: "\r\n")
        guard let first = lines.first else { return false }
        let requestParts = first.components(separatedBy: " ")
        let method = requestParts.first ?? "GET"
        var requestedPath = requestParts.count > 1
            ? String(requestParts[1].prefix { $0 != "?" && $0 != "#" }) : ""
        if requestedPath.hasPrefix("http"), let range = requestedPath.range(of: "://") {
            let afterScheme = requestedPath[range.upperBound...]
            requestedPath = afterScheme.firstIndex(of: "/").map { String(afterScheme[$0...]) } ?? "/"
        }
        guard requestedPath == path || requestedPath == asidePath else {
            try await sendHead(connection, "404 Not Found", ["Content-Length": "0", "Connection": "close"])
            return false
        }

        var rangeStart: Int64 = 0
        var rangeEnd: Int64 = fileLength - 1
        var isRange = false
        for line in lines where line.lowercased().hasPrefix("range:") {
            isRange = true
            let spec = line.dropFirst("range:".count)
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "bytes=", with: "")
            let parts = spec.components(separatedBy: "-")
            if parts.count == 2 {
                if let start = Int64(parts[0]) { rangeStart = start }
                if let end = Int64(parts[1]), !parts[1].isEmpty { rangeEnd = min(end, fileLength - 1) }
                if parts[0].isEmpty, let suffix = Int64(parts[1]) {
                    rangeStart = max(0, fileLength - suffix)
                    rangeEnd = fileLength - 1
                }
            }
        }
        guard rangeStart <= rangeEnd, rangeStart < fileLength else {
            try await sendHead(connection, "416 Range Not Satisfiable",
                               ["Content-Range": "bytes */\(fileLength)", "Connection": "close"])
            return false
        }

        let length = rangeEnd - rangeStart + 1
        var headers: [String: String] = [
            "Content-Type": Self.mimeType(for: filePath),
            "Accept-Ranges": "bytes",
            "Content-Length": "\(length)",
            "Connection": "keep-alive",
        ]
        var status = "200 OK"
        if isRange {
            status = "206 Partial Content"
            headers["Content-Range"] = "bytes \(rangeStart)-\(rangeEnd)/\(fileLength)"
        }
        torrentLog.notice("[Watchdog:HTTP:Request] \(method) \(requestedPath) range=\(isRange ? "\(rangeStart)-\(rangeEnd)" : "full")")
        try await sendHead(connection, status, headers)
        guard method != "HEAD" else { return true }

        let bodyTask = Task<Void, Error> {
            try await self.streamBody(connection, from: rangeStart, to: rangeEnd, isAside: requestedPath == self.asidePath)
        }
        latch.setActiveTask(bodyTask)
        await reader.armDisconnectWatch(latch: latch)
        defer { latch.clearActiveTask() }
        try await withTaskCancellationHandler {
            try await bodyTask.value
        } onCancel: {
            bodyTask.cancel()
        }
        return true
    }

    private func streamBody(_ connection: NWConnection, from start: Int64, to end: Int64, isAside: Bool) async throws {
        let readerID = isAside ? nil : registerReader(rangeStart: start, rangeEnd: end)
        defer { if let readerID { unregisterReader(readerID) } }

        var position = start
        let requestStart = Date()
        torrentLog.notice("[Watchdog:HTTP:StreamStart] Player reading range \(start)-\(end) (\((end - start + 1) / 1024) KB)")
        while position <= end {
            try Task.checkCancellation()
            let absolute = fileOffset + position
            let pieceIndex = Int(absolute / pieceLength)

            let waitStart = Date()
            let hadPiece = state.has(pieceIndex)
            if !hadPiece {
                state.check([pieceIndex])
                // Nobody else may ask for it.
                if isAside { engine.setPieceDeadline(pieceIndex, milliseconds: 3000) }
                torrentLog.notice("[Watchdog:Stream:PieceWait] Waiting for piece #\(pieceIndex) (offset \(absolute))...")
            }

            let stallWatchdog = Task { [state] in
                var waitSec = 0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if Task.isCancelled { break }
                    waitSec += 2
                    state.check([pieceIndex])
                    let stats = state.lastSwarm.stats
                    torrentLog.warning("[Watchdog:Stream:Stall] Still waiting for piece #\(pieceIndex) (\(waitSec)s). Swarm: \(stats.connectedSeeds) seeds, \(stats.connectedPeers) peers, \(String(format: "%.1f", stats.downloadRate / 1024)) KB/s")
                }
            }

            await waiters.wait(pieceIndex) { [state] piece in state.has(piece) }
            stallWatchdog.cancel()
            try Task.checkCancellation()
            guard state.has(pieceIndex) else { throw CancellationError() }

            let waitDuration = Date().timeIntervalSince(waitStart)
            if !hadPiece || waitDuration >= 1.0 {
                torrentLog.notice("[Watchdog:Stream:PieceReady] Piece #\(pieceIndex) delivered after \(String(format: "%.2f", waitDuration))s.")
            }

            let pieceStart = Int64(pieceIndex) * pieceLength
            let pieceEnd = pieceStart + pieceLength
            let offsetInPiece = Int(absolute - pieceStart)
            let chunkLength = Int(min(pieceEnd - absolute, end - position + 1))
            let pieceSlice = try await readChunk(piece: pieceIndex, offsetInPiece: offsetInPiece,
                                                 length: chunkLength, absoluteOffset: absolute)

            var sent = 0
            while sent < pieceSlice.count {
                try Task.checkCancellation()
                let sliceEnd = min(sent + Self.streamChunkBytes, pieceSlice.count)
                let slice = pieceSlice.subdata(in: sent..<sliceEnd)
                try await NetworkIO.send(connection, slice)
                sent = sliceEnd
                position += Int64(slice.count)
            }
            if let readerID, planner.advanceReader(readerID, rangePosition: position) {
                reconcilePriorities(force: false)
            }
        }
        let totalTime = Date().timeIntervalSince(requestStart)
        torrentLog.notice("[Watchdog:HTTP:StreamEnd] Finished range in \(String(format: "%.2f", totalTime))s.")
    }

    private func readChunk(piece: Int, offsetInPiece: Int, length: Int, absoluteOffset: Int64) async throws -> Data {
        for attempt in 0..<4 {
            try Task.checkCancellation()
            if let data = await readPiece(piece), data.count >= offsetInPiece + length {
                return data.subdata(in: offsetInPiece..<(offsetInPiece + length))
            }
            try? await Task.sleep(nanoseconds: UInt64(120_000_000 * (attempt + 1)))
        }
        let path = filePath
        let fileRelativeOffset = absoluteOffset - fileOffset
        for _ in 0..<40 {
            try Task.checkCancellation()
            let data = await Task.detached(priority: .userInitiated) {
                Self.readFromDisk(path: path, offset: fileRelativeOffset, length: length)
            }.value
            if !data.isEmpty { return data }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        throw NetworkIO.Failure.closed
    }

    private func readPiece(_ index: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            engine.readPiece(index) { continuation.resume(returning: $0) }
        }
    }

    private nonisolated static func readFromDisk(path: String, offset: Int64, length: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return Data() }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil else { return Data() }
        return handle.readData(ofLength: length)
    }

    private func sendHead(_ connection: NWConnection, _ status: String, _ headers: [String: String]) async throws {
        var text = "HTTP/1.1 \(status)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) { text += "\(key): \(value)\r\n" }
        text += "\r\n"
        try await NetworkIO.send(connection, Data(text.utf8))
    }

    nonisolated static func mimeType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "avi": return "video/x-msvideo"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "iso", "img": return "application/x-iso9660-image"
        default: return "application/octet-stream"
        }
    }
}
