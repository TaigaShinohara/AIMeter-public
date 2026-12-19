import Foundation
import AIMeterCore

extension UsageMonitor {
    var openaiMetrics: [PeriodUsageMetric] {
        #if AIMETER_APP_STORE
        // No value is not zero usage.
        guard storeBoard.hasUsage("openai") || openAIAPIResult != nil || openaiServerPct != nil else { return [] }
        #endif
        let defaults = UsagePreferences()
        let all = [
            PeriodUsageMetric(
                period: .twoHours,
                usedTokens: openaiUsed2h,
                limitTokens: openaiTokenLimit2h,
                serverUsedPercent: openaiServerPct?.twoHours,
                resetTimestamp: openaiResetAt?.twoHours,
                requiresOfficialQuota: openaiTokenLimit2h == defaults.openaiLimit2h
            ),
            PeriodUsageMetric(
                period: .fiveHours,
                usedTokens: openaiUsed5h,
                limitTokens: openaiTokenLimit5h,
                serverUsedPercent: openaiServerPct?.fiveHours,
                resetTimestamp: openaiResetAt?.fiveHours,
                requiresOfficialQuota: openaiTokenLimit5h == defaults.openaiLimit5h
            ),
            PeriodUsageMetric(
                period: .daily,
                usedTokens: openaiUsedDaily,
                limitTokens: openaiTokenLimitDaily,
                serverUsedPercent: openaiServerPct?.daily,
                resetTimestamp: openaiResetAt?.daily,
                requiresOfficialQuota: openaiTokenLimitDaily == defaults.openaiLimitDaily
            ),
            PeriodUsageMetric(
                period: .weekly,
                usedTokens: openaiUsedWeekly,
                limitTokens: openaiTokenLimitWeekly,
                serverUsedPercent: openaiServerPct?.weekly,
                resetTimestamp: openaiResetAt?.weekly,
                requiresOfficialQuota: openaiTokenLimitWeekly == defaults.openaiLimitWeekly
            ),
            PeriodUsageMetric(
                period: .monthly,
                usedTokens: openaiUsedTokens,
                limitTokens: openaiTokenLimit,
                serverUsedPercent: openaiServerPct?.monthly,
                resetTimestamp: openaiResetAt?.monthly,
                requiresOfficialQuota: openaiTokenLimit == defaults.openaiLimitMonthly
            )
        ]
        let filtered = all.filter { $0.period.map { isBuiltInPeriodEnabled(csv: openaiEnabledPeriodsCSV, period: $0) } ?? false }
        return filtered.isEmpty ? all : filtered
    }

    var geminiMetrics: [PeriodUsageMetric] {
        #if AIMETER_APP_STORE
        guard storeBoard.hasUsage("gemini") else { return [] }
        #endif
        let all = [
            PeriodUsageMetric(period: .twoHours, usedTokens: geminiUsed2h, limitTokens: geminiTokenLimit2h, requiresOfficialQuota: true),
            PeriodUsageMetric(period: .fiveHours, usedTokens: geminiUsed5h, limitTokens: geminiTokenLimit5h, requiresOfficialQuota: true),
            PeriodUsageMetric(period: .daily, usedTokens: geminiUsedDaily, limitTokens: geminiTokenLimitDaily, requiresOfficialQuota: true),
            PeriodUsageMetric(period: .weekly, usedTokens: geminiUsedWeekly, limitTokens: geminiTokenLimitWeekly, requiresOfficialQuota: true),
            PeriodUsageMetric(period: .monthly, usedTokens: geminiUsedTokens, limitTokens: geminiTokenLimit, requiresOfficialQuota: true)
        ]
        let filtered = all.filter { $0.period.map { isBuiltInPeriodEnabled(csv: geminiEnabledPeriodsCSV, period: $0) } ?? false }
        return filtered.isEmpty ? all : filtered
    }

    func metrics(for sub: CustomSubscriptionConfig) -> [PeriodUsageMetric] {
        #if AIMETER_APP_STORE
        // No Store source yields period usage for these services.
        return []
        #else
        let baseKey = sub.id.split(separator: "_").first.map(String.init) ?? sub.id
        let live = customProviderLiveUsage[sub.id] ?? customProviderLiveUsage[baseKey]
        let u2h = live?.usedByPeriod?.twoHours ?? sub.manualUsed2h
        let u5h = live?.usedByPeriod?.fiveHours ?? sub.manualUsed5h
        let u1d = live?.usedByPeriod?.daily ?? sub.manualUsedDaily
        let u7d = live?.usedByPeriod?.weekly ?? sub.manualUsedWeekly
        let u30d = live?.usedByPeriod?.monthly ?? sub.manualUsedMonthly

        let all = [
            PeriodUsageMetric(
                period: .twoHours,
                usedTokens: max(sub.manualUsed2h, u2h),
                limitTokens: sub.limit2h,
                serverUsedPercent: live?.serverUsedPercentByPeriod?.twoHours,
                resetTimestamp: live?.resetAtByPeriod?.twoHours,
                requiresOfficialQuota: !sub.hasUsageInput(for: .twoHours, live: live) || !sub.hasUserLimit(for: .twoHours)
            ),
            PeriodUsageMetric(
                period: .fiveHours,
                usedTokens: max(sub.manualUsed5h, u5h),
                limitTokens: sub.limit5h,
                serverUsedPercent: live?.serverUsedPercentByPeriod?.fiveHours,
                resetTimestamp: live?.resetAtByPeriod?.fiveHours,
                requiresOfficialQuota: !sub.hasUsageInput(for: .fiveHours, live: live) || !sub.hasUserLimit(for: .fiveHours)
            ),
            PeriodUsageMetric(
                period: .daily,
                usedTokens: max(sub.manualUsedDaily, u1d),
                limitTokens: sub.limitDaily,
                serverUsedPercent: live?.serverUsedPercentByPeriod?.daily,
                resetTimestamp: live?.resetAtByPeriod?.daily,
                requiresOfficialQuota: !sub.hasUsageInput(for: .daily, live: live) || !sub.hasUserLimit(for: .daily)
            ),
            PeriodUsageMetric(
                period: .weekly,
                usedTokens: max(sub.manualUsedWeekly, u7d),
                limitTokens: sub.limitWeekly,
                serverUsedPercent: live?.serverUsedPercentByPeriod?.weekly,
                resetTimestamp: live?.resetAtByPeriod?.weekly,
                requiresOfficialQuota: !sub.hasUsageInput(for: .weekly, live: live) || !sub.hasUserLimit(for: .weekly)
            ),
            PeriodUsageMetric(
                period: .monthly,
                usedTokens: max(sub.manualUsedMonthly, u30d),
                limitTokens: sub.limitMonthly,
                serverUsedPercent: live?.serverUsedPercentByPeriod?.monthly,
                resetTimestamp: live?.resetAtByPeriod?.monthly,
                requiresOfficialQuota: !sub.hasUsageInput(for: .monthly, live: live) || !sub.hasUserLimit(for: .monthly)
            )
        ]
        let filtered = all.filter { $0.period.map { sub.isPeriodEnabled($0) } ?? false }
        return filtered.isEmpty ? [all.last!] : filtered
        #endif
    }

    func effectiveCostUSD(for sub: CustomSubscriptionConfig) -> Double {
        let baseKey = sub.id.split(separator: "_").first.map(String.init) ?? sub.id
        let live = customProviderLiveUsage[sub.id] ?? customProviderLiveUsage[baseKey]
        if let liveCost = live?.costUSD, liveCost > 0 {
            return max(sub.usedCostUSD, liveCost)
        }
        return sub.usedCostUSD
    }

    var totalCostUSD: Double {
        var sum = 0.0
        if showOpenAISection { sum += openaiCostUSD }
        if showGeminiSection { sum += geminiCostUSD }
        for sub in customSubscriptions where sub.isEnabled {
            sum += effectiveCostUSD(for: sub)
        }
        return sum
    }

    func activeMetric(for metrics: [PeriodUsageMetric]) -> PeriodUsageMetric? {
        if menuBarPeriodMode == "min" {
            return metrics.filter(\.isRemainingAvailable).min(by: { $0.remainingRatio < $1.remainingRatio })
        }
        if let period = LimitPeriod(rawValue: menuBarPeriodMode),
           metrics.contains(where: { $0.period == period }) {
            return metrics.filter { $0.period == period && $0.isRemainingAvailable }
                .min(by: { $0.remainingRatio < $1.remainingRatio })
        }
        if menuBarPeriodMode != "min", metrics.allSatisfy(\.isQuotaOnly) { return nil }
        return metrics.filter(\.isRemainingAvailable).min(by: { $0.remainingRatio < $1.remainingRatio })
    }

    var activeBottlenecks: [ServiceBottleneck] {
        var list: [ServiceBottleneck] = []
        if showOpenAISection && showOpenAIInMenuBar {
            let currentOpenAI = openaiMetrics
            if let minMetric = currentOpenAI.filter(\.isRemainingAvailable).min(by: { $0.remainingRatio < $1.remainingRatio }) {
                list.append(ServiceBottleneck(
                    id: "openai",
                    name: "OpenAI",
                    shortName: "GPT",
                    iconName: "brain.head.profile",
                    remainingPercent: minMetric.remainingPercent,
                    remainingRatio: minMetric.remainingRatio,
                    bottleneckPeriod: minMetric.period,
                    remainingSource: minMetric.remainingSource
                ))
            }
        }
        if showGeminiSection && showGeminiInMenuBar {
            let currentGemini = geminiMetrics
            if let minMetric = currentGemini.filter(\.isRemainingAvailable).min(by: { $0.remainingRatio < $1.remainingRatio }) {
                list.append(ServiceBottleneck(
                    id: "gemini",
                    name: "Gemini",
                    shortName: "Gem",
                    iconName: "sparkle",
                    remainingPercent: minMetric.remainingPercent,
                    remainingRatio: minMetric.remainingRatio,
                    bottleneckPeriod: minMetric.period,
                    remainingSource: minMetric.remainingSource
                ))
            }
        }
        if showAntigravitySection && showAntigravityInMenuBar,
           let metric = activeMetric(for: antigravityMetrics) {
            list.append(.init(id: "antigravity", name: "Antigravity", shortName: "AG", iconName: "sparkles",
                              remainingPercent: metric.remainingPercent, remainingRatio: metric.remainingRatio,
                              bottleneckPeriod: metric.period, remainingSource: metric.remainingSource))
        }
        for sub in customSubscriptions where sub.isEnabled && sub.showInMenuBar {
            let m = metrics(for: sub)
            if let minMetric = m.filter(\.isRemainingAvailable).min(by: { $0.remainingRatio < $1.remainingRatio }) {
                list.append(ServiceBottleneck(
                    id: sub.id,
                    name: sub.name,
                    shortName: sub.shortName,
                    iconName: sub.iconName,
                    remainingPercent: minMetric.remainingPercent,
                    remainingRatio: minMetric.remainingRatio,
                    bottleneckPeriod: minMetric.period,
                    remainingSource: minMetric.remainingSource
                ))
            }
        }
        return list.sorted(by: { $0.remainingRatio < $1.remainingRatio })
    }

    var apiFailed: Bool { openaiAPIError != nil || geminiAPIError != nil }

    /// True when the shown values are not a current reading.
    func needsUpdate(at date: Date = Date()) -> Bool {
        guard hasUsageSnapshot else { return false }
        if collectionError != nil || apiFailed { return true }
        return widgetUpdatedAt.map { date.timeIntervalSince($0) >= AIMeterWidgetSnapshot.staleInterval } ?? true
    }

    var menuBarTitle: String {
        guard !requiresCollectionIntroduction else { return "AIMeter 初期設定" }
        return needsUpdate() ? "\(menuBarValues) 要更新" : menuBarValues
    }

    private var menuBarValues: String {
        func enabledMenuBarServices() -> [(String, [PeriodUsageMetric])] {
            var services: [(String, [PeriodUsageMetric])] = []
            if showOpenAISection && showOpenAIInMenuBar { services.append(("GPT", openaiMetrics)) }
            if showGeminiSection && showGeminiInMenuBar { services.append(("Gem", geminiMetrics)) }
            if showAntigravitySection && showAntigravityInMenuBar { services.append(("AG", antigravityMetrics)) }
            for sub in customSubscriptions where sub.isEnabled && sub.showInMenuBar {
                services.append((sub.shortName, metrics(for: sub)))
            }
            return services
        }
        func display(_ metrics: [PeriodUsageMetric]) -> String {
            guard let metric = activeMetric(for: metrics) else {
                return metrics.contains(where: { !$0.isValid }) ? "数値エラー" : "未取得"
            }
            return metric.remainingSource.percentText(metric.remainingPercent)
        }
        func fallbackTitle() -> String {
            enabledMenuBarServices().first.map { "\($0.0) \(display($0.1))" } ?? "AIMeter"
        }

        let mode = MenuBarDisplayMode(rawValue: menuBarDisplayMode) ?? .smart
        switch mode {
        case .smart:
            if let first = activeBottlenecks.first {
                let prefix = first.remainingPercent < 15 ? "⚠️ " : ""
                return "\(prefix)\(first.shortName) 残\(first.remainingSource.percentText(first.remainingPercent))"
            }
            return fallbackTitle()
        case .compact:
            let topTwo = activeBottlenecks.prefix(2)
            let warning = (topTwo.first?.remainingPercent ?? 100) < 15 ? "⚠️ " : ""
            return topTwo.isEmpty ? fallbackTitle() : warning + topTwo.map { "\($0.shortName) 残\($0.remainingSource.percentText($0.remainingPercent))" }.joined(separator: " · ")
        case .iconOnly:
            if let first = activeBottlenecks.first {
                let warning = first.remainingPercent < 15 ? "⚠️ " : ""
                return "\(warning)残\(first.remainingSource.percentText(first.remainingPercent))"
            }
            return fallbackTitle()
        case .all:
            let segments = enabledMenuBarServices().map { "\($0.0):\(display($0.1))" }
            return segments.isEmpty ? "AIMeter" : segments.joined(separator: " ")
        }
    }
}
