import XCTest
@testable import NuvioTV

/// Use External Player For: which titles the External Player setting takes.
@MainActor
final class ExternalPlayerScopeTests: XCTestCase {
    private let suiteName = "ExternalPlayerScopeTests"
    private var settings: UserDefaults!

    override func setUp() async throws {
        settings = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settings.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        settings.removePersistentDomain(forName: suiteName)
    }

    private let movie = ExternalPlayerScopeTests.title(id: "tt0111161", type: "movie")
    private let series = ExternalPlayerScopeTests.title(id: "tt0903747", type: "series")
    private let channel = ExternalPlayerScopeTests.title(id: "iptv:1", type: "channel")

    private static func title(id: String, type: String) -> NuvioMeta {
        NuvioMeta(
            id: id, name: "Title", description: nil, posterUrl: nil, backgroundUrl: nil, logoUrl: nil,
            imdbId: nil, tmdbId: nil, type: type, year: nil, genres: nil,
            rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        )
    }

    private func player(_ meta: NuvioMeta, picked: ExternalPlayer? = nil) -> ExternalPlayer {
        ExternalPlayer.resolved(picked: picked, meta: meta, url: URL(string: "https://example.com/video.mkv"), settings: settings)
    }

    private func set(player: ExternalPlayer?, scope: String?) {
        settings.set(player?.rawValue, forKey: SettingsKey.externalPlayer)
        settings.set(scope, forKey: SettingsKey.externalPlayerScope)
    }

    func testUnsetOrUnknownScopeSendsEverythingToTheExternalPlayer() {
        for scope in [nil, "All Content", "Anime Only"] {
            set(player: .infuse, scope: scope)
            for meta in [movie, series, channel] { XCTAssertEqual(player(meta), .infuse) }
        }
    }

    func testMoviesOnlyKeepsSeriesAndLiveTVInTheBuiltInPlayer() {
        set(player: .infuse, scope: "Movies Only")
        XCTAssertEqual(player(movie), .infuse)
        XCTAssertEqual(player(series), .builtIn)
        XCTAssertEqual(player(channel), .builtIn)
    }

    func testSeriesOnlyKeepsMoviesAndLiveTVInTheBuiltInPlayer() {
        set(player: .infuse, scope: "Series Only")
        XCTAssertEqual(player(movie), .builtIn)
        XCTAssertEqual(player(series), .infuse)
        XCTAssertEqual(player(channel), .builtIn)
    }

    func testAPlayerPickedForAStreamWinsOverTheScope() {
        set(player: .infuse, scope: "Movies Only")
        XCTAssertEqual(player(series, picked: .vlc), .vlc)
        XCTAssertEqual(player(movie, picked: .builtIn), .builtIn)
    }

    func testWithoutAnExternalPlayerEveryScopePlaysInTheBuiltInPlayer() {
        for scope in ExternalPlayerScope.settingsOptions {
            set(player: nil, scope: scope)
            for meta in [movie, series, channel] { XCTAssertEqual(player(meta), .builtIn) }
        }
    }

    func testStoredValuesStayEnglishAndSyncLikeTheExternalPlayer() {
        XCTAssertEqual(ExternalPlayerScope.settingsOptions, ["All Content", "Movies Only", "Series Only"])
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.externalPlayerScope))
        XCTAssertFalse(SettingsKey.deviceLocal.contains(SettingsKey.externalPlayerScope))
    }
}
