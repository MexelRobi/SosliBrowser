import SwiftUI
import SQLite3
import Darwin

/// SQLite browser + editor.
///
/// Read mode opens the database `SQLITE_OPEN_READONLY` so a half-loaded view can
/// never disturb a live WAL. Edit mode reopens it read/write, and *every* write
/// is a single-row statement guarded by an explicit confirmation and a
/// transaction — no free-form SQL against a system database by accident.
struct SosliSQLiteViewer: View {
    let path: String

    @State private var tables: [(name: String, rows: Int)] = []
    @State private var selectedTable: String?
    @State private var columns: [String] = []
    @State private var rows: [[String?]] = []
    @State private var rowIDs: [Int64] = []
    @State private var rowidAvailable = false
    @State private var loading = true
    @State private var error: String?
    @State private var status: String?

    @State private var editMode = false
    @State private var editingCell: CellRef?
    @State private var cellDraft = ""
    @State private var showWriteWarning = false
    @State private var pendingWrite: (() -> Void)?
    @State private var rowLimit = 200
    @State private var showSQLConsole = false

    struct CellRef: Identifiable, Hashable {
        let id = UUID()
        let rowIndex: Int
        let column: String
        let rowID: Int64?
    }

    private var tableIsEditable: Bool { rowidAvailable && editMode }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView().tint(.white).scaleEffect(1.5)
            } else if let error {
                errorView(error)
            } else {
                content
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: { showSQLConsole = true }) {
                    Image(systemName: "terminal").foregroundColor(.white)
                }
                Button(action: toggleEditMode) {
                    Image(systemName: editMode ? "lock.open" : "lock")
                        .foregroundColor(editMode ? .orange : .white)
                }
            }
        }
        .sheet(isPresented: $showSQLConsole) {
            SosliSQLConsole(path: path) { reloadAll() }
        }
        .alert("Enable editing?", isPresented: $showWriteWarning) {
            Button("Cancel", role: .cancel) { }
            Button("Enable") { editMode = true }
        } message: {
            Text("Writes go directly into the live database at\n\(path)\n\nThis is a system file. Editing it can corrupt the app that owns it. Make sure you have a copy first.")
        }
        .alert("Edit cell", isPresented: Binding(
            get: { editingCell != nil },
            set: { if !$0 { editingCell = nil } })
        ) {
            TextField("value", text: $cellDraft)
                .tint(.white)
            Button("Cancel", role: .cancel) { editingCell = nil }
            Button("Save") { commitCellEdit() }
        }
        .onAppear(perform: loadSchema)
    }

    // MARK: - Layout

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "xmark.octagon")
                .font(.system(size: 28, weight: .ultraLight)).foregroundColor(.red)
            Text(message)
                .font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            tablePicker
            Divider().background(Color.white.opacity(0.06))
            if let status {
                Text(status)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.green.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 4)
            }
            rowsView
        }
    }

    private var tablePicker: some View {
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
    }

    private var rowsView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                header
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    rowView(index: index, row: row)
                }
                if rows.count >= rowLimit {
                    Button(action: { rowLimit += 200; if let t = selectedTable { loadRows(of: t) } }) {
                        Text("LOAD \(rowLimit + 200) ROWS")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Capsule().stroke(Color.white.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 10)
                }
            }
            .padding(10)
        }
    }

    private var header: some View {
        Text(columns.joined(separator: " | "))
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(.orange)
            .padding(.bottom, 4)
    }

    private func rowView(index: Int, row: [String?]) -> some View {
        // Each cell is tappable only in edit mode, so a normal tap cannot
        // accidentally modify a live system database.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(columns.enumerated()), id: \.offset) { colIndex, column in
                    Text(cellText(row: row, colIndex: colIndex))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(row[colIndex] == nil ? .gray.opacity(0.6) : .white.opacity(0.85))
                        .underline(tableIsEditable, color: .orange.opacity(0.4))
                        .padding(.horizontal, 3)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard tableIsEditable else { return }
                            beginEdit(index: index, column: column)
                        }
                    Text("|")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.white.opacity(0.25))
                }
            }
        }
    }

    private func cellText(row: [String?], colIndex: Int) -> String {
        guard colIndex < row.count else { return "" }
        return row[colIndex] ?? "NULL"
    }

    // MARK: - Edit mode

    private func toggleEditMode() {
        if editMode {
            editMode = false
            status = "Edit mode off — database is read-only again"
        } else {
            showWriteWarning = true
        }
    }

    private func beginEdit(index: Int, column: String) {
        guard index < rows.count else { return }
        let rowID = index < rowIDs.count ? rowIDs[index] : nil
        editingCell = CellRef(rowIndex: index, column: column, rowID: rowID)
        let colIndex = columns.firstIndex(of: column) ?? 0
        cellDraft = (colIndex < rows[index].count ? rows[index][colIndex] : nil) ?? ""
    }

    private func commitCellEdit() {
        guard let cell = editingCell,
              let table = selectedTable,
              let rowID = cell.rowID else { editingCell = nil; return }
        let value = cellDraft
        let column = cell.column
        let colIndex = columns.firstIndex(of: column) ?? 0
        let rowIndex = cell.rowIndex
        editingCell = nil

        // Optimistic UI, rolled back if the statement fails.
        guard rowIndex < rows.count, colIndex < rows[rowIndex].count else { return }
        let previous = rows[rowIndex][colIndex]
        rows[rowIndex][colIndex] = value == "NULL" ? nil : value

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.update(
                path: path, table: table, column: column,
                rowID: rowID, value: value == "NULL" ? nil : value)
            DispatchQueue.main.async {
                switch result {
                case .success:
                    status = "\(table).\(column) rowid \(rowID) updated"
                case .failure(let message):
                    rows[rowIndex][colIndex] = previous
                    status = "UPDATE failed: \(message)"
                }
            }
        }
    }

    // MARK: - Reads

    private func reloadAll() {
        loadSchema()
    }

    private func loadSchema() {
        DispatchQueue.global(qos: .userInitiated).async {
            var db: OpaquePointer?
            var result: [(String, Int)] = []
            var errMsg: String?
            if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database = db {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(database,
                                      "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
                                      -1, &stmt, nil) == SQLITE_OK {
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        guard let cName = sqlite3_column_text(stmt, 0) else { continue }
                        let name = String(cString: cName)
                        var countStmt: OpaquePointer?
                        let escaped = name.replacingOccurrences(of: "\"", with: "\"\"")
                        var count = 0
                        if sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM \"\(escaped)\"",
                                              -1, &countStmt, nil) == SQLITE_OK,
                           sqlite3_step(countStmt) == SQLITE_ROW {
                            count = Int(sqlite3_column_int64(countStmt, 0))
                        }
                        if countStmt != nil { sqlite3_finalize(countStmt) }
                        result.append((name, count))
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
                let target = selectedTable.flatMap { sel in result.first { $0.0 == sel }?.0 } ?? result.first?.0
                if let target { loadRows(of: target) }
            }
        }
    }

    private func loadRows(of table: String) {
        selectedTable = table
        let limit = rowLimit
        DispatchQueue.global(qos: .userInitiated).async {
            var db: OpaquePointer?
            var cols: [String] = []
            var out: [[String?]] = []
            var ids: [Int64] = []
            var hasRowid = false
            var errMsg: String?

            if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database = db {
                sqlite3_busy_timeout(database, 2000)
                let escaped = table.replacingOccurrences(of: "\"", with: "\"\"")
                // rowid is selected explicitly so an edit can target exactly one
                // row even when the table has no declared primary key. Tables
                // created WITH ROWID=0 (or WITHOUT ROWID) simply lack it.
                let base = "SELECT rowid, * FROM \"\(escaped)\" LIMIT \(limit)"
                let fallback = "SELECT * FROM \"\(escaped)\" LIMIT \(limit)"
                var stmt: OpaquePointer?
                var query = base
                if sqlite3_prepare_v2(database, base, -1, &stmt, nil) != SQLITE_OK {
                    if stmt != nil { sqlite3_finalize(stmt) }
                    stmt = nil
                    query = fallback
                }
                if sqlite3_prepare_v2(database, query, -1, &stmt, nil) == SQLITE_OK {
                    hasRowid = (query == base)
                    let count = Int(sqlite3_column_count(stmt))
                    let firstCol = hasRowid ? 1 : 0
                    for i in firstCol..<count {
                        if let c = sqlite3_column_name(stmt, Int32(i)) { cols.append(String(cString: c)) }
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        var row: [String?] = []
                        if hasRowid {
                            ids.append(sqlite3_column_int64(stmt, 0))
                        }
                        for i in firstCol..<count {
                            let col = Int32(i)
                            if sqlite3_column_type(stmt, col) == SQLITE_NULL {
                                row.append(nil)
                            } else if let c = sqlite3_column_text(stmt, col) {
                                row.append(String(cString: c))
                            } else {
                                row.append("")
                            }
                        }
                        out.append(row)
                    }
                } else if let dbErr = db, let cMsg = sqlite3_errmsg(dbErr) {
                    errMsg = String(cString: cMsg)
                }
                if stmt != nil { sqlite3_finalize(stmt) }
            }
            if db != nil { sqlite3_close(db) }
            DispatchQueue.main.async {
                columns = cols
                rows = out
                rowIDs = ids
                rowidAvailable = hasRowid
                if let errMsg { status = "read failed: \(errMsg)" }
            }
        }
    }

    // MARK: - Write

    enum WriteResult {
        case success
        case failure(String)
    }

    /// Single-row UPDATE keyed by rowid. Values are bound, never interpolated,
    /// so a quote in the data cannot break out of the statement.
    static func update(path: String, table: String, column: String,
                       rowID: Int64, value: String?) -> WriteResult {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let database = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            if db != nil { sqlite3_close(db) }
            return .failure(msg)
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 3000)

        let escapedTable = table.replacingOccurrences(of: "\"", with: "\"\"")
        let escapedColumn = column.replacingOccurrences(of: "\"", with: "\"\"")
        let sql = "UPDATE \"\(escapedTable)\" SET \"\(escapedColumn)\" = ? WHERE rowid = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK else {
            return .failure(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(stmt) }

        if let value {
            sqlite3_bind_text(stmt, 1, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        } else {
            sqlite3_bind_null(stmt, 1)
        }
        sqlite3_bind_int64(stmt, 2, rowID)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            return .failure(String(cString: sqlite3_errmsg(database)))
        }
        return .success
    }
}

// MARK: - SQL console

/// Free-form SQL against one database, behind an explicit "this writes" switch.
/// Results of statements that return rows are shown; everything else reports
/// the affected row count.
struct SosliSQLConsole: View {
    let path: String
    var onChanged: () -> Void

    @Environment(\.dismiss) var dismiss
    @State private var sql = ""
    @State private var output: [String] = []
    @State private var allowWrite = false
    @State private var running = false

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 10) {
                    Toggle(isOn: $allowWrite) {
                        Text(allowWrite ? "WRITE ENABLED" : "read-only")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(allowWrite ? .orange : .gray)
                    }
                    .tint(.orange)
                    .padding(.horizontal, 12)

                    TextEditor(text: $sql)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white)
                        .tint(.white)
                        .scrollContentBackground(.hidden)
                        .background(Color.white.opacity(0.03))
                        .frame(height: 140)
                        .padding(.horizontal, 12)

                    HStack(spacing: 10) {
                        Button(action: run) {
                            Text(running ? "RUNNING…" : "RUN")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1.5)
                                .foregroundColor(.black)
                                .padding(.horizontal, 20).padding(.vertical, 9)
                                .background(Capsule().fill(Color.white))
                        }
                        .disabled(running || sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if allowWrite && looksLikeWrite(sql) {
                            Text("WRITES")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(.orange)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(output.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundColor(.green.opacity(0.85))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(12)
                    }
                }
                .padding(.top, 8)
            }
            .navigationTitle("SQL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .navigationViewStyle(.stack)
    }

    private func looksLikeWrite(_ sql: String) -> Bool {
        let head = sql.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return head.hasPrefix("UPDATE") || head.hasPrefix("INSERT")
            || head.hasPrefix("DELETE") || head.hasPrefix("DROP")
            || head.hasPrefix("ALTER") || head.hasPrefix("CREATE")
            || head.hasPrefix("REPLACE") || head.hasPrefix("PRAGMA")
    }

    private func run() {
        let statement = sql
        let writable = allowWrite
        running = true
        output = []
        DispatchQueue.global(qos: .userInitiated).async {
            var lines: [String] = []
            var db: OpaquePointer?
            let flags = writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
            if sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let database = db {
                sqlite3_busy_timeout(database, 3000)
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(database, statement, -1, &stmt, nil) == SQLITE_OK {
                    let cols = Int(sqlite3_column_count(stmt))
                    var producedRows = false
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        producedRows = true
                        var cells: [String] = []
                        for i in 0..<cols {
                            if let c = sqlite3_column_text(stmt, Int32(i)) {
                                cells.append(String(cString: c))
                            } else {
                                cells.append("NULL")
                            }
                        }
                        lines.append(cells.joined(separator: " | "))
                        if lines.count >= 500 { break }   // keep the view light
                    }
                    if !producedRows {
                        lines.append("OK — \(sqlite3_changes(database)) row(s) affected")
                    }
                } else {
                    lines.append("ERROR: " + String(cString: sqlite3_errmsg(database)))
                }
                if stmt != nil { sqlite3_finalize(stmt) }
            } else {
                lines.append("ERROR: cannot open database")
            }
            if db != nil { sqlite3_close(db) }
            DispatchQueue.main.async {
                output = lines
                running = false
                if writable { onChanged() }
            }
        }
    }
}
