import Foundation
import SQLite3
import CryptoKit
import AIMeterCore

// MARK: - Native Local Usage Collector
/// Scans local AI tool sessions and storage directly on macOS with zero external Python dependency.
enum LocalUsageCollector {

    private static let builtInProviderIDs: Set<String> = ["openai", "gemini", "antigravity", "claude", "grokbot", "copilot", "windsurf", "cursor", "trae"]

    static func baseProviderID(_ id: String) -> String {
        let lower = id.lowercased()
        let base = lower.split(separator: "_", maxSplits: 1).first.map(String.init) ?? lower
        if base == "codex" { return "openai" }
        return builtInProviderIDs.contains(base) ? base : lower
    }

    /// Source labels are presentation data, not a channel for arbitrary cached text.
    static func safePlan(_ raw: String?, provider: String) -> String {
        let value = raw.map { $0.utf8.count <= 128 ? $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : "unknown" } ?? ""
        switch provider {
        case "openai":
            return ["free", "go", "plus", "pro", "team", "business", "enterprise", "edu"].contains(value) ? value : "unknown"
        case "claude":
            if ["5x", "max_5x", "max (5x)", "default_claude_max_5x"].contains(value) { return "Max (5x)" }
            if ["20x", "max_20x", "max (20x)", "default_claude_max_20x"].contains(value) { return "Max (20x)" }
            return value.isEmpty || value == "not_max" || value == "pro" ? "Pro" : "Claude"
        case "grokbot":
            let names = ["supergrok": "SuperGrok", "supergrok heavy": "SuperGrok Heavy", "free": "Free", "premium": "Premium", "premium+": "Premium+"]
            return names[value] ?? "Grok Bot"
        case "windsurf":
            let names = ["free": "Free", "pro": "Pro", "teams": "Teams", "enterprise": "Enterprise", "trial": "Trial", "pro ultimate": "Pro Ultimate"]
            let plan = value.hasPrefix("windsurf ") ? String(value.dropFirst(9)) : value
            return names[plan].map { "Windsurf " + $0 } ?? "Windsurf"
        case "cursor": return "Pro / Agent"
        case "copilot": return "Premium Reqs"
        case "gemini": return "Gemini"
        case "antigravity": return "Antigravity"
        case "trae": return "Trae"
        default: return raw ?? ""
        }
    }

    static let targetURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ai_meter_usage.json")
    }()

    private static let isoFormatterLock = NSLock()

    private static let isoFormatterFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFormatterStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func parseFastISO8601(_ str: String) -> Date? {
        let utf8 = str.utf8
        let count = utf8.count
        guard count >= 20 else { return nil }
        return str.withCString { ptr -> Date? in
            @inline(__always)
            func byte(_ index: Int) -> UInt8 {
                UInt8(bitPattern: ptr[index])
            }
            @inline(__always)
            func digit(_ index: Int) -> Int? {
                let b = byte(index)
                guard b >= 48 && b <= 57 else { return nil }
                return Int(b - 48)
            }
            @inline(__always)
            func twoDigits(_ index: Int) -> Int? {
                guard let a = digit(index), let b = digit(index + 1) else { return nil }
                return a * 10 + b
            }

            // YYYY-MM-DD[T|t]HH:MM:SS
            guard byte(4) == 45, byte(7) == 45,
                  (byte(10) == 84 || byte(10) == 116),
                  byte(13) == 58, byte(16) == 58,
                  let y0 = twoDigits(0), let y1 = twoDigits(2),
                  let month = twoDigits(5), let day = twoDigits(8),
                  let hour = twoDigits(11), let minute = twoDigits(14), let second = twoDigits(17) else {
                return nil
            }
            let year = y0 * 100 + y1
            guard year >= 1, month >= 1 && month <= 12,
                  hour <= 23, minute <= 59, second <= 59 else {
                return nil
            }
            let maxDay: Int
            switch month {
            case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
            case 4, 6, 9, 11: maxDay = 30
            default:
                let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
                maxDay = isLeap ? 29 : 28
            }
            guard day >= 1 && day <= maxDay else { return nil }

            var idx = 19
            var fraction = 0.0
            if idx < count && byte(idx) == 46 { // '.'
                idx += 1
                var scale = 0.1
                var fracDigits = 0
                while idx < count, let d = digit(idx) {
                    if fracDigits < 9 {
                        fraction += Double(d) * scale
                        scale *= 0.1
                    }
                    fracDigits += 1
                    idx += 1
                }
                guard fracDigits > 0 else { return nil }
            }

            guard idx < count else { return nil }
            let tzByte = byte(idx)
            var tzOffsetSeconds = 0
            if tzByte == 90 || tzByte == 122 { // 'Z' or 'z'
                guard idx + 1 == count else { return nil }
            } else if tzByte == 43 || tzByte == 45 { // '+' or '-'
                guard idx + 6 == count, byte(idx + 3) == 58,
                      let tzHour = twoDigits(idx + 1), let tzMin = twoDigits(idx + 4),
                      tzHour <= 23, tzMin <= 59 else {
                    return nil
                }
                let sign = tzByte == 43 ? 1 : -1
                tzOffsetSeconds = sign * (tzHour * 3600 + tzMin * 60)
            } else {
                return nil
            }

            // Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
            let y = year - (month <= 2 ? 1 : 0)
            let era = (y >= 0 ? y : y - 399) / 400
            let yoe = y - era * 400
            let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let days = era * 146097 + doe - 719468
            let epochSeconds = Int64(days) * 86400 + Int64(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
            return Date(timeIntervalSince1970: Double(epochSeconds) + fraction)
        }
    }

    static func parseISODate(_ str: String) -> Date? {
        if let fast = parseFastISO8601(str) { return fast }
        isoFormatterLock.lock()
        defer { isoFormatterLock.unlock() }
        if let d = isoFormatterFractional.date(from: str) { return d }
        if let d = isoFormatterStandard.date(from: str) { return d }
        // Fallback for timestamps missing Z or non-standard
        let cleaned = str.replacingOccurrences(of: "Z", with: "+00:00")
        if let d = isoFormatterFractional.date(from: cleaned) { return d }
        if let d = isoFormatterStandard.date(from: cleaned) { return d }
        return nil
    }

    static func calculateCutoffs(now: Date = Date()) -> [String: Date] {
        return [
            "2h": now.addingTimeInterval(-2 * 3600),
            "5h": now.addingTimeInterval(-5 * 3600),
            "1d": now.addingTimeInterval(-24 * 3600),
            "7d": now.addingTimeInterval(-7 * 86400),
            "30d": now.addingTimeInterval(-30 * 86400)
        ]
    }

    private static func fileInfoIfPresent(at url: URL) throws -> stat? {
        var info = stat()
        if Darwin.lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT || errno == ENOTDIR { return nil }
        throw BoundedInput.Failure.file
    }

    /// Validate every fixed intermediate component without following links.
    /// A missing component means that the optional subdirectory is absent.
    private static func storeControlDirectory(at root: URL) throws -> URL? {
        var current = root
        for component in ["AgentStores", "cursor_agent_stores", ".control"] {
            current.appendPathComponent(component)
            guard let info = try fileInfoIfPresent(at: current) else { return nil }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw BoundedInput.Failure.file }
        }
        return current
    }

    /// Resolve a user-chosen or default root once. Links found below it stay rejected.
    static func resolvedRoot(_ url: URL) -> URL {
        guard let path = Darwin.realpath(url.path, nil) else { return url }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }

    private static func rootURL(_ customPath: String?, default fallback: URL) -> URL {
        guard let customPath, !customPath.isEmpty else { return resolvedRoot(fallback) }
        return resolvedRoot(URL(fileURLWithPath: (customPath as NSString).expandingTildeInPath))
    }

    /// Collects what was left out. Collectors without one stay all-or-nothing.
    final class ScanReport {
        var skipped = 0
        var readFiles = 0
        var failedFiles = 0
        var firstError: Error?
        var isPartial: Bool { skipped > 0 || failedFiles > 0 }
    }

    /// Isolate one file's failure. Cancellation and spent scan budgets still stop the scan.
    private static func isolated(_ input: BoundedInput, _ report: ScanReport?, _ body: () throws -> Void) throws {
        do {
            try body()
            report?.readFiles += 1
        } catch {
            guard let report, !(error is CancellationError), !input.isExhausted else { throw error }
            report.failedFiles += 1
            if report.firstError == nil { report.firstError = error }
        }
    }

    private static func listFiles(_ root: URL, _ input: BoundedInput, _ report: ScanReport?,
                                  includeHidden: Bool = false,
                                  allowedHiddenNames: Set<String> = []) throws -> [URL] {
        try input.files(at: root, includeHidden: includeHidden, allowedHiddenNames: allowedHiddenNames,
                        onUnreadable: report.map { report in { report.skipped += 1 } })
            .sorted { $0.path < $1.path }
    }

    private static func modified(_ url: URL, since cutoff: Date) -> Bool {
        var info = stat()
        guard Darwin.lstat(url.path, &info) == 0 else { return false }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                    + Double(info.st_mtimespec.tv_nsec) / 1e9) >= cutoff
    }

    private static func lineRecords<Record>(_ url: URL, kind: String, markers: [String],
                                            includingFirstLine: Bool = false, input: BoundedInput,
                                            report: ScanReport?, cache: UsageFileCache?,
                                            parse: (String) throws -> Record?) throws -> [Record] {
        // Strict scans never reuse earlier results.
        let cache = report == nil ? nil : cache
        return try (cache ?? UsageFileCache()).lineRecords(url, kind: kind, markers: markers,
                                                           includingFirstLine: includingFirstLine, input: input,
                                                           report: report, parse: parse)
    }

    // MARK: - Validation Result Struct
    struct ProviderPathScanResult: Equatable {
        var isValid: Bool
        var message: String
        var previewCount: Int
        var statusNote: String?
    }

    enum StoreCodexOutcome: Equatable {
        case notDetected
        case invalidData
        /// A usable quota exists, but no usage totals were accepted.
        case quotaOnly(LocalUsageData, partial: Bool)
        case partial(LocalUsageData)
        case complete(LocalUsageData)
    }

    /// Experimental vertical slice. The caller holds the grant and owns rootFD.
    /// No cache or URL-based collector is used by this entry point.
    static func collectStoreCodex(rootFD: Int32, limits: StoreSafeFileTree.Limits = .init(),
                                  now: Date = Date(),
                                  beforeOpen: ([String]) throws -> Void = { _ in }) throws -> StoreCodexOutcome {
        let cutoffs = calculateCutoffs(now: now)
        let cutoff = cutoffs["30d"] ?? now.addingTimeInterval(-30 * 86400)
        var malformedRecords = 0
        var inconsistentCounters = false
        var codexFiles: [CodexFile] = []
        func scan(_ include: @escaping (String, Date) -> Bool) throws {
            var pendingFile: CodexFile?
            var pendingMalformed = 0
            _ = try StoreSafeFileTree.read(rootDirectoryFD: rootFD, limits: limits,
                includeFile: { path, metadata in
                    guard let name = path.last, !name.hasPrefix("."), name.hasSuffix(".jsonl") else { return false }
                    return include(name, metadata.modificationTime)
                }, descendDirectory: { path, _ in
                    guard let name = path.last else { return false }
                    return !name.hasPrefix(".")
                }, beforeOpen: beforeOpen, visitFile: { path, _, nextChunk in
                    var file = CodexFile(path: path.joined(separator: "/"), records: [])
                    var usageUntrustedInFile = false
                    pendingMalformed = 0
                    func accept(_ line: String) throws {
                        if let record = try parseCodexLine(line) { file.records.append(record) }
                    }
                    try StoreSafeFileTree.readLines(nextChunk: nextChunk, limit: limits.lineBytes,
                        markers: ["\"token_count\""], oversized: { containsUsage in
                            if containsUsage { pendingMalformed += 1 }
                        }, body: { data in
                            guard let line = String(data: data, encoding: .utf8) else {
                                pendingMalformed += 1
                                usageUntrustedInFile = true
                                return
                            }
                            switch classifyStoreCodexLine(line) {
                            case .irrelevant:
                                // Session identity is needed to recognise forked history.
                                if line.contains("\"session_meta\"") { try accept(line) }
                            case let .malformed(usageMayBeInvalid):
                                pendingMalformed += 1
                                // The malformed event could be a cumulative usage
                                // point. Do not shift its unknown increment to the
                                // timestamp of a later event from the same file.
                                if usageMayBeInvalid { usageUntrustedInFile = true }
                            case let .record(sanitized, partial, invalidUsage):
                                if partial { pendingMalformed += 1 }
                                if invalidUsage { usageUntrustedInFile = true }
                                if usageUntrustedInFile {
                                    try accept(try removingStoreUsage(from: sanitized))
                                } else {
                                    try accept(sanitized)
                                }
                            }
                        })
                    pendingFile = file
                }, finishFile: { accepted in
                    if accepted, let file = pendingFile {
                        codexFiles.append(file)
                        malformedRecords += pendingMalformed
                    } else {
                        malformedRecords += 1
                    }
                    pendingFile = nil
                })
        }
        try scan { _, modified in modified >= cutoff }
        // A fork repeats its parent's history, even when the parent is no longer recent.
        let parents = Set(codexFiles.compactMap { $0.session.forkedFrom }.filter { !$0.isEmpty })
        if !parents.isEmpty {
            try scan { name, modified in modified < cutoff && parents.contains { name.contains($0) } }
        }
        let parsed = try aggregateCodex(codexFiles.sorted { $0.path < $1.path }, now: now, cutoffs: cutoffs,
                                        chronologicalRateLimits: true,
                                        onCounterInconsistency: { inconsistentCounters = true })
        let hasUsage = parsed.validRecords > 0
        let hasQuota = parsed.serverPct != nil || parsed.resetAt != nil
        let partial = malformedRecords > 0 || inconsistentCounters
        guard hasUsage || hasQuota else { return partial ? .invalidData : .notDetected }
        let result = LocalUsageData(openaiUsedTokens: hasUsage ? (parsed.used.monthly ?? 0) : nil,
                                    openaiCostUSD: hasUsage ? parsed.cost : nil,
                                    openaiUsedByPeriod: hasUsage ? parsed.used : nil,
                                    openaiServerUsedPercentByPeriod: parsed.serverPct,
                                    openaiResetAtByPeriod: parsed.resetAt,
                                    openaiPlanType: parsed.planType,
                                    source: "store_selected_sources",
                                    updatedAt: isoFormatterStandard.string(from: now))
        try result.validateNumbers()
        if !hasUsage { return .quotaOnly(result, partial: partial) }
        return partial ? .partial(result) : .complete(result)
    }

    private enum StoreCodexLineKind {
        case irrelevant, record(String, partial: Bool, invalidUsage: Bool), malformed(usageMayBeInvalid: Bool)
    }

    /// Preserve an independent quota event after the file's usage becomes
    /// untrustworthy, without letting its cumulative totals reach the parser.
    private static func removingStoreUsage(from line: String) throws -> String {
        guard let data = line.data(using: .utf8),
              var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var payload = root["payload"] as? [String: Any] else { throw BoundedInput.Failure.file }
        payload["info"] = NSNull()
        root["payload"] = payload
        let normalized = try JSONSerialization.data(withJSONObject: root)
        guard let text = String(data: normalized, encoding: .utf8) else { throw BoundedInput.Failure.encoding }
        return text
    }

    /// Parse every bounded line: a marker may be JSON-escaped. Unparseable
    /// nonempty lines are uncertain and make the result incomplete.
    private static func classifyStoreCodexLine(_ line: String) -> StoreCodexLineKind {
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .irrelevant }
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return .malformed(usageMayBeInvalid: true) }
        guard var root = object as? [String: Any],
              var payload = root["payload"] as? [String: Any],
              payload["type"] as? String == "token_count" else { return .irrelevant }
        let infoValue = payload["info"]
        let infoAbsent = infoValue == nil || infoValue is NSNull
        guard let timestamp = root["timestamp"] as? String, parseISODate(timestamp) != nil else {
            return .malformed(usageMayBeInvalid: !infoAbsent)
        }
        var validUsage = false
        if let info = infoValue as? [String: Any], let totals = info["total_token_usage"] as? [String: Any] {
            if let input = totals["input_tokens"], !(input is NSNull),
               let output = totals["output_tokens"], !(output is NSNull),
               let inputCount = try? UsageNumber.count(input),
               let cachedCount = try? UsageNumber.count(totals["cached_input_tokens"]),
               (try? UsageNumber.count(output)) != nil {
                validUsage = cachedCount <= inputCount
            }
        }
        let rateValue = payload["rate_limits"]
        let rateAbsent = rateValue == nil || rateValue is NSNull
        let normalizedRate = rateValue.flatMap(normalizeStoreRateLimits)
        let validRate = normalizedRate != nil
        let invalidUsage = !infoAbsent && !validUsage
        let invalidRate = !rateAbsent && !validRate
        let incomplete = invalidUsage || invalidRate || (normalizedRate?.incomplete ?? false)
        guard validUsage || validRate else { return .malformed(usageMayBeInvalid: !infoAbsent) }
        if invalidUsage { payload["info"] = NSNull() }
        if invalidRate { payload.removeValue(forKey: "rate_limits") }
        if let normalizedRate { payload["rate_limits"] = normalizedRate.value }
        root["payload"] = payload
        guard let normalized = try? JSONSerialization.data(withJSONObject: root),
              let text = String(data: normalized, encoding: .utf8) else { return .malformed(usageMayBeInvalid: !infoAbsent) }
        return .record(text, partial: incomplete, invalidUsage: invalidUsage)
    }

    /// Check every field interpreted by the shared parser before passing it
    /// through. A bad quota must not erase an otherwise valid usage result.
    private static func normalizeStoreRateLimits(_ value: Any) -> (value: [String: Any], incomplete: Bool)? {
        guard var rate = value as? [String: Any] else { return nil }
        var incomplete = false
        var meaningfulWindows = 0
        if rate["plan_type"] is NSNull { rate.removeValue(forKey: "plan_type") }
        if let plan = rate["plan_type"], !(plan is String) { return nil }
        if rate["credits"] is NSNull { rate.removeValue(forKey: "credits") }
        if let raw = rate["credits"] {
            guard var credits = raw as? [String: Any] else { return nil }
            if credits["balance"] is NSNull { credits.removeValue(forKey: "balance") }
            if let balance = credits["balance"], (try? UsageNumber.nonnegative(balance)) == nil { return nil }
            rate["credits"] = credits
        }
        for key in ["primary", "secondary"] {
            if rate[key] is NSNull { rate.removeValue(forKey: key) }
            guard let raw = rate[key] else { continue }
            guard var slot = raw as? [String: Any] else { return nil }
            for field in ["window_minutes", "used_percent", "resets_at"] where slot[field] is NSNull {
                slot.removeValue(forKey: field)
            }
            if let window = slot["window_minutes"], (try? UsageNumber.count(window)) == nil { return nil }
            if let used = slot["used_percent"], (try? UsageNumber.nonnegative(used)) == nil { return nil }
            if let reset = slot["resets_at"], (try? UsageNumber.count(reset)) == nil { return nil }
            let window = (try? UsageNumber.count(slot["window_minutes"])) ?? 0
            let knownWindow = (90...150).contains(window) || (240...360).contains(window)
                || (1380...1500).contains(window) || (9500...10500).contains(window) || window >= 40000
            if knownWindow && (slot["used_percent"] != nil || slot["resets_at"] != nil) {
                meaningfulWindows += 1
            } else {
                // A meaningless window must not replace an older usable quota.
                rate.removeValue(forKey: key)
                incomplete = true
                continue
            }
            rate[key] = slot
        }
        // The shared parser replaces the entire previous quota. Do not allow
        // an empty or metadata-only object to erase usable window values.
        guard meaningfulWindows > 0 else { return nil }
        return (rate, incomplete)
    }

    /// Preliminary Store-only collection. Callers must hold security-scoped
    /// access for every URL throughout this call. No cache is read or written.
    /// Results alone do not establish permissions, completeness, or valid zeroes.
    static func collectStoreSources(_ sources: [String: URL],
                                    home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                    limits: BoundedInput.Limits = .init(),
                                    now: Date = Date()) throws -> LocalUsageData {
        for (id, url) in sources {
            guard let source = StoreSourceCatalog.source(id: id), url.isFileURL,
                  url.path.hasPrefix("/"), let info = try fileInfoIfPresent(at: url) else {
                throw BoundedInput.Failure.file
            }
            let mode = info.st_mode & S_IFMT
            guard (source.selectionKind == .directory && mode == S_IFDIR) ||
                  (source.selectionKind == .file && mode == S_IFREG) else {
                throw BoundedInput.Failure.file
            }
        }
        let input = BoundedInput(limits: limits)
        let cutoffs = calculateCutoffs(now: now)
        let codex = try sources["openai.sessions"].map {
            try collectCodex(now: now, cutoffs: cutoffs, customPath: $0.path, home: home, input: input)
        }
        let gemini = try (sources["gemini.brain"] != nil || sources["gemini.chats"] != nil) ?
            collectGemini(now: now, cutoffs: cutoffs, home: home, input: input, storeSources: sources) : nil
        var providers: [String: CustomProviderUsageJSON] = [:]
        if let logs = sources["claude.logs"] {
            providers["claude"] = try collectClaude(now: now, cutoffs: cutoffs, customPath: logs.path,
                                                     home: home, input: input, storeSources: sources)
        }
        if let url = sources["grokbot.persistence"] {
            providers["grokbot"] = try collectGrokBot(now: now, cutoffs: cutoffs, customPath: url.path,
                                                       home: home, input: input, explicitOnly: true)
        }
        if let url = sources["copilot.sessions"] {
            providers["copilot"] = try collectCopilot(now: now, cutoffs: cutoffs, customPath: url.path, home: home, input: input)
        }
        if let url = sources["windsurf.databaseDirectory"] {
            // Directory grant covers both state.vscdb and its adjacent WAL.
            providers["windsurf"] = try collectWindsurf(customPath: url.path, home: home, input: input)
        }
        if let url = sources["cursor.agentStores"] {
            providers["cursor"] = try collectCursor(now: now, cutoffs: cutoffs, customPath: url.path,
                                                     home: home, input: input, explicitOnly: true)
        }
        let result = LocalUsageData(
            openaiUsedTokens: codex.map { $0.used.monthly ?? 0 },
            openaiCostUSD: codex?.cost,
            geminiUsedTokens: gemini.map { $0.used.monthly ?? 0 },
            geminiCostUSD: gemini?.cost,
            openaiUsedByPeriod: codex?.used, geminiUsedByPeriod: gemini?.used,
            openaiServerUsedPercentByPeriod: codex?.serverPct,
            openaiResetAtByPeriod: codex?.resetAt, openaiPlanType: codex?.planType,
            openaiCreditBalance: nil, providers: providers, detectedProviders: [],
            source: "store_selected_sources", updatedAt: isoFormatterStandard.string(from: now)
        )
        try result.validateNumbers()
        return result
    }

    // MARK: - Main Entrypoint
    @discardableResult
    static func collectAndSave(targetFileURL: URL? = nil, customPaths: [String: String] = [:],
                               enabledProviderIDs: Set<String>? = nil,
                               commitPermit: IntegrationPermit? = nil,
                               home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               limits: BoundedInput.Limits = .init(),
                               cache: UsageFileCache = .shared) async throws -> LocalUsageData {
        let now = Date()
        let cutoffs = calculateCutoffs(now: now)
        let destination = targetFileURL ?? targetURL

        // Run collector on utility queue
        let worker = Task.detached(priority: .utility) {
            let enabledIDs = enabledProviderIDs.map { Set($0.map(baseProviderID)) }
            func enabled(_ id: String) -> Bool { enabledIDs?.contains(baseProviderID(id)) ?? true }
            var existingProviders: [String: CustomProviderUsageJSON] = [:]
            var previous: LocalUsageData?
            let snapshotInput = BoundedInput(limits: limits)
            if enabledIDs?.isEmpty != true,
               let existingData = try snapshotInput.dataIfPresent(at: destination),
               let existingRoot = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
                let decoder = JSONDecoder()
                previous = try? decoder.decode(LocalUsageData.self, from: existingData)
                if (try? previous?.validateNumbers()) == nil { previous = nil }
                for (k, v) in existingRoot["providers"] as? [String: Any] ?? [:] {
                    let base = baseProviderID(k)
                    // Native providers have one canonical result. Old clone
                    // cache rows must not override that result after an OFF.
                    guard enabled(k), !builtInProviderIDs.contains(base) || k.lowercased() == base else { continue }
                    // Foundation raises an Objective-C exception for scalars;
                    // Swift's try? cannot catch it. Preserve valid providers
                    // independently when another saved provider is malformed.
                    if let object = v as? [String: Any],
                       let d = try? JSONSerialization.data(withJSONObject: object),
                       let parsed = try? decoder.decode(CustomProviderUsageJSON.self, from: d) {
                        var safe = parsed
                        if safe.status != nil, builtInProviderIDs.contains(base) {
                            safe.status = safePlan(safe.status, provider: base)
                        }
                        existingProviders[builtInProviderIDs.contains(base) ? base : k] = safe
                    }
                }
            }

            enum ProviderOutput {
                case openai(CodexResult)
                case gemini((used: ProviderPeriodUsageJSON, raw: ProviderPeriodUsageJSON, cost: Double))
                case claude(CustomProviderUsageJSON)
                case grokbot(CustomProviderUsageJSON?)
                case copilot(CustomProviderUsageJSON?)
                case windsurf(CustomProviderUsageJSON?)
                case cursor(CustomProviderUsageJSON?)
            }
            struct ProviderTaskOutcome {
                let id: String
                let partial: Bool
                let output: ProviderOutput?
                let error: Error?
            }

            let providerOrder = ["openai", "gemini", "claude", "grokbot", "copilot", "windsurf", "cursor"]
            let activeProviders = providerOrder.filter(enabled)
            let outcomesByID: [String: ProviderTaskOutcome] = try await withThrowingTaskGroup(of: ProviderTaskOutcome.self) { group in
                for id in activeProviders {
                    group.addTask {
                        let report = ScanReport()
                        let input = BoundedInput(limits: limits)
                        do {
                            let output: ProviderOutput
                            switch id {
                            case "openai":
                                output = .openai(try collectCodex(now: now, cutoffs: cutoffs, customPath: customPaths["openai"] ?? customPaths["codex"], home: home, input: input, report: report, cache: cache))
                            case "gemini":
                                output = .gemini(try collectGemini(now: now, cutoffs: cutoffs, customPath: customPaths["gemini"], home: home, input: input, report: report, cache: cache))
                            case "claude":
                                output = .claude(try collectClaude(now: now, cutoffs: cutoffs, customPath: customPaths["claude"], home: home, input: input, report: report, cache: cache))
                            case "grokbot":
                                output = .grokbot(try collectGrokBot(now: now, cutoffs: cutoffs, customPath: customPaths["grokbot"], home: home, input: input, report: report))
                            case "copilot":
                                output = .copilot(try collectCopilot(now: now, cutoffs: cutoffs, customPath: customPaths["copilot"], home: home, input: input, report: report, cache: cache))
                            case "windsurf":
                                output = .windsurf(try collectWindsurf(customPath: customPaths["windsurf"], home: home, input: input))
                            case "cursor":
                                output = .cursor(try collectCursor(now: now, cutoffs: cutoffs, customPath: customPaths["cursor"], home: home, input: input, report: report))
                            default:
                                preconditionFailure("Unexpected provider id: \(id)")
                            }
                            if report.failedFiles > 0, report.readFiles == 0, let error = report.firstError {
                                throw error
                            }
                            return ProviderTaskOutcome(id: id, partial: report.isPartial, output: output, error: nil)
                        } catch {
                            if error is CancellationError { throw error }
                            return ProviderTaskOutcome(id: id, partial: true, output: nil, error: error)
                        }
                    }
                }
                var collected: [String: ProviderTaskOutcome] = [:]
                for try await outcome in group {
                    collected[outcome.id] = outcome
                }
                return collected
            }

            var incomplete: Set<String> = []
            var failed: Set<String> = []
            let attempted = activeProviders.count
            var firstFailure: Error?
            var codex: CodexResult?
            var gemini: (used: ProviderPeriodUsageJSON, raw: ProviderPeriodUsageJSON, cost: Double)?
            var claude: CustomProviderUsageJSON?
            var grok: CustomProviderUsageJSON??
            var copilot: CustomProviderUsageJSON??
            var windsurf: CustomProviderUsageJSON??
            var cursor: CustomProviderUsageJSON??

            // Reduce in canonical provider order so firstFailure remains deterministic.
            for id in activeProviders {
                guard let outcome = outcomesByID[id] else { continue }
                if outcome.partial { incomplete.insert(id) }
                if let error = outcome.error {
                    failed.insert(id)
                    if firstFailure == nil { firstFailure = error }
                    continue
                }
                switch outcome.output {
                case let .openai(value): codex = value
                case let .gemini(value): gemini = value
                case let .claude(value): claude = value
                case let .grokbot(value): grok = value
                case let .copilot(value): copilot = value
                case let .windsurf(value): windsurf = value
                case let .cursor(value): cursor = value
                case nil: break
                }
            }

            if attempted > 0, failed.count == attempted, let firstFailure { throw firstFailure }

            // A failed provider keeps its saved values; one that is simply absent does too.
            if let value = claude ?? nil { existingProviders["claude"] = value }
            if let value = grok ?? nil { existingProviders["grokbot"] = value }
            if let value = copilot ?? nil { existingProviders["copilot"] = value }
            if let value = windsurf ?? nil { existingProviders["windsurf"] = value }
            if let value = cursor ?? nil { existingProviders["cursor"] = value }

            var detected = detectInstalledProviders(home: home, enabledProviderIDs: enabledIDs)
            for (pid, cp) in customPaths where !cp.isEmpty && enabled(pid) {
                let providerID = baseProviderID(pid)
                if !detected.contains(providerID) {
                    detected.append(providerID)
                }
            }

            let keptCodex = failed.contains("openai") ? previous : nil
            let keptGemini = failed.contains("gemini") ? previous : nil
            let isoNow = isoFormatterStandard.string(from: now)
            let payload = LocalUsageData(
                openaiUsedTokens: codex.map { $0.used.monthly ?? 0 } ?? keptCodex?.openaiUsedTokens,
                openaiCostUSD: codex?.cost ?? keptCodex?.openaiCostUSD,
                geminiUsedTokens: gemini.map { $0.used.monthly ?? 0 } ?? keptGemini?.geminiUsedTokens,
                geminiCostUSD: gemini?.cost ?? keptGemini?.geminiCostUSD,
                openaiUsedByPeriod: codex?.used ?? keptCodex?.openaiUsedByPeriod,
                geminiUsedByPeriod: gemini?.used ?? keptGemini?.geminiUsedByPeriod,
                openaiServerUsedPercentByPeriod: codex.map { $0.serverPct } ?? keptCodex?.openaiServerUsedPercentByPeriod,
                openaiResetAtByPeriod: codex.map { $0.resetAt } ?? keptCodex?.openaiResetAtByPeriod,
                openaiPlanType: codex.map { $0.planType } ?? keptCodex?.openaiPlanType.map { safePlan($0, provider: "openai") },
                openaiCreditBalance: nil,
                providers: existingProviders,
                detectedProviders: detected,
                source: "local_logs_native",
                updatedAt: isoNow,
                incompleteProviders: incomplete.isEmpty ? nil : incomplete.sorted()
            )

            try payload.validateNumbers()
            if let commitPermit {
                try commitPermit.withPermission {
                    try Task.checkCancellation()
                    try saveAtomically(payload: payload, to: destination)
                }
            } else {
                try Task.checkCancellation()
                try saveAtomically(payload: payload, to: destination)
            }
            cache.prune()
            return payload
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }

    static func validateAndScanAsync(providerId: String, path: String) async -> ProviderPathScanResult {
        let worker = Task.detached(priority: .utility) { validateAndScan(providerId: providerId, path: path) }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    // MARK: - Path Validation Helper
    static func validateAndScan(providerId: String, path: String,
                                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                limits: BoundedInput.Limits = .init()) -> ProviderPathScanResult {
        do {
            let report = ScanReport()
            var result = try scanPath(providerId: providerId, path: path, home: home,
                                      input: BoundedInput(limits: limits), report: report)
            if report.failedFiles > 0, report.readFiles == 0, let error = report.firstError { throw error }
            if result.isValid, report.isPartial { result.message += "（一部を読み飛ばしました）" }
            return result
        } catch {
            let message = error is CancellationError ? "検証を中止しました"
                : (error as? BoundedInput.Failure)?.errorDescription ?? "対象ログを読み込めませんでした。場所とアクセス権を確認してください"
            return ProviderPathScanResult(isValid: false, message: message,
                                          previewCount: 0, statusNote: nil)
        }
    }

    private static func scanPath(providerId: String, path: String, home: URL, input: BoundedInput, report: ScanReport) throws -> ProviderPathScanResult {
        let expanded = resolvedRoot(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)).path
        var scanRootInfo = stat()
        guard Darwin.lstat(expanded, &scanRootInfo) == 0 else {
            return ProviderPathScanResult(isValid: false, message: "指定されたファイルまたはディレクトリが存在しません", previewCount: 0, statusNote: nil)
        }

        let now = Date()
        let cutoffs = calculateCutoffs(now: now)

        switch providerId.lowercased() {
        case "windsurf":
            if let ws = try collectWindsurf(customPath: expanded, home: home, input: input) {
                let msgs = ws.usedByPeriod?.monthly ?? 0
                return ProviderPathScanResult(
                    isValid: true,
                    message: "正常に読み込みました (\(msgs.formatted()) メッセージ)",
                    previewCount: msgs,
                    statusNote: ws.status
                )
            } else {
                return ProviderPathScanResult(isValid: false, message: "Windsurfの有効な state.vscdb が見つかりませんでした", previewCount: 0, statusNote: nil)
            }
        case "claude":
            let c = try collectClaude(now: now, cutoffs: cutoffs, customPath: expanded, home: home, input: input, report: report)
            let tokens = c.usedByPeriod?.monthly ?? 0
            if tokens > 0 {
                return ProviderPathScanResult(
                    isValid: true,
                    message: "正常に読み込みました (\(tokens.formatted()) tokens)",
                    previewCount: tokens,
                    statusNote: c.status
                )
            } else {
                return ProviderPathScanResult(isValid: true, message: "ディレクトリを確認しました（直近30日のログ: 0 tokens）", previewCount: 0, statusNote: c.status)
            }
        case "cursor":
            if let cur = try collectCursor(now: now, cutoffs: cutoffs, customPath: expanded, home: home, input: input, report: report) {
                let reqs = cur.usedByPeriod?.monthly ?? 0
                return ProviderPathScanResult(isValid: true, message: "正常に読み込みました (\(reqs) リクエスト)", previewCount: reqs, statusNote: cur.status)
            } else {
                return ProviderPathScanResult(isValid: false, message: "Cursorの有効なログが見つかりませんでした", previewCount: 0, statusNote: nil)
            }
        case "copilot":
            if let cop = try collectCopilot(now: now, cutoffs: cutoffs, customPath: expanded, home: home, input: input, report: report) {
                let reqs = cop.usedByPeriod?.monthly ?? 0
                return ProviderPathScanResult(isValid: true, message: "正常に読み込みました (\(reqs) リクエスト)", previewCount: reqs, statusNote: cop.status)
            } else {
                return ProviderPathScanResult(isValid: false, message: "Copilotの有効な events.jsonl が見つかりませんでした", previewCount: 0, statusNote: nil)
            }
        case "openai", "codex":
            let cod = try collectCodex(now: now, cutoffs: cutoffs, customPath: expanded, home: home, input: input, report: report)
            let tokens = cod.used.monthly ?? 0
            return ProviderPathScanResult(
                isValid: true,
                message: "正常に読み込みました (\(tokens.formatted()) tokens)",
                previewCount: tokens,
                statusNote: cod.planType ?? "実ログ"
            )
        case "gemini":
            let gem = try collectGemini(now: now, cutoffs: cutoffs, customPath: expanded, home: home, input: input, report: report)
            let tokens = gem.used.monthly ?? 0
            return ProviderPathScanResult(
                isValid: true,
                message: "正常に読み込みました (\(tokens.formatted()) tokens)",
                previewCount: tokens,
                statusNote: "実ログ"
            )
        case "grokbot":
            let grok = try collectGrokBot(now: now, cutoffs: cutoffs, customPath: expanded, home: home, input: input, report: report)
            return ProviderPathScanResult(isValid: grok != nil, message: grok == nil ? "Grokのログが見つかりませんでした" : "正常に読み込みました",
                                          previewCount: grok?.usedByPeriod?.monthly ?? 0, statusNote: grok?.status)
        default:
            return ProviderPathScanResult(isValid: true, message: "パスを確認しました（使用量の自動解析には未対応）", previewCount: 0, statusNote: nil)
        }
    }

    // MARK: - Save Atomically with 0600 Permissions
    static func saveAtomically(payload: LocalUsageData, to fileURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        let parent = resolvedRoot(fileURL.deletingLastPathComponent())
        try BoundedInput.writeRegularFileAtomically(data, to: parent.appendingPathComponent(fileURL.lastPathComponent))
    }

    // MARK: - 1. Codex / OpenAI
    typealias CodexResult = (
        used: ProviderPeriodUsageJSON,
        raw: ProviderPeriodUsageJSON,
        cost: Double,
        serverPct: ProviderPeriodPercentJSON?,
        resetAt: ProviderPeriodUsageJSON?,
        planType: String?,
        creditBalance: Double?,
        validRecords: Int
    )

    private struct CodexTotals: Hashable { var input, cached, output: Int }
    private struct CodexEvent {
        var timestamp: String
        var date: Date?
        var totals: CodexTotals?
        var last: CodexTotals?
        var hasCounts: Bool
        var rateLimits: [String: Any]?
    }
    private enum CodexRecord {
        case session(id: String?, forkedFrom: String?)
        case event(CodexEvent)
    }
    private struct CodexFile {
        var path: String
        var records: [CodexRecord]
        var session: (id: String?, forkedFrom: String?) {
            for case let .session(id, forkedFrom) in records { return (id, forkedFrom) }
            return (nil, nil)
        }
    }

    private static func parseCodexLine(_ line: String) throws -> CodexRecord? {
        guard let lineData = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let payload = obj["payload"] as? [String: Any] else { return nil }
        if obj["type"] as? String == "session_meta" {
            return .session(id: payload["id"] as? String, forkedFrom: payload["forked_from_id"] as? String)
        }
        guard payload["type"] as? String == "token_count" else { return nil }

        let tsStr = obj["timestamp"] as? String ?? ""
        var event = CodexEvent(timestamp: tsStr, date: parseISODate(tsStr), totals: nil, last: nil,
                               hasCounts: false, rateLimits: payload["rate_limits"] as? [String: Any])
        if let info = payload["info"] as? [String: Any],
           let tot = info["total_token_usage"] as? [String: Any], event.date != nil {
            func totals(_ value: [String: Any]) throws -> CodexTotals {
                CodexTotals(input: try UsageNumber.count(value["input_tokens"]),
                            cached: try UsageNumber.count(value["cached_input_tokens"]),
                            output: try UsageNumber.count(value["output_tokens"]))
            }
            event.totals = try totals(tot)
            event.last = try (info["last_token_usage"] as? [String: Any]).map(totals)
            event.hasCounts = (tot["input_tokens"] != nil && !(tot["input_tokens"] is NSNull)) ||
                (tot["output_tokens"] != nil && !(tot["output_tokens"] is NSNull))
        }
        return .event(event)
    }

    private static func collectCodex(now: Date, cutoffs: [String: Date], customPath: String? = nil, home: URL, input: BoundedInput,
                                     report: ScanReport? = nil, cache: UsageFileCache? = nil) throws -> CodexResult {
        var roots = [rootURL(customPath, default: home.appendingPathComponent(".codex/sessions"))]
        // Archiving moves a session out of the default folder. A chosen folder is read as given.
        if (customPath ?? "").isEmpty {
            roots.append(resolvedRoot(home.appendingPathComponent(".codex/archived_sessions")))
        }
        let all = try roots.flatMap { try listFiles($0, input, report) }.filter { $0.pathExtension == "jsonl" }
        let cutoff = cutoffs["30d"] ?? now.addingTimeInterval(-30 * 86400)

        var files: [CodexFile] = []
        var loaded = Set<String>()
        func load(_ url: URL) throws {
            guard loaded.insert(url.path).inserted else { return }
            try isolated(input, report) {
                let records = try lineRecords(url, kind: "codex", markers: ["\"token_count\""],
                                              // The first line identifies the session.
                                              includingFirstLine: true,
                                              input: input, report: report, cache: cache, parse: parseCodexLine)
                files.append(CodexFile(path: url.path, records: records))
            }
        }
        for url in all where modified(url, since: cutoff) { try load(url) }
        // A fork repeats its parent's history, even when the parent is no longer recent.
        for parent in files.compactMap({ $0.session.forkedFrom }) where !parent.isEmpty {
            for url in all where url.lastPathComponent.contains(parent) { try load(url) }
        }
        return try aggregateCodex(files.sorted { $0.path < $1.path }, now: now, cutoffs: cutoffs)
    }

    private static func aggregateCodex(_ files: [CodexFile], now: Date, cutoffs: [String: Date],
                                       chronologicalRateLimits: Bool = false,
                                       onCounterInconsistency: () -> Void = {}) throws -> CodexResult {
        var usedCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        var rawCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        var cost30d: Double = 0.0

        var latestRL: [String: Any]?
        var latestRLTimestamp = ""
        var latestRLDate: Date?

        let cutoff30d = cutoffs["30d"] ?? now.addingTimeInterval(-30 * 86400)
        var validRecords = 0

        var historyByID: [String: Set<CodexTotals>] = [:]
        for file in files {
            guard let id = file.session.id else { continue }
            for case let .event(event) in file.records {
                if let totals = event.totals { historyByID[id, default: []].insert(totals) }
            }
        }
        // Resumed and archived copies keep the original timestamp and totals.
        struct Seen: Hashable { var timestamp: String; var totals: CodexTotals; var last: CodexTotals? }
        var seen = Set<Seen>()

        for file in files {
            let inherited = file.session.forkedFrom.flatMap { historyByID[$0] } ?? []
            var prevTuple: CodexTotals?
            var ownEvents = Set<Seen>()
            for case let .event(event) in file.records {
                let tsStr = event.timestamp
                if let rl = event.rateLimits {
                    if chronologicalRateLimits {
                        if let date = event.date, latestRLDate.map({ date > $0 }) ?? true {
                            latestRLDate = date
                            latestRL = rl
                        }
                    } else if tsStr > latestRLTimestamp {
                        latestRLTimestamp = tsStr
                        latestRL = rl
                    }
                }

                guard let cur = event.totals, let dt = event.date else { continue }
                // A discontinuity is counted exactly like the direct collector
                // (negative deltas clamp to zero and the new value becomes the
                // baseline); the Store result is only marked incomplete.
                if let prev = prevTuple, cur.input < prev.input || cur.cached < prev.cached || cur.output < prev.output
                    || cur.cached - prev.cached > cur.input - prev.input {
                    onCounterInconsistency()
                }
                if event.hasCounts { validRecords += 1 }
                let key = Seen(timestamp: tsStr, totals: cur, last: event.last)
                if inherited.contains(cur) || (seen.contains(key) && !ownEvents.contains(key)) {
                    prevTuple = cur
                    continue
                }
                ownEvents.insert(key)
                seen.insert(key)

                let dIn: Int
                let dCached: Int
                let dOut: Int
                if let prev = prevTuple {
                    if prev == cur { continue }
                    dIn = try UsageNumber.difference(cur.input, prev.input)
                    dCached = try UsageNumber.difference(cur.cached, prev.cached)
                    dOut = try UsageNumber.difference(cur.output, prev.output)
                } else {
                    // Totals may carry over from an earlier file; the last turn does not.
                    let first = event.last ?? cur
                    dIn = first.input
                    dCached = first.cached
                    dOut = first.output
                }
                prevTuple = cur

                let uncachedIn = try UsageNumber.difference(dIn, dCached)
                let effective = try UsageNumber.sum([uncachedIn, dOut, dCached / 10])
                let rawTot = try UsageNumber.add(dIn, dOut)

                for (k, cutoffDate) in cutoffs {
                    if dt >= cutoffDate {
                        usedCounts[k] = try UsageNumber.add(usedCounts[k, default: 0], effective)
                        rawCounts[k] = try UsageNumber.add(rawCounts[k, default: 0], rawTot)
                    }
                }

                if dt >= cutoff30d {
                    cost30d = try UsageNumber.add(cost30d, (Double(uncachedIn) * 2.50 + Double(dCached) * 0.25 + Double(dOut) * 10.0) / 1_000_000.0)
                }
            }
        }

        var planType: String?
        var creditBalance: Double?
        var serverPctDict: [String: Double] = [:]
        var resetAtDict: [String: Int] = [:]

        if let rl = latestRL {
            planType = rl["plan_type"].map { _ in safePlan(rl["plan_type"] as? String, provider: "openai") }
            if let creds = rl["credits"] as? [String: Any], let rawBalance = creds["balance"] {
                creditBalance = try UsageNumber.nonnegative(rawBalance)
            }

            for slotKey in ["primary", "secondary"] {
                guard let slot = rl[slotKey] as? [String: Any] else { continue }
                let winMin = try UsageNumber.count(slot["window_minutes"])
                let usedPct = try slot["used_percent"].map { try UsageNumber.nonnegative($0) }
                let resetsAt = try slot["resets_at"].map { try UsageNumber.count($0) }

                let periodKey: String?
                switch winMin {
                case 90...150: periodKey = "2h"
                case 240...360: periodKey = "5h"
                case 1380...1500: periodKey = "1d"
                case 9500...10500: periodKey = "7d"
                case 40000...: periodKey = "30d"
                default: periodKey = nil
                }

                if let pk = periodKey {
                    if let pct = usedPct { serverPctDict[pk] = pct }
                    if let r = resetsAt { resetAtDict[pk] = r }
                }
            }
        }

        let usedJSON = ProviderPeriodUsageJSON(
            twoHours: usedCounts["2h"],
            fiveHours: usedCounts["5h"],
            daily: usedCounts["1d"],
            weekly: usedCounts["7d"],
            monthly: usedCounts["30d"]
        )
        let rawJSON = ProviderPeriodUsageJSON(
            twoHours: rawCounts["2h"],
            fiveHours: rawCounts["5h"],
            daily: rawCounts["1d"],
            weekly: rawCounts["7d"],
            monthly: rawCounts["30d"]
        )
        let serverPctJSON = serverPctDict.isEmpty ? nil : ProviderPeriodPercentJSON(
            twoHours: serverPctDict["2h"],
            fiveHours: serverPctDict["5h"],
            daily: serverPctDict["1d"],
            weekly: serverPctDict["7d"],
            monthly: serverPctDict["30d"]
        )
        let resetAtJSON = resetAtDict.isEmpty ? nil : ProviderPeriodUsageJSON(
            twoHours: resetAtDict["2h"],
            fiveHours: resetAtDict["5h"],
            daily: resetAtDict["1d"],
            weekly: resetAtDict["7d"],
            monthly: resetAtDict["30d"]
        )

        return (
            used: usedJSON,
            raw: rawJSON,
            cost: round(cost30d * 100) / 100.0,
            serverPct: serverPctJSON,
            resetAt: resetAtJSON,
            planType: planType,
            creditBalance: creditBalance,
            validRecords: validRecords
        )
    }

    // MARK: - 2. Gemini
    private struct GeminiRecord {
        var date: Date
        var effective: Int
        var raw: Int
        var cost: Double
        var estimated: Bool
        var identity: Data?
    }

    private static func parseGeminiTranscriptLine(_ line: String) throws -> GeminiRecord? {
        guard line.contains("\"created_at\""),
              let lineData = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let tsStr = obj["created_at"] as? String,
              let dt = parseISODate(tsStr) else { return nil }

        let inp = try UsageNumber.count(obj["input_tokens"])
        let cached = try UsageNumber.count(obj["cache_read_tokens"])
        let out = try UsageNumber.count(obj["output_tokens"])
        let canonical = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        let identity = Data(SHA256.hash(data: canonical))

        if try UsageNumber.sum([inp, cached, out]) > 0 {
            return GeminiRecord(date: dt, effective: try UsageNumber.sum([inp, out, cached / 10]),
                                raw: try UsageNumber.sum([inp, cached, out]),
                                cost: (Double(inp) * 1.25 + Double(cached) * 0.3125 + Double(out) * 5.0) / 1_000_000.0,
                                estimated: false, identity: identity)
        }
        let content = (obj["content"] as? String ?? "") + (obj["thinking"] as? String ?? "")
        let est = content.isEmpty ? 0 : max(1, content.count / 4)
        return GeminiRecord(date: dt, effective: est, raw: est, cost: Double(est) * 2.0 / 1_000_000.0,
                            estimated: true, identity: identity)
    }

    private static func parseGeminiChat(_ data: Data, input: BoundedInput) throws -> [GeminiRecord] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = root["messages"] as? [[String: Any]] else { return [] }
        return try messages.compactMap { msg in
            try input.check()
            guard let tsStr = msg["timestamp"] as? String,
                  let dt = parseISODate(tsStr),
                  let tokens = msg["tokens"] as? [String: Any] else { return nil }
            let tot = try UsageNumber.count(tokens["total"])
            let cached = try UsageNumber.count(tokens["cached"])
            let out = try UsageNumber.count(tokens["output"])
            let inp = try UsageNumber.count(tokens["input"])
            let uncachedIn = try UsageNumber.difference(inp, cached)
            return GeminiRecord(date: dt, effective: try UsageNumber.sum([uncachedIn, out, cached / 10]), raw: tot,
                                cost: (Double(uncachedIn) * 1.25 + Double(cached) * 0.3125 + Double(out) * 5.0) / 1_000_000.0,
                                estimated: false,
                                identity: (msg["id"] as? String).map { Data("\($0)|\(tsStr)".utf8) })
        }
    }

    private static func collectGemini(now: Date, cutoffs: [String: Date], customPath: String? = nil, home: URL, input: BoundedInput, storeSources: [String: URL]? = nil,
                                      report: ScanReport? = nil, cache: UsageFileCache? = nil) throws -> (
        used: ProviderPeriodUsageJSON,
        raw: ProviderPeriodUsageJSON,
        cost: Double
    ) {
        var usedCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        var rawCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        var cost30d: Double = 0.0

        let cutoff30d = cutoffs["30d"] ?? now.addingTimeInterval(-30 * 86400)
        func add(_ record: GeminiRecord) throws {
            for (k, cutoffDate) in cutoffs where record.date >= cutoffDate {
                usedCounts[k] = try UsageNumber.add(usedCounts[k, default: 0], record.effective)
                rawCounts[k] = try UsageNumber.add(rawCounts[k, default: 0], record.raw)
            }
            if record.date >= cutoff30d { cost30d = try UsageNumber.add(cost30d, record.cost) }
        }

        let agBrainBase: URL?
        if let storeSources {
            agBrainBase = storeSources["gemini.brain"]
        } else {
            agBrainBase = rootURL(customPath, default: home.appendingPathComponent(".gemini/antigravity/brain"))
        }

        let transcriptFiles = try (agBrainBase.map { try listFiles($0, input, report, allowedHiddenNames: [".system_generated"]) } ?? []).filter {
            $0.lastPathComponent == "transcript.jsonl" || $0.lastPathComponent == "transcript_full.jsonl"
        }
        let transcriptsBySession = Dictionary(grouping: transcriptFiles) {
            $0.deletingLastPathComponent().standardizedFileURL.path
        }
        for session in transcriptsBySession.keys.sorted() {
            try input.check()
            let files = (transcriptsBySession[session] ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            // Keep the larger multiplicity across the two files, rather than
            // collapsing genuine repetitions within a file or another session.
            // Different canonical payloads are intentionally not treated as copies.
            var unmatchedOccurrences: [Data: Int] = [:]
            var kept: [GeminiRecord] = []
            for (index, fileURL) in files.enumerated() where modified(fileURL, since: cutoff30d) {
                try isolated(input, report) {
                    let records = try lineRecords(fileURL, kind: "gemini", markers: ["\"created_at\""], input: input,
                                                  report: report, cache: cache, parse: parseGeminiTranscriptLine)
                    for record in records where record.date >= cutoff30d {
                        if files.count > 1, let fingerprint = record.identity {
                            try input.check()
                            if index == 0 {
                                if unmatchedOccurrences[fingerprint] == nil {
                                    guard unmatchedOccurrences.count < input.limits.entries else { throw BoundedInput.Failure.limit }
                                }
                                unmatchedOccurrences[fingerprint] = try UsageNumber.add(unmatchedOccurrences[fingerprint, default: 0], 1)
                            } else if let remaining = unmatchedOccurrences[fingerprint], remaining > 0 {
                                unmatchedOccurrences[fingerprint] = remaining - 1
                                continue
                            }
                        }
                        kept.append(record)
                    }
                }
            }
            // Measured counts already include the surrounding text; never add guesses on top.
            let measured = kept.contains { !$0.estimated }
            for record in kept where !measured || !record.estimated { try add(record) }
        }

        // Gemini tmp chats
        let chatsBase = storeSources == nil ? resolvedRoot(home.appendingPathComponent(".gemini/tmp")) : storeSources?["gemini.chats"]
        var seenMessages = Set<Data>()
        for fileURL in try (chatsBase.map { try listFiles($0, input, report) } ?? []) {
            guard fileURL.pathExtension == "json", fileURL.path.contains("/chats/"),
                  modified(fileURL, since: cutoff30d) else { continue }
            try isolated(input, report) {
                let store = report == nil ? UsageFileCache() : cache ?? UsageFileCache()
                let records = try store.wholeFile(fileURL, kind: "gemini-chat", input: input) {
                    try parseGeminiChat($0, input: input)
                }
                for record in records {
                    if let identity = record.identity, !seenMessages.insert(identity).inserted { continue }
                    try add(record)
                }
            }
        }

        let usedJSON = ProviderPeriodUsageJSON(
            twoHours: usedCounts["2h"],
            fiveHours: usedCounts["5h"],
            daily: usedCounts["1d"],
            weekly: usedCounts["7d"],
            monthly: usedCounts["30d"]
        )
        let rawJSON = ProviderPeriodUsageJSON(
            twoHours: rawCounts["2h"],
            fiveHours: rawCounts["5h"],
            daily: rawCounts["1d"],
            weekly: rawCounts["7d"],
            monthly: rawCounts["30d"]
        )

        return (
            used: usedJSON,
            raw: rawJSON,
            cost: round(cost30d * 100) / 100.0
        )
    }

    // MARK: - 3. Claude
    private struct ClaudeRecord {
        var date: Date
        var key: String?
        var input, cached, cacheWrite, output: Int
        var effective: Int
        var cost: Double
    }

    /// Cache writes are billed above input: 1.25x for five minutes, 2x for one hour.
    static func claudeCostUSD(input: Int, cacheRead: Int, cacheWrite: Int, oneHourWrite: Int, output: Int) -> Double {
        let long = min(oneHourWrite, cacheWrite)
        return (Double(input) * 3.0 + Double(cacheRead) * 0.30 + Double(cacheWrite - long) * 3.75
                + Double(long) * 6.0 + Double(output) * 15.0) / 1_000_000.0
    }

    private static func parseClaudeLine(_ line: String) throws -> ClaudeRecord? {
        guard let lineData = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { return nil }
        let tsStr = (obj["timestamp"] as? String) ?? (obj["createdAt"] as? String) ?? ""
        guard let dt = parseISODate(tsStr) else { return nil }

        let msg = obj["message"] as? [String: Any]
        var key: String?
        if let messageID = msg?["id"] as? String, let requestID = obj["requestId"] as? String {
            key = messageID + ":" + requestID
        }
        let usage = (msg?["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any]) ?? [:]
        let inp = try UsageNumber.count(usage["input_tokens"])
        let cached = try UsageNumber.count(usage["cache_read_input_tokens"])
        let write = try UsageNumber.count(usage["cache_creation_input_tokens"])
        let long = try UsageNumber.count((usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"])
        let out = try UsageNumber.count(usage["output_tokens"])
        let effective = try UsageNumber.sum([inp, out, write, cached / 10])
        guard effective > 0 else { return nil }
        return ClaudeRecord(date: dt, key: key, input: inp, cached: cached, cacheWrite: write, output: out,
                            effective: effective,
                            cost: claudeCostUSD(input: inp, cacheRead: cached, cacheWrite: write,
                                                oneHourWrite: long, output: out))
    }

    private static func collectClaude(now: Date, cutoffs: [String: Date], customPath: String? = nil, home: URL, input: BoundedInput, storeSources: [String: URL]? = nil,
                                      report: ScanReport? = nil, cache: UsageFileCache? = nil) throws -> CustomProviderUsageJSON {
        var usedCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        var cost30d: Double = 0.0

        let cutoff30d = cutoffs["30d"] ?? now.addingTimeInterval(-30 * 86400)
        let claudeBase = rootURL(customPath, default: home.appendingPathComponent(".claude"))

        // Claude Code records one API response on several lines while streaming
        // and again in resumed sessions. Count each once, using its latest usage.
        var responses: [String: ClaudeRecord] = [:]
        var unkeyed: [ClaudeRecord] = []

        for fileURL in try listFiles(claudeBase, input, report) {
            guard fileURL.pathExtension == "jsonl", modified(fileURL, since: cutoff30d) else { continue }
            try isolated(input, report) {
                let records = try lineRecords(fileURL, kind: "claude", markers: ["\"usage\""], input: input,
                                              report: report, cache: cache, parse: parseClaudeLine)
                for record in records {
                    guard let key = record.key else { unkeyed.append(record); continue }
                    if let old = responses[key],
                       (old.output, old.effective) >= (record.output, record.effective) { continue }
                    responses[key] = record
                }
            }
        }
        for record in unkeyed + responses.values {
            for (k, cutoffDate) in cutoffs where record.date >= cutoffDate {
                usedCounts[k] = try UsageNumber.add(usedCounts[k, default: 0], record.effective)
            }
            if record.date >= cutoff30d { cost30d = try UsageNumber.add(cost30d, record.cost) }
        }

        // Only the plan is taken from settings: its per-project totals have no
        // time range and cannot be counted in any period.
        var statusLabel = "Pro"
        // Not an `isolated` log read: a readable settings file says nothing about the logs.
        do {
            let claudeJSONPath = claudeBase.appendingPathComponent(".claude.json")
            let defaultClaudeJSON = resolvedRoot(home.appendingPathComponent(".claude.json"))
            let internalData = try input.dataIfPresent(at: claudeJSONPath)
            let cData: Data?
            if let internalData {
                cData = internalData
            } else if let storeSources {
                cData = try storeSources["claude.settings"].map { try input.data(at: $0) }
            } else if claudeJSONPath == defaultClaudeJSON {
                cData = nil
            } else {
                cData = try input.dataIfPresent(at: defaultClaudeJSON)
            }
            if let cData,
               let cObj = try? JSONSerialization.jsonObject(with: cData) as? [String: Any],
               let tier = cObj["claudeMaxTier"] as? String, tier != "not_max" {
                statusLabel = safePlan(tier, provider: "claude")
            }
        } catch {
            guard let report, !(error is CancellationError), !input.isExhausted else { throw error }
            report.skipped += 1
        }

        let usedJSON = ProviderPeriodUsageJSON(
            twoHours: usedCounts["2h"],
            fiveHours: usedCounts["5h"],
            daily: usedCounts["1d"],
            weekly: usedCounts["7d"],
            monthly: usedCounts["30d"]
        )

        return CustomProviderUsageJSON(
            usedByPeriod: usedJSON,
            serverUsedPercentByPeriod: nil,
            resetAtByPeriod: nil,
            costUSD: cost30d > 0 ? round(cost30d * 100) / 100.0 : 0.0,
            status: statusLabel
        )
    }

    // MARK: - 4. GrokBot
    private static func collectGrokBot(now: Date, cutoffs: [String: Date], customPath: String? = nil, home: URL, input: BoundedInput, explicitOnly: Bool = false, report: ScanReport? = nil) throws -> CustomProviderUsageJSON? {
        let appSupport = rootURL(customPath, default: home
            .appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence"))
        let dotGrok = home.appendingPathComponent(".grokbot")

        let hasAppSupport = try fileInfoIfPresent(at: appSupport) != nil
        let hasDotGrok: Bool
        if explicitOnly { hasDotGrok = false }
        else { hasDotGrok = try fileInfoIfPresent(at: dotGrok) != nil }

        if !hasAppSupport && !hasDotGrok {
            return nil
        }

        var usedCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        var serverPctDict: [String: Double] = [:]
        var resetAtDict: [String: Int] = [:]
        var costUSD: Double = 0.0
        var planLabel = "Grok Bot"
        var hasTranscript = false

        if hasAppSupport {
            for fp in try listFiles(appSupport, input, report) where fp.pathExtension == "blob" {
                let fn = fp.lastPathComponent
                let b32 = fn.replacingOccurrences(of: ".blob", with: "").uppercased()
                let decKey = decodeBase32(b32)
                guard decKey.contains("weekly-usage.cache") || decKey.contains("transcript.replicas.") else { continue }
                try isolated(input, report) {
                    let data = try input.data(at: fp)
                    guard
                          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let val = root["value"] as? [String: Any] else { return }

                    // Base32 key decode to detect cache type

                    if decKey.contains("weekly-usage.cache") {
                        if let reading = val["reading"] as? [String: Any],
                           let usage = reading["usage"] as? [String: Any] {
                            if let rawPercent = usage["percentUsed"] {
                                let pct = try UsageNumber.nonnegative(rawPercent)
                                serverPctDict["7d"] = round(pct * 100) / 100.0
                            }
                            if let rawReset = usage["nextResetMs"] {
                                resetAtDict["7d"] = try UsageNumber.count(rawReset) / 1000
                            }
                            if let onDemand = usage["onDemand"] as? [String: Any],
                               let rawCents = onDemand["usedCents"] {
                                let cents = try UsageNumber.nonnegative(rawCents)
                                costUSD = max(costUSD, round((cents / 100.0) * 100) / 100.0)
                            }
                            if let lbl = usage["grokPlanLabel"] as? String, !lbl.isEmpty {
                                planLabel = safePlan(lbl, provider: "grokbot")
                            }
                        }
                    } else if decKey.contains("transcript.replicas.") {
                        if let entries = val["entries"] as? [[String: Any]] {
                            hasTranscript = true
                            for entry in entries {
                                try input.check()
                                guard let rawTimestamp = entry["timestampMs"] else { continue }
                                let tsMs = try UsageNumber.nonnegative(rawTimestamp)
                                let dt = Date(timeIntervalSince1970: tsMs / 1000.0)
                                let content = (entry["content"] as? String) ?? (entry["message"] as? String) ?? ""
                                let est = content.isEmpty ? 0 : max(1, content.count / 3)
                                for (k, cutoffDate) in cutoffs {
                                    if dt >= cutoffDate {
                                        usedCounts[k] = try UsageNumber.add(usedCounts[k, default: 0], est)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // A percentage alone is not a token count.
        let usedJSON = !hasTranscript ? nil : ProviderPeriodUsageJSON(
            twoHours: usedCounts["2h"],
            fiveHours: usedCounts["5h"],
            daily: usedCounts["1d"],
            weekly: usedCounts["7d"],
            monthly: usedCounts["30d"]
        )
        let serverPctJSON = serverPctDict.isEmpty ? nil : ProviderPeriodPercentJSON(
            twoHours: serverPctDict["2h"],
            fiveHours: serverPctDict["5h"],
            daily: serverPctDict["1d"],
            weekly: serverPctDict["7d"],
            monthly: serverPctDict["30d"]
        )
        let resetAtJSON = resetAtDict.isEmpty ? nil : ProviderPeriodUsageJSON(
            twoHours: resetAtDict["2h"],
            fiveHours: resetAtDict["5h"],
            daily: resetAtDict["1d"],
            weekly: resetAtDict["7d"],
            monthly: resetAtDict["30d"]
        )

        return CustomProviderUsageJSON(
            usedByPeriod: usedJSON,
            serverUsedPercentByPeriod: serverPctJSON,
            resetAtByPeriod: resetAtJSON,
            costUSD: costUSD,
            status: planLabel
        )
    }

    // MARK: - 5. Windsurf (SQLite3)
    private static func collectWindsurf(customPath: String? = nil, home: URL, input: BoundedInput) throws -> CustomProviderUsageJSON? {
        let dbPath: URL
        if let cp = customPath, !cp.isEmpty {
            let u = resolvedRoot(URL(fileURLWithPath: (cp as NSString).expandingTildeInPath))
            var uInfo = stat()
            if Darwin.lstat(u.path, &uInfo) != 0 {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw BoundedInput.Failure.file
            }
            let uMode = uInfo.st_mode & S_IFMT
            if uMode == S_IFREG {
                dbPath = u
            } else if uMode == S_IFDIR {
                dbPath = u.appendingPathComponent("state.vscdb")
            } else {
                throw BoundedInput.Failure.file
            }
        } else {
            dbPath = resolvedRoot(home.appendingPathComponent("Library/Application Support/Windsurf/User/globalStorage"))
                .appendingPathComponent("state.vscdb")
        }

        var dbInfo = stat()
        if Darwin.lstat(dbPath.path, &dbInfo) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw BoundedInput.Failure.file
        }

        guard let data = try WindsurfDatabase.readPlan(at: dbPath, input: input) else { return nil }
        guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BoundedInput.Failure.database
        }

        let planName = safePlan(info["planName"] as? String, provider: "windsurf")
        let usage = (info["usage"] as? [String: Any]) ?? [:]
        let usedMsgs = try UsageNumber.count(usage["usedMessages"])
        // Without a reported allowance there is no percentage to show.
        let totalMsgs = try UsageNumber.count(usage["messages"])

        let pct30d = totalMsgs > 0 ? round((Double(usedMsgs) / Double(totalMsgs)) * 10000.0) / 100.0 : 0.0

        let usedJSON = ProviderPeriodUsageJSON(
            twoHours: 0,
            fiveHours: 0,
            daily: 0,
            weekly: 0,
            monthly: usedMsgs
        )
        let serverPctJSON = pct30d > 0 ? ProviderPeriodPercentJSON(
            twoHours: nil, fiveHours: nil, daily: nil, weekly: nil, monthly: pct30d
        ) : nil

        return CustomProviderUsageJSON(
            usedByPeriod: usedJSON,
            serverUsedPercentByPeriod: serverPctJSON,
            resetAtByPeriod: nil,
            costUSD: 0.0,
            status: planName
        )
    }

    // MARK: - 6. GitHub Copilot
    private struct CopilotRecord {
        var date: Date?
        var isMessage: Bool
        /// Running total for the whole session, not for this checkpoint.
        var cumulativeCost: Double?
    }

    private static func parseCopilotLine(_ line: String) throws -> CopilotRecord? {
        guard let lineData = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let evType = obj["type"] as? String else { return nil }
        let date = parseISODate(obj["timestamp"] as? String ?? "")
        switch evType {
        case "user.message": return CopilotRecord(date: date, isMessage: true)
        case "session.start": return CopilotRecord(date: date, isMessage: false)
        case "session.usage_checkpoint":
            guard let data = obj["data"] as? [String: Any],
                  let snap = data["accountingSnapshot"] as? [String: Any],
                  let rawCost = snap["totalPremiumRequestCost"] else { return nil }
            return CopilotRecord(date: date, isMessage: false, cumulativeCost: try UsageNumber.nonnegative(rawCost))
        default: return nil
        }
    }

    private static func collectCopilot(now: Date, cutoffs: [String: Date], customPath: String? = nil, home: URL, input: BoundedInput,
                                       report: ScanReport? = nil, cache: UsageFileCache? = nil) throws -> CustomProviderUsageJSON? {
        let copilotBase = rootURL(customPath, default: home.appendingPathComponent(".copilot/session-state"))
        var copilotInfo = stat()
        if Darwin.lstat(copilotBase.path, &copilotInfo) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw BoundedInput.Failure.file
        }

        var usedCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        let cutoff30d = cutoffs["30d"] ?? now.addingTimeInterval(-30 * 86400)

        for fileURL in try listFiles(copilotBase, input, report) {
            guard fileURL.lastPathComponent == "events.jsonl", modified(fileURL, since: cutoff30d) else { continue }
            try isolated(input, report) {
                let records = try lineRecords(fileURL, kind: "copilot", markers: ["\"user.message\"", "\"session.start\"", "\"session.usage_checkpoint\""], input: input,
                                              report: report, cache: cache, parse: parseCopilotLine)
                let started = records.compactMap(\.date).min()
                var next = usedCounts
                for (k, cutoffDate) in cutoffs {
                    var messages = 0
                    var before: Double?
                    var first: Double?
                    var latest: Double?
                    for record in records {
                        guard let date = record.date else { continue }
                        if record.isMessage, date >= cutoffDate { messages += 1 }
                        guard let cost = record.cumulativeCost else { continue }
                        if date < cutoffDate {
                            before = max(before ?? 0, cost)
                        } else {
                            first = min(first ?? cost, cost)
                            latest = max(latest ?? 0, cost)
                        }
                    }
                    var spent = 0
                    if let latest {
                        // Without an earlier checkpoint, a session older than the
                        // period only proves what was added after its first one.
                        let baseline = before ?? ((started ?? cutoffDate) >= cutoffDate ? 0 : first ?? latest)
                        spent = try UsageNumber.roundedCount(max(0, latest - baseline))
                    }
                    next[k] = try UsageNumber.add(next[k, default: 0], max(spent, messages))
                }
                usedCounts = next
            }
        }

        let usedJSON = ProviderPeriodUsageJSON(
            twoHours: usedCounts["2h"],
            fiveHours: usedCounts["5h"],
            daily: usedCounts["1d"],
            weekly: usedCounts["7d"],
            monthly: usedCounts["30d"]
        )

        return CustomProviderUsageJSON(
            usedByPeriod: usedJSON,
            serverUsedPercentByPeriod: nil,
            resetAtByPeriod: nil,
            costUSD: 0.0,
            status: "Premium Reqs"
        )
    }

    // MARK: - 7. Cursor
    private static func collectCursor(now: Date, cutoffs: [String: Date], customPath: String? = nil, home: URL, input: BoundedInput, explicitOnly: Bool = false, report: ScanReport? = nil) throws -> CustomProviderUsageJSON? {
        let cursorAppSupport = rootURL(customPath, default: home.appendingPathComponent("Library/Application Support/Cursor"))
        let dotCursor = home.appendingPathComponent(".cursor")

        let appSupportInfo = try fileInfoIfPresent(at: cursorAppSupport)
        let hasAppSupport = appSupportInfo != nil
        let hasDotCursor: Bool
        if explicitOnly { hasDotCursor = false }
        else { hasDotCursor = try fileInfoIfPresent(at: dotCursor) != nil }

        if !hasAppSupport && !hasDotCursor {
            return nil
        }

        var usedCounts = ["2h": 0, "5h": 0, "1d": 0, "7d": 0, "30d": 0]
        if let appSupportInfo {
            let appMode = appSupportInfo.st_mode & S_IFMT
            guard appMode == S_IFDIR || appMode == S_IFREG else {
                throw BoundedInput.Failure.file
            }
            let controlDir = cursorAppSupport.appendingPathComponent("AgentStores/cursor_agent_stores/.control")
            let pinsDir: URL?
            if explicitOnly {
                pinsDir = try storeControlDirectory(at: cursorAppSupport) ?? cursorAppSupport
            } else {
                let hasControl = appMode == S_IFDIR ? try fileInfoIfPresent(at: controlDir) != nil : false
                // Without the control directory, the default Application Support
                // tree holds settings and caches, not request records. Counting
                // every .json there would report unrelated files as requests.
                // A folder the user chose explicitly is still counted as given.
                let userChoseFolder = !(customPath ?? "").isEmpty
                pinsDir = hasControl ? controlDir : (userChoseFolder ? cursorAppSupport : nil)
            }

            for fileURL in try pinsDir.map({ try listFiles($0, input, report, includeHidden: true) }) ?? [] {
                guard fileURL.pathExtension == "json" else { continue }
                guard let attrs = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]),
                      let mdate = attrs.contentModificationDate else { continue }

                for (k, cutoffDate) in cutoffs {
                    if mdate >= cutoffDate {
                        usedCounts[k] = try UsageNumber.add(usedCounts[k, default: 0], 1)
                    }
                }
            }
        }

        let usedJSON = ProviderPeriodUsageJSON(
            twoHours: usedCounts["2h"],
            fiveHours: usedCounts["5h"],
            daily: usedCounts["1d"],
            weekly: usedCounts["7d"],
            monthly: usedCounts["30d"]
        )

        return CustomProviderUsageJSON(
            usedByPeriod: usedJSON,
            serverUsedPercentByPeriod: nil,
            resetAtByPeriod: nil,
            costUSD: 0.0,
            status: "Pro / Agent"
        )
    }

    // MARK: - Installed Providers Detection
    static func detectInstalledProviders(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                         enabledProviderIDs: Set<String>? = nil) -> [String] {
        var detected: [String] = []
        let appSupport = home.appendingPathComponent("Library/Application Support")

        let checks: [(String, [URL])] = [
            ("grokbot", [home.appendingPathComponent(".grokbot"), appSupport.appendingPathComponent("Grok Bot")]),
            ("claude", [home.appendingPathComponent(".claude"), home.appendingPathComponent(".claude.json"), appSupport.appendingPathComponent("Claude")]),
            ("windsurf", [home.appendingPathComponent(".windsurf"), home.appendingPathComponent(".codeium"), appSupport.appendingPathComponent("Windsurf")]),
            ("copilot", [home.appendingPathComponent(".copilot")]),
            ("cursor", [home.appendingPathComponent(".cursor"), appSupport.appendingPathComponent("Cursor")]),
            ("trae", [home.appendingPathComponent(".trae-aicc"), appSupport.appendingPathComponent("Trae")])
        ]

        for (pid, paths) in checks {
            guard enabledProviderIDs?.contains(baseProviderID(pid)) ?? true else { continue }
            if paths.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                detected.append(pid)
            }
        }
        return detected
    }

    // MARK: - Simple Base32 Decoder
    private static func decodeBase32(_ input: String) -> String {
        var bits = 0
        var value = 0
        var outputData = Data(capacity: (input.utf8.count * 5) / 8)

        for byte in input.utf8 {
            let val: Int
            if byte >= 65 && byte <= 90 { // 'A'...'Z'
                val = Int(byte - 65)
            } else if byte >= 50 && byte <= 55 { // '2'...'7'
                val = Int(byte - 50) + 26
            } else {
                continue
            }
            value = (value << 5) | val
            bits += 5
            if bits >= 8 {
                bits -= 8
                outputData.append(UInt8((value >> bits) & 0xFF))
            }
        }
        return String(data: outputData, encoding: .utf8) ?? ""
    }
}
