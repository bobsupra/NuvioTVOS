import XCTest
@testable import NuvioTV

final class ASSHeaderResolverTests: XCTestCase {
    private let hd = CGSize(width: 1920, height: 1080)

    func testAMissingCanvasIsFilledIn() {
        let whole = "[Script Info]\r\nPlayResX: 1280\r\nPlayResY: 720\r\n\r\n[V4+ Styles]\r\n"
        XCTAssertEqual(ASSHeaderResolver.resolve(whole, sourceSize: hd), whole)
        XCTAssertEqual(ASSHeaderResolver.resolve(whole + "\0", sourceSize: hd), whole)
        XCTAssertEqual(
            ASSHeaderResolver.resolve("[Script Info]\nplayresx: 1280\n", sourceSize: hd),
            "[Script Info]\nPlayResY: 720\nplayresx: 1280\n"
        )
        XCTAssertEqual(
            ASSHeaderResolver.resolve("[Script Info]\nTitle: A", sourceSize: hd),
            "[Script Info]\nPlayResX: 1920\nPlayResY: 1080\nTitle: A"
        )
        XCTAssertEqual(
            ASSHeaderResolver.resolve("", sourceSize: hd),
            "[Script Info]\nScriptType: v4.00+\nPlayResX: 1920\nPlayResY: 1080\n\n"
        )
    }

    func testARememberedHeaderIsTheSameAsAFreshOne() {
        var resolver = ASSHeaderResolver()
        let headers = ["[Script Info]\nTitle: A\n", "[Script Info]\nTitle: B\n", ""], square = CGSize(width: 1080, height: 1080)
        for _ in 0..<2 {
            for header in headers {
                for size in [hd, square] {
                    XCTAssertEqual(resolver.resolved(header, sourceSize: size), ASSHeaderResolver.resolve(header, sourceSize: size))
                }
            }
        }
    }

    /// The player asks for both subtitles' headers four times a second.
    func testAskingAgainDoesNotReadThroughTheHeader() {
        let style = "Style: Sign,Trebuchet MS,68,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,-1,0,0,0,100,100,0,0,1,3,1,2,200,200,46,1\n"
        let headers = ["A", "B"].map { "[Script Info]\nTitle: \($0)\n[V4+ Styles]\n" + String(repeating: style, count: 2_000) }
        var resolver = ASSHeaderResolver()
        let clock = ContinuousClock()
        let first = clock.measure { for header in headers { _ = resolver.resolved(header, sourceSize: hd) } }
        let hundred = clock.measure { for _ in 0..<100 { for header in headers { _ = resolver.resolved(header, sourceSize: hd) } } }
        XCTAssertLessThan(hundred, first)
    }
}
