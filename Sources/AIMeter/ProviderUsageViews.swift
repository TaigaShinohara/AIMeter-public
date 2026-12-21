import SwiftUI
import AIMeterCore

// MARK: - Single Period Limit Row View (macOS Tahoe Liquid Glass Design)
struct PeriodLimitRowView: View {
    let metric: PeriodUsageMetric
    let isHighlighted: Bool
    var reserveWarningSpace = false
    var unit: String = "tokens"
    var showUsageAmounts: Bool = false

    var accessibilityUsageValue: String {
        guard metric.isValid else { return "数値エラー" }
        guard metric.isRemainingAvailable else {
            let status = "公式残量は未取得"
            return showUsageAmounts && !metric.isQuotaOnly
                ? "\(status)、推定使用量 \(formatCompactUsage(metric.usedTokens, unit: unit)) \(unit)"
                : status
        }
        let prefix = metric.remainingSource == .configuredLimit ? "設定上限からの目安、" : ""
        let stage = QuotaWarning(ratio: metric.remainingRatio).map { "、\($0.word)" } ?? ""
        let percentage = "\(prefix)残り \(metric.remainingPercent)パーセント\(stage)"
        guard showUsageAmounts && metric.hasTokenAllowance else { return percentage }
        return "\(percentage)、残量の目安 \(formatCompactUsage(metric.remainingTokens, unit: unit)) \(unit)"
    }

    var body: some View {
        let ratio = metric.remainingRatio
        let pct = metric.remainingPercent
        let warning = metric.isRemainingAvailable ? QuotaWarning(ratio: ratio) : nil
        let unitLabel = unit == "tokens" ? "トークン" : unit

        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 6) {
                Text(metric.displayLabel)
                    .font(.caption.weight(isHighlighted ? .semibold : .regular))
                    .foregroundStyle(isHighlighted ? .primary : .secondary)
                    .frame(width: metric.isQuotaOnly ? 128 : 38, alignment: .leading)
                    .lineLimit(2)
                    .help(metric.displayLabel)

                if metric.isRemainingAvailable {
                    RemainingQuotaGauge(ratio: ratio)
                    // Reserve the same space for every row, even without a warning.
                    if let warning {
                        HStack(spacing: 2) {
                            Image(systemName: warning.symbol).foregroundStyle(warning.color)
                            Text(warning.shortWord)
                        }
                        .font(.caption.weight(.semibold))
                        .fixedSize()
                        .frame(width: 50, alignment: .trailing)
                    } else if reserveWarningSpace {
                        Color.clear.frame(width: 50, height: 1)
                    }
                } else if metric.isValid {
                    Spacer(minLength: 0)
                    if showUsageAmounts && !metric.isQuotaOnly {
                        Text("推定使用量 \(formatCompactUsage(metric.usedTokens, unit: unit)) \(unitLabel)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("数値エラー")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                Text(metric.isValid ? metric.remainingSource.percentText(pct) : "—")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(metric.isRemainingAvailable ? (warning?.color ?? Color.primary) : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 46, alignment: .trailing)
            }

            if showUsageAmounts && metric.isRemainingAvailable && metric.hasTokenAllowance {
                Text("残り 約\(formatCompactUsage(metric.remainingTokens, unit: unit)) \(unitLabel)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.displayLabel)制限")
        .accessibilityValue(accessibilityUsageValue)
    }
}

// MARK: - Provider Section View (macOS Control Center Liquid Glass Module Style)
struct ProviderUsageSection: View {
    let title: String
    let subtitle: String
    let usedCostUSD: Double
    let budgetUSD: Double
    let metrics: [PeriodUsageMetric]
    var selectedFilter: LimitPeriod? = nil
    let highlightedPeriod: LimitPeriod?
    var unit: String = "tokens"
    var isDetailed: Bool = true
    var showUsageAmounts: Bool = false
    var iconName: String? = nil
    var serviceID: String = ""
    var isPartial: Bool = false
    /// True until this launch has finished its first collection.
    var isAwaitingFirstCollection: Bool = false
    var hasPreviousValues: Bool = true

    @State private var isShowingDetails: Bool = false

    var hasAvailableRemaining: Bool {
        // Rows stay hidden until there is something to show on first launch.
        (!isAwaitingFirstCollection || hasPreviousValues) && displayedMetrics.contains(where: \.isRemainingAvailable)
    }

    /// Services with a remaining value come first; otherwise the given order is kept.
    static func availableFirst(_ sections: [ProviderUsageSection]) -> [ProviderUsageSection] {
        sections.filter(\.hasAvailableRemaining) + sections.filter { !$0.hasAvailableRemaining }
    }

    var displayedMetrics: [PeriodUsageMetric] {
        let selected = selectedMetrics
        return selected.filter(\.isRemainingAvailable) + selected.filter { !$0.isRemainingAvailable }
    }

    private var selectedMetrics: [PeriodUsageMetric] {
        if let filter = selectedFilter {
            return metrics.filter { $0.period == filter }
        }
        if isDetailed || metrics.contains(where: \.isQuotaOnly) {
            return metrics
        }
        // Progressive Disclosure (Summary mode): Show bottleneck + monthly
        guard !metrics.isEmpty else { return [] }
        if let bottleneck = metrics.filter(\.isRemainingAvailable).min(by: { $0.remainingRatio < $1.remainingRatio }) {
            let monthly = metrics.first(where: { $0.period == .monthly })
            if let monthly, monthly.period != bottleneck.period {
                return [bottleneck, monthly]
            }
            return [bottleneck]
        }
        return metrics
    }

    private var resolvedIconName: String {
        if let iconName, !iconName.isEmpty {
            return iconName
        }
        return providerIconName(for: title)
    }

    var body: some View {
        let rows = displayedMetrics
        let hasWarning = rows.contains { $0.isRemainingAvailable && QuotaWarning(ratio: $0.remainingRatio) != nil }
        if rows.isEmpty {
            EmptyView()
        } else {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    providerHeader
                    if metrics.allSatisfy(\.isQuotaOnly), !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if isAwaitingFirstCollection {
                        notice(hasPreviousValues ? "前回の値です。集計中…" : "最初の集計中…", color: .secondary)
                    } else if isPartial {
                        notice("一部のログが集計に含まれていません", color: .orange)
                    }
                    if !isAwaitingFirstCollection || hasPreviousValues {
                        VStack(spacing: 3) {
                            ForEach(rows) { metric in
                                PeriodLimitRowView(
                                    metric: metric,
                                    isHighlighted: highlightedPeriod == metric.period && selectedFilter == nil,
                                    reserveWarningSpace: hasWarning,
                                    unit: unit,
                                    showUsageAmounts: showUsageAmounts
                                )
                            }
                        }
                        .opacity(isAwaitingFirstCollection ? 0.5 : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func notice(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var providerHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(spacing: 5) {
                ServiceIcon(serviceID: serviceID, fallbackSystemName: resolvedIconName)

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            Button {
                isShowingDetails.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .controlSize(.mini)
            .help("\(title)のデータ元・参考額・リセット日時")
            .accessibilityLabel("\(title)の利用詳細")
            .popover(isPresented: $isShowingDetails) {
                usageDetails
            }

            Text("残り")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }

    private var usageDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(title)の利用詳細")
                .font(.headline)

            if metrics.allSatisfy(\.isQuotaOnly) {
                Text("Antigravityの公式残量です。取得できない枠は「未取得」と表示します。リセット予定を過ぎた値は再取得まで表示しません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if serviceID != "gemini" && metrics.contains(where: \.requiresOfficialQuota) {
                Text("上限が初期値のままの期間と、使用量がない期間は、残り％を表示しません。「設定」の「制限」で上限を入力すると目安を表示します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if metrics.contains(where: \.requiresOfficialQuota) {
                #if AIMETER_APP_STORE
                Text("公式残量は未取得です。ローカルログの使用量を、公式の残り％に換算していません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #else
                Text("公式残量は未取得です。ローカルログやGCPの使用量を、公式の残り％に換算していません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("推定使用量には、キャッシュの重み付けや本文の文字数からの推計が含まれます。契約の消費量・残量とは一致しません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
            } else if metrics.contains(where: { $0.remainingSource == .configuredLimit }) {
                Text("「約」は設定した上限からの目安です。公式残量とは異なります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !subtitle.isEmpty {
                LabeledContent("データ元・プランの補足", value: subtitle)
                    .font(.caption)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("データ元・プランの補足")
                    .accessibilityValue(subtitle)
                if title == "OpenAI" {
                    Text("ログ内のプラン識別子やデータの取得元です。識別子は契約プラン名と異なる場合があります。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if usedCostUSD > 0 {
                LabeledContent("API換算額（参考）", value: String(format: "$%.2f", usedCostUSD))
                    .font(.caption.monospacedDigit())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("API換算額、参考")
                    .accessibilityValue(String(format: "%.2f米ドル", usedCostUSD))
                Text("API料金に換算した参考額です。実際の請求額とは異なります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let resetMetrics = metrics.filter { formatResetTimestamp($0.resetTimestamp) != nil }
            if !resetMetrics.isEmpty {
                Divider()
                ForEach(resetMetrics) { metric in
                    if let reset = formatResetTimestamp(metric.resetTimestamp) {
                        LabeledContent("\(metric.displayLabel)枠のリセット", value: reset)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(metric.displayLabel)枠のリセット")
                            .accessibilityValue(reset)
                    }
                }
            }

            ForEach(metrics.filter { $0.resetDescription != nil }) { metric in
                if let description = metric.resetDescription {
                    Text("\(metric.displayLabel)：\(description)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 310)
    }
}
