import SwiftUI
import XCTest
@testable import NuvioTV

/// Back from a low row of Desktop, on a page laid out as Home's, and from far along one of its rows.
@MainActor
final class TVHomeLazyRowsTests: XCTestCase {
    func testBackFromTheFourthRowReachesTheFirst() async throws {
        let model = PageModel()
        let host = UIHostingController(rootView: Page(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        await settle(until: { model.focused == 0 })
        for row in 1...4 {
            model.focus = row
            await settle(until: { model.focused == row && !model.isScrolling })
            XCTAssertEqual(model.focused, row, "Down to row \(row)")
        }
        // The phase can read idle over half a second before tvOS stops the page, when the page's own
        // scroll started first. The jump of Back does not take while tvOS's runs.
        await settle(until: { model.offset == 1720 })
        XCTAssertEqual(model.offset, 1720, "the page has stopped at the fourth row")
        XCTAssertFalse(model.built.contains(1), "the stack has taken the first row down")

        model.backs += 1
        await settle(until: { model.built.contains(1) && !model.isScrolling })
        // Home asks for focus on the first row's card for 0.45 s, then lets any card take it.
        XCTAssertEqual(model.movesBeforeFirstRow, 1, "moves of the page before the first row is there")
        XCTAssertEqual(model.offset, 858, accuracy: 1, "with its title at the top")

        // Now that it is there, Back from the row below scrolls to it with the animation.
        model.focus = 2
        await settle(until: { model.focused == 2 && !model.isScrolling })
        model.backs += 1
        await settle(until: { model.animatedBacks == 1 && model.offset == 858 })
        XCTAssertEqual(model.animatedBacks, 1, "scrolls with the animation")
    }

    /// The same with the hero's logo kept whole above the first row (`TVGridHeroScrollTarget`):
    /// the page stops there although Home asks for focus on the row's card during the jump, which
    /// starts tvOS's own scroll.
    func testBackFromTheFourthRowStopsUnderTheHeroLogo() async throws {
        try await backStopsUnderTheHeroLogo(PageModel())
    }

    /// SwiftUI sets the jump's offset again once the row is built. When tvOS's scroll has made its
    /// first step by then, that step is lost, and the scroll, which is relative, ends 10 pt low.
    func testBackStopsUnderTheHeroLogoWhenTheJumpIsSetAgainLate() async throws {
        let model = PageModel()
        model.setsJumpAgainLate = true
        try await backStopsUnderTheHeroLogo(model)
        XCTAssertFalse(model.setsJumpAgainLate, "the jump was set again")
    }

    private func backStopsUnderTheHeroLogo(_ model: PageModel) async throws {
        model.heroText = CGRect(x: 80, y: 360, width: 960, height: 288)
        let host = UIHostingController(rootView: Page(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        await settle(until: { model.focused == 0 })
        for row in 1...4 {
            model.focus = row
            await settle(until: { model.focused == row && !model.isScrolling })
        }
        await settle(until: { model.offset == 1720 })
        XCTAssertEqual(model.offset, 1720, "the page has stopped at the fourth row")
        XCTAssertFalse(model.built.contains(1), "the stack has taken the first row down")

        model.backTakesFocus = true
        model.backs += 1
        await settle(until: { model.focused == 1 && model.offset == 300 })
        XCTAssertEqual(model.focused, 1, "the first row's card")
        XCTAssertEqual(model.offset, 300, accuracy: 1, "with the logo 60 pt from the top")
    }

    /// Back from the 16th card of a row of Desktop (`TVHomeCatalogGridSection` itself), whose lazy
    /// grid has taken the first card down.
    func testBackFromFarAlongARowReachesItsFirstCard() async throws {
        let suite = "TVHomeLazyRowsTests.row"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Desktop", forKey: SettingsKey.homeLayout)
        let model = RowModel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Row(model: model).defaultAppStorage(defaults))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        for card in 0...15 {
            model.focus = card
            await settle(until: { model.focused == card })
            XCTAssertEqual(model.focused, card, "Right to card \(card)")
        }

        // tvOS may still be scrolling the row to that card: the jump stops it first.
        model.backs += 1
        await settle(until: { model.focused == 0 && !model.isReturning })
        XCTAssertEqual(model.focused, 0, "the row's first card")
    }

    /// Waits for `condition` to hold for a few turns in a row, 5 s at most.
    private func settle(until condition: () -> Bool) async {
        var held = 0
        for _ in 0..<100 where held < 4 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            held = condition() ? held + 1 : 0
        }
    }

    @Observable
    final class PageModel {
        var focus = 0
        var backs = 0
        @ObservationIgnored var focused: Int?
        @ObservationIgnored var built: Set<Int> = []
        @ObservationIgnored var animatedBacks = 0
        @ObservationIgnored var offset: CGFloat = 0
        /// Moves of the page since the last Back, and how many came before the first row was built.
        @ObservationIgnored var moves = 0
        @ObservationIgnored var movesBeforeFirstRow: Int?
        @ObservationIgnored var isScrolling = false
        @ObservationIgnored var heroText: CGRect?
        /// Back gives focus to the first row's card, as Home does: no other card can take it meanwhile.
        @ObservationIgnored var backTakesFocus = false
        /// Sets the jump's offset again after the first step of tvOS's scroll, once.
        @ObservationIgnored var setsJumpAgainLate = false
    }

    /// The hero with its button, then a lazy stack of rows, scrolled as Desktop scrolls them.
    private struct Page: View {
        let model: PageModel
        @State private var rows = TVHomeLazyRows()
        @State private var isReturning = false
        @State private var scrollBox = TVScrollViewBox()
        @FocusState private var focused: Int?

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 28) {
                        button(0, height: 64).frame(height: 830, alignment: .bottom)
                        LazyVStack(spacing: 28) {
                            ForEach((1..<7).map(String.init), id: \.self) { id in
                                let row = Int(id) ?? 0
                                button(row, height: 338)
                                    .frame(height: 419.5, alignment: .bottom)
                                    .onAppear {
                                        model.built.insert(row)
                                        if row == 1 { model.movesBeforeFirstRow = model.moves }
                                    }
                                    .onDisappear { model.built.remove(row) }
                                    .modifier(TVHomeLazyRowPresence(id: id, rows: rows))
                                    .id(id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 80)
                    .background { TVScrollViewFinder(box: scrollBox).frame(width: 1, height: 1) }
                }
                .scrollTargetBehavior(TVGridHeroScrollTarget(
                    heroText: { model.heroText }, rowsTop: { 858 }, heroHasFocus: false, firstRowHeight: 419.5, homePlacesRows: true
                ))
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                    model.offset = y
                    model.moves += 1
                    if model.setsJumpAgainLate, model.backTakesFocus, y < 858 {
                        model.setsJumpAgainLate = false
                        scrollBox.scrollView?.contentOffset.y = 858
                    }
                }
                .onScrollPhaseChange { _, phase in
                    model.isScrolling = phase != .idle
                    // Home's `settleGridPageScroll`.
                    guard phase == .idle, let row = rows.jumpedTo, focused == Int(row) else { return }
                    rows.jumpedTo = nil
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(row, anchor: nil) }
                }
                .onChange(of: model.focus) { _, row in
                    focused = row
                    scroll(proxy, to: row, anchor: UnitPoint(x: 0.5, y: 0.62))
                }
                .onChange(of: model.backs) { _, _ in
                    model.moves = 0
                    model.movesBeforeFirstRow = nil
                    if model.backTakesFocus {
                        isReturning = true
                        focused = 1
                    }
                    guard !rows.jump(to: "1", using: proxy) else { return }
                    model.animatedBacks += 1
                    scroll(proxy, to: 1, anchor: .top)
                }
            }
            .ignoresSafeArea()
            .onAppear { focused = 0 }
            .onChange(of: focused) { _, row in
                model.focused = row
                if row == 1 { isReturning = false }
            }
        }

        private func scroll(_ proxy: ScrollViewProxy, to row: Int, anchor: UnitPoint) {
            withAnimation(TVHomeLayout.verticalScrollAnimation) {
                proxy.scrollTo("\(row)", anchor: anchor)
            }
        }

        private func button(_ row: Int, height: CGFloat) -> some View {
            Button {} label: { Color.gray.frame(width: 227, height: height) }
                .buttonStyle(.plain)
                .focused($focused, equals: row)
                .disabled(isReturning && row != 1)
        }
    }

    @Observable
    final class RowModel {
        let section = TVHomeSection(id: "row", title: "Row", items: (0..<30).map {
            NuvioMeta(id: "\($0)", name: "Film \($0)", type: "movie")
        })
        var focus = 0
        var backs = 0
        var isReturning = false
        /// The card tvOS gave focus to.
        @ObservationIgnored var focused: Int?

        func key(_ card: Int) -> String { TVHomeCardIdentity.key(rowID: section.id, item: section.items[card]) }
    }

    /// One row of Desktop, with focus put on its cards as Home does.
    private struct Row: View {
        let model: RowModel
        @FocusState private var focused: String?

        var body: some View {
            TVHomeCatalogGridSection(
                section: model.section,
                homeInputs: .init(
                    rowIndex: 0, isActive: true, isCovered: false, isProfileFocusPending: false,
                    profileGateGeneration: 0, contentIdentity: .init(profileId: "", catalogRevision: 0)
                ),
                watchedTitleKeys: [],
                initialFocusCardKey: nil,
                externalFocus: $focused,
                restrictFocusToCardKey: model.isReturning ? model.key(0) : nil,
                onInitialFocusRequested: {},
                onFocus: { model.focused = Int($0.id) },
                onSelect: { _ in },
                onSeeAllFocus: {},
                onSeeAll: {}
            )
            .equatable()
            .onChange(of: model.focus, initial: true) { _, card in focused = model.key(card) }
            // Home asks for focus on the first card four times, then lets any card take it.
            .task(id: model.backs) {
                guard model.backs > 0 else { return }
                model.isReturning = true
                for wait in [60, 120, 170, 100] {
                    focused = model.key(0)
                    try? await Task.sleep(for: .milliseconds(wait))
                }
                model.isReturning = false
            }
        }
    }
}
