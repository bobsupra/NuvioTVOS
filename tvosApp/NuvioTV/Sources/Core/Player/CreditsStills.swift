import AetherEngine
import CoreGraphics
import Foundation

/// The playing film's single pictures, read beside its playback.
final class CreditsStills: @unchecked Sendable {
    private let extractor: FrameExtractor
    private let reader: SeekPreviewRangeReader?
    private let transport: SeekPreviewRangeTransport?
    /// Whether playback can spare the connection now, and whether it still plays the same file.
    @MainActor var mayRead: () -> Bool = { true }

    /// A file on this device.
    init(extractor: FrameExtractor) { (self.extractor, reader, transport) = (extractor, nil, nil) }

    /// Without `isSparing` the requests aren't held back for playback, because nothing plays.
    init(from url: URL, headers: [String: String], isSparing: Bool = true) {
        // The app's own Usenet server needs no sparing, and a film without an index takes several reads a picture.
        let refill = UsenetStreamServer.isStreamURL(url) ? 0.1 : isSparing ? SeekPreviewRangeTransport.refillInterval : SeekPreviewRangeTransport.markingRefillInterval
        let transport = SeekPreviewRangeTransport(originURL: url, headers: headers, refill: refill)
        let reader = SeekPreviewRangeReader(transport: transport)
        (self.transport, self.reader) = (transport, reader)
        extractor = FrameExtractor(reader: reader, allowsHardwareDecode: true)
    }

    var bytes: Int64 { transport?.stats.bytes ?? 0 }
    /// Then a picture may come from up to a few seconds before the asked time, with others in between.
    var isWithoutIndex: Bool { extractor.isNearby }

    /// The keyframe near this time and the time it stands at, or, when it has to be `isExact`, the picture at this very
    /// time: everything from the keyframe before it is read for that one.
    func picture(at second: Double, isExact: Bool, width: Int = FilmCredits.pictureWidth) async -> (image: CGImage, seconds: Double?)? {
        reader?.setNetworkPermitted(true)
        defer { reader?.setNetworkPermitted(false) }
        if isExact { return await extractor.preview(at: second, maxWidth: width).map { ($0, second) } }
        guard case let .image(image, seconds) = await extractor.keyframe(at: second, maxWidth: width) else { return nil }
        return (image, seconds)
    }

    /// Ends a read that is under way.
    func stop() { reader?.cancel() }

    func close() async {
        reader?.cancel()
        await extractor.shutdown()
        transport?.invalidate()
    }
}
