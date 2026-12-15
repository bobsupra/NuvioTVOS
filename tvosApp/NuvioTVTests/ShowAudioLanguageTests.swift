//
//  ShowAudioLanguageTests.swift
//  NuvioTVTests
//
//  Unit tests for per-show audio language playback preference (Issue #191).
//

import XCTest
@testable import NuvioTV

final class ShowAudioLanguageTests: XCTestCase {
    private let suiteName = "ShowAudioLanguageTestsSuite"
    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: suiteName)!
        testDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        testDefaults?.removePersistentDomain(forName: suiteName)
        testDefaults = nil
        super.tearDown()
    }

    func testShowAudioLanguagesKeyDefinedAndInAll() {
        XCTAssertEqual(SettingsKey.showAudioLanguages, "nuvio.tv.settings.playback.showAudioLanguages")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.showAudioLanguages), "showAudioLanguages must be included in SettingsKey.all for iCloud and profile sync")
    }

    func testShowAudioLanguageStoreGetSetAndClear() {
        let showId1 = "tt0903747" // Breaking Bad
        let showId2 = "tt0944947" // Game of Thrones

        XCTAssertNil(ShowAudioLanguageStore.getLanguage(for: showId1, defaults: testDefaults))

        // Set language for show 1
        ShowAudioLanguageStore.setLanguage("Spanish", for: showId1, defaults: testDefaults)
        XCTAssertEqual(ShowAudioLanguageStore.getLanguage(for: showId1, defaults: testDefaults), "Spanish")
        XCTAssertNil(ShowAudioLanguageStore.getLanguage(for: showId2, defaults: testDefaults))

        // Set language for show 2
        ShowAudioLanguageStore.setLanguage("French", for: showId2, defaults: testDefaults)
        XCTAssertEqual(ShowAudioLanguageStore.getLanguage(for: showId1, defaults: testDefaults), "Spanish")
        XCTAssertEqual(ShowAudioLanguageStore.getLanguage(for: showId2, defaults: testDefaults), "French")

        // Clear show 1 using nil
        ShowAudioLanguageStore.setLanguage(nil, for: showId1, defaults: testDefaults)
        XCTAssertNil(ShowAudioLanguageStore.getLanguage(for: showId1, defaults: testDefaults))
        XCTAssertEqual(ShowAudioLanguageStore.getLanguage(for: showId2, defaults: testDefaults), "French")

        // Clear show 2 using "Default"
        ShowAudioLanguageStore.setLanguage("Default", for: showId2, defaults: testDefaults)
        XCTAssertNil(ShowAudioLanguageStore.getLanguage(for: showId2, defaults: testDefaults))
    }

    func testPreferredAudioLanguageResolutionWithShowOverride() {
        let showId = "ttAnime123"
        let animeMeta = NuvioMeta(
            id: showId,
            name: "Anime Series",
            type: "series",
            genres: ["Anime", "Action"],
            language: "ja"
        )

        // 1. Global is "Original", show has no override -> resolves to "Japanese" for anime
        testDefaults.set("Original", forKey: SettingsKey.audioLanguage)
        let resolvedInitial = SubtitleLanguagePreferences.preferredAudioLanguage(meta: animeMeta, defaults: testDefaults)
        XCTAssertEqual(resolvedInitial, "Japanese")

        // 2. Set per-show override to "English" -> overrides global "Original"
        ShowAudioLanguageStore.setLanguage("English", for: showId, defaults: testDefaults)
        let resolvedOverridden = SubtitleLanguagePreferences.preferredAudioLanguage(meta: animeMeta, defaults: testDefaults)
        XCTAssertEqual(resolvedOverridden, "English")

        // 3. Global is "French", per-show is still "English" -> returns "English"
        testDefaults.set("French", forKey: SettingsKey.audioLanguage)
        let resolvedStillEnglish = SubtitleLanguagePreferences.preferredAudioLanguage(meta: animeMeta, defaults: testDefaults)
        XCTAssertEqual(resolvedStillEnglish, "English")

        // 4. Per-show override set to "Original" while global is "French" -> returns original language ("Japanese")
        ShowAudioLanguageStore.setLanguage("Original", for: showId, defaults: testDefaults)
        let resolvedShowOriginal = SubtitleLanguagePreferences.preferredAudioLanguage(meta: animeMeta, defaults: testDefaults)
        XCTAssertEqual(resolvedShowOriginal, "Japanese")

        // 5. Clear per-show override -> reverts to global ("French")
        ShowAudioLanguageStore.setLanguage(nil, for: showId, defaults: testDefaults)
        let resolvedReverted = SubtitleLanguagePreferences.preferredAudioLanguage(meta: animeMeta, defaults: testDefaults)
        XCTAssertEqual(resolvedReverted, "French")
    }

    func testPlayerViewModelDetectedLanguage() {
        // Track with language code "spa"
        let spanishTrack = AudioTrack(
            id: "1",
            name: "Track 1",
            language: "spa",
            isSelected: true,
            languageName: "",
            detail: "AC-3"
        )
        XCTAssertEqual(PlayerViewModel.detectedLanguage(for: spanishTrack), "Spanish")

        // Track with language code "ja"
        let japaneseTrack = AudioTrack(
            id: "2",
            name: "Surround",
            language: "ja",
            isSelected: true,
            languageName: "",
            detail: ""
        )
        XCTAssertEqual(PlayerViewModel.detectedLanguage(for: japaneseTrack), "Japanese")

        // Track with languageName "French"
        let frenchTrack = AudioTrack(
            id: "3",
            name: "Dialogue",
            language: "und",
            isSelected: true,
            languageName: "French",
            detail: ""
        )
        XCTAssertEqual(PlayerViewModel.detectedLanguage(for: frenchTrack), "French")

        // Track with name containing language "German"
        let germanTrack = AudioTrack(
            id: "4",
            name: "German (5.1 Surround)",
            language: "",
            isSelected: true,
            languageName: "",
            detail: ""
        )
        XCTAssertEqual(PlayerViewModel.detectedLanguage(for: germanTrack), "German")

        // Track with unknown / undetermined name
        let unknownTrack = AudioTrack(
            id: "5",
            name: "Track 5",
            language: "und",
            isSelected: true,
            languageName: "",
            detail: ""
        )
        XCTAssertNil(PlayerViewModel.detectedLanguage(for: unknownTrack))
    }

    func testShowAudioLanguageNotificationPosted() {
        let expectation = expectation(description: "Notification posted")
        expectation.assertForOverFulfill = false
        let showId = "ttNotificationTest"
        var hasFulfilled = false

        let observer = NotificationCenter.default.addObserver(
            forName: .showAudioLanguageDidChange,
            object: nil,
            queue: .main
        ) { notification in
            guard let id = notification.userInfo?["showId"] as? String, id == showId else {
                return
            }
            guard !hasFulfilled else { return }
            hasFulfilled = true
            XCTAssertEqual(notification.userInfo?["language"] as? String, "Italian")
            expectation.fulfill()
        }

        ShowAudioLanguageStore.setLanguage("Italian", for: showId, defaults: testDefaults)

        wait(for: [expectation], timeout: 2.0)
        NotificationCenter.default.removeObserver(observer)
    }

    func testTamilPreferredAudioLanguageSupport() {
        XCTAssertTrue(SubtitleLanguagePreferences.supportedLanguages.contains("Tamil"))
        XCTAssertTrue(SubtitleLanguagePreferences.audioSettingsOptions.contains("Tamil"))
        XCTAssertTrue(SubtitleLanguagePreferences.settingsOptions.contains("Tamil"))
        XCTAssertEqual(SubtitleLanguagePreferences.exactCodes(for: "Tamil"), ["tam", "ta"])
        XCTAssertEqual(SubtitleLanguagePreferences.mpvLanguageList(for: ["Tamil"]), "tam,ta")
        XCTAssertEqual(SubtitleLanguagePreferences.aetherLanguageTags(for: ["Tamil"]), ["Tamil", "tam", "ta"])

        XCTAssertTrue(SubtitleLanguagePreferences.matches("ta", target: "Tamil"))
        XCTAssertTrue(SubtitleLanguagePreferences.matches("tam", target: "Tamil"))
        XCTAssertTrue(SubtitleLanguagePreferences.matches("ta-IN", target: "Tamil"))
        XCTAssertTrue(SubtitleLanguagePreferences.matches("Tamil", target: "Tamil"))
        XCTAssertEqual(SubtitleLanguagePreferences.humanLanguageName(from: "ta"), "Tamil")
        XCTAssertEqual(SubtitleLanguagePreferences.humanLanguageName(from: "tam"), "Tamil")

        testDefaults.set("Tamil", forKey: SettingsKey.audioLanguage)
        XCTAssertEqual(
            SubtitleLanguagePreferences.preferredAudioLanguage(meta: nil, defaults: testDefaults),
            "Tamil"
        )

        testDefaults.set("Original", forKey: SettingsKey.audioLanguage)
        let tamilMeta = NuvioMeta(
            id: "ttTamilMovie",
            name: "Tamil Movie",
            type: "movie",
            language: "ta"
        )
        XCTAssertEqual(
            SubtitleLanguagePreferences.preferredAudioLanguage(meta: tamilMeta, defaults: testDefaults),
            "Tamil"
        )

        let tamilTrack = AudioTrack(
            id: "6",
            name: "Tamil Audio",
            language: "tam",
            isSelected: true,
            languageName: "",
            detail: "AAC"
        )
        XCTAssertEqual(PlayerViewModel.detectedLanguage(for: tamilTrack), "Tamil")
        XCTAssertEqual(AppLanguage.fromStored("Tamil"), .tamil)
    }

    func testAppLanguageAlignedPreferredAudioLanguagesSupport() {
        let addedLanguages: [(name: String, codes: [String], appLanguage: AppLanguage)] = [
            ("Albanian", ["alb", "sqi", "sq"], .albanian),
            ("Bengali", ["ben", "bn"], .bengali),
            ("Bosnian", ["bos", "bs"], .bosnian),
            ("Lithuanian", ["lit", "lt"], .lithuanian),
            ("Serbian", ["srp", "sr"], .serbianLatin),
            ("Slovak", ["slo", "slk", "sk"], .slovak),
            ("Slovenian", ["slv", "sl"], .slovenian)
        ]

        for item in addedLanguages {
            XCTAssertTrue(SubtitleLanguagePreferences.supportedLanguages.contains(item.name), item.name)
            XCTAssertTrue(SubtitleLanguagePreferences.audioSettingsOptions.contains(item.name), item.name)
            XCTAssertTrue(SubtitleLanguagePreferences.settingsOptions.contains(item.name), item.name)
            XCTAssertEqual(SubtitleLanguagePreferences.exactCodes(for: item.name), item.codes, item.name)
            XCTAssertEqual(
                SubtitleLanguagePreferences.aetherLanguageTags(for: [item.name]),
                [item.name] + item.codes,
                item.name
            )
            for code in item.codes {
                XCTAssertTrue(SubtitleLanguagePreferences.matches(code, target: item.name), "\(item.name): \(code)")
                XCTAssertEqual(SubtitleLanguagePreferences.humanLanguageName(from: code), item.name, "\(item.name): \(code)")
            }
            XCTAssertEqual(AppLanguage.fromStored(item.name), item.appLanguage, item.name)

            testDefaults.set(item.name, forKey: SettingsKey.audioLanguage)
            XCTAssertEqual(
                SubtitleLanguagePreferences.preferredAudioLanguage(meta: nil, defaults: testDefaults),
                item.name,
                item.name
            )
        }

        XCTAssertTrue(SubtitleLanguagePreferences.matches("Bangla", target: "Bengali"))
        XCTAssertEqual(SubtitleLanguagePreferences.humanLanguageName(from: "Bangla"), "Bengali")
    }

    @MainActor
    func testPortugueseBrazilAndPortugalSplitAcrossAudioAndSubtitles() {
        XCTAssertFalse(SubtitleLanguagePreferences.supportedLanguages.contains("Portuguese"))
        XCTAssertTrue(SubtitleLanguagePreferences.supportedLanguages.contains("Portuguese (Brazil)"))
        XCTAssertTrue(SubtitleLanguagePreferences.supportedLanguages.contains("Portuguese (Portugal)"))
        XCTAssertTrue(SubtitleLanguagePreferences.audioSettingsOptions.contains("Portuguese (Brazil)"))
        XCTAssertTrue(SubtitleLanguagePreferences.audioSettingsOptions.contains("Portuguese (Portugal)"))
        XCTAssertTrue(SubtitleLanguagePreferences.secondaryAudioSettingsOptions.contains("Portuguese (Brazil)"))
        XCTAssertTrue(SubtitleLanguagePreferences.secondaryAudioSettingsOptions.contains("Portuguese (Portugal)"))
        XCTAssertTrue(SubtitleLanguagePreferences.settingsOptions.contains("Portuguese (Brazil)"))
        XCTAssertTrue(SubtitleLanguagePreferences.settingsOptions.contains("Portuguese (Portugal)"))

        XCTAssertEqual(SubtitleLanguagePreferences.aetherLanguageTags(for: ["Portuguese (Brazil)"]), ["pt-BR", "pob", "pb"])
        XCTAssertEqual(SubtitleLanguagePreferences.aetherLanguageTags(for: ["Portuguese (Portugal)"]), ["pt-PT"])

        // Exact regional matching & non-cross-matching of opposite variants
        XCTAssertEqual(SubtitleLanguagePreferences.matchRank("pt-BR", target: "Portuguese (Brazil)"), 0)
        XCTAssertEqual(SubtitleLanguagePreferences.matchRank("pob", target: "Portuguese (Brazil)"), 0)
        XCTAssertEqual(SubtitleLanguagePreferences.matchRank("Dublado", target: "Portuguese (Brazil)"), 0)
        XCTAssertNil(SubtitleLanguagePreferences.matchRank("pt-PT", target: "Portuguese (Brazil)"))
        XCTAssertNil(SubtitleLanguagePreferences.matchRank("European Portuguese", target: "Portuguese (Brazil)"))
        XCTAssertEqual(SubtitleLanguagePreferences.matchRank("por", target: "Portuguese (Brazil)"), 1)

        XCTAssertEqual(SubtitleLanguagePreferences.matchRank("pt-PT", target: "Portuguese (Portugal)"), 0)
        XCTAssertEqual(SubtitleLanguagePreferences.matchRank("European Portuguese", target: "Portuguese (Portugal)"), 0)
        XCTAssertNil(SubtitleLanguagePreferences.matchRank("pt-BR", target: "Portuguese (Portugal)"))
        XCTAssertNil(SubtitleLanguagePreferences.matchRank("pob", target: "Portuguese (Portugal)"))
        XCTAssertEqual(SubtitleLanguagePreferences.matchRank("por", target: "Portuguese (Portugal)"), 1)

        // Combined metadata fields reject opposite variant even when generic "por" code is used
        XCTAssertNil(
            SubtitleLanguagePreferences.trackMatchRank(["por", "", "Portuguese (Portugal)"], target: "Portuguese (Brazil)")
        )
        XCTAssertEqual(
            SubtitleLanguagePreferences.trackMatchRank(["por", "", "Portuguese (Portugal)"], target: "Portuguese (Portugal)"),
            0
        )

        // Subtitle track selection picks the right Portuguese variant even when listed after the other/generic
        let tracks = [
            SubtitleTrack(id: "1", name: "Portuguese (Portugal)", language: "por", isSelected: false, externalFilename: ""),
            SubtitleTrack(id: "2", name: "Portuguese", language: "por", isSelected: false, externalFilename: ""),
            SubtitleTrack(id: "3", name: "Portuguese (Brazil)", language: "pt-BR", isSelected: false, externalFilename: ""),
        ]
        XCTAssertEqual(
            PlayerViewModel.matchingPreferredFullSubtitle(in: tracks, language: "Portuguese (Brazil)")?.id,
            "3"
        )
        XCTAssertEqual(
            PlayerViewModel.matchingPreferredFullSubtitle(in: tracks, language: "Portuguese (Portugal)")?.id,
            "1"
        )

        // Audio track language detection distinguishes variants
        let brAudio = AudioTrack(id: "1", name: "Portuguese (Brazil)", language: "por", isSelected: false, languageName: "", detail: "AAC")
        let ptAudio = AudioTrack(id: "2", name: "Track 2", language: "pt-PT", isSelected: false, languageName: "", detail: "AAC")
        XCTAssertEqual(PlayerViewModel.detectedLanguage(for: brAudio), "Portuguese (Brazil)")
        XCTAssertEqual(PlayerViewModel.detectedLanguage(for: ptAudio), "Portuguese (Portugal)")

        XCTAssertEqual(AppLanguage.portugueseBrazil.audioLanguageName, "Portuguese (Brazil)")
        XCTAssertEqual(AppLanguage.portuguesePortugal.audioLanguageName, "Portuguese (Portugal)")

        L10n.reload(languageTag: "en")
        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("Portuguese (Brazil)"), "Portuguese (Brazil)")
        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("Portuguese (Portugal)"), "Portuguese (Portugal)")
        L10n.reload(languageTag: "fr")
        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("Portuguese (Brazil)"), "Portugais (Brésil)")
        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("Portuguese (Portugal)"), "Portugais (Portugal)")
        L10n.reload(languageTag: nil)
    }
}
