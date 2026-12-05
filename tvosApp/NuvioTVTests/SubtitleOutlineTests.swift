import UIKit
import XCTest
import AetherEngine
@testable import NuvioTV

final class SubtitleOutlineTests: XCTestCase {
    private func appearance(outline: CGFloat = 3) -> SubtitleTextAppearance {
        SubtitleTextAppearance(
            fontSize: 55, bold: false, color: .white, opacity: 1,
            outlineColor: .black, outlineWidth: outline, kerning: 0, alignment: .center
        )
    }

    func testSettingsFontNames() {
        XCTAssertEqual(SubtitleFontFamily(styleFontName: "System"), .system)
        XCTAssertEqual(SubtitleFontFamily(styleFontName: "Rounded"), .rounded)
        XCTAssertEqual(SubtitleFontFamily(styleFontName: "Serif"), .serif)
        XCTAssertEqual(SubtitleFontFamily(styleFontName: "Monospace"), .monospaced)
        XCTAssertEqual(SubtitleFontFamily(styleFontName: "Monospaced"), .monospaced)
        XCTAssertEqual(SubtitleFontFamily(styleFontName: "Georgia"), .named("Georgia"))
    }

    func testSettingsFontIsUsed() throws {
        var helvetica = appearance()
        helvetica.fontFamily = .named("Helvetica Neue")
        let text = SubtitleAttributedText.make(plain: "Ahoj", appearance: helvetica)
        let font = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(font.pointSize, 55)
        if UIFont(name: "Helvetica Neue", size: 55) != nil {
            XCTAssertEqual(font.familyName, "Helvetica Neue")
        }

        // A face that isn't installed falls back to the system font, bold kept.
        let missing = SubtitleAttributedText.font(size: 40, bold: true, italic: false, name: nil,
                                                  family: .named("No Such Face"))
        XCTAssertEqual(missing.familyName, UIFont.systemFont(ofSize: 40).familyName)
        XCTAssertTrue(missing.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    func testRunsKeepTheirStyle() throws {
        let runs = [
            SubtitleTextRun(text: "Ahoj ", color: nil),
            SubtitleTextRun(text: "světe", color: SubtitleColor(r: 255, g: 0, b: 0), isBold: true, isItalic: true, isUnderlined: true),
        ]
        let text = SubtitleAttributedText.make(runs: runs, appearance: appearance())
        XCTAssertEqual(text.string, "Ahoj světe")

        let plainFont = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertFalse(plainFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        XCTAssertEqual(plainFont.pointSize, 55)

        let styled = 5
        let styledFont = try XCTUnwrap(text.attribute(.font, at: styled, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(styledFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        XCTAssertTrue(styledFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertNotNil(text.attribute(.underlineStyle, at: styled, effectiveRange: nil))
        let color = try XCTUnwrap(text.attribute(.foregroundColor, at: styled, effectiveRange: nil) as? UIColor)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        XCTAssertEqual(red, 1, accuracy: 0.01)
        XCTAssertEqual(green, 0, accuracy: 0.01)
    }

    func testOutlineIsStrokeOnlyInTheOutlineColor() throws {
        let text = SubtitleAttributedText.make(plain: "Pěkný den", appearance: appearance())
        let outline = try XCTUnwrap(SubtitleAttributedText.outline(of: text, appearance: appearance()))
        XCTAssertEqual(outline.string, text.string)
        // Twice the outline width (the fill covers the inner half), in percent of 55 pt.
        let stroke = try XCTUnwrap(outline.attribute(.strokeWidth, at: 0, effectiveRange: nil) as? CGFloat)
        XCTAssertEqual(stroke, 6 / 55 * 100, accuracy: 0.001)
        XCTAssertEqual(outline.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, UIColor.black)
        XCTAssertNil(SubtitleAttributedText.outline(of: text, appearance: appearance(outline: 0)))
    }

    func testSizeLeavesRoomForTheOutlineAndWraps() {
        let text = SubtitleAttributedText.make(plain: "Pěkný den, jak se máš?", appearance: appearance())
        let oneLine = OutlinedSubtitleLabel.fittingSize(of: text, padding: 4, maxWidth: nil)
        let wrapped = OutlinedSubtitleLabel.fittingSize(of: text, padding: 4, maxWidth: oneLine.width / 2)
        XCTAssertGreaterThan(oneLine.width, 8)
        XCTAssertGreaterThan(wrapped.height, oneLine.height)
        XCTAssertLessThanOrEqual(wrapped.width, oneLine.width / 2 + 1)
    }

    private func cues(_ lines: [String]) -> [SubtitleCue] {
        lines.enumerated().map { SubtitleCue(id: $0.offset, startTime: 0, endTime: 1, body: .text($0.element)) }
    }

    func testDetectsAPreFlippedFileButNotACorrectOne() {
        // From a real pre-flipped Hebrew SRT: punctuation first, dash and opening quote last.
        let preFlipped = [".עד שהיא הופיעה", "...בהתחלה, היה רק אוקיינוס", ",ברבות הימים", ".הנה היא-", "מואנה, הזמן ללמוד\""]
        XCTAssertTrue(PreFlippedSubtitles.detect(in: cues(preFlipped)))
        XCTAssertFalse(PreFlippedSubtitles.detect(in: cues(["עד שהיא הופיעה.", "...ואז הכול השתנה", "- מה קורה?", "בסדר."])))
        XCTAssertFalse(PreFlippedSubtitles.detect(in: cues(["Hello.", ".NET is fine", "...and then", "...and again"])))
    }

    func testPreFlippedLinesGetTheirPunctuationBack() {
        func unflipped(_ line: String) -> String {
            SubtitleAttributedText.make(plain: line, appearance: appearance(), preFlipped: true).string
        }
        XCTAssertEqual(unflipped(".עד שהיא הופיעה"), "עד שהיא הופיעה.")
        XCTAssertEqual(unflipped("...בהתחלה, היה רק אוקיינוס"), "בהתחלה, היה רק אוקיינוס...")
        XCTAssertEqual(unflipped(".הנה היא-"), "-הנה היא.")
        XCTAssertEqual(unflipped("?מה קורה -"), "- מה קורה?")
        XCTAssertEqual(unflipped("מואנה, הזמן ללמוד\""), "\"מואנה, הזמן ללמוד")
        // Brackets around a line already read right in a left-to-right player, so they stay put.
        XCTAssertEqual(unflipped("(צוחק)"), "(צוחק)")
        XCTAssertEqual(unflipped(".(צוחק)"), "(צוחק).")
        // Line by line, and only the lines in Hebrew or Arabic.
        XCTAssertEqual(unflipped(".שורה\n?שנייה\nHello."), "שורה.\nשנייה?\nHello.")
        XCTAssertEqual(SubtitleAttributedText.make(plain: ".שורה", appearance: appearance()).string, ".שורה")
    }

    func testMovedPunctuationKeepsItsStyle() throws {
        let runs = [SubtitleTextRun(text: ".", color: nil, isItalic: true), SubtitleTextRun(text: "מואנה-", color: nil)]
        let text = SubtitleAttributedText.make(runs: runs, appearance: appearance(), preFlipped: true)
        XCTAssertEqual(text.string, "-מואנה.")
        func isItalic(at index: Int) throws -> Bool {
            try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? UIFont)
                .fontDescriptor.symbolicTraits.contains(.traitItalic)
        }
        XCTAssertFalse(try isItalic(at: 0))
        XCTAssertTrue(try isItalic(at: text.length - 1))
    }
}
