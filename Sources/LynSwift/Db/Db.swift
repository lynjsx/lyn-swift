import Foundation
#if canImport(Darwin)
import SQLite3
#else
import CLynSQLite
#endif

/// Supported SQL dialects for identifier quoting and DDL/UPSERT generation.
public enum SqlDialect: String, Sendable {
    case sqlite, postgres, mysql, sqlsrv
}

/// Recorded SQL query entry for Lyn Studio Request & SQL Profiler.
public struct SqlQueryLog: Sendable {
    public let sql: String
    public let bindings: [LynValue]
    public let durationMs: Double
    public let rowCount: Int
    /// The connection's name
    public let connection: String
    /// When it began, in seconds since 1970
    public let time: Double

    public init(sql: String, bindings: [LynValue], durationMs: Double, rowCount: Int, connection: String = "default", time: Double = Date().timeIntervalSince1970) {
        self.sql = sql
        self.bindings = bindings
        self.durationMs = durationMs
        self.rowCount = rowCount
        self.connection = connection
        self.time = time
    }
}

/// A file, whatever its name is by now.
private struct FileIdentity: Equatable {
    let device: Int64, number: UInt64, isEmpty: Bool
    init?(_ path: String) {
        var s = stat()
        guard stat(path, &s) == 0 else { return nil }
        device = Int64(s.st_dev)
        number = UInt64(s.st_ino)
        isEmpty = s.st_size == 0
    }
    static func == (a: Self, b: Self) -> Bool { a.device == b.device && a.number == b.number }
}

/// Thread-safe SQLite3 database connection with WAL mode, prepared statements,
/// H-22 identifier quoting & binding safety, nested SAVEPOINT transactions, `afterCommit()`,
/// and Live read/write hooks.
public final class DbConnection: @unchecked Sendable {
    public let name: String
    public let path: String
    public let dialect: SqlDialect
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var txDepth: Int = 0
    private var savepointCounter: Int = 0
    private var afterCommitHooks: [@Sendable () -> Void] = []
    /// What waits for the end of a transaction, however it ends
    private var endHooks: [@Sendable () -> Void] = []
    /// The file that is open, by its device and number: another one can take its name
    private var file: FileIdentity?

    public init(name: String = "default", path: String, dialect: SqlDialect = .sqlite, wal: Bool = true) throws {
        self.name = name
        self.path = path
        self.dialect = dialect
        if path != ":memory:" {
            let dir = (path as NSString).deletingLastPathComponent
            if !dir.isEmpty {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
        }
        self.wal = wal
        try open()
    }

    private let wal: Bool

    private func open() throws {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = db else {
            let err = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open failed"
            if let db { sqlite3_close(db) }
            throw LynFrameworkError("Failed to open SQLite database '\(path)': \(err)")
        }
        self.handle = opened
        file = path == ":memory:" ? nil : FileIdentity(path)
        try executeRaw("PRAGMA foreign_keys = ON;")
        try executeRaw("PRAGMA busy_timeout = 5000;")
        if wal && path != ":memory:" {
            _ = try? executeRaw("PRAGMA journal_mode = WAL;")
        }
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        if let h = handle {
            sqlite3_close_v2(h)
            handle = nil
        }
    }

    /// Runs statements on the connection. Inside a transaction that SQLite itself has rolled back (`INSERT OR ROLLBACK`, a
    /// full disk) nothing more runs: it would be written at once, outside of any.
    private func statements<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        defer { runEndHooks() }
        lock.lock(); defer { lock.unlock() }
        try openIfReplaced()
        guard let h = handle else { throw LynFrameworkError("Database connection closed") }
        if txDepth > 0 && sqlite3_get_autocommit(h) != 0 { throw Self.hasEnded }
        return try body(h)
    }

    private static let hasEnded = LynFrameworkError("SQLite has ended this transaction because of an earlier error: nothing more is written in it")

    /// Opens the database's file anew when it was replaced (a backup put back). SQLite doesn't always say so: on Linux it goes
    /// on in the file that was removed, where what is written is lost. (An empty one is still being copied.)
    private func openIfReplaced() throws {
        guard let file, let old = handle, txDepth == 0, sqlite3_get_autocommit(old) != 0, let now = FileIdentity(path), now != file, !now.isEmpty else { return }
        do { try open() } catch {
            if let handle, handle != old { sqlite3_close_v2(handle) }
            handle = old; self.file = file // the next statement tries again
            throw error
        }
        sqlite3_close_v2(old)
    }

    private static func failure(_ what: String, _ h: OpaquePointer, _ sql: String? = nil) -> LynFrameworkError {
        LynFrameworkError("\(what.isEmpty ? "" : what + ": ")\(String(cString: sqlite3_errmsg(h)))\(sql.map { " [SQL: \($0)]" } ?? "")", sqlite: sqlite3_extended_errcode(h))
    }

    private static let isOver: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { ContinuousClock.now > $0!.assumingMemoryBound(to: ContinuousClock.Instant.self).pointee ? 1 : 0 }

    /// Stops what `body` runs on this connection when it takes longer: a query without an end would keep every request waiting.
    func within<T>(seconds: Double, _ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try openIfReplaced()
        guard let h = handle else { return try body() }
        var end = ContinuousClock.now + .seconds(seconds)
        return try withUnsafeMutablePointer(to: &end) { end in
            sqlite3_progress_handler(h, 10_000, Self.isOver, end)
            defer { if let handle { sqlite3_progress_handler(handle, 0, nil, nil) } }
            do { return try body() } catch let e as LynFrameworkError where e.sqliteCode.map({ $0 & 0xff }) == SQLITE_INTERRUPT {
                throw LynFrameworkError("Stopped: it took longer than \(seconds.formatted()) seconds")
            }
        }
    }

    /// Runs SQL that somebody typed, and says how many rows it changed. It is stopped when it takes longer, and a transaction
    /// that it leaves open is rolled back: what the app writes next would be part of it, and never be stored.
    func executeTyped(_ sql: String, seconds: Double) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let wasOpen = isInOwnTransaction // (somebody else's, who ends it)
        func leftOpen() -> Bool { !wasOpen && rollBackWhatIsOpen() }
        let affected: Int
        do { affected = try within(seconds: seconds) { try execute(sql) } } catch { _ = leftOpen(); throw error }
        if leftOpen() { throw RpcError("This began a transaction and didn't end it, so what it did since then was rolled back", status: 422) }
        return affected
    }

    private func executeRaw(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let h = handle else { throw LynFrameworkError("Database connection closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(h, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(h))
            if let errMsg { sqlite3_free(errMsg) }
            throw LynFrameworkError("SQLite error: \(msg)", sqlite: sqlite3_extended_errcode(h))
        }
    }

    public func query(_ sql: String, _ bindings: [LynValue] = []) throws -> [[String: LynValue]] {
        try Db.checkBindings(bindings)
        return try statements { try query(sql, bindings, $0) }
    }

    private func query(_ sql: String, _ bindings: [LynValue], _ h: OpaquePointer) throws -> [[String: LynValue]] {
        let start = Date()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else {
            throw Self.failure("SQL prepare failed", h, sql)
        }
        defer { sqlite3_finalize(prepared) }
        try bindAll(stmt: prepared, bindings: bindings)

        var rows: [[String: LynValue]] = []
        let colCount = sqlite3_column_count(prepared)
        let colNames: [String] = (0..<colCount).map { i in
            sqlite3_column_name(prepared, i).map { String(cString: $0) } ?? "col_\(i)"
        }

        while true {
            let step = sqlite3_step(prepared)
            if step == SQLITE_ROW {
                var row: [String: LynValue] = [:]
                for i in 0..<colCount {
                    row[colNames[Int(i)]] = readColumn(stmt: prepared, index: i)
                }
                rows.append(row)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw Self.failure("SQL step failed", h)
            }
        }
        let ms = Date().timeIntervalSince(start) * 1000.0
        Db.recordQueryLog(SqlQueryLog(sql: sql, bindings: bindings, durationMs: ms, rowCount: rows.count, connection: name, time: start.timeIntervalSince1970))
        return rows
    }

    /// Runs `body` while no other thread uses this connection.
    func exclusively<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    /// The rows of a query with their columns in order, for tools that show them: the first `keep`, and how many there are.
    /// Binary values are a text that says so, and whole numbers past 2^53 are texts.
    func list(_ sql: String, _ bindings: [LynValue] = [], keep: Int) throws -> Listing {
        try Db.checkBindings(bindings)
        return try statements { try list(sql, bindings, keep: keep, $0) }
    }

    private func list(_ sql: String, _ bindings: [LynValue], keep: Int, _ h: OpaquePointer) throws -> Listing {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else { throw Self.failure("", h) }
        defer { sqlite3_finalize(prepared) }
        try bindAll(stmt: prepared, bindings: bindings)
        let names: [String] = (0..<sqlite3_column_count(prepared)).map { sqlite3_column_name(prepared, $0).map { String(cString: $0) } ?? "" }
        var rows: [LynValue] = [], count = 0
        while true {
            let step = sqlite3_step(prepared)
            if step == SQLITE_DONE { return Listing(columns: names, rows: rows, count: count) }
            guard step == SQLITE_ROW else { throw Self.failure("", h) }
            count += 1
            if count > keep { continue }
            var row = OrderedMap()
            for (i, name) in names.enumerated() { row[name] = shown(prepared, Int32(i)) }
            rows.append(.object(row))
        }
    }

    private func shown(_ stmt: OpaquePointer, _ index: Int32) -> LynValue {
        let type = sqlite3_column_type(stmt, index)
        guard type == SQLITE_TEXT || type == SQLITE_BLOB else { return readColumn(stmt: stmt, index: index).pageSafe }
        let bytes = sqlite3_column_blob(stmt, index).map { UnsafeRawBufferPointer(start: $0, count: Int(sqlite3_column_bytes(stmt, index))) }.map { Data($0) } ?? Data()
        if type == SQLITE_TEXT, let text = String(data: bytes, encoding: .utf8) { return .string(text) }
        let size = String(String(bytes.count).reversed().enumerated().flatMap { $0.offset > 0 && $0.offset % 3 == 0 ? [",", $0.element] : [$0.element] }.reversed())
        return .string("binary, \(size) bytes: 0x\(LynCrypto.hexEncode(bytes.prefix(32)))\(bytes.count > 32 ? "..." : "")")
    }

    @discardableResult
    public func execute(_ sql: String, _ bindings: [LynValue] = []) throws -> Int {
        try Db.checkBindings(bindings)
        return try statements { try execute(sql, bindings, $0) }
    }

    private func execute(_ sql: String, _ bindings: [LynValue], _ h: OpaquePointer) throws -> Int {
        let start = Date()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else {
            throw Self.failure("SQL prepare failed", h, sql)
        }
        defer { sqlite3_finalize(prepared) }
        try bindAll(stmt: prepared, bindings: bindings)

        let step = sqlite3_step(prepared)
        if step != SQLITE_DONE && step != SQLITE_ROW {
            throw Self.failure("SQL execute failed", h)
        }
        let changes = Int(sqlite3_changes(h))
        let ms = Date().timeIntervalSince(start) * 1000.0
        Db.recordQueryLog(SqlQueryLog(sql: sql, bindings: bindings, durationMs: ms, rowCount: changes, connection: name, time: start.timeIntervalSince1970))
        return changes
    }

    /// Runs all statements of a script. SQLite finds where each ends: a `;` can be in a text, a comment or a trigger.
    public func executeScript(_ sql: String) throws {
        try statements { try executeScript(sql, $0) }
    }

    private func executeScript(_ sql: String, _ h: OpaquePointer) throws {
        try sql.withCString { start in
            var rest: UnsafePointer<CChar>? = start
            while let at = rest, at.pointee != 0 {
                var stmt: OpaquePointer?
                var tail: UnsafePointer<CChar>?
                let rc = sqlite3_prepare_v2(h, at, -1, &stmt, &tail)
                let text = tail.map { String(decoding: UnsafeRawBufferPointer(start: at, count: $0 - at), as: UTF8.self) } ?? String(cString: at)
                func failed() -> LynFrameworkError { Self.failure("SQL failed", h, String(String(cString: at).trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))) }
                guard rc == SQLITE_OK else { throw failed() }
                rest = tail
                guard let prepared = stmt else { continue } // (only comments, or nothing)
                defer { sqlite3_finalize(prepared) }
                let begun = Date()
                var step = sqlite3_step(prepared)
                while step == SQLITE_ROW { step = sqlite3_step(prepared) }
                guard step == SQLITE_DONE else { throw failed() }
                if txDepth > 0 && sqlite3_get_autocommit(h) != 0 { throw LynFrameworkError("This script ends the transaction that it runs in: leave out its COMMIT or ROLLBACK [SQL: \(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))]") }
                Db.recordQueryLog(SqlQueryLog(sql: text, bindings: [], durationMs: Date().timeIntervalSince(begun) * 1000, rowCount: 0, connection: name, time: begun.timeIntervalSince1970))
            }
        }
    }

    /// The new row's id, or 0 when the table took none (`INSERT OR IGNORE`, a trigger with `RAISE(IGNORE)`).
    public func insertGetId(_ sql: String, _ bindings: [LynValue] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        guard try execute(sql, bindings) > 0, let h = handle else { return 0 }
        return Int(sqlite3_last_insert_rowid(h))
    }

    public func inTransaction() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return txDepth > 0
    }

    public func afterCommit(_ callback: @escaping @Sendable () -> Void) {
        lock.lock()
        let inTx = txDepth > 0
        if inTx { afterCommitHooks.append(callback) }
        lock.unlock()
        if !inTx { callback() }
    }

    /// Calls it when no transaction is open on this connection: now, or at the end of the one that is, however it ends.
    func whenFree(_ callback: @escaping @Sendable () -> Void) {
        lock.lock()
        let isFree = txDepth == 0 && handle.map { sqlite3_get_autocommit($0) != 0 } ?? true
        if !isFree { endHooks.append(callback) }
        lock.unlock()
        if isFree { callback() }
    }

    private func runEndHooks() {
        lock.lock()
        var hooks: [@Sendable () -> Void] = []
        if !endHooks.isEmpty, txDepth == 0, handle.map({ sqlite3_get_autocommit($0) != 0 }) ?? true { swap(&hooks, &endHooks) }
        lock.unlock()
        for hook in hooks { hook() }
    }

    /// Transaction with `BEGIN IMMEDIATE`, nested `SAVEPOINT lyn_sp_N`, retry on SQLITE_BUSY/LOCKED, and `afterCommit` promotion.
    /// The connection is this thread's until it ends: what another request writes waits, and is never part of it.
    public func transaction<T>(immediate: Bool = true, attempts: Int = 3, _ body: () throws -> T) throws -> T {
        let maxAttempts = max(1, attempts)
        defer { runEndHooks() }
        for attempt in 1...maxAttempts {
            do {
                let (result, hooks) = try runTransactionOnce(immediate: immediate, body)
                for hook in hooks { hook() }
                return result
            } catch {
                // (what SQLite says, not a text: the app's own "This account is locked" isn't one to try again)
                let code = ((error as? LynFrameworkError)?.sqliteCode ?? 0) & 0xff
                let retryable = code == SQLITE_BUSY || code == SQLITE_LOCKED
                if !retryable || attempt == maxAttempts || inTransaction() { throw error }
                Thread.sleep(forTimeInterval: Double(attempt) * 0.02)
            }
        }
        throw LynFrameworkError("Transaction failed")
    }

    private func runTransactionOnce<T>(immediate: Bool, _ body: () throws -> T) throws -> (T, [@Sendable () -> Void]) {
        lock.lock()
        defer { lock.unlock() }
        let savepoint: String?
        if txDepth == 0 {
            savepoint = nil
            let begin = immediate ? "BEGIN IMMEDIATE" : "BEGIN"
            try openIfReplaced()
            try executeRaw(begin)
        } else {
            if let handle, sqlite3_get_autocommit(handle) != 0 { throw Self.hasEnded } // (a savepoint would begin a transaction of its own)
            savepointCounter += 1
            savepoint = "lyn_sp_\(savepointCounter)"
            try executeRaw("SAVEPOINT \(savepoint!)")
        }
        txDepth += 1
        let hookMark = afterCommitHooks.count
        do {
            let result = try body()
            if let savepoint {
                try executeRaw("RELEASE SAVEPOINT \(savepoint)")
                txDepth -= 1
                return (result, [])
            }
            try executeRaw("COMMIT")
            txDepth -= 1
            let hooks = afterCommitHooks
            afterCommitHooks.removeAll()
            return (result, hooks)
        } catch {
            txDepth -= 1
            afterCommitHooks.removeSubrange(min(hookMark, afterCommitHooks.count)...)
            if let savepoint {
                _ = try? executeRaw("ROLLBACK TO SAVEPOINT \(savepoint)")
                _ = try? executeRaw("RELEASE SAVEPOINT \(savepoint)")
            } else {
                _ = try? executeRaw("ROLLBACK")
            }
            throw error
        }
    }

    private func bindAll(stmt: OpaquePointer, bindings: [LynValue]) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, val) in bindings.enumerated() {
            let param = Int32(idx + 1)
            switch val {
            case .null:
                sqlite3_bind_null(stmt, param)
            case .bool(let b):
                sqlite3_bind_int64(stmt, param, b ? 1 : 0)
            case .int(let i):
                sqlite3_bind_int64(stmt, param, i)
            case .double(let d):
                sqlite3_bind_double(stmt, param, d)
            case .string(let s):
                sqlite3_bind_text(stmt, param, s, Int32(s.utf8.count), transient) // (a text can hold a NUL)
            case .array, .object:
                throw LynFrameworkError("SQL bindings cannot contain raw array/object values (encode JSON explicitly)")
            }
        }
    }

    private func readColumn(stmt: OpaquePointer, index: Int32) -> LynValue {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_NULL:
            return .null
        case SQLITE_INTEGER:
            return .int(sqlite3_column_int64(stmt, index))
        case SQLITE_FLOAT:
            return .double(sqlite3_column_double(stmt, index))
        case SQLITE_TEXT:
            guard let text = sqlite3_column_text(stmt, index) else { return .string("") }
            return .string(String(decoding: UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(stmt, index))), as: UTF8.self))
        case SQLITE_BLOB:
            let len = Int(sqlite3_column_bytes(stmt, index))
            if let ptr = sqlite3_column_blob(stmt, index), len > 0 {
                return .string(Data(bytes: ptr, count: len).base64EncodedString())
            }
            return .string("")
        default:
            return .null
        }
    }

    public static func isValidIdent(_ s: String) -> Bool {
        Db.isValidIdentSegment(s)
    }

    /// The names of the tables; none when the database can't be read (`tableNames()` throws then).
    public func tables() -> [String] { (try? tableNames()) ?? [] }

    func tableNames() throws -> [String] {
        try query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name").compactMap { $0["name"]?.stringValue }
    }

    func hasTable(_ name: String) throws -> Bool { try !query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [.string(name)]).isEmpty }

    /// Whether somebody began a transaction with BEGIN, not with `transaction(_:)`.
    var isInOwnTransaction: Bool {
        lock.lock(); defer { lock.unlock() }
        return handle.map { txDepth == 0 && sqlite3_get_autocommit($0) == 0 } ?? false
    }

    /// Rolls back what somebody began with BEGIN and left open: what comes next must not be part of it. False when there is
    /// nothing.
    @discardableResult
    func rollBackWhatIsOpen() -> Bool {
        defer { runEndHooks() }
        lock.lock(); defer { lock.unlock() }
        guard isInOwnTransaction else { return false }
        return (try? executeRaw("ROLLBACK")) != nil
    }

    public func columns(of table: String) throws -> [[String: LynValue]] {
        let quoted = try Db.quoteIdentifier(table, dialect: dialect)
        return try query("PRAGMA table_info(\(quoted))")
    }
}

/// Global Database Facade with named connections, multi-dialect identifier quoting (H-22),
/// query logging (for Lyn Studio Profiler), and Live table read/write notifications.
public enum Db {
    private struct Store {
        var connections: [String: DbConnection] = [:]
        var lazyFactories: [String: @Sendable () throws -> DbConnection] = [:]
        /// In the order the app registered them
        var names: [String] = []
        /// What kind of database each is, from its address
        var drivers: [String: String] = [:]
        mutating func note(_ name: String, _ dsn: String) {
            if !names.contains(name) { names.append(name) }
            drivers[name] = dsn.firstMatch(of: /^([A-Za-z][A-Za-z0-9+]+):/).map { $0.1.lowercased() } ?? "sqlite"
        }
    }

    private static let store = Locked(Store())
    /// Held while a registered database is opened, so that two first queries at once open it once
    private static let opening = NSRecursiveLock()
    private static let queryListener = PerRequest<(@Sendable (SqlQueryLog) -> Void)?>(nil)

    public static func reset() {
        store.withLock { st in
            for c in st.connections.values { c.close() }
            st = Store()
        }
        queryListener.clear()
    }

    @discardableResult
    public static func connect(_ dsn: String, name: String = "default", wal: Bool = true) throws -> DbConnection {
        let conn = try DbConnection(name: name, path: sqlitePath(dsn), dialect: .sqlite, wal: wal)
        store.withLock { st in
            st.connections[name]?.close()
            st.connections[name] = conn
            st.note(name, dsn)
        }
        return conn
    }

    public static func register(name: String = "default", dsn: String, wal: Bool = true) {
        store.withLock { st in
            st.lazyFactories[name] = { try DbConnection(name: name, path: sqlitePath(dsn), wal: wal) }
            st.note(name, dsn)
        }
    }

    /// `sqlite:app.sqlite` and `app.sqlite` are files. Another database's address isn't: SQLite would make a file of that name.
    private static func sqlitePath(_ dsn: String) throws -> String {
        if dsn.hasPrefix("sqlite:") { return String(dsn.dropFirst(7)) }
        if let kind = dsn.firstMatch(of: /^([A-Za-z][A-Za-z0-9+]+):/) { throw LynFrameworkError("Lyn Swift works with SQLite, and this database is \(kind.1): use sqlite:database/app.sqlite") }
        return dsn
    }

    /// The names of the connections: the default one first, then as the app registered them. Nothing is opened for it.
    static func connectionNames() -> [String] {
        let all = store.withLock { $0.names }
        return all.filter { $0 == "default" } + all.filter { $0 != "default" }
    }

    /// The kind of database of a connection, from the settings.
    static func driver(of name: String) -> String? { store.withLock { $0.drivers[name] } }

    /// The connections that are open now.
    static func opened() -> [DbConnection] { store.withLock { Array($0.connections.values) } }

    public static func isConnected(_ name: String = "default") -> Bool {
        store.withLock { $0.connections[name] != nil || $0.lazyFactories[name] != nil }
    }

    public static func connection(_ name: String = "default") throws -> DbConnection {
        if let existing = store.withLock({ $0.connections[name] }) {
            return existing
        }
        opening.lock(); defer { opening.unlock() }
        if let existing = store.withLock({ $0.connections[name] }) { return existing }
        if let factory = store.withLock({ $0.lazyFactories[name] }) {
            let conn = try factory()
            store.withLock { $0.connections[name] = conn }
            return conn
        }
        throw LynFrameworkError("Database connection '\(name)' is not configured")
    }

    public static func setQueryListener(_ listener: (@Sendable (SqlQueryLog) -> Void)?) {
        queryListener.current = listener
    }

    public static func recordQueryLog(_ log: SqlQueryLog) {
        queryListener.current?(log)
    }

    public static func table(_ tableName: String, connection name: String = "default") -> QueryBuilder {
        QueryBuilder(table: tableName, connectionName: name)
    }

    public static func query(_ sql: String, _ bindings: [LynValue] = [], connection name: String = "default") throws -> [[String: LynValue]] {
        Live.noteTables(in: sql)
        return try connection(name).query(sql, bindings)
    }

    public static func select(_ sql: String, bindings: [LynValue] = [], connection name: String = "default") throws -> [[String: LynValue]] {
        Live.noteTables(in: sql)
        return try connection(name).query(sql, bindings)
    }

    @discardableResult
    public static func execute(_ sql: String, _ bindings: [LynValue] = [], connection name: String = "default") throws -> Int {
        try connection(name).execute(sql, bindings)
    }

    @discardableResult
    public static func execute(_ sql: String, bindings: [LynValue], connection name: String = "default") throws -> Int {
        try connection(name).execute(sql, bindings)
    }

    public static func insertGetId(_ sql: String, _ bindings: [LynValue] = [], connection name: String = "default") throws -> Int {
        try connection(name).insertGetId(sql, bindings)
    }

    public static func transaction<T>(immediate: Bool = true, attempts: Int = 3, connection name: String = "default", _ body: () throws -> T) throws -> T {
        try connection(name).transaction(immediate: immediate, attempts: attempts, body)
    }

    public static func afterCommit(connection name: String = "default", _ callback: @escaping @Sendable () -> Void) {
        if let conn = try? connection(name) {
            conn.afterCommit(callback)
        } else {
            callback()
        }
    }

    /// Strict SQL identifier quoting (H-22): only allows `*`, `ident`, `table.col`, `table.*` matching `^[A-Za-z_][A-Za-z0-9_]*$`.
    public static func quoteIdentifier(_ ident: String, dialect: SqlDialect = .sqlite) throws -> String {
        if ident == "*" { return "*" }
        if Response.containsCrLfNul(ident) {
            throw LynFrameworkError("Invalid SQL identifier '\(ident)'")
        }
        let parts = ident.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 1 || parts.count == 2 else {
            throw LynFrameworkError("Invalid SQL identifier '\(ident)'")
        }
        var quoted: [String] = []
        for (idx, part) in parts.enumerated() {
            if idx == 1 && part == "*" {
                quoted.append("*")
                continue
            }
            guard isValidIdentSegment(part) else {
                throw LynFrameworkError("Invalid SQL identifier segment '\(part)'")
            }
            switch dialect {
            case .mysql: quoted.append("`\(part)`")
            case .sqlsrv: quoted.append("[\(part)]")
            case .sqlite, .postgres: quoted.append("\"\(part)\"")
            }
        }
        return quoted.joined(separator: ".")
    }

    public static func isValidIdentSegment(_ s: String) -> Bool {
        func isLetter(_ c: UInt8) -> Bool { (0x61...0x7A).contains(c) || (0x41...0x5A).contains(c) || c == 0x5F }
        guard let first = s.utf8.first, isLetter(first) else { return false }
        return s.utf8.allSatisfy { isLetter($0) || (0x30...0x39).contains($0) }
    }

    public static func checkBindings(_ bindings: [LynValue]) throws {
        for b in bindings {
            switch b {
            case .array, .object:
                throw LynFrameworkError("SQL bindings must be scalar values (H-22)")
            default:
                break
            }
        }
    }
}

/// A value a column can be compared with.
public protocol LynScalar { var lynScalar: LynValue { get } }
extension String: LynScalar { public var lynScalar: LynValue { .string(self) } }
extension Substring: LynScalar { public var lynScalar: LynValue { .string(String(self)) } }
extension Int: LynScalar { public var lynScalar: LynValue { .int(Int64(self)) } }
extension Int64: LynScalar { public var lynScalar: LynValue { .int(self) } }
extension Int32: LynScalar { public var lynScalar: LynValue { .int(Int64(self)) } }
extension Double: LynScalar { public var lynScalar: LynValue { .double(self) } }
extension Bool: LynScalar { public var lynScalar: LynValue { .bool(self) } }

/// Global helper matching `phpeir`'s `db('table')`.
public func db(_ table: String) -> QueryBuilder {
    Db.table(table)
}

// MARK: - Hardened Fluent Query Builder

public final class QueryBuilder: @unchecked Sendable {
    private static let allowedOperators: Set<String> = ["=", "!=", "<>", "<", "<=", ">", ">=", "LIKE", "NOT LIKE", "ILIKE", "NOT ILIKE"]
    private static let allowedJoins: Set<String> = ["INNER", "LEFT", "RIGHT", "CROSS"]

    public let tableName: String
    public let connectionName: String
    private var selectCols: [String] = ["*"]
    private var isDistinct: Bool = false
    private var wheres: [(conj: String, sql: String, bindings: [LynValue], rowIdHint: String?)] = []
    private var joins: [(type: String, table: String, first: String, op: String, second: String)] = []
    private var groupCols: [String] = []
    private var orders: [(col: String, dir: String)] = []
    private var limitVal: Int?
    private var offsetVal: Int?
    private var lockClause: String?

    public init(table: String, connectionName: String = "default") {
        self.tableName = table
        self.connectionName = connectionName
    }

    @discardableResult
    public func select(_ columns: String...) -> QueryBuilder {
        if !columns.isEmpty { selectCols = columns }
        return self
    }

    @discardableResult
    public func distinct() -> QueryBuilder {
        isDistinct = true
        return self
    }

    /// What can't be part of the query, which then fails: a filter left out would read, change or delete other rows.
    private var failure: LynFrameworkError?
    private func fail(_ message: String) -> QueryBuilder {
        if failure == nil { failure = LynFrameworkError(message) }
        return self
    }

    /// `column = value`, for any value, whatever it says: an operator is the three-argument form's. nil is NULL.
    @discardableResult
    public func `where`<T: LynScalar>(_ column: String, _ value: T?) -> QueryBuilder {
        addWhere(conj: "AND", column: column, op: "=", value: value?.lynScalar ?? .null)
    }

    @discardableResult
    public func `where`(_ column: String, _ value: LynValue) -> QueryBuilder {
        return addWhere(conj: "AND", column: column, op: "=", value: value)
    }

    @discardableResult
    public func `where`<T: LynScalar>(_ column: String, _ op: String, _ value: T?) -> QueryBuilder {
        addWhere(conj: "AND", column: column, op: op, value: value?.lynScalar ?? .null)
    }

    @discardableResult
    public func `where`(_ column: String, _ op: String, _ value: LynValue) -> QueryBuilder {
        return addWhere(conj: "AND", column: column, op: op, value: value)
    }

    @discardableResult
    public func orWhere<T: LynScalar>(_ column: String, _ op: String, _ value: T?) -> QueryBuilder {
        addWhere(conj: "OR", column: column, op: op, value: value?.lynScalar ?? .null)
    }

    @discardableResult
    public func orWhere(_ column: String, _ op: String, _ value: LynValue) -> QueryBuilder {
        return addWhere(conj: "OR", column: column, op: op, value: value)
    }

    private func addWhere(conj: String, column: String, op: String, value: LynValue) -> QueryBuilder {
        let upperOp = op.trimmingCharacters(in: .whitespaces).uppercased()
        guard Self.allowedOperators.contains(upperOp) else {
            return fail("'\(op)' isn't an operator: \(Self.allowedOperators.sorted().joined(separator: " "))")
        }
        guard let qCol = try? Db.quoteIdentifier(column) else {
            return fail("'\(column)' isn't a column's name")
        }
        if value.isNull {
            // (nothing is less than NULL, or like it)
            let nullSql = upperOp == "=" ? "\(qCol) IS NULL" : ["!=", "<>"].contains(upperOp) ? "\(qCol) IS NOT NULL" : "1 = 0"
            wheres.append((conj, nullSql, [], nil))
        } else {
            let rowHint = (column == "id" && upperOp == "=") ? value.coercedString : nil
            wheres.append((conj, "\(qCol) \(upperOp) ?", [value], rowHint))
        }
        return self
    }

    /// The column's text, in small letters and without spaces around it, is one of these.
    func whereSmall(_ column: String, in values: [String]) -> QueryBuilder {
        guard let name = try? Db.quoteIdentifier(column) else { return fail("'\(column)' isn't a column's name") }
        wheres.append(("AND", "LOWER(TRIM(\(name))) IN (\(values.map { _ in "?" }.joined(separator: ", ")))", values.map { .string($0) }, nil))
        return self
    }

    @discardableResult
    public func whereIn(_ column: String, _ values: [LynValue]) -> QueryBuilder {
        guard let qCol = try? Db.quoteIdentifier(column) else { return fail("'\(column)' isn't a column's name") }
        if values.isEmpty {
            wheres.append(("AND", "1 = 0", [], nil))
            return self
        }
        let placeholders = Array(repeating: "?", count: values.count).joined(separator: ", ")
        wheres.append(("AND", "\(qCol) IN (\(placeholders))", values, nil))
        return self
    }

    @discardableResult
    public func whereNotIn(_ column: String, _ values: [LynValue]) -> QueryBuilder {
        guard let qCol = try? Db.quoteIdentifier(column) else { return fail("'\(column)' isn't a column's name") }
        if values.isEmpty {
            wheres.append(("AND", "1 = 1", [], nil))
            return self
        }
        let placeholders = Array(repeating: "?", count: values.count).joined(separator: ", ")
        wheres.append(("AND", "\(qCol) NOT IN (\(placeholders))", values, nil))
        return self
    }

    @discardableResult
    public func whereNull(_ column: String) -> QueryBuilder {
        guard let qCol = try? Db.quoteIdentifier(column) else { return fail("'\(column)' isn't a column's name") }
        wheres.append(("AND", "\(qCol) IS NULL", [], nil))
        return self
    }

    @discardableResult
    public func whereNotNull(_ column: String) -> QueryBuilder {
        guard let qCol = try? Db.quoteIdentifier(column) else { return fail("'\(column)' isn't a column's name") }
        wheres.append(("AND", "\(qCol) IS NOT NULL", [], nil))
        return self
    }

    @discardableResult
    public func join(_ table: String, _ first: String, _ op: String, _ second: String, type: String = "INNER") -> QueryBuilder {
        let t = type.uppercased()
        guard Self.allowedJoins.contains(t), Self.allowedOperators.contains(op.uppercased()) else { return fail("Can't join with '\(type)' and '\(op)'") }
        joins.append((t, table, first, op.uppercased(), second))
        return self
    }

    @discardableResult
    public func leftJoin(_ table: String, _ first: String, _ op: String, _ second: String) -> QueryBuilder {
        join(table, first, op, second, type: "LEFT")
    }

    @discardableResult
    public func groupBy(_ columns: String...) -> QueryBuilder {
        groupCols.append(contentsOf: columns)
        return self
    }

    @discardableResult
    public func orderBy(_ column: String, _ direction: String = "ASC") -> QueryBuilder {
        let dir = direction.trimmingCharacters(in: .whitespaces).uppercased() == "DESC" ? "DESC" : "ASC"
        orders.append((column, dir))
        return self
    }

    @discardableResult
    public func limit(_ n: Int) -> QueryBuilder {
        limitVal = Swift.max(0, n)
        return self
    }

    @discardableResult
    public func offset(_ n: Int) -> QueryBuilder {
        offsetVal = Swift.max(0, n)
        return self
    }

    @discardableResult
    public func lockForUpdate() -> QueryBuilder {
        lockClause = "FOR UPDATE"
        return self
    }

    @discardableResult
    public func sharedLock() -> QueryBuilder {
        lockClause = "FOR SHARE"
        return self
    }

    /// Conditions in parentheses: `.where("shop_id", id).where { $0.where("status", "open").orWhere("owner_id", "=", me) }`
    @discardableResult
    public func `where`(_ group: (QueryBuilder) -> Void) -> QueryBuilder { addGroup("AND", group) }

    @discardableResult
    public func orWhere(_ group: (QueryBuilder) -> Void) -> QueryBuilder { addGroup("OR", group) }

    private func addGroup(_ conj: String, _ group: (QueryBuilder) -> Void) -> QueryBuilder {
        let inner = QueryBuilder(table: tableName, connectionName: connectionName)
        group(inner)
        if let problem = inner.failure { return fail(problem.message) }
        // An empty one would filter nothing, and a delete would take every row
        guard !inner.wheres.isEmpty else { return fail("where { } has no condition in it") }
        let sql = inner.wheres.enumerated().map { $0 == 0 ? $1.sql : "\($1.conj) \($1.sql)" }.joined(separator: " ")
        wheres.append((conj, "(\(sql))", inner.wheres.flatMap { $0.bindings }, nil))
        return self
    }

    /// The ids a query is about, when it can't be about other rows.
    private var rowHints: [String] {
        wheres.contains { $0.conj == "OR" } ? [] : wheres.compactMap(\.rowIdHint)
    }

    private func buildWhereSql() throws -> (String, [LynValue]) {
        if let failure { throw failure }
        guard !wheres.isEmpty else { return ("", []) }
        var sql = " WHERE "
        var binds: [LynValue] = []
        for (idx, w) in wheres.enumerated() {
            if idx > 0 { sql += " \(w.conj) " }
            sql += w.sql
            binds.append(contentsOf: w.bindings)
        }
        return (sql, binds)
    }

    private func compileSelect(dialect: SqlDialect) throws -> (String, [LynValue]) {
        let qTable = try Db.quoteIdentifier(tableName, dialect: dialect)
        let qCols = try selectCols.map { try Db.quoteIdentifier($0, dialect: dialect) }.joined(separator: ", ")
        var sql = "SELECT \(isDistinct ? "DISTINCT " : "")\(qCols) FROM \(qTable)"
        for j in joins {
            let jt = try Db.quoteIdentifier(j.table, dialect: dialect)
            let jf = try Db.quoteIdentifier(j.first, dialect: dialect)
            let js = try Db.quoteIdentifier(j.second, dialect: dialect)
            sql += " \(j.type) JOIN \(jt) ON \(jf) \(j.op) \(js)"
        }
        let (whereSql, binds) = try buildWhereSql()
        sql += whereSql
        if !groupCols.isEmpty {
            let gq = try groupCols.map { try Db.quoteIdentifier($0, dialect: dialect) }.joined(separator: ", ")
            sql += " GROUP BY \(gq)"
        }
        if !orders.isEmpty {
            let oq = try orders.map { "\(try Db.quoteIdentifier($0.col, dialect: dialect)) \($0.dir)" }.joined(separator: ", ")
            sql += " ORDER BY \(oq)"
        }
        if let l = limitVal { sql += " LIMIT \(l)" }
        if let o = offsetVal { sql += " OFFSET \(o)" }
        if let lock = lockClause, dialect != .sqlite { sql += " \(lock)" }
        return (sql, binds)
    }

    public func get() throws -> [[String: LynValue]] {
        let conn = try Db.connection(connectionName)
        Live.noteRead(table: tableName, rowIds: rowHints)
        let (sql, binds) = try compileSelect(dialect: conn.dialect)
        return try conn.query(sql, binds)
    }

    public func first() throws -> [String: LynValue]? {
        let prevLimit = limitVal
        limitVal = 1
        defer { limitVal = prevLimit }
        return try get().first
    }

    /// The tables and conditions of the query, as `SELECT`s of one value share them.
    private func fromSql(_ dialect: SqlDialect) throws -> (String, [LynValue]) {
        var sql = "FROM \(try Db.quoteIdentifier(tableName, dialect: dialect))"
        for j in joins {
            sql += " \(j.type) JOIN \(try Db.quoteIdentifier(j.table, dialect: dialect)) ON \(try Db.quoteIdentifier(j.first, dialect: dialect)) \(j.op) \(try Db.quoteIdentifier(j.second, dialect: dialect))"
        }
        let (whereSql, binds) = try buildWhereSql()
        return (sql + whereSql, binds)
    }

    /// How many rows the query has, without its limit.
    public func count() throws -> Int {
        let conn = try Db.connection(connectionName)
        Live.noteRead(table: tableName, rowIds: rowHints)
        if isDistinct || !groupCols.isEmpty {
            let saved = (orders, limitVal, offsetVal)
            (orders, limitVal, offsetVal) = ([], nil, nil)
            defer { (orders, limitVal, offsetVal) = saved }
            let (inner, binds) = try compileSelect(dialect: conn.dialect)
            return try conn.query("SELECT COUNT(*) AS v FROM (\(inner)) AS q", binds).first?["v"]?.intValue ?? 0
        }
        let (from, binds) = try fromSql(conn.dialect)
        return try conn.query("SELECT COUNT(*) AS v \(from)", binds).first?["v"]?.intValue ?? 0
    }

    private func aggregate(_ function: String, _ column: String) throws -> LynValue {
        guard groupCols.isEmpty else { throw LynFrameworkError("\(function.lowercased())() gives one value: leave groupBy() out, or use Db.query") }
        let conn = try Db.connection(connectionName)
        Live.noteRead(table: tableName, rowIds: rowHints)
        let (from, binds) = try fromSql(conn.dialect)
        let value = "\(isDistinct ? "DISTINCT " : "")\(try Db.quoteIdentifier(column, dialect: conn.dialect))"
        return try conn.query("SELECT \(function)(\(value)) AS v \(from)", binds).first?["v"] ?? .null
    }

    /// The sum of a column; 0 when there are no rows.
    public func sum(_ column: String) throws -> Double { try aggregate("SUM", column).doubleValue ?? 0 }
    /// The average of a column; nil when there are no rows.
    public func avg(_ column: String) throws -> Double? { try aggregate("AVG", column).doubleValue }
    public func min(_ column: String) throws -> LynValue? { let v = try aggregate("MIN", column); return v.isNull ? LynValue?.none : v }
    public func max(_ column: String) throws -> LynValue? { let v = try aggregate("MAX", column); return v.isNull ? LynValue?.none : v }

    /// One column of every row: `db("users").where("active", true).pluck("email")`.
    public func pluck(_ column: String) throws -> [LynValue] {
        let saved = selectCols
        selectCols = [column]
        defer { selectCols = saved }
        // (the result's name for the column is the part after the dot)
        let name = column.split(separator: ".").last.map(String.init) ?? column
        return try get().map { $0[name] ?? .null }
    }

    public func exists() throws -> Bool {
        let saved = (selectCols, orders)
        (selectCols, orders) = ([], [])
        defer { (selectCols, orders) = saved }
        let conn = try Db.connection(connectionName)
        Live.noteRead(table: tableName, rowIds: rowHints)
        let (from, binds) = try fromSql(conn.dialect)
        return try !conn.query("SELECT 1 AS v \(from) LIMIT 1", binds).isEmpty
    }

    public func paginate(page: Int = 1, perPage: Int = 20) throws -> [String: LynValue] {
        let clampedPerPage = Swift.max(1, Swift.min(1000, perPage))
        let clampedPage = Swift.max(1, Swift.min(Int.max / clampedPerPage, page))
        let total = try count()
        let lastPage = Swift.max(1, Int(ceil(Double(total) / Double(clampedPerPage))))
        let own = (limitVal, offsetVal)
        defer { (limitVal, offsetVal) = own } // the query may be used again, for an update() for example
        let items = try limit(clampedPerPage).offset((clampedPage - 1) * clampedPerPage).get()
        return [
            "data": .array(items.map { .object($0) }),
            "total": .int(Int64(total)),
            "page": .int(Int64(clampedPage)),
            "perPage": .int(Int64(clampedPerPage)),
            "lastPage": .int(Int64(lastPage))
        ]
    }

    @discardableResult
    public func insert(_ values: [String: LynValue]) throws -> Int {
        guard !values.isEmpty else { throw LynFrameworkError("Cannot insert empty row") }
        let conn = try Db.connection(connectionName)
        let qTable = try Db.quoteIdentifier(tableName, dialect: conn.dialect)
        let keys = values.keys.sorted()
        let qCols = try keys.map { try Db.quoteIdentifier($0, dialect: conn.dialect) }.joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ", ")
        let binds = keys.map { values[$0] ?? .null }
        let id = try conn.insertGetId("INSERT INTO \(qTable) (\(qCols)) VALUES (\(placeholders))", binds)
        Live.notifyTableWrite(table: tableName, event: "insert", rowId: String(id), connection: conn)
        return id
    }

    /// Refuses what an UPDATE or DELETE would leave out of its SQL: it would change every row that the conditions match.
    private func onlyWheres(_ what: String) throws {
        let part: String? = !joins.isEmpty ? "join" : !groupCols.isEmpty ? "groupBy" : limitVal != nil ? "limit" : offsetVal != nil ? "offset" : nil
        if let part { throw LynFrameworkError("\(what)() can't follow \(part)(), which it would ignore: read the ids of the rows first, then use whereIn(\"id\", ids)") }
    }

    /// Changes the rows that the conditions match and says how many. After `join`, `groupBy`, `limit` or `offset` it throws,
    /// and so do `increment`, `decrement` and `delete`.
    @discardableResult
    public func update(_ values: [String: LynValue]) throws -> Int {
        try onlyWheres("update")
        guard !values.isEmpty else { return 0 }
        let conn = try Db.connection(connectionName)
        let qTable = try Db.quoteIdentifier(tableName, dialect: conn.dialect)
        let keys = values.keys.sorted()
        let sets = try keys.map { "\(try Db.quoteIdentifier($0, dialect: conn.dialect)) = ?" }.joined(separator: ", ")
        var binds = keys.map { values[$0] ?? .null }
        let (whereSql, whereBinds) = try buildWhereSql()
        binds.append(contentsOf: whereBinds)
        let affected = try conn.execute("UPDATE \(qTable) SET \(sets)\(whereSql)", binds)
        Live.notifyTableWrite(table: tableName, event: "update", rowId: wheres.compactMap(\.rowIdHint).first, connection: conn)
        return affected
    }

    @discardableResult
    public func upsert(_ values: [String: LynValue], uniqueBy: [String], updateColumns: [String]? = nil) throws -> Int {
        guard !values.isEmpty, !uniqueBy.isEmpty else { throw LynFrameworkError("upsert requires values and uniqueBy columns") }
        let conn = try Db.connection(connectionName)
        let qTable = try Db.quoteIdentifier(tableName, dialect: conn.dialect)
        let keys = values.keys.sorted()
        let qCols = try keys.map { try Db.quoteIdentifier($0, dialect: conn.dialect) }.joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ", ")
        let conflictCols = try uniqueBy.map { try Db.quoteIdentifier($0, dialect: conn.dialect) }.joined(separator: ", ")
        let updCols = updateColumns ?? keys.filter { !uniqueBy.contains($0) }
        let updSets = try updCols.map { c -> String in
            let qc = try Db.quoteIdentifier(c, dialect: conn.dialect)
            return "\(qc) = excluded.\(qc)"
        }.joined(separator: ", ")
        let binds = keys.map { values[$0] ?? .null }
        let sql = updSets.isEmpty
            ? "INSERT INTO \(qTable) (\(qCols)) VALUES (\(placeholders)) ON CONFLICT (\(conflictCols)) DO NOTHING"
            : "INSERT INTO \(qTable) (\(qCols)) VALUES (\(placeholders)) ON CONFLICT (\(conflictCols)) DO UPDATE SET \(updSets)"
        let affected = try conn.execute(sql, binds)
        Live.notifyTableWrite(table: tableName, event: "upsert", rowId: nil, connection: conn)
        return affected
    }

    @discardableResult
    public func increment(_ column: String, by amount: Int64 = 1) throws -> Int {
        try add("increment", column, amount)
    }

    @discardableResult
    public func decrement(_ column: String, by amount: Int64 = 1) throws -> Int {
        try add("decrement", column, -amount)
    }

    private func add(_ what: String, _ column: String, _ amount: Int64) throws -> Int {
        try onlyWheres(what)
        let conn = try Db.connection(connectionName)
        let qTable = try Db.quoteIdentifier(tableName, dialect: conn.dialect)
        let qCol = try Db.quoteIdentifier(column, dialect: conn.dialect)
        let (whereSql, whereBinds) = try buildWhereSql()
        let affected = try conn.execute("UPDATE \(qTable) SET \(qCol) = \(qCol) + ?\(whereSql)", [.int(amount)] + whereBinds)
        Live.notifyTableWrite(table: tableName, event: "update", rowId: wheres.compactMap(\.rowIdHint).first, connection: conn)
        return affected
    }

    @discardableResult
    public func delete() throws -> Int {
        try onlyWheres("delete")
        let conn = try Db.connection(connectionName)
        let qTable = try Db.quoteIdentifier(tableName, dialect: conn.dialect)
        let (whereSql, binds) = try buildWhereSql()
        let affected = try conn.execute("DELETE FROM \(qTable)\(whereSql)", binds)
        Live.notifyTableWrite(table: tableName, event: "delete", rowId: wheres.compactMap(\.rowIdHint).first, connection: conn)
        return affected
    }
}

// MARK: - Schema Builder & Migrator

public final class TableBuilder {
    private var definitions: [String] = []
    private var indexes: [(columns: [String], unique: Bool)] = []

    public init() {}

    @discardableResult public func id(_ name: String = "id") -> TableBuilder {
        definitions.append("\"\(name)\" INTEGER PRIMARY KEY AUTOINCREMENT")
        return self
    }
    @discardableResult public func string(_ name: String, length: Int = 255, nullable: Bool = false, default defaultVal: String? = nil, unique: Bool = false) -> TableBuilder {
        var col = "\"\(name)\" VARCHAR(\(length))\(nullable ? "" : " NOT NULL")"
        if let d = defaultVal { col += " DEFAULT '\(d.replacingOccurrences(of: "'", with: "''", options: .literal))'" }
        if unique { col += " UNIQUE" }
        definitions.append(col)
        return self
    }
    @discardableResult public func text(_ name: String, nullable: Bool = true) -> TableBuilder {
        definitions.append("\"\(name)\" TEXT\(nullable ? "" : " NOT NULL")")
        return self
    }
    @discardableResult public func integer(_ name: String, nullable: Bool = false, default defaultVal: Int? = nil) -> TableBuilder {
        var col = "\"\(name)\" INTEGER\(nullable ? "" : " NOT NULL")"
        if let d = defaultVal { col += " DEFAULT \(d)" }
        definitions.append(col)
        return self
    }
    @discardableResult public func real(_ name: String, nullable: Bool = false, default defaultVal: Double? = nil) -> TableBuilder {
        var col = "\"\(name)\" REAL\(nullable ? "" : " NOT NULL")"
        if let d = defaultVal { col += " DEFAULT \(d)" }
        definitions.append(col)
        return self
    }
    @discardableResult public func boolean(_ name: String, default defaultVal: Bool = false) -> TableBuilder {
        definitions.append("\"\(name)\" INTEGER NOT NULL DEFAULT \(defaultVal ? 1 : 0)")
        return self
    }
    @discardableResult public func timestamps() -> TableBuilder {
        definitions.append("\"created_at\" TEXT")
        definitions.append("\"updated_at\" TEXT")
        return self
    }
    @discardableResult public func softDeletes() -> TableBuilder {
        definitions.append("\"deleted_at\" TEXT")
        return self
    }
    @discardableResult public func unique(_ columns: [String]) -> TableBuilder {
        let cols = columns.map { "\"\($0)\"" }.joined(separator: ", ")
        definitions.append("UNIQUE(\(cols))")
        return self
    }
    @discardableResult public func index(_ columns: [String], unique: Bool = false) -> TableBuilder {
        indexes.append((columns, unique))
        return self
    }

    func compile(tableName: String, ifNotExists: Bool) throws -> [String] {
        let qt = try Db.quoteIdentifier(tableName)
        var stmts = ["CREATE TABLE \(ifNotExists ? "IF NOT EXISTS " : "")\(qt) (\(definitions.joined(separator: ", ")))"]
        for (i, idx) in indexes.enumerated() {
            let cols = try idx.columns.map { try Db.quoteIdentifier($0) }.joined(separator: ", ")
            let idxName = try Db.quoteIdentifier("idx_\(tableName)_\(i)")
            stmts.append("CREATE \(idx.unique ? "UNIQUE " : "")INDEX IF NOT EXISTS \(idxName) ON \(qt) (\(cols))")
        }
        return stmts
    }
}

public enum Schema {
    public static func create(_ tableName: String, ifNotExists: Bool = false, connection name: String = "default", _ build: (TableBuilder) -> Void) throws {
        let tb = TableBuilder()
        build(tb)
        for sql in try tb.compile(tableName: tableName, ifNotExists: ifNotExists) {
            try Db.execute(sql, connection: name)
        }
    }

    public static func dropIfExists(_ tableName: String, connection name: String = "default") throws {
        let qt = try Db.quoteIdentifier(tableName)
        try Db.execute("DROP TABLE IF EXISTS \(qt)", connection: name)
    }

    public static func hasTable(_ tableName: String, connection name: String = "default") -> Bool {
        ((try? Db.connection(name).tables()) ?? []).contains(tableName)
    }
}

/// File-based SQL migration runner (`_lyn_migrations` table, supports `-- down` split & path-traversal rejection).
public enum Migrator {
    public struct MigrationStatus: Sendable {
        public let name: String
        public let ran: Bool
        public let batch: Int?
        public var ranAt: String?
    }

    public static func ensureTable(connection name: String = "default") throws {
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS _lyn_migrations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                migration VARCHAR(255) NOT NULL UNIQUE,
                batch INTEGER NOT NULL,
                ran_at TEXT NOT NULL
            )
        """, connection: name)
    }

    public static func status(directory: String, connection name: String = "default") throws -> [MigrationStatus] {
        let files = listMigrationFiles(in: directory)
        // (a look makes no table: without one, none has run)
        let rows = try Db.connection(name).hasTable("_lyn_migrations") ? Db.query("SELECT migration, batch, ran_at FROM _lyn_migrations ORDER BY id", connection: name) : []
        var ranMap: [String: Int] = [:]
        var at: [String: String] = [:]
        for r in rows {
            if let m = r["migration"]?.stringValue, let b = r["batch"]?.intValue { ranMap[m] = b; at[m] = r["ran_at"]?.stringValue }
        }
        return files.map { f in
            MigrationStatus(name: f, ran: ranMap[f] != nil, batch: ranMap[f], ranAt: at[f])
        }
    }

    @discardableResult
    public static func migrate(directory: String, connection name: String = "default") throws -> [String] {
        try ensureTable(connection: name)
        let files = listMigrationFiles(in: directory)
        let rows = try Db.query("SELECT migration, batch FROM _lyn_migrations", connection: name)
        let ranSet = Set(rows.compactMap { $0["migration"]?.stringValue })
        let nextBatch = (rows.compactMap { $0["batch"]?.intValue }.max() ?? 0) + 1
        var executed: [String] = []
        let now = ISO8601DateFormatter().string(from: Date())

        for file in files where !ranSet.contains(file) {
            let full = (directory as NSString).appendingPathComponent(file)
            let (upSql, _) = try splitUpDown(naming(file) { try String(contentsOfFile: full, encoding: .utf8) })
            // Looked at again inside the transaction: another process may have run it since
            let isMine = try Db.transaction(connection: name) {
                if try isRecorded(file, connection: name) { return false }
                try naming(file) { try Db.connection(name).executeScript(upSql) }
                try Db.execute("INSERT INTO _lyn_migrations (migration, batch, ran_at) VALUES (?, ?, ?)", [.string(file), .int(Int64(nextBatch)), .string(now)], connection: name)
                return true
            }
            if isMine { executed.append(file) }
        }
        return executed
    }

    @discardableResult
    public static func rollback(directory: String, steps: Int = 1, connection name: String = "default") throws -> [String] {
        try ensureTable(connection: name)
        let rows = try Db.query("SELECT migration, batch FROM _lyn_migrations ORDER BY batch DESC, id DESC", connection: name)
        let batches = Array(Set(rows.compactMap { $0["batch"]?.intValue })).sorted(by: >).prefix(max(1, steps))
        let targetBatches = Set(batches)
        var rolledBack: [String] = [], there = stat()

        for row in rows {
            guard let file = row["migration"]?.stringValue,
                  let batch = row["batch"]?.intValue,
                  targetBatches.contains(batch)
            else { continue }
            let full = (directory as NSString).appendingPathComponent(file)
            // (one whose file is gone has nothing to undo; one that can't be read isn't rolled back)
            let isGone = lstat(full, &there) != 0 && errno == ENOENT
            let downSql = try isGone ? "" : splitUpDown(naming(file) { try String(contentsOfFile: full, encoding: .utf8) }).down
            let isMine = try Db.transaction(connection: name) {
                if try !isRecorded(file, connection: name) { return false }
                try naming(file) { try Db.connection(name).executeScript(downSql) }
                try Db.execute("DELETE FROM _lyn_migrations WHERE migration = ?", [.string(file)], connection: name)
                return true
            }
            if isMine { rolledBack.append(file) }
        }
        return rolledBack
    }

    /// Says which migration an error is about.
    private static func naming<T>(_ file: String, _ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as LynFrameworkError { throw e.said(in: file) } catch { throw LynFrameworkError("\(file): \(error.localizedDescription)") }
    }

    private static func isRecorded(_ file: String, connection name: String) throws -> Bool {
        try !Db.query("SELECT id FROM _lyn_migrations WHERE migration = ?", [.string(file)], connection: name).isEmpty
    }

    private static func listMigrationFiles(in directory: String) -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        return items.filter { name in
            !name.contains("/") && !name.contains("\\") && !name.contains("..") && name.hasSuffix(".sql")
        }.sorted()
    }

    /// What is above the line `-- down`, and what is below it.
    private static func splitUpDown(_ sql: String) -> (up: String, down: String) {
        if let range = sql.range(of: "(?im)^[ \\t]*--[ \\t]*down[ \\t]*\\r?$", options: .regularExpression) {
            return (String(sql[..<range.lowerBound]), String(sql[range.upperBound...]))
        }
        return (sql, "")
    }
}
