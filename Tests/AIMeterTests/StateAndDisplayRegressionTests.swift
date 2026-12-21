import XCTest
import AIMeterCore
@testable import AIMeter

/// Synthetic reproductions of state, persistence and display defects.
final class StateAndDisplayRegressionTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suite = "AIMeter-State-Display-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
    }

    @MainActor
    private func monitor() -> UsageMonitor {
        UsageMonitor(defaults: defaults, startMonitoring: false)
    }

    private func document(_ entries: [Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: entries), as: UTF8.self)
    }

    private func claudeObject() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(CustomSubscriptionConfig.claudePreset())) as? [String: Any])
    }

    private func storedEntries() throws -> [[String: Any]] {
        let raw = try XCTUnwrap(defaults.string(forKey: "customSubscriptionsJSON"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]])
    }

    @MainActor
    func testExternalEditIsReloadedAndNotRevertedBySanitize() throws {
        defaults.set(try document([try claudeObject()]), forKey: "customSubscriptionsJSON")
        let host = monitor()
        host.reloadCustomSubscriptionsIfChanged()
        XCTAssertEqual(host.customSubscriptions.first?.isEnabled, true)

        let external = try XCTUnwrap(CustomSubscriptionConfig.settingEnabled(
            false, id: "claude", in: try XCTUnwrap(defaults.string(forKey: "customSubscriptionsJSON"))))
        defaults.set(external, forKey: "customSubscriptionsJSON")
        host.sanitizeSettings()

        XCTAssertEqual(host.customSubscriptions.first?.isEnabled, false)
        XCTAssertEqual(defaults.string(forKey: "customSubscriptionsJSON"), external, "Unchanged values are not rewritten")
    }

    @MainActor
    func testAppWritesKeepUnreadableEntriesAndUnknownKeys() throws {
        var known = try claudeObject()
        known["futureKey"] = "keep"
        let unreadable: [String: Any] = ["id": "broken", "limit5h": "many"]
        defaults.set(try document([unreadable, known]), forKey: "customSubscriptionsJSON")
        let host = monitor()
        host.reloadCustomSubscriptionsIfChanged()
        XCTAssertEqual(host.customSubscriptions.map(\.id), ["claude"])

        host.customSubscriptions[0].isEnabled = false

        let entries = try storedEntries()
        XCTAssertEqual(entries.map { $0["id"] as? String }, ["broken", "claude"])
        XCTAssertEqual(entries[0]["limit5h"] as? String, "many")
        XCTAssertEqual(entries[1]["futureKey"] as? String, "keep")
        XCTAssertEqual(entries[1]["isEnabled"] as? Bool, false)
    }

    @MainActor
    func testNonArrayDocumentIsBackedUpBeforeItIsReplaced() {
        defaults.set("not json", forKey: "customSubscriptionsJSON")
        let host = monitor()
        host.reloadCustomSubscriptionsIfChanged()
        host.addSubscription(.claudePreset())
        XCTAssertEqual(defaults.string(forKey: "customSubscriptionsJSON_backup"), "not json")
    }

    @MainActor
    func testFrameWithoutMeasurementOrManualValueIsNotReportedAsFull() {
        var subscription = CustomSubscriptionConfig.claudePreset()
        subscription.manualUsed2h = 0
        subscription.manualUsed5h = 0
        subscription.manualUsedDaily = 0
        subscription.manualUsedWeekly = 0
        subscription.manualUsedMonthly = 0
        subscription.limitWeekly = 100
        let host = monitor()
        XCTAssertTrue(host.metrics(for: subscription).allSatisfy { !$0.isRemainingAvailable })
        subscription.manualUsedWeekly = 1
        XCTAssertTrue(host.metrics(for: subscription).contains { $0.isRemainingAvailable })
    }

    @MainActor
    func testAutoDetectionAddsNothingWhenNothingIsInstalled() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let host = monitor()
        XCTAssertEqual(host.autoAddDetectedSubscriptions(home: home), [])
        XCTAssertTrue(host.customSubscriptions.isEmpty)
    }

    @MainActor
    func testChangingAPeriodKeepsTheDisplayMode() {
        let host = monitor()
        host.isDetailedView = false
        host.setBuiltInPeriod(isOpenAI: true, period: .daily, enabled: true)
        XCTAssertFalse(host.isDetailedView)
    }

    func testLaunchWindowFollowsTheSettingAfterTheIntroduction() {
        defaults.set(false, forKey: "autoShowWidgetOnLaunch")
        XCTAssertTrue(shouldShowDesktopWindowAtLaunch(defaults: defaults), "The introduction stays reachable")
        CollectionIntroduction.markOnboardingCompleted(in: defaults)
        XCTAssertFalse(shouldShowDesktopWindowAtLaunch(defaults: defaults))
        defaults.removeObject(forKey: "autoShowWidgetOnLaunch")
        XCTAssertTrue(shouldShowDesktopWindowAtLaunch(defaults: defaults))
    }

    @MainActor
    func testWarningStageIsSpokenAndWorded() {
        let metric = PeriodUsageMetric(period: .fiveHours, usedTokens: 90, limitTokens: 100)
        XCTAssertEqual(QuotaWarning(ratio: metric.remainingRatio)?.word, "残りわずか")
        XCTAssertTrue(PeriodLimitRowView(metric: metric, isHighlighted: false)
            .accessibilityUsageValue.contains("残りわずか"))
    }

    func testWidgetStalenessAndReloadOnlyOnChange() {
        let now = Date()
        func snapshot(_ updatedAt: Date, failed: Bool = false) -> AIMeterWidgetSnapshot {
            .make(services: [], totalCostUSD: 0, updatedAt: updatedAt, hasData: true, updateFailed: failed)
        }
        XCTAssertFalse(snapshot(now).isStale(at: now))
        XCTAssertTrue(snapshot(now).isStale(at: now.addingTimeInterval(AIMeterWidgetSnapshot.staleInterval)))
        XCTAssertTrue(snapshot(now, failed: true).isStale(at: now))

        var gate = WidgetReloadGate()
        XCTAssertTrue(gate.shouldReload(snapshot(now), at: now))
        XCTAssertFalse(gate.shouldReload(snapshot(now.addingTimeInterval(60)), at: now.addingTimeInterval(60)))
        XCTAssertTrue(gate.shouldReload(snapshot(now, failed: true), at: now.addingTimeInterval(120)))
        XCTAssertTrue(gate.shouldReload(snapshot(now, failed: true), at: now.addingTimeInterval(120 + 15 * 60)))
    }
}
