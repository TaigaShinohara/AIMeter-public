import XCTest
@testable import AIMeterCore

final class UnsetLimitTests: XCTestCase {
    private func metrics(_ sub: CustomSubscriptionConfig) -> [PeriodUsageMetric] {
        let data = LocalUsageData(providers: [
            "claude": CustomProviderUsageJSON(usedByPeriod: ProviderPeriodUsageJSON(fiveHours: 17_000_000, weekly: 479_000_000))
        ])
        return ServiceUsageBuilder.services(data: data, preferences: UsagePreferences(), customSubscriptions: [sub])
            .first { $0.id == sub.id }!.metrics
    }

    func testPresetLimitShowsUsageWithoutRemaining() {
        let result = metrics(.claudePreset())
        XCTAssertTrue(result.allSatisfy { !$0.isRemainingAvailable })
        XCTAssertEqual(result.first?.usedTokens, 17_000_000)
    }

    func testUserLimitShowsRemainingOnlyForThatPeriod() {
        var sub = CustomSubscriptionConfig.claudePreset()
        sub.limit5h = 34_000_000
        let result = metrics(sub)
        XCTAssertEqual(result.first { $0.period == .fiveHours }?.remainingPercent, 50)
        XCTAssertEqual(result.first { $0.period == .weekly }?.isRemainingAvailable, false)
    }

    func testBuiltInOpenAIDefaultLimitIsNotARemainingValue() {
        var preferences = UsagePreferences()
        var openAI = ServiceUsageBuilder.services(data: LocalUsageData(), preferences: preferences, customSubscriptions: [])[0]
        XCTAssertTrue(openAI.metrics.allSatisfy { !$0.isRemainingAvailable })
        preferences.openaiLimit5h = 1_000
        openAI = ServiceUsageBuilder.services(data: LocalUsageData(), preferences: preferences, customSubscriptions: [])[0]
        XCTAssertEqual(openAI.metrics.filter(\.isRemainingAvailable).map(\.period), [.fiveHours])
    }
}
