import XCTest
import AIMeterCore

final class FormatRemainingTimeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func text(afterSeconds seconds: Double) -> String? {
        formatRemainingTime(from: Int(now.timeIntervalSince1970 + seconds), now: now)
    }

    func testUnitBoundariesCarryInsteadOfPrintingSixtyMinutesOrTwentyFourHours() {
        XCTAssertEqual(text(afterSeconds: 3_570), "あと1時間")      // 59.5 min rounds up
        XCTAssertEqual(text(afterSeconds: 86_370), "あと1日")       // 23h 59.5m rounds up
        XCTAssertEqual(text(afterSeconds: 3_600 + 60), "あと1時間1分")
        XCTAssertEqual(text(afterSeconds: 86_400 + 3_600), "あと1日1時間")
    }

    func testOrdinaryValuesAreUnchanged() {
        XCTAssertEqual(text(afterSeconds: 30), "あと1分")
        XCTAssertEqual(text(afterSeconds: 20 * 60), "あと20分")
        XCTAssertEqual(text(afterSeconds: 4_800), "あと1時間20分")
        XCTAssertEqual(text(afterSeconds: 0), "即時リセット")
    }
}
