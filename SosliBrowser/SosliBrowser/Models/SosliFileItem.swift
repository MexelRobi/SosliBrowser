import Foundation
import Darwin

/// What a directory entry actually is. `lstat` decides — never the name.
enum SosliFileKind: String {
    case file
    case directory
    case symlink
    case fifo
    case socket
    case device
    case unknown

    var isDirectoryLike: Bool { self == .directory }

    var label: String {
        switch self {
        case .file:      return "File"
        case .directory: return "Directory"
        case .symlink:   return "Symlink"
        case .fifo:      return "FIFO"
        case .socket:    return "Socket"
        case .device:    return "Device"
        case .unknown:   return "Unknown"
        }
    }

    var symbol: String {
        switch self {
        case .file:      return "doc"
        case .directory: return "folder"
        case .symlink:   return "arrow.turn.up.right"
        case .fifo:      return "arrow.left.arrow.right"
        case .socket:    return "network"
        case .device:    return "cpu"
        case .unknown:   return "questionmark.square.dashed"
        }
    }
}

/// One row in the browser. Metadata comes from `lstat`, so it is exact even
/// for paths the sandbox would refuse to open for reading.
struct SosliFileItem: Identifiable, Hashable {
    let id: UUID
    let name: String
    let path: String
    let kind: SosliFileKind
    /// Exact byte size from `st_size`. 0 for directories is legitimate.
    let size: Int64
    /// Modification date (`st_mtime`). nil when even lstat was refused.
    let modified: Date?
    /// Creation / status-change date, when available.
    let changed: Date?
    /// Raw POSIX mode from `lstat` (type bits included). 0 when unknown.
    let mode: mode_t
    /// Effective access of THIS process, from `access(2)` — not the owner bits
    /// of `st_mode`. The old `S_IWUSR` check reported "R" for every non-owned
    /// file inside an escaped container, even when the write would succeed.
    let access: SosliAccess
    /// True when the entry could not even be stat'ed or read (EPERM/EACCES).
    let isLocked: Bool
    /// Magic-byte classification, resolved lazily by the row.
    let magic: FileMagicType
    /// Symlink destination, unresolved (as stored by readlink).
    let linkTarget: String?

    var isDirectory: Bool { kind == .directory }
    var isSymlink: Bool { kind == .symlink }

    /// Compact badge for the row: "RW", "RO", "W", or "—" when unreadable.
    var permissionBadge: String { access.badge }
    /// Octal mode without the type bits, e.g. "644". Empty when unknown.
    var octalMode: String {
        guard mode != 0 else { return "" }
        return String(mode & 0o7777, radix: 8)
    }
    /// Human-readable effective access, for the Info sheet.
    var accessDescription: String { access.description }

    init(id: UUID = UUID(), name: String, path: String, kind: SosliFileKind,
         size: Int64, modified: Date?, changed: Date? = nil,
         mode: mode_t = 0, access: SosliAccess = .unknown,
         isLocked: Bool = false,
         magic: FileMagicType = .data, linkTarget: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
        self.changed = changed
        self.mode = mode
        self.access = access
        self.isLocked = isLocked
        self.magic = magic
        self.linkTarget = linkTarget
    }

    /// Convenience for call sites that only have a path (editors, exporters).
    /// Access and mode are probed here, so the badge is never a guess.
    init(name: String, path: String, isDirectory: Bool, size: Int64) {
        let probed = SosliAccess.probe(path: path)
        var st: stat = stat()
        let mode = Darwin.lstat(path, &st) == 0 ? st.st_mode : 0
        self.init(name: name, path: path,
                  kind: isDirectory ? .directory : .file,
                  size: size, modified: nil,
                  mode: mode, access: probed, isLocked: probed == .none,
                  magic: .data, linkTarget: nil)
    }

    /// One-line metadata summary: "1.2 MB · bplist · 23.12.26 14:02".
    var detailLine: String { detailLine(magic: magic) }

    /// Same, but with an externally sniffed type (the browser row resolves
    /// magic lazily and passes the result here).
    func detailLine(magic override: FileMagicType) -> String {
        var parts: [String] = []
        if isLocked {
            parts.append("[LOCKED]")
        } else if isDirectory {
            parts.append("dir")
        } else {
            // Exact byte count first — forensic work needs the number, not a
            // rounded unit. The readable size follows in parentheses.
            parts.append("\(SosliFileItem.exactBytes(size)) B")
            if size >= 1024 { parts.append(SosliFileItem.byteLabel(size)) }
        }
        if let badge = override.badge, !isDirectory, kind != .symlink {
            parts.append(badge)
        }
        if let modified {
            parts.append(SosliFileItem.dateLabel(modified))
        }
        return parts.joined(separator: " · ")
    }

    /// 1702553 -> "1 702 553". Grouping makes long byte counts readable at a
    /// glance without losing precision.
    static func exactBytes(_ size: Int64) -> String {
        let digits = String(size)
        var out = ""
        for (index, char) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { out.append(" ") }
            out.append(char)
        }
        return out
    }

    static func byteLabel(_ size: Int64) -> String {
        if size < 1024 { return "\(size) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(size) / 1024.0
        var idx = 0
        while value >= 1024, idx < units.count - 1 { value /= 1024; idx += 1 }
        return String(format: value >= 100 ? "%.0f %@" : "%.1f %@", value, units[idx])
    }

    static func dateLabel(_ date: Date) -> String {
        let fmt = DateFormatter()
        let cal = Calendar.current
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = cal.isDateInToday(date) ? "HH:mm" : "dd.MM.yy HH:mm"
        return fmt.string(from: date)
    }
}

/// Sorting for the folder view.
enum SosliSortMode: String, CaseIterable, Identifiable {
    case dateNewest = "date_desc"
    case dateOldest = "date_asc"
    case sizeLargest = "size_desc"
    case sizeSmallest = "size_asc"
    case nameAsc = "name_asc"
    case nameDesc = "name_desc"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dateNewest:   return "Modified — newest first"
        case .dateOldest:   return "Modified — oldest first"
        case .sizeLargest:  return "Size — largest first"
        case .sizeSmallest: return "Size — smallest first"
        case .nameAsc:      return "Name — A to Z"
        case .nameDesc:     return "Name — Z to A"
        }
    }

    var shortLabel: String {
        switch self {
        case .dateNewest:   return "DATE ↓"
        case .dateOldest:   return "DATE ↑"
        case .sizeLargest:  return "SIZE ↓"
        case .sizeSmallest: return "SIZE ↑"
        case .nameAsc:      return "NAME A–Z"
        case .nameDesc:     return "NAME Z–A"
        }
    }

    /// Directories stay grouped on top; the mode orders within each group.
    func sort(_ items: [SosliFileItem]) -> [SosliFileItem] {
        items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            switch self {
            case .dateNewest:
                return (lhs.modified ?? .distantPast) > (rhs.modified ?? .distantPast)
            case .dateOldest:
                return (lhs.modified ?? .distantFuture) < (rhs.modified ?? .distantFuture)
            case .sizeLargest:
                if lhs.size != rhs.size { return lhs.size > rhs.size }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .sizeSmallest:
                if lhs.size != rhs.size { return lhs.size < rhs.size }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .nameAsc:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .nameDesc:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedDescending
            }
        }
    }
}
