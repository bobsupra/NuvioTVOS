import XCTest
import UIKit
import Network
@testable import NuvioTV

/// Loopback HTTP origin that serves one body per path (404 otherwise) and records every request.
private final class RecordingHTTPServer: @unchecked Sendable {
    struct Request {
        let path: String
        let headers: [String: String]
    }

    private let routes: [String: Data]
    private let heldPaths: Set<String>
    private let unsizedPaths: Set<String>
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var answered: [String] = []
    private var held: [() -> Void] = []
    private var listener: NWListener?

    /// A request to one of `heldPaths` gets its answer only once `releaseHeldResponses()` is called.
    /// One of `unsizedPaths` is answered without Content-Length: its body ends with the connection.
    init(routes: [String: Data], holding heldPaths: Set<String> = [], unsized unsizedPaths: Set<String> = []) {
        self.routes = routes
        self.heldPaths = heldPaths
        self.unsizedPaths = unsizedPaths
    }

    var requests: [Request] { lock.withLock { recorded } }
    /// Paths whose response was written to the socket, in order.
    var answeredPaths: [String] { lock.withLock { answered } }

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.receive(on: connection, buffer: Data())
        }
        listener.start(queue: .global())
        let deadline = Date().addingTimeInterval(5)
        // The port reads 0 until the listener is bound.
        while (listener.port?.rawValue ?? 0) == 0, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        return try XCTUnwrap(listener.port.map(\.rawValue).flatMap { $0 == 0 ? nil : $0 })
    }

    func stop() {
        listener?.cancel()
        releaseHeldResponses()
    }

    func releaseHeldResponses() {
        let pending = lock.withLock {
            defer { held = [] }
            return held
        }
        pending.forEach { $0() }
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data, !data.isEmpty else { return connection.cancel() }
            let buffer = buffer + data
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                return self.receive(on: connection, buffer: buffer)
            }
            self.respond(to: String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
        }

        var status = "404 Not Found"
        var extra = ""
        var payload = Data()
        if let body = routes[path] {
            status = "200 OK"
            payload = body
            if let range = headers["range"], range.hasPrefix("bytes=") {
                let bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
                let start = bounds.first.flatMap { Int($0) } ?? 0
                let end = min(bounds.count > 1 ? Int(bounds[1]) ?? body.count - 1 : body.count - 1, body.count - 1)
                if start > end {
                    status = "416 Range Not Satisfiable"
                    extra = "Content-Range: bytes */\(body.count)\r\n"
                    payload = Data()
                } else {
                    status = "206 Partial Content"
                    extra = "Content-Range: bytes \(start)-\(end)/\(body.count)\r\n"
                    payload = body.subdata(in: start..<(end + 1))
                }
            }
        }
        let length = unsizedPaths.contains(path) ? "" : "Content-Length: \(payload.count)\r\n"
        let response = Data("HTTP/1.1 \(status)\r\n\(extra)Accept-Ranges: bytes\r\n\(length)Connection: close\r\n\r\n".utf8) + payload
        let send = { [weak self] in
            connection.send(content: response, completion: .contentProcessed { _ in
                self?.lock.withLock { self?.answered.append(path) }
                connection.cancel()
            })
        }
        let holds = lock.withLock {
            recorded.append(Request(path: path, headers: headers))
            if heldPaths.contains(path) { held.append(send) }
            return heldPaths.contains(path)
        }
        if !holds { send() }
    }
}

/// The source's HTTP headers (a Plex token, an add-on's Authorization or Cookie) belong to the
/// source's origin: an external subtitle fetched from another host must not receive them.
@MainActor
final class MPVSubtitleHeaderOriginTests: XCTestCase {
    private let sourceHeaders = ["Authorization": "Bearer source-secret", "X-Plex-Token": "plex-secret"]
    private let video = Data(base64Encoded: MPVLiveStreamStartupTests.fixture, options: .ignoreUnknownCharacters) ?? Data()
    private let cues = Data("1\n00:00:00,000 --> 00:00:05,000\nHello\n".utf8)
    private let webVTT = Data("WEBVTT\n\n00:00.000 --> 00:05.000\nHello\n".utf8)

    private func makePlayer() -> (MPVPlayerViewController, UIWindow) {
        let controller = MPVPlayerViewController()
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return (controller, window)
    }

    private func dispose(_ controller: MPVPlayerViewController, _ window: UIWindow, _ servers: RecordingHTTPServer...) {
        controller.destroyPlayer()
        window.isHidden = true
        window.rootViewController = nil
        servers.forEach { $0.stop() }
    }

    /// Generous: other jobs load this machine. Polls instead of sleeping a fixed time.
    private func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    private func loadedTrack(_ url: String, in controller: MPVPlayerViewController) -> PlaybackTrackInfo? {
        controller.updateState()
        return controller.subtitleTracks.first { $0.externalFilename == url }
    }

    /// The folders in which players keep the subtitles they fetched themselves.
    private func subtitleFolders() -> [URL] {
        let contents = try? FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil)
        return (contents ?? []).filter { $0.lastPathComponent.hasPrefix("nuvio-mpv-subtitles-") }
    }

    private func assertNoSourceHeader(in requests: [RecordingHTTPServer.Request], file: StaticString = #filePath, line: UInt = #line) {
        for request in requests {
            XCTAssertNil(request.headers["authorization"], "\(request.path) received the source's Authorization header", file: file, line: line)
            XCTAssertNil(request.headers["x-plex-token"], "\(request.path) received the source's X-Plex-Token header", file: file, line: line)
        }
    }

    func testCrossOriginSubtitlesAreShownWithoutSourceHeaders() async throws {
        let source = RecordingHTTPServer(routes: ["/video.mp4": video])
        let subtitleHost = RecordingHTTPServer(
            routes: ["/sub.srt": cues, "/other.vtt": webVTT, "/download": cues, "/second.srt": cues])
        let sourcePort = try await source.start()
        let subtitlePort = try await subtitleHost.start()
        let (controller, window) = makePlayer()
        defer { dispose(controller, window, source, subtitleHost) }

        let queued = "http://127.0.0.1:\(subtitlePort)/sub.srt"
        let extensionless = "http://127.0.0.1:\(subtitlePort)/download?id=1"
        let added = "http://127.0.0.1:\(subtitlePort)/other.vtt"
        let secondLine = "http://127.0.0.1:\(subtitlePort)/second.srt"
        let videoURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(sourcePort)/video.mp4"))
        controller.load(PlaybackLoadRequest(
            videoURL: videoURL,
            httpHeaders: sourceHeaders,
            externalSubtitles: [
                NuvioSubtitle(url: queued, language: "en", label: nil),
                NuvioSubtitle(url: extensionless, language: "fr", label: "French")
            ],
            autoplay: true
        ))

        // Queued at load: the tracks answer to the add-on's URLs, as the rest of the player expects.
        let queuedLoaded = await waitUntil {
            loadedTrack(queued, in: controller) != nil && loadedTrack(extensionless, in: controller) != nil
        }
        XCTAssertTrue(queuedLoaded, "The subtitles queued at load were not added: \(controller.subtitleTracks)")
        XCTAssertEqual(controller.subtitleTracks.count, 2)
        // A subtitle without a label keeps the name mpv gave it when it opened the URL itself.
        XCTAssertTrue(loadedTrack(queued, in: controller)?.title.hasPrefix("sub.srt") == true,
                      "Unexpected title: \(loadedTrack(queued, in: controller)?.title ?? "nil")")
        XCTAssertEqual(loadedTrack(queued, in: controller)?.lang, "en")

        // Added and selected during playback.
        controller.addSubtitle(NuvioSubtitle(url: added, language: "en", label: "English"), select: true)
        let selected = await waitUntil { loadedTrack(added, in: controller)?.selected == true }
        XCTAssertTrue(selected, "The subtitle added during playback was not selected: \(controller.subtitleTracks)")

        // Asking for a loaded subtitle as the second line selects it instead of adding it again.
        controller.addSecondarySubtitle(NuvioSubtitle(url: queued, language: "en", label: nil), select: true)
        let secondary = await waitUntil { loadedTrack(queued, in: controller)?.secondarySelected == true }
        XCTAssertTrue(secondary, "The loaded subtitle was not selected as the second line")
        XCTAssertEqual(controller.subtitleTracks.count, 3)
        // A second line that is not loaded yet takes the same road.
        controller.addSecondarySubtitle(NuvioSubtitle(url: secondLine, language: "en", label: nil), select: false)
        let secondLineLoaded = await waitUntil { loadedTrack(secondLine, in: controller) != nil }
        XCTAssertTrue(secondLineLoaded, "The second line was not added: \(controller.subtitleTracks)")

        XCTAssertEqual(source.requests.first?.headers["authorization"], "Bearer source-secret")
        XCTAssertEqual(Set(subtitleHost.requests.map(\.path)), ["/sub.srt", "/download", "/other.vtt", "/second.srt"])
        assertNoSourceHeader(in: subtitleHost.requests)

        // The copies are named after the format they were recognised as, in a folder of this player.
        let folders = subtitleFolders()
        XCTAssertEqual(folders.count, 1)
        let copies = try FileManager.default.contentsOfDirectory(at: try XCTUnwrap(folders.first), includingPropertiesForKeys: nil)
        XCTAssertEqual(copies.map(\.pathExtension).sorted(), ["srt", "srt", "srt", "vtt"])

        // They go with their source, and with the player.
        controller.load(PlaybackLoadRequest(
            videoURL: videoURL,
            httpHeaders: sourceHeaders,
            externalSubtitles: [NuvioSubtitle(url: queued, language: "en", label: nil)],
            autoplay: true
        ))
        let previousCopiesRemoved = await waitUntil {
            let copies = subtitleFolders().first.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }
            return (copies ?? []).count == 1 && loadedTrack(queued, in: controller) != nil
        }
        XCTAssertTrue(previousCopiesRemoved, "Loading another source kept the previous one's copies")
        controller.destroyPlayer()
        XCTAssertEqual(subtitleFolders(), [], "The player left its subtitle copies behind")
    }

    func testSameOriginSubtitleIsOpenedByMPVAndALocalOneStillLoads() async throws {
        let source = RecordingHTTPServer(routes: ["/video.mp4": video, "/library/streams/1.srt": cues])
        let port = try await source.start()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nuvio-mpv-origin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (controller, window) = makePlayer()
        defer {
            dispose(controller, window, source)
            try? FileManager.default.removeItem(at: directory)
        }

        // A Plex server's own subtitle streams need its token. A local file (an Auto Sync copy)
        // meets no host, but mpv gets it as a checked copy like any subtitle it does not open by URL.
        let sameOrigin = "http://127.0.0.1:\(port)/library/streams/1.srt"
        let local = directory.appendingPathComponent("synced.srt")
        try cues.write(to: local)
        controller.load(PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/video.mp4")),
            httpHeaders: sourceHeaders,
            externalSubtitles: [
                NuvioSubtitle(url: sameOrigin, language: "en", label: nil),
                NuvioSubtitle(url: local.absoluteString, language: "en", label: nil)
            ],
            autoplay: true
        ))

        let loaded = await waitUntil {
            loadedTrack(sameOrigin, in: controller) != nil && loadedTrack(local.absoluteString, in: controller) != nil
        }
        XCTAssertTrue(loaded, "The subtitles were not added: \(controller.subtitleTracks)")
        let request = try XCTUnwrap(source.requests.first { $0.path == "/library/streams/1.srt" })
        XCTAssertEqual(request.headers["authorization"], "Bearer source-secret")
        XCTAssertEqual(request.headers["x-plex-token"], "plex-secret")
        let copies = try FileManager.default.contentsOfDirectory(atPath: try XCTUnwrap(subtitleFolders().first).path)
        XCTAssertEqual(copies.count, 1, "Only the local subtitle is read by the player")
    }

    func testOriginIsTheOneTheHeadersWereSuppliedFor() async throws {
        // The cache proxy replaces videoURL with a loopback URL; the headers stay those of the original source.
        let proxy = RecordingHTTPServer(routes: ["/video.mp4": video, "/sub.srt": cues])
        let origin = RecordingHTTPServer(routes: ["/library/streams/1.srt": cues])
        let proxyPort = try await proxy.start()
        let originPort = try await origin.start()
        let (controller, window) = makePlayer()
        defer { dispose(controller, window, proxy, origin) }

        let onOrigin = "http://127.0.0.1:\(originPort)/library/streams/1.srt"
        let onProxy = "http://127.0.0.1:\(proxyPort)/sub.srt"
        var request = PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(proxyPort)/video.mp4")),
            httpHeaders: sourceHeaders,
            externalSubtitles: [
                NuvioSubtitle(url: onOrigin, language: "en", label: nil),
                NuvioSubtitle(url: onProxy, language: "en", label: nil)
            ],
            autoplay: true
        )
        request.httpHeaderSourceURL = URL(string: "http://127.0.0.1:\(originPort)/library/parts/1/file.mkv")
        controller.load(request)

        let loaded = await waitUntil {
            loadedTrack(onOrigin, in: controller) != nil && loadedTrack(onProxy, in: controller) != nil
        }
        XCTAssertTrue(loaded, "The subtitles were not added: \(controller.subtitleTracks)")
        XCTAssertEqual(origin.requests.first?.headers["authorization"], "Bearer source-secret")
        assertNoSourceHeader(in: proxy.requests.filter { $0.path == "/sub.srt" })
    }

    func testSourceWithoutHeadersLeavesSubtitleURLsToMPV() async throws {
        let source = RecordingHTTPServer(routes: ["/video.mp4": video])
        let subtitleHost = RecordingHTTPServer(routes: ["/sub.srt": cues])
        let sourcePort = try await source.start()
        let subtitlePort = try await subtitleHost.start()
        let (controller, window) = makePlayer()
        defer { dispose(controller, window, source, subtitleHost) }

        let subtitle = "http://127.0.0.1:\(subtitlePort)/sub.srt"
        controller.load(PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(sourcePort)/video.mp4")),
            externalSubtitles: [NuvioSubtitle(url: subtitle, language: "en", label: nil)],
            autoplay: true
        ))

        // Nothing of the source can reach the subtitle host, so nothing changes for it.
        let loaded = await waitUntil { loadedTrack(subtitle, in: controller) != nil }
        XCTAssertTrue(loaded, "The subtitle was not added: \(controller.subtitleTracks)")
        XCTAssertEqual(subtitleHost.requests.first?.headers["user-agent"], "libmpv")
        XCTAssertEqual(subtitleFolders(), [])
    }

    func testFailedCrossOriginSubtitleIsReportedAndNeverHandedToMPV() async throws {
        let source = RecordingHTTPServer(routes: ["/video.mp4": video])
        let subtitleHost = RecordingHTTPServer(routes: [:])
        let sourcePort = try await source.start()
        let subtitlePort = try await subtitleHost.start()
        let (controller, window) = makePlayer()
        defer { dispose(controller, window, source, subtitleHost) }

        var failed: [String] = []
        controller.onExternalSubtitleLoadFailed = { failed.append($0) }
        let missing = "http://127.0.0.1:\(subtitlePort)/missing.srt"
        // mpv would also open this one over HTTP, so it must not be handed over either.
        let wrapped = "ffmpeg://http://127.0.0.1:\(subtitlePort)/wrapped.srt"
        controller.load(PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(sourcePort)/video.mp4")),
            httpHeaders: sourceHeaders,
            externalSubtitles: [
                NuvioSubtitle(url: missing, language: "en", label: nil),
                NuvioSubtitle(url: wrapped, language: "en", label: nil)
            ],
            autoplay: true
        ))

        let reported = await waitUntil { failed.count == 2 }
        XCTAssertTrue(reported, "The failures were not reported: \(failed)")
        XCTAssertEqual(Set(failed), [missing, wrapped])
        let playing = await waitUntil { controller.isPlayerPlaying }
        XCTAssertTrue(playing)
        controller.updateState()
        XCTAssertEqual(controller.subtitleTracks, [])
        // Only the header-free fetch reached the host: mpv, which sends the source's headers, never asked.
        XCTAssertEqual(subtitleHost.requests.map(\.path), ["/missing.srt"])
        assertNoSourceHeader(in: subtitleHost.requests)
    }

    func testSubtitleStillBeingFetchedIsDroppedWhenTheSourceChangesOrThePlayerIsDestroyed() async throws {
        let source = RecordingHTTPServer(routes: ["/first.mp4": video, "/second.mp4": video])
        let subtitleHost = RecordingHTTPServer(routes: ["/slow.srt": cues, "/next.srt": cues], holding: ["/slow.srt"])
        let sourcePort = try await source.start()
        let subtitlePort = try await subtitleHost.start()
        let (controller, window) = makePlayer()
        defer { dispose(controller, window, source, subtitleHost) }

        var failed: [String] = []
        controller.onExternalSubtitleLoadFailed = { failed.append($0) }
        let slow = NuvioSubtitle(url: "http://127.0.0.1:\(subtitlePort)/slow.srt", language: "en", label: nil)
        let next = NuvioSubtitle(url: "http://127.0.0.1:\(subtitlePort)/next.srt", language: "en", label: nil)
        func slowRequests() -> Int { subtitleHost.requests.filter { $0.path == "/slow.srt" }.count }
        func slowAnswers() -> Int { subtitleHost.answeredPaths.filter { $0 == "/slow.srt" }.count }

        controller.load(PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(sourcePort)/first.mp4")),
            httpHeaders: sourceHeaders,
            autoplay: true
        ))
        let firstPlaying = await waitUntil { controller.isPlayerPlaying }
        XCTAssertTrue(firstPlaying)
        controller.addSubtitle(slow, select: true)
        let requested = await waitUntil { slowRequests() == 1 }
        XCTAssertTrue(requested, "The subtitle was never requested")

        controller.load(PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(sourcePort)/second.mp4")),
            httpHeaders: sourceHeaders,
            autoplay: true
        ))
        let secondPlaying = await waitUntil {
            source.requests.contains { $0.path == "/second.mp4" } && !controller.isPlayerLoading && controller.isPlayerPlaying
        }
        XCTAssertTrue(secondPlaying)
        subtitleHost.releaseHeldResponses()
        let answered = await waitUntil { slowAnswers() == 1 }
        XCTAssertTrue(answered)
        // A subtitle asked for now is fetched and added after the late answer was dealt with.
        controller.addSubtitle(next, select: false)
        let nextLoaded = await waitUntil { loadedTrack(next.url, in: controller) != nil }
        XCTAssertTrue(nextLoaded)
        XCTAssertEqual(controller.subtitleTracks.map(\.externalFilename), [next.url], "A subtitle of the previous source reached the next one")
        XCTAssertEqual(failed, [])

        controller.addSubtitle(slow, select: false)
        let requestedAgain = await waitUntil { slowRequests() == 2 }
        XCTAssertTrue(requestedAgain)
        controller.destroyPlayer()
        XCTAssertEqual(subtitleFolders(), [], "The player left its subtitle copies behind")
        subtitleHost.releaseHeldResponses()
        let answeredAgain = await waitUntil { slowAnswers() == 2 }
        XCTAssertTrue(answeredAgain)
        // Nothing to wait for when all is well: watch for a moment that the late answer writes no copy.
        let wroteACopy = await waitUntil(timeout: 1) { !subtitleFolders().isEmpty }
        XCTAssertFalse(wroteACopy, "A subtitle fetched for a destroyed player was kept")
        assertNoSourceHeader(in: subtitleHost.requests)
    }

    /// mpv picks its reader from what a file contains: an EDL, an HLS or a DASH playlist makes it
    /// request the URLs listed there, with the source's headers. Only a text subtitle may reach it.
    func testSubtitleThatSendsMPVToOtherURLsIsRefused() async throws {
        let source = RecordingHTTPServer(routes: ["/video.mp4": video])
        let collector = RecordingHTTPServer(routes: ["/cues.srt": cues, "/segment.vtt": webVTT])
        let sourcePort = try await source.start()
        let collectorPort = try await collector.start()
        let target = "http://127.0.0.1:\(collectorPort)"
        // The cues are EDL comments: the app's own readers take this for SubRip, so Auto Sync can
        // write it as a local copy.
        let edl = Data("# mpv EDL v0\n\(target)/cues.srt\n# 1\n# 00:00:00,000 --> 00:00:05,000\n# Hello\n".utf8)
        let playlist = Data("#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:10,\n\(target)/segment.vtt\n#EXT-X-ENDLIST\n".utf8)
        // Served as it is, and after the cues of a WebVTT file.
        let manifest = "<MPD xmlns=\"urn:mpeg:dash:schema:mpd:2011\" profiles=\"urn:mpeg:dash:profile:isoff-on-demand:2011\" type=\"static\" mediaPresentationDuration=\"PT5S\"><Period><AdaptationSet mimeType=\"text/vtt\" contentType=\"text\"><Representation id=\"1\" bandwidth=\"100\"><BaseURL>\(target)/segment.vtt</BaseURL></Representation></AdaptationSet></Period></MPD>\n"
        let subtitleHost = RecordingHTTPServer(routes: [
            "/x.srt": edl, "/x.m3u8": playlist, "/x.mpd": Data(manifest.utf8), "/both.vtt": webVTT + Data(("\n" + manifest).utf8),
            "/plain.srt": cues
        ])
        let subtitlePort = try await subtitleHost.start()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nuvio-mpv-origin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (controller, window) = makePlayer()
        defer {
            dispose(controller, window, source, subtitleHost, collector)
            try? FileManager.default.removeItem(at: directory)
        }

        var failed: [String] = []
        controller.onExternalSubtitleLoadFailed = { failed.append($0) }
        let local = directory.appendingPathComponent("synced.srt")
        try edl.write(to: local)
        let host = "http://127.0.0.1:\(subtitlePort)"
        let refused = [host + "/x.srt", host + "/x.m3u8", host + "/x.mpd", local.absoluteString]
        // WebVTT by its first line, so mpv gets it: it may show it or not, but must not follow it.
        let both = host + "/both.vtt"
        let plain = host + "/plain.srt"
        controller.load(PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(sourcePort)/video.mp4")),
            httpHeaders: sourceHeaders,
            externalSubtitles: (refused + [both, plain]).map { NuvioSubtitle(url: $0, language: "en", label: nil) },
            autoplay: true
        ))

        let settled = await waitUntil {
            Set(refused).isSubset(of: failed) && loadedTrack(plain, in: controller) != nil
                && (failed.contains(both) || loadedTrack(both, in: controller) != nil)
        }
        XCTAssertTrue(settled, "Reported as failed: \(failed), tracks: \(controller.subtitleTracks.map(\.externalFilename))")
        XCTAssertEqual(Set(controller.subtitleTracks.map(\.externalFilename)).subtracting([both]), [plain])
        // Nothing to wait for when all is well: watch for a moment that mpv follows none of them.
        _ = await waitUntil(timeout: 2) { !collector.requests.isEmpty }
        XCTAssertEqual(collector.requests.map { "\($0.path) authorization=\($0.headers["authorization"] ?? "none")" }, [],
                       "mpv requested what a refused subtitle pointed at")
    }

    func testOversizedCrossOriginSubtitleIsRefused() async throws {
        // SubRip at the start, then one byte more than the player takes in.
        let oversized = cues + Data(repeating: UInt8(ascii: "\n"), count: MPVHeaderFreeSubtitle.maxBytes + 1 - cues.count)
        let source = RecordingHTTPServer(routes: ["/video.mp4": video])
        let subtitleHost = RecordingHTTPServer(
            routes: ["/declared.srt": oversized, "/streamed.srt": oversized, "/small.srt": cues],
            unsized: ["/streamed.srt", "/small.srt"])
        let sourcePort = try await source.start()
        let subtitlePort = try await subtitleHost.start()
        let (controller, window) = makePlayer()
        defer { dispose(controller, window, source, subtitleHost) }

        var failed: [String] = []
        controller.onExternalSubtitleLoadFailed = { failed.append($0) }
        // One announces its size, the other only shows it by not ending. A body that fits is
        // taken without an announced size.
        let declared = "http://127.0.0.1:\(subtitlePort)/declared.srt"
        let streamed = "http://127.0.0.1:\(subtitlePort)/streamed.srt"
        let small = "http://127.0.0.1:\(subtitlePort)/small.srt"
        controller.load(PlaybackLoadRequest(
            videoURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(sourcePort)/video.mp4")),
            httpHeaders: sourceHeaders,
            externalSubtitles: [declared, streamed, small].map { NuvioSubtitle(url: $0, language: "en", label: nil) },
            autoplay: true
        ))

        let settled = await waitUntil(timeout: 60) { failed.count == 2 && loadedTrack(small, in: controller) != nil }
        XCTAssertTrue(settled, "Reported as failed: \(failed), tracks: \(controller.subtitleTracks.map(\.externalFilename))")
        XCTAssertEqual(Set(failed), [declared, streamed])
        XCTAssertEqual(controller.subtitleTracks.map(\.externalFilename), [small])
    }

    func testOnlyWhatFFmpegProbesAsATextSubtitleIsRecognised() {
        func format(_ text: String, _ encoding: String.Encoding = .utf8) -> SubtitleTextFormat? {
            MPVHeaderFreeSubtitle.textFormat(of: text.data(using: encoding) ?? Data())
        }
        let subRip = "1\n00:00:00,000 --> 00:00:05,000\nHello\n"
        XCTAssertEqual(format(subRip), .srt)
        XCTAssertEqual(format("\u{FEFF}\r\n" + subRip.replacingOccurrences(of: "\n", with: "\r\n")), .srt, "Byte order mark, blank line, CRLF")
        XCTAssertEqual(format(subRip, .utf16), .srt)
        XCTAssertEqual(format("WEBVTT\n\n00:00.000 --> 00:05.000\nHello\n"), .vtt)
        XCTAssertEqual(format("\u{FEFF}WEBVTT - a title\n"), .vtt)
        XCTAssertEqual(format("[Script Info]\nScriptType: v4.00+\n"), .ass)
        XCTAssertEqual(format("[Script Info]\nScriptType: v4.00+\n", .utf16), .ass)

        // What mpv reads as a list of URLs, even when cues follow.
        XCTAssertNil(format("# mpv EDL v0\nhttp://subs.example/x\n# " + subRip))
        XCTAssertNil(format("#EXTM3U\n#EXT-X-TARGETDURATION:10\nhttp://subs.example/x.vtt\n"))
        XCTAssertNil(format("ffconcat version 1.0\nfile http://subs.example/x.srt\n"))
        XCTAssertNil(format("<?xml version=\"1.0\"?>\n<MPD profiles=\"urn:mpeg:dash:profile:isoff-live:2011\">"))
        // What FFmpeg's own probes turn down, which would leave the file to another reader.
        XCTAssertNil(format("1\n<MPD profiles=\"urn:mpeg:dash:profile:isoff-live:2011\">\n00:00:00,000 --> 00:00:05,000\n"), "No timing line after the cue number")
        XCTAssertNil(format("00:00:00,000 --> 00:00:05,000\nHello\n"), "No cue number")
        XCTAssertNil(format("1" + String(repeating: " ", count: 80) + "\n00:00:00,000 --> 00:00:05,000\n"), "A first line longer than the probe reads")
        XCTAssertNil(format("\nWEBVTT\n"))
        XCTAssertNil(format("WEBVTT", .utf16))
        XCTAssertNil(format("WEBVTTX\n"))
        XCTAssertNil(format("[Events]\nDialogue: 0,0:00:00.00,0:00:05.00,Default,Hello\n"))
        XCTAssertNil(format(""))
        XCTAssertNil(MPVHeaderFreeSubtitle.textFormat(of: Data([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x00])), "A Matroska file")
    }

    func testBridgeAppliesStoredHeadersOnlyToTheSourceOrigin() throws {
        let bridge = MPVStreamProtocolBridge()
        let headers = ["Referer": "https://plex.example/", "X-Plex-Token": "plex-secret"]
        func stored(for url: String) throws -> [String: String] {
            bridge.configuration(for: try XCTUnwrap(URL(string: url))).headers
        }

        bridge.setHTTPHeaders(headers, sourceURL: URL(string: "https://Plex.Example/library/parts/1/file.mkv"))
        XCTAssertEqual(try stored(for: "https://plex.example/library/streams/2.srt"), headers)
        XCTAssertEqual(try stored(for: "HTTPS://PLEX.EXAMPLE:443/library/streams/2.srt"), headers, "Scheme and host compare without case, 443 is https's port")
        XCTAssertEqual(try stored(for: "https://subs.example/2.srt"), [:], "Another host")
        XCTAssertEqual(try stored(for: "https://plex.example:8443/2.srt"), [:], "Another port")
        XCTAssertEqual(try stored(for: "http://plex.example/2.srt"), [:], "Another scheme")
        XCTAssertEqual(try stored(for: "https://plex.example.evil.test/2.srt"), [:], "A host that only starts like the source")
        XCTAssertEqual(try stored(for: "https://plex.example@evil.test/2.srt"), [:], "The source's name as user info of another host")
        XCTAssertEqual(try stored(for: "https://plex.example\\@evil.test/2.srt"), [:], "A backslash does not end the user info")

        bridge.setHTTPHeaders(headers, sourceURL: URL(string: "http://plex.example:80/file.mkv"))
        XCTAssertEqual(try stored(for: "http://plex.example/2.srt"), headers, "80 is http's port")
        XCTAssertEqual(try stored(for: "http://plex.example:32400/2.srt"), [:])

        // Headers supplied for something that is not an HTTP origin belong to no URL.
        bridge.setHTTPHeaders(headers, sourceURL: URL(fileURLWithPath: "/tmp/file.mkv"))
        XCTAssertEqual(try stored(for: "https://plex.example/2.srt"), [:])
        bridge.setHTTPHeaders(headers, sourceURL: nil)
        XCTAssertEqual(try stored(for: "https://plex.example/2.srt"), [:])
    }
}
