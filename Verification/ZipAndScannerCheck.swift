import Foundation
import Darwin

// Host-side verification harness for SosliZipWriter and FileMagic.
// Not part of the app target — compiled standalone with `swiftc` so the ZIP
// output can be checked against the system `unzip`. Keeping the writer in the
// app target and this harness outside means the app never carries test code.

enum CheckResult {
    static var failures = 0
    static func expect(_ condition: Bool, _ label: String) {
        if condition {
            print("  ok   \(label)")
        } else {
            print("  FAIL \(label)")
            failures += 1
        }
    }
}

// MARK: - Magic bytes

func checkMagic() {
    print("FileMagic")

    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    CheckResult.expect(FileMagic.classify(header: bytes("bplist00rest")) == .bplist, "binary plist")
    CheckResult.expect(FileMagic.classify(header: bytes("SQLite format 3\u{0}")) == .sqlite, "SQLite")
    CheckResult.expect(FileMagic.classify(header: [0xFF, 0xD8, 0xFF, 0xE0]) == .jpeg, "JPEG")
    CheckResult.expect(FileMagic.classify(header: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) == .png, "PNG")
    CheckResult.expect(FileMagic.classify(header: [0x00, 0x00, 0x00, 0x18]
        + Array("ftypheic".utf8)) == .heic, "HEIC at offset 4")
    CheckResult.expect(FileMagic.classify(header: [0x00, 0x00, 0x00, 0x18]
        + Array("ftypmif1".utf8)) == .heic, "mif1 as HEIC")
    CheckResult.expect(FileMagic.classify(header: [0x50, 0x4B, 0x03, 0x04]) == .zip, "ZIP")
    CheckResult.expect(FileMagic.classify(header: bytes("<?xml version=\"1.0\"?><plist>")) == .xmlPlist, "XML plist")
    CheckResult.expect(FileMagic.classify(header: []) == .empty, "empty")
    CheckResult.expect(FileMagic.classify(header: bytes("just some plain text\n")) == .text, "plain text")
    CheckResult.expect(FileMagic.classify(header: [0xFE, 0xED, 0xFA, 0xCF, 0x00]) == .machO, "Mach-O (big endian)")
}

// MARK: - Zip writer

func checkZip() throws {
    print("SosliZipWriter")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sosli-zip-test-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    // Tree: a.txt, nested/b.bin, link -> a.txt
    let aPath = root.appendingPathComponent("a.txt")
    try "hello zip\n".write(to: aPath, atomically: true, encoding: .utf8)

    let nested = root.appendingPathComponent("nested")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    let bigData = Data((0..<200_000).map { UInt8($0 % 251) })
    let bPath = nested.appendingPathComponent("b.bin")
    try bigData.write(to: bPath)

    let linkPath = root.appendingPathComponent("link.txt")
    try fm.createSymbolicLink(atPath: linkPath.path, withDestinationPath: "a.txt")

    let zipURL = root.appendingPathComponent("out.zip")
    let writer = try SosliZipWriter(destination: zipURL)
    try writer.addFile(archivePath: "a.txt", sourcePath: aPath.path, modified: Date())
    try writer.addFile(archivePath: "nested/b.bin", sourcePath: bPath.path, modified: Date())
    try writer.addSymlink(archivePath: "link.txt", sourcePath: linkPath.path,
                          target: "a.txt", modified: Date())
    let bytes = try writer.finish()
    CheckResult.expect(bytes > 200_000, "archive size covers payload (\(bytes) B)")

    // CRC check with the system unzip — the real arbiter of correctness.
    let test = Process()
    test.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    test.arguments = ["-t", zipURL.path]
    let pipe = Pipe()
    test.standardOutput = pipe
    test.standardError = pipe
    try test.run()
    test.waitUntilExit()
    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    CheckResult.expect(test.terminationStatus == 0, "unzip -t accepts the archive (\(output.trimmingCharacters(in: .whitespacesAndNewlines)))")

    // Byte-exact round trip of the large entry.
    let extractDir = root.appendingPathComponent("extracted")
    let unzip = Process()
    unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    unzip.arguments = ["-q", zipURL.path, "-d", extractDir.path]
    try unzip.run()
    unzip.waitUntilExit()
    let extracted = try Data(contentsOf: extractDir.appendingPathComponent("nested/b.bin"))
    CheckResult.expect(extracted == bigData, "200 KB entry round-trips byte-exactly")

    let small = try String(contentsOf: extractDir.appendingPathComponent("a.txt"), encoding: .utf8)
    CheckResult.expect(small == "hello zip\n", "small text entry round-trips")

    // Symlink must arrive as a link, not as a copy of the file.
    let extractedLink = extractDir.appendingPathComponent("link.txt")
    var st: stat = stat()
    let isLink = lstat(extractedLink.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    CheckResult.expect(isLink, "symlink stored as a link")
    if isLink {
        let target = try fm.destinationOfSymbolicLink(atPath: extractedLink.path)
        CheckResult.expect(target == "a.txt", "symlink target preserved")
    }
}

// MARK: - Scanner

func checkScanner() throws {
    print("SosliScanner")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sosli-scan-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }

    // root/level1/level2/level3/deep.txt, root/top.txt, root/locked (chmod 000)
    try fm.createDirectory(at: root.appendingPathComponent("level1/level2/level3"),
                           withIntermediateDirectories: true)
    try "top".write(to: root.appendingPathComponent("top.txt"), atomically: true, encoding: .utf8)
    try "deep".write(to: root.appendingPathComponent("level1/level2/level3/deep.txt"),
                     atomically: true, encoding: .utf8)

    let locked = root.appendingPathComponent("locked")
    try fm.createDirectory(at: locked, withIntermediateDirectories: true)
    try "secret".write(to: locked.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

    let scanner = SosliScanner()

    // 1. Unlimited recursion finds the deep file.
    var q = SosliScanQuery()
    q.text = "deep.txt"
    let deep = scanner.scan(root: root.path, query: q)
    CheckResult.expect(deep.count == 1, "finds deep.txt (got \(deep.count))")

    // 2. Depth limit 1 must not reach level3.
    q.maxDepth = 1
    let shallow = scanner.scan(root: root.path, query: q)
    CheckResult.expect(shallow.isEmpty, "depth 1 stops before level 3")

    // 3. Depth limit 3 reaches exactly it (root -> level1 -> level2 -> level3).
    q.maxDepth = 3
    CheckResult.expect(scanner.scan(root: root.path, query: q).count == 1, "depth 3 reaches level3")

    // 4. EPERM directory is skipped without aborting the walk.
    var census = SosliScanQuery()
    census.recursive = true
    let all = scanner.scan(root: root.path, query: census)
    CheckResult.expect(!all.isEmpty, "walk survives a mode-000 subfolder")
    CheckResult.expect(all.contains { $0.name == "deep.txt" }, "deep.txt still reached")

    // 5. Exact byte size filter.
    var sizeQuery = SosliScanQuery()
    sizeQuery.size = .exactly(3)   // "top" and "deep" are 3 and 4 bytes
    let bySize = scanner.scan(root: root.path, query: sizeQuery)
    CheckResult.expect(bySize.count == 1 && bySize[0].name == "top.txt",
                       "size == 3 finds only top.txt")

    // 6. Glob.
    var globQuery = SosliScanQuery()
    globQuery.nameMode = .glob
    globQuery.text = "*.txt"
    CheckResult.expect(scanner.scan(root: root.path, query: globQuery).count >= 2, "glob *.txt matches")

    // 7. UUID mode with dash-free fragment.
    let uuidDir = root.appendingPathComponent("06439844-1A2B-4C3D-9E8F-001122334455")
    try fm.createDirectory(at: uuidDir, withIntermediateDirectories: true)
    var uuidQuery = SosliScanQuery()
    uuidQuery.nameMode = .uuid
    uuidQuery.text = "06439844"
    let uuidHits = scanner.scan(root: root.path, query: uuidQuery)
    CheckResult.expect(uuidHits.count == 1, "UUID fragment matches dashed name")

    // 8. Cycle safety: a link pointing at its own parent.
    var cycleQuery = SosliScanQuery()
    cycleQuery.followSymlinks = true
    cycleQuery.wantDirectories = true
    cycleQuery.wantFiles = true
    try? fm.createSymbolicLink(atPath: root.appendingPathComponent("loop").path,
                               withDestinationPath: root.path)
    let started = Date()
    _ = scanner.scan(root: root.path, query: cycleQuery,
                     limits: .init(maxEntries: 50_000, maxMatches: 50_000, maxSeconds: 5))
    CheckResult.expect(Date().timeIntervalSince(started) < 5,
                       "self-referencing link does not loop forever")
}

// MARK: - Glob helper

func checkGlob() {
    print("SosliScanner.globMatch")
    CheckResult.expect(SosliScanner.globMatch(pattern: "*.txt", name: "notes.txt"), "*.txt")
    CheckResult.expect(!SosliScanner.globMatch(pattern: "*.txt", name: "notes.md"), "*.txt rejects")
    CheckResult.expect(SosliScanner.globMatch(pattern: "a?c", name: "abc"), "a?c")
    CheckResult.expect(SosliScanner.globMatch(pattern: "a*b*c", name: "axxbyyc"), "a*b*c")
    CheckResult.expect(SosliScanner.globMatch(pattern: "*", name: "anything"), "*")
    CheckResult.expect(!SosliScanner.globMatch(pattern: "abc", name: "abcd"), "exact mismatch")
}

// MARK: - Run

@main
struct VerificationMain {
    static func main() throws {
        checkMagic()
        checkGlob()
        try checkZip()
        try checkScanner()
        print(CheckResult.failures == 0
              ? "\nALL CHECKS PASSED"
              : "\n\(CheckResult.failures) CHECK(S) FAILED")
        exit(CheckResult.failures == 0 ? 0 : 1)
    }
}
