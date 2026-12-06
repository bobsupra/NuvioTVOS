import Foundation

/// A file of a release served beside the played one, at its own path of the stream server: a
/// subtitle posted with the video, a file of its Blu-ray folder.
enum UsenetServedFile: Sendable {
    /// A small file read whole the first time it's asked for, then kept.
    case whole(UsenetWholeFile)
    /// A file read as it's played, through a session of its own (a disc's clip or playlist).
    case stream(UsenetServedStream)
}

/// A file of a Blu-ray folder streamed through its own session, made the first time the player
/// asks for it (the played clip's is the stream's own session).
actor UsenetServedStream {
    let name: String
    let length: Int64
    private let make: @Sendable () async throws -> UsenetStreamSession
    private var session: UsenetStreamSession?
    private var making: Task<UsenetStreamSession, Error>?

    init(name: String, length: Int64, make: @escaping @Sendable () async throws -> UsenetStreamSession) {
        self.name = name
        self.length = length
        self.make = make
    }

    init(name: String, length: Int64, session: UsenetStreamSession) {
        self.name = name
        self.length = length
        self.make = { session }
        self.session = session
    }

    func read(offset: Int64, maxLength: Int) async throws -> Data {
        try await ready().read(offset: offset, maxLength: maxLength, updatesPlayhead: true)
    }

    private func ready() async throws -> UsenetStreamSession {
        if let session { return session }
        if let making { return try await making.value }
        let make = self.make
        let task = Task { try await make() }
        making = task
        do {
            let made = try await task.value
            session = made
            making = nil
            return made
        } catch {
            making = nil
            throw error
        }
    }

    /// Stops the session it made (not one it was given).
    func stop(keeping kept: UsenetStreamSession?) async {
        making?.cancel()
        if let session, session !== kept { await session.stop() }
        session = nil
    }
}

/// A small file of a release (a subtitle, a disc's playlist) read whole when first asked for,
/// then kept in memory for the stream's life.
actor UsenetWholeFile {
    let name: String
    private let loader: @Sendable () async throws -> Data
    private var data: Data?
    private var loading: Task<Data, Error>?

    /// Bigger than this is no subtitle: refused rather than read.
    static let maxEncodedBytes = 16 * 1024 * 1024

    /// A file posted on its own: its articles in parallel, each decoded and put in its place.
    init(name: String, file: UsenetFile, pool: UsenetConnectionPool) {
        self.name = name
        self.loader = { try await Self.load(file, pool: pool) }
    }

    init(name: String, load: @escaping @Sendable () async throws -> Data) {
        self.name = name
        self.loader = load
    }

    func contents() async throws -> Data {
        if let data { return data }
        if let loading { return try await loading.value }
        let loader = self.loader
        let task = Task { try await loader() }
        loading = task
        do {
            let loaded = try await task.value
            data = loaded
            loading = nil
            return loaded
        } catch {
            loading = nil
            throw error
        }
    }

    /// The file's bytes: every article decoded and placed at its yEnc offset.
    static func load(_ file: UsenetFile, pool: UsenetConnectionPool) async throws -> Data {
        guard !file.segments.isEmpty, file.encodedBytes <= maxEncodedBytes else { throw UsenetError.noPlayableFile }
        let parts = try await withThrowingTaskGroup(of: UsenetYEncSegment.self, returning: [UsenetYEncSegment].self) { group in
            for segment in file.segments {
                group.addTask {
                    guard case .body(let body) = try await pool.fetch(messageID: segment.messageID, priority: .playback) else {
                        throw UsenetError.releaseIncomplete
                    }
                    return try UsenetYEnc.decode(body: body)
                }
            }
            var parts: [UsenetYEncSegment] = []
            for try await part in group { parts.append(part) }
            return parts
        }
        return assemble(parts)
    }

    /// Decoded parts put together at their offsets (a part posted twice lands on itself).
    static func assemble(_ parts: [UsenetYEncSegment]) -> Data {
        let total = parts.map { $0.fileOffset + $0.data.count }.max() ?? 0
        var out = Data(count: total)
        for part in parts.sorted(by: { $0.fileOffset < $1.fileOffset }) where !part.data.isEmpty {
            out.replaceSubrange(part.fileOffset..<(part.fileOffset + part.data.count), with: part.data)
        }
        return out
    }
}

/// The small files of a Blu-ray folder (playlists, clip indexes) read whole from the articles
/// they share: a folder's few hundred of them sit side by side in a few articles, so each article
/// is fetched once for all of them and the last few decoded ones are kept.
actor UsenetDiscArticles {
    private let pool: UsenetConnectionPool
    private var decoded: [String: UsenetYEncSegment] = [:]
    private var order: [String] = []
    private var loading: [String: Task<UsenetYEncSegment, Error>] = [:]
    static let kept = 8

    init(pool: UsenetConnectionPool) {
        self.pool = pool
    }

    /// The bytes of `source`: from its volumes' articles when they are equal parts, otherwise
    /// through a session of its own that is stopped once the file is read.
    func contents(of source: UsenetStreamSource) async throws -> Data {
        if let data = try await sharedContents(of: source) { return data }
        let session = UsenetStreamSession(source: source, pool: pool, profile: .lowMemory, diskReadAhead: nil)
        do {
            try await session.prepare()
            var out = Data()
            while Int64(out.count) < source.totalSize {
                let chunk = try await session.read(offset: Int64(out.count), maxLength: 256 * 1024, updatesPlayhead: false)
                guard !chunk.isEmpty else { break }
                out.append(chunk)
            }
            await session.stop()
            return out
        } catch {
            await session.stop()
            throw error
        }
    }

    /// The bytes of `source` put together from its volumes' articles, or nil when a volume's
    /// articles aren't equal parts (or the file is encrypted).
    func sharedContents(of source: UsenetStreamSource) async throws -> Data? {
        guard source.cipher == nil, source.firstArticles.count == source.volumes.count else { return nil }
        var out = Data()
        for extent in source.extents {
            guard extent.volume < source.volumes.count else { return nil }
            let segments = source.volumes[extent.volume].segments
            let head = source.firstArticles[extent.volume]
            let partSize = Int64(head.data.isEmpty ? (head.declaredPartSize ?? 0) : head.data.count)
            guard partSize > 0, head.fileOffset == 0 else { return nil }
            var offset = extent.offset
            let end = extent.offset + extent.length
            while offset < end {
                let index = Int(offset / partSize)
                guard index < segments.count else { return nil }
                let part = index == 0 && !head.data.isEmpty ? head : try await article(segments[index].messageID)
                let start = offset - Int64(part.fileOffset)
                guard Int64(part.fileOffset) == Int64(index) * partSize,
                      start >= 0, start < Int64(part.data.count) else { return nil }
                let take = min(Int64(part.data.count) - start, end - offset)
                out.append(part.data.subdata(in: Int(start)..<Int(start + take)))
                offset += take
            }
        }
        return out
    }

    private func article(_ messageID: String) async throws -> UsenetYEncSegment {
        if let part = decoded[messageID] { return part }
        if let task = loading[messageID] { return try await task.value }
        let pool = self.pool
        let task = Task {
            guard case .body(let body) = try await pool.fetch(messageID: messageID, priority: .playback) else {
                throw UsenetError.releaseIncomplete
            }
            return try UsenetYEnc.decode(body: body)
        }
        loading[messageID] = task
        defer { loading[messageID] = nil }
        let part = try await task.value
        if decoded[messageID] == nil {
            decoded[messageID] = part
            order.append(messageID)
            if order.count > Self.kept { decoded[order.removeFirst()] = nil }
        }
        return part
    }
}
