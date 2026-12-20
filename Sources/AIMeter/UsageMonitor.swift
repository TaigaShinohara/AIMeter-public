import SwiftUI
import AppKit
import Combine
import AIMeterCore

// MARK: - External settings observation
/// KVO also reports writes made by another process (the CLI).
private final class DefaultsKeyObservation: NSObject {
    private let defaults: UserDefaults
    private let key: String
    private let handler: () -> Void

    init(defaults: UserDefaults, key: String, handler: @escaping () -> Void) {
        self.defaults = defaults
        self.key = key
        self.handler = handler
        super.init()
        defaults.addObserver(self, forKeyPath: key, options: [], context: nil)
    }

    deinit { defaults.removeObserver(self, forKeyPath: key) }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        handler()
    }
}

/// Values from the last complete API read. They stay in place across local
/// collections so the display does not jump between the two sources.
struct APIUsageResult {
    var monthly: Int
    var weekly: Int
    var daily: Int
    var fiveHours: Int
    var twoHours: Int
    var costUSD: Double?
    var fetchedAt: Date
}

// MARK: - Usage Monitor
@MainActor
final class UsageMonitor: ObservableObject {
    @Published private(set) var requiresCollectionIntroduction: Bool
    @AppStorage("didCalibrateRealLimitsV1") var didCalibrateRealLimitsV1: Bool = false
    @AppStorage("didAutoSeedLocalProvidersV2") var didAutoSeedLocalProvidersV2: Bool = false
    @AppStorage("didMigrateHonestCostsV3") var didMigrateHonestCostsV3: Bool = false
    @AppStorage("hasCompletedSetupWizard") var hasCompletedSetupWizard: Bool = true
    @AppStorage("autoShowWidgetOnLaunch") var autoShowWidgetOnLaunch: Bool = true
    var hasAppliedLaunchWindowPreference = false
    @AppStorage("customProviderPathsJSON") var customProviderPathsJSON: String = "{}"
    // Read a legacy plaintext preference only at an enabled, explicit restore
    // boundary; constructing the monitor must not eagerly materialize it.
    let credentialDefaults: UserDefaults
    var legacyOpenaiAdminKey: String {
        #if AIMETER_APP_STORE
        return ""
        #else
        credentialDefaults.object(forKey: "openaiAdminKey") as? String ?? ""
        #endif
    }
    @Published var openAICredential: OpenAICredentialState
    @Published var openaiCredentialMaintenanceStatus: CredentialMaintenance.Status = .unverified
    var openaiAdminKey: String { openAICredential.committedValue ?? "" }
    var openaiAdminKeyDraft: String {
        get { openAICredential.draft }
        set {
            // Re-enabling the same form may not trigger onAppear. Restore
            // before accepting a new draft so a timer cannot overwrite it.
            loadOpenAICredentialIfEnabled()
            openAICredential.draft = newValue
        }
    }
    var openaiCredentialError: String? { openAICredential.error }
    var openAIIntegrationEnabled: Bool {
        IntegrationSettingsObservation.isEnabled(in: credentialDefaults, key: "showOpenAISection")
    }
    var geminiIntegrationEnabled: Bool {
        IntegrationSettingsObservation.isEnabled(in: credentialDefaults, key: "showGeminiSection")
    }

    var customProviderPaths: [String: String] {
        get {
            guard let data = customProviderPathsJSON.data(using: .utf8),
                  let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
                return [:]
            }
            return dict
        }
        set {
            let normalized = newValue.mapValues { ProviderPathPreferences.stored($0) }
            if let data = try? JSONEncoder().encode(normalized),
               let str = String(data: data, encoding: .utf8) {
                customProviderPathsJSON = str
            }
        }
    }

    func setCustomPath(for providerId: String, path: String) {
        var current = customProviderPaths
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            current.removeValue(forKey: providerId)
        } else {
            current[providerId] = trimmed
        }
        customProviderPaths = current
    }

    // Built-in Provider Visibility & Period Toggles
    var showOpenAISection: Bool {
        get { openAIIntegrationEnabled }
        set {
            objectWillChange.send()
            credentialDefaults.set(newValue, forKey: "showOpenAISection")
            invalidateLocalCollection()
            if !newValue { stopOpenAIIntegration() }
        }
    }
    var showGeminiSection: Bool {
        get { geminiIntegrationEnabled }
        set {
            objectWillChange.send()
            credentialDefaults.set(newValue, forKey: "showGeminiSection")
            invalidateLocalCollection()
            if !newValue {
                stopGeminiIntegration()
                discardGeminiAPIResult()
            }
        }
    }
    @AppStorage("showOpenAIInMenuBar") var showOpenAIInMenuBar: Bool = true
    @AppStorage("showGeminiInMenuBar") var showGeminiInMenuBar: Bool = true
    @AppStorage("showAntigravitySection") var showAntigravitySection: Bool = false
    @AppStorage("showAntigravityInMenuBar") var showAntigravityInMenuBar: Bool = true
    @AppStorage("openaiEnabledPeriodsCSV") var openaiEnabledPeriodsCSV: String = "5h,7d,30d"
    @AppStorage("geminiEnabledPeriodsCSV") var geminiEnabledPeriodsCSV: String = "5h,1d,7d,30d"

    // OpenAI Token Limits per Period
    @AppStorage("openaiTokenLimit2h") var openaiTokenLimit2h: Int = 20_000_000
    @AppStorage("openaiTokenLimit5h") var openaiTokenLimit5h: Int = 40_000_000
    @AppStorage("openaiTokenLimitDaily") var openaiTokenLimitDaily: Int = 80_000_000
    @AppStorage("openaiTokenLimitWeekly") var openaiTokenLimitWeekly: Int = 290_000_000
    @AppStorage("openaiTokenLimit") var openaiTokenLimit: Int = 800_000_000
    @AppStorage("openaiBudgetUSD") var openaiBudgetUSD: Double = 600.0

    // Gemini Token Limits per Period
    @AppStorage("gcpProjectId") var gcpProjectId: String = "" {
        didSet {
            if oldValue != gcpProjectId {
                stopGeminiIntegration()
                discardGeminiAPIResult()
            }
        }
    }
    @AppStorage("geminiTokenLimit2h") var geminiTokenLimit2h: Int = 750_000
    @AppStorage("geminiTokenLimit5h") var geminiTokenLimit5h: Int = 1_500_000
    @AppStorage("geminiTokenLimitDaily") var geminiTokenLimitDaily: Int = 4_000_000
    @AppStorage("geminiTokenLimitWeekly") var geminiTokenLimitWeekly: Int = 15_000_000
    @AppStorage("geminiTokenLimit") var geminiTokenLimit: Int = 40_000_000
    @AppStorage("geminiBudgetUSD") var geminiBudgetUSD: Double = 20.0

    // Custom Subscriptions JSON persistence
    @AppStorage("customSubscriptionsJSON") var customSubscriptionsJSON: String = "[]"
    @Published var customSubscriptions: [CustomSubscriptionConfig] = [] {
        didSet {
            if Self.localIDs(in: oldValue) != Self.localIDs(in: customSubscriptions) {
                invalidateLocalCollection()
            }
            saveCustomSubscriptions()
        }
    }
    @Published var customProviderLiveUsage: [String: CustomProviderUsageJSON] = [:]
    @Published var detectedProviderIds: [String] = []

    // MenuBar Display Period Mode ("min" = bottleneck or LimitPeriod.rawValue)
    @AppStorage("menuBarPeriodMode") var menuBarPeriodMode: String = "min"
    @AppStorage("menuBarDisplayMode") var menuBarDisplayMode: String = "smart"
    @AppStorage("isDetailedView") var isDetailedView: Bool = false
    @AppStorage("showUsageAmounts") var storedShowUsageAmounts: Bool = false
    var showUsageAmounts: Bool {
        get { storedShowUsageAmounts }
        set { _ = setUsageAmountVisibility(newValue) }
    }
    @Published var widgetAmountChangePending = false
    var requestedUsageAmounts: Bool?
    @AppStorage("isWidgetPinned") var isWidgetPinned: Bool = true
    @Published var isDesktopWidgetOpen: Bool = false

    // Usage Notification Preferences
    @AppStorage("notificationsEnabled") var notificationsEnabled: Bool = true
    @AppStorage("lowRemainingNotificationEnabled") var lowRemainingNotificationEnabled: Bool = true
    @AppStorage("lowRemainingNotificationThreshold") var lowRemainingNotificationThreshold: Int = 15
    @AppStorage("surplusBeforeResetNotificationEnabled") var surplusBeforeResetNotificationEnabled: Bool = true
    @AppStorage("surplusRemainingNotificationThreshold") var surplusRemainingNotificationThreshold: Int = 50
    @AppStorage("surplusNotificationLeadTimeMode") var surplusNotificationLeadTimeMode: String = UsageNotificationLeadTimeMode.standard.rawValue
    @AppStorage("usageNotificationStateJSON") var usageNotificationStateJSON: String = ""
    @Published var notificationAuthorizationStatus: UsageNotificationAuthorizationState = .unknown
    @Published var notificationTestFeedback: String?

    // OpenAI Used Tokens per Period
    @Published var openaiUsed2h: Int = 0
    @Published var openaiUsed5h: Int = 0
    @Published var openaiUsedDaily: Int = 0
    @Published var openaiUsedWeekly: Int = 0
    @Published var openaiUsedTokens: Int = 0
    @Published var openaiServerPct: ProviderPeriodPercentJSON? = nil
    @Published var openaiResetAt: ProviderPeriodUsageJSON? = nil
    @Published var openaiCostUSD: Double = 0.0
    @Published var openaiStatus: String = "実ログ"
    @Published var openaiAPIError: String?
    @Published var geminiAPIError: String?
    var openAIAPIResult: APIUsageResult?
    var geminiAPIResult: APIUsageResult?
    private var lastSyncedSubscriptionsRaw: String?
    private var subscriptionsObservation: DefaultsKeyObservation?
    var widgetReloadGate = WidgetReloadGate()

    // Gemini Used Tokens per Period
    @Published var geminiUsed2h: Int = 0
    @Published var geminiUsed5h: Int = 0
    @Published var geminiUsedDaily: Int = 0
    @Published var geminiUsedWeekly: Int = 0
    @Published var geminiUsedTokens: Int = 0
    @Published var geminiCostUSD: Double = 0.0
    @Published var geminiStatus: String = "実ログ"
    @Published var antigravityQuota: AntigravityQuotaSnapshot?
    #if AIMETER_APP_STORE
    @Published var antigravityStatus: String = "Mac App Store版ではAntigravityの残量取得に対応していません"
    #else
    @Published var antigravityStatus: String = "Antigravityを起動してログイン後、更新してください"
    #endif

    @Published var lastUpdated: Date?
    @Published var isRefreshing: Bool = false
    @Published var collectionError: String?

    var settingsObserver: AnyCancellable?
    var hasUsageSnapshot = false
    @Published var hasFinishedCollection = false
    var isAwaitingFirstCollection: Bool { isRefreshing && !hasFinishedCollection }
    var widgetUpdatedAt: Date?
    @Published var widgetSharingError: String?
    @Published var temporaryDataCleanupError: String?
    @Published var incompleteProviderIds: [String] = []
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    let apiClient: BoundedAPIClient
    let gcloudTokenProvider: ((APIReadBudget, IntegrationPermit) async -> String?)?
    var openAITask: Task<Void, Never>?
    var geminiTask: Task<Void, Never>?
    var openAIPermit: IntegrationPermit?
    var geminiPermit: IntegrationPermit?
    let openAIPermitSlot = IntegrationPermitSlot()
    let geminiPermitSlot = IntegrationPermitSlot()
    private var integrationSettingsObservation: IntegrationSettingsObservation?
    private var isLoadingSubscriptions: Bool = false
    let automaticallyPublishSnapshots: Bool
    private var automaticMonitoringStarted = false
    let localCollector: ((Set<String>, IntegrationPermit) async throws -> LocalUsageData)?
    let notificationDeliverer: (([UsageNotificationEvent]) async -> Void)?
    var localCollectionTask: Task<LocalUsageData, Error>?
    var localCollectionPermit: IntegrationPermit?
    let localCollectionPermitSlot = IntegrationPermitSlot()
    var localCollectionGeneration = UUID()
    var refreshAfterPolicyChange = false
    #if AIMETER_APP_STORE
    /// The one bookmark store shared by the Store selection UI and the
    /// Codex collection pipeline, so a selection made in settings is the
    /// selection the pipeline reads.
    let storeBookmarks: StoreBookmarkStore
    let storeRunner: StoreCollectionRunner
    var storeCollectionTask: Task<[StoreServiceReport], Error>?
    /// Published on every refresh, including runs without a usage value, so
    /// views can explain each service instead of falling back to a number.
    @Published var storeBoard = StoreRunBoard()
    /// Set by the main screen; the settings window opens that service's sources.
    @Published var requestedSourceServiceID: String?
    #endif

    init(defaults: UserDefaults = .standard, startMonitoring: Bool = true,
         requiresCollectionIntroduction: Bool? = nil,
         apiClient: BoundedAPIClient = BoundedAPIClient(),
         keychainOperations: KeychainHelper.Operations = .live,
         gcloudTokenProvider: ((APIReadBudget, IntegrationPermit) async -> String?)? = nil,
         localCollector: ((Set<String>, IntegrationPermit) async throws -> LocalUsageData)? = nil,
         notificationDeliverer: (([UsageNotificationEvent]) async -> Void)? = nil) {
        #if AIMETER_APP_STORE
        // Validate before reading preferences or starting any integration. The
        // package containing DistributionConfiguration may be built without the
        // application target's compilation conditions.
        do {
            _ = try DistributionConfiguration(infoDictionary: Bundle.main.infoDictionary ?? [:], requireAppStore: true)
        } catch {
            fatalError("App Store distribution configuration is missing or invalid")
        }
        #endif
        // Detached models do not start monitoring; a test can explicitly enable
        // the new-install boundary without starting live collection or timers.
        self.requiresCollectionIntroduction = requiresCollectionIntroduction
            ?? (startMonitoring && !CollectionIntroduction.hasAcknowledged(in: defaults))
        _didCalibrateRealLimitsV1 = AppStorage(wrappedValue: false, "didCalibrateRealLimitsV1", store: defaults)
        _didAutoSeedLocalProvidersV2 = AppStorage(wrappedValue: false, "didAutoSeedLocalProvidersV2", store: defaults)
        _didMigrateHonestCostsV3 = AppStorage(wrappedValue: false, "didMigrateHonestCostsV3", store: defaults)
        _hasCompletedSetupWizard = AppStorage(wrappedValue: true, "hasCompletedSetupWizard", store: defaults)
        _autoShowWidgetOnLaunch = AppStorage(wrappedValue: true, "autoShowWidgetOnLaunch", store: defaults)
        _customProviderPathsJSON = AppStorage(wrappedValue: "{}", "customProviderPathsJSON", store: defaults)
        self.credentialDefaults = defaults
        _showOpenAIInMenuBar = AppStorage(wrappedValue: true, "showOpenAIInMenuBar", store: defaults)
        _showGeminiInMenuBar = AppStorage(wrappedValue: true, "showGeminiInMenuBar", store: defaults)
        _showAntigravitySection = AppStorage(wrappedValue: false, "showAntigravitySection", store: defaults)
        _showAntigravityInMenuBar = AppStorage(wrappedValue: true, "showAntigravityInMenuBar", store: defaults)
        _openaiEnabledPeriodsCSV = AppStorage(wrappedValue: "5h,7d,30d", "openaiEnabledPeriodsCSV", store: defaults)
        _geminiEnabledPeriodsCSV = AppStorage(wrappedValue: "5h,1d,7d,30d", "geminiEnabledPeriodsCSV", store: defaults)
        _openaiTokenLimit2h = AppStorage(wrappedValue: 20_000_000, "openaiTokenLimit2h", store: defaults)
        _openaiTokenLimit5h = AppStorage(wrappedValue: 40_000_000, "openaiTokenLimit5h", store: defaults)
        _openaiTokenLimitDaily = AppStorage(wrappedValue: 80_000_000, "openaiTokenLimitDaily", store: defaults)
        _openaiTokenLimitWeekly = AppStorage(wrappedValue: 290_000_000, "openaiTokenLimitWeekly", store: defaults)
        _openaiTokenLimit = AppStorage(wrappedValue: 800_000_000, "openaiTokenLimit", store: defaults)
        _openaiBudgetUSD = AppStorage(wrappedValue: 600.0, "openaiBudgetUSD", store: defaults)
        _gcpProjectId = AppStorage(wrappedValue: "", "gcpProjectId", store: defaults)
        _geminiTokenLimit2h = AppStorage(wrappedValue: 750_000, "geminiTokenLimit2h", store: defaults)
        _geminiTokenLimit5h = AppStorage(wrappedValue: 1_500_000, "geminiTokenLimit5h", store: defaults)
        _geminiTokenLimitDaily = AppStorage(wrappedValue: 4_000_000, "geminiTokenLimitDaily", store: defaults)
        _geminiTokenLimitWeekly = AppStorage(wrappedValue: 15_000_000, "geminiTokenLimitWeekly", store: defaults)
        _geminiTokenLimit = AppStorage(wrappedValue: 40_000_000, "geminiTokenLimit", store: defaults)
        _geminiBudgetUSD = AppStorage(wrappedValue: 20.0, "geminiBudgetUSD", store: defaults)
        _customSubscriptionsJSON = AppStorage(wrappedValue: "[]", "customSubscriptionsJSON", store: defaults)
        _menuBarPeriodMode = AppStorage(wrappedValue: "min", "menuBarPeriodMode", store: defaults)
        _menuBarDisplayMode = AppStorage(wrappedValue: "smart", "menuBarDisplayMode", store: defaults)
        _isDetailedView = AppStorage(wrappedValue: false, "isDetailedView", store: defaults)
        _storedShowUsageAmounts = AppStorage(wrappedValue: false, "showUsageAmounts", store: defaults)
        _isWidgetPinned = AppStorage(wrappedValue: true, "isWidgetPinned", store: defaults)
        _notificationsEnabled = AppStorage(wrappedValue: true, "notificationsEnabled", store: defaults)
        _lowRemainingNotificationEnabled = AppStorage(wrappedValue: true, "lowRemainingNotificationEnabled", store: defaults)
        _lowRemainingNotificationThreshold = AppStorage(wrappedValue: 15, "lowRemainingNotificationThreshold", store: defaults)
        _surplusBeforeResetNotificationEnabled = AppStorage(wrappedValue: true, "surplusBeforeResetNotificationEnabled", store: defaults)
        _surplusRemainingNotificationThreshold = AppStorage(wrappedValue: 50, "surplusRemainingNotificationThreshold", store: defaults)
        _surplusNotificationLeadTimeMode = AppStorage(wrappedValue: UsageNotificationLeadTimeMode.standard.rawValue, "surplusNotificationLeadTimeMode", store: defaults)
        _usageNotificationStateJSON = AppStorage(wrappedValue: "", "usageNotificationStateJSON", store: defaults)
        self.apiClient = apiClient
        self.gcloudTokenProvider = gcloudTokenProvider
        self.localCollector = localCollector
        self.notificationDeliverer = notificationDeliverer
        self.automaticallyPublishSnapshots = startMonitoring
        self.openAICredential = OpenAICredentialState(operations: keychainOperations)
        #if AIMETER_APP_STORE
        let storeBookmarks = StoreBookmarkStore(defaults: defaults)
        self.storeBookmarks = storeBookmarks
        self.storeRunner = StoreCollectionRunner(bookmarks: storeBookmarks)
        #endif
        self.integrationSettingsObservation = IntegrationSettingsObservation(
            defaults: defaults, openAI: openAIPermitSlot, gemini: geminiPermitSlot,
            local: localCollectionPermitSlot
        ) { [weak self] key, enabled in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.integrationSettingChanged(key, enabled: enabled) }
            } else {
                Task { @MainActor [weak self] in self?.integrationSettingChanged(key, enabled: enabled) }
            }
        }
        self.subscriptionsObservation = DefaultsKeyObservation(
            defaults: defaults, key: "customSubscriptionsJSON"
        ) { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reloadCustomSubscriptionsIfChanged() }
            } else {
                Task { @MainActor [weak self] in self?.reloadCustomSubscriptionsIfChanged() }
            }
        }
        guard startMonitoring, !self.requiresCollectionIntroduction else { return }
        startAutomaticMonitoring()
    }

    func beginCollection() {
        guard requiresCollectionIntroduction else { return }
        CollectionIntroduction.markOnboardingCompleted(in: credentialDefaults)
        requiresCollectionIntroduction = false
        if automaticallyPublishSnapshots { startAutomaticMonitoring() }
    }

    private func startAutomaticMonitoring() {
        guard !requiresCollectionIntroduction, !automaticMonitoringStarted else { return }
        automaticMonitoringStarted = true

        cleanupTemporarySnapshots()

        let paths = customProviderPaths
        let minimizedPaths = paths.mapValues { ProviderPathPreferences.stored($0) }
        if paths != minimizedPaths { customProviderPaths = minimizedPaths }

        loadOpenAICredentialIfEnabled()

        if !didCalibrateRealLimitsV1 {
            if openaiTokenLimit == 5_000_000 { openaiTokenLimit = 800_000_000 }
            if openaiTokenLimitWeekly == 2_000_000 { openaiTokenLimitWeekly = 290_000_000 }
            if openaiTokenLimitDaily == 500_000 { openaiTokenLimitDaily = 80_000_000 }
            if openaiTokenLimit5h == 150_000 { openaiTokenLimit5h = 40_000_000 }
            if openaiBudgetUSD == 20.0 { openaiBudgetUSD = 600.0 }

            if geminiTokenLimit == 10_000_000 { geminiTokenLimit = 40_000_000 }
            if geminiTokenLimitWeekly == 4_000_000 { geminiTokenLimitWeekly = 15_000_000 }
            if geminiTokenLimitDaily == 1_000_000 { geminiTokenLimitDaily = 4_000_000 }
            if geminiTokenLimit5h == 300_000 { geminiTokenLimit5h = 1_500_000 }
            menuBarPeriodMode = "min"
            didCalibrateRealLimitsV1 = true
        }

        loadCustomSubscriptions()
        sanitizeSettings()
        restoreLocalSnapshot()
        observeWidgetSettings()
        // The Store build keeps no usage file to restore, so publishing now
        // would replace the widget's last values with an empty state.
        #if !AIMETER_APP_STORE
        publishWidgetSnapshot()
        #endif
        refreshNotificationAuthorizationStatus(requestIfNeeded: notificationsEnabled)

        Task {
            await refresh()
        }

        let scheduledTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.refresh()
            }
        }
        scheduledTimer.tolerance = 6.0
        self.timer = scheduledTimer

        self.wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.refresh()
            }
        }
    }

    private func loadCustomSubscriptions() {
        isLoadingSubscriptions = true
        defer { isLoadingSubscriptions = false }
        let raw = credentialDefaults.string(forKey: "customSubscriptionsJSON")
        lastSyncedSubscriptionsRaw = raw
        guard let data = raw?.data(using: .utf8),
              let decoded = CustomSubscriptionConfig.decodeLossyList(from: data) else {
            customSubscriptions = []
            return
        }
        customSubscriptions = decoded
    }

    /// Picks up edits made outside this process, such as `AIMeter update service`.
    func reloadCustomSubscriptionsIfChanged() {
        guard credentialDefaults.string(forKey: "customSubscriptionsJSON") != lastSyncedSubscriptionsRaw else { return }
        loadCustomSubscriptions()
    }

    private func saveCustomSubscriptions() {
        guard !isLoadingSubscriptions else { return }
        let raw = credentialDefaults.string(forKey: "customSubscriptionsJSON")
        let existing = raw?.data(using: .utf8).flatMap(CustomSubscriptionConfig.decodeLossyList)
        // Nothing changed: leave the stored document exactly as it is.
        if existing == customSubscriptions { return }
        if let raw, existing == nil, !raw.isEmpty {
            credentialDefaults.set(raw, forKey: "customSubscriptionsJSON_backup")
        }
        guard let document = CustomSubscriptionConfig.encodeList(customSubscriptions, preserving: raw) else { return }
        lastSyncedSubscriptionsRaw = document
        customSubscriptionsJSON = document
    }

    func addSubscription(_ preset: CustomSubscriptionConfig) {
        var newSub = preset
        if customSubscriptions.contains(where: { $0.id == newSub.id }) {
            let suffix = String(UUID().uuidString.prefix(4)).lowercased()
            newSub.id = "\(newSub.id)_\(suffix)"
        }
        #if AIMETER_APP_STORE
        // These services have only reference values, which the menu bar cannot show.
        newSub.showInMenuBar = false
        #endif
        newSub.sanitize()
        customSubscriptions.append(newSub)
    }

    /// Adds only services actually found on this Mac and returns their names.
    @discardableResult
    func autoAddDetectedSubscriptions(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        #if AIMETER_APP_STORE
        // The sandbox cannot look for installed tools.
        let candidateIds: [String] = []
        #else
        let candidateIds = LocalUsageCollector.detectInstalledProviders(home: home, enabledProviderIDs: nil)
        #endif
        var added: [String] = []
        for pid in candidateIds where pid != "trae" {
            if !customSubscriptions.contains(where: { $0.id == pid || $0.id.hasPrefix("\(pid)_") }),
               let preset = CustomSubscriptionConfig.preset(forId: pid) {
                var newSub = preset
                newSub.sanitize()
                customSubscriptions.append(newSub)
                added.append(newSub.name)
            }
        }
        return added
    }

    func removeSubscription(id: String) {
        customSubscriptions.removeAll { $0.id == id }
    }

    func isBuiltInPeriodEnabled(csv: String, period: LimitPeriod) -> Bool {
        let parts = csv.split(separator: ",").map(String.init)
        return parts.contains(period.rawValue)
    }

    func setBuiltInPeriod(isOpenAI: Bool, period: LimitPeriod, enabled: Bool) {
        let currentCSV = isOpenAI ? openaiEnabledPeriodsCSV : geminiEnabledPeriodsCSV
        var parts = currentCSV.split(separator: ",").map(String.init)
        if enabled {
            if !parts.contains(period.rawValue) {
                parts.append(period.rawValue)
            }
        } else if parts.count > 1 {
            parts.removeAll { $0 == period.rawValue }
        }
        let ordered = LimitPeriod.allCases.map(\.rawValue).filter { parts.contains($0) }.joined(separator: ",")
        if isOpenAI {
            openaiEnabledPeriodsCSV = ordered.isEmpty ? "30d" : ordered
        } else {
            geminiEnabledPeriodsCSV = ordered.isEmpty ? "30d" : ordered
        }
    }

    func sanitizeSettings() {
        if openaiTokenLimit2h < 1 { openaiTokenLimit2h = 1 }
        if openaiTokenLimit5h < 1 { openaiTokenLimit5h = 1 }
        if openaiTokenLimitDaily < 1 { openaiTokenLimitDaily = 1 }
        if openaiTokenLimitWeekly < 1 { openaiTokenLimitWeekly = 1 }
        if openaiTokenLimit < 1 { openaiTokenLimit = 1 }
        if openaiBudgetUSD < 0 { openaiBudgetUSD = 0 }

        if geminiTokenLimit2h < 1 { geminiTokenLimit2h = 1 }
        if geminiTokenLimit5h < 1 { geminiTokenLimit5h = 1 }
        if geminiTokenLimitDaily < 1 { geminiTokenLimitDaily = 1 }
        if geminiTokenLimitWeekly < 1 { geminiTokenLimitWeekly = 1 }
        if geminiTokenLimit < 1 { geminiTokenLimit = 1 }
        if geminiBudgetUSD < 0 { geminiBudgetUSD = 0 }

        var sanitized = customSubscriptions
        for idx in sanitized.indices {
            sanitized[idx].sanitize()
        }
        if sanitized != customSubscriptions { customSubscriptions = sanitized }
    }

    func refresh() async {
        guard !requiresCollectionIntroduction, !isRefreshing else { return }
        reloadCustomSubscriptionsIfChanged()
        isRefreshing = true
        collectionError = nil
        sanitizeSettings()
        defer {
            #if AIMETER_APP_STORE
            // Without any value there is no reading to date. Another service's
            // error does not stop dating the values this run did read.
            // Reference values are a reading too, even without a period total.
            let datable = (hasUsageSnapshot || storeBoard.hasReferences) && !storeBoard.hasStaleValue
                && (collectionError == nil || collectionError == storeBoard.errorMessage)
            #else
            let datable = collectionError == nil
            #endif
            if datable && !refreshAfterPolicyChange {
                // A failed API leaves its last values on screen; date them honestly.
                let keptDates = [openaiAPIError == nil ? nil : openAIAPIResult?.fetchedAt,
                                 geminiAPIError == nil ? nil : geminiAPIResult?.fetchedAt].compactMap { $0 }
                lastUpdated = keptDates.min() ?? Date()
                widgetUpdatedAt = lastUpdated
            }
            hasFinishedCollection = true
            isRefreshing = false
            publishWidgetSnapshot()
            if !refreshAfterPolicyChange {
                evaluateAndDeliverNotifications()
            }
            if refreshAfterPolicyChange {
                refreshAfterPolicyChange = false
                if automaticallyPublishSnapshots { Task { await self.refresh() } }
            }
        }

        let error = await RefreshSequence.run(local: {
            #if AIMETER_APP_STORE
            // The direct collector reads home-directory paths without user
            // grants; Store builds use the verified scoped pipelines.
            try await collectStoreLogs()
            #else
            applyLocalSnapshot(try await runLocalCollectorScript())
            #endif
        }, remote: {
            await refreshConfiguredAPIs()
        })
        if let error, !(error is CancellationError) {
            #if AIMETER_APP_STORE
            collectionError = "利用状況を更新できませんでした。更新を再試行してください"
            #else
            collectionError = "利用状況を更新できませんでした。設定とログの場所を確認して再試行してください"
            #endif
        }
    }

}
