import AVFoundation
import SwiftUI
import XCTest
@testable import NuvioTV

/// The fullscreen trailer player keeps its controls mounted while they are hidden: the buffered
/// part of their progress bar then follows the buffer without an animation.
final class HiddenTrailerProgressBarTests: XCTestCase {
    @MainActor
    func testTheBufferedPartIsAnimatedOnlyWhileTheControlsShow() throws {
        continueAfterFailure = false
        let player = BufferingPlayer()
        let host = UIHostingController(rootView: AVPlayerFullscreenOverlay(
            player: player, title: "Title", year: nil, isLive: false, isReady: true,
            onTrailerReady: {}, onDismiss: {}
        ))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        XCTAssertTrue(wait { player.onTime != nil }, "The controls should follow the player's time")
        player.moveBuffer(to: 0.1)
        XCTAssertTrue(wait { self.bufferedPart(in: window)?.share == 0.1 }, "The bar should show the first buffer")
        // A stalled machine can skip a whole animation, so not every move is asked to show one.
        XCTAssertGreaterThan(animatedMoves(to: [0.2, 0.3, 0.4], of: player, in: window), 0)

        XCTAssertTrue(wait { self.bufferedPart(in: window)?.isVisible == false }, "The controls should hide")
        XCTAssertEqual(animatedMoves(to: [0.5, 0.6, 0.7, 0.8], of: player, in: window), 0)
    }

    /// How many of the buffer's moves the bar was still catching up with when it was next drawn.
    @MainActor
    private func animatedMoves(to shares: [Double], of player: BufferingPlayer, in window: UIWindow) -> Int {
        var count = 0
        for share in shares {
            let before = bufferedPart(in: window)?.share
            player.moveBuffer(to: share)
            XCTAssertTrue(wait { self.bufferedPart(in: window)?.share != before }, "The bar should follow the buffer")
            if bufferedPart(in: window)?.share != share { count += 1 }
            XCTAssertTrue(wait { self.bufferedPart(in: window)?.share == share }, "The bar should reach the buffer")
        }
        return count
    }

    /// The bar's layers are the only wide and thin ones: the longest is the track, the next one
    /// its buffered part. They keep their sizes at zero opacity.
    @MainActor
    private func bufferedPart(in window: UIWindow) -> (share: Double, isVisible: Bool)? {
        func bars(in layer: CALayer, isVisible: Bool) -> [(width: Double, isVisible: Bool)] {
            let isVisible = isVisible && layer.opacity > 0
            let own = layer.bounds.width > 100 && (8...14).contains(layer.bounds.height)
                ? [(width: Double(layer.bounds.width), isVisible: isVisible)] : []
            return own + (layer.sublayers ?? []).flatMap { bars(in: $0, isVisible: isVisible) }
        }
        let found = bars(in: window.layer, isVisible: true)
        guard let track = found.map(\.width).max(),
              let part = found.filter({ $0.width < track }).max(by: { $0.width < $1.width }) else { return nil }
        return ((part.width / track * 1000).rounded() / 1000, part.isVisible)
    }

    @MainActor
    private func wait(until condition: () -> Bool) -> Bool {
        let limit = Date(timeIntervalSinceNow: 30)
        while !condition() {
            guard Date() < limit else { return false }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        return true
    }
}

/// A player whose trailer of 100 seconds plays and loads as the test says.
private final class BufferingPlayer: AVPlayer {
    private final class Item: AVPlayerItem {
        var loaded = CMTime.zero
        override var duration: CMTime { CMTime(value: 100, timescale: 1) }
        override var loadedTimeRanges: [NSValue] { [NSValue(timeRange: CMTimeRange(start: .zero, duration: loaded))] }
    }

    private let item = Item(asset: AVMutableComposition(), automaticallyLoadedAssetKeys: nil)
    private let controlsToken = NSObject()
    private(set) var onTime: ((CMTime) -> Void)?

    override var currentItem: AVPlayerItem? { item }
    override var timeControlStatus: AVPlayer.TimeControlStatus { .playing }

    override func addPeriodicTimeObserver(
        forInterval interval: CMTime, queue: DispatchQueue?, using block: @escaping @Sendable (CMTime) -> Void
    ) -> Any {
        // The video surface follows the time too, from its own queue, and can register before the
        // controls or after them: only the controls, on the main queue, move the bar.
        guard queue === DispatchQueue.main else { return NSObject() }
        onTime = block
        return controlsToken
    }

    override func removeTimeObserver(_ observer: Any) {
        if observer as AnyObject === controlsToken { onTime = nil }
    }

    func moveBuffer(to share: Double) {
        item.loaded = CMTime(seconds: share * 100, preferredTimescale: 600)
        onTime?(CMTime(value: 1, timescale: 1))
    }
}
