import CryptoKit
import XCTest
@testable import NuvioTV

@MainActor
final class PhoneNoticesTests: XCTestCase {
    /// The worked example of RFC 8291, section 5.
    private let phoneKey = "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
    private let secret = "BTBZMqHH6r4Tts7J_aSIgg"

    func testAMessageIsSealedAsTheStandardSays() throws {
        let own = try P256.KeyAgreement.PrivateKey(rawRepresentation: XCTUnwrap(WebPush.data("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")))
        let sealed = try WebPush.sealed(
            Data("When I grow up, I want to be a watermelon".utf8), key: XCTUnwrap(WebPush.data(phoneKey)), secret: XCTUnwrap(WebPush.data(secret)),
            own: own, salt: XCTUnwrap(WebPush.data("DGv6ra1nlYgDCS1FRnbzlw"))
        )
        XCTAssertEqual(WebPush.text(sealed), "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN")
    }

    func testTheRequestIsSignedForItsServer() throws {
        let own = P256.Signing.PrivateKey(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = try WebPush.request(Data("{}".utf8), to: XCTUnwrap(URL(string: "https://web.push.apple.com/abc")), key: phoneKey, secret: secret, signedBy: own, now: now)
        let header = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
        let parts = try XCTUnwrap(header.dropFirst("vapid t=".count).components(separatedBy: ", k=").first).components(separatedBy: ".")
        XCTAssertEqual(parts.count, 3)
        let claims = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(WebPush.data(parts[1]))) as? [String: Any])
        XCTAssertEqual(claims["aud"] as? String, "https://web.push.apple.com")
        XCTAssertEqual(claims["exp"] as? Int, 1_800_043_200)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: XCTUnwrap(WebPush.data(parts[2])))
        XCTAssertTrue(own.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Encoding"), "aes128gcm")
    }

    private func said(_ endpoint: String = "https://web.push.apple.com/abc", downloads: Bool = true, episodes: Bool = false) -> [String: Any] {
        ["endpoint": endpoint, "p256dh": phoneKey, "auth": secret, "downloads": downloads, "episodes": episodes]
    }

    func testOnlyAddressesOfApplesServerAreTaken() {
        XCTAssertNotNil(PhoneNotices.phone(said(), id: "aaaaaa11", home: ""))
        for endpoint in ["http://web.push.apple.com/abc", "https://example.com/abc", "https://push.apple.com.example.com/abc", ""] {
            XCTAssertNil(PhoneNotices.phone(said(endpoint), id: "aaaaaa11", home: ""), endpoint)
        }
        XCTAssertNil(PhoneNotices.phone(said(), id: "not a mark", home: ""))
        XCTAssertNil(PhoneNotices.phone(said(downloads: false), id: "aaaaaa11", home: ""), "nothing is wanted")
        XCTAssertEqual(PhoneNotices.phone(said(), id: "aaaaaa11", home: "")?.names, true)
    }

    func testPhonesAreKeptUntilTheyWantNothing() throws {
        let name = "PhoneNoticesTests", store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        store.removePersistentDomain(forName: name)
        let notices = PhoneNotices(store: store)
        XCTAssertTrue(notices.keep(said(), of: "aaaaaa11", home: "a=1"))
        XCTAssertFalse(notices.keep(said(episodes: true), of: "aaaaaa11", home: "a=1"), "known already")
        XCTAssertTrue(notices.keep(said(), of: "bbbbbb22", home: "a=1"))
        XCTAssertEqual(PhoneNotices(store: store).phones.map(\.id), ["aaaaaa11", "bbbbbb22"])
        XCTAssertEqual(PhoneNotices(store: store).phones.first?.episodes, true)
        notices.keep([:], of: "aaaaaa11", home: "")
        XCTAssertEqual(PhoneNotices(store: store).phones.map(\.id), ["bbbbbb22"])
        notices.forget()
        XCTAssertTrue(PhoneNotices(store: store).phones.isEmpty)
    }

    func testAPhoneKeptBeforeTheListOfDownloadsIsStillKnown() throws {
        let name = "PhoneNoticesTests.older", store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let older = """
        [{"id": "aaaaaa11", "endpoint": "https://web.push.apple.com/abc", "key": "\(phoneKey)", "secret": "\(secret)", "downloads": true, "episodes": false, "names": true, "home": ""}]
        """
        store.set(Data(older.utf8), forKey: "nuvio.tv.phoneRemote.notices")
        let notices = PhoneNotices(store: store)
        XCTAssertEqual(notices.phones.map(\.id), ["aaaaaa11"])
        XCTAssertNil(notices.phones.first?.list)
        notices.keep(said().merging(["list": true]) { $1 }, of: "aaaaaa11", home: "")
        XCTAssertEqual(PhoneNotices(store: store).phones.first?.list, true)
    }

    private func episode(_ number: Int, on day: CalendarDay, at time: Date? = nil, kind: CalendarMediaKind = .series) -> CalendarEntry {
        var entry = CalendarEntry(
            itemId: "tt1", kind: kind, tmdbId: 1, title: "Example Show", date: day, releaseKind: kind == .series ? .episode : .digital,
            seasonNumber: 1, episodeNumber: number
        )
        entry.airTime = time
        return entry
    }

    func testOnlyNewEpisodesNotToldAboutAreAskedFor() {
        let now = Date(), today = CalendarDay(date: now)
        let old = episode(1, on: today.adding(days: -NewEpisodeWatch.days - 1)), told = episode(2, on: today.adding(days: -3))
        let new = episode(3, on: today.adding(days: -2)), out = episode(4, on: today, at: now.addingTimeInterval(-60))
        let later = episode(5, on: today, at: now.addingTimeInterval(3600)), tomorrow = episode(6, on: today.adding(days: 1))
        let film = episode(7, on: today.adding(days: -1), kind: .movie)
        let due = NewEpisodeWatch.due(
            [old, told, new, out, later, tomorrow, film], today: today, now: now, told: .init(isStarted: true, episodes: [told.id: now])
        )
        XCTAssertEqual(due.map(\.id), [out.id, new.id])
        let many = (1...60).map { episode($0, on: today.adding(days: -1)) }
        XCTAssertEqual(NewEpisodeWatch.due(many, today: today, now: now, told: .init()).count, NewEpisodeWatch.looked)
    }

    func testSeriesLeftOutAreNotAskedFor() async {
        let profile = "PhoneNoticesTests", today = CalendarDay(date: Date())
        defer { EpisodeNoticeChoices.clear(profileID: profile) }
        func entry(_ id: String, _ tmdb: Int) -> CalendarEntry {
            CalendarEntry(itemId: id, kind: .series, tmdbId: tmdb, title: id, date: today, releaseKind: .episode, seasonNumber: 1, episodeNumber: 1)
        }
        // One is known by its IMDb id, one by TMDB's, and of one only the calendar knows both.
        let entries = [entry("tt0000001", 1), entry("tmdb:2", 2), entry("tmdb:3", 3), entry("tt0000004", 4)]
        let calendar = CalendarResult(
            firstDay: today, lastDay: today, days: [], skipped: [],
            automaticFollowItems: ["series:3": CalendarItem(id: "tmdb:3", kind: .series, imdbId: "tt0000003", tmdbId: 3)]
        )
        let all = await EpisodeNoticeChoices.wanted(entries, in: calendar, profile: profile)
        XCTAssertEqual(all.map(\.tmdbId), [1, 2, 3, 4])
        EpisodeNoticeChoices.write([["tt0000001"], ["tt0000099", "tmdb:2"], ["tt0000003"]], profile)
        let left = await EpisodeNoticeChoices.wanted(entries, in: calendar, profile: profile)
        XCTAssertEqual(left.map(\.tmdbId), [4])
        EpisodeNoticeChoices.clear(profileID: profile)
        XCTAssertTrue(EpisodeNoticeChoices.read(profile).isEmpty)
    }
}
