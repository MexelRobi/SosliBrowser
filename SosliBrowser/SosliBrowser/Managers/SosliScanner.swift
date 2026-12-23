import Foundation
import Darwin

// MARK: - Search filters

/// How a name is matched. UUID mode normalises separators and letter case, so
/// `06439844` and `06439844-1A2B-...` both hit the same directory names.
enum SosliNameMatchMode: String, CaseIterable, Identifiable {
    case substring
    case exact
    case glob
    case uuid

    var id: String { rawValue }

    var label: String {
        switch self {
        case .substring: return "Contains"
        case .exact:     return "Exact name"
        case .glob:      return "Glob (* ?)"
        case .uuid:      return "UUID"
        }
    }
}

/// Byte-size constraint. `.any` short-circuits everything else.
enum SosliSizeFilter: Equatable {
    case any
    case exactly(Int64)
    case atLeast(Int64)
    case atMost(Int64)
    case between(Int64, Int64)

    var isActive: Bool { self != .any }

    func matches(_ size: Int64) -> Bool {
        switch self {
        case .any:                 return true
        case .exactly(let v):      return size == v
        case .atLeast(let v):      return size >= v
        case .atMost(let v):       return size <= v
        case .between(let lo, let hi): return size >= lo && size <= hi
        }
    }

    var label: String {
        switch self {
        case .any:                return "any size"
        case .exactly(let v):     return "== \(v) B"
        case .atLeast(let v):     return ">= \(SosliFileItem.byteLabel(v))"
        case .atMost(let v):      return "<= \(SosliFileItem.byteLabel(v))"
        case .between(let l, let h): return "\(SosliFileItem.byteLabel(l))–\(SosliFileItem.byteLabel(h))"
        }
    }
}

/// Everything the recursive scan should respect.
struct SosliScanQuery {
    var text: String = ""
    var nameMode: SosliNameMatchMode = .substring
    var size: SosliSizeFilter = .any
    /// Only entries modified within this many minutes. nil = no time filter.
    var modifiedWithinMinutes: Int? = nil
    /// Recurse into subdirectories at all.
    var recursive: Bool = true
    /// 0 = only the base directory, 1 = one level down, … nil = unlimited.
    var maxDepth: Int? = nil
    /// Descend into symlinked directories (cycle-protected).
    var followSymlinks: Bool = false
    var wantDirectories: Bool = true
    var wantFiles: Bool = true
    /// Skip entries whose name starts with ".".
    var ignoreHidden: Bool = false

    var isNameFilterActive: Bool { !text.isEmpty }

    /// Human-readable summary for the results header.
    var summary: String {
        var parts: [String] = []
        if isNameFilterActive { parts.append("\(nameMode.label.lowercased()) \"\(text)\"") }
        if size.isActive { parts.append(size.label) }
        if let m = modifiedWithinMinutes { parts.append("last \(m) min") }
        parts.append(recursive ? (maxDepth.map { "depth ≤ \($0)" } ?? "recursive") : "flat")
        if followSymlinks { parts.append("follows symlinks") }
        if ignoreHidden { parts.append("no hidden") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Progress

struct SosliScanProgress {
    var scannedDirs: Int = 0
    var scannedEntries: Int = 0
    var matches: Int = 0
    var currentPath: String = ""
    var skippedLocked: Int = 0
    var truncated: Bool = false

    var line: String {
        "\(scannedDirs) dirs · \(scannedEntries) entries · \(matches) hits" +
        (skippedLocked > 0 ? " · \(skippedLocked) locked" : "") +
        (truncated ? " · TRUNCATED" : "")
    }
}

// MARK: - Scanner

/// Recursive depth-first scanner. Uses `lstat` per entry instead of
/// `FileManager.attributesOfItem`, which avoids an extra `stat` round trip and
/// keeps working on entries the sandbox will not let us open.
///
/// Permission model: every directory descent is guarded separately. A refused
/// directory (EPERM/EACCES/ENOTDIR) is counted and skipped — the walk never
/// aborts because of one locked subtree.
final class SosliScanner {

    /// Hard caps so a careless scan over /var/mobile cannot freeze the device.
    struct Limits {
        var maxEntries: Int = 400_000
        var maxMatches: Int = 20_000
        var maxSeconds: Double = 45
    }

    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Read-only peek for multi-root drivers that walk several roots in turn.
    var isCancelledPublic: Bool { isCancelled }

    /// Runs the scan on the calling (background) thread and reports progress
    /// roughly every 200 entries / 120 ms. Returns when done or cancelled.
    ///
    /// `fallbackList` is the escape-enabled directory reader. When plain
    /// `opendir` is refused (EPERM under the sandbox) but the exploit chain has
    /// opened that scope, the fallback still returns names — so the walk
    /// continues instead of treating the folder as a dead end.
    func scan(root: String,
              query: SosliScanQuery,
              limits: Limits = Limits(),
              fallbackList: ((String) -> [String])? = nil,
              onProgress: ((SosliScanProgress) -> Void)? = nil,
              onMatch: ((SosliFileItem) -> Void)? = nil) -> [SosliFileItem] {

        var state = SosliScanProgress()
        var results: [SosliFileItem] = []

        let started = Date()
        var lastReport = Date.distantPast
        // (path, depth) — explicit stack, no recursion: /var trees are deep and
        // a naive recursive walk risks blowing the stack on crafted nesting.
        var stack: [(path: String, depth: Int)] = [(root, 0)]
        // Cycle protection for followed symlinks: (device, inode).
        var visitedDirs = Set<String>()
        var stopReason: String?

        func report(force: Bool = false) {
            guard let onProgress else { return }
            let now = Date()
            guard force || now.timeIntervalSince(lastReport) > 0.12 else { return }
            lastReport = now
            onProgress(state)
        }

        func markVisited(_ path: String) {
            var st: stat = stat()
            if fstatat(AT_FDCWD, path, &st, 0) == 0 {
                visitedDirs.insert("\(st.st_dev):\(st.st_ino)")
            }
        }

        markVisited(root)

        while let (dir, depth) = stack.popLast() {
            if isCancelled { stopReason = "cancelled"; break }
            if state.scannedEntries >= limits.maxEntries { stopReason = "entry limit"; break }
            if state.matches >= limits.maxMatches { stopReason = "match limit"; break }
            if Date().timeIntervalSince(started) > limits.maxSeconds { stopReason = "time limit"; break }

            state.currentPath = dir

            // opendir + readdir instead of contentsOfDirectory: one syscall
            // path, and errno tells us exactly whether this was EPERM.
            // When the sandbox refuses the folder but the escape chain has it
            // open, the injected lister still yields names — keep walking.
            var children: [String] = []
            var opened = false
            if let handle = opendir(dir) {
                opened = true
                while let entry = readdir(handle) {
                    let name = withUnsafeBytes(of: entry.pointee.d_name) { raw -> String in
                        String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
                    }
                    if name == "." || name == ".." { continue }
                    if query.ignoreHidden && name.hasPrefix(".") { continue }
                    children.append(name)
                }
                closedir(handle)
            }

            if !opened {
                if let fallbackList {
                    // The exploit lister returns full paths; the walk below
                    // wants bare names relative to `dir`.
                    let lines = fallbackList(dir)
                    let prefix = dir.hasSuffix("/") ? dir : dir + "/"
                    for line in lines {
                        let name = line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : (line as NSString).lastPathComponent
                        if name.isEmpty || name.contains("/") { continue }
                        if name == "." || name == ".." { continue }
                        if query.ignoreHidden && name.hasPrefix(".") { continue }
                        children.append(name)
                    }
                    if children.isEmpty {
                        state.skippedLocked += 1
                        report()
                        continue
                    }
                } else {
                    state.skippedLocked += 1
                    report()
                    continue
                }
            }
            state.scannedDirs += 1

            for name in children {
                if isCancelled { stopReason = "cancelled"; break }
                if state.scannedEntries >= limits.maxEntries { stopReason = "entry limit"; break }
                if state.matches >= limits.maxMatches { stopReason = "match limit"; break }
                if Date().timeIntervalSince(started) > limits.maxSeconds { stopReason = "time limit"; break }

                let full = (dir as NSString).appendingPathComponent(name)
                state.scannedEntries += 1

                // lstat: never follows the link, so a symlink is reported as
                // a symlink and a broken link never kills the row.
                var st: stat = stat()
                let statOK = Darwin.lstat(full, &st) == 0

                var kind: SosliFileKind = .unknown
                var isLocked = !statOK
                var linkTarget: String?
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

                if kind == .symlink {
                    var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
                    let n = readlink(full, &buf, buf.count - 1)
                    if n > 0 { linkTarget = String(cString: buf) }
                    // A broken link is still a valid entry — never dropped, but
                    // the row is marked so the UI can grey it out.
                    var target: stat = stat()
                    if fstatat(AT_FDCWD, full, &target, 0) != 0 { isLocked = true }
                }

                let isDirLike = kind == .directory
                let size = statOK ? Int64(st.st_size) : 0
                let modified = statOK ? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9) : nil
                let changed = statOK ? Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec)) : nil

                // ---- Filters -------------------------------------------------
                let typeAllowed = (isDirLike && query.wantDirectories) || (!isDirLike && query.wantFiles)

                var nameOK = true
                if query.isNameFilterActive {
                    nameOK = Self.nameMatches(name, path: full, query: query)
                }

                var sizeOK = true
                if query.size.isActive {
                    // Directories have no meaningful "size" for a size search.
                    sizeOK = !isDirLike && query.size.matches(size)
                }

                var timeOK = true
                if let minutes = query.modifiedWithinMinutes {
                    if let mtime = modified {
                        timeOK = mtime > Date().addingTimeInterval(-Double(minutes) * 60)
                    } else {
                        timeOK = false   // no timestamp = cannot prove recency
                    }
                }

                if typeAllowed && nameOK && sizeOK && timeOK {
                    // No magic sniffing here: a bare census can match 20k
                    // entries, and one `open` per match would dominate the walk.
                    // The UI sniffs only what it actually renders.
                    // Access is probed for matches only, and with the same
                    // authoritative probe the browser uses, so a hit's badge
                    // matches what its Info sheet will say.
                    let access: SosliAccess = statOK
                        ? SosliAccess.probe(path: full, knownExists: true)
                        : .none
                    let item = SosliFileItem(
                        name: name, path: full, kind: kind, size: size,
                        modified: modified, changed: changed,
                        mode: st.st_mode, access: access,
                        isLocked: isLocked || !statOK,
                        magic: .data, linkTarget: linkTarget)
                    results.append(item)
                    state.matches += 1
                    onMatch?(item)
                }

                // ---- Descent -------------------------------------------------
                guard query.recursive else { continue }
                if let maxDepth = query.maxDepth, depth + 1 > maxDepth { continue }

                var descend = isDirLike
                if kind == .symlink {
                    guard query.followSymlinks else { continue }
                    var target: stat = stat()
                    descend = fstatat(AT_FDCWD, full, &target, 0) == 0 && (target.st_mode & S_IFMT) == S_IFDIR
                    if descend {
                        let key = "\(target.st_dev):\(target.st_ino)"
                        if visitedDirs.contains(key) { descend = false }  // cycle
                        else { visitedDirs.insert(key) }
                    }
                }
                if descend { stack.append((full, depth + 1)) }
            }
            report()
        }

        if let reason = stopReason { state.truncated = true; state.currentPath = reason }
        report(force: true)
        return results
    }

    // MARK: - Name matching

    private static func nameMatches(_ name: String, path: String, query: SosliScanQuery) -> Bool {
        switch query.nameMode {
        case .substring:
            return name.range(of: query.text, options: [.caseInsensitive, .diacriticInsensitive]) != nil

        case .exact:
            return name.compare(query.text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame

        case .glob:
            return globMatch(pattern: query.text.lowercased(), name: name.lowercased())

        case .uuid:
            // Uppercase UUIDs are the norm in iOS container names; strip
            // hyphens from both sides so a partial fragment still hits.
            let needle = query.text.uppercased().replacingOccurrences(of: "-", with: "")
            let hay = (name + " " + path).uppercased().replacingOccurrences(of: "-", with: "")
            return hay.contains(needle)
        }
    }

    /// Classic two-pointer glob with `*` and `?`, no regex cost.
    static func globMatch(pattern: String, name: String) -> Bool {
        let p = Array(pattern), s = Array(name)
        var pi = 0, si = 0, star = -1, starSi = 0
        while si < s.count {
            if pi < p.count, p[pi] == "?" || p[pi] == s[si] {
                pi += 1; si += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; starSi = si; pi += 1
            } else if star >= 0 {
                pi = star + 1; starSi += 1; si = starSi
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
