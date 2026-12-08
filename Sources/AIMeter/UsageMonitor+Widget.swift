import Foundation
import Combine
import AIMeterCore

extension UsageMonitor {
    /// Both the floating window and WidgetKit use these exact, resolved metrics.
    func widgetSnapshot(showUsageAmounts amountOverride: Bool? = nil) -> AIMeterWidgetSnapshot {
        var services: [WidgetServiceItem] = []
        if showOpenAISection, let item = WidgetServiceItem.fromMetrics(
            id: "openai", name: "OpenAI Codex", shortName: "OAI", iconName: "brain.head.profile",
            unit: "tokens", metrics: openaiMetrics
        ) { services.append(item) }
        if showGeminiSection, let item = WidgetServiceItem.fromMetrics(
            id: "gemini", name: "Gemini", shortName: "Gem", iconName: "sparkle",
            unit: "tokens", metrics: geminiMetrics
        ) { services.append(item) }
        if showAntigravitySection, let item = WidgetServiceItem.fromMetrics(
            id: "antigravity", name: "Antigravity", shortName: "AG", iconName: "sparkles",
            unit: "", metrics: antigravityMetrics
        ) { services.append(item) }
        for sub in customSubscriptions where sub.isEnabled {
            if let item = WidgetServiceItem.fromMetrics(
                id: sub.id, name: sub.name, shortName: sub.shortName, iconName: sub.iconName,
                unit: providerUnit(for: sub.id), metrics: metrics(for: sub)
            ) { services.append(item) }
        }
        return .make(services: services, totalCostUSD: totalCostUSD,
                     updatedAt: widgetUpdatedAt, hasData: hasUsageSnapshot,
                     updateFailed: collectionError != nil || apiFailed, showUsageAmounts: amountOverride ?? showUsageAmounts)
    }

    func characterHighlight(at date: Date = Date()) -> UsageHighlight {
        var services: [HighlightService] = []
        if showOpenAISection {
            services.append(.init(id: "openai", name: "Codex", metrics: openaiMetrics))
        }
        if showGeminiSection {
            services.append(.init(id: "gemini", name: "Gemini", metrics: geminiMetrics))
        }
        if showAntigravitySection {
            services.append(.init(id: "antigravity", name: "Antigravity", metrics: antigravityMetrics))
        }
        for sub in customSubscriptions where sub.isEnabled {
            services.append(.init(id: sub.id, name: sub.name, metrics: metrics(for: sub)))
        }
        #if AIMETER_APP_STORE
        if !services.isEmpty && !isRefreshing {
            if !hasUsageSnapshot, let guidance = storeBoard.guidance { return guidance }
            // A service without a source has no periods to call unconfirmed.
            if hasUsageSnapshot { services.removeAll { $0.metrics.isEmpty } }
        }
        #endif
        return .resolve(services: services, hasData: hasUsageSnapshot, updatedAt: widgetUpdatedAt,
                        isRefreshing: isRefreshing, updateFailed: collectionError != nil || apiFailed, now: date)
    }

    func observeWidgetSettings(to customURL: URL? = nil) {
        settingsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.isRefreshing else { return }
                self.publishWidgetSnapshot(to: customURL)
            }
    }

    func publishWidgetSnapshot(to customURL: URL? = nil) {
        // Preview/test monitors can publish only to an explicitly supplied
        // synthetic destination, including refresh and policy-retry paths.
        guard !requiresCollectionIntroduction, automaticallyPublishSnapshots || customURL != nil else { return }
        do {
            let snapshot = widgetSnapshot(showUsageAmounts: requestedUsageAmounts)
            try SharedStore.saveWidgetSnapshot(snapshot, to: customURL)
            if let requested = requestedUsageAmounts {
                storedShowUsageAmounts = requested
                requestedUsageAmounts = nil
            }
            widgetAmountChangePending = false
            widgetSharingError = nil
            if customURL == nil && widgetReloadGate.shouldReload(snapshot) { SharedStore.reloadWidgetTimelines() }
        } catch {
            widgetSharingError = widgetAmountChangePending
                ? "表示設定は未適用です。Widgetの保存情報を更新できませんでした。更新を再試行してください"
                : "Widgetの表示情報を保存できませんでした。更新を再試行してください"
        }
    }

    @discardableResult
    func setUsageAmountVisibility(_ enabled: Bool, to customURL: URL? = nil) -> Bool {
        objectWillChange.send()
        requestedUsageAmounts = enabled
        widgetAmountChangePending = true
        // Non-monitoring test/preview instances never touch a real snapshot.
        if !automaticallyPublishSnapshots && customURL == nil {
            storedShowUsageAmounts = enabled
            requestedUsageAmounts = nil
            widgetAmountChangePending = false
            return true
        }
        publishWidgetSnapshot(to: customURL)
        return !widgetAmountChangePending
    }
}
