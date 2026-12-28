import Compression
import Foundation

/// One subtitle line on the timeline, in seconds. `isDialogue` is false for the lines Auto Sync
/// does not match on (ASS signs, songs, karaoke, typesetting); they still move with the rest.
/// `isSongLike` marks the lines whose dense runs are the songs (opening, ending): a song style
/// or karaoke tags. Everything inside a song is left out of matching, its translation too.
struct SubtitleTimingCue: Equatable, Sendable {
    var start: Double
    var end: Double
    var isDialogue: Bool = true
    var isSongLike: Bool = false
    /// Pure SDH sound/music cue (e.g. `[door slams]`, `(sighs)`, `♪ music ♪`). Filtered for
    /// alignment only when a meaningful share of dialogue cues are SDH; kept in retimed output.
    var isSDH: Bool = false
}

enum SubtitleTextFormat: String, Sendable {
    case srt
    case vtt
    case ass

    var fileExtension: String { rawValue }
}

/// Reads the timing of an add-on subtitle file: its text (UTF-8, UTF-16, or legacy encodings
/// such as Czech/Slovak Windows-1250 and Arabic Windows-1256 / ISO-8859-6), its format, and
/// when each line shows.
enum SubtitleTiming {
    // MARK: Text

    private static let windows1250 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.windowsLatin2.rawValue)))
    private static let windows1256 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.windowsArabic.rawValue)))
    private static let isoLatinArabic = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.isoLatinArabic.rawValue)))
    private static let windows1255 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.windowsHebrew.rawValue)))
    private static let windows1257 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.windowsBalticRim.rawValue)))

    /// The Windows code page of legacy subtitles by language, as add-ons name it: an ISO 639 code or
    /// the English name. Central European languages are absent: Windows-1250 is the fallback.
    private static let legacyEncodings: [(encoding: String.Encoding, languages: Set<String>)] = [
        (.windowsCP1252, ["en", "eng", "english", "fr", "fre", "fra", "french", "de", "ger", "deu", "german",
                          "es", "spa", "spanish", "pt", "por", "pob", "pb", "portuguese", "it", "ita", "italian",
                          "nl", "dut", "nld", "dutch", "da", "dan", "danish", "sv", "swe", "swedish",
                          "no", "nor", "nb", "nob", "nn", "nno", "norwegian", "fi", "fin", "finnish",
                          "is", "ice", "isl", "icelandic", "ca", "cat", "catalan"]),
        (.windowsCP1251, ["ru", "rus", "russian", "uk", "ukr", "ukrainian", "bg", "bul", "bulgarian",
                          "be", "bel", "belarusian", "mk", "mac", "mkd", "macedonian"]),
        (.windowsCP1253, ["el", "gre", "ell", "greek"]),
        (.windowsCP1254, ["tr", "tur", "turkish"]),
        (windows1255, ["he", "heb", "iw", "hebrew"]),
        (windows1257, ["et", "est", "estonian", "lv", "lav", "latvian", "lt", "lit", "lithuanian"]),
    ]

    /// The file's text: gzip is unpacked, a byte order mark decides UTF-8 / UTF-16, otherwise UTF-8
    /// when it decodes cleanly, then Windows-1256 / ISO-8859-6 when the subtitle is Arabic (by
    /// language hint or byte profile), then the code page of the language hint, then Windows-1250
    /// (Czech and Slovak), then Latin-1.
    static func decodeText(_ raw: Data, language: String? = nil) -> String? {
        var data = raw
        if data.count > 18, data[data.startIndex] == 0x1F, data[data.startIndex + 1] == 0x8B {
            guard let unpacked = gunzip(data) else { return nil }
            data = unpacked
        }
        let bytes = [UInt8](data.prefix(3))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if bytes.count >= 2, (bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF) {
            return String(data: data, encoding: .utf16)
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.contains(0) {
            if let text = String(data: data, encoding: .utf16LittleEndian), format(of: text) != nil { return text }
            if let text = String(data: data, encoding: .utf16BigEndian), format(of: text) != nil { return text }
        }
        if isArabicLanguage(language) || looksLikeWindows1256(data) {
            if let text = String(data: data, encoding: windows1256) { return text }
            if let text = String(data: data, encoding: isoLatinArabic) { return text }
        }
        if let hinted = legacyEncoding(for: language), let text = String(data: data, encoding: hinted) { return text }
        if let text = String(data: data, encoding: windows1250) { return text }
        if let text = String(data: data, encoding: windows1256) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func legacyEncoding(for language: String?) -> String.Encoding? {
        // "pt-BR" and "Portuguese (Brazil)" name the language in their first word.
        guard let tag = language?.lowercased().split(whereSeparator: { !$0.isLetter }).first else { return nil }
        return legacyEncodings.first { $0.languages.contains(String(tag)) }?.encoding
    }

    private static func isArabicLanguage(_ language: String?) -> Bool {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return false }
        let base = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? raw
        return base == "ar" || base == "ara" || base == "arabic"
    }

    /// True when non-ASCII bytes are overwhelmingly Windows-1256 Arabic letters (0xC1–0xDA,
    /// 0xDC–0xED) and outnumber ASCII letters, avoiding false hits on Czech/Slovak Windows-1250.
    private static func looksLikeWindows1256(_ data: Data) -> Bool {
        var asciiLetters = 0
        var nonASCII = 0
        var arabicBytes = 0
        for byte in data {
            if (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) {
                asciiLetters += 1
            } else if byte >= 0x80 {
                nonASCII += 1
                if (0xC1...0xDA).contains(byte) || (0xDC...0xED).contains(byte) {
                    arabicBytes += 1
                }
            }
        }
        return arabicBytes >= 8 && arabicBytes > asciiLetters && arabicBytes * 5 >= nonASCII * 4
    }

    /// A gzip member's payload (RFC 1952): the header is skipped and the raw deflate stream inflated.
    static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var position = 10
        if flags & 0x04 != 0 {
            guard position + 2 <= bytes.count else { return nil }
            position += 2 + Int(bytes[position]) + Int(bytes[position + 1]) << 8
        }
        if flags & 0x08 != 0 {
            while position < bytes.count, bytes[position] != 0 { position += 1 }
            position += 1
        }
        if flags & 0x10 != 0 {
            while position < bytes.count, bytes[position] != 0 { position += 1 }
            position += 1
        }
        if flags & 0x02 != 0 { position += 2 }
        guard position < bytes.count - 8 else { return nil }
        let deflated = Array(bytes[position..<(bytes.count - 8)])
        // The size field is the payload size modulo 2^32: a fine hint for a subtitle.
        let sizeHint = Int(bytes[bytes.count - 4]) | Int(bytes[bytes.count - 3]) << 8
            | Int(bytes[bytes.count - 2]) << 16 | Int(bytes[bytes.count - 1]) << 24
        var capacity = max(sizeHint, deflated.count * 4, 64 * 1024)
        for _ in 0..<4 {
            var output = [UInt8](repeating: 0, count: capacity)
            let written = deflated.withUnsafeBufferPointer { source in
                compression_decode_buffer(&output, capacity, source.baseAddress!, deflated.count, nil, COMPRESSION_ZLIB)
            }
            if written > 0, written < capacity { return Data(output.prefix(written)) }
            capacity *= 4
        }
        return nil
    }

    // MARK: Format

    static func format(of text: String) -> SubtitleTextFormat? {
        let head = text.prefix(8192)
        if head.contains("[Script Info]") || head.contains("[Events]") || text.contains("\nDialogue:") {
            return .ass
        }
        if head.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("WEBVTT") { return .vtt }
        if text.contains("-->") { return .srt }
        return nil
    }

    // MARK: Lines

    /// The lines of `text` in `format`, sorted by start. ASS comments are left out; lines with the
    /// same start and end (an ASS line drawn twice for a border) count once.
    static func cues(in text: String, format: SubtitleTextFormat) -> [SubtitleTimingCue] {
        let parsed: [SubtitleTimingCue]
        switch format {
        case .srt, .vtt: parsed = arrowCues(in: text)
        case .ass: parsed = assCues(in: text)
        }
        var seen = Set<String>()
        return parsed
            .filter { $0.end > $0.start && $0.start >= 0 }
            .sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
            .filter { cue in
                let key = "\(Int((cue.start * 100).rounded())):\(Int((cue.end * 100).rounded())):\(cue.isDialogue)"
                return seen.insert(key).inserted
            }
    }

    /// Cue timing paired with its raw text, used by `WordAnchorMatcher` for ASR word-level sync.
    static func textCues(in text: String, format: SubtitleTextFormat) -> [(start: Double, end: Double, text: String)] {
        var out: [(start: Double, end: Double, text: String)] = []
        switch format {
        case .srt, .vtt:
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            var index = 0
            while index < lines.count {
                let string = String(lines[index])
                index += 1
                guard string.contains("-->") else { continue }
                let range = NSRange(string.startIndex..., in: string)
                guard let match = arrowLine.firstMatch(in: string, range: range),
                      let startRange = Range(match.range(at: 1), in: string),
                      let endRange = Range(match.range(at: 2), in: string),
                      let start = arrowTime(String(string[startRange])),
                      let end = arrowTime(String(string[endRange])),
                      end > start, start >= 0 else { continue }
                var bodyLines: [String] = []
                while index < lines.count {
                    let bodyLine = String(lines[index]).trimmingCharacters(in: .whitespaces)
                    if bodyLine.isEmpty || bodyLine.contains("-->") { break }
                    bodyLines.append(bodyLine)
                    index += 1
                }
                let cueText = bodyLines.joined(separator: " ")
                if !cueText.isEmpty, !isPureSDHCueText(cueText) {
                    out.append((start: start, end: end, text: cueText))
                }
            }
        case .ass:
            var layout = ASSEventLayout()
            var inEvents = false
            for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") {
                    inEvents = line.lowercased() == "[events]"
                    continue
                }
                guard inEvents else { continue }
                if line.lowercased().hasPrefix("format:") {
                    layout = ASSEventLayout(formatLine: line) ?? ASSEventLayout()
                    continue
                }
                guard line.hasPrefix("Dialogue:") else { continue }
                let fields = assFields(of: line, layout: layout)
                guard fields.count == layout.fieldCount,
                      let start = assTime(fields[layout.start]),
                      let end = assTime(fields[layout.end]),
                      end > start, start >= 0 else { continue }
                let style = layout.style >= 0 ? fields[layout.style] : ""
                let body = fields[layout.text]
                guard !isSongLike(style: style, text: body), isDialogue(style: style, text: body) else { continue }
                let visible = body
                    .replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\\[Nnh]"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                if !visible.isEmpty, !isPureSDHCueText(visible) {
                    out.append((start: start, end: end, text: visible))
                }
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// `00:01:02,345 --> 00:01:04,000` (SRT) and `01:02.345 --> 01:04.000` (WebVTT).
    static let arrowLine = try! NSRegularExpression(
        pattern: #"((?:\d+:)?\d{1,2}:\d{2}[,.]\d{1,3})\s*-->\s*((?:\d+:)?\d{1,2}:\d{2}[,.]\d{1,3})"#)

    private static func arrowCues(in text: String) -> [SubtitleTimingCue] {
        var cues: [SubtitleTimingCue] = []
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var index = 0
        while index < lines.count {
            let string = String(lines[index])
            index += 1
            guard string.contains("-->") else { continue }
            let range = NSRange(string.startIndex..., in: string)
            guard let match = arrowLine.firstMatch(in: string, range: range),
                  let startRange = Range(match.range(at: 1), in: string),
                  let endRange = Range(match.range(at: 2), in: string),
                  let start = arrowTime(String(string[startRange])),
                  let end = arrowTime(String(string[endRange])) else { continue }
            var cueLines: [String] = []
            while index < lines.count {
                let bodyLine = String(lines[index]).trimmingCharacters(in: .whitespaces)
                if bodyLine.isEmpty { break }
                if bodyLine.contains("-->") { break }
                cueLines.append(bodyLine)
                index += 1
            }
            let cueText = cueLines.joined(separator: "\n")
            cues.append(SubtitleTimingCue(start: start, end: end, isSDH: isPureSDHCueText(cueText)))
        }
        return cues
    }

    /// `h:mm:ss,mmm`, `mm:ss.mmm`; a fraction shorter than three digits is tenths or hundredths.
    static func arrowTime(_ value: String) -> Double? {
        let parts = value.split(whereSeparator: { $0 == "," || $0 == "." })
        guard parts.count == 2, let fraction = Double(parts[1]) else { return nil }
        let clock = parts[0].split(separator: ":").compactMap { Double($0) }
        guard clock.count == 2 || clock.count == 3 else { return nil }
        let seconds = clock.reduce(0) { $0 * 60 + $1 }
        return seconds + fraction / pow(10, Double(parts[1].count))
    }

    /// ASS field positions from the `[Events]` Format line (the standard order when missing).
    struct ASSEventLayout: Equatable {
        var fieldCount = 10
        var start = 1
        var end = 2
        var style = 3
        var name = 4
        var effect = 8
        var text = 9

        init() {}

        init?(formatLine: String) {
            guard let colon = formatLine.firstIndex(of: ":") else { return nil }
            let names = formatLine[formatLine.index(after: colon)...]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard let start = names.firstIndex(of: "start"),
                  let end = names.firstIndex(of: "end"),
                  let text = names.firstIndex(of: "text") else { return nil }
            fieldCount = names.count
            self.start = start
            self.end = end
            self.text = text
            style = names.firstIndex(of: "style") ?? -1
            name = names.firstIndex(of: "name") ?? names.firstIndex(of: "actor") ?? -1
            effect = names.firstIndex(of: "effect") ?? -1
        }
    }

    private struct ASSStyleLayout {
        var name = -1
        var alignment = -1

        init?(formatLine: String) {
            guard let colon = formatLine.firstIndex(of: ":") else { return nil }
            let names = formatLine[formatLine.index(after: colon)...]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard let name = names.firstIndex(of: "name") else { return nil }
            self.name = name
            alignment = names.firstIndex(of: "alignment") ?? -1
        }
    }

    static let dialogueStyleName = try! NSRegularExpression(
        pattern: #"(?:^|[^a-z])(?:default|main|dialog|dialogue|dial|italics?|flashback|thoughts?|internal|narrat\w*|overlap|top|alt|sub|subs|subtitles?)(?:$|[^a-z])"#,
        options: [.caseInsensitive])

    /// True when every non-blank line of `text` (after stripping ASS override tags and basic HTML
    /// tags) is purely a sound/music description (`[...]`, `(...)`, `♪...♪`, or music symbols only).
    static func isPureSDHCueText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let stripped = text
            .replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\\[Nn]"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\\h"#, with: " ", options: .regularExpression)
        var nonBlankLines = 0
        for rawLine in stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            nonBlankLines += 1
            if !isPureSDHLine(line) { return false }
        }
        return nonBlankLines > 0
    }

    private static func isPureSDHLine(_ raw: String) -> Bool {
        let chars = Array(raw)
        var s = 0
        let e = chars.count
        if s < e && (chars[s] == "-" || chars[s] == "\u{2013}" || chars[s] == "\u{2014}") {
            s += 1
            while s < e && chars[s].isWhitespace { s += 1 }
        }
        guard s < e else { return false }
        func isMusic(_ ch: Character) -> Bool {
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
            return scalar.value >= 0x2669 && scalar.value <= 0x266C
        }
        var hasMusic = false
        var hasLetterOrDigit = false
        for i in s..<e {
            if isMusic(chars[i]) { hasMusic = true }
            else if chars[i].isLetter || chars[i].isNumber { hasLetterOrDigit = true }
        }
        if (hasMusic && !hasLetterOrDigit) || (e - s >= 2 && isMusic(chars[s]) && isMusic(chars[e - 1])) {
            return true
        }
        var cursor = s
        var foundGroup = false
        while cursor < e {
            let ch = chars[cursor]
            if ch == "[" || ch == "(" {
                let close: Character = ch == "[" ? "]" : ")"
                var depth = 1
                var j = cursor + 1
                while j < e && depth > 0 {
                    if chars[j] == ch { depth += 1 }
                    else if chars[j] == close { depth -= 1 }
                    j += 1
                }
                if depth != 0 { return false }
                foundGroup = true
                cursor = j
            } else if ch.isWhitespace || ",.:;-".contains(ch) || isMusic(ch) {
                cursor += 1
            } else {
                return false
            }
        }
        return foundGroup
    }

    /// Styles of signs, songs, karaoke and typesetting, by the names fansubs give them.
    static let nonDialogueStyle = try! NSRegularExpression(
        pattern: #"sign|song|kara|lyric|romaji|kanji|(?<!sub)title|typeset|insert|logo|note|credit|next ?ep|eyecatch|^ts\b|\bop\b|\bed\b|^(op|ed)(\d|[\W_]|jp|cz|sk|en|ro|kar|tl|$)|opening|ending"#,
        options: [.caseInsensitive])
    /// The song lines (NimeToDex anime-titulky, czmask.js): opening / ending styles in all the
    /// spellings fansubs use ("OPJP", "ED-romaji"), signs, karaoke; and any line with \k tags.
    static let songStyle = try! NSRegularExpression(
        pattern: #"sign|song|kara|\bop\b|\bed\b|^(op|ed)(\d|[\W_]|jp|cz|sk|en|ro|kar|tl|$)|(?<!sub)title|note|typeset|lyric|credit|insert|next ?ep|eyecatch"#,
        options: [.caseInsensitive])
    static let karaokeTag = try! NSRegularExpression(pattern: #"\\k"#, options: [.caseInsensitive])

    static func isSongLike(style: String, text: String) -> Bool {
        songStyle.firstMatch(in: style, range: NSRange(style.startIndex..., in: style)) != nil
            || karaokeTag.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
    /// Positioned, moving, karaoke or drawn lines: typesetting, not dialogue.
    static let nonDialogueTags = try! NSRegularExpression(
        pattern: #"\\(pos|move)\s*\(|\\[kK][fo]?\d|\\p[1-9]"#)

    private static func assCues(in text: String) -> [SubtitleTimingCue] {
        var layout = ASSEventLayout()
        var styleLayout: ASSStyleLayout?
        var middleAlignedStyles = Set<String>()
        var inEvents = false
        var inStyles = false
        var cues: [SubtitleTimingCue] = []
        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let section = line.lowercased()
                inEvents = section == "[events]"
                inStyles = section == "[v4+ styles]" || section == "[v4 styles]"
                continue
            }
            if inStyles {
                let lower = line.lowercased()
                if lower.hasPrefix("format:") {
                    styleLayout = ASSStyleLayout(formatLine: line)
                } else if lower.hasPrefix("style:"), let styleLayout, styleLayout.name >= 0, styleLayout.alignment >= 0,
                          let colon = line.firstIndex(of: ":") {
                    let fields = line[line.index(after: colon)...]
                        .split(separator: ",", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    if styleLayout.name < fields.count, styleLayout.alignment < fields.count,
                       let alignment = Int(fields[styleLayout.alignment]), (4...6).contains(alignment) {
                        middleAlignedStyles.insert(fields[styleLayout.name].lowercased())
                    }
                }
                continue
            }
            guard inEvents else { continue }
            if line.lowercased().hasPrefix("format:") {
                layout = ASSEventLayout(formatLine: line) ?? ASSEventLayout()
                continue
            }
            guard line.hasPrefix("Dialogue:") else { continue }
            let fields = assFields(of: line, layout: layout)
            guard fields.count == layout.fieldCount,
                  let start = assTime(fields[layout.start]),
                  let end = assTime(fields[layout.end]) else { continue }
            let style = layout.style >= 0 ? fields[layout.style] : ""
            let actor = layout.name >= 0 ? fields[layout.name].trimmingCharacters(in: .whitespaces) : ""
            let effect = layout.effect >= 0 ? fields[layout.effect].trimmingCharacters(in: .whitespaces) : ""
            let body = fields[layout.text]
            let songLike = isSongLike(style: style, text: body)
            let isMidAlignedNonDialogue = middleAlignedStyles.contains(style.lowercased())
                && dialogueStyleName.firstMatch(in: style, range: NSRange(style.startIndex..., in: style)) == nil
            let isNonDialogueActor = !actor.isEmpty
                && dialogueStyleName.firstMatch(in: actor, range: NSRange(actor.startIndex..., in: actor)) == nil
                && nonDialogueStyle.firstMatch(in: actor, range: NSRange(actor.startIndex..., in: actor)) != nil
            let dialogue = !songLike
                && effect.isEmpty
                && !isMidAlignedNonDialogue
                && !isNonDialogueActor
                && isDialogue(style: style, text: body)
            cues.append(SubtitleTimingCue(
                start: start, end: end,
                isDialogue: dialogue,
                isSongLike: songLike,
                isSDH: isPureSDHCueText(body)))
        }
        return cues
    }

    /// The fields after `Dialogue:`; the text (last) keeps its commas.
    static func assFields(of line: String, layout: ASSEventLayout) -> [String] {
        guard let colon = line.firstIndex(of: ":") else { return [] }
        return line[line.index(after: colon)...]
            .split(separator: ",", maxSplits: layout.fieldCount - 1, omittingEmptySubsequences: false)
            .map { String($0) }
    }

    /// `h:mm:ss.cc`.
    static func assTime(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let clockAndFraction = trimmed.split(separator: ".")
        guard clockAndFraction.count == 2, let fraction = Double(clockAndFraction[1]) else { return nil }
        let clock = clockAndFraction[0].split(separator: ":").compactMap { Double($0) }
        guard clock.count == 3 else { return nil }
        return clock[0] * 3600 + clock[1] * 60 + clock[2] + fraction / pow(10, Double(clockAndFraction[1].count))
    }

    static func isDialogue(style: String, text: String) -> Bool {
        let styleRange = NSRange(style.startIndex..., in: style)
        if nonDialogueStyle.firstMatch(in: style, range: styleRange) != nil { return false }
        let textRange = NSRange(text.startIndex..., in: text)
        if nonDialogueTags.firstMatch(in: text, range: textRange) != nil { return false }
        // Nothing left once the override tags are gone: a drawing or an empty line.
        let visible = text.replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\\[Nnh]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return !visible.isEmpty
    }
}
