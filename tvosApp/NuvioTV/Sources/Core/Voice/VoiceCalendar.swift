import Foundation

/// A day of the calendar that was said: "what's on tonight", "anime this week", "show December 24th
/// in the calendar". English only.
struct VoiceCalendarRequest: Equatable {
    var day: CalendarDay
    /// The kind of titles that was named; nil leaves the calendar's filter.
    var filter: CalendarFilter?

    /// Nil unless every word is about a day or about what airs, so titles such as "The Day After
    /// Tomorrow" and "Friday Night Lights" stay titles.
    /// - Parameter onCalendar: the calendar is on screen, so the day alone is enough.
    init?(_ words: VoiceWords, onCalendar: Bool = false, today: CalendarDay) {
        var rest = words.plains.map { $0.hasSuffix("s") && Self.dayNames.contains(String($0.dropLast())) ? String($0.dropLast()) : $0 }
        var day: CalendarDay?
        // The longest words that name a day, wherever they are.
        search: for length in stride(from: min(6, rest.count), through: 1, by: -1) {
            for start in 0...(rest.count - length) {
                guard let found = Self.day(Array(rest[start..<(start + length)]), today: today) else { continue }
                day = found
                rest.removeSubrange(start..<(start + length))
                break search
            }
        }
        guard rest.allSatisfy(Self.calendarWords.contains) else { return nil }
        let plain = rest.joined(separator: " ")
        // "Show me next week", but "Christmas" is what to watch.
        let isHoliday = words.plains.contains { ["christmas", "year", "years"].contains($0) } && ![" at ", " on "].contains(where: words.plain.contains)
        let isAsked = onCalendar || (words.after(Self.showing) != nil && !isHoliday)
        // "Christmas movies" are a kind of movies, "what movies are on at Christmas" a day.
        let signals = isHoliday ? Self.signals.subtracting(["anime", "animes", "movies", "films", "shows", "series"]) : Self.signals
        guard day != nil ? isAsked || rest.contains(where: signals.contains) : Self.isAboutToday(plain) else { return nil }
        self.day = day ?? today
        filter = Self.filters.first { rest.contains($0.0) }?.1
    }

    // MARK: Words

    private static let showing = ["show me", "show", "go to", "jump to", "take me to", "how about", "what about", "and"]
    private static let filters: [(String, CalendarFilter)] = [
        ("anime", .anime), ("animes", .anime), ("movie", .movies), ("movies", .movies), ("film", .movies), ("films", .movies),
        ("premieres", .premieres), ("premiere", .premieres), ("premiering", .premieres), ("premiers", .premieres), ("series", .series),
    ]
    /// Words that make a day a question about the calendar.
    private static let signals: Set<String> = [
        "what", "whats", "which", "anything", "something", "airing", "airs", "air", "aired", "calendar", "schedule", "scheduled", "episode", "episodes",
        "release", "releases", "released", "releasing", "premiere", "premieres", "premiering", "premiers", "new", "upcoming", "coming", "out", "anime",
        "animes", "movies", "films", "shows", "series", "program", "programme", "broadcast", "guide", "lineup",
    ]
    private static let calendarWords: Set<String> = signals.union([
        "is", "are", "was", "were", "will", "be", "being", "on", "tv", "there", "to", "watch", "me", "show", "the", "a", "an", "any", "my", "for", "of", "in",
        "at", "do", "does", "did", "i", "we", "have", "has", "get", "gets", "come", "comes", "came", "up", "open", "go", "see", "view", "display", "tell",
        "check", "list", "find", "all", "and", "movie", "film", "that", "nuvio", "television", "going", "next", "scheduled", "date", "day", "about", "how",
        "look", "when", "take", "from", "going", "whos", "jump",
    ])

    /// With no day said: "what's on", "any new episodes", "what's coming up".
    private static func isAboutToday(_ plain: String) -> Bool {
        let ends = ["", " on tv", " to watch", " in the calendar", " in my calendar", " now"]
        let things = ["episodes", "releases", "shows", "series", "anime", "movies", "premieres"]
        var phrases = ["whats on", "what is on", "whats on tv", "what is on tv", "whats airing", "what is airing", "whats new", "what is new", "whats coming up", "what is coming up", "whats coming out",
                       "what is coming out", "whats coming", "whats upcoming", "whats out", "whats scheduled", "is there anything new", "is anything new on", "anything new",
                       "whats in my calendar", "whats on my calendar", "whats in the calendar", "whats on the calendar", "airing schedule", "release schedule", "tv schedule",
                       "release calendar", "my schedule", "the schedule"]
        for thing in things {
            for start in ["any new", "are there any new", "are there new", "show me new", "show new", "show me the new", "upcoming", "show me upcoming", "show upcoming", "what new",
                          "show me the upcoming", "whats the new", "do i have any new", "do i have new", "open upcoming", "see upcoming", "open new"] {
                phrases.append("\(start) \(thing)")
            }
            phrases += ["what \(thing) are on", "what \(thing) are airing", "what \(thing) are coming", "what \(thing) are coming up", "what \(thing) are coming out",
                        "which \(thing) are airing", "what \(thing) is on", "what \(thing) is airing", "what \(thing) air", "what \(thing) airs", "\(thing) calendar",
                        "\(thing) schedule", "open the \(thing) calendar", "show me the \(thing) calendar", "show me the \(thing) schedule"]
        }
        return phrases.contains { phrase in ends.contains { phrase + $0 == plain } }
    }

    // MARK: Days

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let dayNames: Set<String> = Set(weekdays + months + ["today", "tomorrow", "yesterday", "tonight", "week", "weekend", "month"])
    private static let ordinals = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth",
        "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth", "twenty-first", "twenty-second", "twenty-third", "twenty-fourth", "twenty-fifth",
        "twenty-sixth", "twenty-seventh", "twenty-eighth", "twenty-ninth", "thirtieth", "thirty-first",
    ]

    /// "24", "24th" or "twenty-fourth"; 1 to 31. An ordinal is needed where a bare number could be anything.
    private static func dayNumber(_ word: String, ordinalOnly: Bool = false) -> Int? {
        if let index = ordinals.firstIndex(of: word) { return index + 1 }
        let digits = ["st", "nd", "rd", "th"].contains { word.hasSuffix($0) } ? String(word.dropLast(2)) : (ordinalOnly ? "" : word)
        return Int(digits).flatMap { (1...31).contains($0) ? $0 : nil }
    }

    private static func day(_ said: [String], today: CalendarDay) -> CalendarDay? {
        var words = said
        if words.count > 1, ["on", "for", "in", "from", "of"].contains(words[0]), words[0] != "in" || !["day", "days", "week", "weeks", "month", "months"].contains(words.last!) {
            words.removeFirst()
        }
        if words.count > 1, words[0] == "the" { words.removeFirst() }
        // "Tomorrow night", "Friday evening", "this evening".
        if words.count > 1, ["night", "evening", "morning", "afternoon"].contains(words.last!) {
            words.removeLast()
            if words == ["this"] { return today }
        }
        let plain = words.joined(separator: " ")
        // The calendar's week starts as the Apple TV's does.
        let sinceWeekStart = (today.weekday - Calendar.current.firstWeekday + 7) % 7
        let untilSaturday = 7 - today.weekday
        switch plain {
        case "today", "tonight", "this week", "week", "this month", "right now", "now", "current week", "current month", "these days": return today
        case "tomorrow": return today.adding(days: 1)
        case "yesterday": return today.adding(days: -1)
        case "day after tomorrow": return today.adding(days: 2)
        case "day before yesterday": return today.adding(days: -2)
        case "next week", "following week": return today.adding(days: 7 - sinceWeekStart)
        case "last week", "previous week": return today.adding(days: -7 - sinceWeekStart)
        case "weekend", "this weekend": return today.weekday == 1 ? today : today.adding(days: untilSaturday)
        case "next weekend": return today.adding(days: (today.weekday == 1 ? -1 : untilSaturday) + 7)
        case "last weekend": return today.adding(days: (today.weekday == 1 ? -1 : untilSaturday) - 7)
        case "next month", "following month": return today.firstOfMonth.addingMonths(1)
        case "last month", "previous month": return today.firstOfMonth.addingMonths(-1)
        case "christmas", "christmas day": return coming(month: 12, day: 25, today: today)
        case "christmas eve": return coming(month: 12, day: 24, today: today)
        case "new years eve", "new year eve": return coming(month: 12, day: 31, today: today)
        case "new years day", "new year": return coming(month: 1, day: 1, today: today)
        default: break
        }
        if let name = words.last, let weekday = weekdays.firstIndex(of: name), words.count <= 2 {
            let ahead = (weekday + 1 - today.weekday + 7) % 7
            switch words.count == 1 ? "this" : words[0] {
            case "this", "coming": return today.adding(days: ahead)
            case "next": return today.adding(days: ahead == 0 ? 7 : ahead)
            case "last": return today.adding(days: ahead - 7)
            default: return nil
            }
        }
        // "In three days", "three days from now".
        if let unit = ["day": 1, "days": 1, "week": 7, "weeks": 7][words.last == "now" ? words.dropLast(2).last ?? "" : words.last ?? ""] {
            let number = words.first == "in" ? words.dropFirst().dropLast() : words.count > 3 && words.suffix(2) == ["from", "now"] ? words.dropLast(3) : []
            if number.count == 1, let count = VoiceNumber.value(number.first!), count >= 1, count <= 60 { return today.adding(days: Int(count) * unit) }
        }
        if let index = words.firstIndex(where: months.contains) {
            let month = months.firstIndex(of: words[index])! + 1
            var others = words
            others.remove(at: index)
            if others.isEmpty { return month == today.month ? today : coming(month: month, day: 1, today: today) }
            others.removeAll { ["of", "the"].contains($0) }
            guard others.count == 1, let number = dayNumber(others[0]) else { return nil }
            return coming(month: month, day: number, today: today)
        }
        if words.count == 1, said.count > 1, let number = dayNumber(words[0], ordinalOnly: true) {
            let here = number >= today.day ? today.firstOfMonth : today.firstOfMonth.addingMonths(1)
            return number <= here.daysInMonth ? CalendarDay(year: here.year, month: here.month, day: number) : nil
        }
        return nil
    }

    /// The nearest such date: months just gone are meant as gone, others as ahead.
    private static func coming(month: Int, day: Int, today: CalendarDay) -> CalendarDay? {
        let ahead = (month - today.month + 12) % 12
        let first = today.firstOfMonth.addingMonths(ahead >= 10 ? ahead - 12 : ahead)
        return day <= first.daysInMonth ? CalendarDay(year: first.year, month: first.month, day: day) : nil
    }
}
