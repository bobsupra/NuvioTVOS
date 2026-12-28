import Foundation
import XCTest
@testable import AetherEngine

final class HLSLiveFinishedPlaylistJoinTests: XCTestCase {

    private final class StubOrigin: @unchecked Sendable {
        let port: UInt16
        private let listener: LoopbackListener
        private let playlistBody: Data
        private let segmentBody: Data
        private let lock = NSLock()
        private var _requestedPaths: [String] = []

        var requestedPaths: [String] {
            lock.withLock { _requestedPaths }
        }

        init?(playlist: String, segmentBody: Data = Data(repeating: 0x47, count: 188)) {
            self.playlistBody = Data(playlist.utf8)
            self.segmentBody = segmentBody
            guard let listener = LoopbackListener(backlog: 16) else { return nil }
            self.listener = listener
            self.port = listener.port
            listener.start { [weak self] fd in
                guard let self else { close(fd); return false }
                Thread.detachNewThread { [weak self] in self?.serve(fd) }
                return true
            }
        }

        func url(_ path: String) -> URL {
            URL(string: "http://127.0.0.1:\(port)\(path)")!
        }

        func stop() {
            listener.stop()
        }

        private func serve(_ fd: Int32) {
            defer { close(fd) }
            var req = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while req.range(of: Data("\r\n\r\n".utf8)) == nil {
                let n = read(fd, &buf, buf.count)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return }
                req.append(contentsOf: buf[0..<n])
            }
            guard let head = String(data: req, encoding: .utf8),
                  let first = head.components(separatedBy: "\r\n").first else { return }
            let path = first.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            lock.withLock { _requestedPaths.append(path) }
            let isPlaylist = path.hasSuffix(".m3u8")
            let body = isPlaylist ? playlistBody : segmentBody
            let contentType = isPlaylist ? "application/vnd.apple.mpegurl" : "video/mp2t"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            _ = resp.withCString { write(fd, $0, strlen($0)) }
            body.withUnsafeBytes { raw in
                guard let base = raw.baseAddress, raw.count > 0 else { return }
                var written = 0
                while written < raw.count {
                    let n = write(fd, base.advanced(by: written), raw.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }

    private func makeTSPacket() -> Data {
        var bytes = [UInt8](repeating: 0xFF, count: 188 * 2)
        bytes[0] = 0x47
        bytes[188] = 0x47
        return Data(bytes)
    }

    func testEngineIngestFlagsEndListPlaylistOnInitialJoinWithoutFetchingSegments() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:6.0,
        seg0.ts
        #EXTINF:6.0,
        seg1.ts
        #EXT-X-ENDLIST
        """
        let origin = try XCTUnwrap(StubOrigin(playlist: playlist, segmentBody: makeTSPacket()))
        defer { origin.stop() }

        let reader = HLSLiveIngestReader.engineIngest(
            playlistURL: origin.url("/recap.m3u8"),
            httpHeaders: [:],
            diagnosticContext: nil
        )
        defer { reader.invalidateTransport() }

        XCTAssertNil(reader.resolveSegmentFormatHint())
        XCTAssertTrue(reader.endedOnInitialJoin)
        var scratch = [UInt8](repeating: 0, count: 188)
        XCTAssertEqual(scratch.withUnsafeMutableBufferPointer { reader.read($0.baseAddress, size: Int32($0.count)) }, 0)
        XCTAssertEqual(origin.requestedPaths, ["/recap.m3u8"])
    }

    func testEngineIngestFlagsPlaylistTypeVODOnInitialJoin() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:6
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:6.0,
        seg0.ts
        """
        let origin = try XCTUnwrap(StubOrigin(playlist: playlist, segmentBody: makeTSPacket()))
        defer { origin.stop() }

        let reader = HLSLiveIngestReader.engineIngest(
            playlistURL: origin.url("/vod.m3u8"),
            httpHeaders: [:],
            diagnosticContext: nil
        )
        defer { reader.invalidateTransport() }

        XCTAssertNil(reader.resolveSegmentFormatHint())
        XCTAssertTrue(reader.endedOnInitialJoin)
        XCTAssertEqual(origin.requestedPaths, ["/vod.m3u8"])
    }

    func testEngineIngestContinuesForOpenLivePlaylist() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:6.0,
        seg0.ts
        """
        let origin = try XCTUnwrap(StubOrigin(playlist: playlist, segmentBody: makeTSPacket()))
        defer { origin.stop() }

        let reader = HLSLiveIngestReader.engineIngest(
            playlistURL: origin.url("/live.m3u8"),
            httpHeaders: [:],
            diagnosticContext: nil
        )
        defer { reader.invalidateTransport() }

        XCTAssertEqual(reader.resolveSegmentFormatHint(), "mpegts")
        XCTAssertFalse(reader.endedOnInitialJoin)
        XCTAssertTrue(origin.requestedPaths.contains("/seg0.ts"))
    }

    func testHostBuiltReaderKeepsPlayingEndListPlaylist() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:6.0,
        seg0.ts
        #EXT-X-ENDLIST
        """
        let origin = try XCTUnwrap(StubOrigin(playlist: playlist, segmentBody: makeTSPacket()))
        defer { origin.stop() }

        let reader = HLSLiveIngestReader(playlistURL: origin.url("/ended.m3u8"))
        defer { reader.invalidateTransport() }

        XCTAssertEqual(reader.resolveSegmentFormatHint(), "mpegts")
        XCTAssertFalse(reader.endedOnInitialJoin)
        XCTAssertTrue(origin.requestedPaths.contains("/seg0.ts"))
    }
}
