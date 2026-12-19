import Foundation
import AIMeterCore

/// Keeps the numbers parsed from each log so a refresh only reads what changed.
/// No line text or conversation content is retained.
final class UsageFileCache: @unchecked Sendable {
    static let shared = UsageFileCache()

    private struct Stamp: Equatable {
        var device: UInt64
        var inode: UInt64
        var size: Int64
        var seconds: Int
        var nanoseconds: Int

        init(_ url: URL) throws {
            var info = stat()
            guard Darwin.lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw BoundedInput.Failure.file
            }
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(info.st_ino)
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private struct Entry {
        var stamp: Stamp
        var resume: BoundedInput.LineResume?
        var records: Any
        /// Records from a final line that was not yet terminated.
        var tail: Any
        var skipped: Int
        var used: TimeInterval
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    private func entry(_ key: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        entries[key]?.used = ProcessInfo.processInfo.systemUptime
        return entries[key]
    }

    private func store(_ entry: Entry, for key: String) {
        lock.lock(); defer { lock.unlock() }
        entries[key] = entry
    }

    /// Drop files that no recent collection asked for.
    func prune(unusedFor age: TimeInterval = 3600) {
        lock.lock(); defer { lock.unlock() }
        let limit = ProcessInfo.processInfo.systemUptime - age
        entries = entries.filter { $0.value.used >= limit }
    }

    func lineRecords<Record>(_ url: URL, kind: String, markers: [String],
                             includingFirstLine: Bool = false, input: BoundedInput,
                             report: LocalUsageCollector.ScanReport?,
                             parse: (String) throws -> Record?) throws -> [Record] {
        try input.check()
        let key = "\(kind)|\(input.limits.lineBytes)|\(input.limits.fileBytes)|\(url.path)"
        let stamp = try Stamp(url)
        let old = entry(key)
        if let old, old.stamp == stamp, let records = old.records as? [Record], let tail = old.tail as? [Record] {
            report?.skipped += old.skipped
            return tail.isEmpty ? records : records + tail
        }
        var records: [Record] = []
        var tail: [Record] = []
        var skipped = 0
        var carried = 0
        // Only a file that grew can have been appended to.
        let resume = old.flatMap { $0.stamp.size < stamp.size ? $0.resume : nil }
        let position = try input.lines(
            at: url, containingAny: markers, resume: resume, includingFirstLine: includingFirstLine,
            onResume: { resumed in
                guard resumed, let old, let previous = old.records as? [Record] else { return }
                records = previous
                carried = old.skipped
            },
            onSkipped: report.map { _ in { skipped += 1 } }
        ) { line, terminated in
            guard let record = try parse(line) else { return }
            if terminated { records.append(record) } else { tail.append(record) }
        }
        skipped += carried
        report?.skipped += skipped
        store(Entry(stamp: stamp, resume: position, records: records, tail: tail, skipped: skipped,
                    used: ProcessInfo.processInfo.systemUptime), for: key)
        return tail.isEmpty ? records : records + tail
    }

    /// For documents rewritten as a whole.
    func wholeFile<Record>(_ url: URL, kind: String, input: BoundedInput,
                           parse: (Data) throws -> [Record]) throws -> [Record] {
        try input.check()
        let key = "\(kind)|\(input.limits.jsonBytes)|\(input.limits.fileBytes)|\(url.path)"
        let stamp = try Stamp(url)
        if let old = entry(key), old.stamp == stamp, let records = old.records as? [Record] { return records }
        let records = try parse(try input.data(at: url))
        store(Entry(stamp: stamp, resume: nil, records: records, tail: [Record](), skipped: 0,
                    used: ProcessInfo.processInfo.systemUptime), for: key)
        return records
    }
}
