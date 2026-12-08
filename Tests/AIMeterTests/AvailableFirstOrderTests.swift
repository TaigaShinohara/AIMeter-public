import XCTest
import AIMeterCore
@testable import AIMeter

@MainActor
final class AvailableFirstOrderTests: XCTestCase {
    private func metric(_ period: LimitPeriod, available: Bool) -> PeriodUsageMetric {
        PeriodUsageMetric(period: period, usedTokens: 10, limitTokens: 100, requiresOfficialQuota: !available)
    }

    private func section(_ id: String, _ metrics: [PeriodUsageMetric]) -> ProviderUsageSection {
        ProviderUsageSection(title: id, subtitle: "", usedCostUSD: 0, budgetUSD: 0,
                             metrics: metrics, highlightedPeriod: nil, serviceID: id)
    }

    func testServicesWithoutRemainingMoveBelowAndKeepTheirOrder() {
        let sections = [
            section("a", [metric(.weekly, available: false)]),
            section("b", [metric(.weekly, available: true)]),
            section("c", [metric(.weekly, available: false)]),
            section("d", [metric(.weekly, available: true)])
        ]
        XCTAssertEqual(ProviderUsageSection.availableFirst(sections).map(\.serviceID), ["b", "d", "a", "c"])
    }

    func testRowsWithoutRemainingMoveBelowInsideOneService() {
        let rows = section("a", [
            metric(.fiveHours, available: false),
            metric(.weekly, available: true),
            metric(.monthly, available: false)
        ]).displayedMetrics
        XCTAssertEqual(rows.map(\.period), [.weekly, .fiveHours, .monthly])
    }
}
