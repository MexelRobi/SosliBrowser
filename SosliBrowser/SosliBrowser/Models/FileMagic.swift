import Foundation
import Darwin

/// File types recognised from the first bytes of a file. iOS caches are full
/// of extensionless blobs, so the browser never trusts the name alone.
enum FileMagicType: String, CaseIterable {
    case bplist   = "bplist"
    case xmlPlist = "xml plist"
    case sqlite   = "SQLite"
    case jpeg     = "JPEG"
    case png      = "PNG"
    case heic     = "HEIC"
    case avif     = "AVIF"
    case gif      = "GIF"
    case zip      = "ZIP"
    case gzip     = "gzip"
    case pdf      = "PDF"
    case machO    = "Mach-O"
    case elf      = "ELF"
    case text     = "text"
    case empty    = "empty"
    case data     = "data"

    /// Can be shown in the text editor without wrecking it?
    var isTextual: Bool {
        switch self {
        case .bplist, .xmlPlist, .text: return true
        default: return false
        }
    }

    /// Is this something the SQLite viewer can open?
    var isSQLite: Bool { self == .sqlite }

    /// Is this an image the CoreImage/PNG viewer can decode?
    var isImage: Bool {
        switch self {
        case .jpeg, .png, .heic, .avif, .gif: return true
        default: return false
        }
    }

    var symbol: String {
        switch self {
        case .bplist, .xmlPlist:        return "doc.badge.gearshape"
        case .sqlite:                   return "cylinder.split.1x2"
        case .jpeg, .png, .heic, .avif, .gif: return "photo"
        case .zip, .gzip:               return "archivebox"
        case .pdf:                      return "doc.richtext"
        case .machO, .elf:              return "cpu"
        case .text:                     return "text.alignleft"
        case .empty:                    return "circle.dashed"
        case .data:                     return "doc"
        }
    }

    /// Short badge label for the browser row (nil = nothing to say).
    var badge: String? {
        switch self {
        case .data: return nil
        default:     return rawValue
        }
    }
}

/// Magic-byte sniffing with an mtime/size-keyed cache so repeated row renders
/// never re-open the same file.
enum FileMagic {
    private static let cache: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 4096
        return c
    }()

    /// Reads up to 128 bytes and classifies them. Never follows symlinks and
    /// never throws: anything unreadable is reported as `.data`.
    static func detect(path: String) -> FileMagicType {
        var st: stat = stat()
        let haveStat = Darwin.lstat(path, &st) == 0
        let sizeKey = haveStat ? Int64(st.st_size) : -1
        let timeKey = haveStat ? Int64(st.st_mtimespec.tv_sec) : -1
        let key = "\(path)|\(sizeKey)|\(timeKey)" as NSString
        if let hit = cache.object(forKey: key) {
            return FileMagicType(rawValue: hit as String) ?? .data
        }
        let type = readAndClassify(path: path)
        cache.setObject(type.rawValue as NSString, forKey: key)
        return type
    }

    /// Header-only classification, used when the caller already has bytes.
    static func classify(header bytes: [UInt8]) -> FileMagicType {
        guard !bytes.isEmpty else { return .empty }

        func has(_ ascii: String, at offset: Int = 0) -> Bool {
            let pat = Array(ascii.utf8)
            guard bytes.count >= offset + pat.count else { return false }
            for i in 0..<pat.count where bytes[offset + i] != pat[i] { return false }
            return true
        }
        /// Byte-wise prefix match. Deliberately not string-based: PNG's lead
        /// byte 0x89 is not valid UTF-8 and would be mangled by decoding.
        func starts(_ values: [UInt8]) -> Bool {
            guard bytes.count >= values.count else { return false }
            for i in 0..<values.count where bytes[i] != values[i] { return false }
            return true
        }

        // --- Binary plist ---------------------------------------------------
        if has("bplist0") { return .bplist }

        // --- SQLite ---------------------------------------------------------
        if has("SQLite format 3") { return .sqlite }

        // --- Images ---------------------------------------------------------
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return .jpeg }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if has("GIF87a") || has("GIF89a") { return .gif }
        if has("ftyp", at: 4) {
            if has("heic", at: 8) || has("heix", at: 8) || has("hevc", at: 8)
                || has("hevx", at: 8) || has("mif1", at: 8) || has("msf1", at: 8) {
                return .heic
            }
            if has("avif", at: 8) || has("avis", at: 8) { return .avif }
        }

        // --- Archives -------------------------------------------------------
        if bytes.count >= 4, bytes[0] == 0x50, bytes[1] == 0x4B,
           (bytes[2] == 0x03 || bytes[2] == 0x05 || bytes[2] == 0x07) { return .zip }
        if bytes.count >= 2, bytes[0] == 0x1F, bytes[1] == 0x8B { return .gzip }

        // --- Documents ------------------------------------------------------
        if has("%PDF") { return .pdf }
        if has("<?xml") || has("<plist") || has("<!DOCTYPE plist") { return .xmlPlist }

        // --- Mach-O / ELF ---------------------------------------------------
        if bytes.count >= 4 {
            let m = [bytes[0], bytes[1], bytes[2], bytes[3]]
            let mach: [[UInt8]] = [
                [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE],
                [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE],
                [0xCA, 0xFE, 0xBA, 0xBE], [0xBE, 0xBA, 0xFE, 0xCA]
            ]
            if mach.contains(m) { return .machO }
        }
        if starts([0x7F, 0x45, 0x4C, 0x46]) { return .elf }

        // --- Fallbacks ------------------------------------------------------
        if bytes.allSatisfy({ $0 == 0 }) { return .empty }

        let printable = bytes.reduce(into: 0) { acc, b in
            if b == 0x09 || b == 0x0A || b == 0x0D || (b >= 0x20 && b < 0x7F) || b >= 0x80 { acc += 1 }
        }
        if Double(printable) / Double(bytes.count) >= 0.92 { return .text }

        return .data
    }

    private static func readAndClassify(path: String) -> FileMagicType {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return .data }
        defer { close(fd) }

        var buffer = [UInt8](repeating: 0, count: 128)
        let n = read(fd, &buffer, buffer.count)
        if n <= 0 { return n == 0 ? .empty : .data }
        return classify(header: Array(buffer[0..<n]))
    }
}
