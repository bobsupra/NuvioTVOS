import SwiftUI
import XCTest
@testable import NuvioTV

/// Once the film shows, the player keeps no copy of its loading screen. Each copy holds the
/// backdrop it shows, so the image is freed only when every copy that appeared is gone.
@MainActor
final class PlayerLoadingOverlayRemovalTests: XCTestCase {
    private weak var backdrop: UIImage?

    func testNoLoadingScreenIsLeftOnceTheFilmShows() async throws {
        let (model, window) = try await openPlayer()
        defer { close(model, window) }

        await showFilm(model)

        XCTAssertNil(backdrop, "A copy of the loading screen is still alive under the film")
    }

    func testNoLoadingScreenIsLeftAfterASecondStart() async throws {
        let (model, window) = try await openPlayer()
        defer { close(model, window) }
        let firstStart = model.startupBenchmarkToken

        model.retryPlaybackStartup()
        XCTAssertNotNil(model.startupBenchmarkToken)
        XCTAssertNotEqual(model.startupBenchmarkToken, firstStart)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNotNil(backdrop, "The loading screen stays up during the second start")
        await showFilm(model)

        XCTAssertNil(backdrop, "A copy of the loading screen is still alive under the film")
    }

    /// Opens the player as a title's page does, with a start already running, and leaves the
    /// loading screen as the only holder of the backdrop.
    private func openPlayer() async throws -> (PlayerViewModel, UIWindow) {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        let backdropURL = "data:image/png;base64," + png.base64EncodedString()
        backdrop = await BackdropImageCache.shared.image(for: try XCTUnwrap(URL(string: backdropURL)), minimumBytes: 0)

        let model = PlayerViewModel(
            sessionCoordinator: PlaybackSessionCoordinator(
                aetherControllerFactory: { nil },
                loadDispatcher: { _, _, _ in }
            ),
            pauseOverlayDelaySeconds: 60
        )
        let token = PlaybackStartupTiming.start(title: "Film")
        let view = PlayerView(
            url: try XCTUnwrap(URL(string: "https://example.test/film.mkv")),
            meta: NuvioMeta(id: "synthetic:loading-screen", name: "Film", backgroundUrl: backdropURL, type: "movie"),
            subtitle: "",
            httpHeaders: [:],
            externalSubtitles: [],
            resumeFrom: nil,
            isActionPlaybackSession: true,
            initialStartupBenchmarkToken: token,
            viewModel: model,
            onBack: {}
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        for _ in 0..<100 where model.startupBenchmarkToken != token {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(model.startupBenchmarkToken, token)
        try await Task.sleep(for: .milliseconds(500)) // Lets the pass that has the token run.

        BackdropImageCache.shared.purge()
        XCTAssertNotNil(backdrop, "The loading screen is up and shows the backdrop")
        return (model, window)
    }

    private func showFilm(_ model: PlayerViewModel) async {
        model.pause() // Marks the first frame as rendered.
        for _ in 0..<50 where backdrop != nil {
            model.status = .playing
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func close(_ model: PlayerViewModel, _ window: UIWindow) {
        model.cancelStartupBenchmark()
        model.shutdown()
        window.isHidden = true
        window.rootViewController = nil
    }
}
