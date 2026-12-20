import Foundation
import AppKit
import Combine
import UserNotifications
import AIMeterCore

enum UsageNotificationAuthorizationState: Equatable {
    case unknown
    case notDetermined
    case authorized
    case denied
    case unavailable
}

/// Wraps `UNUserNotificationCenter` safely so unbundled test processes never crash on `.current()`.
@MainActor
enum SystemUsageNotificationCenter {
    static var isSupportedInCurrentProcess: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    static func authorizationState() async -> UsageNotificationAuthorizationState {
        guard isSupportedInCurrentProcess else { return .unavailable }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .authorized, .provisional: return .authorized
        case .denied: return .denied
        @unknown default: return .unknown
        }
    }

    static func requestAuthorization() async -> UsageNotificationAuthorizationState {
        guard isSupportedInCurrentProcess else { return .unavailable }
        let current = await authorizationState()
        guard current == .notDetermined else { return current }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        return await authorizationState()
    }

    static func deliver(_ events: [UsageNotificationEvent]) async {
        guard isSupportedInCurrentProcess, !events.isEmpty else { return }
        let status = await authorizationState()
        guard status == .authorized else { return }
        let center = UNUserNotificationCenter.current()
        for event in events {
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            content.sound = .default
            let request = UNNotificationRequest(identifier: event.id, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    static func openSystemNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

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

    var notificationSettings: UsageNotificationSettings {
        UsageNotificationSettings(
            isEnabled: notificationsEnabled,
            lowRemainingEnabled: lowRemainingNotificationEnabled,
            lowRemainingThresholdPercent: lowRemainingNotificationThreshold,
            surplusBeforeResetEnabled: surplusBeforeResetNotificationEnabled,
            surplusRemainingThresholdPercent: surplusRemainingNotificationThreshold,
            surplusLeadTimeMode: UsageNotificationLeadTimeMode(rawValue: surplusNotificationLeadTimeMode) ?? .standard
        )
    }

    func notificationServices() -> [HighlightService] {
        var services: [HighlightService] = []
        if showOpenAISection {
            services.append(.init(id: "openai", name: "OpenAI Codex", metrics: openaiMetrics))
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
        return services
    }

    @discardableResult
    func evaluateUsageNotifications(at date: Date = Date()) -> [UsageNotificationEvent] {
        guard !requiresCollectionIntroduction else { return [] }
        var state = UsageNotificationState.decode(from: usageNotificationStateJSON)
        let previousState = state
        let events = UsageNotificationEvaluator.evaluate(
            services: notificationServices(),
            hasData: hasUsageSnapshot,
            updatedAt: widgetUpdatedAt ?? lastUpdated,
            updateFailed: collectionError != nil || apiFailed,
            settings: notificationSettings,
            state: &state,
            now: date
        )
        if state != previousState, let encoded = state.encodeToString() {
            usageNotificationStateJSON = encoded
        }
        return events
    }

    func evaluateAndDeliverNotifications(at date: Date = Date()) {
        guard !requiresCollectionIntroduction, automaticallyPublishSnapshots || notificationDeliverer != nil else {
            return
        }
        let events = evaluateUsageNotifications(at: date)
        guard !events.isEmpty else { return }
        if let deliverer = notificationDeliverer {
            Task { await deliverer(events) }
        } else {
            Task { await SystemUsageNotificationCenter.deliver(events) }
        }
    }

    func refreshNotificationAuthorizationStatus(requestIfNeeded: Bool = false) {
        guard automaticallyPublishSnapshots else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status: UsageNotificationAuthorizationState
            if requestIfNeeded {
                status = await SystemUsageNotificationCenter.requestAuthorization()
            } else {
                status = await SystemUsageNotificationCenter.authorizationState()
            }
            self.notificationAuthorizationStatus = status
        }
    }

    func requestNotificationAuthorization() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.notificationAuthorizationStatus = await SystemUsageNotificationCenter.requestAuthorization()
        }
    }

    func sendTestNotification() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await SystemUsageNotificationCenter.requestAuthorization()
            self.notificationAuthorizationStatus = status
            guard status == .authorized else {
                self.notificationTestFeedback = status == .denied
                    ? "macOSの通知設定でAIMeterの通知を許可してください。"
                    : "この実行環境では通知を送信できません。"
                return
            }
            let event = UsageNotificationEvent(
                id: "aimeter.test.\(UUID().uuidString)",
                serviceID: "test",
                serviceName: "AIMeter",
                metricID: "test",
                periodLabel: "テスト",
                kind: .lowRemaining,
                remainingPercent: 15,
                resetTimestamp: nil,
                title: "AIMeter 通知テスト",
                body: "残り枠が少なくなった時や、余裕があるのにリセットが近い時にお知らせします。"
            )
            await SystemUsageNotificationCenter.deliver([event])
            self.notificationTestFeedback = "テスト通知を送信しました。"
        }
    }

    func openSystemNotificationSettings() {
        SystemUsageNotificationCenter.openSystemNotificationSettings()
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
