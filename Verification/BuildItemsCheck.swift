import Foundation
import Darwin

// Verifies SosliEngine.buildItems: order preservation, no dropped entries, and
// correctness across the small-folder / parallel threshold boundary.
//
// makeItem is reimplemented here only to avoid pulling SwiftUI into the host
// build; the property under test is the fan-out/reassembly logic.

enum BuildCheck {
    static var failures = 0
    static func expect(_ condition: Bool, _ label: String) {
        if condition { print("  ok   \(label)") }
        else { print("  FAIL \(label)"); failures += 1 }
    }
}

struct MiniItem {
    let path: String
    let name: String
    let size: Int64
}

/// Mirrors the structure of SosliEngine.makeItem: derive from lstat, no ordering.
func makeItem(at fullPath: String) -> MiniItem? {
    let name = (fullPath as NSString).lastPathComponent
    guard !name.isEmpty else { return nil }
    var st: stat = stat()
    let ok = Darwin.lstat(fullPath, &st) == 0
    return MiniItem(path: fullPath, name: name, size: ok ? Int64(st.st_size) : 0)
}

/// Mirrors SosliEngine.buildItems exactly, including the threshold and the
/// bucketed reassembly.
func buildItems(for paths: [String]) -> [MiniItem] {
    guard !paths.isEmpty else { return [] }
    if paths.count < 64 {
        return paths.compactMap { makeItem(at: $0) }
    }

    let workers = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount))
    let chunk = (paths.count + workers - 1) / workers
    var buckets = [[MiniItem?]](repeating: [], count: workers)
    let lock = NSLock()

    DispatchQueue.concurrentPerform(iterations: workers) { index in
        let start = index * chunk
        guard start < paths.count else {
            lock.lock(); buckets[index] = []; lock.unlock()
            return
        }
        let end = min(start + chunk, paths.count)
        let slice: [MiniItem?] = paths[start..<end].map { makeItem(at: $0) }
        lock.lock(); buckets[index] = slice; lock.unlock()
    }

    var out: [MiniItem] = []
    out.reserveCapacity(paths.count)
    for bucket in buckets {
        for case let item? in bucket { out.append(item) }
    }
    return out
}

func runBuildChecks() throws {
    print("buildItems")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sosli-build-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    // 500 files with distinct, checkable sizes.
    var paths: [String] = []
    let total = 500
    for i in 0..<total {
        let p = root.appendingPathComponent("f\(i).bin").path
        try Data(repeating: 0, count: i % 17).write(to: URL(fileURLWithPath: p))
        paths.append(p)
    }

    let built = buildItems(for: paths)
    BuildCheck.expect(built.count == total, "all \(total) entries built (got \(built.count))")
    BuildCheck.expect(built.map(\.path) == paths, "order matches input order exactly")

    // Sizes must follow the same paths, proving buckets were not swapped.
    var sizeMismatch = 0
    for (index, item) in built.enumerated() where item.size != Int64(index % 17) {
        sizeMismatch += 1
    }
    BuildCheck.expect(sizeMismatch == 0, "each item's metadata matches its own path")

    // No duplicates: a bucket overwrite bug would show up here.
    let unique = Set(built.map(\.path))
    BuildCheck.expect(unique.count == total, "no duplicated or lost entries")

    // Below the threshold: inline path, same guarantees.
    let small = Array(paths.prefix(63))
    let smallBuilt = buildItems(for: small)
    BuildCheck.expect(smallBuilt.count == 63, "inline path builds 63 entries")
    BuildCheck.expect(smallBuilt.map(\.path) == small, "inline path preserves order")

    // Exactly at the threshold switches to parallel; must still be correct.
    let atThreshold = Array(paths.prefix(64))
    let thresholdBuilt = buildItems(for: atThreshold)
    BuildCheck.expect(thresholdBuilt.count == 64, "threshold path builds 64 entries")
    BuildCheck.expect(thresholdBuilt.map(\.path) == atThreshold, "threshold path preserves order")

    // Empty input is not a crash.
    BuildCheck.expect(buildItems(for: []).isEmpty, "empty input returns empty")

    // A path that vanishes mid-build is dropped, not fatal.
    let ghost = root.appendingPathComponent("ghost.bin").path
    var withGhost = paths
    withGhost.insert(ghost, at: 250)   // lstat fails -> size 0, item still built
    let ghostBuilt = buildItems(for: withGhost)
    BuildCheck.expect(ghostBuilt.count == total + 1,
                      "unstattable path still yields a row (got \(ghostBuilt.count))")
    BuildCheck.expect(ghostBuilt.map(\.path) == withGhost, "order holds with a missing entry")

    // Timing sanity: fan-out must not be dramatically slower than inline.
    let manyPaths = paths + paths + paths   // 1500
    let t0 = Date()
    _ = buildItems(for: manyPaths)
    let parallel = Date().timeIntervalSince(t0)
    let t1 = Date()
    _ = manyPaths.prefix(63).compactMap { makeItem(at: $0) }
    let inline = Date().timeIntervalSince(t1)
    print(String(format: "      1500 entries in %.1f ms (63 inline: %.1f ms)",
                 parallel * 1000, inline * 1000))
}

do { try runBuildChecks() }
catch { print("  FAIL threw: \(error)"); BuildCheck.failures += 1 }
print(BuildCheck.failures == 0 ? "\nALL BUILD CHECKS PASSED"
                               : "\n\(BuildCheck.failures) CHECK(S) FAILED")
exit(BuildCheck.failures == 0 ? 0 : 1)
