import XCTest
@testable import NuvioTV

/// A Blu-ray posted as its folder (in a RAR set, or file by file without the folders): which
/// files make the disc, the paths they take in it, and the address the player opens as a disc.
final class UsenetDiscFolderTests: XCTestCase {
    func testTheDiscStartsBeforeItsBDMVFolder() {
        XCTAssertEqual(UsenetReleaseResolver.discRoot(of: "Movie.2024/BDMV/STREAM/00800.m2ts"), "Movie.2024/")
        XCTAssertEqual(UsenetReleaseResolver.discRoot(of: "BDMV/STREAM/00001.m2ts"), "")
        XCTAssertEqual(UsenetReleaseResolver.discRoot(of: "Movie\\bdmv\\stream\\00001.m2ts"), "Movie/")
        XCTAssertNil(UsenetReleaseResolver.discRoot(of: "Movie.2024.mkv"))
        XCTAssertNil(UsenetReleaseResolver.discRoot(of: "MyBDMV/STREAM/00001.m2ts"))
    }

    func testABareDiscFileTakesItsPlaceInTheFolder() {
        XCTAssertEqual(UsenetReleaseResolver.loosePath("00800.m2ts"), "BDMV/STREAM/00800.m2ts")
        XCTAssertEqual(UsenetReleaseResolver.loosePath("00800.MPLS"), "BDMV/PLAYLIST/00800.mpls")
        XCTAssertEqual(UsenetReleaseResolver.loosePath("00001.clpi"), "BDMV/CLIPINF/00001.clpi")
        XCTAssertEqual(UsenetReleaseResolver.loosePath("INDEX.BDMV"), "BDMV/index.bdmv")
        XCTAssertEqual(UsenetReleaseResolver.loosePath("MovieObject.bdmv"), "BDMV/MovieObject.bdmv")
        XCTAssertNil(UsenetReleaseResolver.loosePath("Movie.m2ts"))
        XCTAssertNil(UsenetReleaseResolver.loosePath("0080.m2ts"))
        XCTAssertNil(UsenetReleaseResolver.loosePath("sound.bdmv"))
    }

    func testALooseDiscIsItsFilesBesideAPlaylist() throws {
        let names = ["00800.m2ts", "00801.m2ts", "00800.mpls", "00800.clpi", "index.bdmv", "Movie.nfo"]
        let found = try XCTUnwrap(UsenetReleaseResolver.looseDiscFiles(names: names, chosen: 0))
        XCTAssertEqual(found.map(\.index), [0, 1, 2, 3, 4])
        XCTAssertEqual(found.map(\.path), [
            "BDMV/STREAM/00800.m2ts", "BDMV/STREAM/00801.m2ts", "BDMV/PLAYLIST/00800.mpls",
            "BDMV/CLIPINF/00800.clpi", "BDMV/index.bdmv",
        ])
    }

    func testClipsWithoutAPlaylistOrFromSeveralDiscsPlayAlone() {
        XCTAssertNil(UsenetReleaseResolver.looseDiscFiles(names: ["00800.m2ts", "00800.clpi"], chosen: 0))
        let twoDiscs = ["00800.m2ts", "00800.mpls", "00800.m2ts", "00800.mpls"]
        XCTAssertNil(UsenetReleaseResolver.looseDiscFiles(names: twoDiscs, chosen: 0))
        XCTAssertNil(UsenetReleaseResolver.looseDiscFiles(names: ["Movie.mkv", "00800.mpls"], chosen: 0))
    }

    func testASmallFileIsPutTogetherFromItsVolumesArticles() async throws {
        let pool = UsenetConnectionPool(servers: [UsenetServerConfig(
            host: "127.0.0.1", port: 1, useSSL: false, username: nil, password: nil, maxConnections: 1
        )])
        let head = { (text: String) in
            UsenetYEncSegment(data: Data(text.utf8), header: UsenetYEncHeader(), declaredPartSize: text.utf8.count,
                              declaredCRC: nil, computedCRC: 0, crcMatches: nil, fileOffset: 0)
        }
        let volume = { (name: String) in
            UsenetFile(subject: name, name: name, segments: [UsenetSegment(messageID: "\(name)@test", bytes: 8, number: 1)])
        }
        // A playlist stored across the end of one volume and the start of the next.
        var source = UsenetStreamSource(
            name: "00800.mpls", kind: .rar, volumes: [volume("a.rar"), volume("a.r00")],
            extents: [UsenetExtent(volume: 0, offset: 6, length: 2), UsenetExtent(volume: 1, offset: 0, length: 3)],
            firstArticles: [head("headMPLS"), head("010rest!")]
        )
        let articles = UsenetDiscArticles(pool: pool)
        let data = try await articles.sharedContents(of: source)
        XCTAssertEqual(data.map { String(decoding: $0, as: UTF8.self) }, "LS010")
        // Past the volume's articles: no layout to read it by, so a session reads it instead.
        source.extents = [UsenetExtent(volume: 0, offset: 0, length: 40)]
        let beyond = try await articles.sharedContents(of: source)
        XCTAssertNil(beyond)
    }

    func testTheFoldersAddressPlaysAsADisc() {
        let token = UUID().uuidString
        XCTAssertTrue(PlaybackBackendPolicy.isDiscImage("http://127.0.0.1:5000/usenet/\(token)/disc.bdmv"))
        XCTAssertFalse(PlaybackBackendPolicy.isDiscImage("http://127.0.0.1:5000/usenet/\(token)/00800.m2ts"))
        XCTAssertFalse(PlaybackBackendPolicy.isDiscImage("https://example.com/disc.bdmv"))
        XCTAssertNil(UsenetStreamServer.previewURL(for: URL(string: "http://127.0.0.1:5000/usenet/\(token)/disc.bdmv")!))
        XCTAssertNotNil(UsenetStreamServer.previewURL(for: URL(string: "http://127.0.0.1:5000/usenet/\(token)/video.mkv")!))
    }
}
