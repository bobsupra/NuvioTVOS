//
//  AppLanguageTests.swift
//  NuvioTVTests
//

import XCTest
@testable import NuvioTV

final class AppLanguageTests: XCTestCase {
    func testAllLanguagesCount() {
        // System + 38 localized languages = 39 cases
        XCTAssertEqual(AppLanguage.allCases.count, 39)
    }

    func testNewAndroidLanguagesExist() {
        let cases = Set(AppLanguage.allCases)
        XCTAssertTrue(cases.contains(.bengali))
        XCTAssertTrue(cases.contains(.croatian))
        XCTAssertTrue(cases.contains(.albanian))
        XCTAssertTrue(cases.contains(.serbianLatin))
    }

    func testTags() {
        XCTAssertEqual(AppLanguage.bengali.tag, "bn")
        XCTAssertEqual(AppLanguage.croatian.tag, "hr")
        XCTAssertEqual(AppLanguage.albanian.tag, "sq")
        XCTAssertEqual(AppLanguage.serbianLatin.tag, "sr-Latn")
    }

    func testFromStored() {
        XCTAssertEqual(AppLanguage.fromStored("bn"), .bengali)
        XCTAssertEqual(AppLanguage.fromStored("hr"), .croatian)
        XCTAssertEqual(AppLanguage.fromStored("sq"), .albanian)
        XCTAssertEqual(AppLanguage.fromStored("sr-Latn"), .serbianLatin)
        XCTAssertEqual(AppLanguage.fromStored("sr-latn"), .serbianLatin)
        XCTAssertEqual(AppLanguage.fromStored("sr"), .serbianLatin)

        // Legacy name mapping
        XCTAssertEqual(AppLanguage.fromStored("Croatian"), .croatian)
        XCTAssertEqual(AppLanguage.fromStored("Bengali"), .bengali)
        XCTAssertEqual(AppLanguage.fromStored("Albanian"), .albanian)
        XCTAssertEqual(AppLanguage.fromStored("Serbian"), .serbianLatin)
    }

    func testAudioLanguageNames() {
        XCTAssertEqual(AppLanguage.bengali.audioLanguageName, "Bengali")
        XCTAssertEqual(AppLanguage.croatian.audioLanguageName, "Croatian")
        XCTAssertEqual(AppLanguage.albanian.audioLanguageName, "Albanian")
        XCTAssertEqual(AppLanguage.serbianLatin.audioLanguageName, "Serbian")
    }

    func testPickerLanguagesIncludesAll() {
        let picker = AppLanguage.pickerLanguages
        XCTAssertEqual(picker.count, 39)
        XCTAssertEqual(picker.first, .system)

        let pickerSet = Set(picker)
        XCTAssertTrue(pickerSet.contains(.bengali))
        XCTAssertTrue(pickerSet.contains(.croatian))
        XCTAssertTrue(pickerSet.contains(.albanian))
        XCTAssertTrue(pickerSet.contains(.serbianLatin))
    }

    func testNativeDisplayNamesNonEmpty() {
        for lang in AppLanguage.allCases {
            XCTAssertFalse(lang.nativeDisplayName.isEmpty, "Native display name should not be empty for \(lang)")
        }
    }

    func testL10nReloadWithNewLanguages() {
        L10n.reload(languageTag: "bn")
        XCTAssertEqual(L10n.string("nav_home", fallback: "Home"), "হোম")

        L10n.reload(languageTag: "hr")
        XCTAssertEqual(L10n.string("nav_home", fallback: "Home"), "Početna")

        L10n.reload(languageTag: "sq")
        XCTAssertEqual(L10n.string("nav_home", fallback: "Home"), "Faqja kryesore")

        L10n.reload(languageTag: "sr-Latn")
        XCTAssertEqual(L10n.string("nav_home", fallback: "Home"), "Početna")

        // Reset to system
        L10n.reload(languageTag: nil)
    }

    func testFrenchTranslations() {
        L10n.reload(languageTag: "fr")
        XCTAssertEqual(L10n.string("nav_calendar", fallback: "Calendar"), "Calendrier")
        XCTAssertEqual(L10n.string("calendar_home_today_row", fallback: "Today"), "Aujourd'hui")
        XCTAssertEqual(L10n.string("calendar_today", fallback: "Today"), "Aujourd'hui")
        XCTAssertEqual(L10n.string("calendar_home_today_badge", fallback: "AIRING TODAY"), "Diffusion Aujourd'hui")
        XCTAssertEqual(
            L10n.string("profile_background_title", fallback: "Profile Background"),
            "Arrière-plan de l'écran des profils"
        )
        XCTAssertEqual(
            L10n.string("profile_background_subtitle", fallback: ""),
            "Personnalisez l’arrière-plan de l’écran des profils avec des préréglages animés ou une URL personnalisée"
        )
        XCTAssertEqual(L10n.string("settings_sidebar_tabs", fallback: "Sidebar"), "Barre latérale")
        XCTAssertEqual(
            L10n.string("settings_sidebar_tabs_subtitle", fallback: ""),
            "Choisissez les sections disponibles dans la sidebar"
        )
        XCTAssertEqual(
            L10n.string("settings_show_calendar_tab_subtitle", fallback: ""),
            "Épisodes à venir et sorties de votre catalogue"
        )
        XCTAssertEqual(L10n.string("nav_watch_party", fallback: "Watch Party"), "Watch Party")
        XCTAssertEqual(
            L10n.string("settings_show_watch_party_tab_subtitle", fallback: ""),
            "Afficher Watch Party dans la sidebar"
        )

        // Reset to system
        L10n.reload(languageTag: nil)
    }

    func testAndroidImportedTranslations() {
        L10n.reload(languageTag: "fr")
        XCTAssertEqual(L10n.string("parental_violence", fallback: "Violence"), "Violence")
        XCTAssertEqual(L10n.string("skip_intro", fallback: "Skip Intro"), "Passer l’intro")
        XCTAssertEqual(L10n.string("player_chapters", fallback: "Chapters"), "Chapitres")
        XCTAssertEqual(L10n.string("calendar_tomorrow", fallback: "Tomorrow"), "Demain")

        L10n.reload(languageTag: "es")
        XCTAssertEqual(L10n.string("parental_violence", fallback: "Violence"), "Violencia")
        XCTAssertEqual(L10n.string("skip_intro", fallback: "Skip Intro"), "Saltar introducción")
        XCTAssertEqual(L10n.string("player_chapters", fallback: "Chapters"), "Capítulos")
        XCTAssertEqual(L10n.string("calendar_tomorrow", fallback: "Tomorrow"), "Mañana")

        L10n.reload(languageTag: "ja")
        XCTAssertEqual(L10n.string("parental_violence", fallback: "Violence"), "暴力")
        XCTAssertEqual(L10n.string("skip_intro", fallback: "Skip Intro"), "イントロをスキップ")
        XCTAssertEqual(L10n.string("player_chapters", fallback: "Chapters"), "チャプター")
        XCTAssertEqual(L10n.string("calendar_tomorrow", fallback: "Tomorrow"), "明日")

        // Reset to system
        L10n.reload(languageTag: nil)
    }

    func testSettingsOptionTranslations() {
        L10n.reload(languageTag: "no")
        XCTAssertEqual(L10n.optionLabel("Always"), "Alltid")
        XCTAssertEqual(L10n.optionLabel("Focused Only"), "Kun ved fokus")
        XCTAssertEqual(L10n.optionLabel("Hidden"), "Skjult")
        XCTAssertEqual(L10n.optionLabel("Sharp (0pt)"), "Skarp (0 pt)")
        XCTAssertEqual(L10n.optionLabel("Subtle (8pt)"), "Subtil (8 pt)")
        XCTAssertEqual(L10n.optionLabel("Classic (16pt)"), "Klassisk (16 pt)")
        XCTAssertEqual(L10n.optionLabel("Grid View"), "Rutenettvisning")
        XCTAssertEqual(L10n.optionLabel("Top"), "Topp")
        XCTAssertEqual(L10n.optionLabel("Bottom"), "Bunn")
        XCTAssertEqual(L10n.optionLabel("Featured Card & Posters"), "Utvalgt kort og plakater")
        XCTAssertEqual(L10n.optionLabel("Small"), "Liten")
        XCTAssertEqual(L10n.optionLabel("Wide"), "Bred")

        L10n.reload(languageTag: "en")
        XCTAssertEqual(L10n.optionLabel("Always"), "Always")
        XCTAssertEqual(L10n.optionLabel("Focused Only"), "Focused Only")
        XCTAssertEqual(L10n.optionLabel("Hidden"), "Hidden")
        XCTAssertEqual(L10n.optionLabel("Sharp (0pt)"), "Sharp (0pt)")
        XCTAssertEqual(L10n.optionLabel("Grid View"), "Grid View")
        XCTAssertEqual(L10n.optionLabel("Featured Card & Posters"), "Featured Card & Posters")

        // Reset to system
        L10n.reload(languageTag: nil)
    }

    func testWatchPartyTranslations() {
        L10n.reload(languageTag: "no")
        XCTAssertEqual(L10n.string("party_join_room_title", fallback: "Join a room"), "Bli med i et rom")
        XCTAssertEqual(L10n.string("party_leave_room_title", fallback: "Leave room"), "Forlat rom")
        XCTAssertEqual(L10n.string("party_badge_host", fallback: "Host"), "Vert")
        XCTAssertEqual(L10n.string("party_badge_you", fallback: "You"), "Deg")
        XCTAssertEqual(L10n.string("party_the_host", fallback: "The host"), "Verten")
        XCTAssertEqual(L10n.string("party_conn_connected", fallback: "Connected"), "Tilkoblet")
        XCTAssertEqual(L10n.format("party_members_count", fallback: "%d of %d members", 2, 8), "2 av 8 medlemmer")

        L10n.reload(languageTag: "fr")
        XCTAssertEqual(L10n.string("party_join_room_title", fallback: "Join a room"), "Rejoindre un salon")
        XCTAssertEqual(L10n.string("party_leave_room_title", fallback: "Leave room"), "Quitter le salon")
        XCTAssertEqual(L10n.string("party_badge_host", fallback: "Host"), "Hôte")
        XCTAssertEqual(L10n.string("party_badge_you", fallback: "You"), "Vous")
        XCTAssertEqual(L10n.string("party_the_host", fallback: "The host"), "L'hôte")
        XCTAssertEqual(L10n.string("party_conn_connected", fallback: "Connected"), "Connecté")
        XCTAssertEqual(L10n.format("party_members_count", fallback: "%d of %d members", 2, 8), "2 sur 8 membres")

        // Reset to system
        L10n.reload(languageTag: nil)
    }

    func testCroatianAndSerbianCreditTranslations() {
        L10n.reload(languageTag: "hr")
        XCTAssertEqual(L10n.string("details_creator_and_cast", fallback: ""), "Autor serije i glumci")
        XCTAssertEqual(L10n.string("details_director", fallback: ""), "Redatelj")
        XCTAssertEqual(L10n.string("details_writer", fallback: ""), "Scenarist")

        L10n.reload(languageTag: "sr-Latn")
        XCTAssertEqual(L10n.string("details_creator_and_cast", fallback: ""), "Autor serije i glumci")
        XCTAssertEqual(L10n.string("details_director", fallback: ""), "Reditelj")
        XCTAssertEqual(L10n.string("details_writer", fallback: ""), "Scenarista")

        // Reset to system
        L10n.reload(languageTag: nil)
    }

    func testNewFeatureTranslations() {
        L10n.reload(languageTag: "en")
        XCTAssertEqual(L10n.string("details_shuffle_on", fallback: ""), "Shuffle On")
        XCTAssertEqual(L10n.string("nav_surprise_me", fallback: ""), "Surprise Me")
        XCTAssertEqual(L10n.string("stream_speed_fast", fallback: ""), "⚡ Fast")
        XCTAssertEqual(L10n.string("tvos_settings_manage_tracking_addons", fallback: ""), "Manage Tracking Add-ons")

        L10n.reload(languageTag: "fr")
        XCTAssertFalse(L10n.string("details_shuffle_on", fallback: "").isEmpty)
        XCTAssertFalse(L10n.string("nav_surprise_me", fallback: "").isEmpty)
        XCTAssertFalse(L10n.string("tvos_settings_manage_tracking_addons", fallback: "").isEmpty)

        // Reset to system
        L10n.reload(languageTag: nil)
    }

    func testLiveTVTranslationsInEnglishAndNorwegian() {
        defer { L10n.reload(languageTag: nil) }

        L10n.reload(languageTag: "en")
        XCTAssertEqual(L10n.string("nav_search", fallback: ""), "Search")
        XCTAssertEqual(L10n.string("iptv_nav_sports_now", fallback: ""), "Sports now")
        XCTAssertEqual(L10n.string("iptv_nav_guide", fallback: ""), "TV guide")
        XCTAssertEqual(L10n.string("iptv_nav_channels", fallback: ""), "Channel list")
        XCTAssertEqual(L10n.string("iptv_nav_favorites", fallback: ""), "Favorites")
        XCTAssertEqual(L10n.string("iptv_nav_categories", fallback: ""), "Categories")
        XCTAssertEqual(L10n.string("iptv_nav_recent", fallback: ""), "Recently watched")
        XCTAssertEqual(L10n.string("nav_settings", fallback: ""), "Settings")
        XCTAssertEqual(L10n.string("iptv_no_channels_available", fallback: ""), "No channels available")
        XCTAssertEqual(L10n.string("iptv_load_error", fallback: ""), "Could not load this source. Please try again.")
        XCTAssertEqual(L10n.string("iptv_live_badge", fallback: ""), "Live")
        XCTAssertEqual(L10n.format("iptv_channels_count", fallback: "", 12), "12 channels")
        XCTAssertEqual(L10n.format("iptv_now_and_next_for_channel", fallback: "", "BBC One"), "BBC One – Now & Next")

        L10n.reload(languageTag: "no")
        XCTAssertEqual(L10n.string("nav_search", fallback: ""), "Søk")
        XCTAssertEqual(L10n.string("iptv_nav_sports_now", fallback: ""), "Sport nå")
        XCTAssertEqual(L10n.string("iptv_nav_guide", fallback: ""), "TV-guide")
        XCTAssertEqual(L10n.string("iptv_nav_channels", fallback: ""), "Kanalliste")
        XCTAssertEqual(L10n.string("iptv_nav_favorites", fallback: ""), "Favoritter")
        XCTAssertEqual(L10n.string("iptv_nav_categories", fallback: ""), "Kategorier")
        XCTAssertEqual(L10n.string("iptv_nav_recent", fallback: ""), "Nylig sett")
        XCTAssertEqual(L10n.string("nav_settings", fallback: ""), "Innstillinger")
        XCTAssertEqual(L10n.string("iptv_no_channels_available", fallback: ""), "Ingen kanaler tilgjengelig")
        XCTAssertEqual(L10n.string("iptv_live_badge", fallback: ""), "Direkte")
        XCTAssertEqual(L10n.format("iptv_channels_count", fallback: "", 12), "12 kanaler")
        XCTAssertEqual(L10n.format("iptv_now_and_next_for_channel", fallback: "", "NRK1"), "NRK1 – Nå og neste")
    }

    func testLiveTVKeysPresentAndNonEnglishForAllLanguages() {
        defer { L10n.reload(languageTag: nil) }

        let keys = [
            "iptv_nav_sports_now",
            "iptv_nav_guide",
            "iptv_nav_channels",
            "iptv_nav_favorites",
            "iptv_nav_categories",
            "iptv_nav_recent",
            "iptv_no_channels_available",
            "iptv_no_source_configured",
            "iptv_live_badge",
            "iptv_fullscreen",
            "iptv_now_and_next",
            "iptv_channels_count",
            "iptv_categories_count",
            "iptv_now_and_next_for_channel"
        ]

        for language in AppLanguage.allCases where language != .system {
            L10n.reload(languageTag: language.tag)
            for key in keys {
                let value = L10n.string(key, fallback: "")
                XCTAssertFalse(value.isEmpty, "\(language.tag).\(key) should not be empty")
                XCTAssertFalse(value.contains("\\("), "\(language.tag).\(key) leaked Swift interpolation")
            }
            XCTAssertFalse(L10n.format("iptv_channels_count", fallback: "", 5).isEmpty)
            XCTAssertTrue(
                L10n.format("iptv_now_and_next_for_channel", fallback: "", "CNN").contains("CNN"),
                "\(language.tag) should include formatted channel name"
            )
        }
    }

    func testFrenchMenusHomeSettingsAndLocaleFormatting() throws {
        defer { L10n.reload(languageTag: nil) }

        L10n.reload(languageTag: "fr")
        XCTAssertEqual(L10n.string("nav_addons", fallback: "Addons"), "Extensions")
        XCTAssertEqual(L10n.string("tvos_common_on", fallback: "On"), "Activé")
        XCTAssertEqual(L10n.string("tvos_status_released", fallback: "RELEASED"), "SORTI")
        XCTAssertEqual(L10n.string("tvos_settings_where_to_apply", fallback: "Where to Apply"), "Où appliquer")
        XCTAssertEqual(L10n.string("tvos_settings_option_match_details", fallback: "Match Details"), "Identique aux détails")
        XCTAssertEqual(L10n.string("tvos_settings_stream_list_summary_text", fallback: "Text %@"), "Texte %@")
        XCTAssertEqual(L10n.string("tvos_settings_watch_progress_sync", fallback: "Watch Progress Sync"), "Synchronisation de la progression")
        XCTAssertEqual(L10n.string("tvos_settings_home_catalogs", fallback: "Home Catalogs"), "Catalogues de l’Accueil")
        XCTAssertEqual(L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched"), "Marquer comme non vu")
        XCTAssertEqual(L10n.optionLabel("Regular"), "Régulier")
        XCTAssertEqual(L10n.optionLabel("Semibold"), "Semi-gras")
        XCTAssertEqual(L10n.optionLabel("Match Details"), "Identique aux détails")
        XCTAssertEqual(L10n.optionLabel("On"), "Activé")

        let movie = NuvioMeta(id: "tt1", name: "Test", type: "movie", status: "released")
        XCTAssertEqual(movie.localizedTypeLabel, "Film")
        XCTAssertEqual(movie.statusBadgeLabel, "SORTI")

        let frDate = try XCTUnwrap(NuvioDateDisplay.formattedDate("2026-10-16"))
        XCTAssertTrue(frDate.lowercased().contains("octobre"), "Expected French month in '\(frDate)'")
        XCTAssertFalse(frDate.contains("October"), "Unexpected English month in '\(frDate)'")

        L10n.reload(languageTag: "en")
        XCTAssertEqual(NuvioMeta(id: "tt1", name: "Test", type: "movie").localizedTypeLabel, "Movie")
        XCTAssertEqual(NuvioDateDisplay.formattedDate("2026-10-16"), "October 16, 2026")
    }

    func testDisambiguatedTranslationsAcrossMajorLanguages() {
        defer { L10n.reload(languageTag: nil) }

        let expected: [(String, String, String)] = [
            ("de", "tvos_status_released", "VERÖFFENTLICHT"),
            ("de", "tvos_settings_where_to_apply", "Anwendungsbereich"),
            ("es", "tvos_status_released", "ESTRENADO"),
            ("es", "tvos_settings_where_to_apply", "Dónde aplicar"),
            ("it", "tvos_status_released", "USCITO"),
            ("it", "tvos_settings_stream_list_summary_text", "Testo %@"),
            ("pt-BR", "tvos_status_released", "LANÇADO"),
            ("nl", "tvos_status_released", "UITGEBRACHT"),
        ]
        for (tag, key, expectedValue) in expected {
            L10n.reload(languageTag: tag)
            XCTAssertEqual(L10n.string(key, fallback: ""), expectedValue, "\(tag).\(key)")
        }
    }

    func testUserReportedFrenchFixesAndWatchRecap() {
        defer { L10n.reload(languageTag: nil) }

        L10n.reload(languageTag: "fr")
        XCTAssertEqual(L10n.string("tvos_common_done", fallback: "Done"), "Terminé")
        XCTAssertEqual(L10n.string("tvos_settings_search_placeholder", fallback: "Search settings"), "Paramètres de recherche")
        XCTAssertEqual(String(format: L10n.string("recap_header_title", fallback: "%d Watch Recap"), 2026), "Rétrospective 2026")
        XCTAssertEqual(String(format: L10n.string("recap_settings_title", fallback: "%d Watch Recap"), 2026), "Rétrospective 2026")
        XCTAssertEqual(String(format: L10n.string("recap_year_badge", fallback: "%d WRAPPED"), 2026), "RÉCAP 2026")
        XCTAssertEqual(L10n.string("tvos_settings_not_connected", fallback: "Not connected"), "Non connecté")
        XCTAssertEqual(L10n.string("tvos_settings_connect", fallback: "Connect"), "Se connecter")
        XCTAssertEqual(L10n.string("tvos_settings_connect_mdblist_account", fallback: "Connect MDBList Account"), "Connecter le compte MDBList")
        XCTAssertEqual(L10n.string("tvos_settings_connect_with_wetrakr", fallback: "Connect with WeTrakr"), "Se connecter avec WeTrakr")
        XCTAssertEqual(L10n.string("tvos_settings_premiumize_paste_key", fallback: "Paste API key from premiumize.me/account"), "Coller la clé API de premiumize.me/account")
        XCTAssertEqual(L10n.string("player_show_parental_guide", fallback: "Show parental guide"), "Afficher le guide parental")
        XCTAssertEqual(L10n.string("tvos_playback_preferred_audio", fallback: "Preferred Audio"), "Audio préféré")
        XCTAssertEqual(L10n.string("tvos_playback_preferred_secondary_audio", fallback: "Preferred Secondary Audio"), "Audio secondaire préféré")

        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("French"), "Français")
        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("System"), "Système")
        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("Original"), "Originale")
        XCTAssertEqual(SubtitleLanguagePreferences.localizedOptionName("Preferred Audio"), "Audio préféré")

        let formattedHour = YearRecapView.formatHour(21)
        XCTAssertFalse(formattedHour.contains("PM"), "Unexpected AM/PM format in French: \(formattedHour)")

        let recap = YearRecapBuilder.build(
            year: 2026,
            watchedItems: [],
            ledgerRecords: [],
            sessionEvents: []
        )
        XCTAssertEqual(recap.monthlyBreakdown.first?.fullLabel, "Janvier")
    }

    func testDetailsSeasonTabTitlesFollowAppLanguage() {
        defer { L10n.reload(languageTag: nil) }

        L10n.reload(languageTag: "fr")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "tt0944947", season: 1, seasonCount: 8), "Saison 1")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "tt0944947", season: 2, seasonCount: 8), "Saison 2")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "tt0944947", season: 0, seasonCount: 2), "Épisodes spéciaux")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "anilist:999999", season: 1, seasonCount: 1), "Épisodes")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "anilist:999999", season: 2, seasonCount: 2), "Partie 2")

        L10n.reload(languageTag: "de")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "tt0944947", season: 3, seasonCount: 8), "Staffel 3")

        L10n.reload(languageTag: "es")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "tt0944947", season: 4, seasonCount: 8), "Temporada 4")

        L10n.reload(languageTag: "en")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "tt0944947", season: 1, seasonCount: 8), "Season 1")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "tt0944947", season: 0, seasonCount: 2), "Specials")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "anilist:999999", season: 1, seasonCount: 1), "Episodes")
        XCTAssertEqual(DetailsScreen.seasonTitle(metaID: "anilist:999999", season: 2, seasonCount: 2), "Part 2")
    }

    func testWhatsNewTabPlacementDismissalAndLocalization() {
        defer { L10n.reload(languageTag: nil) }

        let suiteName = "test.whatsNew.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(SettingsCategory.allCases.first, .whatsNew)
        XCTAssertEqual(SettingsCategory.allCases.dropFirst().first, .account)
        XCTAssertEqual(SettingsPageGroup.allCases.first, .whatsNew)
        XCTAssertEqual(SettingsPageGroup.allCases.dropFirst().first, .you)

        XCTAssertFalse(WhatsNewSettings.isDismissed(defaults: defaults))
        XCTAssertTrue(WhatsNewSettings.visibleCategories(isDismissed: false).contains(.whatsNew))
        XCTAssertTrue(WhatsNewSettings.visibleGroups(isDismissed: false).contains(.whatsNew))

        WhatsNewSettings.dismiss(defaults: defaults)
        XCTAssertTrue(WhatsNewSettings.isDismissed(defaults: defaults))
        XCTAssertFalse(WhatsNewSettings.visibleCategories(isDismissed: true).contains(.whatsNew))
        XCTAssertEqual(WhatsNewSettings.visibleCategories(isDismissed: true).first, .account)
        XCTAssertFalse(WhatsNewSettings.visibleGroups(isDismissed: true).contains(.whatsNew))
        XCTAssertEqual(WhatsNewSettings.visibleGroups(isDismissed: true).first, .you)

        L10n.reload(languageTag: "en")
        XCTAssertEqual(SettingsCategory.whatsNew.title, "What's New")
        L10n.reload(languageTag: "fr")
        XCTAssertEqual(SettingsCategory.whatsNew.title, "Nouveautés")
    }

    func testOnlyEnglishAndTheLanguageInUseAreDecoded() {
        defer { L10n.reload(languageTag: nil) }

        L10n.reload(languageTag: "fr")
        XCTAssertEqual(L10n.loadedLanguageTags, ["en", "fr"])
        XCTAssertEqual(L10n.string("tvos_status_released", fallback: ""), "SORTI")
        XCTAssertEqual(L10n.englishString("tvos_status_released", fallback: ""), "RELEASED")

        L10n.reload(languageTag: "de")
        XCTAssertEqual(L10n.loadedLanguageTags, ["en", "de"])
        XCTAssertEqual(L10n.string("tvos_status_released", fallback: ""), "VERÖFFENTLICHT")
        XCTAssertEqual(L10n.englishString("tvos_status_released", fallback: ""), "RELEASED")
    }

    func testDecodedTablesGiveTheStringsOfTheWholeCatalog() throws {
        defer { L10n.reload(languageTag: nil) }

        let url = try XCTUnwrap(Bundle.main.url(forResource: "AppLanguageCatalog", withExtension: "json"))
        let whole = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))
        let english = try XCTUnwrap(whole["en"])

        for tag in ["fr", "zh-TW", "pt-BR"] {
            let table = try XCTUnwrap(whole[tag])
            L10n.reload(languageTag: tag)
            let different = english.keys.filter { key in
                let expected = [table[key], english[key]].compactMap { $0 }.first { !$0.isEmpty }
                return L10n.string(key, fallback: "") != expected ?? ""
            }
            XCTAssertEqual(different.sorted(), [], tag)
        }
    }

    func testSystemLanguageVariantsDecodeTheirTable() {
        let defaults = UserDefaults.standard
        let previous = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier!)?["AppleLanguages"]
        defer {
            defaults.set(previous, forKey: "AppleLanguages")
            L10n.reload(languageTag: nil)
        }

        for (preferred, tag, settings) in [
            ("zh-Hant-HK", "zh-TW", "設定"), ("pt-BR", "pt-BR", "Ajustes"), ("fr-CA", "fr", "Paramètres"),
        ] {
            defaults.set([preferred], forKey: "AppleLanguages")
            L10n.reload(languageTag: nil)
            XCTAssertEqual(L10n.loadedLanguageTags, ["en", tag], preferred)
            XCTAssertEqual(L10n.string("nav_settings", fallback: ""), settings, preferred)
        }
    }

    func testArabicWatchPartyAndNewFeatureTranslations() {
        defer { L10n.reload(languageTag: nil) }

        L10n.reload(languageTag: "ar")
        XCTAssertEqual(L10n.string("nav_watch_party", fallback: "Watch Party"), "مشاهدة جماعية")
        XCTAssertFalse(L10n.string("nav_watch_party", fallback: "").contains("Watch Party"))
        XCTAssertEqual(L10n.string("party_code_label", fallback: "Party code"), "رمز الغرفة")
        XCTAssertNotEqual(L10n.string("party_code_label", fallback: ""), "كود الحزب")

        XCTAssertEqual(L10n.optionLabel("TV App"), "تطبيق التلفاز")
        XCTAssertEqual(HomeLayoutOption.label("TV App"), "تطبيق التلفاز")
        XCTAssertEqual(L10n.optionLabel("Desktop"), "سطح المكتب")
        XCTAssertEqual(HomeLayoutOption.label("Desktop"), "سطح المكتب")
        XCTAssertEqual(HomeLayoutOption.label("Grid View"), "شبكة الملصقات")

        XCTAssertEqual(TVAppHome.PageAppearance.light.label, "فاتح")
        XCTAssertEqual(TVAppHome.PageAppearance.dark.label, "داكن")
        XCTAssertEqual(TVAppHome.FolderCardStyle.poster.label, "ملصق")
        XCTAssertEqual(TVAppHome.FolderCardStyle.smallLandscape.label, "أفقي صغير")
        XCTAssertEqual(TVAppHome.FolderCardStyle.featured.label, "مميز")

        XCTAssertEqual(CollectionTileShape.poster.label, "ملصق")
        XCTAssertEqual(CollectionTileShape.landscape.label, "أفقي")
        XCTAssertEqual(CollectionTileShape.square.label, "مربع")

        for (key, english) in [
            ("settings_assistant_title", "Settings Assistant"),
            ("settings_guides_title", "Guides"),
            ("tvos_layout_layout_subtitle_desktop", "Default and Compact follow the focused title with a hero above rows of posters. Poster Grid opens on a slideshow hero above a grid of posters. TV App opens on a full-screen hero above one row per catalog, like the Apple TV app. Desktop scrolls a slideshow hero away above one row per catalog, like the desktop app."),
            ("party_settings_description", "Join friends with a party code"),
        ] {
            let value = L10n.string(key, fallback: "")
            XCTAssertFalse(value.isEmpty, "ar.\(key) should not be empty")
            XCTAssertNotEqual(value, english, "ar.\(key) should be translated")
        }
    }
}
