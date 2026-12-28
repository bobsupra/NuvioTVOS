import Combine
import SwiftUI
import XCTest
@testable import NuvioTV

/// Recognition results belong to the InSight panel: the player follows only its open item and tab.
@MainActor
final class InsightResultsPublicationTests: XCTestCase {
    private func makePlayer() -> PlayerViewModel {
        PlayerViewModel(
            sessionCoordinator: PlaybackSessionCoordinator(
                engineSettingProvider: { "MPVKit" },
                loadDispatcher: { _, _, _ in }
            ),
            sceneCoordinator: SceneCoordinator(frameProvider: UnsupportedSceneFrameProvider())
        )
    }

    private func actor(_ index: Int) -> SceneRecognizedActor {
        SceneRecognizedActor(id: "\(index)", name: "Actor \(index)")
    }

    /// Results reach the panel, then the player, one main queue hop each.
    private func settle() async {
        for _ in 0..<4 {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
    }

    private func publications(of model: PlayerViewModel, during action: () -> Void) async -> Int {
        _ = model.sceneViewModel
        await settle()
        var count = 0
        let observation = model.objectWillChange.sink { count += 1 }
        defer { observation.cancel() }
        action()
        await settle()
        return count
    }

    func testTenResultsReachThePanelAndNotThePlayer() async {
        let model = makePlayer()
        defer { model.shutdown() }
        var shown: [[String]] = []
        let panel = model.sceneViewModel.$snapshot.dropFirst().sink { shown.append($0.actors.map(\.id)) }
        defer { panel.cancel() }

        let count = await publications(of: model) {
            for index in 0..<10 { model.sceneCoordinator.updateActorStatus(.recognized([actor(index)])) }
        }

        XCTAssertEqual(count, 0)
        XCTAssertEqual(Array(shown.suffix(10)), (0..<10).map { ["\($0)"] })
        XCTAssertEqual(model.sceneViewModel.snapshot.actorStatus, .recognized([actor(9)]))
    }

    func testOpeningAndClosingAnItemEachPublishThePlayerOnce() async {
        let model = makePlayer()
        defer { model.shutdown() }

        let opened = await publications(of: model) { model.openSceneDetail(.actor(actor(1), detail: nil)) }
        XCTAssertEqual(opened, 1)
        XCTAssertTrue(model.isSceneDetailVisible)

        let closed = await publications(of: model) { model.closeSceneDetail() }
        XCTAssertEqual(closed, 1)
        XCTAssertFalse(model.isSceneDetailVisible)
    }

    func testChangingTheTabPublishesThePlayerOnce() async {
        let model = makePlayer()
        defer { model.shutdown() }

        let changed = await publications(of: model) { model.sceneViewModel.selectTab(.info) }
        XCTAssertEqual(changed, 1)
        let same = await publications(of: model) { model.sceneViewModel.selectTab(.info) }
        XCTAssertEqual(same, 0)
    }

    /// The playing chapter moves without the player publishing: the panel, given it once, reads it again at each update.
    func testTheChaptersTabReadsThePlayingChapterWhenThePanelUpdates() throws {
        let coordinator = SceneCoordinator(frameProvider: UnsupportedSceneFrameProvider())
        let scene = SceneViewModel(coordinator: coordinator)
        scene.setMetadata(title: "Film", year: nil, overview: nil, runtime: nil, nextEpisode: nil, hasChapters: true)
        scene.selectTab(.chapters)
        var playing = "chapter-0"
        var entry: String?
        let host = UIHostingController(rootView: ScenePanelView(
            viewModel: scene,
            onDismiss: {},
            chaptersContent: { _, context in
                entry = context.entryFallbackTarget
                return AnyView(Color.clear)
            },
            chaptersFocusTarget: { playing }
        ))
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        func waitForEntry(_ expected: String) {
            for _ in 0..<100 where entry != expected {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            XCTAssertEqual(entry, expected)
        }
        waitForEntry("chapter-0")
        playing = "chapter-3"
        coordinator.updateActorStatus(.recognized([actor(1)]))
        waitForEntry("chapter-3")
    }
}
