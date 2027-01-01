import XCTest
import SwiftUI
import UIKit
@testable import NuvioTV

final class DetailsFocusedButtonTitleTests: XCTestCase {
    func testSettingSyncsWithTheOtherDetailsPageSettings() {
        XCTAssertEqual(SettingsKey.detailsFocusedButtonTitle, "nuvio.tv.settings.layout.detailsFocusedButtonTitle")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.detailsFocusedButtonTitle))
        XCTAssertFalse(SettingsKey.deviceLocal.contains(SettingsKey.detailsFocusedButtonTitle))
    }

    func testFocusedButtonTitleIsOnByDefault() {
        XCTAssertTrue(DetailsActionButtonLook.focusedButtonTitleByDefault)
    }

    func testOffPlayAndListButtonsShowTheirTitleAndPlayStaysWhite() {
        for focused in [false, true] {
            XCTAssertTrue(look(isPrimary: true, isFocused: false, rowHasFocus: focused, on: false).title)
            XCTAssertTrue(look(isPrimary: true, isFocused: false, rowHasFocus: focused, on: false).filled)
            XCTAssertTrue(look(isWide: true, isFocused: focused, rowHasFocus: focused, on: false).title)
            XCTAssertFalse(look(isFocused: focused, rowHasFocus: focused, on: false).title)
        }
        XCTAssertTrue(look(isFocused: true, rowHasFocus: true, on: false).filled)
        XCTAssertFalse(look(isFocused: false, rowHasFocus: true, on: false).filled)
    }

    func testOnOnlyTheFocusedButtonShowsItsTitleAndIsWhite() {
        XCTAssertTrue(look(isFocused: true, rowHasFocus: true, on: true).title)
        XCTAssertTrue(look(isFocused: true, rowHasFocus: true, on: true).filled)
        XCTAssertFalse(look(isFocused: false, rowHasFocus: true, on: true).title)
        XCTAssertFalse(look(isFocused: false, rowHasFocus: true, on: true).filled)
        // Play, while another button has focus: icon only, not white.
        XCTAssertFalse(look(isPrimary: true, isFocused: false, rowHasFocus: true, on: true).title)
        XCTAssertFalse(look(isPrimary: true, isFocused: false, rowHasFocus: true, on: true).filled)
    }

    func testOnPlayShowsItsTitleWhileFocusIsElsewhereOnThePage() {
        XCTAssertTrue(look(isPrimary: true, isFocused: false, rowHasFocus: false, on: true).title)
        XCTAssertFalse(look(isPrimary: true, isFocused: false, rowHasFocus: false, on: true).filled)
    }

    func testListStatusAlwaysShowsAndAButtonWithoutTitleNever() {
        XCTAssertTrue(look(isWide: true, isFocused: false, rowHasFocus: true, on: true).title)
        XCTAssertFalse(look(hasTitle: false, isFocused: true, rowHasFocus: true, on: true).title)
        XCTAssertFalse(look(hasTitle: false, isPrimary: true, isFocused: true, rowHasFocus: true, on: false).title)
    }

    func testActionsBelowInfoDefaultsOnOnlyForTVAppAndRespectsExplicitChoice() {
        XCTAssertTrue(DetailsActionButtonLook.actionsBelowInfo(storedValue: nil, homeLayout: TVAppHome.layout))
        XCTAssertFalse(DetailsActionButtonLook.actionsBelowInfo(storedValue: nil, homeLayout: "Modern"))
        XCTAssertFalse(DetailsActionButtonLook.actionsBelowInfo(storedValue: nil, homeLayout: "Compact"))
        XCTAssertFalse(DetailsActionButtonLook.actionsBelowInfo(storedValue: nil, homeLayout: "Grid View"))

        XCTAssertFalse(DetailsActionButtonLook.actionsBelowInfo(storedValue: false, homeLayout: TVAppHome.layout))
        XCTAssertTrue(DetailsActionButtonLook.actionsBelowInfo(storedValue: true, homeLayout: "Modern"))
    }

    private func look(
        hasTitle: Bool = true,
        isPrimary: Bool = false,
        isWide: Bool = false,
        isFocused: Bool,
        rowHasFocus: Bool,
        on: Bool
    ) -> (title: Bool, filled: Bool) {
        (
            DetailsActionButtonLook.showsTitle(
                hasTitle: hasTitle,
                isPrimary: isPrimary,
                isWide: isWide,
                isFocused: isFocused,
                rowHasFocus: rowHasFocus,
                focusedButtonTitle: on
            ),
            DetailsActionButtonLook.isFilled(isPrimary: isPrimary, isFocused: isFocused, focusedButtonTitle: on)
        )
    }
}

final class TVCAStripAlignmentTests: XCTestCase {
    func testTargetOffsetXSubtractsLeadingInset() {
        XCTAssertEqual(TVCAStrip<EmptyView>.targetOffsetX(index: 0, step: 278, leadingInset: 80), -80)
        XCTAssertEqual(TVCAStrip<EmptyView>.targetOffsetX(index: 1, step: 278, leadingInset: 80), 198)
        XCTAssertEqual(TVCAStrip<EmptyView>.targetOffsetX(index: 2, step: 278, leadingInset: 0), 556)
    }

    @MainActor
    func testSeasonSelectorAlignmentMatchesLeadingEdgeAcrossLayouts() async {
        struct PillBar: View {
            let idPrefix: String
            let leadingPadding: CGFloat
            var body: some View {
                GeometryReader { geo in
                    let globalFrame = geo.frame(in: .global)
                    let edgeInset = max(0, globalFrame.minX)
                    let trailingInset = max(0, UIScreen.main.bounds.width - globalFrame.maxX)
                    let stripWidth = geo.size.width + edgeInset + trailingInset
                    ScrollViewReader { _ in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                Color.clear.frame(width: 0, height: 1).id("leading")
                                LazyHStack(spacing: 22) {
                                    ForEach([1, 2], id: \.self) { season in
                                        Button {} label: {
                                            Text("Season \(season)")
                                                .font(.system(size: 30, weight: .semibold))
                                                .lineLimit(1)
                                                .padding(.horizontal, 30)
                                                .frame(height: 70)
                                                .background(Capsule().fill(season == 1 ? Color.white : Color.gray))
                                        }
                                        .buttonStyle(PosterCardButtonStyle())
                                        .focusEffectDisabledIfAvailable()
                                        .background(GeometryProbe(id: "\(idPrefix)-s\(season)"))
                                        .id(season)
                                    }
                                }
                                .padding(.leading, edgeInset)
                                .padding(.trailing, max(96, trailingInset))
                                .padding(.vertical, 8)
                            }
                        }
                        .scrollClipDisabledIfAvailable()
                        .frame(width: stripWidth, height: 86, alignment: .leading)
                        .offset(x: -edgeInset)
                    }
                }
                .frame(height: 86)
                .padding(.leading, leadingPadding)
            }
        }

        let host = UIHostingController(
            rootView: GeometryReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 30) {
                        Text("Watched 0/14 episodes")
                            .padding(.horizontal, 34)
                            .padding(.vertical, 14)
                            .background(Capsule().fill(Color.gray))
                            .background(GeometryProbe(id: "watched-tvapp"))
                        PillBar(idPrefix: "tvapp", leadingPadding: 0)

                        Text("Watched 0/14 episodes")
                            .padding(.horizontal, 34)
                            .padding(.vertical, 14)
                            .background(Capsule().fill(Color.gray))
                            .padding(.leading, 56)
                            .background(GeometryProbe(id: "watched-modern"))
                        PillBar(idPrefix: "modern", leadingPadding: 56)
                    }
                    .frame(width: proxy.size.width, alignment: .leading)
                }
                .scrollClipDisabledIfAvailable()
            }
            .background(Color.black.ignoresSafeArea())
        )

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(50))
            host.view.layoutIfNeeded()
        }

        let probes = GeometryProbe.collect(in: host.view)
        XCTAssertNotNil(probes["watched-tvapp"])
        XCTAssertNotNil(probes["tvapp-s1"])
        XCTAssertNotNil(probes["watched-modern"])
        XCTAssertNotNil(probes["modern-s1"])
        if let watched = probes["watched-tvapp"], let s1 = probes["tvapp-s1"] {
            XCTAssertEqual(s1.minX, watched.minX, accuracy: 1.0)
        }
        if let watched = probes["watched-modern"], let s1 = probes["modern-s1"] {
            XCTAssertEqual(s1.minX, watched.minX + 56, accuracy: 1.0)
        }
        window.isHidden = true
    }

    @MainActor
    func testHostedStripKeepsFirstItemAlignedWithHeaderInsideSafeArea() async {
        let host = UIHostingController(
            rootView: GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 28) {
                            Text("Watched 0/14 episodes")
                                .frame(width: 400, height: 60, alignment: .leading)
                                .background(GeometryProbe(id: "watched"))

                            ScrollViewReader { scrollProxy in
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 22) {
                                        Text("Season 1")
                                            .frame(width: 190, height: 70)
                                            .background(GeometryProbe(id: "season1"))
                                            .id(1)
                                        Text("Season 2")
                                            .frame(width: 190, height: 70)
                                            .id(2)
                                    }
                                    .padding(.trailing, 96)
                                    .padding(.vertical, 8)
                                }
                                .scrollClipDisabledIfAvailable()
                                .onAppear {
                                    scrollProxy.scrollTo(1, anchor: .center)
                                }
                            }

                            Text("Creator and Cast")
                                .font(.system(size: 36, weight: .semibold))
                                .frame(width: 300, height: 64, alignment: .leading)
                                .background(GeometryProbe(id: "header"))

                            TVCAStrip(index: 0, step: 278, animated: false) {
                                HStack(alignment: .top, spacing: 58) {
                                    Color.red
                                        .frame(width: 220, height: 220)
                                        .background(GeometryProbe(id: "item0"))
                                    Color.blue
                                        .frame(width: 220, height: 220)
                                }
                            }
                        }
                        .padding(.leading, 0)
                        .frame(width: proxy.size.width, alignment: .leading)
                    }
                    .scrollClipDisabledIfAvailable()
                }
            }
        )
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 60, left: 80, bottom: 60, right: 80)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(50))
            host.view.layoutIfNeeded()
        }

        let probes = GeometryProbe.collect(in: host.view)
        let scrollDetails = GeometryProbe.describeScrollViews(in: host.view, window: window)
        XCTAssertNotNil(probes["watched"])
        XCTAssertNotNil(probes["season1"])
        XCTAssertNotNil(probes["header"])
        XCTAssertNotNil(probes["item0"])
        if let watched = probes["watched"], let season1 = probes["season1"] {
            XCTAssertEqual(
                season1.minX,
                watched.minX,
                accuracy: 1.0,
                "SEASON MISMATCH: season1=\(season1.minX) watched=\(watched.minX) scrolls=\(scrollDetails)"
            )
        }
        if let header = probes["header"], let item0 = probes["item0"] {
            XCTAssertEqual(
                item0.minX,
                header.minX,
                accuracy: 1.0,
                "STRIP MISMATCH: item0=\(item0.minX) header=\(header.minX) scrolls=\(scrollDetails)"
            )
        }
        window.isHidden = true
    }

    @MainActor
    func testHostedRTLTVCAStripAlignsItemsWithHeader() async {
        @MainActor
        func measure(index: Int) async -> (probes: [String: CGRect], scrolls: [String]) {
            let host = UIHostingController(
                rootView: GeometryReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 28) {
                            Text("طاقم التمثيل")
                                .font(.system(size: 36, weight: .semibold))
                                .frame(width: 300, height: 64, alignment: .leading)
                                .background(GeometryProbe(id: "header"))

                            TVCAStrip(index: index, step: 278, animated: false) {
                                HStack(alignment: .top, spacing: 58) {
                                    Color.red
                                        .frame(width: 220, height: 220)
                                        .background(GeometryProbe(id: "item0"))
                                    Color.blue
                                        .frame(width: 220, height: 220)
                                        .background(GeometryProbe(id: "item1"))
                                    Color.green
                                        .frame(width: 220, height: 220)
                                        .background(GeometryProbe(id: "item2"))
                                }
                            }
                        }
                        .frame(width: proxy.size.width, alignment: .leading)
                    }
                    .scrollClipDisabledIfAvailable()
                }
                .environment(\.layoutDirection, .rightToLeft)
            )
            host.additionalSafeAreaInsets = UIEdgeInsets(top: 60, left: 80, bottom: 60, right: 80)

            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(50))
                host.view.layoutIfNeeded()
            }
            let probes = GeometryProbe.collect(in: host.view)
            let scrolls = GeometryProbe.describeScrollViews(in: host.view, window: window)
            window.isHidden = true
            return (probes, scrolls)
        }

        let at0 = await measure(index: 0)
        XCTAssertNotNil(at0.probes["header"])
        XCTAssertNotNil(at0.probes["item0"])
        if let header = at0.probes["header"], let item0 = at0.probes["item0"] {
            XCTAssertEqual(
                item0.maxX,
                header.maxX,
                accuracy: 1.5,
                "RTL TVCAStrip index=0 MISMATCH: item0=\(item0) header=\(header) scrolls=\(at0.scrolls)"
            )
        }

        let at1 = await measure(index: 1)
        XCTAssertNotNil(at1.probes["header"])
        XCTAssertNotNil(at1.probes["item1"])
        if let header = at1.probes["header"], let item1 = at1.probes["item1"] {
            XCTAssertEqual(
                item1.maxX,
                header.maxX,
                accuracy: 1.5,
                "RTL TVCAStrip index=1 MISMATCH: item1=\(item1) header=\(header) scrolls=\(at1.scrolls)"
            )
        }
    }

    @MainActor
    func testHostedRTLModernRowAlignsTitleAndCardsAcrossScrollAndBackdropExpansion() async throws {
        let items: [NuvioMeta] = try (0..<12).map { i in
            let payload: [String: Any] = ["id": "rtl-item-\(i)", "type": "movie", "name": "Item \(i)"]
            return try JSONDecoder().decode(NuvioMeta.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let card2Key = TVHomeCardIdentity.key(rowID: "rtl-row", item: items[2])

        struct RowSnapshot {
            let svDesc: String
            let svFrame: CGRect
            let contentSize: CGSize
            let contentOffset: CGPoint
            let adjustedInset: UIEdgeInsets
            let titleRef: CGRect
            let horizontalEdgeInset: CGFloat
            let expectedOffsetX: CGFloat
            let focusedCardWindowEdge: CGFloat
        }

        @MainActor
        func waitLayout(_ host: UIHostingController<some View>, ticks: Int = 12) async {
            host.view.layoutIfNeeded()
            for _ in 0..<ticks {
                try? await Task.sleep(for: .milliseconds(50))
                host.view.layoutIfNeeded()
            }
        }

        @MainActor
        func snapshot(
            in window: UIWindow,
            root: UIView,
            distance: CGFloat,
            isRTL: Bool
        ) -> RowSnapshot? {
            let probes = GeometryProbe.collect(in: root)
            guard let sv = GeometryProbe.findHorizontalScrollView(in: root),
                  let titleRef = probes["title-ref"] else { return nil }
            let svFrame = sv.convert(sv.bounds, to: window)
            let horizontalEdgeInset = isRTL
                ? max(0, UIScreen.main.bounds.width - titleRef.maxX - TVLayout.rowLeading)
                : max(0, titleRef.minX - TVLayout.rowLeading)
            let contentLeading = horizontalEdgeInset + TVLayout.rowLeading
            let expectedOffsetX = TVScrollMove.horizontalOffsetX(
                forLeadingDistance: distance,
                in: sv,
                isRTL: isRTL
            )
            let focusedCardWindowEdge: CGFloat = isRTL
                ? svFrame.minX + (sv.contentSize.width - contentLeading - distance - sv.contentOffset.x)
                : svFrame.minX + (contentLeading + distance - sv.contentOffset.x)
            let svDesc = "frame=\(svFrame) bounds=\(sv.bounds) contentSize=\(sv.contentSize) offset=\(sv.contentOffset) inset=\(sv.adjustedContentInset) behavior=\(sv.contentInsetAdjustmentBehavior.rawValue) sem=\(sv.semanticContentAttribute.rawValue)"
            return RowSnapshot(
                svDesc: svDesc,
                svFrame: svFrame,
                contentSize: sv.contentSize,
                contentOffset: sv.contentOffset,
                adjustedInset: sv.adjustedContentInset,
                titleRef: titleRef,
                horizontalEdgeInset: horizontalEdgeInset,
                expectedOffsetX: expectedOffsetX,
                focusedCardWindowEdge: focusedCardWindowEdge
            )
        }

        @MainActor
        func measure(
            layout: String,
            direction: LayoutDirection,
            initialScrollIndex: Int,
            landscapeFocusedId: String? = nil
        ) async -> RowSnapshot? {
            let isRTL = direction == .rightToLeft
            let step = TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: layout)
                + TVCollectionFolderCardLayout.rowSpacing(layoutMode: layout)
            let distance = CGFloat(initialScrollIndex) * step
            let host = UIHostingController(
                rootView: GeometryReader { proxy in
                    let horizontalEdgeInset = max(0, (UIScreen.main.bounds.width - proxy.size.width) / 2)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Title")
                            .frame(width: 240, height: 36, alignment: .leading)
                            .background(GeometryProbe(id: "title-ref"))
                            .padding(.leading, TVLayout.rowLeading)
                        TVCatalogRow(
                            id: "rtl-row",
                            title: "الأفلام الشائعة",
                            horizontalEdgeInset: horizontalEdgeInset,
                            layoutModeOverride: layout,
                            items: items,
                            initialScrollIndex: initialScrollIndex,
                            initialFocusCardKey: nil,
                            landscapeFocusedId: landscapeFocusedId,
                            onInitialFocusRequested: {},
                            onFocus: { _ in },
                            onBlur: { _ in },
                            onApproachEnd: { _ in },
                            onSelect: { _ in }
                        )
                    }
                    .frame(width: proxy.size.width, alignment: .leading)
                }
                .environment(\.layoutDirection, direction)
            )

            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            window.rootViewController = host
            window.makeKeyAndVisible()
            await waitLayout(host)
            let result = snapshot(in: window, root: host.view, distance: distance, isRTL: isRTL)
            window.isHidden = true
            return result
        }

        // Verify Modern RTL at index 0, index 2, and index 2 expanded
        let modernStep = TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: "Modern")
            + TVCollectionFolderCardLayout.rowSpacing(layoutMode: "Modern")
        for (label, index, expanded) in [
            ("Modern RTL index=0", 0, Optional<String>.none),
            ("Modern RTL index=2", 2, Optional<String>.none),
            ("Modern RTL index=2 expanded", 2, Optional<String>.some(card2Key)),
        ] {
            let measured = await measure(layout: "Modern", direction: .rightToLeft, initialScrollIndex: index, landscapeFocusedId: expanded)
            let snap = try XCTUnwrap(measured, "\(label) missing snapshot")
            XCTAssertEqual(snap.adjustedInset.left, 0, accuracy: 0.5, "\(label) left inset not 0: \(snap.svDesc)")
            XCTAssertEqual(snap.adjustedInset.right, 0, accuracy: 0.5, "\(label) right inset not 0: \(snap.svDesc)")
            XCTAssertEqual(snap.contentOffset.x, snap.expectedOffsetX, accuracy: 1.0, "\(label) offset mismatch: \(snap.svDesc)")
            XCTAssertEqual(snap.focusedCardWindowEdge, snap.titleRef.maxX, accuracy: 2.0, "\(label) card maxX mismatch: cardMaxX=\(snap.focusedCardWindowEdge) titleRef=\(snap.titleRef) sv=\(snap.svDesc)")
        }

        // Verify Compact RTL at index 0 and index 2
        for index in [0, 2] {
            let label = "Compact RTL index=\(index)"
            let measured = await measure(layout: "Compact", direction: .rightToLeft, initialScrollIndex: index)
            let snap = try XCTUnwrap(measured, "\(label) missing snapshot")
            XCTAssertEqual(snap.adjustedInset.left, 0, accuracy: 0.5, "\(label) left inset not 0: \(snap.svDesc)")
            XCTAssertEqual(snap.adjustedInset.right, 0, accuracy: 0.5, "\(label) right inset not 0: \(snap.svDesc)")
            XCTAssertEqual(snap.contentOffset.x, snap.expectedOffsetX, accuracy: 1.0, "\(label) offset mismatch: \(snap.svDesc)")
            XCTAssertEqual(snap.focusedCardWindowEdge, snap.titleRef.maxX, accuracy: 2.0, "\(label) card maxX mismatch: cardMaxX=\(snap.focusedCardWindowEdge) titleRef=\(snap.titleRef) sv=\(snap.svDesc)")
        }

        // Quick LTR sanity check for Modern at index 0 and index 2
        for index in [0, 2] {
            let label = "Modern LTR index=\(index)"
            let measured = await measure(layout: "Modern", direction: .leftToRight, initialScrollIndex: index)
            let snap = try XCTUnwrap(measured, "\(label) missing snapshot")
            XCTAssertEqual(snap.adjustedInset.left, 0, accuracy: 0.5, "\(label) left inset not 0: \(snap.svDesc)")
            XCTAssertEqual(snap.adjustedInset.right, 0, accuracy: 0.5, "\(label) right inset not 0: \(snap.svDesc)")
            XCTAssertEqual(snap.contentOffset.x, snap.expectedOffsetX, accuracy: 1.0, "\(label) offset mismatch: \(snap.svDesc)")
            XCTAssertEqual(snap.focusedCardWindowEdge, snap.titleRef.minX, accuracy: 2.0, "\(label) card minX mismatch: cardMinX=\(snap.focusedCardWindowEdge) titleRef=\(snap.titleRef) sv=\(snap.svDesc)")
        }

        // Live state transition: start Modern RTL at index=2 collapsed, then expand card 2 on the live hosted view.
        struct LiveRTLModernRow: View {
            let landscapeFocusedId: String?
            let items: [NuvioMeta]
            var body: some View {
                GeometryReader { proxy in
                    let horizontalEdgeInset = max(0, (UIScreen.main.bounds.width - proxy.size.width) / 2)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Title")
                            .frame(width: 240, height: 36, alignment: .leading)
                            .background(GeometryProbe(id: "title-ref"))
                            .padding(.leading, TVLayout.rowLeading)
                        TVCatalogRow(
                            id: "rtl-row",
                            title: "الأفلام الشائعة",
                            horizontalEdgeInset: horizontalEdgeInset,
                            layoutModeOverride: "Modern",
                            items: items,
                            initialScrollIndex: 2,
                            initialFocusCardKey: nil,
                            landscapeFocusedId: landscapeFocusedId,
                            suppressFocusAnimations: true,
                            onInitialFocusRequested: {},
                            onFocus: { _ in },
                            onBlur: { _ in },
                            onApproachEnd: { _ in },
                            onSelect: { _ in }
                        )
                    }
                    .frame(width: proxy.size.width, alignment: .leading)
                }
                .environment(\.layoutDirection, .rightToLeft)
            }
        }

        let liveHost = UIHostingController(rootView: LiveRTLModernRow(landscapeFocusedId: nil, items: items))
        let liveWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        liveWindow.rootViewController = liveHost
        liveWindow.makeKeyAndVisible()
        await waitLayout(liveHost)

        let before = try XCTUnwrap(snapshot(in: liveWindow, root: liveHost.view, distance: 2 * modernStep, isRTL: true), "Live RTL before missing")
        XCTAssertEqual(before.focusedCardWindowEdge, before.titleRef.maxX, accuracy: 2.0, "Live RTL before mismatch: \(before.svDesc)")

        liveHost.rootView = LiveRTLModernRow(landscapeFocusedId: card2Key, items: items)
        liveHost.view.setNeedsLayout()
        await waitLayout(liveHost, ticks: 18)
        CATransaction.flush()

        let after = try XCTUnwrap(snapshot(in: liveWindow, root: liveHost.view, distance: 2 * modernStep, isRTL: true), "Live RTL after missing")
        XCTAssertGreaterThan(after.contentSize.width, before.contentSize.width + 100, "Expected contentSize growth on backdrop expand: before=\(before.svDesc) after=\(after.svDesc)")
        XCTAssertEqual(after.contentOffset.x, after.expectedOffsetX, accuracy: 1.0, "Live RTL after expansion offset mismatch: before=\(before.svDesc) after=\(after.svDesc)")
        XCTAssertEqual(after.focusedCardWindowEdge, after.titleRef.maxX, accuracy: 2.0, "Live RTL after expansion card maxX mismatch: cardMaxX=\(after.focusedCardWindowEdge) titleRef=\(after.titleRef) sv=\(after.svDesc)")
        liveWindow.isHidden = true
    }

    @MainActor
    func testHostedRTLFolderAndLoadingRowsAlignWithTitle() async throws {
        // The cards are found by their accessibility elements, which SwiftUI builds only for automation.
        try setAutomation(true)
        defer { try? setAutomation(false) }
        let folders: [TVCollectionFolderItem] = try (0..<6).map { i in
            let data = Data(#"{"id":"f\#(i)","title":"Folder \#(i)"}"#.utf8)
            let decoded = try JSONDecoder().decode(NuvioCollectionFolder.self, from: data)
            return TVCollectionFolderItem(collectionId: "col", folder: decoded, sources: [])
        }

        @MainActor
        func measureFolder(initialScrollIndex: Int) async -> (cardFrames: [CGRect], titleRef: CGRect?) {
            let host = UIHostingController(
                rootView: GeometryReader { proxy in
                    let horizontalEdgeInset = max(0, (UIScreen.main.bounds.width - proxy.size.width) / 2)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Ref")
                            .frame(width: 240, height: 36, alignment: .leading)
                            .background(GeometryProbe(id: "title-ref"))
                            .padding(.leading, TVLayout.rowLeading)
                        TVCollectionFolderRow(
                            id: "rtl-folder",
                            title: "المجموعات",
                            horizontalEdgeInset: horizontalEdgeInset,
                            folders: folders,
                            initialScrollIndex: initialScrollIndex,
                            onScrollIndexChange: { _ in },
                            initialFocusCardKey: nil,
                            onInitialFocusRequested: {},
                            onFocus: { _ in },
                            onSelect: { _ in }
                        )
                    }
                    .frame(width: proxy.size.width, alignment: .leading)
                }
                .environment(\.layoutDirection, .rightToLeft)
            )
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(50))
                host.view.layoutIfNeeded()
            }
            let cards = GeometryProbe.findPosterCardFrames(in: host.view, window: window)
            let titleRef = GeometryProbe.collect(in: host.view)["title-ref"]
            window.isHidden = true
            return (cards, titleRef)
        }

        let folderAt0 = await measureFolder(initialScrollIndex: 0)
        let folderRef0 = try XCTUnwrap(folderAt0.titleRef, "RTL Folder index=0 missing title-ref")
        XCTAssertFalse(folderAt0.cardFrames.isEmpty, "RTL Folder index=0 found no cards")
        if let first = folderAt0.cardFrames.max(by: { $0.maxX < $1.maxX }) {
            XCTAssertEqual(
                first.maxX,
                folderRef0.maxX,
                accuracy: 2.0,
                "RTL Folder index=0 MISMATCH: card=\(first) expectedMaxX=\(folderRef0.maxX) allCards=\(folderAt0.cardFrames)"
            )
        }

        let folderAt1 = await measureFolder(initialScrollIndex: 1)
        let folderRef1 = try XCTUnwrap(folderAt1.titleRef, "RTL Folder index=1 missing title-ref")
        let folderCard1 = folderAt1.cardFrames.first(where: { abs($0.maxX - folderRef1.maxX) < 10 })
        XCTAssertNotNil(
            folderCard1,
            "RTL Folder index=1 card not aligned under title (expected maxX≈\(folderRef1.maxX)); cards=\(folderAt1.cardFrames)"
        )

        @MainActor
        func measureLoading(initialScrollIndex: Int) async -> (cardFrames: [CGRect], titleRef: CGRect?) {
            let host = UIHostingController(
                rootView: GeometryReader { proxy in
                    let horizontalEdgeInset = max(0, (UIScreen.main.bounds.width - proxy.size.width) / 2)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Ref")
                            .frame(width: 240, height: 36, alignment: .leading)
                            .background(GeometryProbe(id: "title-ref"))
                            .padding(.leading, TVLayout.rowLeading)
                        TVLoadingCatalogRow(
                            id: "rtl-loading",
                            title: "جارٍ التحميل",
                            horizontalEdgeInset: horizontalEdgeInset,
                            initialScrollIndex: initialScrollIndex
                        )
                    }
                    .frame(width: proxy.size.width, alignment: .leading)
                }
                .environment(\.layoutDirection, .rightToLeft)
            )
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(50))
                host.view.layoutIfNeeded()
            }
            let cards = GeometryProbe.findPosterCardFrames(in: host.view, window: window)
            let titleRef = GeometryProbe.collect(in: host.view)["title-ref"]
            window.isHidden = true
            return (cards, titleRef)
        }

        let loadingAt0 = await measureLoading(initialScrollIndex: 0)
        let loadingRef0 = try XCTUnwrap(loadingAt0.titleRef, "RTL Loading index=0 missing title-ref")
        XCTAssertFalse(loadingAt0.cardFrames.isEmpty, "RTL Loading index=0 found no cards")
        if let first = loadingAt0.cardFrames.max(by: { $0.maxX < $1.maxX }) {
            XCTAssertEqual(
                first.maxX,
                loadingRef0.maxX,
                accuracy: 2.0,
                "RTL Loading index=0 MISMATCH: card=\(first) expectedMaxX=\(loadingRef0.maxX) allCards=\(loadingAt0.cardFrames)"
            )
        }

        let loadingAt1 = await measureLoading(initialScrollIndex: 1)
        let loadingRef1 = try XCTUnwrap(loadingAt1.titleRef, "RTL Loading index=1 missing title-ref")
        let loadingCard1 = loadingAt1.cardFrames.first(where: { abs($0.maxX - loadingRef1.maxX) < 10 })
        XCTAssertNotNil(
            loadingCard1,
            "RTL Loading index=1 card not aligned under title (expected maxX≈\(loadingRef1.maxX)); cards=\(loadingAt1.cardFrames)"
        )
    }

    private final class ProbeView: UIView {
        let id: String
        init(id: String) {
            self.id = id
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    private struct GeometryProbe: UIViewRepresentable {
        let id: String
        func makeUIView(context: Context) -> ProbeView { ProbeView(id: id) }
        func updateUIView(_ uiView: ProbeView, context: Context) {}

        static func collect(in root: UIView) -> [String: CGRect] {
            var result: [String: CGRect] = [:]
            func walk(_ view: UIView) {
                if let probe = view as? ProbeView, let window = probe.window {
                    result[probe.id] = probe.convert(probe.bounds, to: window)
                }
                for sub in view.subviews { walk(sub) }
            }
            walk(root)
            return result
        }

        static func describeScrollViews(in root: UIView, window: UIWindow) -> [String] {
            var result: [String] = []
            func walk(_ view: UIView) {
                if let sv = view as? UIScrollView {
                    let frame = sv.convert(sv.bounds, to: window)
                    result.append("frame=\(frame) contentSize=\(sv.contentSize) inset=\(sv.adjustedContentInset) rawInset=\(sv.contentInset) safe=\(sv.safeAreaInsets) offset=\(sv.contentOffset) transform=\(sv.transform) sem=\(sv.semanticContentAttribute.rawValue) behavior=\(sv.contentInsetAdjustmentBehavior.rawValue)")
                }
                for sub in view.subviews { walk(sub) }
            }
            walk(root)
            return result
        }

        static func findHorizontalScrollView(in root: UIView) -> UIScrollView? {
            if let sv = root as? UIScrollView { return sv }
            for sub in root.subviews {
                if let found = findHorizontalScrollView(in: sub) { return found }
            }
            return nil
        }

        static func findPosterCardFrames(in root: UIView?, window: UIWindow) -> [CGRect] {
            guard let root else { return [] }
            var frames: [CGRect] = []
            func walk(_ obj: Any) {
                if let view = obj as? UIView {
                    if view.canBecomeFocused {
                        let f = view.convert(view.bounds, to: window)
                        if f.width >= 150 && f.height >= 200 {
                            frames.append(f)
                        }
                    }
                    for sub in view.subviews { walk(sub) }
                }
            }
            walk(root)
            if frames.isEmpty {
                // SwiftUI buttons may be represented as accessibility elements rather than UIViews.
                func walkAX(_ element: NSObject) {
                    if element.isAccessibilityElement {
                        let f = element.accessibilityFrame
                        if f.width >= 150 && f.height >= 200 {
                            frames.append(f)
                        }
                    }
                    if let count = element.accessibilityElementCount() as Int?, count > 0, count != NSNotFound {
                        for i in 0..<count {
                            if let child = element.accessibilityElement(at: i) as? NSObject {
                                walkAX(child)
                            }
                        }
                    } else if let children = element.accessibilityElements {
                        for child in children {
                            if let ns = child as? NSObject { walkAX(ns) }
                        }
                    }
                }
                walkAX(root)
            }
            return frames
        }

        static func findLabelFrame(containing text: String, in root: UIView, window: UIWindow) -> CGRect? {
            func walk(_ view: UIView) -> CGRect? {
                if let label = view.accessibilityLabel, label.contains(text), view.accessibilityFrame.width > 0 {
                    return view.accessibilityFrame
                }
                for sub in view.subviews {
                    if let found = walk(sub) { return found }
                }
                return nil
            }
            return walk(root)
        }
    }
}
