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
                    result.append("frame=\(frame) inset=\(sv.adjustedContentInset) rawInset=\(sv.contentInset) safe=\(sv.safeAreaInsets) offset=\(sv.contentOffset) behavior=\(sv.contentInsetAdjustmentBehavior.rawValue)")
                }
                for sub in view.subviews { walk(sub) }
            }
            walk(root)
            return result
        }
    }
}
