//
//  NuvioFormatting.swift
//  NuvioTV
//
//  Created for NuvioTVOS modularization.
//

import Foundation

enum NuvioDateDisplay {
    /// Formatted dates by input. Cards and episode rows format their dates every time they
    /// redraw, and each formatting goes through ICU (seen in main-thread samples on an Apple
    /// TV); the same few dates come back again and again.
    private static let formatted = NSCache<NSString, NSString>()
    private static let monthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December"
    ]

    static func formattedDate(
        _ value: String?,
        timeZone: TimeZone = .current
    ) -> String? {
        formattedDate(value, fullDates: showsFullDates, timeZone: timeZone)
    }

    static func formattedDate(
        _ value: String?,
        fullDates: Bool,
        timeZone: TimeZone = .current
    ) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let locale = L10n.activeLocale
        let cacheKey = "\(fullDates ? "f" : "y")\u{1}\(timeZone.identifier)\u{1}\(locale.identifier)\u{1}\(value)" as NSString
        if let cached = formatted.object(forKey: cacheKey) { return cached as String }
        guard let result = format(value, fullDates: fullDates, timeZone: timeZone, locale: locale) else { return nil }
        formatted.setObject(result as NSString, forKey: cacheKey)
        return result
    }

    private static func format(
        _ value: String,
        fullDates: Bool,
        timeZone: TimeZone,
        locale: Locale
    ) -> String? {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return nil
        }
        if raw.caseInsensitiveCompare("tbd") == .orderedSame || raw.caseInsensitiveCompare("tba") == .orderedSame {
            return "TBD"
        }

        if let timestamp = EpisodeReleasePolicy.timestampDate(for: raw) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let components = calendar.dateComponents([.year, .month, .day], from: timestamp)
            if let year = components.year,
               let month = components.month,
               let day = components.day,
               (1...12).contains(month) {
                if !fullDates {
                    return String(format: "%04d", year)
                }
                return formatCalendarDate(year: year, month: month, day: day, timeZone: timeZone, locale: locale)
            }
        }

        let datePart = String(raw.prefix(10))
        if !fullDates {
            let year = String(datePart.prefix(4))
            return Int(year) == nil ? raw : year
        }
        guard let components = parseCalendarDay(datePart) else {
            return raw
        }

        return formatCalendarDate(year: components.year, month: components.month, day: components.day, timeZone: timeZone, locale: locale)
    }

    private static func formatCalendarDate(
        year: Int,
        month: Int,
        day: Int,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        let langCode = locale.language.languageCode?.identifier ?? "en"
        if langCode == "en" {
            return "\(monthNames[month - 1]) \(day), \(String(format: "%04d", year))"
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let date = calendar.date(from: comps) else {
            return "\(monthNames[month - 1]) \(day), \(String(format: "%04d", year))"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("MMMMdy")
        return formatter.string(from: date)
    }

    private static func parseCalendarDay(_ datePart: String) -> (year: Int, month: Int, day: Int)? {
        let bytes = Array(datePart.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        func number(_ start: Int, _ count: Int) -> Int? {
            var value = 0
            for index in start..<(start + count) {
                let byte = bytes[index]
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = number(0, 4),
              let month = number(5, 2),
              let day = number(8, 2),
              year > 0,
              (1...12).contains(month) else {
            return nil
        }
        let maxDay: Int
        switch month {
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = isLeap ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        guard (1...maxDay).contains(day) else { return nil }
        return (year, month, day)
    }

    private static var showsFullDates: Bool {
        let key = "nuvio.tv.settings.layout.showFullDates"
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
}

/// Formats Stremio/Cinemeta runtime strings ("142 min", "120", "1h 55min")
/// into hour/minute display ("2h 22m", "2h", "45m").
enum NuvioRuntimeDisplay {
    static func formatted(_ runtime: String?) -> String? {
        guard let runtime = runtime?.trimmingCharacters(in: .whitespacesAndNewlines),
              !runtime.isEmpty else {
            return nil
        }

        let normalized = runtime.lowercased()
        let hours = firstNumber(in: normalized, pattern: #"(\d+)\s*h"#)
        let minutes = firstNumber(in: normalized, pattern: #"(\d+)\s*m(?:in)?"#)
        let totalMinutes: Int?

        if hours != nil || minutes != nil {
            totalMinutes = (hours ?? 0) * 60 + (minutes ?? 0)
        } else {
            totalMinutes = Int(normalized.filter(\.isNumber))
        }

        guard let totalMinutes, totalMinutes > 0 else {
            return runtime
        }

        let wholeHours = totalMinutes / 60
        let remainingMinutes = totalMinutes % 60

        if wholeHours > 0 && remainingMinutes > 0 {
            return "\(wholeHours)h \(remainingMinutes)m"
        } else if wholeHours > 0 {
            return "\(wholeHours)h"
        } else {
            return "\(remainingMinutes)m"
        }
    }

    private static func firstNumber(in value: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: value,
                range: NSRange(value.startIndex..<value.endIndex, in: value)
              ),
              let range = Range(match.range(at: 1), in: value) else {
            return nil
        }
        return Int(value[range])
    }
}

/// Formats the last-played relative timestamp on source cards into minutes (and hours/days),
/// omitting seconds and starting at "0 min".
@MainActor
enum NuvioLastPlayedDisplay {
    private static let formatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.day, .hour, .minute]
        f.unitsStyle = .short
        f.maximumUnitCount = 2
        return f
    }()

    static func formatted(from date: Date, relativeTo now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        return formatter.string(from: elapsed) ?? "0 min"
    }
}

