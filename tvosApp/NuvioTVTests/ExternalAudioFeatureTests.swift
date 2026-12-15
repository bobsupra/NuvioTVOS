@testable import AetherEngine
import AudioToolbox
import CoreMedia
import XCTest
@testable import NuvioTV

final class ExternalAudioFeatureTests: XCTestCase {

    func testPreferredTrackSelectorPicksDifferentLanguageMatchingPreference() {
        let tracks = [
            TrackInfo(id: 0, name: "English 5.1", codec: "eac3", language: "eng", channels: 6, bitrate: 0, isDefault: true),
            TrackInfo(id: 1, name: "Director Commentary", codec: "aac", language: "spa", channels: 2, bitrate: 0, isDefault: false, isCommentary: true),
            TrackInfo(id: 2, name: "Spanish Stereo", codec: "aac", language: "spa", channels: 2, bitrate: 0, isDefault: false),
            TrackInfo(id: 3, name: "French", codec: "ac3", language: "fra", channels: 6, bitrate: 0, isDefault: false),
        ]
        let primary = AudioTrack(id: "0", name: "English", language: "eng", isSelected: true, languageName: "English")

        let picked = ExternalAudioTrackSelector.preferredTrackID(
            in: tracks,
            primaryActiveTrack: primary,
            preferredLanguages: ["Spanish", "French"]
        )
        XCTAssertEqual(picked, 2, "must skip commentary and pick non-primary Spanish track")
    }

    func testPreferredTrackSelectorFallsBackToAnyDifferentLanguage() {
        let tracks = [
            TrackInfo(id: 10, name: "English", codec: "aac", language: "eng", channels: 2, bitrate: 0, isDefault: true),
            TrackInfo(id: 11, name: "Japanese", codec: "aac", language: "jpn", channels: 2, bitrate: 0, isDefault: false),
        ]
        let primary = AudioTrack(id: "0", name: "English", language: "eng", isSelected: true, languageName: "English")

        let picked = ExternalAudioTrackSelector.preferredTrackID(
            in: tracks,
            primaryActiveTrack: primary,
            preferredLanguages: ["German"]
        )
        XCTAssertEqual(picked, 11)
    }

    func testFormattingClampsAndFormatsOffsets() {
        XCTAssertEqual(ExternalAudioFormatting.clampedOffsetMs(200_000), 120_000)
        XCTAssertEqual(ExternalAudioFormatting.clampedOffsetMs(-200_000), -120_000)
        XCTAssertEqual(ExternalAudioFormatting.offsetLabel(seconds: 0.001), "0.00s")
        XCTAssertEqual(ExternalAudioFormatting.offsetLabel(seconds: 4.324), "+4.32s")
        XCTAssertEqual(ExternalAudioFormatting.offsetLabel(seconds: -12.75), "-12.75s")
    }

    func testSecondaryAudioSettingsKeysAndPreferences() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.secondaryAudioLanguage))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.prioritizeSecondaryAudioLanguage))

        let suiteName = "ExternalAudioFeatureTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(SubtitleLanguagePreferences.prioritizeSecondaryAudioLanguageEnabled(defaults: defaults))
        defaults.set(false, forKey: SettingsKey.prioritizeSecondaryAudioLanguage)
        XCTAssertFalse(SubtitleLanguagePreferences.prioritizeSecondaryAudioLanguageEnabled(defaults: defaults))

        let animeMeta = NuvioMeta(
            id: "ttAnime99",
            name: "Anime Test",
            type: "series",
            genres: ["Anime"],
            language: "ja"
        )
        defaults.set("Original", forKey: SettingsKey.audioLanguage)
        XCTAssertEqual(
            SubtitleLanguagePreferences.preferredSecondaryAudioLanguage(meta: animeMeta, defaults: defaults),
            "Japanese"
        )

        defaults.set("German", forKey: SettingsKey.audioLanguage)
        XCTAssertEqual(
            SubtitleLanguagePreferences.preferredSecondaryAudioLanguage(meta: animeMeta, defaults: defaults),
            "German"
        )

        defaults.set("Spanish", forKey: SettingsKey.secondaryAudioLanguage)
        XCTAssertEqual(
            SubtitleLanguagePreferences.preferredSecondaryAudioLanguage(meta: animeMeta, defaults: defaults),
            "Spanish"
        )

        defaults.set(SubtitleLanguagePreferences.secondaryAudioDefaultOption, forKey: SettingsKey.secondaryAudioLanguage)
        XCTAssertEqual(
            SubtitleLanguagePreferences.preferredSecondaryAudioLanguage(meta: animeMeta, defaults: defaults),
            "German"
        )
    }

    func testSourceRankerPromotesFlagsAndSceneLanguageTagsOver4KQuality() {
        let remux4K = NuvioStream(
            url: "https://cdn.example/remux4k.mkv",
            name: "2160p Remux DV Atmos",
            description: "English 4K BluRay Remux 60 GB",
            addonName: "Torrentio",
            filename: "Movie.2024.2160p.UHD.BluRay.REMUX.TrueHD.Atmos.mkv"
        )
        let web1080Multi = NuvioStream(
            url: "https://cdn.example/multi.mkv",
            name: "1080p MULTI WEB-DL",
            description: "Multi-Audio 1080p",
            addonName: "Torrentio",
            filename: "Movie.2024.MULTI.1080p.WEB-DL.DDP5.1.mkv"
        )
        let flag1080German = NuvioStream(
            url: "https://cdn.example/deflag.mkv",
            name: "1080p WEB-DL",
            description: "🇬🇧 / 🇩🇪 / 🇫🇷",
            addonName: "Comet",
            filename: "Movie.2024.1080p.WEB-DL.mkv"
        )
        let tag720German = NuvioStream(
            url: "https://cdn.example/gedl.mkv",
            name: "720p BluRay",
            description: "Torrentio | 4.2 GB",
            addonName: "Torrentio",
            filename: "Movie.2024.GERMAN.DL.720p.BluRay.x264.mkv"
        )
        let bracketDE = NuvioStream(
            url: "https://cdn.example/bracketde.mkv",
            name: "1080p [DE] WEB-DL",
            description: "Audio: EN, DE",
            addonName: "MediaFusion"
        )

        let ranked = ExternalAudioSourceRanker.rank(
            [remux4K, web1080Multi, flag1080German, tag720German, bracketDE],
            preferredLanguage: "German",
            prioritizeLanguage: true
        )

        XCTAssertEqual(ranked.exactMatchCount, 3)
        XCTAssertEqual(ranked.multiMatchCount, 1)
        XCTAssertEqual(
            ranked.streams.map(\.id),
            [flag1080German.id, tag720German.id, bracketDE.id, web1080Multi.id, remux4K.id]
        )

        let qualityOrder = ExternalAudioSourceRanker.rank(
            [remux4K, web1080Multi, flag1080German, tag720German, bracketDE],
            preferredLanguage: "German",
            prioritizeLanguage: false
        )
        XCTAssertEqual(
            qualityOrder.streams.map(\.id),
            [remux4K.id, web1080Multi.id, flag1080German.id, tag720German.id, bracketDE.id]
        )
    }

    func testSourceRankerSupportsFrenchSpanishPortugueseAndPolishTags() {
        let vff = NuvioStream(url: "https://cdn.example/vff.mkv", name: "1080p VFF", description: nil, addonName: "A")
        let frFlag = NuvioStream(url: "https://cdn.example/frflag.mkv", name: "720p", description: "🇫🇷 TrueFrench", addonName: "A")
        let frPipe = NuvioStream(url: "https://cdn.example/frpipe.mkv", name: "1080p | FR | WEB-DL", description: nil, addonName: "A")
        let castellano = NuvioStream(url: "https://cdn.example/es.mkv", name: "1080p Castellano", description: "🇪🇸", addonName: "A")
        let dublado = NuvioStream(url: "https://cdn.example/pt.mkv", name: "1080p Dublado 🇧🇷", description: nil, addonName: "A")
        let lektor = NuvioStream(url: "https://cdn.example/pl.mkv", name: "1080p Lektor PL", description: "🇵🇱", addonName: "A")

        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: vff, preferredLanguage: "French"), .exact)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: frFlag, preferredLanguage: "French"), .exact)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: frPipe, preferredLanguage: "French"), .exact)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: castellano, preferredLanguage: "Spanish"), .exact)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: dublado, preferredLanguage: "Portuguese"), .exact)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: dublado, preferredLanguage: "Portuguese (Brazil)"), .exact)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: dublado, preferredLanguage: "Portuguese (Portugal)"), .other)
        let ptPT = NuvioStream(url: "https://cdn.example/ptpt.mkv", name: "1080p PT-PT", description: "🇵🇹", addonName: "A")
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: ptPT, preferredLanguage: "Portuguese (Portugal)"), .exact)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: ptPT, preferredLanguage: "Portuguese (Brazil)"), .other)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: lektor, preferredLanguage: "Polish"), .exact)
    }

    func testSourceRankerIgnoresSubtitleTagsAndTitleFalsePositives() {
        let webDL = NuvioStream(
            url: "https://cdn.example/webdl.mkv",
            name: "2160p WEB-DL",
            description: "English HEVC",
            addonName: "A",
            filename: "Hotel.Spa.2024.2160p.WEB-DL.DDP5.1.mkv"
        )
        let danTitle = NuvioStream(
            url: "https://cdn.example/dan.mkv",
            name: "1080p",
            description: nil,
            addonName: "A",
            filename: "Dan.in.Real.Life.2007.1080p.BluRay.mkv"
        )
        let italianTitle = NuvioStream(
            url: "https://cdn.example/it.mkv",
            name: "1080p",
            description: nil,
            addonName: "A",
            filename: "It.2017.1080p.WEB-DL.mkv"
        )
        let spanishTitleArticle = NuvioStream(
            url: "https://cdn.example/dearticle.mkv",
            name: "1080p",
            description: nil,
            addonName: "A",
            filename: "La.Casa.de.Papel.S01E01.1080p.WEB-DL.mkv"
        )
        let noCountry = NuvioStream(
            url: "https://cdn.example/nocountry.mkv",
            name: "1080p",
            description: nil,
            addonName: "A",
            filename: "No.Country.for.Old.Men.2007.1080p.mkv"
        )
        let germanSubOnly = NuvioStream(
            url: "https://cdn.example/gersub.mkv",
            name: "1080p WEB-DL",
            description: "Audio: English\nSubtitles: German\n💬 🇩🇪",
            addonName: "A",
            filename: "Movie.2024.GER.SUB.1080p.WEB-DL.mkv"
        )
        let vostfr = NuvioStream(
            url: "https://cdn.example/vostfr.mkv",
            name: "1080p VOSTFR SUBFRENCH",
            description: "💬 🇫🇷",
            addonName: "A"
        )

        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: webDL, preferredLanguage: "Spanish"), .other)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: danTitle, preferredLanguage: "Danish"), .other)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: italianTitle, preferredLanguage: "Italian"), .other)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: spanishTitleArticle, preferredLanguage: "German"), .other)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: noCountry, preferredLanguage: "Norwegian"), .other)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: germanSubOnly, preferredLanguage: "German"), .other)
        XCTAssertEqual(ExternalAudioSourceRanker.matchTier(for: vostfr, preferredLanguage: "French"), .other)
    }

    func testSourceRankerNeverPromotesUnavailableStreamsAbovePlayable() {
        let normalPlayable = NuvioStream(
            url: "https://cdn.example/normal.mkv",
            name: "1080p English",
            description: nil,
            addonName: "A"
        )
        let lockedGerman = NuvioStream(
            url: "https://cdn.example/locked.mkv",
            name: "🔒 Locked\n1080p German WEB-DL",
            description: "🇩🇪",
            addonName: "A"
        )
        let infoGerman = NuvioStream(
            url: nil,
            name: "German Notice",
            description: "🇩🇪",
            addonName: "A",
            notPlayable: true
        )

        let ranked = ExternalAudioSourceRanker.rank(
            [lockedGerman, normalPlayable, infoGerman],
            preferredLanguage: "German",
            prioritizeLanguage: true
        )

        XCTAssertEqual(ranked.exactMatchCount, 0)
        XCTAssertEqual(ranked.streams.first?.id, normalPlayable.id)
    }

    func testRemoteHLSAudioTracksSurfacesMultipleAudibleOptionsAndEnrichesSelected() throws {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatEnhancedAC3,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1536,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 6,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        XCTAssertEqual(status, noErr)
        let desc = try XCTUnwrap(formatDesc)
        let reading = try XCTUnwrap(
            RemoteHLSStreamDescription.audioReading(from: desc, isEnabled: true, language: "spa")
        )
        let snapshot = RemoteHLSStreamDescription.AudioSnapshot(
            readings: [reading],
            audibleOptions: [
                .init(displayName: "English", extendedLanguageTag: "en", isDefault: true, playlistName: "en", isSelected: false),
                .init(displayName: "Spanish", extendedLanguageTag: "es", isDefault: false, playlistName: "Español (5.1)", isSelected: true),
                .init(displayName: "French", extendedLanguageTag: "fr", isDefault: false, playlistName: nil, isSelected: false),
            ]
        )

        let (tracks, activeID) = RemoteHLSStreamDescription.audioTracks(from: snapshot)
        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(tracks.map(\.id), [
            RemoteHLSStreamDescription.audioTrackIDBase,
            RemoteHLSStreamDescription.audioTrackIDBase + 1,
            RemoteHLSStreamDescription.audioTrackIDBase + 2,
        ])
        XCTAssertEqual(activeID, RemoteHLSStreamDescription.audioTrackIDBase + 1)
        XCTAssertEqual(tracks[0].name, "English")
        XCTAssertEqual(tracks[0].language, "en")
        XCTAssertEqual(tracks[1].name, "Español (5.1)")
        XCTAssertEqual(tracks[1].codec, "eac3")
        XCTAssertEqual(tracks[1].channels, 6)
        XCTAssertEqual(tracks[2].name, "French")
        XCTAssertEqual(RemoteHLSStreamDescription.audioOrdinal(forTrackID: RemoteHLSStreamDescription.audioTrackIDBase + 2), 2)
        XCTAssertNil(RemoteHLSStreamDescription.audioOrdinal(forTrackID: 0))
    }

    @MainActor
    func testSetExternalAudioRefusesRemoteBypassRoute() async throws {
        let engine = try AetherEngine()
        engine._testSetLiveRoute(isLive: false, route: .remoteBypass)
        let source = ExternalAudioSource(url: URL(string: "https://example.com/dub.mkv")!)
        do {
            try await engine.setExternalAudio(source)
            XCTFail("Expected setExternalAudio to throw externalAudioIsNativeOnly on remoteBypass")
        } catch let error as AetherEngineError {
            guard case .sessionNotReloadable(.externalAudioIsNativeOnly) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }
}
