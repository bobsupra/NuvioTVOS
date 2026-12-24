import Foundation

/// What a chapter's name says about an opening or an ending.
///
/// Names are free text, so the same song is "OP", "NCOP1", "Opening Theme", "Opening - Koi Kaze",
/// "Abertura" or "オープニング", while "Intro" is the opening in one file and the scene before it
/// in the next. `ChapterName` reads one name; `PlaybackChapters.named(_:in:)` weighs it against
/// the file's other chapters.
struct ChapterName {
    /// How surely the name means the song or its credits, not a scene. The surest name in a file
    /// decides: "Intro" next to "OP" is a scene, and so is "Opening" next to "Opening Credits".
    enum Certainty: Int, Comparable {
        /// "Intro", "Outro".
        case loose
        /// "Opening", "Ending", "Credits".
        case plain
        /// "OP", "Opening Theme", "Opening Credits", "ED", "End Credits".
        case exact

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let kind: PlaybackChapters.Kind
    let certainty: Certainty
    /// The song itself ("OP", "Ending Theme"), not only its credits.
    private let isSong: Bool

    /// nil for a name that is neither: "Part A", "Prologue", "Avant", "Cold Open", "Preview",
    /// "Opening Night", and a chapter that also holds a part of the episode ("Part B + ED").
    init?(_ name: String) {
        // "Opening - Koi Kaze", "OP: Koi Kaze", "Opening (Song)", "[OP] Koi Kaze": what stands
        // first is the name, the rest its title.
        let segments = Self.segments(of: name)
        guard let head = segments.first else { return nil }
        let rest = segments.dropFirst()
        // "Opening: End" starts where the opening is over; "Opening - Part A" has the part in it.
        guard !segments.contains(where: { Self.isEndMark($0) || Self.isStory($0) }) else { return nil }

        if let match = Self.match(head) {
            // "Intro - What Is This About?" is a scene with a title.
            guard match.certainty > .loose || rest.allSatisfy({ Self.isNumber($0) || Self.match($0) != nil }) else {
                return nil
            }
            self = match
            return
        }
        // The title first: "Koi Kaze (OP)". The plain words only as the translation of a name in
        // another script ("主題歌 // Opening"): "Reunion - Ending" is a scene.
        let isOtherScript = head.contains(where: \.isLetter)
            && !head.unicodeScalars.contains { ("a"..."z").contains($0) }
        guard let match = rest.lazy.compactMap(Self.match).first(where: {
            $0.isSong || ($0.certainty == .plain && isOtherScript)
        }) else { return nil }
        self = match
    }

    private init(_ kind: PlaybackChapters.Kind, _ certainty: Certainty, isSong: Bool = false) {
        self.kind = kind
        self.certainty = certainty
        self.isSong = isSong
    }

    /// What isn't the episode's own story: a recap of what came before, or a look at the next one.
    enum Extra: Equatable { case recap, preview }

    /// "Recap", "Previously on Lost", "The Story So Far: Water Tribe"; "Preview", "Next Episode - Homecoming".
    /// Nil when the chapter holds something else as well: "Recap & Opening", "ED/Preview".
    static func extra(_ name: String) -> Extra? {
        let segments = segments(of: name)
        guard let head = segments.first, !segments.contains(where: { isEndMark($0) || isEpisodePart($0) }) else { return nil }
        if let extra = matchExtra(head) { return extra }
        // The title first, or the same in another script: "Lost - Recap", "次回予告 // Preview".
        return segments.dropFirst().lazy.compactMap(matchExtra).first
    }

    private static func matchExtra(_ segment: String) -> Extra? {
        let parts = segment.split(separator: "+").map { part -> Extra? in
            let words = replacing(#" ?\d{1,2}$"#, in: part.trimmingCharacters(in: .whitespaces), with: "")
            // "Previously on Lost", "Last time on Dragon Ball".
            if matches(#"^(?:previously|last (?:time|week|episode|season)) (?:on|in) "#, words) { return .recap }
            return extras[words]
        }
        guard let first = parts.first ?? nil, parts.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    // MARK: - Reading a name

    /// Lowercase, without accents and full-width forms, so "ＯＰ" is "op" and "Générique" "generique".
    private static func folded(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// The name's parts, split where a title or a translation starts, each in plain words.
    private static func segments(of name: String) -> [String] {
        var text = folded(name).trimmingCharacters(in: .whitespacesAndNewlines)
        // "01. OP", "Chapter 2: Opening", "Episode 3 - ED".
        text = replacing(
            #"^(?:(?:chapter|chapitre|kapitel|kapitola|capitulo|capitolo|episode|ep)\s*)?\d{1,3}(?:\s*[.:)\-–—]\s*|\s+)(?=\S)"#,
            in: text, with: ""
        )
        return replacing(#"\s[-–—]+\s|[–—]|//|[:|()\[\]{}<>«»"“”„「」『』【】〈〉《》~〜]"#, in: text, with: "\n")
            .split(separator: "\n")
            .map { segment in
                // "Opening & Welcome", "Part B + ED": two things in one chapter, kept apart
                // from the plain names by the "+".
                let joined = replacing(#"\s*[/&+;,]\s*"#, in: String(segment), with: " + ")
                return replacing(#"[^\p{L}\p{N}+]+"#, in: joined, with: " ")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " +"))
            }
            .filter { !$0.isEmpty }
    }

    private static func isNumber(_ segment: String) -> Bool {
        matches(#"^\d{1,2}$"#, segment)
    }

    private static func isEndMark(_ segment: String) -> Bool {
        matches(#"^(?:end|ends|stop)$"#, segment)
    }

    /// A stretch of the episode itself.
    private static func isStory(_ segment: String) -> Bool {
        isEpisodePart(segment) || matches(
            #"^(?:(?:act|akt|scene|episode|chapter) ?(?:\d{1,2}|[a-z]|one|two|three)?|prolog(?:ue|o)?|epilog(?:ue|o)?|avant|cold open|teaser|preview|recap|finale|story)$"#,
            segment
        )
    }

    /// "Part A", "Part 2", "Parte B", "Aパート".
    private static func isEpisodePart(_ segment: String) -> Bool {
        matches(#"^(?:(?:part|parte|partie|teil) ?(?:[a-j]|\d{1,2}|one|two|three|i{1,3})|[a-d] ?パート)$"#, segment)
    }

    /// The names of anime releases, "Part A" and "ED" / "Ending": with them, a song is "OP" or
    /// "Opening", and "Intro" is not one.
    static func isAnimeStyle(_ name: String) -> Bool {
        segments(of: name).first.map {
            matches(#"^(?:(?:part|parte) [a-j]|[a-d] ?パート|(?:nc ?)?ed ?\d{0,2}|ending)$"#, $0)
        } ?? false
    }

    private static func match(_ segment: String) -> ChapterName? {
        if segment.contains("+") {
            // "OP/Opening", "Ending & Credits": one thing under two names.
            let parts = segment.split(separator: "+").map { match($0.trimmingCharacters(in: .whitespaces)) }
            guard let first = parts.first ?? nil,
                  parts.allSatisfy({ $0?.kind == first.kind && $0?.certainty != .loose }) else { return nil }
            return first
        }
        var words = segment
        // "Opening Start", "OP2", "OP 1b", "ED1v2", "Ending 3".
        words = replacing(#" (?:start|starts|begin|begins)$"#, in: words, with: "")
        words = replacing(#" ?(?:\d{1,2}[a-c]?)?(?: ?v\d)?$"#, in: words, with: "")
        // "2nd Opening", "New OP", "Mixed ED".
        words = replacing(#"^(?:\d(?:st|nd|rd|th)|first|second|third|new|mixed) "#, in: words, with: "")
        // Without the credits it is still the song: "NCOP", "NC ED", "Creditless Opening".
        let creditless = #"^(?:nc|non credit|creditless|textless|clean) ?(?=(?:op|ed|opening|ending)$)"#
        if matches(creditless, words) {
            let isOpening = matches(#"(?:op|opening)$"#, words)
            return ChapterName(isOpening ? .opening : .ending, .exact, isSong: true)
        }
        return names[words]
    }

    // MARK: - Names

    /// Every name in plain words (see `segments(of:)`).
    private static let names: [String: ChapterName] = {
        var names: [String: ChapterName] = [:]
        func add(_ name: ChapterName, _ words: [String]) {
            for word in words { names[segments(of: word).joined(separator: " ")] = name }
        }
        add(ChapterName(.opening, .exact, isSong: true), [
            "OP", "Opening Theme", "Opening Theme Song", "Opening Song", "Opening Music", "Opening Animation",
            "Opening Movie", "OP Theme", "OP Song", "Theme Song", "Intro Song", "Intro Theme", "Intro Music",
            "オープニングテーマ", "オープニング曲", "オープニングアニメーション", "片头曲", "片頭曲",
        ])
        add(ChapterName(.opening, .exact), [
            "Opening Credits", "Opening Credit", "Opening Titles", "Opening Title", "Opening Title Sequence",
            "Opening Sequence", "Main Titles", "Main Title", "Main Title Sequence", "Title Sequence",
            "Intro Credits", "Intro Titles", "Intro Sequence", "オープニングクレジット",
            "Générique de début", "Générique d'ouverture", "Créditos iniciales", "Créditos iniciais",
            "Créditos de abertura", "Titoli di testa", "Начальные титры", "Napisy początkowe", "Úvodní titulky",
        ])
        add(ChapterName(.opening, .plain), [
            "Opening", "Titles", "オープニング", "片头", "片頭", "오프닝", "Опенинг", "Abertura", "Apertura", "Vorspann",
            "Sigla iniziale", "Sigla di apertura", "Czołówka", "Úvodní znělka",
        ])
        add(ChapterName(.opening, .loose), ["Intro", "Introduction"])

        add(ChapterName(.ending, .exact, isSong: true), [
            "ED", "Ending Theme", "Ending Theme Song", "Ending Song", "Ending Music", "Ending Animation",
            "ED Theme", "ED Song", "Closing Theme", "Closing Song", "Closing Music", "End Theme", "Outro Song", "Outro Theme",
            "エンディングテーマ", "エンディング曲", "エンディングアニメーション", "片尾曲",
        ])
        add(ChapterName(.ending, .exact), [
            "End Credits", "End Credit", "Ending Credits", "Ending Credit", "Closing Credits", "Final Credits",
            "Outro Credits", "End Titles", "End Title", "Ending Titles", "Closing Titles", "End Roll", "Staff Roll",
            "Credit Roll", "Credits Roll", "Staff Credits",
            "エンドロール", "エンドクレジット", "エンディングクレジット", "スタッフロール", "スタッフクレジット", "スタッフ・クレジット",
            "Abspann", "Générique de fin", "Créditos finales", "Créditos finais", "Titoli di coda",
            "Финальные титры", "Конечные титры", "Napisy końcowe", "Závěrečné titulky", "Aftiteling",
            "演职员表", "演職員表",
        ])
        add(ChapterName(.ending, .plain), [
            "Ending", "Closing", "Credits", "Credit", "The Credits", "エンディング", "片尾", "엔딩", "Эндинг", "Титры",
            "Encerramento", "Créditos", "Sigla finale", "Sigla di chiusura", "Závěrečná znělka",
        ])
        add(ChapterName(.ending, .loose), ["Outro"])
        return names
    }()

    private static let extras: [String: Extra] = {
        var extras: [String: Extra] = [:]
        func add(_ extra: Extra, _ words: [String]) {
            for word in words { extras[segments(of: word).joined(separator: " ")] = extra }
        }
        add(.recap, [
            "Recap", "Episode Recap", "Season Recap", "Story Recap", "Recap of Previous Episode", "Previously", "Previously on", "Previous Episode",
            "Last Time", "Last Time on", "Last Week", "Last Episode", "Last Season", "Summary", "Story So Far", "The Story So Far",
            "Road So Far", "The Road So Far", "Catch Up", "あらすじ", "前回のあらすじ", "前回まで", "前回までのあらすじ", "これまでのあらすじ", "前情提要", "지난 이야기",
            "Was bisher geschah", "Zusammenfassung", "Rückblick", "Résumé", "Précédemment", "Anteriormente", "Previamente", "Resumen", "Resumo",
            "Riassunto", "Negli episodi precedenti", "Nelle puntate precedenti", "Poprzednio", "W poprzednich odcinkach", "Streszczenie",
            "Rekapitulace", "Minule jste viděli", "V minulých dílech", "Ранее", "Краткое содержание", "В предыдущих сериях",
        ])
        add(.preview, [
            "Preview", "Previews", "PV", "Next", "Next Episode", "Next Ep", "Next Time", "Next Time on", "Next Week", "Next Episode Preview",
            "Next Ep Preview", "Preview of Next Episode", "Preview Next Episode", "Episode Preview", "Coming Up", "Coming Up Next", "Coming Soon",
            "Sneak Peek", "Up Next", "予告", "次回", "次回予告", "予告編", "预告", "預告", "下集预告", "下集預告", "예고", "다음 이야기",
            "Vorschau", "Nächste Folge", "Prochain épisode", "Prochainement", "Avance", "Próximo episodio", "Próximo capítulo", "Próximo episódio",
            "Prévia", "Prossimo episodio", "Prossimamente", "Anteprima", "Zapowiedź", "W następnym odcinku",
            "Ukázka", "Ukázka z příštího dílu", "Příště", "Анонс", "В следующей серии",
        ])
        return extras
    }()
}

extension PlaybackChapters {
    /// What a chapter name says on its own, whatever the file's other chapters are called.
    static func kind(ofName name: String) -> Kind? {
        ChapterName(name)?.kind
    }

    /// How long an anime opening runs: 90 s in nearly every file.
    static let songSeconds: ClosedRange<Double> = 80...100

    /// The chapters that are the opening (or the ending) by name, among the file's `chapters`.
    ///
    /// - The surest name wins: the "Intro" before an "OP" is the scene before the opening. It
    ///   does even when its own chapter is too long to be one, so the scene never takes its place.
    /// - An "Intro" that starts a file with anime names ("Part A", "ED") but no opening is that
    ///   same scene in an episode without one, unless it is as long as a song.
    /// - An ending starts in the second half: "Credits" at the start are the opening's.
    static func named(_ kind: Kind, in chapters: [PlaybackChapter]) -> [PlaybackChapter] {
        let half = (chapters.map(\.endSeconds).max() ?? 0) / 2
        let candidates = chapters.compactMap { chapter -> (chapter: PlaybackChapter, certainty: ChapterName.Certainty)? in
            guard let name = ChapterName(chapter.name), name.kind == kind,
                  chapter.durationSeconds >= minSegmentSeconds,
                  kind == .opening || chapter.startSeconds >= half else { return nil }
            return (chapter, name.certainty)
        }
        let surest = candidates.map(\.certainty).max()
        let longest = kind == .opening ? maxOpeningSeconds : maxEndingSeconds
        let named = candidates
            .filter { $0.certainty == surest && $0.chapter.durationSeconds <= longest }
            .map(\.chapter)
        guard let intro = named.first, isLeadingIntro(intro, in: chapters),
              !songSeconds.contains(intro.durationSeconds),
              chapters.contains(where: { ChapterName.isAnimeStyle($0.name) }) else { return named }
        return Array(named.dropFirst())
    }

    /// The recap and the look at the next episode by name: the recap in an episode's first half, the
    /// preview in its second. Only chapters as short as those are, never a whole recap episode.
    static func extras(in chapters: [PlaybackChapter]) -> [SkipInterval] {
        let half = (chapters.map(\.endSeconds).max() ?? 0) / 2
        func first(_ extra: ChapterName.Extra, type: String, _ isInPlace: (PlaybackChapter) -> Bool) -> SkipInterval? {
            chapters.first {
                isInPlace($0) && extraSeconds.contains($0.durationSeconds) && ChapterName.extra($0.name) == extra
            }.map { SkipInterval(startTime: $0.startSeconds, endTime: $0.endSeconds, type: type, provider: "chapters") }
        }
        return [
            first(.recap, type: "recap") { $0.endSeconds <= half },
            first(.preview, type: SkipInterval.previewType) { $0.startSeconds >= half },
        ].compactMap { $0 }
    }

    /// Whether `chapter` opens the file as "Intro": its opening, or the scene before it.
    private static func isLeadingIntro(_ chapter: PlaybackChapter, in chapters: [PlaybackChapter]) -> Bool {
        guard chapter == chapters.first, let name = ChapterName(chapter.name) else { return false }
        return name.kind == .opening && name.certainty == .loose
    }

    /// Whether `introDB`, measured on this episode, has the opening elsewhere than the "Intro"
    /// the file starts with: that chapter is then the scene before it.
    static func isSceneBeforeOpening(_ intro: SkipInterval, chapters: [PlaybackChapter], introDB: [SkipInterval]) -> Bool {
        guard intro.isIntro, let first = chapters.first, first.startSeconds == intro.startTime,
              isLeadingIntro(first, in: chapters),
              let opening = introDB.first(where: { $0.isIntro && $0.provider == "introdb" }) else { return false }
        let overlap = min(opening.endTime, intro.endTime) - max(opening.startTime, intro.startTime)
        return overlap < 0.5 * min(opening.endTime - opening.startTime, intro.endTime - intro.startTime)
    }

    /// The badge of each chapter in the list, by chapter id: from its name, or from the segment
    /// in use it lines up with (IntroDB's opening over an unnamed chapter).
    static func kinds(of chapters: [PlaybackChapter], segments: [SkipInterval]) -> [Int: Kind] {
        var kinds: [Int: Kind] = [:]
        for kind in [Kind.opening, .ending] {
            for chapter in named(kind, in: chapters) { kinds[chapter.id] = kind }
        }
        for chapter in chapters {
            let match = segments.first {
                abs($0.startTime - chapter.startSeconds) <= 3 && abs($0.endTime - chapter.endSeconds) <= 3
            }
            if let match, kinds[chapter.id] == nil {
                kinds[chapter.id] = match.isIntro ? .opening : (match.isEnding ? .ending : nil)
            } else if match == nil, isLeadingIntro(chapter, in: chapters), segments.contains(where: \.isIntro) {
                // The opening in use is another one: this is the scene before it.
                kinds[chapter.id] = nil
            }
        }
        return kinds
    }
}
