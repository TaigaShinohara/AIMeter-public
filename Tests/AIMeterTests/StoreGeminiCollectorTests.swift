import XCTest
import Foundation
import Darwin
import AIMeterCore
@testable import AIMeter

final class StoreGeminiCollectorTests: XCTestCase {
    private var root: URL!
    private var brain: URL { root.appendingPathComponent("brain") }
    private var chats: URL { root.appendingPathComponent("tmp") }
    private let now = Date()
    private var timestamp: String { ISO8601DateFormatter().string(from: now.addingTimeInterval(-60)) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func write(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func collect(brain selectedBrain: Bool = true, chats selectedChats: Bool = true,
                         limits: StoreGeminiCollector.Limits = .init()) throws -> StoreGeminiCollector.Result {
        let b = selectedBrain ? Darwin.open(brain.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1
        let c = selectedChats ? Darwin.open(chats.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1
        defer { if b >= 0 { Darwin.close(b) }; if c >= 0 { Darwin.close(c) } }
        if selectedBrain && b < 0 || selectedChats && c < 0 { throw StoreSafeFileTree.Failure.invalidRoot }
        return try StoreGeminiCollector.collect(brainFD: selectedBrain ? b : nil, chatsFD: selectedChats ? c : nil,
                                                limits: limits, now: now)
    }
    func testMatchesExistingDeduplicationAndChatCalculation() throws {
        let first = "{\"created_at\":\"\(timestamp)\",\"input_tokens\":1000000,\"cache_read_tokens\":500000,\"output_tokens\":250000,\"metadata\":{\"a\":1,\"b\":2}}"
        let reordered = "{\"metadata\":{\"b\":2,\"a\":1},\"output_tokens\":250000,\"input_tokens\":1000000,\"cache_read_tokens\":500000,\"created_at\":\"\(timestamp)\"}"
        try write(brain.appendingPathComponent("session/.system_generated/logs/transcript.jsonl"), first + "\n" + first)
        try write(brain.appendingPathComponent("session/.system_generated/logs/transcript_full.jsonl"), reordered)
        let chat = "{\"messages\":[{\"timestamp\":\"\(timestamp)\",\"tokens\":{\"total\":110,\"input\":100,\"cached\":20,\"output\":10}}]}"
        try write(chats.appendingPathComponent("a/chats/session.json"), chat)
        let result = try collect()
        let direct = try LocalUsageCollector.collectStoreSources(["gemini.brain": brain, "gemini.chats": chats], home: root, now: now)
        XCTAssertEqual(result.brain, .complete)
        XCTAssertEqual(result.chats, .complete)
        XCTAssertEqual(result.used, direct.geminiUsedByPeriod)
        XCTAssertEqual(result.cost, direct.geminiCostUSD)
        XCTAssertEqual(result.used.monthly, 2_600_092)
        XCTAssertFalse(result.brainUsesEstimate)
    }
    func testSelectionAndInvalidPartialStates() throws {
        let row = "{\"created_at\":\"\(timestamp)\",\"input_tokens\":12,\"output_tokens\":1}"
        try write(brain.appendingPathComponent("s/transcript.jsonl"), row + "\n{bad}")
        try write(chats.appendingPathComponent("a/chats/bad.json"), "{bad}")
        let result = try collect()
        XCTAssertEqual(result.brain, .partial)
        XCTAssertEqual(result.chats, .invalid)
        XCTAssertEqual(try collect(brain: false, chats: false).brain, .unselected)
        XCTAssertEqual(try collect(brain: true, chats: false).chats, .unselected)
        XCTAssertEqual(try collect(brain: false, chats: true).used.monthly, 0)
    }
    func testSharedByteBudgetAndPerFormatLimitsFailClosed() throws {
        let row = "{\"created_at\":\"\(timestamp)\",\"input_tokens\":12,\"output_tokens\":1}"
        let chat = "{\"messages\":[{\"timestamp\":\"\(timestamp)\",\"tokens\":{\"total\":1}}]}"
        try write(brain.appendingPathComponent("s/transcript.jsonl"), row)
        try write(chats.appendingPathComponent("a/chats/x.json"), chat)
        var limits = StoreGeminiCollector.Limits()
        limits.tree.totalBytes = row.utf8.count + chat.utf8.count - 1
        XCTAssertThrowsError(try collect(limits: limits))
        limits.tree.totalBytes = 10_000
        limits.jsonBytes = chat.utf8.count - 1
        XCTAssertEqual(try collect(limits: limits).chats, .invalid)
        limits.jsonBytes = 10_000
        limits.tree.lineBytes = row.utf8.count - 1
        XCTAssertEqual(try collect(limits: limits).brain, .invalid)
    }

    func testCopiedChatMessagesAreCountedOnce() throws {
        let chat = "{\"messages\":[{\"id\":\"m1\",\"timestamp\":\"\(timestamp)\",\"tokens\":{\"total\":110,\"input\":100,\"cached\":20,\"output\":10}}]}"
        try write(chats.appendingPathComponent("a/chats/one.json"), chat)
        try write(chats.appendingPathComponent("a/chats/copy.json"), chat)
        XCTAssertEqual(try collect(brain: false).used.monthly, 92)
    }

    func testBrainSeparatesValidZeroMissingValuesAndTextEstimate() throws {
        let zero = "{\"created_at\":\"\(timestamp)\",\"input_tokens\":0,\"output_tokens\":0}"
        let missing = "{\"created_at\":\"\(timestamp)\"}"
        let estimate = "{\"created_at\":\"\(timestamp)\",\"content\":\"abcdefgh\"}"
        let file = brain.appendingPathComponent("s/transcript.jsonl")
        try write(file, zero)
        let onlyZero = try collect(chats: false)
        XCTAssertEqual(onlyZero.brain, .complete)
        XCTAssertEqual(onlyZero.used.monthly, 0)
        try write(file, zero + "\n" + missing + "\n" + estimate)
        let mixed = try collect(chats: false)
        XCTAssertEqual(mixed.brain, .partial)
        XCTAssertEqual(mixed.used.monthly, 2)
        XCTAssertTrue(mixed.brainUsesEstimate)
    }

    func testEmptySelectedFolderIsNotTheSameAsInvalidData() throws {
        let empty = try collect()
        XCTAssertEqual(empty.brain, .notDetected)
        XCTAssertEqual(empty.chats, .notDetected)
        XCTAssertFalse(empty.brainUsesEstimate)
        try write(brain.appendingPathComponent("s/transcript.jsonl"), "{bad}")
        XCTAssertEqual(try collect(chats: false).brain, .invalid)
    }

    func testEstimateFlagReflectsCurrentDeduplicatedRows() throws {
        let old = ISO8601DateFormatter().string(from: now.addingTimeInterval(-31 * 86400))
        let estimate = "{\"created_at\":\"\(timestamp)\",\"content\":\"abcdefgh\"}"
        let expired = "{\"created_at\":\"\(old)\",\"content\":\"abcdefgh\"}"
        let dir = brain.appendingPathComponent("s/.system_generated/logs")
        try write(dir.appendingPathComponent("transcript.jsonl"), expired)
        XCTAssertFalse(try collect(chats: false).brainUsesEstimate)
        try write(dir.appendingPathComponent("transcript.jsonl"), estimate)
        try write(dir.appendingPathComponent("transcript_full.jsonl"), estimate)
        let current = try collect(chats: false)
        XCTAssertTrue(current.brainUsesEstimate)
        XCTAssertEqual(current.used.monthly, 2)
    }

    func testChatsKeepValidMessagesWhenOtherEntriesAreInvalid() throws {
        let chat = """
        {"messages":[{"timestamp":"\(timestamp)","tokens":{"total":110,"input":100,"cached":20,"output":10}},null,{"tokens":"bad"},{"role":"user"}]}
        """
        try write(chats.appendingPathComponent("a/chats/session.json"), chat)
        let result = try collect(brain: false)
        XCTAssertEqual(result.chats, .partial)
        XCTAssertEqual(result.used.monthly, 92)
    }

    func testNullCachedTokensDoNotBecomeACompleteZeroCache() throws {
        let chat = """
        {"messages":[{"timestamp":"\(timestamp)","tokens":{"total":110,"input":100,"cached":null,"output":10}}]}
        """
        try write(chats.appendingPathComponent("a/chats/session.json"), chat)
        let result = try collect(brain: false)
        XCTAssertEqual(result.chats, .invalid)
    }

    func testEntryAndFileBudgetsAreSharedAcrossRoots() throws {
        let row = "{\"created_at\":\"\(timestamp)\",\"input_tokens\":1,\"output_tokens\":0}"
        let chat = "{\"messages\":[{\"timestamp\":\"\(timestamp)\",\"tokens\":{\"total\":1,\"input\":1,\"output\":0}}]}"
        try write(brain.appendingPathComponent("s/transcript.jsonl"), row)
        try write(chats.appendingPathComponent("s/chats/session.json"), chat)
        var limits = StoreGeminiCollector.Limits()
        limits.tree.entries = 3 // Each root individually fits; their total does not.
        XCTAssertThrowsError(try collect(limits: limits))
        limits.tree.entries = 100
        limits.tree.files = 1 // Both selected files must share this budget.
        XCTAssertThrowsError(try collect(limits: limits))
    }

    // MARK: - Separated per-input totals (stage 6, Gemini slice)

    func testSeparatedTotalsKeepBrainAndChatsApart() throws {
        let brainRow = "{\"created_at\":\"\(timestamp)\",\"input_tokens\":1000000,\"cache_read_tokens\":500000,\"output_tokens\":250000}"
        try write(brain.appendingPathComponent("s/transcript.jsonl"), brainRow)
        let chat = "{\"messages\":[{\"timestamp\":\"\(timestamp)\",\"tokens\":{\"total\":1100000,\"input\":1000000,\"cached\":200000,\"output\":100000}}]}"
        try write(chats.appendingPathComponent("a/chats/session.json"), chat)
        let result = try collect()
        // Brain: 1,000,000 + 250,000 + 500,000 / 10 = 1,300,000.
        XCTAssertEqual(result.brainUsed.monthly, 1_300_000)
        // Chats: (1,000,000 - 200,000) + 100,000 + 200,000 / 10 = 920,000.
        XCTAssertEqual(result.chatsUsed.monthly, 920_000)
        // The combined totals remain the element-wise sum of the two.
        XCTAssertEqual(result.used.monthly, 2_220_000)
        XCTAssertEqual(result.brainCost, 2.66)
        XCTAssertEqual(result.chatsCost, 1.56)
        XCTAssertEqual(result.cost, 4.22)
    }

    func testEstimateBrainRecordsStayOutOfChatsTotals() throws {
        let estimate = "{\"created_at\":\"\(timestamp)\",\"content\":\"abcdefgh\"}"
        try write(brain.appendingPathComponent("s/transcript.jsonl"), estimate)
        let chat = "{\"messages\":[{\"timestamp\":\"\(timestamp)\",\"tokens\":{\"total\":110,\"input\":100,\"cached\":20,\"output\":10}}]}"
        try write(chats.appendingPathComponent("a/chats/session.json"), chat)
        let result = try collect()
        XCTAssertTrue(result.brainUsesEstimate)
        // The text-length estimate (8 characters / 4 = 2) lands in the
        // brain totals only; the chats totals are untouched by it.
        XCTAssertEqual(result.brainUsed.monthly, 2)
        XCTAssertEqual(result.chatsUsed.monthly, 92)
        XCTAssertEqual(result.used.monthly, 94)
    }

    func testChatsOnlyRunMatchesSeparatedChatsTotals() throws {
        let brainRow = "{\"created_at\":\"\(timestamp)\",\"input_tokens\":1000000,\"cache_read_tokens\":500000,\"output_tokens\":250000}"
        try write(brain.appendingPathComponent("s/transcript.jsonl"), brainRow)
        let chat = "{\"messages\":[{\"timestamp\":\"\(timestamp)\",\"tokens\":{\"total\":110,\"input\":100,\"cached\":20,\"output\":10}}]}"
        try write(chats.appendingPathComponent("a/chats/session.json"), chat)
        let both = try collect()
        let chatsOnly = try collect(brain: false)
        XCTAssertEqual(chatsOnly.brain, .unselected)
        // A chats-only run — what the Store pipeline performs — yields
        // exactly the separated chats totals of a combined run.
        XCTAssertEqual(chatsOnly.used, both.chatsUsed)
        XCTAssertEqual(chatsOnly.cost, both.chatsCost)
    }
}
