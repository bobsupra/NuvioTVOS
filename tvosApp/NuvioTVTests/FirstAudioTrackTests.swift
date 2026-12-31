import XCTest
@testable import NuvioTV

/// Which audio track a new stream starts with, once the engine has published its tracks and its own pick.
@MainActor
final class FirstAudioTrackTests: XCTestCase {
    private let keys = [
        SettingsKey.audioLanguage, SettingsKey.audioLanguageSecondary,
        SettingsKey.showAudioLanguages, SettingsKey.playbackTrackSelections
    ]

    override func setUp() async throws {
        let store = ProfileSettings.current
        let saved = keys.map { ($0, store.object(forKey: $0)) }
        addTeardownBlock { saved.forEach { store.set($0.1, forKey: $0.0) } }
        keys.forEach { store.removeObject(forKey: $0) }
        store.set("English", forKey: SettingsKey.audioLanguage)
    }

    func testTrackNamedInThePreferredLanguageStartsWithoutALanguageTag() {
        XCTAssertEqual(startedTrack(of: [track(1, "Russian", "", playing: true), track(2, "English", "")]), "2")
        XCTAssertEqual(startedTrack(of: [track(1, "English 5.1", "und"), track(2, "Hindi 5.1", "und", playing: true)]), "1")
    }

    func testTaggedTrackStartsWhenTheEngineDidNotFollowThePreference() {
        XCTAssertEqual(startedTrack(of: [track(1, "Hindi", "hi", playing: true), track(2, "English", "en")]), "2")
    }

    func testEnginePickInThePreferredLanguageIsKept() {
        XCTAssertEqual(startedTrack(of: [track(1, "Commentary", "eng"), track(2, "Main", "eng", playing: true)]), "2")
    }

    func testTrackTaggedInAnotherLanguageIsNotTakenForItsTitle() {
        XCTAssertEqual(
            startedTrack(of: [track(1, "Japanese", "jpn", playing: true), track(2, "Audio en Español", "spa")]), "1"
        )
    }

    func testFileDefaultStaysWithoutATrackInThePreferredLanguage() {
        XCTAssertEqual(startedTrack(of: [track(1, "Japanese", "jpn"), track(2, "Korean", "kor", playing: true)]), "2")
        XCTAssertEqual(startedTrack(of: [track(1, "", ""), track(2, "", "", playing: true)]), "2")
    }

    func testACommentaryOrADescriptionDoesNotReplaceTheFilmsSound() {
        let names = [
            "English Commentary", "Commentary (English)", "Director's Commentary [English]", "English Audio Description",
            "English (AD)", "Kommentar (English)", "Commentaire anglais (English)", "Audiodescription English"
        ]
        for name in names {
            for film in [track(1, "Surround 5.1", "und", playing: true), track(1, "Japanese", "", playing: true),
                         track(1, "Japanese", "jpn", playing: true)] {
                XCTAssertEqual(startedTrack(of: [film, track(2, name, "und")]), "1", "\(film.title), \(name)")
            }
        }
    }

    func testTheFilmsTrackStartsAfterACommentaryInThePreferredLanguage() {
        XCTAssertEqual(startedTrack(of: [
            track(1, "Japanese", "", playing: true), track(2, "English Commentary", ""), track(3, "English", "")
        ]), "3")
    }

    /// Nothing says that the engine's pick is in another language: it can be the film in the preferred one.
    func testATrackOfUnknownLanguageIsNotReplaced() {
        for name in ["Surround 5.1", "DTS-HD MA 5.1", "TrueHD Atmos 7.1", "AC-3 | 6 ch", "Stereo", "Track 1", "Main", ""] {
            XCTAssertEqual(startedTrack(of: [track(1, name, "", playing: true), track(2, "English 2.0", "")]), "1", name)
        }
    }

    /// AVPlayer first reports an HLS stream's default track, then moves to the Apple TV's language.
    func testPreferredLanguageComesBackWhenThePlayerLeavesIt() {
        ProfileSettings.current.set("Hindi", forKey: SettingsKey.audioLanguage)
        let onHindi = [track(1, "Hindi", "hi", playing: true), track(2, "English", "en")]
        let onEnglish = [track(1, "Hindi", "hi"), track(2, "English", "en", playing: true)]
        XCTAssertEqual(startedTrack(of: onHindi, then: onEnglish), "1")
        XCTAssertEqual(startedTrack(of: onHindi, picking: "2", then: onEnglish), "2")
    }

    /// mpv keeps the added track in its list after the viewer goes back to the file's own sound.
    func testLeavingSecondaryAudioGoesBackToTheFilesTrack() {
        let onFile = [track(1, "Japanese", "jpn", playing: true), track(2, "English", "eng")]
        let onSecondary = [track(1, "Japanese", "jpn"), track(2, "English", "eng", playing: true)]
        XCTAssertEqual(playingTrack { model, publish in
            publish([onFile[0]])
            model.externalAudioState = .active(ExternalAudioActiveInfo(
                sourceID: "secondary", sourceName: "Secondary", url: URL(string: "https://example.test/secondary.mkv")!,
                httpHeaders: [:], activeTrackID: 2, offsetSeconds: 0, lastEstimate: nil
            ))
            publish(onSecondary)
            model.detachExternalAudio()
            publish(onFile)
        }, "1")
    }

    func testPickedTrackIsRememberedForTheTitleOnly() {
        let tracks = [track(1, "Russian", "", playing: true), track(2, "English", "")]
        XCTAssertEqual(startedTrack(of: tracks, picking: "1"), "1")
        XCTAssertEqual(startedTrack(of: tracks), "1")
        XCTAssertEqual(startedTrack(of: tracks, title: "tt-first-audio-other"), "2")
    }

    private func track(_ id: Int, _ title: String, _ lang: String, playing: Bool = false) -> PlaybackTrackInfo {
        PlaybackTrackInfo(
            index: id - 1, id: id, type: "audio", title: title, lang: lang, selected: playing, externalFilename: ""
        )
    }

    private func startedTrack(
        of tracks: [PlaybackTrackInfo], title: String = "tt-first-audio",
        picking picked: String? = nil, then laterTracks: [PlaybackTrackInfo]? = nil
    ) -> String? {
        playingTrack(title: title) { model, publish in
            publish(tracks)
            if let track = model.audioTracks.first(where: { $0.id == picked }) { model.selectAudio(track) }
            if let laterTracks { publish(laterTracks) }
        }
    }

    private func playingTrack(
        title: String = "tt-first-audio", after steps: (PlayerViewModel, ([PlaybackTrackInfo]) -> Void) -> Void
    ) -> String? {
        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil }, engineSettingProvider: { "MPVKit" }, loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        model.load(
            url: URL(string: "https://example.test/first-audio.mkv")!,
            meta: NuvioMeta(id: title, name: "First audio", type: "movie"), subtitle: "", resumeFrom: nil
        )
        steps(model) { tracks in
            coordinator.mpvController.audioTracks = tracks
            model.syncTracks()
        }
        return model.audioTracks.first(where: { $0.isSelected })?.id
    }
}
