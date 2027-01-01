import SwiftUI
import XCTest
@testable import NuvioTV

/// Top Navigation Bar and Nuvio Icon Sidebar swap the tabs around Settings, App Language and App Font
/// redraw the whole app: the page is built again, where the old one was, with the focus on the row just
/// changed.
@MainActor
final class SettingsRebuiltFocusTests: XCTestCase {
    private let suite = "nuvio.tests.settings-rebuilt"
    private let languageKeys = [SettingsKey.language, "AppleLanguages", "AppleLocale"]
    private var savedLanguage: [Any?] = []
    private var savedFonts: [(store: UserDefaults, value: Any?)] = []
    private var window: UIWindow!
    private let page = PageStandIn()

    override func setUp() async throws {
        savedLanguage = languageKeys.map { UserDefaults.standard.object(forKey: $0) }
        savedFonts = [ProfileSettings.current, .standard].map { ($0, $0.object(forKey: SettingsKey.font)) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        try setAutomation(true)
    }

    override func tearDown() async throws {
        window.isHidden = true
        // Kept, the page would be built again by the next test's language or font, and end its return.
        window.rootViewController = nil
        SettingsSearchNavigator.shared.cancel()
        AppLocaleManager.shared.setLanguage(.system)
        zip(languageKeys, savedLanguage).forEach { UserDefaults.standard.set($1, forKey: $0) }
        savedFonts.forEach { $0.store.set($0.value, forKey: SettingsKey.font) }
        AppFontManager.shared.reloadFromProfileStore()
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

    func testSwitchingTheNuvioIconSidebarKeepsTheFocusOnItsRow() async throws {
        SettingsSearchNavigator.shared.listWillTakeFocus = true
        try await open("Nuvio Icon Sidebar", under: SettingsKey.useNuvioRail)
        try await wait(for: "the list to take the focus", line: #line) { !SettingsSearchNavigator.shared.listWillTakeFocus }
        page.waitedForTheList = false
        // To tvOS's sidebar, which opens over the new page.
        try await press("Nuvio Icon Sidebar")
        try await assertTheNewPageFocuses("Nuvio Icon Sidebar")
        XCTAssertTrue(page.waitedForTheList)
        try await press("Nuvio Icon Sidebar")
        try await assertTheNewPageFocuses("Nuvio Icon Sidebar")
    }

    func testChangingTheAppFontKeepsTheFocusOnItsRow() async throws {
        try await open("App Font")
        try await press("App Font")
        try await choose("System (Rounded)")
        try await assertTheNewPageFocuses("App Font")
    }

    func testASecondChangeKeepsItsOwnReturn() {
        let navigator = SettingsSearchNavigator.shared
        navigator.returnAfterRebuild(to: "settings_nuvio_rail")
        let first = navigator.returnCount
        XCTAssertTrue(navigator.isReturning(first))
        navigator.returnAfterRebuild(to: "settings_nuvio_rail")
        XCTAssertFalse(navigator.isReturning(first), "a row still asking for the focus would end the new return")
        XCTAssertTrue(navigator.isReturning(navigator.returnCount))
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
        try await press("App Font")
        try await choose("System (Rounded)")
        try await assertTheNewPageFocuses("App Font")
    }

    /// Goes to the row as Settings' search does, under the top bar or the Nuvio Icon Sidebar.
    private func open(_ title: String, under navigation: String = SettingsKey.useTopNavigation) async throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        store.set(true, forKey: navigation)
        page.opening = SettingsSearchIndex.shared.entries.first { $0.titleText == title }
        window.rootViewController = UIHostingController(
            rootView: TabsStandIn(store: store, page: page).defaultAppStorage(store).appliesAppLocale()
        )
        // Without a tab view the category list can keep the focus as the page opens: enough to press the row.
        guard navigation == SettingsKey.useTopNavigation else { return try await waitForANewPage() }
        try await assertTheNewPageFocuses(title)
    }

    private func press(_ label: String, line: UInt = #line) async throws {
        try await wait(for: "\(label) to press", line: line) { element(label, in: window)?.accessibilityActivate() == true }
    }

    /// An option of the row's dialog. UIKit's alerts have no way to be pressed from a test: closes it, then
    /// runs the option, as Select does.
    private func choose(_ option: String, line: UInt = #line) async throws {
        var alert: UIAlertController?
        try await wait(for: "\(option) to choose", line: line) {
            alert = window.rootViewController?.presentedViewController as? UIAlertController
            return alert?.isBeingPresented == false
        }
        let action = try XCTUnwrap(alert?.actions.first { $0.title == option }, line: line)
        let isReadable = action.responds(to: NSSelectorFromString("handler"))
        let handler = try XCTUnwrap(isReadable ? action.value(forKey: "handler") : nil, line: line) as AnyObject
        alert?.dismiss(animated: true) {
            unsafeBitCast(handler, to: (@convention(block) (UIAlertAction) -> Void).self)(action)
        }
    }

    private func assertTheNewPageFocuses(_ label: String, line: UInt = #line) async throws {
        try await waitForANewPage(line: line)
        try await wait(for: "the focus on \(label)", line: line) {
            guard let item = UIFocusSystem.focusSystem(for: window)?.focusedItem,
                  let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return false }
            let frame = space.convert(item.frame, to: window.screen.coordinateSpace)
            return element(label, in: window)?.accessibilityFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) == true
        }
    }

    private func waitForANewPage(line: UInt = #line) async throws {
        try await wait(for: "a new page", line: line) { page.appearances == 1 }
        page.appearances = 0
    }

    private func wait(for what: String, line: UInt, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for \(what)", line: line)
    }

    private func element(_ label: String, in parent: NSObject) -> NSObject? {
        if parent.isAccessibilityElement, parent.accessibilityLabel?.hasPrefix(label) == true,
           parent.accessibilityTraits.contains(.button) { return parent }
        let children = (parent.accessibilityElements ?? []) + ((parent as? UIView)?.subviews ?? [])
        return children.lazy.compactMap { $0 as? NSObject }.compactMap { self.element(label, in: $0) }.first
    }
}

extension XCTestCase {
    /// SwiftUI describes its buttons, and lets them be pressed, only while automation is on.
    func setAutomation(_ isOn: Bool) throws {
        let symbol = try XCTUnwrap(dlsym(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW), "_AXSSetAutomationEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
    }
}

private final class PageStandIn {
    var opening: SettingsSearchEntry?
    var appearances = 0
    var waitedForTheList = false
}

/// Holds Settings as the app's tabs do, under the redraw of a new language.
private struct TabsStandIn: View {
    let page: PageStandIn
    @AppStorage(SettingsKey.useTopNavigation) private var storedTopNavigation = false
    @AppStorage(SettingsKey.useNuvioRail) private var storedNuvioRail = false
    @State private var useTopNavigation: Bool
    @State private var useNuvioRail: Bool
    @State private var category = SettingsCategory.whatsNew
    @State private var search = SettingsSearchState()

    init(store: UserDefaults, page: PageStandIn) {
        self.page = page
        _useTopNavigation = State(initialValue: store.bool(forKey: SettingsKey.useTopNavigation))
        _useNuvioRail = State(initialValue: store.bool(forKey: SettingsKey.useNuvioRail))
    }

    var body: some View {
        Group {
            if useTopNavigation {
                TabView { settings }
            } else if useNuvioRail {
                settings
            } else {
                TabView { settings }.tabViewStyle(.sidebarAdaptable)
            }
        }
        // As `TVMainTabSettingsObserver` hands the setting to the tabs.
        .onChange(of: storedTopNavigation) { _, isOn in useTopNavigation = isOn }
        .onChange(of: storedNuvioRail) { _, isOn in useNuvioRail = isOn }
    }

    private var settings: some View {
        SettingsView(selectedCategory: $category, search: $search)
            .tabItem { Text("Settings") }
            .onAppear {
                page.appearances += 1
                // Settings appears just after. Once seen, it stays: a page can appear twice.
                DispatchQueue.main.async { if SettingsSearchNavigator.shared.listWillTakeFocus { page.waitedForTheList = true } }
                search.opening = page.opening
                page.opening = nil
            }
    }
}
