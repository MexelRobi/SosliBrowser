import SwiftUI
import Darwin
import Combine
import os

struct SosliFileItem: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let permissions: String
}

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

    var current: ExploitPrimitive { registry[selectedIndex] }
    var hasActiveExploit: Bool { !activeHandles.isEmpty }

    /// All currently compatible modules (the ones allowed to run).
    var compatibleExploits: [ExploitPrimitive] { registry.filter { $0.isCompatible() } }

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
        self.compatible = current.isCompatible()
    }

    // MARK: - Path routing

    /// Which exploit is responsible for this path?
    func exploit(for path: String) -> ExploitPrimitive? {
        let currentOS = UIDevice.current.systemVersion
        return compatibleExploits.first { exploit in
            exploit.availableVectors(for: currentOS).contains { vector in
                path.hasPrefix(vector.path) || vector.path.hasPrefix(path)
            }
        }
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

    /// Async variant of requestJITToken — runs the escape handshake on a
    /// background queue so the main thread never blocks (the sync version
    /// hangs the UI when called from onAppear). Completion runs on main.
    func requestJITTokenAsync(for filePath: String, completion: @escaping (Int64) -> Void) {
        if let existing = activeHandles[filePath] {
            completion(existing)
            return
        }
        guard let exploit = exploit(for: filePath) else {
            completion(-1)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = exploit.runJIT(for: filePath)
            DispatchQueue.main.async {
                if handle >= 0 { self.activeHandles[filePath] = handle }
                completion(handle)
            }
        }
    }

    /// Request a JIT handle through the exploit responsible for the path.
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
        let responsible = exploit(for: path)
        let engine = listEngine // capture on main — background must not touch @Published

        DispatchQueue.global(qos: .userInteractive).async {
            func probeErrno(_ p: String) -> Int32 {
                guard let d = opendir(p) else { return errno }
                closedir(d)
                return 0
            }
            var results: [SosliFileItem] = []
            let fm = FileManager.default

            // Exploit-backed listing when a module is responsible for this path
            if let exploit = responsible {
                var foundLines = exploit.listDirectory(at: path, maxInode: 350000, engine: engine)
                let errno = probeErrno(path)
                if foundLines.isEmpty && errno != 0 {
                    // opendir FAILED (EPERM/EACCES/ENOENT) → access problem.
                    // Try the exploit's own engines in turn; inode/fts/ftw are
                    // NOT automatic — they are manual buttons in the overlay.
                    var diagnostics: [String] = ["\(engine.rawValue): 0 entries (opendir errno: \(errno))"]
                    let autoChain: [ListEngine] = [.pathleak, .badQuery, .hotd0g]
                    for fallback in autoChain where fallback != engine && exploit.supportedEngines.contains(fallback) {
                        let attempt = exploit.listDirectory(at: path, maxInode: 350000, engine: fallback)
                        diagnostics.append("\(fallback.rawValue): \(attempt.count) entries")
                        if !attempt.isEmpty { foundLines = attempt; break }
                    }
                    if foundLines.isEmpty {
                        DispatchQueue.main.async { self.lastListingDiagnostics = diagnostics; self.lastListingErrno = errno }
                    } else {
                        DispatchQueue.main.async { self.lastListingDiagnostics = []; self.lastListingErrno = 0 }
                    }
                } else if foundLines.isEmpty {
                    // opendir SUCCEEDED but nothing came back → folder is
                    // genuinely empty. No overlay, no diagnostics.
                    DispatchQueue.main.async { self.lastListingDiagnostics = []; self.lastListingErrno = 0 }
                } else {
                    DispatchQueue.main.async { self.lastListingDiagnostics = []; self.lastListingErrno = 0 }
                }
                for fullPath in foundLines {
                    let name = (fullPath as NSString).lastPathComponent
                    guard !name.isEmpty else { continue }
                    var isDir: ObjCBool = false
                    fm.fileExists(atPath: fullPath, isDirectory: &isDir)

                    var size: Int64 = 0
                    if !isDir.boolValue {
                        _ = self.requestJITToken(for: fullPath)
                        let fd = open(fullPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                        if fd >= 0 {
                            let seekSize = lseek(fd, 0, SEEK_END)
                            if seekSize >= 0 { size = Int64(seekSize) }
                            close(fd)
                        }
                    }
                    let isWritable = fm.isWritableFile(atPath: fullPath)
                    results.append(SosliFileItem(name: name, path: fullPath, isDirectory: isDir.boolValue, size: size, permissions: isWritable ? "RW" : "R"))
                }
            }

            // Fallback: plain directory listing (own container / already-granted
            // paths). Runs whenever the exploit listing came back empty — same
            // behavior as the original engine.
            if results.isEmpty {
                if let files = try? fm.contentsOfDirectory(atPath: path) {
                    for name in files {
                        let fullPath = (path as NSString).appendingPathComponent(name)
                        var isDir: ObjCBool = false
                        fm.fileExists(atPath: fullPath, isDirectory: &isDir)

                        _ = self.requestJITToken(for: fullPath)
                        var size: Int64 = 0
                        let fd = open(fullPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                        if fd >= 0 {
                            let seekSize = lseek(fd, 0, SEEK_END)
                            if seekSize >= 0 { size = Int64(seekSize) }
                            close(fd)
                        }
                        let isWritable = fm.isWritableFile(atPath: fullPath)
                        results.append(SosliFileItem(name: name, path: fullPath, isDirectory: isDir.boolValue, size: size, permissions: isWritable ? "RW" : "R"))
                    }
                }
            }
            let sorted = results.sorted { $0.isDirectory && !$1.isDirectory }
            DispatchQueue.main.async { completion(sorted) }
        }
    }

    // Global recursive iPhone deep search over inodes on a background thread
    func deepSearchFiles(query: String, completion: @escaping ([SosliFileItem]) -> Void) {
        guard !query.isEmpty else { completion([]); return }
        let engine = listEngine // capture on main — background must not touch @Published
        DispatchQueue.global(qos: .userInteractive).async {
            var searchResults: [SosliFileItem] = []
            let fm = FileManager.default
            let lowered = query.lowercased()

            // Scan all unlocked base paths in parallel — each through its responsible exploit
            for root in self.discoveredContainers {
                guard let exploit = self.exploit(for: root) else { continue }
                for subPath in exploit.listDirectory(at: root, maxInode: 150000, engine: engine) {
                    let name = (subPath as NSString).lastPathComponent
                    if name.lowercased().contains(lowered) {
                        var isDir: ObjCBool = false
                        fm.fileExists(atPath: subPath, isDirectory: &isDir)
                        let isWritable = fm.isWritableFile(atPath: subPath)
                        searchResults.append(SosliFileItem(name: name, path: subPath, isDirectory: isDir.boolValue, size: 0, permissions: isWritable ? "RW" : "R"))
                    }
                }
            }
            DispatchQueue.main.async { completion(searchResults) }
        }
    }

    // MARK: - Cache Cleaner (Section 1 — ACTIONS)

    /// Scans Library/Caches and tmp under every discovered container.
    /// Completion runs on main.
    func scanCaches(completion: @escaping ([CacheCleanerView.CacheEntry]) -> Void) {
        var roots = discoveredContainers
        let engine = listEngine
        DispatchQueue.global(qos: .userInitiated).async {
            // discoveredContainers is only populated after an exploit run —
            // discover container paths ourselves when it is still empty.
            if roots.isEmpty {
                var found: [String] = []
                let currentOS = UIDevice.current.systemVersion
                for primitive in self.registry where primitive.isCompatible() {
                    for vector in primitive.availableVectors(for: currentOS) {
                        let children = primitive.listDirectory(at: vector.path, maxInode: 350000, engine: engine)
                        found.append(contentsOf: children)
                    }
                }
                roots = found
                let msg = "\n[CacheCleaner] discoveredContainers was empty — self-discovered \(found.count) containers"
                DispatchQueue.main.async { self.log.append(msg) }
            }
            var results: [CacheCleanerView.CacheEntry] = []
            var unreachable = 0
            var zeroSize = 0
            for root in roots {
                let caches = root + "/Library/Caches"
                let tmp = root + "/tmp"
                let (cacheSize, cacheErr) = self.directorySize(at: caches)
                let (tmpSize, tmpErr) = self.directorySize(at: tmp)
                if cacheErr != 0 && tmpErr != 0 {
                    unreachable += 1
                    if unreachable <= 5 { // log first 5 only
                        DispatchQueue.main.async {
                            self.log.append("\n[CacheCleaner] unreachable: \(root) (errno \(cacheErr)/\(tmpErr))")
                        }
                    }
                    continue
                }
                if cacheSize == 0 && tmpSize == 0 { zeroSize += 1 }
                let name = (root as NSString).lastPathComponent
                results.append(CacheCleanerView.CacheEntry(
                    path: root, name: name.isEmpty ? root : name,
                    cacheSize: cacheSize, tmpSize: tmpSize))
            }
            let sorted = results.sorted { ($0.cacheSize + $0.tmpSize) > ($1.cacheSize + $1.tmpSize) }
            let summary = "\n[CacheCleaner] roots: \(roots.count), listed: \(sorted.count), zero-size: \(zeroSize), unreachable: \(unreachable)"
            DispatchQueue.main.async { self.log.append(summary) }
            DispatchQueue.main.async { completion(sorted) }
        }
    }

    /// Empties Library/Caches and tmp under `containerPath`. Returns bytes freed.
    func cleanCache(at containerPath: String) -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        for sub in ["/Library/Caches", "/tmp"] {
            let dir = containerPath + sub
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
    func prepareExport(for item: SosliFileItem) {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(item.name)
        try? FileManager.default.removeItem(at: tempURL)
        if let data = FileManager.default.contents(atPath: item.path) {
            try? data.write(to: tempURL)
            DispatchQueue.main.async { self.exportURL = tempURL }
        }
    }

    /// Copies any file into the app sandbox's Documents directory.
    /// Works for every file type; handles name collisions automatically.
    func downloadToDocuments(for item: SosliFileItem) -> Bool {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var dest = docs.appendingPathComponent(item.name)

        // Collision: append " 1", " 2", ... before the extension
        if FileManager.default.fileExists(atPath: dest.path) {
            let base = (item.name as NSString).deletingPathExtension
            let ext  = (item.name as NSString).pathExtension
            var i = 1
            repeat {
                let suffix = ext.isEmpty ? " \(i)" : " \(i).\(ext)"
                dest = docs.appendingPathComponent(base + suffix)
                i += 1
            } while FileManager.default.fileExists(atPath: dest.path)
        }

        do {
            try FileManager.default.copyItem(atPath: item.path, toPath: dest.path)
            let msg = "\n[Download] \(item.name) -> Documents/(\(dest.lastPathComponent))"
            DispatchQueue.main.async { self.log.append(msg) }
            return true
        } catch {
            let msg = "\n[Download] FAILED \(item.name): \(error.localizedDescription)"
            DispatchQueue.main.async { self.log.append(msg) }
            return false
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
    func paste(into destinationDir: String) -> Bool {
        guard let src = clipboardPath else { return false }
        let name = (src as NSString).lastPathComponent
        var dest = destinationDir + "/" + name

        if FileManager.default.fileExists(atPath: dest) {
            let base = (name as NSString).deletingPathExtension
            let ext  = (name as NSString).pathExtension
            var i = 1
            repeat {
                let suffix = ext.isEmpty ? " \(i)" : " \(i).\(ext)"
                dest = destinationDir + "/" + base + suffix
                i += 1
            } while FileManager.default.fileExists(atPath: dest)
        }

        do {
            try FileManager.default.copyItem(atPath: src, toPath: dest)
            let msg = "\n[Paste] \(name) -> \(dest)"
            DispatchQueue.main.async { self.log.append(msg) }
            return true
        } catch {
            let msg = "\n[Paste] FAILED \(name): \(error.localizedDescription)"
            DispatchQueue.main.async { self.log.append(msg) }
            return false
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
