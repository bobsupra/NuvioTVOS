import Foundation
import Combine

/// Live numbers for the loading overlay and the playback HUD.
struct UsenetStreamStats: Equatable, Sendable {
    var downloadRate: Double = 0
    var busyConnections = 0
    /// What the servers accept, fewer than `configuredConnections` once a
    /// server turned a connection away.
    var totalConnections = 0
    var configuredConnections = 0
    var bufferedAheadBytes: Int64 = 0
    /// The same in seconds of video, once the player knows the duration.
    var bufferedAheadSeconds: Double?
    /// Articles kept on disk (Read Ahead on Disk), what they may use now and what tvOS
    /// reports free (-1: unknown).
    var diskBytes: Int64 = 0
    var diskBudgetBytes: Int64 = 0
    var diskFreeBytes: Int64 = -1
    var cacheHitRate: Double?
    var missingArticles = 0
    /// Articles no server had an intact copy of (bad CRC), played as they came.
    var damagedArticles = 0
    var fallbackArticles = 0
    /// Articles each server sharing them sent, when more than one does (same priority).
    var serverShares: [UsenetServerShare] = []
    /// Connections closed and opened again (idle too long, or dropped).
    var reconnects = 0
    var server = ""
    var serverCount = 0
    var fileName = ""
    var kind = ""
    var fileSize: Int64 = 0
    var speedLimitMbps = 0
    /// Read-ahead requests per connection at once; 1 when pipelining is off.
    var pipelineDepth = 1

    var downloadRateFormatted: String {
        ByteCountFormatter.string(fromByteCount: Int64(downloadRate), countStyle: .file) + "/s"
    }

    var bufferedFormatted: String {
        let bytes = ByteCountFormatter.string(fromByteCount: bufferedAheadBytes, countStyle: .memory)
        guard let bufferedAheadSeconds, bufferedAheadSeconds.isFinite else { return bytes }
        return bytes + " (\(Int(bufferedAheadSeconds.rounded())) s)"
    }

    var connectionsText: String { "\(busyConnections)/\(totalConnections)" }

    /// HUD line 1: where the articles come from and how fast.
    var connectionLine: String {
        let host = server.isEmpty ? "Usenet" : server + (serverCount > 1 ? " +\(serverCount - 1)" : "")
        var connections = "\(connectionsText) conn"
        if configuredConnections > totalConnections { connections += " (\(configuredConnections) set)" }
        var parts = [host, connections, downloadRateFormatted]
        if speedLimitMbps > 0 { parts.append("max \(speedLimitMbps) Mbit/s") }
        if pipelineDepth > 1 { parts.append("pipeline ×\(pipelineDepth)") }
        return parts.joined(separator: " · ")
    }

    /// HUD line 2: what the article cache holds and what went missing.
    var cacheLine: String {
        var parts = ["ahead \(bufferedFormatted)"]
        if let cacheHitRate { parts.append("hit \(Int((cacheHitRate * 100).rounded()))%") }
        parts.append("missing \(missingArticles)")
        if damagedArticles > 0 { parts.append("damaged \(damagedArticles)") }
        if fallbackArticles > 0 { parts.append("backup \(fallbackArticles)") }
        if let shares = sharesText { parts.append(shares) }
        if reconnects > 0 { parts.append("reconnect \(reconnects)") }
        return parts.joined(separator: " · ")
    }

    /// HUD line 3 with Read Ahead on Disk: what it holds, what it may use now and what tvOS
    /// reports free; nil when it is off.
    var diskLine: String? {
        guard diskBudgetBytes > 0 || diskBytes > 0 else { return nil }
        var line = ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file)
            + " of " + ByteCountFormatter.string(fromByteCount: diskBudgetBytes, countStyle: .file)
        if diskFreeBytes >= 0 {
            line += " · tvOS free " + ByteCountFormatter.string(fromByteCount: diskFreeBytes, countStyle: .file)
        }
        return line
    }

    /// How the servers sharing the articles split them: "eweka 52% / easynews 48%".
    var sharesText: String? {
        let total = serverShares.reduce(0) { $0 + $1.articles }
        guard serverShares.count > 1, total > 0 else { return nil }
        return serverShares.map { share in
            // The provider's name: "news.eweka.nl" → "eweka".
            let labels = share.host.split(separator: ".")
            let name = labels.count > 2 ? String(labels[1]) : (labels.first.map(String.init) ?? share.host)
            return "\(name) \(Int((Double(share.articles) * 100 / Double(total)).rounded()))%"
        }.joined(separator: " / ")
    }

    var summary: String { connectionLine + " · " + cacheLine }
}

/// A file of the playing Blu-ray folder: its path from the disc's root, its size and where the
/// stream server serves it.
struct UsenetDiscListing: Sendable, Equatable {
    var path: String
    var size: Int64
    var url: URL
}

/// Starts and stops the one active Usenet stream, the way
/// `TorrentEngineManager` does for torrents.
@MainActor
final class UsenetEngineManager: ObservableObject {
    static let shared = UsenetEngineManager()

    @Published private(set) var isStreaming = false { didSet { noteBusy() } }
    /// A stream is starting or playing: a download leaves the servers' connections to it.
    @Published private(set) var isBusy = false
    private var starting = 0 { didSet { noteBusy() } }
    @Published private(set) var lastError: String?
    @Published private(set) var activeStats = UsenetStreamStats()
    /// Set when the playing release turns out too damaged; the player then
    /// switches to another source at the current position.
    @Published private(set) var damagedStreamURL: URL?
    private var damagedGeneration: Int?

    private var session: UsenetStreamSession?
    private var server: UsenetStreamServer?
    private var pool: UsenetConnectionPool?
    private var statsTask: Task<Void, Never>?
    private(set) var activeStreamURL: URL?
    /// The playing release's subtitle files, as the player offers them.
    private var activeSubtitles: [NuvioSubtitle] = []
    /// The playing Blu-ray folder's files and where the server serves them (the player opens
    /// them as a disc), and the sessions streaming them.
    private var activeDisc: [UsenetDiscListing] = []
    private var activeServedStreams: [UsenetServedStream] = []
    /// The playing stream, for remembering it damaged.
    private var activeSpec: UsenetStreamSpec?
    /// The uploads (`uploadIDs(of:)`) that failed to start or played damaged in this run of the
    /// app, and the playing one's: automatic failover passes another indexer's copy of them by.
    private var failedUploads = Set<String>()
    private var activeUploadIDs = Set<String>()
    /// The playing stream's servers, so a preparation for the same ones shares its pool.
    private var activeServers: [UsenetServerConfig] = []
    /// A stream got ready ahead (`prepare`): starting it skips the NZB, the file and the check.
    private var preparedStart: PreparedStart?
    private var generation = 0
    /// The duration last passed to the session.
    private var reportedDuration: Double = 0

    private init() {}

    /// Downloads and parses the NZB, connects to the servers, works out the
    /// file (also inside stored RAR sets and obfuscated releases), checks the
    /// release is complete and returns the local playback URL.
    ///
    /// `skippingFailedUploads` (automatic failover): an upload that failed already, from any
    /// indexer, fails at once once its NZB is read, without connecting to a server.
    func startStream(_ spec: UsenetStreamSpec, skippingFailedUploads: Bool = false) async throws -> URL {
        generation &+= 1
        let current = generation
        starting += 1
        defer { starting -= 1 }
        await stopCurrent()
        await DownloadManager.shared.makeWay(for: .usenet)
        await stopWhatLeavesNothing(of: UsenetSettings.servers(for: spec))
        lastError = nil

        let servers = UsenetSettings.servers(for: spec)
        guard !servers.isEmpty else {
            lastError = UsenetError.noServers.localizedDescription
            throw UsenetError.noServers
        }

        let speedLimit = UsenetSettings.speedLimitMbps()
        let pipelineDepth = UsenetSettings.pipelineDepth()
        // The connections the stream list opened ahead for these servers, when there are.
        let pool = await takeConnectedAhead(servers: servers, speedLimitMbps: speedLimit, pipelineDepth: pipelineDepth)
            ?? UsenetConnectionPool(servers: servers, speedLimitMbps: speedLimit, pipelineDepth: pipelineDepth)
        await leaveToOthers(in: pool)
        let prepared = takePrepared(spec)
        var health: UsenetHealthCheck.Result?
        var uploadIDs = Set<String>()
        do {
            let source: UsenetStreamSource
            if let prepared {
                uploadIDs = prepared.uploadIDs
                if skippingFailedUploads, !uploadIDs.isDisjoint(with: failedUploads) {
                    usenetLog.notice("usenet: the same upload as a release that failed (another indexer's copy), skipped")
                    throw UsenetError.releaseIncomplete
                }
                source = prepared.source
                usenetLog.notice("usenet: \(source.name, privacy: .public) — got ready ahead, starting at once")
            } else {
                do {
                    let ready = try await Self.readyRelease(
                        spec,
                        pool: pool,
                        skippingFailedUploads: skippingFailedUploads,
                        failedUploads: failedUploads
                    )
                    source = ready.source
                    uploadIDs = ready.uploadIDs
                } catch let failure as ReleaseCheckFailure {
                    uploadIDs = failure.uploadIDs
                    health = failure.health
                    throw failure.underlying
                }
            }
            try Task.checkCancellation()
            // Off the main thread: it clears what an earlier stream left on disk.
            let diskBytes = UsenetSettings.diskReadAheadBytes()
            let diskReadAhead = await Task.detached(priority: .userInitiated) {
                UsenetDiskReadAhead.make(sizeBytes: diskBytes)
            }.value
            let session = UsenetStreamSession(
                source: source, pool: pool, profile: UsenetSettings.profile(), diskReadAhead: diskReadAhead
            ) { [weak self] in
                Task { @MainActor in self?.reportDamage(generation: current) }
            }
            try await session.prepare()
            let startupReads = UsenetNZBCache.startupReads(spec.nzbURL, file: source.name)
            if !startupReads.isEmpty {
                await session.warm(offsets: startupReads)
                usenetLog.notice("usenet: fetching \(startupReads.count) place(s) the player read at the last start")
            }
            guard current == generation, !Task.isCancelled else {
                await session.stop()
                throw CancellationError()
            }
            let server = UsenetStreamServer(session: session, fileName: source.name, fileLength: source.totalSize)
            let serverURL = try await server.start()
            let subtitles = Self.servedSubtitles(source.subtitles, on: server, at: serverURL, pool: pool)
            let disc = Self.servedDisc(source, session: session, on: server, at: serverURL, pool: pool, generation: current)
            await server.serve(subtitles.served.merging(disc?.served ?? [:]) { first, _ in first })
            // A Blu-ray folder plays as a disc: its address names the folder, not the clip.
            let url = disc?.url ?? serverURL
            self.session = session
            self.server = server
            self.pool = pool
            self.activeStreamURL = url
            self.activeSubtitles = subtitles.list
            self.activeDisc = disc?.files ?? []
            self.activeServedStreams = disc?.streams ?? []
            self.activeSpec = spec
            self.activeUploadIDs = uploadIDs
            self.activeServers = servers
            activeStats = UsenetStreamStats(
                totalConnections: pool.totalConnections,
                configuredConnections: pool.totalConnections,
                server: servers.first?.host ?? "",
                serverCount: servers.count,
                fileName: source.name,
                kind: source.kind.rawValue,
                fileSize: source.totalSize,
                speedLimitMbps: pool.speedLimitMbps,
                pipelineDepth: pool.pipelineDepth
            )
            isStreaming = true
            Self.remember(source: spec.url.absoluteString, playback: url.absoluteString)
            if damagedGeneration == current { damagedStreamURL = url }
            startStatsLoop(session: session, pool: pool, generation: current)
            return url
        } catch is CancellationError {
            await pool.shutdown()
            throw CancellationError()
        } catch {
            await pool.shutdown()
            if (error as? UsenetError) == .nzbUnreadable { UsenetNZBCache.remove(spec.nzbURL) }
            if let report = Self.startFailureReport(error, health: health) {
                UsenetAvailabilityChecker.shared.recordPlayback(spec, report: report)
            }
            if Self.isReleaseProblem(error) { failedUploads.formUnion(uploadIDs) }
            lastError = error.localizedDescription
            usenetLog.error("usenet: start failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// The playing release's subtitle files (posted beside the video), for the player to offer
    /// with the stream's own subtitles; none for any other URL.
    func subtitles(for url: URL) -> [NuvioSubtitle] {
        url == activeStreamURL ? activeSubtitles : []
    }

    /// The playing Blu-ray folder's files (path from the disc's root, size, address), for the
    /// player to open as a disc; nil for any other URL.
    func discFiles(for url: URL) -> [UsenetDiscListing]? {
        guard url == activeStreamURL, !activeDisc.isEmpty else { return nil }
        return activeDisc
    }

    /// `files` as served beside the stream at `url`, each read whole when the player first asks
    /// for it, and as the player lists subtitles.
    static func servedSubtitles(_ files: [UsenetSubtitleFile], on server: UsenetStreamServer,
                                        at url: URL, pool: UsenetConnectionPool) -> (served: [String: UsenetServedFile], list: [NuvioSubtitle]) {
        guard !files.isEmpty, let port = url.port.flatMap(UInt16.init(exactly:)) else { return ([:], []) }
        var served: [String: UsenetServedFile] = [:]
        var subtitles: [NuvioSubtitle] = []
        for (index, file) in files.enumerated() {
            let ext = (file.name as NSString).pathExtension.lowercased()
            let path = "subtitle/\(index).\(ext)"
            guard let fileURL = server.url(ofServed: path, port: port) else { continue }
            served[path] = .whole(UsenetWholeFile(name: file.name, file: file.file, pool: pool))
            subtitles.append(NuvioSubtitle(
                url: fileURL.absoluteString,
                language: file.language,
                label: (file.name as NSString).lastPathComponent,
                source: "Usenet"
            ))
        }
        return (served, subtitles)
    }

    /// The Blu-ray folder of `source` served file by file under `disc/` (the played clip
    /// through the stream's own session, every other file through one of its own made when the
    /// player first asks for it), with the folder's address; nil when it's no disc.
    private static func servedDisc(_ source: UsenetStreamSource, session: UsenetStreamSession, on server: UsenetStreamServer,
                                   at url: URL, pool: UsenetConnectionPool, generation: Int)
        -> (url: URL, served: [String: UsenetServedFile], files: [UsenetDiscListing], streams: [UsenetServedStream])? {
        guard !source.disc.isEmpty, let port = url.port.flatMap(UInt16.init(exactly:)),
              let discURL = server.url(ofServed: "disc.bdmv", port: port) else { return nil }
        let profile = UsenetSettings.profile()
        let articles = UsenetDiscArticles(pool: pool)
        var served: [String: UsenetServedFile] = [:]
        var files: [UsenetDiscListing] = []
        var streams: [UsenetServedStream] = []
        for file in source.disc {
            let path = "disc/" + file.path.split(separator: "/").map {
                $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
            }.joined(separator: "/")
            guard let fileURL = server.url(ofServed: path, port: port) else { continue }
            let name = (file.path as NSString).lastPathComponent
            let isClip = (name as NSString).pathExtension.lowercased() == "m2ts"
            files.append(UsenetDiscListing(path: file.path, size: file.source.totalSize, url: fileURL))
            if !file.isPlayed, !isClip, file.source.totalSize <= Self.wholeDiscFileBytes {
                // A playlist or clip index: read whole, from the articles the folder's small files share.
                let fileSource = file.source
                served[path] = .whole(UsenetWholeFile(name: name) { try await articles.contents(of: fileSource) })
                continue
            }
            let stream: UsenetServedStream
            if file.isPlayed {
                stream = UsenetServedStream(name: name, length: source.totalSize, session: session)
                // Anything reading the folder's own address gets the played clip.
                served["disc.bdmv"] = .stream(stream)
            } else {
                let fileSource = file.source
                // Another clip plays like the main one; anything else bigger gets the smallest buffers.
                let fileProfile = isClip ? profile : .lowMemory
                stream = UsenetServedStream(name: name, length: fileSource.totalSize) {
                    let made = UsenetStreamSession(source: fileSource, pool: pool, profile: fileProfile, diskReadAhead: nil) {
                        Task { @MainActor in UsenetEngineManager.shared.reportDamage(generation: generation) }
                    }
                    try await made.prepare()
                    return made
                }
            }
            served[path] = .stream(stream)
            streams.append(stream)
        }
        return (discURL, served, files, streams)
    }

    /// A disc's file up to this size that is no clip is read whole (playlists, clip indexes,
    /// menus' pictures); bigger ones stream.
    static let wholeDiscFileBytes: Int64 = 8 << 20

    /// What a start that failed for missing articles showed, for the stream list to remember:
    /// the release check's numbers, or that it wouldn't start (its files' first articles gone).
    nonisolated static func startFailureReport(_ error: Error, health: UsenetHealthCheck.Result?) -> UsenetAvailabilityReport? {
        guard let usenet = error as? UsenetError,
              usenet == .releaseIncomplete || usenet == .firstSegmentUnavailable else { return nil }
        if let health, !UsenetHealthCheck.isPlayable(health) {
            return UsenetAvailabilityReport(checked: health.checked, missing: health.missing,
                                            tailMissing: health.tailMissing, nzbGaps: 0, missingVolumes: 0)
        }
        return UsenetAvailabilityReport(checked: 0, missing: 0, tailMissing: false, nzbGaps: 0,
                                        missingVolumes: 0, playbackProblem: .wouldNotStart)
    }

    private struct ReleaseCheckFailure: Error {
        let underlying: Error
        let uploadIDs: Set<String>
        let health: UsenetHealthCheck.Result?
    }

    /// The file of a release for a download (`InAppDownload`), found and checked as for playing.
    static func release(_ spec: UsenetStreamSpec, pool: UsenetConnectionPool) async throws -> UsenetStreamSource {
        do { return try await readyRelease(spec, pool: pool).source } catch let failure as ReleaseCheckFailure { throw failure.underlying }
    }

    /// The NZB read, the file worked out and the release checked: what a start waits for
    /// before the session opens.
    private static func readyRelease(
        _ spec: UsenetStreamSpec,
        pool: UsenetConnectionPool,
        skippingFailedUploads: Bool = false,
        failedUploads: Set<String> = []
    ) async throws -> (source: UsenetStreamSource, uploadIDs: Set<String>) {
        let nzb = try await loadNZB(spec.nzbURL)
        let uploadIDs = uploadIDs(of: nzb)
        if skippingFailedUploads, !uploadIDs.isDisjoint(with: failedUploads) {
            usenetLog.notice("usenet: the same upload as a release that failed (another indexer's copy), skipped")
            throw ReleaseCheckFailure(underlying: UsenetError.releaseIncomplete, uploadIDs: uploadIDs, health: nil)
        }
        var health: UsenetHealthCheck.Result?
        do {
            let resolver = UsenetReleaseResolver(nzb: nzb, pool: pool, mustInclude: spec.fileMustInclude, fileIdx: spec.fileIdx,
                                                 filename: spec.filename)
            let source = try await resolver.resolve()
            try Task.checkCancellation()
            let checked = try await UsenetHealthCheck.check(source, pool: pool)
            health = checked
            usenetLog.notice("usenet: \(source.name, privacy: .public) [\(source.kind.rawValue, privacy: .public)] — \(source.volumes.count) file(s), \(checked.missing)/\(checked.checked) sampled articles missing")
            guard UsenetHealthCheck.isPlayable(checked) else { throw UsenetError.releaseIncomplete }
            return (source, uploadIDs)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ReleaseCheckFailure(underlying: error, uploadIDs: uploadIDs, health: health)
        }
    }

    // MARK: - Getting a stream ready ahead

    private struct PreparedStart {
        let url: URL
        let source: UsenetStreamSource
        let uploadIDs: Set<String>
        let at: Date
    }

    /// How long a stream got ready ahead may wait to be started; the check is redone after.
    static let preparedLifetime: TimeInterval = 30 * 60
    /// Connections a preparation opens when it can't share the playing stream's.
    static let preparationConnections = 2

    /// Gets `spec` ready while another stream plays (the next episode): reads its NZB, works
    /// out its file and checks the release, without stopping or slowing the playing stream.
    /// It shares the playing stream's connections when the servers are the same (no more
    /// connections than the plan allows), else opens two of its own. `startStream(spec)` then
    /// skips all that. Throws what a start would (an incomplete release, say).
    func prepare(_ spec: UsenetStreamSpec, skippingFailedUploads: Bool = false) async throws {
        if let preparedStart, preparedStart.url == spec.url,
           Date().timeIntervalSince(preparedStart.at) < Self.preparedLifetime { return }
        let servers = UsenetSettings.servers(for: spec)
        guard !servers.isEmpty else { throw UsenetError.noServers }
        let shared = servers == activeServers ? self.pool : nil
        let preparationPool = shared ?? UsenetConnectionPool(servers: servers.map {
            UsenetServerConfig(host: $0.host, port: $0.port, useSSL: $0.useSSL, username: $0.username,
                               password: $0.password, maxConnections: min($0.maxConnections, Self.preparationConnections),
                               priority: $0.priority)
        })
        do {
            let ready = try await Self.readyRelease(
                spec,
                pool: preparationPool,
                skippingFailedUploads: skippingFailedUploads,
                failedUploads: failedUploads
            )
            if shared == nil { await preparationPool.shutdown() }
            preparedStart = PreparedStart(url: spec.url, source: ready.source, uploadIDs: ready.uploadIDs, at: Date())
        } catch let failure as ReleaseCheckFailure {
            if shared == nil { await preparationPool.shutdown() }
            usenetLog.notice("usenet: couldn't get the next stream ready: \(failure.underlying.localizedDescription, privacy: .public)")
            throw failure.underlying
        } catch {
            if shared == nil { await preparationPool.shutdown() }
            usenetLog.notice("usenet: couldn't get the next stream ready: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// The release `prepare` got ready for `spec`, once: nil when there is none or it waited too long.
    private func takePrepared(_ spec: UsenetStreamSpec) -> PreparedStart? {
        guard let preparedStart, preparedStart.url == spec.url else { return nil }
        self.preparedStart = nil
        guard Date().timeIntervalSince(preparedStart.at) < Self.preparedLifetime else { return nil }
        return preparedStart
    }

    /// A delayed player exit only stops its own stream, never a newer one.
    func stopActiveStream(for sourceURL: URL) async {
        guard activeStreamURL == sourceURL else { return }
        generation &+= 1
        await stopCurrent()
    }

    func stopAll() async {
        generation &+= 1
        await stopCurrent()
    }

    // MARK: - Connected ahead

    /// A pool with connections opened before Play, for the stream about to start.
    private struct ConnectedAhead {
        let servers: [UsenetServerConfig]
        let speedLimitMbps: Int
        let pipelineDepth: Int
        let pool: UsenetConnectionPool
        /// When it closes, unless a stream takes it or the stream list asks again.
        var until: Date
    }

    private var connectedAhead: ConnectedAhead?
    private var connectedAheadKeeper: Task<Void, Never>?

    /// Connections opened ahead, to the first server (or spread over the first ones sharing the
    /// articles): the ones a start needs first.
    static let connectAheadCount = 4
    /// How long they stay after the stream list last showed Usenet streams.
    static let connectAheadLifetime: TimeInterval = 5 * 60
    /// Providers drop connections idle for a minute or more (`UsenetConnectionPool.maxIdle`):
    /// one idle this long asks the server something, checked this often.
    static let keepAliveAfter: Duration = .seconds(25)
    static let keepAliveCheckEvery: Duration = .seconds(10)

    /// The stream list shows Usenet streams: opens a few connections to their first server(s)
    /// ahead and keeps them alive, so playing one skips connecting, TLS and the login (about
    /// 0.2 s each). Nothing while a stream plays: it holds its own connections.
    func connectAhead(for spec: UsenetStreamSpec) {
        guard !isStreaming, lent.isEmpty else { return }
        let servers = UsenetSettings.servers(for: spec)
        guard let first = servers.first else { return }
        let speedLimit = UsenetSettings.speedLimitMbps()
        let pipelineDepth = UsenetSettings.pipelineDepth()
        let until = Date().addingTimeInterval(Self.connectAheadLifetime)
        if var ready = connectedAhead, ready.servers == servers,
           ready.speedLimitMbps == speedLimit, ready.pipelineDepth == pipelineDepth {
            ready.until = until
            connectedAhead = ready
            return
        }
        if let old = connectedAhead { Task { await old.pool.shutdown() } }
        let pool = UsenetConnectionPool(servers: servers, speedLimitMbps: speedLimit, pipelineDepth: pipelineDepth)
        connectedAhead = ConnectedAhead(servers: servers, speedLimitMbps: speedLimit, pipelineDepth: pipelineDepth, pool: pool, until: until)
        let count = Self.connectAheadCount
        let host = first.host
        Task {
            let opened = await pool.connectAhead(count: count)
            usenetLog.info("usenet: \(host, privacy: .public) connected ahead, \(opened) of \(count) connection(s)")
        }
        startConnectedAheadKeeper()
    }

    /// Keeps the connections opened ahead alive until a stream takes them, and closes them
    /// once `connectAheadLifetime` passed without one.
    private func startConnectedAheadKeeper() {
        guard connectedAheadKeeper == nil else { return }
        connectedAheadKeeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.keepAliveCheckEvery)
                guard let self, !Task.isCancelled else { return }
                guard let ready = self.connectedAhead else {
                    self.connectedAheadKeeper = nil
                    return
                }
                if Date() > ready.until {
                    self.connectedAhead = nil
                    self.connectedAheadKeeper = nil
                    await ready.pool.shutdown()
                    return
                }
                let dropped = await ready.pool.keepIdleAlive(after: Self.keepAliveAfter)
                if dropped > 0 {
                    usenetLog.info("usenet: \(dropped) connection(s) opened ahead were closed by the server")
                }
            }
        }
    }

    /// The pool connected ahead when it is for exactly these servers and speed limit, for the
    /// stream starting. One for other servers is closed.
    private func takeConnectedAhead(servers: [UsenetServerConfig], speedLimitMbps: Int, pipelineDepth: Int) async -> UsenetConnectionPool? {
        guard let ready = connectedAhead else { return nil }
        connectedAhead = nil
        connectedAheadKeeper?.cancel()
        connectedAheadKeeper = nil
        guard ready.servers == servers, ready.speedLimitMbps == speedLimitMbps, ready.pipelineDepth == pipelineDepth else {
            await ready.pool.shutdown()
            return nil
        }
        let idle = await ready.pool.idleConnections
        usenetLog.info("usenet: starting with \(idle) connection(s) opened ahead")
        return ready.pool
    }

    /// Errors where another release of the same title may well work, so the
    /// caller can move on to the next Usenet stream.
    nonisolated static func isReleaseProblem(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let usenet = error as? UsenetError else { return true }
        switch usenet {
        case .noServers, .serverRejected: return false
        default: return true
        }
    }

    // MARK: - Another stream beside

    /// Connections the phone's own playback has of the accounts (`PhoneOwnSource`). The television's stream keeps to the rest.
    private struct Lent {
        let connections: [UsenetAccount: Int]
        /// It has all there are of one, so the television's next stream ends it.
        let isWhole: Set<UsenetAccount>
        let stop: @MainActor () async -> Void
    }

    private var lent: [UUID: Lent] = [:] { didSet { noteBusy() } }

    /// A third of an account's connections, which is what one more video needs of a usual plan.
    nonisolated static func share(of allowed: Int) -> Int { min(8, max(1, (allowed + 1) / 3)) }

    /// Connections of `servers` for a stream beside the television's, which always keeps at least one of each. Whoever takes
    /// them gives them back (`takeBack`), and stops when `stop` is called.
    func lend(from servers: [UsenetServerConfig], stop: @escaping @MainActor () async -> Void) async throws -> (id: UUID, servers: [UsenetServerConfig]) {
        guard !servers.isEmpty else { throw UsenetError.noServers }
        var connections: [UsenetAccount: Int] = [:], whole: Set<UsenetAccount> = [], given: [UsenetServerConfig] = []
        for server in servers {
            let account = UsenetAccount(server), left = server.maxConnections - lentConnections(of: account) - (connections[account] ?? 0)
            let isNeeded = isStreaming || starting > 0
            guard left > (isNeeded ? 1 : 0) else { continue }
            let count = min(Self.share(of: server.maxConnections), max(1, left - 1))
            if left - count < 1 { whole.insert(account) }
            connections[account, default: 0] += count
            given.append(UsenetServerConfig(host: server.host, port: server.port, useSSL: server.useSSL, username: server.username, password: server.password,
                                            maxConnections: count, priority: server.priority))
        }
        guard !given.isEmpty else { throw UsenetError.serverRejected("The Apple TV uses every connection of your Usenet account now.") }
        let id = UUID()
        lent[id] = Lent(connections: connections, isWhole: whole, stop: stop)
        await DownloadManager.shared.makeWay(for: .usenet)
        // Those opened ahead for a title on the television.
        if let ready = connectedAhead {
            connectedAhead = nil
            await ready.pool.shutdown()
        }
        if let pool {
            for (account, count) in connections { await pool.lend(count, of: account) }
            for _ in 0..<30 {
                var isWaiting = false
                for account in connections.keys { if await pool.isGivingUp(account) { isWaiting = true } }
                guard isWaiting else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        usenetLog.notice("usenet: \(connections.values.reduce(0, +)) connection(s) for a stream beside")
        return (id, given)
    }

    func takeBack(_ id: UUID) async {
        guard let over = lent.removeValue(forKey: id), let pool else { return }
        for (account, count) in over.connections { await pool.takeBack(count, of: account) }
    }

    private func lentConnections(of account: UsenetAccount) -> Int { lent.values.reduce(0) { $0 + ($1.connections[account] ?? 0) } }

    private func leaveToOthers(in pool: UsenetConnectionPool) async {
        for other in lent.values { for (account, count) in other.connections { await pool.lend(count, of: account) } }
    }

    /// An account with a single connection: what plays on the television comes first.
    private func stopWhatLeavesNothing(of servers: [UsenetServerConfig]) async {
        let wanted = Set(servers.map(UsenetAccount.init))
        for other in lent.values where !other.isWhole.isDisjoint(with: wanted) { await other.stop() }
    }

    private func noteBusy() {
        let busy = isStreaming || starting > 0 || !lent.isEmpty
        if isBusy != busy { isBusy = busy }
    }

    private func stopCurrent() async {
        statsTask?.cancel()
        statsTask = nil
        let session = self.session
        let server = self.server
        let startedSpec = activeSpec
        let startedFile = activeStats.fileName
        // Everything is cleared before the first wait, so a stream started meanwhile keeps its own.
        self.session = nil
        self.server = nil
        self.pool = nil
        activeStreamURL = nil
        activeSubtitles = []
        let servedStreams = activeServedStreams
        activeDisc = []
        activeServedStreams = []
        activeSpec = nil
        activeUploadIDs = []
        activeServers = []
        reportedDuration = 0
        isStreaming = false
        activeStats = UsenetStreamStats()
        damagedStreamURL = nil
        damagedGeneration = nil
        if let server, let startedSpec, !startedFile.isEmpty {
            let reads = await server.recordedStartupReads()
            UsenetNZBCache.noteStartupReads(reads, url: startedSpec.nzbURL, file: startedFile)
        }
        await server?.stop()
        for stream in servedStreams { await stream.stop(keeping: session) }
        await session?.stop()
    }

    /// The player's duration for the playing Usenet stream, once (and when it
    /// changes): the session sizes its read-ahead in seconds of video.
    func reportDuration(_ duration: Double, playbackURL: String?) {
        guard let session, let activeStreamURL, playbackURL == activeStreamURL.absoluteString,
              duration.isFinite, duration > 60, abs(duration - reportedDuration) > 1 else { return }
        // The first time: the player opened the file and read its length, so the release
        // plays on these servers.
        if reportedDuration == 0, let activeSpec { UsenetAvailabilityChecker.shared.recordPlayed(activeSpec) }
        reportedDuration = duration
        Task { await session.setDuration(duration) }
    }

    private func reportDamage(generation: Int) {
        guard generation == self.generation else { return }
        damagedGeneration = generation
        if let activeStreamURL { damagedStreamURL = activeStreamURL }
        if let activeSpec {
            UsenetAvailabilityChecker.shared.recordPlayback(activeSpec, report: UsenetAvailabilityReport(
                checked: 0, missing: 0, tailMissing: false, nzbGaps: 0, missingVolumes: 0, playbackProblem: .damaged
            ))
        }
        failedUploads.formUnion(activeUploadIDs)
    }

    /// What identifies an upload whichever indexer's NZB lists it: the message-ID of the first
    /// article of each file played from (not its PAR2, NFO and such). Indexers write NZBs from
    /// the same articles, so another indexer's copy shares them; a repost has new ones.
    nonisolated static func uploadIDs(of nzb: UsenetNZB) -> Set<String> {
        let content = nzb.files.filter { !$0.isSidecar }
        return Set((content.isEmpty ? nzb.files : content).compactMap { $0.segments.first?.messageID })
    }

    // MARK: - Which add-on stream a playback URL came from

    private nonisolated static let historyLock = NSLock()
    private nonisolated(unsafe) static var sourceByPlaybackURL: [String: String] = [:]

    /// The add-on stream URL in one canonical form (nil for non-Usenet URLs).
    nonisolated static func canonicalSource(_ string: String) -> String? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let spec = UsenetStreamSpec(url: url) else { return nil }
        return spec.url.absoluteString
    }

    nonisolated static func remember(source: String, playback: String) {
        guard let canonical = canonicalSource(source) else { return }
        historyLock.lock()
        defer { historyLock.unlock() }
        if sourceByPlaybackURL.count > 64 { sourceByPlaybackURL.removeAll() }
        sourceByPlaybackURL[playback] = canonical
    }

    /// A Usenet stream is among the ones that failed (its local playback URL, or its source).
    nonisolated static func includesUsenet(_ failedURLs: Set<String>) -> Bool {
        failedURLs.contains { UsenetStreamSpec.isUsenetURL($0) || UsenetStreamServer.isStreamURL(URL(string: $0)) }
    }

    /// The order to try sources in after a Usenet stream failed: the other Usenet streams first,
    /// as ranked, then the rest. Someone playing Usenet wants Usenet again, not whatever ranks
    /// first overall (a torrent, a debrid link).
    nonisolated static func usenetFirst(_ streams: [NuvioStream]) -> [NuvioStream] {
        let usenet = streams.filter { UsenetStreamSpec.isUsenetURL($0.directURL) }
        guard !usenet.isEmpty else { return streams }
        return usenet + streams.filter { !UsenetStreamSpec.isUsenetURL($0.directURL) }
    }

    /// Failover excludes the local playback URLs that failed; each Usenet
    /// start gets a new one, so match them back to the add-on stream.
    nonisolated static func isExcluded(sourceURL: String, excludedPlaybackURLs: Set<String>) -> Bool {
        guard let canonical = canonicalSource(sourceURL), !excludedPlaybackURLs.isEmpty else { return false }
        if excludedPlaybackURLs.contains(where: { canonicalSource($0) == canonical }) { return true }
        historyLock.lock()
        defer { historyLock.unlock() }
        return excludedPlaybackURLs.contains { sourceByPlaybackURL[$0] == canonical }
    }

    private func startStatsLoop(session: UsenetStreamSession, pool: UsenetConnectionPool, generation: Int) {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            var lastBytes: Int64 = 0
            var lastTime = Date()
            var rate: Double = 0
            while !Task.isCancelled {
                let sessionStats = await session.stats()
                let poolStats = await pool.stats()
                let now = Date()
                let elapsed = max(0.25, now.timeIntervalSince(lastTime))
                let instant = Double(max(0, sessionStats.downloadedBytes - lastBytes)) / elapsed
                rate = rate == 0 ? instant : rate * 0.6 + instant * 0.4
                lastBytes = sessionStats.downloadedBytes
                lastTime = now
                guard let self, self.generation == generation else { return }
                let lookups = sessionStats.cacheHits + sessionStats.cacheMisses
                var stats = self.activeStats
                stats.downloadRate = rate
                stats.busyConnections = poolStats.busyConnections
                stats.totalConnections = poolStats.totalConnections
                stats.configuredConnections = poolStats.configuredConnections
                stats.fallbackArticles = poolStats.fallbackArticles
                stats.serverShares = poolStats.shares
                stats.reconnects = poolStats.reconnects
                stats.bufferedAheadBytes = sessionStats.bufferedAheadBytes
                stats.bufferedAheadSeconds = sessionStats.bufferedAheadSeconds
                stats.diskBytes = sessionStats.diskBytes
                stats.diskBudgetBytes = sessionStats.diskBudgetBytes
                stats.diskFreeBytes = sessionStats.diskFreeBytes
                stats.missingArticles = sessionStats.missingArticles
                stats.damagedArticles = sessionStats.damagedArticles
                stats.cacheHitRate = lookups > 0 ? Double(sessionStats.cacheHits) / Double(lookups) : nil
                if stats != self.activeStats { self.activeStats = stats }
                // Twice a second: the seek bar draws the read-ahead from these, and a seek
                // changes it at once.
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// The NZB from the disk cache, else from the indexer (then cached). An NZB the indexer
    /// refused with HTTP 429 isn't asked for again until its Retry-After (`UsenetNZBCache`).
    nonisolated static func loadNZB(_ url: URL) async throws -> UsenetNZB {
        if let data = UsenetNZBCache.cached(url) {
            if let nzb = try? parseTimed(data, from: "cache") { return nzb }
            UsenetNZBCache.remove(url)
        }
        if let until = UsenetNZBCache.refusedUntil(url) {
            let wait = Int(until.timeIntervalSinceNow.rounded(.up))
            usenetLog.notice("usenet: the indexer refused this NZB (429), not asking again for \(wait) s")
            throw UsenetError.nzbDownloadFailed(429)
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/x-nzb, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 429 {
            UsenetNZBCache.noteRefused(url, retryAfter: http?.value(forHTTPHeaderField: "Retry-After"))
        }
        guard (200..<300).contains(status) else { throw UsenetError.nzbDownloadFailed(status) }
        let nzb = try parseTimed(data, from: "indexer")
        UsenetNZBCache.store(data, for: url)
        return nzb
    }

    /// Parses an NZB and logs how long it took: a large season pack is read again for each
    /// episode, which shows whether keeping it parsed would be worth it.
    private nonisolated static func parseTimed(_ data: Data, from source: String) throws -> UsenetNZB {
        let clock = ContinuousClock()
        let start = clock.now
        let nzb = try UsenetNZB.parse(data)
        let elapsed = clock.now - start
        let milliseconds = Int(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
        let segments = nzb.files.reduce(0) { $0 + $1.segments.count }
        usenetLog.notice("usenet: NZB from \(source, privacy: .public) parsed in \(milliseconds) ms — \(data.count / 1024) KB, \(nzb.files.count) file(s), \(segments) articles")
        return nzb
    }
}

/// While on (`UsenetPreparation.$isAhead.withValue(true) { … }`), a Usenet stream picked for
/// playback is only got ready (`UsenetEngineManager.prepare`), not started, and its
/// `nuvio-usenet://` URL comes back: the stream playing now keeps going. The player starts it
/// when the next episode begins.
enum UsenetPreparation {
    @TaskLocal static var isAhead = false
}
