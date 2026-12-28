import AVFoundation
import AetherEngine
import XCTest
@testable import NuvioTV

final class QuickPolishesTests: XCTestCase {

    // MARK: - AudioDelayRouteStore

    func testAudioOutputRouteIdentityNormalizesAndFlagsBluetooth() {
        let hdmi = AudioOutputRouteIdentity.make(portType: .HDMI, portName: "LG OLED TV ")
        XCTAssertEqual(hdmi.key, "port:hdmioutput|name:lg_oled_tv")
        XCTAssertEqual(hdmi.label, "LG OLED TV")
        XCTAssertFalse(hdmi.isBluetooth)

        let airPods = AudioOutputRouteIdentity.make(portType: .bluetoothA2DP, portName: "AirPods Pro (2)")
        XCTAssertEqual(airPods.key, "port:bluetootha2dpoutput|name:airpods_pro_2")
        XCTAssertTrue(airPods.isBluetooth)
    }

    func testAudioDelayRouteStorePersistsPerRouteClampsAndClearsZero() {
        let suite = "QuickPolishesTests.audioDelay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let tvKey = "port:hdmi|name:living_room_tv"
        let btKey = "port:bluetootha2dpoutput|name:airpods"

        XCTAssertNil(AudioDelayRouteStore.delayMs(forRouteKey: tvKey, in: defaults))

        AudioDelayRouteStore.setDelayMs(150, forRouteKey: tvKey, in: defaults)
        AudioDelayRouteStore.setDelayMs(-5000, forRouteKey: btKey, in: defaults)

        XCTAssertEqual(AudioDelayRouteStore.delayMs(forRouteKey: tvKey, in: defaults), 150)
        XCTAssertEqual(AudioDelayRouteStore.delayMs(forRouteKey: btKey, in: defaults), -3000)

        AudioDelayRouteStore.setDelayMs(0, forRouteKey: tvKey, in: defaults)
        XCTAssertNil(AudioDelayRouteStore.delayMs(forRouteKey: tvKey, in: defaults))
        XCTAssertEqual(AudioDelayRouteStore.delayMs(forRouteKey: btKey, in: defaults), -3000)
    }

    // MARK: - PreFlippedSubtitles Arabic/RTL Repair

    func testPreFlippedDetectsArabicPunctuationAndSkipsOverrideTags() {
        let cues: [SubtitleCue] = [
            SubtitleCue(id: 0, startTime: 0, endTime: 1, body: .text("{\\an8}؟كيف حالك")),
            SubtitleCue(id: 1, startTime: 1, endTime: 2, body: .text("،نعم بالتأكيد")),
            SubtitleCue(id: 2, startTime: 2, endTime: 3, body: .text("؟أين أنت")),
        ]
        XCTAssertTrue(PreFlippedSubtitles.detect(in: cues))
    }

    func testPreFlippedUnflipPreservesOverrideTagAndMirrorsGuillemets() {
        let punctuated = NSMutableAttributedString(string: "{\\an8}؟مرحبا")
        PreFlippedSubtitles.unflip(punctuated)
        XCTAssertEqual(punctuated.string, "{\\an8}مرحبا؟")

        let paired = NSMutableAttributedString(string: "{\\an8}»مرحبا«")
        PreFlippedSubtitles.unflip(paired)
        PreFlippedSubtitles.repairRtlArtifacts(paired)
        XCTAssertEqual(paired.string, "{\\an8}«مرحبا»")
    }

    func testRepairRtlArtifactsFixesReversedGuillemetsAndBrackets() {
        let guillemet = NSMutableAttributedString(string: "»مرحبا بالعالم«")
        PreFlippedSubtitles.repairRtlArtifacts(guillemet)
        XCTAssertEqual(guillemet.string, "«مرحبا بالعالم»")

        let brackets = NSMutableAttributedString(string: "{\\a6})مرحبا(")
        PreFlippedSubtitles.repairRtlArtifacts(brackets)
        XCTAssertEqual(brackets.string, "{\\a6}(مرحبا)")

        let latin = NSMutableAttributedString(string: ")unchanged(")
        PreFlippedSubtitles.repairRtlArtifacts(latin)
        XCTAssertEqual(latin.string, ")unchanged(")
    }

    func testRepairRtlArtifactsNormalizesArabicPresentationForms() {
        // U+FE8D is Arabic letter ALEF isolated presentation form -> U+0627
        let attr = NSMutableAttributedString(string: "\u{FE8D}هلا")
        PreFlippedSubtitles.repairRtlArtifacts(attr)
        XCTAssertEqual(attr.string, "\u{0627}هلا")
    }

    // MARK: - MdbListProgressService Server Action

    @MainActor
    func testDecodeScrobbleServerActionHandlesAllExpectedValues() {
        XCTAssertEqual(
            MdbListProgressService.decodeScrobbleServerAction(from: Data(#"{"action":"skip","progress":85}"#.utf8)),
            .skip
        )
        XCTAssertEqual(
            MdbListProgressService.decodeScrobbleServerAction(from: Data(#"{"action":"scrobble","progress":90}"#.utf8)),
            .scrobble
        )
        XCTAssertEqual(
            MdbListProgressService.decodeScrobbleServerAction(from: Data(#"{"action":"pause","progress":40}"#.utf8)),
            .pause
        )
        XCTAssertNil(
            MdbListProgressService.decodeScrobbleServerAction(from: Data(#"{"action":"unknown"}"#.utf8))
        )
        XCTAssertNil(
            MdbListProgressService.decodeScrobbleServerAction(from: Data())
        )
    }

    // MARK: - StillWatchingPolicy

    func testStillWatchingPolicyRequiresAllConditionsAndThreshold() {
        XCTAssertFalse(StillWatchingPolicy.shouldPrompt(
            enabled: false,
            autoPlayNextEnabled: true,
            nextEpisodeHasAired: true,
            consecutiveAutoPlayCount: 3
        ))
        XCTAssertFalse(StillWatchingPolicy.shouldPrompt(
            enabled: true,
            autoPlayNextEnabled: false,
            nextEpisodeHasAired: true,
            consecutiveAutoPlayCount: 3
        ))
        XCTAssertFalse(StillWatchingPolicy.shouldPrompt(
            enabled: true,
            autoPlayNextEnabled: true,
            nextEpisodeHasAired: false,
            consecutiveAutoPlayCount: 3
        ))
        XCTAssertFalse(StillWatchingPolicy.shouldPrompt(
            enabled: true,
            autoPlayNextEnabled: true,
            nextEpisodeHasAired: true,
            consecutiveAutoPlayCount: 2
        ))
        XCTAssertTrue(StillWatchingPolicy.shouldPrompt(
            enabled: true,
            autoPlayNextEnabled: true,
            nextEpisodeHasAired: true,
            consecutiveAutoPlayCount: 3
        ))
    }
}
