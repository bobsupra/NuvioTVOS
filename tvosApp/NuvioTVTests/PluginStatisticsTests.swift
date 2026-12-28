import XCTest
@testable import NuvioTV

final class PluginStatisticsTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Prague")!
        return calendar
    }

    private func date(_ day: Int, _ month: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 21))!
    }

    func testReadsWhatAPluginSends() throws {
        let fields = PluginSettingField.parseLayout([
            ["type": "info", "label": "Intro"],
            [
                "type": "info", "label": "NZBGeek — statistics", "description": "Today: 7 requests",
                "stats": [
                    "name": "NZBGeek", "state": "warning", "stateText": "Limit almost used",
                    "days": [["day": "2026-12-26", "ok": 4, "empty": 2, "failed": 1, "items": 90, "ms": 2_800]],
                    "limit": ["used": 46, "max": 50], "problem": "Timed out"
                ] as [String: Any]
            ] as [String: Any],
            // Only an info field has them.
            ["type": "toggle", "key": "a", "label": "A", "stats": ["name": "No"]] as [String: Any]
        ] as [Any])
        XCTAssertEqual(fields.map { $0.statistics != nil }, [false, true, false])
        let statistics = try XCTUnwrap(fields[1].statistics)
        XCTAssertEqual(fields[1].description, "Today: 7 requests")
        XCTAssertEqual(statistics.state, .warning)
        XCTAssertEqual(statistics.stateText, "Limit almost used")
        XCTAssertEqual(statistics.limit, .init(used: 46, max: 50))
        XCTAssertEqual(statistics.problem, "Timed out")
        let count = try XCTUnwrap(statistics.days["2026-12-26"])
        XCTAssertEqual(count.requests, 7)
        XCTAssertEqual(count.averageMilliseconds, 400)
    }

    func testLeavesOutWhatMakesNoSense() throws {
        XCTAssertNil(PluginStatistics(nil))
        XCTAssertNil(PluginStatistics("text"))
        XCTAssertNil(PluginStatistics(["days": []] as [String: Any]))
        let odd = try XCTUnwrap(PluginStatistics([
            "name": " A ", "state": "purple", "limit": ["used": 3, "max": 0],
            "days": [5, ["ok": 1], ["day": "2026-12-26", "ok": -3, "empty": "x", "failed": Double.infinity, "items": 2]] as [Any]
        ] as [String: Any]))
        XCTAssertEqual(odd.name, "A")
        XCTAssertEqual(odd.state, .ok)
        XCTAssertNil(odd.limit)
        XCTAssertEqual(odd.days, ["2026-12-26": .init(items: 2)])
        XCTAssertNil(odd.days["2026-12-26"]?.averageMilliseconds)
    }

    func testThirtyDaysWithTodayLast() {
        let one = PluginStatistics(name: "A", days: ["2026-12-26": .init(ok: 2), "2026-11-27": .init(failed: 1), "2026-11-26": .init(ok: 9)])
        let two = PluginStatistics(name: "B", days: ["2026-12-26": .init(empty: 3)])
        let days = PluginStatistics.lastDays([one, two], now: date(26, 12), calendar: calendar)
        XCTAssertEqual(days.count, 30)
        XCTAssertEqual(days.last?.count, .init(ok: 2, empty: 3))
        XCTAssertEqual(days.first?.count, .init(failed: 1), "the 31st day is over")
        XCTAssertEqual(PluginStatistics.total(days), .init(ok: 2, empty: 3, failed: 1))
        XCTAssertEqual(PluginStatistics.lastDays([], now: date(26, 12), calendar: calendar), [])
    }

    func testLineInWords() {
        XCTAssertEqual(PluginStatisticsText.line(.init(ok: 1), prefix: "Today: "), "Today: 1 request · 1 with results")
        XCTAssertEqual(PluginStatisticsText.line(.init(empty: 2, failed: 3)), "5 requests · 0 with results · 2 empty · 3 failed")
    }
}
