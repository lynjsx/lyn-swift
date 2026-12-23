import XCTest
@testable import LynSwift

/// What a transaction does with errors, a database whose file is replaced, and live events of more than one database.
final class DatabaseRuleTests: ServerTestCase {
    /// A database in a file, with a table t(a).
    @discardableResult
    private func file(_ name: String = "default") throws -> DbConnection {
        let db = try Db.connect("sqlite:" + folder() + "/\(name).sqlite", name: name)
        try db.execute("CREATE TABLE t (a INTEGER UNIQUE)")
        return db
    }
    private func rows(_ db: DbConnection) throws -> [LynValue?] { try db.query("SELECT a FROM t ORDER BY a").map { $0["a"] } }
    /// What is written to the terminal meanwhile.
    private func log(_ body: () throws -> Void) throws -> String {
        let path = try folder() + "/log", old = dup(2), to = open(path, O_CREAT | O_WRONLY | O_APPEND, 0o600)
        fflush(nil); dup2(to, 2)
        defer { close(old); close(to) }
        do { try body() } catch { fflush(nil); dup2(old, 2); throw error }
        fflush(nil); dup2(old, 2)
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    // MARK: Transactions

    func testATransactionRunsAgainOnlyWhenTheDatabaseIsBusy() throws {
        let db = try file()
        for text in ["The account is locked", "The kitchen is busy", "deadlock"] {
            var runs = 0
            XCTAssertThrowsError(try db.transaction { runs += 1; throw LynFrameworkError(text) }) { XCTAssertEqual($0.localizedDescription, text) }
            XCTAssertEqual(runs, 1, text)
        }
        var runs = 0
        XCTAssertThrowsError(try db.transaction { runs += 1; try db.execute("INSERT INTO locked_accounts VALUES (1)") })
        XCTAssertEqual(runs, 1, "a table's name isn't a reason")

        // Another program holds the lock at first
        let other = try DbConnection(name: "other", path: db.path)
        try db.query("PRAGMA busy_timeout = 1"); try other.execute("BEGIN IMMEDIATE")
        XCTAssertThrowsError(try db.transaction(attempts: 1) { runs += 1 }) { XCTAssertEqual(($0 as? LynFrameworkError)?.sqliteCode.map { $0 & 0xff }, 5) }
        let gone = DispatchSemaphore(value: 0)
        Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.03); _ = try? other.execute("COMMIT"); gone.signal() }
        try db.transaction(attempts: 40) { runs += 1; try db.execute("INSERT INTO t VALUES (1)") }
        gone.wait()
        XCTAssertEqual(runs, 2); XCTAssertEqual(try rows(db), [1])
    }

    func testNothingIsWrittenOutsideOfATransactionThatHasEnded() throws {
        let db = try file()
        try db.execute("INSERT INTO t VALUES (1)")
        XCTAssertThrowsError(try db.transaction {
            try db.execute("INSERT INTO t VALUES (2)")
            XCTAssertThrowsError(try db.execute("INSERT OR ROLLBACK INTO t VALUES (1)"))
            for write in [{ _ = try db.execute("INSERT INTO t VALUES (3)") }, { try db.executeScript("INSERT INTO t VALUES (4)") }, { _ = try db.insertGetId("INSERT INTO t VALUES (5)") }, { _ = try db.query("INSERT INTO t VALUES (6) RETURNING a") }, { _ = try db.transaction { try db.execute("INSERT INTO t VALUES (7)") } }] as [() throws -> Void] {
                XCTAssertThrowsError(try write())
            }
        }, "what is caught inside doesn't make it a success")
        XCTAssertEqual(try rows(db), [1])
        XCTAssertThrowsError(try db.transaction { try db.executeScript("INSERT INTO t VALUES (8); COMMIT; INSERT INTO t VALUES (9)") }) { XCTAssertTrue($0.localizedDescription.contains("leave out its COMMIT"), $0.localizedDescription) }
        XCTAssertEqual(try rows(db), [1, 8])
        try db.transaction { try db.execute("INSERT INTO t VALUES (10)") }
        XCTAssertEqual(try rows(db), [1, 8, 10], "the next one is as always")
    }

    // MARK: A file that is replaced

    func testABackupThatIsPutBack() throws {
        for inTransaction in [false, true] {
            Db.reset()
            let db = try file(), backup = try folder() + "/backup.sqlite", fm = FileManager.default
            try db.execute("INSERT INTO t VALUES (1)"); try db.query("PRAGMA wal_checkpoint(TRUNCATE)")
            try fm.copyItem(atPath: db.path, toPath: backup)
            try db.execute("INSERT INTO t VALUES (2)")
            for end in ["", "-wal", "-shm"] { try fm.removeItem(atPath: db.path + end) }
            try fm.copyItem(atPath: backup, toPath: db.path)
            // Another program has it open too: what it wrote stands in the new `-wal`
            let other = try DbConnection(name: "other", path: db.path)
            try other.execute("INSERT INTO t VALUES (3)")
            if inTransaction { try db.transaction { try db.execute("INSERT INTO t VALUES (4)") } } else { try db.execute("INSERT INTO t VALUES (4)") }
            XCTAssertEqual(try rows(db), [1, 3, 4]); XCTAssertEqual(try rows(other), [1, 3, 4], "in transaction: \(inTransaction)")
            XCTAssertTrue(fm.fileExists(atPath: db.path + "-wal"))
        }
    }

    /// While a backup is being copied, its file is empty at first: SQLite would make a new database of it.
    func testABackupThatIsStillCopied() throws {
        let db = try file(), fm = FileManager.default
        try db.execute("INSERT INTO t VALUES (1)")
        try fm.moveItem(atPath: db.path, toPath: db.path + ".old")
        XCTAssertTrue(fm.createFile(atPath: db.path, contents: Data()))
        _ = try? rows(db) // (an error on macOS, the old file's rows on Linux)
        XCTAssertEqual(fm.contents(atPath: db.path)?.count, 0, "it is left alone")
        // One that isn't a database: every statement says so, until there is one
        for end in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: db.path + end) }
        try "no database, ".padding(toLength: 5000, withPad: "text ", startingAt: 0).write(toFile: db.path, atomically: false, encoding: .utf8)
        for _ in 1...2 { XCTAssertThrowsError(try rows(db)) }
        for end in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: db.path + end) }
        try DbConnection(name: "new", path: db.path).executeScript("CREATE TABLE t (a); INSERT INTO t VALUES (5)")
        XCTAssertEqual(try rows(db), [5])
    }

    // MARK: Studio's SQL Runner

    func testAQueryWithoutAnEndIsStopped() throws {
        let f = try FullApp(self)
        Studio.sqlSeconds.current = 0.2
        defer { Studio.sqlSeconds.current = 5 }
        let endless = "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n)", begin = Date()
        XCTAssertTrue(try f.refused("db/query", LynValue.object(["sql": .string(endless + " SELECT count(*) FROM n")]).toJSONString()).contains("Stopped: it took longer than 0.2 seconds"))
        XCTAssertTrue(try f.refused("db/query", LynValue.object(["sql": .string("CREATE TABLE much AS " + endless + " SELECT x FROM n"), "allowWrite": true]).toJSONString()).contains("Stopped: it took longer than 0.2 seconds"))
        XCTAssertLessThan(Date().timeIntervalSince(begin), 3)
        XCTAssertFalse(try Db.connection().hasTable("much"))
        // The limit is that query's only
        XCTAssertEqual(try Db.query(endless + " SELECT count(*) AS c FROM (SELECT x FROM n LIMIT 3000000)").first?["c"], 3_000_000)
        XCTAssertEqual(try f.studio("db/query", ["sql": "SELECT 1 AS a"])["count"], 1)
    }

    /// What the app writes after it is there for everybody, and not part of a transaction that nobody ends.
    func testAWriteThatIsStoppedFailsOrBeginsATransactionLeavesNoneOpen() throws {
        let f = try FullApp(self)
        Studio.sqlSeconds.current = 0.2
        defer { Studio.sqlSeconds.current = 5 }
        try Db.connect("sqlite:" + f.dir + "/typed.sqlite")
        _ = try Db.execute("CREATE TABLE typed (a INTEGER PRIMARY KEY)"); _ = try Db.execute("INSERT INTO typed VALUES (1)")
        let other = try DbConnection(name: "other", path: Db.connection().path)
        let endless = "INSERT INTO typed WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT x FROM n WHERE x < 0"
        for (number, (sql, why)) in [("BEGIN", "what it did since then was rolled back"), ("BEGIN IMMEDIATE", "what it did since then was rolled back"), ("SAVEPOINT s", "what it did since then was rolled back"), (endless, "Stopped"), ("INSERT INTO typed VALUES (1)", "UNIQUE")].enumerated() {
            let said = try f.refused("db/query", LynValue.object(["sql": .string(sql), "allowWrite": true]).toJSONString())
            XCTAssertTrue(said.contains(why), "\(sql): \(said)")
            _ = try Db.execute("INSERT INTO typed VALUES (?)", [.int(Int64(100 + number))])
            XCTAssertEqual(try other.query("SELECT count(*) AS n FROM typed WHERE a = \(100 + number)").first?["n"], 1, sql)
        }
        // A transaction that the app has open is the app's to end
        try Db.transaction { XCTAssertEqual(try Db.connection().executeTyped("INSERT INTO typed VALUES (2)", seconds: 1), 1) }
        XCTAssertEqual(try other.query("SELECT count(*) AS n FROM typed WHERE a = 2").first?["n"], 1)
    }

    // MARK: Migrations

    func testAMigrationThatFailsIsNamed() throws {
        let dir = try folder(["m/1_good.sql": "CREATE TABLE a (x);\n-- down\nDROP TABLE gone;\n", "m/2_bad.sql": "CREATE TABLE b (x);\nCREATE TABEL c (x);\n"]) + "/m", db = try Db.connect(":memory:")
        XCTAssertThrowsError(try Migrator.migrate(directory: dir)) { XCTAssertTrue($0.localizedDescription.hasPrefix("2_bad.sql: SQL failed: near \"TABEL\""), $0.localizedDescription) }
        XCTAssertEqual(try Migrator.status(directory: dir).map(\.ran), [true, false]); XCTAssertFalse(try db.hasTable("b"))
        XCTAssertThrowsError(try Migrator.rollback(directory: dir)) { XCTAssertTrue($0.localizedDescription.hasPrefix("1_good.sql: SQL failed: no such table: gone"), $0.localizedDescription) }
        // One that can't be read isn't rolled back, and one that is gone has nothing to undo
        try Data([0x2d, 0x2d, 0xff, 0xfe, 0x0a]).write(to: URL(fileURLWithPath: dir + "/1_good.sql"))
        for go in [{ _ = try Migrator.rollback(directory: dir) }, { _ = try Migrator.migrate(directory: dir) }] {
            XCTAssertThrowsError(try go()) { XCTAssertTrue($0.localizedDescription.contains(".sql: "), $0.localizedDescription) }
        }
        XCTAssertEqual(try Migrator.status(directory: dir).map(\.ran), [true, false])
        try FileManager.default.removeItem(atPath: dir + "/1_good.sql")
        try FileManager.default.createSymbolicLink(atPath: dir + "/1_good.sql", withDestinationPath: dir + "/elsewhere.sql")
        XCTAssertThrowsError(try Migrator.rollback(directory: dir), "a link to a file that isn't there (yet)")
        try FileManager.default.removeItem(atPath: dir + "/1_good.sql")
        XCTAssertEqual(try Migrator.rollback(directory: dir), ["1_good.sql"])
    }

    // MARK: Live events of two databases

    func testAWriteInOneDatabaseAndATransactionInTheOther() throws {
        let first = try file(), second = try file("second")
        Live.channel("t") { _, _ in true }
        let start = Live.currentCursor(), n = Locked(0)
        func events() throws -> Int { try Db.query("SELECT id FROM _lyn_live_events WHERE channel = 't' AND id > ?", [.int(start)]).count }
        func write(_ name: String) throws { n.withLock { $0 += 1 }; try Db.table("t", connection: name).insert(["a": .int(Int64(n.current))]) }
        struct Stop: Error {}

        XCTAssertThrowsError(try first.transaction { try write("second"); throw Stop() })
        XCTAssertEqual(try events(), 1, "the row in the second one stays, so its event does")
        try first.transaction { try write("second"); XCTAssertEqual(try events(), 1) }
        XCTAssertEqual(try events(), 2)
        XCTAssertThrowsError(try second.transaction { try write("second"); throw Stop() })
        XCTAssertEqual(try events(), 2, "the row is gone, and nobody hears of it")
        try second.transaction { try write("second"); try write("default") }
        XCTAssertEqual(try events(), 4)
        XCTAssertThrowsError(try first.transaction { try second.transaction { try write("second") }; throw Stop() })
        XCTAssertEqual(try events(), 5)
        XCTAssertThrowsError(try second.transaction { try first.transaction { try write("default") }; throw Stop() })
        XCTAssertEqual(try events(), 6)

        // Begun with BEGIN
        for end in ["ROLLBACK", "COMMIT"] {
            let before = try events()
            try first.execute("BEGIN"); try write("second"); try first.execute(end)
            XCTAssertEqual(try events(), before + 1, end)
        }
        let before = try events()
        try second.execute("BEGIN"); try write("second"); XCTAssertEqual(try events(), before, "a page would read the old rows"); try second.execute("COMMIT")
        XCTAssertEqual(try events(), before + 1)
        try first.execute("BEGIN"); try write("second"); XCTAssertTrue(first.rollBackWhatIsOpen())
        XCTAssertEqual(try events(), before + 2)
    }

    // MARK: The number a page starts with

    func testOneNumberForAPageFromBeforeItsFirstComponent() throws {
        try file()
        Live.channel("news") { _, _ in true }
        Live.publish(channel: "news")
        let old = Live.currentCursor()
        func page(_ live: Bool) throws -> [Int64] {
            try RequestScope.run {
                let outer = ComponentContext(id: "1", component: "Page")
                outer.begin(LynPlan(interactive: false, live: live))
                Live.publish(channel: "news") // (the page has read its list, and then somebody writes)
                let inner = ComponentContext(id: "1", component: "List")
                inner.begin(LynPlan(interactive: true, live: true))
                _ = try inner.live("a", "int", channel: "news") { 1 }
                Live.publish(channel: "news")
                _ = try inner.live("b", "int") { 2 }
                _ = inner.live("c", channel: "news", initial: 3)
                return inner.liveEntries.keys.compactMap { inner.liveEntries[$0]?["cursor"]?.int64Value }
            }
        }
        XCTAssertEqual(try page(true), [old, old, old])
        let now = Live.currentCursor()
        XCTAssertEqual(try page(true), [now, now, now], "the next request's is its own")
        XCTAssertNotEqual(try page(false).first, Live.currentCursor()); XCTAssertEqual(Set(try page(false)).count, 1)
    }

    func testTheCompilerKnowsWhichPagesHaveLiveValues() throws {
        let code = try FileCompiler.compile(source: """
        func Page() -> LynNode { return (<main><Middle /></main>) }
        func Middle() -> LynNode { return (<p><List n={1} /></p>) }
        func List(n: Int) -> LynNode { let all = live("news", n); return (<b>{all}</b>) }
        func Quiet() -> LynNode { return (<main><Loop /></main>) }
        func Loop(n: Int = 0) -> LynNode { return (<i>{n > 0 ? <Loop n={n - 1} /> : nil}</i>) }
        """, filePath: "a.lyns").swiftCode
        for (name, live) in [("Page", true), ("Middle", true), ("List", true), ("Quiet", false), ("Loop", false)] {
            let line = try XCTUnwrap(code.split(separator: "\n").first { $0.contains("func \(name)(") })
            XCTAssertEqual(line.contains("live: true"), live, String(line))
        }
    }

    func testAPageWhoseLiveEventsCantBeRead() throws {
        let dir = try folder(["no.sqlite": String(repeating: "this isn't a database ", count: 100)])
        Db.register(dsn: "sqlite:" + dir + "/no.sqlite")
        ErrorLog.forgetSaid()
        XCTAssertTrue(Db.opened().isEmpty)
        RequestScope.run { ComponentContext(id: "1", component: "Quiet").begin(LynPlan(interactive: true)) }
        XCTAssertTrue(Db.opened().isEmpty, "a page without live values opens nothing for them")
        let said = try log { for _ in 0..<3 { RequestScope.run { XCTAssertEqual(Live.pageCursor(), 0) } } }
        XCTAssertEqual(said.components(separatedBy: "reading live events").count - 1, 1, said)
        let r = Live.transport.since(channels: ["news"], after: 77, limit: 100)
        XCTAssertEqual(r.cursor, 77, "nothing was seen"); XCTAssertTrue(r.events.isEmpty)
    }

    // MARK: Profiles

    func testAProfileWithoutAnId() throws {
        let nobody: [[String: LynValue]] = [[:], ["id": .null], ["id": ""], ["id": "  "], ["sub": ""], ["id": true], ["id": ["1"]], ["id": ["a": 1]], ["name": "Ann", "email": "ann@example.com"]]
        for raw in nobody {
            XCTAssertThrowsError(try OAuth.normalizeUser(provider: "google", raw: raw, accessToken: "t"), "\(raw)") { XCTAssertTrue($0.localizedDescription.contains("has no id"), $0.localizedDescription) }
        }
        for (raw, id) in [(["id": 583231], "583231"), (["sub": "10769150350006150715113082367"], "10769150350006150715113082367"), (["id": .null, "sub": "a"], "a"), (["id": 0], "0")] as [([String: LynValue], String)] {
            XCTAssertEqual(try OAuth.normalizeUser(provider: "google", raw: raw, accessToken: "t").id, id)
        }
    }
}
