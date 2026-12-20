import SwiftUI
import AppKit
import AIMeterCore

// MARK: - Settings Tab Enum
enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "general"
    case services = "services"
    case limits = "limits"
    case help = "help"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "一般"
        case .services: return "サービス連携"
        case .limits: return "制限"
        case .help: return "ヘルプ & 情報"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .services: return "cpu"
        case .limits: return "gauge.with.needle"
        case .help: return "questionmark.circle"
        }
    }
}

// MARK: - Native macOS Tahoe Settings View
struct SettingsView: View {
    @ObservedObject var monitor: UsageMonitor
    @ObservedObject private var launchAtLogin = LaunchAtLoginManager.shared

    @State private var selectedTab: SettingsTab? = .general
    @State private var selectedServiceId: String = "openai"

    init(monitor: UsageMonitor, initialTab: SettingsTab = .general, initialServiceId: String = "openai") {
        self.monitor = monitor
        _selectedTab = State(initialValue: initialTab)
        _selectedServiceId = State(initialValue: initialServiceId)
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: $selectedTab) { tab in
                Label(tab.title, systemImage: tab.icon)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 210)
        } detail: {
            switch selectedTab ?? .general {
            case .general:
                GeneralSettingsView(monitor: monitor, launchAtLogin: launchAtLogin)
            case .services:
                ServicesSettingsView(monitor: monitor, selectedServiceId: $selectedServiceId)
            case .limits:
                LimitsSettingsView(monitor: monitor, selectedServiceId: $selectedServiceId)
            case .help:
                HelpView()
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        #if AIMETER_APP_STORE
        .onAppear { showRequestedSources() }
        .onChange(of: monitor.requestedSourceServiceID) { showRequestedSources() }
        #endif
    }

    #if AIMETER_APP_STORE
    private func showRequestedSources() {
        guard let serviceID = monitor.requestedSourceServiceID else { return }
        selectedServiceId = serviceID
        selectedTab = .services
        monitor.requestedSourceServiceID = nil
    }
    #endif
}

// MARK: - General Settings Tab
private struct GeneralSettingsView: View {
    @ObservedObject var monitor: UsageMonitor
    @ObservedObject var launchAtLogin: LaunchAtLoginManager

    var body: some View {
        SettingsForm {
            SettingsSection("起動とウィンドウ") {
                SettingsToggle("Mac ログイン時に自動起動", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
                .help("Macの起動・ログイン時にAIMeterを自動的に起動します")
                if let notice = launchAtLogin.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }

                SettingsToggle("アプリ起動時にデスクトップウィジェットを表示", isOn: $monitor.autoShowWidgetOnLaunch)
                    .help("アプリ起動時にデスクトップウィジェットを自動で表示します")

                SettingsToggle("ウィジェットを常に最前面に固定", isOn: $monitor.isWidgetPinned)
                    .help("デスクトップウィジェットを他のウィンドウの上に浮遊表示します")
            }

            SettingsSection("利用状況の表示") {
                SettingsToggle("トークン量・利用回数を表示", isOn: $monitor.showUsageAmounts)
                DisclosureGroup("数値表示と保存について") {
                    Text("通常は残り％のみ表示します。オフではmacOSウィジェットの共有ファイルにも使用量・上限の数値を保存しません。本体の集計は保持します。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if monitor.widgetAmountChangePending, let error = monitor.widgetSharingError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                if let error = monitor.temporaryDataCleanupError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                    Button("一時作業データの回収を再試行") { monitor.cleanupTemporarySnapshots() }
                }
                if !monitor.incompleteProviderIds.isEmpty {
                    Text("一部のログを集計できませんでした（\(monitor.incompleteProviderIds.joined(separator: "、"))）。表示値は部分的か、前回の値を含みます。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }

            SettingsSection("メニューバー") {
                SettingsLabeledContent("表示モード") {
                    Picker("表示モード", selection: $monitor.menuBarDisplayMode) {
                        ForEach(MenuBarDisplayMode.allCases) { mode in
                            Text(mode.label).tag(mode.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                .help("メニューバーアイコンの右側に表示する文字列のルール")

                SettingsLabeledContent("表示優先期間") {
                    Picker("表示優先期間", selection: $monitor.menuBarPeriodMode) {
                        Text("最も逼迫している枠（自動）").tag("min")
                        Divider()
                        ForEach(LimitPeriod.allCases) { period in
                            Text(period.label).tag(period.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                .help("パーセント計算の基準となる制限期間")
            }

            SettingsSection("通知") {
                SettingsToggle("残り枠やリセット前の通知を有効にする", isOn: $monitor.notificationsEnabled)
                    .onChange(of: monitor.notificationsEnabled) { _, enabled in
                        if enabled {
                            monitor.requestNotificationAuthorization()
                        }
                    }

                if monitor.notificationsEnabled {
                    if monitor.notificationAuthorizationStatus == .denied {
                        HStack {
                            Text("macOSの通知設定でAIMeterの通知がオフになっています。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("通知設定を開く") {
                                monitor.openSystemNotificationSettings()
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    } else if monitor.notificationAuthorizationStatus == .notDetermined {
                        HStack {
                            Text("通知を受け取るにはmacOSでの許可が必要です。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("通知を許可") {
                                monitor.requestNotificationAuthorization()
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    }

                    SettingsToggle("残り枠が少なくなったら通知", isOn: $monitor.lowRemainingNotificationEnabled)
                    if monitor.lowRemainingNotificationEnabled {
                        SettingsLabeledContent("通知する残量") {
                            Picker("通知する残量", selection: $monitor.lowRemainingNotificationThreshold) {
                                Text("10%以下").tag(10)
                                Text("15%以下（標準）").tag(15)
                                Text("20%以下").tag(20)
                                Text("25%以下").tag(25)
                                Text("30%以下").tag(30)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                    }

                    SettingsToggle("余裕があるのにリセットが近い時に通知", isOn: $monitor.surplusBeforeResetNotificationEnabled)
                    if monitor.surplusBeforeResetNotificationEnabled {
                        SettingsLabeledContent("余裕とみなす残量") {
                            Picker("余裕とみなす残量", selection: $monitor.surplusRemainingNotificationThreshold) {
                                Text("40%以上").tag(40)
                                Text("50%以上（標準）").tag(50)
                                Text("60%以上").tag(60)
                                Text("70%以上").tag(70)
                                Text("80%以上").tag(80)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }

                        SettingsLabeledContent("通知のタイミング") {
                            Picker("通知のタイミング", selection: $monitor.surplusNotificationLeadTimeMode) {
                                ForEach(UsageNotificationLeadTimeMode.allCases) { mode in
                                    Text(mode.label).tag(mode.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                    }

                    HStack {
                        Text("同じリセット周期内の重複通知は抑止されます。未取得やリセット時刻が不明な枠ではリセット前通知を行いません。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("テスト通知を送信") {
                            monitor.sendTestNotification()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }

                    if let feedback = monitor.notificationTestFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onAppear {
                monitor.refreshNotificationAuthorizationStatus()
            }

            SettingsSection("データ更新") {
                SettingsLabeledContent("前回の更新") {
                    Group {
                        if let date = monitor.lastUpdated {
                            Text(date, style: .time)
                        } else {
                            Text("未取得")
                        }
                    }
                    .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button {
                        Task {
                            await monitor.refresh()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if monitor.isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text("今すぐ更新")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(monitor.isRefreshing)
                }
            }

            #if AIMETER_APP_STORE
            SettingsSection("アプリのアップデート") {
                Text("アップデートはMac App Storeから行ってください。")
                    .foregroundStyle(.secondary)
            }
            #else
            AppUpdateSettingsSection()
            #endif
        }
        .navigationTitle("一般")
    }
}

// MARK: - Application Updates
#if !AIMETER_APP_STORE
private struct AppUpdateSettingsSection: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var confirmDevelopmentUpdate = false

    var body: some View {
        SettingsSection("アプリのアップデート") {
            SettingsLabeledContent("バージョン") {
                Text("\(updater.currentVersion) · \(updater.currentChannelLabel)")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("更新後にAIMeterが再起動します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("最新版に更新", systemImage: "arrow.down.circle") {
                    Task { await updater.update(to: .stable) }
                }
                .buttonStyle(.bordered)
                .disabled(updater.isBusy)
            }

            if updater.isBusy {
                if let progress = updater.progress {
                    ProgressView(value: progress)
                        .accessibilityLabel("アプリのアップデート")
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if !updater.status.isEmpty {
                Text(updater.status)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("アップデート状況: \(updater.status)")
            }

            DisclosureGroup("開発用") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("公開済みの開発版に切り替えます。開発中の変更が含まれるため、動作が不安定な場合があります。安定版へは「最新版に更新」で戻せます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("開発版に更新") { confirmDevelopmentUpdate = true }
                        .disabled(updater.isBusy)
                }
                .padding(.vertical, 6)
            }
            .confirmationDialog("開発版に更新しますか？", isPresented: $confirmDevelopmentUpdate) {
                Button("開発版に更新") {
                    Task { await updater.update(to: .development) }
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("公開済みの最新開発版をインストールして再起動します。設定と利用データは引き継ぎます。")
            }
        }
    }
}

#endif

// MARK: - Services Settings Tab
private struct ServicesSettingsView: View {
    @ObservedObject var monitor: UsageMonitor
    @Binding var selectedServiceId: String

    @StateObject private var pathValidator = PathValidation()
    @State private var pathInputs: [String: String] = [:]
    @State private var pathValidationResults: [String: LocalUsageCollector.ProviderPathScanResult] = [:]
    @State private var confirmStoredKeyDeletion: Bool = false

    private struct PresetOption: Identifiable {
        let id: String
        let label: String
        let config: CustomSubscriptionConfig
    }

    private var presetOptions: [PresetOption] {
        let all = [
            PresetOption(id: "claude", label: "Anthropic Claude", config: .claudePreset()),
            PresetOption(id: "cursor", label: "Cursor", config: .cursorPreset()),
            PresetOption(id: "windsurf", label: "Windsurf", config: .windsurfPreset()),
            PresetOption(id: "copilot", label: "GitHub Copilot", config: .copilotPreset()),
            PresetOption(id: "grokbot", label: "Grok / GrokBot", config: .grokbotPreset()),
            PresetOption(id: "devin", label: "Devin", config: .devinPreset()),
            PresetOption(id: "perplexity", label: "Perplexity Pro", config: .perplexityPreset()),
            PresetOption(id: "deepseek", label: "DeepSeek", config: .deepseekPreset()),
            PresetOption(id: "poe", label: "Poe", config: .poePreset()),
            PresetOption(id: "trae", label: "Trae AI", config: .traePreset())
        ]
        #if AIMETER_APP_STORE
        return all.filter { StoreSourceCatalog.connectedService(id: $0.id) != nil }
        #else
        return all
        #endif
    }

    private func isPresetAdded(_ id: String) -> Bool {
        monitor.customSubscriptions.contains { $0.id == id || $0.id.hasPrefix("\(id)_") }
    }

    @State private var detectionResult: String?

    var body: some View {
        HStack(spacing: 0) {
            // Service List
            VStack(spacing: 0) {
                List(selection: $selectedServiceId) {
                    Section("組み込みサービス") {
                        serviceRow(
                            id: "openai",
                            name: "OpenAI / Codex",
                            icon: "brain.head.profile",
                            isEnabled: monitor.showOpenAISection,
                            hasCustomPath: monitor.customProviderPaths["openai"] != nil,
                            isDetected: monitor.openaiUsedTokens > 0 || monitor.openaiServerPct != nil
                        )
                        .tag("openai")

                        serviceRow(
                            id: "gemini",
                            name: "Google Gemini",
                            icon: "sparkle",
                            isEnabled: monitor.showGeminiSection,
                            hasCustomPath: monitor.customProviderPaths["gemini"] != nil,
                            isDetected: monitor.geminiUsedTokens > 0
                        )
                        .tag("gemini")

                        #if !AIMETER_APP_STORE
                        serviceRow(id: "antigravity", name: "Antigravity", icon: "sparkles",
                                   isEnabled: monitor.showAntigravitySection, hasCustomPath: false,
                                   isDetected: monitor.antigravityQuota != nil)
                            .tag("antigravity")
                        #endif
                    }

                    if !monitor.customSubscriptions.isEmpty {
                        Section("追加されたサービス") {
                            ForEach(monitor.customSubscriptions) { sub in
                                let baseKey = sub.id.split(separator: "_").first.map(String.init) ?? sub.id
                                let live = monitor.customProviderLiveUsage[sub.id] ?? monitor.customProviderLiveUsage[baseKey]
                                let hasCustomPath = monitor.customProviderPaths[sub.id] != nil
                                let monthly = live?.usedByPeriod?.monthly ?? sub.manualUsedMonthly
                                let isDetected = monitor.detectedProviderIds.contains(baseKey) || monthly > 0

                                serviceRow(
                                    id: sub.id,
                                    name: sub.name,
                                    icon: sub.iconName,
                                    isEnabled: sub.isEnabled,
                                    hasCustomPath: hasCustomPath,
                                    isDetected: isDetected
                                )
                                .tag(sub.id)
                            }
                        }
                    }
                }
                .listStyle(.plain)

                Divider()

                // Bottom Action Bar
                HStack(spacing: 8) {
                    Menu {
                        ForEach(presetOptions) { item in
                            let added = isPresetAdded(item.id)
                            Button(added ? "✓ \(item.label) (追加済)" : "+ \(item.label)") {
                                monitor.addSubscription(item.config)
                                selectedServiceId = item.config.id
                            }
                            .disabled(added)
                        }
                        #if !AIMETER_APP_STORE
                        Divider()
                        Button("＋ 新規カスタムサービス...") {
                            let newCustom = CustomSubscriptionConfig.blankCustom()
                            monitor.addSubscription(newCustom)
                            selectedServiceId = newCustom.id
                        }
                        #endif
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("サービスを追加")
                    .buttonStyle(.bordered)

                    Button {
                        if selectedServiceId != "openai" && selectedServiceId != "gemini" && selectedServiceId != "antigravity" {
                            let idToRemove = selectedServiceId
                            selectedServiceId = "openai"
                            monitor.removeSubscription(id: idToRemove)
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("選択したサービスを削除")
                    .disabled(["openai", "gemini", "antigravity"].contains(selectedServiceId))

                    Spacer()

                    #if !AIMETER_APP_STORE
                    Button {
                        let added = monitor.autoAddDetectedSubscriptions()
                        detectionResult = added.isEmpty
                            ? "追加できる新しいサービスは見つかりませんでした"
                            : "追加しました: \(added.joined(separator: "、"))"
                        Task { await monitor.refresh() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                            Text("自動検出")
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("Mac内のAIツールログを再スキャンして未登録サービスを追加")
                    #endif
                }
                .padding(8)

                if let detectionResult {
                    Text(detectionResult)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], 8)
                }
            }
            .frame(minWidth: 190, idealWidth: 200, maxWidth: 240)

            Divider()

            // Service Details Detail Form
            detailForm
                .frame(minWidth: 408, maxWidth: .infinity)
        }
        .navigationTitle("サービス連携")
        .onDisappear { pathValidator.cancel() }
        .onChange(of: selectedServiceId) { _, _ in pathValidator.cancel() }
    }

    @ViewBuilder
    private func serviceRow(id: String, name: String, icon: String, isEnabled: Bool, hasCustomPath: Bool, isDetected: Bool) -> some View {
        HStack(spacing: 8) {
            ServiceIcon(serviceID: id, fallbackSystemName: icon,
                        tint: isEnabled ? .accentColor : .secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body)
                    .foregroundStyle(isEnabled ? .primary : .secondary)

                HStack(spacing: 4) {
                    #if AIMETER_APP_STORE
                    Text(storeRowStatus(id))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    #else
                    if hasCustomPath {
                        Text("手動パス")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    } else if isDetected {
                        Text("実ログ検出")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    } else {
                        Text("未検出")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    #endif
                }
            }
            Spacer()
            if !isEnabled {
                Text("オフ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    #if AIMETER_APP_STORE
    private func storeRowStatus(_ id: String) -> String {
        let baseID = LocalUsageCollector.baseProviderID(id)
        guard StoreSourceCatalog.connectedService(id: baseID) != nil else { return "未対応" }
        guard let report = monitor.storeBoard.reports[baseID] else { return "未取得" }
        if report.isError { return "要確認" }
        if report.state == .notSelected { return "未選択" }
        return report.usage != nil || !report.references.isEmpty ? "取得済み" : "データなし"
    }

    @ViewBuilder
    private func storeSourceSection(for serviceID: String) -> some View {
        let baseID = LocalUsageCollector.baseProviderID(serviceID)
        SettingsSection("読み取り先") {
            if let service = StoreSourceCatalog.connectedService(id: baseID) {
                StoreSourcePickerView(
                    service: service,
                    bookmarks: monitor.storeBookmarks,
                    performChange: { sourceID, operation in
                        try await monitor.performStoreSelectionChange(sourceID: sourceID, operation: operation)
                    }
                )
                .id(service.id)
            }
            StoreStatusCard(monitor: monitor, serviceID: serviceID, confirmsSuccess: true)
        }
    }
    #endif

    @ViewBuilder
    private var detailForm: some View {
        if selectedServiceId == "openai" {
            openAIDetailForm
        } else if selectedServiceId == "gemini" {
            geminiDetailForm
        } else if selectedServiceId == "antigravity" {
            antigravityDetailForm
        } else if let subIndex = monitor.customSubscriptions.firstIndex(where: { $0.id == selectedServiceId }) {
            customSubDetailForm(subIndex: subIndex)
        } else {
            ContentUnavailableView("サービスが選択されていません", systemImage: "cpu")
        }
    }

    // OpenAI Details
    @ViewBuilder
    private var openAIDetailForm: some View {
        SettingsForm {
            SettingsSection("表示設定") {
                SettingsToggle("サービスを有効にする（収集・表示・クラウド同期）", isOn: $monitor.showOpenAISection)
                SettingsToggle("メニューバーに表示する", isOn: $monitor.showOpenAIInMenuBar)
                    .disabled(!monitor.showOpenAISection)
            }

            #if AIMETER_APP_STORE
            storeSourceSection(for: "openai")
            #else
            SettingsSection("ローカルログパス") {
                logPathEditor(for: "openai")
            }
            #endif

            SettingsSection("クラウド連携（任意）") {
                DisclosureGroup("OpenAIの組織API") {
                    LabeledContent("OpenAI Admin Key") {
                        SecureField("OpenAI Admin Key", text: $monitor.openaiAdminKeyDraft)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("OpenAI Admin Key")
                    }
                    .disabled(!monitor.showOpenAISection)
                    HStack {
                        Button("キーを保存") {
                            monitor.saveOpenAICredential()
                        }
                        .disabled(monitor.openaiAdminKeyDraft.isEmpty)
                        Button("保存済みキーを読み直す") { monitor.retryOpenAICredentialLoad() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!monitor.showOpenAISection)
                    Text("入力後に保存してください。保存を確認できたキーだけを同期に使用します。キーの値は画面に表示しません。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("クラウド組織全体のAPI利用量を同期する場合のみ設定してください。ローカルセッションの集計には不要です。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = monitor.openaiCredentialError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            SettingsSection("キーの管理") {
                DisclosureGroup("保存済みキーの保守") {
                    #if AIMETER_APP_STORE
                    Text("連携をオフにしたまま、このアプリに保存したキーを削除できます。旧版のキーは引き継ぎません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #else
                    Text("連携をオフにしたまま操作できます。旧設定を安全に移行するか、この端末の保存済みキーを削除します。これらの操作でAPI照会は開始しません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #endif
                    HStack {
                        #if !AIMETER_APP_STORE
                        Button("旧設定を移行") { monitor.migrateLegacyOpenAICredential() }
                        #endif
                        Button("この端末の保存済みキーを削除", role: .destructive) {
                            confirmStoredKeyDeletion = true
                        }
                    }
                    .buttonStyle(.bordered)
                    .confirmationDialog("この端末の保存済みキーを削除しますか？",
                                        isPresented: $confirmStoredKeyDeletion,
                                        titleVisibility: .visible) {
                        Button("保存済みキーを削除", role: .destructive) {
                            monitor.deleteStoredOpenAICredential()
                        }
                        Button("キャンセル", role: .cancel) {}
                    } message: {
                        #if AIMETER_APP_STORE
                        Text("このアプリがKeychainに保存したOpenAIキーを削除します。再び利用するにはキーの入力と保存が必要です。")
                        #else
                        Text("Keychainと旧設定に保存されたOpenAIキーを削除します。再び利用するにはキーの入力と保存が必要です。")
                        #endif
                    }
                }
                if monitor.openaiCredentialMaintenanceStatus != .unverified {
                    Text(monitor.openaiCredentialMaintenanceStatus.message)
                        .font(.caption)
                        .foregroundStyle(monitor.openaiCredentialMaintenanceStatus.isFailure ? Color.orange : Color.secondary)
                        .accessibilityIdentifier("openai-credential-maintenance-status")
                }
            }
        }
        .onAppear { monitor.loadOpenAICredentialIfEnabled() }
        .onChange(of: monitor.showOpenAISection) { _, enabled in
            if enabled { monitor.loadOpenAICredentialIfEnabled() }
        }
    }

    // Gemini Details
    @ViewBuilder
    private var geminiDetailForm: some View {
        SettingsForm {
            SettingsSection("表示設定") {
                #if AIMETER_APP_STORE
                SettingsToggle("サービスを有効にする（収集・表示）", isOn: $monitor.showGeminiSection)
                #else
                SettingsToggle("サービスを有効にする（収集・表示・クラウド同期）", isOn: $monitor.showGeminiSection)
                #endif
                SettingsToggle("メニューバーに表示する", isOn: $monitor.showGeminiInMenuBar)
                    .disabled(!monitor.showGeminiSection)
            }

            #if AIMETER_APP_STORE
            storeSourceSection(for: "gemini")
            #else
            SettingsSection("ローカルログパス") {
                logPathEditor(for: "gemini")
            }

            SettingsSection("クラウド連携（任意）") {
                DisclosureGroup("GCPプロジェクト") {
                    SettingsLabeledContent("GCP Project ID") {
                        TextField("GCP Project ID", text: $monitor.gcpProjectId)
                            .labelsHidden()
                    }
                    Text("Cloud Monitoring から Gemini 利用量を同期する場合のみ入力してください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !monitor.gcpProjectId.isEmpty, let reason = GcloudEnvironment.unavailableReason() {
                        Text(reason).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    }
                }
            }
            #endif
        }
    }

    private var antigravityDetailForm: some View {
        SettingsForm {
            SettingsSection("表示設定") {
                SettingsToggle("このサービスを有効にする", isOn: $monitor.showAntigravitySection)
                SettingsToggle("メニューバーに表示する", isOn: $monitor.showAntigravityInMenuBar)
                    .disabled(!monitor.showAntigravitySection)
            }
            SettingsSection("Antigravityの残量") {
                #if AIMETER_APP_STORE
                Text("Mac App Store版ではAntigravityの残量取得に対応していません。")
                    .font(.caption).foregroundStyle(.secondary)
                #else
                Text("Antigravityを起動・ログインした状態で更新してください。")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("取得する残量について") {
                    Text("モデル群ごとの公式残量とリセット予定を表示します。Geminiの推定使用量とは別の情報です。終了や取得失敗時は未取得になります。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(monitor.antigravityStatus).font(.caption)
                Button("今すぐ更新") { Task { await monitor.refresh() } }
                    .disabled(monitor.isRefreshing || !monitor.showAntigravitySection)
                #endif
            }
        }
    }

    // Custom Sub Details
    @ViewBuilder
    private func customSubDetailForm(subIndex: Int) -> some View {
        let sub = $monitor.customSubscriptions[subIndex]
        let currentSub = sub.wrappedValue

        SettingsForm {
            SettingsSection("基本情報") {
                SettingsLabeledContent("サービス名") {
                    TextField("サービス名", text: sub.name)
                        .labelsHidden()
                        .frame(minWidth: 0)
                }
                SettingsLabeledContent("略称 (メニューバー用)") {
                    TextField("略称 (メニューバー用)", text: sub.shortName)
                        .labelsHidden()
                        .frame(minWidth: 0)
                }

                SettingsToggle("このサービスを有効にする", isOn: sub.isEnabled)
                SettingsToggle("メニューバーに表示する", isOn: sub.showInMenuBar)
                    .disabled(!currentSub.isEnabled)
            }

            #if AIMETER_APP_STORE
            storeSourceSection(for: currentSub.id)
            #else
            SettingsSection("ローカルログパス") {
                logPathEditor(for: currentSub.id)
            }
            #endif
        }
    }

    // Log Path Editor Subcomponent
    @ViewBuilder
    private func logPathEditor(for serviceId: String) -> some View {
        let hint = defaultLogPathHint(for: serviceId)
        let currentSaved = monitor.customProviderPaths[serviceId]
        let inputBinding = Binding<String>(
            get: { pathInputs[serviceId] ?? currentSaved ?? "" },
            set: { pathValidator.cancel(); pathInputs[serviceId] = $0 }
        )

        VStack(alignment: .leading, spacing: 8) {
            TextField(hint, text: inputBinding)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 0)
                .accessibilityLabel("ローカルログパス")
            HStack {
                Spacer()
                Button("選択...") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = "選択"
                    panel.message = "\(serviceId) のログファイルまたはフォルダを選択してください"
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    if panel.runModal() == .OK, let url = panel.url {
                        pathInputs[serviceId] = url.path
                        applyCustomPath(for: serviceId, path: url.path)
                    }
                }
                .controlSize(.small)

                Button("適用") {
                    applyCustomPath(for: serviceId, path: inputBinding.wrappedValue)
                }
                .controlSize(.small)

                if currentSaved != nil {
                    Button("リセット") {
                        pathValidator.cancel()
                        monitor.setCustomPath(for: serviceId, path: "")
                        pathInputs[serviceId] = ""
                        pathValidationResults.removeValue(forKey: serviceId)
                        Task { await monitor.refresh() }
                    }
                    .controlSize(.small)
                }
            }
            .buttonStyle(.bordered)

            if pathValidator.isRunning {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("ログを検証中…")
                    Button("中止") { pathValidator.cancel() }
                        .buttonStyle(.bordered)
                }
            }
            if let result = pathValidationResults[serviceId] {
                HStack(spacing: 4) {
                    Image(systemName: result.isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    Text(result.message)
                }
                .font(.caption)
                .foregroundStyle(result.isValid ? .green : .orange)
            }
        }
    }

    private func applyCustomPath(for serviceId: String, path: String) {
        pathValidator.cancel()
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            monitor.setCustomPath(for: serviceId, path: "")
            pathValidationResults.removeValue(forKey: serviceId)
            Task { await monitor.refresh() }
            return
        }
        pathValidationResults.removeValue(forKey: serviceId)
        pathValidator.start(provider: serviceId, path: trimmed) { res in
            pathValidationResults[serviceId] = res
            if res.isValid {
                monitor.setCustomPath(for: serviceId, path: trimmed)
                Task { await monitor.refresh() }
            }
        }
    }
}

// MARK: - Limits Tab
private struct LimitsSettingsView: View {
    @ObservedObject var monitor: UsageMonitor
    @Binding var selectedServiceId: String

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selectedServiceId) {
                Section("サービス選択") {
                    Text("OpenAI / Codex").tag("openai")
                    Text("Google Gemini").tag("gemini")
                    // Store builds have no period usage to compare these with.
                    #if !AIMETER_APP_STORE
                    ForEach(monitor.customSubscriptions) { sub in
                        Text(sub.name).tag(sub.id)
                    }
                    #endif
                }
            }
            .listStyle(.plain)
            .frame(minWidth: 190, idealWidth: 200, maxWidth: 240)

            Divider()

            detailLimitsForm
                .frame(minWidth: 408, maxWidth: .infinity)
        }
        .navigationTitle("制限")
    }

    #if AIMETER_APP_STORE
    private static let isStoreBuild = true
    #else
    private static let isStoreBuild = false
    #endif

    @ViewBuilder
    private var detailLimitsForm: some View {
        if selectedServiceId == "openai" {
            openAILimitsForm
        } else if selectedServiceId == "gemini" {
            geminiLimitsForm
        } else if !Self.isStoreBuild,
                  let subIndex = monitor.customSubscriptions.firstIndex(where: { $0.id == selectedServiceId }) {
            customSubLimitsForm(subIndex: subIndex)
        } else {
            ContentUnavailableView("サービスを選択してください", systemImage: "gauge.with.needle")
        }
    }

    // OpenAI Limits
    @ViewBuilder
    private var openAILimitsForm: some View {
        SettingsForm {
            SettingsSection("有効にする制限期間") {
                periodToggles(isOpenAI: true, csv: monitor.openaiEnabledPeriodsCSV)
            }

            SettingsSection("トークン上限値") {
                Text("初期値は仮の値です。残り％は、ご自身の上限に変更した期間だけ表示します。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if monitor.isBuiltInPeriodEnabled(csv: monitor.openaiEnabledPeriodsCSV, period: .twoHours) {
                    limitRow(label: "2時間上限", value: $monitor.openaiTokenLimit2h, unit: "tokens")
                }
                if monitor.isBuiltInPeriodEnabled(csv: monitor.openaiEnabledPeriodsCSV, period: .fiveHours) {
                    limitRow(label: "5時間上限", value: $monitor.openaiTokenLimit5h, unit: "tokens")
                }
                if monitor.isBuiltInPeriodEnabled(csv: monitor.openaiEnabledPeriodsCSV, period: .daily) {
                    limitRow(label: "1日上限", value: $monitor.openaiTokenLimitDaily, unit: "tokens")
                }
                if monitor.isBuiltInPeriodEnabled(csv: monitor.openaiEnabledPeriodsCSV, period: .weekly) {
                    limitRow(label: "週次上限", value: $monitor.openaiTokenLimitWeekly, unit: "tokens")
                }
                if monitor.isBuiltInPeriodEnabled(csv: monitor.openaiEnabledPeriodsCSV, period: .monthly) {
                    limitRow(label: "月次上限", value: $monitor.openaiTokenLimit, unit: "tokens")
                }
            }
        }
    }

    // Gemini Limits
    @ViewBuilder
    private var geminiLimitsForm: some View {
        SettingsForm {
            SettingsSection("公式残量") {
                Text(Self.isStoreBuild
                     ? "Geminiの公式残量は未取得です。ローカルログの使用量から公式の残り％は計算しません。使用量は一般設定から表示できます。"
                     : "Geminiの公式残量は未取得です。ローカルログやGCPの使用量から公式の残り％は計算しません。推定使用量は一般設定から表示できます。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("有効にする集計期間") {
                periodToggles(isOpenAI: false, csv: monitor.geminiEnabledPeriodsCSV)
            }
        }
    }

    // Custom Sub Limits
    @ViewBuilder
    private func customSubLimitsForm(subIndex: Int) -> some View {
        let currentSub = monitor.customSubscriptions[subIndex]
        let unit = providerUnit(for: currentSub.id)

        SettingsForm {
            SettingsSection("有効にする制限期間") {
                HStack(spacing: 8) {
                    ForEach(LimitPeriod.allCases, id: \.self) { (period: LimitPeriod) in
                        let isOn = currentSub.isPeriodEnabled(period)
                        Toggle(period.label, isOn: Binding(
                            get: { isOn },
                            set: { monitor.customSubscriptions[subIndex].setPeriod(period, enabled: $0) }
                        ))
                    }
                }
                .toggleStyle(.checkbox)
            }

            SettingsSection("上限値 (\(unit))") {
                Text("初期値は仮の値です。残り％は、ご自身の上限に変更した期間だけ表示します。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if currentSub.isPeriodEnabled(.twoHours) {
                    limitRow(label: "2時間上限", value: $monitor.customSubscriptions[subIndex].limit2h, unit: unit)
                }
                if currentSub.isPeriodEnabled(.fiveHours) {
                    limitRow(label: "5時間上限", value: $monitor.customSubscriptions[subIndex].limit5h, unit: unit)
                }
                if currentSub.isPeriodEnabled(.daily) {
                    limitRow(label: "1日上限", value: $monitor.customSubscriptions[subIndex].limitDaily, unit: unit)
                }
                if currentSub.isPeriodEnabled(.weekly) {
                    limitRow(label: "週次上限", value: $monitor.customSubscriptions[subIndex].limitWeekly, unit: unit)
                }
                if currentSub.isPeriodEnabled(.monthly) {
                    limitRow(label: "月次上限", value: $monitor.customSubscriptions[subIndex].limitMonthly, unit: unit)
                }
            }
        }
    }

    @ViewBuilder
    private func periodToggles(isOpenAI: Bool, csv: String) -> some View {
        HStack(spacing: 8) {
            ForEach(LimitPeriod.allCases, id: \.self) { (period: LimitPeriod) in
                let isOn = monitor.isBuiltInPeriodEnabled(csv: csv, period: period)
                Toggle(period.label, isOn: Binding(
                    get: { isOn },
                    set: { monitor.setBuiltInPeriod(isOpenAI: isOpenAI, period: period, enabled: $0) }
                ))
            }
        }
        .toggleStyle(.checkbox)
    }

    @ViewBuilder
    private func limitRow(label: String, value: Binding<Int>, unit: String) -> some View {
        SettingsLabeledContent(label) {
            HStack(spacing: 6) {
                TextField("", value: value, format: .number)
                    .accessibilityLabel(label)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
