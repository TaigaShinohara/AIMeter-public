import Foundation
import Darwin

/// One budget covers a complete scan, including unrelated directory entries.
/// Limits are injectable so tests exercise the boundary with tiny synthetic data.
public final class BoundedInput {
    public struct Limits {
        /// Logs are streamed line by line, so long histories need room but not memory.
        public var fileBytes = 1024 * 1024 * 1024
        public var jsonBytes = 8 * 1024 * 1024
        public var lineBytes = 1024 * 1024
        public var totalBytes = 4 * 1024 * 1024 * 1024
        public var entries = 100_000
        public var files = 5_000
        public var seconds: TimeInterval = 60
        public var databaseBytes = 256 * 1024 * 1024
        public var sqliteSteps = 1_000_000
        public init() {}
    }

    public enum Failure: LocalizedError {
        case limit, file, encoding, database
        public var errorDescription: String? {
            switch self {
            case .limit: return "読込量または処理時間の上限に達しました。対象ログを小さくして再試行してください"
            case .file: return "通常ファイルを読み込めませんでした"
            case .encoding: return "ログの文字コードを読み込めませんでした"
            case .database: return "Windsurf DBの形式が不正か、読込予算を超えています"
            }
        }
    }

    /// Position after the last complete line, used to read only appended bytes.
    public struct LineResume: Equatable {
        public var device: UInt64
        public var inode: UInt64
        public var offset: Int
        /// Bytes just before `offset`; a rewritten file no longer matches them.
        public var tail: Data
    }

    public let limits: Limits
    /// True once a budget shared by the whole scan is spent. Per-file problems leave it false.
    public private(set) var isExhausted = false
    private let deadline: TimeInterval
    private let cancelled: () -> Bool
    private var byteCount = 0
    private var entryCount = 0
    private var fileCount = 0

    public init(limits: Limits = Limits(), cancelled: @escaping () -> Bool = { Task.isCancelled }) {
        self.limits = limits
        self.cancelled = cancelled
        self.deadline = ProcessInfo.processInfo.systemUptime + limits.seconds
    }

    public func check() throws {
        if cancelled() { throw CancellationError() }
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw exhausted() }
    }

    private func exhausted() -> Failure {
        isExhausted = true
        return .limit
    }

    public func files(
        at root: URL,
        includeHidden: Bool = false,
        allowedHiddenNames: Set<String> = [],
        onUnreadable: (() -> Void)? = nil
    ) throws -> [URL] {
        try check()
        var info = stat()
        if Darwin.lstat(root.path, &info) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return [] }
            throw Failure.file
        }
        let mode = info.st_mode & S_IFMT
        if mode == S_IFREG { return [root] }
        guard mode == S_IFDIR else { throw Failure.file }
        var failure: Error?
        guard let iterator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey],
            options: [],
            errorHandler: { _, _ in
                if let onUnreadable { onUnreadable(); return true }
                failure = Failure.file
                return false
            }
        ) else { throw Failure.file }
        var result: [URL] = []
        while let url = iterator.nextObject() as? URL {
            try check()
            guard entryCount < limits.entries else { throw exhausted() }
            entryCount += 1
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey])
            if properties.isSymbolicLink == true {
                iterator.skipDescendants()
                continue
            }
            if properties.isHidden == true && !includeHidden && !allowedHiddenNames.contains(url.lastPathComponent) {
                iterator.skipDescendants()
                continue
            }
            if properties.isRegularFile == true { result.append(url) }
        }
        try check()
        if let failure { throw failure }
        return result
    }

    // O_NONBLOCK prevents FIFOs/devices from hanging before fstat can reject them.
    // fstat validates the opened object, not a racy path metadata check.
    public func openRegular(_ url: URL, maximum: Int) throws -> FileHandle {
        try check()
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.file }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(descriptor)
            throw Failure.file
        }
        guard info.st_size >= 0, info.st_size <= maximum else {
            Darwin.close(descriptor)
            throw Failure.limit
        }
        guard fileCount < limits.files else {
            Darwin.close(descriptor)
            throw exhausted()
        }
        fileCount += 1
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private func read(_ handle: FileHandle, consumed: inout Int, maximum: Int) throws -> Data {
        try check()
        let chunk = try handle.read(upToCount: 32 * 1024) ?? Data()
        guard chunk.count <= maximum - consumed else { throw Failure.limit }
        guard chunk.count <= limits.totalBytes - byteCount else { throw exhausted() }
        consumed += chunk.count
        byteCount += chunk.count
        return chunk
    }

    public func data(at url: URL) throws -> Data {
        let maximum = min(limits.fileBytes, limits.jsonBytes)
        let handle = try openRegular(url, maximum: maximum)
        defer { try? handle.close() }
        var info = stat()
        let initialCapacity = fstat(handle.fileDescriptor, &info) == 0
            ? min(Int(max(0, info.st_size)), maximum)
            : 0
        var consumed = 0
        var result = Data(capacity: initialCapacity)
        while true {
            let chunk = try read(handle, consumed: &consumed, maximum: maximum)
            if chunk.isEmpty { break }
            result.append(chunk)
        }
        return result
    }

    public func dataIfPresent(at url: URL) throws -> Data? {
        try check()
        var info = stat()
        if Darwin.lstat(url.path, &info) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw Failure.file
        }
        return try data(at: url)
    }

    /// Supply the no-inherit ACL in the creation syscall itself. Stripping an
    /// inherited read grant after open would leave a window for another reader
    /// to obtain an FD before payload is written.
    static func createPrivateFile(at url: URL) throws -> Int32 {
        guard !url.path.utf8.contains(0), var acl = acl_init(0) else { throw Failure.file }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard let security = filesec_init() else { throw Failure.file }
        defer { filesec_free(security) }
        var flags: acl_flagset_t?
        var mode = mode_t(0o600)
        guard acl_get_flagset_np(UnsafeMutableRawPointer(acl), &flags) == 0, let flags,
              acl_add_flag_np(flags, ACL_FLAG_NO_INHERIT) == 0,
              filesec_set_property(security, FILESEC_MODE, &mode) == 0,
              filesec_set_property(security, FILESEC_ACL, &acl) == 0 else { throw Failure.file }
        let descriptor = openx_np(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, security)
        guard descriptor >= 0 else { throw Failure.file }
        var accepted = false
        defer {
            if !accepted { Darwin.close(descriptor); Darwin.unlink(url.path) }
        }
        var info = stat()
        guard fchmod(descriptor, 0o600) == 0, fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o7777 == 0o600 else { throw Failure.file }
        if let actual = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(actual)) }
            var entry: acl_entry_t?
            guard acl_valid(actual) == 0, acl_get_entry(actual, 0, &entry) == -1,
                  errno == EINVAL else { throw Failure.file }
        } else if errno != ENOENT { throw Failure.file }
        accepted = true
        return descriptor
    }

    public static func writeRegularFileAtomically(_ data: Data, to destination: URL) throws {
        var destInfo = stat()
        if Darwin.lstat(destination.path, &destInfo) == 0 {
            guard (destInfo.st_mode & S_IFMT) == S_IFREG else {
                throw Failure.file
            }
        } else if errno != ENOENT {
            throw Failure.file
        }

        let directory = destination.deletingLastPathComponent()
        var dirInfo = stat()
        guard Darwin.lstat(directory.path, &dirInfo) == 0,
              (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw Failure.file
        }

        let tempURL = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = try createPrivateFile(at: tempURL)
        var closed = false
        defer {
            if !closed { Darwin.close(descriptor) }
            Darwin.unlink(tempURL.path)
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(descriptor, baseAddress.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Failure.file
                }
                guard count > 0 else { throw Failure.file }
                written += count
            }
        }

        guard Darwin.fsync(descriptor) == 0 else { throw Failure.file }
        closed = true
        guard Darwin.close(descriptor) == 0 else { throw Failure.file }
        guard Darwin.rename(tempURL.path, destination.path) == 0 else { throw Failure.file }
    }

    /// Copy from the checked descriptor into a private file, never reopen the
    /// untrusted pathname after validation. Used for SQLite's path-based API.
    public func copyRegularFile(at source: URL, to destination: URL, maximum: Int) throws {
        let sourceHandle = try openRegular(source, maximum: maximum)
        defer { try? sourceHandle.close() }
        let descriptor = try Self.createPrivateFile(at: destination)
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? output.close() }
        var consumed = 0
        while true {
            let chunk = try read(sourceHandle, consumed: &consumed, maximum: maximum)
            if chunk.isEmpty { break }
            try output.write(contentsOf: chunk)
        }
        try check()
    }

    /// With a nonempty marker, unrelated lines are skipped before UTF-8 decoding.
    /// Oversized unrelated lines retain only the marker's overlap tail.
    /// nil and an empty marker both preserve decoding of every line.
    /// Without `onSkipped`, an oversized or undecodable relevant line rejects the
    /// scan; with it, only that line is dropped and reported.
    public func lines(at url: URL, containing marker: String? = nil,
                      onSkipped: (() -> Void)? = nil, body: (String) throws -> Void) throws {
        try lines(at: url, containingAny: marker.map { [$0] } ?? [], onSkipped: onSkipped) { line, _ in
            try body(line)
        }
    }

    private static func newline(in data: Data, from start: Data.Index) -> Data.Index? {
        data[start...].withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress, let found = memchr(base, 10, buffer.count) else { return nil }
            return start + base.distance(to: UnsafeRawPointer(found))
        }
    }

    /// `terminated` is false for a final line that may still be being written.
    /// When `resume` still describes this file, reading starts at its offset.
    @discardableResult
    public func lines(at url: URL, containingAny markers: [String], resume: LineResume? = nil,
                      includingFirstLine: Bool = false, onResume: ((Bool) -> Void)? = nil, onSkipped: (() -> Void)? = nil,
                      body: (String, _ terminated: Bool) throws -> Void) throws -> LineResume {
        let handle = try openRegular(url, maximum: limits.fileBytes)
        defer { try? handle.close() }
        guard limits.lineBytes >= 0 else { throw Failure.limit }
        let needles = markers.filter { !$0.isEmpty }.map { Data($0.utf8) }
        if needles.contains(where: { $0.count > limits.lineBytes }) { throw Failure.limit }
        let overlap = max(0, (needles.map(\.count).max() ?? 0) - 1)

        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw Failure.file }
        var position = LineResume(device: UInt64(truncatingIfNeeded: info.st_dev),
                                  inode: UInt64(info.st_ino), offset: 0, tail: Data())
        if let resume, resume.device == position.device, resume.inode == position.inode,
           resume.offset > 0, resume.offset <= info.st_size, resume.tail.count <= resume.offset {
            try handle.seek(toOffset: UInt64(resume.offset - resume.tail.count))
            if (try handle.read(upToCount: resume.tail.count) ?? Data()) == resume.tail {
                position = resume
            }
            try handle.seek(toOffset: UInt64(position.offset))
        }
        onResume?(position.offset > 0)

        var consumed = position.offset
        var lineLength = 0
        var recent = Array(position.tail.suffix(64))
        recent.reserveCapacity(128)
        var lastCompleteTail = recent
        lastCompleteTail.reserveCapacity(64)
        var pending = Data()
        var markerTail = Data()
        var matched = includingFirstLine && position.offset == 0
        var oversized = false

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

        @inline(__always)
        func remember(_ bytes: Data) {
            let count = bytes.count
            guard count > 0 else { return }
            if count >= 64 {
                recent.removeAll(keepingCapacity: true)
                recent.append(contentsOf: bytes.suffix(64))
            } else {
                recent.append(contentsOf: bytes)
                if recent.count > 64 {
                    recent.removeFirst(recent.count - 64)
                }
            }
        }

        @inline(__always)
        func rememberNewline() {
            recent.append(10)
            if recent.count > 64 {
                recent.removeFirst(recent.count - 64)
            }
            lastCompleteTail.removeAll(keepingCapacity: true)
            lastCompleteTail.append(contentsOf: recent)
        }

        func consume(_ bytes: Data, completeLine: Bool) throws {
            try check()
            lineLength += bytes.count
            remember(bytes)
            if !needles.isEmpty, !matched {
                if markerTail.isEmpty {
                    // Fast path: avoid copying the line slice when it does not span chunks.
                    matched = bytes.withUnsafeBytes(matchesAnyNeedle)
                    if !matched && !completeLine && overlap > 0 {
                        markerTail.append(bytes.suffix(overlap))
                    }
                } else {
                    markerTail.append(bytes)
                    matched = markerTail.withUnsafeBytes(matchesAnyNeedle)
                    if matched || completeLine {
                        markerTail.removeAll(keepingCapacity: true)
                    } else if markerTail.count > overlap {
                        let tailStart = markerTail.endIndex - overlap
                        markerTail = Data(markerTail[tailStart...])
                    }
                }
            }
            if oversized {
                if matched && onSkipped == nil { throw Failure.limit }
                return
            }
            guard bytes.count <= limits.lineBytes - pending.count else {
                guard onSkipped != nil || (!needles.isEmpty && !matched) else { throw Failure.limit }
                oversized = true
                pending.removeAll(keepingCapacity: false)
                return
            }
            pending.append(bytes)
        }

        func deliver(terminated: Bool) throws {
            try check()
            if needles.isEmpty || matched {
                if oversized {
                    if terminated { onSkipped?() }
                } else if let line = String(data: pending, encoding: .utf8) {
                    try body(line, terminated)
                } else if let onSkipped {
                    if terminated { onSkipped() }
                } else {
                    throw Failure.encoding
                }
            }
            lineLength = 0
            pending.removeAll(keepingCapacity: true)
            markerTail.removeAll(keepingCapacity: true)
            matched = false
            oversized = false
        }

        // Drain per chunk: otherwise chunks and parsed JSON pile up for the whole scan.
        var more = true
        while more {
            try autoreleasepool {
                let chunk = try read(handle, consumed: &consumed, maximum: limits.fileBytes)
                if chunk.isEmpty { more = false; return }
                var start = chunk.startIndex
                while let end = Self.newline(in: chunk, from: start) {
                    try consume(chunk[start..<end], completeLine: true)
                    position.offset += lineLength + 1
                    rememberNewline()
                    try deliver(terminated: true)
                    start = end + 1
                }
                if start < chunk.endIndex {
                    try consume(chunk[start...], completeLine: false)
                }
            }
        }
        position.tail = Data(lastCompleteTail)
        if lineLength > 0 { try deliver(terminated: false) }
        return position
    }
}
