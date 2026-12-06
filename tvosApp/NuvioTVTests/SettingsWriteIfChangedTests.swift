import XCTest
@testable import NuvioTV

/// An account pull writes only the settings whose value differs: writing the same value
/// still told every observer (`UserDefaults.didChangeNotification`, `@AppStorage`) that
/// settings changed.
final class SettingsWriteIfChangedTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var notices = 0
    private var observer: NSObjectProtocol?

    override func setUp() {
        super.setUp()
        suiteName = "SettingsWriteIfChangedTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        notices = 0
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: nil
        ) { [weak self] _ in
            self?.notices += 1
        }
    }

    override func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testTheSameValueIsNotWrittenAgain() {
        defaults.setIfChanged(true, forKey: "flag")
        defaults.setIfChanged("1080p", forKey: "text")
        defaults.setIfChanged(42, forKey: "number")
        defaults.setIfChanged(1.5, forKey: "fraction")
        defaults.setIfChanged(["a", "b"], forKey: "list")
        let afterFirst = notices
        XCTAssertGreaterThan(afterFirst, 0)

        defaults.setIfChanged(true, forKey: "flag")
        defaults.setIfChanged("1080p", forKey: "text")
        defaults.setIfChanged(42, forKey: "number")
        defaults.setIfChanged(1.5, forKey: "fraction")
        defaults.setIfChanged(["a", "b"], forKey: "list")
        XCTAssertEqual(notices, afterFirst, "unchanged values tell nobody")

        XCTAssertTrue(defaults.bool(forKey: "flag"))
        XCTAssertEqual(defaults.string(forKey: "text"), "1080p")
        XCTAssertEqual(defaults.integer(forKey: "number"), 42)
        XCTAssertEqual(defaults.double(forKey: "fraction"), 1.5)
        XCTAssertEqual(defaults.stringArray(forKey: "list"), ["a", "b"])
    }

    func testADifferentValueAndARemovalAreWritten() {
        defaults.setIfChanged(true, forKey: "flag")
        let beforeChange = notices
        defaults.setIfChanged(false, forKey: "flag")
        XCTAssertGreaterThan(notices, beforeChange)
        XCTAssertNotNil(defaults.object(forKey: "flag"))
        XCTAssertFalse(defaults.bool(forKey: "flag"))

        let beforeRemoval = notices
        defaults.setIfChanged(nil, forKey: "flag")
        XCTAssertNil(defaults.object(forKey: "flag"))
        XCTAssertGreaterThan(notices, beforeRemoval)

        let afterRemoval = notices
        defaults.setIfChanged(nil, forKey: "flag")
        XCTAssertEqual(notices, afterRemoval, "removing a missing setting tells nobody")
    }
}
