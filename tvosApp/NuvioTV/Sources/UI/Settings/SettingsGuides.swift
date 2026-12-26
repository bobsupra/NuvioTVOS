import Foundation

// MARK: - Guides

/// Settings' guides: short how-tos for what the settings themselves can't say, such as the
/// steps on an add-on's website or which settings go together. Markdown files in
/// `Resources/SettingsGuides` (listed in its `index.json`), bundled with the app and kept
/// current from GitHub. A `##` heading starts a chapter. A setting's name links to the
/// setting as `[Name](setting:key)`, which `scripts/link_settings_guides.py` writes.
struct SettingsGuideIndex: Codable, Sendable {
    struct Item: Codable, Sendable {
        let id: String
        let title: String
        let file: String
        let keywords: [String]?
    }

    let version: Int
    let guides: [Item]
}

struct SettingsGuide: Identifiable, Sendable {
    let id: String
    let title: String
    let keywords: [String]
    let chapters: [SettingsGuideChapter]
}

/// A link in a guide to a setting: the name it shows, and what names the setting.
struct SettingsGuideLink: Hashable, Sendable {
    let title: String
    let target: String
}

struct SettingsGuideBlock: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case heading
        case paragraph
        case bullet(level: Int)
        case step(number: Int)
        case tableRow(isHeader: Bool)
        case code
        /// A picture, `![caption](images/name.jpg)` on a line of its own: its path in the
        /// pictures' folder (downloaded when the chapter shows it); the caption is the text.
        case image(path: String)
    }

    let id: Int
    let kind: Kind
    /// Inline Markdown (bold, code, links); a table row's cells are in `cells`; a picture's caption.
    let text: String
    let cells: [String]
    let links: [SettingsGuideLink]
}

struct SettingsGuideChapter: Identifiable, Hashable, Sendable {
    /// `<guide>#<n>`, the chapter's place in its guide.
    let id: String
    let guideID: String
    let guideTitle: String
    let title: String
    /// 2 for a `##` chapter, 3 for a `###` section of one.
    let level: Int
    /// A section's chapter.
    let parent: String?
    let blocks: [SettingsGuideBlock]

    /// The first paragraph, as plain text.
    var excerpt: String {
        blocks.first { $0.kind == .paragraph }.map { SettingsGuideParser.plain($0.text) } ?? ""
    }

    var stepCount: Int {
        blocks.filter { if case .step = $0.kind { return true } else { return false } }.count
    }

    /// The settings the chapter links to, each once.
    var links: [SettingsGuideLink] {
        var seen = Set<String>()
        return blocks.flatMap(\.links).filter { seen.insert($0.target).inserted }
    }
}

// MARK: - Reading Markdown

enum SettingsGuideParser {
    private static let linkPattern = try! NSRegularExpression(pattern: #"\[([^\]\n]+)\]\(setting:([^)\s]+)\)"#)
    private static let stepPattern = try! NSRegularExpression(pattern: #"^(\d+)\.\s+"#)
    private static let imagePattern = try! NSRegularExpression(pattern: #"^!\[([^\]\n]*)\]\(([^)\s]+)\)$"#)

    static func guide(_ item: SettingsGuideIndex.Item, markdown: String) -> SettingsGuide {
        var chapters: [(title: String, level: Int, parent: String?, blocks: [SettingsGuideBlock])] = [(item.title, 2, nil, [])]
        var chapterTitle: String?
        var paragraph: [String] = []
        var code: [String] = []
        var inCode = false
        var nextID = 0

        func add(_ kind: SettingsGuideBlock.Kind, _ text: String, cells: [String] = []) {
            let block = SettingsGuideBlock(
                id: nextID, kind: kind, text: text, cells: cells,
                links: links(in: cells.isEmpty ? text : cells.joined(separator: " "))
            )
            nextID += 1
            chapters[chapters.count - 1].blocks.append(block)
        }

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            add(.paragraph, paragraph.joined(separator: " "))
            paragraph = []
        }

        /// The last block, when a line carries on its text (an item's second line).
        func continueLast(_ text: String) -> Bool {
            guard paragraph.isEmpty, var last = chapters[chapters.count - 1].blocks.last else { return false }
            switch last.kind {
            case .bullet, .step:
                let joined = last.text + " " + text
                last = SettingsGuideBlock(id: last.id, kind: last.kind, text: joined, cells: [], links: links(in: joined))
                chapters[chapters.count - 1].blocks[chapters[chapters.count - 1].blocks.count - 1] = last
                return true
            default:
                return false
            }
        }

        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if inCode {
                    add(.code, code.joined(separator: "\n"))
                    code = []
                } else {
                    flushParagraph()
                }
                inCode.toggle()
                continue
            }
            if inCode {
                code.append(raw)
                continue
            }
            if line.isEmpty {
                flushParagraph()
                continue
            }
            if line.hasPrefix("## ") {
                flushParagraph()
                let title = String(line.dropFirst(3))
                chapterTitle = title
                chapters.append((title, 2, nil, []))
                continue
            }
            if line.hasPrefix("### ") {
                // A section: found and opened on its own, listed under its chapter.
                flushParagraph()
                chapters.append((String(line.dropFirst(4)), 3, chapterTitle, []))
                continue
            }
            if line.hasPrefix("# ") {
                flushParagraph()
                continue
            }
            if line.hasPrefix("#### ") {
                flushParagraph()
                add(.heading, String(line.dropFirst(5)))
                continue
            }
            if line.hasPrefix("|") {
                flushParagraph()
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) {
                    // The line under a table's header.
                    if var last = chapters[chapters.count - 1].blocks.last, case .tableRow = last.kind {
                        last = SettingsGuideBlock(id: last.id, kind: .tableRow(isHeader: true), text: last.text, cells: last.cells, links: last.links)
                        chapters[chapters.count - 1].blocks[chapters[chapters.count - 1].blocks.count - 1] = last
                    }
                } else {
                    add(.tableRow(isHeader: false), "", cells: cells)
                }
                continue
            }
            if line.hasPrefix("!["),
               let match = imagePattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let caption = Range(match.range(at: 1), in: line),
               let path = Range(match.range(at: 2), in: line) {
                flushParagraph()
                add(.image(path: String(line[path])), String(line[caption]))
                continue
            }
            let indent = raw.prefix { $0 == " " }.count
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushParagraph()
                add(.bullet(level: indent / 2), String(line.dropFirst(2)))
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            if let match = stepPattern.firstMatch(in: line, range: range),
               let numberRange = Range(match.range(at: 1), in: line),
               let whole = Range(match.range, in: line) {
                flushParagraph()
                add(.step(number: Int(line[numberRange]) ?? 1), String(line[whole.upperBound...]))
                continue
            }
            if indent >= 2, continueLast(line) { continue }
            paragraph.append(line)
        }
        flushParagraph()
        if inCode, !code.isEmpty { add(.code, code.joined(separator: "\n")) }

        // A chapter with no text of its own is kept when sections follow it: it heads them.
        let kept = chapters.enumerated().filter { index, chapter in
            !chapter.blocks.isEmpty
                || (chapter.level == 2 && index + 1 < chapters.count && chapters[index + 1].level == 3)
        }
        return SettingsGuide(
            id: item.id,
            title: item.title,
            keywords: item.keywords ?? [],
            chapters: kept.map { index, chapter in
                SettingsGuideChapter(
                    id: "\(item.id)#\(index)", guideID: item.id, guideTitle: item.title,
                    title: chapter.title, level: chapter.level, parent: chapter.parent, blocks: chapter.blocks
                )
            }
        )
    }

    static func links(in text: String) -> [SettingsGuideLink] {
        let range = NSRange(text.startIndex..., in: text)
        return linkPattern.matches(in: text, range: range).compactMap { match in
            guard let title = Range(match.range(at: 1), in: text),
                  let target = Range(match.range(at: 2), in: text) else { return nil }
            return SettingsGuideLink(title: String(text[title]), target: String(text[target]))
        }
    }

    /// Text without Markdown: a link's text stays, bold and code marks go.
    static func plain(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let unlinked = linkPattern.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        return unlinked.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    }

    /// Inline Markdown for a `Text`: a setting's link shows as its name in bold.
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var string = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(plain(text))
        }
        for run in string.runs where run.link != nil {
            string[run.range].link = nil
            string[run.range].inlinePresentationIntent = .stronglyEmphasized
        }
        return string
    }
}

// MARK: - From a link to its setting

extension SettingsSearchIndex {
    /// The setting a guide's link names: `key` (`=Title` without a key), then `;name=value`
    /// for the group, grouped page (`leaf`), page, editor, focus and category where settings
    /// share the key.
    func entry(forGuideLink target: String) -> SettingsSearchEntry? {
        let parts = target.components(separatedBy: ";")
        guard let key = parts.first, !key.isEmpty else { return nil }
        var found = entries.filter { Self.matches(key, key: $0.title, text: $0.titleText) && $0.kind != .group && $0.kind != .info }
        for part in parts.dropFirst() {
            guard let equals = part.firstIndex(of: "=") else { continue }
            let name = String(part[..<equals])
            let value = String(part[part.index(after: equals)...])
            found = found.filter { entry in
                switch name {
                case "group": return Self.matches(value, key: entry.group, text: entry.groupText)
                case "leaf": return (entry.leaf ?? "") == value
                case "page": return entry.pages.map(\.rawValue).joined(separator: ">") == (value.removingPercentEncoding ?? value)
                case "editor": return Self.matches(value, key: entry.editor?.title, text: entry.editor?.titleText)
                case "focus": return Self.matches(value, key: entry.focus?.group, text: entry.focus?.groupText)
                case "category": return entry.category == (value.removingPercentEncoding ?? value)
                default: return true
                }
            }
        }
        return found.first
    }

    /// A link's value against a key, or (`=Text`) the text a row shows; empty: neither.
    private static func matches(_ value: String, key: String?, text: String?) -> Bool {
        if value.isEmpty { return key == nil && (text ?? "").isEmpty }
        if value.hasPrefix("=") {
            return key == nil && text == String(value.dropFirst()).removingPercentEncoding
        }
        return key == value
    }
}

// MARK: - Search

/// Finds the chapters about what the Settings search is asked: the words in a chapter's
/// title count most, then the guide's title and keywords, then its text.
enum SettingsGuideSearch {
    struct Hit: Identifiable, Hashable {
        let chapter: SettingsGuideChapter
        let score: Int
        var id: String { chapter.id }
    }

    /// Words that say nothing about the subject ("how do I set up…").
    static let ignoredWords: Set<String> = [
        "a", "an", "and", "are", "at", "be", "by", "can", "do", "does", "for", "from", "get", "how",
        "i", "in", "is", "it", "me", "my", "of", "on", "or", "set", "setup", "should", "the", "this",
        "to", "up", "use", "using", "what", "when", "where", "which", "why", "with", "you", "your",
    ]

    /// Settings → Integrations → Settings Assistant → Guides in Search: the Settings search
    /// shows the guides' chapters too (on unless turned off). For the whole Apple TV.
    static func isShownInSearch(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: SettingsKey.settingsGuidesInSearch) as? Bool ?? true
    }

    static func hits(for query: String, in guides: [SettingsGuide], limit: Int = 3) -> [Hit] {
        var words = SearchText.words(query)
        let meaningful = words.filter { !ignoredWords.contains($0) }
        if !meaningful.isEmpty { words = meaningful }
        guard !words.isEmpty else { return [] }
        var hits: [Hit] = []
        for guide in guides {
            let guideTitle = SearchText.words(guide.title)
            let keywords = guide.keywords.map { SearchText.words($0).joined(separator: " ") }
            for chapter in guide.chapters where !chapter.blocks.isEmpty {
                let title = SearchText.words(chapter.title)
                let parent = SearchText.words(chapter.parent ?? "")
                let text = SearchText.words(chapter.blocks.map { SettingsGuideParser.plain($0.cells.isEmpty ? $0.text : $0.cells.joined(separator: " ")) }.joined(separator: " "))
                var score = 0
                var missing = 0
                for word in words {
                    let best: Int
                    if title.contains(word) {
                        best = 120
                    } else if title.contains(where: { $0.hasPrefix(word) }) {
                        best = 100
                    } else if (guideTitle + parent).contains(where: { $0.hasPrefix(word) }) {
                        best = 70
                    } else if keywords.contains(where: { $0.hasPrefix(word) || $0.contains(" " + word) }) {
                        best = 60
                    } else if text.contains(where: { $0.hasPrefix(word) }) {
                        best = 30
                    } else if word.count >= 4, text.contains(where: { $0.contains(word) }) {
                        best = 15
                    } else if word.count >= 5, (title + text).contains(where: { SearchText.oneOff(word, $0) }) {
                        best = 10
                    } else {
                        best = 0
                    }
                    if best == 0 { missing += 1 }
                    score += best
                }
                // Every word, or with three or more all but one.
                guard missing == 0 || (words.count >= 3 && missing == 1) else { continue }
                // Only a guide's title or keywords: the chapter itself has to say something too.
                guard score > 0, title.contains(where: { t in words.contains { t.hasPrefix($0) } })
                        || text.contains(where: { t in words.contains { t.hasPrefix($0) } }) else { continue }
                hits.append(Hit(chapter: chapter, score: score - missing * 40))
            }
        }
        return Array(hits.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.chapter.blocks.count > $1.chapter.blocks.count
        }.prefix(limit))
    }
}

// MARK: - The guides on this Apple TV

/// The guides' files: bundled, and downloaded into Caches. The newer index wins, so an app
/// update brings its own guides and a download later replaces them.
enum SettingsGuideFiles {
    static let folderName = "SettingsGuides"

    static var bundledFolder: URL? { Bundle.main.url(forResource: folderName, withExtension: nil) }

    static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(folderName, isDirectory: true)
    }

    /// A folder's index and guides, when it holds them all.
    static func read(_ folder: URL) -> (index: SettingsGuideIndex, guides: [SettingsGuide])? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("index.json")),
              let index = try? JSONDecoder().decode(SettingsGuideIndex.self, from: data) else { return nil }
        var guides: [SettingsGuide] = []
        for item in index.guides {
            guard let text = try? String(contentsOf: folder.appendingPathComponent(item.file), encoding: .utf8) else { return nil }
            guides.append(SettingsGuideParser.guide(item, markdown: text))
        }
        return (index, guides)
    }

    /// The newer of two folders' guides (the first when they're the same version).
    static func newest(_ first: URL?, _ second: URL?) -> (index: SettingsGuideIndex, guides: [SettingsGuide])? {
        let a = first.flatMap(read)
        let b = second.flatMap(read)
        guard let a else { return b }
        guard let b else { return a }
        return b.index.version > a.index.version ? b : a
    }
}

/// Keeps the guides current from GitHub: the index is asked again with its ETag, at most
/// every ten minutes, and the guides are downloaded only when it changed.
actor SettingsGuideDownloader {
    enum Outcome: Equatable {
        case unchanged
        case updated
        case failed
    }

    static let defaultSource = URL(string: "https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/tvosApp/NuvioTV/Resources/SettingsGuides/")!

    private let source: URL
    private let folder: URL
    private let session: URLSession

    init(source: URL = SettingsGuideDownloader.defaultSource, folder: URL = SettingsGuideFiles.cacheFolder, session: URLSession = .shared) {
        self.source = source
        self.folder = folder
        self.session = session
    }

    private var etagFile: URL { folder.appendingPathComponent("etag") }

    func download() async -> Outcome {
        var request = URLRequest(url: source.appendingPathComponent("index.json"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if let etag = try? String(contentsOf: etagFile, encoding: .utf8), !etag.isEmpty,
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.json").path) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed }
            if http.statusCode == 304 { return .unchanged }
            guard http.statusCode == 200,
                  let index = try? JSONDecoder().decode(SettingsGuideIndex.self, from: data) else { return .failed }
            var files: [String: Data] = ["index.json": data]
            for item in index.guides {
                var fileRequest = URLRequest(url: source.appendingPathComponent(item.file), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                fileRequest.httpMethod = "GET"
                let (fileData, fileResponse) = try await session.data(for: fileRequest)
                guard (fileResponse as? HTTPURLResponse)?.statusCode == 200 else { return .failed }
                files[item.file] = fileData
            }
            try write(files, etag: http.value(forHTTPHeaderField: "ETag"))
            return .updated
        } catch {
            return .failed
        }
    }

    /// All the files at once, into a new folder that then takes the old one's place.
    private func write(_ files: [String: Data], etag: String?) throws {
        let manager = FileManager.default
        let staging = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".new", isDirectory: true)
        try? manager.removeItem(at: staging)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        for (name, data) in files {
            try data.write(to: staging.appendingPathComponent(name), options: .atomic)
        }
        if let etag { try etag.write(to: staging.appendingPathComponent("etag"), atomically: true, encoding: .utf8) }
        try? manager.removeItem(at: folder)
        try manager.moveItem(at: staging, to: folder)
    }
}

@MainActor
final class SettingsGuideLibrary: ObservableObject {
    static let shared = SettingsGuideLibrary()

    @Published private(set) var guides: [SettingsGuide] = []
    @Published private(set) var version = 0

    /// Where the guides are downloaded from.
    static var source = SettingsGuideDownloader.defaultSource
    /// Where their pictures are (`images/name.jpg` in a guide): with the guides' web page,
    /// so they aren't in the app.
    static var pictureSource = URL(string: "https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/docs/settings-guides/")!
    static let checkInterval: TimeInterval = 600

    private var loading: Task<Void, Never>?
    private var checking: Task<Void, Never>?
    private var lastCheck: Date?

    /// The guides on this Apple TV, read once, off the main thread.
    func load() {
        guard loading == nil else { return }
        loading = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                SettingsGuideFiles.newest(SettingsGuideFiles.bundledFolder, SettingsGuideFiles.cacheFolder)
            }.value
            guard let self, let found else { return }
            self.apply(found)
        }
    }

    /// Asks GitHub whether the guides changed, at most every ten minutes.
    func refreshIfDue() {
        load()
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.checkInterval { return }
        guard checking == nil else { return }
        lastCheck = Date()
        let downloader = SettingsGuideDownloader(source: Self.source)
        checking = Task { [weak self] in
            let outcome = await downloader.download()
            if outcome == .updated {
                let found = await Task.detached(priority: .utility) {
                    SettingsGuideFiles.newest(SettingsGuideFiles.bundledFolder, SettingsGuideFiles.cacheFolder)
                }.value
                if let found { self?.apply(found) }
            }
            self?.checking = nil
        }
    }

    func chapter(id: String) -> SettingsGuideChapter? {
        guides.lazy.flatMap(\.chapters).first { $0.id == id }
    }

    func guide(id: String) -> SettingsGuide? {
        guides.first { $0.id == id }
    }

    private func apply(_ found: (index: SettingsGuideIndex, guides: [SettingsGuide])) {
        guides = found.guides
        version = found.index.version
    }
}

// MARK: - Pictures

/// The guides' pictures: downloaded when a chapter shows one, from
/// `SettingsGuideLibrary.pictureSource`, and kept in Caches for that version of the guides
/// (a new version can change a picture).
actor SettingsGuidePictures {
    static let shared = SettingsGuidePictures()

    private let session: URLSession
    private let folder: URL
    private var kept: [String: Data] = [:]
    private var running: [String: Task<Data?, Never>] = [:]
    private var tidiedFor: Int?

    init(
        session: URLSession = .shared,
        folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SettingsGuidePictures", isDirectory: true)
    ) {
        self.session = session
        self.folder = folder
    }

    /// A picture's file: kept, else downloaded from `source`, the pictures' folder.
    func data(for path: String, source: URL, version: Int) async -> Data? {
        let key = "\(version)/\(path)"
        if let data = kept[key] { return data }
        if let task = running[key] { return await task.value }
        guard let url = Self.url(for: path, source: source) else { return nil }
        tidy(keeping: version)
        let file = folder.appendingPathComponent("\(version)", isDirectory: true)
            .appendingPathComponent(Self.fileName(path))
        let session = session
        let task = Task<Data?, Never> {
            if let data = try? Data(contentsOf: file), !data.isEmpty { return data }
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return data
        }
        running[key] = task
        let data = await task.value
        running[key] = nil
        if let data {
            // The last few in memory too: a chapter's pictures, and the one full screen.
            if kept.count >= 12 { kept.removeAll() }
            kept[key] = data
        }
        return data
    }

    /// Where a picture is: a path in the pictures' folder (`images/name.jpg`), or a full https address.
    nonisolated static func url(for path: String, source: URL) -> URL? {
        if path.lowercased().hasPrefix("https://") { return URL(string: path) }
        guard !path.contains(".."), !path.contains(":"), !path.hasPrefix("/") else { return nil }
        return URL(string: path, relativeTo: source)?.absoluteURL
    }

    nonisolated static func fileName(_ path: String) -> String {
        String(path.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" })
    }

    /// The pictures of other versions of the guides go, once per version.
    private func tidy(keeping version: Int) {
        guard tidiedFor != version else { return }
        tidiedFor = version
        let manager = FileManager.default
        for item in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent != "\(version)" {
            try? manager.removeItem(at: item)
        }
    }
}

/// Where Back from a setting opened from a guide goes: that guide's chapter, at that block.
struct SettingsGuideReturn: Equatable {
    let chapterID: String
    let blockID: Int
}

/// A chapter the guide reader opens, and the block its focus starts on (nil: the first).
struct SettingsGuideReaderTarget: Identifiable, Equatable {
    let chapter: SettingsGuideChapter
    let startBlock: Int?
    var id: String { "\(chapter.id)@\(startBlock ?? -1)" }
}
