import SwiftUI
import AIMeterCore

// MARK: - Formatting Helpers

func gaugeColor(for remainingRatio: Double) -> Color {
    if remainingRatio < 0.15 {
        return .red
    } else if remainingRatio < 0.35 {
        return .orange
    } else {
        return Color.primary.opacity(0.68)
    }
}

func percentageTextColor(for remainingRatio: Double) -> Color {
    if remainingRatio < 0.15 {
        return .red
    } else if remainingRatio < 0.35 {
        return .orange
    } else {
        return .primary
    }
}

func gaugeWarningSymbol(for remainingRatio: Double) -> String? {
    if remainingRatio < 0.15 {
        return "exclamationmark.octagon.fill"
    } else if remainingRatio < 0.35 {
        return "exclamationmark.triangle.fill"
    } else {
        return nil
    }
}

/// The word shown beside the warning symbol, so color is never the only cue.
func gaugeWarningWord(for remainingRatio: Double) -> String? {
    if remainingRatio < 0.15 { return "残りわずか" }
    if remainingRatio < 0.35 { return "注意" }
    return nil
}

// MARK: - Single Period Limit Row View (macOS Tahoe Liquid Glass Design)
struct PeriodLimitRowView: View {
    let metric: PeriodUsageMetric
    let isHighlighted: Bool
    var unit: String = "tokens"
    var accent: Color = .accentColor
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
        let stage = gaugeWarningWord(for: metric.remainingRatio).map { "、\($0)" } ?? ""
        let percentage = "\(prefix)残り \(metric.remainingPercent)パーセント\(stage)"
        guard showUsageAmounts && metric.hasTokenAllowance else { return percentage }
        return "\(percentage)、残量の目安 \(formatCompactUsage(metric.remainingTokens, unit: unit)) \(unit)"
    }

    var body: some View {
        let ratio = metric.remainingRatio
        let pct = metric.remainingPercent
        let usageText = metric.isValid ? formatCompactUsage(metric.remainingTokens, unit: unit) : "数値エラー"

        HStack(spacing: 8) {
            // 1. Period Label
            Text(metric.displayLabel)
                .font(.caption.weight(isHighlighted ? .semibold : .regular))
                .foregroundStyle(isHighlighted ? .primary : .secondary)
                .frame(width: metric.isQuotaOnly ? 128 : 38, alignment: .leading)
                .lineLimit(2)
                .help(metric.displayLabel)

            // 2. Native remaining-capacity gauge
            if metric.isRemainingAvailable {
                RemainingQuotaGauge(ratio: ratio)

                if let symbol = gaugeWarningSymbol(for: ratio), let word = gaugeWarningWord(for: ratio) {
                    HStack(spacing: 2) {
                        Image(systemName: symbol)
                            .foregroundStyle(percentageTextColor(for: ratio))
                        Text(word)
                    }
                    .font(.caption2.weight(.semibold))
                    .fixedSize()
                }

                // Optional amount; percentages remain the default presentation.
                if showUsageAmounts && metric.hasTokenAllowance {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("約 \(usageText)")
                        Text(unit == "tokens" ? "トークン" : unit)
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 76, alignment: .trailing)
                        .help("残量の目安: \(usageText) \(unit)")
                }
            } else if metric.isValid {
                Spacer(minLength: 0)
                if showUsageAmounts && !metric.isQuotaOnly {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("推定使用量")
                            .font(.system(size: 9))
                        Text("\(formatCompactUsage(metric.usedTokens, unit: unit)) \(unit == "tokens" ? "トークン" : unit)")
                            .font(.caption.monospacedDigit())
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            } else {
                Text("数値エラー")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            // 4. Remaining Percentage
            Text(metric.isValid ? metric.remainingSource.percentText(pct) : "—")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(metric.isRemainingAvailable ? percentageTextColor(for: ratio) : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 46, alignment: .trailing)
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

    private var accent: Color {
        providerAccentColor(for: title)
    }

    private var resolvedIconName: String {
        if let iconName, !iconName.isEmpty {
            return iconName
        }
        return providerIconName(for: title)
    }

    var body: some View {
        if displayedMetrics.isEmpty {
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
                        notice("一部のログを集計できず、値は部分的です", color: .orange)
                    }
                    if !isAwaitingFirstCollection || hasPreviousValues {
                        VStack(spacing: 3) {
                            ForEach(displayedMetrics) { metric in
                                PeriodLimitRowView(
                                    metric: metric,
                                    isHighlighted: highlightedPeriod == metric.period && selectedFilter == nil,
                                    unit: unit,
                                    accent: accent,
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
                Text("Antigravityが返す利用枠の残り割合です。トークン数や設定上限からの推計ではありません。取得できない枠は未取得とし、リセット予定を過ぎた値は再取得まで表示しません。")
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
                Text("『約』の残り％は設定した上限から算出した目安です。サービスから取得した公式残量ではありません。")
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
                Text("取得した利用量のAPI料金相当額です。契約料金や実際の請求額を示すものではありません。")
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
