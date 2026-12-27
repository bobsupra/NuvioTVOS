import SwiftUI
import XCTest
@testable import NuvioTV

/// Top Navigation Bar swaps the tab view around Settings and App Language redraws the whole app: the
/// page is built again, where the old one was, with the focus on the row just changed.
@MainActor
final class SettingsRebuiltFocusTests: XCTestCase {
    private let suite = "nuvio.tests.settings-rebuilt"
    private let languageKeys = [SettingsKey.language, "AppleLanguages", "AppleLocale"]
    private var savedLanguage: [Any?] = []
    private var window: UIWindow!
    private let page = PageStandIn()

    override func setUp() async throws {
        savedLanguage = languageKeys.map { UserDefaults.standard.object(forKey: $0) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        try setAutomation(true)
    }

    override func tearDown() async throws {
        window.isHidden = true
        SettingsSearchNavigator.shared.cancel()
        AppLocaleManager.shared.setLanguage(.system)
        zip(languageKeys, savedLanguage).forEach { UserDefaults.standard.set($1, forKey: $0) }
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try setAutomation(false)
    }

    func testSwitchingTheTopNavigationBarKeepsTheFocusOnItsRow() async throws {
        try await open("Top Navigation Bar")
        try await press("Top Navigation Bar")
        try await assertTheNewPageFocuses("Top Navigation Bar")
        // Back to the sidebar, which opens over the new page.
        try await press("Top Navigation Bar")
        try await assertTheNewPageFocuses("Top Navigation Bar")
    }

    func testChangingTheAppLanguageKeepsTheFocusOnItsRow() async throws {
        try await open("App Language")
        try await press("App Language")
        try await press("English")
        try await assertTheNewPageFocuses("App Language")
    }

    func testWithDesktopSettingsLayoutThePageOpensAgain() async throws {
        let key = SettingsKey.useDesktopSettingsLayout
        let saved = ProfileSettings.current.object(forKey: key)
        defer { ProfileSettings.current.set(saved, forKey: key) }
        ProfileSettings.current.set(true, forKey: key)
        UserDefaults(suiteName: suite)?.set(true, forKey: key)
        try await open("Top Navigation Bar")
        try await press("Top Navigation Bar")
        try await assertTheNewPageFocuses("Top Navigation Bar")
        try await press("Top Navigation Bar")
        try await assertTheNewPageFocuses("Top Navigation Bar")
        try await press("Back from Layout")
        try await press("Appearance, ")
        try await press("App Language")
        try await press("English")
        try await assertTheNewPageFocuses("App Language")
    }

    /// Goes to the row as Settings' search does, under the top bar.
    private func open(_ title: String) async throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        store.set(true, forKey: SettingsKey.useTopNavigation)
        page.opening = SettingsSearchIndex.shared.entries.first { $0.titleText == title }
        window.rootViewController = UIHostingController(
            rootView: TabsStandIn(store: store, page: page).defaultAppStorage(store).appliesAppLocale()
        )
        try await assertTheNewPageFocuses(title)
    }

    private func press(_ label: String, line: UInt = #line) async throws {
        try await wait(for: "\(label) to press", line: line) { element(label, in: window)?.accessibilityActivate() == true }
    }

    private func assertTheNewPageFocuses(_ label: String, line: UInt = #line) async throws {
        try await wait(for: "a new page", line: line) { page.appearances == 1 }
        page.appearances = 0
        try await wait(for: "the focus on \(label)", line: line) {
            guard let item = UIFocusSystem.focusSystem(for: window)?.focusedItem,
                  let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return false }
            let frame = space.convert(item.frame, to: window.screen.coordinateSpace)
            return element(label, in: window)?.accessibilityFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) == true
        }
    }

    private func wait(for what: String, line: UInt, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for \(what)", line: line)
    }

    /// SwiftUI describes its buttons, and lets them be pressed, only while automation is on.
    private func setAutomation(_ isOn: Bool) throws {
        let symbol = try XCTUnwrap(dlsym(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW), "_AXSSetAutomationEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
    }

    private func element(_ label: String, in parent: NSObject) -> NSObject? {
        if parent.accessibilityLabel?.hasPrefix(label) == true, parent.accessibilityTraits.contains(.button) { return parent }
        let children = (parent.accessibilityElements ?? []) + ((parent as? UIView)?.subviews ?? [])
        return children.lazy.compactMap { $0 as? NSObject }.compactMap { self.element(label, in: $0) }.first
    }
}

private final class PageStandIn {
    var opening: SettingsSearchEntry?
    var appearances = 0
}

/// Holds Settings as the app's tabs do, under the redraw of a new language.
private struct TabsStandIn: View {
    let page: PageStandIn
    @AppStorage(SettingsKey.useTopNavigation) private var storedTopNavigation = false
    @State private var useTopNavigation: Bool
    @State private var category = SettingsCategory.whatsNew
    @State private var search = SettingsSearchState()

    init(store: UserDefaults, page: PageStandIn) {
        self.page = page
        _useTopNavigation = State(initialValue: store.bool(forKey: SettingsKey.useTopNavigation))
    }

    var body: some View {
        Group {
            if useTopNavigation {
                TabView { settings }
            } else {
                TabView { settings }.tabViewStyle(.sidebarAdaptable)
            }
        }
        // As `TVMainTabSettingsObserver` hands the setting to the tabs.
        .onChange(of: storedTopNavigation) { _, isOn in useTopNavigation = isOn }
    }

    private var settings: some View {
        SettingsView(selectedCategory: $category, search: $search)
            .tabItem { Text("Settings") }
            .onAppear {
                page.appearances += 1
                search.opening = page.opening
                page.opening = nil
            }
    }
}
