import Foundation

/// What the engine knows, told without waiting for it.
///
/// The engine answers a question in between its other work, and does that on one thread: it takes in
/// what comes from the swarm, writes every 16 KB to disk and checks the finished pieces. An answer
/// that is there at once in an idle engine takes 10 ms on a fast Mac during a fast download, and far
/// longer on an old Apple TV. The stream server asked hundreds of them, one after another, and let
/// the player wait meanwhile. Now only `queue` waits. The others get what is known.
final class TorrentEngineState: @unchecked Sendable {
    struct Swarm: Sendable {
        var stats = SwarmStats()
        var diagnostics = TorrentSwarmDiagnostics()
    }

    private let queue = DispatchQueue(label: "nuvio.torrent.engine", qos: .userInitiated)
    private let hasPiece: (Int) -> Bool
    private let readSwarm: () -> Swarm
    private let finished: (Int) -> Void

    private let lock = NSLock()
    private var have: Set<Int> = []
    private var pending: [Int] = []
    private var isAsking = false
    private var isClosed = false
    private var swarm = Swarm()

    /// `finished` is called once for each piece, from any thread.
    init(hasPiece: @escaping (Int) -> Bool, swarm: @escaping () -> Swarm, finished: @escaping (Int) -> Void) {
        self.hasPiece = hasPiece
        readSwarm = swarm
        self.finished = finished
    }

    /// Whether the piece is known to be here.
    func has(_ piece: Int) -> Bool { lock.withLock { have.contains(piece) } }

    /// The engine says so by itself, also of what it finds on disk at the start.
    func pieceFinished(_ piece: Int) {
        guard lock.withLock({ have.insert(piece).inserted }) else { return }
        finished(piece)
    }

    /// Asks the engine about pieces it may not have told of. The first ones are asked about first,
    /// before what was asked for earlier.
    func check(_ pieces: some Sequence<Int>) {
        let starts = lock.withLock {
            let new = pieces.filter { !have.contains($0) }
            guard !new.isEmpty, !isClosed else { return false }
            let known = Set(new)
            pending = new + pending.filter { !known.contains($0) }
            defer { isAsking = true }
            return !isAsking
        }
        if starts { queue.async { self.ask() } }
    }

    /// One at a time, so that the swarm and the end get their turn.
    private func ask() {
        let next = lock.withLock { () -> Int? in
            while let piece = pending.first {
                pending.removeFirst()
                if !have.contains(piece) { return piece }
            }
            isAsking = false
            return nil
        }
        guard let next else { return }
        if hasPiece(next) { pieceFinished(next) }
        queue.async { self.ask() }
    }

    /// As it was when last read.
    var lastSwarm: Swarm { lock.withLock { swarm } }

    func currentSwarm() async -> Swarm {
        await withCheckedContinuation { continuation in
            queue.async {
                guard !self.lock.withLock({ self.isClosed }) else { return continuation.resume(returning: self.lastSwarm) }
                let now = self.readSwarm()
                self.lock.withLock { self.swarm = now }
                continuation.resume(returning: now)
            }
        }
    }

    /// Asks no more, and then does `work`.
    func close(_ work: @escaping () -> Void) async {
        lock.withLock {
            isClosed = true
            pending = []
        }
        await withCheckedContinuation { continuation in
            queue.async {
                work()
                continuation.resume()
            }
        }
    }
}
