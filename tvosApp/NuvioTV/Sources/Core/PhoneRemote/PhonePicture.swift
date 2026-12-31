import CoreGraphics
import UIKit

/// Pictures small enough for one message to the phone: the previews of the timeline and those of marking by hand.
enum PhonePicture {
    static func jpeg(_ image: CGImage, width most: Int = 768) async -> String? {
        let whole = SendableImage(image: image)
        return await Task.detached(priority: .utility) {
            let image = whole.image, width = min(image.width, most), height = image.height * width / max(image.width, 1)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let page = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            page.interpolationQuality = .medium
            page.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return page.makeImage().flatMap(packed)
        }.value
    }

    /// One message to the phone holds 64 KB at most.
    private static func packed(_ image: CGImage) -> String? {
        let picture = UIImage(cgImage: image)
        return [0.55, 0.35, 0.2].lazy.compactMap { picture.jpegData(compressionQuality: $0) }.first { $0.count < 42_000 }
            .map { "data:image/jpeg;base64," + $0.base64EncodedString() }
    }

    private struct SendableImage: @unchecked Sendable { let image: CGImage }
}
