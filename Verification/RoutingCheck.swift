import Foundation

// Pure simulation of SosliEngine.routingDecision + the engine prefix matching,
// to prove (a) which module owns /var/mobile/Containers, (b) that a tie is now
// settled by priority and not array order, and (c) the /var ↔ /private/var
// mismatch that makes the listing engines return zero entries.

// MARK: - Models (mirroring the app types)

struct VectorPath {
    let path: String
    let minVersion: String?
    let maxVersion: String?
}

struct FakeExploit {
    let name: String
    let priority: Int
    let vectors: [VectorPath]
    let supportedEngines: [String]
}

enum RoutingCheck {
    static var failures = 0
    static func expect(_ condition: Bool, _ label: String) {
        if condition { print("  ok   \(label)") }
        else { print("  FAIL \(label)"); failures += 1 }
    }
}

// Exactly the vectors the app declares.
let badQuery = FakeExploit(name: "bad_query", priority: 0, vectors: [
    "/var/containers/Data/System",
    "/var/containers/Shared/SystemGroup",
    "/var/mobile/Containers/Data/Application",
    "/var/mobile/Containers/Data/InternalDaemon",
    "/var/mobile/Containers/Data/PluginKitPlugin",
    "/var/mobile/Containers/Shared/AppGroup",
    "/var/mobile/Containers/Shared/SystemGroup",
    "/var/mobile/Containers/Shared",
].map { VectorPath(path: $0, minVersion: nil, maxVersion: nil) },
    supportedEngines: ["auto", "inode", "fts", "ftw", "pathleak", "bad_query_list"])

let worseQuery = FakeExploit(name: "worse_query", priority: 1, vectors: [
    "/var/containers/Data/System",
    "/var/containers/Shared/SystemGroup",
    "/var/mobile/Containers/Data/Application",
    "/var/mobile/Containers/Data/InternalDaemon",
    "/var/mobile/Containers/Data/PluginKitPlugin",
    "/var/mobile/Containers/Shared/AppGroup",
    "/var/mobile/Containers/Shared/SystemGroup",
    "/var/mobile/Containers/Shared",
].map { VectorPath(path: $0, minVersion: nil, maxVersion: nil) },
    supportedEngines: ["auto", "inode", "fts", "ftw", "pathleak", "bad_query_list"])

let hotd0g = FakeExploit(name: "hotd0g", priority: 2, vectors: [
    "/private/var/mobile/Containers",
    "/private/var/mobile/Media",
    "/private/var/mobile/Library",
    "/private/var/mobile/Containers/Shared",
].map { VectorPath(path: $0, minVersion: nil, maxVersion: nil) },
    supportedEngines: ["auto", "hd_list", "inode", "fts", "ftw", "pathleak", "bad_query_list"])

/// Mirrors routingDecision: specificity first, then priority.
func route(_ path: String, registry: [FakeExploit]) -> (winner: String?, score: Int) {
    let variants = path.hasPrefix("/private/var")
        ? [path, String(path.dropFirst("/private".count))]
        : [path, "/private" + path]

    let ordered = registry.sorted {
        $0.priority == $1.priority ? $0.name < $1.name : $0.priority < $1.priority
    }

    var best: (name: String, score: Int)?
    var bestPriority = Int.max
    for exploit in ordered {
        var moduleBest = 0
        for vector in exploit.vectors {
            let score: Int
            if variants.contains(where: { $0.hasPrefix(vector.path) }) {
                score = 10_000 + vector.path.count
            } else if vector.path.hasPrefix(path) {
                score = path.count
            } else {
                continue
            }
            if score > moduleBest { moduleBest = score }
        }
        guard moduleBest > 0 else { continue }
        let better: Bool
        if let current = best {
            better = moduleBest != current.score ? moduleBest > current.score
                                                 : exploit.priority < bestPriority
        } else { better = true }
        if better { best = (exploit.name, moduleBest); bestPriority = exploit.priority }
    }
    return (best?.name, best?.score ?? 0)
}

/// Mirrors bad_query_list / pathleak prefix filtering for one directory.
/// fsgetpath always reports "/private/var/...", so the engine strips the
/// prefix only when the caller ALSO used the /private spelling.
func enginePrefixAccepts(dir: String, fsgetpathResult: String) -> Bool {
    var prefix = dir
    while prefix.count > 1 && prefix.hasSuffix("/") { prefix.removeLast() }
    var reported = fsgetpathResult
    // fsgetpath returns /private/var/...
    if reported.hasPrefix("/private/var/") { reported = String(reported.dropFirst("/private".count)) } // 8 chars
    guard reported.hasPrefix(prefix) else { return false }
    let rest = reported.dropFirst(prefix.count)
    guard rest.hasPrefix("/") else { return false }
    return !rest.dropFirst().contains("/")
}

func runRoutingChecks() {
    let registry = [badQuery, worseQuery, hotd0g]

    print("routing")

    // 1. /var/mobile/Containers IS a forward hit — but by hotd0g, through its
    //    "/private/var/mobile/Containers" vector, because the router expands the
    //    path to both spellings. bad_query only has ancestors for this path, so
    //    a "deeper" vector from a different module wins the subtree.
    let containers = route("/var/mobile/Containers", registry: registry)
    RoutingCheck.expect(containers.winner != nil, "/var/mobile/Containers routes")
    RoutingCheck.expect(containers.score > 10_000,
                        "it IS a forward hit (score \(containers.score))")
    RoutingCheck.expect(containers.winner == "hotd0g",
                        "…won by hotd0g via the /private spelling (\(containers.winner ?? "nil"))")

    // 2. The tie between bad_query and worse_query (identical vectors) is now
    //    settled by priority, not by array position.
    let shuffled = [hotd0g, worseQuery, badQuery]
    let a = route("/var/mobile/Containers/Shared/AppGroup", registry: registry)
    let b = route("/var/mobile/Containers/Shared/AppGroup", registry: shuffled)
    RoutingCheck.expect(a.winner == "bad_query", "AppGroup owned by bad_query (p0)")
    RoutingCheck.expect(a.winner == b.winner, "registry order no longer changes the winner")
    RoutingCheck.expect(a.score == b.score, "same score regardless of registry order")

    // 3. Sibling vectors both resolve to bad_query as forward hits. Their scores
    //    differ only because the vector paths have different lengths — that is
    //    correct, specificity is measured per vector.
    let shared = route("/var/mobile/Containers/Shared/SystemGroup", registry: registry)
    let appGroup = route("/var/mobile/Containers/Shared/AppGroup", registry: registry)
    RoutingCheck.expect(shared.winner == "bad_query", "Shared/SystemGroup → bad_query")
    RoutingCheck.expect(appGroup.winner == "bad_query", "Shared/AppGroup → bad_query")
    RoutingCheck.expect(shared.score > 10_000 && appGroup.score > 10_000,
                        "both are forward hits (\(shared.score) / \(appGroup.score))")

    // 4. hotd0g owns the /private spelling for Containers, bad_query the /var one.
    let priv = route("/private/var/mobile/Containers", registry: registry)
    RoutingCheck.expect(priv.winner == "hotd0g",
                        "/private/var/mobile/Containers owned by hotd0g (\(priv.winner ?? "nil"))")
    RoutingCheck.expect(priv.score > 10_000, "and it is a forward hit")

    print("engine prefix matching (why NO ACCESS)")

    // 5. This is the failure: hotd0g (chosen for the /private Containers vector)
    //    is asked to list "/private/var/mobile/Containers" with pathleak, which
    //    strips /private from the fsgetpath result and then compares against a
    //    prefix that still HAS it.
    let fsResult = "/private/var/mobile/Containers/ABC-123"
    RoutingCheck.expect(enginePrefixAccepts(dir: "/var/mobile/Containers", fsgetpathResult: fsResult),
                        "/var spelling matches after the strip")
    RoutingCheck.expect(!enginePrefixAccepts(dir: "/private/var/mobile/Containers", fsgetpathResult: fsResult),
                        "/private spelling does NOT match — this is the bug")

    // 6. Same for bad_query_list, which has the identical flaw.
    let fsResult2 = "/private/var/mobile/Containers/Shared/AppGroup/UUID"
    RoutingCheck.expect(!enginePrefixAccepts(dir: "/private/var/mobile/Containers/Shared/AppGroup",
                                             fsgetpathResult: fsResult2),
                        "bad_query_list fails the same way on /private paths")

    // 7. Both spellings must therefore be probed. This is the fix contract.
    func probeBoth(_ dirs: [String]) -> Bool {
        dirs.contains { enginePrefixAccepts(dir: $0, fsgetpathResult: fsResult) }
    }
    RoutingCheck.expect(probeBoth(["/private/var/mobile/Containers", "/var/mobile/Containers"]),
                        "probing both spellings recovers the listing")
}

runRoutingChecks()
print(RoutingCheck.failures == 0 ? "\nALL ROUTING CHECKS PASSED"
                                 : "\n\(RoutingCheck.failures) CHECK(S) FAILED")
exit(RoutingCheck.failures == 0 ? 0 : 1)
