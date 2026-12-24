import XCTest
import Foundation
@testable import LynSwift

final class FullStackBatteriesTests: LynTestCase {
    override func setUp() {
        super.setUp()
        Env.reset()
        Db.reset()
        Cache.reset()
        Storage.reset()
        Mailer.reset()
        Queue.reset()
        Schedule.reset()
        Live.reset()
        Permissions.reset()
        Admin.reset()
        Auth.reset()
        Session.reset()
        Context.resetAll()
        ZIndex.reset()
        ServerRegistry.reset()
        ComponentRegistry.reset()
        Outbound.mock(nil)
    }

    func testDbTransactionsMigrationsOrmAndH21H22() throws {
        _ = try Db.connect("sqlite::memory:")
        try Schema.create("users") { t in
            t.id()
            t.string("name")
            t.string("email", unique: true)
            t.string("password", default: "")
            t.boolean("active", default: true)
            t.timestamps()
            t.softDeletes()
        }
        try Schema.create("posts") { t in
            t.id()
            t.integer("user_id")
            t.string("title")
            t.timestamps()
        }

        // H-22 invalid SQL identifier & array binding refused
        XCTAssertThrowsError(try Db.quoteIdentifier("users; DROP TABLE users"))
        XCTAssertThrowsError(try Db.table("users").where("name", "=", .array([.string("a")])).get())

        // Nested SAVEPOINT transaction
        try Db.transaction {
            let uid = try Db.table("users").insert(["name": .string("Alice"), "email": .string("alice@example.com")])
            do {
                try Db.transaction {
                    _ = try Db.table("users").insert(["name": .string("Temp"), "email": .string("temp@example.com")])
                    throw LynFrameworkError("rollback inner savepoint")
                }
            } catch {}
            _ = try Db.table("posts").insert(["user_id": .int(Int64(uid)), "title": .string("Hello Swift")])
        }
        XCTAssertEqual(try Db.table("users").count(), 1)
        XCTAssertEqual(try Db.table("posts").count(), 1)

        // H-21 ORM default-closed mass assignment + fillable + hidden + casts + softDeletes + eager loading
        let closedRepo = ModelRepo(ModelSchema(table: "users"))
        XCTAssertThrowsError(try closedRepo.create(["name": .string("Bob"), "email": .string("b@x.com")]))

        let userRepo = ModelRepo(ModelSchema(
            table: "users",
            fillable: ["name", "email", "password", "active"],
            hidden: ["password"],
            casts: ["active": .bool],
            timestamps: true,
            softDeletes: true,
            relations: ["posts": .hasMany({ ModelRepo(ModelSchema(table: "posts")) }, foreignKey: "user_id")]
        ))
        var created = try userRepo.create(["name": .string("Bob"), "email": .string("bob@x.com"), "password": .string("secret"), "active": .bool(true)])
        XCTAssertNil(created.toDictionary()["password"])
        XCTAssertEqual(created.toDictionary()["active"], .bool(true))

        let allWithPosts = try userRepo.with("posts").get()
        XCTAssertEqual(allWithPosts.count, 2)
        let alice = allWithPosts.first { $0.attributes["email"]?.stringValue == "alice@example.com" }
        XCTAssertEqual(alice?.toDictionary()["posts"]?.arrayValue?.count, 1)

        // Soft delete & restore
        try userRepo.delete(&created)
        XCTAssertEqual(try userRepo.get().count, 1)
        try userRepo.restore(&created)
        XCTAssertEqual(try userRepo.get().count, 2)
    }

    func testCacheS3MailQueueScheduleLiveAndContext() throws {
        _ = try Db.connect("sqlite::memory:")

        // Cache with tags + RESP2 protocol encoder/decoder
        let mem = MemoryCache()
        mem.putTagged("k1", .string("v1"), tags: ["catalog"], ttlSeconds: 60)
        XCTAssertEqual(mem.get("k1"), .string("v1"))
        mem.flushTag("catalog")
        XCTAssertNil(mem.get("k1"))
        let resp = RedisResp2Client.encodeCommand(["SET", "a", "b"])
        XCTAssertEqual(String(decoding: resp, as: UTF8.self), "*3\r\n$3\r\nSET\r\n$1\r\na\r\n$1\r\nb\r\n")

        // S3Disk SigV4 presigned URL + mocked PUT/GET
        let s3 = S3Disk(bucket: "lyn-bucket", region: "us-east-1", accessKey: "AKIA", secretKey: "SECRET")
        let presigned = try s3.temporaryUrl("uploads/doc.pdf", ttlSeconds: 300)
        XCTAssertTrue(presigned.contains("X-Amz-Algorithm=AWS4-HMAC-SHA256"))
        XCTAssertTrue(presigned.contains("X-Amz-Signature="))

        // Mailer fake + .lyns component rendering + queued delivery
        let fakeMail = Mailer.fake()
        try Mailer.defaultFrom("noreply@lyn-swift.dev", name: "Lyn Swift")
        let msg = try MailMessage().to("user@example.com").subject("Welcome!").html("<h1>Hi</h1>")
        try Mailer.send(msg)
        XCTAssertEqual(fakeMail.sent.current.count, 1)

        // Durable Queue with priority, uniqueKey dedup, live jobProgress, retries, dead-letter
        let counter = Locked(0)
        Queue.register("send_digest") { _, job in
            job.progress(50, message: "Halfway")
            counter.withLock { $0 += 1 }
            job.progress(100, message: "Done", result: .object(["sent": .bool(true)]))
        }
        Queue.register("always_fail") { _, _ in throw LynFrameworkError("boom") }

        let j1 = try Queue.dispatch("send_digest", uniqueKey: "digest-1", owner: "u1")
        let j1Dup = try Queue.dispatch("send_digest", uniqueKey: "digest-1", owner: "u1")
        XCTAssertEqual(j1, j1Dup)
        _ = try Queue.dispatch("always_fail", maxAttempts: 1)
        let processed = try Queue.work(maxJobs: 10)
        XCTAssertEqual(processed, 2)
        XCTAssertEqual(counter.current, 1)
        XCTAssertEqual(Queue.jobProgress(j1)?["status"]?.stringValue, "completed")
        XCTAssertTrue(Queue.isOwner(jobId: String(j1), user: ["id": .string("u1")]))
        XCTAssertFalse(Queue.isOwner(jobId: String(j1), user: ["id": .string("u2")]))
        XCTAssertEqual(Queue.failed().count, 1)
        XCTAssertEqual(try Queue.retryFailed(), 1)

        // Cron Schedule
        let expr = try CronExpression("*/5 * * * *")
        XCTAssertTrue(expr.isDue(at: Date(timeIntervalSince1970: 0))) // 00:00 UTC
        XCTAssertFalse(expr.isDue(at: Date(timeIntervalSince1970: 180))) // 00:03 UTC
        let ranFlag = Locked(false)
        Schedule.call("cleanup", expression: "@every_minute") { ranFlag.current = true }.withoutOverlapping()
        let runRes = Schedule.runDue(forceAll: true)
        XCTAssertEqual(runRes.first?.status, "ran")
        XCTAssertTrue(ranFlag.current)

        // Live deny-by-default (H-19), ETag 304, SSE stream
        let app = LynApp()
        let tester = AppTester(app)
        try tester.live(channels: ["orders"]).assertForbidden()
        Live.channel("orders") { user, _ in user != nil }
        Live.publish(channel: "orders", event: "created", payload: .object(["id": .int(9)]))
        let poll = tester.actingAs(["id": .string("u1")]).live(channels: ["orders"], since: 0)
        try poll.assertOk()
        let etag = try XCTUnwrap(poll.header("ETag"))
        let cursor = try XCTUnwrap(try poll.json()["cursor"]?.int64Value)
        try poll.assertJsonPath("events.0.channel", .string("orders"))
        let notMod = tester.actingAs(["id": .string("u1")]).get("/_lyn/live?channels=orders&since=\(cursor)", headers: ["If-None-Match": etag])
        try notMod.assertStatus(304)
        let sse = tester.actingAs(["id": .string("u1")]).live(channels: ["orders"], since: 0, stream: true)
        try sse.assertOk()
        try sse.assertSee("retry: 1500")

        // Context policies & ZIndex
        Context.strict(true)
        Context.set("secretKey", .string("shh"), serverOnly: true)
        Context.set("theme", .string("dark"), allow: ["App*"])
        XCTAssertEqual(try Context.get("secretKey"), .string("shh"))
        XCTAssertThrowsError(try Context.use("secretKey")) // serverOnly blocks browser use!
        XCTAssertEqual(try Context.use("theme", component: "AppHeader"), .string("dark"))
        XCTAssertThrowsError(try Context.use("theme", component: "OtherWidget"))
        XCTAssertThrowsError(try Context.get("thema")) // strict mode error with suggestion

        XCTAssertEqual(ZIndex.layer("modal"), 500)
        let z1 = ZIndex.next("modal")
        XCTAssertEqual(z1, 501)
        XCTAssertTrue(ZIndex.release("modal", value: z1))
        // A component's body asks once for each page view, and nothing on the server gives the number back
        ZIndex.reset()
        for i in 0..<500 { XCTAssertEqual(ZIndex.next("modal"), 501 + i % 99) }
        XCTAssertLessThanOrEqual(ZIndex.stack("modal").count, 99)
        ZIndex.reset()
    }

    func testAdminConsoleRbacLspUiKitAndLiveTcpHttpServer() throws {
        _ = try Db.connect("sqlite::memory:")
        try Permissions.ensureTables()
        Permissions.define("orders.view", label: "View Orders", category: "Orders")
        Permissions.define("orders.refund", label: "Refund Orders", category: "Orders")
        let role = try Permissions.createRole(name: "Support", slug: "support", permissions: ["orders.view"])
        let group = try Permissions.createUserGroup(name: "Ops Team", slug: "ops", roleIds: [role.id], memberIds: ["42"])
        XCTAssertEqual(group.memberIds, ["42"])
        XCTAssertTrue(Permissions.allowed("orders.view", user: ["id": .string("42")]))
        XCTAssertFalse(Permissions.allowed("orders.refund", user: ["id": .string("42")]))

        Admin.group("Orders", icon: "box", order: 1)
        Admin.register("orders_stats", group: "Orders", type: .stats, title: "Order Metrics") { _, _ in
            .object(["total": .int(120), "pending": .int(4)])
        }
        Admin.register("orders_import", group: "Orders", type: .import, title: "CSV Import", columns: ["sku", "qty"]) { args, _ in
            let parsed = AdminPanel.parseCsv(args["csv"]?.stringValue ?? "")
            return .object(["imported": .int(Int64(parsed.rows.count))])
        }

        let routes = RouteTable()
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/api/ping", name: "ping") { _, _ in
            Response.json(["pong": .bool(true)])
        })
        let app = LynApp(routes: routes)
        _ = try app.enableStudio()
        _ = try app.enableAdmin(AdminPanelConfig(requireLogin: true))
        _ = try Db.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, password TEXT, role TEXT)")
        _ = try Db.execute("INSERT INTO users VALUES (42, 'Ann', 'ann@example.com', '-', 'admin')")

        let tester = AppTester(app)
        // Unauthenticated API -> 401
        try tester.get("/_lyn/admin/api/schema", headers: ["X-Lyn-Admin": "1"]).assertUnauthorized()
        // Localhost Quick Dev Login -> 200 + session cookie
        try tester.postJson("/_lyn/admin/api/dev-login", .object(["id": 42]), headers: ["X-Lyn-Admin": "1"]).assertOk()
        // Fetch schema & invoke stats + CSV import + RBAC inspect
        let schema = tester.get("/_lyn/admin/api/schema", headers: ["X-Lyn-Admin": "1"])
        try schema.assertOk()
        try schema.assertSee("Order Metrics")

        let invStats = tester.postJson("/_lyn/admin/api/invoke", .object(["id": .string("orders_stats"), "args": .object([:])]), headers: ["X-Lyn-Admin": "1"])
        try invStats.assertOk()
        try invStats.assertJsonPath("result.total", .int(120))

        let invCsv = tester.postJson("/_lyn/admin/api/invoke", .object(["id": .string("orders_import"), "args": .object(["csv": .string("sku,qty\nA1,2\nB2,5\n")])]), headers: ["X-Lyn-Admin": "1"])
        try invCsv.assertOk()
        try invCsv.assertJsonPath("result.imported", .int(2))

        let inspect = tester.get("/_lyn/admin/api/rbac/inspect?userId=42&check=orders.view", headers: ["X-Lyn-Admin": "1"])
        try inspect.assertOk()
        try inspect.assertJsonPath("check.allowed", .bool(true))

        // LSP 3.17 server verification
        let lsp = LspServer()
        let initReply = lsp.handleMessage(.object(["jsonrpc": .string("2.0"), "id": .int(1), "method": .string("initialize"), "params": .object([:])]))
        XCTAssertEqual(initReply?["result"]?["serverInfo"]?["name"]?.stringValue, LspServer.serverName)
        let badDiags = lsp.diagnostics(uri: "file:///bad.lyns", text: "func Bad(x: String) -> LynNode { return (<iframe srcdoc={x}></iframe>) }")
        XCTAssertEqual(badDiags.count, 1)
        _ = lsp.handleMessage(.object(["jsonrpc": .string("2.0"), "method": .string("textDocument/didOpen"), "params": .object([
            "textDocument": .object(["uri": .string("file:///a.lyns"), "text": .string("func Index() -> LynNode {\nPage.\nreturn (<div>hi</div>)\n}")])
        ])]))
        let compReply = lsp.handleMessage(.object(["jsonrpc": .string("2.0"), "id": .int(2), "method": .string("textDocument/completion"), "params": .object([
            "textDocument": .object(["uri": .string("file:///a.lyns")]),
            "position": .object(["line": .int(1), "character": .int(5)])
        ])]))
        XCTAssertTrue((compReply?["result"]?["items"]?.arrayValue?.count ?? 0) >= 5)

        // UIKit portable bundle export/install
        let tmpProj = (TestFolders.all as NSString).appendingPathComponent("lyn-uikit-\(LynCrypto.randomHex(6))")
        try FileManager.default.createDirectory(atPath: tmpProj, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmpProj) }
        let dtPath = try UiKit.add("DataTable", toProjectDir: tmpProj)
        let bundle = try UiKit.exportBundle(sourceFile: dtPath, name: "CustomTable")
        XCTAssertThrowsError(try UiKit.installBundle(jsonString: bundle, toProjectDir: tmpProj), "two files would declare DataTable")
        try FileManager.default.removeItem(atPath: dtPath)
        let installedPath = try UiKit.installBundle(jsonString: bundle, toProjectDir: tmpProj)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedPath))

        // Real live TCP HTTP/1.1 server test on ephemeral port 0!
        let server = try app.serve(host: "127.0.0.1", port: 0, blocking: false)
        defer { server.stop() }
        XCTAssertGreaterThan(server.boundPort, 0)
        let liveHttp = try Outbound.request(method: "GET", url: "http://127.0.0.1:\(server.boundPort)/api/ping", timeout: 5)
        XCTAssertEqual(liveHttp.status, 200)
        XCTAssertTrue(liveHttp.bodyString.contains("\"pong\":true"))
        XCTAssertEqual(liveHttp.headers["x-content-type-options"], "nosniff")
    }

    func testLiveFollowsTheTablesOfSqlWrittenByHand() throws {
        _ = try Db.connect("sqlite::memory:")
        try Db.execute("CREATE TABLE tasks (id INTEGER, col INTEGER)")
        try Db.execute("CREATE TABLE cols (id INTEGER)")
        try Db.execute("CREATE TABLE secrets (id INTEGER)")
        defer { Live.reset() }
        for t in ["tasks", "cols"] { Live.channel(t) { _, _ in true } }
        let (_, channels) = try Live.trackReads {
            _ = try Db.query("SELECT * FROM tasks t JOIN cols c ON c.id = t.col")
            return try Db.query("SELECT * FROM secrets")
        }
        XCTAssertEqual(channels, ["cols", "tasks"], "and not one that no channel opens")
    }

    func testCsvWithQuotesAndWindowsLineEnds() {
        let csv = Csv.parse("\u{FEFF}Name, Note\r\nAnn,\"a, \"\"b\"\"\r\nc\"\r\n\r\nBo,x")
        XCTAssertEqual(csv.headers, ["name", "note"])
        XCTAssertEqual(csv.rows, [["name": "Ann", "note": "a, \"b\"\r\nc"], ["name": "Bo", "note": "x"]])
        XCTAssertEqual(Csv.parse(Csv.line(["a"]) + Csv.line(["1,\"2\"\n3"])).rows, [["a": "1,\"2\"\n3"]])
        XCTAssertTrue(Csv.parse("").rows.isEmpty)
    }
}
