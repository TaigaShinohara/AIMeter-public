import XCTest
import AIMeterCore
@testable import AIMeter

final class CollectionCapacityTests: XCTestCase {
    func testLargeMonthlyHistoryStreamsAndStillPreservesSnapshotAtBudgetFailure() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        // Four 80 MiB files exceed both the old per-file and combined scan budgets.
        // The large content is synthetic non-usage data, never a personal log.
        let prefix = "{\"type\":\"response_item\",\"text\":\""
        let suffix = "\"}\n"
        let ignoredLine = Data((prefix + String(repeating: "x", count: 16 * 1024 - prefix.utf8.count - suffix.utf8.count) + suffix).utf8)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        for index in 0..<4 {
            // Distinct totals: identical events in two files are treated as copies.
            let usage = Data("{\"timestamp\":\"\(timestamp)\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":\(9 + index),\"output_tokens\":2}}}}\n".utf8)
            let file = sessions.appendingPathComponent("session-\(index).jsonl")
            XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
            let handle = try FileHandle(forWritingTo: file)
            for _ in 0..<(80 * 1024 * 1024 / ignoredLine.count) { try handle.write(contentsOf: ignoredLine) }
            try handle.write(contentsOf: usage)
            try handle.close()
        }
        let destination = home.appendingPathComponent("usage.json")
        // This test covers byte budgets, not speed. Keep the default byte limits
        // but relax the wall-clock deadline, which a loaded machine can exceed
        // while streaming 320 MiB.
        var unhurried = BoundedInput.Limits()
        unhurried.seconds = 600
        let collected = try await LocalUsageCollector.collectAndSave(targetFileURL: destination, home: home, limits: unhurried)
        XCTAssertEqual(collected.openaiUsedTokens, 50)
        var restricted = unhurried
        restricted.totalBytes = 8 * 1024 * 1024
        // A fresh cache must read everything again and hit the finite budget.
        let limited = try await LocalUsageCollector.collectAndSave(targetFileURL: destination, home: home,
                                                                   limits: restricted, cache: UsageFileCache())
        XCTAssertEqual(limited.openaiUsedTokens, 50)
        XCTAssertEqual(limited.incompleteProviders, ["openai"])
    }
}
