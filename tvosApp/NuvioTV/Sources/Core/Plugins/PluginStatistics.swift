import Foundation

/// How one source a plugin asks (an indexer, say) answered, day by day. The plugin counts and keeps
/// it: an `info` field of its settings form brings it in `stats`, next to the same in words for apps
/// that don't know the key. Nuvio only draws it (`PluginStatisticsView`).
struct PluginStatistics: Equatable {
    enum State: String {
        case ok, warning, error, idle
    }

    struct Count: Equatable {
        /// Requests that brought something, brought nothing, and failed.
        var ok = 0, empty = 0, failed = 0
        /// Everything found (releases).
        var items = 0
        /// Time spent waiting for all the answers.
        var milliseconds = 0

        var requests: Int { ok + empty + failed }
        var averageMilliseconds: Int? { requests == 0 ? nil : milliseconds / requests }

        static func + (a: Count, b: Count) -> Count {
            Count(
                ok: a.ok + b.ok, empty: a.empty + b.empty, failed: a.failed + b.failed,
                items: a.items + b.items, milliseconds: a.milliseconds + b.milliseconds
            )
        }
    }

    struct Limit: Equatable {
        let used: Int
        let max: Int
        var share: Double { min(Double(used) / Double(max), 1) }
    }

    /// One day on screen, a day without requests included.
    struct Day: Equatable, Identifiable {
        let date: Date
        let count: Count
        var id: Date { date }
    }

    static let dayCount = 30

    let name: String
    let state: State
    /// The state in the plugin's words ("Working", "Paused until 21:40").
    let stateText: String
    /// By day as the plugin writes it ("2026-12-26").
    let days: [String: Count]
    /// Today's requests of the ones the source allows, as it reports them.
    let limit: Limit?
    /// The last thing that went wrong.
    let problem: String?

    init(name: String, state: State = .ok, stateText: String = "", days: [String: Count], limit: Limit? = nil, problem: String? = nil) {
        self.name = name
        self.state = state
        self.stateText = stateText
        self.days = days
        self.limit = limit
        self.problem = problem
    }

    /// Nil when it isn't statistics; anything odd in it is left out.
    init?(_ value: Any?) {
        guard let object = value as? [String: Any], let name = Self.text(object["name"], limit: 60) else { return nil }
        var days: [String: Count] = [:]
        for case let day as [String: Any] in (object["days"] as? [Any] ?? []).prefix(400) {
            guard let key = Self.text(day["day"], limit: 10) else { continue }
            days[key] = Count(
                ok: Self.number(day["ok"]), empty: Self.number(day["empty"]), failed: Self.number(day["failed"]),
                items: Self.number(day["items"]), milliseconds: Self.number(day["ms"])
            )
        }
        var limit: Limit?
        if let object = object["limit"] as? [String: Any], Self.number(object["max"]) > 0 {
            limit = Limit(used: Self.number(object["used"]), max: Self.number(object["max"]))
        }
        self.init(
            name: name,
            state: Self.text(object["state"], limit: 10).flatMap(State.init) ?? .ok,
            stateText: Self.text(object["stateText"], limit: 60) ?? "",
            days: days,
            limit: limit,
            problem: Self.text(object["problem"], limit: 200)
        )
    }

    /// The last 30 days, today last.
    func lastDays(now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        (0..<Self.dayCount).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now)) else { return nil }
            return Day(date: date, count: days[Self.key(date, timeZone: calendar.timeZone)] ?? Count())
        }
    }

    /// Several sources together, day by day.
    static func lastDays(_ sources: [PluginStatistics], now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        let all = sources.map { $0.lastDays(now: now, calendar: calendar) }
        guard let first = all.first else { return [] }
        return first.indices.map { index in Day(date: first[index].date, count: total(all.map { $0[index] })) }
    }

    static func total(_ days: [Day]) -> Count {
        days.reduce(Count()) { $0 + $1.count }
    }

    /// The plugin's own day: always the Gregorian one, whatever calendar the Apple TV shows.
    private static func key(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private static func text(_ value: Any?, limit: Int) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(limit))
    }

    private static func number(_ value: Any?) -> Int {
        guard let number = (value as? NSNumber)?.doubleValue, number.isFinite, number > 0 else { return 0 }
        return Int(min(number, 1_000_000_000_000))
    }
}
