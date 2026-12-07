import Foundation
import Darwin

// membership.h is a public libSystem C API but is not exported by Darwin's
// Swift module in every supported SDK. Keep its scalar/pointer signature here.
@_silgen_name("mbr_uid_to_uuid")
private func aimeter_uid_to_uuid(_ uid: uid_t, _ uuid: UnsafeMutablePointer<UInt8>) -> Int32

/// This is a local installation/ownership check, not package provenance or a
/// sandbox for a compromised SDK. Return the path actually checked for launch.
public enum ExecutableTrust {
    /// macOS `admin`. Its members can already become root, and Homebrew leaves
    /// its own directories group-writable for it.
    public static let adminGID: gid_t = 80

    /// Why a path was refused, in words that can be shown to the user.
    public struct Rejection: Error, Equatable, Sendable {
        public let path: String
        public let reason: String
        public var message: String { "\(path): \(reason)" }
    }

    public static func executable(at path: String, currentUID: uid_t = geteuid(),
                                  adminGID: gid_t = ExecutableTrust.adminGID) -> String? {
        try? checkExecutable(path, currentUID: currentUID, adminGID: adminGID).get()
    }

    public static func directory(at path: String, currentUID: uid_t = geteuid(),
                                 adminGID: gid_t = ExecutableTrust.adminGID) -> String? {
        try? checkedPath(path, currentUID: currentUID, adminGID: adminGID, directory: true).get()
    }

    public static func checkExecutable(_ path: String, currentUID: uid_t = geteuid(),
                                       adminGID: gid_t = ExecutableTrust.adminGID) -> Result<String, Rejection> {
        checkedPath(path, currentUID: currentUID, adminGID: adminGID, directory: false).flatMap { resolved in
            FileManager.default.isExecutableFile(atPath: resolved)
                ? .success(resolved) : .failure(Rejection(path: resolved, reason: "実行権限がありません"))
        }
    }

    private static func checkedPath(_ path: String, currentUID: uid_t, adminGID: gid_t,
                                    directory: Bool) -> Result<String, Rejection> {
        func refuse(_ at: String, _ reason: String) -> Result<String, Rejection> {
            .failure(Rejection(path: at, reason: reason))
        }
        guard path.hasPrefix("/"), !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            return refuse(path, "絶対パスではないか、使用できない要素を含みます")
        }
        // Walk readlink targets too, not just the original and final paths. A
        // trusted symlink can otherwise transit an attacker-writable alias and
        // finish inside an apparently trusted SDK directory.
        var resolved = URL(fileURLWithPath: "/", isDirectory: true)
        var remaining = path.split(separator: "/").map(String.init)
        var links = 0
        var components = 0
        if let problem = objectProblem(resolved.path, currentUID: currentUID, adminGID: adminGID, allowSticky: true) {
            return refuse(resolved.path, problem)
        }
        while !remaining.isEmpty {
            components += 1
            guard components <= 4096 else { return refuse(path, "パスが長すぎます") }
            let part = remaining.removeFirst()
            if part == "." { continue }
            if part == ".." { resolved.deleteLastPathComponent(); continue }
            let next = resolved.appendingPathComponent(part)
            if let problem = objectProblem(next.path, currentUID: currentUID, adminGID: adminGID, allowSticky: true) {
                return refuse(next.path, problem)
            }
            var info = stat()
            guard lstat(next.path, &info) == 0 else { return refuse(next.path, "情報を確認できません") }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                links += 1
                guard links <= 40 else { return refuse(next.path, "シンボリックリンクが多すぎます") }
                var bytes = [UInt8](repeating: 0, count: 4096)
                let count = Darwin.readlink(next.path, &bytes, bytes.count)
                guard count > 0, count < bytes.count,
                      let target = String(bytes: bytes.prefix(count), encoding: .utf8) else {
                    return refuse(next.path, "リンク先を確認できません")
                }
                if target.hasPrefix("/") { resolved = URL(fileURLWithPath: "/", isDirectory: true) }
                remaining = target.split(separator: "/").map(String.init) + remaining
            } else {
                guard remaining.isEmpty || (info.st_mode & S_IFMT) == S_IFDIR else {
                    return refuse(next.path, "フォルダではありません")
                }
                resolved = next
            }
        }
        var info = stat()
        guard lstat(resolved.path, &info) == 0,
              (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) else {
            return refuse(resolved.path, directory ? "フォルダではありません" : "通常のファイルではありません")
        }
        // Sticky shared ancestors protect existing owned entries, but a final
        // configuration/PATH directory must not accept other users' new files.
        if let problem = objectProblem(resolved.path, currentUID: currentUID, adminGID: adminGID, allowSticky: false) {
            return refuse(resolved.path, problem)
        }
        return .success(resolved.path)
    }

    private static func objectProblem(_ path: String, currentUID: uid_t, adminGID: gid_t,
                                      allowSticky: Bool) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return "存在しないか、情報を確認できません" }
        guard info.st_uid == 0 || info.st_uid == currentUID else { return "所有者が自分でもrootでもありません" }
        let kind = info.st_mode & S_IFMT
        // Symlink ownership and its ancestors are checked here. Every ancestor
        // of the resolved target is checked separately, including the SDK root.
        if kind == S_IFLNK { return nil }
        guard kind == S_IFREG || kind == S_IFDIR else { return "通常のファイルでもフォルダでもありません" }
        // ACL absence is reported as ENOENT on Darwin. Query an opened object
        // so absence cannot be confused with the pathname disappearing.
        let descriptor = Darwin.open(path, O_EVTONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return "開いて確認できません" }
        defer { Darwin.close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == info.st_dev,
              opened.st_ino == info.st_ino, opened.st_mode == info.st_mode,
              opened.st_uid == info.st_uid, opened.st_gid == info.st_gid else { return "確認中に内容が変わりました" }
        let sticky = allowSticky && kind == S_IFDIR && (info.st_mode & S_ISVTX) != 0
        if !sticky {
            guard (info.st_mode & S_IWOTH) == 0 else { return "すべてのユーザーが書き込めます" }
            // Owner is already limited to root or the current user above.
            guard (info.st_mode & S_IWGRP) == 0 || info.st_gid == adminGID else {
                return "admin以外のグループが書き込めます"
            }
        }
        return secureACL(descriptor, currentUID: currentUID) ? nil : "ほかのユーザーに書き込みを許すアクセス権（ACL）があります"
    }

    private static func secureACL(_ descriptor: Int32, currentUID: uid_t) -> Bool {
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_valid(acl) == 0 else { return false }
        var entry: acl_entry_t?
        // Darwin returns 0 for success and EINVAL past the last index, unlike
        // several other POSIX ACL implementations. Indexes also bound work.
        for index in 0..<4096 {
            guard acl_get_entry(acl, Int32(index), &entry) == 0 else { return errno == EINVAL }
            guard let entry else { return false }
            var tag = ACL_UNDEFINED_TAG
            guard acl_get_tag_type(entry, &tag) == 0 else { return false }
            guard tag == ACL_EXTENDED_ALLOW else { continue }
            var permissions: acl_permset_t?
            guard acl_get_permset(entry, &permissions) == 0, let permissions else { return false }
            let mutable = [ACL_WRITE_DATA, ACL_APPEND_DATA, ACL_DELETE, ACL_DELETE_CHILD,
                           ACL_WRITE_ATTRIBUTES, ACL_WRITE_EXTATTRIBUTES, ACL_WRITE_SECURITY,
                           ACL_CHANGE_OWNER].contains { acl_get_perm_np(permissions, $0) == 1 }
            guard mutable else { continue }
            // A grant to any other user/group can permit replacement even when
            // POSIX mode bits look private. Unknown principals fail closed.
            guard let principal = acl_get_qualifier(entry) else { return false }
            defer { acl_free(principal) }
            if !principalMatches(principal, uid: 0) && !principalMatches(principal, uid: currentUID) { return false }
        }
        return false
    }

    private static func principalMatches(_ principal: UnsafeMutableRawPointer, uid: uid_t) -> Bool {
        var uuid = UUID().uuid
        let result = withUnsafeMutableBytes(of: &uuid) {
            aimeter_uid_to_uuid(uid, $0.baseAddress!.assumingMemoryBound(to: UInt8.self))
        }
        return result == 0 && withUnsafeBytes(of: uuid) { memcmp(principal, $0.baseAddress!, 16) == 0 }
    }
}
