import Foundation
import Darwin

/// Minimal streaming ZIP writer: STORE method (no compression), byte-exact.
///
/// Deliberately uncompressed — a forensic export must reproduce file bytes
/// 1:1, and caches are usually already compressed (plists, images, SQLite).
/// That also removes any zlib dependency and keeps the writer allocation-free
/// for large trees: entries are streamed from disk in 256 KB chunks.
final class SosliZipWriter {

    struct Entry {
        let archivePath: String
        let sourcePath: String
        let size: Int64
        let modified: Date?
        let isSymlink: Bool
        let linkTarget: String?
    }

    struct Result {
        let url: URL
        let entries: Int
        let skipped: Int
        let bytes: Int64
    }

    enum ZipError: LocalizedError {
        case cannotCreate(String)
        case tooLarge(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .cannotCreate(let p): return "Cannot create archive at \(p)"
            case .tooLarge(let p):     return "Entry exceeds 4 GB (unsupported): \(p)"
            case .writeFailed(let p):  return "Write failed: \(p)"
            }
        }
    }

    private var offset: UInt64 = 0
    private var central: [Data] = []
    private let fh: FileHandle
    let url: URL

    private static let dosTimeBase: DateComponents = {
        var c = DateComponents()
        c.year = 1980; c.month = 1; c.day = 1
        return c
    }()

    init(destination: URL) throws {
        self.url = destination
        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw ZipError.cannotCreate(destination.path)
        }
        guard let handle = try? FileHandle(forWritingTo: destination) else {
            throw ZipError.cannotCreate(destination.path)
        }
        self.fh = handle
    }

    // MARK: - Public API

    /// Adds a symlink as a ZIP symlink entry (external attributes carry the
    /// S_IFLNK mode, payload is the target path — exactly what `unzip` expects).
    func addSymlink(archivePath: String, sourcePath: String, target: String, modified: Date?) throws {
        let payload = Data(target.utf8)
        try writeLocalEntry(name: archivePath, data: payload, size: Int64(payload.count),
                            crc: Self.crc32(payload), modified: modified, mode: 0o120777)
    }

    /// Streams a regular file into the archive.
    func addFile(archivePath: String, sourcePath: String, modified: Date?, mode: Int32 = 0o100644) throws {
        let fd = open(sourcePath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw ZipError.cannotCreate(sourcePath) }
        defer { close(fd) }

        var st: stat = stat()
        guard fstat(fd, &st) == 0 else { throw ZipError.cannotCreate(sourcePath) }
        let size = Int64(st.st_size)
        guard size <= Int64(UInt32.max) else { throw ZipError.tooLarge(sourcePath) }

        let mtime = modified ?? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))

        // CRC first (streaming pass), then header + copy. Two passes beat
        // buffering an entire multi-hundred-MB file in RAM.
        var crc: UInt32 = 0xFFFFFFFF
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        var total: Int64 = 0
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            crc = Self.crc32Update(crc, buffer, n)
            total += Int64(n)
        }
        guard total == size, lseek(fd, 0, SEEK_SET) == 0 else { throw ZipError.writeFailed(sourcePath) }
        let finalCRC = crc ^ 0xFFFFFFFF

        let localOffset = offset
        try writeLocalHeader(name: archivePath, size: size, crc: finalCRC,
                             modified: mtime, mode: mode)

        var written: Int64 = 0
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            write(Data(bytes: buffer, count: n))
            written += Int64(n)
        }
        guard written == size else { throw ZipError.writeFailed(sourcePath) }

        central.append(centralRecord(name: archivePath, size: size, crc: finalCRC,
                                    modified: mtime, mode: mode, localOffset: localOffset))
    }

    /// Writes the central directory and closes the file. Idempotent.
    @discardableResult
    func finish() throws -> UInt64 {
        let centralStart = offset
        for record in central {
            write(record)
        }
        let centralSize = offset - centralStart

        var end = Data()
        end.append(uint32: 0x06054b50)                 // EOCD signature
        end.append(uint16: 0)                          // disk number
        end.append(uint16: 0)                          // central dir disk
        end.append(uint16: UInt16(central.count))      // entries on disk
        end.append(uint16: UInt16(central.count))      // entries total
        end.append(uint32: UInt32(centralSize))        // central dir size
        end.append(uint32: UInt32(centralStart))       // central dir offset
        end.append(uint16: 0)                          // comment length
        write(end)

        try fh.synchronize()
        try fh.close()
        return offset
    }

    func abort() {
        try? fh.close()
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Low-level writers

    private func write(_ data: Data) {
        fh.write(data)
        offset += UInt64(data.count)
    }

    private func writeLocalEntry(name: String, data: Data, size: Int64,
                                 crc: UInt32, modified: Date?, mode: Int32) throws {
        let localOffset = offset
        try writeLocalHeader(name: name, size: size, crc: crc, modified: modified, mode: mode)
        write(data)
        central.append(centralRecord(name: name, size: size, crc: crc,
                                     modified: modified, mode: mode,
                                     localOffset: localOffset))
    }

    private func writeLocalHeader(name: String, size: Int64, crc: UInt32,
                                  modified: Date?, mode: Int32) throws {
        guard size <= Int64(UInt32.max) else { throw ZipError.tooLarge(name) }
        let (dosTime, dosDate) = Self.dosStamp(modified ?? Date())
        let nameBytes = Data(name.utf8)

        var h = Data()
        h.append(uint32: 0x04034b50)          // local file header
        h.append(uint16: 20)                 // version needed
        h.append(uint16: 0x0800)             // flags: UTF-8 names
        h.append(uint16: 0)                  // method: STORE
        h.append(uint16: dosTime)
        h.append(uint16: dosDate)
        h.append(uint32: crc)
        h.append(uint32: UInt32(size))       // compressed size
        h.append(uint32: UInt32(size))       // uncompressed size
        h.append(uint16: UInt16(nameBytes.count))
        h.append(uint16: 0)                  // extra length
        h.append(nameBytes)
        write(h)
    }

    private func centralRecord(name: String, size: Int64, crc: UInt32,
                               modified: Date?, mode: Int32, localOffset: UInt64) -> Data {
        let (dosTime, dosDate) = Self.dosStamp(modified ?? Date())
        let nameBytes = Data(name.utf8)

        var c = Data()
        c.append(uint32: 0x02014b50)                     // central dir header
        c.append(uint16: 0x031E)                        // made by: UNIX, v3.0
        c.append(uint16: 20)                            // version needed
        c.append(uint16: 0x0800)                        // UTF-8 names
        c.append(uint16: 0)                             // STORE
        c.append(uint16: dosTime)
        c.append(uint16: dosDate)
        c.append(uint32: crc)
        c.append(uint32: UInt32(size))
        c.append(uint32: UInt32(size))
        c.append(uint16: UInt16(nameBytes.count))
        c.append(uint16: 0)                             // extra
        c.append(uint16: 0)                             // comment
        c.append(uint16: 0)                             // disk start
        c.append(uint16: 0)                             // internal attrs
        c.append(uint32: UInt32(bitPattern: mode) << 16) // external attrs (mode)
        c.append(uint32: UInt32(localOffset))
        c.append(nameBytes)
        return c
    }

    // MARK: - CRC32 (IEEE 802.3, table-driven)

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32Update(_ seed: UInt32, _ bytes: [UInt8], _ count: Int) -> UInt32 {
        var c = seed
        let table = crcTable
        for i in 0..<count {
            c = table[Int((c ^ UInt32(bytes[i])) & 0xFF)] ^ (c >> 8)
        }
        return c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        let bytes = [UInt8](data)
        return crc32Update(0xFFFFFFFF, bytes, bytes.count) ^ 0xFFFFFFFF
    }

    private static func dosStamp(_ date: Date) -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, c.year ?? 1980))
        let dostime = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
        let dosdate = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (dostime, dosdate)
    }
}

// MARK: - Little-endian helpers

private extension Data {
    mutating func append(uint16 value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func append(uint32 value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
