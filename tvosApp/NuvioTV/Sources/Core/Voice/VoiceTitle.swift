import Foundation

/// Finds the title that was said among search results.
enum VoiceTitle {
    /// What a result is judged by.
    struct Candidate: Equatable {
        let name: String
        let isSeries: Bool
        let year: Int?
        /// Its English name, when the catalog is in another language.
        var englishName: String?
        /// Its place among the best known of its kind, when that is known.
        var rank: Int?

        fileprivate var names: [String] { [name, englishName].compactMap { $0 } }
    }

    /// How a title's name fits the words, the best first.
    enum Fit: Int, Comparable {
        case exact
        /// Without "the", or as people call a sequel: "godfather 2".
        case loose
        /// "Endgame", "The Last Crusade": the end of a longer name.
        case ending
        /// "Demon Slayer", "Star Wars": what comes before the colon.
        case beginning
        /// "Last Week Tonight": the beginning of a longer name.
        case longer
        /// A letter or two off: "Better Call Soul".
        case close

        static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }
        /// How much a title's popularity counts.
        fileprivate var weight: Double {
            switch self {
            case .exact: 3
            case .loose, .close: 1
            case .ending, .beginning, .longer: 0.5
            }
        }
        /// The name goes on, as those of a whole film series do.
        fileprivate var goesOn: Bool { self == .beginning || self == .longer }
    }

    /// One title that has the name that was said. Add-ons list it more than once.
    struct Contender: Equatable {
        /// Where it is among the results, first the one to open.
        var indices: [Int]
        let isSeries: Bool
        var rank: Int
        let fit: Fit
    }

    private static let numbers = [
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
        "eleven": "11", "twelve": "12", "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18",
        "nineteen": "19", "twenty": "20", "ii": "2", "iii": "3", "iv": "4", "vi": "6", "vii": "7", "viii": "8", "ix": "9",
        "doctor": "dr", "mister": "mr", "versus": "vs", "saint": "st",
    ]
    /// What a sequel's number follows.
    private static let partWords: Set<String> = ["part", "pt", "volume", "vol", "chapter", "episode"]

    /// "Spider-Man: No Way Home" and "spider man no way home" are the same title, as are
    /// "Rocky II" and "rocky two".
    static func key(_ title: String) -> String {
        let words = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "+", with: " plus ")
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "²", with: " 2").replacingOccurrences(of: "³", with: " 3")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.map { numbers[$0] ?? $0 }
        // "Rocky V" and "Saw X" are numbers, "Batman v Superman" and "Hunter x Hunter" are not.
        return words.enumerated().map { index, word in
            guard index > 0, ["i", "v", "x"].contains(word) else { return word }
            if partWords.contains(words[index - 1]) || (index == words.count - 1 && word != "i") { return ["i": "1", "v": "5", "x": "10"][word]! }
            return word == "v" ? "vs" : word
        }.joined(separator: " ")
    }

    static func hasExact(_ title: String, in candidates: [Candidate]) -> Bool {
        let said = key(title)
        return !said.isEmpty && candidates.contains { $0.names.contains { key($0) == said } }
    }

    /// Whether the words are a title's name or a part of it: "The Last Jedi" is a film, "the last
    /// Shrek" the last of several.
    static func isName(_ title: String, in candidates: [Candidate]) -> Bool {
        let said = key(title)
        return candidates.contains { candidate in
            candidate.names.contains { name in
                fit(name, said: said) != nil || withoutArticle(key(name)).hasPrefix(withoutArticle(said) + " ")
            }
        }
    }

    /// Whether one of `contenders` has the name itself, not only the beginning of its own.
    static func isNamed(_ contenders: [Contender]) -> Bool { contenders.contains { !$0.fit.goesOn } }

    private static func fit(_ name: String, said: String) -> Fit? {
        let whole = key(name), base = withoutArticle(said)
        if whole == said { return .exact }
        if withoutArticle(whole) == base { return .loose }
        if let part = sequel(said), let own = sequel(named: name), own.base == part.base, own.number == part.number { return .loose }
        guard base.contains(" ") || base.count >= 5 else { return nil }
        let pieces = pieces(name).map { withoutArticle(key($0)) }
        if pieces.count > 1, pieces.dropFirst().contains(base), base.contains(" ") || base.count >= 7 { return .ending }
        if base.contains(" "), base.count >= 8, whole.hasSuffix(" " + base) { return .ending }
        if pieces.count > 1, pieces[0] == base { return .beginning }
        return withoutArticle(whole).hasPrefix(base + " ") ? .longer : nil
    }

    /// The titles that have the name that was said, the best known first.
    static func contenders(_ title: String, kind: VoiceTitleRequest.Kind?, year: Int? = nil, in candidates: [Candidate]) -> [Contender] {
        let said = key(title)
        guard !said.isEmpty else { return [] }
        let allowed = candidates.indices.filter { index in
            (kind == nil || candidates[index].isSeries == (kind == .series)) && (year == nil || candidates[index].year == year)
        }
        var found = allowed.compactMap { index in candidates[index].names.compactMap { fit($0, said: said) }.min().map { (index, $0) } }
        if found.isEmpty {
            found = allowed.filter { candidates[$0].names.contains { isClose(key($0), said) } }.map { ($0, .close) }
        }

        var contenders: [(year: Int?, contender: Contender)] = []
        for (index, fit) in found {
            let candidate = candidates[index]
            // Catalogs list films and series each with the best known first.
            let rank = candidate.rank ?? candidates[..<index].count { $0.isSeries == candidate.isSeries }
            if let same = contenders.firstIndex(where: {
                $0.contender.isSeries == candidate.isSeries && $0.contender.fit == fit
                    && ($0.year == nil || candidate.year == nil || $0.year == candidate.year)
            }) {
                contenders[same].contender.indices.append(index)
                contenders[same].contender.rank = min(contenders[same].contender.rank, rank)
                contenders[same].year = contenders[same].year ?? candidate.year
            } else {
                contenders.append((candidate.year, Contender(indices: [index], isSeries: candidate.isSeries, rank: rank, fit: fit)))
            }
        }
        return contenders.map(\.contender).enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
    }

    /// The contender that was meant: "Godfather" is the famous film, not the little known one
    /// without "the". Nil when several are level and the viewer has to choose.
    /// - Parameter popularity: how popular each contender is, 0 when that is not known.
    static func best(of contenders: [Contender], popularity: [Double]) -> Int? {
        /// How much more popular one has to be to outweigh the other kind, or others called alike.
        let clearly = 2.0
        func weight(_ index: Int) -> Double { popularity[index] * contenders[index].fit.weight }
        let longer = contenders.indices.filter { contenders[$0].fit.goesOn }.sorted { popularity[$0] > popularity[$1] }
        let named = contenders.indices.filter { !contenders[$0].fit.goesOn }
        // "Demon Slayer" is one series, "Star Wars" many films.
        let rival = longer.first
        let isAlone = longer.count == 1 || (longer.count > 1 && popularity[longer[0]] > popularity[longer[1]] * clearly)
        guard !named.isEmpty else { return isAlone ? rival : nil }

        func best(series: Bool) -> Int? {
            let same = named.filter { contenders[$0].isSeries == series }
            guard let known = same.map(weight).max() else { return nil }
            // Of two that are level the one that is listed first, unless it only sounds like it.
            return same.filter { weight($0) * clearly >= known }.min {
                (contenders[$0].fit, contenders[$0].rank, $0) < (contenders[$1].fit, contenders[$1].rank, $1)
            }
        }
        var winner = best(series: false) ?? best(series: true)
        if let film = best(series: false), let series = best(series: true) {
            if weight(film) > weight(series) * clearly {
                winner = film
            } else if weight(series) > weight(film) * clearly {
                winner = series
            } else if contenders[film].fit == contenders[series].fit, contenders[film].rank != contenders[series].rank {
                winner = contenders[film].rank < contenders[series].rank ? film : series
            } else {
                winner = nil
            }
        }
        guard let winner else { return nil }
        // "Frieren" is also a little known film from 1996, "The Lord of the Rings" one from 1978.
        if let rival, popularity[winner] <= 0.3, popularity[rival] > max(0.1, popularity[winner] * 5) {
            return isAlone && (popularity[winner] < 0.1 || contenders[winner].fit == .ending) ? rival : nil
        }
        // Hardly known, and others were listed before it: "James Bond" is a film too.
        return popularity.contains { $0 > 0 } && popularity[winner] < 0.05 && contenders[winner].rank > 2 ? nil : winner
    }

    /// How popular a title is, by two counts: what is looked up now, which old series lead as well,
    /// and how many people watch it.
    static func popularity(looked: Double?, watched: Double?) -> Double { min(looked ?? 0, 0.3) + (watched ?? 0) / 50 }

    // MARK: Film series

    /// A film that may be one of several.
    struct Film {
        let names: [String]
        let popularity: Double
        /// "2001-05-18"; little known ones have a year only.
        let released: String?
        let minutes: Int?
        let genres: [String]
    }

    /// "The first Shrek", "the third Harry Potter", "the latest Mission: Impossible": by the number in
    /// the name, else in the order they came out. Fan films, specials and documentaries don't count.
    /// Nil for those whose films are not called alike.
    static func film(_ part: VoiceTitleRequest.Part, of title: String, in films: [Film], today: String) -> Int? {
        let base = withoutArticle(key(title))
        guard !["fast and furious", "james bond", "marvel", "dc"].contains(base) else { return nil }
        func number(_ film: Film) -> Int? { film.names.lazy.compactMap(sequel(named:)).first { $0.base == base }?.number }
        func isNamed(_ index: Int) -> Bool { films[index].names.contains { withoutArticle(key($0)) == base } }
        let whole = films.indices.filter { index in
            let film = films[index]
            // "Kingdom of the Planet of the Apes" too.
            func belongs(_ name: String) -> Bool {
                let name = withoutArticle(key(name)) + " "
                // The one film whose series is another "Avatar".
                if base == "avatar", name.contains("last airbender") { return false }
                return name.hasPrefix(base + " ") || (base.contains(" ") && name.contains(" " + base + " "))
            }
            return (number(film) != nil || film.names.contains(where: belongs))
                && (film.released?.count ?? 0) >= 10 && (film.minutes ?? (film.popularity > 0.3 ? 90 : 0)) >= 60
                && !film.genres.isEmpty && Set(film.genres).isDisjoint(with: ["Documentary", "Short", "Talk-Show", "Music"])
        }
        let known = whole.map { films[$0].popularity }.sorted(by: >)
        guard !known.isEmpty else { return nil }
        let enough = max(0.1, min(0.28, known[min(2, known.count - 1)] / 4))
        var real = whole.filter { films[$0].popularity >= enough || number(films[$0]) != nil }.sorted { films[$0].released! < films[$1].released! }
        func numbered(_ wanted: Int) -> Int? { real.filter { number(films[$0]) == wanted }.max { films[$0].popularity < films[$1].popularity } }
        // "Rocky", not "The Rocky Horror Picture Show" from the year before. "Dune" is the one that
        // "Dune: Part Two" follows, not the one from 1984.
        let second = numbered(2)
        let first = real.firstIndex(where: isNamed).map { first in
            second.flatMap { second in real.lastIndex { isNamed($0) && films[$0].released! < films[second].released! } } ?? first
        }
        if let first { real.removeFirst(first) }
        switch part {
        case .number(let wanted):
            if wanted > 1, let film = numbered(wanted) { return film }
            return real.indices.contains(wanted - 1) ? real[wanted - 1] : nil
        case .latest:
            return real.last { films[$0].released!.prefix(10) <= today }
        }
    }

    /// "Harry Potter 2", which no film is called: the title and which one of its films.
    static func numbered(_ title: String) -> (title: String, number: Int)? {
        sequel(key(title)).map { ($0.base, $0.number) }
    }

    // MARK: Episodes

    /// The episode that was said among a series' own; nil when it has none such.
    /// - Parameter watching: the season the viewer is in.
    static func episode(
        _ wanted: VoiceTitleRequest.Episode, in all: [(season: Int, episode: Int, released: String?)], watching: Int?, today: String,
        random: (Range<Int>) -> Int = { Int.random(in: $0) }
    ) -> Int? {
        let numbered = all.indices.filter { all[$0].season > 0 }
        let regular = (numbered.isEmpty ? Array(all.indices) : numbered).sorted { (all[$0].season, all[$0].episode) < (all[$1].season, all[$1].episode) }
        // Episodes that are only announced may have no date.
        let hasDates = regular.contains { all[$0].released != nil }
        let out = regular.filter { index in all[index].released.map { $0.prefix(10) <= today } ?? !hasDates }
        func first(of season: Int?) -> Int? { regular.first { all[$0].season == season } }
        switch wanted {
        case .number(let season?, let episode): return regular.first { all[$0].season == season && all[$0].episode == episode }
        case .number(nil, let episode):
            let season = watching ?? regular.first.map { all[$0].season }
            // "One Piece episode 1000" counts from the first one.
            return regular.first { all[$0].season == season && all[$0].episode == episode } ?? (regular.indices.contains(episode - 1) ? regular[episode - 1] : nil)
        case .season(let season): return first(of: season)
        case .latestSeason: return first(of: out.last.map { all[$0].season })
        case .latest(let season): return out.last { season == nil || all[$0].season == season }
        case .random: return out.isEmpty ? nil : out[random(0..<out.count)]
        }
    }

    /// "The Godfather Part II" and "Kill Bill: Vol. 2" the way they are said: "godfather 2", "kill bill 2".
    private static func sequel(_ key: String) -> (base: String, number: Int)? {
        var words = key.split(separator: " ").map(String.init)
        guard words.count > 1, let number = Int(words.removeLast()), (1...20).contains(number) else { return nil }
        if words.count > 1, let last = words.last, partWords.contains(last) { words.removeLast() }
        return (withoutArticle(words.joined(separator: " ")), number)
    }

    /// The same of a name that may go on after the number: "Terminator 2: Judgment Day".
    private static func sequel(named name: String) -> (base: String, number: Int)? {
        let pieces = pieces(name)
        return pieces.indices.lazy.compactMap { sequel(key(pieces[...$0].joined(separator: " "))) }.first
    }

    /// "Star Wars", "Episode IV" and "A New Hope".
    private static func pieces(_ name: String) -> [String] {
        name.replacingOccurrences(of: " - ", with: ":").replacingOccurrences(of: " – ", with: ":").split(separator: ":").map(String.init)
    }

    static func withoutArticle(_ key: String) -> String {
        for article in ["the ", "a ", "an "] where key.hasPrefix(article) { return String(key.dropFirst(article.count)) }
        return key
    }

    /// One letter off in a longer name, two in a long one. "Alien" and "Aliens" stay apart.
    static func isClose(_ a: String, _ b: String) -> Bool {
        // "Dune: Part Two" is not "Dune: Part One" misheard.
        func numbers(_ key: String) -> [Substring] { key.split(separator: " ").filter { Int($0) != nil } }
        let length = min(a.count, b.count)
        guard length >= 7, abs(a.count - b.count) <= 2, numbers(a) == numbers(b) else { return false }
        return distance(Array(a), Array(b)) <= (length >= 13 ? 2 : 1)
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var previous = row[0]
            row[0] = i + 1
            for j in b.indices {
                let cost = min(row[j + 1] + 1, row[j] + 1, previous + (a[i] == b[j] ? 0 : 1))
                previous = row[j + 1]
                row[j + 1] = cost
            }
        }
        return row[b.count]
    }
}
