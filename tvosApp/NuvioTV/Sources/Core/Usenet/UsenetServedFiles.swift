import Foundation

/// A file of a release served beside the played one, at its own path of the stream server: a
/// subtitle posted with the video.
enum UsenetServedFile: Sendable {
    /// A small file read whole the first time it's asked for, then kept.
    case whole(UsenetWholeFile)
}

/// A small file of a release (a subtitle) read whole when first asked for: its articles in
/// parallel, each decoded and put in its place, then kept in memory for the stream's life.
actor UsenetWholeFile {
    let name: String
    private let file: UsenetFile
    private let pool: UsenetConnectionPool
    private var data: Data?
    private var loading: Task<Data, Error>?

    /// Bigger than this is no subtitle: refused rather than read.
    static let maxEncodedBytes = 16 * 1024 * 1024

    init(name: String, file: UsenetFile, pool: UsenetConnectionPool) {
        self.name = name
        self.file = file
        self.pool = pool
    }

    func contents() async throws -> Data {
        if let data { return data }
        if let loading { return try await loading.value }
        let file = self.file
        let pool = self.pool
        let task = Task { try await Self.load(file, pool: pool) }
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
