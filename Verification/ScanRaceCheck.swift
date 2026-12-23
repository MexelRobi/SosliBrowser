import Foundation
import Darwin

// Reproduces the shape of the scanCaches crash and verifies the fixed pattern.
//
// The original code appended to a shared Swift Array from inside
// DispatchQueue.concurrentPerform, and bumped two Int counters unguarded. That
// is undefined behaviour: Swift's Array buffer can be reallocated by one thread
// while another writes through a stale pointer, which is the EXC_BAD_ACCESS at
// the append line.
//
// Build with -sanitize=thread to make the race explicit:
//   swiftc -sanitize=thread -O0 -o race Verification/ScanRaceCheck.swift
//
// The harness runs the broken version behind a flag (it may crash — that is the
// point) and the fixed version, which must pass clean under TSan.

enum RaceCheck {
    static var failures = 0
    static func expect(_ condition: Bool, _ label: String) {
        if condition { print("  ok   \(label)") }
        else { print("  FAIL \(label)"); failures += 1 }
    }
}

struct Entry {
    let path: String
    let size: Int64
}

/// The ORIGINAL pattern — unsynchronised mutation of a captured Array plus
/// unguarded counter updates. Kept to demonstrate the defect under TSan.
func brokenScan(domains: [String]) -> ([Entry], Int) {
    var results: [Entry] = []
    var unreachable = 0
    DispatchQueue.concurrentPerform(iterations: domains.count) { i in
        let domain = domains[i]
        if i % 7 == 0 {
            unreachable += 1          // unsynchronised Int
            return
        }
        // Unsynchronised Array append: buffer reallocation races with writes.
        results.append(Entry(path: domain, size: Int64(i)))
    }
    return (results, unreachable)
}

/// The FIXED pattern — all shared mutation behind one lock, ordered reassembly
/// after the workers finish.
func fixedScan(domains: [String]) -> ([Entry], Int) {
    let lock = NSLock()
    var unreachable = 0
    var collected: [(index: Int, entry: Entry)] = []

    DispatchQueue.concurrentPerform(iterations: domains.count) { i in
        let domain = domains[i]
        if i % 7 == 0 {
            lock.lock(); unreachable += 1; lock.unlock()
            return
        }
        let entry = Entry(path: domain, size: Int64(i))
        lock.lock()
        collected.append((i, entry))
        lock.unlock()
    }

    let ordered = collected
        .sorted { $0.index < $1.index }
        .map(\.entry)
    return (ordered, unreachable)
}

func runRaceChecks() {
    let domainCount = 400
    let domains = (0..<domainCount).map { "/var/mobile/Library/Caches/com.test.\($0)" }

    print("fixedScan (concurrent)")
    // Run repeatedly: a race that needs two specific threads to interleave would
    // otherwise pass by luck.
    var mismatch = 0
    var orderMismatch = 0
    for _ in 0..<40 {
        let (entries, unreachable) = fixedScan(domains: domains)

        // Every non-skipped domain must be present exactly once.
        let expected = domainCount - (0..<domainCount).filter { $0 % 7 == 0 }.count
        if entries.count != expected || unreachable != domainCount - expected {
            mismatch += 1
        }
        // Order must follow the input, not thread completion order.
        let indices = entries.map { Int($0.size) }
        if indices != indices.sorted() { orderMismatch += 1 }
    }
    RaceCheck.expect(mismatch == 0, "40 runs: no lost or duplicated entries")
    RaceCheck.expect(orderMismatch == 0, "40 runs: deterministic input order")

    // Sizes are unique per domain, so a lost update would surface here.
    let (final, _) = fixedScan(domains: domains)
    RaceCheck.expect(Set(final.map(\.path)).count == final.count, "no duplicate paths")
    RaceCheck.expect(final.count == domainCount - (0..<domainCount).filter { $0 % 7 == 0 }.count,
                     "exact expected entry count")

    if CommandLine.arguments.contains("--run-broken") {
        print("brokenScan (known-bad, may crash)")
        let (brokenEntries, _) = brokenScan(domains: domains)
        print("      broken run produced \(brokenEntries.count) entries (expected may differ)")
    } else {
        print("  skip brokenScan (pass --run-broken to demonstrate)")
    }
}

runRaceChecks()
print(RaceCheck.failures == 0 ? "\nALL RACE CHECKS PASSED"
                              : "\n\(RaceCheck.failures) CHECK(S) FAILED")
exit(RaceCheck.failures == 0 ? 0 : 1)
