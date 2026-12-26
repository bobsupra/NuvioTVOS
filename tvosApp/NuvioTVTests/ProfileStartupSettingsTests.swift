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
        func allows(remembers: Bool, chooses: Bool = false, external: Bool = false, pin: Bool = false) -> Bool {
            ProfileStartupSettings.allowsLastProfileAtLaunch(
                remembers: remembers,
                choosesOnReturn: chooses,
                returnsFromExternalPlayer: external,
                pinProtected: pin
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

        // A PIN-protected profile still asks at launch, except on the first return from an
        // external player while Remember Last Profile or Choose Profile on Return allows it.
        XCTAssertTrue(allows(remembers: true, pin: false))
        XCTAssertFalse(allows(remembers: true, pin: true))
        XCTAssertTrue(allows(remembers: true, external: true, pin: true))
        XCTAssertFalse(allows(remembers: false, external: true, pin: true))
        XCTAssertFalse(allows(remembers: true, chooses: true, pin: true))
        XCTAssertTrue(allows(remembers: true, chooses: true, external: true, pin: true))
        XCTAssertTrue(allows(remembers: false, chooses: true, external: true, pin: true))
    }

    func testComingBackAsksOnlyWhenTheSettingsSaySo() {
        let grace: TimeInterval = 10 * 60
        func asks(
            remembers: Bool, chooses: Bool = false, external: Bool = false, builtIn: Bool = false,
            pin: Bool? = false, away: TimeInterval = 5
        ) -> Bool {
            ProfileStartupSettings.asksAfterBackground(
                remembers: remembers, choosesOnReturn: chooses,
                returnsFromExternalPlayer: external, returnsToBuiltInPlayer: builtIn,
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
        // First return after an external player skips the PIN as well for an active profile.
        XCTAssertFalse(asks(remembers: true, external: true, pin: true, away: grace))
        XCTAssertTrue(asks(remembers: true, external: true, pin: nil, away: grace))
        // Returning while built-in playback was open skips the PIN for an active profile.
        XCTAssertFalse(asks(remembers: true, builtIn: true, pin: true, away: grace))
        XCTAssertTrue(asks(remembers: true, builtIn: true, pin: nil, away: grace))
        // Choose Profile on Return asks every time (including built-in playback), and so does Remember Last Profile off.
        XCTAssertTrue(asks(remembers: true, chooses: true))
        XCTAssertTrue(asks(remembers: true, chooses: true, builtIn: true, pin: true, away: grace))
        XCTAssertTrue(asks(remembers: false, chooses: true))
        XCTAssertTrue(asks(remembers: false))
        XCTAssertTrue(asks(remembers: false, external: true))
        XCTAssertTrue(asks(remembers: false, builtIn: true, pin: true, away: 5))
        // After an external player, Choose Profile on Return opens the profile and skips its PIN
        // whatever Remember Last Profile holds behind it; no active profile still respects the grace period.
        XCTAssertFalse(asks(remembers: false, chooses: true, external: true))
        XCTAssertFalse(asks(remembers: true, chooses: true, external: true))
        XCTAssertFalse(asks(remembers: false, chooses: true, external: true, pin: true, away: grace))
        XCTAssertFalse(asks(remembers: true, chooses: true, external: true, pin: true, away: grace))
        XCTAssertTrue(asks(remembers: false, chooses: true, external: true, pin: nil, away: grace))
    }

    func testExternalPlayerReturnMatchesOpeningProfileWhenRecorded() throws {
        let suite = "ProfileStartupSettingsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let opened = Date(timeIntervalSince1970: 1_700_000_000)

        ExternalPlayerReturn.markOpened(at: opened, profileID: "alice", defaults: defaults)
        XCTAssertTrue(ExternalPlayerReturn.consumeRecentReturn(
            now: opened.addingTimeInterval(2 * 60 * 60),
            profileID: "alice",
            defaults: defaults
        ))
        XCTAssertNil(defaults.object(forKey: ExternalPlayerReturn.profileIDKey))

        ExternalPlayerReturn.markOpened(at: opened, profileID: "alice", defaults: defaults)
        XCTAssertFalse(ExternalPlayerReturn.consumeRecentReturn(
            now: opened.addingTimeInterval(60),
            profileID: "bob",
            defaults: defaults
        ))
        XCTAssertNil(defaults.object(forKey: ExternalPlayerReturn.key))
        XCTAssertNil(defaults.object(forKey: ExternalPlayerReturn.profileIDKey))

        ExternalPlayerReturn.markOpened(at: opened, profileID: "alice", defaults: defaults)
        XCTAssertFalse(ExternalPlayerReturn.consumeRecentReturn(
            now: opened.addingTimeInterval(60),
            profileID: nil,
            defaults: defaults
        ))

        // Markers saved without a profile ID (e.g. older builds) still match the first return.
        ExternalPlayerReturn.markOpened(at: opened, defaults: defaults)
        XCTAssertTrue(ExternalPlayerReturn.consumeRecentReturn(
            now: opened.addingTimeInterval(60),
            profileID: "alice",
            defaults: defaults
        ))

        ExternalPlayerReturn.markOpened(at: opened, profileID: "alice", defaults: defaults)
        ExternalPlayerReturn.clear(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: ExternalPlayerReturn.profileIDKey))
    }

    @MainActor
    func testLaunchPreparesDolbyVisionForAProfileThatPrefersIt() {
        XCTAssertEqual(dolbyVisionPreparationsAtLaunch(profilePrefers: true, sharedPrefers: false), 1)
    }

    @MainActor
    func testLaunchSkipsDolbyVisionPreparationWhenOnlyTheSharedSettingsPreferIt() {
        XCTAssertEqual(dolbyVisionPreparationsAtLaunch(profilePrefers: false, sharedPrefers: true), 0)
    }

    /// How often entering a profile asks for the preparation while the shared store is still
    /// the current one, as when the app starts.
    @MainActor
    private func dolbyVisionPreparationsAtLaunch(profilePrefers: Bool, sharedPrefers: Bool) -> Int {
        let key = SettingsKey.preferDualLayerDolbyVision
        let id = "dolby-vision-launch-\(UUID().uuidString)"
        let previousID = ProfileSettings.activeProfileID
        let previousWasPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let previousShared = UserDefaults.standard.object(forKey: key)
        defer {
            UserDefaults.standard.set(previousShared, forKey: key)
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)")
            if let previousID { ProfileSettings.setActiveProfile(previousID, isPrimary: previousWasPrimary) }
        }
        ProfileSettings.clearActiveProfile()
        UserDefaults.standard.set(sharedPrefers, forKey: key)
        ProfileSettings.store(for: id).set(profilePrefers, forKey: key)

        var preparations = 0
        NuvioTVApp.prewarmDualLayerDolbyVision(for: id) { preparations += 1 }
        return preparations
    }
}
