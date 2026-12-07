import XCTest
import AIMeterCore
@testable import AIMeter

/// Synthetic homes only.
final class CollectionAccuracyTests: XCTestCase {
    private var home: URL!
    private var snapshot: URL { home.appendingPathComponent("usage.json") }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func at(_ secondsAgo: TimeInterval) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-secondsAgo))
    }
    @discardableResult
    private func write(_ name: String, _ text: String) throws -> URL {
        let url = home.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    private func collect(cache: UsageFileCache = UsageFileCache(), limits: BoundedInput.Limits = .init()) async throws -> LocalUsageData {
        try await LocalUsageCollector.collectAndSave(targetFileURL: snapshot, home: home, limits: limits, cache: cache)
    }
    private func claude(_ input: Int, _ output: Int, id: String? = nil, extra: String = "") -> String {
        let key = id.map { "\"requestId\":\"r-\($0)\"," } ?? ""
        let message = id.map { "\"id\":\"\($0)\"," } ?? ""
        return "{\"timestamp\":\"\(at(60))\",\(key)\"message\":{\(message)\"usage\":{\"input_tokens\":\(input),\"output_tokens\":\(output)\(extra)}}}\n"
    }
    private func codex(_ time: String, total: Int, last: Int? = nil) -> String {
        let lastJSON = last.map { ",\"last_token_usage\":{\"input_tokens\":\($0),\"output_tokens\":0}" } ?? ""
        return "{\"timestamp\":\"\(time)\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":\(total),\"output_tokens\":0}\(lastJSON)}}}\n"
    }
    private func meta(_ id: String, forkedFrom: String? = nil) -> String {
        let fork = forkedFrom.map { ",\"forked_from_id\":\"\($0)\"" } ?? ""
        return "{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id)\"\(fork)}}\n"
    }

    func testOversizedAndUndecodableLinesAreSkippedAndReported() async throws {
        var data = Data(("{\"usage\":\"" + String(repeating: "x", count: 2 * 1024 * 1024) + "\"}\n").utf8)
        data.append(contentsOf: Array("{\"usage\":\"".utf8) + [0xff, 0xfe, 0x0a])
        data.append(Data(claude(10, 2).utf8))
        let url = try write(".claude/a.jsonl", "")
        try data.write(to: url)
        let result = try await collect()
        XCTAssertEqual(result.providers?["claude"]?.usedByPeriod?.monthly, 12)
        XCTAssertEqual(result.incompleteProviders, ["claude"])
    }

    func testBadFileAndFailedProviderDoNotDiscardOtherResults() async throws {
        try write(".claude/good.jsonl", claude(10, 2))
        try write(".claude/bad.jsonl", claude(-1, 2))
        try write(".codex/sessions/a.jsonl", codex(at(60), total: 100))
        let first = try await collect()
        XCTAssertEqual(first.providers?["claude"]?.usedByPeriod?.monthly, 12)
        XCTAssertEqual(first.openaiUsedTokens, 100)
        XCTAssertEqual(first.incompleteProviders, ["claude"])

        try write(".codex/sessions/a.jsonl", codex(at(60), total: -1))
        let second = try await collect()
        XCTAssertEqual(second.openaiUsedTokens, 100, "A failed provider keeps its saved value")
        XCTAssertEqual(second.incompleteProviders, ["claude", "openai"])
    }

    func testSymlinkedRootsSettingsAndDestinationParentAreResolvedButNestedLinksAreNot() async throws {
        try write("real/claude/a.jsonl", claude(10, 2))
        try write("real/outside/b.jsonl", claude(1000, 0))
        try write("real/settings.json", "{\"claudeMaxTier\":\"5x\"}")
        let files = FileManager.default
        try files.createSymbolicLink(at: home.appendingPathComponent(".claude"),
                                     withDestinationURL: home.appendingPathComponent("real/claude"))
        try files.createSymbolicLink(at: home.appendingPathComponent(".claude.json"),
                                     withDestinationURL: home.appendingPathComponent("real/settings.json"))
        try files.createSymbolicLink(at: home.appendingPathComponent("real/claude/linked"),
                                     withDestinationURL: home.appendingPathComponent("real/outside"))
        try files.createSymbolicLink(at: home.appendingPathComponent("linked-home"), withDestinationURL: home)
        let result = try await LocalUsageCollector.collectAndSave(
            targetFileURL: home.appendingPathComponent("linked-home/usage.json"), home: home, cache: UsageFileCache())
        XCTAssertEqual(result.providers?["claude"]?.usedByPeriod?.monthly, 12)
        XCTAssertEqual(result.providers?["claude"]?.status, "Max (5x)")
        XCTAssertNil(result.incompleteProviders)
        XCTAssertTrue(files.fileExists(atPath: snapshot.path))
    }

    func testClaudeCountsCacheWritesAndLatestStreamingUsage() async throws {
        let extra = ",\"cache_creation_input_tokens\":1000000"
        try write(".claude/a.jsonl", claude(0, 1, id: "m", extra: extra) + claude(0, 1_000_000, id: "m", extra: extra))
        let result = try await collect()
        XCTAssertEqual(result.providers?["claude"]?.usedByPeriod?.monthly, 2_000_000)
        XCTAssertEqual(try XCTUnwrap(result.providers?["claude"]?.costUSD), 18.75, accuracy: 0.001)
    }

    func testUndatedClaudeProjectTotalsAreNotCountedInAnyPeriod() async throws {
        try write(".claude.json", "{\"projects\":{\"p\":{\"lastTotalInputTokens\":10,\"lastCost\":5}}}")
        let result = try await collect()
        XCTAssertEqual(result.providers?["claude"]?.usedByPeriod?.monthly, 0)
        XCTAssertEqual(result.providers?["claude"]?.costUSD, 0)
    }

    func testCopilotSessionTotalIsSplitByPeriod() async throws {
        func checkpoint(_ time: String, _ cost: Int) -> String {
            "{\"type\":\"session.usage_checkpoint\",\"timestamp\":\"\(time)\",\"data\":{\"accountingSnapshot\":{\"totalPremiumRequestCost\":\(cost)}}}\n"
        }
        try write(".copilot/session-state/a/events.jsonl",
                  checkpoint(at(10 * 86400), 40) + checkpoint(at(60), 45))
        let used = try await collect().providers?["copilot"]?.usedByPeriod
        XCTAssertEqual(used?.weekly, 5)
        XCTAssertEqual(used?.twoHours, 5)
        XCTAssertEqual(used?.monthly, 45)
    }

    func testCodexResumeForkAndArchiveCountEachTurnOnce() async throws {
        let first = at(300), second = at(200), third = at(100)
        let parent = meta("parent") + codex(first, total: 100, last: 100) + codex(second, total: 150, last: 50)
        try write(".codex/sessions/rollout-1-parent.jsonl", parent)
        try write(".codex/sessions/rollout-2-copy.jsonl", parent)
        // A fork rewrites the replayed timestamps.
        try write(".codex/sessions/rollout-3-child.jsonl", meta("child", forkedFrom: "parent")
                  + codex(third, total: 100, last: 100) + codex(third, total: 150, last: 50)
                  + codex(third, total: 180, last: 30))
        // Totals carried into a new file count only the new turn.
        try write(".codex/archived_sessions/rollout-4-old.jsonl", meta("old") + codex(third, total: 5000, last: 7))
        let result = try await collect()
        XCTAssertEqual(result.openaiUsedTokens, 150 + 30 + 7)
    }

    func testGeminiEstimatesAreNotAddedToMeasuredCountsAndChatsDeduplicate() async throws {
        let time = at(60)
        try write(".gemini/antigravity/brain/a/.system_generated/logs/transcript.jsonl",
                  "{\"created_at\":\"\(time)\",\"content\":\"abcdefghijklmnopqrst\"}\n"
                  + "{\"created_at\":\"\(time)\",\"input_tokens\":100,\"output_tokens\":10}\n")
        let chat = "{\"messages\":[{\"id\":\"m1\",\"timestamp\":\"\(time)\",\"tokens\":{\"input\":5,\"output\":2,\"total\":7}}]}"
        try write(".gemini/tmp/p/chats/one.json", chat)
        try write(".gemini/tmp/p/chats/two.json", chat)
        let result = try await collect()
        XCTAssertEqual(result.geminiUsedTokens, 117)
    }

    func testCacheReadsOnlyAppendedBytesAndNoticesRewrites() async throws {
        let cache = UsageFileCache()
        let filler = String(repeating: claude(1, 0), count: 2000)
        let url = try write(".claude/a.jsonl", filler)
        var value = try await collect(cache: cache).providers?["claude"]?.usedByPeriod?.monthly
        XCTAssertEqual(value, 2000)

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        // The unterminated last line is counted now and again only once when completed.
        try handle.write(contentsOf: Data((claude(5, 0) + claude(7, 0).dropLast()).utf8))
        try handle.close()
        var limits = BoundedInput.Limits()
        limits.totalBytes = 8 * 1024
        let appended = try await collect(cache: cache, limits: limits)
        XCTAssertEqual(appended.providers?["claude"]?.usedByPeriod?.monthly, 2012)
        XCTAssertNil(appended.incompleteProviders)
        let again = try FileHandle(forWritingTo: url)
        try again.seekToEnd()
        try again.write(contentsOf: Data("\n".utf8))
        try again.close()
        value = try await collect(cache: cache, limits: limits).providers?["claude"]?.usedByPeriod?.monthly
        XCTAssertEqual(value, 2012)

        try write(".claude/a.jsonl", claude(3, 0))
        value = try await collect(cache: cache).providers?["claude"]?.usedByPeriod?.monthly
        XCTAssertEqual(value, 3)
    }

    func testExpiredOfficialQuotaIsUnavailableAndNoAllowanceIsInferred() {
        let now = Int(Date().timeIntervalSince1970)
        let expired = PeriodUsageMetric(period: .weekly, usedTokens: 50, limitTokens: 100,
                                        serverUsedPercent: 25, resetTimestamp: now - 1)
        XCTAssertFalse(expired.isRemainingAvailable)
        XCTAssertEqual(expired.remainingSource, .unavailable)
        let current = PeriodUsageMetric(period: .weekly, usedTokens: 50, limitTokens: 100,
                                        serverUsedPercent: 25, resetTimestamp: now + 600)
        XCTAssertEqual(current.remainingPercent, 75)
        XCTAssertFalse(current.hasTokenAllowance)
        XCTAssertEqual(current.effectiveLimitTokens, 0)
        XCTAssertEqual(current.remainingTokens, 0)
    }
}
