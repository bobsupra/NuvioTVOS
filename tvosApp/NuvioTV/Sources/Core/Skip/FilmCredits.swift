import CoreGraphics
import Foundation
import Vision

/// What one picture of the film shows.
struct CreditsPicture: Equatable, Sendable {
    /// Seconds in the film.
    var time: Double
    /// Rows of text: names next to each other are one.
    var rows: Int
    /// Pieces of text.
    var count: Int
    /// The highest text's place, from 0 at the bottom to 1 at the top.
    var top: Double
    /// Share of dark pixels.
    var dark: Double
    /// Share of pixels within one narrow band of brightness: a plain background, whatever its colour.
    var flat: Double
    var text: String
    /// Whether other pictures may lie between this one and the asked time (a file without an index).
    var isNearby = false

    /// Reads the picture with Apple's text recognition. Slow (tens of ms): never on the main actor.
    static func read(_ image: CGImage, at time: Double) -> CreditsPicture {
        // A search reads dozens of pictures in a row, and Vision's leftovers would pile up until its end.
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Names are in no dictionary.
            request.usesLanguageCorrection = false
            // Without it Japanese or Chinese names come out as a handful of Latin letters.
            request.automaticallyDetectsLanguage = true
            try? VNImageRequestHandler(cgImage: image).perform([request])
            let pieces = (request.results ?? []).compactMap { found in
                found.topCandidates(1).first.map { (place: found.boundingBox, text: $0.string, confidence: $0.confidence) }
            }
            let (dark, flat) = brightness(of: image)
            return CreditsPicture(time: time, pieces: pieces, dark: dark, flat: flat)
        }
    }

    init(time: Double, pieces: [(place: CGRect, text: String, confidence: Float)], dark: Double, flat: Double) {
        // Leaves and windows are read as a letter or two, but on black two may be a whole Chinese name.
        var pieces = pieces.filter {
            $0.confidence > 0.25 && ($0.text.count > 2 || (dark >= 0.9 && $0.text.count == 2 && $0.text.allSatisfy(FilmCredits.isEastAsian))) && !Self.isChannelLogo($0.place)
        }
        // A line or two of subtitles may stand below it.
        let corner = pieces.filter { Self.isLowerChannelLogo([$0.place]) }
        if pieces.count <= 4, Self.isLowerChannelLogo(corner.map(\.place)) {
            pieces.removeAll { Self.isLowerChannelLogo([$0.place]) }
        }
        self.init(
            time: time,
            rows: Set(pieces.map { Int(($0.place.midY * 40).rounded()) }).count,
            count: pieces.count,
            top: Self.hundredths(Double(pieces.map(\.place.midY).max() ?? 0)),
            dark: Self.hundredths(dark),
            flat: Self.hundredths(flat),
            text: pieces.map { Self.withoutDots($0.text) }.joined(separator: Self.between)
        )
    }

    init(time: Double, rows: Int, count: Int, top: Double, dark: Double, flat: Double, text: String) {
        (self.time, self.rows, self.count, self.top, self.dark, self.flat, self.text) = (time, rows, count, top, dark, flat, text)
    }

    static let between = " / "

    /// "Historian ADA EXAMPLE • Sergeant BEN SAMPLE" in one row are two.
    private static func withoutDots(_ piece: String) -> String {
        let parts = piece.components(separatedBy: " • ")
        return parts.count > 1 && parts.allSatisfy { $0.split(separator: " ").count >= 2 } ? parts.joined(separator: between) : piece
    }

    /// A recording from television has the channel's name in an upper corner all the time, and over a dark last
    /// scene it would look like the first card. A page of names has enough others.
    static func isChannelLogo(_ place: CGRect) -> Bool {
        place.midY > 0.85 && (place.maxX < 0.25 || place.minX > 0.75)
    }

    /// Where the film has black bars the name stands lower, and only with little else it is told from a card in the
    /// corner. It may have a second line, such as "PREMIERE" or whom the channel remembers that week.
    static func isLowerChannelLogo(_ places: [CGRect]) -> Bool {
        guard (1...2).contains(places.count), let first = places.first else { return false }
        return places.allSatisfy { $0.midY > 0.75 && abs($0.midY - first.midY) < 0.05 && ($0.maxX < 0.26 || $0.minX > 0.74) }
    }

    /// The limits in `FilmCredits` were found on numbers rounded like this.
    private static func hundredths(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    /// A tiny grey copy is enough to tell a black screen from a scene.
    private static func brightness(of image: CGImage) -> (dark: Double, flat: Double) {
        let width = 64, height = 36, band = 24
        var pixels = [UInt8](repeating: 0, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return (0, 0) }
        var shades = [Int](repeating: 0, count: 256)
        for pixel in pixels { shades[Int(pixel)] += 1 }
        let all = Double(pixels.count)
        let fullest = (0...(shades.count - band)).map { shades[$0..<($0 + band)].reduce(0, +) }.max() ?? 0
        return (Double(shades[..<40].reduce(0, +)) / all, Double(fullest) / all)
    }
}

/// Finds a film's closing credits from a few single pictures of its end.
///
/// No picture is sure by itself: a web page in a scene looks like a page of names, and a name may stand
/// over a scene that goes on. So each picture only speaks for the credits or for the story, and what most
/// of them agree on wins. A picture costs a download, so few are taken, and more of them where the story turns
/// into credits or back.
enum FilmCredits {
    struct Part: Equatable, Sendable { var start: Double; var end: Double }

    /// A chapter called credits, and where they really begin.
    struct Chapter: Codable, Equatable, Sendable { var told: Double; var start: Double }

    struct Result: Equatable, Sendable {
        /// In the order of the film. Empty when it has no credits, or none that could be told.
        var parts: [Part]
        /// Different pictures that were had.
        var looked: Int
    }

    /// What turning from story to credits or back costs. A page that is in a scene for a few seconds
    /// doesn't make up for turning twice.
    static let turn: Double = 6
    /// No picture speaks for more seconds than this, however far the next one is.
    static let longestGap: Double = 10
    /// The steps back from the end…
    static let step: Double = 20
    /// …and the shorter ones in the last two minutes, where short credits would slip through.
    static let shortStep: Double = 10
    static let shortSteps: Double = 120
    /// What a black picture without a word speaks for the credits.
    static let black: Double = 0.15
    /// Nobody waits that long for the next card (89 s at the most in 728 films), so it is a scene at night.
    static let longNight: Double = 100
    static let night: Double = -0.5
    /// So much story before the credits, and nobody looks further back. Scenes in the middle of them are shorter.
    static let quiet: Double = 130
    /// So much story may follow the credits, or one and a half times their length. A file cut off before its credits
    /// has none, and then a few screens and newspapers in the story would be the best there is.
    static let storyAfter: Double = 100
    /// Without any credits so far the search goes this far back; credits that still run there are followed further.
    static let mostWithout: Double = 1200
    /// A scene in the middle of the credits, which nobody wants to skip: story for at least this long.
    static let scene: Double = 30
    /// On black, between the texts of a list that rolls or after it, so much without a word is one already.
    static let shortScene: Double = 12
    static let shortSceneStep: Double = 3
    /// The steps back within credits. A short scene would slip through longer ones.
    static let listStep: Double = 12
    static let directorBefore: Double = 120
    /// So many pictures of a long list on black are the credits, however long the film goes on after them.
    static let surelyLists = 3
    static let fewestPiecesOfAList = 6
    static let storyAfterAList: Double = 480
    static let storyAfterCards: Double = 240
    /// Looked at so closely before it counts as one, unless it is longer than `longScene`.
    static let sceneStep: Double = 8
    static let longScene: Double = 90
    /// Sentences on what became of everybody take no longer than this before the list.
    static let longWords: Double = 180
    /// With a portrait of everybody they may.
    static let longPortraits: Double = 240
    /// The last minute is looked at closely: a scene may come after the credits.
    static let lastPart: Double = 60
    static let lastStep: Double = 6
    /// Looked at first around the place where the file says that credits begin. It is often some way off, or stands only
    /// before the long list, so the pictures still decide.
    static let aroundTold: [Double] = [-16, -8, 0, 8, 16]
    /// Looked at before every beginning: its first cards are often between two pictures.
    static let before: [Double] = [4, 8, 12]
    /// Text that is all below this height is subtitles, unless it has many rows.
    static let subtitlesTop: Double = 0.28
    /// Cards with nothing but names follow each other at least this closely.
    static let namesGap: Double = 26
    static let namesPace: Double = 13
    /// The steps back over them.
    static let namesStep: Double = 6
    /// Cards of the stars and the makers often come minutes before the long list, over pictures and in fancy letters
    /// that are read only now and then, and a scene may follow them. So far before the first part they are looked for,
    static let cardsBack: Double = 240
    /// a row of them is followed no further than this,
    static let cardsFarthest: Double = 480
    /// with these steps, and with shorter ones around each card.
    static let cardsStep: Double = 8
    static let cardsNear: Double = 4
    /// So many different cards make a part of the credits, and one with a job on it counts for two. Signs, graves and
    /// names of places come in ones and twos.
    static let fewestCards = 5
    /// And so large a share of the pictures from the first card to the last one has to show one.
    static let cardsShare: Double = 0.25
    /// They follow each other faster than such signs do: so many seconds from one to the next on average…
    static let cardsPace: Double = 17
    /// …and one that stands further off at either end isn't one of them.
    static let cardsApart: Double = 18
    /// Two rows with no more than this between them are one: titles over drawings rest now and then.
    static let cardsRest: Double = 45
    static let mostRowsOfACard = 9
    /// So many longer words on two pictures make them one list that moves.
    static let sameWords = 4
    /// Pictures closer than this have nothing worth finding between them.
    static let near: Double = 3
    /// Times it looks closer at the turns, which mostly settle after a few.
    static let mostRounds = 12
    /// The last speech in front of a banner, until the first card.
    static let longestSign: Double = 60
    /// Each shot has it somewhere else.
    static let signMoves: Double = 0.03
    static let mostFailures = 6
    /// A chapter called credits may stand some cards after the first one, and that is looked for so far before it…
    static let beforeAChapter: Double = 90
    /// …with these steps. Where two pictures are further apart than `mostBetween`, a scene may be between them.
    static let chapterStep: Double = 4
    static let mostBetween: Double = 8
    /// Longer than it is black between the last scene and the first card.
    static let longBlack: Double = 12
    /// 20 seconds between two pictures become 3.
    static let mostHalvings = 3
    /// A picture further from the asked time isn't the one asked for: a file whose end was never uploaded gives its first one.
    static let farthest: Double = 60
    /// Longer than any film, so the length isn't known and the way back from it might never end.
    static let longestFilm: Double = 24 * 60 * 60

    private static let creditWords = try! NSRegularExpression(
        pattern: #"\b(direct(ed|or)|produc(ed|er|ers|tion|tions)|written|screenplay|story by|music|edit(ed|or|ing)|cast|casting|starring"#
            + #"|cinematograph\w*|photography|camera|sound|assistants?|supervis\w+|animat(ed|ion|or|ors)|design(er)?|executive"#
            + #"|narrated|composer|composed|artists?|manager|costumes?|make.?up|thanks|visual effects|copyright|all rights"#
            + #"|soundtrack|performed by|courtesy|a film by|based on"#
            // Czech, Slovak, Polish, German, French, Spanish, Italian; accents are taken off before.
            + #"|rezie|reziser(ka)?|scenar|namet|kamera|strih|hudba|kostymy?|zvuk|produkc[ei]|vyroba|masky|hraj[iu]|rol[ie]ch|asistent(ka)?|osvetlovaci?|dramaturg(ie)?|vedouci"#
            + #"|rezyseria|scenariusz|zdjecia|montaz|muzyka|kostiumy|scenografia|dzwiek|produkcja|obsada"#
            + #"|regie|drehbuch|schnitt|musik|ton|kostum|produktion|besetzung|szenenbild|maske|darsteller"#
            + #"|un film d[ei]|ein film von|ecrit par|scritto da|escrit[oa] por|realis(ation|e par)|scenario|montage|musique|decors|avec"#
            + #"|direccion|dirigida por|guion|fotografia|montaje|musica|vestuario|sonido|produccion|producida por|reparto"#
            + #"|regia|sceneggiatura|montaggio|musiche|costumi|scenografia|prodotto da|organizzatore generale|suono"#
            + #"|aiuto regista|segretaria di edizione|ufficio stampa|truccat(ore|rice)|parrucchier[aei]|fonico|arredatore"#
            // Swedish, Danish, Norwegian, Dutch, Portuguese, Hungarian, Turkish, Russian.
            + #"|manuskript|manus (& regi|och|av|og)|filmfotograf|klipp(are|ning)?|regiss.r|producent|kompositor(er)?|skadespelare|medvirkende|kostymdesigner|produktionsdesigner|scenograf"#
            + #"|regisseur|muziek|geluid|direcao|roteiro|elenco|montagem|figurinos?|rendezo|forgatokonyv|szereplok|vago|zene|yonetmen|senaryo|kurgu|yapimci|oyuncular"#
            + #"|режиссер|сценари(и|ист)|продюсеры?|композитор|в ролях|монтаж|художник|оператор|музыка|звукорежиссер)\b"#,
        options: .caseInsensitive
    )

    /// Said nowhere but in credits. Widely spaced letters are read with gaps ("PRO DUCTION DE SIGN ER"), so these
    /// are looked for in the text without any.
    private static let creditPhrases: [[Character]] = [
        "directedby", "writtenby", "producedby", "screenplayby", "storyby", "musicby", "editedby", "castingby", "afilmby",
        "directorofphotography", "productiondesign", "executiveproducer", "costumedesign", "artdirect", "cinematography",
        "filmeditor", "composedby", "makeupartist", "setdecorat", "stuntcoordinat", "assistantdirector", "lineproducer", "coproducer", "digitalproducer",
        "productionmanager", "visualeffects", "inorderofappearance",
        // Chinese in both scripts, and Japanese.
        "導演", "导演", "監製", "监制", "編劇", "编剧", "攝影", "摄影", "剪接", "剪輯", "剪辑", "配樂", "配乐", "武術指導", "武术指导", "美術指導", "美术指导",
        "監督", "脚本", "撮影", "編集", "音楽", "録音", "助監督", "制作進行",
        // Korean.
        "감독", "각본", "촬영", "편집", "제작투자", "프로듀서",
    ].map { Array($0) }

    private static let director = Array("directedby")
    /// The same in other languages, alone above the name. A longer row may be the assistant's.
    private static let directors: Set<String> = [
        "regia", "regiadi", "direttoda", "realisepar", "realisation", "miseenscene", "dirigidapor", "dirigidopor", "direccion", "direcao",
        "rezyseria", "rezie", "reziser", "regie", "regi", "regissor", "regissør", "instruktør", "режиссер", "режиссерпостановщик",
    ]

    /// The longer phrases may have one letter read wrong ("Dirccted by" in fancy lettering).
    private static func holds(_ phrase: [Character], in letters: [Character]) -> Bool {
        guard letters.count >= phrase.count else { return false }
        let allowed = phrase.count >= 9 ? 1 : 0
        return (0...(letters.count - phrase.count)).contains { start in
            var wrong = 0
            for place in phrase.indices where letters[start + place] != phrase[place] {
                wrong += 1
                if wrong > allowed { return false }
            }
            return true
        }
    }

    /// "DFRECTEO BY MICHAEL WINTERBOTTOM", "Directead by" or "DIRECTED" alone: fancy lettering is read with up to two mistakes.
    private static func isNearlyDirectedBy(_ piece: String) -> Bool {
        let letters = Array(piece.lowercased().filter(\.isLetter))
        if letters == Array(director.dropLast(2)) { return true }
        return (director.count - 2...director.count + 2).contains { length in
            guard letters.count >= length else { return false }
            var row = Array(0...director.count)
            for (place, letter) in letters.prefix(length).enumerated() {
                var next = [place + 1]
                for (index, right) in director.enumerated() { next.append(min(row[index] + (letter == right ? 0 : 1), row[index + 1] + 1, next[index] + 1)) }
                row = next
            }
            return row[director.count] <= 2
        }
    }

    /// How many times the text speaks like credits.
    private static func creditWords(in text: String) -> (words: Int, phrases: Int) {
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let words = creditWords.numberOfMatches(in: plain, range: NSRange(plain.startIndex..., in: plain))
        let phrases = plain.components(separatedBy: CreditsPicture.between).reduce(0) { count, piece in
            let letters = Array(piece.filter(\.isLetter))
            return count + (creditPhrases.contains { holds($0, in: letters) } ? 1 : 0)
        }
        return (max(words, phrases), phrases)
    }

    /// The text, when it is names as far as that can be told: two to four words with capital letters and no digits.
    /// A sign or a chapter's title looks the same, so names only count in a row, and next to credits.
    private static func names(in picture: CreditsPicture) -> String? {
        let pieces = picture.text.components(separatedBy: CreditsPicture.between)
        // Low on black "Steven Bauer" alone is no subtitle.
        if picture.top < subtitlesTop, let name = player(in: pieces) { return name }
        if let name = smallName(in: picture, pieces) { return name }
        guard picture.rows <= 6, picture.top >= subtitlesTop || picture.rows > 3 || isInCapitals(picture.text) || (picture.dark >= 0.97 && pieces.allSatisfy(isName)) else { return nil }
        // "rachael carpani", the way some films write all of them.
        if pieces.count <= 2, picture.text.allSatisfy({ $0.isLowercase || $0 == " " || $0 == "/" }), let name = pieces.last?.capitalized, isName(name) { return name }
        let names = pieces.filter { isName($0) && (picture.dark >= 0.7 || !isMirrored($0)) }
        // Handwriting and names over a scene come with misread pieces.
        return names.count >= 2 || names.count * 2 >= pieces.count ? names.first : nil
    }

    /// "ada example / beatrice": whole lists in small letters, or one such name low on black.
    private static func smallName(in picture: CreditsPicture, _ pieces: [String]) -> String? {
        guard picture.rows <= mostRowsOfACard, !picture.text.contains(where: \.isUppercase),
              pieces.allSatisfy({ $0.allSatisfy { $0.isLetter || " .'’-".contains($0) } && $0.split(separator: " ").count <= 3 }) else { return nil }
        let names = pieces.map(\.capitalized).filter(isName)
        guard (picture.dark >= 0.97 && pieces.count <= 2) || (picture.dark >= 0.7 && pieces.count >= 2 && names.count * 2 >= pieces.count) else { return nil }
        return names.first
    }

    /// The one who plays, in capitals, next to the one who is played: "Geppetto / ADA EXAMPLE". No subtitle looks like that.
    private static func player(in pieces: [String]) -> String? {
        guard pieces.count == 2 else { return nil }
        let both = pieces.map { $0.trimmingCharacters(in: CharacterSet.letters.inverted) }
        for (player, played) in [(both[1], both[0]), (both[0], both[1])] where isInCapitals(player) && isName(player) && !isInCapitals(played) {
            let words = played.split(separator: " ")
            if (1...4).contains(words.count), words.contains(where: { $0.count >= 3 && $0.first?.isUppercase == true }),
               played.allSatisfy({ $0.isLetter || " .'’-".contains($0) }) { return player }
        }
        return nil
    }

    /// Latin and Cyrillic letters in one word: the writing on a glass door, seen from inside.
    private static func isMirrored(_ piece: String) -> Bool {
        piece.split(separator: " ").contains { word in
            let letters = word.unicodeScalars.filter(\.properties.isAlphabetic)
            return letters.contains { (0x0400...0x04FF).contains($0.value) } && letters.contains { $0.value < 0x0250 }
        }
    }

    /// Chinese, Japanese and Korean have no capital letters, but names are short.
    fileprivate static func isEastAsian(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
    }

    /// Subtitles hardly ever are, the names of the cast low in the picture often.
    private static func isInCapitals(_ text: String) -> Bool { text.contains(where: \.isUppercase) && !text.contains(where: \.isLowercase) }

    /// In capitals "IF YOU'RE READING THIS" looks like one.
    private static let inNoName: Set<String> = [
        "you", "your", "you're", "you've", "we", "we're", "we've", "they", "this", "these", "is", "are", "was", "were", "have", "has", "had", "if", "what",
        "it's", "i'm", "don't", "can't", "not", "please", "for", "from", "of", "with", "after", "never", "there", "here", "almost", "when", "where", "who", "how", "but",
        // On uniforms, cars and walls.
        "u.s.", "army", "united", "states", "police", "sheriff", "news", "opening", "open", "closed", "exit", "welcome", "hotel", "street",
    ]

    private static func isName(_ piece: String) -> Bool {
        if piece.contains(where: isEastAsian) { return (2...8).contains(piece.count) && piece.allSatisfy { isEastAsian($0) || $0 == " " } }
        let words = piece.split(separator: " ")
        // "JUST LIKE ADA PREDICTED."
        if words.count == 4, piece.hasSuffix("."), words[3].count > 5 { return false }
        // "J. Somr" is one, "B SZW" on a box is not.
        return (2...4).contains(words.count) && words.count { $0.count >= 2 } >= 2 && words.allSatisfy { word in
            word.first?.isUppercase == true && word.allSatisfy { $0.isLetter || ".'’-,".contains($0) } && !inNoName.contains(word.lowercased().replacingOccurrences(of: "’", with: "'"))
        }
    }

    /// "ole bramserud JON SKOLMEN": the one who plays and the one who is played in one row.
    private static func isRoleAndName(_ piece: String) -> Bool {
        let words = piece.split(separator: " ")
        guard words.count >= 3, let last = words.last, last.count >= 3, isInCapitals(String(last)) else { return false }
        return words[0].contains(where: \.isLowercase)
    }

    /// "Anne died 9 years later.", in capitals too.
    private static func isSentence(_ piece: String) -> Bool {
        let words = piece.split(separator: " ")
        if piece.hasSuffix("."), words.count >= 4, words.count(where: { $0.first?.isLowercase == true }) >= 2 { return true }
        return words.count >= 6 && (isInCapitals(piece) || words.count(where: { $0.first?.isLowercase == true }) >= 4)
    }

    /// In capitals only these tell a sentence from names.
    private static let inSentences: Set<String> = [
        "the", "a", "an", "and", "to", "in", "on", "at", "of", "for", "from", "with", "as", "he", "his", "she", "her", "they", "their", "who", "that",
        "was", "were", "is", "are", "been", "has", "had", "have", "not", "until", "after", "where", "when",
    ]

    /// Sentences on several rows with a word of credits in them: "became a successful / film producer with many hits. / He".
    /// Names over a bright picture may have such sentences in capitals between them.
    private static func isStory(_ text: String, dark: Double) -> Bool {
        let rows = text.components(separatedBy: CreditsPicture.between)
        let words = rows.flatMap { $0.split(separator: " ") }.filter { $0.contains(where: \.isLetter) }
        guard (2...10).contains(rows.count), words.count >= 10, words.count * 2 >= rows.count * 7,
              words.count(where: { $0.first?.isLowercase == true }) * 2 >= words.count
              || dark >= 0.85 && words.count(where: { inSentences.contains($0.lowercased()) }) * 4 >= words.count,
              text.hasSuffix(".") || words.dropLast().contains(where: { $0.count >= 4 && $0.hasSuffix(".") && $0.dropLast().allSatisfy(\.isLetter) }) else { return false }
        // The small print at the end is no story.
        return !text.localizedCaseInsensitiveContains("copyright") && creditWords(in: text).phrases == 0
    }

    /// "The biggest star Wales ever produced." says none.
    private static func saysJobs(_ text: String, dark: Double) -> Bool {
        if isStory(text, dark: dark) { return false }
        let (words, phrases) = creditWords(in: text)
        return phrases > 0 || (words > 0 && text.components(separatedBy: CreditsPicture.between).contains { !isSentence($0) && creditWords(in: $0).words > 0 })
    }

    private static func withoutCreditWords(_ piece: String) -> String {
        guard creditWords(in: piece).words > 0 else { return piece }
        return creditWords.stringByReplacingMatches(in: piece, range: NSRange(piece.startIndex..., in: piece), withTemplate: " ")
    }

    /// A name in a piece without any word of credits.
    private static func hasName(_ text: String) -> Bool {
        text.components(separatedBy: CreditsPicture.between).contains { isName($0) && creditWords(in: $0).words == 0 }
    }

    /// The words of a card with a name or a job, over whatever it stands, without the ones all such cards share.
    private static func card(in picture: CreditsPicture, names: String?) -> Set<String>? {
        guard picture.count > 0, picture.rows <= mostRowsOfACard, !isStory(picture.text, dark: picture.dark) else { return nil }
        let pieces = picture.text.components(separatedBy: CreditsPicture.between)
        let (words, phrases) = creditWords(in: picture.text)
        // "escrita y dirigida por ADA EXAMPLE" is one piece too. A sentence may end with one word like that: "... at ASU."
        let isJob = words >= 1 && (hasName(picture.text) || pieces.contains {
            isRoleAndName($0) && isInCapitals($0.split(separator: " ").suffix(2).joined()) && creditWords(in: $0).words > 0
        })
        guard names != nil || phrases >= 1 || isJob || isStacked(pieces, in: picture) else { return nil }
        // "PRODUCED BY ROB COWAN" is one piece.
        let long = pieces.map(withoutCreditWords).flatMap { $0.split { !$0.isLetter } }.filter { $0.count >= ($0.contains(where: isEastAsian) ? 2 : 4) }
        guard !long.isEmpty else { return [] }
        // The one who directed it often wrote it too, on the next card.
        let letters = Array(picture.text.lowercased().filter(\.isLetter))
        let jobs = creditPhrases.indices.filter { holds(creditPhrases[$0], in: letters) }.map { "#\($0 + 10)" }
        return Set(long.map { $0.uppercased() } + jobs)
    }

    /// A first name above a last name in large letters: PATRICK / WILSON. Several stars may stand next to each other,
    /// and something in the scene be read as well.
    private static func isStacked(_ pieces: [String], in picture: CreditsPicture) -> Bool {
        let names = pieces.count { piece in piece.count >= 3 && piece.allSatisfy { $0.isUppercase || ".'’-".contains($0) } }
        return picture.rows >= 2 && (2...12).contains(names) && (names == pieces.count || (names >= 3 && names * 5 >= pieces.count * 3))
    }

    /// Whether the text is sentences and not names: what became of everybody.
    private static func isProse(_ text: String, dark: Double) -> Bool {
        if isStory(text, dark: dark) { return true }
        // "Mary C. McCormack as Myrna Foy" is two names, "Hitler committed suicide." in capitals isn't one.
        let pieces = text.replacingOccurrences(of: " as ", with: CreditsPicture.between, options: .caseInsensitive)
            .components(separatedBy: CreditsPicture.between)
        let words = pieces.flatMap { $0.split(separator: " ") }.filter { $0.contains(where: \.isLetter) }
        // A whole line of a sentence, whatever stands around it: the film's title in many languages.
        if pieces.contains(where: { piece in
            let words = piece.split(separator: " ")
            return words.count >= 6 && words.count { $0.first?.isLowercase == true } >= 4 && (piece.hasSuffix(".") || piece.hasSuffix(","))
        }), creditWords(in: text).words == 0 { return true }
        // A list of names is long too.
        let names = pieces.count(where: isName)
        if names >= 6, names * 2 >= pieces.count { return false }
        // "Since 1975 / no other / Notre Dame / player has / been carried / off the field.": one sentence on short lines.
        if text.hasSuffix("."), words.count >= 8, words.count(where: { $0.first?.isLowercase == true }) * 2 >= words.count, creditWords(in: text).words == 0 { return true }
        // "Let everything happen to you": a line of a poem.
        if pieces.count == 1, words.count >= 5, words.count(where: { $0.first?.isLowercase == true }) >= 4, creditWords(in: text).words == 0 { return true }
        // A whole one next to a letter from the photo.
        if pieces.count <= 3, pieces.contains(where: { piece in
            let words = piece.split(separator: " ")
            return piece.hasSuffix(".") && words.count >= 5 && words.count { $0.first?.isLowercase == true } >= 4
        }), creditWords(in: text).words == 0 { return true }
        // "During the war at sea," is where they begin.
        if pieces.count == 1, words.count >= 4, text.hasSuffix(","), words.count(where: { $0.first?.isLowercase == true }) >= 2, creditWords(in: text).words == 0 { return true }
        // Chinese and Japanese ones have no spaces, but no name has a comma.
        if pieces.contains(where: { $0.count(where: isEastAsian) >= 7 && $0.contains { "，。".contains($0) } }), creditWords(in: text).words == 0 { return true }
        guard words.count >= (text.hasSuffix(".") ? 6 : 8), words.count >= pieces.count * 3, creditWords(in: text).words == 0 else { return false }
        // Six words in one piece are more than a name and its job.
        if pieces.contains(where: { $0.split(separator: " ").count >= 6 }) { return true }
        return !pieces.contains { isName($0) && (!$0.hasSuffix(".") || $0.lowercased().hasSuffix(" jr.") || $0.lowercased().hasSuffix(" sr.")) }
    }

    /// How much the picture speaks for credits (above 0) or for the story (below 0).
    static func weight(of picture: CreditsPicture) -> Double {
        let rows = picture.rows, dark = picture.dark
        // Black is between scenes as well as between cards.
        if picture.count == 0 { return dark >= 0.97 ? black : -1 }
        let (words, phrases) = creditWords(in: picture.text)
        // Subtitles that are part of the picture, unless they say who did what. On black nobody knows what they belong to.
        if rows <= 3 && picture.top < subtitlesTop {
            if phrases >= 1 || (words >= 1 && hasName(picture.text)) { return 1 }
            return dark >= 0.97 || names(in: picture) != nil ? 0 : -0.7
        }

        var weight = -0.7
        if rows >= 7 {
            weight = words >= 2 || (rows >= 10 && dark >= 0.7) ? 2 : 1
        } else if words >= 1 && dark >= 0.9 {
            weight = 1.6
        } else if phrases >= 1 || (words >= 1 && rows >= 2) {
            weight = 1
        } else if dark >= 0.9 {
            weight = 0.8
        } else if names(in: picture) != nil {
            // Over a scene or on a coloured card.
            weight = 0
        }
        // It may be a web page or a newspaper in a scene, so it has to stay longer.
        return dark < 0.05 && words < 2 && phrases == 0 ? min(weight, 0.5) : weight
    }

    /// The credits in `pictures`, which are in the order of the film.
    static func parts(in pictures: [CreditsPicture], duration: Double) -> [Part] {
        parts(in: pictures.map(Seen.init), duration: duration)
    }

    /// Looks for the credits from the end of the film back to `earliest`.
    ///
    /// `look` returns nil when that picture could not be had. The search goes on without it, and gives up
    /// (returns nil) after 6 failures in a row or when the task is cancelled. No credits found is a result with no
    /// parts, and so is a film without a usable length, where nothing is looked at.
    ///
    /// `chapters` are the starts of the file's chapters, `told` is the one that is called credits, if any.
    ///
    /// `look` gives the nearest picture that stands alone in the file, and there may be 20 seconds between two of those.
    /// `between` gives the one at exactly that time, which costs everything from the one before it; nil when that is
    /// too much. It is only asked for around cards that were already seen.
    static func search(
        duration: Double, earliest: Double, chapters: [Double] = [], told: Double? = nil,
        between: (@Sendable (Double) async -> CreditsPicture?)? = nil, look: @Sendable (Double) async -> CreditsPicture?
    ) async -> Result? {
        guard duration.isFinite, earliest.isFinite, duration <= longestFilm else { return Result(parts: [], looked: 0) }
        var album = Album(earliest: max(0, earliest)), end = duration
        do {
            end = try await endOfPictures(&album, duration: duration, look: look)
            try await fill(&album, duration: end, told: told, between: between, look: look)
        } catch {
            return nil
        }
        let parts = parts(in: album.seen, duration: end, chapters: chapters)
        return Result(parts: parts.map { $0.end < end ? $0 : Part(start: $0.start, end: duration) }, looked: album.seen.count)
    }

    /// Where the credits begin that the file has a chapter for (at `told`): some chapters stand a few cards too late.
    /// It goes back over cards on black, and the black between them, as long as nothing else comes. The chapter's own time
    /// when there are none. Nil when the pictures could not be had.
    static func beginning(
        ofChapter told: Double, between: (@Sendable (Double) async -> CreditsPicture?)? = nil, look: @Sendable (Double) async -> CreditsPicture?
    ) async -> Double? {
        var album = Album(earliest: max(0, told - beforeAChapter))
        do {
            for back in stride(from: 0, through: beforeAChapter, by: chapterStep) {
                try await album.add(at: told - back, look: look)
                if let between { try await halve(&album, over: chapterStep + 1, look: between) }
                if let first = album.seen.first, !isOnBlack(first) { break }
            }
            // Closer to where they begin.
            for _ in 0..<mostHalvings {
                guard let first = firstCard(before: told, in: album.seen), first > 0, album.seen[first].time - album.seen[first - 1].time > near else { break }
                let count = album.seen.count, middle = (album.seen[first].time + album.seen[first - 1].time) / 2
                try await album.add(at: middle, look: look)
                if album.seen.count == count, let between { try await album.add(exactlyAt: middle, look: between) }
                if album.seen.count == count { break }
            }
        } catch {
            return nil
        }
        guard let first = firstCard(before: told, in: album.seen) else { return told }
        return min(told, album.seen[first].time)
    }

    /// Puts a picture between the first two when they are further apart than `gap`.
    private static func halve(_ album: inout Album, over gap: Double, look: @Sendable (Double) async -> CreditsPicture?) async throws {
        guard album.seen.count > 1, album.seen[1].time - album.seen[0].time > gap else { return }
        try await album.add(exactlyAt: (album.seen[0].time + album.seen[1].time) / 2, look: look)
    }

    /// The first of the cards on black that lead up to `told` with nothing but black between them.
    private static func firstCard(before told: Double, in seen: [Seen]) -> Int? {
        guard var index = seen.lastIndex(where: { $0.time <= told }), isOnBlack(seen[index]) else { return nil }
        var first: Int?
        while true {
            if seen[index].pieces > 0 { first = index }
            guard index > 0, isOnBlack(seen[index - 1]), seen[index].time - seen[index - 1].time <= mostBetween else { break }
            index -= 1
        }
        // Somebody's name, and what became of them on the next pictures, still belong to the story.
        while let now = first, isOther(now, in: now...seen.count - 1, of: seen) || isPortrait(now, in: now...seen.count - 1, of: seen) {
            first = seen[(now + 1)...].firstIndex { $0.pieces > 0 && $0.time <= told }
        }
        return first
    }

    /// Black without a word, or names and jobs on it.
    private static func isOnBlack(_ picture: Seen) -> Bool {
        picture.pieces == 0 ? picture.weight == black : picture.dark >= 0.9 && picture.card != nil && !picture.isDoubtful
    }

    /// Whether the first pictures so far, the last ones that were taken, are of a list on black.
    private static func isRollingList(_ seen: [Seen]) -> Bool {
        let texts = seen.filter { $0.pieces > 0 }.prefix(2)
        return texts.count == 2 && texts.allSatisfy { $0.dark >= 0.8 && $0.pieces >= 6 && $0.weight >= 1 }
    }

    /// The film's length, or about where its last picture is: in some files the sound goes on for minutes after it.
    private static func endOfPictures(
        _ album: inout Album, duration: Double, look: @Sendable (Double) async -> CreditsPicture?
    ) async throws -> Double {
        var time = duration - 1, without = duration, back = shortStep
        while album.seen.isEmpty, time >= album.earliest {
            try await album.add(at: time, look: look)
            guard album.seen.isEmpty else { break }
            (without, time, back) = (time, time - back, back * 2)
        }
        guard var last = album.seen.last?.time, duration - last > 2 * step else { return duration }
        while without - last > step {
            let middle = (without + last) / 2
            try await album.add(at: middle, look: look)
            // The last picture came again, or none.
            if let later = album.seen.last?.time, later > last { last = later } else { without = middle }
        }
        return without
    }

    private static func fill(
        _ album: inout Album, duration: Double, told: Double?,
        between: (@Sendable (Double) async -> CreditsPicture?)?, look: @Sendable (Double) async -> CreditsPicture?
    ) async throws {
        // At the very end there is often no picture any more.
        let last = duration - 1
        var time = last
        let told = told.flatMap { $0 > album.earliest + step && $0 < last ? $0 : nil }
        for away in aroundTold where told != nil { try await album.add(at: min(last, told! + away), look: look) }
        while time > album.earliest {
            try await album.add(at: time, look: look)
            if let first = course(of: album.seen).first {
                let start = album.seen[first.lowerBound].time
                if start - time >= quiet { break }
                // The story before it was seen already.
                if let told, abs(start - told) <= step, time < start { break }
            } else if last - time >= mostWithout {
                break
            }
            time -= time > duration - shortSteps ? shortStep : isRollingList(album.seen) ? listStep : step
        }
        guard !course(of: album.seen).isEmpty else {
            // Names alone over the last pictures may still be there.
            try await lookForCards(&album, duration: duration, between: between, look: look)
            if let between { try await sharpen(&album, duration: duration, between: between) }
            return
        }

        for back in stride(from: 0, to: lastPart - 1, by: lastStep) {
            try await album.add(at: last - back, look: look)
        }
        try await lookCloser(&album, look: look) { course(of: $0) }
        // Black without a word may come before the first card and after the last one.
        try await lookCloser(&album, look: look) { seen in sureParts(of: seen) }
        try await followNames(&album, look: look)
        try await lookForCards(&album, duration: duration, between: between, look: look)
        if let between {
            try await lookIntoBlack(&album, duration: duration, between: between)
            try await sharpen(&album, duration: duration, between: between)
        }
    }

    /// Cards that fade in and out stand between the pictures of a film whose own ones are all black there.
    private static func lookIntoBlack(_ album: inout Album, duration: Double, between: @Sendable (Double) async -> CreditsPicture?) async throws {
        // A second time when all of them were black as well.
        for _ in 0..<2 {
            let seen = album.seen
            // The director comes first.
            guard let first = firstsAndLasts(in: seen, duration: duration).first?.first, !seen[first].isDirector else { return }
            var start = first
            while start > 0, seen[start - 1].weight == black { start -= 1 }
            guard seen[first].time - seen[start].time >= longBlack else { return }
            for (earlier, later) in zip(seen[start..<first], seen[(start + 1)...first]) where later.time - earlier.time > near {
                try await album.add(exactlyAt: (earlier.time + later.time) / 2, look: between)
            }
        }
    }

    /// Halves the time between the pictures on both sides of each border, where the file has none of its own there.
    private static func sharpen(_ album: inout Album, duration: Double, between: @Sendable (Double) async -> CreditsPicture?) async throws {
        var done: Set<Double> = []
        for _ in 0..<mostHalvings {
            let seen = album.seen
            for (first, last) in firstsAndLasts(in: seen, duration: duration) {
                for later in [first, last + 1] where later > 0 && later < seen.count && seen[later].time - seen[later - 1].time > cardsNear {
                    let time = (seen[later].time + seen[later - 1].time) / 2
                    if done.insert(time).inserted { try await album.add(exactlyAt: time, look: between) }
                }
            }
            if album.seen.count == seen.count { break }
        }
    }

    /// Looks for cards in the minutes before the first sure part, and closely around each one that turns up.
    private static func lookForCards(
        _ album: inout Album, duration: Double, between: (@Sendable (Double) async -> CreditsPicture?)?, look: @Sendable (Double) async -> CreditsPicture?
    ) async throws {
        let sure = sureParts(of: album.seen)
        let last = belongingToTheEnd(sure, row: nil, in: album.seen, duration: duration).first?.last
        // Without a list, names alone over the last minute may be all there is.
        guard let list = sure.first(where: { $0.upperBound == last }).map({ album.seen[$0.lowerBound].time })
            ?? (album.seen.contains { $0.card != nil && duration - $0.time <= lastPart } ? duration : nil) else { return }
        // The director comes first: nothing is before this.
        if album.seen.contains(where: { $0.isDirector && $0.time >= list && $0.time <= list + scene }) { return }
        for back in stride(from: cardsStep, through: list < duration ? cardsBack : lastPart, by: cardsStep) { try await album.add(at: list - back, look: look) }
        // The last one first: signs in the story are rather further back.
        var done: Set<Double> = []
        while let card = album.seen.last(where: { $0.time < list && ($0.card != nil || ($0.isDoubtful && $0.weight >= 1)) && !done.contains($0.time) })?.time {
            done.insert(card)
            for direction in [-1.0, 1] {
                // Between two cards that close there is nothing more to learn: only the ends of the row count.
                let next = min(card, card + direction * cardsStep)...max(card, card + direction * cardsStep)
                if album.seen.contains(where: { $0.time != card && $0.card != nil && next.contains($0.time) }) { continue }
                for step in stride(from: cardsNear, through: namesGap, by: cardsNear) {
                    let time = card + direction * step
                    guard time < list, time > max(album.earliest, list - cardsFarthest) else { break }
                    try await album.add(at: time, look: look)
                    if let between, !album.seen.contains(where: { abs($0.time - time) < cardsNear / 2 }) { try await album.add(exactlyAt: time, look: between) }
                    // The next card looks further by itself.
                    let way = min(card, time - cardsNear / 2)...max(card, time + cardsNear / 2)
                    if album.seen.contains(where: { $0.time != card && $0.card != nil && way.contains($0.time) }) { break }
                }
            }
        }
    }

    /// The row of cards before the first sure part (at `list`), the first of them to the last. The nearest one, when a scene
    /// divides them, but pictures without a name between two such rows are no scene when they are over soon.
    /// Lists count as cards only `after` the sure part before this one: between two of those there is a scene.
    private static func cards(before first: Int, after: Int = -1, list: Double, in seen: [Seen]) -> ClosedRange<Int>? {
        var rows: [[Int]] = [], row: [Int] = []
        for index in seen[..<first].indices.reversed() where seen[index].card != nil || (index > after && seen[index].inRow != nil) {
            if comesBack(index, in: seen) { continue }
            if let last = row.last, seen[last].time - seen[index].time > scene {
                rows.append(row)
                row = []
            }
            guard list - seen[index].time <= cardsBack + namesGap || !row.isEmpty || !rows.isEmpty else { break }
            row.append(index)
        }
        var cards: ClosedRange<Int>?
        let next = first < seen.count && seen[first].card != nil && seen[first].saysJobs ? first : nil
        for row in (rows + [row]).map({ withoutStrays($0, before: list, in: seen) }) {
            guard let last = row.first, let first = row.last, isRow(row, next: next, in: seen) else {
                if cards == nil { continue } else { break }
            }
            guard let later = cards else { cards = first...last; continue }
            guard seen[later.lowerBound].time - seen[last].time <= cardsRest else { break }
            cards = first...later.upperBound
        }
        return cards
    }

    /// `row` without what stands further off at either end. The one right before the `list` belongs to it, and one
    /// with a job on it is no sign, so it stays where the row holds together with it.
    private static func withoutStrays(_ row: [Int], before list: Double, in seen: [Seen]) -> [Int] {
        var row = row
        while row.count > 1, list - seen[row[0]].time > cardsApart, seen[row[0]].time - seen[row[1]].time > cardsApart { row.removeFirst() }
        while row.count > 1, seen[row[row.count - 2]].time - seen[row[row.count - 1]].time > cardsApart {
            if seen[row[row.count - 1]].weight >= 1, isRow(row, in: seen) { break }
            row.removeLast()
        }
        return row
    }

    /// Whether the pictures `row`, from the last to the first, show cards in a row. The card `next`, where the list
    /// begins, is one of them when it follows closely and they say jobs, too.
    private static func isRow(_ row: [Int], next: Int? = nil, in seen: [Seen]) -> Bool {
        if let next, let last = row.first, seen[next].time - seen[last].time <= cardsApart,
           row.contains(where: { seen[$0].saysJobs && seen[$0].card != nil }) { return isRow([next] + row, in: seen) }
        guard let last = row.first, let first = row.last, seen[first...last].count(where: \.isEastAsianSentence) < 2 else { return false }
        // Where it was looked at closely there are more pictures without a card.
        var others = 0, counted = -Double.infinity
        for index in first...last where !row.contains(index) && seen[index].time - counted >= cardsNear { (others, counted) = (others + 1, seen[index].time) }
        guard Double(row.count) >= Double(row.count + others) * cardsShare else { return false }
        let cards = different(row, in: seen)
        let jobs = cards.count { seen[$0].weight >= 1 }
        return cards.count > 2 && cards.count + jobs >= fewestCards && (seen[last].time - seen[first].time) / Double(cards.count - 1) <= cardsPace
    }

    /// One picture of each card. The same card is on several of them, and read a little differently each time.
    private static func different(_ row: [Int], in seen: [Seen]) -> [Int] {
        var cards: [(index: Int, words: Set<String>)] = []
        for index in row {
            guard let words = seen[index].inRow, !words.isEmpty else { continue }
            if !cards.contains(where: { isSame(words, $0.words) }) { cards.append((index, words)) }
        }
        return cards.map(\.index)
    }

    /// Whether more than half of the words are on both cards, give or take a few letters.
    private static func isSame(_ one: Set<String>, _ other: Set<String>) -> Bool {
        let few = one.count < other.count ? one : other, many = one.count < other.count ? other : one
        return few.count(where: { word in many.contains { $0.prefix(3) == word.prefix(3) || $0.suffix(3) == word.suffix(3) } }) * 2 > few.count
    }

    /// Goes back over the cards with names alone that come before the first sure one.
    private static func followNames(_ album: inout Album, look: @Sendable (Double) async -> CreditsPicture?) async throws {
        for _ in 0..<mostRounds * 2 {
            let seen = album.seen
            var starts: [Double] = []
            var end = -1
            for part in sureParts(of: seen) {
                starts.append(seen[firstNames(before: part.lowerBound, after: end, in: seen, atLeast: 1)].time)
                end = part.upperBound
            }
            for start in starts {
                for back in stride(from: namesStep, through: namesGap, by: namesStep) { try await album.add(at: start - back, look: look) }
            }
            if album.seen.count == seen.count { break }
        }
    }

    /// The first of the pictures with names that lead to the card `first`, or `first` itself when there are fewer
    /// than `atLeast` different ones: a single one may be a sign in the last scene.
    /// Whole pages of them count only `after` the sure part before this one.
    private static func firstNames(before first: Int, after: Int = -1, in seen: [Seen], atLeast: Int = 2) -> Int {
        var found = [first], names: Set<String> = [], start = first, index = first - 1
        while index >= 0, seen[index].weight <= black || (index > after && seen[index].isNames), seen[found.last!].time - seen[index].time <= namesGap {
            // What stands before a sentence is the film's.
            if seen[index].isEastAsianSentence { break }
            if index > after, seen[index].isNames, !comesBack(index, in: seen) {
                found.append(index)
                start = index
                index -= 1
                continue
            }
            if let name = seen[index].names, !comesBack(index, in: seen) {
                names.insert(name)
                let isApart = seen[found.last!].time - seen[index].time > cardsApart
                found.append(index)
                if atLeast == 1 || (names.count >= atLeast && !isApart && (seen[first].time - seen[index].time) / Double(names.count) <= namesPace) { start = index }
            }
            index -= 1
        }
        return start
    }

    /// Looks around where the parts begin and end, until there is nothing new to see.
    private static func lookCloser(
        _ album: inout Album, look: @Sendable (Double) async -> CreditsPicture?, parts: ([Seen]) -> [ClosedRange<Int>]
    ) async throws {
        for _ in 0..<mostRounds {
            let seen = album.seen
            let found = parts(seen)
            // A few cards may hide between the pictures of what looks like a scene.
            for (part, next) in zip(found, found.dropFirst()) {
                let start = seen[part.upperBound].time, end = seen[next.lowerBound].time
                guard end - start < longScene else { continue }
                for time in stride(from: start + sceneStep, to: end, by: sceneStep) { try await album.add(at: time, look: look) }
            }
            for part in found {
                for gap in gaps(in: part, of: seen) {
                    let start = gap.lowerBound > 0 ? seen[gap.lowerBound - 1].time : 0, end = gap.upperBound + 1 < seen.count ? seen[gap.upperBound + 1].time : seen[gap.upperBound].time
                    guard end - start >= shortScene, end - start < longScene else { continue }
                    for time in stride(from: start + shortSceneStep, to: end, by: shortSceneStep) { try await album.add(at: time, look: look) }
                }
                // A scene may be longer than the few pictures of it tell.
                var last = part.lowerBound
                for index in part where seen[index].weight > -0.5 || seen[index].names != nil {
                    let start = seen[last].time, end = seen[index].time
                    if index > last + 1, end - start >= scene, end - start < longScene {
                        for time in stride(from: start + sceneStep, to: end, by: sceneStep) { try await album.add(at: time, look: look) }
                    }
                    last = index
                }
                let start = seen[part.lowerBound].time, end = seen[part.upperBound].time
                // It doesn't begin there, so somewhere after it.
                if isOther(part.lowerBound, in: part, of: seen) {
                    for later in stride(from: sceneStep, to: longScene, by: sceneStep) { try await album.add(at: start + later, look: look) }
                }
                for back in before { try await album.add(at: start - back, look: look) }
                if part.lowerBound > 0, start - seen[part.lowerBound - 1].time > near {
                    try await album.add(at: (start + seen[part.lowerBound - 1].time) / 2, look: look)
                }
                if part.upperBound + 1 < seen.count, seen[part.upperBound + 1].time - end > near {
                    try await album.add(at: (end + seen[part.upperBound + 1].time) / 2, look: look)
                }
            }
            if album.seen.count == seen.count { break }
        }
    }

    private struct Seen {
        let time: Double
        let weight: Double
        let names: String?
        /// The words on a card that isn't black, see `FilmCredits.card(in:)`.
        let card: Set<String>?
        /// The same, or a whole list: between pictures without a word they follow each other in a row, too.
        let inRow: Set<String>?
        /// A page of names.
        let isNames: Bool
        /// Says who directed the film.
        let isDirector: Bool
        /// "UN FILM DE ADA EXAMPLE" and "regia di / ADA EXAMPLE" say it as well, but in some films only after the first cards.
        let isFilmBy: Bool
        /// All its longer words, and whether they speak like credits.
        let words: Set<String>, saysJobs: Bool
        /// Sentences, or a photo with a lot written on it: not the first card.
        let isOther: Bool, isProse: Bool
        /// A short sentence, like "Lena Sample died aged 90".
        let isStatement: Bool
        let dark: Double, top: Double
        /// A job, names for the most part, or a text on black.
        let isFirm: Bool
        /// Stars in large letters, the first name above the last one.
        let isStacked: Bool
        /// Neither a job nor a list nor names for the most part: over a picture it may be a sign, on black a sentence.
        let isDoubtful: Bool
        /// Chinese, Japanese or Korean, where a sign can't be told from a name.
        let isEastAsian: Bool
        /// One or two rows at the bottom of a scene.
        let isSubtitle: Bool
        /// No name has a comma or a full stop there.
        let isEastAsianSentence: Bool
        /// How many pieces of text there are, and how many of them look like names.
        let pieces: Int, namePieces: Int

        init(_ picture: CreditsPicture) {
            (time, weight, names) = (picture.time, FilmCredits.weight(of: picture), FilmCredits.names(in: picture))
            card = FilmCredits.card(in: picture, names: names)
            (dark, top) = (picture.dark, picture.top)
            words = Set(picture.text.split { !$0.isLetter }.filter { $0.count >= 4 }.map { $0.uppercased() })
            saysJobs = FilmCredits.saysJobs(picture.text, dark: picture.dark)
            // "Louka ........ Zdeněk Svěrák", in one piece or in two.
            let all = picture.text.replacingOccurrences(of: "…", with: "...").components(separatedBy: CreditsPicture.between)
            let isList = all.contains { $0.contains("...") }
            let named = all.filter { FilmCredits.isName($0.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))) }, names = named.count
            isEastAsian = named.contains { $0.contains(where: FilmCredits.isEastAsian) }
            isSubtitle = picture.count > 0 && picture.rows <= 3 && picture.top < FilmCredits.subtitlesTop && picture.dark < 0.97 && !saysJobs
            isEastAsianSentence = all.contains { $0.count(where: FilmCredits.isEastAsian) >= 7 && $0.contains { "，。".contains($0) } }
            // The surname often stands in a row of its own.
            (pieces, namePieces) = (picture.count == 0 ? 0 : all.count, all.count <= 3 && FilmCredits.isName(all.joined(separator: " ")) ? all.count : names)
            // Only letters that can be capital ones tell names.
            let isLatin = all.count { $0.contains { $0.isUppercase || $0.isLowercase } } * 4 >= all.count * 3
            isProse = !saysJobs && FilmCredits.isProse(picture.text, dark: picture.dark)
            let roles = all.count(where: FilmCredits.isRoleAndName)
            let lettered = all.filter { $0.contains(where: \.isLetter) }
            let isCased = lettered.count { $0.contains { $0.isUppercase || $0.isLowercase } } * 4 >= lettered.count * 3
            isDoubtful = isProse || (!saysJobs && !(isList && !lettered.isEmpty) && isCased && (names + roles) * 2 < all.count && names < 4 && !(all.count <= 3 && FilmCredits.isName(all.joined(separator: " ")))
                && (picture.dark < 0.9 || lettered.isEmpty || all.contains(where: FilmCredits.isSentence)))
            inRow = card ?? (picture.rows > mostRowsOfACard && dark >= 0.5 && (saysJobs || dark >= 0.8) && !isProse ? words : nil)
            isNames = picture.rows >= 7 && names >= 5 && names * 2 >= all.count && !isProse && !all.contains(where: FilmCredits.isSentence)
            isStatement = all.count == 1 && picture.text.split(separator: " ").count { $0.first?.isLowercase == true } >= 2
            isOther = !saysJobs && (isProse
                || (all.count >= 4 && names * 3 < all.count && picture.dark < 0.9 && isLatin && card == nil && !isList))
            isFirm = saysJobs || names * 2 >= all.count || picture.dark >= 0.9 || weight > 1
            isStacked = card != nil && FilmCredits.isStacked(all, in: picture)
            let letters = picture.text.lowercased().filter(\.isLetter)
            let job = all[0].lowercased().folding(options: .diacriticInsensitive, locale: nil).filter(\.isLetter)
            isFilmBy = card != nil && ((all.count == 2 && FilmCredits.directors.contains(job)) || ["unfilmde", "unfilmdi", "afilmby", "einfilmvon"].contains { letters.hasPrefix($0) })
            // The older film it is based on had one too.
            isDirector = card != nil && !letters.contains("basedon") && (FilmCredits.holds(FilmCredits.director, in: Array(letters)) || (all.count <= 3 && FilmCredits.isNearlyDirectedBy(all[0])))
        }
    }

    private struct GaveUp: Error {}

    /// The pictures a search had so far.
    private struct Album {
        let earliest: Double
        /// In the order of the film.
        private(set) var seen: [Seen] = []
        /// From each asked time to the picture that came. Nothing else is between them, or it would have come instead.
        private var known: [ClosedRange<Double>] = []
        private var failures = 0

        init(earliest: Double) { self.earliest = earliest }

        /// Takes the picture at `time`, unless it is known which one that is.
        mutating func add(at time: Double, look: @Sendable (Double) async -> CreditsPicture?) async throws {
            let time = max(earliest, time)
            guard !known.contains(where: { $0.contains(time) }) else { return }
            guard !Task.isCancelled else { throw GaveUp() }
            let picture = await look(time)
            guard !Task.isCancelled else { throw GaveUp() }
            guard let picture, abs(picture.time - time) <= farthest else {
                known.append(time...time)
                failures += 1
                if failures >= mostFailures { throw GaveUp() }
                return
            }
            failures = 0
            if picture.isNearby, picture.time < time {
                known += [time...time, picture.time...picture.time]
            } else {
                known.append(min(time, picture.time)...max(time, picture.time))
            }
            insert(picture)
        }

        /// Takes the picture at exactly `time`. None is fine: it may cost too much.
        mutating func add(exactlyAt time: Double, look: @Sendable (Double) async -> CreditsPicture?) async throws {
            guard !Task.isCancelled else { throw GaveUp() }
            let picture = await look(time)
            guard !Task.isCancelled else { throw GaveUp() }
            if let picture, abs(picture.time - time) < 1 { insert(picture) }
        }

        private mutating func insert(_ picture: CreditsPicture) {
            let place = seen.firstIndex { $0.time >= picture.time } ?? seen.count
            guard place == seen.count || seen[place].time != picture.time else { return }
            seen.insert(Seen(picture), at: place)
        }
    }

    private static func parts(in seen: [Seen], duration: Double, chapters: [Double] = []) -> [Part] {
        firstsAndLasts(in: seen, duration: duration).reduce(into: [Part]()) { parts, part in
            let start = beginning(of: part.first, in: seen, chapters: chapters), end = part.last + 1 < seen.count ? seen[part.last + 1].time : duration
            // Skipping the first would land on the second at once.
            if let before = parts.last, start - before.end < shortScene * 0.75 {
                parts[parts.count - 1].end = end
            } else {
                parts.append(Part(start: start, end: end))
            }
        }
    }

    /// The first and the last picture (indexes) of each part.
    private static func firstsAndLasts(in seen: [Seen], duration: Double) -> [(first: Int, last: Int)] {
        withTheListsBefore(withTheDirector(borders(in: seen, duration: duration).map { (behindASign($0.first, in: seen), $0.last) }, in: seen), in: seen)
    }

    /// The director's card comes first: one text in the picture right before it is a sign in the last scene.
    /// Should it be the title after all, the button is a little late, which costs less than the end of the scene.
    /// So is one that several shots show, with nothing between it and the cards: a banner behind the last speech.
    private static func behindASign(_ first: Int, in seen: [Seen]) -> Int {
        let sign = seen[first]
        guard !sign.saysJobs, sign.dark < 0.9 else { return first }
        let isPart = { (other: Seen) in other.words.isEmpty || (!other.saysJobs && other.dark < 0.9 && isSame(other.words, sign.words)) }
        if let director = seen[first...].firstIndex(where: \.isDirector), seen[director].time - sign.time <= scene, seen[first..<director].allSatisfy(isPart) { return director }
        guard !sign.words.isEmpty, let card = seen[first...].firstIndex(where: { !isPart($0) }), seen[card].time - sign.time <= longestSign,
              let last = seen[..<card].lastIndex(where: { !$0.words.isEmpty }), last > first, card - last > 1 else { return first }
        // A title stands still.
        let tops = seen[first...last].filter { !$0.words.isEmpty }.map(\.top)
        return tops.max()! - tops.min()! >= signMoves ? card : first
    }

    /// The director comes first: what can't be told from a sign before that card in the row isn't one of them.
    private static func fromTheDirector(_ row: ClosedRange<Int>, in seen: [Seen]) -> ClosedRange<Int> {
        guard let director = row.first(where: { seen[$0].isDirector }) else { return row }
        let before = seen[row.lowerBound..<director].filter { $0.pieces > 0 }
        return before.contains(where: \.saysJobs) || before.count(where: \.isDoubtful) * 3 < before.count * 2 ? row : director...row.upperBound
    }

    private static func borders(in seen: [Seen], duration: Double) -> [(first: Int, last: Int)] {
        var sure = joinedByCards(sureParts(of: seen).filter { !isSign($0, in: seen) }, in: seen)
        let parts = belongingToTheEnd(sure, row: nil, in: seen, duration: duration)
        // Cards further back that are a sure part themselves, but too far away, must not hide the ones between.
        guard let last = parts.first?.last else {
            guard let row = cards(before: seen.count, list: duration, in: seen), duration - seen[row.upperBound].time <= lastPart else { return [] }
            // Longer cards after those are theirs too, and the black at the end.
            var end = max(row.upperBound, seen.lastIndex { $0.card != nil } ?? 0)
            while end + 1 < seen.count, seen[end + 1].weight == black { end += 1 }
            return [(row.lowerBound, end)]
        }
        guard let index = sure.firstIndex(where: { $0.upperBound == last }),
              let row = cards(before: sure[index].lowerBound, after: index > 0 ? sure[index - 1].upperBound : -1, list: seen[sure[index].lowerBound].time, in: seen).map({ fromTheDirector($0, in: seen) }) else { return parts }
        if seen[sure[index].lowerBound].time - seen[row.upperBound].time > namesGap {
            // Posters and captions of the last scene.
            if isSign(row, in: seen) { return parts }
            sure.insert(row, at: index)
        } else if seen[sure[index].lowerBound].isDirector, !seen[row].contains(where: \.saysJobs) {
            // The director comes first.
            return parts
        } else {
            sure[index] = row.lowerBound...sure[index].upperBound
        }
        let earlier = sure[..<index]
        let start = earlier.filter { $0.upperBound >= row.lowerBound }.map(\.lowerBound).min().map { min($0, row.lowerBound) } ?? row.lowerBound
        sure[index] = start...sure[index].upperBound
        sure.removeSubrange(..<index)
        sure.insert(contentsOf: earlier.filter { $0.upperBound < start }, at: 0)
        return belongingToTheEnd(sure, row: start...row.upperBound, in: seen, duration: duration)
    }

    /// The director's own card shortly before the first of the parts is where they begin, whatever a scene around it shows.
    private static func withTheDirector(_ parts: [(first: Int, last: Int)], in seen: [Seen]) -> [(first: Int, last: Int)] {
        guard let first = parts.first, !seen[first.first].isDirector,
              let director = seen[..<first.first].firstIndex(where: { ($0.isDirector || $0.isFilmBy) && $0.card != nil && seen[first.first].time - $0.time <= directorBefore }) else { return parts }
        // What stands between them without a word is left to be seen when it is long enough.
        let card = seen[..<first.first].lastIndex { $0.card != nil } ?? director
        return seen[first.first].time - seen[card].time < shortScene ? [(director, first.last)] + parts.dropFirst() : [(director, card)] + parts
    }

    /// The film may go on for a few minutes after the first lists.
    private static func withTheListsBefore(_ parts: [(first: Int, last: Int)], in seen: [Seen]) -> [(first: Int, last: Int)] {
        guard let first = parts.first?.first, let before = sureParts(of: seen).last(where: { $0.upperBound < first }),
              seen[first].time - seen[before.upperBound].time <= storyAfterCards else { return parts }
        let lists = before.filter { seen[$0].saysJobs && seen[$0].pieces >= fewestPiecesOfAList }.reduce(into: [Set<String>]()) { lists, index in
            if !lists.contains(where: { isSame($0, seen[index].words) }) { lists.append(seen[index].words) }
        }
        return lists.count >= surelyLists ? [(before.lowerBound, before.upperBound)] + parts : parts
    }

    /// The names of the stars over drawings between two parts are no scene.
    private static func joinedByCards(_ sure: [ClosedRange<Int>], in seen: [Seen]) -> [ClosedRange<Int>] {
        sure.reduce(into: []) { parts, part in
            guard let before = parts.last, part.lowerBound - before.upperBound > 1 else { parts.append(part); return }
            let cards = (before.upperBound + 1..<part.lowerBound).filter { seen[$0].card != nil && (seen[$0].isFirm || seen[$0].isStacked) }
            let time = seen[part.lowerBound].time - seen[before.upperBound].time, all = [before.upperBound] + cards + [part.lowerBound]
            guard different(cards, in: seen).count >= fewestCards, time / Double(cards.count) <= cardsPace,
                  zip(all, all.dropFirst()).allSatisfy({ seen[$1].time - seen[$0].time < scene }) else { parts.append(part); return }
            parts[parts.count - 1] = before.lowerBound...part.upperBound
        }
    }

    /// Whether the part says no job, and shows one text all the time or hardly any names: the front of a shop with
    /// everything it sells, notes on a wall.
    private static func isSign(_ part: ClosedRange<Int>, in seen: [Seen]) -> Bool {
        let texts = seen[part].filter { !$0.words.isEmpty }
        guard part.upperBound < seen.count - 1, let first = texts.first else { return false }
        guard !texts.contains(where: \.saysJobs) else { return false }
        let pieces = texts.reduce(0) { $0 + $1.pieces }, names = texts.reduce(0) { $0 + $1.namePieces }
        return names * 3 < pieces || texts.allSatisfy { isSame($0.words, first.words) }
            || (texts.contains(where: \.isEastAsian) && !texts.contains { $0.dark >= 0.9 })
    }

    /// Those of the parts that follow each other to the end of the film, without the ones that much story follows.
    private static func belongingToTheEnd(
        _ sure: [ClosedRange<Int>], row: ClosedRange<Int>?, in seen: [Seen], duration: Double
    ) -> [(first: Int, last: Int)] {
        var parts: [(first: Int, last: Int)] = []
        var next = duration
        for (index, part) in sure.enumerated().reversed() {
            let first = part.lowerBound == row?.lowerBound ? part.lowerBound : firstNames(before: part.lowerBound, after: index > 0 ? sure[index - 1].upperBound : -1, in: seen)
            let start = seen[first].time, end = part.upperBound + 1 < seen.count ? seen[part.upperBound + 1].time : duration
            // Some films go on for minutes after a whole list.
            let isList = seen[part].count { $0.pieces >= 12 && $0.saysJobs && $0.dark >= 0.7 } >= surelyLists
            // The first cards, then a scene of a few minutes, then the list.
            let isBeginning = seen[part].contains(where: \.isDirector) && seen[part].count { $0.card != nil && $0.saysJobs } >= 3
            // An episode's short ones, then a few minutes on how it was made.
            let isOnBlack = seen[part].count { $0.saysJobs && $0.dark >= 0.9 } >= surelyLists
            guard end > start, next - end <= max(isList ? storyAfterAList : isBeginning || isOnBlack ? storyAfterCards : storyAfter, (end - start) * 1.5) else { continue }
            parts.append((first, part.upperBound))
            next = start
        }
        return parts.reversed()
    }

    /// The first card's time, or the film's own mark of a chapter when there is one between the last picture without
    /// a card and the first one with it: that is where it really begins.
    private static func beginning(of first: Int, in seen: [Seen], chapters: [Double]) -> Double {
        let time = seen[first].time
        guard first > 0 else { return time }
        return chapters.last { $0 < time && $0 > seen[first - 1].time && time - $0 <= longestGap } ?? time
    }

    /// The likeliest course of the film, story and credits in turn (Viterbi's algorithm). Returns the
    /// pictures (indexes) that belong to credits.
    private static func course(of seen: [Seen]) -> [ClosedRange<Int>] {
        // What speaks for the best course so far that is in the story now, and for the best one that is in credits.
        // The first picture is rather the story.
        var story = 0.0, credits = -3.0
        var cameFromCredits: [(story: Bool, credits: Bool)] = []
        let nights = nights(in: seen)
        for (index, picture) in seen.enumerated() {
            let gap = index + 1 < seen.count ? min(longestGap, seen[index + 1].time - picture.time) : 3
            let weight = (nights.contains(index) ? night : picture.weight) * max(0.4, gap / 5)
            let turnsBack = credits - turn >= story, staysOn = credits >= story - turn
            cameFromCredits.append((turnsBack, staysOn))
            (story, credits) = ((turnsBack ? credits - turn : story) - weight, (staysOn ? credits : story - turn) + weight)
        }
        var parts: [ClosedRange<Int>] = []
        var isCredits = credits > story
        for index in seen.indices.reversed() {
            if isCredits {
                if let part = parts.last, part.lowerBound == index + 1 {
                    parts[parts.count - 1] = index...part.upperBound
                } else {
                    parts.append(index...index)
                }
            }
            isCredits = isCredits ? cameFromCredits[index].credits : cameFromCredits[index].story
        }
        return parts.reversed()
    }

    /// The pictures (indexes) that are black for longer than between any two cards: a scene at night.
    private static func nights(in seen: [Seen]) -> IndexSet {
        var nights = IndexSet(), first: Int?
        for index in seen.indices {
            guard seen[index].weight != black else { first = first ?? index; continue }
            if let first, seen[index].time - seen[first].time >= longNight { nights.insert(integersIn: first..<index) }
            first = nil
        }
        return nights
    }

    /// From a first card to a last one each, with the scenes between them left out.
    private static func sureParts(of seen: [Seen]) -> [ClosedRange<Int>] {
        course(of: seen).flatMap { part -> [ClosedRange<Int>] in
            var pieces: [ClosedRange<Int>] = [], start = part.lowerBound
            // The first and the last picture of what may be a scene, and the scene it is so far.
            var maybe: (first: Int, last: Int)?, found: (first: Int, last: Int)?
            for index in part {
                if seen[index].weight <= -0.5, seen[index].names == nil {
                    maybe = (maybe?.first ?? index, index)
                    continue
                }
                guard let now = maybe else { continue }
                if isScene(now.first...now.last, in: seen) { found = now }
                // Shelves in a shop are a lot to read, too: only a job or names end the scene.
                guard seen[index].isFirm || index == part.upperBound else { continue }
                if let scene = found {
                    if scene.first > start { pieces.append(start...(scene.first - 1)) }
                    start = scene.last + 1
                }
                (maybe, found) = (nil, nil)
            }
            return pieces + [start...part.upperBound]
        }.flatMap { withoutShortScenes($0, in: seen) }.compactMap { cards(in: $0, of: seen) }
    }

    /// Something to read in the scene and then a sentence, before anybody's name or job: both belong to the film.
    private static func behindSentences(_ first: Int, in part: ClosedRange<Int>, of seen: [Seen]) -> Int {
        guard !seen[first].saysJobs, seen[first].card == nil, seen[first].pieces <= 3, let firm = part.first(where: { seen[$0].saysJobs || seen[$0].card != nil }), seen[firm].time - seen[first].time <= longScene,
              let sentence = seen[first..<firm].lastIndex(where: { $0.isProse }) else { return first }
        return seen[(sentence + 1)...firm].firstIndex { $0.pieces > 0 } ?? firm
    }

    /// A lot to read in the picture, no card and nobody's job, and the scene goes on after it: a menu on a television,
    /// a shelf. Where the texts on black begin, the credits do.
    private static func behindAPage(_ first: Int, in part: ClosedRange<Int>, of seen: [Seen]) -> Int {
        guard let next = part.first(where: { seen[$0].pieces > 0 && (seen[$0].saysJobs || seen[$0].dark >= 0.9 || seen[$0].card != nil) }), next > first,
              seen[next].dark >= 0.9, seen[next].time - seen[first].time <= scene, seen[first..<next].contains(where: { $0.weight <= -0.5 }) else { return first }
        return next
    }

    /// Pictures without a word that aren't black, from the first of them to the last one, where the texts around them
    /// are on black: a scene in the middle of a list or after it, however short or dark.
    private static func gaps(in part: ClosedRange<Int>, of seen: [Seen]) -> [ClosedRange<Int>] {
        var gaps: [ClosedRange<Int>] = [], gap: ClosedRange<Int>?
        func close() {
            defer { gap = nil }
            guard let found = gap else { return }
            let before = seen[part.lowerBound..<found.lowerBound].filter { $0.pieces > 0 }.suffix(4)
            let around = before + seen[(found.upperBound + 1)..<(part.upperBound + 1)].filter { $0.pieces > 0 }.prefix(4)
            if before.count >= 2, around.count(where: { $0.dark >= 0.8 }) * 4 >= around.count * 3 { gaps.append(found) }
        }
        for index in part {
            if seen[index].pieces > 0, !seen[index].isSubtitle { close() } else if seen[index].weight <= -0.5 { gap = (gap?.lowerBound ?? index)...index }
        }
        close()
        return gaps
    }

    private static func withoutShortScenes(_ part: ClosedRange<Int>, in seen: [Seen]) -> [ClosedRange<Int>] {
        var parts: [ClosedRange<Int>] = [], start = part.lowerBound
        for gap in gaps(in: part, of: seen) {
            let next = seen[gap.upperBound...].firstIndex { $0.pieces > 0 && !$0.isSubtitle } ?? seen.count
            let end = next < seen.count ? seen[next].time : seen[gap.upperBound].time + shortSceneStep
            guard end - seen[gap.lowerBound].time >= shortScene else { continue }
            if gap.lowerBound > start { parts.append(start...(gap.lowerBound - 1)) }
            start = gap.upperBound + 1
        }
        return start <= part.upperBound ? parts + [start...part.upperBound] : parts
    }

    /// Whether the picture is sentences, or shows the same as one right after it that is: while they fade in, their end
    /// can't be read yet.
    private static func isOther(_ index: Int, in part: ClosedRange<Int>, of seen: [Seen]) -> Bool {
        let picture = seen[index]
        // A list over the last scene that rolls on: some of its lines are on the next pictures as well.
        if picture.isOther, !picture.isProse, picture.weight >= 1, let next = part.first(where: { $0 > index }), seen[next].time - picture.time <= longestGap,
           picture.words.intersection(seen[next].words).count >= sameWords, !isOther(next, in: part, of: seen) { return false }
        return picture.isOther || comesBack(index, in: seen) || (!picture.saysJobs && picture.card == nil && part.contains {
            $0 > index && seen[$0].isProse && seen[$0].time - picture.time <= (picture.isStatement ? step : longestGap)
                && (picture.isStatement || isSame(seen[$0].words, picture.words))
        })
    }

    /// Somebody's name alone, and right after it sentences on what became of them.
    private static func isPortrait(_ index: Int, in part: ClosedRange<Int>, of seen: [Seen]) -> Bool {
        let picture = seen[index]
        return picture.card != nil && !picture.saysJobs && picture.pieces <= 2 && part.contains {
            $0 > index && seen[$0].isProse && seen[$0].time - picture.time <= longestGap && isSame(seen[$0].words, picture.words)
        }
    }

    /// Whether the text is on somebody's shirt or on a wall: no card is there again after pictures without it.
    private static func comesBack(_ index: Int, in seen: [Seen]) -> Bool {
        let picture = seen[index]
        guard !picture.saysJobs, picture.dark < 0.9, picture.words.count >= 2 else { return false }
        return [Array(seen[(index + 1)...].prefix(while: { $0.time - picture.time <= scene })), seen[..<index].reversed().prefix(while: { picture.time - $0.time <= scene })].contains { others in
            var without = 0
            for other in others {
                if other.words.isEmpty || other.words.count > picture.words.count * 2 + 2 || !isSame(other.words, picture.words) { without += 1 } else if without >= 3 { return true }
            }
            return false
        }
    }

    /// Whether these pictures in the middle of credits are a scene: half a minute, most of it without a text. One card
    /// after another is none: the cast over pictures from the film.
    private static func isScene(_ part: ClosedRange<Int>, in seen: [Seen]) -> Bool {
        let time = seen[part.upperBound + 1].time - seen[part.lowerBound].time
        guard time >= scene, part.count(where: { seen[$0].weight <= -0.5 && seen[$0].names == nil }) * 5 >= part.count * 3 else { return false }
        let several = different(part.filter { seen[$0].card != nil }, in: seen).count
        return several < 3 || time / Double(several) > cardsPace
    }

    /// The part from its first card to its last one. A dark scene without a word looks much like the black
    /// between two cards, and one before the credits, or after them, isn't theirs. Black up to the film's end is.
    /// What became of everybody, in a few sentences before the first name, still belongs to the film, and so do photos.
    private static func cards(in part: ClosedRange<Int>, of seen: [Seen]) -> ClosedRange<Int>? {
        let any = part.first { seen[$0].weight > black }
        let sure = part.first { seen[$0].weight > black && !isOther($0, in: part, of: seen) }
        guard var first = any.flatMap({ any in sure.flatMap { seen[$0].time - seen[any].time <= (seen[$0].weight >= 2 ? longWords : longScene) ? $0 : nil } }) ?? any,
              let last = part.last(where: { seen[$0].weight > black }) else { return nil }
        // Better a little late than over the end of the story: signs in the last scene and sentences aren't the first card.
        if seen[first].isDoubtful {
            // Nothing but sentences: the file ends before the credits.
            guard let clear = part.first(where: { $0 > first && $0 <= last && seen[$0].pieces > 0 && !seen[$0].isDoubtful && !isPortrait($0, in: part, of: seen) }) else { return nil }
            if seen[clear].time - seen[first].time <= longPortraits { first = clear }
        }
        first = behindAPage(behindSentences(first, in: first...last, of: seen), in: first...last, of: seen)
        return first...(part.upperBound == seen.count - 1 ? part.upperBound : last)
    }
}
