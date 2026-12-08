import Darwin
import Foundation
import XCTest
@testable import AIMeter

final class StoreSelectionIdentityTests: XCTestCase {
    func testCodableRoundTripPreservesAllFields() throws {
        let identity = StoreSelectionIdentity(
            fileResourceIdentifier: Data([0x00, 0x01, 0xFE, 0xFF]),
            volumeIdentifier: Data("volume".utf8),
            device: 1_677_721_604, inode: 9_007_199_254_740_993, kind: .file)
        let data = try JSONEncoder().encode(identity)
        XCTAssertEqual(try JSONDecoder().decode(StoreSelectionIdentity.self, from: data), identity)
    }

    func testCaptureRecordsDirectoryIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIMeterIdentityTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let identity = try XCTUnwrap(StoreSelectionIdentity.capture(url: directory))
        XCTAssertEqual(identity.kind, .directory)
        XCTAssertFalse(identity.fileResourceIdentifier.isEmpty)
        XCTAssertNotEqual(identity.inode, 0)
        // Capturing the same directory again yields the same identity.
        XCTAssertEqual(StoreSelectionIdentity.capture(url: directory), identity)
    }

    func testCaptureRecordsFileIdentity() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIMeterIdentityTests-" + UUID().uuidString + ".json")
        try Data("{}".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let identity = try XCTUnwrap(StoreSelectionIdentity.capture(url: file))
        XCTAssertEqual(identity.kind, .file)
        XCTAssertFalse(identity.fileResourceIdentifier.isEmpty)
        XCTAssertNotEqual(identity.inode, 0)
    }

    func testCaptureDistinguishesSiblingTargets() throws {
        let first = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIMeterIdentityTests-" + UUID().uuidString, isDirectory: true)
        let second = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIMeterIdentityTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let firstIdentity = try XCTUnwrap(StoreSelectionIdentity.capture(url: first))
        let secondIdentity = try XCTUnwrap(StoreSelectionIdentity.capture(url: second))
        XCTAssertNotEqual(firstIdentity.fileResourceIdentifier, secondIdentity.fileResourceIdentifier)
        XCTAssertNotEqual(firstIdentity.inode, secondIdentity.inode)
    }

    func testCaptureReturnsNilForMissingTarget() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIMeterIdentityTests-missing-" + UUID().uuidString, isDirectory: true)
        XCTAssertNil(StoreSelectionIdentity.capture(url: missing))
    }

    func testMatchesRequiresEveryRecordedComponent() {
        let identity = StoreSelectionIdentity(
            fileResourceIdentifier: Data("file".utf8), volumeIdentifier: Data("volume".utf8),
            volumeUUID: "uuid", device: 42, inode: 1001, kind: .directory)
        XCTAssertTrue(identity.matches(identity))
        XCTAssertFalse(identity.matches(nil))
        // The same inode and kind on another volume is a different target.
        var other = identity
        other.volumeUUID = "other"
        XCTAssertFalse(identity.matches(other))
        other.volumeUUID = nil
        XCTAssertFalse(identity.matches(other))
        XCTAssertFalse(other.matches(other))
        XCTAssertFalse(identity.matches(StoreSelectionIdentity(
            fileResourceIdentifier: Data("file".utf8), volumeIdentifier: Data("volume".utf8),
            volumeUUID: "uuid", device: 42, inode: 1002, kind: .directory)))
        XCTAssertFalse(identity.matches(StoreSelectionIdentity(
            fileResourceIdentifier: Data("file".utf8), volumeIdentifier: Data("volume".utf8),
            volumeUUID: "uuid", device: 42, inode: 1001, kind: .file)))
    }

    /// Apple keeps neither the opaque identifiers nor the device number across
    /// restarts, so a restarted Mac must not ask for the folder again.
    func testMatchesIgnoresValuesThatChangeAcrossRestarts() {
        let recorded = StoreSelectionIdentity(
            fileResourceIdentifier: Data("before".utf8), volumeIdentifier: Data("before".utf8),
            volumeUUID: "uuid", device: 42, inode: 1001, kind: .directory)
        XCTAssertTrue(recorded.matches(StoreSelectionIdentity(
            fileResourceIdentifier: Data("after".utf8), volumeIdentifier: Data("after".utf8),
            volumeUUID: "uuid", device: 43, inode: 1001, kind: .directory)))
    }

    func testMatchesDescriptorComparesInodeAndFileID() {
        let identity = StoreSelectionIdentity(
            fileResourceIdentifier: Data("file".utf8), volumeIdentifier: nil,
            device: 42, inode: 1001, kind: .file)
        XCTAssertTrue(identity.matchesDescriptor(inode: 1001, fileID: 1001))
        XCTAssertFalse(identity.matchesDescriptor(inode: 1002, fileID: 1002))
        // The descriptor's own file ID disagrees even though fstat agrees.
        XCTAssertFalse(identity.matchesDescriptor(inode: 1001, fileID: 1002))
    }

    func testDescriptorFileIDMatchesRecordedInode() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIMeterIdentityTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let identity = try XCTUnwrap(StoreSelectionIdentity.capture(url: directory))
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }
        XCTAssertEqual(StoreSelectionIdentity.descriptorFileID(fd), identity.inode)
        XCTAssertTrue(identity.matchesDescriptor(inode: identity.inode,
                                                 fileID: try XCTUnwrap(StoreSelectionIdentity.descriptorFileID(fd))))
    }
}
