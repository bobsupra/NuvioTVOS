import XCTest
@testable import NuvioTV

final class CatalogQualityBadgesTests: XCTestCase {
    private func makeStream(
        name: String? = nil,
        description: String? = nil,
        filename: String? = nil,
        isNotPlayable: Bool = false
    ) -> NuvioStream {
        NuvioStream(
            url: "https://example.com/video.mkv",
            name: name,
            description: description,
            addonName: "TestAddon",
            filename: filename,
            notPlayable: isNotPlayable ? true : nil
        )
    }

    func testPrioritySelectsHighestResolutionAndSourceWithoutDuplicates() {
        let streams = [
            makeStream(name: "Addon", filename: "Movie.2025.720p.WEBRip.x264.mkv"),
            makeStream(name: "Addon", filename: "Movie.2025.1080p.WEB-DL.DDP5.1.mkv"),
            makeStream(name: "Addon", filename: "Movie.2025.1080p.BluRay.x264.mkv"),
            makeStream(name: "Addon", filename: "Movie.2025.2160p.WEB-DL.HDR10.mkv"),
            makeStream(name: "Addon", filename: "Movie.2025.2160p.UHD.BluRay.REMUX.DV.mkv")
        ]

        let summary = CatalogQualityParser.summary(from: streams)
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.resolution, .fourK)
        XCTAssertEqual(summary?.source, .bluRay)
        XCTAssertEqual(summary?.isSourceVerified, true)
        XCTAssertEqual(summary?.hasHDR, true)
        XCTAssertEqual(summary?.heroTokens, ["4K", "BLU-RAY", "HDR"])
    }

    func testHDSAndDigitalLabelsWhenOnlyLowerTiersExist() {
        let streams = [
            makeStream(name: "Addon", filename: "Show.S01E01.1080p.WEB-DL.H264.mkv"),
            makeStream(name: "Addon", filename: "Show.S01E01.720p.WEBRip.mkv")
        ]

        let summary = CatalogQualityParser.summary(from: streams)
        XCTAssertEqual(summary?.resolution, .hd)
        XCTAssertEqual(summary?.source, .digital)
        XCTAssertEqual(summary?.isSourceVerified, true)
        XCTAssertEqual(summary?.hasHDR, false)
        XCTAssertEqual(summary?.heroTokens, ["HD", "DIGITAL"])
    }

    func testIgnoresTicketUnplayableAndCamStreams() {
        let streams = [
            makeStream(name: "4K Remux", filename: "Movie.2025.2160p.BluRay.REMUX.mkv", isNotPlayable: true),
            makeStream(name: "Addon", filename: "Movie.2025.1080p.CAM.x264.mkv"),
            makeStream(name: "Addon", filename: "Movie.2025.720p.TS.x264.mkv"),
            makeStream(name: "🎫 Download ticket", description: "Please wait")
        ]

        XCTAssertNil(CatalogQualityParser.summary(from: streams))
    }

    func testKeepsValidBluRayStreamWithoutExplicitResolution() {
        let streams = [
            makeStream(name: "Addon", filename: "Classic.1999.BluRay.x264-GRP.mkv")
        ]

        let summary = CatalogQualityParser.summary(from: streams)
        XCTAssertEqual(summary?.resolution, nil)
        XCTAssertEqual(summary?.source, .bluRay)
        XCTAssertEqual(summary?.isSourceVerified, true)
        XCTAssertEqual(summary?.heroTokens, ["BLU-RAY"])
    }

    func testMetadataFallbackInfersExplicitTitleResolutionAndHidesUnverifiedSources() {
        let fourKMeta = NuvioMeta(
            id: "tt1000001",
            name: "Example Film [4K]",
            description: "Shot in digital 4K with HDR.",
            tmdbId: 42,
            type: "movie"
        )
        let availability = CatalogReleaseAvailability(hasReleasedPhysical: true, hasReleasedDigital: true)

        let summary = CatalogQualityParser.metadataFallback(for: fourKMeta, releaseAvailability: availability)
        XCTAssertEqual(summary?.resolution, .fourK)
        XCTAssertEqual(summary?.source, .bluRay)
        XCTAssertEqual(summary?.isSourceVerified, false)
        XCTAssertEqual(summary?.heroTokens, ["4K"])

        // Prose in description must not trigger false-positive 4K/HD badges.
        let plainMeta = NuvioMeta(
            id: "tt1000002",
            name: "Ordinary Drama",
            description: "Restored in 4K Ultra HD for Blu-ray.",
            tmdbId: 43,
            type: "movie"
        )
        XCTAssertNil(CatalogQualityParser.metadataFallback(for: plainMeta, releaseAvailability: nil))

        // Live channels must not produce metadata fallback badges.
        let liveMeta = NuvioMeta(id: "live:news", name: "News Channel [HD]", type: "tv")
        XCTAssertNil(CatalogQualityParser.metadataFallback(for: liveMeta, releaseAvailability: availability))
    }

    func testVerifiedDigitalBeatsUnverifiedBluRayWhenMerging() {
        let unverified = CatalogQualitySummary(resolution: .hd, source: .bluRay, isSourceVerified: false)
        let verified = CatalogQualitySummary(resolution: .hd, source: .digital, isSourceVerified: true)

        let merged = unverified.merging(verified)
        XCTAssertEqual(merged.source, .digital)
        XCTAssertEqual(merged.isSourceVerified, true)
        XCTAssertEqual(merged.heroTokens, ["HD", "DIGITAL"])

        let reversed = verified.merging(unverified)
        XCTAssertEqual(reversed.source, .digital)
        XCTAssertEqual(reversed.isSourceVerified, true)
    }

    func testPlexDetailsParsingCombinesResolutionAndFilename() {
        let details = PlexFileDetails(videoResolution: "4k", fileName: "Dune.2021.BluRay.REMUX.DV.mkv")
        let summary = CatalogQualityParser.summary(fromPlexDetails: details)
        XCTAssertEqual(summary?.resolution, .fourK)
        XCTAssertEqual(summary?.source, .bluRay)
        XCTAssertEqual(summary?.isSourceVerified, true)
        XCTAssertEqual(summary?.hasHDR, true)
        XCTAssertEqual(summary?.heroTokens, ["4K", "BLU-RAY", "HDR"])
    }

    @MainActor
    func testStoreScopesProfilesResolvesAliasesAndFallsBackWithoutStreams() {
        let store = CatalogQualityBadgeStore(persistToDisk: false, observeNotifications: false)
        let meta = NuvioMeta(id: "tmdb:9001", name: "Alias Movie [HD]", imdbId: "tt9000001", tmdbId: 9001, type: "movie")

        // Before streams load, falls back to explicit title metadata.
        XCTAssertEqual(store.summary(for: meta, profileID: "profile-a")?.heroTokens, ["HD"])

        // Unverified release availability does not expose BD/Digital badges.
        store.recordReleaseAvailability(
            CatalogReleaseAvailability(hasReleasedPhysical: true, hasReleasedDigital: true),
            forTmdbId: 9001
        )
        XCTAssertEqual(store.summary(for: meta, profileID: "profile-a")?.heroTokens, ["HD"])

        // Recording streams for an episode updates the parent series / IMDb alias for that profile only.
        let group = AddonStreamGroup(
            addonId: "test.addon",
            displayName: "Test",
            streams: [makeStream(name: "Test", filename: "Alias.Movie.2160p.WEB-DL.HDR.mkv")],
            isLoading: false
        )
        store.recordStreams([group], videoId: "tt9000001:1:1", tmdbIDHint: 9001, profileID: "profile-a")

        XCTAssertEqual(store.summary(for: meta, profileID: "profile-a")?.heroTokens, ["4K", "DIGITAL", "HDR"])
        // Profile B stays isolated from Profile A's addon stream results.
        XCTAssertEqual(store.summary(for: meta, profileID: "profile-b")?.heroTokens, ["HD"])
    }

    func testSettingDefaultsToDisabledInCardAppearance() {
        let suiteName = "nuvio.test.catalogQualityBadges.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(CardAppearance.stored(in: defaults).catalogQualityBadges)
        defaults.set(true, forKey: SettingsKey.catalogQualityBadges)
        XCTAssertTrue(CardAppearance.stored(in: defaults).catalogQualityBadges)
    }
}
