import XCTest
@testable import NuvioTV

/// Anime Skip and the Skip Intro switch beside the openings recognized by their sound.
final class AnimeSkipSourceTests: XCTestCase {
    private func intro(_ start: Double, _ end: Double, _ provider: String) -> SkipInterval {
        SkipInterval(startTime: start, endTime: end, type: "intro", provider: provider)
    }

    /// Viewers enter its times, as they do IntroDB's, and they may come from another release.
    func testTheSoundIsStillListenedForAndGoesBeforeAnimeSkip() {
        let animeSkip = intro(90, 180, "animeskip"), sound = intro(200, 290, OpeningSound.provider)
        XCTAssertFalse(OpeningSound.isSure(animeSkip))
        XCTAssertTrue(OpeningSound.isDoubtful(animeSkip))
        XCTAssertTrue(OpeningSound.listensForOpening(at: 200, segments: [animeSkip]))
        XCTAssertEqual(OpeningSound.merged(sound: [sound], others: [animeSkip]), [sound])
        // Only what was measured on the file itself is shared.
        XCTAssertNil(OpeningContribution.times(animeSkip, duration: 1440))
    }

    /// Off, Skip Intro looks nothing up. That goes for the sound too, and nothing is shared then.
    func testSkipIntroTurnsTheRecognizingOff() throws {
        let name = "AnimeSkipSourceTests"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        settings.set(true, forKey: SettingsKey.openingAhead)
        settings.set(true, forKey: SettingsKey.shareOpenings)
        XCTAssertTrue(OpeningSound.readsAhead(in: settings))
        XCTAssertTrue(OpeningShare.isEnabled(in: settings))
        settings.set(false, forKey: SettingsKey.skipIntroEnabled)
        XCTAssertFalse(OpeningSound.isEnabled(in: settings))
        XCTAssertFalse(OpeningSound.readsAhead(in: settings))
        XCTAssertFalse(OpeningShare.isEnabled(in: settings))
    }
}
