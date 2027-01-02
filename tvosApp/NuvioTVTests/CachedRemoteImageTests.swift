import SwiftUI
import XCTest
@testable import NuvioTV

/// A picture drawn by `CachedRemoteImage` stays on screen whatever the shared cache does after it
/// was drawn: a tile on screen does not ask for its picture again.
@MainActor
final class CachedRemoteImageTests: XCTestCase {
    private let url = URL(string: "https://cached-remote-image.invalid/cover.png")!
    private let probe = CoverProbe()

    override func setUp() async throws {
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        await PosterDiskCache.shared.store(cover, for: url)
    }

    override func tearDown() async throws {
        await PosterArtworkCache.clearAllArtwork()
    }

    func testACoverFoundInMemoryStaysOnceTheCacheDropsIt() async throws {
        _ = await PosterArtworkCache.shared.image(for: url, maxPixelSize: 160)
        let window = try show()
        defer { window.isHidden = true }
        // The tile's own load has run once it draws again; a second is enough when it does not.
        await wait { self.probe.drawn.count > 1 }

        await PosterArtworkCache.shared.purge()
        let before = probe.drawn.count
        probe.redraws += 1
        await wait { self.probe.drawn.count > before }

        XCTAssertGreaterThan(probe.drawn.count, before)
        XCTAssertEqual(Set(probe.drawn), [.cover])
    }

    func testACoverThatReachesMemoryJustAfterTheFirstDrawIsShown() async throws {
        let url = url
        probe.afterFirstPlaceholder = {
            let loaded = DispatchSemaphore(value: 0)
            Task.detached {
                _ = await PosterArtworkCache.shared.image(for: url, maxPixelSize: 160)
                loaded.signal()
            }
            _ = loaded.wait(timeout: .now() + 5)
        }
        let window = try show()
        defer { window.isHidden = true }
        await wait { self.probe.drawn.last == .cover }

        XCTAssertEqual(probe.drawn.first, .placeholder)
        XCTAssertEqual(probe.drawn.last, .cover)
    }

    private func show() throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ProbedTile(url: url, probe: probe))
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private func wait(until done: () -> Bool) async {
        for _ in 0..<50 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
    }
}

@MainActor @Observable
private final class CoverProbe {
    enum Drawn { case cover, placeholder }

    var redraws = 0
    @ObservationIgnored var drawn: [Drawn] = []
    @ObservationIgnored var afterFirstPlaceholder: (() -> Void)?

    func draw(_ part: Drawn) {
        drawn.append(part)
        guard part == .placeholder, let action = afterFirstPlaceholder else { return }
        afterFirstPlaceholder = nil
        action()
    }
}

private struct ProbedTile: View {
    let url: URL
    let probe: CoverProbe

    var body: some View {
        let _ = probe.redraws
        CachedRemoteImage(url: url, displayLength: 40) { image in
            let _ = probe.draw(.cover)
            image
        } placeholder: {
            let _ = probe.draw(.placeholder)
            Color.gray
        }
    }
}
