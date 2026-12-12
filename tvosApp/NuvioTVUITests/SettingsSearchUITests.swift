import XCTest

/// Settings search, opened by the first Select after a launch.
///
/// On tvOS 27.2 the sidebar tab view builds the Settings page again while the
/// system keyboard loads for the first time in the process, right after the
/// search opens. The search kept whether it was open in that page's own state,
/// so it closed again and the focus went to the first category. Every launch
/// is a new process, so this test always opens the search on a first keyboard
/// load.
///
/// Run it on a new install, which opens the guest profile with tvOS's own
/// sidebar. It skips rather than choose a profile or change a setting.
@MainActor
final class SettingsSearchUITests: XCTestCase {
    func testSearchOpenedByFirstSelectStaysOpen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-nuvio.auth.skippedLogin", "YES"]
        app.launch()

        try openSettings(in: app)

        let field = app.buttons["settings-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Settings should show its search field.")
        selectTVElement(field, in: app)

        // The open search covers the categories column, the field included, and
        // its keyboard takes the focus once it has loaded.
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(waitForFocus(within: keyboard, timeout: 10), "The search should open with focus on its keyboard.")
        XCTAssertFalse(field.exists, "The search should cover the categories column.")
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "hold")], timeout: 2)
        XCTAssertTrue(hasFocus(within: keyboard), "The keyboard should keep the focus.")
        XCTAssertFalse(field.exists, "The search should stay open.")
        attachScreenshot(named: "settings-search-open")
    }

    /// Left from Home's content moves the focus to tvOS's sidebar, whose tabs
    /// are cells; Down moves it to Settings.
    private func openSettings(in app: XCUIApplication) throws {
        let sidebar = app.collectionViews["Sidebar"]
        let profilePicker = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH[c] %@ AND label CONTAINS[c] %@", "Who", "watching")
        ).firstMatch
        let shown = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in sidebar.exists || profilePicker.exists },
            object: nil
        )
        _ = XCTWaiter.wait(for: [shown], timeout: 20)
        if profilePicker.exists {
            throw XCTSkip("The app asks who's watching; run on a new install, which opens the guest profile.")
        }
        guard sidebar.exists else {
            throw XCTSkip("tvOS's sidebar isn't shown; turn off the Nuvio Icon Sidebar and the top navigation.")
        }
        let settings = sidebar.cells.containing(NSPredicate(format: "label == %@", "Settings")).firstMatch
        let focusedTab = sidebar.cells.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<12 {
            if settings.hasFocus {
                XCUIRemote.shared.press(.select)
                return
            }
            XCUIRemote.shared.press(focusedTab.exists ? .down : .left)
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "focus moves")], timeout: 0.6)
        }
        XCTFail("The focus did not reach Settings in the sidebar.")
    }

    /// The element or one of its descendants, such as a key, has the focus.
    private func hasFocus(within element: XCUIElement) -> Bool {
        element.exists && (element.hasFocus
            || element.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists)
    }

    private func waitForFocus(within element: XCUIElement, timeout: TimeInterval) -> Bool {
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(within: element) },
            object: nil
        )
        return XCTWaiter.wait(for: [focused], timeout: timeout) == .completed
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
