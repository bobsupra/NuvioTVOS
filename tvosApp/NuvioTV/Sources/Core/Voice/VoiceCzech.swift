import Foundation

/// A first set of commands in Czech, said into a phone's microphone: turned into the English ones
/// `VoiceCommand` knows. What isn't one of them stays as it was said, which is a title to find.
enum VoiceCzech {
    static func isCzech(_ language: String?) -> Bool { language?.lowercased().hasPrefix("cs") == true }

    // Without accents, as `VoiceWords` compares.
    private static let phrases: [String: String] = {
        var all: [String: String] = [:]
        func add(_ english: String, _ czech: [String]) { for words in czech { all[words] = english } }
        add("pause", ["pauza", "pauzni", "pauzni to", "dej pauzu", "pozastav", "pozastav to", "pozastavit"])
        add("play", ["prehraj", "prehrat", "hraj", "pust", "pust to", "prehraj to", "spust to"])
        add("continue", ["pokracuj", "pokracovat", "pokracuj dal"])
        add("continue watching", ["pokracuj ve sledovani", "pokracovat ve sledovani", "pokracuj kde jsem skoncil", "pust co jsem mel rozkoukane"])
        add("stop", ["stop", "zastav", "zastav to", "zastavit", "ukonci", "ukonci to", "ukoncit prehravani", "ukonci prehravani", "vypni to", "zastav prehravani"])
        add("next episode", ["dalsi dil", "dalsi epizoda", "dalsi epizodu", "pust dalsi dil", "prehraj dalsi dil", "pust dalsi epizodu", "nasledujici dil"])
        add("previous episode", ["predchozi dil", "minuly dil", "predchozi epizoda", "pust predchozi dil", "pust minuly dil"])
        add("skip intro", ["preskoc uvod", "preskoc intro", "preskoc znelku", "preskoc uvodni znelku", "preskoc opening", "preskoc ending", "preskoc zaverecne titulky", "preskoc to", "preskocit uvod", "preskocit intro"])
        add("skip credits", ["preskoc titulky", "preskoc konec", "preskocit titulky"])
        add("go to the post credits scene", ["scena po titulcich", "jdi na scenu po titulcich", "preskoc na scenu po titulcich", "je po titulcich scena", "scena mezi titulky"])
        add("the opening is wrong", ["znelka nesedi", "uvod nesedi", "opening nesedi", "spatne misto znelky"])
        add("the credits are wrong", ["titulky filmu nesedi", "konec nesedi", "zaverecne titulky nesedi", "ending nesedi"])
        add("mark the opening", ["oznac uvod", "oznac znelku", "oznacit uvod", "oznac opening", "oznac uvod rucne"])
        add("mark the ending", ["oznac konec", "oznac zaver", "oznac ending", "oznac titulky", "oznacit konec", "oznac konec rucne"])
        add("mark the recap", ["oznac rekapitulaci", "oznac recap", "oznac shrnuti", "oznacit rekapitulaci", "oznac rekapitulaci rucne"])
        add("mark the scene", ["oznac scenu", "oznac scenu v titulcich"])
        add("mark by hand", ["oznac rucne", "oznacit rucne", "rucni oznaceni"])
        add("remove my times", ["smaz moje casy", "odstran moje casy", "zrus moje casy"])
        add("restart", ["od zacatku", "pust to od zacatku", "prehraj to od zacatku", "znovu", "jeste jednou"])
        add("go back", ["zpet", "jdi zpet", "vrat se", "zavri", "zavri to", "zavrit"])
        add("never mind", ["nic", "zrusit", "zrus to", "nevadi", "nech to byt"])
        add("home", ["domu", "domov", "jdi domu", "uvodni obrazovka", "hlavni obrazovka", "jdi na hlavni obrazovku"])
        add("search", ["hledani", "vyhledavani", "otevri hledani", "otevri vyhledavani"])
        add("open library", ["knihovna", "knihovnu", "moje knihovna", "otevri knihovnu", "ukaz knihovnu"])
        add("open calendar", ["kalendar", "otevri kalendar", "ukaz kalendar"])
        add("settings", ["nastaveni", "otevri nastaveni", "ukaz nastaveni"])
        add("downloads", ["stahovani", "stazene", "otevri stahovani", "otevri stazene", "ukaz stahovani", "co se stahuje"])
        add("live tv", ["televize", "ziva televize", "otevri televizi", "zapni televizi", "pust televizi"])
        add("surprise me", ["prekvap me", "neco pust", "pust neco", "vyber neco", "co mam sledovat"])
        add("what's on today", ["co je dnes", "co vychazi dnes", "co dnes vychazi", "co se dnes vysila", "co se vysila dnes", "co je dnes noveho"])
        add("what's on tomorrow", ["co je zitra", "co vychazi zitra", "co zitra vychazi", "co se zitra vysila", "co se vysila zitra", "co bude zitra"])
        add("turn on subtitles", ["zapni titulky", "zapnout titulky"])
        add("turn off subtitles", ["vypni titulky", "vypnout titulky", "bez titulku"])
        add("open subtitles", ["titulky", "otevri titulky", "ukaz titulky", "vyber titulky"])
        add("open audio", ["zvuk", "zvukova stopa", "zvukove stopy", "zmen zvuk", "zmen jazyk"])
        add("open episodes", ["dily", "epizody", "seznam dilu", "ukaz dily"])
        add("open sources", ["zdroje", "zmen zdroj", "jiny zdroj"])
        add("faster", ["rychleji", "zrychli"])
        add("slower", ["pomaleji", "zpomal"])
        add("normal speed", ["normalni rychlost", "normalne"])
        add("what can i say", ["co muzu rict", "co mohu rict", "prikazy", "povely", "napoveda"])
        add("pause the downloads", ["pozastav stahovani"])
        add("resume the downloads", ["pokracuj ve stahovani", "pokracuj stahovani"])
        add("stop the downloads", ["zastav stahovani", "zrus stahovani"])
        add("download this", ["stahni to", "stahni tohle", "stahni tento film", "stahni tenhle dil", "stahni"])
        return all
    }()

    /// The longest that fits is taken.
    private static let verbs: [(String, [String])] = [
        ("play", ["prehraj mi", "prehraj", "prehrat", "pust mi", "pust", "pustit", "spust", "zahraj", "chci videt", "chci se divat na"]),
        ("open", ["otevri", "otevrit", "ukaz mi", "ukaz", "zobraz", "jdi na", "prejdi na", "detail"]),
        ("search for", ["najdi mi", "najdi", "najit", "hledej", "hledat", "vyhledej", "vyhledat"]),
        ("download", ["stahni mi", "stahni", "stahnout"]),
    ]
    private static let kinds: [(String, [String])] = [("the movie", ["film", "filmy"]), ("the series", ["serial", "anime", "poradu", "porad"])]
    private static let numbers: [String: Int] = {
        var all: [String: Int] = [:]
        for (index, words) in [
            ["jedna", "jeden", "jednu", "prvni"], ["dva", "dve", "druha", "druhy", "druhou"], ["tri", "treti"], ["ctyri", "ctvrta", "ctvrty", "ctvrtou"],
            ["pet", "pata", "paty", "patou"], ["sest", "sesta", "sesty", "sestou"], ["sedm", "sedma", "sedmy", "sedmou"], ["osm", "osma", "osmy", "osmou"],
            ["devet", "devata", "devaty", "devatou"], ["deset", "desata", "desaty", "desatou"], ["jedenact", "jedenacty"], ["dvanact", "dvanacty"],
        ].enumerated() { for word in words { all[word] = index + 1 } }
        for (word, number) in [("patnact", 15), ("dvacet", 20), ("tricet", 30), ("ctyricet", 40), ("padesat", 50), ("sedesat", 60), ("devadesat", 90)] { all[word] = number }
        return all
    }()
    private static let seasons: Set<String> = ["serie", "serii", "rada", "radu", "sezona", "sezonu", "sezone"]
    private static let episodes: Set<String> = ["dil", "dilu", "epizoda", "epizodu", "cast"]
    private static let units: [String: String] = [
        "sekund": "seconds", "sekundy": "seconds", "sekundu": "seconds", "vterin": "seconds", "vteriny": "seconds", "vterinu": "seconds",
        "minut": "minutes", "minuty": "minutes", "minutu": "minutes", "hodin": "hours", "hodiny": "hours", "hodinu": "hours",
    ]

    /// Whether the words as a whole are a command: one that has nothing to do now is still no title in English.
    static func isPhrase(_ said: String) -> Bool { phrases[VoiceWords(said).plain] != nil }

    /// The command in English; words that are none come back as they are.
    static func english(_ said: String) -> String {
        let words = VoiceWords(said).dropping(starts: ["prosim te", "prosim", "nuvio", "hej"]).dropping(ends: ["prosim", "prosim te"])
        if let phrase = phrases[words.plain] { return phrase }
        if let jump = jump(words) { return jump }
        for (verb, starts) in verbs {
            guard let rest = words.after(starts) else { continue }
            if let place = phrases[rest.plain], verb == "open" { return place }
            return "\(verb) \(title(rest))"
        }
        return title(words)
    }

    /// "Posuň o 30 sekund dopředu", "minutu zpět", "přetoč na 10 minut".
    private static func jump(_ words: VoiceWords) -> String? {
        let moves = ["pretoc", "pretocit", "posun", "posun se", "skoc", "jdi", "vrat", "vrat se"]
        let rest = words.after(moves) ?? words
        guard let unit = rest.plains.firstIndex(where: { units[$0] != nil }) else {
            switch (rest != words, rest.plain) {
            case (true, "dopredu"), (true, "dal"): return "skip forward"
            case (true, "dozadu"), (true, "zpatky"): return "skip back"
            default: return nil
            }
        }
        let amount = unit > 0 ? number(rest.plains[unit - 1]) : 1
        guard let amount else { return nil }
        let around = Set(rest.plains.enumerated().filter { $0.offset != unit && $0.offset != unit - 1 }.map(\.element))
        // Any other word, and it is a title: "Sedm minut po půlnoci".
        guard around.isSubset(of: ["o", "na", "dopredu", "dozadu", "zpet", "zpatky", "dal"]), rest != words || !around.isEmpty else { return nil }
        let length = "\(amount) \(units[rest.plains[unit]]!)"
        if !around.isDisjoint(with: ["dozadu", "zpet", "zpatky"]) || words.plains.first == "vrat" { return "skip back \(length)" }
        return around.contains("na") ? "go to \(length)" : "skip forward \(length)"
    }

    private static func number(_ word: String) -> Int? { Int(word) ?? numbers[word] }

    /// "Seriál Simpsonovi druhá série pátý díl od začátku" with the words `VoiceTitleRequest` reads.
    private static func title(_ words: VoiceWords) -> String {
        var words = words, start = "", end = ""
        if let rest = words.before(["od zacatku"]) {
            words = rest
            end = " from the beginning"
        }
        if let rest = words.before(["posledni dil", "nejnovejsi dil"]) ?? words.after(["posledni dil", "nejnovejsi dil"]) { return "the latest episode of \(title(rest))" }
        var said: [(String, Int)] = []
        while words.count > 1 {
            let last = words.plains[words.count - 1], before = words.plains[words.count - 2]
            guard let kind = [(last, before), (before, last)].compactMap({ word, value -> (String, Int)? in
                guard let value = number(value) else { return nil }
                return seasons.contains(word) ? ("season", value) : episodes.contains(word) ? ("episode", value) : nil
            }).first else { break }
            said.insert(kind, at: 0)
            words = words.prefix(words.count - 2)
        }
        if !said.isEmpty { end = said.sorted { $0.0 > $1.0 }.map { " \($0.0) \($0.1)" }.joined() + end }
        for (kind, names) in kinds {
            guard let rest = words.after(names) else { continue }
            words = rest
            start = said.isEmpty ? "\(kind) " : ""
        }
        return start + words.text + end
    }

    // MARK: Titles

    /// "Pusť Hru o trůny" asks for "Hra o trůny": the forms the title may have on its own.
    static func names(for title: String) -> [String] {
        let words = title.split(separator: " ").map(String.init)
        guard let first = words.first, first.count > 2 else { return [] }
        // Adjectives go with the noun after them: "Perníkového tátu".
        let adjective: String? = first.hasSuffix("ého") ? first.dropLast(3) + "ý" : first.hasSuffix("ího") ? first.dropLast(3) + "í" : first.hasSuffix("ou") ? first.dropLast(2) + "á" : nil
        let index = adjective != nil && words.count > 1 ? 1 : 0
        var found: [String] = []
        for noun in nominatives(words[index]) + (index == 1 ? [words[1]] : []) {
            var changed = words
            if index == 1 { changed[0] = adjective! }
            changed[index] = noun
            found.append(changed.joined(separator: " "))
        }
        if index == 0, let adjective { found.append(([adjective] + words.dropFirst()).joined(separator: " ")) }
        return found.filter { $0 != title }
    }

    private static func nominatives(_ word: String) -> [String] {
        guard word.count > 2, let last = word.last else { return [] }
        let stem = String(word.dropLast())
        switch last {
        case "u": return [stem + "a"]
        case "a":
            // "Zaklínačka" stays; "otce" and "vlka" lose it, "Pinka" may have lost an "e" too.
            guard let end = stem.last, !"aeiouy".contains(end) else { return [stem] }
            return [stem, String(stem.dropLast()) + "e" + String(end)]
        case "e": return [stem, String(stem.dropLast()) + "e" + String(stem.suffix(1)), stem + "é"]
        case "i": return [stem + "e"]
        case "y": return [stem + "i", stem + "ové"]
        default: return []
        }
    }
}
