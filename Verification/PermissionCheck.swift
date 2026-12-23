import Foundation
import Darwin

// Host-side checks for the permission model, the access probe and the magic
// sniffing that the browser badge depends on. Compiled standalone against the
// real app sources; not part of the app target.

enum PermCheck {
    static var failures = 0
    static func expect(_ condition: Bool, _ label: String) {
        if condition { print("  ok   \(label)") }
        else { print("  FAIL \(label)"); failures += 1 }
    }
}

func checkAccessModel() throws {
    print("SosliAccess")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sosli-perm-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let rw = root.appendingPathComponent("rw.txt")
    try "x".write(to: rw, atomically: true, encoding: .utf8)

    let ro = root.appendingPathComponent("ro.txt")
    try "x".write(to: ro, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: ro.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ro.path) }

    let none = root.appendingPathComponent("none.txt")
    try "x".write(to: none, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: none.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: none.path) }

    let missing = root.appendingPathComponent("does-not-exist")

    // --- probe reflects effective access, not owner bits ---
    let rwAccess = SosliAccess.probe(path: rw.path)
    PermCheck.expect(rwAccess.canRead && rwAccess.canWrite, "rw file: read+write")
    PermCheck.expect(rwAccess.badge == "RW", "rw file badge is RW (got \(rwAccess.badge))")

    let roAccess = SosliAccess.probe(path: ro.path)
    PermCheck.expect(roAccess.canRead && !roAccess.canWrite, "ro file: read only")
    PermCheck.expect(roAccess.badge == "RO", "ro file badge is RO (got \(roAccess.badge))")

    let noneAccess = SosliAccess.probe(path: none.path)
    PermCheck.expect(!noneAccess.canRead, "mode 000 file is not readable")
    PermCheck.expect(noneAccess == .none || !noneAccess.canWrite,
                     "mode 000 file is not writable")

    let missingAccess = SosliAccess.probe(path: missing.path)
    PermCheck.expect(missingAccess == .none, "missing path probes to .none")

    // --- the old check would have lied here ---
    // mode 0444 owned by us: S_IWUSR is clear, access(W_OK) is also clear, they
    // agree. The real divergence is the reverse: a file with mode 0644 that we
    // cannot write because it belongs to someone else. Simulate that with a
    // root-owned file only when running as root; otherwise assert the invariant
    // that our badge always matches access(2).
    var st: stat = stat()
    if lstat(rw.path, &st) == 0 {
        let ownerWritable = (st.st_mode & S_IWUSR) != 0
        let effectiveWritable = SosliAccess.probe(path: rw.path).canWrite
        PermCheck.expect(ownerWritable == effectiveWritable,
                         "for an owned file owner-bit and access() agree")
    }

    // --- symbolic mode rendering ---
    PermCheck.expect(SosliAccess.symbolicMode(0o100644) == "-rw-r--r--",
                     "symbolic 0644 (got \(SosliAccess.symbolicMode(0o100644)))")
    PermCheck.expect(SosliAccess.symbolicMode(0o040755) == "drwxr-xr-x",
                     "symbolic dir 0755 (got \(SosliAccess.symbolicMode(0o040755)))")
    PermCheck.expect(SosliAccess.symbolicMode(0o120777) == "lrwxrwxrwx",
                     "symbolic symlink 0777 (got \(SosliAccess.symbolicMode(0o120777)))")
    PermCheck.expect(SosliAccess.symbolicMode(0o104755) == "-rwsr-xr-x",
                     "symbolic setuid (got \(SosliAccess.symbolicMode(0o104755)))")
    PermCheck.expect(SosliAccess.symbolicMode(0o041777) == "drwxrwxrwt",
                     "symbolic sticky (got \(SosliAccess.symbolicMode(0o041777)))")

    // --- item built from a real path carries mode + access ---
    let item = SosliFileItem(name: "rw.txt", path: rw.path, kind: .file,
                             size: 1, modified: nil,
                             mode: st.st_mode, access: rwAccess)
    PermCheck.expect(!item.octalMode.isEmpty, "item carries an octal mode (\(item.octalMode))")
    PermCheck.expect(item.permissionBadge == "RW", "item badge reflects access (\(item.permissionBadge))")

    // --- convenience init probes instead of guessing ---
    let probed = SosliFileItem(name: "ro.txt", path: ro.path, isDirectory: false, size: 1)
    PermCheck.expect(probed.access.canRead && !probed.access.canWrite,
                     "convenience init probes effective access")
    PermCheck.expect(probed.octalMode == "444",
                     "convenience init keeps the real mode (got \(probed.octalMode))")
    PermCheck.expect(!probed.isLocked, "readable file is not locked")

    // --- the browser badge and the Info sheet must agree ---
    // Browser rows are built with probe(path:knownExists:); the Info sheet calls
    // probe(path:). Both must return identical values for the same path, or the
    // row says one thing and the sheet opened from it says another.
    for candidate in [rw.path, ro.path, none.path, missing.path] {
        let viaListing = SosliAccess.probe(path: candidate, knownExists: true)
        let viaInfo = SosliAccess.probe(path: candidate)
        PermCheck.expect(viaListing == viaInfo,
                         "listing and Info probes agree for \((candidate as NSString).lastPathComponent)")
        PermCheck.expect(viaListing.badge == viaInfo.badge,
                         "badges agree for \((candidate as NSString).lastPathComponent)")
    }

    // knownExists: true on a path that does not exist must not claim access.
    let ghostKnown = SosliAccess.probe(path: missing.path, knownExists: true)
    PermCheck.expect(!ghostKnown.canRead && !ghostKnown.canWrite,
                     "knownExists probe reports no access for a missing path")
    if ghostKnown.canRead || ghostKnown.canWrite {
        print("       (knownExists bypassed the existence check — acceptable only if")
        print("        callers always pass a path whose lstat succeeded)")
    }

    // --- a directory is reported the same by both paths ---
    let dirListing = SosliAccess.probe(path: root.path, knownExists: true)
    let dirInfo = SosliAccess.probe(path: root.path)
    PermCheck.expect(dirListing == dirInfo, "directory probes agree")
    PermCheck.expect(dirListing.canRead, "temp directory is readable")
}

@main
struct PermMain {
    static func main() {
        do {
            try checkAccessModel()
        } catch {
            print("  FAIL threw: \(error)")
            PermCheck.failures += 1
        }
        print(PermCheck.failures == 0 ? "\nALL PERMISSION CHECKS PASSED"
                                      : "\n\(PermCheck.failures) CHECK(S) FAILED")
        exit(PermCheck.failures == 0 ? 0 : 1)
    }
}
