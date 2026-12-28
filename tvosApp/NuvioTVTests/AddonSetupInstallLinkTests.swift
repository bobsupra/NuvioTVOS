import XCTest
@testable import NuvioTV

final class AddonSetupInstallLinkTests: XCTestCase {
    private func manifest(_ link: String) -> String? {
        AddonSetupInstallLink.manifestURL(from: URL(string: link)!)
    }

    func testStremioInstallLinkIsCaught() {
        XCTAssertEqual(
            manifest("stremio://torrentio.strem.fun/providers=yts%7Ceztv/manifest.json"),
            "stremio://torrentio.strem.fun/providers=yts%7Ceztv/manifest.json"
        )
        XCTAssertNil(manifest("stremio:///detail/movie/tt0111161"))
    }

    func testPlainManifestLinkIsCaught() {
        XCTAssertEqual(
            manifest("https://comet.elfhosted.com/eyJhIjoxfQ==/manifest.json"),
            "https://comet.elfhosted.com/eyJhIjoxfQ==/manifest.json"
        )
    }

    func testStremioWebInstallLinkGivesTheInnerManifest() {
        let inner = "https://addon.example.test/abc/manifest.json"
        let encoded = inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        XCTAssertEqual(manifest("https://web.stremio.com/#/addons?addon=\(encoded)"), inner)
        XCTAssertNil(manifest("https://web.stremio.com/#/discover"))
    }

    func testOrdinaryPagesLoad() {
        XCTAssertNil(manifest("https://torrentio.strem.fun/configure"))
        XCTAssertNil(manifest("https://real-debrid.com/apitoken"))
        XCTAssertNil(manifest("about:blank"))
    }

    func testCopiedText() {
        XCTAssertEqual(
            AddonSetupInstallLink.manifestURL(fromCopiedText: "  https://a.example.test/x/manifest.json\n"),
            "https://a.example.test/x/manifest.json"
        )
        XCTAssertNil(AddonSetupInstallLink.manifestURL(fromCopiedText: "Copied to clipboard"))
        XCTAssertNil(AddonSetupInstallLink.manifestURL(fromCopiedText: "abc123token"))
    }

    func testTypedAddress() {
        XCTAssertEqual(
            AddonSetupInstallLink.pageURL(forTypedAddress: "torrentio.strem.fun/configure")?.absoluteString,
            "https://torrentio.strem.fun/configure"
        )
        XCTAssertEqual(
            AddonSetupInstallLink.pageURL(forTypedAddress: "stremio://addon.example.test/cfg/manifest.json")?.absoluteString,
            "https://addon.example.test/cfg/configure"
        )
        XCTAssertNil(AddonSetupInstallLink.pageURL(forTypedAddress: "   "))
    }

    private func typed(_ text: String) -> String? {
        AddonSetupInstallLink.pageURL(forTypedAddress: text)?.absoluteString
    }

    func testShortcutsAndMissingDotCom() {
        XCTAssertEqual(typed("torrentio"), "https://torrentio.strem.fun/configure")
        XCTAssertEqual(typed("https://Comet"), "https://comet.elfhosted.com/configure")
        XCTAssertEqual(typed("example"), "https://example.com")
        XCTAssertEqual(typed("example/configure"), "https://example.com/configure")
        XCTAssertNil(typed("https://"))
    }

    func testDictatedAddress() {
        XCTAssertEqual(typed("comet dot elfhosted dot com"), "https://comet.elfhosted.com")
        XCTAssertEqual(typed("https://torrentio dot strem dot fun slash configure"), "https://torrentio.strem.fun/configure")
        XCTAssertEqual(typed("Comet tečka elfhosted tečka com"), "https://comet.elfhosted.com")
    }

    func testHomeNetworkAddressesUsePlainHTTP() {
        XCTAssertEqual(typed("192.168.1.10:5533/#/home"), "http://192.168.1.10:5533/#/home")
        XCTAssertEqual(typed("https://127.0.0.1:5533"), "http://127.0.0.1:5533")
        XCTAssertEqual(typed("nas.local:8080"), "http://nas.local:8080")
        XCTAssertEqual(typed("172.20.1.5"), "http://172.20.1.5")
        XCTAssertEqual(typed("8.8.8.8"), "https://8.8.8.8")
        XCTAssertFalse(AddonSetupInstallLink.isLocalNetworkHost("172.32.0.1"))
    }

    func testConfigurePageOfAnInstalledAddon() {
        XCTAssertEqual(
            AddonSetupInstallLink.configurePageURL(
                forManifest: URL(string: "https://torrentio.strem.fun/qualityfilter=cam/manifest.json")!
            )?.absoluteString,
            "https://torrentio.strem.fun/qualityfilter=cam/configure"
        )
        XCTAssertNil(AddonSetupInstallLink.configurePageURL(forManifest: URL(string: "https://a.example.test/catalog")!))
    }

    func testRecentAddressesNewestFirstWithoutDuplicates() {
        let list = AddonSetupRecentAddresses.adding("https://b.test", to: ["https://a.test", "https://B.test"])
        XCTAssertEqual(list, ["https://b.test", "https://a.test"])
        let full = (0..<12).reduce([String]()) { AddonSetupRecentAddresses.adding("https://\($1).test", to: $0) }
        XCTAssertEqual(full.count, AddonSetupRecentAddresses.limit)
        XCTAssertEqual(full.first, "https://11.test")
        XCTAssertEqual(AddonSetupRecentAddresses.label(for: "http://192.168.1.10:5533/"), "192.168.1.10:5533")
    }

    func testBookmarksKeepOrderAndUpdateTitles() {
        typealias Bookmark = AddonSetupBookmarks.Bookmark
        var list = AddonSetupBookmarks.adding(Bookmark(title: "ATVloadly", url: "http://192.168.1.10:5533/#/home"), to: [])
        list = AddonSetupBookmarks.adding(Bookmark(title: "Real-Debrid", url: "https://real-debrid.com/apitoken"), to: list)
        list = AddonSetupBookmarks.adding(Bookmark(title: "atvloadly", url: "http://192.168.1.10:5533/#/home"), to: list)
        XCTAssertEqual(list.map(\.title), ["atvloadly", "Real-Debrid"])
    }

    func testAppLinksAreIPAFilesOnTheWeb() {
        let asset = URL(string: "https://github.com/owner/app/releases/download/v1.2/My%20App.ipa")!
        XCTAssertTrue(AddonSetupAppLink.isAppLink(asset))
        XCTAssertEqual(AddonSetupAppLink.fileName(of: asset), "My App.ipa")
        XCTAssertTrue(AddonSetupAppLink.isAppLink(URL(string: "http://192.168.1.10:8000/Build.TIPA")!))
        XCTAssertFalse(AddonSetupAppLink.isAppLink(URL(string: "https://github.com/owner/app/releases")!))
        XCTAssertFalse(AddonSetupAppLink.isAppLink(URL(string: "itms-services://?url=https://x.test/a.ipa")!))

        let defaults = UserDefaults(suiteName: "AddonSetupInstallLinkTests.appLink")!
        defaults.removePersistentDomain(forName: "AddonSetupInstallLinkTests.appLink")
        XCTAssertNil(AddonSetupAppLink.saved(in: defaults))
        AddonSetupAppLink.save(asset, in: defaults)
        XCTAssertEqual(AddonSetupAppLink.saved(in: defaults), asset)
    }

    func testAtvloadlyFromSettingsLeadsTheBookmarks() {
        let defaults = UserDefaults(suiteName: "AddonSetupInstallLinkTests.atvloadly")!
        defaults.removePersistentDomain(forName: "AddonSetupInstallLinkTests.atvloadly")
        let saved = [AddonSetupBookmarks.Bookmark(title: "Real-Debrid", url: "https://real-debrid.com/apitoken")]
        XCTAssertEqual(AddonSetupBrowserViewController.bookmarksWithAtvloadly(saved, defaults: defaults), saved)

        defaults.set(true, forKey: AtvloadlyService.enabledKey)
        defaults.set("192.168.1.10:5533", forKey: AtvloadlyService.serverKey)
        let list = AddonSetupBrowserViewController.bookmarksWithAtvloadly(saved, defaults: defaults)
        XCTAssertEqual(list.map(\.url), [
            "http://192.168.1.10:5533",
            "https://github.com/bobsupra/NuvioTVOS/releases/latest",
            "https://real-debrid.com/apitoken"
        ])

        let bookmarked = [
            AddonSetupBookmarks.Bookmark(title: "atvloadly", url: "http://192.168.1.10:5533/#/home"),
            AddonSetupBookmarks.Bookmark(title: "Releases", url: "https://github.com/bobsupra/nuviotvos/releases/tag/tvos-beta-3.5.9")
        ]
        XCTAssertEqual(AddonSetupBrowserViewController.bookmarksWithAtvloadly(bookmarked, defaults: defaults), bookmarked)
    }

    func testStartPageEscapesSavedAddresses() {
        let html = AddonSetupBrowserViewController.startPageHTML(
            bookmarks: [.init(title: "<b>x</b>", url: "https://a.test/?q=\"1\"")],
            recents: ["javascript:alert(1)"]
        )
        XCTAssertTrue(html.contains("&lt;b&gt;x&lt;/b&gt;"))
        XCTAssertFalse(html.contains("javascript:"))
        XCTAssertFalse(html.contains("{{"))
    }

    func testStartPageListsOnlyInstalledConfigurableAddons() {
        let addons = [
            AddonSetupConfigurableAddon(
                id: "https://anime.test/secret-key/manifest.json",
                name: "Anime <Today>",
                configurePage: URL(string: "https://anime.test/secret-key/configure")!
            ),
            AddonSetupConfigurableAddon(
                id: "https://subs.test/manifest.json",
                name: "Subs",
                configurePage: URL(string: "https://subs.test/configure")!
            )
        ]
        let html = AddonSetupBrowserViewController.startPageHTML(bookmarks: [], recents: [], addons: addons)
        XCTAssertTrue(html.contains("nuvio-setup://configure?n=0"))
        XCTAssertTrue(html.contains("nuvio-setup://configure?n=1"))
        XCTAssertTrue(html.contains("Anime &lt;Today&gt;"))
        XCTAssertTrue(html.contains("<span>anime.test</span>"))
        // The page never carries an add-on's own address (it may hold keys).
        XCTAssertFalse(html.contains("secret-key"))
        // No made-up suggestions.
        XCTAssertFalse(html.contains("torrentio"))
        XCTAssertFalse(html.contains("elfhosted"))

        let none = AddonSetupBrowserViewController.startPageHTML(bookmarks: [], recents: [])
        XCTAssertFalse(none.contains("nuvio-setup://configure"))
        XCTAssertTrue(none.contains("nuvio-setup://address"))
    }

    func testJavaScriptStringEscaping() {
        XCTAssertEqual(AddonSetupBrowserViewController.jsString("a\"b\\c\n"), "\"a\\\"b\\\\c\\n\"")
    }

    /// Closing the browser releases its dialog, buttons and all: WebKit ends
    /// the app when that happens before the page got its answer.
    func testDialogsClosedWithTheBrowserAreAnsweredOnce() {
        let delegate = AddonSetupWebDelegate()
        var alertButton: (() -> Void)?
        var alertAnswers = 0
        delegate.onAlert = { _, done in alertButton = done }
        delegate.webView(NSObject(), alert: "Copied", frame: NSObject()) { alertAnswers += 1 }
        XCTAssertNotNil(alertButton)
        XCTAssertEqual(alertAnswers, 0)
        alertButton = nil
        XCTAssertEqual(alertAnswers, 1)

        var confirmButton: ((Bool) -> Void)?
        var confirmAnswers: [Bool] = []
        delegate.onConfirm = { _, done in confirmButton = done }
        delegate.webView(NSObject(), confirm: "Install?", frame: NSObject()) { confirmAnswers.append($0) }
        XCTAssertNotNil(confirmButton)
        XCTAssertEqual(confirmAnswers, [])
        confirmButton = nil
        XCTAssertEqual(confirmAnswers, [false])
    }

    func testDialogsTheViewerAnswersPassThatAnswerOnce() {
        let delegate = AddonSetupWebDelegate()
        var alertButton: (() -> Void)?
        var alertAnswers = 0
        delegate.onAlert = { _, done in alertButton = done }
        delegate.webView(NSObject(), alert: "Copied", frame: NSObject()) { alertAnswers += 1 }
        alertButton?()
        alertButton?()
        alertButton = nil
        XCTAssertEqual(alertAnswers, 1)

        for answer in [true, false] {
            var confirmButton: ((Bool) -> Void)?
            var confirmAnswers: [Bool] = []
            delegate.onConfirm = { _, done in confirmButton = done }
            delegate.webView(NSObject(), confirm: "Install?", frame: NSObject()) { confirmAnswers.append($0) }
            confirmButton?(answer)
            confirmButton?(!answer)
            confirmButton = nil
            XCTAssertEqual(confirmAnswers, [answer])
        }
    }
}
