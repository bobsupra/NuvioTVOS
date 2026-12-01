import XCTest
@testable import NuvioTV

/// A review opens in parts the remote moves through, so a long one reads to its end.
final class CommentReadingPartsTests: XCTestCase {
    func testParagraphsArePartsAndEmptyLinesGo() {
        let text = "First paragraph.\r\n\r\nSecond one.\n\n\n  Third.  "
        XCTAssertEqual(CommentReadingParts.split(text), ["First paragraph.", "Second one.", "Third."])
        XCTAssertEqual(CommentReadingParts.split("  \n "), [])
    }

    func testALongParagraphIsCutAfterSentencesAndKeepsEveryWord() {
        let sentence = "This sentence is about sixty characters long, more or less. "
        let paragraph = String(repeating: sentence, count: 20).trimmingCharacters(in: .whitespaces)
        let parts = CommentReadingParts.split(paragraph, limit: 200)
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 200 }, parts.map(\.count).description)
        XCTAssertTrue(parts.allSatisfy { $0.hasSuffix(".") }, "cut after a sentence")
        XCTAssertEqual(parts.joined(separator: " "), paragraph)
    }

    func testASentenceLongerThanAPartIsCutBetweenWords() {
        let sentence = Array(repeating: "word", count: 120).joined(separator: " ") + "."
        let parts = CommentReadingParts.split(sentence, limit: 100)
        XCTAssertGreaterThan(parts.count, 4)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 100 })
        XCTAssertEqual(parts.joined(separator: " "), sentence)
    }
}
