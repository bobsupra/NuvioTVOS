import SwiftUI
import XCTest
@testable import NuvioTV

/// Settings > Layout > Home Layout: the layouts' shown names and order (`HomeLayoutOption`).
final class HomeLayoutOptionTests: XCTestCase {
    func testLayoutsAreShownByWhatTheyShow() {
        XCTAssertEqual(HomeLayoutOption.label("Modern"), "Default")
        XCTAssertEqual(HomeLayoutOption.label("Grid View"), "Poster Grid")
        XCTAssertEqual(HomeLayoutOption.label("Compact"), "Compact")
    }

    func testLayoutsAreListedByShownName() {
        XCTAssertEqual(HomeLayoutOption.sorted.map(HomeLayoutOption.label), ["Compact", "Default", "Desktop", "Poster Grid", "TV App"])
    }

    func testStoredValuesAreUnchanged() {
        // A profile keeps its layout: only the shown names change.
        XCTAssertEqual(Set(HomeLayoutOption.stored), ["Modern", "Grid View", "Compact", "Desktop", TVAppHome.layout])
        XCTAssertEqual(HomeLayoutOption.sorted, ["Compact", "Modern", "Desktop", "Grid View", TVAppHome.layout])
    }

    func testDesktopAndTVAppShowOneRowPerCatalog() {
        // The rules for a hero above one row per catalog, such as a fast Up press not skipping
        // unbuilt rows to the hero, apply to both.
        XCTAssertTrue(TVHomeLayout.showsOneRowPerCatalog("Desktop"))
        XCTAssertTrue(TVHomeLayout.showsOneRowPerCatalog(TVAppHome.layout))
        XCTAssertFalse(TVHomeLayout.showsOneRowPerCatalog("Modern"))
        XCTAssertFalse(TVHomeLayout.showsOneRowPerCatalog("Grid View"))
        XCTAssertFalse(TVHomeLayout.showsOneRowPerCatalog("Compact"))
    }

    /// Desktop's hero art keeps 38% of the scroll, so it lags behind the page. Grid View and
    /// TV App have the same hero, and their art moves with the page.
    @MainActor
    func testDesktopHeroArtLagsBehindThePage() async throws {
        struct Art: UIViewRepresentable {
            let tag: Int
            func makeUIView(context: Context) -> UIView {
                let view = UIView()
                view.tag = tag
                return view
            }
            func updateUIView(_ uiView: UIView, context: Context) {}
        }
        func scrollView(in view: UIView) -> UIScrollView? {
            view as? UIScrollView ?? view.subviews.lazy.compactMap(scrollView).first
        }

        let host = UIHostingController(rootView: ScrollView {
            HStack {
                Art(tag: 1).modifier(TVGridHeroParallax(isOn: true))
                Art(tag: 2).modifier(TVGridHeroParallax(isOn: false))
            }
            .frame(height: 3000)
        }
        .coordinateSpace(name: TVGridHeroParallax.scrollSpace))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 200_000_000)

        let page = try XCTUnwrap(scrollView(in: host.view))
        let desktop = try XCTUnwrap(page.viewWithTag(1))
        let other = try XCTUnwrap(page.viewWithTag(2))
        func top(_ view: UIView) -> CGFloat { view.convert(view.bounds, to: nil).minY }
        let start = (desktop: top(desktop), other: top(other))
        page.contentOffset.y += 500
        window.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(top(desktop), start.desktop - 190, accuracy: 1)
        XCTAssertEqual(top(other), start.other - 500, accuracy: 1)
    }

    func testAnUnknownStoredValueKeepsItsOwnLabel() {
        XCTAssertEqual(HomeLayoutOption.label("Classic"), L10n.optionLabel("Classic"))
    }
}
