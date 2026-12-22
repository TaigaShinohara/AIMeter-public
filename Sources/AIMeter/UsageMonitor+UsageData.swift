import Foundation
import AIMeterCore

extension UsageMonitor {
    func cleanupTemporarySnapshots() {
        Task {
            let worker = Task.detached(priority: .utility) { try PrivateSnapshotManager.cleanup() }
            do {
                _ = try await worker.value
                temporaryDataCleanupError = nil
            } catch {
                temporaryDataCleanupError = "以前の一時作業データを安全に回収できませんでした。元のAIログは変更していません。"
            }
        }
    }

    func recordUsageUpdate(at date: Date = Date()) {
        hasUsageSnapshot = true
        widgetUpdatedAt = date
        lastUpdated = date
    }

    func restoreLocalSnapshot(from customURL: URL? = nil) {
        applyLocalSnapshot(loadLocalJSON(from: customURL))
    }

    func applyLocalSnapshot(_ localData: LocalUsageData?) {
        if let localData {
            recordUsageUpdate(at: localData.updatedAt.flatMap(LocalUsageCollector.parseISODate) ?? Date())
            let monthlyOpenAI = max(0, localData.openaiUsedByPeriod?.monthly ?? localData.openaiUsedTokens ?? 0)
            openaiUsedTokens = monthlyOpenAI
            openaiUsedWeekly = max(0, localData.openaiUsedByPeriod?.weekly ?? 0)
            openaiUsedDaily = max(0, localData.openaiUsedByPeriod?.daily ?? 0)
            openaiUsed5h = max(0, localData.openaiUsedByPeriod?.fiveHours ?? 0)
            openaiUsed2h = max(0, localData.openaiUsedByPeriod?.twoHours ?? 0)
            openaiServerPct = localData.openaiServerUsedPercentByPeriod
            openaiResetAt = localData.openaiResetAtByPeriod
            openaiCostUSD = max(0.0, localData.openaiCostUSD ?? 0.0)

            let monthlyGemini = max(0, localData.geminiUsedByPeriod?.monthly ?? localData.geminiUsedTokens ?? 0)
            geminiUsedTokens = monthlyGemini
            geminiUsedWeekly = max(0, localData.geminiUsedByPeriod?.weekly ?? 0)
            geminiUsedDaily = max(0, localData.geminiUsedByPeriod?.daily ?? 0)
            geminiUsed5h = max(0, localData.geminiUsedByPeriod?.fiveHours ?? 0)
            geminiUsed2h = max(0, localData.geminiUsedByPeriod?.twoHours ?? 0)
            geminiCostUSD = max(0.0, localData.geminiCostUSD ?? 0.0)

            customProviderLiveUsage = Dictionary(uniqueKeysWithValues: (localData.providers ?? [:]).map { id, usage in
                var safe = usage
                if safe.status != nil {
                    safe.status = LocalUsageCollector.safePlan(safe.status, provider: LocalUsageCollector.baseProviderID(id))
                }
                return (id, safe)
            })
            detectedProviderIds = localData.detectedProviders ?? []
            incompleteProviderIds = localData.incompleteProviders ?? []

            // Automatically seed and clean up detected local accounts on first V2/V3 run
            if !didAutoSeedLocalProvidersV2 || !didMigrateHonestCostsV3 {
                var seenBaseIds = Set<String>()
                var cleaned: [CustomSubscriptionConfig] = []
                for var item in customSubscriptions {
                    let base = item.id.split(separator: "_").first.map(String.init) ?? item.id
                    if !base.hasPrefix("custom") {
                        if seenBaseIds.contains(base) {
                            continue
                        }
                        seenBaseIds.insert(base)
                        item.id = base
                    }
                    if base == "copilot" && item.manualUsedMonthly == 80 {
                        item.manualUsedDaily = 0
                        item.manualUsedWeekly = 0
                        item.manualUsedMonthly = 0
                    }
                    // Clear legacy hardcoded preset costs (10/20/30)
                    if item.usedCostUSD == item.budgetUSD && (item.usedCostUSD == 10.0 || item.usedCostUSD == 20.0 || item.usedCostUSD == 30.0) {
                        item.usedCostUSD = 0.0
                    }
                    // Update Windsurf periods to honest monthly only if still at legacy preset
                    if base == "windsurf" && item.enabledPeriodRawValues == ["1d", "7d", "30d"] {
                        item.enabledPeriodRawValues = ["30d"]
                    }
                    cleaned.append(item)
                }
                customSubscriptions = cleaned
                // Service discovery is an explicit setup action. Upgrading a
                // cache must not enable additional sources without that action.
                didAutoSeedLocalProvidersV2 = true
                didMigrateHonestCostsV3 = true
                hasCompletedSetupWizard = true
            }

            if let plan = localData.openaiPlanType, !plan.isEmpty {
                openaiStatus = LocalUsageCollector.safePlan(plan, provider: "openai")
            } else {
                openaiStatus = "実ログ"
            }
            geminiStatus = "実ログ"
            applyAPIResults()
        } else {
            hasUsageSnapshot = false
            widgetUpdatedAt = nil
            lastUpdated = nil
            openaiUsed2h = 0
            openaiUsed5h = 0
            openaiUsedDaily = 0
            openaiUsedWeekly = 0
            openaiUsedTokens = 0
            openaiServerPct = nil
            openaiResetAt = nil
            openaiCostUSD = 0.0

            geminiUsed2h = 0
            geminiUsed5h = 0
            geminiUsedDaily = 0
            geminiUsedWeekly = 0
            geminiUsedTokens = 0
            geminiCostUSD = 0.0
            customProviderLiveUsage = [:]

            openaiStatus = "未取得"
            geminiStatus = "未取得"
        }

    }

    func applyAPIResults() {
        if let result = openAIAPIResult {
            openaiUsedTokens = result.monthly
            openaiUsedWeekly = result.weekly
            openaiUsedDaily = result.daily
            openaiUsed5h = result.fiveHours
            openaiUsed2h = result.twoHours
            openaiCostUSD = result.costUSD ?? openaiCostUSD
            openaiStatus = "API"
        }
        if let result = geminiAPIResult {
            geminiUsedTokens = result.monthly
            geminiUsedWeekly = result.weekly
            geminiUsedDaily = result.daily
            geminiUsed5h = result.fiveHours
            geminiUsed2h = result.twoHours
            geminiStatus = "GCP"
        }
    }

    func discardOpenAIAPIResult() {
        openAIAPIResult = nil
        openaiAPIError = nil
    }

    func discardGeminiAPIResult() {
        geminiAPIResult = nil
        geminiAPIError = nil
    }

    func loadLocalJSON(from customURL: URL? = nil) -> LocalUsageData? {
        guard !requiresCollectionIntroduction, automaticallyPublishSnapshots || customURL != nil else { return nil }
        let url = customURL ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ai_meter_usage.json")
        return SharedStore.loadLocalUsageData(from: url)
    }
}
