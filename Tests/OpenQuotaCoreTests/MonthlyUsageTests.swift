import Foundation
import XCTest
@testable import OpenQuotaCore

final class MonthlyUsageTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        return calendar
    }

    private func date(_ day: Int, month: Int = 2) -> Date {
        calendar.date(from: DateComponents(year: 2024, month: month, day: day))!
    }

    private func row(_ day: Int, _ price: Double?, month: Int = 2, device: UUID? = nil) -> SpendDay {
        var total = SpendTotal()
        if let price {
            total.pricedEvents = 1
            if device == nil { total.estimatedUSD = price } else { total.recordedUSD = price }
        } else {
            total.unpricedEvents = 1
        }
        return SpendDay(date: date(day, month: month), provider: .codex, total: total, device: device)
    }

    private func usage(_ days: [SpendDay], now: Date? = nil, partial: Bool = false) -> MonthlyUsage {
        MonthlyUsage(history: SpendHistory(days: days, calendar: calendar), partial: partial,
                     now: now ?? date(5), calendar: calendar)
    }

    func testLocalMonthAndLeapDayForecastIncludeQuietDaysButExcludeTodayFromAverage() {
        let report = usage([row(31, 500, month: 1), row(1, 10), row(3, 2, device: UUID()),
                            row(5, 5), row(6, nil), row(1, 500, month: 3)])
        XCTAssertEqual(report.valueUSD, 17)
        XCTAssertEqual(report.forecastUSD, 87) // $12 / 4 completed days × 29 days.
        XCTAssertEqual(report.differenceUSD(subscriptionCents: 1950), -2.5)
        XCTAssertEqual(report.differenceUSD(subscriptionCents: 0), 17)
        XCTAssertNil(report.differenceUSD(subscriptionCents: nil))
    }

    func testNoForecastBeforeACompletedDayWithUsageAndNeverBelowObservedValue() {
        XCTAssertNil(usage([]).valueUSD)
        XCTAssertNil(usage([]).forecastUSD)
        XCTAssertNil(usage([row(1, 4)], now: date(1)).forecastUSD)
        XCTAssertNil(usage([row(5, 4)]).forecastUSD)
        XCTAssertEqual(usage([row(1, 0)]).forecastUSD, 0)
        XCTAssertEqual(usage([row(1, 4), row(5, 100)]).forecastUSD, 104)
    }

    func testIncompleteDataShowsOnlyKnownSubtotal() {
        XCTAssertNil(usage([row(1, nil)]).valueUSD)
        for report in [usage([row(1, 20), row(5, nil)]), usage([row(1, 20)], partial: true)] {
            XCTAssertTrue(report.incomplete)
            XCTAssertEqual(report.valueUSD, 20)
            XCTAssertNil(report.forecastUSD)
            XCTAssertNil(report.differenceUSD(subscriptionCents: 1000))
        }
    }

    func testUSDAmountsUseEitherDecimalSeparatorAndRejectAmbiguousValues() {
        XCTAssertEqual(MonthlyUsage.cents(" 19,9 "), 1990)
        XCTAssertEqual(MonthlyUsage.cents("19.90"), 1990)
        XCTAssertEqual(MonthlyUsage.cents("0"), 0)
        XCTAssertEqual(MonthlyUsage.cents("0.01"), 1)
        for value in ["", "-1", "1,000", "1.2.3", "1e5", "NaN", "inf", "999999999999999999999"] {
            XCTAssertNil(MonthlyUsage.cents(value))
        }
    }

    func testThresholdAllowsFloatingPointNoiseButNotSubcentRounding() throws {
        let suite = "MonthlyUsageTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(80, forKey: MonthlySpendAlert.thresholdKey)
        XCTAssertNil(MonthlySpendAlert.reserve(usage([row(1, 0.799)]), in: defaults))
        XCTAssertNotNil(MonthlySpendAlert.reserve(usage([row(1, 0.7), row(2, 0.1)]), in: defaults))
    }

    func testAlertUsesCombinedMonthToDateAndPersistsOncePerThresholdAndMonth() throws {
        let suite = "MonthlyUsageTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let days = [row(1, 8), row(5, 2, device: UUID())]
        let report = usage(days)
        XCTAssertNil(MonthlySpendAlert.reserve(report, in: defaults), "Opt-in only")
        defaults.set(1000, forKey: MonthlySpendAlert.thresholdKey)
        XCTAssertNil(MonthlySpendAlert.reserve(usage([]), in: defaults))
        XCTAssertNil(MonthlySpendAlert.reserve(usage([days[0]]), in: defaults), "Forecast alone must not fire")
        XCTAssertNil(MonthlySpendAlert.reserve(usage(days, partial: true), in: defaults))
        XCTAssertNil(MonthlySpendAlert.reserve(usage(days + [row(2, nil)]), in: defaults))
        let id = try XCTUnwrap(MonthlySpendAlert.reserve(report, in: defaults))
        XCTAssertNil(MonthlySpendAlert.reserve(report, in: defaults))
        MonthlySpendAlert.release(id, in: defaults)
        XCTAssertEqual(MonthlySpendAlert.reserve(report, in: defaults), id, "Retry if scheduling failed")
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertNil(MonthlySpendAlert.reserve(usage(days + [row(5, 3)]), in: reopened))
        reopened.set(500, forKey: MonthlySpendAlert.thresholdKey)
        XCTAssertNotNil(MonthlySpendAlert.reserve(report, in: reopened))
        reopened.set(1000, forKey: MonthlySpendAlert.thresholdKey)
        XCTAssertNil(MonthlySpendAlert.reserve(report, in: reopened))
        let next = usage([row(1, 10, month: 3)], now: date(1, month: 3))
        XCTAssertNotNil(MonthlySpendAlert.reserve(next, in: reopened))
    }
}
