import XCTest
@testable import NuvioTV

final class InAppDownloadTests: XCTestCase {
    private let torrent = "0123456789abcdef0123456789abcdef01234567"

    private func stream(url: String? = nil, hash: String? = nil) -> NuvioStream {
        NuvioStream(url: url, name: "A", description: nil, addonName: "B", infoHash: hash, filename: "Film.mkv")
    }

    func testNuvioDownloadsOnlyWhatTvOSCant() {
        let usenet = stream(url: UsenetStreamSpec(nzbURL: URL(string: "https://example.com/a.nzb")!).url.absoluteString)
        for debrid in [true, false] {
            for p2p in [true, false] {
                XCTAssertEqual(DownloadLink.way(for: stream(url: "https://example.com/film.mkv"), hasDebrid: debrid, hasP2P: p2p), .system)
                XCTAssertEqual(DownloadLink.way(for: usenet, hasDebrid: debrid, hasP2P: p2p), .inApp)
                XCTAssertNil(DownloadLink.way(for: stream(url: "https://example.com/live/index.m3u8"), hasDebrid: debrid, hasP2P: p2p))
            }
        }
        XCTAssertEqual(DownloadLink.way(for: stream(hash: torrent), hasDebrid: true, hasP2P: true), .system, "debrid goes on while the Apple TV sleeps")
        XCTAssertEqual(DownloadLink.way(for: stream(hash: torrent), hasDebrid: false, hasP2P: true), .inApp)
        XCTAssertNil(DownloadLink.way(for: stream(hash: torrent), hasDebrid: false, hasP2P: false))
        XCTAssertNil(DownloadLink.obstacle(for: usenet))
    }

    func testWhatGoesOnWhileTheAppleTVSleeps() {
        func item(_ link: String, inApp: Bool, torrent: Bool = false) -> DownloadItem {
            var item = DownloadItem(
                id: "1", key: link, meta: NuvioMeta(id: "tt1", name: "Film", type: "movie"), episode: nil, episodes: [], subtitles: [], source: "Add-on",
                filename: "Film.mkv", videoHash: nil, added: Date(), link: link, headers: [:]
            )
            item.inApp = inApp
            if torrent { item.torrent = DownloadItem.Torrent(stream(hash: self.torrent)) }
            return item
        }
        let usenet = item(UsenetStreamSpec(nzbURL: URL(string: "https://example.com/a.nzb")!).url.absoluteString, inApp: true)
        let p2p = item("magnet:?xt=urn:btih:\(torrent)", inApp: true, torrent: true)
        let own = item("http://127.0.0.1:7000/film.mkv", inApp: true)
        let link = item("https://example.com/film.mkv", inApp: false)
        for one in [usenet, p2p, own, link] {
            XCTAssertTrue(one.mayRun(isInFront: true, isWoken: false))
            XCTAssertEqual(one.mayRun(isInFront: false, isWoken: false), one == link, "tvOS downloads a link by itself")
        }
        XCTAssertEqual([usenet, p2p, own, link].map { $0.mayRun(isInFront: false, isWoken: true) }, [true, true, false, true])
        XCTAssertEqual([usenet, p2p, own, link].map(\.goesOnInSleep), [true, true, false, false])
        var paused = usenet
        paused.state = .paused
        XCTAssertFalse(paused.goesOnInSleep)
    }

    /// Without both tvOS refuses to be asked, and nothing says so.
    func testTvOSMayWakeNuvioForThem() {
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        XCTAssertEqual(permitted?.contains(SleepDownloads.identifier), true)
        XCTAssertEqual((Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("processing"), true)
    }

    // MARK: Going on from what is here

    private func write(_ film: Data, over here: Data?, known: Int64) async throws -> (file: Data, from: Int64) {
        let part = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: part) }
        try here?.write(to: part)
        let first = Box<Int64>(-1)
        try await InAppDownload.write(Int64(film.count), into: part, expecting: known, pace: DownloadPace(), progress: { _, _ in }) { offset in
            if first.value < 0 { first.value = offset }
            return film[Int(offset)..<min(film.count, Int(offset) + 700)]
        }
        return (try Data(contentsOf: part), first.value)
    }

    func testADownloadGoesOnFromWhereItStopped() async throws {
        let film = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 * 7) })
        let whole = try await write(film, over: nil, known: 0)
        XCTAssertEqual(whole.file, film)
        let rest = try await write(film, over: film.prefix(4_321), known: 10_000)
        XCTAssertEqual(rest.file, film)
        XCTAssertEqual(rest.from, 4_321)
        let other = try await write(film, over: Data(count: 4_321), known: 9_999)
        XCTAssertEqual(other.file, film, "a part of another file is of no use")
        XCTAssertEqual(other.from, 0)
        let longer = try await write(film, over: Data(count: 12_000), known: 10_000)
        XCTAssertEqual(longer.file, film)
    }

    func testAReleaseThatEndsEarlyIsNotAFilm() async throws {
        let part = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: part) }
        do {
            try await InAppDownload.write(100, into: part, expecting: 0, pace: DownloadPace(), progress: { _, _ in }) { $0 == 0 ? Data(count: 60) : Data() }
            XCTFail("it was taken for whole")
        } catch { XCTAssertEqual(error as? InAppDownload.Problem, .damaged) }
        XCTAssertEqual(DownloadFiles.size(part), 60, "what is here stays for the next time")
    }

    func testADownloadLeavesTheSourceListSomeConnections() {
        XCTAssertEqual([1, 2, 8, 20, 50].map(InAppDownload.connections), [1, 1, 4, 12, 42])
    }

    // MARK: The speed limit

    func testTheLimitHolds() async throws {
        let pace = DownloadPace()
        let clock = ContinuousClock()
        let free = try await clock.measure { for _ in 0..<50 { try await pace.wait(for: 1_000_000) } }
        XCTAssertLessThan(free, .milliseconds(200), "without a limit nothing waits")
        await pace.set(10_000_000)
        let limited = try await clock.measure { for _ in 0..<20 { try await pace.wait(for: 1_000_000) } }
        // 20 MB at 10 MB/s, less the second it may catch up.
        XCTAssertGreaterThan(limited, .milliseconds(900))
        XCTAssertLessThan(limited, .milliseconds(2_500))
    }
}

private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
