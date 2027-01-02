import Foundation
import Testing
@testable import AetherEngine

/// The read-only copy of the session for a second screen: it hands out what the player's own requests brought into the
/// cache, and never moves the producer.
struct HLSLocalServerSecondScreenTests {
    private final class Restarts: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Int] = []
        func add(_ index: Int) { lock.withLock { all.append(index) } }
        var count: Int { lock.withLock { all.count } }
    }

    private func provider(_ cache: SegmentCache, isLive: Bool = false, restarts: Restarts = Restarts()) -> VideoSegmentProvider {
        VideoSegmentProvider(
            cache: cache,
            segments: (0..<60).map { HLSVideoEngine.Segment(startPts: Int64($0) * 4000, endPts: Int64($0 + 1) * 4000, startSeconds: Double($0) * 4, durationSeconds: 4) },
            codecsString: "hvc1", supplementalCodecs: nil, resolution: (1920, 1080), videoRange: .sdr, frameRate: 24, hdcpLevel: nil,
            sourceBitrate: 8_000_000, isLive: isLive,
            restartHandler: { restarts.add($0); return .restarted(at: $0) }, restartActivity: { false },
            repositionWaitSlice: 0.05, repositionRideCapSeconds: 1)
    }

    private func get(_ server: HLSLocalServer, _ path: String) async throws -> (status: Int, body: Data) {
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
        let (body, response) = try await URLSession.shared.data(from: url)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, body)
    }

    @Test("The place somebody joins at stands in the playlist, and nothing else does")
    func startInPlaylist() {
        let text = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:4,\nseg0.mp4\n"
        #expect(HLSLocalServer.secondScreenPlaylist(text, query: "at=61.5")
                == "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-START:TIME-OFFSET=61.500,PRECISE=YES\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:4,\nseg0.mp4\n")
        for query in ["", "at=", "at=x", "at=-4", "at=nan", "at=inf", "to=5"] {
            #expect(HLSLocalServer.secondScreenPlaylist(text, query: query) == text, "\(query)")
        }
    }

    @Test("Segments in the cache are handed out, unknown ones and a missing token are refused")
    func servesWhatIsThere() async throws {
        let cache = SegmentCache(forwardWindow: 10, backwardWindow: 10)
        defer { cache.close() }
        let segment = Data(repeating: 0xAB, count: 4096)
        _ = cache.store(index: 3, data: segment)
        // The server only borrows it.
        let source = provider(cache)
        defer { withExtendedLifetime(source) {} }
        let server = HLSLocalServer(provider: source)
        try server.start()
        defer { server.stop() }

        let playlist = try await get(server, "/\(server.pathToken)/watch/media.m3u8?at=13")
        #expect(playlist.status == 200)
        #expect(String(decoding: playlist.body, as: UTF8.self).contains("TIME-OFFSET=13.000"))
        let there = try await get(server, "/\(server.pathToken)/watch/seg3.mp4")
        #expect(there.status == 200)
        #expect(there.body == segment)
        for path in ["seg60.mp4", "seg-1.mp4", "segx.mp4", "init7.mp4", "other"] {
            #expect(try await get(server, "/\(server.pathToken)/watch/\(path)").status == 404, "\(path)")
        }
        #expect(try await get(server, "/watch/seg3.mp4").status == 404)
    }

    @Test("Somebody who joins a moment before the first segment there is begins at that one")
    func joinsWhereSomethingIs() async throws {
        let cache = SegmentCache(forwardWindow: 10, backwardWindow: 10)
        defer { cache.close() }
        let source = provider(cache)
        #expect(source.residentStart(near: 79.9) == 79.9)
        _ = cache.store(index: 20, data: Data(repeating: 1, count: 16))
        #expect(abs(source.residentStart(near: 79.9) - 80) < 0.02)
        #expect(source.residentStart(near: 79.9) > 80)
        #expect(source.residentStart(near: 81) == 81)
        // Far off: the player is on its way there and brings the segments itself.
        #expect(source.residentStart(near: 40) == 40)
        #expect(source.residentStart(near: 9999) == 9999)

        let server = HLSLocalServer(provider: source)
        try server.start()
        defer { server.stop() }
        let playlist = try await get(server, "/\(server.pathToken)/watch/media.m3u8?at=79.90")
        #expect(String(decoding: playlist.body, as: UTF8.self).contains("TIME-OFFSET=80.010"))
    }

    @Test("A segment that isn't there yet is waited for, and the producer stays where it is")
    func waitsWithoutMovingTheProducer() async throws {
        let cache = SegmentCache(forwardWindow: 10, backwardWindow: 10)
        defer { cache.close() }
        let restarts = Restarts(), segment = Data(repeating: 0xCD, count: 2048)
        // The server only borrows it.
        let source = provider(cache, restarts: restarts)
        defer { withExtendedLifetime(source) {} }
        let server = HLSLocalServer(provider: source)
        try server.start()
        defer { server.stop() }

        async let answer = get(server, "/\(server.pathToken)/watch/seg2.mp4")
        try await Task.sleep(for: .milliseconds(700))
        _ = cache.store(index: 2, data: segment)
        let got = try await answer
        #expect(got.status == 200)
        #expect(got.body == segment)
        #expect(restarts.count == 0)
    }

    @Test("Where the second screen is the session's only one, the producer goes where it asks")
    func drivesItsOwnSession() async throws {
        let cache = SegmentCache(forwardWindow: 4, backwardWindow: 10)
        defer { cache.close() }
        let restarts = Restarts(), segment = Data(repeating: 0xEF, count: 1024)
        // The server only borrows it.
        let source = provider(cache, restarts: restarts)
        defer { withExtendedLifetime(source) {} }
        let server = HLSLocalServer(provider: source)
        server.secondScreenDrives = true
        #expect(server.secondScreenRoute("/watch/seg30.mp4") == "/seg30.mp4")
        #expect(server.secondScreenRoute("/watch/media.m3u8") == "/watch/media.m3u8")
        #expect(server.secondScreenRoute("/seg30.mp4") == "/seg30.mp4")
        try server.start()
        defer { server.stop() }

        #expect(try await get(server, "/\(server.pathToken)/watch/media.m3u8?at=121").status == 200)
        async let answer = get(server, "/\(server.pathToken)/watch/seg30.mp4")
        for _ in 0..<40 where restarts.count == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(restarts.count > 0)
        _ = cache.store(index: 30, data: segment)
        let got = try await answer
        #expect(got.status == 200)
        #expect(got.body == segment)
    }

    @Test("A seek of the player is told from playing on, pausing and waiting")
    func seekOfThePlayer() {
        func isSeek(_ from: Double, _ to: Double, after: Double, rate: Double = 1) -> Bool {
            SecondScreenCopy.isSeek(from: (from, rate, 100), to: to, at: 100 + after)
        }
        #expect(!isSeek(60, 61, after: 1))
        #expect(!isSeek(60, 60, after: 1, rate: 0))
        #expect(!isSeek(60, 60.9, after: 1, rate: 0))
        #expect(!isSeek(60, 62, after: 1, rate: 2))
        // Nobody asked for a while.
        #expect(!isSeek(60, 360, after: 300))
        #expect(!isSeek(60, 75, after: 300))
        #expect(isSeek(60, 75, after: 1))
        #expect(isSeek(60, 45, after: 1))
    }

    @Test("A live channel is shown too, and its playlist promises nothing that has to be waited for")
    func sharesLive() async throws {
        let cache = SegmentCache(forwardWindow: 10, backwardWindow: 10)
        defer { cache.close() }
        // The server only borrows it.
        let source = provider(cache, isLive: true)
        defer { withExtendedLifetime(source) {} }
        let server = HLSLocalServer(provider: source)
        try server.start()
        defer { server.stop() }
        let answer = try await get(server, "/\(server.pathToken)/watch/media.m3u8")
        #expect(answer.status == 200)
        let text = String(decoding: answer.body, as: UTF8.self)
        #expect(text.hasPrefix("#EXTM3U"))
        #expect(!text.contains("#EXT-X-ENDLIST"))
        #expect(HLSLocalServer.secondScreenLivePlaylist("#EXTM3U\n#EXT-X-SERVER-CONTROL:CAN-BLOCK-RELOAD=YES\n#EXTINF:2,\nseg1.mp4\n") == "#EXTM3U\n#EXTINF:2,\nseg1.mp4\n")
    }
}
