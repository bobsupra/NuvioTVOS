import Foundation

/// The running session for another screen: the same segments, read next to the playback.
///
/// The ordinary routes drive the session: a segment asked for there is where the producer goes next. These only read
/// what the player's own requests brought into the cache, so a second screen can never move the producer, and one that
/// runs ahead waits here for the session to get there.
extension HLSLocalServer {
    static let secondScreenPrefix = "/watch/"

    /// A player gives up on a request that stays silent for about 3.5 s.
    private static let secondScreenHeaderAfterSeconds: TimeInterval = 2
    private static let secondScreenWaitSeconds: TimeInterval = 50

    /// The segments themselves come over the ordinary routes when the second screen is the session's only one, and the
    /// playlist of a live source too: it waits there for the segment a player asks for ahead.
    func secondScreenRoute(_ path: String, isLive: Bool = false) -> String {
        guard secondScreenDrives, path.hasPrefix(Self.secondScreenPrefix), path.hasSuffix(".mp4") || isLive else { return path }
        return "/" + path.dropFirst(Self.secondScreenPrefix.count)
    }

    func serveSecondScreen(_ path: String, query: String, fd: Int32, provider: VideoSegmentProvider?,
                           sendFile: (URL) -> Bool) -> Bool {
        guard let provider else {
            return send404(fd: fd, path: path, reason: "nothing for a second screen")
        }
        let name = path.dropFirst(Self.secondScreenPrefix.count)
        if name == "media.m3u8", provider.playlistType == .live {
            let body = Self.secondScreenLivePlaylist(Self.buildMediaPlaylistText(provider: provider))
            return send200(fd: fd, path: path, data: Data(body.utf8), contentType: "application/vnd.apple.mpegurl")
        }
        if name == "media.m3u8" {
            if secondScreenDrives { onSecondScreenJoins?() }
            let body = Self.secondScreenPlaylist(Self.buildMediaPlaylistText(provider: provider), query: query,
                                                 start: secondScreenDrives ? { $0 } : provider.residentStart)
            return send200(fd: fd, path: path, data: Data(body.utf8), contentType: "application/vnd.apple.mpegurl")
        }
        guard name.hasSuffix(".mp4") else { return send404(fd: fd, path: path, reason: "unknown path") }
        if name.hasPrefix("init") {
            let version = name.dropFirst(4).dropLast(4)
            guard let version = version.isEmpty ? 0 : Int(version), let data = provider.residentInit(versionID: version) else {
                return send404(fd: fd, path: path, reason: "no such init")
            }
            return send200(fd: fd, path: path, data: data, contentType: "video/mp4")
        }
        guard name.hasPrefix("seg"), let index = Int(name.dropFirst(3).dropLast(4)), index >= 0, index < provider.segmentCount else {
            return send404(fd: fd, path: path, reason: "no such segment")
        }
        if let url = provider.residentSegmentURL(at: index) { return sendFile(url) }

        let asked = ProcessInfo.processInfo.systemUptime
        var hasHeader = false
        while true {
            if provider.awaitResidentSegment(at: index, timeout: 0.5) {
                guard hasHeader else { return provider.residentSegmentURL(at: index).map(sendFile) ?? false }
                guard let data = provider.residentSegment(at: index) else { return false }
                return sendChunkedBody(fd: fd, path: path, data: data)
            }
            let waited = ProcessInfo.processInfo.systemUptime - asked
            // Closed without the last chunk, so that the player asks again instead of taking it for an empty segment.
            guard waited < Self.secondScreenWaitSeconds, isServing, Self.isSocketConnected(fd: fd) else { return false }
            if !hasHeader, waited > Self.secondScreenHeaderAfterSeconds {
                hasHeader = true
                guard writeAll(fd: fd, data: Self.chunkedResponseHeader(contentType: "video/mp4"), path: "\(path) [early header]") else { return false }
            }
            // The wait above ends at once when the session is closing.
            usleep(50_000)
        }
    }

    /// Nothing waits here for a segment that isn't cut yet, so the playlist must not promise it. The player asks again by itself.
    static func secondScreenLivePlaylist(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("#EXT-X-SERVER-CONTROL") }.joined(separator: "\n")
    }

    /// `?at=<seconds>`: a player loads the first segment it is to play before anything else, and the one at the head of
    /// the title is long gone from the cache by the time somebody joins.
    static func secondScreenPlaylist(_ text: String, query: String, start: (Double) -> Double = { $0 }) -> String {
        guard let value = query.split(separator: "&").first(where: { $0.hasPrefix("at=") })?.dropFirst(3), let at = Double(value), at.isFinite, at >= 0,
              let line = text.range(of: "#EXT-X-MEDIA-SEQUENCE") else { return text }
        return text.replacingCharacters(in: line.lowerBound..<line.lowerBound, with: "#EXT-X-START:TIME-OFFSET=\(String(format: "%.3f", start(at))),PRECISE=YES\n")
    }
}

extension VideoSegmentProvider {
    /// What is on disk now. Nothing here counts as a request of the player.
    func residentSegmentURL(at index: Int) -> URL? { cache.peekURL(index: index) }
    func residentSegment(at index: Int) -> Data? { cache.peek(index: index) }
    func residentInit(versionID: Int) -> Data? { cache.initData(versionID: versionID) }
    func awaitResidentSegment(at index: Int, timeout: TimeInterval) -> Bool { cache.awaitSegment(index: index, timeout: timeout) }
}
