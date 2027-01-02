import Foundation
import OSLog

actor TorrentSession {
    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "avi", "webm", "mov", "ts", "wmv", "flv", "iso", "img"
    ]

    static let defaultTrackers = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://open.demonii.com:1337/announce",
        "udp://exodus.desync.com:6969/announce",
        "udp://explodie.org:6969/announce",
        "udp://tracker.qu.ax:6969/announce",
        "udp://tracker.theoks.net:6969/announce",
    ]

    private let engine: TorrentEngine
    private let saveDirectory: URL
    private let preferredFileIndex: Int?
    private let preferredFilename: String?
    private let waiters = PieceWaiterRegistry()
    private let state: TorrentEngineState

    private var streamFile: TKFile?
    private var filePaths: [String] = []
    private var server: TorrentStreamServer?
    private var teardown: Task<Void, Never>?

    private init(
        saveDirectory: URL,
        maxPeers: Int,
        extraTrackers: [String],
        preferredFileIndex: Int?,
        preferredFilename: String?
    ) {
        self.saveDirectory = saveDirectory
        self.preferredFileIndex = preferredFileIndex
        self.preferredFilename = preferredFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trackers = Array(Set(TorrentSourceParser.normalizedTrackers(extraTrackers) + Self.defaultTrackers))
        let engine = TorrentEngine(
            saveDirectory: saveDirectory.path,
            maxPeers: maxPeers,
            extraTrackers: trackers
        )
        self.engine = engine
        state = TorrentEngineState(
            hasPiece: { engine.hasPiece($0) },
            swarm: { Self.swarm(of: engine) },
            finished: { [waiters] in waiters.fulfill($0) }
        )
    }

    static func buildMagnetURI(infoHash: String, trackers: [String]?) -> String {
        var magnet = "magnet:?xt=urn:btih:\(infoHash.lowercased())"
        let allTrackers = TorrentSourceParser.normalizedTrackers((trackers ?? []) + defaultTrackers)
        for tracker in allTrackers {
            if let encoded = tracker.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
                magnet += "&tr=\(encoded)"
            }
        }
        return magnet
    }

    static func start(
        infoHash: String,
        fileIdx: Int? = nil,
        trackers: [String]? = nil,
        timeout: TimeInterval = 40,
        maxPeers: Int = TorrentSettings.defaultMaxPeers,
        filename: String? = nil,
        in directory: URL? = nil,
        onStatusUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> (session: TorrentSession, streamURL: URL) {
        let dir = directory ?? TorrentSettings.torrentCacheDirectory
        let session = TorrentSession(
            saveDirectory: dir,
            maxPeers: maxPeers,
            extraTrackers: trackers ?? [],
            preferredFileIndex: fileIdx,
            preferredFilename: filename
        )
        let magnetURI = buildMagnetURI(infoHash: infoHash, trackers: trackers)
        do {
            try await session.begin(
                magnetURI: magnetURI,
                timeout: timeout,
                infoHash: infoHash,
                trackerCount: (trackers?.count ?? 0) + defaultTrackers.count,
                onStatusUpdate: onStatusUpdate
            )
            try Task.checkCancellation()
            let streamURL = try await session.startStreaming(onStatusUpdate: onStatusUpdate)
            try Task.checkCancellation()
            return (session, streamURL)
        } catch {
            await session.stop()
            throw error
        }
    }

    private func begin(
        magnetURI: String,
        timeout: TimeInterval,
        infoHash: String,
        trackerCount: Int,
        onStatusUpdate: (@Sendable (String) -> Void)?
    ) async throws {
        let startedAt = Date()
        var lastWatchdogLog = Date()
        torrentLog.notice("[Watchdog:Start] Launching magnet hash=\(infoHash) trackers=\(trackerCount)")
        onStatusUpdate?("Connecting to trackers & DHT...")

        engine.onPieceFinished = { [state] index in
            state.pieceFinished(index)
        }
        engine.startMagnet(magnetURI, resumeData: nil)
        guard engine.isActive else {
            torrentLog.error("[Watchdog:Start:Failed] Torrent engine rejected magnet URI")
            throw TorrentEngineError.failedToStart
        }

        let deadline = Date().addingTimeInterval(timeout)
        var lastDiscoveryRetry = Date()

        while !engine.hasMetadata {
            try await Task.sleep(nanoseconds: 200_000_000)
            let now = Date()
            let elapsed = now.timeIntervalSince(startedAt)

            if now.timeIntervalSince(lastWatchdogLog) >= 2.0 {
                lastWatchdogLog = now
                let swarm = await state.currentSwarm()
                let diag = swarm.diagnostics, stats = swarm.stats
                let status = "Resolving metadata (\(String(format: "%.1f", elapsed))s · DHT: \(diag.dhtNodes) nodes · Peers: \(stats.connectedPeers))"
                onStatusUpdate?(status)
                torrentLog.notice("[Watchdog:Metadata] elapsed=\(String(format: "%.1f", elapsed))s dhtNodes=\(diag.dhtNodes) candidates=\(diag.connectCandidates) listPeers=\(diag.listPeers) outgoing=\(diag.outgoingAttempts) failures=\(diag.connectFailures) peers=\(stats.connectedPeers) seeds=\(stats.connectedSeeds) lastPeerSource=\(diag.lastPeerSource)")
                if elapsed >= 10.0 && Int(elapsed) % 6 == 0 {
                    torrentLog.warning("[Watchdog:Metadata:Slow] Swarm discovery slow (elapsed: \(String(format: "%.1f", elapsed))s). Candidates: \(diag.connectCandidates), Failures: \(diag.connectFailures). Verify tracker connectivity or DNS.")
                }
            }

            if Date().timeIntervalSince(lastDiscoveryRetry) >= 12 {
                torrentLog.notice("[Watchdog:Metadata] Retrying metadata discovery...")
                engine.retryMetadataDiscovery()
                lastDiscoveryRetry = Date()
            }
            if Date() > deadline {
                let diag = await state.currentSwarm().diagnostics
                torrentLog.error("[Watchdog:Metadata:Timeout] Timed out after \(timeout)s. DHT: \(diag.dhtNodes), Outgoing: \(diag.outgoingAttempts), Failures: \(diag.connectFailures), Reasons: \(diag.disconnectSummary)")
                throw TorrentEngineError.metadataTimeout
            }
        }
        let metadataElapsed = Date().timeIntervalSince(startedAt)
        torrentLog.notice("[Watchdog:Metadata:Ready] Acquired in \(String(format: "%.2f", metadataElapsed))s")
        onStatusUpdate?("Metadata acquired, selecting file...")
        try selectStreamFile()
    }

    /// The file a stream means: by its name, else its place, else the largest video.
    static func film(among files: [TKFile], filename: String?, index: Int?) -> TKFile? {
        if let filename, !filename.isEmpty {
            let basename = (filename as NSString).lastPathComponent
            if let exact = files.first(where: {
                URL(fileURLWithPath: $0.path).lastPathComponent
                    .caseInsensitiveCompare(basename) == .orderedSame
            }) {
                return exact
            }
            if let contains = files.first(where: {
                $0.path.range(of: filename, options: .caseInsensitive) != nil
            }) {
                return contains
            }
        }

        if let index, index >= 0 {
            if let indexed = files.first(where: { $0.index == index }) {
                return indexed
            }
            if files.indices.contains(index) {
                return files[index]
            }
        }

        let videoFiles = files.filter { Self.videoExtensions.contains(URL(fileURLWithPath: $0.path).pathExtension.lowercased()) }
        return videoFiles.max(by: { $0.length < $1.length })
            ?? files.max(by: { $0.length < $1.length })
    }

    private func selectStreamFile() throws {
        let files = engine.files()
        guard let chosen = Self.film(among: files, filename: preferredFilename, index: preferredFileIndex) else {
            throw TorrentEngineError.noPlayableFile
        }
        streamFile = chosen
        filePaths = files.map(\.path)
        let sizeMB = chosen.length / (1024 * 1024)
        torrentLog.notice("[Watchdog:FileSelected] '\(chosen.path)' (index: \(chosen.index), size: \(sizeMB) MB)")
    }

    private func startStreaming(
        port: UInt16 = 8888,
        onStatusUpdate: (@Sendable (String) -> Void)? = nil
    ) async throws -> URL {
        guard let file = streamFile else { throw TorrentEngineError.noPlayableFile }
        // With nothing in between: until the first pieces are named, the engine begins any others and finishes those first.
        engine.prepareStreaming(forFile: file.index)
        let server = TorrentStreamServer(
            engine: engine,
            state: state,
            filePath: file.path,
            fileOffset: file.offset,
            fileLength: file.length,
            waiters: waiters,
            pieceLength: engine.pieceLength,
            port: port
        )
        self.server = server
        onStatusUpdate?("Priming playback buffer (head & tail)...")
        torrentLog.notice("[Watchdog:Prebuffer] Priming head and tail pieces...")
        await server.primeHeadAndTail()
        await server.updatePlayhead(absoluteOffset: file.offset)
        let protectedNames = TorrentSettings.topLevelCacheItemNames(
            for: filePaths,
            in: saveDirectory
        )
        TorrentSettings.pruneCacheIfNeeded(
            in: saveDirectory,
            protectedItemNames: protectedNames
        )
        let streamURL = try await server.start()
        onStatusUpdate?("Local stream server ready")
        torrentLog.notice("[Watchdog:StreamReady] Stream server ready at \(streamURL.absoluteString)")
        return streamURL
    }

    func currentSwarm() async -> TorrentEngineState.Swarm { await state.currentSwarm() }

    private static func swarm(of engine: TorrentEngine) -> TorrentEngineState.Swarm {
        TorrentEngineState.Swarm(stats: stats(of: engine), diagnostics: diagnostics(of: engine))
    }

    private static func stats(of engine: TorrentEngine) -> SwarmStats {
        let snapshot = engine.stats()
        var stats = SwarmStats()
        stats.downloadRate = snapshot.downloadRate
        stats.connectedPeers = snapshot.numPeers
        stats.connectedSeeds = snapshot.numSeeds
        stats.progress = snapshot.progress
        stats.downloadedBytes = snapshot.downloadedBytes
        stats.isComplete = snapshot.progress >= 1.0
        return stats
    }

    private static func diagnostics(of engine: TorrentEngine) -> TorrentSwarmDiagnostics {
        let diag = engine.diagnostics()
        var reasons: [String] = []
        let dict = diag.disconnectReasons
        for (key, count) in dict.sorted(by: { $0.value.intValue > $1.value.intValue }).prefix(3) {
            reasons.append("\(key): \(count)")
        }
        return TorrentSwarmDiagnostics(
            dhtNodes: diag.dhtNodes,
            connectCandidates: diag.connectCandidates,
            listPeers: diag.listPeers,
            outgoingAttempts: diag.outgoingAttempts,
            connectFailures: diag.connectFailures,
            lastPeerSource: (diag.lastPeerSource as String?) ?? "",
            disconnectSummary: reasons.joined(separator: ", ")
        )
    }

    func stop() async {
        if let server {
            await server.stop()
        }
        server = nil
        waiters.fulfillAll()
        let engine = self.engine
        teardown = Task { [state] in
            await state.close { engine.stop() }
        }
        await teardown?.value
    }
}
