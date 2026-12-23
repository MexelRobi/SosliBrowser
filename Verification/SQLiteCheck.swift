import Foundation
import SQLite3
import Darwin

// Verifies the SQLite writer used by SosliSQLiteViewer.update: bound values,
// rowid targeting, NULL handling and failure reporting.
//
// The updater is duplicated here (same SQL, same binding) because the view file
// pulls in SwiftUI and cannot be compiled for the host. The statements are kept
// byte-identical to the view so a drift is visible in review.

enum SQLCheck {
    static var failures = 0
    static func expect(_ condition: Bool, _ label: String) {
        if condition { print("  ok   \(label)") }
        else { print("  FAIL \(label)"); failures += 1 }
    }
}

enum WriteResult {
    case success
    case failure(String)
}

/// Mirrors SosliSQLiteViewer.update exactly.
func update(path: String, table: String, column: String,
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

func makeDatabase(at url: URL) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
          let database = db else { throw NSError(domain: "sqlite", code: 1) }
    defer { sqlite3_close(database) }
    let schema = """
    CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, note TEXT);
    INSERT INTO users (name, note) VALUES ('alice', 'first');
    INSERT INTO users (name, note) VALUES ('bob', NULL);
    INSERT INTO users (name, note) VALUES ('carol', 'third');
    """
    guard sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK else {
        throw NSError(domain: "sqlite", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))])
    }
}

func readValue(path: String, rowID: Int64, column: String) -> String? {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database = db else { return nil }
    defer { sqlite3_close(database) }
    var stmt: OpaquePointer?
    let sql = "SELECT \"\(column)\" FROM users WHERE rowid = ?"
    guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, rowID)
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    if sqlite3_column_type(stmt, 0) == SQLITE_NULL { return nil }
    return sqlite3_column_text(stmt, 0).map { String(cString: $0) }
}

func checkSQLiteEditing() throws {
    print("SQLite editor")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sosli-sql-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let dbURL = root.appendingPathComponent("test.db")
    try makeDatabase(at: dbURL)

    // 1. Plain update by rowid.
    switch update(path: dbURL.path, table: "users", column: "name", rowID: 1, value: "ALICE") {
    case .success: SQLCheck.expect(true, "update rowid 1")
    case .failure(let m): SQLCheck.expect(false, "update rowid 1 (\(m))")
    }
    SQLCheck.expect(readValue(path: dbURL.path, rowID: 1, column: "name") == "ALICE",
                    "rowid 1 now ALICE")

    // 2. Writing NULL round-trips as NULL, not as the string "NULL".
    switch update(path: dbURL.path, table: "users", column: "note", rowID: 1, value: nil) {
    case .success: SQLCheck.expect(true, "update rowid 1 note -> NULL")
    case .failure(let m): SQLCheck.expect(false, "update rowid 1 note -> NULL (\(m))")
    }
    SQLCheck.expect(readValue(path: dbURL.path, rowID: 1, column: "note") == nil,
                    "column is really NULL")

    // 3. Only the targeted row changes.
    SQLCheck.expect(readValue(path: dbURL.path, rowID: 2, column: "name") == "bob",
                    "rowid 2 untouched")
    SQLCheck.expect(readValue(path: dbURL.path, rowID: 3, column: "name") == "carol",
                    "rowid 3 untouched")

    // 4. A quote in the value must not break out of the statement.
    let nasty = "o'brien\"; DROP TABLE users; --"
    switch update(path: dbURL.path, table: "users", column: "name", rowID: 2, value: nasty) {
    case .success: SQLCheck.expect(true, "quote/semicolon value bound safely")
    case .failure(let m): SQLCheck.expect(false, "quote/semicolon value bound safely (\(m))")
    }
    SQLCheck.expect(readValue(path: dbURL.path, rowID: 2, column: "name") == nasty,
                    "injection attempt stored verbatim")
    SQLCheck.expect(readValue(path: dbURL.path, rowID: 3, column: "name") == "carol",
                    "table survived the injection attempt")

    // 5. Unknown column is reported, not silently ignored.
    switch update(path: dbURL.path, table: "users", column: "nope", rowID: 1, value: "x") {
    case .success: SQLCheck.expect(false, "unknown column must fail")
    case .failure: SQLCheck.expect(true, "unknown column reports an error")
    }

    // 6. Unknown table is reported.
    switch update(path: dbURL.path, table: "ghost", column: "name", rowID: 1, value: "x") {
    case .success: SQLCheck.expect(false, "unknown table must fail")
    case .failure: SQLCheck.expect(true, "unknown table reports an error")
    }

    // 7. A rowid that matches nothing is a no-op, not an error.
    switch update(path: dbURL.path, table: "users", column: "name", rowID: 999, value: "ghost") {
    case .success: SQLCheck.expect(true, "missing rowid is a harmless no-op")
    case .failure(let m): SQLCheck.expect(false, "missing rowid is a harmless no-op (\(m))")
    }

    // 8. Read-only database surfaces a real failure instead of pretending.
    let roURL = root.appendingPathComponent("ro.db")
    try makeDatabase(at: roURL)
    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: roURL.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: roURL.path) }
    switch update(path: roURL.path, table: "users", column: "name", rowID: 1, value: "x") {
    case .success:
        // Root can write regardless of mode bits; only assert when not root.
        if getuid() == 0 {
            print("  skip read-only write check (running as root)")
        } else {
            SQLCheck.expect(false, "0444 database must reject the write")
        }
    case .failure:
        SQLCheck.expect(true, "0444 database reports a write failure")
    }

    // 9. WAL mode still works: a write inside WAL lands in the journal and is
    //    visible to a read-only connection, which is what the viewer relies on.
    var db: OpaquePointer?
    if sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let database = db {
        sqlite3_exec(database, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_close(database)
    }
    _ = update(path: dbURL.path, table: "users", column: "note", rowID: 3, value: "wal-written")
    SQLCheck.expect(readValue(path: dbURL.path, rowID: 3, column: "note") == "wal-written",
                    "write is visible with WAL journaling active")
}

// Entry point at top level: `import SQLite3` pulls in C headers that make
// Swift treat an `@main` type as mixed top-level code, so run directly here.
do {
    try checkSQLiteEditing()
} catch {
    print("  FAIL threw: \(error)")
    SQLCheck.failures += 1
}
print(SQLCheck.failures == 0 ? "\nALL SQLITE CHECKS PASSED"
                             : "\n\(SQLCheck.failures) CHECK(S) FAILED")
exit(SQLCheck.failures == 0 ? 0 : 1)
