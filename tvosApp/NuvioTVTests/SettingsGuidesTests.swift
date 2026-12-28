import XCTest
@testable import NuvioTV

final class SettingsGuidesTests: XCTestCase {
    private func guide(_ markdown: String, keywords: [String] = []) -> SettingsGuide {
        SettingsGuideParser.guide(.init(id: "test", title: "Test Guide", file: "test.md", keywords: keywords), markdown: markdown)
    }

    private var bundledFolder: URL? {
        Bundle(for: SettingsSearchNavigator.self).url(forResource: SettingsGuideFiles.folderName, withExtension: nil)
    }

    // MARK: Reading

    func testChaptersStepsTablesAndLinks() {
        let parsed = guide("""
        # Test Guide

        What the guide is about. Where: Settings › Integrations.

        ## Steps
        1. Open [Add Server](setting:usenet_add_server).
        2. Fill in the **Host**
           and the port.
        - A point
          - A smaller one

        | What | Where |
        |---|---|
        | Provider | [Speed Limit](setting:usenet_speed_limit_title) |

        ## Empty
        """)
        XCTAssertEqual(parsed.chapters.map(\.title), ["Test Guide", "Steps"])
        XCTAssertEqual(parsed.chapters[0].excerpt, "What the guide is about. Where: Settings › Integrations.")
        let steps = parsed.chapters[1]
        XCTAssertEqual(steps.stepCount, 2)
        XCTAssertEqual(steps.blocks[1].text, "Fill in the **Host** and the port.")
        XCTAssertEqual(steps.blocks[3].kind, .bullet(level: 1))
        XCTAssertEqual(steps.blocks[4].kind, .tableRow(isHeader: true))
        XCTAssertEqual(steps.blocks[5].cells.count, 2)
        XCTAssertEqual(steps.links.map(\.target), ["usenet_add_server", "usenet_speed_limit_title"])
        XCTAssertEqual(SettingsGuideParser.plain("Open [Add Server](setting:usenet_add_server) **now**"), "Open Add Server now")
    }

    func testAPictureOnALineOfItsOwnIsABlock() {
        let parsed = guide("""
        ## Steps
        ![Settings › Integrations: the **AIOStreams** card](images/settings-integrations.jpg)

        1. Open it.
        A sentence with ![an inline picture](images/no.jpg) stays text.
        """)
        let blocks = parsed.chapters[0].blocks
        XCTAssertEqual(blocks[0].kind, .image(path: "images/settings-integrations.jpg"))
        XCTAssertEqual(blocks[0].text, "Settings › Integrations: the **AIOStreams** card")
        XCTAssertEqual(blocks[1].kind, .step(number: 1))
        XCTAssertFalse(blocks.dropFirst().contains { if case .image = $0.kind { return true } else { return false } })

        let source = URL(string: "https://raw.githubusercontent.com/owner/repo/branch/guides/")!
        XCTAssertEqual(SettingsGuidePictures.url(for: "images/a.jpg", source: source)?.absoluteString,
                       "https://raw.githubusercontent.com/owner/repo/branch/guides/images/a.jpg")
        XCTAssertNil(SettingsGuidePictures.url(for: "../secret.jpg", source: source))
        XCTAssertNil(SettingsGuidePictures.url(for: "file:///etc/passwd", source: source))
        XCTAssertEqual(SettingsGuidePictures.fileName("images/a b.jpg"), "images_a_b.jpg")
    }

    func testASectionIsFoundAndListedUnderItsChapter() {
        let parsed = guide("""
        ## Built into Nuvio
        ### Steps
        1. Start AIOStreams.
        ### Usenet through AIOStreams (NNTP)
        Add NNTP in Services.
        ## Problems
        Text.
        """)
        XCTAssertEqual(parsed.chapters.map(\.title), ["Built into Nuvio", "Steps", "Usenet through AIOStreams (NNTP)", "Problems"])
        XCTAssertTrue(parsed.chapters[0].blocks.isEmpty)
        XCTAssertEqual(parsed.chapters[2].level, 3)
        XCTAssertEqual(parsed.chapters[2].parent, "Built into Nuvio")
        let hits = SettingsGuideSearch.hits(for: "usenet nntp", in: [parsed])
        XCTAssertEqual(hits.first?.chapter.title, "Usenet through AIOStreams (NNTP)")
        XCTAssertFalse(hits.contains { $0.chapter.blocks.isEmpty })
    }

    func testALinkShowsAsBoldText() {
        let text = SettingsGuideParser.attributed("Turn on [Always Use My Servers](setting:usenet_prefer_own_title).")
        XCTAssertEqual(String(text.characters), "Turn on Always Use My Servers.")
        XCTAssertTrue(text.runs.allSatisfy { $0.link == nil })
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    // MARK: Search

    func testTheChapterAboutTheWordsComesFirst() {
        let guides = [
            guide("## Usenet through AIOStreams (NNTP)\nAdd NNTP in Services.\n\n## Templates\nImport a template.", keywords: ["aio"]),
        ]
        XCTAssertEqual(SettingsGuideSearch.hits(for: "usenet aio", in: guides).first?.chapter.title, "Usenet through AIOStreams (NNTP)")
        XCTAssertEqual(SettingsGuideSearch.hits(for: "how do I set up nntp", in: guides).first?.chapter.title, "Usenet through AIOStreams (NNTP)")
        XCTAssertTrue(SettingsGuideSearch.hits(for: "jellyfin", in: guides).isEmpty)
    }

    func testTheSearchShowsGuidesUntilTheyAreTurnedOff() throws {
        let suite = "SettingsGuidesTests.guidesInSearch"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(SettingsGuideSearch.isShownInSearch(defaults: defaults))
        defaults.set(false, forKey: SettingsKey.settingsGuidesInSearch)
        XCTAssertFalse(SettingsGuideSearch.isShownInSearch(defaults: defaults))
    }

    func testTheBundledGuidesAnswerCommonQuestions() throws {
        let folder = try XCTUnwrap(bundledFolder, "the guides aren't in the app")
        let guides = try XCTUnwrap(SettingsGuideFiles.read(folder)).guides
        XCTAssertGreaterThan(guides.count, 10)
        let top = { (query: String) in SettingsGuideSearch.hits(for: query, in: guides).first?.chapter }
        XCTAssertEqual(top("usenet aio")?.guideID, "aiostreams")
        XCTAssertEqual(top("usenet direct priority")?.guideID, "usenet-direct")
        XCTAssertEqual(top("top shelf empty")?.guideID, "top-shelf")
    }

    // MARK: Links

    func testEveryLinkInTheGuidesGoesToOneSetting() throws {
        let folder = try XCTUnwrap(bundledFolder)
        let guides = try XCTUnwrap(SettingsGuideFiles.read(folder)).guides
        let index = try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)))
        var links = 0
        for guide in guides {
            for chapter in guide.chapters {
                for link in chapter.links {
                    links += 1
                    XCTAssertNotNil(index.entry(forGuideLink: link.target), "\(guide.id): \(link.title) (\(link.target)) is no setting")
                }
            }
        }
        XCTAssertGreaterThan(links, 100)
    }

    func testALinkTellsSettingsWithOneKeyApart() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "entries": [
                ["kind": "text", "title": "smb_username", "titleText": "Username", "group": "smb_authentication", "groupText": "Authentication",
                 "category": "Integrations", "pages": [], "editor": ["title": "usenet_edit_server", "titleText": "Edit Server"]],
                ["kind": "text", "title": "smb_username", "titleText": "Username", "group": "smb_authentication", "groupText": "Authentication",
                 "category": "Integrations", "pages": [], "editor": ["title": "smb_edit_server", "titleText": "Edit SMB Server"]],
                ["kind": "action", "titleText": "Templates", "groupText": "Collections", "category": "Layout & Discovery", "pages": []],
            ],
            "pages": [:], "excluded": [],
        ])
        let index = try JSONDecoder().decode(SettingsSearchIndex.self, from: data)
        XCTAssertEqual(index.entry(forGuideLink: "smb_username;group=smb_authentication;page=;editor=smb_edit_server")?.editor?.titleText, "Edit SMB Server")
        XCTAssertEqual(index.entry(forGuideLink: "=Templates;group==Collections")?.titleText, "Templates")
        XCTAssertNil(index.entry(forGuideLink: "smb_username;editor=jellyfin_edit_server"))
    }

    /// Each tracker's account page has its own Sync Now and Disconnect, with the same keys and
    /// group: a link names the page (`;leaf=`) to reach the right one.
    func testEachTrackersAccountPageHasItsOwnSettings() throws {
        let index = try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)))
        for leaf in [SettingsLeaf.traktManage, .simklManage, .mdbManage, .wetrakrManage] {
            for key in ["tvos_settings_sync_now", "debrid_disconnect"] {
                XCTAssertEqual(index.entry(forGuideLink: "\(key);leaf=\(leaf.rawValue)")?.settingsLeaf, leaf,
                               "\(key) on \(leaf.rawValue)")
            }
        }
    }

    // MARK: Files

    func testTheNewerGuidesWin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func folder(_ name: String, version: Int, text: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try #"{"version": \#(version), "guides": [{"id": "a", "title": "A", "file": "a.md"}]}"#
                .write(to: url.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
            try text.write(to: url.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
            return url
        }
        let bundled = try folder("bundled", version: 3, text: "## Old\nText.")
        let downloaded = try folder("downloaded", version: 4, text: "## New\nText.")
        XCTAssertEqual(SettingsGuideFiles.newest(bundled, downloaded)?.guides.first?.chapters.last?.title, "New")
        let older = try folder("older", version: 2, text: "## Older\nText.")
        XCTAssertEqual(SettingsGuideFiles.newest(bundled, older)?.guides.first?.chapters.last?.title, "Old")
        XCTAssertEqual(SettingsGuideFiles.newest(bundled, root.appendingPathComponent("missing"))?.index.version, 3)
    }

    func testTheGuidesDownloadOnlyWhenTheyChanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GuideServerStub.self]
        let session = URLSession(configuration: configuration)
        GuideServerStub.reset(index: #"{"version": 5, "guides": [{"id": "a", "title": "A", "file": "a.md"}]}"#, guide: "## Chapter\nText.", etag: "\"one\"")
        let downloader = SettingsGuideDownloader(source: URL(string: "https://guides.test/")!, folder: root, session: session)

        let first = await downloader.download()
        XCTAssertEqual(first, .updated)
        XCTAssertEqual(SettingsGuideFiles.read(root)?.index.version, 5)
        let second = await downloader.download()
        XCTAssertEqual(second, .unchanged)
        XCTAssertEqual(GuideServerStub.requests.last, "index.json If-None-Match \"one\"")
    }
}

/// Answers the guides' index and one guide, with an ETag; 304 when the ETag is sent back.
private final class GuideServerStub: URLProtocol {
    private static let lock = NSLock()
    private static var index = ""
    private static var guide = ""
    private static var etag = ""
    private(set) static var requests: [String] = []

    static func reset(index: String, guide: String, etag: String) {
        lock.lock(); defer { lock.unlock() }
        self.index = index
        self.guide = guide
        self.etag = etag
        requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "guides.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let name = request.url?.lastPathComponent ?? ""
        let sent = request.value(forHTTPHeaderField: "If-None-Match")
        Self.lock.lock()
        Self.requests.append(sent.map { "\(name) If-None-Match \($0)" } ?? name)
        let (index, guide, etag) = (Self.index, Self.guide, Self.etag)
        Self.lock.unlock()
        let status = name == "index.json" && sent == etag ? 304 : 200
        let body = status == 304 ? Data() : Data((name == "index.json" ? index : guide).utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["ETag": etag])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
