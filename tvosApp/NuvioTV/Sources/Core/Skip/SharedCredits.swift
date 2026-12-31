import Foundation

/// A film's closing credits in one file, as the database has them.
struct SharedCredits: Codable, Equatable, Sendable {
    /// `FilmCredits.rule` that found them. A newer one may find them better.
    var rule: Int
    /// In the order of the film; the scenes between them aren't theirs. None when the rule found no credits.
    var parts: [HeardOpening]

    init(rule: Int, parts: [FilmCredits.Part], duration: Double) {
        let round = { (seconds: Double) in (seconds * 100).rounded() / 100 }
        self.rule = rule
        self.parts = parts.map { HeardOpening(start: round($0.start), end: round(min($0.end, duration))) }
    }

    /// They are found on single pictures, not on every one.
    private static let sameTimes: Double = 5

    /// Whether they say the same, whichever rule told them.
    func isSame(as other: SharedCredits) -> Bool {
        parts.count == other.parts.count && zip(parts, other.parts).allSatisfy { abs($0.start - $1.start) < Self.sameTimes && abs($0.end - $1.end) < Self.sameTimes }
    }

    var line: String { parts.isEmpty ? "no credits" : parts.map { "\(Int($0.start))-\(Int($0.end))" }.joined(separator: " ") }

    /// As good as what a search here would find.
    var isRecent: Bool { rule >= FilmCredits.rule }
}
