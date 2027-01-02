import Foundation

/// What Nuvio fetches by itself for the phone's own playback: a release from Usenet or a torrent, next to the one stream
/// the television has. It gets a few connections of the same account, a small cache and files of its own, and is gone with
/// the video.
@MainActor
final class PhoneOwnSource {
    let url: URL
    /// For the pictures over the timeline and the search by sound, which read elsewhere than the playback. A torrent has
    /// none: what they ask for would come before what is played.
    let aside: URL?
    let subtitles: [NuvioSubtitle]
    private(set) var problem: String?
    /// Something ended it while it played.
    var onProblem: () -> Void = {}
    private let length: (Double) async -> Void
    private var end: (() async -> Void)?

    private init(url: URL, aside: URL?, subtitles: [NuvioSubtitle], length: @escaping (Double) async -> Void = { _ in }, end: @escaping () async -> Void) {
        self.url = url
        self.aside = aside
        self.subtitles = subtitles
        self.length = length
        self.end = end
    }

    func stop() { Task { await stopped() } }

    var isOver: Bool { end == nil }

    func stopped() async {
        let end = end
        self.end = nil
        await end?()
    }

    /// How much is read ahead goes by the minutes, not only by the bytes.
    func lasts(_ seconds: Double) { Task { await length(seconds) } }

    private func fails(_ text: String) {
        guard problem == nil, end != nil else { return }
        problem = text
        onProblem()
    }

    /// Reached by what is made before the source itself.
    private final class Link { weak var source: PhoneOwnSource? }

    // MARK: Usenet

    static func usenet(_ spec: UsenetStreamSpec) async throws -> PhoneOwnSource {
        let link = Link(), settings = (limit: UsenetSettings.speedLimitMbps(), depth: UsenetSettings.pipelineDepth())
        let manager = UsenetEngineManager.shared
        let lent = try await manager.lend(from: UsenetSettings.servers(for: spec)) {
            guard let source = link.source else { return }
            source.fails("The Apple TV plays from Usenet now, and your account allows only one connection.")
            await source.stopped()
        }
        var pool = UsenetConnectionPool(servers: lent.servers, speedLimitMbps: settings.limit, pipelineDepth: settings.depth)
        do {
            var found: UsenetStreamSource?, tries = 0
            while found == nil {
                tries += 1
                do { found = try await UsenetEngineManager.release(spec, pool: pool) } catch let error as UsenetError {
                    // The provider may still count the connections the television has just closed.
                    guard case .serverRejected = error, tries < 4 else { throw error }
                    await pool.shutdown()
                    try await Task.sleep(for: .seconds(1.5))
                    pool = UsenetConnectionPool(servers: lent.servers, speedLimitMbps: settings.limit, pipelineDepth: settings.depth)
                }
            }
            guard let release = found else { throw UsenetError.noPlayableFile }
            try Task.checkCancellation()
            let profile = UsenetSettings.profile() == .lowMemory ? UsenetMemoryProfile.lowMemory : .balanced
            let session = UsenetStreamSession(source: release, pool: pool, profile: profile) {
                Task { @MainActor in link.source?.fails(L10n.string("usenet_error_incomplete", fallback: "Parts of this release are missing on your Usenet servers.")) }
            }
            try await session.prepare()
            let server = UsenetStreamServer(session: session, fileName: release.name, fileLength: release.totalSize)
            do {
                let url = try await server.start()
                let files = UsenetEngineManager.servedSubtitles(release.subtitles, on: server, at: url, pool: pool)
                await server.serve(files.served)
                try Task.checkCancellation()
                let source = PhoneOwnSource(url: url, aside: UsenetStreamServer.previewURL(for: url), subtitles: files.list, length: { await session.setDuration($0) }) {
                    await server.stop()
                    await session.stop()
                    await manager.takeBack(lent.id)
                }
                link.source = source
                return source
            } catch {
                await server.stop()
                await session.stop()
                throw error
            }
        } catch {
            await pool.shutdown()
            await manager.takeBack(lent.id)
            throw error
        }
    }

    // MARK: P2P

    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("NuvioTorrentsBeside", isDirectory: true)

    static func torrent(_ torrent: DownloadItem.Torrent) async throws -> PhoneOwnSource {
        let manager = TorrentEngineManager.shared, folder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // What a Nuvio that was closed meanwhile left.
        if manager.beside == 0 { try? FileManager.default.removeItem(at: Self.folder) }
        manager.beside += 1
        await DownloadManager.shared.makeWay(for: .torrent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let made = try await TorrentSession.start(
                infoHash: torrent.infoHash, fileIdx: torrent.fileIdx, trackers: torrent.trackers, maxPeers: TorrentSettings.defaultMaxPeers / 2, filename: torrent.filename, in: folder)
            return PhoneOwnSource(url: made.streamURL, aside: nil, subtitles: []) {
                await made.session.stop()
                try? FileManager.default.removeItem(at: folder)
                manager.beside -= 1
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            manager.beside -= 1
            throw error
        }
    }
}
