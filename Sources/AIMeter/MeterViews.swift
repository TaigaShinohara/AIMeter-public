import SwiftUI
import AppKit
import AIMeterCore

// MARK: - Native desktop shell and shared meter content
struct DesktopMeterView: View {
    @ObservedObject var monitor: UsageMonitor

    var body: some View {
        AIMeterCardView(monitor: monitor)
            .navigationTitle("AIMeter")
            .windowGlassBackground()
            .titleLeftOutOfToolbar()
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    MeterRefreshButton(monitor: monitor)
                    Toggle(isOn: $monitor.isWidgetPinned) {
                        Label("最前面に固定", systemImage: monitor.isWidgetPinned ? "pin.fill" : "pin")
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help(monitor.isWidgetPinned ? "最前面固定中 (クリックで解除)" : "通常ウィンドウ (クリックで最前面固定)")
                    .accessibilityIdentifier("pin-widget")
                    .accessibilityValue(monitor.isWidgetPinned ? "固定中" : "解除中")
                    MeterSettingsButton()
                        .disabled(monitor.requiresCollectionIntroduction)
                }
            }
    }
}

private extension View {
    /// At the card's width the title pushes the pin and settings buttons into
    /// the toolbar's overflow menu.
    @ViewBuilder
    func titleLeftOutOfToolbar() -> some View {
        if #available(macOS 15.0, *) {
            toolbar(removing: .title)
        } else {
            self
        }
    }
}

private struct MeterRefreshButton: View {
    @ObservedObject var monitor: UsageMonitor

    var body: some View {
        Button {
            Task { await monitor.refresh() }
        } label: {
            ZStack {
                Image(systemName: "arrow.clockwise")
                    .opacity(monitor.isRefreshing ? 0 : 1)
                if monitor.isRefreshing {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 16, height: 16)
        }
        .disabled(monitor.requiresCollectionIntroduction || monitor.isRefreshing)
        .help("今すぐ更新")
        .accessibilityLabel("今すぐ更新")
        .accessibilityValue(monitor.isRefreshing ? "更新中" : "")
        .accessibilityIdentifier("refresh-usage")
    }
}

private struct MeterSettingsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openSettingsWindow(openWindow: openWindow)
        } label: {
            Label("設定を開く", systemImage: "gearshape")
        }
        .labelStyle(.iconOnly)
        .help("設定を開く (⌘,)")
        .accessibilityIdentifier("open-settings")
    }
}

struct AIMeterCardView: View {
    @ObservedObject var monitor: UsageMonitor
    var isMenuBar: Bool = false
    @Environment(\.openWindow) private var openWindow

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var highlightedMenuBarPeriod: LimitPeriod? {
        LimitPeriod(rawValue: monitor.menuBarPeriodMode)
    }

    private var visibleCustomSubscriptions: [CustomSubscriptionConfig] {
        monitor.customSubscriptions.filter(\.isEnabled)
    }

    var totalVisibleProvidersCount: Int {
        (monitor.showOpenAISection ? 1 : 0) + (monitor.showGeminiSection ? 1 : 0)
            + (monitor.showAntigravitySection ? 1 : 0) + visibleCustomSubscriptions.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isMenuBar {
                HStack {
                    Text("AIMeter")
                        .font(.headline)
                    Spacer()
                    MeterRefreshButton(monitor: monitor)
                    MeterSettingsButton()
                        .disabled(monitor.requiresCollectionIntroduction)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Divider()
            }

            if monitor.requiresCollectionIntroduction {
                CollectionIntroductionView(monitor: monitor)
            } else {
                // Provider Sections
                if totalVisibleProvidersCount == 0 {
                    ContentUnavailableView {
                        Label("表示するAIがありません", systemImage: "slider.horizontal.3")
                    } description: {
                        Text("「サービス連携」でAIをオンにしてください。")
                    } actions: {
                        Button("設定を開く") {
                            openSettingsWindow(openWindow: openWindow)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                } else {
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        // A monitor refresh may be newer than the last timeline tick.
                        CharacterSummaryView(highlight: monitor.characterHighlight())
                    }

                    UsageDisplayModePicker(isDetailedView: $monitor.isDetailedView)

                    ViewThatFits(in: .vertical) {
                        providerSectionsStack
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView {
                            providerSectionsStack
                                .padding(.trailing, 2)
                        }
                        // The window sizes itself to its content; without a floor it
                        // keeps the introduction's height and hides the meters.
                        .frame(minHeight: isMenuBar ? nil : 260)
                    }
                    .frame(maxHeight: isMenuBar ? 300 : 420, alignment: .top)
                }

                if let error = monitor.collectionError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach([monitor.showOpenAISection ? monitor.openaiAPIError : nil,
                         monitor.showGeminiSection ? monitor.geminiAPIError : nil].compactMap { $0 }, id: \.self) { error in
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let error = monitor.widgetSharingError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                // Quiet Control Center Style Footer
                HStack {
                    Group {
                        if let date = monitor.lastUpdated {
                            Text("\(Self.timeFormatter.string(from: date))時点\(monitor.needsUpdate() ? " ・ 要更新" : "")")
                        } else {
                            Text("データ未取得")
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.top, 2)
            }

            if isMenuBar {
                Divider()
                menuBarFooterButtons
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(width: 348)
        .background(
            Group {
                if !isMenuBar {
                    DesktopWidgetWindowAccessor(
                        allowBackgroundDrag: true,
                        isPinned: monitor.isWidgetPinned,
                        onVisibilityChange: { visible in
                            if monitor.isDesktopWidgetOpen != visible {
                                monitor.isDesktopWidgetOpen = visible
                            }
                        }
                    )
                }
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let win = note.object as? NSWindow, isDesktopWidgetWindow(win) {
                monitor.isDesktopWidgetOpen = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showDesktopWidgetRequest)) { _ in
            openOrRestoreDesktopWidgetWindow(monitor: monitor) { id in
                openWindow(id: id)
            }
        }
        .onOpenURL { _ in
            openOrRestoreDesktopWidgetWindow(monitor: monitor) { id in
                openWindow(id: id)
            }
        }
        .background(
            Group {
                Button("") {
                    openSettingsWindow(openWindow: openWindow)
                }
                .keyboardShortcut(",", modifiers: .command)
                .opacity(0)

                if !isMenuBar {
                    // メイン画面での ⌘W / ESC: ウィジェットを閉じる
                    Button("") {
                        closeDesktopWidgetWindow(monitor: monitor)
                    }
                    .keyboardShortcut("w", modifiers: .command)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)

                    // ⌘M: ウィジェットを最小化
                    Button("") {
                        miniaturizeDesktopWidgetWindow(monitor: monitor)
                    }
                    .keyboardShortcut("m", modifiers: .command)
                    .opacity(0)
                }
            }
        )
    }

    private var menuBarFooterButtons: some View {
        HStack(spacing: 8) {
            Button(monitor.isDesktopWidgetOpen ? "ウィジェットを非表示" : "ウィジェットを表示") {
                if monitor.isDesktopWidgetOpen {
                    closeDesktopWidgetWindow(monitor: monitor)
                } else {
                    openOrRestoreDesktopWidgetWindow(monitor: monitor) { id in
                        openWindow(id: id)
                    }
                }
            }
            .accessibilityValue(monitor.isDesktopWidgetOpen ? "表示中" : "非表示")

            Spacer()

            Button("終了") {
                NSApplication.shared.terminate(nil)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    #if AIMETER_APP_STORE
    private func openSources(_ serviceID: String) {
        monitor.requestedSourceServiceID = serviceID
        openSettingsWindow(openWindow: openWindow)
    }
    #endif

    @ViewBuilder
    private var providerSectionsStack: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if AIMETER_APP_STORE
            if monitor.showOpenAISection { StoreStatusCard(monitor: monitor, serviceID: "openai", title: "OpenAI", chooseSource: { openSources("openai") }) }
            if monitor.showGeminiSection { StoreStatusCard(monitor: monitor, serviceID: "gemini", title: "Gemini", chooseSource: { openSources("gemini") }) }
            ForEach(visibleCustomSubscriptions) { sub in
                StoreStatusCard(monitor: monitor, serviceID: sub.id, title: sub.name, chooseSource: { openSources(sub.id) })
            }
            #endif

            ForEach(ProviderUsageSection.availableFirst(providerSections), id: \.serviceID) { $0 }
        }
    }

    private var providerSections: [ProviderUsageSection] {
        var sections: [ProviderUsageSection] = []

        if monitor.showOpenAISection {
            sections.append(ProviderUsageSection(
                title: "OpenAI",
                subtitle: monitor.openaiStatus,
                usedCostUSD: monitor.openaiCostUSD,
                budgetUSD: monitor.openaiBudgetUSD,
                metrics: monitor.openaiMetrics,
                highlightedPeriod: highlightedMenuBarPeriod,
                unit: "tokens",
                isDetailed: monitor.isDetailedView,
                showUsageAmounts: monitor.showUsageAmounts,
                iconName: "brain.head.profile",
                serviceID: "openai",
                isPartial: monitor.incompleteProviderIds.contains("openai"),
                isAwaitingFirstCollection: monitor.isAwaitingFirstCollection,
                hasPreviousValues: monitor.hasUsageSnapshot
            ))
        }

        if monitor.showGeminiSection {
            sections.append(ProviderUsageSection(
                title: "Gemini",
                subtitle: monitor.geminiStatus,
                usedCostUSD: monitor.geminiCostUSD,
                budgetUSD: monitor.geminiBudgetUSD,
                metrics: monitor.geminiMetrics,
                highlightedPeriod: highlightedMenuBarPeriod,
                unit: "tokens",
                isDetailed: monitor.isDetailedView,
                showUsageAmounts: monitor.showUsageAmounts,
                iconName: "sparkle",
                serviceID: "gemini",
                isPartial: monitor.incompleteProviderIds.contains("gemini"),
                isAwaitingFirstCollection: monitor.isAwaitingFirstCollection,
                hasPreviousValues: monitor.hasUsageSnapshot
            ))
        }

        if monitor.showAntigravitySection {
            sections.append(ProviderUsageSection(
                title: "Antigravity", subtitle: monitor.antigravityStatus,
                usedCostUSD: 0, budgetUSD: 0, metrics: monitor.antigravityMetrics,
                highlightedPeriod: nil, unit: "", isDetailed: monitor.isDetailedView,
                showUsageAmounts: false, iconName: "sparkles", serviceID: "antigravity"
            ))
        }

        for sub in visibleCustomSubscriptions {
            let baseKey = sub.id.split(separator: "_").first.map(String.init) ?? sub.id
            let liveStatus = monitor.customProviderLiveUsage[sub.id]?.status ?? monitor.customProviderLiveUsage[baseKey]?.status
            sections.append(ProviderUsageSection(
                title: sub.name,
                subtitle: liveStatus ?? sub.statusNote,
                usedCostUSD: monitor.effectiveCostUSD(for: sub),
                budgetUSD: sub.budgetUSD,
                metrics: monitor.metrics(for: sub),
                highlightedPeriod: highlightedMenuBarPeriod,
                unit: providerUnit(for: sub.id),
                isDetailed: monitor.isDetailedView,
                showUsageAmounts: monitor.showUsageAmounts,
                iconName: sub.iconName,
                serviceID: sub.id,
                isPartial: monitor.incompleteProviderIds.contains(baseKey),
                isAwaitingFirstCollection: monitor.isAwaitingFirstCollection,
                hasPreviousValues: monitor.hasUsageSnapshot
            ))
        }
        return sections
    }
}

#if AIMETER_APP_STORE
/// Explains a service that has no value, a partial one, or reference values.
struct StoreStatusCard: View {
    @ObservedObject var monitor: UsageMonitor
    let serviceID: String
    var title: String?
    /// Shown by the main screen to lead to the source selection.
    var chooseSource: (() -> Void)?
    /// The settings screen confirms a successful read; the meters speak for themselves.
    var confirmsSuccess = false

    private var baseID: String { LocalUsageCollector.baseProviderID(serviceID) }

    var body: some View {
        let report = monitor.storeBoard.reports[baseID]
        let connected = StoreSourceCatalog.connectedService(id: baseID) != nil
        let problem = connected ? (report.map(\.message) ?? "まだ読み取っていません。")
            : "Mac App Store版はこのサービスの収集に対応していません。"
        let message = problem ?? (confirmsSuccess ? "読み取りました。" : nil)
        let needsSource = report?.state == .notSelected || report?.state == .needsReselection
        let references = report?.references ?? []
        if message != nil || !references.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if let title { Text(title).font(.subheadline.weight(.semibold)) }
                if let message { Text(message) }
                if monitor.showUsageAmounts {
                    ForEach(references, id: \.label) { Text("\($0.label): \($0.amount)") }
                } else if !references.isEmpty {
                    Text("参考値は「一般 → トークン量・利用回数を表示」をオンにすると表示します。")
                }
                if needsSource, let chooseSource {
                    Button("読み取り先を選ぶ…", action: chooseSource)
                        .controlSize(.small)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }
}
#endif
