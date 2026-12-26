import Foundation

/// Downloads what tvOS can't fetch by itself: a release on Usenet, and a torrent without debrid.
///
/// Nuvio does it here, so it goes on only while Nuvio is open, and for the moments tvOS wakes it
/// while the Apple TV sleeps (`SleepDownloads`). It stops with Nuvio and goes on from the same place
/// the next time.
enum InAppDownload {
    /// What is downloaded one after another: a Usenet account allows only so many connections,
    /// and a torrent takes a lot of memory. Playing one of the kind goes first.
    enum Kind { case usenet, torrent }

    struct File {
        let name: String
        let size: Int64
    }

    enum Problem: LocalizedError, Equatable {
        case damaged, noPeers, notWritten

        var errorDescription: String? {
            switch self {
            case .damaged: return UsenetError.releaseIncomplete.errorDescription
            case .noPeers: return L10n.string("downloads_error_no_peers", fallback: "Nobody is sharing this torrent now. Pick another source.")
            case .notWritten: return L10n.string("downloads_error_not_written", fallback: "The file could not be saved on the Apple TV.")
            }
        }
    }

    typealias Progress = @Sendable (_ received: Int64, _ total: Int64) -> Void

    // MARK: Usenet

    /// How long to wait for a server that takes no more connections: the list of sources, a film
    /// that just ended or another device can have them all. Also when the network is gone.
    private static let pauses: [Duration] = [.seconds(5), .seconds(15), .seconds(30), .seconds(60), .seconds(60), .seconds(60)]

    /// Writes the release's film to `part`, from the first byte that isn't there yet.
    static func usenet(
        _ spec: UsenetStreamSpec, into part: URL, expecting known: Int64, pace: DownloadPace, progress: @escaping Progress
    ) async throws -> File {
        var known = known, here = DownloadFiles.size(part), tries = 0
        while true {
            do {
                return try await release(spec, into: part, expecting: &known, pace: pace, progress: progress)
            } catch let refused as UsenetError {
                guard case .serverRejected = refused else { throw refused }
                if DownloadFiles.size(part) > here { (here, tries) = (DownloadFiles.size(part), 0) }
                guard tries < pauses.count else { throw refused }
                downloadLog.notice("Usenet: \(refused.localizedDescription, privacy: .public), trying again")
                try await Task.sleep(for: pauses[tries])
                tries += 1
            }
        }
    }

    private static func release(
        _ spec: UsenetStreamSpec, into part: URL, expecting known: inout Int64, pace: DownloadPace, progress: @escaping Progress
    ) async throws -> File {
        let servers = UsenetSettings.servers(for: spec).map { server in
            var server = server
            server.maxConnections = connections(of: server.maxConnections)
            return server
        }
        guard !servers.isEmpty else { throw UsenetError.noServers }
        let pool = UsenetConnectionPool(
            servers: servers, speedLimitMbps: UsenetSettings.speedLimitMbps(), pipelineDepth: UsenetSettings.pipelineDepth()
        )
        let source: UsenetStreamSource
        do { source = try await UsenetEngineManager.release(spec, pool: pool) } catch {
            await pool.shutdown()
            throw error
        }
        let damage = Flag()
        // Beside a film that is playing, half the memory is enough: a download only needs its line full.
        let session = UsenetStreamSession(source: source, pool: pool, profile: .balanced) { damage.raise() }
        do {
            try await session.prepare()
            let before = known
            known = source.totalSize
            try await write(source.totalSize, into: part, expecting: before, pace: pace, progress: progress) { offset in
                if damage.isRaised { throw Problem.damaged }
                return try await session.read(offset: offset, maxLength: 1 << 20)
            }
        } catch {
            await session.stop()
            throw error
        }
        let stats = await session.stats()
        if stats.missingArticles + stats.damagedArticles > 0 {
            downloadLog.notice("Usenet: \(stats.missingArticles) articles missing, \(stats.damagedArticles) damaged")
        }
        await session.stop()
        return File(name: source.name, size: source.totalSize)
    }

    /// A list of sources asks the same account whether its releases are whole, and connects ahead.
    static func connections(of allowed: Int) -> Int { max(1, allowed / 2, allowed - 8) }

    /// `known`: how large the file was the last time. A part of another file is of no use.
    static func write(
        _ total: Int64, into part: URL, expecting known: Int64, pace: DownloadPace, progress: Progress, read: (Int64) async throws -> Data
    ) async throws {
        var offset = known == total ? DownloadFiles.size(part) : 0
        if offset > total { offset = 0 }
        if offset == 0 { FileManager.default.createFile(atPath: part.path, contents: nil) }
        guard let file = try? FileHandle(forWritingTo: part) else { throw Problem.notWritten }
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(offset))
        try file.seekToEnd()
        progress(offset, total)
        while offset < total {
            try Task.checkCancellation()
            let data = try await read(offset)
            guard !data.isEmpty else { throw Problem.damaged }
            do { try file.write(contentsOf: data) } catch { throw Problem.notWritten }
            offset += Int64(data.count)
            progress(offset, total)
            try await pace.wait(for: data.count)
        }
    }

    // MARK: Torrents

    /// Downloads the torrent's film into `folder` and moves it to `target` once it is whole.
    static func torrent(
        _ torrent: DownloadItem.Torrent, in folder: URL, resume: URL, to target: URL, pace: DownloadPace, progress: @escaping Progress
    ) async throws -> File {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let trackers = TorrentSourceParser.normalizedTrackers(torrent.trackers ?? [])
        let engine = TorrentEngine(
            saveDirectory: folder.path, maxPeers: TorrentSettings.defaultMaxPeers, extraTrackers: Array(Set(trackers + TorrentSession.defaultTrackers))
        )
        engine.downloadLimit = Int(await pace.bytesPerSecond)
        engine.startMagnet(
            TorrentSession.buildMagnetURI(infoHash: torrent.infoHash, trackers: torrent.trackers), resumeData: try? Data(contentsOf: resume)
        )
        let result: Result<URL, Error>
        do { result = .success(try await film(of: torrent, from: engine, pace: pace, progress: progress)) } catch { result = .failure(error) }
        // Without it all that is here would be looked through again.
        if engine.hasMetadata, let data = await engine.saveResumeData() { try? data.write(to: resume) }
        await Task.detached { engine.stop() }.value
        let film = try result.get()
        guard DownloadFiles.size(film) > 0 else {
            // All of it is looked through the next time.
            try? FileManager.default.removeItem(at: resume)
            throw Problem.notWritten
        }
        try? FileManager.default.removeItem(at: target)
        do { try FileManager.default.moveItem(at: film, to: target) } catch { throw Problem.notWritten }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: resume)
        return File(name: film.lastPathComponent, size: DownloadFiles.size(target))
    }

    /// The film once it is whole.
    private static func film(
        of torrent: DownloadItem.Torrent, from engine: TorrentEngine, pace: DownloadPace, progress: Progress
    ) async throws -> URL {
        guard engine.isActive else { throw TorrentEngineError.failedToStart }
        try await waitForFiles(of: engine)
        guard let film = TorrentSession.film(among: engine.files(), filename: torrent.filename, index: torrent.fileIdx) else {
            throw TorrentEngineError.noPlayableFile
        }
        engine.selectFile(film.index)
        var received: Int64 = -1, moved = Date()
        while true {
            try await Task.sleep(for: .seconds(1))
            engine.downloadLimit = Int(await pace.bytesPerSecond)
            let now = engine.diagnostics()
            // The pieces at both ends hold a bit of the files next to it.
            if now.totalWantedDone > received {
                received = now.totalWantedDone
                moved = Date()
            }
            progress(min(film.length, received), film.length)
            if now.totalWanted >= film.length, received >= now.totalWanted { return URL(fileURLWithPath: film.path) }
            guard -moved.timeIntervalSinceNow < 600 else { throw Problem.noPeers }
        }
    }

    private static func waitForFiles(of engine: TorrentEngine) async throws {
        let begin = Date()
        var asked = begin
        while !engine.hasMetadata {
            try await Task.sleep(for: .milliseconds(300))
            guard -begin.timeIntervalSinceNow < 120 else { throw Problem.noPeers }
            if -asked.timeIntervalSinceNow > 12 {
                engine.retryMetadataDiscovery()
                asked = Date()
            }
        }
    }
}

/// How fast a download that Nuvio does itself may go. 0: as fast as it can.
actor DownloadPace {
    private(set) var bytesPerSecond: Int64 = 0
    private var due = ContinuousClock.now

    func set(_ bytesPerSecond: Int64) { self.bytesPerSecond = bytesPerSecond }

    /// Called after `bytes` came. What was not used up for a while is not made up for.
    func wait(for bytes: Int) async throws {
        guard bytesPerSecond > 0 else { return }
        due = max(due, .now - .seconds(1)) + .seconds(Double(bytes) / Double(bytesPerSecond))
        if due > .now { try await Task.sleep(until: due) }
    }
}

/// Set from any thread, once.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isRaised: Bool { lock.withLock { raised } }
    func raise() { lock.withLock { raised = true } }
}
