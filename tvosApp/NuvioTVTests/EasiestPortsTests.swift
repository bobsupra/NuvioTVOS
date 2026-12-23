import Foundation
import XCTest
@testable import NuvioTV

final class EasiestPortsTests: XCTestCase {

    // MARK: - LocalSettingsBackup

    func testLocalSettingsBackupRoundTripsAndExcludesSecrets() throws {
        let sourceSuite = "EasiestPortsTests.backup.src.\(UUID().uuidString)"
        let targetSuite = "EasiestPortsTests.backup.dst.\(UUID().uuidString)"
        let source = UserDefaults(suiteName: sourceSuite)!
        let target = UserDefaults(suiteName: targetSuite)!
        defer {
            source.removePersistentDomain(forName: sourceSuite)
            target.removePersistentDomain(forName: targetSuite)
        }

        source.set(true, forKey: SettingsKey.essentialModeEnabled)
        source.set("emerald", forKey: SettingsKey.theme)
        source.set(12, forKey: SettingsKey.gridRows)
        source.set("super-secret-key", forKey: SettingsKey.debridApiKey)
        source.set("secret-token", forKey: SettingsKey.mdbListApiKey)

        let data = try LocalSettingsBackup.encode(
            from: source,
            keys: [
                SettingsKey.essentialModeEnabled,
                SettingsKey.theme,
                SettingsKey.gridRows,
                SettingsKey.debridApiKey,
                SettingsKey.mdbListApiKey,
            ],
            appVersion: "3.5.9"
        )

        let decoded = try LocalSettingsBackup.decode(from: data)
        XCTAssertEqual(decoded.format, LocalSettingsBackup.formatIdentifier)
        XCTAssertEqual(decoded.version, LocalSettingsBackup.currentVersion)
        XCTAssertEqual(decoded.summary().settingCount, 3)
        XCTAssertNil(decoded.values[SettingsKey.debridApiKey])
        XCTAssertNil(decoded.values[SettingsKey.mdbListApiKey])

        let result = decoded.apply(
            to: target,
            allowedKeys: Set([
                SettingsKey.essentialModeEnabled,
                SettingsKey.theme,
                SettingsKey.gridRows,
                SettingsKey.debridApiKey,
            ])
        )
        XCTAssertEqual(result.appliedCount, 3)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertTrue(target.bool(forKey: SettingsKey.essentialModeEnabled))
        XCTAssertEqual(target.string(forKey: SettingsKey.theme), "emerald")
        XCTAssertEqual(target.integer(forKey: SettingsKey.gridRows), 12)
        XCTAssertNil(target.string(forKey: SettingsKey.debridApiKey))
    }

    func testLocalSettingsBackupRejectsUnsupportedFormatOrVersion() {
        let badFormat = Data(#"{"format":"other","version":1,"exportedAt":"2026-12-19T00:00:00Z","values":{}}"#.utf8)
        XCTAssertThrowsError(try LocalSettingsBackup.decode(from: badFormat)) { error in
            XCTAssertEqual(error as? LocalSettingsBackup.BackupError, .unsupportedFormat("other"))
        }

        let badVersion = Data(#"{"format":"nuvio.tvos.settings-backup","version":99,"exportedAt":"2026-12-19T00:00:00Z","values":{}}"#.utf8)
        XCTAssertThrowsError(try LocalSettingsBackup.decode(from: badVersion)) { error in
            XCTAssertEqual(error as? LocalSettingsBackup.BackupError, .unsupportedVersion(99))
        }
    }

    func testLocalSettingsBackupRoundTripsHomeCatalogOrder() throws {
        let sourceID = "easiest-backup-src-\(UUID().uuidString)"
        let targetID = "easiest-backup-dst-\(UUID().uuidString)"
        let sourceSuite = "nuvio.tv.profile.settings.\(sourceID)"
        let targetSuite = "nuvio.tv.profile.settings.\(targetID)"
        let source = UserDefaults(suiteName: sourceSuite)!
        let target = UserDefaults(suiteName: targetSuite)!
        source.set(sourceID, forKey: "nuvio.tv.profile.settings.profileID")
        target.set(targetID, forKey: "nuvio.tv.profile.settings.profileID")
        defer {
            HomeCatalogPayloadStore.removeAll(in: source, profileID: sourceID)
            HomeCatalogPayloadStore.removeAll(in: target, profileID: targetID)
            source.removePersistentDomain(forName: sourceSuite)
            target.removePersistentDomain(forName: targetSuite)
        }

        let orderData = try JSONEncoder().encode(["example.addon_series_two", "example.addon_movie_one"])
        XCTAssertTrue(HomeCatalogPayloadStore.write(orderData, forKey: SettingsKey.homeCatalogOrder, in: source))

        let encoded = try LocalSettingsBackup.encode(from: source, appVersion: "3.6.0")
        let decoded = try LocalSettingsBackup.decode(from: encoded)
        XCTAssertNotNil(decoded.values[SettingsKey.homeCatalogOrder])

        let result = decoded.apply(to: target)
        XCTAssertGreaterThanOrEqual(result.appliedCount, 1)
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder, in: target),
            orderData
        )
        XCTAssertNil(target.data(forKey: SettingsKey.homeCatalogOrder))
    }

    // MARK: - UsenetFallbackSession

    private func makeUsenetStream(_ id: String, nzb: String? = nil) -> NuvioStream {
        let nzbURL = URL(string: nzb ?? "https://indexer.example/get?id=\(id)")!
        let spec = UsenetStreamSpec(nzbURL: nzbURL)
        return NuvioStream(
            url: spec.url.absoluteString,
            name: "Usenet \(id)",
            description: id,
            addonName: "NZB",
            subtitles: [],
            addonLogoURL: nil,
            infoHash: nil,
            fileIdx: nil,
            sources: [],
            filename: "\(id).mkv",
            videoSize: nil,
            bingeGroup: nil,
            isCached: nil,
            httpHeaders: nil,
            releaseInfo: nil
        )
    }

    private func makeHttpStream(_ id: String) -> NuvioStream {
        NuvioStream(
            url: "https://cdn.example/\(id).mp4",
            name: "HTTP \(id)",
            description: id,
            addonName: "HTTP",
            subtitles: [],
            addonLogoURL: nil,
            infoHash: nil,
            fileIdx: nil,
            sources: [],
            filename: "\(id).mp4",
            videoSize: nil,
            bingeGroup: nil,
            isCached: nil,
            httpHeaders: nil,
            releaseInfo: nil
        )
    }

    func testUsenetFallbackSkipsNonUsenetDuplicatesAndUnplayable() {
        let s1 = makeUsenetStream("1")
        let http = makeHttpStream("http")
        let dup = makeUsenetStream("1-dup", nzb: "https://indexer.example/get?id=1")
        let bad = makeUsenetStream("bad")
        let s2 = makeUsenetStream("2")
        let s3 = makeUsenetStream("3")

        var enabled = true
        let session = UsenetFallbackSession(
            selected: s1,
            orderedStreams: [s1, http, dup, bad, s2, s3],
            maxAttempts: 5,
            isEnabled: { enabled },
            isUnplayable: { $0.url == bad.url }
        )

        XCTAssertTrue(session.enabled)
        XCTAssertEqual(session.next()?.url, s2.url)
        XCTAssertEqual(session.next()?.url, s3.url)
        XCTAssertNil(session.next())

        // Turning off stops further fallback immediately
        let session2 = UsenetFallbackSession(
            selected: s1,
            orderedStreams: [s1, s2],
            isEnabled: { enabled }
        )
        enabled = false
        XCTAssertFalse(session2.enabled)
        XCTAssertNil(session2.next())
    }

    func testUsenetFallbackBindsToResolvedURLAndRespectsBudget() {
        let s1 = makeUsenetStream("1")
        let s2 = makeUsenetStream("2")
        let session = UsenetFallbackSession(
            selected: s1,
            orderedStreams: [s1, s2],
            isEnabled: { true }
        )

        session.markResolved(stream: s1, playbackURL: "http://127.0.0.1:9000/stream/1")
        XCTAssertTrue(session.canFallback(from: "http://127.0.0.1:9000/stream/1"))
        XCTAssertFalse(session.canFallback(from: "https://cdn.example/other.mp4"))

        session.recordPreparationDuration(start: 0, end: 120)
        XCTAssertTrue(session.isBudgetExhausted)
        XCTAssertFalse(session.canAdvance)
        XCTAssertNil(session.next())
    }

    func testUsenetFallbackStopsOnEngineFailureAndIgnoresNonUsenetSelection() {
        let http = makeHttpStream("1")
        let u1 = makeUsenetStream("1")
        let u2 = makeUsenetStream("2")

        let nonUsenet = UsenetFallbackSession(selected: http, orderedStreams: [http, u1], isEnabled: { true })
        XCTAssertFalse(nonUsenet.enabled)
        XCTAssertNil(nonUsenet.next())

        let engineFail = UsenetFallbackSession(selected: u1, orderedStreams: [u1, u2], isEnabled: { true })
        engineFail.recordFailure(stream: u1, message: "disk full", scope: .engine)
        XCTAssertFalse(engineFail.canAdvance)
        XCTAssertNil(engineFail.next())
    }

    // MARK: - DebridStreamTemplateEngine

    func testDebridTemplateEngineRendersPlaceholdersTransformsAndConditionals() {
        let values: [String: Any?] = [
            "stream.title": "dune part two",
            "stream.resolution": "4K",
            "stream.visualTags": ["DV", "HDR10+"],
            "stream.size": Int64(21_474_836_480),
            "service.cached": true,
            "service.shortName": "RD",
        ]

        XCTAssertEqual(
            DebridStreamTemplateEngine.render(
                "{service.cached[⚡||⏳]} {stream.resolution} {service.shortName} • {stream.title::title}",
                values: values
            ),
            "⚡ 4K RD • Dune Part Two"
        )

        XCTAssertEqual(
            DebridStreamTemplateEngine.render(
                "{stream.visualTags::join(\" · \")} • {stream.size::bytes}",
                values: values
            ),
            "DV · HDR10+ • 20.00 GB"
        )

        XCTAssertEqual(
            DebridStreamTemplateEngine.render(
                "{stream.size::>10000000000[Large||Small]}",
                values: values
            ),
            "Large"
        )

        XCTAssertEqual(
            DebridStreamTemplateEngine.render(
                "{stream.resolution::=1080p[HD||UHD]}",
                values: values
            ),
            "UHD"
        )
    }

    // MARK: - PhoneSetupWebServer Routing

    func testPhoneSetupWebServerRoutesRequireExactToken() {
        let token = "abc123token"
        XCTAssertEqual(PhoneSetupWebServer.route(method: "GET", path: "/wrong/", token: token), .notFound)
        XCTAssertEqual(PhoneSetupWebServer.route(method: "GET", path: "/\(token)/", token: token), .page)
        XCTAssertEqual(PhoneSetupWebServer.route(method: "GET", path: "/\(token)/backup.json", token: token), .exportBackup)
        XCTAssertEqual(PhoneSetupWebServer.route(method: "POST", path: "/\(token)/backup", token: token), .importBackup)
        XCTAssertEqual(PhoneSetupWebServer.route(method: "GET", path: "/\(token)/addons", token: token), .listAddons)
        XCTAssertEqual(PhoneSetupWebServer.route(method: "POST", path: "/\(token)/addons", token: token), .addAddon)
        XCTAssertEqual(PhoneSetupWebServer.route(method: "GET", path: "/\(token)/templates", token: token), .getTemplates)
        XCTAssertEqual(PhoneSetupWebServer.route(method: "POST", path: "/\(token)/templates", token: token), .saveTemplates)
    }
}
