import XCTest
@testable import NuvioTV

/// A reopened debrid/HTTP stream must reuse its on-disk cache. The cache directory is chosen by
/// `resolveVerifiedSession`, so these tests pin that a stable content identity (media key or torrent
/// identity) maps to one `content_v1_` session across changing URLs, while a URL-only request with no
/// HTTP validators deliberately falls into a fresh `url_v2_` session every open.
final class CacheSessionKeyReuseTests: XCTestCase {

    private var tempRoots: [URL] = []

    override func tearDown() async throws {
        for root in tempRoots { try? FileManager.default.removeItem(at: root) }
        tempRoots.removeAll()
        try await super.tearDown()
    }

    private func makeTempCacheRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheKeyReuse_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempRoots.append(root)
        return root
    }

    private func probe(length: Int64 = 3_235_955_236, etag: String? = nil, lastModified: String? = nil) -> StreamProbeResult {
        StreamProbeResult(supportsRange: true, contentLength: length, etag: etag, lastModified: lastModified)
    }

    // MARK: - The bug the fix sidesteps

    func testURLOnlyRequestWithoutValidatorsGetsFreshSessionEachOpen() async {
        let root = makeTempCacheRoot()
        let url = URL(string: "https://stremthru.example/stream?token=AAA")!
        let first = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: url, probe: probe(), headers: [:], cacheFileIdentity: nil,
            canonicalMediaKey: nil, filename: "ep.mkv", cacheRoot: root
        )
        let second = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: url, probe: probe(), headers: [:], cacheFileIdentity: nil,
            canonicalMediaKey: nil, filename: "ep.mkv", cacheRoot: root
        )
        XCTAssertTrue(first.sessionID.hasPrefix("url_v2_"))
        XCTAssertNotEqual(first.sessionID, second.sessionID, "No identity and no validators must isolate each open")
    }

    func testURLRequestWithValidatorsReusesSession() async {
        let root = makeTempCacheRoot()
        let url = URL(string: "https://host.example/file.mkv")!
        let strongProbe = probe(etag: "\"abc123\"", lastModified: "Wed, 01 Jan 2025 00:00:00 GMT")
        let first = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: url, probe: strongProbe, headers: [:], cacheFileIdentity: nil,
            canonicalMediaKey: nil, filename: "f.mkv", cacheRoot: root
        )
        PlaybackStreamDiskCache.writeManifest(
            first.manifest, to: root.appendingPathComponent(first.sessionID, isDirectory: true)
        )
        let second = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: url, probe: strongProbe, headers: [:], cacheFileIdentity: nil,
            canonicalMediaKey: nil, filename: "f.mkv", cacheRoot: root
        )
        XCTAssertTrue(first.sessionID.hasPrefix("url_v2_"))
        XCTAssertEqual(first.sessionID, second.sessionID, "Same URL + validators must reuse the session")
    }

    // MARK: - Torrent identity

    func testTorrentIdentityReusesSessionAcrossChangingURLs() async {
        let root = makeTempCacheRoot()
        let identity = PlaybackCacheFileIdentity(
            infoHash: "0123456789abcdef0123456789abcdef01234567", fileIndex: 0
        )
        XCTAssertNotNil(identity)
        let first = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: URL(string: "https://debrid.example/a")!, probe: probe(), headers: [:],
            cacheFileIdentity: identity, canonicalMediaKey: "tt9:1:1", filename: "t.mkv", cacheRoot: root
        )
        PlaybackStreamDiskCache.writeManifest(
            first.manifest, to: root.appendingPathComponent(first.sessionID, isDirectory: true)
        )
        let second = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: URL(string: "https://debrid.example/b")!, probe: probe(), headers: [:],
            cacheFileIdentity: identity, canonicalMediaKey: "tt9:1:1", filename: "t.mkv", cacheRoot: root
        )
        XCTAssertTrue(first.sessionID.hasPrefix("content_v1_"))
        XCTAssertEqual(first.sessionID, second.sessionID)
    }

    // MARK: - Store-reference identity (stremthru / AIOStreams debrid)

    func testStoreRefReusesSameSessionAcrossChangingDownloadLinks() async {
        let root = makeTempCacheRoot()
        // Same stremthru store id, but the volatile RD /d/ download link differs between opens.
        let urlA = URL(string: "https://stremthru.example/_/strem/st:store:rd:OJLZNEPKVV7JY::x/real-debrid.com/d/AAAA/ep.mkv")!
        let urlB = URL(string: "https://stremthru.example/_/strem/st:store:rd:OJLZNEPKVV7JY::x/real-debrid.com/d/ZZZZ/ep.mkv")!
        let idA = PlaybackCacheFileIdentity(storeRef: urlA.absoluteString)
        XCTAssertEqual(idA?.cacheKey, "store:rd:OJLZNEPKVV7JY")

        let first = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: urlA, probe: probe(), headers: [:], cacheFileIdentity: idA,
            canonicalMediaKey: "tt1:1:2", filename: "ep.mkv", cacheRoot: root
        )
        PlaybackStreamDiskCache.writeManifest(
            first.manifest, to: root.appendingPathComponent(first.sessionID, isDirectory: true)
        )
        let second = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: urlB, probe: probe(), headers: [:],
            cacheFileIdentity: PlaybackCacheFileIdentity(storeRef: urlB.absoluteString),
            canonicalMediaKey: "tt1:1:2", filename: "ep.mkv", cacheRoot: root
        )
        XCTAssertTrue(first.sessionID.hasPrefix("content_v1_"))
        XCTAssertEqual(first.sessionID, second.sessionID, "Same store id must reuse the cache session across download-link churn")
    }

    func testDifferentStoreRefsGetDifferentSessions() async {
        let root = makeTempCacheRoot()
        // Two different files of the same title (e.g. two releases) carry different store ids.
        let big = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: URL(string: "https://x/st:store:rd:X7XAOSTQE6662/a")!, probe: probe(length: 6_000_000_000),
            headers: [:], cacheFileIdentity: PlaybackCacheFileIdentity(storeRef: "st:store:rd:X7XAOSTQE6662"),
            canonicalMediaKey: "tt1:0:0", filename: "r1.mkv", cacheRoot: root
        )
        let small = await PlaybackStreamCacheManager.shared.resolveVerifiedSession(
            for: URL(string: "https://x/st:store:rd:3QI2CQXLTP4TM/b")!, probe: probe(length: 900_000_000),
            headers: [:], cacheFileIdentity: PlaybackCacheFileIdentity(storeRef: "st:store:rd:3QI2CQXLTP4TM"),
            canonicalMediaKey: "tt1:0:0", filename: "r2.mkv", cacheRoot: root
        )
        XCTAssertNotEqual(big.sessionID, small.sessionID)
    }

    func testStoreRefParsing() {
        XCTAssertEqual(
            PlaybackCacheFileIdentity(storeRef: "https://host/_/strem/st:store:rd:X7XAOSTQE6662::stremthru/x")?.cacheKey,
            "store:rd:X7XAOSTQE6662"
        )
        // Percent-encoded path still parses.
        XCTAssertEqual(
            PlaybackCacheFileIdentity(storeRef: "https://host/path%2Fst:store:pm:ABC123%2Ffile")?.cacheKey,
            "store:pm:ABC123"
        )
        XCTAssertNil(PlaybackCacheFileIdentity(storeRef: "https://host/plain/file.mkv"))
        XCTAssertNil(PlaybackCacheFileIdentity(storeRef: nil))
    }

    // MARK: - Identity construction

    func testCacheFileIdentityConstruction() {
        XCTAssertEqual(
            PlaybackCacheFileIdentity(infoHash: "0123456789ABCDEF0123456789abcdef01234567", fileIndex: 3)?.cacheKey,
            "torrent:0123456789abcdef0123456789abcdef01234567:3"
        )
        XCTAssertNil(PlaybackCacheFileIdentity(infoHash: "tooshort", fileIndex: 0))
        XCTAssertNil(PlaybackCacheFileIdentity(infoHash: "0123456789abcdef0123456789abcdef01234567", fileIndex: -1))
    }
}
