import Foundation

// Tests for the hotd0g route decision. This is the logic that produced:
//
//   [hotd0g] grant /var/mobile/Containers
//   [hotd0g]   resolveBookmarkData -> wrapper=nil error=NSPOSIXErrorDomain 1
//
// The browser navigated "/var/mobile/Containers", every route test compared
// against "/private/var/...", so nothing matched and the path fell through to
// the carrier-bookmark route — which cannot bookmark a path it cannot lstat.
//
// Hotd0gRoute.swift has no UIKit dependency and is compiled in directly.

enum RouteCheck {
    static var failures = 0
    static func expect(_ condition: Bool, _ label: String) {
        if condition { print("  ok   \(label)") }
        else { print("  FAIL \(label)"); failures += 1 }
    }
}

func runRouteChecks() {
    print("Hotd0gPath.canonical")
    RouteCheck.expect(Hotd0gPath.canonical("/var/mobile/Containers") == "/private/var/mobile/Containers",
                      "/var/... gains the /private prefix")
    RouteCheck.expect(Hotd0gPath.canonical("/private/var/mobile/Containers") == "/private/var/mobile/Containers",
                      "already-canonical paths are untouched")
    RouteCheck.expect(Hotd0gPath.canonical("/var") == "/private/var",
                      "/var itself normalises")
    RouteCheck.expect(Hotd0gPath.canonical("/private/var") == "/private/var",
                      "/private/var is idempotent")
    RouteCheck.expect(Hotd0gPath.canonical("/etc/hosts") == "/etc/hosts",
                      "unrelated paths pass through")
    RouteCheck.expect(Hotd0gPath.canonical("/variable") == "/variable",
                      "'/variable' is not treated as '/var'")

    print("Hotd0gPath.variants")
    let v = Hotd0gPath.variants("/var/mobile/Containers")
    RouteCheck.expect(v.first == "/private/var/mobile/Containers", "canonical form comes first")
    RouteCheck.expect(v.count == 2 && v[1] == "/var/mobile/Containers", "both spellings offered")

    print("Hotd0gRoute.forPath — the actual failure")
    // The log line: "/var/mobile/Containers" must NOT route to carrier.
    RouteCheck.expect(Hotd0gRoute.forPath("/var/mobile/Containers") == .photos,
                      "/var/mobile/Containers → photos (was carrier)")
    RouteCheck.expect(Hotd0gRoute.forPath("/private/var/mobile/Containers") == .photos,
                      "/private/var/mobile/Containers → photos")

    // Every /var spelling must reach the same route as its /private twin.
    let pairs = [
        "/var/mobile/Media", "/private/var/mobile/Media",
        "/var/mobile/Library", "/private/var/mobile/Library",
        "/var/mobile/Containers/Data/Application",
        "/private/var/mobile/Containers/Data/Application",
        "/var/mobile/Containers/Shared/AppGroup",
        "/private/var/mobile/Containers/Shared/AppGroup",
    ]
    for i in stride(from: 0, to: pairs.count, by: 2) {
        let a = Hotd0gRoute.forPath(pairs[i])
        let b = Hotd0gRoute.forPath(pairs[i + 1])
        RouteCheck.expect(a == b, "spellings agree: \(pairs[i])")
    }

    RouteCheck.expect(Hotd0gRoute.forPath("/var/mobile/Media") == .photos, "Media → photos")
    RouteCheck.expect(Hotd0gRoute.forPath("/var/mobile/Library") == .localStorage,
                      "Library → localStorage")
    RouteCheck.expect(Hotd0gRoute.forPath("/var/mobile/Library/SMS") == .localStorage,
                      "Library/SMS → localStorage")
    RouteCheck.expect(Hotd0gRoute.forPath("/var/mobile/Containers/Shared") == .photos,
                      "Containers/Shared → photos")

    // Paths the carrier route is genuinely for.
    RouteCheck.expect(Hotd0gRoute.forPath("/private/var/mobile/Library/Mobile Documents") == .localStorage,
                      "Mobile Documents routes via localStorage (Library subtree)")
    RouteCheck.expect(Hotd0gRoute.forPath("/private/var") == .carrier,
                      "bare /private/var → carrier")
    RouteCheck.expect(Hotd0gRoute.forPath("/var") == .carrier,
                      "bare /var → carrier (not photos)")

    print("regression: nothing in the /var tree falls to carrier")
    // The whole point: a /var path under the vectors must never land on carrier,
    // because carrier needs an lstat and those paths do not permit one.
    let vectorPaths = [
        "/var/mobile/Containers", "/var/mobile/Media", "/var/mobile/Library",
        "/var/mobile/Containers/Shared", "/var/mobile/Containers/Data/Application",
        "/var/mobile/Containers/Shared/AppGroup",
    ]
    for p in vectorPaths {
        RouteCheck.expect(Hotd0gRoute.forPath(p) != .carrier,
                          "\(p) does not use the carrier route")
    }
}

@main
struct RouteMain {
    static func main() {
        runRouteChecks()
        print(RouteCheck.failures == 0 ? "\nALL ROUTE CHECKS PASSED"
                                       : "\n\(RouteCheck.failures) CHECK(S) FAILED")
        exit(RouteCheck.failures == 0 ? 0 : 1)
    }
}
