import Foundation
import XCTest
@testable import NuvioTV

final class PosterDataRequestsTests: XCTestCase {
    private let url = URL(string: "https://example.invalid/poster.jpg")!

    func testConcurrentConsumersShareOneDownload() async {
        let requests = PosterDataRequests()
        let gate = PosterDownloadGate(result: Data([1, 2]))
        let first = await requests.request(url: url, revalidate: false) { await gate.fetch() }
        let second = await requests.request(url: url, revalidate: false) { await gate.fetch() }
        await gate.release()
        let firstData = await first.value
        let secondData = await second.value
        let count = await gate.count
        XCTAssertEqual(firstData, Data([1, 2]))
        XCTAssertEqual(secondData, firstData)
        XCTAssertEqual(count, 1)
    }

    func testDifferentURLsDoNotShareDownloads() async {
        let requests = PosterDataRequests()
        let gate = PosterDownloadGate(result: Data([1]))
        let first = await requests.request(url: url, revalidate: false) { await gate.fetch() }
        let otherURL = URL(string: "https://example.invalid/other.jpg")!
        let second = await requests.request(url: otherURL, revalidate: false) { await gate.fetch() }
        await gate.release()
        _ = await first.value
        _ = await second.value
        let count = await gate.count
        XCTAssertEqual(count, 2)
    }

    func testForcedRefreshDoesNotJoinNormalDownload() async {
        let requests = PosterDataRequests()
        let gate = PosterDownloadGate(result: Data([1]))
        let normal = await requests.request(url: url, revalidate: false) { await gate.fetch() }
        let refresh = await requests.request(url: url, revalidate: true) { await gate.fetch() }
        await gate.release()
        _ = await normal.value
        _ = await refresh.value
        let count = await gate.count
        XCTAssertEqual(count, 2)
    }

    func testConcurrentForcedRefreshesShareOneDownload() async {
        let requests = PosterDataRequests()
        let gate = PosterDownloadGate(result: Data([3]))
        let first = await requests.request(url: url, revalidate: true) { await gate.fetch() }
        let second = await requests.request(url: url, revalidate: true) { await gate.fetch() }
        await gate.release()
        _ = await first.value
        _ = await second.value
        let count = await gate.count
        XCTAssertEqual(count, 1)
    }

    func testFailureDoesNotPreventRetry() async {
        let requests = PosterDataRequests()
        let gate = PosterDownloadGate(result: nil)
        await gate.release()
        let first = await requests.request(url: url, revalidate: false) { await gate.fetch() }
        let failedData = await first.value
        XCTAssertNil(failedData)
        let retry = await requests.request(url: url, revalidate: false) { Data([4]) }
        let retryData = await retry.value
        XCTAssertEqual(retryData, Data([4]))
    }

    func testCompletedBytesAreNotRetainedAsAnotherCache() async {
        let requests = PosterDataRequests()
        let first = await requests.request(url: url, revalidate: false) { Data([1]) }
        let firstData = await first.value
        XCTAssertEqual(firstData, Data([1]))
        let next = await requests.request(url: url, revalidate: false) { Data([2]) }
        let nextData = await next.value
        XCTAssertEqual(nextData, Data([2]))
    }
}

private actor PosterDownloadGate {
    let result: Data?
    private(set) var count = 0
    private var released = false
    private var waiters: [CheckedContinuation<Data?, Never>] = []

    init(result: Data?) { self.result = result }

    func fetch() async -> Data? {
        count += 1
        if released { return result }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume(returning: result) }
    }
}

final class PosterArtworkRevalidationTests: XCTestCase {
    func testPosterArtworkCachePolicyVolatileHostsIncludesPictorium() {
        XCTAssertTrue(PosterArtworkCachePolicy.isVolatile(URL(string: "https://pictorium.elfhosted.com/api/poster/movie/550")!))
        XCTAssertTrue(PosterArtworkCachePolicy.isVolatile(URL(string: "https://cdn.pictorium.elfhosted.com/poster.jpg")!))
        XCTAssertTrue(PosterArtworkCachePolicy.isVolatile(URL(string: "https://pictorium.app/poster.jpg")!))
        XCTAssertFalse(PosterArtworkCachePolicy.isVolatile(URL(string: "https://pictorium.elfhosted.com.evil.test/a.jpg")!))
        XCTAssertFalse(PosterArtworkCachePolicy.isVolatile(URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg")!))
    }

    func testPosterHTTPCacheMetadataParsingAndFreshness() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let pictoriumURL = URL(string: "https://pictorium.elfhosted.com/api/poster/movie/550")!
        let selfHostedURL = URL(string: "https://posters.myserver.test/api/poster/movie/550")!
        let tmdbURL = URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg")!

        let noCacheResponse = HTTPURLResponse(
            url: selfHostedURL,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: [
                "Cache-Control": "no-cache, max-age=0, must-revalidate",
                "ETag": "W/\"rank-1\""
            ]
        )!
        let noCacheMeta = PosterArtworkCachePolicy.parseHTTPCacheMetadata(from: noCacheResponse, now: now)
        XCTAssertTrue(noCacheMeta.noCache)
        XCTAssertFalse(noCacheMeta.noStore)
        XCTAssertEqual(noCacheMeta.maxAge, 0)
        XCTAssertEqual(noCacheMeta.etag, "W/\"rank-1\"")
        XCTAssertTrue(PosterArtworkCachePolicy.shouldTrackRevalidation(url: selfHostedURL, metadata: noCacheMeta))
        XCTAssertFalse(PosterArtworkCachePolicy.isDiskEntryFresh(
            url: selfHostedURL,
            metadata: noCacheMeta,
            fileModified: now,
            now: now
        ))

        let longMaxAgeResponse = HTTPURLResponse(
            url: pictoriumURL,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: [
                "Cache-Control": "public, max-age=14400",
                "ETag": "\"abc\""
            ]
        )!
        let pictoriumMeta = PosterArtworkCachePolicy.parseHTTPCacheMetadata(from: longMaxAgeResponse, now: now)
        XCTAssertEqual(pictoriumMeta.maxAge, 14400)
        // Volatile host caps freshness at volatileTTL (15 min) even when max-age is 4h.
        XCTAssertTrue(PosterArtworkCachePolicy.isDiskEntryFresh(
            url: pictoriumURL,
            metadata: pictoriumMeta,
            fileModified: now,
            now: now.addingTimeInterval(14 * 60),
            volatileTTL: 15 * 60
        ))
        XCTAssertFalse(PosterArtworkCachePolicy.isDiskEntryFresh(
            url: pictoriumURL,
            metadata: pictoriumMeta,
            fileModified: now,
            now: now.addingTimeInterval(16 * 60),
            volatileTTL: 15 * 60
        ))

        // Non-volatile host honors its server max-age.
        XCTAssertTrue(PosterArtworkCachePolicy.isDiskEntryFresh(
            url: tmdbURL,
            metadata: pictoriumMeta,
            fileModified: now,
            now: now.addingTimeInterval(3 * 60 * 60),
            volatileTTL: 15 * 60
        ))
        XCTAssertFalse(PosterArtworkCachePolicy.isDiskEntryFresh(
            url: tmdbURL,
            metadata: pictoriumMeta,
            fileModified: now,
            now: now.addingTimeInterval(5 * 60 * 60),
            volatileTTL: 15 * 60
        ))

        // Self-hosted domain with ETag only tracks revalidation after defaultTTL.
        let etagOnlyMeta = PosterHTTPCacheMetadata(
            etag: "\"v1\"",
            lastModified: nil,
            validatedAt: now,
            maxAge: nil,
            noCache: false,
            noStore: false
        )
        XCTAssertTrue(PosterArtworkCachePolicy.shouldTrackRevalidation(url: selfHostedURL, metadata: etagOnlyMeta))
        XCTAssertTrue(PosterArtworkCachePolicy.isDiskEntryFresh(
            url: selfHostedURL,
            metadata: etagOnlyMeta,
            fileModified: now,
            now: now.addingTimeInterval(23 * 60 * 60),
            defaultTTL: 24 * 60 * 60
        ))
        XCTAssertFalse(PosterArtworkCachePolicy.isDiskEntryFresh(
            url: selfHostedURL,
            metadata: etagOnlyMeta,
            fileModified: now,
            now: now.addingTimeInterval(25 * 60 * 60),
            defaultTTL: 24 * 60 * 60
        ))
    }

    func testPosterDiskCacheStoresAndRefreshesMetadata() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PosterDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = PosterDiskCache(directory: tempDir)
        let url = URL(string: "https://pictorium.elfhosted.com/api/poster/movie/550")!
        let initialTime = Date().addingTimeInterval(-3600)
        let initialMeta = PosterHTTPCacheMetadata(
            etag: "\"rank-1\"",
            lastModified: "Sat, 12 Dec 2026 10:00:00 GMT",
            validatedAt: initialTime,
            maxAge: 14400,
            noCache: false,
            noStore: false
        )

        await cache.store(Data([1, 2, 3]), metadata: initialMeta, for: url)
        let firstRead = await cache.data(for: url)
        XCTAssertEqual(firstRead?.data, Data([1, 2, 3]))
        XCTAssertEqual(firstRead?.metadata?.etag, "\"rank-1\"")
        XCTAssertEqual(firstRead?.isFresh, false)

        let refreshedTime = Date()
        let refreshedMeta = PosterHTTPCacheMetadata(
            etag: "\"rank-2\"",
            lastModified: nil,
            validatedAt: refreshedTime,
            maxAge: 14400,
            noCache: false,
            noStore: false
        )
        await cache.refreshMetadata(refreshedMeta, for: url)
        let secondRead = await cache.data(for: url, now: refreshedTime.addingTimeInterval(60))
        XCTAssertEqual(secondRead?.metadata?.etag, "\"rank-2\"")
        XCTAssertEqual(secondRead?.isFresh, true)

        let noStoreMeta = PosterHTTPCacheMetadata(
            etag: nil,
            lastModified: nil,
            validatedAt: refreshedTime,
            maxAge: 0,
            noCache: true,
            noStore: true
        )
        await cache.store(Data([9, 9]), metadata: noStoreMeta, for: url)
        let thirdRead = await cache.data(for: url)
        XCTAssertNil(thirdRead)
    }

    func testPosterDiskCacheTrimsFolderLeftAboveCapOnFirstStore() async throws {
        let fileManager = FileManager.default
        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("PosterDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: tempDir) }
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Earlier launches each wrote less than the trim interval and left 5 KB, oldest first.
        let poster = Data(repeating: 7, count: 1024)
        let oldest = Date().addingTimeInterval(-3600)
        let left = (0..<5).map { tempDir.appendingPathComponent("left-\($0)") }
        for (index, file) in left.enumerated() {
            try poster.write(to: file)
            try fileManager.setAttributes(
                [.modificationDate: oldest.addingTimeInterval(Double(index) * 60)],
                ofItemAtPath: file.path
            )
        }

        let cache = PosterDiskCache(directory: tempDir, maximumBytes: 4 * 1024)
        let url = URL(string: "https://example.invalid/poster.jpg")!
        await cache.store(poster, for: url)

        XCTAssertEqual(left.map { fileManager.fileExists(atPath: $0.path) }, [false, false, true, true, true])
        let stored = await cache.data(for: url)
        XCTAssertEqual(stored?.data, poster)

        // Only the first write sweeps: the next one waits for a full batch, as before.
        let late = tempDir.appendingPathComponent("late")
        try poster.write(to: late)
        try fileManager.setAttributes([.modificationDate: oldest], ofItemAtPath: late.path)
        await cache.store(poster, for: URL(string: "https://example.invalid/other.jpg")!)
        XCTAssertTrue(fileManager.fileExists(atPath: late.path))
    }

    @MainActor
    func testAutomaticRefreshItemsMatchPrefixDetectsPosterURLChanges() {
        func makeMeta(id: String, poster: String?, landscape: String? = nil) -> NuvioMeta {
            NuvioMeta(
                id: id,
                name: "Title \(id)",
                description: nil,
                posterUrl: poster,
                backgroundUrl: nil,
                logoUrl: nil,
                imdbId: id,
                tmdbId: nil,
                type: "movie",
                year: 2026,
                genres: nil,
                rating: nil,
                releaseInfo: nil,
                runtime: nil,
                cast: nil,
                director: nil,
                writer: nil,
                certification: nil,
                country: nil,
                released: nil,
                videos: nil,
                landscapePosterUrl: landscape
            )
        }

        let current = [
            makeMeta(id: "tt1", poster: "https://pictorium.elfhosted.com/p/1.jpg?rank=1"),
            makeMeta(id: "tt2", poster: "https://pictorium.elfhosted.com/p/2.jpg?rank=2")
        ]
        let same = [
            makeMeta(id: "tt1", poster: "https://pictorium.elfhosted.com/p/1.jpg?rank=1"),
            makeMeta(id: "tt2", poster: "https://pictorium.elfhosted.com/p/2.jpg?rank=2")
        ]
        let changedPosterURL = [
            makeMeta(id: "tt1", poster: "https://pictorium.elfhosted.com/p/1.jpg?rank=2"),
            makeMeta(id: "tt2", poster: "https://pictorium.elfhosted.com/p/2.jpg?rank=1")
        ]
        let omittedFreshPoster = [
            makeMeta(id: "tt1", poster: nil),
            makeMeta(id: "tt2", poster: "https://pictorium.elfhosted.com/p/2.jpg?rank=2")
        ]

        XCTAssertTrue(TVHomeStore.automaticRefreshItemsMatchPrefix(current: current, fresh: same))
        XCTAssertFalse(TVHomeStore.automaticRefreshItemsMatchPrefix(current: current, fresh: changedPosterURL))
        XCTAssertTrue(TVHomeStore.automaticRefreshItemsMatchPrefix(current: current, fresh: omittedFreshPoster))
    }
}
