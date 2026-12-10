import XCTest
@testable import NuvioTV

/// A release's subtitle files posted beside its video (`Movie.en.srt`): which ones are offered,
/// their language, and a file read whole from its articles.
final class UsenetSubtitleFilesTests: XCTestCase {
    private func file(_ name: String, segments: Int = 1) -> UsenetFile {
        UsenetFile(
            subject: "\"\(name)\" yEnc (1/\(segments))",
            name: name,
            segments: (1...segments).map { UsenetSegment(messageID: "\(name)-\($0)@test", bytes: 1000, number: $0) }
        )
    }

    func testTheLanguageIsTheNamesLastShortWord() {
        let named = { (name: String) in UsenetSubtitleFile(name: name, file: self.file(name)).language }
        XCTAssertEqual(named("Movie.2024.1080p.en.srt"), "en")
        XCTAssertEqual(named("Movie_cze.ass"), "cze")
        XCTAssertEqual(named("Movie-pt.vtt"), "pt")
        XCTAssertEqual(named("Movie.2024.1080p.srt"), "und")
        XCTAssertEqual(named("Movie.en1.srt"), "und")
        XCTAssertEqual(named("Subs/Movie.srt"), "und")
    }

    func testTheSubtitlesBesideTheVideoAreOffered() {
        let names = ["Movie.mkv", "Movie.en.srt", "Movie.cs.ass", "Movie.nfo", "Movie.idx", "Movie.sup"]
        let found = UsenetReleaseResolver.subtitleFiles(files: names.map { file($0) }, names: names, mustInclude: nil)
        XCTAssertEqual(found.map(\.name), ["Movie.en.srt", "Movie.cs.ass"])
    }

    func testAnEpisodeTakesOnlyItsOwnSubtitles() {
        let names = ["Show.S01E01.en.srt", "Show.S01E02.en.srt", "Show.S01E02.cs.srt"]
        let found = UsenetReleaseResolver.subtitleFiles(files: names.map { file($0) }, names: names, mustInclude: "S01E02")
        XCTAssertEqual(found.map(\.name), ["Show.S01E02.en.srt", "Show.S01E02.cs.srt"])
    }

    func testRestoredNamesCountAndEmptyFilesDont() {
        let posted = [file("a1b2c3d4"), UsenetFile(subject: "x", name: "Movie.de.srt", segments: [])]
        let names = ["Movie.en.srt", "Movie.de.srt"]
        let found = UsenetReleaseResolver.subtitleFiles(files: posted, names: names, mustInclude: nil)
        XCTAssertEqual(found.map(\.name), ["Movie.en.srt"])
    }

    func testAFileIsPutTogetherAtItsOffsets() {
        let header = UsenetYEncHeader()
        let part = { (text: String, offset: Int) in
            UsenetYEncSegment(data: Data(text.utf8), header: header, declaredPartSize: nil, declaredCRC: nil,
                              computedCRC: 0, crcMatches: nil, fileOffset: offset)
        }
        let data = UsenetWholeFile.assemble([part("world", 6), part("hello ", 0), part("hello ", 0)])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "hello world")
    }
}
