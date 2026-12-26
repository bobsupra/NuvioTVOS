import UIKit
import XCTest
@testable import NuvioTV

/// A return to the app re-checks the posters memory still holds, not every poster seen since launch.
final class PosterReturnRevalidationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testReturnRechecksOnlyThePostersStillInMemory() {
        let records = staleRecords(count: 500)
        let inMemory = Set(records.keys.prefix(40))

        XCTAssertEqual(candidates(records, inMemory: inMemory).count, 40)
        XCTAssertEqual(candidates(records, inMemory: inMemory), inMemory)
        XCTAssertEqual(candidates(records, inMemory: []), [])
    }

    func testHomeRefreshStillRechecksEveryPoster() {
        let records = staleRecords(count: 500)

        XCTAssertEqual(candidates(records, inMemory: [], forceCooldownReset: true), Set(records.keys))
    }

    /// The real cache: 500 posters loaded, the memory limit evicts some one by one, no purge. The
    /// posters come from the disk cache and their host files do not exist: a re-check fails at
    /// once, and its record keeps the time it started.
    func testEvictedPosterIsRecheckedWhenShownAgainNotOnReturn() async throws {
        let urls = (0..<500).map { URL(fileURLWithPath: "/poster-return-tests/\($0).png") }
        let poster = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { $0.fill($0.format.bounds) }
        let loadedAt = Date()
        for url in urls {
            await PosterDiskCache.shared.store(poster, metadata: metadata(validatedAt: loadedAt), for: url)
        }
        var removal = metadata(validatedAt: loadedAt)
        removal.noStore = true
        addTeardownBlock { [removal] in
            // `noStore` removes the stored poster.
            for url in urls { await PosterDiskCache.shared.store(Data(), metadata: removal, for: url) }
        }

        let cache = PosterArtworkCache()
        // The first cards stay mounted: they keep their image after the cache drops it.
        var mountedCards: [URL: UIImage] = [:]
        for url in urls {
            let image = await cache.image(for: url, maxPixelSize: 160)
            if mountedCards.count < 20 { mountedCards[url] = image }
        }
        let evicted = Set(urls.filter { cache.cachedImage(for: $0, maxPixelSize: 160) == nil })
        let released = evicted.subtracting(mountedCards.keys)
        XCTAssertFalse(evicted.isDisjoint(with: mountedCards.keys))
        await cache.revalidateStaleEntries(forceCooldownReset: false, now: loadedAt.addingTimeInterval(7_200))

        let rechecked = Set(await cache.memoryRecordsByURL.filter { $0.value.lastRevalidatedAt != nil }.keys)
        XCTAssertEqual(rechecked.intersection(released).count, 0)
        XCTAssertEqual(rechecked.count, urls.count - released.count)

        let shownAgain = try XCTUnwrap(released.first)
        await PosterDiskCache.shared.refreshMetadata(
            metadata(validatedAt: loadedAt.addingTimeInterval(-7_200)), for: shownAgain
        )
        _ = await cache.image(for: shownAgain, maxPixelSize: 160)
        let record = await cache.memoryRecordsByURL[shownAgain]
        XCTAssertNotNil(record?.lastRevalidatedAt)
    }

    private func candidates(
        _ records: [URL: PosterArtworkCache.MemoryEntryRecord],
        inMemory: Set<URL>,
        forceCooldownReset: Bool = false
    ) -> Set<URL> {
        Set(PosterArtworkCache.revalidationCandidates(
            records: records,
            now: now,
            forceCooldownReset: forceCooldownReset,
            isInMemory: inMemory.contains
        ).map(\.url))
    }

    private func staleRecords(count: Int) -> [URL: PosterArtworkCache.MemoryEntryRecord] {
        Dictionary(uniqueKeysWithValues: (0..<count).map { index in
            (
                URL(string: "https://posters.invalid/\(index).jpg")!,
                PosterArtworkCache.MemoryEntryRecord(
                    maxPixelSize: 600,
                    metadata: metadata(validatedAt: now.addingTimeInterval(-7_200))
                )
            )
        })
    }

    private func metadata(validatedAt: Date) -> PosterHTTPCacheMetadata {
        PosterHTTPCacheMetadata(
            etag: "\"1\"", lastModified: nil, validatedAt: validatedAt, maxAge: 3_600, noCache: false, noStore: false
        )
    }
}
