import Foundation

/// What a `DownloadItem` that is a TV programme has beyond a film.
struct Recording: Codable, Equatable, Sendable {
    /// What came over one connection. The last one grows until it drops.
    struct Part: Codable, Equatable, Sendable {
        let file: String
        var size: Int64
    }

    let channel: String
    let start: Date
    let end: Date
    /// Taken while it is on. Otherwise the provider's archive has it as one file afterwards.
    let isLive: Bool
    /// When tvOS is asked to begin.
    var begin: Date
    var parts: [Part] = []
    /// The parts have the size they came in.
    var isComplete = false
    var tries = 0

    /// Programmes rarely keep to the minute.
    static let early: TimeInterval = 60, late: TimeInterval = 120
    /// What providers need to put a programme into the archive.
    static let archiveDelay: TimeInterval = 5 * 60

    /// When a live recording ends.
    var finish: Date { end.addingTimeInterval(Self.late) }
    /// An alarm may ring a moment too soon.
    var isOver: Bool { finish.timeIntervalSinceNow < 5 }

    /// When Nuvio wants to be woken for a live recording: soon after the start and some ten times
    /// on the way to look after its parts (`RecordingFiles.keep`), then to end it.
    var alarms: [Date] {
        let first = begin.addingTimeInterval(120), length = finish.timeIntervalSince(first)
        guard length > 120 else { return [finish] }
        let count = max(1, min(10, Int(length / 600)))
        return (0..<count).map { first.addingTimeInterval(length / Double(count) * Double($0)) } + [finish]
    }

    /// 8 Mbit/s, a good HD channel.
    var expectedSize: Int64 {
        let seconds = isLive ? finish.timeIntervalSince(begin) : end.timeIntervalSince(start)
        return Int64(max(0, seconds)) * 1_000_000
    }

    /// The same as for watching it from the archive, so both share the position.
    static func metaID(channelID: String, start: Date) -> String { "catchup:\(channelID):\(Int(start.timeIntervalSince1970))" }

    static func filename(title: String, channel: String, start: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm"
        return "\(title) - \(channel) \(format.string(from: start)).ts"
    }
}

/// How a programme can be recorded by tvOS alone, with Nuvio closed: that takes one plain file
/// or one endless stream, not a playlist of pieces (HLS).
enum RecordingPlan {
    enum Refusal: Error, Equatable { case over, hls, onlyWhileOn }

    /// `stream` is the channel's link, or nil when there is one only while the programme is on.
    static func make(
        _ programme: IPTVProgramme, channel: String, stream: URL?, isXtream: Bool, catchup: IPTVCatchupInfo?,
        credentials: IPTVXtreamCredentials?, now: Date = Date()
    ) -> Result<(url: URL, recording: Recording), Refusal> {
        let fromArchive = max(now, programme.end.addingTimeInterval(Recording.archiveDelay))
        if let stream, let catchup, IPTVCatchupURLBuilder.isProgrammeEligible(programme, catchup: catchup, now: fromArchive),
           let url = archiveFile(programme, stream: stream, catchup: catchup, credentials: credentials, now: fromArchive) {
            return .success((url, Recording(channel: channel, start: programme.start, end: programme.end, isLive: false, begin: fromArchive)))
        }
        guard programme.end > now else { return .failure(.over) }
        guard let stream else { return .failure(.onlyWhileOn) }
        guard let url = endless(stream, isXtream: isXtream) else { return .failure(.hls) }
        let begin = max(now, programme.start.addingTimeInterval(-Recording.early))
        return .success((url, Recording(channel: channel, start: programme.start, end: programme.end, isLive: true, begin: begin)))
    }

    /// The archive's link when it is one file with an end. Some archives only start a stream in the past.
    static func archiveFile(
        _ programme: IPTVProgramme, stream: URL, catchup: IPTVCatchupInfo, credentials: IPTVXtreamCredentials?, now: Date
    ) -> URL? {
        var credentials = credentials
        credentials?.output = .mpegTS
        let hasEnd: Bool
        switch catchup.mode {
        case .xtream where credentials != nil: hasEnd = true
        case .flussonic: hasEnd = stream.path.lowercased().hasSuffix(".ts")
        case .shift: hasEnd = false
        case .xtream, .defaultMode, .append, .custom:
            hasEnd = ["duration}", "{duration:", "end}", "{eH}"].contains { catchup.sourceTemplate?.contains($0) == true }
        }
        guard hasEnd, let url = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: stream, catchup: catchup, programme: programme, xtreamCredentials: credentials, now: now
        ), isWeb(url), !PlaybackBackendPolicy.isHLS(url.absoluteString) else { return nil }
        // Without the channel's number it falls back to a stream in the past.
        return catchup.mode == .xtream && credentials != nil && !url.path.contains("/timeshift/") ? nil : url
    }

    /// The channel as one stream. Xtream servers have every channel in both forms.
    static func endless(_ stream: URL, isXtream: Bool) -> URL? {
        guard isWeb(stream) else { return nil }
        let name = stream.deletingPathExtension().lastPathComponent
        let looksXtream = stream.path.hasPrefix("/live/") && stream.pathComponents.count == 5 && !name.isEmpty && name.allSatisfy(\.isNumber)
        let url = isXtream || looksXtream ? IPTVTransportPreference.mpegTS.resolvedStreamURL(from: stream) : stream
        return PlaybackBackendPolicy.isHLS(url.absoluteString) || url.pathExtension.lowercased() == "mpd" ? nil : url
    }

    private static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }
}

/// The background sessions of recordings. Each has its own: tvOS wakes Nuvio once everything in
/// a session is done, and a film must not wait for tomorrow's programme.
enum RecordingSession {
    static let prefix = "com.nuvio.tv.recording."
    private static let alarmPrefix = prefix + "alarm."

    static func stream(_ id: String) -> String { prefix + id }
    /// A few bytes asked for at a given time: tvOS has no other way to wake an app then.
    static func alarm(_ number: Int, _ id: String) -> String { "\(alarmPrefix)\(number).\(id)" }
    static func isAlarm(_ session: String?) -> Bool { session?.hasPrefix(alarmPrefix) == true }
    static func isStream(_ session: String?) -> Bool { session?.hasPrefix(prefix) == true && !isAlarm(session) }

    /// What Apple TVs ask themselves to see whether they are online.
    static let alarmURL = URL(string: "http://captive.apple.com/hotspot-detect.html")!
}

/// The files of live recordings.
enum RecordingFiles {
    /// Where tvOS keeps what a background session is downloading. Apple doesn't document it.
    static var unfinished: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.apple.nsurlsessiond/Downloads/\(Bundle.main.bundleIdentifier ?? "")", isDirectory: true)
    }

    /// Gives the file a running task writes a second name. tvOS deletes its own when the task is
    /// cancelled, which is the only way to end a channel, and also when the line goes silent: it
    /// then asks again by itself and begins a new file. nil when `parts` has it already.
    static func keep(received: Int64, as name: String, unless parts: [Recording.Part], from folder: URL = unfinished) -> Recording.Part? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // Films and other recordings are there too, and only the size tells them apart.
        let nearest = files.map { (file: $0, distance: abs(size(of: $0) - received)) }
            .filter { isTransportStream($0.file) }
            .min { $0.distance < $1.distance }
        guard received > 0, let nearest, nearest.distance <= max(32 * 1024 * 1024, received / 50),
              !has(nearest.file, in: parts) else { return nil }
        let target = DownloadFiles.url(name)
        try? FileManager.default.removeItem(at: target)
        do { try FileManager.default.linkItem(at: nearest.file, to: target) } catch {
            downloadLog.error("the recording was not kept: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return Recording.Part(file: name, size: size(of: target))
    }

    /// Whether one of the parts is this file under another name.
    static func has(_ file: URL, in parts: [Recording.Part]) -> Bool {
        guard let number = number(of: file) else { return false }
        return parts.contains { Self.number(of: DownloadFiles.url($0.file)) == number }
    }

    private static func number(of file: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.systemFileNumber] as? NSNumber)?.intValue
    }

    /// The parts as large as they are now.
    static func measured(_ parts: [Recording.Part]) -> [Recording.Part] {
        parts.map { Recording.Part(file: $0.file, size: size(of: DownloadFiles.url($0.file))) }.filter { $0.size > 0 }
    }

    /// Makes one file of the parts. May be called again after it was interrupted.
    static func join(_ parts: [Recording.Part], into name: String, free: Int64? = nil) throws -> Int64 {
        let target = DownloadFiles.url(name)
        let more = parts.dropFirst().reduce(0) { $0 + $1.size }
        // It may have some of the others already.
        if more > 0, let first = parts.first, let file = try? FileHandle(forUpdating: DownloadFiles.url(first.file)) {
            try file.truncate(atOffset: UInt64(first.size))
            try file.close()
        }
        // They are there twice for a while. Without the room for it the longest has to do.
        let room = free ?? DownloadFiles.free()
        let fits = room <= 0 || room > more + 256 * 1024 * 1024
        guard let first = fits ? parts.first : parts.max(by: { $0.size < $1.size }) else { return DownloadFiles.exists(name) ? size(of: target) : 0 }
        let base = DownloadFiles.url(first.file)
        guard FileManager.default.fileExists(atPath: base.path) else { return DownloadFiles.exists(name) ? size(of: target) : 0 }
        if fits, more > 0 {
            let output = try FileHandle(forUpdating: base)
            defer { try? output.close() }
            for part in parts.dropFirst() {
                do { try append(DownloadFiles.url(part.file), to: output) } catch {
                    downloadLog.error("a part of the recording was not added: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: base, to: target)
        for part in parts where part.file != first.file { try? FileManager.default.removeItem(at: DownloadFiles.url(part.file)) }
        return size(of: target)
    }

    private static func append(_ file: URL, to output: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: file), chunk = 4 * 1024 * 1024
        defer { try? input.close() }
        let end = try output.seekToEnd()
        try output.seek(toOffset: end > UInt64(chunk) ? end - UInt64(chunk) : 0)
        let last = try output.readToEnd() ?? Data()
        let clock = TransportClock(before: last, after: try input.read(upToCount: chunk) ?? Data())
        try input.seek(toOffset: 0)
        // The line may have dropped in the middle of a packet.
        if let clock { try output.truncate(atOffset: end - UInt64(last.count - clock.whole)) }
        try output.seekToEnd()
        var rest = Data()
        while try autoreleasepool(invoking: {
            guard let read = try input.read(upToCount: chunk), !read.isEmpty else { return false }
            guard let clock else {
                try output.write(contentsOf: read)
                return true
            }
            var data = rest + read
            let done = clock.move(&data)
            try output.write(contentsOf: data.prefix(done))
            rest = Data(data.dropFirst(done))
            return true
        }) {}
    }

    static func size(of file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Channels come in packets of 188 bytes that each begin with 0x47.
    private static func isTransportStream(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 189), head.count == 189 else { return false }
        return head[head.startIndex] == 0x47 && head[head.startIndex + 188] == 0x47
    }
}
