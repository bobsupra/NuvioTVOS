import SwiftUI
import XCTest
@testable import NuvioTV

/// Where focus and the row go when a Continue Watching card leaves the row, most of all when it
/// dissolves first. In Default the row holds its cards' focus. In TV App, Desktop and Grid View
/// Home does. In Default and Grid View the row keeps the focused card under its title.
@MainActor
final class TVCatalogRowRemovalTests: XCTestCase {
    private var window: UIWindow!
    private var row: RowState!

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        row = nil
    }

    func testTheDissolvingCardKeepsFocusAndTheNextOneTakesItsPlace() async throws {
        for layout in ["Modern", "TV App", "Grid View"] {
            try await show(layout, focusOn: "c")
            try await closeMenuAndDissolve("c")
            try await leaveOnceDissolved("c")
            XCTAssertEqual(row.focusedOnceDissolved, "c", "\(layout): the dissolving card lost focus")
            try await expect(focusOn: "d", cardUnderTitle: 2)
        }
    }

    func testAfterTheLastCardTheOneBeforeItTakesFocus() async throws {
        for layout in ["Modern", "TV App"] {
            try await show(layout, focusOn: "f")
            try await closeMenuAndDissolve("f")
            try await leaveOnceDissolved("f")
            try await expect(focusOn: "e", cardUnderTitle: 4)
        }
    }

    /// As with Reduce Motion, where nothing dissolves.
    func testTheNextCardTakesFocusFromACardThatLeavesAtOnce() async throws {
        for layout in ["Modern", "TV App"] {
            try await show(layout, focusOn: "c")
            row.titles.removeAll { $0 == "c" }
            try await expect(focusOn: "d", cardUnderTitle: 2)
        }
    }

    /// The viewer moves along the row while the card is still in it. "e" is not the card that
    /// would take focus otherwise, and its place changes from the fifth to the fourth.
    func testAMoveAlongTheRowIsKept() async throws {
        for layout in ["Modern", "TV App"] {
            try await show(layout, focusOn: "c")
            try await closeMenuAndDissolve("c")
            try await moveFocus(to: "e")
            try await leaveOnceDissolved("c")
            try await expect(focusOn: "e", cardUnderTitle: 3)
        }
    }

    /// The viewer moves along the row and then out of it. Focus stays where it is, and the row
    /// stays with the card the viewer left it on.
    func testAMoveOutOfTheRowIsKept() async throws {
        for layout in ["Modern", "TV App"] {
            try await show(layout, focusOn: "c")
            try await closeMenuAndDissolve("c")
            try await moveFocus(to: "e")
            try await moveFocus(to: RowState.elsewhere)
            try await leaveOnceDissolved("c")
            try await expect(focusOn: RowState.elsewhere, cardUnderTitle: 3)
        }
    }

    // MARK: Helpers

    private func show(_ layout: String, focusOn title: String) async throws {
        row = RowState(layout: layout)
        window.rootViewController = UIHostingController(rootView: RowHost(row: row).environment(\.cardAppearance, CardAppearance()))
        try await moveFocus(to: title)
    }

    private func moveFocus(to title: String) async throws {
        var polls = 0
        try await waitUntil("no focus on \(title)") {
            // Asked again now and then: as the process starts, the app's own window can take focus.
            if polls % 50 == 0, self.row.focused != title {
                self.window.makeKeyAndVisible()
                self.row.wanted = .init(title: title)
            }
            polls += 1
            return self.row.focused == title
        }
    }

    /// Opens a screen that takes focus from the card, as its menu does, and closes it again. The
    /// card dissolves as soon as the menu has closed. tvOS gives focus back only after that.
    private func closeMenuAndDissolve(_ title: String) async throws {
        let host = try XCTUnwrap(window.rootViewController)
        let menu = UIViewController()
        menu.view = UIButton(type: .system)
        host.present(menu, animated: false)
        try await waitUntil("the menu took no focus") { self.row.focused == nil }
        host.dismiss(animated: false)

        let row = row!
        let frame = CGRect(x: 0, y: 0, width: 100, height: 60)
        let card = UIGraphicsImageRenderer(size: frame.size).image { $0.fill(frame) }
        CardDisintegration.shared.dissolve(
            contentId: row.dissolveKey(title),
            capture: .init(image: card.cgImage!, frame: frame, scale: card.scale)
        ) {
            row.focusedOnceDissolved = row.focused
            row.isDissolved = true
        }
        try await waitUntil("focus did not come back") { row.focused != nil }
    }

    /// The list changes a moment after the removal, as in Home, which hears of it by a
    /// notification. The test decides when, so that its own moves always come first.
    private func leaveOnceDissolved(_ title: String) async throws {
        try await waitUntil("\(title) did not dissolve") { self.row.isDissolved }
        // The app shows a dissolved card again if the row has not dropped it after 1.5 seconds.
        try XCTSkipUnless(
            CardDisintegration.shared.hiddenContentIds.contains(row.dissolveKey(title)),
            "this machine took too long for the test's own moves"
        )
        row.titles.removeAll { $0 == title }
    }

    private func expect(focusOn title: String, cardUnderTitle index: Int, line: UInt = #line) async throws {
        // tvOS scrolls TV App's row itself, only as far as the focused card needs.
        let offset = TVAppHome.usesSystemRowScroll(row.layout) ? nil : CGFloat(index) * cardStep
        func isAsExpected() -> Bool {
            row.focused == title && (offset.map { abs(rowOffset - $0) < 1 } ?? true)
        }
        for _ in 0..<300 where !isAsExpected() { try await Task.sleep(for: .milliseconds(10)) }
        // It stays so.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(row.focused, title, row.layout, line: line)
        if let offset {
            XCTAssertEqual(rowOffset, offset, accuracy: 1, "\(row.layout): the row is out of place", line: line)
        }
    }

    /// From one card to the next.
    private var cardStep: CGFloat {
        TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: row.layout, scale: 1, continueRow: true)
            + TVCollectionFolderCardLayout.rowSpacing(layoutMode: row.layout)
    }

    private var rowOffset: CGFloat {
        func scrollView(in view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
        }
        return scrollView(in: window)?.contentOffset.x ?? .infinity
    }

    private func waitUntil(_ message: String, _ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        guard condition() else {
            XCTFail("\(row.layout): \(message)", line: line)
            throw CancellationError()
        }
    }
}

@MainActor
private final class RowState: ObservableObject {
    static let elsewhere = "elsewhere"

    let layout: String
    @Published var titles = ["a", "b", "c", "d", "e", "f"]
    /// Where the test puts focus. Asking again for the same card is a new request.
    struct Request: Equatable { let title: String; let id = UUID() }
    @Published var wanted: Request?
    /// Where tvOS says it is.
    var focused: String?
    var isDissolved = false
    var focusedOnceDissolved: String?
    /// Each row has its own titles: a removed card stays hidden for a while after it has left.
    private let run = UUID().uuidString

    init(layout: String) { self.layout = layout }

    func id(_ title: String) -> String { "\(run)-\(title)" }
    func meta(_ title: String) -> NuvioMeta { NuvioMeta(id: id(title), name: title, type: "movie") }
    func dissolveKey(_ title: String) -> String { "\(TVHomeSection.continueWatchingId)|\(id(title))" }
    func key(_ title: String) -> String {
        TVHomeCardIdentity.key(rowID: TVHomeSection.continueWatchingId, item: meta(title))
    }
}

/// The row as Home shows it, with a button above it for the rest of the screen.
private struct RowHost: View {
    @ObservedObject var row: RowState
    @State private var request = TVHomeRowFocusRequest()
    @FocusState private var focusedCard: String?
    @FocusState private var isElsewhereFocused: Bool

    private var rowOwnsFocus: Bool { !TVHomeLayout.isGrid(row.layout) }

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            Button("Elsewhere") {}
                .focused($isElsewhereFocused)
            TVCatalogRow(
                id: TVHomeSection.continueWatchingId,
                title: "Continue Watching",
                horizontalEdgeInset: 0,
                layoutModeOverride: row.layout,
                items: row.titles.map(row.meta),
                initialFocusCardKey: nil,
                landscapeFocusedId: nil,
                explicitTileShape: .poster,
                externalFocus: rowOwnsFocus ? nil : $focusedCard,
                ownsCardFocus: rowOwnsFocus,
                focusRequest: request,
                onInitialFocusRequested: {},
                onFocus: { row.focused = $0.name },
                onBlur: { if row.focused == $0.name { row.focused = nil } },
                onApproachEnd: { _ in },
                onSelect: { _ in }
            )
            Spacer()
        }
        .onChange(of: isElsewhereFocused) { _, focused in
            if focused {
                row.focused = RowState.elsewhere
            } else if row.focused == RowState.elsewhere {
                row.focused = nil
            }
        }
        .onChange(of: row.wanted) { _, wanted in
            guard let title = wanted?.title else { return }
            if title == RowState.elsewhere {
                isElsewhereFocused = true
            } else if rowOwnsFocus {
                request = TVHomeRowFocusRequest(cardKey: row.key(title), generation: request.generation + 1)
            } else {
                focusedCard = row.key(title)
            }
        }
    }
}
