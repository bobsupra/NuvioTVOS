import XCTest
@testable import NuvioTV

/// The NZB disk cache: entries live 14 days since their last use, and an NZB the indexer
/// refused with HTTP 429 isn't asked for again until its Retry-After.
final class UsenetNZBCacheTests: XCTestCase {
    private func uniqueURL() -> URL {
        URL(string: "https://indexer.example/api?t=get&id=\(UUID().uuidString)")!
    }

    func testRetryAfterInSecondsOrAsADateWithinLimits() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(UsenetNZBCache.refusalDelay(retryAfter: nil, now: now), UsenetNZBCache.refusalDefault)
        XCTAssertEqual(UsenetNZBCache.refusalDelay(retryAfter: "", now: now), UsenetNZBCache.refusalDefault)
        XCTAssertEqual(UsenetNZBCache.refusalDelay(retryAfter: "120", now: now), 120)
        XCTAssertEqual(UsenetNZBCache.refusalDelay(retryAfter: "999999", now: now), UsenetNZBCache.refusalLongest)
        XCTAssertEqual(UsenetNZBCache.refusalDelay(retryAfter: "soon", now: now), UsenetNZBCache.refusalDefault)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let inAnHour = formatter.string(from: now.addingTimeInterval(3600))
        XCTAssertEqual(UsenetNZBCache.refusalDelay(retryAfter: inAnHour, now: now), 3600, accuracy: 1)
    }

    func testARefusedNZBIsNotAskedForUntilItsTime() {
        let url = uniqueURL()
        let now = Date()
        XCTAssertNil(UsenetNZBCache.refusedUntil(url, now: now))
        UsenetNZBCache.noteRefused(url, retryAfter: "60", now: now)
        let until = UsenetNZBCache.refusedUntil(url, now: now)
        XCTAssertNotNil(until)
        XCTAssertEqual(until?.timeIntervalSince(now) ?? 0, 60, accuracy: 1)
        XCTAssertNil(UsenetNZBCache.refusedUntil(url, now: now.addingTimeInterval(61)), "asked again once its time passed")
        XCTAssertNil(UsenetNZBCache.refusedUntil(url, now: now), "the expired note is gone")
    }

    func testUsingAnEntryStartsItsLifetimeAgain() throws {
        let url = uniqueURL()
        UsenetNZBCache.store(Data("<nzb></nzb>".utf8), for: url)
        defer { UsenetNZBCache.remove(url) }
        let file = UsenetNZBCache.directory.appendingPathComponent(UsenetNZBCache.key(for: url))
        let tenDaysAgo = Date().addingTimeInterval(-10 * 24 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: file.path)

        XCTAssertNotNil(UsenetNZBCache.cached(url))
        let modified = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        XCTAssertLessThan(Date().timeIntervalSince(modified), 60)
    }
}
