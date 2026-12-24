import SwiftUI
import Darwin
import Combine
import os

/// `SosliFileItem` lives in Models/SosliFileItem.swift — it now carries the
/// POSIX type, exact byte size, mtime and lock state for every entry.
class SosliEngine: ObservableObject {
    @Published var registry: [ExploitPrimitive] = []
    @Published var selectedIndex: Int = 0 { didSet { checkCurrentCompatibility() } }
    @Published var activeHandles: [String: Int64] = [:]
    @Published var log: String = "SosliEngine ready."
    @Published var compatible: Bool = false
    @Published var discoveredContainers: [String] = []
    @Published var isLoading: Bool = false
    @Published var bookmarks: [String] = (UserDefaults.standard.stringArray(forKey: "sosli_bookmarks") ?? []) {
        didSet { UserDefaults.standard.set(bookmarks, forKey: "sosli_bookmarks") }
    }
    @Published var exportURL: URL?
    @Published var showHiddenFiles: Bool = (UserDefaults.standard.bool(forKey: "sosli_show_hidden")) {
        didSet { UserDefaults.standard.set(showHiddenFiles, forKey: "sosli_show_hidden") }
    }
    /// Folder-view ordering. Persisted so it survives navigation.
    @Published var sortMode: SosliSortMode = {
        if let raw = UserDefaults.standard.string(forKey: "sosli_sort_mode"),
           let mode = SosliSortMode(rawValue: raw) { return mode }
        return .dateNewest
    }() {
        didSet { UserDefaults.standard.set(sortMode.rawValue, forKey: "sosli_sort_mode") }
    }
    /// Globally selected directory-listing backend — applies to all paths
    /// served by any primitive that supports the chosen engine.
    @Published var listEngine: ListEngine = {
        if let raw = UserDefaults.standard.string(forKey: "sosli_list_engine"),
           let engine = ListEngine(rawValue: raw) { return engine }
        return .auto
    }() {
        didSet { UserDefaults.standard.set(listEngine.rawValue, forKey: "sosli_list_engine") }
    }

    /// Per-path diagnostics from the last listing attempt — one line per
    /// engine tried. Non-empty only when the primary engine came back empty.
    @Published var lastListingDiagnostics: [String] = []
    /// errno of opendir() on the last empty listing: 0 = folder is genuinely
    /// empty (no access problem), non-zero = no access at all.
    @Published var lastListingErrno: Int32 = 0

    /// Summary of the last cache-cleaner scan — shown by CacheCleanerView
    /// when the scan came back with zero reachable containers.
    @Published var lastCacheScanSummary: String = ""

    /// Live progress of the running cache scan (main thread only).
    @Published var cacheScanPhase: String = ""
    @Published var cacheScanDone: Int = 0
    @Published var cacheScanTotal: Int = 0

    var current: ExploitPrimitive { registry[selectedIndex] }
    var hasActiveExploit: Bool { !activeHandles.isEmpty }

    /// All currently compatible modules (the ones allowed to run).
    /// A module blocked for this iOS build never reaches this list, so it can
    /// neither run nor claim paths.
    var compatibleExploits: [ExploitPrimitive] { registry.filter { $0.isUsable() } }

    /// Aggregated roots across ALL compatible exploits (not just the selected module).
    var activeRoots: [String] {
        let currentOS = UIDevice.current.systemVersion
        var roots: [String] = []
        for exploit in compatibleExploits {
            for vector in exploit.availableVectors(for: currentOS) where discoveredContainers.contains(where: { $0.hasPrefix(vector.path) }) {
                if !roots.contains(vector.path) { roots.append(vector.path) }
            }
        }
        return roots
    }

    init() {
        registry = ExploitRegistry.all()
        if selectedIndex >= registry.count { selectedIndex = 0 }
        checkCurrentCompatibility()
    }

    func checkCurrentCompatibility() {
        self.compatible = current.isUsable()
    }

    /// Engines tried automatically, in order. `.auto` is the primitive's native
    /// implementation; inode/fts/ftw are excluded on purpose — they are
    /// manual-only (slow or scope-bound) and live behind the overlay buttons.
    static let autoChain: [ListEngine] = [.auto, .pathleak, .badQuery, .hotd0g]

    // MARK: - Path routing

    /// Which exploit is responsible for this path?
    ///
    /// Ranking, in order:
    ///  1. **Specificity** — a forward hit (the path is inside a vector) beats an
    ///     ancestor hit (the path merely contains vectors further down).
    ///  2. **Longest vector** — the most specific owning vector wins.
    ///  3. **Priority** — explicit per-module rank, so a tie never depends on
    ///     registry array order.
    ///
    /// Ancestor hits matter because parents such as `/var` or `/etc` match no
    /// vector forward at all; without them the listing would fall through to
    /// "no exploit for path" and the fallback chain would never run.
    func exploit(for path: String) -> ExploitPrimitive? {
        routingDecision(for: path)?.exploit
    }

    /// Full routing trace for one path — the winner plus every module that
    /// claimed it. The browser shows this when a folder comes back NO ACCESS,
    /// so "why is this routed to X?" has an answer instead of a guess.
    func routingDecision(for path: String) -> (exploit: ExploitPrimitive, score: Int, claims: [String])? {
        let currentOS = UIDevice.current.systemVersion
        // /var/... and /private/var/... are the same inode — compare both.
        let variants = path.hasPrefix("/private/var")
            ? [path, String(path.dropFirst("/private".count))]
            : [path, "/private" + path]

        var best: (exploit: ExploitPrimitive, score: Int)?
        var bestPriority = Int.max
        var claims: [String] = []

        // Iterate deterministically: priority first, then name. The registry
        // array is an execution order, not a routing rule.
        let ordered = compatibleExploits.sorted {
            $0.priority == $1.priority ? $0.name < $1.name : $0.priority < $1.priority
        }

        for exploit in ordered {
            var moduleBest = 0
            var moduleHit: String?
            for vector in exploit.availableVectors(for: currentOS) {
                let score: Int
                if variants.contains(where: { $0.hasPrefix(vector.path) }) {
                    // Forward hit: this vector owns the path. Longer = deeper.
                    score = 10_000 + vector.path.count
                } else if vector.path.hasPrefix(path) {
                    // Ancestor hit: the path contains vectors further down.
                    score = path.count
                } else {
                    continue
                }
                if score > moduleBest {
                    moduleBest = score
                    moduleHit = vector.path
                }
            }
            guard moduleBest > 0, let hit = moduleHit else { continue }
            claims.append("\(exploit.name) (p\(exploit.priority)) via \(hit) → \(moduleBest)")

            let priority = exploit.priority
            let better: Bool
            if let current = best {
                if moduleBest != current.score {
                    better = moduleBest > current.score          // specificity first
                } else {
                    better = priority < bestPriority             // then priority
                }
            } else {
                better = true
            }
            if better {
                best = (exploit, moduleBest)
                bestPriority = priority
            }
        }
        guard let best else { return nil }
        return (best.exploit, best.score, claims)
    }

    // MARK: - Execution

    /// Ensures the sandbox escape has run before a feature needs grants.
    /// Calls execute() when no handles are open yet, then polls until the
    /// run finished (or nothing was compatible) and calls completion on main.
    func executeIfNeeded(completion: @escaping () -> Void) {
        if activeHandles.isEmpty && !isLoading {
            execute()
        }
        func poll() {
            if !isLoading {
                completion()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { poll() }
            }
        }
        poll()
    }

    /// Runs ALL compatible exploits so each keeps its path scope open.
    func execute() {
        guard activeHandles.isEmpty else { return }
        let targets = compatibleExploits
        guard !targets.isEmpty else {
            log.append("\n[SosliEngine] No compatible primitive for iOS \(UIDevice.current.systemVersion).")
            return
        }
        isLoading = true
        let engine = listEngine // capture on main — background must not touch @Published

        DispatchQueue.global(qos: .userInitiated).async {
            var tempLog = ""
            var mergedHandles: [String: Int64] = [:]
            var localContainers: [String] = []
            let currentOS = UIDevice.current.systemVersion

            for exploit in targets {
                tempLog.append("\n=== \(exploit.name.uppercased()) ===")
                let handles = exploit.run(log: &tempLog)
                for (path, handle) in handles where mergedHandles[path] == nil {
                    mergedHandles[path] = handle
                }
                for vector in exploit.availableVectors(for: currentOS) {
                    let entries = exploit.listDirectory(at: vector.path, maxInode: 500000, engine: engine)
                    for entry in entries where !localContainers.contains(entry) {
                        localContainers.append(entry)
                    }
                }
            }

            DispatchQueue.main.async {
                self.log.append(tempLog)
                self.activeHandles = mergedHandles
                self.discoveredContainers = localContainers
                self.isLoading = false
            }
        }
    }

    /// Paths whose escape handshake is currently in flight. Without this, every
    /// row that appears starts its own runJIT for the same folder — the escape
    /// runs N times in parallel and each completion re-renders the UI. Guarded
    /// by `jitLock` because requesters arrive from several threads.
    private var jitInFlight: Set<String> = []
    private var jitWaiters: [String: [(Int64) -> Void]] = [:]
    private let jitLock = NSLock()

    /// Async variant of requestJITToken — runs the escape handshake on a
    /// background queue so the main thread never blocks (the sync version
    /// hangs the UI when called from onAppear). Completion runs on main.
    ///
    /// Requests for a path already being opened join that request instead of
    /// starting a second handshake.
    func requestJITTokenAsync(for filePath: String, completion: @escaping (Int64) -> Void) {
        if let existing = activeHandles[filePath] {
            completion(existing)
            return
        }
        guard let exploit = exploit(for: filePath) else {
            completion(-1)
            return
        }

        jitLock.lock()
        if jitWaiters[filePath] != nil {
            // A handshake for this path is already running: subscribe to it.
            jitWaiters[filePath]?.append(completion)
            jitLock.unlock()
            return
        }
        jitWaiters[filePath] = [completion]
        jitLock.unlock()

        DispatchQueue.global(qos: .userInitiated).async {
            let handle = exploit.runJIT(for: filePath)

            self.jitLock.lock()
            let waiters = self.jitWaiters.removeValue(forKey: filePath) ?? []
            self.jitLock.unlock()

            DispatchQueue.main.async {
                if handle >= 0 { self.activeHandles[filePath] = handle }
                for waiter in waiters { waiter(handle) }
            }
        }
    }

    /// Request a JIT handle through the exploit responsible for the path.
    /// Blocking — never call this from the main thread; use the async variant.
    func requestJITToken(for filePath: String) -> Int64 {
        if let existing = activeHandles[filePath] { return existing }
        guard let exploit = exploit(for: filePath) else { return -1 }
        let handle = exploit.runJIT(for: filePath)
        if handle >= 0 {
            DispatchQueue.main.async { self.activeHandles[filePath] = handle }
        }
        return handle
    }

    func fetchDirectory(at path: String, completion: @escaping ([SosliFileItem]) -> Void) {
        let decision = routingDecision(for: path)
        let responsible = decision?.exploit
        let carriers = compatibleExploits          // captured on main
        let engine = listEngine // capture on main — background must not touch @Published

        // The routing trace is computed here, on main, and handed to the
        // background block. When a folder comes back NO ACCESS this explains
        // which module claimed it and whether nobody did.
        let routingLines: [String] = {
            guard let decision else {
                return ["routing: NO MODULE CLAIMS THIS PATH"]
            }
            var lines = ["routing: \(decision.exploit.name) (score \(decision.score))"]
            for claim in decision.claims { lines.append("  claim: \(claim)") }
            if decision.score < 10_000 {
                lines.append("  note: only an ANCESTOR vector matched — no module owns this subtree")
            }
            return lines
        }()

        DispatchQueue.global(qos: .userInteractive).async {
            func probeErrno(_ p: String) -> Int32 {
                guard let d = opendir(p) else { return errno }
                closedir(d)
                return 0
            }
            var results: [SosliFileItem] = []
            let fm = FileManager.default

            // Diagnostics are per-fetch: always reset first so a stale state
            // from a previous directory can never leak into this one.
            func setDiagnostics(_ lines: [String], errno: Int32) {
                DispatchQueue.main.async {
                    self.lastListingDiagnostics = lines
                    self.lastListingErrno = errno
                }
            }

            // Exploit-backed listing when a module is responsible for this path.
            // If none claims it (e.g. /var, /etc), any compatible module still
            // serves as carrier for the generic enumerators.
            if let exploit = responsible ?? carriers.first {
                // Directory listings are produced by inode enumerators that work
                // without a scope, but descending into the folder and reading file
                // metadata needs an actual extension for THIS path. Directories
                // were never granted before — only files were — so every
                // intermediate folder was enumerable but not openable.
                if probeErrno(path) != 0 {
                    // Fire-and-forget: the escape handshake can take a while and
                    // the listing below does not need it (exploit engines work
                    // without a scope). Blocking here serialised the whole fetch
                    // behind the handshake.
                    self.requestJITTokenAsync(for: path) { _ in }
                }

                // Try every AUTOMATIC engine in turn until one returns entries.
                // inode/fts/ftw are deliberately excluded — they are manual-only
                // (slow or scope-bound) and stay behind the overlay buttons.
                var diagnostics: [String] = []
                var foundLines: [String] = []
                for candidate in Self.autoChain /* native first, then fallbacks */ {
                    guard candidate == .auto || exploit.supportedEngines.contains(candidate) else { continue }
                    let attempt = exploit.listDirectory(at: path, maxInode: 350000, engine: candidate)
                    let label = candidate == .auto ? "auto (native \(exploit.name))" : candidate.rawValue
                    diagnostics.append("\(label): \(attempt.count) entries")
                    if !attempt.isEmpty {
                        foundLines = attempt
                        break
                    }
                }

                let errno = probeErrno(path)
                // Overlay only when nothing was found AND the folder is actually
                // inaccessible. A genuinely empty folder stays silent.
                if foundLines.isEmpty && errno != 0 {
                    // geod and installcoord both grant through a per-directory
                    // container query, and fetchDirectory fires that
                    // fire-and-forget — so the first visit always said NO
                    // ACCESS. Ask synchronously here and report the real result.
                    var grantLines: [String] = []
                    if exploit.name == "geod" || exploit.name == "installcoord" {
                        let handle = exploit.runJIT(for: path)
                        let detail = exploit.name == "geod"
                            ? SosliEngine.lastGrantDetail()
                            : SosliEngine.installCoordDetail()
                        grantLines.append(handle >= 0
                            ? "grant: handle \(handle)"
                            : "grant: refused (\(handle)) — \(detail)")
                        if handle >= 0, let names = try? fm.contentsOfDirectory(atPath: path), !names.isEmpty {
                            let fullPaths = names.map { (path as NSString).appendingPathComponent($0) }
                            results = SosliEngine.buildItems(for: fullPaths)
                            setDiagnostics([], errno: 0)
                            let sorted = results.sorted { $0.isDirectory && !$1.isDirectory }
                            DispatchQueue.main.async { completion(sorted) }
                            return
                        }
                    }
                    setDiagnostics(grantLines + diagnostics + routingLines, errno: errno)
                } else {
                    setDiagnostics([], errno: 0)
                }
                // Metadata for N entries is N lstat + up to 4 access() calls.
                // Building them one at a time over a 5000-entry folder is the
                // remaining listing stall, so split across workers. Order is
                // restored afterwards; makeItem is pure apart from the lstat.
                results = SosliEngine.buildItems(for: foundLines)
            } else {
                // No exploit owns this path. Plain listing is the only option —
                // record the routing trace plus the errno so the overlay can say
                // whether nobody claimed the folder or access was refused.
                let errno = probeErrno(path)
                if errno != 0 {
                    setDiagnostics(routingLines + ["opendir: errno \(errno) (\(Self.errnoName(errno)))"], errno: errno)
                } else {
                    setDiagnostics([], errno: 0)
                }
            }

            // Fallback: plain directory listing (own container / already-granted
            // paths). Runs whenever the exploit listing came back empty — same
            // behavior as the original engine.
            if results.isEmpty {
                if let files = try? fm.contentsOfDirectory(atPath: path) {
                    let fullPaths = files.map { (path as NSString).appendingPathComponent($0) }
                    results = SosliEngine.buildItems(for: fullPaths)
                }
            }
            let sorted = results.sorted { $0.isDirectory && !$1.isDirectory }
            DispatchQueue.main.async { completion(sorted) }
        }
    }

    /// Detail line of the last geod handshake (resolved path, token state,
    /// activation result). Empty for other modules — the overlay uses it to say
    /// WHY the grant failed instead of only that access was refused.
    static func lastGrantDetail() -> String {
        guard let raw = geod_status() else { return "no detail" }
        defer { free(raw) }
        let detail = String(cString: raw)
        return detail.isEmpty ? "no detail" : detail
    }

    /// Same for installcoord: the class-13 status line of the last grant.
    static func installCoordDetail() -> String {
        guard let raw = installcoord_status() else { return "no detail" }
        defer { free(raw) }
        let detail = String(cString: raw)
        return detail.isEmpty ? "no detail" : detail
    }

    /// errno → short name, so the overlay says "EACCES" instead of a bare 13.
    static func errnoName(_ code: Int32) -> String {
        switch code {
        case 0:     return "ok"
        case 1:     return "EPERM"
        case 2:     return "ENOENT"
        case 13:    return "EACCES"
        case 20:    return "ENOTDIR"
        case 21:    return "EISDIR"
        case 36:    return "ENAMETOOLONG"
        case 60:    return "ELOOP"
        default:    return "errno \(code)"
        }
    }

    /// Builds one browser row from POSIX metadata only.
    ///
    /// `lstat` (not `stat`) is the source of truth: it reports symlinks as
    /// symlinks, never follows a link out of the sandbox, and works on entries
    /// whose contents are unreadable. A failing entry becomes a `[Locked]` row
    /// instead of aborting the whole listing.
    static func makeItem(at fullPath: String) -> SosliFileItem? {
        let name = (fullPath as NSString).lastPathComponent
        guard !name.isEmpty else { return nil }

        var st: stat = stat()
        let statOK = Darwin.lstat(fullPath, &st) == 0

        var kind: SosliFileKind = .unknown
        if statOK {
            switch st.st_mode & S_IFMT {
            case S_IFDIR:  kind = .directory
            case S_IFREG:  kind = .file
            case S_IFLNK:  kind = .symlink
            case S_IFIFO:  kind = .fifo
            case S_IFSOCK: kind = .socket
            case S_IFCHR, S_IFBLK: kind = .device
            default:       kind = .unknown
            }
        }

        var linkTarget: String?
        if kind == .symlink {
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            if readlink(fullPath, &buf, buf.count - 1) > 0 {
                linkTarget = String(cString: buf)
            }
        }

        // A symlink to a directory is navigable — decide from the target, but
        // keep the row typed as a symlink.
        var navigable = kind == .directory
        if kind == .symlink {
            var target: stat = stat()
            navigable = fstatat(AT_FDCWD, fullPath, &target, 0) == 0 && (target.st_mode & S_IFMT) == S_IFDIR
        }

        let size = Int64(st.st_size)
        let modified: Date? = statOK
            ? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
                   + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
            : nil
        let changed: Date? = statOK
            ? Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec))
            : nil

        // Authoritative access — the same probe the Info sheet uses, so the row
        // badge and the sheet can never contradict each other. `lstat` already
        // succeeded, which proves the path exists, so the F_OK check is skipped
        // (three syscalls instead of four).
        let access: SosliAccess = statOK
            ? SosliAccess.probe(path: fullPath, knownExists: true)
            : .none

        // Locked = we cannot even stat it, or it refuses a read probe.
        var locked = !statOK || access == .none
        if !locked, !navigable, !access.canRead {
            locked = true
        }

        // Magic bytes are deliberately NOT read here: listing must stay a
        // pure lstat pass. The row sniffs its own header lazily (FileMagic is
        // cached by path+size+mtime, so re-renders cost nothing).
        return SosliFileItem(
            name: name, path: fullPath, kind: kind, size: size,
            modified: modified, changed: changed,
            mode: st.st_mode, access: access,
            isLocked: locked, magic: .data, linkTarget: linkTarget)
    }

    /// Builds rows for a whole listing, fanning the per-entry syscalls
    /// (`lstat` + up to four `access`) across workers.
    ///
    /// A folder with 5000 entries means 5000 serialised lstat calls otherwise,
    /// which is exactly the pause you feel on a big cache directory. Small
    /// folders are built inline: below the threshold the dispatch costs more
    /// than the calls. Output order matches the input order.
    static func buildItems(for paths: [String]) -> [SosliFileItem] {
        guard !paths.isEmpty else { return [] }
        if paths.count < 64 {
            return paths.compactMap { makeItem(at: $0) }
        }

        let workers = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount))
        let chunk = (paths.count + workers - 1) / workers
        var buckets = [[SosliFileItem?]](repeating: [], count: workers)
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: workers) { index in
            let start = index * chunk
            guard start < paths.count else {
                lock.lock(); buckets[index] = []; lock.unlock()
                return
            }
            let end = min(start + chunk, paths.count)
            let slice: [SosliFileItem?] = paths[start..<end].map {
                makeItem(at: $0)
            }
            lock.lock(); buckets[index] = slice; lock.unlock()
        }

        // Reassemble in the original order so the UI does not reshuffle.
        var out: [SosliFileItem] = []
        out.reserveCapacity(paths.count)
        for bucket in buckets {
            for case let item? in bucket { out.append(item) }
        }
        return out
    }

    /// Folder-aware destination for an entry. nil = not a folder at all.
    /// Both the browser row and the scan sheet route through here, so the
    /// "is it a folder?" decision and the navigation target cannot diverge.
    static func folderDestination(for item: SosliFileItem) -> String? {
        if item.isDirectory { return item.path }
        guard item.isSymlink else { return nil }
        var target: stat = stat()
        guard fstatat(AT_FDCWD, item.path, &target, 0) == 0,
              (target.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return SosliSubBrowserView.resolveSymlink(item.path) ?? item.path
    }

    // MARK: - Recursive scan (find-equivalent)

    /// Live scan state, published for the scan sheet header.
    @Published var scanRunning: Bool = false
    @Published var scanProgress: SosliScanProgress = SosliScanProgress()
    @Published var scanMatches: [SosliFileItem] = []
    @Published var scanRoot: String = ""

    private var activeScanner: SosliScanner?

    func cancelScan() {
        activeScanner?.cancel()
    }

    /// Streams matches into `scanMatches` while the walk runs, so the sheet
    /// fills up progressively instead of freezing on a 400k-entry tree.
    /// `onFinish` runs on main with the final result set.
    func scan(root: String,
              query: SosliScanQuery,
              limits: SosliScanner.Limits = SosliScanner.Limits(),
              onFinish: (([SosliFileItem]) -> Void)? = nil) {
        cancelScan()
        let scanner = SosliScanner()
        activeScanner = scanner
        scanRunning = true
        scanProgress = SosliScanProgress()
        scanMatches = []
        scanRoot = root

        DispatchQueue.global(qos: .userInitiated).async {
            // Every lock-protected path under the sandbox needs its JIT grant
            // before lstat/open will answer; do it once for the root.
            _ = self.requestJITToken(for: root)

            // Batched hand-off: one main-thread hop per 120 ms, never per hit.
            var pending: [SosliFileItem] = []
            var lastFlush = Date.distantPast
            func flush() {
                guard !pending.isEmpty else { return }
                let batch = pending
                pending.removeAll()
                DispatchQueue.main.async { self.scanMatches.append(contentsOf: batch) }
            }

            // Escape-enabled fallback: when the sandbox refuses a directory but
            // an exploit holds a handle for that scope, this still returns names.
            let carriers = self.compatibleExploits
            let engineSnapshot = self.listEngine
            let fallback: ((String) -> [String])? = carriers.isEmpty ? nil : { dir in
                guard let exploit = self.exploit(for: dir) ?? carriers.first else { return [] }
                return self.listChildren(exploit, at: dir, engine: engineSnapshot)
            }

            let started = Date()
            let results = scanner.scan(
                root: root,
                query: query,
                limits: limits,
                fallbackList: fallback,
                onProgress: { progress in
                    flush()
                    DispatchQueue.main.async { self.scanProgress = progress }
                },
                onMatch: { item in
                    pending.append(item)
                    if Date().timeIntervalSince(lastFlush) > 0.12 {
                        lastFlush = Date()
                        flush()
                    }
                })
            flush()

            let elapsed = String(format: "%.2fs", Date().timeIntervalSince(started))
            DispatchQueue.main.async {
                let sorted = query.nameMode == .substring && query.size == .any && query.modifiedWithinMinutes == nil
                    ? results.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
                    : results
                self.scanMatches = sorted
                self.scanRunning = false
                self.activeScanner = nil
                self.log.append("\n[Scan] \(root) — \(results.count) hits in \(elapsed) [\(query.summary)]")
                onFinish?(sorted)
            }
        }
    }

    /// Deep search that honours the same query model but starts from every
    /// discovered container (used by the browser's global search field).
    func scanAllContainers(query: SosliScanQuery, onFinish: (([SosliFileItem]) -> Void)? = nil) {
        cancelScan()
        let scanner = SosliScanner()
        activeScanner = scanner
        scanRunning = true
        scanProgress = SosliScanProgress()
        scanMatches = []
        scanRoot = "ALL CONTAINERS"

        let roots = discoveredContainers
        DispatchQueue.global(qos: .userInitiated).async {
            var merged: [SosliFileItem] = []
            var seen = Set<String>()
            for root in roots {
                if scanner.isCancelledPublic { break }
                _ = self.requestJITToken(for: root)
                let slice = scanner.scan(
                    root: root,
                    query: query,
                    limits: SosliScanner.Limits(maxEntries: 120_000, maxMatches: 5_000, maxSeconds: 20),
                    onProgress: { progress in
                        DispatchQueue.main.async { self.scanProgress = progress }
                    },
                    onMatch: nil)
                for item in slice where seen.insert(item.path).inserted {
                    merged.append(item)
                }
            }
            DispatchQueue.main.async {
                self.scanMatches = merged.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
                self.scanRunning = false
                self.activeScanner = nil
                self.log.append("\n[Scan] all containers — \(merged.count) hits [\(query.summary)]")
                onFinish?(self.scanMatches)
            }
        }
    }

    // MARK: - Export: SQLite WAL bundling (item 9)

    /// Sidecar files that belong to a SQLite database. Without `-wal` the
    /// freshest rows are invisible; `-shm` keeps the shared-memory index
    /// consistent when opened read-only later.
    static func sqliteSidecars(for path: String) -> [String] {
        ["-wal", "-shm"].map { path + $0 }.filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Exports a database together with its WAL/SHM sidecars. A single-file
    /// database is copied plainly; a database with sidecars is packed into one
    /// ZIP so the trio cannot be separated in transit.
    /// Completion runs on main with the resulting URL (or nil).
    func exportSQLiteBundle(for item: SosliFileItem, completion: @escaping (URL?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let sidecars = SosliEngine.sqliteSidecars(for: item.path)
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let base = (item.name as NSString).deletingPathExtension
            let stamp = Self.timestampSuffix()

            // Plain single file: a WAL-less DB is fine on its own.
            if sidecars.isEmpty {
                let dest = Self.uniqueURL(in: docs, name: item.name)
                do {
                    try fm.copyItem(atPath: item.path, toPath: dest.path)
                    let msg = "\n[Export] \(item.name) -> Documents/(\(dest.lastPathComponent)) (no WAL present)"
                    DispatchQueue.main.async { self.log.append(msg); completion(dest) }
                } catch {
                    DispatchQueue.main.async {
                        self.log.append("\n[Export] FAILED \(item.name): \(error.localizedDescription)")
                        completion(nil)
                    }
                }
                return
            }

            let zipURL = Self.uniqueURL(in: docs, name: "\(base)-wal-bundle-\(stamp).zip")
            do {
                let writer = try SosliZipWriter(destination: zipURL)
                do {
                    try writer.addFile(archivePath: item.name, sourcePath: item.path, modified: item.modified)
                    for sidecar in sidecars {
                        let sideName = (sidecar as NSString).lastPathComponent
                        guard let attrs = try? fm.attributesOfItem(atPath: sidecar),
                              let size = attrs[.size] as? Int64 else { continue }
                        if size == 0 { continue } // an empty WAL holds nothing
                        try writer.addFile(archivePath: sideName, sourcePath: sidecar,
                                           modified: attrs[.modificationDate] as? Date)
                    }
                    let bytes = try writer.finish()
                    let names = ([item.name] + sidecars.map { ($0 as NSString).lastPathComponent })
                        .joined(separator: " + ")
                    let msg = "\n[Export] WAL bundle \(names) -> Documents/(\(zipURL.lastPathComponent)) [\(bytes) B]"
                    DispatchQueue.main.async { self.log.append(msg); completion(zipURL) }
                } catch {
                    writer.abort()
                    throw error
                }
            } catch {
                DispatchQueue.main.async {
                    self.log.append("\n[Export] FAILED bundle \(item.name): \(error.localizedDescription)")
                    completion(nil)
                }
            }
        }
    }

    // MARK: - Export: folder as ZIP (item 10)

    /// Packs a directory tree into one .zip. Locked subtrees (EPERM/EACCES) are
    /// skipped without aborting; symlinks are stored as links, never followed,
    /// so a crafted link cannot pull /var into the archive.
    func exportDirectoryAsZip(at path: String,
                              progress: ((Int) -> Void)? = nil,
                              completion: @escaping (URL?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let folderName = (path as NSString).lastPathComponent.isEmpty ? "root" : (path as NSString).lastPathComponent
            let zipURL = Self.uniqueURL(in: docs, name: "\(folderName)-\(Self.timestampSuffix()).zip")

            let writer: SosliZipWriter
            do { writer = try SosliZipWriter(destination: zipURL) }
            catch {
                DispatchQueue.main.async {
                    self.log.append("\n[Zip] FAILED create: \(error.localizedDescription)")
                    completion(nil)
                }
                return
            }

            var added = 0, skipped = 0
            var stack: [(path: String, archivePath: String)] = [(path, folderName)]

            while let (dir, archiveDir) = stack.popLast() {
                guard let handle = opendir(dir) else { skipped += 1; continue }
                var names: [String] = []
                while let entry = readdir(handle) {
                    let name = withUnsafeBytes(of: entry.pointee.d_name) { raw -> String in
                        String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
                    }
                    if name == "." || name == ".." { continue }
                    names.append(name)
                }
                closedir(handle)

                for name in names {
                    let full = (dir as NSString).appendingPathComponent(name)
                    let archivePath = archiveDir + "/" + name
                    var st: stat = stat()
                    guard Darwin.lstat(full, &st) == 0 else { skipped += 1; continue }
                    let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))

                    switch st.st_mode & S_IFMT {
                    case S_IFDIR:
                        stack.append((full, archivePath))
                    case S_IFLNK:
                        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
                        let n = readlink(full, &buf, buf.count - 1)
                        let target = n > 0 ? String(cString: buf) : ""
                        do { try writer.addSymlink(archivePath: archivePath, sourcePath: full,
                                                   target: target, modified: mtime); added += 1 }
                        catch { skipped += 1 }
                    case S_IFREG:
                        do { try writer.addFile(archivePath: archivePath, sourcePath: full, modified: mtime); added += 1 }
                        catch { skipped += 1 }
                    default:
                        skipped += 1
                    }
                    if added % 50 == 0 { progress?(added) }
                }
            }

            do {
                let bytes = try writer.finish()
                let msg = "\n[Zip] \(folderName) -> Documents/(\(zipURL.lastPathComponent)) — \(added) entries, \(skipped) skipped, \(bytes) B"
                DispatchQueue.main.async {
                    self.log.append(msg)
                    completion(zipURL)
                }
            } catch {
                writer.abort()
                DispatchQueue.main.async {
                    self.log.append("\n[Zip] FAILED \(folderName): \(error.localizedDescription)")
                    completion(nil)
                }
            }
        }
    }

    // MARK: - Path helpers

    static func timestampSuffix() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return fmt.string(from: Date())
    }

    static func uniqueURL(in directory: URL, name: String) -> URL {
        var dest = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var i = 1
            repeat {
                let suffix = ext.isEmpty ? " \(i)" : " \(i).\(ext)"
                dest = directory.appendingPathComponent(base + suffix)
                i += 1
            } while FileManager.default.fileExists(atPath: dest.path)
        }
        return dest
    }

    // Global deep search now lives in `scanAllContainers(query:)`, which walks
    // recursively through SosliScanner instead of one flat listing per root.

    // MARK: - Cache Cleaner (Section 1 — ACTIONS)

    /// Scans every cache domain directly under /var/mobile/Library/Caches.
    /// No app-container resolution — that BFS was the slow part.
    /// Completion runs on main.
    func scanCaches(completion: @escaping ([CacheCleanerView.CacheEntry]) -> Void) {
        let engine = listEngine // capture on main — background must not touch @Published
        let exploits = compatibleExploits
        func setProgress(_ phase: String, done: Int = 0, total: Int = 0) {
            DispatchQueue.main.async {
                self.cacheScanPhase = phase
                self.cacheScanDone = done
                self.cacheScanTotal = total
            }
        }
        setProgress("LISTING /var/mobile/Library/Caches")
        DispatchQueue.global(qos: .userInitiated).async {
            let base = "/var/mobile/Library/Caches"
            let fm = FileManager.default

            // Plain opendir first — exploit engines only when that fails.
            func listDomains(_ path: String) -> [String] {
                if let names = try? fm.contentsOfDirectory(atPath: path), !names.isEmpty {
                    return names.map { (path as NSString).appendingPathComponent($0) }
                }
                if let primitive = exploits.first {
                    return self.listWithFallback(primitive, at: path, engine: engine)
                }
                return []
            }

            var domains = listDomains(base)
            if domains.isEmpty {
                // Try the /private/var spelling as a fallback.
                domains = listDomains("/private" + base)
            }
            let msg = "\n[CacheCleaner] \(base): \(domains.count) cache domains"
            DispatchQueue.main.async { self.log.append(msg) }

            var unreachable = 0
            var zeroSize = 0
            let total = domains.count
            setProgress("SCANNING LIBRARY/CACHES", done: 0, total: total)

            // All shared mutable state is behind `lock`.
            //
            // The previous version appended to a shared `results` array from
            // inside concurrentPerform and bumped `unreachable`/`zeroSize`
            // unguarded. That is an unsynchronised Swift Array mutation: one
            // thread reallocates the buffer while another writes into the old
            // one, which is exactly the EXC_BAD_ACCESS at the append line.
            // Even `slots[i] = ...` on a captured array is unsound (the CoW
            // uniqueness check can hand a copy to a background thread), so
            // results are collected under the lock and reassembled by index
            // afterwards to keep a stable domain order.
            let lock = NSLock()
            var doneCount = 0
            var collected: [(index: Int, entry: CacheCleanerView.CacheEntry)] = []

            DispatchQueue.concurrentPerform(iterations: total) { i in
                let domain = domains[i]
                let (size, topTuples, err) = self.cacheStats(at: domain, topLimit: 5)

                lock.lock()
                doneCount += 1
                let done = doneCount
                if err != 0 { unreachable += 1 }
                if err == 0 && size == 0 { zeroSize += 1 }
                let unreachableSoFar = unreachable
                lock.unlock()

                // @Published must only be touched on the main thread.
                DispatchQueue.main.async { self.cacheScanDone = done }

                if err != 0 {
                    if unreachableSoFar <= 5 { // log first 5 only
                        DispatchQueue.main.async {
                            self.log.append("\n[CacheCleaner] unreachable: \(domain) (errno \(err))")
                        }
                    }
                    return
                }

                let name = (domain as NSString).lastPathComponent
                let top = topTuples.map { CacheCleanerView.TopFile(name: $0.name, size: $0.size) }
                let entry = CacheCleanerView.CacheEntry(
                    path: domain, name: name.isEmpty ? domain : name,
                    cacheSize: size, tmpSize: 0, topFiles: top)

                lock.lock()
                collected.append((i, entry))
                lock.unlock()
            }

            // Workers are done, so `collected` is exclusively ours now.
            let sorted = collected
                .sorted { $0.index < $1.index }
                .map(\.entry)
                .sorted { $0.cacheSize > $1.cacheSize }
            let summary = "\n[CacheCleaner] domains: \(domains.count), listed: \(sorted.count), zero-size: \(zeroSize), unreachable: \(unreachable)"
            DispatchQueue.main.async {
                self.log.append(summary)
                self.cacheScanPhase = ""
                self.cacheScanDone = 0
                self.cacheScanTotal = 0
                self.lastCacheScanSummary = "domains: \(domains.count) · listed: \(sorted.count) · zero-size: \(zeroSize) · unreachable: \(unreachable)"
                completion(sorted)
            }
        }
    }

    /// Lists every regular file under a cache domain (recursive), sorted by
    /// size descending — used by the per-domain detail view.
    /// Completion runs on main.
    func listCacheDomain(_ domainPath: String, completion: @escaping ([(path: String, size: Int64)]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var files: [(path: String, size: Int64)] = []
            let fm = FileManager.default
            if let enumerator = fm.enumerator(atPath: domainPath) {
                while let relative = enumerator.nextObject() as? String {
                    let full = domainPath + "/" + relative
                    guard let attrs = try? fm.attributesOfItem(atPath: full) else { continue }
                    guard attrs[.type] as? FileAttributeType == .typeRegular else { continue }
                    guard let size = attrs[.size] as? Int64 else { continue }
                    files.append((relative, size))
                }
            }
            let sorted = files.sorted { $0.size > $1.size }
            DispatchQueue.main.async { completion(sorted) }
        }
    }

    /// One pass over `path`: total byte size of all regular files plus the
    /// `topLimit` biggest ones (relative path, size). Returns errno when the
    /// directory cannot be opened.
    private func cacheStats(at path: String, topLimit: Int) -> (size: Int64, top: [(name: String, size: Int64)], errno: Int32) {        guard let dir = opendir(path) else { return (0, [], errno) }
        closedir(dir)
        guard let enumerator = FileManager.default.enumerator(atPath: path) else { return (0, [], errno) }
        let fm = FileManager.default
        var total: Int64 = 0
        var files: [(name: String, size: Int64)] = []
        while let relative = enumerator.nextObject() as? String {
            let full = path + "/" + relative
            guard let attrs = try? fm.attributesOfItem(atPath: full) else { continue }
            guard attrs[.type] as? FileAttributeType == .typeRegular else { continue }
            guard let size = attrs[.size] as? Int64 else { continue }
            total += size
            files.append((relative, size))
        }
        let top = Array(files.sorted { $0.size > $1.size }.prefix(topLimit))
        return (total, top, 0)
    }

    /// Lists `path` with the selected engine; when that comes back empty,
    /// retries through the automatic fallback chain (pathleak → badQuery →
    /// hotd0g) — same chain fetchDirectory uses for access problems.
    private func listWithFallback(_ primitive: ExploitPrimitive, at path: String, engine: ListEngine) -> [String] {
        var result = primitive.listDirectory(at: path, maxInode: 350000, engine: engine)
        guard result.isEmpty else { return result }
        let chain: [ListEngine] = [.pathleak, .badQuery, .hotd0g]
        for fallback in chain where fallback != engine && primitive.supportedEngines.contains(fallback) {
            result = primitive.listDirectory(at: path, maxInode: 350000, engine: fallback)
            if !result.isEmpty { break }
        }
        return result
    }

    /// Lists `path` fast: plain FileManager first (opendir is cheap and works
    /// once the escape is granted), exploit engines only when plain fails.
    private func listChildren(_ primitive: ExploitPrimitive, at path: String, engine: ListEngine) -> [String] {
        let fm = FileManager.default
        if let names = try? fm.contentsOfDirectory(atPath: path), !names.isEmpty {
            return names.map { (path as NSString).appendingPathComponent($0) }
        }
        return listWithFallback(primitive, at: path, engine: engine)
    }

    /// Walks down from `roots` (BFS, depth-limited) and collects every
    /// directory that owns Library/Caches or tmp — the real data containers.
    /// Also probes the /private/var ↔ /var spelling variants.
    private func resolveDataContainers(from roots: [String], maxDepth: Int, engine: ListEngine, exploits: [ExploitPrimitive]) -> [String] {
        let fm = FileManager.default
        let currentOS = UIDevice.current.systemVersion
        var candidates: [String] = []
        var seen = Set<String>()
        var queue: [(path: String, depth: Int)] = []

        func push(_ path: String, depth: Int) {
            let normalized = path.hasPrefix("/private/var") ? String(path.dropFirst("/private".count)) : path
            let variants = [normalized, "/private" + normalized]
            for v in variants where !seen.contains(v) {
                seen.insert(v)
                queue.append((v, depth))
            }
        }

        for root in roots { push(root, depth: 0) }

        while let (path, depth) = queue.first {
            queue.removeFirst()

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }

            // A data container owns Library/Caches or tmp (or Library at all).
            if fm.fileExists(atPath: path + "/Library") || fm.fileExists(atPath: path + "/tmp") {
                if !candidates.contains(path) { candidates.append(path) }
            }

            guard depth < maxDepth else { continue }

            // Enumerate children — plain listing first, exploit only as fallback.
            guard let primitive = exploits.first(where: { exploit in
                exploit.availableVectors(for: currentOS).contains { vector in
                    path.hasPrefix(vector.path) || vector.path.hasPrefix(path)
                }
            }) ?? exploits.first else { continue }
            for child in listChildren(primitive, at: path, engine: engine) {
                var childIsDir: ObjCBool = false
                guard fm.fileExists(atPath: child, isDirectory: &childIsDir), childIsDir.boolValue else { continue }
                // Media holds millions of photo files, never data containers.
                if (child as NSString).lastPathComponent == "Media" { continue }
                push(child, depth: depth + 1)
            }
        }
        return candidates
    }

    /// Empties a cache path. Returns bytes freed.
    /// Accepts both cache-domain paths (/var/mobile/Library/Caches/<domain>,
    /// emptied in place) and legacy app-container paths (Library/Caches + tmp).
    func cleanCache(at containerPath: String) -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        let targets: [String]
        if containerPath.contains("/Library/Caches") {
            targets = [containerPath]
        } else {
            targets = [containerPath + "/Library/Caches", containerPath + "/tmp"]
        }
        for dir in targets {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items {
                let full = dir + "/" + item
                freed += directorySize(at: full).0
                try? fm.removeItem(atPath: full)
            }
        }
        let msg = "\n[CacheCleaner] freed \(freed) bytes in \(containerPath)"
        DispatchQueue.main.async { self.log.append(msg) }
        return freed
    }

    /// Recursive byte size of a directory tree. Returns (bytes, errno):
    /// errno 0 = ok (possibly empty), non-zero = unreachable (EPERM/ENOENT/...).
    private func directorySize(at path: String) -> (Int64, Int32) {
        // Probe with opendir so we can distinguish "empty" from "no access".
        guard let dir = opendir(path) else { return (0, errno) }
        closedir(dir)
        guard let enumerator = FileManager.default.enumerator(atPath: path) else { return (0, errno) }
        var total: Int64 = 0
        while let relative = enumerator.nextObject() as? String {
            let full = path + "/" + relative
            if let attrs = try? FileManager.default.attributesOfItem(atPath: full),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return (total, 0)
    }

    func triggerRespring() {
        print("[SosliEngine] Restarting RenderServer...")
        DispatchQueue.main.async {
            NSObject.forceRespring(150)
        }
    }

    func toggleBookmark(for path: String) {
        if bookmarks.contains(path) { bookmarks.removeAll(where: { $0 == path }) } else { bookmarks.append(path) }
    }
    func removeItem(at path: String) -> Bool { try? FileManager.default.removeItem(atPath: path); return true }
    func renameItem(at oldPath: String, to newName: String) -> Bool {
        let dest = (oldPath as NSString).deletingLastPathComponent + "/" + newName
        try? FileManager.default.moveItem(atPath: oldPath, toPath: dest); return true
    }
    func createDirectory(at basePath: String, name: String) -> Bool {
        try? FileManager.default.createDirectory(atPath: basePath + "/" + name, withIntermediateDirectories: true); return true
    }
    func createFile(at basePath: String, name: String, content: String) -> Bool {
        return FileManager.default.createFile(atPath: basePath + "/" + name, contents: content.data(using: .utf8), attributes: nil)
    }
    func createSymbolicLink(at basePath: String, linkName: String, pointingTo targetPath: String) -> Bool {
        return symlink(targetPath, basePath + "/" + linkName) == 0
    }
    /// Copies a file into tmp so the share sheet has a stable, readable copy
    /// (originals may be unreadable to other processes or on protected paths).
    ///
    /// Streams in 256 KB chunks instead of `contents(atPath:)`: a cache file can
    /// be hundreds of megabytes, and loading it into RAM on the way to disk is
    /// how you get killed for memory pressure.
    /// Blocking — call off the main thread.
    func stageForSharing(_ item: SosliFileItem) -> URL {
        let fm = FileManager.default
        let dest = fm.temporaryDirectory.appendingPathComponent(item.name)

        // A directory cannot be shared as a file; fall back to the path itself.
        guard !item.isDirectory else { return URL(fileURLWithPath: item.path) }

        let src = open(item.path, O_RDONLY | O_CLOEXEC)
        guard src >= 0 else {
            // Unreadable: hand the path over and let the receiver decide.
            return URL(fileURLWithPath: item.path)
        }
        defer { close(src) }

        try? fm.removeItem(at: dest)
        guard fm.createFile(atPath: dest.path, contents: nil),
              let out = try? FileHandle(forWritingTo: dest) else {
            return URL(fileURLWithPath: item.path)
        }
        defer { try? out.close() }

        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let n = read(src, &buffer, buffer.count)
            if n < 0 { break }          // read error: keep what we already wrote
            if n == 0 { break }         // EOF
            out.write(Data(bytes: buffer, count: n))
        }
        return dest
    }

    func prepareExport(for item: SosliFileItem) {
        // Kept for compatibility, but never load into memory: stage instead.
        let url = stageForSharing(item)
        DispatchQueue.main.async { self.exportURL = url }
    }

    /// Copies any file into the app sandbox's Documents directory.
    /// Works for every file type; handles name collisions automatically.
    ///
    /// SQLite databases are special-cased: if a `-wal`/`-shm` sidecar sits next
    /// to them, all three are packed into one archive instead of copying a
    /// database whose newest rows still live in the journal.
    @discardableResult
    func downloadToDocuments(for item: SosliFileItem) -> Bool {
        downloadAsync(item) { _ in }
        return true
    }

    /// Background download. Copying a multi-hundred-megabyte cache file on the
    /// main thread is what made the UI hitch; this never blocks the caller.
    func downloadAsync(_ item: SosliFileItem, completion: @escaping (Bool) -> Void) {
        let ext = (item.name as NSString).pathExtension.lowercased()
        // Listing no longer sniffs magic, so a DB without an extension must be
        // recognised here — otherwise its WAL would be left behind.
        DispatchQueue.global(qos: .userInitiated).async {
            let detected = item.isDirectory ? FileMagicType.data
                : (item.magic != .data ? item.magic : FileMagic.detect(path: item.path))
            let looksSQLite = ["db", "sqlite", "sqlite3", "db3"].contains(ext) || detected.isSQLite
            if !item.isDirectory, looksSQLite, !SosliEngine.sqliteSidecars(for: item.path).isEmpty {
                self.exportSQLiteBundle(for: item) { url in completion(url != nil) }
                return
            }

            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            var dest = docs.appendingPathComponent(item.name)

            // Collision: append " 1", " 2", ... before the extension
            if fm.fileExists(atPath: dest.path) {
                let base = (item.name as NSString).deletingPathExtension
                let ext  = (item.name as NSString).pathExtension
                var i = 1
                repeat {
                    let suffix = ext.isEmpty ? " \(i)" : " \(i).\(ext)"
                    dest = docs.appendingPathComponent(base + suffix)
                    i += 1
                } while fm.fileExists(atPath: dest.path)
            }

            do {
                try fm.copyItem(atPath: item.path, toPath: dest.path)
                let msg = "\n[Download] \(item.name) -> Documents/(\(dest.lastPathComponent))"
                DispatchQueue.main.async { self.log.append(msg) }
                completion(true)
            } catch {
                let msg = "\n[Download] FAILED \(item.name): \(error.localizedDescription)"
                DispatchQueue.main.async { self.log.append(msg) }
                completion(false)
            }
        }
    }

    // MARK: - Copy / Paste

    /// Path staged by "Copy". nil = clipboard empty.
    @Published var clipboardPath: String?

    func copyToClipboard(_ item: SosliFileItem) {
        clipboardPath = item.path
        let msg = "\n[Clipboard] copied \(item.name)"
        DispatchQueue.main.async { self.log.append(msg) }
    }

    /// Pastes the clipboard into `destinationDir`. Works for files and
    /// directories (recursive). Resolves name collisions automatically.
    /// The copy itself runs off-main; `completion` fires on main.
    func paste(into destinationDir: String, completion: ((Bool) -> Void)? = nil) {
        guard let src = clipboardPath else { completion?(false); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let name = (src as NSString).lastPathComponent
            var dest = destinationDir + "/" + name

            if fm.fileExists(atPath: dest) {
                let base = (name as NSString).deletingPathExtension
                let ext  = (name as NSString).pathExtension
                var i = 1
                repeat {
                    let suffix = ext.isEmpty ? " \(i)" : " \(i).\(ext)"
                    dest = destinationDir + "/" + base + suffix
                    i += 1
                } while fm.fileExists(atPath: dest)
            }

            do {
                try fm.copyItem(atPath: src, toPath: dest)
                let msg = "\n[Paste] \(name) -> \(dest)"
                DispatchQueue.main.async {
                    self.log.append(msg)
                    completion?(true)
                }
            } catch {
                let msg = "\n[Paste] FAILED \(name): \(error.localizedDescription)"
                DispatchQueue.main.async {
                    self.log.append(msg)
                    completion?(false)
                }
            }
        }
    }

    // MARK: - Darwin notifications (cfprefsd / SpringBoard reload)

    /// Posts a batch of Darwin notifications that could make SpringBoard
    /// (or related daemons) re-read their settings after a direct plist write.
    /// Every post is also written to the unified system log (subsystem
    /// com.mexelrobi.SosliBrowser) so it shows up in Console.app.
    func notifySpringBoardSettings() {
        let names = [
            "com.apple.springboard.settingsChanged",
            "com.apple.springboard.cacheInvalidated",
            "com.apple.springboard.loaded",
            "com.apple.Preferences.changed",
            "com.apple.preferences.changed",
            "com.apple.language.changed",
            "com.apple.locale.changed",
            "com.apple.system.prefschanged",
            "com.apple.mobile.install.plistChanged",
            "com.apple.LaunchServices.databasechanged",
            "com.apple.spotlight.indexchanged",
        ]
        let logger = Logger(subsystem: "com.mexelrobi.SosliBrowser", category: "cfprefs-reload")
        logger.notice("cfprefsd reload: posting \(names.count) Darwin notifications")

        var results: [String] = []
        for name in names {
            let status = notify_post(name)
            let line = "\(name) -> \(status == 0 ? "posted" : "failed(\(status))")"
            results.append(line)
            if status == 0 {
                logger.notice("cfprefsd reload: \(name, privacy: .public) posted")
            } else {
                logger.error("cfprefsd reload: \(name, privacy: .public) failed(\(status, privacy: .public))")
            }
        }
        logger.notice("cfprefsd reload: batch done")

        let msg = "\n[Notify] batch of \(names.count) notifications:\n" +
            results.map { "  \($0)" }.joined(separator: "\n")
        DispatchQueue.main.async {
            self.log.append(msg)
            print(msg)
        }
    }

    func purge() {} // Disabled: the engine stays open permanently!
}
