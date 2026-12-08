import Foundation
import AIMeterCore

/// The single display-state vocabulary shared by the Store app body and the
/// widget (docs/STORE_CONNECTION_DESIGN.md, 「提案する表示状態」). UI code
/// switches on this state alone; collector result types never reach it.
///
/// The state carries no value by itself. `valueTreatment` states whether a
/// value may accompany the state and in which frame, so a state that must
/// not show a number cannot acquire one by accident. In particular, the
/// only state whose zero is a measured zero is `measuredComplete`: an
/// empty target, an unparseable target, and a wrong target never reach it.
enum StoreDisplayState: Equatable {
    /// 未選択: the input has not been selected.
    case notSelected
    /// 未取得: access is granted, but nothing has been collected under the
    /// current permission set yet.
    case notCollected
    /// 取得中: a collection is in flight. A previous success may be shown
    /// only when explicitly marked as an old value.
    case collecting
    /// 実測（完全）: identity verified, and the scan and parse completed.
    /// A zero count in this state is a measured zero.
    case measuredComplete
    /// 実測（部分）: values were aggregated while some inputs or records
    /// were missing. What is missing must be named alongside the values.
    case measuredPartial
    /// 推定を含む: measured and estimated values are mixed, or the values
    /// are estimates only. Shown as an approximation (目安), never added
    /// to confirmed values.
    case includesEstimate
    /// 参考値のみ: values that cannot enter the period totals (for example
    /// totals with no known period). Shown in a separate reference frame
    /// with their nature stated.
    case referenceOnly
    /// データなし: identity verified and the scan completed, but the
    /// target held no data. Never shown as zero.
    case noData
    /// 解析不能: the target was opened but its contents could not be
    /// interpreted. No value is shown.
    case unparseable
    /// 対象違いの疑い: identity verification failed, or the target's
    /// structure is not the expected one. No value is shown.
    case suspectedWrongTarget
    /// 要再選択: the bookmark is stale, the target moved, or access was
    /// lost. No value is shown.
    case needsReselection
    /// 失敗: any other collection failure. A previous result may be shown
    /// only together with its last-success time.
    case failed

    /// How a value may be presented alongside this state.
    enum ValueTreatment: Equatable {
        /// No value is shown in this state.
        case hidden
        /// Shown as a confirmed value; zero is a measured zero.
        case confirmed
        /// Shown as a confirmed value together with what is missing.
        case confirmedPartial
        /// Shown as an approximation, kept apart from confirmed values.
        case estimate
        /// Shown in the separate reference frame, never in period totals.
        case reference
    }

    var valueTreatment: ValueTreatment {
        switch self {
        case .measuredComplete: return .confirmed
        case .measuredPartial: return .confirmedPartial
        case .includesEstimate: return .estimate
        case .referenceOnly: return .reference
        case .notSelected, .notCollected, .collecting, .noData, .unparseable,
             .suspectedWrongTarget, .needsReselection, .failed:
            return .hidden
        }
    }
}

/// Why a collector result has no display state in the first Store release.
/// The classification is fixed by docs/STORE_CONNECTION_DESIGN.md
/// (「推定値・参考値を返すコレクタの扱い」): these values are not given a
/// display state at all, so no code path can present them as measured
/// values, approximations, or reference values by accident.
enum StoreDisplayExclusion: Equatable {
    /// A proxy metric, not usage (Cursor file counts by modification time).
    case proxyMetric
    /// An estimate whose basis is not established for display (Grok Bot
    /// transcript character estimates; the estimated portion of Gemini
    /// brain logs, which the collector does not separate from measured
    /// records, so the brain input's values are excluded as a whole).
    case unestablishedEstimate
    /// A value whose freshness cannot be established (Grok Bot weekly
    /// quota). It is not shown as a remaining allowance.
    case freshnessUnverified
}

/// The outcome of adapting one collector result: either one of the twelve
/// display states, or an explicit exclusion fixed by the classification.
enum StoreDisplayAdaptation: Equatable {
    case state(StoreDisplayState)
    case excluded(StoreDisplayExclusion)
}

/// Pure conversions from selection state, collection state, collector
/// results, and pipeline failures to `StoreDisplayState`. Nothing here
/// reads storage, starts access, or touches the UI; connecting the states
/// to views is a later stage of the connection plan.
enum StoreDisplayAdapter {
    // MARK: - Selection and collection state

    /// Converts one source's permission and collection state. Permission
    /// dominates: an unselected, revoked, or reselection-needed source
    /// never reports a collection outcome.
    static func state(permission: StoreSourceState.Permission,
                      collection: StoreSourceState.Collection) -> StoreDisplayState {
        switch permission {
        case .unselected, .revoked: return .notSelected
        case .reselect: return .needsReselection
        case .granted: break
        }
        switch collection {
        case .notRun: return .notCollected
        case .collecting: return .collecting
        case .success: return .measuredComplete
        case .partial: return .measuredPartial
        case .estimate: return .includesEstimate
        case .reference: return .referenceOnly
        case .noData: return .noData
        case .unparseable: return .unparseable
        case .invalidTarget: return .suspectedWrongTarget
        case .failed: return .failed
        }
    }

    static func state(for source: StoreSourceState.Source) -> StoreDisplayState {
        state(permission: source.permission, collection: source.collection)
    }

    /// Converts the saved-selection inspection. A selection with a recorded
    /// identity is granted but not yet collected under it; a selection
    /// without one, a stale bookmark, or an unresolvable bookmark is
    /// reported as needing reselection and is never trusted implicitly.
    static func state(selection: StoreBookmarkStore.SelectionStatus) -> StoreDisplayState {
        switch selection {
        case .unselected: return .notSelected
        case .saved: return .notCollected
        case .needsReselection: return .needsReselection
        }
    }

    // MARK: - Pipeline failures

    /// Bookmark failures: a missing selection is simply unselected; an
    /// unresolvable bookmark or a denied access start asks for reselection
    /// (docs/APP_STORE_DESIGN.md).
    static func state(bookmarkFailure: StoreBookmarkStore.Failure) -> StoreDisplayState {
        switch bookmarkFailure {
        case .missing: return .notSelected
        case .invalid, .accessDenied: return .needsReselection
        }
    }

    /// Scoped-open failures: an identity mismatch (`changed`) asks for
    /// reselection; a target that is not the selected kind of entry is a
    /// suspected wrong target; the rest are plain failures.
    static func state(directoryFailure: StoreScopedDirectory.Failure) -> StoreDisplayState {
        switch directoryFailure {
        case .changed: return .needsReselection
        case .invalidURL, .invalidDirectory: return .suspectedWrongTarget
        case .openFailed: return .failed
        }
    }

    static func state(fileFailure: StoreScopedFile.Failure) -> StoreDisplayState {
        switch fileFailure {
        case .changed: return .needsReselection
        case .invalidURL, .invalidFile: return .suspectedWrongTarget
        case .openFailed: return .failed
        }
    }

    /// Tree-read failures: an unexpected root or entry means the opened
    /// target is not the structure the collector expects; I/O, limit, and
    /// cancellation outcomes produce no result and are plain failures.
    static func state(treeFailure: StoreSafeFileTree.Failure) -> StoreDisplayState {
        switch treeFailure {
        case .invalidRoot, .invalidEntry: return .suspectedWrongTarget
        case .io, .limit, .cancelled: return .failed
        }
    }

    // MARK: - Codex

    /// `quotaOnly` is a completed scan whose accepted records carried quota
    /// but no usage totals; the outcome is measured, and the payload keeps
    /// usage absent rather than presenting an invented zero.
    static func codex(_ outcome: LocalUsageCollector.StoreCodexOutcome) -> StoreDisplayState {
        switch outcome {
        case .notDetected: return .noData
        case .invalidData: return .unparseable
        case .quotaOnly(_, partial: let partial): return partial ? .measuredPartial : .measuredComplete
        case .partial: return .measuredPartial
        case .complete: return .measuredComplete
        }
    }

    // MARK: - Gemini

    /// Brain logs: token-bearing records are measured. When any included
    /// record used the character-length estimate, the brain input's own
    /// totals cannot be separated into measured and estimated parts, so
    /// the classification excludes the brain input's values as a whole
    /// rather than presenting them as measured or as an approximation.
    ///
    /// These conversions classify each input's state only. The
    /// collector's per-input totals are separated (stage 6), and the
    /// chats input's values are consumed by `StoreGeminiPipeline`.
    static func geminiBrain(_ result: StoreGeminiCollector.Result) -> StoreDisplayAdaptation {
        switch result.brain {
        case .unselected: return .state(.notSelected)
        case .notDetected: return .state(.noData)
        case .invalid: return .state(.unparseable)
        case .partial, .complete:
            if result.brainUsesEstimate { return .excluded(.unestablishedEstimate) }
            return .state(result.brain == .complete ? .measuredComplete : .measuredPartial)
        }
    }

    static func geminiChats(_ result: StoreGeminiCollector.Result) -> StoreDisplayState {
        switch result.chats {
        case .unselected: return .notSelected
        case .notDetected: return .noData
        case .invalid: return .unparseable
        case .partial: return .measuredPartial
        case .complete: return .measuredComplete
        }
    }

    // MARK: - Claude

    static func claudeLogs(_ result: StoreClaudeCollector.Result) -> StoreDisplayState {
        switch result.logs {
        case .unselected: return .notSelected
        case .notDetected: return .noData
        case .invalid: return .unparseable
        case .partial: return .measuredPartial
        case .complete: return .measuredComplete
        }
    }

    /// Project totals have no known period, so a complete projects result
    /// is reference-only and never enters the period totals. An incomplete
    /// result is withheld entirely — the collector returns no totals for
    /// it — and an unavailable one means no settings data contributed a
    /// projects frame at all.
    static func claudeProjects(_ result: StoreClaudeCollector.Result) -> StoreDisplayState {
        switch result.projects {
        case .unavailable: return .notSelected
        case .notDetected: return .noData
        case .incomplete: return .unparseable
        case .complete: return .referenceOnly
        }
    }

    // MARK: - Copilot

    /// Message counts are the measured frame. The collector's state mixes
    /// messages and checkpoints, so a completed scan without any valid
    /// message is data-absent for this frame, not a zero.
    static func copilotMessages(_ result: StoreCopilotCollector.Result) -> StoreDisplayState {
        switch result.state {
        case .unselected: return .notSelected
        case .invalid: return .unparseable
        case .notDetected: return .noData
        case .complete, .partial:
            guard result.messageCounts != nil else { return .noData }
            return result.state == .complete ? .measuredComplete : .measuredPartial
        }
    }

    /// Checkpoints are cumulative values with no proven period start, so
    /// they are reference-only. A checkpoint whose file's latest values
    /// conflict is withheld by the collector; when nothing else remains,
    /// that conflict is unparseable rather than an absence of data.
    static func copilotCheckpoints(_ result: StoreCopilotCollector.Result) -> StoreDisplayState {
        if !result.checkpoints.isEmpty { return .referenceOnly }
        if result.indeterminateCheckpoints > 0 { return .unparseable }
        switch result.state {
        case .unselected: return .notSelected
        case .invalid: return .unparseable
        case .notDetected, .complete, .partial: return .noData
        }
    }

    // MARK: - Grok Bot

    /// The weekly quota's freshness is unverified, so a collected quota is
    /// excluded from the first release instead of being shown as a
    /// remaining allowance. Contradictory caches leave no quota value;
    /// that conflict is unparseable, not an absence of data.
    static func grokQuota(_ result: StoreGrokCollector.Result) -> StoreDisplayAdaptation {
        if result.quota != nil { return .excluded(.freshnessUnverified) }
        switch result.quotaState {
        case .unselected: return .state(.notSelected)
        case .notDetected: return .state(.noData)
        case .invalid: return .state(.unparseable)
        case .partial, .complete: return .state(.unparseable)
        }
    }

    /// Transcript values are character-length estimates. They are excluded
    /// rather than shown as approximations: their basis is not established.
    static func grokTranscript(_ result: StoreGrokCollector.Result) -> StoreDisplayAdaptation {
        if result.estimatedUsage != nil { return .excluded(.unestablishedEstimate) }
        switch result.transcriptState {
        case .unselected: return .state(.notSelected)
        case .notDetected: return .state(.noData)
        case .invalid: return .state(.unparseable)
        case .partial, .complete: return .state(.noData)
        }
    }

    // MARK: - Cursor

    /// File counts by modification time are a proxy metric, not usage, so
    /// a collected count is excluded from the first release instead of
    /// being shown as a measured value. A target without the recognized
    /// control structure is a suspected wrong target.
    static func cursor(_ result: StoreCursorCollector.Result) -> StoreDisplayAdaptation {
        if result.fileCounts != nil { return .excluded(.proxyMetric) }
        switch result.state {
        case .unselected: return .state(.notSelected)
        case .notRecognized: return .state(.suspectedWrongTarget)
        case .empty: return .state(.noData)
        case .invalid: return .state(.unparseable)
        case .partial, .complete: return .state(.noData)
        }
    }
}

/// One service's outcome of a collection run, in the terms views use.
struct StoreServiceReport: Equatable {
    /// Values that never enter the period totals. Amounts are shown only when
    /// the user has turned amounts on.
    struct Reference: Equatable {
        let label: String
        let amount: String
    }

    let serviceID: String
    let state: StoreDisplayState
    var exceededLimit = false
    var usage: LocalUsageData?
    var references: [Reference] = []

    static func name(_ serviceID: String) -> String {
        StoreSourceCatalog.service(id: serviceID)?.displayName ?? serviceID
    }

    /// What to say about this service, or nil when its value speaks for itself.
    var message: String? {
        switch state {
        case .notSelected: return "読み取り先が未選択です。設定の「サービス連携」で選んでください。"
        case .notCollected, .collecting: return "まだ読み取っていません。"
        case .measuredComplete: return usage == nil ? "期間内の使用量の記録はありません。" : nil
        case .measuredPartial:
            return usage == nil ? "期間内の使用量を確認できませんでした。" : "一部のログを読み取れず、値は部分的です。"
        case .includesEstimate: return "推定を含むため表示していません。"
        case .referenceOnly: return "期間の上限と比べられない参考値です。"
        case .noData: return "選んだ場所に直近30日のログがありません。"
        case .unparseable: return "ログの内容を解析できませんでした。"
        case .suspectedWrongTarget: return "選んだ場所を読み取れません。読み取り先を確認してください。"
        case .needsReselection: return "読み取り先を選び直してください。"
        case .failed:
            return exceededLimit
                ? "ログが読み取りの上限（容量・件数・時間）を超えました。読み取り先を絞ってください。"
                : "ログを読み取れませんでした。更新を再試行してください。"
        }
    }

    var isError: Bool {
        switch state {
        case .unparseable, .suspectedWrongTarget, .needsReselection, .failed: return true
        case .notSelected, .notCollected, .collecting, .measuredComplete, .measuredPartial,
             .includesEstimate, .referenceOnly, .noData: return false
        }
    }
}

/// The reports on screen and the last measured value of each service.
struct StoreRunBoard: Equatable {
    private(set) var reports: [String: StoreServiceReport] = [:]
    private var retained: [String: LocalUsageData] = [:]

    func hasUsage(_ serviceID: String) -> Bool { retained[serviceID] != nil }

    /// A value from an earlier run is still on screen.
    var hasStaleValue: Bool {
        retained.keys.contains { reports[$0]?.usage == nil }
    }

    /// A transient failure keeps the previous value, shown together with the
    /// error. Every other outcome without a value drops it.
    mutating func apply(_ latest: [StoreServiceReport]) {
        reports = Dictionary(latest.map { ($0.serviceID, $0) }, uniquingKeysWith: { $1 })
        retained = retained.filter { reports[$0.key] != nil }
        for report in latest {
            if let usage = report.usage { retained[report.serviceID] = usage }
            else if report.state != .failed { retained[report.serviceID] = nil }
        }
    }

    var hasReferences: Bool { reports.values.contains { !$0.references.isEmpty } }

    /// What the character says while no service has a period value, or nil
    /// before the first run.
    var guidance: UsageHighlight? {
        guard !reports.isEmpty else { return nil }
        if reports.values.contains(where: { $0.state == .needsReselection }) {
            return .init(tone: .attention, title: "選び直そう", message: "設定の「サービス連携」で、読み取り先を選び直してね。")
        }
        if reports.values.allSatisfy({ $0.state == .notSelected }) {
            return .init(tone: .calm, title: "はじめよう", message: "設定の「サービス連携」で、読み取り先を選ぼう。")
        }
        if hasReferences {
            return .init(tone: .calm, title: "読み取ったよ", message: "残り％を出せないサービスは、参考値を下に表示するよ。")
        }
        if reports.values.contains(where: \.isError) {
            return .init(tone: .attention, title: "取得できなかったよ", message: "下の案内を確認してね。")
        }
        return .init(tone: .calm, title: "記録がないよ", message: "期間内の利用記録は、まだ見つからないよ。")
    }

    mutating func forget(_ serviceID: String) {
        reports[serviceID] = nil
        retained[serviceID] = nil
    }

    /// Nil when no service has a value, so that nothing is shown as zero.
    var usageData: LocalUsageData? {
        guard !retained.isEmpty else { return nil }
        var merged = retained[StoreCodexPipeline.serviceID] ?? LocalUsageData()
        if let gemini = retained[StoreGeminiPipeline.serviceID] {
            merged.geminiUsedTokens = gemini.geminiUsedTokens
            merged.geminiCostUSD = gemini.geminiCostUSD
            merged.geminiUsedByPeriod = gemini.geminiUsedByPeriod
        }
        return merged
    }

    var errorMessage: String? {
        let lines = reports.values.filter(\.isError).sorted { $0.serviceID < $1.serviceID }
            .compactMap { report in report.message.map { "\(StoreServiceReport.name(report.serviceID)): \($0)" } }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// Runs the connected pipelines for the enabled services.
struct StoreCollectionRunner {
    let codex: StoreCodexPipeline
    let claude: StoreClaudePipeline
    let copilot: StoreCopilotPipeline
    let gemini: StoreGeminiPipeline

    init(bookmarks: StoreBookmarkStore) {
        codex = StoreCodexPipeline(bookmarks: bookmarks)
        claude = StoreClaudePipeline(bookmarks: bookmarks)
        copilot = StoreCopilotPipeline(bookmarks: bookmarks)
        gemini = StoreGeminiPipeline(bookmarks: bookmarks)
    }

    /// Throws only `CancellationError`.
    func collect(_ serviceIDs: Set<String>) async throws -> [StoreServiceReport] {
        var reports: [StoreServiceReport] = []
        if serviceIDs.contains(StoreCodexPipeline.serviceID) {
            let result = try await codex.collect()
            reports.append(.init(serviceID: StoreCodexPipeline.serviceID, state: result.displayState,
                                 exceededLimit: result.exceededLimit, usage: result.data))
        }
        if serviceIDs.contains(StoreGeminiPipeline.serviceID) {
            let result = try await gemini.collect()
            reports.append(.init(serviceID: StoreGeminiPipeline.serviceID, state: result.displayState,
                                 exceededLimit: result.exceededLimit, usage: result.data))
        }
        if serviceIDs.contains(StoreClaudePipeline.serviceID) {
            let result = try await claude.collect()
            var references: [StoreServiceReport.Reference] = []
            if let monthly = result.reference?.periodUsage?.monthly {
                references.append(.init(label: "直近30日のログ（参考値）", amount: "\(monthly.formatted()) tokens"))
            }
            if let projects = result.reference?.projects {
                references.append(.init(label: "期間不明のプロジェクト合計（参考値）", amount: "\(projects.tokens.formatted()) tokens"))
            }
            reports.append(.init(serviceID: StoreClaudePipeline.serviceID, state: result.displayState,
                                 exceededLimit: result.exceededLimit, references: references))
        }
        if serviceIDs.contains(StoreCopilotPipeline.serviceID) {
            let result = try await copilot.collect()
            var references: [StoreServiceReport.Reference] = []
            if let monthly = result.reference?.messageCounts?.monthly {
                references.append(.init(label: "直近30日の送信回数（参考値）", amount: "\(monthly.formatted()) 回"))
            }
            if let latest = result.reference?.checkpoints.last {
                references.append(.init(label: "直近セッションの累積プレミアムリクエスト（期間不明の参考値）",
                                        amount: latest.premiumRequestCost.formatted()))
            }
            reports.append(.init(serviceID: StoreCopilotPipeline.serviceID, state: result.displayState,
                                 exceededLimit: result.exceededLimit, references: references))
        }
        return reports
    }
}
