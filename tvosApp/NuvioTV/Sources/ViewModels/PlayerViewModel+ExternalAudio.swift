import AetherEngine
import AVFAudio
import Foundation

struct ExternalAudioActiveInfo: Equatable {
    let sourceID: String
    let sourceName: String
    let url: URL
    let httpHeaders: [String: String]
    var activeTrackID: Int?
    var offsetSeconds: Double
    var lastEstimate: ExternalAudioSyncEstimate?
    var isResyncing: Bool = false
}

enum ExternalAudioSessionState: Equatable {
    case idle
    case resolving(sourceName: String)
    case syncing(sourceName: String)
    case active(ExternalAudioActiveInfo)

    var isBusy: Bool {
        switch self {
        case .resolving, .syncing:
            return true
        case .active(let info):
            return info.isResyncing
        case .idle:
            return false
        }
    }

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    var activeInfo: ExternalAudioActiveInfo? {
        if case .active(let info) = self { return info }
        return nil
    }

    var activeSourceID: String? {
        activeInfo?.sourceID
    }
}

enum ExternalAudioSourceRanker {
    enum MatchTier: Int, Comparable {
        case exact = 0
        case multiAudio = 1
        case other = 2

        static func < (lhs: MatchTier, rhs: MatchTier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    struct RankedResult {
        let streams: [NuvioStream]
        let exactMatchCount: Int
        let multiMatchCount: Int
    }

    private struct LanguageRules {
        let flags: [String]
        let excludedFlags: [String]
        let latinWordsRegex: NSRegularExpression?
        let excludedLatinWordsRegex: NSRegularExpression?
        let nonLatinLiterals: [String]
        let upper3Regex: NSRegularExpression?
        let upper2DelimitedRegex: NSRegularExpression?
        let upper2Codes: [String]
    }

    private struct Spec {
        let flags: [String]
        let excludedFlags: [String]
        let latinTokens: [String]
        let excludedLatinTokens: [String]
        let nonLatinLiterals: [String]
        let upper3: [String]
        let upper2: [String]

        init(
            flags: [String],
            excludedFlags: [String] = [],
            latinTokens: [String],
            excludedLatinTokens: [String] = [],
            nonLatinLiterals: [String],
            upper3: [String],
            upper2: [String]
        ) {
            self.flags = flags
            self.excludedFlags = excludedFlags
            self.latinTokens = latinTokens
            self.excludedLatinTokens = excludedLatinTokens
            self.nonLatinLiterals = nonLatinLiterals
            self.upper3 = upper3
            self.upper2 = upper2
        }
    }

    private static let subtitleLinePrefixRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:subtitles?|subs|cc)\s*[:\-]"#,
        options: [.caseInsensitive]
    )
    private static let inlineSubtitleClauseRegex = try! NSRegularExpression(
        pattern: #"\b(?:subtitles?|subs)\s*[:\-]\s*[^\n|•]+"#,
        options: [.caseInsensitive]
    )
    private static let attachedSubtitleTokensRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\b(?:hardsub|softsub|vost(?:fr)?|subfrench)\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b[a-z]{2,15}[ ._-]+(?:sub(?:s|bed|titled)?|hardsub|softsub)\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b(?:sub(?:s|bed|titled)?|hardsub|softsub)[ ._-]+[a-z]{2,15}\b"#, options: [.caseInsensitive])
    ]
    private static let multiAudioRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])(?:multi(?:[ ._-]?(?:audio|lang|language))?|dual(?:[ ._-]?audio)?)(?![a-z0-9])"#,
        options: [.caseInsensitive]
    )

    private static let specsByLanguage: [String: Spec] = [
        "English": Spec(
            flags: ["🇬🇧", "🇺🇸", "🇦🇺"],
            latinTokens: ["english", "eng", "endub", "englisch", "ingles", "anglais"],
            nonLatinLiterals: [],
            upper3: ["ENG"],
            upper2: ["EN"]
        ),
        "Albanian": Spec(
            flags: ["🇦🇱"],
            latinTokens: ["albanian", "shqip", "shqiptar", "alb"],
            nonLatinLiterals: [],
            upper3: ["ALB", "SQI"],
            upper2: ["SQ"]
        ),
        "Arabic": Spec(
            flags: ["🇸🇦", "🇪🇬", "🇦🇪"],
            latinTokens: ["arabic", "arabi", "ara"],
            nonLatinLiterals: ["العربية", "عربي"],
            upper3: ["ARA"],
            upper2: ["AR"]
        ),
        "Bengali": Spec(
            flags: ["🇧🇩"],
            latinTokens: ["bengali", "bangla"],
            nonLatinLiterals: ["বাংলা"],
            upper3: ["BEN"],
            upper2: ["BN"]
        ),
        "Bosnian": Spec(
            flags: ["🇧🇦"],
            latinTokens: ["bosnian", "bosanski", "bos"],
            nonLatinLiterals: [],
            upper3: ["BOS"],
            upper2: ["BS"]
        ),
        "Bulgarian": Spec(
            flags: ["🇧🇬"],
            latinTokens: ["bulgarian", "bgaudio", "bul", "bulgarski"],
            nonLatinLiterals: ["български"],
            upper3: ["BUL"],
            upper2: ["BG"]
        ),
        "Chinese": Spec(
            flags: ["🇨🇳", "🇹🇼", "🇭🇰"],
            latinTokens: ["chinese", "mandarin", "cantonese", "chi", "zho"],
            nonLatinLiterals: ["中文", "国语", "國語", "粵語", "粤语"],
            upper3: ["CHI", "ZHO"],
            upper2: ["ZH"]
        ),
        "Croatian": Spec(
            flags: ["🇭🇷"],
            latinTokens: ["croatian", "hrvatski", "hrv"],
            nonLatinLiterals: [],
            upper3: ["HRV"],
            upper2: ["HR"]
        ),
        "Czech": Spec(
            flags: ["🇨🇿"],
            latinTokens: ["czech", "cesky", "czdub", "cze", "ces"],
            nonLatinLiterals: ["česky", "čeština"],
            upper3: ["CZE", "CES"],
            upper2: ["CS"]
        ),
        "Danish": Spec(
            flags: ["🇩🇰"],
            latinTokens: ["danish", "dansk"],
            nonLatinLiterals: [],
            upper3: ["DAN"],
            upper2: ["DA"]
        ),
        "Dutch": Spec(
            flags: ["🇳🇱"],
            latinTokens: ["dutch", "nederlands", "vlaams", "flemish", "dut", "nld"],
            nonLatinLiterals: [],
            upper3: ["DUT", "NLD"],
            upper2: ["NL"]
        ),
        "Finnish": Spec(
            flags: ["🇫🇮"],
            latinTokens: ["finnish", "suomi"],
            nonLatinLiterals: [],
            upper3: ["FIN"],
            upper2: ["FI"]
        ),
        "French": Spec(
            flags: ["🇫🇷"],
            latinTokens: ["french", "francais", "truefrench", "vff", "vfq", "vfi", "vf2", "vfb", "fre", "fra"],
            nonLatinLiterals: [],
            upper3: ["FRE", "FRA"],
            upper2: ["FR"]
        ),
        "German": Spec(
            flags: ["🇩🇪", "🇦🇹"],
            latinTokens: ["german", "deutsch", "gerdub", "germandub", "ger", "deu"],
            nonLatinLiterals: [],
            upper3: ["GER", "DEU"],
            upper2: ["DE"]
        ),
        "Greek": Spec(
            flags: ["🇬🇷"],
            latinTokens: ["greek", "ellinika", "gre", "ell"],
            nonLatinLiterals: ["ελληνικά"],
            upper3: ["GRE", "ELL"],
            upper2: ["EL"]
        ),
        "Hebrew": Spec(
            flags: ["🇮🇱"],
            latinTokens: ["hebrew", "ivrit", "heb"],
            nonLatinLiterals: ["עברית"],
            upper3: ["HEB"],
            upper2: ["HE"]
        ),
        "Hindi": Spec(
            flags: ["🇮🇳"],
            latinTokens: ["hindi", "hin", "hindidub"],
            nonLatinLiterals: ["हिन्दी", "हिंदी"],
            upper3: ["HIN"],
            upper2: ["HI"]
        ),
        "Hungarian": Spec(
            flags: ["🇭🇺"],
            latinTokens: ["hungarian", "magyar", "hundub"],
            nonLatinLiterals: [],
            upper3: ["HUN"],
            upper2: ["HU"]
        ),
        "Indonesian": Spec(
            flags: ["🇮🇩"],
            latinTokens: ["indonesian", "bahasa indonesia"],
            nonLatinLiterals: [],
            upper3: ["IND"],
            upper2: ["ID"]
        ),
        "Italian": Spec(
            flags: ["🇮🇹"],
            latinTokens: ["italian", "italiano", "itadub", "ita"],
            nonLatinLiterals: [],
            upper3: ["ITA"],
            upper2: ["IT"]
        ),
        "Japanese": Spec(
            flags: ["🇯🇵"],
            latinTokens: ["japanese", "nihongo", "jpn", "jap"],
            nonLatinLiterals: ["日本語"],
            upper3: ["JPN"],
            upper2: ["JA"]
        ),
        "Korean": Spec(
            flags: ["🇰🇷"],
            latinTokens: ["korean", "hangul", "kor"],
            nonLatinLiterals: ["한국어", "한국말"],
            upper3: ["KOR"],
            upper2: ["KO"]
        ),
        "Lithuanian": Spec(
            flags: ["🇱🇹"],
            latinTokens: ["lithuanian", "lietuviu"],
            nonLatinLiterals: ["lietuvių"],
            upper3: ["LIT"],
            upper2: ["LT"]
        ),
        "Norwegian": Spec(
            flags: ["🇳🇴"],
            latinTokens: ["norwegian", "norsk", "bokmal", "bokmaal"],
            nonLatinLiterals: [],
            upper3: ["NOR"],
            upper2: ["NO", "NB"]
        ),
        "Polish": Spec(
            flags: ["🇵🇱"],
            latinTokens: ["polish", "polski", "lektor", "pldub", "dubbing", "pol"],
            nonLatinLiterals: [],
            upper3: ["POL"],
            upper2: ["PL"]
        ),
        "Portuguese": Spec(
            flags: ["🇵🇹", "🇧🇷"],
            latinTokens: ["portuguese", "portugues", "brazilian", "brasil", "dublado", "pt-br", "ptbr", "pt-pt", "ptpt", "nacional", "por"],
            nonLatinLiterals: [],
            upper3: ["POR", "POB"],
            upper2: ["PT", "PB"]
        ),
        "Portuguese (Brazil)": Spec(
            flags: ["🇧🇷"],
            excludedFlags: ["🇵🇹"],
            latinTokens: ["pt-br", "pt_br", "ptbr", "brazilian", "brasil", "brazil", "brasileiro", "dublado", "nacional", "pob", "portuguese", "portugues", "por"],
            excludedLatinTokens: ["pt-pt", "pt_pt", "ptpt", "portugal", "european portuguese", "europeu"],
            nonLatinLiterals: [],
            upper3: ["POB", "POR"],
            upper2: ["PB", "PT"]
        ),
        "Portuguese (Portugal)": Spec(
            flags: ["🇵🇹"],
            excludedFlags: ["🇧🇷"],
            latinTokens: ["pt-pt", "pt_pt", "ptpt", "portugal", "european portuguese", "europeu", "portuguese", "portugues", "por"],
            excludedLatinTokens: ["pt-br", "pt_br", "ptbr", "brazilian", "brasil", "brazil", "brasileiro", "dublado", "pob"],
            nonLatinLiterals: [],
            upper3: ["POR"],
            upper2: ["PT"]
        ),
        "Romanian": Spec(
            flags: ["🇷🇴"],
            latinTokens: ["romanian", "romana", "rodub"],
            nonLatinLiterals: ["română"],
            upper3: ["RUM", "RON"],
            upper2: ["RO"]
        ),
        "Russian": Spec(
            flags: ["🇷🇺"],
            latinTokens: ["russian", "russkiy", "rudub", "rus"],
            nonLatinLiterals: ["русский"],
            upper3: ["RUS"],
            upper2: ["RU"]
        ),
        "Serbian": Spec(
            flags: ["🇷🇸"],
            latinTokens: ["serbian", "srpski", "srp"],
            nonLatinLiterals: ["српски"],
            upper3: ["SRP"],
            upper2: ["SR"]
        ),
        "Slovak": Spec(
            flags: ["🇸🇰"],
            latinTokens: ["slovak", "slovensky", "skdub", "slo", "slk"],
            nonLatinLiterals: ["slovenčina"],
            upper3: ["SLO", "SLK"],
            upper2: ["SK"]
        ),
        "Slovenian": Spec(
            flags: ["🇸🇮"],
            latinTokens: ["slovenian", "slovenski", "slv"],
            nonLatinLiterals: ["slovenščina"],
            upper3: ["SLV"],
            upper2: ["SL"]
        ),
        "Spanish": Spec(
            flags: ["🇪🇸", "🇲🇽", "🇦🇷", "🇨🇴"],
            latinTokens: ["spanish", "espanol", "castellano", "latino", "esp"],
            nonLatinLiterals: [],
            upper3: ["SPA"],
            upper2: ["ES"]
        ),
        "Swedish": Spec(
            flags: ["🇸🇪"],
            latinTokens: ["swedish", "svenska", "swe"],
            nonLatinLiterals: [],
            upper3: ["SWE"],
            upper2: ["SV"]
        ),
        "Tamil": Spec(
            flags: ["🇮🇳"],
            latinTokens: ["tamil", "tamildub", "tam"],
            nonLatinLiterals: ["தமிழ்"],
            upper3: ["TAM"],
            upper2: ["TA"]
        ),
        "Thai": Spec(
            flags: ["🇹🇭"],
            latinTokens: ["thai", "thaidub", "tha"],
            nonLatinLiterals: ["ไทย"],
            upper3: ["THA"],
            upper2: ["TH"]
        ),
        "Turkish": Spec(
            flags: ["🇹🇷"],
            latinTokens: ["turkish", "turkce", "trdub", "dublaj", "tur"],
            nonLatinLiterals: [],
            upper3: ["TUR"],
            upper2: ["TR"]
        ),
        "Ukrainian": Spec(
            flags: ["🇺🇦"],
            latinTokens: ["ukrainian", "ukrdub", "ukr"],
            nonLatinLiterals: ["українська", "укр"],
            upper3: ["UKR"],
            upper2: ["UK"]
        ),
        "Vietnamese": Spec(
            flags: ["🇻🇳"],
            latinTokens: ["vietnamese", "tieng viet"],
            nonLatinLiterals: ["tiếng việt"],
            upper3: ["VIE"],
            upper2: ["VI"]
        )
    ]

    private static let compiledRules: [String: LanguageRules] = {
        var result: [String: LanguageRules] = [:]
        result.reserveCapacity(specsByLanguage.count)
        for (language, spec) in specsByLanguage {
            result[language] = compileRules(for: spec)
        }
        return result
    }()

    private static func compileRules(for spec: Spec) -> LanguageRules {
        let escapedLatin = spec.latinTokens.map { NSRegularExpression.escapedPattern(for: $0) }
        let latinWordsRegex = escapedLatin.isEmpty ? nil : try? NSRegularExpression(
            pattern: "(?<![a-z0-9])(?:" + escapedLatin.joined(separator: "|") + ")(?![a-z0-9])",
            options: [.caseInsensitive]
        )

        let escapedExcludedLatin = spec.excludedLatinTokens.map { NSRegularExpression.escapedPattern(for: $0) }
        let excludedLatinWordsRegex = escapedExcludedLatin.isEmpty ? nil : try? NSRegularExpression(
            pattern: "(?<![a-z0-9])(?:" + escapedExcludedLatin.joined(separator: "|") + ")(?![a-z0-9])",
            options: [.caseInsensitive]
        )

        let escapedUpper3 = spec.upper3.map { NSRegularExpression.escapedPattern(for: $0) }
        let upper3Regex = escapedUpper3.isEmpty ? nil : try? NSRegularExpression(
            pattern: "(?<![A-Za-z])(?:" + escapedUpper3.joined(separator: "|") + ")(?![A-Za-z])",
            options: []
        )

        let escapedUpper2 = spec.upper2.map { NSRegularExpression.escapedPattern(for: $0) }
        let upper2DelimitedRegex: NSRegularExpression?
        if escapedUpper2.isEmpty {
            upper2DelimitedRegex = nil
        } else {
            let codes = "(?:" + escapedUpper2.joined(separator: "|") + ")"
            let leftDelim = #"(?:\[|\(|\||/|\+|[•·]|🌐|🗣\uFE0F?|🔊|\b(?:[Aa][Uu][Dd][Ii][Oo]|[Ll][Aa][Nn][Gg](?:[Uu][Aa][Gg][Ee][Ss]?)?)\s*[:\-]\s*(?:[A-Z]{2}\s*[,/|&]\s*)*)"#
            let rightDelim = #"(?:\]|\)|\||/|\+|[•·])"#
            let pattern = "(?:\(leftDelim)\\s*\(codes)(?![A-Za-z])|(?<![A-Za-z])\(codes)\\s*\(rightDelim))"
            upper2DelimitedRegex = try! NSRegularExpression(pattern: pattern, options: [])
        }

        return LanguageRules(
            flags: spec.flags,
            excludedFlags: spec.excludedFlags,
            latinWordsRegex: latinWordsRegex,
            excludedLatinWordsRegex: excludedLatinWordsRegex,
            nonLatinLiterals: spec.nonLatinLiterals,
            upper3Regex: upper3Regex,
            upper2DelimitedRegex: upper2DelimitedRegex,
            upper2Codes: spec.upper2
        )
    }

    static func rank(
        _ streams: [NuvioStream],
        preferredLanguage: String?,
        prioritizeLanguage: Bool
    ) -> RankedResult {
        guard prioritizeLanguage,
              let canonical = canonicalLanguage(for: preferredLanguage),
              let rules = rules(forCanonical: canonical),
              !streams.isEmpty else {
            return RankedResult(streams: streams, exactMatchCount: 0, multiMatchCount: 0)
        }

        var exactCount = 0
        var multiCount = 0
        let annotated = streams.enumerated().map { index, stream -> (offset: Int, stream: NuvioStream, isUnavailable: Bool, tier: MatchTier) in
            let isUnavailable = stream.isNotPlayable || stream.unavailabilityReason != nil
            let tier: MatchTier
            if isUnavailable {
                tier = .other
            } else {
                tier = matchTier(for: stream, rules: rules)
                switch tier {
                case .exact: exactCount += 1
                case .multiAudio: multiCount += 1
                case .other: break
                }
            }
            return (offset: index, stream: stream, isUnavailable: isUnavailable, tier: tier)
        }

        let sorted = annotated.sorted { lhs, rhs in
            if lhs.isUnavailable != rhs.isUnavailable {
                return !lhs.isUnavailable && rhs.isUnavailable
            }
            if !lhs.isUnavailable, lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            return lhs.offset < rhs.offset
        }

        return RankedResult(
            streams: sorted.map(\.stream),
            exactMatchCount: exactCount,
            multiMatchCount: multiCount
        )
    }

    static func canonicalLanguage(for preferred: String?) -> String? {
        guard let trimmed = preferred?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare("System") != .orderedSame,
              trimmed.caseInsensitiveCompare("None") != .orderedSame,
              trimmed.caseInsensitiveCompare("Original") != .orderedSame else {
            return nil
        }
        if let legacy = SubtitleLanguagePreferences.legacyLanguageNames.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return legacy
        }
        return SubtitleLanguagePreferences.supportedLanguages.first {
            $0.caseInsensitiveCompare(trimmed) == .orderedSame
                || SubtitleLanguagePreferences.matchRank(trimmed, target: $0) == 0
        } ?? trimmed
    }

    private static func rules(forCanonical language: String) -> LanguageRules? {
        if let cached = compiledRules[language] {
            return cached
        }
        let folded = language
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
        let codes = SubtitleLanguagePreferences.exactCodes(for: language)
        let upper3 = codes.filter { $0.count == 3 }.map { $0.uppercased() }
        let upper2 = codes.filter { $0.count == 2 }.map { $0.uppercased() }
        return compileRules(
            for: Spec(
                flags: [],
                latinTokens: [folded] + codes.filter { $0.count >= 3 }.map { $0.lowercased() },
                nonLatinLiterals: [],
                upper3: upper3,
                upper2: upper2
            )
        )
    }

    static func matchTier(for stream: NuvioStream, preferredLanguage: String) -> MatchTier {
        guard let canonical = canonicalLanguage(for: preferredLanguage),
              let rules = rules(forCanonical: canonical) else {
            return .other
        }
        return matchTier(for: stream, rules: rules)
    }

    private static func matchTier(for stream: NuvioStream, rules: LanguageRules) -> MatchTier {
        let sanitizedLines = audioMetadataLines(for: stream)
        guard !sanitizedLines.isEmpty else { return .other }
        let combinedOriginal = sanitizedLines.joined(separator: "\n")
        let combinedFolded = combinedOriginal
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
        let originalRange = NSRange(combinedOriginal.startIndex..., in: combinedOriginal)
        let foldedRange = NSRange(combinedFolded.startIndex..., in: combinedFolded)

        let hasDesiredFlag = rules.flags.contains(where: { combinedOriginal.contains($0) })
        let hasExcludedFlag = !hasDesiredFlag && rules.excludedFlags.contains(where: { combinedOriginal.contains($0) })
        if hasExcludedFlag {
            return multiAudioRegex.firstMatch(in: combinedFolded, range: foldedRange) != nil ? .multiAudio : .other
        }
        if hasDesiredFlag {
            return .exact
        }
        if let excludedRegex = rules.excludedLatinWordsRegex,
           excludedRegex.firstMatch(in: combinedFolded, range: foldedRange) != nil {
            return multiAudioRegex.firstMatch(in: combinedFolded, range: foldedRange) != nil ? .multiAudio : .other
        }
        if let latinRegex = rules.latinWordsRegex,
           latinRegex.firstMatch(in: combinedFolded, range: foldedRange) != nil {
            return .exact
        }
        let lowerOriginal = combinedOriginal.lowercased()
        if rules.nonLatinLiterals.contains(where: { lowerOriginal.contains($0) }) {
            return .exact
        }
        if let upper3Regex = rules.upper3Regex,
           upper3Regex.firstMatch(in: combinedOriginal, range: originalRange) != nil {
            return .exact
        }
        if let upper2Regex = rules.upper2DelimitedRegex,
           upper2Regex.firstMatch(in: combinedOriginal, range: originalRange) != nil {
            return .exact
        }
        if !rules.upper2Codes.isEmpty {
            for line in sanitizedLines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if rules.upper2Codes.contains(trimmed) {
                    return .exact
                }
            }
        }

        if multiAudioRegex.firstMatch(in: combinedFolded, range: foldedRange) != nil {
            return .multiAudio
        }
        return .other
    }

    private static func audioMetadataLines(for stream: NuvioStream) -> [String] {
        let rawFields = [stream.name, stream.description, stream.filename, stream.releaseInfo]
        var sanitized: [String] = []
        for field in rawFields {
            guard let field, !field.isEmpty else { continue }
            for rawLine in field.components(separatedBy: .newlines) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if trimmed.hasPrefix("💬") || trimmed.hasPrefix("📝") {
                    continue
                }
                let lineRange = NSRange(trimmed.startIndex..., in: trimmed)
                if subtitleLinePrefixRegex.firstMatch(in: trimmed, range: lineRange) != nil {
                    continue
                }
                var cleaned = inlineSubtitleClauseRegex.stringByReplacingMatches(
                    in: trimmed,
                    range: lineRange,
                    withTemplate: " "
                )
                for regex in attachedSubtitleTokensRegexes {
                    let cleanRange = NSRange(cleaned.startIndex..., in: cleaned)
                    cleaned = regex.stringByReplacingMatches(in: cleaned, range: cleanRange, withTemplate: " ")
                }
                let finalTrimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                if !finalTrimmed.isEmpty {
                    sanitized.append(finalTrimmed)
                }
            }
        }
        return sanitized
    }
}

enum ExternalAudioTrackSelector {
    /// Picks the best track in `tracks` for a secondary-language audio source.
    ///
    /// Priority:
    /// 1. Explicit secondary/preferred language differing from the active primary track's language.
    /// 2. Any non-commentary/non-AD track whose language differs from the active primary track's language.
    /// 3. Default non-commentary track, else first track.
    static func preferredTrackID(
        in tracks: [TrackInfo],
        primaryActiveTrack: AudioTrack?,
        preferredLanguages: [String]
    ) -> Int? {
        guard !tracks.isEmpty else { return nil }
        let usable = tracks.filter { !$0.isCommentary && !$0.isVisualImpaired }
        let pool = usable.isEmpty ? tracks : usable

        func matchesPrimaryLanguage(_ track: TrackInfo) -> Bool {
            guard let primary = primaryActiveTrack else { return false }
            let candidateLang = (track.language ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidateLang.isEmpty, candidateLang.lowercased() != "und" else { return false }
            let primaryLang = primary.language.trimmingCharacters(in: .whitespacesAndNewlines)
            let primaryName = primary.languageName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !primaryLang.isEmpty, SubtitleLanguagePreferences.matches(candidateLang, target: primaryLang) {
                return true
            }
            if !primaryName.isEmpty, SubtitleLanguagePreferences.matches(candidateLang, target: primaryName) {
                return true
            }
            return false
        }

        for lang in preferredLanguages where !lang.isEmpty {
            let bestMatch = pool.enumerated().compactMap { offset, track -> (offset: Int, rank: Int, id: Int)? in
                guard !matchesPrimaryLanguage(track),
                      let rank = SubtitleLanguagePreferences.trackMatchRank([track.language, track.name], target: lang) else {
                    return nil
                }
                return (offset, rank, track.id)
            }
            .min(by: { ($0.rank, $0.offset) < ($1.rank, $1.offset) })
            if let bestMatch {
                return bestMatch.id
            }
        }

        if let differentLang = pool.first(where: { !matchesPrimaryLanguage($0) }) {
            return differentLang.id
        }

        return pool.first(where: \.isDefault)?.id ?? pool.first?.id
    }
}

enum ExternalAudioFormatting {
    static let maxOffsetMs = Int(ExternalAudioSource.maxAbsOffsetSeconds * 1000)

    static func clampedOffsetMs(_ ms: Int) -> Int {
        min(max(ms, -maxOffsetMs), maxOffsetMs)
    }

    static func offsetLabel(seconds: Double) -> String {
        let clamped = ExternalAudioSource.clampOffset(seconds)
        if abs(clamped) < 0.005 { return "0.00s" }
        return String(format: "%+.2fs", clamped)
    }

    static func streamLabel(for stream: NuvioStream) -> String {
        let primary = stream.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondary = stream.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let filename = stream.filename?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let primary, !primary.isEmpty, let secondary, !secondary.isEmpty {
            let firstLine = secondary.split(separator: "\n").first.map(String.init) ?? secondary
            return "\(primary) • \(firstLine)"
        }
        if let primary, !primary.isEmpty { return primary }
        if let secondary, !secondary.isEmpty {
            return secondary.split(separator: "\n").first.map(String.init) ?? secondary
        }
        if let filename, !filename.isEmpty { return filename }
        return stream.addonName ?? "Secondary Source"
    }
}

extension PlayerViewModel {

    var resolvedPreferredSecondaryAudioLanguage: String? {
        SubtitleLanguagePreferences.preferredSecondaryAudioLanguage(meta: activeMeta)
    }

    var supportsExternalAudioSource: Bool {
        !isLiveStream
            && !isTrailerPlaybackSession
            && !(activeEngineKind == .aether && aetherController?.engine.videoRoute == .remoteBypass)
            && fetchPlaybackSources != nil
            && resolvePlaybackStream != nil
            && activeStreamURL != nil
    }

    func isCurrentExternalAudioSource(_ stream: NuvioStream) -> Bool {
        externalAudioState.activeSourceID == stream.id
    }

    func cancelExternalAudioTasks() {
        externalAudioTask?.cancel()
        externalAudioTask = nil
        externalAudioOffsetDebounceTask?.cancel()
        externalAudioOffsetDebounceTask = nil
    }

    func cancelAndClearExternalAudioState() {
        cancelExternalAudioTasks()
        externalAudioState = .idle
        externalAudioTracks = []
    }

    func attachExternalAudioSource(_ stream: NuvioStream) {
        if let unavailableReason = stream.unavailabilityReason {
            showPlayerToast(unavailableReason)
            return
        }
        if isCurrentSource(stream) {
            showPlayerToast("That source is already the primary video")
            return
        }
        guard let resolvePlaybackStream,
              let contentId = panelSourceContentId,
              let primaryURLString = activeStreamURL,
              let primaryURL = URL(string: primaryURLString) else {
            showPlayerToast("Can't attach secondary audio right now")
            return
        }
        if activeEngineKind == .aether, aetherController?.isSoftwareBackend == true {
            showPlayerToast("Secondary audio isn't supported on the software decode path")
            return
        }
        if activeEngineKind == .aether, aetherController?.engine.videoRoute == .remoteBypass {
            showPlayerToast("Secondary audio isn't supported on HLS streams")
            return
        }

        let previousState = externalAudioState
        let sourceName = ExternalAudioFormatting.streamLabel(for: stream)
        let subtitleLine = panelSourceSubtitleLine
        let primaryHeaders = activeHTTPHeaders
        let primaryTrackID = activeEngineKind == .aether ? aetherController?.engine.activeAudioTrackIndex : nil
        let currentPrimaryTrack = audioTracks.first(where: \.isSelected)
        let anchorSeconds = time.current
        let durationSeconds = time.duration > 0 ? time.duration : nil
        var preferredSecondaryLangs: [String] = []
        var seenPreferredLangs: Set<String> = []
        for candidate in [
            SubtitleLanguagePreferences.preferredSecondaryAudioLanguage(meta: activeMeta),
            SubtitleLanguagePreferences.preferredAudioLanguage(meta: activeMeta)
        ].compactMap({ $0 }) + SubtitleLanguagePreferences.orderedFromDefaults() {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenPreferredLangs.insert(trimmed.lowercased()).inserted else { continue }
            preferredSecondaryLangs.append(trimmed)
        }

        closeSidePanel()
        cancelExternalAudioTasks()
        externalAudioState = .resolving(sourceName: sourceName)
        showPlayerToast("Resolving secondary audio…")

        externalAudioTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let prepared = await resolvePlaybackStream(stream, contentId, subtitleLine, nil) else {
                    throw NSError(
                        domain: "NuvioTV.ExternalAudio",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Couldn't open that secondary source"]
                    )
                }
                try Task.checkCancellation()

                let secURL = prepared.url
                let secHeaders = prepared.httpHeaders
                let probe = try await ExternalAudioSynchronizer.probeAudioTracks(
                    url: secURL,
                    httpHeaders: secHeaders
                )
                try Task.checkCancellation()

                let chosenTrackID = ExternalAudioTrackSelector.preferredTrackID(
                    in: probe.tracks,
                    primaryActiveTrack: currentPrimaryTrack,
                    preferredLanguages: preferredSecondaryLangs
                )

                self.externalAudioState = .syncing(sourceName: sourceName)
                self.showPlayerToast("Syncing secondary audio…", durationSeconds: 4.0)

                let preCaptured = await self.capturePrimaryAudioTapWindowIfReady(
                    allowTap: !previousState.isActive
                )
                try Task.checkCancellation()

                let estimate: ExternalAudioSyncEstimate? = try? await ExternalAudioSynchronizer.synchronize(
                    primaryURL: primaryURL,
                    primaryHeaders: primaryHeaders,
                    primaryTrackIndex: primaryTrackID,
                    preCapturedPrimary: preCaptured,
                    secondaryURL: secURL,
                    secondaryHeaders: secHeaders,
                    secondaryTrackIndex: chosenTrackID,
                    anchorSeconds: anchorSeconds,
                    durationSeconds: durationSeconds ?? probe.durationSeconds
                )
                try Task.checkCancellation()

                let initialOffset = (estimate?.isReliable == true)
                    ? ExternalAudioSource.clampOffset(estimate?.offsetSeconds ?? 0)
                    : 0.0

                try await self.applyExternalAudioToActiveBackend(
                    url: secURL,
                    httpHeaders: secHeaders,
                    trackIndex: chosenTrackID,
                    offsetSeconds: initialOffset
                )
                try Task.checkCancellation()

                self.externalAudioState = .active(
                    ExternalAudioActiveInfo(
                        sourceID: stream.id,
                        sourceName: sourceName,
                        url: secURL,
                        httpHeaders: secHeaders,
                        activeTrackID: chosenTrackID,
                        offsetSeconds: initialOffset,
                        lastEstimate: estimate,
                        isResyncing: false
                    )
                )
                if estimate?.isReliable == true {
                    let offsetText = ExternalAudioFormatting.offsetLabel(seconds: initialOffset)
                    self.showPlayerToast("Secondary audio synced (\(offsetText))")
                } else {
                    self.showPlayerToast("Secondary audio attached (manual offset available)")
                }
            } catch is CancellationError {
                return
            } catch {
                self.externalAudioState = previousState
                self.showPlayerToast("Couldn't attach secondary audio: \(error.localizedDescription)")
            }
        }
    }

    func resyncExternalAudioAtCurrentPosition() {
        guard var info = externalAudioState.activeInfo,
              let primaryURLString = activeStreamURL,
              let primaryURL = URL(string: primaryURLString) else {
            return
        }
        let primaryHeaders = activeHTTPHeaders
        let primaryTrackID = audioTracks.first(where: \.isSelected).flatMap { Int($0.id) }
        let anchorSeconds = time.current
        let durationSeconds = time.duration > 0 ? time.duration : nil

        cancelExternalAudioTasks()
        info.isResyncing = true
        externalAudioState = .active(info)
        showPlayerToast("Re-syncing secondary audio…", durationSeconds: 4.0)

        externalAudioTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let estimate = try await ExternalAudioSynchronizer.synchronize(
                    primaryURL: primaryURL,
                    primaryHeaders: primaryHeaders,
                    primaryTrackIndex: primaryTrackID,
                    preCapturedPrimary: nil,
                    secondaryURL: info.url,
                    secondaryHeaders: info.httpHeaders,
                    secondaryTrackIndex: info.activeTrackID,
                    anchorSeconds: anchorSeconds,
                    durationSeconds: durationSeconds,
                    windowSeconds: 25.0,
                    maxShiftSeconds: 60.0
                )
                try Task.checkCancellation()

                let appliedOffset = estimate.isReliable
                    ? ExternalAudioSource.clampOffset(estimate.offsetSeconds)
                    : info.offsetSeconds

                if estimate.isReliable {
                    try await self.applyExternalAudioOffsetToActiveBackend(appliedOffset)
                }

                var updated = info
                updated.isResyncing = false
                updated.lastEstimate = estimate
                updated.offsetSeconds = appliedOffset
                self.externalAudioState = .active(updated)

                if estimate.isReliable {
                    self.showPlayerToast("Secondary audio synced (\(ExternalAudioFormatting.offsetLabel(seconds: appliedOffset)))")
                } else {
                    self.showPlayerToast("Couldn't lock sync here — try adjusting offset manually")
                }
            } catch is CancellationError {
                return
            } catch {
                var restored = info
                restored.isResyncing = false
                self.externalAudioState = .active(restored)
                self.showPlayerToast("Re-sync failed: \(error.localizedDescription)")
            }
        }
    }

    func selectExternalAudioTrack(_ track: AudioTrack) {
        guard var info = externalAudioState.activeInfo,
              let trackId = Int(track.id),
              activeEngineKind == .aether,
              let aetherController else {
            return
        }
        info.activeTrackID = trackId
        externalAudioState = .active(info)
        externalAudioTask?.cancel()
        externalAudioTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await aetherController.selectExternalAudioTrack(trackId)
                self.syncTracks()
            } catch is CancellationError {
                return
            } catch {
                self.showPlayerToast("Couldn't switch secondary track")
            }
        }
    }

    func adjustExternalAudioOffsetMs(_ deltaMs: Int) {
        guard var info = externalAudioState.activeInfo else { return }
        let currentMs = Int((info.offsetSeconds * 1000.0).rounded())
        let nextMs = ExternalAudioFormatting.clampedOffsetMs(currentMs + deltaMs)
        let nextSeconds = Double(nextMs) / 1000.0
        info.offsetSeconds = nextSeconds
        externalAudioState = .active(info)

        externalAudioOffsetDebounceTask?.cancel()
        if activeEngineKind == .mpv {
            engine.setAudioDelay(nextSeconds)
            return
        }
        externalAudioOffsetDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else { return }
            do {
                try await self.applyExternalAudioOffsetToActiveBackend(nextSeconds)
            } catch is CancellationError {
                return
            } catch {
                self.showPlayerToast("Couldn't apply offset")
            }
        }
    }

    func detachExternalAudio() {
        cancelExternalAudioTasks()
        externalAudioState = .idle
        externalAudioTracks = []

        if activeEngineKind == .aether, let aetherController {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await aetherController.detachExternalAudio()
                    self.syncTracks()
                    self.showPlayerToast("Switched back to primary audio")
                } catch {
                    self.showPlayerToast("Couldn't restore primary audio")
                }
            }
        } else if activeEngineKind == .mpv {
            if let primary = audioTracks.first {
                selectAudio(primary, persist: false)
            } else {
                engine.setAudioDelay(Double(audioDelayMs) / 1000.0)
            }
            showPlayerToast("Switched back to primary audio")
        }
    }

    // MARK: - Private helpers

    private func applyExternalAudioToActiveBackend(
        url: URL,
        httpHeaders: [String: String],
        trackIndex: Int?,
        offsetSeconds: Double
    ) async throws {
        if activeEngineKind == .aether {
            guard let aetherController else {
                throw NSError(
                    domain: "NuvioTV.ExternalAudio",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Aether controller unavailable"]
                )
            }
            let source = ExternalAudioSource(
                url: url,
                httpHeaders: httpHeaders,
                trackIndex: trackIndex,
                offsetSeconds: offsetSeconds
            )
            try await aetherController.attachExternalAudio(source)
            syncTracks()
        } else {
            playerController.addAudioUrl(url.absoluteString)
            engine.setAudioDelay(offsetSeconds)
        }
    }

    private func applyExternalAudioOffsetToActiveBackend(_ offsetSeconds: Double) async throws {
        if activeEngineKind == .aether {
            try await aetherController?.setExternalAudioOffset(offsetSeconds)
        } else {
            engine.setAudioDelay(offsetSeconds)
        }
    }

    /// Opportunistically captures buffered primary PCM from `AetherEngine`'s audio tap without
    /// delaying startup (> 1.4 s) and only accepts it when >= 14 s of contiguous audio was yielded.
    private func capturePrimaryAudioTapWindowIfReady(allowTap: Bool) async -> ExternalAudioBandFeatures? {
        guard allowTap,
              activeEngineKind == .aether,
              status == .playing else {
            return nil
        }
        sceneAudioTapBroker.updateEngine(aetherController?.engine)
        // Joining only the listening for openings would start the tap over, and it takes longer than this waits.
        guard sceneAudioTapBroker.hasDeliverySource, !sceneAudioTapBroker.isOnlyListenedAlong else { return nil }

        let (subID, stream) = sceneAudioTapBroker.subscribe()
        defer { sceneAudioTapBroker.unsubscribe(id: subID) }

        let collector = Task.detached(priority: .utility) { () -> ExternalAudioBandFeatures? in
            var samples: [Float] = []
            samples.reserveCapacity(48_000 * 18)
            var startTime: Double?
            var expectedEnd: Double?
            var sampleRate = 48_000.0
            let deadline = Date().addingTimeInterval(1.4)

            for await tap in stream {
                if Task.isCancelled || Date() > deadline { break }
                let pcm = tap.buffer
                guard let ch = pcm.floatChannelData?[0], pcm.frameLength > 0 else { continue }
                let rate = pcm.format.sampleRate > 0 ? pcm.format.sampleRate : 48_000.0
                if tap.discontinuity || (expectedEnd.map { abs($0 - tap.sourceTime) > 0.1 } ?? false) {
                    samples.removeAll(keepingCapacity: true)
                    startTime = nil
                }
                if startTime == nil {
                    startTime = tap.sourceTime
                    sampleRate = rate
                }
                let count = Int(pcm.frameLength)
                samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: count))
                expectedEnd = tap.sourceTime + Double(count) / rate
                if Double(samples.count) / sampleRate >= 18.0 {
                    break
                }
            }

            guard let origin = startTime, Double(samples.count) / sampleRate >= 14.0 else {
                return nil
            }
            return ExternalAudioSyncMatcher.extractFeatures(
                monoPCM: samples,
                sampleRate: sampleRate,
                startTimeSeconds: origin
            )
        }

        return await collector.value
    }
}
