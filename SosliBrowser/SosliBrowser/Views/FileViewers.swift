import SwiftUI
import AVKit
import SQLite3

// MARK: - Section 3 (BREAK SANDBOX / LAUNCH BROWSER) — File viewers
//
// Router picks the right viewer from magic bytes first, extension second.
// iOS caches are full of extensionless files, so the extension alone used to
// send a PNG into the text editor.

enum FileViewerRouter {
    static func destination(engine: SosliEngine, path: String) -> AnyView {
        destination(engine: engine, path: path, knownMagic: nil)
    }

    /// `knownMagic` lets a row pass the type it already sniffed, avoiding a
    /// second header read when the user taps it.
    static func destination(engine: SosliEngine, path: String,
                            knownMagic: FileMagicType?) -> AnyView {
        let magic = knownMagic ?? FileMagic.detect(path: path)
        let ext = (path as NSString).pathExtension.lowercased()

        // Magic wins whenever it is conclusive.
        switch magic {
        case .sqlite:
            return AnyView(SosliSQLiteViewer(path: path))
        case .bplist, .xmlPlist:
            return AnyView(SosliFileInspectorView(engine: engine, path: path))
        case .jpeg, .png, .heic, .avif, .gif:
            return AnyView(PngEditorView(engine: engine, path: path))
        case .zip, .gzip:
            return AnyView(SosliFileInspectorView(engine: engine, path: path))
        case .machO, .elf, .pdf, .data:
            break   // fall through to the extension rules
        case .text:
            // Straight text unless a media extension claims otherwise.
            if !nameMatchesExtensionlessMedia(path) {
                return AnyView(SosliFileInspectorView(engine: engine, path: path))
            }
        case .empty:
            return AnyView(SosliFileInspectorView(engine: engine, path: path))
        }

        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "bmp", "tiff", "ico":
            return AnyView(PngEditorView(engine: engine, path: path))
        case "mp4", "mov", "m4v", "avi", "mkv", "mp3", "m4a", "wav", "aac", "flac", "ogg":
            return AnyView(SosliMediaViewer(path: path))
        case "sqlite", "db", "sqlite3", "db3":
            return AnyView(SosliSQLiteViewer(path: path))
        case "hex", "bin", "dylib", "a", "o", "so", "dat":
            return AnyView(SosliHexViewer(path: path))
        case "cpbitmap", "cpb":
            return AnyView(CpbitmapEditorView(engine: engine, path: path))
        default:
            return AnyView(SosliFileInspectorView(engine: engine, path: path))
        }
    }

    private static func nameMatchesExtensionlessMedia(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["mp4", "mov", "m4v", "avi", "mkv", "mp3", "m4a", "wav", "aac", "flac", "ogg"].contains(ext)
    }
}

// MARK: - Hex viewer

struct SosliHexViewer: View {
    let path: String
    @State private var lines: [String] = []
    @State private var loading = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView().tint(.white).scaleEffect(1.5)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.green.opacity(0.9))
                        }
                    }
                    .padding(10)
                }
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    private func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            var out: [String] = []
            let fd = open(path, O_RDONLY | O_CLOEXEC)
            if fd >= 0 {
                let cap = 65536 // first 64 KB
                let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
                let n = read(fd, buf, cap)
                if n > 0 {
                    var offset = 0
                    while offset < n {
                        let chunk = min(16, n - offset)
                        var hexPart = ""
                        var asciiPart = ""
                        for i in 0..<chunk {
                            let b = buf[offset + i]
                            hexPart += String(format: "%02X ", b)
                            asciiPart += (b >= 32 && b < 127) ? String(UnicodeScalar(b)) : "."
                        }
                        // pad hex column to fixed width
                        while hexPart.count < 49 { hexPart += " " }
                        out.append(String(format: "%08X  %@ |%@|", offset, hexPart, asciiPart))
                        offset += chunk
                    }
                }
                buf.deallocate()
                close(fd)
            }
            DispatchQueue.main.async {
                lines = out
                loading = false
            }
        }
    }
}

// MARK: - Image viewer

struct SosliImageViewer: View {
    let path: String
    @State private var image: UIImage?
    @State private var loading = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView().tint(.white).scaleEffect(1.5)
            } else if let image {
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 28, weight: .ultraLight)).foregroundColor(.gray)
                    Text("COULD NOT DECODE IMAGE").font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)
                }
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let img = UIImage(contentsOfFile: path)
                DispatchQueue.main.async {
                    image = img
                    loading = false
                }
            }
        }
    }
}

// MARK: - Media viewer (audio/video)

struct SosliMediaViewer: View {
    let path: String
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player)
                    .onAppear { player.play() }
            } else {
                ProgressView().tint(.white).scaleEffect(1.5)
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { player?.pause() }
        .onAppear {
            player = AVPlayer(url: URL(fileURLWithPath: path))
        }
    }
}

// MARK: - SQLite viewer (read-only)

struct SosliSQLiteViewer: View {
    let path: String
    @State private var tables: [(name: String, rows: Int)] = []
    @State private var selectedTable: String?
    @State private var columns: [String] = []
    @State private var rows: [[String?]] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView().tint(.white).scaleEffect(1.5)
            } else if let error {
                VStack(spacing: 8) {
                    Image(systemName: "xmark.octagon").font(.system(size: 28, weight: .ultraLight)).foregroundColor(.red)
                    Text(error).font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                }
            } else {
                VStack(spacing: 0) {
                    // Table picker
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(tables.enumerated()), id: \.offset) { _, t in
                                Button(action: { loadRows(of: t.name) }) {
                                    Text("\(t.name) (\(t.rows))")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Capsule().stroke(
                                            selectedTable == t.name ? Color.green : Color.white.opacity(0.3)))
                                        .foregroundColor(selectedTable == t.name ? .green : .white)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    Divider().background(Color.white.opacity(0.06))
                    // Rows
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if !columns.isEmpty {
                                Text(columns.joined(separator: " | "))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(.orange)
                                    .padding(.bottom, 4)
                            }
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                Text(row.map { $0 ?? "NULL" }.joined(separator: " | "))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.85))
                            }
                        }
                        .padding(10)
                    }
                }
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadSchema() }
    }

    private func loadSchema() {
        DispatchQueue.global(qos: .userInitiated).async {
            var db: OpaquePointer?
            var result: [(String, Int)] = []
            var errMsg: String?
            // read-only open
            let flags = SQLITE_OPEN_READONLY
            if sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let database = db {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(database, "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name", -1, &stmt, nil) == SQLITE_OK {
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        if let cName = sqlite3_column_text(stmt, 0) {
                            let name = String(cString: cName)
                            // row count per table
                            var countStmt: OpaquePointer?
                            let q = "SELECT COUNT(*) FROM \"\(name.replacingOccurrences(of: "\"", with: "\"\""))\""
                            var count = 0
                            if sqlite3_prepare_v2(database, q, -1, &countStmt, nil) == SQLITE_OK,
                               sqlite3_step(countStmt) == SQLITE_ROW {
                                count = Int(sqlite3_column_int64(countStmt, 0))
                            }
                            if countStmt != nil { sqlite3_finalize(countStmt) }
                            result.append((name, count))
                        }
                    }
                }
                if stmt != nil { sqlite3_finalize(stmt) }
            } else if let dbErr = db, let cMsg = sqlite3_errmsg(dbErr) {
                errMsg = String(cString: cMsg)
            }
            if db != nil { sqlite3_close(db) }
            DispatchQueue.main.async {
                tables = result
                error = errMsg
                loading = false
                if let first = result.first { loadRows(of: first.0) }
            }
        }
    }

    private func loadRows(of table: String) {
        selectedTable = table
        DispatchQueue.global(qos: .userInitiated).async {
            var db: OpaquePointer?
            var cols: [String] = []
            var out: [[String?]] = []
            if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database = db {
                let escaped = table.replacingOccurrences(of: "\"", with: "\"\"")
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(database, "SELECT * FROM \"\(escaped)\" LIMIT 200", -1, &stmt, nil) == SQLITE_OK {
                    let count = sqlite3_column_count(stmt)
                    for i in 0..<count {
                        if let c = sqlite3_column_name(stmt, i) { cols.append(String(cString: c)) }
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        var row: [String?] = []
                        for i in 0..<count {
                            if sqlite3_column_type(stmt, i) == SQLITE_NULL {
                                row.append(nil)
                            } else if let c = sqlite3_column_text(stmt, i) {
                                row.append(String(cString: c))
                            } else {
                                row.append("")
                            }
                        }
                        out.append(row)
                    }
                }
                if stmt != nil { sqlite3_finalize(stmt) }
            }
            if db != nil { sqlite3_close(db) }
            DispatchQueue.main.async {
                columns = cols
                rows = out
            }
        }
    }
}
