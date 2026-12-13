import Foundation
import XCTest
@testable import OpenQuotaCore

final class UsageActivityTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        calendar.firstWeekday = 2
        return calendar
    }

    // The preceding Sunday is a 23-hour day in Oslo.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 3, day: 31, hour: 14, minute: 30))! }
    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    private func sample(_ offset: Int, tokens: Int = 50, requests: Int = 1, model: String = "alpha",
                        device: UUID? = nil, provider: SpendProvider = .codex, cost: Double = 0) -> SpendDay {
        var total = SpendTotal()
        total.inputTokens = tokens
        total.pricedEvents = requests
        total.recordedUSD = cost
        return SpendDay(date: day(offset), provider: provider, model: model, total: total, device: device)
    }

    private func activity(_ days: [SpendDay], hours: [SpendDay] = []) -> UsageActivity {
        UsageActivity(history: SpendHistory(days: days, calendar: calendar, hours: hours), now: now, calendar: calendar)
    }

    func testLifetimeCountsEachLocalDayOnceAndKeepsOlderRecords() {
        let report = activity([
            sample(-1), sample(-2), sample(-1, tokens: 80, requests: 5),
            sample(-3), sample(-4, tokens: 0, requests: 0), sample(-5),
            sample(-401, tokens: 300), sample(-400, tokens: 0, cost: 2), sample(1, tokens: 900)
        ])
        XCTAssertEqual(report.total.tokens, 580)
        XCTAssertEqual(report.total.events, 11)
        XCTAssertEqual(report.total.dollars, 2)
        XCTAssertEqual(report.days.count, 6)
        XCTAssertEqual(report.days[day(-1)]?.tokens, 130)
        XCTAssertEqual(report.tokenRecord, day(-401))
        XCTAssertEqual(report.requestRecord, day(-1))
        XCTAssertEqual(report.longestStreak, 3)
        XCTAssertEqual(report.currentStreak, 3)
    }

    func testCurrentStreakExpiresAfterMissingYesterdayAndRestartsToday() {
        let previous = [sample(-3), sample(-2)]
        XCTAssertEqual(activity(previous).currentStreak, 0)
        let restarted = activity(previous + [sample(0)])
        XCTAssertEqual(restarted.longestStreak, 2)
        XCTAssertEqual(restarted.currentStreak, 1)
        XCTAssertEqual(restarted.tokenRecord, day(0), "Prefer the most recent tied day")
        XCTAssertEqual(activity(previous + [sample(-1), sample(0)]).currentStreak, 4)
    }

    func testCalendarIncludesExactly365DaysWithWeekdayPadding() {
        let report = activity([])
        XCTAssertEqual(report.currentStreak, 0)
        XCTAssertNil(report.tokenRecord)
        XCTAssertNil(report.requestRecord)
        XCTAssertEqual(report.weeks.count, 53)
        XCTAssertTrue(report.weeks.allSatisfy { $0.count == 7 })
        let dates = report.weeks.flatMap { $0 }.compactMap { $0 }
        XCTAssertEqual(dates, (-364...0).map(day))
        XCTAssertNil(report.weeks[0][0])
        XCTAssertEqual(report.weeks[52][1], day(0))
        XCTAssertNil(report.weeks[52][2])
    }

    func testModelAndDeviceRanksKeepUnknownAndSharedUsageSeparate() {
        let peer = UUID()
        let report = activity([
            sample(0, tokens: 100, device: peer), sample(-1, tokens: 70, device: UsageSync.shared),
            sample(-2, tokens: 80, provider: .claude, cost: 5), sample(-2, tokens: 10, model: "", device: peer)
        ])
        XCTAssertEqual(report.models.map(\.provider), [.codex, .claude])
        XCTAssertEqual(report.models.map { $0.total.tokens }, [170, 80])
        XCTAssertEqual(report.devices.map(\.key), [peer, nil, UsageSync.shared])
        XCTAssertEqual(report.devices.map(\.value), [110, 80, 70])
        XCTAssertEqual(report.total.tokens, 260)
    }

    func testHoursSumMatchingBucketsAndNeverAddToLifetime() {
        func hour(_ offset: Int, tokens: Int) -> SpendDay {
            let date = calendar.dateInterval(of: .hour, for: now.addingTimeInterval(Double(offset) * 3600))!.start
            return SpendDay(date: date, provider: .codex, total: sample(0, tokens: tokens).total)
        }
        let report = activity([sample(0)], hours: [
            hour(-25, tokens: 400), hour(-24, tokens: 60), hour(-1, tokens: 50), hour(-1, tokens: 30),
            hour(0, tokens: 20), hour(1, tokens: 500)
        ])
        XCTAssertEqual(report.hours.map(\.value), [80, 60, 20])
        XCTAssertEqual(report.hours.first?.key, hour(-1, tokens: 50).date)
        XCTAssertEqual(report.total.tokens, 50)
    }
}
