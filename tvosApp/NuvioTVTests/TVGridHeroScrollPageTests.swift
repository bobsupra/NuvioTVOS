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
                        ForEach(1..<5) { row in
                            button(row, height: 421).padding(.top, 38).frame(height: 468, alignment: .top).id(row)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollTargetBehavior(TVGridHeroScrollTarget(heroText: { text }, heroHasFocus: false, firstRowHeight: 530))
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in model.offset = y }
                .onChange(of: model.scrollToRow) { _, row in
                    if let row { proxy.scrollTo(row, anchor: .top) }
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
