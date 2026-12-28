import XCTest
@testable import NuvioTV

/// What a Settings switch shows. A cover over the page (tvOS's own sidebar, a notice over the
/// app, a window over Settings) disables it as well, and must not draw its switches off. Each
/// test replays the updates the row makes: one on every change of its `isEnabled` or of the
/// cover.
final class SettingsSwitchDisplayTests: XCTestCase {
    /// A row whose own parameters leave it usable.
    private func showsOn(
        _ display: SettingsSwitchDisplay,
        environmentEnabled: Bool,
        isCovered: Bool,
        isOn: Bool = true
    ) -> Bool {
        display.showsOn(
            isOn: isOn, isAvailable: true, enabled: true,
            environmentEnabled: environmentEnabled, isCovered: isCovered
        )
    }

    func testUncoveredSwitchShowsItsSetting() {
        var display = SettingsSwitchDisplay()
        display.update(environmentEnabled: true, isCovered: false)
        XCTAssertTrue(showsOn(display, environmentEnabled: true, isCovered: false))
        XCTAssertFalse(showsOn(display, environmentEnabled: true, isCovered: false, isOn: false))
    }

    func testSwitchDisabledByItsParentSettingShowsOff() {
        var display = SettingsSwitchDisplay()
        display.update(environmentEnabled: false, isCovered: false)
        XCTAssertFalse(showsOn(display, environmentEnabled: false, isCovered: false))
    }

    func testCoverKeepsTheStateFromBeforeIt() {
        var display = SettingsSwitchDisplay()
        display.update(environmentEnabled: true, isCovered: false)
        // The sidebar opens: the page is disabled and covered in the same update.
        display.update(environmentEnabled: false, isCovered: true)
        XCTAssertTrue(showsOn(display, environmentEnabled: false, isCovered: true))
        XCTAssertFalse(showsOn(display, environmentEnabled: false, isCovered: true, isOn: false))
    }

    func testCoverKeepsADependentSwitchOff() {
        var display = SettingsSwitchDisplay()
        display.update(environmentEnabled: false, isCovered: false)
        display.update(environmentEnabled: false, isCovered: true)
        XCTAssertFalse(showsOn(display, environmentEnabled: false, isCovered: true))
    }

    func testCoverWinsOverTheEnvironmentWhileItLasts() {
        var display = SettingsSwitchDisplay()
        display.update(environmentEnabled: false, isCovered: false)
        display.update(environmentEnabled: true, isCovered: true)
        XCTAssertFalse(showsOn(display, environmentEnabled: true, isCovered: true))
    }

    func testUnavailableOrDisabledRowShowsOffEvenWhenCovered() {
        var display = SettingsSwitchDisplay()
        display.update(environmentEnabled: true, isCovered: false)
        display.update(environmentEnabled: false, isCovered: true)
        XCTAssertFalse(display.showsOn(
            isOn: true, isAvailable: false, enabled: true,
            environmentEnabled: false, isCovered: true
        ))
        XCTAssertFalse(display.showsOn(
            isOn: true, isAvailable: true, enabled: false,
            environmentEnabled: false, isCovered: true
        ))
    }

    func testParentTurnedOffUnderACoverStaysOffUnderTheNextCover() {
        var display = SettingsSwitchDisplay()
        display.update(environmentEnabled: true, isCovered: false)
        display.update(environmentEnabled: false, isCovered: true)
        // The parent setting turns off under the cover (a sync can do that), so the row's
        // isEnabled stays false when the cover lifts: only the cover changes.
        display.update(environmentEnabled: false, isCovered: false)
        XCTAssertFalse(showsOn(display, environmentEnabled: false, isCovered: false))
        display.update(environmentEnabled: false, isCovered: true)
        XCTAssertFalse(showsOn(display, environmentEnabled: false, isCovered: true))
    }

    func testRowCreatedUnderACoverTakesItsStateWhenTheCoverLifts() {
        var display = SettingsSwitchDisplay()
        // Created under a cover, with its parent setting off: nothing from before the cover.
        display.update(environmentEnabled: false, isCovered: true)
        XCTAssertTrue(showsOn(display, environmentEnabled: false, isCovered: true))
        display.update(environmentEnabled: false, isCovered: false)
        display.update(environmentEnabled: false, isCovered: true)
        XCTAssertFalse(showsOn(display, environmentEnabled: false, isCovered: true))
    }
}
