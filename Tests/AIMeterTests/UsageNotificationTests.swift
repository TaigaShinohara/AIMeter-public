import XCTest
import Security
import AIMeterCore
@testable import AIMeter

final class UsageNotificationTests: XCTestCase {
    // Fixed future timestamp so PeriodUsageMetric.isOfficialQuotaExpired (which checks wall-clock Date())
    // does not mark synthetic future resetTimestamps as already expired.
    private let now = Date(timeIntervalSince1970: 4_102_444_800)

    private func metric(
        period: LimitPeriod? = .fiveHours,
        remainingPercent: Double,
        official: Bool = true,
        resetAfterSeconds: TimeInterval? = nil,
        requiresOfficialQuota: Bool = false,
        quotaWindowID: String? = nil,
        quotaWindowLabel: String? = nil
    ) -> PeriodUsageMetric {
        let resetTimestamp = resetAfterSeconds.map { Int(now.addingTimeInterval($0).timeIntervalSince1970) }
        return PeriodUsageMetric(
            period: period,
            usedTokens: Int((100 - remainingPercent).rounded()),
            limitTokens: 100,
            serverUsedPercent: official ? 100 - remainingPercent : nil,
            resetTimestamp: resetTimestamp,
            requiresOfficialQuota: requiresOfficialQuota,
            quotaWindowID: quotaWindowID,
            quotaWindowLabel: quotaWindowLabel
        )
    }

    func testLowRemainingTriggersOncePerResetCycleAndReArmsOnNextCycleOrRecovery() {
        var state = UsageNotificationState()
        let settings = UsageNotificationSettings(lowRemainingThresholdPercent: 15)
        let service = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 12, resetAfterSeconds: 3600)]
        )

        let first = UsageNotificationEvaluator.evaluate(
            services: [service], hasData: true, updatedAt: now, updateFailed: false,
            settings: settings, state: &state, now: now
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].kind, .lowRemaining)
        XCTAssertTrue(first[0].title.contains("OpenAI Codex"))
        XCTAssertTrue(first[0].title.contains("残りわずか"))
        XCTAssertTrue(first[0].body.contains("残り12%"))
        XCTAssertTrue(first[0].body.contains("リセットまであと"))

        // Same cycle (even with minor +/- 60s server timestamp jitter): suppressed.
        let jittered = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 10, resetAfterSeconds: 3645)]
        )
        let duplicate = UsageNotificationEvaluator.evaluate(
            services: [jittered], hasData: true, updatedAt: now.addingTimeInterval(60), updateFailed: false,
            settings: settings, state: &state, now: now.addingTimeInterval(60)
        )
        XCTAssertTrue(duplicate.isEmpty)

        // New reset cycle: notifies again.
        let nextCycleTime = now.addingTimeInterval(4000)
        let nextCycle = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [PeriodUsageMetric(
                period: .fiveHours,
                usedTokens: 0,
                limitTokens: 100,
                serverUsedPercent: 90,
                resetTimestamp: Int(nextCycleTime.addingTimeInterval(18_000).timeIntervalSince1970)
            )]
        )
        let second = UsageNotificationEvaluator.evaluate(
            services: [nextCycle], hasData: true, updatedAt: nextCycleTime, updateFailed: false,
            settings: settings, state: &state, now: nextCycleTime
        )
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second[0].kind, .lowRemaining)

        // Recovery above threshold + 5% hysteresis re-arms the latch even within the same cycle.
        let recovered = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [PeriodUsageMetric(
                period: .fiveHours,
                usedTokens: 0,
                limitTokens: 100,
                serverUsedPercent: 75, // 25% remaining >= 15 + 5
                resetTimestamp: Int(nextCycleTime.addingTimeInterval(18_000).timeIntervalSince1970)
            )]
        )
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [recovered], hasData: true, updatedAt: nextCycleTime.addingTimeInterval(60), updateFailed: false,
            settings: settings, state: &state, now: nextCycleTime.addingTimeInterval(60)
        ).isEmpty)

        let droppedAgain = UsageNotificationEvaluator.evaluate(
            services: [nextCycle], hasData: true, updatedAt: nextCycleTime.addingTimeInterval(120), updateFailed: false,
            settings: settings, state: &state, now: nextCycleTime.addingTimeInterval(120)
        )
        XCTAssertEqual(droppedAgain.count, 1)
    }

    func testSurplusBeforeResetTriggersWithinPeriodLeadWindowAndDeduplicates() {
        var state = UsageNotificationState()
        let settings = UsageNotificationSettings(
            surplusRemainingThresholdPercent: 50,
            surplusLeadTimeMode: .standard
        )

        // 5h window: standard lead time is 1h (3600s). 90m away should NOT fire.
        let tooEarly = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 72, resetAfterSeconds: 5400)]
        )
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [tooEarly], hasData: true, updatedAt: now, updateFailed: false,
            settings: settings, state: &state, now: now
        ).isEmpty)

        // 5h window with 45m left and 72% remaining: fires once.
        let withinWindow = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 72, resetAfterSeconds: 2700)]
        )
        let first = UsageNotificationEvaluator.evaluate(
            services: [withinWindow], hasData: true, updatedAt: now, updateFailed: false,
            settings: settings, state: &state, now: now
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].kind, .surplusBeforeReset)
        XCTAssertTrue(first[0].title.contains("まもなくリセット"))
        XCTAssertTrue(first[0].body.contains("残り72%余っています"))

        // Second check in same cycle: suppressed.
        let duplicate = UsageNotificationEvaluator.evaluate(
            services: [withinWindow], hasData: true, updatedAt: now.addingTimeInterval(60), updateFailed: false,
            settings: settings, state: &state, now: now.addingTimeInterval(60)
        )
        XCTAssertTrue(duplicate.isEmpty)

        // Weekly window: standard lead time is 24h. 18h left with 65% remaining fires.
        let weekly = HighlightService(
            id: "claude",
            name: "Anthropic Claude",
            metrics: [metric(period: .weekly, remainingPercent: 65, resetAfterSeconds: 18 * 3600)]
        )
        let weeklyEvents = UsageNotificationEvaluator.evaluate(
            services: [weekly], hasData: true, updatedAt: now, updateFailed: false,
            settings: settings, state: &state, now: now
        )
        XCTAssertEqual(weeklyEvents.count, 1)
        XCTAssertEqual(weeklyEvents[0].serviceID, "claude")
        XCTAssertEqual(weeklyEvents[0].kind, .surplusBeforeReset)
    }

    func testHonestQuotaSemanticsForConfiguredLimitsUnavailableAndExpiredWindows() {
        var state = UsageNotificationState()
        let settings = UsageNotificationSettings()

        let configuredLow = HighlightService(
            id: "claude",
            name: "Anthropic Claude",
            metrics: [metric(period: .daily, remainingPercent: 10, official: false)]
        )
        let events = UsageNotificationEvaluator.evaluate(
            services: [configuredLow], hasData: true, updatedAt: now, updateFailed: false,
            settings: settings, state: &state, now: now
        )
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events[0].body.contains("設定上限の目安"))
        XCTAssertTrue(events[0].body.contains("約10%"))

        // Unavailable, invalid, expired, stale, or failed snapshots never emit notifications.
        let unavailable = HighlightService(
            id: "gemini",
            name: "Gemini",
            metrics: [metric(period: .monthly, remainingPercent: 0, official: false, requiresOfficialQuota: true)]
        )
        let expired = HighlightService(
            id: "expired",
            name: "Expired",
            metrics: [metric(period: .fiveHours, remainingPercent: 80, resetAfterSeconds: -10)]
        )
        let invalid = HighlightService(
            id: "invalid",
            name: "Invalid",
            metrics: [PeriodUsageMetric(period: .daily, usedTokens: -1, limitTokens: 100)]
        )
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [unavailable, expired, invalid], hasData: true, updatedAt: now, updateFailed: false,
            settings: settings, state: &state, now: now
        ).isEmpty)

        // Stale snapshot (> 5m old) or failed update suppresses notifications.
        let freshLow = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 5, resetAfterSeconds: 1800)]
        )
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [freshLow], hasData: true, updatedAt: now.addingTimeInterval(-AIMeterWidgetSnapshot.staleInterval),
            updateFailed: false, settings: settings, state: &state, now: now
        ).isEmpty)
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [freshLow], hasData: true, updatedAt: now,
            updateFailed: true, settings: settings, state: &state, now: now
        ).isEmpty)
    }

    func testLowThresholdTakesPriorityOverSurplusWhenThresholdsOverlap() {
        var state = UsageNotificationState()
        let settings = UsageNotificationSettings(
            lowRemainingThresholdPercent: 50,
            surplusRemainingThresholdPercent: 50
        )
        let service = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 50, resetAfterSeconds: 1200)]
        )
        let events = UsageNotificationEvaluator.evaluate(
            services: [service], hasData: true, updatedAt: now, updateFailed: false,
            settings: settings, state: &state, now: now
        )
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].kind, .lowRemaining)
    }

    func testDisabledSettingsSuppressAllNotifications() {
        var state = UsageNotificationState()
        let service = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 5, resetAfterSeconds: 1200)]
        )
        let disabled = UsageNotificationSettings(isEnabled: false)
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [service], hasData: true, updatedAt: now, updateFailed: false,
            settings: disabled, state: &state, now: now
        ).isEmpty)
    }

    @MainActor
    func testUsageMonitorDeliversAndPersistsNotificationStateWithoutTouchingSystemCenter() throws {
        let suite = "AIMeter-Notification-Test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let monitor = UsageMonitor(defaults: defaults, startMonitoring: false)
        monitor.showGeminiSection = false
        monitor.openaiEnabledPeriodsCSV = "5h"
        monitor.openaiServerPct = ProviderPeriodPercentJSON(fiveHours: 88)
        monitor.openaiResetAt = ProviderPeriodUsageJSON(fiveHours: Int(now.addingTimeInterval(2400).timeIntervalSince1970))
        monitor.recordUsageUpdate(at: now)

        let first = monitor.evaluateUsageNotifications(at: now)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].kind, .lowRemaining)
        XCTAssertFalse(monitor.usageNotificationStateJSON.isEmpty)

        // Persisted state prevents duplicate notification on immediate re-evaluation.
        let second = monitor.evaluateUsageNotifications(at: now.addingTimeInterval(60))
        XCTAssertTrue(second.isEmpty)

        // Disabled notifications emit nothing.
        monitor.notificationsEnabled = false
        let third = monitor.evaluateUsageNotifications(at: now.addingTimeInterval(120))
        XCTAssertTrue(third.isEmpty)
    }

    func testWindowLabelDoesNotDuplicateSuffixAndLeadTimeModesAdjustThresholds() {
        var state = UsageNotificationState()
        let quotaOnly = HighlightService(
            id: "antigravity",
            name: "Antigravity",
            metrics: [metric(period: nil, remainingPercent: 10, resetAfterSeconds: 1800)]
        )
        let low = UsageNotificationEvaluator.evaluate(
            services: [quotaOnly], hasData: true, updatedAt: now, updateFailed: false,
            settings: UsageNotificationSettings(), state: &state, now: now
        )
        XCTAssertEqual(low.count, 1)
        XCTAssertTrue(low[0].title.contains("利用枠"))
        XCTAssertFalse(low[0].title.contains("枠枠"))

        // 75m before 5h reset: early (90m) triggers, standard (60m) and justBefore (30m) do not.
        let fiveHourSurplus = HighlightService(
            id: "openai",
            name: "OpenAI Codex",
            metrics: [metric(period: .fiveHours, remainingPercent: 70, resetAfterSeconds: 75 * 60)]
        )
        var sJustBefore = UsageNotificationState()
        var sStandard = UsageNotificationState()
        var sEarly = UsageNotificationState()
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [fiveHourSurplus], hasData: true, updatedAt: now, updateFailed: false,
            settings: UsageNotificationSettings(surplusLeadTimeMode: .justBefore), state: &sJustBefore, now: now
        ).isEmpty)
        XCTAssertTrue(UsageNotificationEvaluator.evaluate(
            services: [fiveHourSurplus], hasData: true, updatedAt: now, updateFailed: false,
            settings: UsageNotificationSettings(surplusLeadTimeMode: .standard), state: &sStandard, now: now
        ).isEmpty)
        XCTAssertEqual(UsageNotificationEvaluator.evaluate(
            services: [fiveHourSurplus], hasData: true, updatedAt: now, updateFailed: false,
            settings: UsageNotificationSettings(surplusLeadTimeMode: .early), state: &sEarly, now: now
        ).count, 1)
    }

    @MainActor
    func testRefreshAutomaticallyEvaluatesAndDeliversBothNotificationKinds() async throws {
        let suite = "AIMeter-Notification-Refresh-Test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        final class Box: @unchecked Sendable {
            var events: [UsageNotificationEvent] = []
        }
        let delivered = Box()
        let reset5h = Int(Date().addingTimeInterval(2400).timeIntervalSince1970)
        let reset7d = Int(Date().addingTimeInterval(12 * 3600).timeIntervalSince1970)

        let monitor = UsageMonitor(
            defaults: defaults,
            startMonitoring: false,
            requiresCollectionIntroduction: false,
            keychainOperations: .init(
                update: { _, _ in errSecAuthFailed }, add: { _ in errSecAuthFailed },
                delete: { _ in errSecAuthFailed }, copyMatching: { _ in (errSecItemNotFound, nil) }
            ),
            localCollector: { _, _ in
                LocalUsageData(
                    openaiServerUsedPercentByPeriod: ProviderPeriodPercentJSON(fiveHours: 90, weekly: 20),
                    openaiResetAtByPeriod: ProviderPeriodUsageJSON(fiveHours: reset5h, weekly: reset7d),
                    updatedAt: ISO8601DateFormatter().string(from: Date())
                )
            },
            notificationDeliverer: { events in
                delivered.events.append(contentsOf: events)
            }
        )
        monitor.showGeminiSection = false
        monitor.openaiEnabledPeriodsCSV = "5h,7d"

        await monitor.refresh()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(delivered.events.count, 2)
        XCTAssertTrue(delivered.events.contains { $0.kind == .lowRemaining && $0.metricID == "5h" })
        XCTAssertTrue(delivered.events.contains { $0.kind == .surplusBeforeReset && $0.metricID == "7d" })
    }
}
