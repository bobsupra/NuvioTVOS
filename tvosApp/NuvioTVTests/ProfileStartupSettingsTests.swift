import XCTest
@testable import NuvioTV

/// Settings > Advanced > Startup: Remember Last Profile and Choose Profile on Return.
final class ProfileStartupSettingsTests: XCTestCase {
    func testRememberLastProfileAppliesByDefault() {
        XCTAssertTrue(ProfileStartupSettings.remembersLastProfileByDefault)
        XCTAssertFalse(ProfileStartupSettings.choosesOnReturnByDefault)
        XCTAssertTrue(ProfileStartupSettings.showsRemembersLastProfile(
            remembers: ProfileStartupSettings.remembersLastProfileByDefault,
            choosesOnReturn: ProfileStartupSettings.choosesOnReturnByDefault
        ))
    }

    func testAnOlderBuildsValueInTheProfilesSettingsIsTheFallback() throws {
        // One fixed suite, so runs on the shared simulator leave at most one test plist.
        let suite = "ProfileStartupSettingsTests"
        let profileSettings = try XCTUnwrap(UserDefaults(suiteName: suite))
        profileSettings.removePersistentDomain(forName: suite)
        defer { profileSettings.removePersistentDomain(forName: suite) }

        XCTAssertTrue(ProfileStartupSettings.remembersLastProfileFallback(in: profileSettings))
        XCTAssertFalse(ProfileStartupSettings.choosesOnReturnFallback(in: profileSettings))
        profileSettings.set(false, forKey: SettingsKey.profileAutoSelectLast)
        profileSettings.set(true, forKey: SettingsKey.profileRequireSelectionAfterBackground)
        XCTAssertFalse(ProfileStartupSettings.remembersLastProfileFallback(in: profileSettings))
        XCTAssertTrue(ProfileStartupSettings.choosesOnReturnFallback(in: profileSettings))
    }

    func testRememberLastProfileShowsOffWhileChooseProfileOnReturnOverridesIt() {
        XCTAssertTrue(ProfileStartupSettings.showsRemembersLastProfile(remembers: true, choosesOnReturn: false))
        XCTAssertFalse(ProfileStartupSettings.showsRemembersLastProfile(remembers: true, choosesOnReturn: true))
        XCTAssertFalse(ProfileStartupSettings.showsRemembersLastProfile(remembers: false, choosesOnReturn: false))
        XCTAssertFalse(ProfileStartupSettings.showsRemembersLastProfile(remembers: false, choosesOnReturn: true))
    }

    func testTurningRememberLastProfileOnTurnsChooseProfileOnReturnOff() {
        let on = ProfileStartupSettings.settingRemembersLastProfile(true, choosesOnReturn: true)
        XCTAssertEqual(on.remembers, true)
        XCTAssertEqual(on.choosesOnReturn, false)
        // Turning it off leaves Choose Profile on Return as it was.
        let offWithChoose = ProfileStartupSettings.settingRemembersLastProfile(false, choosesOnReturn: true)
        XCTAssertEqual(offWithChoose.remembers, false)
        XCTAssertEqual(offWithChoose.choosesOnReturn, true)
        let offAlone = ProfileStartupSettings.settingRemembersLastProfile(false, choosesOnReturn: false)
        XCTAssertEqual(offAlone.remembers, false)
        XCTAssertEqual(offAlone.choosesOnReturn, false)
    }

    func testALaunchOpensTheLastProfileOnlyWhenTheSettingsSaySo() {
        func opens(remembers: Bool, chooses: Bool, external: Bool = false) -> Bool {
            ProfileStartupSettings.opensLastProfileAtLaunch(
                remembers: remembers, choosesOnReturn: chooses, returnsFromExternalPlayer: external
            )
        }
        XCTAssertTrue(opens(remembers: true, chooses: false))
        XCTAssertFalse(opens(remembers: false, chooses: false))
        XCTAssertFalse(opens(remembers: false, chooses: false, external: true))
        // Choose Profile on Return asks, except on the first launch after an external player,
        // whatever Remember Last Profile holds behind it.
        XCTAssertFalse(opens(remembers: true, chooses: true))
        XCTAssertTrue(opens(remembers: true, chooses: true, external: true))
        XCTAssertTrue(opens(remembers: false, chooses: true, external: true))
    }

    func testComingBackAsksOnlyWhenTheSettingsSaySo() {
        let grace: TimeInterval = 10 * 60
        func asks(
            remembers: Bool, chooses: Bool = false, external: Bool = false,
            pin: Bool? = false, away: TimeInterval = 5
        ) -> Bool {
            ProfileStartupSettings.asksAfterBackground(
                remembers: remembers, choosesOnReturn: chooses, returnsFromExternalPlayer: external,
                pinProtected: pin, awayFor: away, pinGracePeriod: grace
            )
        }
        // Remember Last Profile: a profile without a PIN opens straight away, however long away.
        XCTAssertFalse(asks(remembers: true))
        XCTAssertFalse(asks(remembers: true, away: 86_400))
        // A profile with a PIN, or no active profile, opens within the grace period and asks after it.
        XCTAssertFalse(asks(remembers: true, pin: true, away: grace - 1))
        XCTAssertTrue(asks(remembers: true, pin: true, away: grace))
        XCTAssertFalse(asks(remembers: true, pin: nil, away: grace - 1))
        XCTAssertTrue(asks(remembers: true, pin: nil, away: grace))
        // Choose Profile on Return asks every time, and so does Remember Last Profile off.
        XCTAssertTrue(asks(remembers: true, chooses: true))
        XCTAssertTrue(asks(remembers: false, chooses: true))
        XCTAssertTrue(asks(remembers: false))
        XCTAssertTrue(asks(remembers: false, external: true))
        // After an external player, Choose Profile on Return opens the profile whatever Remember
        // Last Profile holds behind it; a PIN still asks after the grace period.
        XCTAssertFalse(asks(remembers: false, chooses: true, external: true))
        XCTAssertFalse(asks(remembers: true, chooses: true, external: true))
        XCTAssertTrue(asks(remembers: false, chooses: true, external: true, pin: true, away: grace))
    }
}
