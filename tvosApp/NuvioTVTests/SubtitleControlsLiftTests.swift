import AetherEngine
import CoreGraphics
import XCTest
@testable import NuvioTV

/// While the player controls show, subtitles at the bottom move up over them. Lines at the top
/// used to move up with them (the whole layer moved) and went off the picture.
final class SubtitleControlsLiftTests: XCTestCase {
    private let header = """
    [Script Info]
    ScriptType: v4.00+
    PlayResX: 1920
    PlayResY: 1080

    [V4+ Styles]
    Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
    Style: Default,Arial,48,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,40,1
    """

    @MainActor
    private func frame(_ renderer: LibassSubtitleRenderer, at offset: TimeInterval) throws -> CGRect {
        var image: ASSFrameImage?
        let rendered = expectation(description: "libass frame at \(offset)")
        renderer.loadFrame(offset: offset) { frame in
            image = frame
            rendered.fulfill()
        }
        wait(for: [rendered], timeout: 2.0)
        return try XCTUnwrap(image, "a line shows at \(offset) s").imageRect
    }

    @MainActor
    func testLibassLiftsTheBottomLinesOnly() throws {
        let builder = ASSScriptBuilder(header: header)
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,A line at the bottom", start: 1, end: 3))
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,{\\an8}A line at the top", start: 4, end: 6))
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,{\\an2\\pos(960,1000)}A sign at the bottom", start: 7, end: 9))
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        renderer.setCanvasSize(CGSize(width: 1920, height: 1080), scale: 1)
        renderer.loadTrack(content: builder.script())

        let bottom = try frame(renderer, at: 2)
        let top = try frame(renderer, at: 5)
        let sign = try frame(renderer, at: 8)

        let lift: CGFloat = 272
        renderer.setLinePosition(ASSRenderCoordinator.linePosition(lift: lift, canvasHeight: 1080))
        let liftedBottom = try frame(renderer, at: 2.1)
        let liftedTop = try frame(renderer, at: 5.1)
        let liftedSign = try frame(renderer, at: 8.1)

        XCTAssertEqual(bottom.minY - liftedBottom.minY, lift, accuracy: lift * 0.1, "the bottom line moves up by about the lift")
        XCTAssertEqual(liftedTop.minY, top.minY, accuracy: 1, "the top line stays on the picture")
        XCTAssertEqual(liftedSign.minY, sign.minY, accuracy: 1, "a sign placed with \\pos stays on what it labels")

        renderer.setLinePosition(0)
        XCTAssertEqual(try frame(renderer, at: 2.2).minY, bottom.minY, accuracy: 1, "back in place when the controls hide")
    }

    func testTheLinePositionForALift() {
        XCTAssertEqual(ASSRenderCoordinator.linePosition(lift: 272, canvasHeight: 1080), 272.0 / 1080 * 100, accuracy: 0.001)
        XCTAssertEqual(ASSRenderCoordinator.linePosition(lift: 0, canvasHeight: 1080), 0)
        XCTAssertEqual(ASSRenderCoordinator.linePosition(lift: 272, canvasHeight: 0), 0, "no canvas yet")
        XCTAssertEqual(ASSRenderCoordinator.linePosition(lift: 2000, canvasHeight: 1080), 100)
    }

    func testPlacedTextLiftsOnlyAtTheBottom() {
        func lifts(_ alignment: Int?, _ position: CGPoint? = nil) -> Bool {
            PlayerSubtitleLayoutMetrics.liftsWithBottomLines(SubtitleTextPlacement(alignment: alignment, position: position))
        }
        XCTAssertTrue(lifts(nil))
        XCTAssertTrue(lifts(1))
        XCTAssertTrue(lifts(2))
        XCTAssertTrue(lifts(3))
        XCTAssertTrue(lifts(12), "an invalid \\an is the default, bottom centre")
        XCTAssertFalse(lifts(5), "middle")
        XCTAssertFalse(lifts(7))
        XCTAssertFalse(lifts(8), "top")
        XCTAssertFalse(lifts(9))
        XCTAssertFalse(lifts(2, CGPoint(x: 0.5, y: 0.95)), "placed with \\pos: a sign")
    }

    func testPictureSubtitlesLiftInTheLowerHalf() {
        XCTAssertTrue(PlayerSubtitleLayoutMetrics.liftsWithBottomLines(CGRect(x: 0.2, y: 0.82, width: 0.6, height: 0.1)))
        XCTAssertFalse(PlayerSubtitleLayoutMetrics.liftsWithBottomLines(CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.1)))
    }
}
