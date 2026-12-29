import SwiftUI
import XCTest
@testable import NuvioTV

/// `TVGridHeroScrollTarget` on a page laid out as Home's, scrolled by tvOS and by `scrollTo`.
@MainActor
final class TVGridHeroScrollPageTests: XCTestCase {
    /// The hero's text, from its logo (386) to its description; the first row starts at 884.
    private let text = CGRect(x: 80, y: 386, width: 960, height: 288)

    /// Through tvOS's own scroll for focus, and through Home's scroll to a row's top.
    func testScrollsOfAPageStopThere() async throws {
        let model = PageModel()
        let host = UIHostingController(rootView: Page(model: model, text: text))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        await settle(model, at: 0)
        XCTAssertEqual(model.offset, 0, accuracy: 1)
        model.focus = 1
        await settle(model, at: 326)
        XCTAssertEqual(model.offset, 326, accuracy: 1, "focus on the first row")
        model.scrollToRow = 2
        await settle(model, at: 1346)
        XCTAssertEqual(model.offset, 1346, accuracy: 1, "a lower row's title is 60 pt from the top")
        model.anchor = nil
        model.scrollToRow = 1
        await settle(model, at: 326)
        XCTAssertEqual(model.offset, 326, accuracy: 1, "Home's scroll to the first row under a late hero")
    }

    /// Desktop: with rows this tall, the first one stops 10 pt lower, for the edge of the next.
    /// Home scrolls to a row's place on the page (`gridFocusedRowAnchor`, or its top after
    /// Back), then by the least that shows it (`settleGridPageScroll`).
    func testDesktopScrollsOfAPageStopThere() async throws {
        let model = PageModel()
        model.homePlacesRows = true
        let host = UIHostingController(rootView: Page(model: model, text: text))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await settle(model, at: 0)

        func scroll(to row: Int, _ anchor: UnitPoint?, stopsAt offset: CGFloat, _ message: String) async {
            model.anchor = anchor
            model.scrollToRow = row
            await settle(model, at: offset)
            XCTAssertEqual(model.offset, offset, accuracy: 1, message)
        }
        model.focus = 1
        await settle(model, at: 336)
        XCTAssertEqual(model.offset, 336, accuracy: 1, "tvOS's own scroll for focus on the first row")
        await scroll(to: 2, nil, stopsAt: 858, "a quick second Down leaves nothing of the hero, and shows the third row's edge")
        await scroll(to: 1, UnitPoint(x: 0.5, y: 0.62), stopsAt: 336, "Home's own scroll to the first row")
        await scroll(to: 3, .top, stopsAt: 1868, "Back inside a lower row")
        await scroll(to: 2, nil, stopsAt: 1346, "a row above, shown with room over its title")
        await scroll(to: 1, .top, stopsAt: 336, "Back to the first row")
    }

    private func settle(_ model: PageModel, at offset: CGFloat) async {
        for _ in 0..<100 where model.focused == nil || abs(model.offset - offset) > 1 {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    @Observable
    final class PageModel {
        var focus = 0
        var focused: Int?
        var scrollToRow: Int?
        var anchor: UnitPoint? = .top
        var homePlacesRows = false
        var offset: CGFloat = 0
    }

    /// Home's page: the hero with a button at its bottom, then rows of 468 pt, 54 pt apart.
    private struct Page: View {
        let model: PageModel
        let text: CGRect
        @FocusState private var focused: Int?

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 54) {
                        button(0, height: 64).padding(.bottom, 58).frame(height: 830, alignment: .bottom)
                        ForEach(1..<6) { row in
                            button(row, height: 421).padding(.top, 38).frame(height: 468, alignment: .top).id(row)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollTargetBehavior(TVGridHeroScrollTarget(
                    heroText: { text }, rowsTop: { 884 }, heroHasFocus: false, firstRowHeight: model.homePlacesRows ? 468 : 530, homePlacesRows: model.homePlacesRows
                ))
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in model.offset = y }
                .onChange(of: model.scrollToRow) { _, row in
                    if let row { proxy.scrollTo(row, anchor: model.anchor) }
                }
            }
            .ignoresSafeArea()
            .onAppear { focused = model.focus }
            .onChange(of: model.focus) { _, row in focused = row }
            .onChange(of: focused) { _, row in model.focused = row }
        }

        private func button(_ row: Int, height: CGFloat) -> some View {
            Button {} label: { Color.gray.frame(width: 281, height: height) }
                .buttonStyle(.plain)
                .focused($focused, equals: row)
        }
    }
}
