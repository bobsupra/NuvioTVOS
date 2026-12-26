import Foundation

/// A title that was said, and what else the words could be.
struct VoiceTitleRequest: Equatable {
    enum Kind: Equatable { case movie, series }
    /// Which film of several: "the second Shrek", "latest Harry Potter".
    enum Part: Equatable { case number(Int), latest }
    enum Episode: Equatable {
        /// "Episode 5" may leave the season open.
        case number(season: Int?, episode: Int)
        case season(Int), latestSeason
        /// The last one out, of one season when that was said.
        case latest(season: Int?)
        case random
    }

    var title: String
    /// "The movie Fargo": which of the two is meant.
    var kind: Kind?
    var part: Part?
    var episode: Episode?
    /// "Batman from 1989".
    var year: Int?
    /// "Play Shrek from the beginning".
    var isFromBeginning = false
    /// "Shrek movies": several are meant, so none is opened.
    var isMany = false
    /// The words with less taken off, the most complete first: a title may begin or end with a
    /// command word ("Play Dirty", "Search Party", "The Last Samurai").
    var alternatives: [String] = []
    /// Other forms of the title, for a language that bends names: "Kmotra" is "Kmotr".
    var forms: [String] = []
}

// MARK: - Reading

extension VoiceTitleRequest {
    private static let kindWords: [(String, Kind)] = [
        ("tv show", .series), ("tv series", .series), ("series", .series), ("show", .series), ("anime", .series),
        ("movie", .movie), ("film", .movie),
    ]
    private static let beginnings = [
        "from the beginning", "from the start", "from beginning", "from start", "from the top", "from scratch", "from minute one", "from the very beginning",
    ]
    private static let latestWords = ["latest", "newest", "most recent", "last", "new", "final"]
    private static let ordinals: [String: Int] = {
        let words = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth"]
        var all = Dictionary(uniqueKeysWithValues: words.enumerated().map { ($0.element, $0.offset + 1) })
        for number in 1...60 {
            all["\(number)" + ([1: "st", 2: "nd", 3: "rd"][(11...13).contains(number) ? 0 : number % 10] ?? "th")] = number
        }
        return all
    }()

    /// The title in "the movie Shrek", "Fargo the series", "Naruto season 2 episode 5", "the latest
    /// episode of One Piece", "the second Shrek" and "Batman from 1989".
    /// - Parameter isAlone: nothing says what to do with the title, so "some" belongs to it.
    init(_ words: VoiceWords, saidWhole: VoiceWords, isAlone: Bool = false) {
        self.title = ""
        var title = words
        var stages = [saidWhole, words]
        if let rest = title.before(Self.beginnings) { title = rest; isFromBeginning = true; stages.append(rest) }

        if let (rest, found) = Self.episode(in: title) { title = rest; episode = found; kind = .series }
        if !isAlone, let rest = title.after(["some"]) { title = rest; kind = .series }
        readKind(&title, isAlone: isAlone)
        if let rest = title.before(["movies", "films", "trilogy", "movie series", "film series"]) {
            title = rest.after(["all the", "all of the", "all", "every", "the"]) ?? rest
            kind = .movie
            isMany = true
        }

        if kind != .series, !isMany {
            let whole = title
            if let rest = Self.part(&title, endsToo: kind == .movie) {
                title = rest.words
                part = rest.part
                readKind(&title, isAlone: false)
                stages.append(whole)
                // "The new series Fallout".
                if kind == .series { part = nil }
            }
        }
        if let (rest, found) = Self.year(in: title) { stages.append(title); title = rest; year = found }

        let known = VoiceNicknames.title(title.text)
        self.title = known?.title ?? title.text
        kind = kind ?? known?.kind
        year = year ?? known?.year
        for whole in stages where whole != title && !alternatives.contains(whole.text) { alternatives.append(whole.text) }
    }

    init(title: String) {
        let known = VoiceNicknames.title(title)
        self.init(title: known?.title ?? title, kind: known?.kind, year: known?.year)
    }

    /// What Search looks among: "the second Shrek" is a film.
    var searchKind: Kind? { kind ?? (part == nil ? nil : .movie) }

    /// Whether one of `alternatives` is a title after all.
    func isNamed(_ whole: String, in candidates: [VoiceTitle.Candidate]) -> Bool {
        part != nil || episode != nil ? VoiceTitle.isName(whole, in: candidates) : VoiceTitle.hasExact(whole, in: candidates)
    }

    /// The same words as a title and nothing else.
    func whole(_ title: String) -> VoiceTitleRequest {
        VoiceTitleRequest(title: title, isFromBeginning: isFromBeginning)
    }

    private mutating func readKind(_ title: inout VoiceWords, isAlone: Bool) {
        for (word, wordKind) in Self.kindWords {
            let starts = ["the \(word) called", "a \(word) called", "\(word) called", "the \(word) named", "the \(word)", word]
            if let rest = title.after(starts) {
                // "Movie 43" said alone is the title itself.
                if isAlone, title.count == 2, title.plains[0] == word, VoiceNumber.value(title.plains[1]) != nil { return }
                title = rest
                kind = wordKind
                return
            }
            if let rest = title.before(["the \(word)", word]) { title = rest; kind = wordKind; return }
        }
    }

    // MARK: Parts and years

    /// "The second Shrek", "first movie of Shrek", "Shrek second (movie)", "the sequel to Shrek".
    private static func part(_ title: inout VoiceWords, endsToo: Bool) -> (words: VoiceWords, part: Part)? {
        if let rest = title.after(["the sequel to", "the sequel of", "sequel to", "sequel of"]) ?? title.before(["the sequel", "sequel"]) { return (rest, .number(2)) }
        if let first = title.plains.first, first == "part", title.count > 3, title.plains[2] == "of", let number = VoiceNumber.value(title.plains[1]) {
            return (title.suffix(title.count - 3), .number(Int(number)))
        }
        let links = ["movie", "film", "part", "one"].flatMap { word in ["of the", "in the", "from the", "of", "in", "from"].map { "\(word) \($0)" } }
        let words = title.after(["the"]) ?? title
        if let rest = words.after(latestWords) { return (rest.after(links) ?? rest, .latest) }
        if let first = words.plains.first, words.count > 1, let number = first == "original" ? 1 : ordinals[first] {
            let rest = words.suffix(words.count - 1)
            return (rest.after(links) ?? rest, .number(number))
        }
        guard endsToo, title.count > 1, let last = title.plains.last else { return nil }
        let rest = title.prefix(title.count - 1)
        if let number = ordinals[last] { return (rest.before(["the"]) ?? rest, .number(number)) }
        return ["latest", "newest"].contains(last) ? (rest.before(["the"]) ?? rest, .latest) : nil
    }

    private static func year(in title: VoiceWords) -> (VoiceWords, Int)? {
        func year(_ word: String?) -> Int? { word.flatMap { $0.count == 4 ? Int($0) : nil }.flatMap { (1900...2040).contains($0) ? $0 : nil } }
        guard title.count > 1 else { return nil }
        if let found = year(title.plains.last) {
            let rest = title.prefix(title.count - 1)
            return (rest.before(["from the year", "of the year", "from", "of", "in"]) ?? rest, found)
        }
        let words = title.after(["the"]) ?? title
        guard words.count > 1, let found = year(words.plains.first) else { return nil }
        return (words.suffix(words.count - 1), found)
    }

    // MARK: Episodes

    /// "Season 2 episode 5" with no title, about the series on screen. Nil when no certain one is
    /// named, as in "the next episode".
    static func episodeAlone(_ words: VoiceWords) -> Episode? { episode(words.plains)?.found }

    /// Takes "season 2 episode 5 of", "the latest episode of" or "season 2" off the title.
    private static func episode(in title: VoiceWords) -> (VoiceWords, Episode?)? {
        for of in title.plains.indices.reversed() where of > 0 && of + 1 < title.count && ["of", "from"].contains(title.plains[of]) {
            if let read = episode(Array(title.plains[..<of])) { return (title.suffix(title.count - of - 1), read.found) }
        }
        for start in title.plains.indices.dropFirst() {
            if let read = episode(Array(title.plains[start...])) { return (title.prefix(start), read.found) }
        }
        // Something else follows: "Naruto season 2 in English".
        for start in title.plains.indices.dropFirst() where ["season", "episode"].contains(title.plains[start]) {
            guard start + 1 < title.count, VoiceNumber.value(title.plains[start + 1]) != nil else { continue }
            let end = title.plains[start...].indices.reversed().first { episode(Array(title.plains[start...$0])) != nil }
            return (title.prefix(start), end.flatMap { episode(Array(title.plains[start...$0]))?.found })
        }
        return nil
    }

    /// Nil unless every word is about an episode or a season; nil in it when no certain one is named.
    private static func episode(_ words: [String]) -> (found: Episode?, Void)? {
        var season: Int?, episode: Int?
        var isLatestSeason = false, isLatest = false, isRandom = false, isAbout = false
        var index = 0
        func word(_ offset: Int) -> String? { index + offset < words.count ? words[index + offset] : nil }
        /// "5", "five" or "twenty five", and how many words it is.
        func number(_ offset: Int) -> (Int, Int)? {
            guard let first = word(offset), first != "a", first != "an", let value = VoiceNumber.value(first), value >= 1, value == value.rounded() else { return nil }
            if value >= 20, value < 100, Int(first) == nil, let next = word(offset + 1), Int(next) == nil, let unit = VoiceNumber.value(next), (1..<10).contains(unit) {
                return (Int(value + unit), 2)
            }
            return (Int(value), 1)
        }
        while let current = word(0) {
            let isSeason = ["season", "series"].contains(current), isEpisode = ["episode", "ep"].contains(current)
            if isSeason || isEpisode, let (value, length) = number(1) {
                if isSeason { season = value } else { episode = value }
                isAbout = true
                index += 1 + length
            } else if ["the", "of", "and", "a", "an", "some", "in", "from"].contains(current) {
                index += 1
            } else if let found = ordinals[current], let next = word(1), ["season", "episode"].contains(next) {
                if next == "season" { season = found } else { episode = found }
                isAbout = true
                index += 2
            } else if let latest = latestWords.first(where: { Array(words[index...].prefix($0.split(separator: " ").count)) == $0.split(separator: " ").map(String.init) }) {
                index += latest.split(separator: " ").count
                guard let next = word(0), ["season", "episode", "episodes"].contains(next) else { return nil }
                if next == "season" { isLatestSeason = true } else { isLatest = true }
                isAbout = true
                index += 1
            } else if ["next", "random", "any"].contains(current), let next = word(1), ["season", "episode", "episodes"].contains(next) {
                if current == "random" { isRandom = true }
                isAbout = true
                index += 2
            } else if ["episode", "episodes", "seasons"].contains(current) {
                isAbout = true
                index += 1
            } else if let match = current.wholeMatch(of: #/s(\d{1,2})(?:e(\d{1,4}))?|(\d{1,2})x(\d{1,3})|e(\d{1,4})/#) {
                season = (match.1 ?? match.3).flatMap { Int($0) } ?? season
                episode = (match.2 ?? match.4 ?? match.5).flatMap { Int($0) } ?? episode
                isAbout = true
                index += 1
            } else {
                return nil
            }
        }
        guard isAbout else { return nil }
        if isRandom { return (.random, ()) }
        if let episode { return (.number(season: season, episode: episode), ()) }
        if isLatest { return (.latest(season: season), ()) }
        if let season { return (.season(season), ()) }
        return (isLatestSeason ? .latestSeason : nil, ())
    }
}

// MARK: - Short names

/// What people call titles: "LOTR", "Game of Thrones" as "GOT", "Always Sunny".
enum VoiceNicknames {
    typealias Title = (title: String, kind: VoiceTitleRequest.Kind?, year: Int?)

    private static let series: [String: String] = [
        "got": "Game of Thrones", "hotd": "House of the Dragon", "himym": "How I Met Your Mother", "himyf": "How I Met Your Father",
        "tbbt": "The Big Bang Theory", "big bang": "The Big Bang Theory", "twd": "The Walking Dead", "ftwd": "Fear the Walking Dead",
        "bcs": "Better Call Saul", "tlou": "The Last of Us", "ahs": "American Horror Story", "oitnb": "Orange Is the New Black",
        "b99": "Brooklyn Nine-Nine", "brooklyn 99": "Brooklyn Nine-Nine", "svu": "Law & Order: Special Victims Unit",
        "law and order svu": "Law & Order: Special Victims Unit", "snl": "Saturday Night Live", "ncis la": "NCIS: Los Angeles",
        "always sunny": "It's Always Sunny in Philadelphia", "its always sunny": "It's Always Sunny in Philadelphia", "iasip": "It's Always Sunny in Philadelphia",
        "ofmd": "Our Flag Means Death", "handmaids tale": "The Handmaid's Tale", "tng": "Star Trek: The Next Generation",
        "star trek tng": "Star Trek: The Next Generation", "ds9": "Star Trek: Deep Space Nine", "star trek ds9": "Star Trek: Deep Space Nine",
        "snw": "Star Trek: Strange New Worlds", "house md": "House", "dr house": "House", "spongebob": "SpongeBob SquarePants",
        "csi": "CSI: Crime Scene Investigation", "atla": "Avatar: The Last Airbender", "last airbender": "Avatar: The Last Airbender",
        "aot": "Attack on Titan", "snk": "Attack on Titan", "dbz": "Dragon Ball Z", "dbs": "Dragon Ball Super", "dbgt": "Dragon Ball GT",
        "fma": "Fullmetal Alchemist", "fmab": "Fullmetal Alchemist: Brotherhood", "jjk": "Jujutsu Kaisen", "mha": "My Hero Academia",
        "bnha": "My Hero Academia", "csm": "Chainsaw Man", "hxh": "Hunter x Hunter", "hunter hunter": "Hunter x Hunter", "opm": "One-Punch Man",
        "sao": "Sword Art Online", "nge": "Neon Genesis Evangelion", "evangelion": "Neon Genesis Evangelion", "spy family": "Spy x Family",
        "danmachi": "Is It Wrong to Try to Pick Up Girls in a Dungeon?", "slime": "That Time I Got Reincarnated as a Slime",
    ]
    private static let any: [String: String] = [
        "lotr": "The Lord of the Rings", "hp": "Harry Potter", "potc": "Pirates of the Caribbean", "bttf": "Back to the Future",
        "gotg": "Guardians of the Galaxy", "mib": "Men in Black", "tmnt": "Teenage Mutant Ninja Turtles", "wwdits": "What We Do in the Shadows",
        "gits": "Ghost in the Shell",
    ]
    private static let countries: [String: (String, Int)] = [
        "office us": ("The Office", 2005), "us office": ("The Office", 2005), "american office": ("The Office", 2005),
        "office uk": ("The Office", 2001), "uk office": ("The Office", 2001), "british office": ("The Office", 2001),
        "shameless us": ("Shameless", 2011), "us shameless": ("Shameless", 2011), "shameless uk": ("Shameless", 2004), "uk shameless": ("Shameless", 2004),
        "house of cards us": ("House of Cards", 2013), "house of cards uk": ("House of Cards", 1990),
    ]

    static func title(_ said: String) -> Title? {
        let words = joined(VoiceTitle.withoutArticle(VoiceTitle.key(said)).split(separator: " ").map(String.init))
        let key = words.joined(separator: " ")
        if let (title, year) = countries[key] { return (title, .series, year) }
        if let title = series[key] { return (title, .series, nil) }
        if let title = any[key] { return (title, nil, nil) }
        // "LOTR 2", "Back to the Future part 2" as "BTTF part 2".
        guard words.count > 1, let title = any[words[0]] else { return nil }
        let rest = words.dropFirst()
        guard let number = rest.last.flatMap({ Int($0) }), rest.count == 1 || (rest.count == 2 && rest.first == "part") else { return nil }
        return ("\(title) \(number)", nil, nil)
    }

    /// Letters said one by one: "G O T" → "got".
    private static func joined(_ words: [String]) -> [String] {
        var all: [String] = [], letters: [String] = []
        func end() {
            if letters.count > 1 { all.append(letters.joined()) } else { all += letters }
            letters = []
        }
        for word in words {
            if word.count == 1, word.first?.isLetter == true { letters.append(word) } else { end(); all.append(word) }
        }
        end()
        return all
    }
}
