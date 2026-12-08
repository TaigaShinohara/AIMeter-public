import SwiftUI
import WidgetKit
import AIMeterCore

/// The production content is also rendered by the layout tests. WidgetKit owns
/// the outer margins; this view adds only spacing between related information.
public struct AIMeterWidgetContent: View {
    public let snapshot: AIMeterWidgetSnapshot
    public let family: WidgetFamily

    public let date: Date

    public init(snapshot: AIMeterWidgetSnapshot, family: WidgetFamily, date: Date = Date()) {
        self.snapshot = snapshot
        self.family = family
        self.date = date
    }

    private var hiddenCount: Int {
        guard snapshot.hasData else { return 0 }
        let shown = family == .systemSmall ? 1 : family == .systemMedium ? snapshot.topServices.count : 6
        return max(0, snapshot.allServices.count - shown)
    }

    public var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 4) {
                WidgetHeader(snapshot: snapshot, small: family == .systemSmall,
                             date: date, hiddenCount: hiddenCount)
                if !snapshot.hasData || snapshot.allServices.isEmpty {
                    WidgetEmptyContent(hasData: snapshot.hasData)
                } else if family == .systemSmall {
                    if let item = snapshot.mostCriticalService ?? snapshot.allServices.first {
                        SmallServiceContent(item: item, showAmounts: snapshot.showUsageAmounts)
                    }
                } else {
                    let large = family != .systemMedium
                    let items = large ? Array(snapshot.allServices.prefix(6)) : snapshot.topServices
                    let nameWidth = min(large ? 118 : 106, geometry.size.width * 0.36)
                    VStack(spacing: 2) {
                        ForEach(items) { item in
                            ServiceRow(item: item, showAmounts: snapshot.showUsageAmounts,
                                       large: large, nameWidth: nameWidth)
                        }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .widgetLayoutFrame("content")
        }
        .coordinateSpace(name: "AIMeterWidgetContent")
    }
}

/// Shared by the production and QA extensions, including the native background.
/// Deep links belong to each extension's wrapper, outside this shared surface.
public struct AIMeterWidgetSurface: View {
    public let snapshot: AIMeterWidgetSnapshot
    public let family: WidgetFamily

    public let date: Date

    public init(snapshot: AIMeterWidgetSnapshot, family: WidgetFamily, date: Date = Date()) {
        self.snapshot = snapshot
        self.family = family
        self.date = date
    }

    public var body: some View {
        AIMeterWidgetContent(snapshot: snapshot, family: family, date: date)
            .containerBackground(.ultraThinMaterial, for: .widget)
    }
}

/// "12:34時点", with the day when the reading is not from today.
func widgetAsOfText(_ updatedAt: Date, now: Date, calendar: Calendar = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = calendar.isDate(updatedAt, inSameDayAs: now) ? "H:mm" : "M/d H:mm"
    return "\(formatter.string(from: updatedAt))時点"
}

private struct WidgetHeader: View {
    let snapshot: AIMeterWidgetSnapshot
    let small: Bool
    let date: Date
    let hiddenCount: Int

    private var title: String {
        let others = hiddenCount > 0 ? "他\(hiddenCount)件" : nil
        if small {
            return others ?? (snapshot.isStale(at: date) ? "" : "AIMeter")
        }
        return (["AIMeter · 残り枠"] + [others].compactMap { $0 }).joined(separator: " · ")
    }

    var body: some View {
        let stale = snapshot.isStale(at: date)
        let asOf = snapshot.updatedAt.map { widgetAsOfText($0, now: date) }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if stale {
                HStack(spacing: 2) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(small ? "要更新" : (["要更新", asOf].compactMap { $0 }.joined(separator: " ")))
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("要更新。\(asOf ?? "取得時刻不明")の値を表示しています")
            }
            if let asOf, !stale || small {
                Text(small && stale ? String(asOf.dropLast(2)) : asOf)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .widgetLayoutFrame("header")
    }
}

private struct SmallServiceContent: View {
    let item: WidgetServiceItem
    let showAmounts: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                ServiceIcon(serviceID: item.id, fallbackSystemName: item.iconName, size: 16)
                    .fixedSize()
                Text(item.shortName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .widgetLayoutFrame("name:\(item.id)")
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            Text(item.periodLabel)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .widgetLayoutFrame("period:\(item.id)")
            if item.isRemainingAvailable {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(item.remainingSource.percentText(item.remainingPercent))
                        // The widest value, 約100%, must leave room for 残り
                        // within the small widget's 128 pt content width.
                        .font(.system(size: 24, weight: .semibold).monospacedDigit())
                        .foregroundStyle(percentColor(item.remainingPercent))
                        .fixedSize()
                        .widgetLayoutFrame("primary.percent:\(item.id)")
                    Group {
                        if let stage = WidgetStage(percent: item.remainingPercent) {
                            HStack(spacing: 2) {
                                Image(systemName: stage.symbol).foregroundStyle(percentColor(item.remainingPercent))
                                Text(stage.shortWord)
                            }
                        } else {
                            Text("残り").foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 11))
                    .fixedSize()
                    .widgetLayoutFrame("primary.label:\(item.id)")
                }
                .widgetLayoutFrame("primary:\(item.id)")
                WidgetRemainingBar(item: item)
            } else {
                Text("公式残量 未取得")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .widgetLayoutFrame("primary:\(item.id)")
            }
            if let usage = WidgetRowText(item: item, showAmounts: showAmounts).usage {
                Text(usage)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .widgetLayoutFrame("usage:\(item.id)")
            }
            if item.isRemainingAvailable, let reset = item.remainingResetText() {
                Text("リセット：\(reset)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .widgetLayoutFrame("reset:\(item.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetLayoutFrame("row:\(item.id)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WidgetRowText(item: item, showAmounts: showAmounts).accessibilityLabel)
    }
}

/// Two aligned lines keep all three medium rows readable with amounts enabled.
/// Large rows put the reset under the period in the name column so all six
/// services fit within WidgetKit's native content area.
private struct ServiceRow: View {
    let item: WidgetServiceItem
    let showAmounts: Bool
    let large: Bool
    let nameWidth: CGFloat

    var body: some View {
        let text = WidgetRowText(item: item, showAmounts: showAmounts, showReset: large)
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .top, spacing: 7) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        ServiceIcon(serviceID: item.id, fallbackSystemName: item.iconName, size: 16)
                        Text(large ? item.name : item.shortName)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    Text(item.periodLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .widgetLayoutFrame("period:\(item.id)")
                    if large, item.isRemainingAvailable, let reset = item.remainingResetText() {
                        Text("リセット：\(reset.hasPrefix("あと") ? String(reset.dropFirst(2)) : reset)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .widgetLayoutFrame("reset:\(item.id)")
                    }
                }
                .frame(width: nameWidth, alignment: .leading)

                VStack(alignment: .trailing, spacing: 0) {
                    if item.isRemainingAvailable {
                        HStack(spacing: 7) {
                            WidgetRemainingBar(item: item)
                            // A fixed slot keeps every row's bar the same width.
                            HStack(spacing: 2) {
                                if let stage = WidgetStage(percent: item.remainingPercent) {
                                    Image(systemName: stage.symbol).foregroundStyle(percentColor(item.remainingPercent))
                                    Text(stage.shortWord)
                                }
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .fixedSize()
                            .frame(width: 50, alignment: .trailing)
                            Text(item.remainingSource.percentText(item.remainingPercent))
                                .font(.system(size: 18, weight: .semibold).monospacedDigit())
                                .foregroundStyle(percentColor(item.remainingPercent))
                                .fixedSize()
                                .frame(width: 66, alignment: .trailing)
                                .widgetLayoutFrame("primary:\(item.id)")
                        }
                    } else {
                        Text("公式残量 未取得")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .frame(maxWidth: .infinity, minHeight: 22, alignment: .trailing)
                            .widgetLayoutFrame("primary:\(item.id)")
                    }
                    if let usage = text.usage {
                        Text(usage)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .widgetLayoutFrame("usage:\(item.id)")
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .widgetLayoutFrame("row:\(item.id)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.accessibilityLabel)
    }
}

struct WidgetRowText {
    let item: WidgetServiceItem
    let showAmounts: Bool
    var showReset: Bool = true

    var usage: String? {
        guard showAmounts, !item.isQuotaOnly else { return nil }
        return item.isRemainingAvailable && !item.limitDisplay.isEmpty
            ? "\(item.usedDisplay)/\(item.limitDisplay) \(item.unit)"
            : "推定使用量 \(item.usedDisplay) \(item.unit)"
    }

    var accessibilityLabel: String {
        let value: String
        if item.isRemainingAvailable {
            let source = item.remainingSource == .official ? "公式残量" : "設定上限からの目安"
            let stage = WidgetStage(percent: item.remainingPercent).map { "、\($0.word)" } ?? ""
            value = "\(source)、残り\(item.remainingPercent)パーセント\(stage)"
        } else {
            value = "公式残量 未取得"
        }
        var parts = [item.name, item.periodLabel, value]
        if let usage {
            parts.append(item.isRemainingAvailable && !item.limitDisplay.isEmpty
                ? "利用量 \(item.usedDisplay)、上限 \(item.limitDisplay) \(item.unit)"
                : usage)
        }
        if showReset, item.isRemainingAvailable, let reset = item.remainingResetText() {
            parts.append("リセット：\(reset)")
        }
        return parts.joined(separator: "、")
    }
}

private struct WidgetRemainingBar: View {
    let item: WidgetServiceItem

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                    .widgetLayoutFrame("bar.track:\(item.id)")
                Capsule().fill(barColor(item.remainingPercent))
                    .frame(width: remainingFillWidth(ratio: item.remainingRatio, width: geometry.size.width))
                    .widgetLayoutFrame("bar.fill:\(item.id)")
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

func remainingFillWidth(ratio: Double, width: CGFloat) -> CGFloat {
    guard ratio.isFinite, width.isFinite else { return 0 }
    return max(0, width) * CGFloat(min(max(ratio, 0), 1))
}

/// Symbol and word accompany the warning colors.
struct WidgetStage {
    let symbol: String
    let word: String
    let shortWord: String

    init?(percent: Int) {
        if percent <= 15 {
            (symbol, word, shortWord) = ("exclamationmark.octagon.fill", "残りわずか", "わずか")
        } else if percent <= 35 {
            (symbol, word, shortWord) = ("exclamationmark.triangle.fill", "注意", "注意")
        } else {
            return nil
        }
    }
}

private func percentColor(_ percent: Int) -> Color {
    percent <= 15 ? .red : percent <= 35 ? .orange : .primary
}

private func barColor(_ percent: Int) -> Color {
    percent <= 15 ? .red : percent <= 35 ? .orange : .primary.opacity(0.68)
}

private struct WidgetEmptyContent: View {
    let hasData: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer(minLength: 0)
            Text(hasData ? "表示するサービスがありません" : "データ未取得")
                .font(.system(size: 12, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(hasData ? "AIMeterの設定でサービスを有効にしてください" : "AIMeterを開いて確認してください")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// Frames of the real views allow tests to detect overflow and compare axes.
struct WidgetLayoutFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

private extension View {
    func widgetLayoutFrame(_ key: String) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: WidgetLayoutFramesKey.self,
                                   value: [key: geometry.frame(in: .named("AIMeterWidgetContent"))])
        })
    }
}
