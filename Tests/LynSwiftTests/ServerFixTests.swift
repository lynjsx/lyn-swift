import XCTest
import Foundation
@testable import LynSwift

/// Mistakes that the guides' examples found in the server's parts, one test each.
class ServerTestCase: LynTestCase {
    override func setUp() {
        super.setUp()
        _ = Self.start
        Env.reset(); Auth.reset(); Session.reset(); ServerRegistry.reset(); ComponentRegistry.reset(); Permissions.reset(); Db.reset()
        RateLimiter.reset(); Admin.reset(); Attributes.resetMiddlewares(); Mailer.reset(); Queue.reset(); Schedule.reset(); Live.reset()
        Mesh.reset(); Context.resetAll(); Request.resetTrustedProxies(); Outbound.mock(nil)
        ActivityStore.keepIn(nil); ActivityStore.clock.current = nil; ActivityStore.machine.current = nil; RunNow.app.current = nil; RunNow.seconds.current = 30
        Env.set("LYN_ENV", "development")
    }
    /// Where the tests began: a command works in its project's folder, which is gone afterwards.
    private static let start = FileManager.default.currentDirectoryPath
    override func tearDown() { FileManager.default.changeCurrentDirectoryPath(Self.start); Outbound.mock(nil); Request.resetTrustedProxies(); Env.reset(); super.tearDown() }

    /// A folder that is gone after the test.
    func folder(_ files: [String: String] = [:]) throws -> String {
        let dir = try CompiledAppTests.write(files.merging(["keep": ""]) { $1 })
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }
}

final class ServerFixTests: ServerTestCase {
    func testTheEnvironmentWinsOverTheFile() throws {
        Env.set("LYN_ENV", nil)
        Env.reset()
        let dir = try folder([".env": "APP_ENV=development\nLYN_ENV=development\nLYN_TEST_FILE=file\nLYN_TEST_BOTH=file\n"])
        setenv("APP_ENV", "production", 1); setenv("LYN_TEST_BOTH", "started with", 1)
        defer { unsetenv("APP_ENV"); unsetenv("LYN_TEST_BOTH") }
        Env.load(dir + "/.env")
        XCTAssertTrue(Env.isProduction())
        XCTAssertEqual(Env.get("LYN_TEST_BOTH"), "started with")
        XCTAssertEqual(Env.get("LYN_TEST_FILE"), "file")
        XCTAssertEqual(Env.masked().first { $0.key == "LYN_TEST_BOTH" }?.value, "started with")
    }

    /// `LYN_ENV=${LYN_ENV}` in a compose file gives the program an empty one: that isn't "development".
    func testAnEmptyLynEnvSaysNothing() throws {
        Env.set("LYN_ENV", nil); Env.reset()
        setenv("LYN_ENV", " ", 1); setenv("APP_ENV", " Production ", 1)
        defer { unsetenv("LYN_ENV"); unsetenv("APP_ENV") }
        XCTAssertTrue(Env.isProduction())
        unsetenv("APP_ENV")
        XCTAssertFalse(Env.isProduction())
        Env.load(try folder([".env": "APP_ENV=prod\n"]) + "/.env")
        XCTAssertTrue(Env.isProduction(), "the file's")
        Env.set("LYN_ENV", ""); Env.set("APP_ENV", "development")
        XCTAssertFalse(Env.isProduction(), "what the program sets itself")
        Env.set("APP_ENV", nil)
        XCTAssertFalse(Env.isProduction(), "taken away")
    }

    /// `staging`, or a name with a mistake in it, isn't development: nothing opens there.
    func testAnEnvironmentWithAnUnknownNameIsProduction() throws {
        for name in ["development", "dev", "local", "test", "testing", "Development", " LOCAL\t", "TeSt"] {
            Env.set("LYN_ENV", name)
            XCTAssertFalse(Env.isProduction(), name); XCTAssertNil(Env.unknownStage, name)
        }
        for name in ["production", "prod", "PROD ", "Production"] {
            Env.set("LYN_ENV", name)
            XCTAssertTrue(Env.isProduction(), name); XCTAssertNil(Env.unknownStage, name)
        }
        let app = LynApp(project: LynProject(rootDir: try folder(["lyn.json": "{}"])))
        let said = try onStandardError {
            for name in ["staging", "prodution", "develop", "0", "false", "loc\u{301}al", "stag\u{1B}[2J"] {
                Env.set("LYN_ENV", name)
                XCTAssertTrue(Env.isProduction(), name); XCTAssertTrue(Env.isProduction(), name)
            }
            Env.set("LYN_ENV", ""); Env.set("APP_ENV", "staging")
            XCTAssertTrue(Env.isProduction())
            for start in [{ _ = try app.enableStudio() }, { _ = try app.hot() }, { _ = try app.enableAdmin() }] as [() throws -> Void] {
                XCTAssertThrowsError(try start()) { XCTAssertTrue($0.localizedDescription.hasSuffix(". APP_ENV=staging counts as production. Where you develop, write local, development or test"), $0.localizedDescription) }
            }
            Env.set("LYN_ENV", "development")
            XCTAssertFalse(Env.isProduction(), "LYN_ENV goes first")
        }
        let lines = said.split(separator: "\n").filter { $0.contains("counts as production") }.map(String.init)
        XCTAssertEqual(lines.first, "[lyn] LYN_ENV=staging counts as production. Where you develop, write local, development or test")
        XCTAssertEqual(lines.count, 8, "one for each name, however often it is asked: \(said)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("[lyn] LYN_ENV=stag?[2J ") } && !said.contains("\u{1B}"))
    }

    /// What is written on standard error meanwhile.
    private func onStandardError(_ work: () throws -> Void) throws -> String {
        let file = try folder() + "/stderr", before = dup(2)
        let to = open(file, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        fflush(nil); dup2(to, 2); close(to)
        defer { fflush(nil); dup2(before, 2); close(before) }
        try work()
        fflush(nil)
        return try String(contentsOfFile: file, encoding: .utf8)
    }

    func testStudioHidesTheMiddleOfSecretsAndRevealsThemOnlyToItsOwnPage() throws {
        // By character, not byte; short values hidden whole
        XCTAssertEqual(Env.maskMiddle("sk_live_0123456789abcdef3f9a"), "sk_l••••••••3f9a")
        XCTAssertEqual(Env.maskMiddle("abcdefxyyz"), "ab••••••••yz")
        XCTAssertEqual(Env.maskMiddle("short"), "••••••••")
        XCTAssertEqual(Env.maskMiddle("ééabcdefüü"), "éé••••••••üü")
        XCTAssertEqual(Env.maskMiddle("ééééééé"), "••••••••", "7 characters, 14 bytes: hidden whole")

        let secret = "sk_live_0123456789abcdef3f9a"
        let dir = try folder([".env": "APP_NAME=Lyn Swift\nSTRIPE_SECRET=\(secret)\nEMPTY_TOKEN=\n"])
        Env.load(dir + "/.env")
        setenv("LYN_TEST_PROCESS_TOKEN", "from-the-process-1234", 1)
        defer { unsetenv("LYN_TEST_PROCESS_TOKEN") }
        let rows = Dictionary(uniqueKeysWithValues: Env.partlyMasked().map { ($0.key, ($0.value, $0.masked)) })
        XCTAssertEqual(rows["STRIPE_SECRET"]?.0, "sk_l••••••••3f9a")
        XCTAssertEqual(rows["STRIPE_SECRET"]?.1, true)
        XCTAssertEqual(rows["APP_NAME"]?.0, "Lyn Swift")
        XCTAssertEqual(rows["APP_NAME"]?.1, false)
        XCTAssertEqual(rows["EMPTY_TOKEN"]?.0, "(empty)")
        XCTAssertEqual(Env.masked().first { $0.key == "STRIPE_SECRET" }?.value, "••••••••", "the old API is unchanged")

        let app = LynApp(routes: RouteTable())
        _ = try app.enableStudio()
        let tester = AppTester(app)
        let overview = tester.get("/_lyn/studio/api/overview")
        try overview.assertOk()
        XCTAssertFalse(overview.body.contains(secret), "the overview never carries a secret's full value")
        XCTAssertTrue(overview.body.contains("sk_l••••••••3f9a"))

        let studio = ["X-Lyn-Studio": "1"]
        let reveal = tester.postJson("/_lyn/studio/api/env/reveal", ["key": .string("STRIPE_SECRET")], headers: studio)
        try reveal.assertOk()
        XCTAssertEqual(try reveal.json()["value"]?.stringValue, secret)
        XCTAssertEqual(tester.get("/_lyn/studio/api/env/reveal", headers: studio).status, 405)
        XCTAssertEqual(tester.postJson("/_lyn/studio/api/env/reveal", ["key": .string("STRIPE_SECRET")]).status, 403)
        var crossSite = studio
        crossSite["Sec-Fetch-Site"] = "cross-site"
        XCTAssertEqual(tester.postJson("/_lyn/studio/api/env/reveal", ["key": .string("STRIPE_SECRET")], headers: crossSite).status, 403)
        var foreign = studio
        foreign["Origin"] = "https://evil.example"
        XCTAssertEqual(tester.postJson("/_lyn/studio/api/env/reveal", ["key": .string("STRIPE_SECRET")], headers: foreign).status, 403)
        // Only values loaded from .env, not the process environment
        XCTAssertEqual(tester.postJson("/_lyn/studio/api/env/reveal", ["key": .string("LYN_TEST_PROCESS_TOKEN")], headers: studio).status, 404)
        XCTAssertEqual(tester.postJson("/_lyn/studio/api/env/reveal", ["key": .string("PATH")], headers: studio).status, 404)
        XCTAssertEqual(tester.postJson("/_lyn/studio/api/env/reveal", ["key": .string("")], headers: studio).status, 404)
    }

    func testNewLeavesAnAppThatIsThereAlone() throws {
        let dir = try folder([".env": "APP_KEY=mine\n", "ui/pages/index.lyns": "mine"])
        XCTAssertThrowsError(try CliApplication.scaffoldProject(at: dir)) { e in
            XCTAssertTrue(e.localizedDescription.contains(".env, keep, ui already"), e.localizedDescription)
        }
        XCTAssertEqual(CliApplication.run(args: ["lyns", "new", dir]), 1)
        XCTAssertEqual(try String(contentsOfFile: dir + "/.env", encoding: .utf8), "APP_KEY=mine\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/lyn.json"))
        // So is any other folder with files
        XCTAssertEqual(CliApplication.run(args: ["lyns", "new", try folder(["README.md": "x"])]), 1)
    }

    /// The console's page runs a function where only the console can: /_lyn/rpc doesn't know it.
    func testTheConsolesPageRunsAdminFunctions() throws {
        ServerRegistry.register(ServerRegistry.Entry(name: "add", params: [RpcParamSpec("n", type: .int), RpcParamSpec("x", type: .double)], exposed: false) { _, a in .string("\(a["n"]!) \(a["x"]!)") })
        Admin.registerCompiled(id: "add", spec: AdminSpec(type: .form), params: [RpcParamSpec("n", type: .int), RpcParamSpec("x", type: .double)], attributes: HandlerAttributes())
        let app = LynApp()
        try app.enableAdmin()
        let t = AppTester(app)
        let h = [AdminPanel.headerName: "1"]
        let item = try t.get("/_lyn/admin/api/schema", headers: h).json()["items"]?[0]
        XCTAssertEqual(item?["kind"], "admin_rpc", "the page asks the console, not /_lyn/rpc")
        // The form reads a number as one, by its type
        XCTAssertEqual(item?["params"]?.arrayValue?.map { $0["valueType"] }, ["int", "float"])
        try t.postJson("/_lyn/admin/api/invoke", ["id": "add", "args": ["n": 2, "x": 1.5]], headers: h).assertJsonPath("result", "2 1.5")
    }

    func testEveryStatementOfAMigrationRuns() throws {
        try Db.connect("sqlite::memory:")
        let dir = try folder(["1_a.sql": """
        -- up
        -- The people; all of them
        CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT DEFAULT 'a;b');
        /* and a trigger; */ CREATE TABLE log (name TEXT);
        -- download counts are elsewhere
        CREATE TRIGGER t AFTER INSERT ON people BEGIN
            INSERT INTO log VALUES (NEW.name); -- keep it
            INSERT INTO log VALUES ('it''s -- fine');
        END;
        INSERT INTO people (id) VALUES (1)
        -- Down
        -- first the trigger
        DROP TABLE people;
        DROP TABLE log;
        """])
        XCTAssertEqual(try Migrator.migrate(directory: dir), ["1_a.sql"])
        XCTAssertEqual(try Db.table("log").get().map { $0["name"] }, ["a;b", "it's -- fine"])
        XCTAssertEqual(try Migrator.rollback(directory: dir), ["1_a.sql"])
        XCTAssertFalse(Schema.hasTable("people") || Schema.hasTable("log"))
        // One that fails leaves nothing, and says where
        let bad = try folder(["1.sql": "CREATE TABLE x (id INTEGER);\n-- the next one\nCREATE TABEL y (id INTEGER);\n"])
        XCTAssertThrowsError(try Migrator.migrate(directory: bad)) { XCTAssertTrue($0.localizedDescription.contains("CREATE TABEL y"), $0.localizedDescription) }
        XCTAssertFalse(Schema.hasTable("x"))
    }

    private enum People {
        static let repo: ModelRepo = ModelRepo(ModelSchema(table: "people", hidden: ["password"], casts: ["admin": .bool], softDeletes: true, relations: [
            "posts": .hasMany({ Posts.repo }, foreignKey: "person_id"), "last": .hasOne({ Posts.repo }, foreignKey: "person_id"),
            "teams": .belongsToMany({ Teams.repo }, pivotTable: "team_people", foreignPivotKey: "person_id", relatedPivotKey: "team_id")
        ]))
    }
    private enum Posts { static let repo: ModelRepo = ModelRepo(ModelSchema(table: "posts", hidden: ["draft"], softDeletes: true, relations: ["author": .belongsTo({ People.repo }, foreignKey: "person_id")])) }
    private enum Teams { static let repo: ModelRepo = ModelRepo(ModelSchema(table: "teams", hidden: ["code"])) }

    func testRelatedRowsHaveTheirModelsHiddenColumns() throws {
        try Db.connect("sqlite::memory:")
        try Db.connection().executeScript("""
        CREATE TABLE people (id INTEGER, name TEXT, password TEXT, admin INTEGER, deleted_at TEXT);
        CREATE TABLE posts (id INTEGER, person_id INTEGER, title TEXT, draft TEXT, deleted_at TEXT);
        CREATE TABLE teams (id INTEGER, name TEXT, code TEXT); CREATE TABLE team_people (person_id INTEGER, team_id INTEGER);
        INSERT INTO people VALUES (1, 'Ann', 'S3CRET', 1, NULL), (2, 'Bo', 'S3CRET', 0, '2026-01-01');
        INSERT INTO posts VALUES (1, 1, 'one', 'S3CRET', NULL), (2, 1, 'two', 'S3CRET', NULL), (3, 1, 'gone', 'S3CRET', '2026-01-01'), (4, 2, 'of Bo', 'S3CRET', NULL);
        INSERT INTO teams VALUES (7, 'red', 'S3CRET'); INSERT INTO team_people VALUES (1, 7);
        """)
        let posts = try Posts.repo.with("author").orderBy("id").get().map { $0.toValue() }
        XCTAssertEqual(posts.map { $0["author"]?["name"] }, ["Ann", "Ann", nil], "Bo is deleted")
        XCTAssertEqual(posts[0]["author"]?["admin"], true, "casts")
        let people = try People.repo.with("posts", "last", "teams").get().map { $0.toValue() }
        XCTAssertEqual(people[0]["posts"]?.arrayValue?.map { $0["title"] }, ["one", "two"])
        XCTAssertEqual(people[0]["last"]?["title"], "two")
        XCTAssertEqual(people[0]["teams"]?[0]?["name"], "red")
        XCTAssertFalse(LynValue.array(posts + people).toJSONString().contains("S3CRET"), "a hidden column of a related row")
    }

    func testASessionInUseGoesOnInTheBrowserToo() throws {
        Session.configure(ttlSeconds: 6)
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(pattern: "/in", name: "in") { r, _ in Auth.login(["id": 1], request: r); return Response.text("in") })
        app.routes.addEndpoint(EndpointRoute(pattern: "/who", name: "who") { _, _ in Response.text(Auth.id() ?? "nobody") })
        let t = AppTester(app)
        let first = t.get("/in").header("Set-Cookie") ?? ""
        XCTAssertTrue(first.contains("Max-Age=6"), first)
        XCTAssertNil(t.get("/who").header("Set-Cookie"), "not with every answer")
        Thread.sleep(forTimeInterval: 0.6)
        let later = t.get("/who")
        XCTAssertEqual(later.body, "1")
        XCTAssertEqual(later.header("Set-Cookie"), first, "the same cookie, for another 6 seconds")
    }

    func testATaskWithAWrongTimeIsAnErrorAndNeverRuns() throws {
        let ran = Locked(0)
        let wrong = [
            Schedule.call("typo", expression: "0 8 * * mon") { ran.withLock { $0 += 1 } }, Schedule.call("short", expression: "8 *") { ran.withLock { $0 += 1 } },
            Schedule.call("zone") { ran.withLock { $0 += 1 } }.everyMinute().timezone("Europe/Berln"), Schedule.call("day") { ran.withLock { $0 += 1 } }.weeklyOn(9)
        ]
        for t in wrong {
            XCTAssertNotNil(t.problem, t.name)
            XCTAssertFalse(t.isDue())
        }
        let results = Schedule.runDue()
        XCTAssertEqual(ran.current, 0)
        XCTAssertEqual(results.map(\.status), Array(repeating: "failed", count: 4))
        // The app says so, and starts: nobody is without a site because of one task's time
        let said = Locked<[String]>([])
        ErrorLog.use { error, place in said.withLock { $0.append("\(place): \(error.localizedDescription)") } }
        defer { ErrorLog.use(nil) }
        let app = LynApp(), server = try app.serve(port: 0, blocking: false)
        XCTAssertEqual(AppTester(origin: "http://127.0.0.1:\(server.boundPort)").get("/none").status, 404); withExtendedLifetime(app) { server.stop() }
        XCTAssertEqual(said.current.count, 4); XCTAssertTrue(said.current.first?.hasPrefix("schedule: Scheduled task 'typo' never runs: Invalid cron") ?? false, "\(said.current)")
        XCTAssertThrowsError(try Schedule.check()) { XCTAssertTrue($0.localizedDescription.contains("'typo': Invalid cron"), $0.localizedDescription) }
        for text in ["* * * *", "/ * * * *", "*/0 * * * *", "5-1 * * * *", "60 * * * *", ""] { XCTAssertNotNil(Schedule.call("x") {}.cron(text).problem, text) }
        // The newest time counts, and a zone that there isn't stays wrong whatever the time
        XCTAssertNil(Schedule.call("x", expression: "bad") {}.daily().problem); XCTAssertNil(Schedule.call("x") {}.timezone("Mars").timezone("UTC").problem)
        XCTAssertTrue(Schedule.call("x") {}.timezone("Mars").cron("0 8 * * *").problem?.contains("time zone 'Mars'") ?? false)
        XCTAssertNoThrow(try { Schedule.reset(); try Schedule.check() }())
    }

    func testTheMercureHubGetsTheEventAsItIs() throws {
        let asked = Locked<Data>(Data())
        Outbound.mock { _, _, _, body in asked.current = body ?? Data(); return Outbound.HTTPResult(status: 200) }
        Live.useMercure(hubUrl: "https://hub.example.com/.well-known/mercure", publisherKey: String(repeating: "k", count: 32))
        let event = Live.publish(channel: "a&b", payload: ["text": "1+1 = 2 & 100%"])
        let fields = Request.parseQueryString(String(decoding: asked.current, as: UTF8.self))
        XCTAssertEqual(fields["topic"], "https://lyn.local/live/a&b")
        XCTAssertEqual(try LynValue.parseJSON(fields["data"] ?? ""), event.toLynValue())
        XCTAssertEqual(fields["private"], "on")
        let hub = MercureLiveTransport(hubUrl: "https://h", publisherKey: "k").hubConnection(for: ["a&b"])
        XCTAssertEqual(Request.parseQueryString(String((hub.hubUrl ?? "").dropFirst(10)))["topic"], "https://lyn.local/live/a&b")
    }

    func testAPermissionsLabelReachesTheConsole() throws {
        let project = LynProject(rootDir: try folder(["ui/a.lyns": """
        @Permission("orders.view", label: "See orders", group: "Shop", description: "The list")
        func List() -> LynNode { return (<p permission="orders.delete">x</p>) }
        """]))
        try project.refresh(force: true)
        let all = Dictionary(uniqueKeysWithValues: Permissions.discoverInProject(project).map { ($0.key, $0) })
        XCTAssertEqual([all["orders.view"]?.label, all["orders.view"]?.category, all["orders.view"]?.description], ["See orders", "Shop", "The list"])
        XCTAssertEqual([all["orders.delete"]?.label, all["orders.delete"]?.category], ["Orders Delete", "Orders"])
    }

    /// The server reads one message after another from its input, as they arrive.
    func testTheLanguageServerReadsEveryMessage() throws {
        func frame(_ s: String) -> Data { Data("Content-Length: \(s.utf8.count)\r\n\r\n\(s)".utf8) }
        let messages = (0..<20).map { "{\"id\":\($0),\"text\":\"\(String(repeating: "€x", count: $0 * 7))\"}" }
        var buffer = Data(), got: [String] = []
        let all = messages.reduce(Data()) { $0 + frame($1) }
        for at in stride(from: 0, to: all.count, by: 37) {
            buffer.append(all[at..<min(at + 37, all.count)])
            while let (payload, consumed) = LspServer.extractFrame(from: buffer) {
                got.append(String(decoding: payload, as: UTF8.self))
                buffer.removeFirst(consumed)
            }
        }
        XCTAssertEqual(got, messages)
        XCTAssertNil(LspServer.extractFrame(from: Data("Content-Length: 9223372036854775807\r\n\r\nx".utf8)))
    }

    func testNavigationOfLynJson() throws {
        func page(_ json: String, hot: Bool = false) throws -> String {
            let app = LynApp(project: LynProject(rootDir: try folder(["lyn.json": json])))
            ComponentRegistry.register(ComponentRegistry.Entry(name: "Plain", renderer: { _, _ in "<p>x</p>" }))
            app.routes.addPage(PageRoute(pattern: "/", componentName: "Plain"))
            if hot { try app.hot() }
            return AppTester(app).get("/").body
        }
        XCTAssertTrue(try page("{}").contains("content=\"spa\""))
        let mpa = try page("{\"navigation\": \"mpa\"}")
        XCTAssertTrue(mpa.contains("content=\"mpa\""))
        XCTAssertFalse(mpa.contains("<script"), "a static page has no script")
        let hot = try page("{\"navigation\": \"mpa\"}", hot: true)
        XCTAssertTrue(hot.contains("part=nav") && hot.contains("part=hmr"), "hot reloading needs the nav module")
    }

    /// Studio's page reads these names: what it asks for has to be in the answers.
    func testStudiosPageGetsWhatItShows() throws {
        let dir = try folder(["database/migrations/1_a.sql": "CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT);\n-- down\nDROP TABLE people;\n", "ui/a.lyns": "func A() -> LynNode { return (<p>x</p>) }\n"])
        try Db.connect("sqlite::memory:")
        let app = LynApp(project: LynProject(rootDir: dir))
        try app.enableStudio()
        app.routes.addEndpoint(EndpointRoute(pattern: "/people", name: "people") { _, _ in Response.json(.int(Int64(try Db.table("people").count()))) })
        let t = AppTester(app), h = [Studio.headerName: "1"]
        func api(_ path: String) throws -> LynValue { try t.get("/_lyn/studio/api/" + path, headers: h).assertOk().json() }
        XCTAssertEqual(try api("migrations")["migrations"], [["migration": "1_a.sql", "status": "pending", "batch": nil, "ran_at": nil]])
        try t.postJson("/_lyn/studio/api/migrations/run", [:], headers: h).assertOk()
        XCTAssertEqual(try api("migrations")["migrations"]?[0]?["status"], "ran")
        XCTAssertNotNil(try api("migrations")["migrations"]?[0]?["ran_at"]?.stringValue)
        try Db.table("people").insert(["name": "Ann"])
        let rows = try api("db/rows?table=people")
        XCTAssertEqual(rows["columns"]?.arrayValue?.map { $0["name"] }, ["id", "name"])
        XCTAssertEqual(rows["items"], [["id": 1, "name": "Ann"]])
        XCTAssertEqual(try api("db/tables")["tables"]?.arrayValue?.first { $0["name"] == "people" }?["columns"]?[1]?["name"], "name")
        // Jobs
        Queue.register("ok") { _, job in job.progress(40, message: "on it") }
        try Queue.dispatch("ok", payload: ["a": 1])
        try Queue.dispatch("nope", maxAttempts: 1)
        var queue = try api("queue")
        XCTAssertEqual(queue["jobs"]?.arrayValue?.map { $0["name"] }, ["nope", "ok"])
        XCTAssertEqual(queue["jobs"]?[1]?["payload"], ["a": 1])
        try t.postJson("/_lyn/studio/api/queue/work", [:], headers: h).assertJsonPath("processed", 2)
        queue = try api("queue")
        XCTAssertEqual(queue["jobs"], [])
        XCTAssertEqual(Set(queue["progress"]?.arrayValue?.compactMap { $0["status"]?.stringValue } ?? []), ["completed", "failed"])
        XCTAssertNotNil(queue["progress"]?[0]?["jobId"]?.intValue)
        try t.postJson("/_lyn/studio/api/queue/forget", ["all": true], headers: h).assertJsonPath("removed", 1)
        XCTAssertEqual(try api("queue")["failed"], [])
        // Requests
        _ = t.get("/people")
        let entry = try api("profiler")["entries"]?.arrayValue?.first { $0["uri"] == "/people" }
        XCTAssertEqual(entry?["queryCount"], 1)
        XCTAssertNotNil(entry?["totalSqlMs"]?.doubleValue)
        XCTAssertEqual(entry?["route"]?["handler"], "people")
        XCTAssertEqual(entry?["queries"]?[0]?["rows"], 1)
        XCTAssertNotNil(entry?["response"]?["size"]?.intValue)
        XCTAssertNotNil(entry?["time"]?.stringValue)
        XCTAssertEqual(try api("overview")["lastCompile"]?["totalFiles"], 1)
    }

    func testBuildErrorsInBothFormsOfSwiftsTools() {
        let errors = AppBuilder.errors("""
        [1/3] Compiling App
        /a b/ui/x.lyns:5:13: error: cannot find 'y' in scope
        \u{1B}[1merror: \u{1B}[0m/a b/app/Hits.swift:11:1 extraneous '}' at top level: FixIt(sourceRange: XCBuild.SwiftBuildMessage(path: "/a b/app/Hits.swift", startLine: 11
        error: /a b/app/Hits.swift:11:1 extraneous '}' at top level
        error: SwiftDriver App normal arm64 failed with a nonzero exit code. Command line:     cd /a b/app
        error: Build failed
        """)
        XCTAssertEqual(errors.map { "\($0.file):\($0.line) \($0.message)" }, ["/a b/ui/x.lyns:5 cannot find 'y' in scope", "/a b/app/Hits.swift:11 extraneous '}' at top level"])
    }

    private func lyns(_ args: String...) throws -> (status: Int32, text: String) {
        // (what the command prints)
        let pipe = Pipe(), out = dup(1), err = dup(2)
        fflush(nil)
        dup2(pipe.fileHandleForWriting.fileDescriptor, 1); dup2(pipe.fileHandleForWriting.fileDescriptor, 2)
        let status = CliApplication.run(args: ["lyns"] + args)
        fflush(nil)
        dup2(out, 1); dup2(err, 2); close(out); close(err)
        try pipe.fileHandleForWriting.close()
        return (status, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func testListHasTheEndpointsAndWhatCanBeCalled() throws {
        let dir = try folder(["ui/a.lyns": """
        @Route("POST", "/api/x")
        @Auth
        func x() -> Int { return 1 }
        func inner() -> Int { return 2 }
        func save() -> Int { return inner() }
        @Route("/a")
        func A() -> LynNode { var n = state(0); return (<p onClick={() => n = save()}>{n}</p>) }
        """])
        let json = try LynValue.parseJSON(lyns("list", dir, "--json").text)
        XCTAssertEqual(json["pages"], [["path": "/a", "component": "A"]])
        XCTAssertEqual(json["endpoints"], [["method": "POST", "path": "/api/x", "name": "x"]])
        XCTAssertEqual(json["rpcs"], ["save"])
        XCTAssertTrue(try lyns("list", dir).text.contains("POST /api/x -> x @Auth"))
    }

    func testCommandsAndTheirFolders() throws {
        for command in ["check", "list"] {
            let r = try lyns(command, "/nowhere/at/all")
            XCTAssertEqual(r.status, 1, command)
            XCTAssertTrue(r.text.contains("No such folder"), r.text)
        }
        let dir = try folder()
        let files = FileManager.default
        try "{}".write(toFile: dir + "/lyn.json", atomically: true, encoding: .utf8)
        XCTAssertEqual(try lyns("make:model", "Post", dir, "-m").status, 0)
        XCTAssertTrue(files.fileExists(atPath: dir + "/app/models/Post.swift"))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: dir + "/database/migrations").count, 1)
        XCTAssertEqual(try lyns("make:migration", "more", dir).status, 0)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: dir + "/database/migrations").count, 2)
        // What is there stays
        XCTAssertEqual(try lyns("make", "Card", dir).status, 0)
        try "mine".write(toFile: dir + "/ui/components/Card.lyns", atomically: true, encoding: .utf8)
        XCTAssertEqual(try lyns("make", "Card", dir).status, 1)
        XCTAssertEqual(try lyns("make:model", "Post", dir).status, 1)
        XCTAssertEqual(try String(contentsOfFile: dir + "/ui/components/Card.lyns", encoding: .utf8), "mine")
        XCTAssertEqual(try lyns("make", "Card", dir, "--force").status, 0)
        // A bundle into the current folder
        let here = files.currentDirectoryPath
        defer { files.changeCurrentDirectoryPath(here) }
        files.changeCurrentDirectoryPath(dir)
        XCTAssertEqual(try lyns("ui:export", "ui/components/Card.lyns", "--out=card.json").status, 0)
        XCTAssertTrue(files.fileExists(atPath: "card.json"))
    }

    // MARK: Access Control in the console

    private func console(_ config: AdminPanelConfig = AdminPanelConfig()) throws -> (as: ([String: LynValue]) -> AppTester, call: (AppTester, String, String, LynValue) -> TestResponse) {
        let app = LynApp()
        try app.enableAdmin(config)
        let h = [AdminPanel.headerName: "1"]
        return (as: { user in
            let t = AppTester(app)
            app.routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/sign-in", name: "sign_in") { r, args in
                Auth.login(args, request: r); Session.put(AdminPanel.sessionAuthKey, .object(args)); return Response.text("in")
            })
            _ = t.postJson("/sign-in", .object(user))
            return t
        }, call: { t, method, path, body in t.request(method: method, uri: "/_lyn/admin/api/" + path, headers: h.merging(["Content-Type": "application/json"]) { $1 }, body: method == "GET" ? Data() : body.toJSONData()) })
    }

    /// Getting into the console is one thing, deciding who may do what another: nobody hands out what they don't hold.
    func testNobodyGivesThemselvesPermissions() throws {
        try Db.connect("sqlite::memory:")
        let support = try Permissions.createRole(name: "Support", permissions: ["support.console", "orders.view"])
        let manager = try Permissions.createRole(name: "Manager", permissions: ["support.console", "admin.rbac", "orders.*"])
        let boss = try Permissions.createRole(name: "Boss", permissions: ["*"])
        let bosses = try Permissions.createUserGroup(name: "Bosses", roleIds: [boss.id], memberIds: ["1"])
        let c = try console(AdminPanelConfig(ability: "support.console"))
        let ann = c.as(["id": 7, "role": "support"]), max = c.as(["id": 8, "role": "manager"]), root = c.as(["id": 1, "role": "boss"]), admin = c.as(["id": 9, "role": "admin", "permissions": ["support.console"]])
        // In the console, and no more
        XCTAssertEqual(c.call(ann, "GET", "schema", nil).status, 200)
        XCTAssertEqual(try c.call(ann, "GET", "schema", nil).json()["features"]?.arrayValue?.contains("rbac"), false, "the page hides what is refused")
        XCTAssertEqual(try c.call(max, "GET", "schema", nil).json()["features"]?.arrayValue?.contains("rbac.inspect"), true)
        for (method, path, body) in [
            ("GET", "rbac", nil), ("GET", "rbac/inspect?userId=1", nil), ("POST", "rbac/roles", ["name": "Mine", "permissions": ["*"]]), ("POST", "rbac/roles", ["id": .int(Int64(support.id)), "name": "Support", "permissions": ["*"]]),
            ("POST", "rbac/roles", ["name": "Empty", "permissions": []]), ("POST", "rbac/groups", ["name": "G", "roleIds": [.int(Int64(boss.id))], "memberIds": ["7"]]), ("DELETE", "rbac/roles", ["id": .int(Int64(boss.id))]), ("POST", "rbac/permissions", ["key": "x.y"])
        ] as [(String, String, LynValue)] { XCTAssertEqual(c.call(ann, method, path, body).status, 403, "\(method) \(path)") }
        XCTAssertEqual(Set(Permissions.allRoles().map(\.name)), ["Support", "Manager", "Boss"])
        XCTAssertFalse(Permissions.allowed("orders.delete", user: ["id": 7, "role": "support"]))
        // admin.rbac: within what they hold themselves
        XCTAssertEqual(c.call(max, "GET", "rbac", nil).status, 200)
        XCTAssertEqual(c.call(max, "POST", "rbac/roles", ["name": "Clerk", "permissions": ["orders.view", "orders.edit"]]).status, 200)
        for (path, body) in [
            ("rbac/roles", ["name": "All", "permissions": ["*"]]), ("rbac/roles", ["name": "Or", "permissions": ["orders.view|billing.pay"]]), ("rbac/roles", ["id": .int(Int64(manager.id)), "name": "Manager", "permissions": ["admin.rbac", "billing.*"]]),
            ("rbac/roles", ["id": .int(Int64(boss.id)), "name": "Boss", "permissions": []]), ("rbac/groups", ["name": "Us", "roleIds": [.int(Int64(boss.id))], "memberIds": ["8"]]), ("rbac/groups", ["id": .int(Int64(bosses.id)), "name": "Bosses", "roleIds": [], "memberIds": ["8"]])
        ] as [(String, LynValue)] { XCTAssertEqual(c.call(max, "POST", path, body).status, 403, "\(body)") }
        // A name that is taken isn't a way in either
        XCTAssertEqual(c.call(max, "POST", "rbac/roles", ["name": "Boss", "permissions": ["orders.view"]]).status, 422)
        XCTAssertEqual(c.call(max, "POST", "rbac/groups", ["name": "Bosses", "roleIds": [], "memberIds": ["8"]]).status, 422)
        for path in ["rbac/roles", "rbac/groups"] { XCTAssertEqual(c.call(max, "DELETE", path, ["id": .int(Int64(path == "rbac/roles" ? boss.id : bosses.id))]).status, 403, path) }
        XCTAssertEqual(Permissions.allRoles().first { $0.id == boss.id }?.permissions, ["*"])
        XCTAssertEqual(Permissions.allGroups().first?.memberIds, ["1"])
        // Full access: everything, and an admin's role
        XCTAssertEqual(c.call(root, "POST", "rbac/roles", ["name": "Second boss", "permissions": ["*"]]).status, 200)
        XCTAssertEqual(c.call(admin, "POST", "rbac/groups", ["name": "Staff", "roleIds": [.int(Int64(boss.id))], "memberIds": []]).status, 200)
        XCTAssertEqual(c.call(admin, "GET", "rbac/roles", nil).status, 405)
    }

    func testTheInspectorShowsWhoSomebodyIsAndNoMore() throws {
        try Db.connect("sqlite::memory:")
        try Db.connection().executeScript("CREATE TABLE users (id INTEGER, name TEXT, email TEXT, password TEXT, role TEXT, api_token TEXT); INSERT INTO users VALUES (5, 'Ann', 'ann@example.com', 'hash', 'member', 'S3CRET'), (1, 'Root', 'root@example.com', 'hash', 'admin', '');")
        let c = try console()
        let root = c.as(["id": 1, "role": "admin"])
        XCTAssertEqual(c.call(root, "POST", "dev-login", ["id": 1]).status, 200)
        let r = c.call(root, "GET", "rbac/inspect?userId=5", nil)
        XCTAssertEqual(try r.json()["user"]?["email"], "ann@example.com")
        XCTAssertFalse(r.body.contains("S3CRET"))
    }

    /// Behind a web server each visitor has a counter of their own, which a header of theirs doesn't change.
    func testSignInsAreCountedByVisitor() throws {
        let app = LynApp()
        Env.set("LYN_ADMIN_PASSWORD", "right")
        try app.enableAdmin()
        func signIn(_ password: String, _ forwarded: String) -> Int {
            AppTester(app).fromIp("10.0.0.1").postJson("/_lyn/admin/api/login", ["username": "admin", "password": .string(password)], headers: [AdminPanel.headerName: "1", "X-Forwarded-For": forwarded]).status
        }
        Request.trustProxies(["10.0.0.0/8"])
        for i in 0..<10 { XCTAssertEqual(signIn("wrong", "1.2.3.\(i), 203.0.113.9"), 401) }
        XCTAssertEqual(signIn("right", "203.0.113.9"), 429)
        XCTAssertEqual(signIn("right", "203.0.113.10"), 200, "somebody else")
        // Without trust the header says nothing
        Request.resetTrustedProxies()
        for i in 0..<10 { XCTAssertEqual(signIn("wrong", "1.2.3.\(i)"), 401) }
        XCTAssertEqual(signIn("right", "1.2.3.99"), 429)
    }

    // MARK: What visitors are told

    func testInternalErrorsStayInside() throws {
        try Db.connect("sqlite::memory:")
        let logged = Locked<[String]>([])
        ErrorLog.use { e, place in logged.withLock { $0.append("\(place): \(e.localizedDescription)") } }
        defer { ErrorLog.use(nil) }
        let app = LynApp()
        let fail: @Sendable () throws -> LynValue = { .array(try Db.table("secret_table").get().map { .object($0) }) }
        ServerRegistry.register(ServerRegistry.Entry(name: "f") { _, _ in try fail() })
        app.routes.addEndpoint(EndpointRoute(pattern: "/api/f", name: "e") { _, _ in Response.json(try fail()) })
        ComponentRegistry.register(ComponentRegistry.Entry(name: "P", renderer: { _, _ in "\(try fail())" }))
        app.routes.addPage(PageRoute(pattern: "/p", componentName: "P"))
        struct Broken: MiddlewareProtocol { func handle(_ r: Request, next: @escaping @Sendable (Request) throws -> Response) throws -> Response { r.path == "/m" ? Response.json(.array(try Db.table("secret_table").get().map { .object($0) })) : try next(r) } }
        app.use(Broken())
        Admin.register("i") { _, _ in try fail() }
        Admin.registerCompiled(id: "f", spec: AdminSpec(title: "f"), params: [], attributes: HandlerAttributes())
        Env.set("LYN_ADMIN_PASSWORD", "pw")
        Env.set("LYN_ENV", "production")
        Env.set("SESSION_SECURE_COOKIE", "false")
        try app.enableAdmin()
        let t = AppTester(app), h = [AdminPanel.headerName: "1"]
        try t.postJson("/_lyn/admin/api/login", ["username": "admin", "password": "pw"], headers: h).assertOk()
        let answers = [t.rpc("f"), t.get("/api/f"), t.get("/p"), t.get("/m"), t.postJson("/_lyn/admin/api/invoke", ["id": "i"], headers: h), t.postJson("/_lyn/admin/api/invoke", ["id": "f"], headers: h)]
        for (i, a) in answers.enumerated() where i != 0 || a.status != 404 {
            XCTAssertEqual(a.status, 500, "\(i)")
            XCTAssertFalse(a.body.contains("secret_table") || a.body.contains("SQL"), a.body)
        }
        XCTAssertEqual(logged.current.filter { $0.contains("secret_table") }.count, answers.filter { $0.status == 500 }.count, "\(logged.current)")
    }

    /// A job that takes its worker down with it is tried again by the next one, but not for ever.
    func testAJobWhoseWorkerDiesIsGivenUpInTheEnd() throws {
        ErrorLog.use { _, _ in }
        defer { ErrorLog.use(nil) }
        try Db.connect("sqlite::memory:")
        let ran = Locked(0)
        Queue.register("crash") { _, _ in ran.withLock { $0 += 1 } }
        Queue.register("fine") { _, _ in ran.withLock { $0 += 100 } }
        let id = try Queue.dispatch("crash", payload: ["a": 1], maxAttempts: 2, uniqueKey: "u")
        // A worker that had it, and died long ago
        func died(_ attempts: Int) throws { try Db.execute("UPDATE _lyn_jobs SET attempts = ?, reserved_by = 'dead', reserved_at = 5 WHERE id = ?", [.int(Int64(attempts)), .int(id)]) }
        try died(1)
        XCTAssertEqual(try Queue.work(), 1, "the second try")
        XCTAssertEqual(ran.current, 1)
        let again = try Queue.dispatch("crash", payload: ["a": 1], maxAttempts: 2, uniqueKey: "u")
        XCTAssertNotEqual(again, id)
        try Db.execute("UPDATE _lyn_jobs SET attempts = 2, reserved_by = 'dead', reserved_at = 5")
        try Queue.dispatch("fine")
        XCTAssertEqual(try Queue.work(), 1, "only the next job")
        XCTAssertEqual(ran.current, 101)
        XCTAssertEqual(Queue.failed().first?["error_message"], "The worker stopped while the job ran, 2 times")
        XCTAssertEqual(Queue.failed().first?["payload"], "{\"a\":1}")
        XCTAssertEqual(jobProgress(again)?["status"], "failed")
        XCTAssertNotEqual(try Queue.dispatch("crash", uniqueKey: "u"), again, "its key is free")
    }

    /// Accounts in memory, in the users table, and in a table of the app's own: who stands behind a thousand others is found too.
    func testAnAccountBehindAThousandOthersIsFound() throws {
        let zoe: [String: LynValue] = ["id": 5000, "mail": "Zoe@example.com", "role": "Admin"]
        let all = (1...1100).map { ["id": .int(Int64($0)), "mail": .string("c\($0)@example.com"), "role": "customer"] as [String: LynValue] } + [zoe]
        func check(_ what: String) {
            for email in ["Zoe@example.com", "zoe@EXAMPLE.com"] { XCTAssertEqual(Auth.account(email: email)?["id"], 5000, "\(what) \(email)") }
            XCTAssertEqual(Auth.account(id: "5000")?["mail"], "Zoe@example.com", what); XCTAssertNil(Auth.account(email: "zoe"), what); XCTAssertNil(Auth.account(id: "77777"), what)
            XCTAssertEqual(Auth.accounts(roles: ["admin", "owner"], limit: 50).map { $0["id"] }, [5000], what); XCTAssertEqual(Auth.accounts(roles: ["customer"], limit: 50).count, 50, what)
        }
        Auth.configure(identifierColumn: "mail", accountsLoader: { Array(all.prefix($0)) })
        check("in memory")
        for (table, loader) in [("users", false), ("staff", false), ("staff", true)] {
            Auth.reset(); Db.reset(); try Db.connect("sqlite::memory:")
            try Db.execute("CREATE TABLE \(table) (id INTEGER PRIMARY KEY, mail TEXT, role TEXT)")
            try Db.transaction { for one in all { try Db.table(table).insert(one) } }
            Auth.configure(table: table, identifierColumn: "mail")
            if loader { Auth.configure(userLoader: { _ in nil }) }
            check("\(table) \(loader)")
        }
        // (a table without roles has no administrators that could be told)
        Auth.reset(); Db.reset(); try Db.connect("sqlite::memory:"); try Db.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT)"); try Db.table("users").insert(["email": "a@b.example"])
        XCTAssertEqual(Auth.accounts(roles: ["admin", ""], limit: 50).count, 0)
    }

    /// The end of a job that can't be stored is stored later: the job doesn't run again.
    func testAFinishedJobDoesNotRunAgainWhenItsEndCouldNotBeStored() throws {
        let said = Locked<[String]>([])
        ErrorLog.use { _, place in said.withLock { $0.append(place) } }
        defer { ErrorLog.use(nil) }
        try Db.connect("sqlite::memory:")
        let ran = Locked<[String]>([])
        Queue.register("pay") { _, _ in
            ran.withLock { $0.append("pay") }
            try Db.execute("CREATE TRIGGER away BEFORE DELETE ON _lyn_jobs BEGIN SELECT RAISE(ABORT, 'away'); END")
        }
        Queue.register("next") { _, _ in ran.withLock { $0.append("next") } }
        let id = try Queue.dispatch("pay", uniqueKey: "u"); try Queue.dispatch("next")
        XCTAssertThrowsError(try Queue.work(), "no other job is taken before"); XCTAssertEqual(ran.current, ["pay"])
        XCTAssertEqual(said.current, ["job pay (#\(id)) is done, and that can't be stored yet"])
        try Db.execute("UPDATE _lyn_jobs SET reserved_at = 5 WHERE id = ?", [.int(id)]) // (long ago: another try is due)
        try Db.execute("DROP TRIGGER away")
        XCTAssertEqual(try Queue.work(), 1); XCTAssertEqual(ran.current, ["pay", "next"])
        XCTAssertEqual(jobProgress(id)?["status"], "completed"); XCTAssertEqual(Queue.failed().count, 0)
        XCTAssertNotEqual(try Queue.dispatch("pay", uniqueKey: "u"), id, "its key is free")
    }

    /// A worker waits for a database that is started again, and gives up when that takes too long.
    func testAWorkerWaitsForItsDatabase() throws {
        let said = Locked<[String]>([]), ran = Locked(0)
        ErrorLog.use { _, place in said.withLock { $0.append(place) } }
        defer { ErrorLog.use(nil); AppCommands.patience.current = 30 }
        let file = try folder() + "/app.sqlite"
        try Db.connect("sqlite:" + file)
        Queue.register("tea") { _, _ in ran.withLock { $0 += 1 } }
        try Queue.dispatch("tea")
        try Db.execute("CREATE TRIGGER away BEFORE UPDATE ON _lyn_jobs BEGIN SELECT RAISE(ABORT, 'away'); END")
        AppCommands.patience.current = 0.2
        XCTAssertThrowsError(try AppCommands.run("queue:work", ["--stop-when-empty"])) { XCTAssertTrue($0.localizedDescription.contains("away"), $0.localizedDescription) }
        AppCommands.patience.current = 20
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) { _ = try? Db.execute("DROP TRIGGER away") }
        XCTAssertEqual(try AppCommands.run("queue:work", ["--stop-when-empty"]), 0); XCTAssertEqual(ran.current, 1)
        XCTAssertEqual(said.current, ["queue:work, which tries again for 0 seconds", "queue:work, which tries again for 20 seconds"], "said once for each time it is away")
    }

    /// A job without what it was given can only do harm. Its text is kept, for who looks at the failed jobs.
    func testAJobWhosePayloadCantBeReadDoesNotRun() throws {
        ErrorLog.use { _, _ in }
        defer { ErrorLog.use(nil) }
        try Db.connect("sqlite::memory:")
        let ran = Locked<[LynValue]>([])
        Queue.register("send") { p, _ in ran.withLock { $0.append(p["to"] ?? "nobody") } }
        let broken = ["{\"to\":\"ann\",", "[1]", ""]
        for text in broken { try Db.execute("UPDATE _lyn_jobs SET payload = ? WHERE id = ?", [.string(text), .int(try Queue.dispatch("send", payload: ["to": "x"], maxAttempts: 2))]) }
        try Queue.dispatch("send", payload: ["to": "ben"])
        XCTAssertEqual(try Queue.work(), 4); XCTAssertEqual(ran.current, ["ben"], "it doesn't keep the next one from running")
        XCTAssertEqual(Queue.failed().count, 0, "a try, as any other")
        try Db.execute("UPDATE _lyn_jobs SET available_at = 0")
        XCTAssertEqual(try Queue.work(), 3); XCTAssertEqual(ran.current, ["ben"])
        XCTAssertEqual(Queue.failed().compactMap { $0["payload"]?.stringValue }, broken.reversed()); XCTAssertEqual(Queue.failed().first?["error_message"], "The payload of this job isn't a JSON object, so it can't run")
        // One that can't go back doesn't keep the others among the failed ones, and stays there itself
        try Db.execute("UPDATE _lyn_failed_jobs SET payload = '{\"to\":\"cat\"}' WHERE id = 3")
        XCTAssertThrowsError(try Queue.retryFailed()) { XCTAssertTrue($0.localizedDescription.contains("failed job 1 isn't a JSON object"), $0.localizedDescription) }
        try Queue.work(); XCTAssertEqual(ran.current, ["ben", "cat"]); XCTAssertEqual(Queue.failed().count, 2)
    }

    /// In development too: a page that shows a reason there would show another one when it is live.
    func testAPageReadsNoReasonOfAJobInDevelopment() throws {
        ErrorLog.use { _, _ in }
        defer { ErrorLog.use(nil) }
        for stage in ["development", "production"] {
            Env.set("LYN_ENV", stage); ServerRegistry.configure(debug: stage == "development")
            try Db.connect("sqlite::memory:")
            Queue.register("sql") { _, _ in _ = try Db.table("secret_table").get() }
            let id = try Queue.dispatch("sql", maxAttempts: 1)
            Live.channel("job:{id}") { _, _ in true }
            try Queue.work()
            XCTAssertEqual(jobProgress(id)?["error"], "The job failed", stage)
            XCTAssertFalse("\(jobProgress(id) ?? [:])".contains("secret_table"), stage)
            let live = Live.handle(Request(uri: "/_lyn/live?channels=job:\(id)")).bodyString
            XCTAssertTrue(live.contains("\"failed\"") && !live.contains("secret_table"), live)
        }
    }

    /// A browser whose connection broke asks for the address it began with, and says in a header what it has seen since.
    func testAStreamGoesOnBehindTheLastEventSeen() {
        Live.channel("news") { _, _ in true }
        for n in 1...4 { Live.publish(channel: "news", event: "n\(n)", payload: .null) }
        let ids = Live.transport.since(channels: ["news"], after: 0, limit: 9).events.map(\.id)
        func said(_ since: Int64, _ last: String?) -> [Bool] {
            let text = Live.handle(Request(uri: "/_lyn/live?channels=news&stream=1&since=\(since)", headers: last.map { ["last-event-id": $0] } ?? [:])).bodyString
            return (1...4).map { text.contains("n\($0)") }
        }
        XCTAssertEqual(said(ids[0], nil), [false, true, true, true]); XCTAssertEqual(said(ids[0], "\(ids[2])"), [false, false, false, true])
        XCTAssertEqual(said(ids[2], "\(ids[0])"), [false, false, false, true]); XCTAssertEqual(said(ids[0], "x"), [false, true, true, true])
    }

    func testAJobsProgressTellsNoSecrets() throws {
        let logged = Locked<[String]>([])
        ErrorLog.use { e, place in logged.withLock { $0.append("\(place) \(e.localizedDescription)") } }
        defer { ErrorLog.use(nil) }
        try Db.connect("sqlite::memory:")
        Queue.register("sql") { _, _ in _ = try Db.table("secret_table").get() }
        Queue.register("said") { _, _ in throw RpcError("The file is empty") }
        let a = try Queue.dispatch("sql", maxAttempts: 1), b = try Queue.dispatch("said", maxAttempts: 1)
        try Queue.work()
        XCTAssertEqual(jobProgress(a)?["error"], "The job failed")
        XCTAssertEqual(jobProgress(b)?["error"], "The file is empty")
        XCTAssertTrue(Queue.failed().contains { $0["error_message"]?.stringValue?.contains("secret_table") ?? false })
        XCTAssertTrue(logged.current[0].contains("job sql (#\(a), try 1 of 1)") && logged.current[0].contains("secret_table"), logged.current[0])
    }

    /// A channel is closed until a rule opens it, for this user, every time.
    func testALiveChannelWithARuleIsOnlyForThoseItLetsIn() throws {
        Live.channel("orders") { user, _ in user?["role"] == "staff" }
        Live.channel("inbox:{id}") { user, p in user?["id"]?.coercedString == p["id"] }
        let app = LynApp()
        func ask(_ channels: [String], _ user: [String: LynValue]?) -> Int {
            let t = AppTester(app)
            if let user { t.actingAs(user) }
            return t.live(channels: channels).status
        }
        let staff: [String: LynValue] = ["id": 1, "role": "staff"], ann: [String: LynValue] = ["id": 7, "role": "member"]
        XCTAssertEqual([ask(["orders"], nil), ask(["orders"], ann), ask(["orders"], staff)], [403, 403, 200])
        XCTAssertEqual([ask(["inbox:7"], nil), ask(["inbox:7"], ann), ask(["inbox:8"], ann)], [403, 200, 403])
        for c in ["orders:5", "Orders", "orders ", "xorders", "inbox:7:8", "inbox:", "inbox:7,orders", "_lyn_jobs", "job:1", "*", "%6frders"] { XCTAssertEqual(ask([c], ann), 403, c) }
        XCTAssertEqual(AppTester(app).actingAs(ann).get("/_lyn/live?channels=inbox:7,orders&stream=1").status, 403)
    }

    /// A mistake in lyn.json says where it is, rather than that the app runs without its bootstrap file.
    func testAMistakeInLynJsonHasItsLine() throws {
        let here = FileManager.default.currentDirectoryPath // (the app goes to its own folder)
        defer { _ = FileManager.default.changeCurrentDirectoryPath(here) }
        func problem(_ json: String) throws -> String? {
            let dir = try folder(["lyn.json": json, "ui/pages/index.lyns": "func Index() -> LynNode { return (<p>Hi</p>) }"])
            let project = LynProject(rootDir: dir), root = project.rootDir + "/"
            let found = project.check().first?.localizedDescription
            if project.config.problem != nil {
                XCTAssertEqual(CompiledApp.main(arguments: ["app", "--dir", dir, "--port", "1"], register: { _ in XCTFail("the app runs with \(json)") }), 1)
            }
            return found?.replacingOccurrences(of: root, with: "")
        }
        XCTAssertNil(try problem("{}"))
        XCTAssertNil(try problem("{\n \"$schema\": \"x\", \"pages\": \"ui/pages\", \"sources\": { \"ui\": \"App\" }, \"navigation\": \"mpa\"\n}\n"))
        XCTAssertEqual(try problem("{\n  \"pages\": \"ui/pages\",\n  \"navigation\": \"spa\",\n}")?.hasPrefix("lyn.json:4:1: Invalid JSON"), true)
        XCTAssertNil(try problem("{ \"bootstap\": \"app/bootstrap.swift\", \"theme\": 5 }"), "a key of another port's, or of a tool's")
        XCTAssertEqual(try problem("{\n\n \"navigation\": \"pjax\" }"), "lyn.json:3:2: \"navigation\" must be \"spa\" or \"mpa\", not \"pjax\"")
        XCTAssertEqual(try problem("{ \"pages\": true }"), "lyn.json:1:3: \"pages\" must be a folder, or false for none: \"pages\": \"ui/pages\"")
        XCTAssertNil(try problem("{ \"sources\": [\"ui\"] }"))
        XCTAssertEqual(try problem("{ \"sources\": 5 }")?.hasPrefix("lyn.json:1:3: \"sources\" must be the source folders"), true)
        XCTAssertEqual(try problem("{ \"public\": 4 }"), "lyn.json:1:3: \"public\" must be a folder, as a text: \"public\": \"…\"")
        XCTAssertEqual(try problem("{ \"bootstrap\": \"app/boot.swift\" }"), "lyn.json:1:3: There is no app/boot.swift")
        XCTAssertEqual(try problem("[]"), "lyn.json:1:1: lyn.json is an object: { … }")
    }

    /// An UPDATE or DELETE has no LIMIT, OFFSET, JOIN or GROUP BY: leaving one out would change every row that matches.
    func testChangesRefuseWhatTheyWouldLeaveOut() throws {
        let db = try Db.connect("sqlite::memory:")
        try db.execute("CREATE TABLE stock (id INTEGER PRIMARY KEY, sku TEXT, n INTEGER)")
        for sku in ["a", "b", "c"] { try Db.table("stock").insert(["sku": .string(sku), "n": 1]) }
        func some() -> QueryBuilder { Db.table("stock").where("n", 1) }
        func rows() throws -> [[LynValue?]] { try db.query("SELECT sku, n FROM stock ORDER BY id").map { [$0["sku"], $0["n"]] } }
        let parts: [(String, () -> QueryBuilder)] = [
            ("limit", { some().limit(1) }), ("offset", { some().offset(1) }),
            ("join", { some().join("stock", "stock.id", "=", "stock.id") }), ("groupBy", { some().groupBy("n") }),
        ]
        let changes: [(String, (QueryBuilder) throws -> Int)] = [
            ("update", { try $0.update(["sku": "x"]) }), ("delete", { try $0.delete() }),
            ("increment", { try $0.increment("n") }), ("decrement", { try $0.decrement("n") }),
        ]
        for (part, query) in parts {
            for (what, change) in changes {
                XCTAssertThrowsError(try change(query()), "\(what) after \(part)") {
                    let said = ($0 as? LynFrameworkError)?.message ?? ""
                    XCTAssertTrue(said.hasPrefix("\(what)() can't follow \(part)()") && said.contains("whereIn("), said)
                }
                XCTAssertEqual(try rows(), [["a", 1], ["b", 1], ["c", 1]], "\(what) after \(part) changed rows")
            }
        }
        // A read leaves no limit behind: the same query can be used for a change
        let q = some()
        _ = try q.first(); _ = try q.paginate(page: 2, perPage: 1)
        XCTAssertEqual(try q.get().count, 3)
        XCTAssertEqual(try Db.table("stock").whereIn("id", some().orderBy("id").limit(1).pluck("id")).delete(), 1)
        XCTAssertEqual(try q.orderBy("id").delete(), 2); XCTAssertEqual(try rows(), [])
    }
}
