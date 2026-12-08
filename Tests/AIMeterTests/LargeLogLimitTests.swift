import XCTest
@testable import AIMeterCore

final class LargeLogLimitTests: XCTestCase {
    /// A sparse file stands in for a long history without writing its size to disk.
    func testLogAboveThePreviousFileLimitIsStillRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: 129 * 1024 * 1024)
        try handle.write(contentsOf: Data("\n{\"usage\":1}\n".utf8))
        try handle.close()

        var lines: [String] = []
        try BoundedInput().lines(at: url, containing: "\"usage\"", onSkipped: {}) { lines.append($0) }
        XCTAssertEqual(lines, ["{\"usage\":1}"])
    }
}
