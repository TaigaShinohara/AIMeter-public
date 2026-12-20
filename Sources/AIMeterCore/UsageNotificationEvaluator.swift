import Foundation

/// The reason a usage notification is triggered.
public enum UsageNotificationKind: String, Codable, Hashable, Sendable {
    case lowRemaining = "low_remaining"
    case surplusBeforeReset = "surplus_before_reset"
}

/// Controls how early the "surplus before reset" reminder fires relative to each period length.
public enum UsageNotificationLeadTimeMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case justBefore = "just_before"
    case standard = "standard"
    case early = "early"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .justBefore: return "直前（5h枠: 30分前 / 週次: 12時間前）"
        case .standard: return "標準（5h枠: 1時間前 / 週次: 24時間前）"
        case .early: return "早め（5h枠: 1.5時間前 / 週次: 48時間前）"
        }
    }

    /// Lead time window in seconds before a quota reset for a given period.
    public func leadSeconds(for period: LimitPeriod?) -> TimeInterval {
        switch (self, period) {
        case (.justBefore, .twoHours): return 15 * 60
        case (.justBefore, .fiveHours): return 30 * 60
        case (.justBefore, .daily): return 60 * 60
        case (.justBefore, .weekly): return 12 * 3600
        case (.justBefore, .monthly): return 24 * 3600
        case (.justBefore, .none): return 30 * 60

        case (.standard, .twoHours): return 30 * 60
        case (.standard, .fiveHours): return 60 * 60
        case (.standard, .daily): return 3 * 3600
        case (.standard, .weekly): return 24 * 3600
        case (.standard, .monthly): return 72 * 3600
        case (.standard, .none): return 60 * 60

        case (.early, .twoHours): return 45 * 60
        case (.early, .fiveHours): return 90 * 60
        case (.early, .daily): return 6 * 3600
        case (.early, .weekly): return 48 * 3600
        case (.early, .monthly): return 120 * 3600
        case (.early, .none): return 90 * 60
        }
    }
}

/// User-configurable notification rules.
public struct UsageNotificationSettings: Equatable, Sendable {
    public var isEnabled: Bool
    public var lowRemainingEnabled: Bool
    public var lowRemainingThresholdPercent: Int
    public var surplusBeforeResetEnabled: Bool
    public var surplusRemainingThresholdPercent: Int
    public var surplusLeadTimeMode: UsageNotificationLeadTimeMode

    public init(
        isEnabled: Bool = true,
        lowRemainingEnabled: Bool = true,
        lowRemainingThresholdPercent: Int = 15,
        surplusBeforeResetEnabled: Bool = true,
        surplusRemainingThresholdPercent: Int = 50,
        surplusLeadTimeMode: UsageNotificationLeadTimeMode = .standard
    ) {
        self.isEnabled = isEnabled
        self.lowRemainingEnabled = lowRemainingEnabled
        self.lowRemainingThresholdPercent = Self.clampLowThreshold(lowRemainingThresholdPercent)
        self.surplusBeforeResetEnabled = surplusBeforeResetEnabled
        self.surplusRemainingThresholdPercent = Self.clampSurplusThreshold(surplusRemainingThresholdPercent)
        self.surplusLeadTimeMode = surplusLeadTimeMode
    }

    public static func clampLowThreshold(_ value: Int) -> Int {
        min(50, max(5, value))
    }

    public static func clampSurplusThreshold(_ value: Int) -> Int {
        min(95, max(20, value))
    }
}

/// A single privacy-safe notification ready for delivery.
public struct UsageNotificationEvent: Equatable, Identifiable, Sendable {
    public let id: String
    public let serviceID: String
    public let serviceName: String
    public let metricID: String
    public let periodLabel: String
    public let kind: UsageNotificationKind
    public let remainingPercent: Int
    public let resetTimestamp: Int?
    public let title: String
    public let body: String

    public init(
        id: String,
        serviceID: String,
        serviceName: String,
        metricID: String,
        periodLabel: String,
        kind: UsageNotificationKind,
        remainingPercent: Int,
        resetTimestamp: Int?,
        title: String,
        body: String
    ) {
        self.id = id
        self.serviceID = serviceID
        self.serviceName = serviceName
        self.metricID = metricID
        self.periodLabel = periodLabel
        self.kind = kind
        self.remainingPercent = remainingPercent
        self.resetTimestamp = resetTimestamp
        self.title = title
        self.body = body
    }
}

/// Tracks delivered notifications per service/metric/kind to avoid repeating alerts every refresh cycle.
public struct UsageNotificationState: Codable, Equatable, Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public var notifiedAt: Date
        public var resetTimestamp: Int?

        public init(notifiedAt: Date, resetTimestamp: Int?) {
            self.notifiedAt = notifiedAt
            self.resetTimestamp = resetTimestamp
        }
    }

    public var records: [String: Record]

    public init(records: [String: Record] = [:]) {
        self.records = records
    }

    public static func storageKey(serviceID: String, metricID: String, kind: UsageNotificationKind) -> String {
        "\(serviceID)|\(metricID)|\(kind.rawValue)"
    }

    public mutating func pruneExpired(now: Date, maxAge: TimeInterval = 35 * 24 * 3600) {
        records = records.filter { _, record in
            let age = now.timeIntervalSince(record.notifiedAt)
            return age >= -60 && age <= maxAge
        }
    }

    public static func decode(from jsonString: String?) -> UsageNotificationState {
        guard let data = jsonString?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(UsageNotificationState.self, from: data) else {
            return UsageNotificationState()
        }
        return decoded
    }

    public func encodeToString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Evaluates current usage metrics and emits deduplicated notification events.
public enum UsageNotificationEvaluator {
    /// Tolerance in seconds when matching reset timestamps from the same cycle (guards against minor server rounding).
    private static let resetCycleToleranceSeconds = 120
    /// Recovery margin (percentage points above low threshold) required before re-arming a low-remaining alert.
    private static let lowRecoveryHysteresisPercent = 5

    public static func evaluate(
        services: [HighlightService],
        hasData: Bool,
        updatedAt: Date?,
        updateFailed: Bool,
        settings: UsageNotificationSettings,
        state: inout UsageNotificationState,
        now: Date = Date()
    ) -> [UsageNotificationEvent] {
        state.pruneExpired(now: now)

        guard settings.isEnabled,
              settings.lowRemainingEnabled || settings.surplusBeforeResetEnabled,
              hasData,
              !updateFailed,
              let updatedAt else {
            return []
        }

        // Never notify on stale or future-dated snapshots.
        let snapshotAge = now.timeIntervalSince(updatedAt)
        guard snapshotAge >= 0, snapshotAge < AIMeterWidgetSnapshot.staleInterval else {
            return []
        }

        let lowThreshold = UsageNotificationSettings.clampLowThreshold(settings.lowRemainingThresholdPercent)
        let surplusThreshold = UsageNotificationSettings.clampSurplusThreshold(settings.surplusRemainingThresholdPercent)
        let nowEpoch = now.timeIntervalSince1970

        var events: [UsageNotificationEvent] = []

        for service in services {
            for metric in service.metrics {
                guard metric.isValid, metric.isRemainingAvailable else { continue }

                // Skip metrics whose known reset timestamp has already passed.
                if let resetTimestamp = metric.resetTimestamp, Double(resetTimestamp) <= nowEpoch {
                    continue
                }

                let remainingPercent = metric.remainingPercent
                let lowKey = UsageNotificationState.storageKey(
                    serviceID: service.id, metricID: metric.id, kind: .lowRemaining
                )
                let surplusKey = UsageNotificationState.storageKey(
                    serviceID: service.id, metricID: metric.id, kind: .surplusBeforeReset
                )

                // Re-arm low-remaining latch once remaining recovers cleanly above threshold + hysteresis.
                if remainingPercent >= lowThreshold + lowRecoveryHysteresisPercent {
                    state.records.removeValue(forKey: lowKey)
                }

                var triggeredLowForMetric = false

                // 1. Low remaining quota check
                if settings.lowRemainingEnabled && remainingPercent <= lowThreshold {
                    triggeredLowForMetric = true
                    if shouldNotify(
                        key: lowKey,
                        kind: .lowRemaining,
                        period: metric.period,
                        resetTimestamp: metric.resetTimestamp,
                        state: state,
                        now: now
                    ) {
                        state.records[lowKey] = .init(notifiedAt: now, resetTimestamp: metric.resetTimestamp)
                        events.append(makeLowRemainingEvent(service: service, metric: metric, now: now))
                    }
                }

                // 2. Surplus remaining with reset approaching check
                // Skip if the same metric already satisfied the low-remaining condition.
                if settings.surplusBeforeResetEnabled,
                   !triggeredLowForMetric,
                   remainingPercent >= surplusThreshold,
                   let resetTimestamp = metric.resetTimestamp {
                    let timeUntilReset = Double(resetTimestamp) - nowEpoch
                    let leadSeconds = settings.surplusLeadTimeMode.leadSeconds(for: metric.period)
                    if timeUntilReset > 0 && timeUntilReset <= leadSeconds {
                        if shouldNotify(
                            key: surplusKey,
                            kind: .surplusBeforeReset,
                            period: metric.period,
                            resetTimestamp: resetTimestamp,
                            state: state,
                            now: now
                        ) {
                            state.records[surplusKey] = .init(notifiedAt: now, resetTimestamp: resetTimestamp)
                            events.append(makeSurplusBeforeResetEvent(service: service, metric: metric, now: now))
                        }
                    }
                }
            }
        }

        return events
    }

    private static func shouldNotify(
        key: String,
        kind: UsageNotificationKind,
        period: LimitPeriod?,
        resetTimestamp: Int?,
        state: UsageNotificationState,
        now: Date
    ) -> Bool {
        guard let previous = state.records[key] else {
            return true
        }

        // If both previous and current have reset timestamps, suppress within the same reset cycle.
        if let prevReset = previous.resetTimestamp, let currReset = resetTimestamp {
            if abs(currReset - prevReset) <= resetCycleToleranceSeconds {
                return false
            }
            return true
        }

        // If resetTimestamp is unavailable (e.g., configured limits without server reset time),
        // enforce a period-appropriate cooldown.
        if kind == .lowRemaining {
            let cooldown = cooldownWithoutReset(for: period)
            return now.timeIntervalSince(previous.notifiedAt) >= cooldown
        }

        return false
    }

    private static func cooldownWithoutReset(for period: LimitPeriod?) -> TimeInterval {
        switch period {
        case .twoHours: return 60 * 60
        case .fiveHours: return 2 * 3600
        case .daily: return 6 * 3600
        case .weekly: return 24 * 3600
        case .monthly: return 48 * 3600
        case .none: return 2 * 3600
        }
    }

    private static func percentDescription(for metric: PeriodUsageMetric) -> String {
        let isSubOnePercent = metric.remainingRatio > 0 && metric.remainingPercent == 0
        switch metric.remainingSource {
        case .official:
            return isSubOnePercent ? "残り1%未満" : "残り\(metric.remainingPercent)%"
        case .configuredLimit:
            return isSubOnePercent ? "設定上限の目安で残り1%未満" : "設定上限の目安で残り約\(metric.remainingPercent)%"
        case .unavailable:
            return "未取得"
        }
    }

    private static func formattedWindowLabel(for metric: PeriodUsageMetric) -> String {
        let label = metric.displayLabel
        return label.hasSuffix("枠") ? label : "\(label)枠"
    }

    private static func makeLowRemainingEvent(
        service: HighlightService,
        metric: PeriodUsageMetric,
        now: Date
    ) -> UsageNotificationEvent {
        let isUrgent = metric.remainingPercent <= 15
        let windowLabel = formattedWindowLabel(for: metric)
        let title = isUrgent
            ? "\(service.name) の\(windowLabel)が残りわずか"
            : "\(service.name) の\(windowLabel)が少なくなっています"
        let amount = percentDescription(for: metric)
        let body: String
        if let resetText = formatRemainingTime(from: metric.resetTimestamp, now: now) {
            body = "\(amount)です。リセットまであと\(resetText)。"
        } else {
            body = "\(amount)です。"
        }
        return UsageNotificationEvent(
            id: notificationIdentifier(serviceID: service.id, metricID: metric.id, kind: .lowRemaining, resetTimestamp: metric.resetTimestamp),
            serviceID: service.id,
            serviceName: service.name,
            metricID: metric.id,
            periodLabel: metric.displayLabel,
            kind: .lowRemaining,
            remainingPercent: metric.remainingPercent,
            resetTimestamp: metric.resetTimestamp,
            title: title,
            body: body
        )
    }

    private static func makeSurplusBeforeResetEvent(
        service: HighlightService,
        metric: PeriodUsageMetric,
        now: Date
    ) -> UsageNotificationEvent {
        let windowLabel = formattedWindowLabel(for: metric)
        let title = "\(service.name) の\(windowLabel)がまもなくリセット"
        let amount = percentDescription(for: metric)
        let resetText = formatRemainingTime(from: metric.resetTimestamp, now: now) ?? "まもなく"
        let body = "\(amount)余っています（リセットまであと\(resetText)）。"
        return UsageNotificationEvent(
            id: notificationIdentifier(serviceID: service.id, metricID: metric.id, kind: .surplusBeforeReset, resetTimestamp: metric.resetTimestamp),
            serviceID: service.id,
            serviceName: service.name,
            metricID: metric.id,
            periodLabel: metric.displayLabel,
            kind: .surplusBeforeReset,
            remainingPercent: metric.remainingPercent,
            resetTimestamp: metric.resetTimestamp,
            title: title,
            body: body
        )
    }

    private static func notificationIdentifier(
        serviceID: String,
        metricID: String,
        kind: UsageNotificationKind,
        resetTimestamp: Int?
    ) -> String {
        let cycle = resetTimestamp.map(String.init) ?? "noreset"
        return "aimeter.\(kind.rawValue).\(serviceID).\(metricID).\(cycle)"
    }
}
