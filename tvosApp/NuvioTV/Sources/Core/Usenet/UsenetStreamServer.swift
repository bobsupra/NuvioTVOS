import Foundation
import Network

/// Local HTTP range server on 127.0.0.1 that hands the player bytes of one
/// Usenet file, the same way `TorrentStreamServer` does for torrents.
actor UsenetStreamServer {
    private let session: UsenetStreamSession
    private let fileName: String
    private let fileLength: Int64
    private let queue = DispatchQueue(label: "nuvio.usenet.stream.http")
    private var listener: NWListener?
    private var task: Task<Void, Never>?

    /// Files served beside the played one (its subtitles), by their path under `/usenet/<token>/`.
    private var served: [String: UsenetServedFile] = [:]

    /// The newest playback read: only it moves the read-ahead.
    private var playbackConnection: NWConnection?
    private var lastOffset: Int64 = -1

    private static let chunkBytes = 256 * 1024

    private(set) var port: UInt16 = 0
    /// Where the player started reading in its first `startupWindow` away from the head and the
    /// tail the session warms anyway (an MKV's Cues elsewhere, a resume point).
    private var startupReads: [Int64] = []
    private var startedAt: ContinuousClock.Instant?
    static let startupWindow: Duration = .seconds(30)
    nonisolated let token = UUID().uuidString
    nonisolated var path: String { "/usenet/\(token)/\(Self.safeName(fileName))" }
    /// Seek previews read here: the same bytes over the session's preview connection, without
    /// moving the read-ahead or taking over playback.
    nonisolated var previewPath: String { "/usenet/\(token)/preview/\(Self.safeName(fileName))" }
    var url: URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    init(session: UsenetStreamSession, fileName: String, fileLength: Int64) {
        self.session = session
        self.fileName = fileName
        self.fileLength = fileLength
    }

    func start() async throws -> URL {
        if let listener, listener.state == .ready { return url }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = false
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        let incoming = AsyncStream<NWConnection> { continuation in
            listener.newConnectionHandler = { continuation.yield($0) }
            continuation.onTermination = { _ in listener.cancel() }
        }
        let ready = await Self.bind(listener, on: queue)
        guard ready, let actual = listener.port?.rawValue else {
            listener.cancel()
            throw UsenetError.serverRejected(L10n.string("usenet_error_local_server", fallback: "Couldn't start the local stream."))
        }
        self.listener = listener
        self.port = actual
        startedAt = ContinuousClock.now
        usenetLog.notice("stream: listening on 127.0.0.1:\(actual)")
        task = Task { await self.acceptLoop(incoming) }
        return url
    }

    /// Serves `files` beside the played one, each at `/usenet/<token>/<its key>`.
    func serve(_ files: [String: UsenetServedFile]) {
        served = files
    }

    /// The URL of a served file's path (`subtitle/0.srt`).
    nonisolated func url(ofServed relativePath: String, port: UInt16) -> URL? {
        URL(string: "http://127.0.0.1:\(port)/usenet/\(token)/\(relativePath)")
    }

    func stop() {
        task?.cancel()
        task = nil
        listener?.cancel()
        listener = nil
        playbackConnection?.cancel()
        playbackConnection = nil
    }

    private nonisolated static func bind(_ listener: NWListener, on queue: DispatchQueue) async -> Bool {
        let gate = OnceGate<Bool>()
        return await withCheckedContinuation { continuation in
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
    }

    private func acceptLoop(_ incoming: AsyncStream<NWConnection>) async {
        await withDiscardingTaskGroup { group in
            for await connection in incoming {
                group.addTask { await self.serve(connection) }
            }
        }
    }

    private func serve(_ connection: NWConnection) async {
        defer { connection.cancel() }
        var buffer = Data()
        do {
            try await NetworkIO.start(connection, on: queue)
            while !Task.isCancelled {
                let (head, rest) = try await readRequestHead(connection, buffer: buffer)
                buffer = rest
                guard try await respond(to: head, on: connection) else { return }
            }
        } catch {
        }
    }

    private func readRequestHead(_ connection: NWConnection, buffer: Data) async throws -> (head: String, rest: Data) {
        var buffer = buffer
        let terminator = Data("\r\n\r\n".utf8)
        while true {
            if let end = buffer.range(of: terminator) {
                let head = String(data: buffer[..<end.lowerBound], encoding: .utf8) ?? ""
                return (head, Data(buffer[end.upperBound...]))
            }
            guard buffer.count < 64 * 1024 else { throw NetworkIO.Failure.closed }
            buffer.append(try await NetworkIO.receive(connection, atMost: 8192))
        }
    }

    /// Parsed `Range:` header: nil for a whole-file request.
    nonisolated static func parseRange(_ header: String?, fileLength: Int64) -> ClosedRange<Int64>?? {
        guard let header else { return .some(nil) }
        let spec = header.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "bytes=", with: "")
        let first = spec.split(separator: ",").first.map(String.init) ?? spec
        let parts = first.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        var start: Int64
        var end = fileLength - 1
        if parts[0].isEmpty {
            guard let suffix = Int64(parts[1]), suffix > 0 else { return nil }
            start = max(0, fileLength - suffix)
        } else {
            guard let value = Int64(parts[0]) else { return nil }
            start = value
            if let last = Int64(parts[1]) { end = min(last, fileLength - 1) }
        }
        start = max(0, start)
        guard start <= end, start < fileLength else { return nil }
        return .some(start...end)
    }

    private func respond(to request: String, on connection: NWConnection) async throws -> Bool {
        let lines = request.components(separatedBy: "\r\n")
        guard let first = lines.first else { return false }
        let parts = first.components(separatedBy: " ")
        let method = parts.first ?? "GET"
        let requested = parts.count > 1 ? String(parts[1].prefix { $0 != "?" && $0 != "#" }) : ""
        let isPreview = requested == previewPath
        let servedPrefix = "/usenet/\(token)/"
        if requested.hasPrefix(servedPrefix), let file = served[String(requested.dropFirst(servedPrefix.count))] {
            let rangeHeader = lines.first { $0.lowercased().hasPrefix("range:") }
                .map { String($0.dropFirst("range:".count)) }
            return try await respond(serving: file, method: method, rangeHeader: rangeHeader, on: connection)
        }
        guard requested == path || isPreview else {
            try await sendHead(connection, "404 Not Found", ["Content-Length": "0", "Connection": "close"])
            return false
        }

        let rangeHeader = lines.first { $0.lowercased().hasPrefix("range:") }
            .map { String($0.dropFirst("range:".count)) }
        guard let parsed = Self.parseRange(rangeHeader, fileLength: fileLength) else {
            try await sendHead(connection, "416 Range Not Satisfiable",
                               ["Content-Range": "bytes */\(fileLength)", "Connection": "close"])
            return false
        }
        let range = parsed ?? 0...(fileLength - 1)
        var headers = [
            "Content-Type": Self.mimeType(for: fileName),
            "Accept-Ranges": "bytes",
            "Content-Length": "\(range.upperBound - range.lowerBound + 1)",
            "Connection": "keep-alive",
        ]
        var status = "200 OK"
        if parsed != nil {
            status = "206 Partial Content"
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(fileLength)"
        }
        try await sendHead(connection, status, headers)
        guard method != "HEAD" else { return true }

        if isPreview {
            var position = range.lowerBound
            while position <= range.upperBound {
                try Task.checkCancellation()
                let wanted = Int(min(Int64(Self.chunkBytes), range.upperBound - position + 1))
                let chunk = try await session.previewRead(offset: position, maxLength: wanted)
                guard !chunk.isEmpty else { throw NetworkIO.Failure.closed }
                try await NetworkIO.send(connection, chunk)
                position += Int64(chunk.count)
            }
            return true
        }

        // The newest read takes over playback and moves the read-ahead; an
        // older one is served while the player still reads it but no longer
        // moves the read-ahead. It is never closed from here: closing it made
        // the player reconnect at the old position, which then took over again
        // (a seek bouncing between the old and the new spot).
        // Reads of the last 16 MB are index lookups (MKV Cues) next to playback,
        // so they never take over.
        let isTailRead = range.lowerBound >= max(0, fileLength - 16 * 1024 * 1024) && lastOffset >= 0
        noteStartupRead(range.lowerBound)
        if !isTailRead {
            playbackConnection = connection
            lastOffset = range.lowerBound
        }

        var position = range.lowerBound
        while position <= range.upperBound {
            try Task.checkCancellation()
            let wanted = Int(min(Int64(Self.chunkBytes), range.upperBound - position + 1))
            let isPlayback = !isTailRead && connection === playbackConnection
            let chunk = try await session.read(offset: position, maxLength: wanted, updatesPlayhead: isPlayback)
            guard !chunk.isEmpty else { throw NetworkIO.Failure.closed }
            try await NetworkIO.send(connection, chunk)
            position += Int64(chunk.count)
            if connection === playbackConnection { lastOffset = position }
        }
        return true
    }

    /// The player's reads at the start worth fetching right away next time: away from the
    /// head and the tail, a MB apart, at most `UsenetNZBCache.maxStartupReads`.
    func recordedStartupReads() -> [Int64] { startupReads }

    private func noteStartupRead(_ offset: Int64) {
        guard let startedAt, ContinuousClock.now - startedAt < Self.startupWindow,
              startupReads.count < UsenetNZBCache.maxStartupReads,
              offset >= 4 << 20, offset < fileLength - (16 << 20),
              !startupReads.contains(where: { abs($0 - offset) < 1 << 20 }) else { return }
        startupReads.append(offset)
    }

    /// A served file (a subtitle): read whole, then the asked range of it.
    private func respond(serving file: UsenetServedFile, method: String, rangeHeader: String?,
                         on connection: NWConnection) async throws -> Bool {
        let data: Data
        let name: String
        switch file {
        case .stream(let stream):
            return try await respond(streaming: stream, method: method, rangeHeader: rangeHeader, on: connection)
        case .whole(let whole):
            name = whole.name
            do {
                data = try await whole.contents()
            } catch {
                usenetLog.error("stream: \(name, privacy: .public) couldn't be read: \(error.localizedDescription, privacy: .public)")
                try await sendHead(connection, "404 Not Found", ["Content-Length": "0", "Connection": "close"])
                return false
            }
        }
        let length = Int64(data.count)
        guard length > 0, let parsed = Self.parseRange(rangeHeader, fileLength: length) else {
            try await sendHead(connection, "416 Range Not Satisfiable",
                               ["Content-Range": "bytes */\(length)", "Connection": "close"])
            return false
        }
        let range = parsed ?? 0...(length - 1)
        var headers = [
            "Content-Type": UsenetSubtitleFile.extensions.contains((name as NSString).pathExtension.lowercased())
                ? Self.subtitleMimeType(for: name) : "application/octet-stream",
            "Accept-Ranges": "bytes",
            "Content-Length": "\(range.upperBound - range.lowerBound + 1)",
            "Connection": "keep-alive",
        ]
        var status = "200 OK"
        if parsed != nil {
            status = "206 Partial Content"
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(length)"
        }
        try await sendHead(connection, status, headers)
        guard method != "HEAD" else { return true }
        try await NetworkIO.send(connection, data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound + 1)))
        return true
    }

    /// A file streamed through a session of its own (a disc's clip): the asked range, chunk by
    /// chunk as the session reads it.
    private func respond(streaming stream: UsenetServedStream, method: String, rangeHeader: String?,
                         on connection: NWConnection) async throws -> Bool {
        let length = stream.length
        guard length > 0, let parsed = Self.parseRange(rangeHeader, fileLength: length) else {
            try await sendHead(connection, "416 Range Not Satisfiable",
                               ["Content-Range": "bytes */\(length)", "Connection": "close"])
            return false
        }
        let range = parsed ?? 0...(length - 1)
        var headers = [
            "Content-Type": Self.mimeType(for: stream.name),
            "Accept-Ranges": "bytes",
            "Content-Length": "\(range.upperBound - range.lowerBound + 1)",
            "Connection": "keep-alive",
        ]
        var status = "200 OK"
        if parsed != nil {
            status = "206 Partial Content"
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(length)"
        }
        try await sendHead(connection, status, headers)
        guard method != "HEAD" else { return true }
        var position = range.lowerBound
        while position <= range.upperBound {
            try Task.checkCancellation()
            let wanted = Int(min(Int64(Self.chunkBytes), range.upperBound - position + 1))
            let chunk = try await stream.read(offset: position, maxLength: wanted)
            guard !chunk.isEmpty else { throw NetworkIO.Failure.closed }
            try await NetworkIO.send(connection, chunk)
            position += Int64(chunk.count)
        }
        return true
    }

    nonisolated static func subtitleMimeType(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "vtt": return "text/vtt"
        case "ass", "ssa": return "text/x-ssa"
        default: return "application/x-subrip"
        }
    }

    private func sendHead(_ connection: NWConnection, _ status: String, _ headers: [String: String]) async throws {
        var text = "HTTP/1.1 \(status)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) { text += "\(key): \(value)\r\n" }
        text += "\r\n"
        try await NetworkIO.send(connection, Data(text.utf8))
    }

    /// A playback URL of this server (loopback, `/usenet/…`). Players treat
    /// other loopback URLs as a local cache that is cheap to read anywhere;
    /// this one fetches articles for every read.
    nonisolated static func isStreamURL(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1"].contains(host) else { return false }
        return url.path.hasPrefix("/usenet/")
    }

    nonisolated static func mimeType(for name: String) -> String {
        TorrentStreamServer.mimeType(for: name)
    }

    /// The preview path of a stream URL (`/usenet/<token>/preview/<name>`), nil for anything else.
    /// A Blu-ray folder's address has none: it plays as a disc, which keeps a disc's previews.
    nonisolated static func previewURL(for url: URL) -> URL? {
        guard isStreamURL(url) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == "usenet", parts[2] != "preview",
              parts[2].lowercased() != "disc.bdmv" else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = "/usenet/\(parts[1])/preview/\(parts[2])"
        components?.query = nil
        return components?.url
    }

    /// A URL-safe file name, so players that sniff the extension see `.mkv`.
    nonisolated static func safeName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        let cleanExt = ext.allSatisfy { $0.isLetter || $0.isNumber } && !ext.isEmpty ? ext : "bin"
        return "video.\(cleanExt)"
    }
}
