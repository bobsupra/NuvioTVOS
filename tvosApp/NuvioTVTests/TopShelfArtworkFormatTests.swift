import UIKit
import XCTest
@testable import NuvioTV

final class TopShelfArtworkFormatTests: XCTestCase {
    /// Top Shelf renders are saved as JPEG (8 bits per component), so they
    /// are drawn in standard range whatever the screen supports.
    func testArtworkIsDrawnInStandardRange() throws {
        let format = TopShelfFeedStore.artworkRendererFormat()
        XCTAssertEqual(format.preferredRange, .standard)

        let rendered = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let image = try XCTUnwrap(rendered.cgImage)
        XCTAssertEqual(image.bitsPerComponent, 8)
        XCTAssertLessThanOrEqual(image.bytesPerRow, image.width * 4 + 64)
    }

    /// An extended-range render is 16 bits per component, so the check above
    /// tells the two apart.
    func testExtendedRangeRenderIsWiderThanTheArtworkFormat() throws {
        let format = TopShelfFeedStore.artworkRendererFormat()
        format.preferredRange = .extended
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let image = try XCTUnwrap(rendered.cgImage)
        XCTAssertEqual(image.bitsPerComponent, 16)
    }

    /// The card render took the renderer's default format before; only the
    /// range differs, so its pixel size is unchanged.
    func testArtworkFormatKeepsTheDefaultScale() throws {
        let defaultFormat = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).format as? UIGraphicsImageRendererFormat)
        let format = TopShelfFeedStore.artworkRendererFormat()
        XCTAssertEqual(format.scale, defaultFormat.scale)
        XCTAssertEqual(format.opaque, defaultFormat.opaque)
        XCTAssertEqual(UIGraphicsImageRendererFormat().scale, defaultFormat.scale)
    }
}
