import XCTest
@testable import NuvioTV

final class DownloadsTests: XCTestCase {
    private func link(_ url: String?, notPlayable: Bool? = nil) -> URL? {
        DownloadLink.url(for: NuvioStream(url: url, name: "A", description: nil, addonName: "B", notPlayable: notPlayable))
    }

    func testOnlyPlainFileLinksCanBeDownloaded() {
        XCTAssertNotNil(link("https://free.example.com/abc/Film.2024.mkv?token=1"))
        XCTAssertNotNil(link("http://192.168.1.50:8080/film.mkv"), "a server at home")
        XCTAssertNil(link(nil))
        XCTAssertNotNil(link("http://127.0.0.1:8766/abc/resolve/plugin/film.mkv?p=1"), "a plugin finds the address later")
        XCTAssertNil(link("https://example.com/live/index.m3u8"))
        XCTAssertNil(link("https://example.com/film.mpd"))
        XCTAssertNil(link("smb://nas/film.mkv"))
        XCTAssertNil(link("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"))
        XCTAssertNil(link("https://example.com/film.mkv", notPlayable: true))
    }

    func testTheMenuSaysWhyThereIsNoDownload() {
        func obstacle(_ url: String?) -> String? {
            DownloadLink.obstacle(for: NuvioStream(url: url, name: "A", description: nil, addonName: "B"))
        }
        XCTAssertNil(obstacle("https://example.com/film.mkv"))
        XCTAssertEqual(obstacle("https://example.com/live/index.m3u8"), "No Download: HLS")
        XCTAssertEqual(obstacle("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"), "No Download: Torrent (needs debrid or P2P)")
    }

    func testATorrentComesThroughDebrid() async throws {
        let hash = "0123456789abcdef0123456789abcdef01234567"
        func stream(url: String? = nil, name: String = "A", hash: String? = hash) -> NuvioStream {
            NuvioStream(url: url, name: name, description: nil, addonName: "B", infoHash: hash, fileIdx: 3, filename: "Show.S01E02.mkv")
        }
        XCTAssertNil(DownloadItem.Torrent(stream(url: "https://example.com/film.mkv", hash: nil)), "a direct link needs no debrid")
        let torrent = try XCTUnwrap(DownloadItem.Torrent(stream()))
        XCTAssertEqual(torrent.link, "magnet:?xt=urn:btih:\(hash)&so=3")
        XCTAssertEqual(DownloadLink.name(of: stream()), torrent.link)
        XCTAssertEqual(DownloadLink.name(of: stream(url: "https://example.com/film.mkv", hash: nil)), "https://example.com/film.mkv")

        let episode = NuvioVideo(id: "tt1:1:2", title: "Two", season: 1, episode: 2)
        func found(_ answer: DebridResult?) async -> Result<String, DownloadLink.Problem> {
            do {
                let file = try await DownloadLink.address(of: torrent, episode: episode) { stream, season, number in
                    XCTAssertEqual(stream.effectiveInfoHash, hash)
                    XCTAssertEqual(stream.effectiveFileIdx, 3)
                    XCTAssertEqual(stream.filename, "Show.S01E02.mkv")
                    XCTAssertEqual([season, number], [1, 2])
                    return answer
                }
                return .success("\(file.url.absoluteString) \(file.filename ?? "-") \(file.size ?? 0)")
            } catch { return .failure(error as! DownloadLink.Problem) }
        }
        let url = URL(string: "https://debrid.example.com/d/1")!
        let file = await found(.success(url: url, filename: "Show.S01E02.mkv", videoSize: 7))
        XCTAssertEqual(file, .success("https://debrid.example.com/d/1 Show.S01E02.mkv 7"))
        let list = await found(.success(url: URL(string: "https://debrid.example.com/a.m3u8")!, filename: nil, videoSize: nil))
        XCTAssertEqual(list, .failure(.playlist))
        let stale = await found(.stale), busy = await found(.rateLimited), noKey = await found(.missingApiKey), unauthorized = await found(.unauthorized), off = await found(nil)
        XCTAssertEqual(stale, .failure(.notCached))
        XCTAssertEqual(busy, .failure(.debridBusy))
        XCTAssertEqual(unauthorized, .failure(.debridUnauthorized))
        XCTAssertEqual(noKey, .failure(.debridFailed))
        XCTAssertEqual(off, .failure(.debridFailed), "debrid was turned off since")
    }

    func testAPluginsLinkLeadsToTheFile() async throws {
        let own = { (url: URL) in DownloadLink.isOwn(url, ownAddress: { "192.168.1.20" }) }
        XCTAssertTrue(own(URL(string: "http://127.0.0.1:8766/a")!))
        XCTAssertTrue(own(URL(string: "http://192.168.1.20:8767/api/v1/debrid/playback/a")!))
        XCTAssertFalse(own(URL(string: "http://192.168.1.50/a")!))
        XCTAssertFalse(own(URL(string: "https://example.com/a")!))
        // AIOStreams leads to a plugin, the plugin to the file.
        let answers: [String: (Int, String?)] = [
            "http://192.168.1.20:8767/play": (307, "http://127.0.0.1:8766/resolve"),
            "http://127.0.0.1:8766/resolve": (302, "https://free.example.com/film.mkv?t=1"),
            "http://127.0.0.1:8766/list": (302, "https://free.example.com/film.m3u8"),
            "http://127.0.0.1:8766/video": (206, nil),
            "http://127.0.0.1:8766/gone": (502, nil),
            "http://127.0.0.1:8766/round": (302, "/round"),
        ]
        func address(_ link: String) async -> Result<String, DownloadLink.Problem> {
            do {
                return .success(try await DownloadLink.address(of: URL(string: link)!, headers: [:], isOwn: own, ask: { request in
                    let answer = answers[request.url!.absoluteString]!
                    return (status: answer.0, location: answer.1)
                }).absoluteString)
            } catch { return .failure(error as! DownloadLink.Problem) }
        }
        let file = await address("http://192.168.1.20:8767/play")
        XCTAssertEqual(file, .success("https://free.example.com/film.mkv?t=1"))
        let direct = await address("https://example.com/film.mkv")
        XCTAssertEqual(direct, .success("https://example.com/film.mkv"), "nothing to ask")
        let list = await address("http://127.0.0.1:8766/list"), video = await address("http://127.0.0.1:8766/video")
        XCTAssertEqual(list, .failure(.playlist))
        XCTAssertEqual(video, .failure(.served))
        let gone = await address("http://127.0.0.1:8766/gone"), round = await address("http://127.0.0.1:8766/round")
        XCTAssertEqual(gone, .failure(.refused(502)))
        XCTAssertEqual(round, .failure(.refused(310)))
    }

    private func item(_ metaID: String, imdb: String? = nil, episode: NuvioVideo? = nil) -> DownloadItem {
        let meta = NuvioMeta(id: metaID, name: "A", imdbId: imdb, type: episode == nil ? "movie" : "series")
        return DownloadItem(
            id: "1", key: "k", meta: meta, episode: episode, episodes: [], subtitles: [], source: "Add-on",
            filename: "A.1080p.mkv", videoHash: nil, added: Date(), headers: [:]
        )
    }

    func testTheSwitchesAreSyncedAndResetWithTheOthers() {
        for key in [SettingsKey.showDownloadsTab, SettingsKey.playerShowDownloads] { XCTAssertTrue(SettingsKey.all.contains(key), key) }
    }

    func testWhatIsStillComingTakesSpaceToo() {
        func file(_ state: DownloadItem.State, _ bytes: Int64, file: String? = nil) -> DownloadItem {
            var item = item("tt1")
            item.state = state
            item.received = bytes
            item.file = file
            return item
        }
        let items = [file(.downloading, 900), file(.paused, 50), file(.done, 7, file: "here.mkv"), file(.done, 1000, file: "gone.mkv"), file(.failed, 3000)]
        XCTAssertEqual(DownloadFiles.used(by: items, exists: { $0 == "here.mkv" }), 957)
    }

    func testADownloadIsFoundForItsOwnTitleOnly() {
        XCTAssertTrue(item("tt1234567").isFor("tt1234567"))
        XCTAssertFalse(item("tt1234567").isFor("tt7654321"))
        XCTAssertTrue(item("tmdb:603", imdb: "tt1234567").isFor("tt1234567"), "opened from another catalog")
        let episode = NuvioVideo(id: "tt1234567:1:2", title: "", season: 1, episode: 2)
        XCTAssertTrue(item("tt1234567", episode: episode).isFor("tt1234567:1:2"))
        XCTAssertFalse(item("tt1234567", episode: episode).isFor("tt1234567:1:3"))
        XCTAssertFalse(item("tt1234567", episode: episode).isFor("tt1234567"))
        let anime = NuvioVideo(id: "kitsu:1234:5", title: "", season: 1, episode: 5)
        XCTAssertTrue(item("kitsu:1234", episode: anime).isFor("kitsu:1234:5"))
        XCTAssertFalse(item("kitsu:1234", episode: anime).isFor("kitsu:1234:6"))
    }

    func testOnlyWhatIsThereIsASource() {
        var item = item("tt1234567")
        item.file = "1.mkv"
        XCTAssertNil(item.asStream(nas: nil, isHere: true), "still on its way")
        item.state = .done
        let here = item.asStream(nas: nil, isHere: true)
        XCTAssertEqual(here?.url.flatMap(URL.init(string:))?.isFileURL, true)
        XCTAssertNil(here?.httpHeaders)
        XCTAssertNil(here.flatMap { DownloadLink.url(for: $0) })
        XCTAssertNil(item.asStream(nas: nil, isHere: false), "deleted")
        item.nas = URL(string: "http://192.168.1.10:5005/video/A.1080p.mkv")
        XCTAssertNil(item.asStream(nas: nil, isHere: false), "the NAS was taken out of the settings")
        let folder = NASFolder(address: "192.168.1.10:5005/video", username: "a", name: "Synology")
        let onNAS = item.asStream(nas: folder, isHere: false)
        XCTAssertEqual(onNAS?.url, "http://192.168.1.10:5005/video/A.1080p.mkv")
        XCTAssertEqual(onNAS?.name, "Synology")
        XCTAssertNotNil(onNAS?.httpHeaders?["Authorization"])
        XCTAssertNil(onNAS.flatMap { DownloadLink.url(for: $0) }, "not downloaded back")
    }

    func testTheSameFileIsKnownAgainWithAnotherToken() {
        let first = DownloadItem.key(metaID: "tt1", episodeID: nil, filename: "Film.mkv", link: "https://a/1")
        XCTAssertEqual(first, DownloadItem.key(metaID: "tt1", episodeID: nil, filename: "Film.mkv", link: "https://a/2"))
        XCTAssertNotEqual(first, DownloadItem.key(metaID: "tt1", episodeID: nil, filename: "Film.4K.mkv", link: "https://a/1"))
        XCTAssertNotEqual(first, DownloadItem.key(metaID: "tt1", episodeID: "tt1:1:2", filename: "Film.mkv", link: "https://a/1"))
        XCTAssertNotEqual(
            DownloadItem.key(metaID: "tt1", episodeID: nil, filename: nil, link: "https://a/1"),
            DownloadItem.key(metaID: "tt1", episodeID: nil, filename: "", link: "https://a/2")
        )
    }

    func testExtensionComesFromTheFirstNameOfAFilm() {
        XCTAssertEqual(DownloadFiles.fileExtension(names: ["download", "Film.MP4"], mimeType: "video/x-matroska"), "mp4")
        XCTAssertEqual(DownloadFiles.fileExtension(names: ["stream.php", nil], mimeType: "video/mp4"), "mp4")
        XCTAssertEqual(DownloadFiles.fileExtension(names: [], mimeType: "application/octet-stream"), "mkv")
    }

    func testErrorPagesAreNotFilms() {
        XCTAssertNil(DownloadFiles.refusal(status: 200, mimeType: "video/x-matroska", size: 1000))
        XCTAssertNil(DownloadFiles.refusal(status: 206, mimeType: "application/octet-stream", size: 1000))
        XCTAssertNil(DownloadFiles.refusal(status: 200, mimeType: "text/plain", size: 900_000_000), "a server that knows no .mkv")
        XCTAssertNotNil(DownloadFiles.refusal(status: 200, mimeType: "text/html", size: 1000))
        XCTAssertNotNil(DownloadFiles.refusal(status: 404, mimeType: "video/x-matroska", size: 900_000_000))
    }

    func testTwoGigabytesStayFree() {
        let gigabyte: Int64 = 1024 * 1024 * 1024
        XCTAssertTrue(DownloadFiles.hasRoom(for: 8 * gigabyte, free: 10 * gigabyte))
        XCTAssertFalse(DownloadFiles.hasRoom(for: 9 * gigabyte, free: 10 * gigabyte))
        XCTAssertTrue(DownloadFiles.hasRoom(for: 0, free: gigabyte), "the size is not known yet")
    }

    func testEpisodesAreTheSeasonAndTheFirstOneAfterIt() {
        let videos = [(2, 2), (1, 1), (0, 1), (2, 1), (1, 2)].map { NuvioVideo(id: "\($0.0):\($0.1)", title: "", season: $0.0, episode: $0.1) }
        XCTAssertEqual(DownloadItem.episodes(around: videos[1], in: videos).map(\.id), ["1:1", "1:2", "2:1"])
        XCTAssertEqual(DownloadItem.episodes(around: videos[0], in: videos).map(\.id), ["2:1", "2:2"])
        XCTAssertEqual(DownloadItem.episodes(around: videos[2], in: videos).map(\.id), ["0:1"])
        XCTAssertEqual(DownloadItem.episodes(around: nil, in: videos), [])
    }

    func testASavedFileIsFoundAfterNuvioWasInstalledAgain() throws {
        XCTAssertEqual(DownloadFiles.current("https://example.com/film.mkv"), "https://example.com/film.mkv")
        try FileManager.default.createDirectory(at: DownloadFiles.folder, withIntermediateDirectories: true)
        let name = "test-\(UUID().uuidString).mkv", file = DownloadFiles.url(name)
        let old = "file:///old/container/Library/Caches/Downloads/\(name)"
        XCTAssertNil(DownloadFiles.current(old))
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(DownloadFiles.current(old), file.absoluteString)
    }

    func testTheLimitIsKeptWhenTheSystemLetsMoreThrough() {
        // What tvOS lets through is more than it is told, and a source has its own speed.
        func speed(after steps: Int, limit: Double, excess: Double, source: Double) -> (speed: Double, factor: Double) {
            var factor = 1.0
            func now() -> Double { min(source, limit * factor * excess) }
            for _ in 0..<steps { factor = DownloadManager.factor(after: factor, speed: now(), limit: limit) }
            return (now(), factor)
        }
        XCTAssertEqual(speed(after: 6, limit: 2e6, excess: 1.7, source: 9e6).speed, 2e6, accuracy: 5e4)
        XCTAssertEqual(speed(after: 6, limit: 5e6, excess: 1.6, source: 30e6).speed, 5e6, accuracy: 5e4)
        let slow = speed(after: 9, limit: 5e6, excess: 1.6, source: 3e6)
        XCTAssertEqual(slow.speed, 3e6, accuracy: 1)
        XCTAssertEqual(slow.factor, 1)
        XCTAssertEqual(DownloadManager.factor(after: 1, speed: 1e9, limit: 1e6), 0.2)
        XCTAssertEqual(DownloadManager.factor(after: 0.5, speed: 0, limit: 1e6), 1)
    }
}

final class NASFolderTests: XCTestCase {
    private func url(_ address: String) -> String? { NASFolder(address: address).url?.absoluteString }

    func testAddressesAsPeopleTypeThem() {
        XCTAssertEqual(url("192.168.1.10:5005/video"), "http://192.168.1.10:5005/video/")
        XCTAssertEqual(url(" https://nas.local/dav/Moje%20filmy/ "), "https://nas.local/dav/Moje%20filmy/")
        XCTAssertEqual(url("nas.local/Moje filmy"), "http://nas.local/Moje%20filmy/")
        XCTAssertNil(url(""))
        XCTAssertNil(url("smb://nas/video"))
        XCTAssertNil(url("http://me:secret@nas/video"), "the password has a field of its own")
    }

    func testFileNames() {
        func name(_ filename: String?, _ title: String, _ year: Int? = nil, _ season: Int? = nil, _ episode: Int? = nil) -> String {
            NASFolder.fileName(filename: filename, title: title, year: year, season: season, episode: episode, kind: "mkv")
        }
        XCTAssertEqual(name("Dune.Part.Two.2024.2160p.mkv", "Duna", 2024), "Dune.Part.Two.2024.2160p.mkv")
        XCTAssertEqual(name(nil, "Mission: Impossible", 1996), "Mission  Impossible (1996).mkv")
        XCTAssertEqual(name("", "Breaking Bad", 2008, 1, 2), "Breaking Bad S01E02.mkv")
        XCTAssertEqual(name("../a/b.mkv", ""), ".. a b.mkv")
        XCTAssertEqual(NASFolder.numbered("A.B.mkv", 1), "A.B.mkv")
        XCTAssertEqual(NASFolder.numbered("A.B.mkv", 3), "A.B (3).mkv")
    }

    func testAnswers() {
        XCTAssertNil(NASFolder.refusal(status: 201))
        XCTAssertNil(NASFolder.refusal(status: 204))
        for status in [nil, 401, 403, 404, 405, 409, 500, 507] { XCTAssertNotNil(NASFolder.refusal(status: status)) }
    }

    @MainActor
    func testACancelledCheckSavesNothing() async {
        let check = NASFolderCheck()
        var saves = 0
        let problem = await check.run {
            check.cancel()
            return nil
        } save: { saves += 1 }
        XCTAssertNil(problem)
        XCTAssertEqual(saves, 0, "Cancel was pressed before the NAS answered")
    }

    @MainActor
    func testANASRemovedDuringItsCheckStaysRemoved() async {
        let check = NASFolderCheck()
        var saved: String? = "NAS"
        let problem = await check.run {
            check.remove { saved = nil }
            return nil
        } save: { saved = "NAS" }
        XCTAssertNil(problem)
        XCTAssertNil(saved, "Remove was pressed before the NAS answered")
    }

    @MainActor
    func testACheckThatWorksSavesTheFolder() async {
        var saves = 0
        let problem = await NASFolderCheck().run { nil } save: { saves += 1 }
        XCTAssertNil(problem)
        XCTAssertEqual(saves, 1)
        let refused = await NASFolderCheck().run { "no" } save: { saves += 1 }
        XCTAssertEqual(refused, "no")
        XCTAssertEqual(saves, 1, "the NAS refused")
    }

    func testAListSavedBeforeTheNASIsStillRead() throws {
        let old = #"[{"id":"1","key":"k","meta":{"id":"tt1","name":"Film","type":"movie"},"episodes":[],"subtitles":[],"added":0,"headers":{},"received":5,"total":10,"state":"done","file":"1.mkv"}]"#
        let item = try XCTUnwrap(JSONDecoder().decode([DownloadItem].self, from: Data(old.utf8)).first)
        XCTAssertEqual(item.state, .done)
        XCTAssertFalse(item.isOnNAS)
    }

    func testSameSizeDifferentContentOn412NeverCountsAsUploadedOrDeletesLocalFile() async throws {
        let folder = try XCTUnwrap(URL(string: "http://nas.local/dav/"))
        let localPayload = Data("local-download-0123456789".utf8)
        let remotePayload = Data("OTHER-EXISTING-9876543210".utf8)
        XCTAssertEqual(localPayload.count, remotePayload.count)
        XCTAssertNotEqual(localPayload, remotePayload)

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("nuvio-nas-412-\(UUID().uuidString).mkv")
        try localPayload.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var remoteFiles: [URL: Data] = [
            folder.appendingPathComponent("Film.mkv"): remotePayload
        ]
        var refused: Set<URL> = []
        var refusedCount = 0
        var uploaded = false
        var deletedLocal = false

        // Simulate HEAD falsely reporting .nothing for Film.mkv while PUT rejects with 412
        // because an unrelated same-size file already exists at that URL.
        for _ in 0..<4 {
            guard let target = await DownloadManager.nextAvailableNASURL(
                address: folder,
                name: "Film.mkv",
                avoiding: refused,
                find: { url in
                    if url == folder.appendingPathComponent("Film.mkv"), refused.isEmpty { return .nothing }
                    return remoteFiles[url].map { .file(size: Int64($0.count)) } ?? .nothing
                }
            ) else {
                XCTFail("Expected an unused numbered filename")
                break
            }

            if remoteFiles[target] != nil {
                // Server rejected PUT due to If-None-Match: *
                let resolution = DownloadManager.nasUploadResolution(
                    status: 412,
                    problem: NASFolder.refusal(status: 412),
                    refusedCount: refusedCount
                )
                XCTAssertEqual(resolution, .retryWithNewName)
                XCTAssertNotEqual(resolution, .verifyWithHEAD)
                refused.insert(target)
                refusedCount += 1
                continue
            }

            // Second attempt lands on a distinct numbered name and never overwrites the existing file.
            XCTAssertEqual(target.lastPathComponent, "Film (2).mkv")
            remoteFiles[target] = localPayload
            let resolution = DownloadManager.nasUploadResolution(status: 201, problem: nil, refusedCount: refusedCount)
            XCTAssertEqual(resolution, .verifyWithHEAD)
            uploaded = true
            deletedLocal = true
            break
        }

        XCTAssertTrue(uploaded)
        XCTAssertTrue(deletedLocal)
        XCTAssertEqual(remoteFiles[folder.appendingPathComponent("Film.mkv")], remotePayload, "Existing same-size file must stay untouched")
        XCTAssertEqual(remoteFiles[folder.appendingPathComponent("Film (2).mkv")], localPayload)

        // When every retry gets 412 (even if HEAD returns the same byte size), upload fails and local file stays intact.
        let exhausted = DownloadManager.nasUploadResolution(
            status: 412,
            problem: NASFolder.refusal(status: 412),
            refusedCount: 3
        )
        XCTAssertEqual(exhausted, .fail(NASFolder.refusal(status: 412)!))
        XCTAssertNotEqual(exhausted, .verifyWithHEAD)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempURL.path))
        XCTAssertEqual(try Data(contentsOf: tempURL), localPayload)

        // Exhausting all numbered slots returns nil instead of reusing a refused URL.
        let allRefused = Set((1...50).map { folder.appendingPathComponent(NASFolder.numbered("Film.mkv", $0)) })
        let noneAvailable = await DownloadManager.nextAvailableNASURL(
            address: folder,
            name: "Film.mkv",
            avoiding: allRefused,
            find: { _ in .nothing }
        )
        XCTAssertNil(noneAvailable)
    }
}

final class RecordingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var programme: IPTVProgramme { IPTVProgramme(channelID: "ct1", title: "News", start: start, end: start.addingTimeInterval(3600)) }
    private let credentials = IPTVXtreamCredentials(server: URL(string: "http://tv.example:8080")!, username: "u", password: "p", output: .hls)

    private func plan(
        _ stream: String?, xtream: Bool = false, catchup: IPTVCatchupInfo? = nil, now: TimeInterval
    ) -> Result<(url: URL, recording: Recording), RecordingPlan.Refusal> {
        RecordingPlan.make(
            programme, channel: "ČT1", stream: stream.flatMap(URL.init(string:)), isXtream: xtream, catchup: catchup,
            credentials: xtream ? credentials : nil, now: start.addingTimeInterval(now)
        )
    }

    private func refusal(_ result: Result<(url: URL, recording: Recording), RecordingPlan.Refusal>) -> RecordingPlan.Refusal? {
        if case let .failure(refusal) = result { return refusal }
        return nil
    }

    func testAnArchiveIsAskedForOnceTheProgrammeIsOver() throws {
        let archive = IPTVCatchupInfo(mode: .xtream, days: 7, xtreamStreamID: "12")
        let stream = "http://tv.example:8080/live/u/p/12.m3u8"
        for now in [-86400.0, 600, 3700] {
            let planned = try plan(stream, xtream: true, catchup: archive, now: now).get()
            XCTAssertFalse(planned.recording.isLive)
            XCTAssertEqual(planned.recording.begin, start.addingTimeInterval(3600 + 300))
            XCTAssertTrue(planned.url.path.hasSuffix("/12.ts"), "one file, whatever the player uses")
            XCTAssertTrue(planned.url.path.contains("/timeshift/u/p/60/"))
        }
        XCTAssertEqual(try plan(stream, xtream: true, catchup: archive, now: 7200).get().recording.begin, start.addingTimeInterval(7200))
        XCTAssertEqual(refusal(plan(stream, xtream: true, catchup: archive, now: 9 * 86400)), .over, "no longer kept")
    }

    func testWithoutAnArchiveTheChannelIsRecorded() throws {
        let ahead = try plan("http://tv.example/ct1.ts", now: -86400).get()
        XCTAssertTrue(ahead.recording.isLive)
        XCTAssertEqual(ahead.recording.begin, start.addingTimeInterval(-60))
        XCTAssertEqual(ahead.recording.finish, start.addingTimeInterval(3600 + 120))
        XCTAssertEqual(try plan("http://tv.example/ct1.ts", now: 600).get().recording.begin, start.addingTimeInterval(600), "what is left of it")
        XCTAssertEqual(refusal(plan("http://tv.example/ct1.ts", now: 3700)), .over)
        XCTAssertEqual(refusal(plan(nil, now: 0)), .onlyWhileOn)
    }

    func testOnlyAnArchiveWithAnEndIsAFile() throws {
        let stream = "http://tv.example/ct1.ts"
        func isLive(_ mode: IPTVCatchupInfo.Mode, _ template: String?) throws -> Bool {
            try plan(stream, catchup: IPTVCatchupInfo(mode: mode, days: 7, sourceTemplate: template), now: 0).get().recording.isLive
        }
        XCTAssertTrue(try isLive(.shift, nil))
        XCTAssertTrue(try isLive(.append, "?utc={utc}&lutc={lutc}"))
        XCTAssertFalse(try isLive(.defaultMode, "http://tv.example/ct1-{utc}-{duration}.ts"))
        XCTAssertFalse(try isLive(.defaultMode, "http://tv.example/ct1-{utc}-{duration:60}.ts"), "in minutes")
        XCTAssertTrue(try isLive(.defaultMode, "http://tv.example/ct1-{utc}-{duration}.m3u8"))
        XCTAssertFalse(try isLive(.flussonic, nil))
    }

    func testOnlyOneStreamCanBeRecorded() {
        func endless(_ url: String, xtream: Bool = false) -> String? { RecordingPlan.endless(URL(string: url)!, isXtream: xtream)?.absoluteString }
        XCTAssertEqual(endless("http://tv.example/live/u/p/12.m3u8", xtream: true), "http://tv.example/live/u/p/12.ts")
        XCTAssertEqual(endless("http://tv.example/live/u/p/12.m3u8"), "http://tv.example/live/u/p/12.ts", "Xtream's link in a playlist")
        XCTAssertEqual(endless("http://tv.example/u/p/12"), "http://tv.example/u/p/12")
        XCTAssertNil(endless("https://tv.example/ct1/index.m3u8"))
        XCTAssertNil(endless("stalker://1/2"))
    }

    func testNuvioLooksAfterARecordingAndEndsIt() {
        func alarms(_ minutes: Double) -> [Double] {
            let recording = Recording(channel: "", start: start, end: start.addingTimeInterval(minutes * 60), isLive: true, begin: start)
            return recording.alarms.map { $0.timeIntervalSince(start) / 60 }
        }
        XCTAssertEqual(alarms(1), [3])
        XCTAssertEqual(alarms(10), [2, 12])
        XCTAssertEqual(alarms(30), [2, 12, 22, 32])
        XCTAssertEqual(alarms(240).count, 11)
        XCTAssertEqual(alarms(240).last, 242)
        XCTAssertTrue(RecordingSession.isAlarm(RecordingSession.alarm(3, "a")))
        XCTAssertFalse(RecordingSession.isAlarm(RecordingSession.stream("a")))
        XCTAssertTrue(RecordingSession.isStream(RecordingSession.stream("a")))
    }

    func testPartsBecomeOneFileAlsoAfterAnInterruption() throws {
        try FileManager.default.createDirectory(at: DownloadFiles.folder, withIntermediateDirectories: true)
        let id = "test-\(UUID().uuidString)", parts = ["a", "b", "c"].map { Recording.Part(file: "\(id)-\($0).ts", size: 3) }
        defer { (parts.map(\.file) + ["\(id).ts"]).forEach { try? FileManager.default.removeItem(at: DownloadFiles.url($0)) } }
        // The first one already has half of what comes after it.
        for (part, text) in zip(parts, ["aaaXX", "bbb", "ccc"]) { try Data(text.utf8).write(to: DownloadFiles.url(part.file)) }
        XCTAssertEqual(try RecordingFiles.join(parts, into: "\(id).ts"), 9)
        XCTAssertEqual(try Data(contentsOf: DownloadFiles.url("\(id).ts")), Data("aaabbbccc".utf8))
        XCTAssertFalse(parts.contains { DownloadFiles.exists($0.file) })
        XCTAssertEqual(try RecordingFiles.join(parts, into: "\(id).ts"), 9, "asked for again")
        XCTAssertEqual(try RecordingFiles.join([], into: "\(id)-none.ts"), 0)
    }

    func testTheClockGoesOnAfterADroppedLine() throws {
        try FileManager.default.createDirectory(at: DownloadFiles.folder, withIntermediateDirectories: true)
        func bytes(_ time: UInt64, _ first: UInt8) -> [UInt8] {
            [first << 4 | UInt8(time >> 30 & 7) << 1 | 1, UInt8(time >> 22 & 255), UInt8(time >> 15 & 127) << 1 | 1, UInt8(time >> 7 & 255), UInt8(time & 127) << 1 | 1]
        }
        // A packet with the clock and one that begins a picture, 40 ms apart.
        func channel(from start: UInt64, count: UInt64) -> Data {
            Data((0..<count).flatMap { number -> [UInt8] in
                let time = (start + number * 3600) % (1 << 33)
                let clock: [UInt8] = [0x47, 0x01, 0x00, 0x20, 183, 0x10, UInt8(time >> 25 & 255), UInt8(time >> 17 & 255), UInt8(time >> 9 & 255), UInt8(time >> 1 & 255), UInt8(time & 1) << 7 | 0x7E, 0]
                let picture: [UInt8] = [0x47, 0x41, 0x00, 0x10, 0, 0, 1, 0xE0, 0, 0, 0x80, 0xC0, 10] + bytes((time + 7200) % (1 << 33), 3) + bytes((time + 3600) % (1 << 33), 1)
                return [clock, picture].flatMap { $0 + [UInt8](repeating: 0xFF, count: 188 - $0.count) }
            })
        }
        func joined(_ files: [Data], free: Int64? = nil) throws -> Data {
            let id = "test-\(UUID().uuidString)"
            let parts = try files.enumerated().map { index, data in
                try data.write(to: DownloadFiles.url("\(id)-\(index).ts"))
                return Recording.Part(file: "\(id)-\(index).ts", size: Int64(data.count))
            }
            defer { try? FileManager.default.removeItem(at: DownloadFiles.url("\(id).ts")) }
            _ = try RecordingFiles.join(parts, into: "\(id).ts", free: free)
            XCTAssertFalse(parts.contains { DownloadFiles.exists($0.file) })
            return try Data(contentsOf: DownloadFiles.url("\(id).ts"))
        }
        // As if the second one came right after the first: its clock a tenth of a second later.
        let start: UInt64 = 900_000, next = start + 99 * 3600 + 9000
        let whole = channel(from: start, count: 100) + channel(from: next, count: 50)
        XCTAssertEqual(try joined([channel(from: start, count: 100), channel(from: 0, count: 50)]), whole, "started again")
        XCTAssertEqual(try joined([channel(from: start, count: 100), channel(from: 90_000_000, count: 50)]), whole, "went on without us")
        XCTAssertEqual(try joined([channel(from: start, count: 100), channel(from: (1 << 33) - 36_000, count: 50)]), whole, "its clock turned over")
        XCTAssertEqual(try joined([channel(from: start, count: 100) + Data([0x47, 1, 2]), Data([5, 6]) + channel(from: 0, count: 50)]),
                       channel(from: start, count: 100) + Data([5, 6]) + channel(from: next, count: 50), "cut in a packet")
        // Across the turn itself, and more than one chunk of the file.
        let late: UInt64 = (1 << 33) - 100 * 3600, many: UInt64 = 12_000
        XCTAssertEqual(try joined([channel(from: late, count: 100), channel(from: 5, count: many)]),
                       channel(from: late, count: 100) + channel(from: (late + 99 * 3600 + 9000) % (1 << 33), count: many))
        XCTAssertEqual(try joined([channel(from: start, count: 10), channel(from: 0, count: 50), channel(from: 0, count: 20)], free: 1000),
                       channel(from: 0, count: 50), "no room: the longest")
    }

    func testTheRunningFileIsFoundByItsSize() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: DownloadFiles.folder, withIntermediateDirectories: true)
        let name = "test-\(UUID().uuidString).ts"
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: DownloadFiles.url(name)) }
        func write(_ file: String, packets: Int, sync: UInt8 = 0x47) throws {
            try Data((0..<packets).flatMap { _ in [sync] + [UInt8](repeating: 0, count: 187) }).write(to: folder.appendingPathComponent(file))
        }
        try write("film.tmp", packets: 1000, sync: 0x1A)
        try write("other.tmp", packets: 20)
        try write("ours.tmp", packets: 990)
        let part = try XCTUnwrap(RecordingFiles.keep(received: 1000 * 188, as: name, unless: [], from: folder))
        XCTAssertEqual(part.size, 990 * 188)
        XCTAssertNil(RecordingFiles.keep(received: 1000 * 188, as: "again-\(name)", unless: [part], from: folder), "kept already")
        XCTAssertTrue(RecordingFiles.has(folder.appendingPathComponent("ours.tmp"), in: [part]))
        XCTAssertFalse(RecordingFiles.has(folder.appendingPathComponent("other.tmp"), in: [part]))
        // It goes on growing under both names.
        let file = try FileHandle(forWritingTo: DownloadFiles.url(name))
        try file.seekToEnd()
        try file.write(contentsOf: Data([1, 2, 3]))
        try file.close()
        XCTAssertEqual(RecordingFiles.measured([part, Recording.Part(file: "gone.ts", size: 5)]).map(\.size), [990 * 188 + 3])
        try FileManager.default.removeItem(at: folder.appendingPathComponent("ours.tmp"))
        XCTAssertEqual(RecordingFiles.size(of: DownloadFiles.url(name)), 990 * 188 + 3, "stays when tvOS deletes its own")
        XCTAssertNil(RecordingFiles.keep(received: 0, as: name, unless: [], from: folder), "nothing came yet")
        XCTAssertNil(RecordingFiles.keep(received: 900_000_000, as: name, unless: [], from: folder), "another recording's")
    }
}
