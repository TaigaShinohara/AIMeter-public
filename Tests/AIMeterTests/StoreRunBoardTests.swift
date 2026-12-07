import XCTest
import AIMeterCore
@testable import AIMeter

final class StoreRunBoardTests: XCTestCase {
    private func usage(openAI: Int = 0, gemini: Int = 0) -> LocalUsageData {
        var data = LocalUsageData()
        data.openaiUsedTokens = openAI
        data.geminiUsedTokens = gemini
        return data
    }

    func testFailureIsReportedAndKeepsOnlyThePreviousValue() {
        var board = StoreRunBoard()
        board.apply([.init(serviceID: "openai", state: .measuredComplete, usage: usage(openAI: 5)),
                     .init(serviceID: "gemini", state: .failed)])
        XCTAssertTrue(board.hasUsage("openai"))
        // A service that never produced a value is not shown as zero.
        XCTAssertFalse(board.hasUsage("gemini"))
        XCTAssertEqual(board.errorMessage?.contains("Gemini"), true)

        board.apply([.init(serviceID: "openai", state: .failed, exceededLimit: true)])
        XCTAssertEqual(board.usageData?.openaiUsedTokens, 5)
        XCTAssertTrue(board.hasStaleValue)
        XCTAssertEqual(board.errorMessage?.contains("上限"), true)

        board.apply([.init(serviceID: "openai", state: .needsReselection)])
        XCTAssertNil(board.usageData)
    }

    func testValuesOfBothServicesAreMergedAndForgottenSeparately() {
        var board = StoreRunBoard()
        board.apply([.init(serviceID: "openai", state: .measuredComplete, usage: usage(openAI: 5)),
                     .init(serviceID: "gemini", state: .measuredComplete, usage: usage(gemini: 7))])
        XCTAssertEqual(board.usageData?.openaiUsedTokens, 5)
        XCTAssertEqual(board.usageData?.geminiUsedTokens, 7)
        XCTAssertNil(board.errorMessage)
        board.forget("openai")
        XCTAssertNil(board.usageData?.openaiUsedTokens)
        XCTAssertFalse(board.hasUsage("openai"))
    }

    func testReferenceOnlyAndMissingDataAreNotErrors() {
        var board = StoreRunBoard()
        board.apply([.init(serviceID: "claude", state: .referenceOnly),
                     .init(serviceID: "copilot", state: .noData),
                     .init(serviceID: "openai", state: .notSelected)])
        XCTAssertNil(board.errorMessage)
        XCTAssertNil(board.usageData)
    }

    func testOnlyConnectedSourcesAreOffered() {
        XCTAssertEqual(StoreSourceCatalog.connectedService(id: "gemini")?.sources.map(\.id), ["gemini.chats"])
        XCTAssertNil(StoreSourceCatalog.connectedService(id: "cursor"))
    }
}
