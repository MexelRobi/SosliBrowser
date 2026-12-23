import Foundation
import Darwin

/// Effective access rights of the running process for one path.
///
/// This is deliberately `access(2)` and not the owner bits of `st_mode`.
/// Inside an escaped container the files belong to `mobile`, `_securityd` or
/// `root`, so `S_IWUSR` says nothing about what *we* may do — it reported "R"
/// for almost everything. `access()` answers the question the badge actually
/// asks: can this process read/write/execute it right now?
struct SosliAccess: OptionSet, Hashable, CustomStringConvertible {
    let rawValue: Int

    static let read    = SosliAccess(rawValue: 1 << 0)
    static let write   = SosliAccess(rawValue: 1 << 1)
    static let execute = SosliAccess(rawValue: 1 << 2)

    /// Nothing granted, or the path does not exist / is unreadable.
    static let none = SosliAccess(rawValue: 0)
    /// Probed and undetermined (no entry created through this path).
    static let unknown = SosliAccess(rawValue: 1 << 3)

    var canRead: Bool { contains(.read) }
    var canWrite: Bool { contains(.write) }
    var canExecute: Bool { contains(.execute) }

    /// Compact row badge.
    var badge: String {
        if self == .unknown { return "?" }
        if self == .none { return "—" }
        switch (canRead, canWrite) {
        case (true, true):   return "RW"
        case (true, false):  return "RO"
        case (false, true):  return "W"
        case (false, false): return canExecute ? "X" : "—"
        }
    }

    /// Badge colour hint, kept here so every view agrees.
    /// Writable entries are the notable ones and stay green; read-only is a
    /// muted colour rather than the old inverted red/green meaning.
    var isWritable: Bool { canWrite }

    var description: String {
        if self == .unknown { return "not probed" }
        if self == .none { return "no access" }
        var parts: [String] = []
        if canRead { parts.append("read") }
        if canWrite { parts.append("write") }
        if canExecute { parts.append("execute") }
        return parts.joined(separator: " + ")
    }

    /// One `access(2)` call per class — the authoritative answer.
    ///
    /// This is the ONLY probe in the app. The browser row, the Info sheet, the
    /// editor and the scan results all route through it, so they can never
    /// disagree: a row that says "RO" and an Info sheet that says "write" was
    /// exactly the bug that came from having a cheaper second implementation.
    static func probe(path: String) -> SosliAccess {
        guard access(path, F_OK) == 0 else { return .none }
        return probe(path: path, knownExists: true)
    }

    /// Same probe, minus the existence check — for callers that already have a
    /// successful `lstat` for this path. Saves one of four syscalls without
    /// changing a single answer.
    static func probe(path: String, knownExists: Bool) -> SosliAccess {
        if !knownExists {
            guard access(path, F_OK) == 0 else { return .none }
        }
        var result: SosliAccess = []
        if access(path, R_OK) == 0 { result.insert(.read) }
        if access(path, W_OK) == 0 { result.insert(.write) }
        if access(path, X_OK) == 0 { result.insert(.execute) }
        return result
    }

    /// Decodes the classic rwx triplets from a mode word. Only used for the
    /// Info sheet's "mode" line — it describes the bits on disk, not our rights.
    static func symbolicMode(_ mode: mode_t) -> String {
        let typeChar: Character
        switch mode & S_IFMT {
        case S_IFDIR:  typeChar = "d"
        case S_IFLNK:  typeChar = "l"
        case S_IFCHR:  typeChar = "c"
        case S_IFBLK:  typeChar = "b"
        case S_IFIFO:  typeChar = "p"
        case S_IFSOCK: typeChar = "s"
        default:       typeChar = "-"
        }
        func triplet(_ shift: mode_t) -> String {
            let bits = (mode >> shift) & 0o7
            var out = ""
            out.append(bits & 0o4 != 0 ? "r" : "-")
            out.append(bits & 0o2 != 0 ? "w" : "-")
            out.append(bits & 0o1 != 0 ? "x" : "-")
            return out
        }
        var symbolic = String(typeChar)
        symbolic += triplet(6)
        symbolic += triplet(3)
        symbolic += triplet(0)
        // setuid / setgid / sticky replace the last char of each triplet
        var chars = Array(symbolic)
        if mode & S_ISUID != 0 { chars[3] = chars[3] == "x" ? "s" : "S" }
        if mode & S_ISGID != 0 { chars[6] = chars[6] == "x" ? "s" : "S" }
        if mode & S_ISVTX != 0 { chars[9] = chars[9] == "x" ? "t" : "T" }
        return String(chars)
    }
}
