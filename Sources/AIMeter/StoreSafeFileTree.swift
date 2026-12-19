import Foundation
import Darwin

/// Experimental fd-relative reader. The caller holds the security scope for the
/// root until this operation returns. It does not establish source validity or
/// whether the files are suitable for any particular collector. Hard links and
/// mounted filesystems can expose data whose provenance is outside the tree.
/// The visitor reads selected files from borrowed descriptors without reopening paths.
enum StoreSafeFileTree {
    struct Limits {
        // Same order of magnitude as the direct collector's `BoundedInput`:
        // real agent logs reach hundreds of megabytes.
        var entries = 100_000
        var depth = 32
        var files = 5_000
        var fileBytes = 128 * 1024 * 1024
        var totalBytes = 1024 * 1024 * 1024
        var lineBytes = 1024 * 1024
        var seconds: TimeInterval = 60
    }

    struct File: Equatable {
        let components: [String]
        let data: Data
    }

    struct Metadata: Equatable {
        let size: Int64
        let device: UInt64
        let inode: UInt64
        let permissions: UInt16
        let modificationTime: Date
        let changeSeconds: Int64
        let changeNanoseconds: Int64

        fileprivate init(_ value: stat) {
            size = value.st_size
            device = UInt64(truncatingIfNeeded: value.st_dev)
            inode = UInt64(value.st_ino)
            permissions = UInt16(value.st_mode & 0o7777)
            modificationTime = Date(timeIntervalSince1970: Double(value.st_mtimespec.tv_sec) + Double(value.st_mtimespec.tv_nsec) / 1_000_000_000)
            changeSeconds = Int64(value.st_ctimespec.tv_sec)
            changeNanoseconds = Int64(value.st_ctimespec.tv_nsec)
        }
    }

    enum Failure: Error, Equatable {
        case invalidRoot, invalidEntry, io, limit, cancelled
    }

    /// `beforeOpen` exists to exercise replacement races deterministically.
    /// It is called after inspecting a child and before opening it relative to
    /// its already-open parent. The returned data is never read by pathname.
    /// Selection closures receive relative components and no-follow metadata;
    /// they can be called again after open and should be side-effect free.
    static func read(rootDirectoryFD: Int32, limits: Limits = Limits(),
                     includeFile: ([String], Metadata) -> Bool,
                     descendDirectory: ([String], Metadata) -> Bool,
                     cancelled: () -> Bool = { Task.isCancelled },
                     onEntry: () throws -> Void = {},
                     onFile: () throws -> Void = {},
                     beforeOpen: ([String]) throws -> Void = { _ in },
                     visitFile: (([String], Metadata, () throws -> Data) throws -> Void)? = nil,
                     finishFile: ((_ accepted: Bool) throws -> Void)? = nil) throws -> [File] {
        guard limits.entries > 0, limits.depth >= 0,
              limits.files > 0, limits.fileBytes >= 0, limits.totalBytes >= 0, limits.lineBytes >= 0,
              limits.seconds > 0, limits.seconds.isFinite else { throw Failure.invalidRoot }
        // In particular, AT_FDCWD is negative: it must never turn an invalid
        // input into access to the process's current working directory.
        var callerStat = stat()
        guard rootDirectoryFD >= 0, fstat(rootDirectoryFD, &callerStat) == 0,
              callerStat.st_mode & S_IFMT == S_IFDIR else { throw Failure.invalidRoot }
        let heldFD = fcntl(rootDirectoryFD, F_DUPFD_CLOEXEC, 0)
        guard heldFD >= 0 else { throw Failure.invalidRoot }
        defer { Darwin.close(heldFD) }
        var heldStat = stat()
        guard fstat(heldFD, &heldStat) == 0, heldStat.st_mode & S_IFMT == S_IFDIR,
              heldStat.st_dev == callerStat.st_dev, heldStat.st_ino == callerStat.st_ino else {
            throw Failure.invalidRoot
        }
        let rootFD = openat(heldFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw Failure.invalidRoot }
        defer { Darwin.close(rootFD) }
        var rootStat = stat()
        guard fstat(rootFD, &rootStat) == 0, rootStat.st_mode & S_IFMT == S_IFDIR,
              rootStat.st_dev == heldStat.st_dev, rootStat.st_ino == heldStat.st_ino else {
            throw Failure.invalidRoot
        }

        let deadline = ProcessInfo.processInfo.systemUptime + limits.seconds
        var entryCount = 0
        var fileCount = 0
        var totalBytes = 0
        var result: [File] = []

        func check() throws {
            guard !cancelled() else { throw Failure.cancelled }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.limit }
        }

        func scan(_ directoryFD: Int32, components: [String]) throws {
            try check()
            // fdopendir owns its fd; open a separate file description so its
            // directory offset never changes the caller's descriptor.
            let iteratorFD = openat(directoryFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard iteratorFD >= 0 else { throw Failure.io }
            guard let directory = fdopendir(iteratorFD) else {
                Darwin.close(iteratorFD)
                throw Failure.io
            }
            defer { closedir(directory) }
            while true {
                try check()
                errno = 0
                guard let entry = readdir(directory) else {
                    if errno != 0 { throw Failure.io }
                    break
                }
                let name: String? = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                        String(validatingUTF8: $0)
                    }
                }
                guard let name, !name.contains("/") else { throw Failure.invalidEntry }
                if name == "." || name == ".." { continue }
                guard entryCount < limits.entries else { throw Failure.limit }
                entryCount += 1
                try onEntry()
                let path = components + [name]
                var observed = stat()
                if fstatat(directoryFD, name, &observed, AT_SYMLINK_NOFOLLOW) != 0 {
                    // An entry removed while listing is not a failed scan.
                    if finishFile != nil, errno == ENOENT { continue }
                    throw Failure.io
                }
                let mode = observed.st_mode & S_IFMT
                if mode == S_IFLNK { continue }
                guard mode == S_IFDIR || mode == S_IFREG else { continue }
                let selected = mode == S_IFDIR ? descendDirectory(path, Metadata(observed)) : includeFile(path, Metadata(observed))
                if !selected { continue }
                if mode == S_IFDIR, path.count > limits.depth { throw Failure.limit }
                if mode == S_IFREG {
                    guard fileCount < limits.files else { throw Failure.limit }
                    fileCount += 1
                    try onFile()
                }
                try beforeOpen(path)
                try check()
                let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (mode == S_IFDIR ? O_DIRECTORY : 0)
                let childFD = openat(directoryFD, name, flags)
                if childFD < 0, finishFile != nil, mode == S_IFREG, errno == ENOENT {
                    try finishFile?(false)
                    continue
                }
                guard childFD >= 0 else { throw Failure.io }
                defer { Darwin.close(childFD) }
                var actual = stat()
                guard fstat(childFD, &actual) == 0, actual.st_mode & S_IFMT == mode,
                      actual.st_dev == observed.st_dev, actual.st_ino == observed.st_ino else {
                    throw Failure.invalidEntry
                }
                let stillSelected = mode == S_IFDIR ? descendDirectory(path, Metadata(actual)) : includeFile(path, Metadata(actual))
                guard stillSelected else { throw Failure.invalidEntry }
                if mode == S_IFDIR {
                    try scan(childFD, components: path)
                } else {
                    // With `finishFile`, one oversized file is left out and
                    // reported instead of failing the whole selection.
                    if let finishFile, actual.st_size > Int64(limits.fileBytes) {
                        try finishFile(false)
                        continue
                    }
                    guard actual.st_size >= 0, actual.st_size <= Int64(limits.fileBytes) else { throw Failure.limit }
                    // Refuse the whole selected file before reading when the
                    // remaining shared byte budget cannot contain it.
                    guard actual.st_size <= Int64(limits.totalBytes - totalBytes) else { throw Failure.limit }
                    var consumed = 0
                    var reachedEOF = false
                    var readBuffer = [UInt8](repeating: 0, count: min(32 * 1024, Int(actual.st_size)))
                    func nextChunk() throws -> Data {
                        try check()
                        if reachedEOF { return Data() }
                        let remaining = Int(actual.st_size) - consumed
                        if remaining == 0 { reachedEOF = true; return Data() }
                        let amount = min(readBuffer.count, remaining, limits.fileBytes - consumed,
                                         limits.totalBytes - totalBytes)
                        guard amount > 0 else { throw Failure.limit }
                        let count = readBuffer.withUnsafeMutableBytes { bytes in
                            Darwin.read(childFD, bytes.baseAddress, amount)
                        }
                        guard count >= 0 else { throw Failure.io }
                        // An early EOF means the observed file could not be
                        // consumed as advertised; do not return a complete result.
                        if count == 0 {
                            guard finishFile != nil else { throw Failure.invalidEntry }
                            reachedEOF = true
                            return Data()
                        }
                        guard count <= limits.fileBytes - consumed,
                              count <= limits.totalBytes - totalBytes else { throw Failure.limit }
                        consumed += count
                        totalBytes += count
                        return readBuffer.withUnsafeBytes { bytes in
                            Data(bytes: bytes.baseAddress!, count: count)
                        }
                    }
                    // A live log keeps growing while it is read. The bytes
                    // present at open stay valid when the file only grew:
                    // same entity, longer, and the snapshot's tail untouched.
                    var tail: [UInt8] = []
                    tail.reserveCapacity(128)
                    func isUnchangedOrAppended() -> Bool {
                        var after = stat()
                        guard fstat(childFD, &after) == 0 else { return false }
                        if Metadata(after) == Metadata(actual) { return true }
                        guard after.st_dev == actual.st_dev, after.st_ino == actual.st_ino,
                              after.st_mode == actual.st_mode, after.st_size > actual.st_size else { return false }
                        var buffer = [UInt8](repeating: 0, count: tail.count)
                        let count = buffer.withUnsafeMutableBytes {
                            pread(childFD, $0.baseAddress, $0.count, actual.st_size - off_t(tail.count))
                        }
                        return count == tail.count && buffer == tail
                    }
                    func trackedChunk() throws -> Data {
                        let chunk = try nextChunk()
                        if !chunk.isEmpty {
                            if chunk.count >= 64 {
                                tail.removeAll(keepingCapacity: true)
                                tail.append(contentsOf: chunk.suffix(64))
                            } else {
                                tail.append(contentsOf: chunk)
                                if tail.count > 64 {
                                    tail.removeFirst(tail.count - 64)
                                }
                            }
                        }
                        return chunk
                    }
                    if let visitFile {
                        try visitFile(path, Metadata(actual), trackedChunk)
                        guard reachedEOF else { throw Failure.invalidEntry }
                        let accepted = isUnchangedOrAppended()
                        if let finishFile { try finishFile(accepted) }
                        else if !accepted { throw Failure.invalidEntry }
                    } else {
                        var data = Data()
                        while true {
                            let chunk = try trackedChunk()
                            if chunk.isEmpty { break }
                            data.append(chunk)
                        }
                        guard isUnchangedOrAppended() else { throw Failure.invalidEntry }
                        result.append(File(components: path, data: data))
                    }
                }
            }
        }

        try scan(rootFD, components: [])
        return result.sorted { $0.components.lexicographicallyPrecedes($1.components) }
    }

    /// Splits one borrowed file into lines without holding the whole file.
    /// A line over `limit` is dropped and reported with whether it carried one
    /// of the markers, so a huge unrelated record cannot fail the scan. A final
    /// unterminated JSON object that does not parse is a record still being
    /// written and is ignored.
    private static func newline(in data: Data, from start: Data.Index) -> Data.Index? {
        data[start...].withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress, let found = memchr(base, 10, buffer.count) else { return nil }
            return start + base.distance(to: UnsafeRawPointer(found))
        }
    }

    static func readLines(nextChunk: () throws -> Data, limit: Int, markers: [String] = [],
                          oversized: (_ containsMarker: Bool) throws -> Void,
                          body: (Data) throws -> Void) throws {
        guard limit > 0 else { throw Failure.limit }
        let needles = markers.filter { !$0.isEmpty }.map { Data($0.utf8) }
        let overlap = max(0, (needles.map(\.count).max() ?? 0) - 1)
        var pending = Data()
        var tooLong = false, matched = false
        var markerTail = Data()

        @inline(__always)
        func matchesAnyNeedle(_ buffer: UnsafeRawBufferPointer) -> Bool {
            guard let base = buffer.baseAddress, buffer.count > 0 else { return false }
            for needle in needles {
                let found = needle.withUnsafeBytes {
                    memmem(base, buffer.count, $0.baseAddress, $0.count) != nil
                }
                if found { return true }
            }
            return false
        }

        func consume(_ bytes: Data) {
            if !tooLong, bytes.count <= limit - pending.count {
                pending.append(bytes)
                return
            }
            if !tooLong {
                tooLong = true
                if !needles.isEmpty {
                    matched = pending.withUnsafeBytes(matchesAnyNeedle)
                    if !matched && overlap > 0 {
                        markerTail.removeAll(keepingCapacity: true)
                        markerTail.append(pending.suffix(overlap))
                    }
                }
                pending.removeAll(keepingCapacity: false)
            }
            if !needles.isEmpty, !matched {
                if markerTail.isEmpty {
                    matched = bytes.withUnsafeBytes(matchesAnyNeedle)
                    if !matched && overlap > 0 {
                        markerTail.append(bytes.suffix(overlap))
                    }
                } else {
                    markerTail.append(bytes)
                    matched = markerTail.withUnsafeBytes(matchesAnyNeedle)
                    if matched {
                        markerTail.removeAll(keepingCapacity: true)
                    } else if markerTail.count > overlap {
                        let tailStart = markerTail.endIndex - overlap
                        markerTail = Data(markerTail[tailStart...])
                    }
                }
            }
        }
        func deliver(terminated: Bool) throws {
            defer {
                pending.removeAll(keepingCapacity: true)
                markerTail.removeAll(keepingCapacity: true)
                tooLong = false
                matched = false
            }
            if tooLong { try oversized(matched); return }
            if !terminated, pending.first == UInt8(ascii: "{"), pending.last != UInt8(ascii: "}"),
               (try? JSONSerialization.jsonObject(with: pending)) == nil { return }
            try body(pending)
        }
        while true {
            let chunk = try nextChunk()
            if chunk.isEmpty { break }
            var start = chunk.startIndex
            while let end = Self.newline(in: chunk, from: start) {
                consume(chunk[start..<end])
                try deliver(terminated: true)
                start = end + 1
            }
            if start < chunk.endIndex { consume(chunk[start...]) }
        }
        if tooLong || !pending.isEmpty { try deliver(terminated: false) }
    }
}
