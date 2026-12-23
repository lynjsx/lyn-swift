import XCTest
@testable import LynSwift

/// An app with something in every tab of Studio, in this program.
struct FullApp {
    static let secret = "abcdef123456"
    static let sha = String(repeating: "a1", count: 20)
    static let files: [String: String] = [
        "lyn.json": #"{ "name": "Contract", "sources": { "ui": "Contract.Ui" }, "bootstrap": "app/bootstrap.swift" }"#,
        ".env": "APP_NAME=Contract\r\nCONTRACT_TOKEN=\(secret)\r\n",
        "app/bootstrap.swift": "import LynSwift\nfunc bootstrap(_ app: LynApp) throws { Context.define(\"viewer\") { .null } }\n",
        "database/migrations/001_users.sql": "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT, role TEXT, password TEXT);\n-- down\nDROP TABLE users;\n",
        "database/migrations/002_notes.sql": "CREATE TABLE notes (id INTEGER PRIMARY KEY, title TEXT NOT NULL DEFAULT 'x', big INTEGER, data BLOB);\n-- down\nDROP TABLE notes;\n",
        "ui/pages/layout.lyns": """
        func Layout(children: LynNode) throws -> LynNode {
            let viewer = try Context.get("viewer")
            return (<main title={viewer.stringValue ?? ""}>{children}</main>)
        }
        """,
        "ui/pages/index.lyns": """
        func Index() -> LynNode {
            var cart: [String] = context("cart", [])
            var answer = state("")
            return (
                <section>
                    <Card title="Cart" count={cart.count} />
                    <button onClick={() => answer = greet("Ada", "secret words")}>{answer}</button>
                    <button onClick={() => cart.append("tea")}>Add</button>
                    <button onClick={() => addNote("x")}>Note</button>
                </section>
            )
        }
        """,
        "ui/pages/staff/[id].lyns": """
        @Auth("staff")
        @Middleware("audit")
        func Staff(id: Int) -> LynNode { return (<p>{id}</p>) }
        """,
        "ui/components/shop.lyns": """
        func Card(title: String, count: Int = 0) -> LynNode { return (<b>{title} {count}</b>) }
        func BuyButton() -> LynNode { return (<Card title="Buy" />) }
        """,
        "ui/api/notes.lyns": """
        func greet(name: String, password: String) -> String { return "Hello, \\(name)" }

        @Service("billing")
        func addNote(title: String) throws -> Int { return try db("notes").insert(["title": .string(title)]) }

        func counts() -> Int { return 1 }

        @Route("GET", "/api/notes/{id}")
        @RateLimit(max: 60, decaySeconds: 60)
        func note(id: Int, lang: String? = nil) -> Int { return id }
        """,
        "ui/api/admin.lyns": """
        @Admin(group: "Notes", type: .stats, title: "Counts", icon: "stats", order: 5, groupOrder: 2)
        func noteCounts() -> [String: Int] { return [:] }

        @Admin(group: "Notes", type: .table, title: "Find", columns: ["id"])
        @Auth("staff")
        @Route("GET", "/api/admin/teams/{team}/notes")
        func findNotes(team: String, q: String = "") -> [String: String] { return [:] }
        """,
        "ui/components/rights.lyns": """
        @Permission("cards.see", label: "See cards")
        func Rights() -> LynNode { return (<div permission="cards.edit">{isAllowed("cards.count") ? "n" : ""}</div>) }
        """
    ]

    let dir: String, app: LynApp, tester: AppTester
    let contract: Contract

    init(_ test: ServerTestCase, _ files: [String: String] = Self.files, connected: Bool = true) throws {
        dir = try URL(fileURLWithPath: test.folder(files)).resolvingSymlinksInPath().path
        if connected { try Db.connect("sqlite::memory:") }
        Env.load(dir + "/.env")
        let project = LynProject(rootDir: dir)
        try project.refresh(force: true)
        app = LynApp(project: project)
        app.use(SecurityHeaders())
        try app.enableStudio()
        try app.enableAdmin()
        Auth.defineGate("staff") { user, _ in ["admin", "staff"].contains(user["role"]?.stringValue ?? "") }
        Permissions.define("reports.view", label: "See reports", category: "Reports")
        Admin.group("Notes", icon: "table", order: 2, description: "What people wrote")
        Admin.register(
            "sweep", group: "Notes", type: .action, title: "Sweep", confirm: "Sure?", danger: true, params: [RpcParamSpec("days", type: .int, defaultValue: 7), RpcParamSpec("mode", type: .string, optional: true)],
            fields: [AdminFieldSpec(name: "days", placeholder: "7", help: "How old", min: 1, max: 30, step: 1), AdminFieldSpec(name: "mode", options: ["fast", "slow"])]
        ) { args, _ in ["days": args["days"] ?? .null, "title": "</script>"] }
        Admin.register("rename", group: "Notes", type: .form, title: "Rename", params: [RpcParamSpec("id", type: .int), RpcParamSpec("title", type: .string)]) { args, _ in
            let clean = try Validator.validate(args, rules: ["id": "required", "title": "required|min:3"])
            return ["title": clean["title"] ?? .null]
        }
        Admin.register("importNotes", group: "Notes", type: .import, title: "Import", columns: ["title"], params: [RpcParamSpec("csv", type: .string), RpcParamSpec("dryRun", type: .bool, defaultValue: false)]) { args, _ in
            .int(Int64(Csv.parse(args["csv"]?.stringValue ?? "").rows.count))
        }
        ServerRegistry.register(ServerRegistry.Entry(name: "noteCounts", sourceFile: dir + "/ui/api/admin.lyns") { _, _ in ["notes": .int(Int64(try Db.table("notes").count()))] })
        app.routes.addEndpoint(EndpointRoute(
            pattern: "/api/admin/teams/{team}/notes", name: "findNotes", params: [RpcParamSpec("team", type: .string), RpcParamSpec("q", type: .string, defaultValue: "")], attributes: HandlerAttributes(authRequired: true, authAbility: "staff")
        ) { _, p in Response.json(["team": p["team"] ?? .null, "items": .array(try Db.table("notes").where("title", "LIKE", .string("%\(p["q"]?.coercedString ?? "")%")).select("id", "title").get().map { .object($0) })]) })
        Context.define("viewer") { "Ada" }
        app.routes.addEndpoint(EndpointRoute(
            pattern: "/api/notes/{id}", name: "note", params: [RpcParamSpec("id", type: .int), RpcParamSpec("lang", type: .string, optional: true)],
            attributes: HandlerAttributes(rateLimits: [RateLimitSpec(max: 60, decaySeconds: 60)])
        ) { _, p in Response.json(p["id"] ?? .null) })
        app.routes.addEndpoint(EndpointRoute(pattern: "/api/boom", name: "boom") { _, _ in throw LynFrameworkError("Boom") })
        app.routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/enter/{id}", name: "enter", params: [RpcParamSpec("id", type: .int)]) { _, p in
            let user = try Db.table("users").where("id", p["id"] ?? .null).first() ?? [:]
            Auth.login(user)
            return Response.json(.object(user))
        })
        ServerRegistry.register(ServerRegistry.Entry(name: "greet", params: [RpcParamSpec("name", type: .string), RpcParamSpec("password", type: .string)], exposed: true) { a, _ in .string("Hello, \(a[0].coercedString)") })
        ServerRegistry.register(ServerRegistry.Entry(name: "addNote", params: [RpcParamSpec("title", type: .string)], exposed: true) { a, _ in .int(Int64(try Db.table("notes").insert(["title": a[0]]))) })
        ComponentRegistry.register(ComponentRegistry.Entry(name: "Index", renderer: { _, _ in _ = try Context.get("viewer"); return "<p>Home</p>" }))
        ComponentRegistry.register(ComponentRegistry.Entry(name: "Layout", renderer: { p, _ in p["children"]?.coercedString ?? "" }))
        tester = AppTester(app)
        contract = try Contract()
    }

    static func fill() throws {
        for (i, name) in ["Ada", "Bob", "Cy"].enumerated() {
            try Db.table("users").insert([
                "id": .int(Int64(i + 1)), "name": .string(name), "email": .string("\(name.lowercased())@example.com"), "role": .string(["admin", "staff", "member"][i]), "password": .string(LynCrypto.hashPassword("\(name) knows", iterations: 1000))
            ])
        }
        try Db.execute("INSERT INTO notes (title, big, data) VALUES ('First', 9007199254740993, x'00ff10'), ('Second', NULL, NULL)")
    }

    /// An answer of Studio, which must have the contract's shape. With a body it is a POST.
    @discardableResult
    func studio(_ action: String, _ body: LynValue? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> LynValue {
        let r = ask(action, body.map { $0.toJSONString() })
        XCTAssertEqual(r.status, 200, "\(action): \(r.body.prefix(300))", file: file, line: line)
        let json = try r.json(), name = String(action.prefix { $0 != "?" })
        XCTAssertEqual(contract.check("studio", name, json), [], file: file, line: line)
        return json
    }

    func ask(_ action: String, _ body: String? = nil, _ headers: [String: String] = [:]) -> TestResponse {
        let h = [Studio.headerName: "1", "Sec-Fetch-Site": "same-origin", "Content-Type": "application/json"].merging(headers) { $1 }
        return body.map { tester.post("/_lyn/studio/api/\(action)", body: $0, headers: h) } ?? tester.get("/_lyn/studio/api/\(action)", headers: h)
    }

    /// The status and the error of an answer.
    func refused(_ action: String, _ body: String? = nil, _ headers: [String: String] = [:]) throws -> String {
        let r = ask(action, body, headers)
        return "\(r.status) \(try r.json()["error"]?.stringValue ?? "-")"
    }

    /// GitHub, with a registry of two components.
    static func gitHub(_ more: @escaping @Sendable (String) throws -> Outbound.HTTPResult? = { _ in nil }) {
        RemoteRegistry.reset()
        Outbound.mock { _, url, _, _ in
            if let r = try more(url) { return r }
            func ok(_ text: String) -> Outbound.HTTPResult { Outbound.HTTPResult(status: 200, headers: [:], body: Data(text.utf8)) }
            let raw = "https://raw.githubusercontent.com/\(RemoteRegistry.defaultRepo)/\(sha)/"
            switch url {
            case "https://api.github.com/repos/\(RemoteRegistry.defaultRepo)/commits/main": return ok("{\"sha\": \"\(sha)\"}")
            case raw + "registry.json":
                return ok("""
                {"components": [
                    {"name": "StatusBadge", "version": "1.2.0", "description": "A badge", "category": "Feedback", "author": "Us", "website": "https://example.com", "contributedAt": "2026-01-01", "tags": ["status"],
                     "file": "components/Feedback/StatusBadge/component/StatusBadge.lyns", "demo": "components/Feedback/StatusBadge/demo/Demo.lyns", "docs": "components/Feedback/StatusBadge/docs/README.md", "faq": "components/Feedback/StatusBadge/docs/FAQ.md", "image": "components/Feedback/StatusBadge/preview.png"},
                    {"name": "Kit", "website": "javascript:alert(1)", "file": "kit.lyn-ui.json"},
                    {"name": "Bad", "file": "../../etc/passwd"}, 7, null
                ]}
                """)
            case raw + "components/Feedback/StatusBadge/component/StatusBadge.lyns": return ok("func StatusBadge() -> LynNode { return (<i>ok</i>) }\n")
            case raw + "components/Feedback/StatusBadge/demo/Demo.lyns": return ok("func Demo() -> LynNode { return (<StatusBadge />) }\n")
            case raw + "components/Feedback/StatusBadge/docs/README.md": return ok("# StatusBadge\n")
            case raw + "kit.lyn-ui.json": return ok(#"{"schema": "lyn-ui/v1", "name": "Kit", "source": "func Kit() -> LynNode { return (<u>kit</u>) }\n"}"#)
            default: return Outbound.HTTPResult(status: 404, headers: [:], body: Data())
            }
        }
    }
}

/// Every action of Studio's API as lyn-php's docs/studio-api.md describes it: what it asks of a call, what it refuses, and
/// that its answers have the names and types of the contract, with nothing missing and nothing more.
final class StudioContractTests: ServerTestCase {
    override func setUp() { super.setUp(); Cache.reset(); RemoteRegistry.reset() }
    override func tearDown() { Cache.reset(); RemoteRegistry.reset(); super.tearDown() }

    private static let reads = ["overview", "routes", "graph", "services", "middlewares", "impersonation", "db/tables", "db/rows", "migrations", "queue", "cache", "profiler", "ui/catalog", "diagnostics", "schedules", "db/connections"]
    private static let calls = ["ui/remote", "ui/remote/preview", "live", "mail", "mail/message"]
    private static let changes = [
        "impersonation/start", "impersonation/stop", "env/reveal", "db/query", "migrations/run", "migrations/rollback", "queue/work", "queue/retry", "queue/forget",
        "cache/forget", "cache/flush", "profiler/clear", "ui/remote/install", "ui/add", "ui/crud", "ui/export", "ui/install",
        "live/send", "schedules/run", "mail/clear"
    ]
    /// The contract's, that belong to features which this port hasn't
    private static let notHere = ["traces", "traces/trace", "traces/clear", "workflows", "workflows/run"]
    /// What StudioActivityTests asks
    static let activity = ["live", "live/send", "schedules", "schedules/run", "mail", "mail/message", "mail/clear", "db/connections"]

    func testEveryActionAnswersInTheShapeOfTheContract() throws {
        FullApp.gitHub()
        let f = try FullApp(self), t = f.tester
        XCTAssertEqual(f.contract.actions("studio"), (Self.reads + Self.calls + Self.changes + Self.notHere).sorted(), "every action is here")

        // Before anything is there
        XCTAssertEqual(try f.studio("queue")["initialized"], false)
        XCTAssertEqual(try f.studio("cache")["entries"], [])
        XCTAssertEqual(try f.studio("migrations")["migrations"]?.arrayValue?.map { $0["status"] }, ["pending", "pending"])
        XCTAssertEqual(try f.studio("migrations/run", [:])["applied"], ["001_users.sql", "002_notes.sql"])
        XCTAssertEqual(try f.studio("migrations")["migrations"]?[0]?["batch"], 1)
        XCTAssertEqual(try f.studio("migrations/rollback", [:])["rolledBack"], ["002_notes.sql", "001_users.sql"])
        XCTAssertEqual(try f.studio("migrations/run", [:])["applied"]?.arrayValue?.count, 2)
        XCTAssertEqual(try f.studio("migrations/run", [:])["applied"], [])
        try FullApp.fill()

        let tables = try f.studio("db/tables")
        XCTAssertEqual(tables["driver"], "sqlite")
        let notes = tables["tables"]?.arrayValue?.first { $0["name"] == "notes" }
        XCTAssertEqual(notes?["rows"], 2)
        XCTAssertEqual(notes?["columns"]?[1], ["name": "title", "type": "TEXT", "nullable": false, "default": "'x'", "pk": false])
        XCTAssertEqual(notes?["columns"]?[0]?["pk"], true)
        let rows = try f.studio("db/rows?table=notes&perPage=1")
        XCTAssertEqual(rows["total"], 2); XCTAssertEqual(rows["lastPage"], 2); XCTAssertEqual(rows["hasMore"], true)
        XCTAssertEqual(rows["items"]?[0]?["big"], "9007199254740993", "a number that JavaScript would round is text")
        XCTAssertTrue(rows["items"]?[0]?["data"]?.stringValue?.contains("3 bytes") ?? false, "\(rows)")
        XCTAssertEqual(try f.studio("db/query", ["sql": "SELECT COUNT(*) AS n FROM notes"])["rows"], [["n": 2]])
        XCTAssertEqual(try f.studio("db/query", ["sql": "UPDATE notes SET big = NULL", "allowWrite": true])["affected"], 2)

        // Jobs of each kind
        Queue.register("mail") { payload, job in job.progress(40, message: "on it \(payload["to"]?.coercedString ?? "")") }
        Queue.register("broken") { _, _ in throw LynFrameworkError("No paper") }
        try Queue.dispatch("mail", payload: ["to": "Ada"], queue: "letters", priority: 3, uniqueKey: "ada")
        try Queue.dispatch("broken", maxAttempts: 1)
        try Queue.dispatch("mail", queue: "later", delaySeconds: 600)
        let waiting = try f.studio("queue")
        XCTAssertEqual(waiting["jobs"]?.arrayValue?.count, 3)
        XCTAssertEqual(waiting["stats"]?["delayed"], 1)
        XCTAssertEqual(waiting["stats"]?["queues"]?["letters"], 1)
        XCTAssertEqual(try f.studio("queue/work", [:])["processed"], 2)
        let queue = try f.studio("queue"), failed = try XCTUnwrap(queue["failed"]?[0])
        XCTAssertEqual(failed["name"], "broken"); XCTAssertEqual(failed["payload"], "{}"); XCTAssertEqual(failed["error_message"], "No paper")
        XCTAssertTrue(queue["progress"]?.arrayValue?.contains { $0["status"] == "completed" && $0["progress"] == 100 } ?? false, "\(queue["progress"] ?? .null)")
        XCTAssertNotNil(try f.studio("queue/retry", ["id": failed["id"]!])["jobId"]?.intValue)
        XCTAssertTrue(try f.refused("queue/retry", #"{"id": \#(failed["id"]!.coercedString)}"#).hasPrefix("404 There is no failed job"), "the second time it is gone")
        XCTAssertEqual(try f.studio("queue/work", ["queue": "default", "maxJobs": 1])["processed"], 1)
        try Queue.dispatch("broken", queue: "last", maxAttempts: 1)
        try f.studio("queue/work", ["queue": "last"])
        let again = try XCTUnwrap(try f.studio("queue")["failed"]?[0]?["id"])
        XCTAssertEqual(try f.studio("queue/forget", ["id": .string(again.coercedString)])["removed"], 1)
        XCTAssertEqual(try f.studio("queue/retry", ["all": true])["retried"], 0)
        XCTAssertEqual(try f.studio("queue/forget", ["all": true])["removed"], 0)

        Cache.put("cards.kept", ["a": 1], ttlSeconds: 60)
        Cache.put("forever", "x")
        let cache = try f.studio("cache")
        XCTAssertEqual(cache["entries"]?.arrayValue?.map { $0["key"] }, ["cards.kept", "forever"])
        XCTAssertEqual(cache["entries"]?[1]?["expiresAt"], .null)
        XCTAssertGreaterThan(cache["entries"]?[0]?["expiresAt"]?.intValue ?? 0, Int(Date().timeIntervalSince1970))
        for _ in 1...2 { try f.studio("cache/forget", ["key": "cards.kept"]) } // (twice is no mistake)
        XCTAssertEqual(try f.studio("cache")["entries"]?.arrayValue?.count, 1)
        try f.studio("cache/flush", [:])
        XCTAssertNil(Cache.get("forever"))

        // Code
        let routes = try f.studio("routes")
        let staff = routes["pages"]?.arrayValue?.first { $0["path"] == "/staff/{id}" }
        XCTAssertEqual(staff, ["method": "GET", "path": "/staff/{id}", "component": "Staff", "layouts": ["Layout"], "attributes": ["@Auth(\"staff\")", "@Middleware(\"audit\")"]])
        let note = routes["endpoints"]?.arrayValue?.first { $0["path"] == "/api/notes/{id}" }
        XCTAssertEqual(note?["params"], [["name": "id", "type": "Int", "optional": false], ["name": "lang", "type": "String", "optional": true]])
        let add = routes["serverFunctions"]?.arrayValue?.first { $0["function"] == "addNote" }
        XCTAssertEqual(add?["path"], "ui/api/notes.lyns"); XCTAssertEqual(add?["signature"], "addNote(title: String) -> Int"); XCTAssertEqual(add?["callers"], ["ui/pages/index.lyns:9"])
        XCTAssertFalse(routes["serverFunctions"]?.arrayValue?.contains { $0["function"] == "counts" } ?? true, "no page calls it, so the browser can't")
        XCTAssertEqual(try f.studio("graph")["contexts"]?.arrayValue?.map { $0["id"] }, ["client:cart", "server:viewer"])
        try "func Broken() -> LynNode { return (<p>x</b>) }\n".write(toFile: f.dir + "/ui/components/broken.lyns", atomically: true, encoding: .utf8)
        XCTAssertEqual(try f.studio("graph")["problems"]?[0]?["file"], "ui/components/broken.lyns")
        let diagnostics = try f.studio("diagnostics")
        XCTAssertEqual(diagnostics["files"], 8)
        XCTAssertEqual(diagnostics["problems"]?[0]?["line"], 1)
        try FileManager.default.removeItem(atPath: f.dir + "/ui/components/broken.lyns")
        XCTAssertEqual(try f.studio("diagnostics")["problems"], [])

        Mesh.register(name: "billing", urls: ["http://10.0.0.7:8080/_lyn/rpc", "http://10.0.0.8:8080/_lyn/rpc"], prefixes: ["billing_"])
        let services = try f.studio("services")
        XCTAssertEqual(services["services"]?[0]?["replicas"], 2)
        let middlewares = try f.studio("middlewares")
        XCTAssertEqual(middlewares["global"], ["SecurityHeaders"])
        XCTAssertEqual(middlewares["routes"]?.arrayValue?.first { $0["target"] == "/staff/{id}" }?["protected"], true)
        XCTAssertEqual(middlewares["routes"]?.arrayValue?.first { $0["target"] == "/api/boom" }?["protected"], false)

        // Accounts
        let accounts = try f.studio("impersonation")
        XCTAssertEqual(accounts["accounts"]?.arrayValue?.map { $0["name"] }, ["Ada", "Bob", "Cy"])
        XCTAssertNil(accounts["accounts"]?[0]?["password"])
        XCTAssertEqual(try f.studio("impersonation/start", ["email": "bob@example.com"])["currentUser"]?["name"], "Bob")
        XCTAssertEqual(try f.studio("impersonation/stop", [:])["currentUser"], .null)
        try t.postJson("/api/enter/1", [:], headers: ["Sec-Fetch-Site": "same-origin"]).assertOk()
        XCTAssertEqual(try f.studio("impersonation/start", ["id": "3"])["impersonatorId"], 1)
        let cy = try f.studio("impersonation")
        XCTAssertEqual(cy["isImpersonating"], true); XCTAssertEqual(cy["currentUser"]?["name"], "Cy"); XCTAssertNil(cy["currentUser"]?["password"])
        let ada = try f.studio("impersonation/stop", [:])
        XCTAssertEqual(ada["isImpersonating"], false); XCTAssertEqual(ada["currentUser"]?["name"], "Ada")

        // Requests, and what was in them
        try t.get("/?token=t0ken-in-url&page=2", headers: ["Accept": "text/html", "Authorization": "Bearer abc"]).assertOk()
        _ = t.get("/api/notes/7?lang=de")
        XCTAssertEqual(t.get("/api/boom").status, 500)
        try t.rpc("greet", args: ["Ada", "secret words"], headers: ["Sec-Fetch-Site": "same-origin"]).assertRpcOk()
        try t.rpc("addNote", args: ["Third"], headers: ["Sec-Fetch-Site": "same-origin"]).assertRpcOk()
        let entries = try f.studio("profiler")["entries"]?.arrayValue ?? []
        XCTAssertEqual(entries[0]["route"]?["handler"], "addNote"); XCTAssertEqual(entries[0]["route"]?["kind"], "rpc")
        XCTAssertTrue(entries[0]["queries"]?[0]?["sql"]?.stringValue?.hasPrefix("INSERT") ?? false)
        XCTAssertFalse(entries[1].toJSONString().contains("secret words"), "the argument is a password by its name")
        XCTAssertTrue(entries[1].toJSONString().contains("Ada"))
        XCTAssertEqual(entries[2]["status"], 500); XCTAssertTrue(entries[2]["error"]?.stringValue?.contains("Boom") ?? false, "\(entries[2])")
        XCTAssertEqual(entries[3]["route"], ["kind": "endpoint", "pattern": "/api/notes/{id}", "handler": "note", "params": ["id": 7]])
        XCTAssertEqual(entries[3]["params"]?["query"], ["lang": "de"])
        XCTAssertEqual(entries[4]["route"]?["pattern"], "/"); XCTAssertEqual(entries[4]["uri"], "/?token=••••••••&page=2")
        XCTAssertEqual(entries[4]["headers"]?["authorization"], "••••••••")

        // The kit
        let catalog = try f.studio("ui/catalog")
        XCTAssertEqual(catalog["componentsDir"], "ui/components"); XCTAssertEqual(catalog["componentsNamespace"], "Contract.Ui")
        XCTAssertTrue(catalog["files"]?.arrayValue?.contains("ui/api/notes.lyns") ?? false)
        XCTAssertEqual(catalog["tables"], ["notes", "users"], "without the framework's own")
        XCTAssertEqual(try f.studio("ui/add", ["name": "DataTable"])["path"], "ui/components/DataTable.lyns")
        XCTAssertEqual(try f.studio("ui/catalog")["catalog"]?.arrayValue?.first { $0["name"] == "DataTable" }?["installed"], true)
        let exported = try f.studio("ui/export", ["file": "ui/components/shop.lyns", "name": "Shop", "version": "2.0.0", "author": "Us", "description": "All of it"])["bundle"]
        XCTAssertEqual(exported?["components"], ["Card", "BuyButton"]); XCTAssertEqual(exported?["version"], "2.0.0")
        XCTAssertEqual(try f.studio("ui/export", ["file": "ui/pages/index.lyns"])["bundle"]?["requires"], ["Card", "addNote", "greet"])
        let bundle = LynValue.object([("schema", "lyn-ui/v1"), ("name", "MyCard"), ("source", "func MyCard() -> LynNode { return (<p>Mine</p>) }\n")])
        XCTAssertEqual(try f.studio("ui/install", ["bundle": .string(bundle.toJSONString())])["path"], "ui/components/MyCard.lyns")
        let made = try f.studio("ui/crud", ["model": "notes", "auth": true])
        XCTAssertEqual(made, ["ok": true, "path": "ui/pages/NoteManager.lyns", "component": "NoteManager", "table": "notes", "route": "/notes", "mode": "Paginated DataTable"])
        XCTAssertEqual(try f.studio("ui/crud", ["model": "notes", "virtual": true, "force": true])["mode"], "VirtualList")

        let remote = try f.studio("ui/remote")
        XCTAssertEqual(remote["commit"], .string(FullApp.sha)); XCTAssertEqual(remote["source"], "registry.json"); XCTAssertEqual(remote["cached"], false)
        XCTAssertEqual(remote["items"]?.arrayValue?.map { $0["name"] }, ["StatusBadge", "Kit"], "a file outside the repository isn't listed")
        XCTAssertEqual(remote["items"]?[0]?["website"], "https://example.com"); XCTAssertEqual(remote["items"]?[1]?["website"], .null)
        XCTAssertEqual(try f.studio("ui/remote")["cached"], true)
        XCTAssertEqual(try f.studio("ui/remote?refresh=1")["cached"], false)
        let badge = "components/Feedback/StatusBadge/component/StatusBadge.lyns"
        XCTAssertEqual(try f.studio("ui/remote/preview?file=\(badge)&branch=\(FullApp.sha)")["kind"], "lyn")
        XCTAssertEqual(try f.studio("ui/remote/preview?file=components/Feedback/StatusBadge/docs/README.md")["kind"], "markdown")
        XCTAssertEqual(try f.studio("ui/remote/preview?file=kit.lyn-ui.json")["bundle"]?["name"], "Kit")
        XCTAssertEqual(try f.studio("ui/remote/install", ["file": .string(badge), "commit": .string(FullApp.sha)])["path"], "ui/components/StatusBadge.lyns")
        XCTAssertEqual(try f.studio("ui/remote")["items"]?[0]?["installed"], true)
        XCTAssertEqual(try f.studio("ui/remote/install", ["file": "kit.lyn-ui.json"])["path"], "ui/components/Kit.lyns")
        let lock = try LynValue.parseJSON(String(contentsOfFile: f.dir + "/lyn-ui.lock.json", encoding: .utf8))
        XCTAssertEqual(lock["components"]?["ui/components/StatusBadge.lyns"]?["commit"], .string(FullApp.sha))

        let overview = try f.studio("overview")
        XCTAssertEqual(overview["root"], .string(f.dir)); XCTAssertEqual(overview["dbDriver"], "sqlite")
        XCTAssertGreaterThanOrEqual(overview["recentErrors"]?.intValue ?? 0, 1)
        XCTAssertEqual(overview["framework"]?["lang"], "swift"); XCTAssertEqual(overview["framework"]?["fileExt"], ".lyns")
        XCTAssertEqual(overview["framework"]?["version"], .string(CliApplication.version))
        XCTAssertNil(overview["phpVersion"])
        XCTAssertEqual(overview["features"]?.arrayValue?.count, 29)
        for f in ["workflows", "traces"] { XCTAssertFalse(overview["features"]?.arrayValue?.contains { $0.stringValue?.contains(f) ?? true } ?? true, "there are none in this port") }
        let token = overview["env"]?.arrayValue?.first { $0["key"] == "CONTRACT_TOKEN" }
        XCTAssertEqual(token?["masked"], true); XCTAssertFalse(overview.toJSONString().contains(FullApp.secret))
        XCTAssertEqual(try f.studio("env/reveal", ["key": "CONTRACT_TOKEN"])["value"], .string(FullApp.secret))
        try f.studio("profiler/clear", [:])
        XCTAssertEqual(try f.studio("profiler")["entries"], [])

        // Everything in the contract was in some answer
        let elsewhere = Set(Self.activity + Self.notHere)
        XCTAssertEqual(f.contract.unseen("studio").filter { !elsewhere.contains(String($0.dropFirst("studio ".count).prefix { $0 != "." })) }, [])
    }

    /// The page asks for these texts by name; a missing one would show as "undefined".
    func testThePagesTextsAreAllThere() throws {
        let page = SharedPages.studio()
        let asked = Set(page.matches(of: /\b(?:T|text|TEXT)\(?\.?['"]?([a-z]+[A-Za-z]+)['"]?\)?/).map { String($0.output.1) })
        for key in PortInfo.studioText.keys { XCTAssertTrue(page.contains(key), "the page doesn't use \(key)") }
        XCTAssertFalse(asked.isEmpty)
    }

    func testWithoutADatabasePagesOrEnv() throws {
        // (whoever runs the tests may have set others, as CI has LYN_TEST_REDIS_DSN)
        let given = Set(ProcessInfo.processInfo.environment.keys).subtracting(["LYN_ENV"])
        let f = try FullApp(self, [:], connected: false)
        let overview = try f.studio("overview")
        XCTAssertEqual(overview["dbConnected"], false)
        XCTAssertEqual(overview["env"]?.arrayValue?.compactMap { $0["key"]?.stringValue }.filter { !given.contains($0) }, ["LYN_ENV"], "what the test itself set")
        XCTAssertEqual(try f.studio("routes")["pages"], [])
        XCTAssertEqual(try f.studio("graph")["components"], [])
        XCTAssertEqual(try f.studio("services")["services"], [])
        XCTAssertEqual(try f.studio("impersonation")["accounts"], [])
        for action in ["db/tables", "migrations", "queue"] { XCTAssertEqual(try f.studio(action)["connected"], false) }
        XCTAssertEqual(try f.studio("cache")["error"], .null)
        XCTAssertEqual(try f.studio("diagnostics"), ["files": 0, "checked": [], "problems": []])
        XCTAssertEqual(try f.studio("ui/catalog")["files"], [])
        for action in ["middlewares", "profiler"] { try f.studio(action) }
        XCTAssertEqual(try f.studio("impersonation/stop", [:])["isImpersonating"], false)
        for (action, body) in [("db/rows?table=x", nil), ("db/query", #"{"sql": "SELECT 1"}"#), ("migrations/run", "{}"), ("migrations/rollback", "{}"), ("queue/work", "{}"), ("queue/retry", #"{"all": true}"#), ("queue/forget", #"{"id": 1}"#)] {
            XCTAssertEqual(try f.refused(action, body), "400 Database is not connected", action)
        }
        XCTAssertEqual(try f.refused("impersonation/start", #"{"id": 1}"#), "404 No account with the id '1'")
        XCTAssertEqual(try f.refused("env/reveal", #"{"key": "PATH"}"#), "404 Unknown .env variable")

        // Without a project there is no code to read
        let bare = LynApp(routes: RouteTable())
        try bare.enableStudio()
        for action in ["graph", "diagnostics", "ui/catalog"] { XCTAssertEqual(AppTester(bare).get("/_lyn/studio/api/\(action)").status, 409, action) }
        try AppTester(bare).get("/_lyn/studio/api/overview").assertOk()
    }

    // MARK: What each action asks of a call

    func testReadingNeedsNothingACallTheHeaderAndAChangePostToo() throws {
        let f = try FullApp(self)
        for action in Self.reads {
            XCTAssertEqual(f.tester.get("/_lyn/studio/api/\(action)").status, action == "db/rows" ? 404 : 200, action)
        }
        for action in Self.notHere { for r in [f.ask(action), f.ask(action, "{}")] { XCTAssertEqual(r.status, 404, action); XCTAssertTrue(r.body.contains("Unknown studio endpoint"), action) } }
        for action in Self.calls {
            XCTAssertEqual(try f.refused(action, nil, [Studio.headerName: ""]), "403 Missing X-Lyn-Studio header", action)
            XCTAssertEqual(try f.refused(action, nil, ["Sec-Fetch-Site": "same-site"]), "403 Cross-site requests to Lyn Studio are not allowed", action)
        }
        for action in Self.changes {
            let read = f.ask(action)
            XCTAssertEqual(read.status, 405, action); XCTAssertEqual(read.header("Allow"), "POST")
            for method in ["PUT", "DELETE", "PATCH", "HEAD"] { XCTAssertEqual(f.tester.request(method: method, uri: "/_lyn/studio/api/\(action)", headers: [Studio.headerName: "1"], body: Data("{}".utf8)).status, 405) }
            for header in ["", "yes", "0", "11"] { XCTAssertEqual(try f.refused(action, "{}", [Studio.headerName: header]), "403 Missing X-Lyn-Studio header", action) }
            XCTAssertEqual(try f.refused(action, "{}", ["Sec-Fetch-Site": "same-site"]), "403 Cross-site requests to Lyn Studio are not allowed", action)
            XCTAssertTrue(try f.refused(action, "{}", ["Origin": "http://127.0.0.1:81"]).hasPrefix("403 Cross-origin"), action)
        }
        for site in ["none", "same-site", "cross-site", "x", ""] { XCTAssertEqual(f.ask("ui/remote/demo?file=a.lyns&demo=b.lyns", nil, ["Sec-Fetch-Site": site]).status, 403, site) }
        XCTAssertEqual(try f.refused("nope"), "404 Unknown studio endpoint")
        XCTAssertEqual(try f.refused("overview/x"), "404 Unknown studio endpoint")
        for path in ["/_lyn/studio/nope", "/_lyn/studio/api"] { XCTAssertEqual(f.tester.get(path).status, 404) }
        XCTAssertNotEqual(f.tester.get("/_lyn/studiox").body, SharedPages.studio())
    }

    func testNothingIsOpenToAnotherComputerSiteOrOddHeader() throws {
        let f = try FullApp(self)
        let paths = ["/_lyn/studio"] + (Self.reads + Self.calls + Self.changes + ["ui/remote/demo"]).map { "/_lyn/studio/api/\($0)" }
        let odd = String(decoding: [0x61, 0xFF], as: UTF8.self)
        for path in paths {
            for headers in [["X-Forwarded-For": "203.0.113.9"], ["Host": "myapp.test"], ["Host": odd], ["Host": "local\0host"], ["Sec-Fetch-Site": "cross-site"], ["Sec-Fetch-Site": odd], ["Origin": "http://evil.example"], ["Origin": "http://127.0.0.1:8080\0"]] {
                for method in ["GET", "POST"] {
                    let r = f.tester.request(method: method, uri: path, headers: [Studio.headerName: "1", "Content-Type": "application/json"].merging(headers) { $1 }, body: Data("{}".utf8))
                    XCTAssertEqual(r.status, 403, "\(method) \(path) \(headers)")
                    XCTAssertNotNil(try? r.json()["error"]?.stringValue)
                }
            }
            XCTAssertEqual(AppTester(f.app).fromIp("192.168.1.20").get(path).status, 403, path)
        }
        XCTAssertEqual(try f.refused("overview", nil, ["Origin": "null"]), "200 -")
        Env.set("LYN_STUDIO_HOSTS", "myapp.test, other.test")
        XCTAssertEqual(try f.refused("overview", nil, ["Host": "myapp.test:8080"]), "200 -")
        Env.set("LYN_ENV", "production")
        XCTAssertEqual(try f.refused("overview"), "403 Lyn Studio is off in production")
        XCTAssertThrowsError(try LynApp(routes: RouteTable()).enableStudio())
    }

    func testAGuardDecidesInstead() throws {
        let f = try FullApp(self)
        func open(_ hosts: [String], _ answer: Bool) throws -> Int {
            let app = LynApp(project: f.app.project)
            try app.enableStudio(allowedHosts: hosts) { _ in answer }
            return AppTester(app).fromIp("203.0.113.9").get("/_lyn/studio/api/overview", headers: ["Host": "studio.example"]).status
        }
        XCTAssertEqual(try open([], true), 200)
        XCTAssertEqual(try open(["studio.example"], true), 200)
        XCTAssertEqual(try open(["other.example"], true), 403)
        XCTAssertEqual(try open([], false), 403)
    }

    // MARK: Bodies

    private static let fields: [String: [String]] = [
        "impersonation/start": ["id", "email"], "env/reveal": ["key"], "db/query": ["sql", "allowWrite", "connection"], "queue/work": ["queue", "maxJobs"], "queue/retry": ["id", "all"], "queue/forget": ["id", "all"],
        "cache/forget": ["key"], "ui/remote/install": ["file", "repo", "branch", "commit", "force"], "ui/add": ["name", "force"], "ui/crud": ["model", "fields", "virtual", "auth", "force"],
        "ui/export": ["file", "name", "version", "author", "description"], "ui/install": ["bundle", "force"],
        "live/send": ["channel", "payload"], "schedules/run": ["id"], "migrations/run": ["connection"], "migrations/rollback": ["connection"]
    ]

    func testABodyThatIsNoObjectIsRefused() throws {
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        for action in Self.fields.keys.sorted() {
            for body in ["[1]", "\"x\"", "7", "null", "{", "{\"a\":}", "{\"id\": 1} x", String(repeating: "[", count: 5000)] {
                XCTAssertEqual(try f.refused(action, body), "400 Send a JSON object", "\(action) \(body.prefix(20))")
            }
            XCTAssertEqual(f.tester.request(method: "POST", uri: "/_lyn/studio/api/\(action)", headers: [Studio.headerName: "1", "Content-Type": "application/json"], body: Data([0xFF, 0xFE])).status, 400, action)
            XCTAssertTrue([200, 400, 404, 422].contains(f.ask(action, "").status), "\(action): an empty body is an empty object")
        }
    }

    func testAFieldOfTheWrongTypeIsNamedAndNullIsAsIfItWerentThere() throws {
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        for (action, fields) in Self.fields {
            for field in fields {
                for value in ["[]", "[\"x\"]", "{}", "{\"a\": 1}"] {
                    // (what comes before it has to be there)
                    let first = ["db/query": "\"sql\": \"SELECT 1\", ", "ui/add": "\"name\": \"DataTable\", ", "ui/crud": "\"model\": \"notes\", ", "ui/export": "\"file\": \"ui/components/shop.lyns\", ", "ui/install": "\"bundle\": \"{}\", ", "ui/remote/install": "\"file\": \"a.lyns\", ", "live/send": "\"channel\": \"a\", "][action] ?? ""
                    let body = first.contains("\"\(field)\"") ? "{\"\(field)\": \(value)}" : "{\(first)\"\(field)\": \(value)}"
                    let answer = try f.refused(action, body)
                    XCTAssertTrue(answer.hasPrefix("422 \"\(field)\" must be"), "\(action) \(field) \(value): \(answer)")
                }
                XCTAssertTrue([200, 400, 404, 422].contains(f.ask(action, "{\"\(field)\": null}").status), "\(action) \(field)")
            }
        }
    }

    func testAFlagIsOnForTrueOnly() throws {
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        for value in ["\"1\"", "\"true\"", "\"yes\"", "\"\"", "2", "-1", "1.5", "[true]"] {
            XCTAssertEqual(try f.refused("queue/retry", "{\"all\": \(value)}"), "422 \"all\" must be true or false", value)
            XCTAssertEqual(try f.refused("db/query", "{\"sql\": \"DELETE FROM users\", \"allowWrite\": \(value)}"), "422 \"allowWrite\" must be true or false", value)
        }
        for value in ["false", "null", "0"] {
            XCTAssertEqual(try f.refused("queue/retry", "{\"all\": \(value)}"), "400 Specify a failed job id or all=true")
            XCTAssertTrue(try f.refused("db/query", "{\"sql\": \"DELETE FROM users\", \"allowWrite\": \(value)}").hasPrefix("403 Not run, because"))
        }
        for value: LynValue in [true, 1] { XCTAssertEqual(try f.studio("db/query", ["sql": "DELETE FROM users", "allowWrite": value])["type"], "statement") }
    }

    func testTheValuesThatAreRefusedSayWhyAndChangeNothing() throws {
        FullApp.gitHub()
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        try FullApp.fill()
        try Queue.ensureTables()
        let cases: [(String, LynValue, Int, String)] = [
            ("impersonation/start", [:], 400, "Specify an account id or email"), ("impersonation/start", ["id": 99], 404, "'99'"), ("impersonation/start", ["id": "1x"], 404, "'1x'"),
            ("impersonation/start", ["email": "nobody@example.com"], 404, "nobody@example.com"),
            ("env/reveal", [:], 404, "Unknown"), ("env/reveal", ["key": "HOME"], 404, "Unknown"),
            ("db/query", ["sql": " "], 400, "SQL query is required"), ("db/query", ["sql": "SELECT 1; DELETE FROM users"], 403, "one statement"),
            ("db/query", ["sql": "DELETE FROM users"], 403, "enable \"Allow write queries\""), ("db/query", ["sql": "SELECT nope FROM users"], 500, "nope"),
            ("queue/retry", [:], 400, "Specify a failed job id"), ("queue/retry", ["id": 7], 404, "There is no failed job 7"), ("queue/forget", ["id": "7x"], 422, "whole number"), ("queue/forget", ["id": "007"], 422, "whole number"),
            ("cache/forget", [:], 422, "Missing key"),
            ("ui/add", [:], 400, "Component name is required"), ("ui/add", ["name": "Nope"], 500, "Nope"),
            ("ui/crud", ["model": " "], 400, "Model or table name is required"), ("ui/crud", ["model": "../9"], 500, "name"), ("ui/crud", ["model": "Nope"], 500, "There is no table 'nopes'"),
            ("ui/export", [:], 400, "Valid project .lyns or .lswift file"), ("ui/export", ["file": "../x.lyns"], 400, "Valid project .lyns or .lswift file"), ("ui/export", ["file": "lyn.json"], 404, "inside configured project sources"),
            ("ui/export", ["file": "/etc/hosts"], 404, "inside configured"), ("ui/export", ["file": "ui/a\0.lyns"], 404, "inside configured"),
            ("ui/install", [:], 400, "Paste a .lyn-ui.json bundle"), ("ui/install", ["bundle": "/etc/hosts"], 500, "Invalid .lyn-ui.json"), ("ui/install", ["bundle": "[]"], 500, "schema"),
            ("ui/install", ["bundle": .string(#"{"schema": "lyn-ui/v1", "name": 7, "source": "x"}"#)], 500, "\"name\" must be text"), ("ui/install", ["bundle": .string(#"{"schema": "lyn-ui/v1", "name": "A"}"#)], 500, "missing component source"),
            ("ui/install", ["bundle": .string(#"{"schema": "lyn-ui/v1", "name": "../A", "source": "func A() -> LynNode { return (<p />) }"}"#)], 500, "Invalid component name"),
            ("ui/remote/install", [:], 400, "Component file is required"), ("ui/remote/install", ["file": "a.lyns", "commit": "main"], 422, "commit"),
            ("ui/remote/install", ["file": "a.lyns", "commit": .string(String(repeating: "g", count: 40))], 422, "commit"), ("ui/remote/install", ["file": "a.lyns", "commit": .string(FullApp.sha.uppercased())], 422, "commit"),
            ("ui/remote/install", ["file": "../../a.lyns"], 500, "can be installed"), ("ui/remote/install", ["file": "a.lyns", "repo": "a"], 500, "owner/repo"), ("ui/remote/install", ["file": "a.lyns", "branch": "a b"], 500, "branch")
        ]
        for (action, body, status, why) in cases {
            let answer = try f.refused(action, body.toJSONString())
            XCTAssertTrue(answer.hasPrefix("\(status) ") && answer.contains(why), "\(action) \(body.toJSONString()): \(answer)")
        }
        XCTAssertEqual(try f.refused("db/rows"), "404 Unknown table")
        XCTAssertEqual(try f.refused("db/rows?table=nope"), "404 Unknown table")
        XCTAssertEqual(try f.refused("ui/remote/preview"), "400 File parameter is required")
        XCTAssertEqual(try Db.table("users").count(), 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.dir + "/ui/components").sorted(), ["rights.lyns", "shop.lyns"])
        XCTAssertEqual(try f.studio("impersonation")["currentUser"], .null)
    }

    func testPagesOutsideOfTheTableAndMoreThan200Rows() throws {
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        for i in 1...230 { try Db.table("notes").insert(["title": .string("n\(i)")]) }
        for (query, page, per) in [("page=0", 1, 25), ("page=-3", 1, 25), ("page=x", 1, 25), ("perPage=0", 1, 1), ("perPage=100000", 1, 100), ("perPage=2.5", 1, 25), ("page=99999999999999999999", 1, 25), ("page=3&perPage=100", 3, 100)] {
            let answer = try f.studio("db/rows?table=notes&\(query)")
            XCTAssertEqual(answer["page"], .int(Int64(page)), query); XCTAssertEqual(answer["perPage"], .int(Int64(per)), query); XCTAssertEqual(answer["total"], 230)
        }
        XCTAssertEqual(try f.studio("db/rows?table=notes&page=3&perPage=100")["items"]?.arrayValue?.count, 30)
        let read = try f.studio("db/query", ["sql": "SELECT * FROM notes"])
        XCTAssertEqual(read["rows"]?.arrayValue?.count, 200); XCTAssertEqual(read["count"], 230)
    }

    /// One odd name must not break the list, or the table's own rows.
    func testOddTableAndColumnNames() throws {
        let f = try FullApp(self)
        let names = ["order-items", "select", "with space", "quote\"d", "apo'strophe", "naïve 日本 🍵", "</script><b>", "line\nbreak", "semi;colon"]
        for name in names { try Db.execute("CREATE TABLE \(DbConnection.quoted(name)) (\(DbConnection.quoted("a " + name)) TEXT, n BLOB)"); try Db.execute("INSERT INTO \(DbConnection.quoted(name)) VALUES ('</script>', NULL)") }
        try Db.execute("CREATE VIEW fine AS SELECT 1 AS one")
        try Db.execute("CREATE TABLE plain (id TEXT PRIMARY KEY) WITHOUT ROWID")
        let tables = try f.studio("db/tables")["tables"]?.arrayValue ?? []
        for name in names {
            let table = tables.first { $0["name"] == .string(name) }
            XCTAssertEqual(table?["rows"], 1, name)
            XCTAssertEqual(table?["columns"]?[0]?["name"], .string("a " + name))
            let rows = try f.studio("db/rows?table=\(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)")
            XCTAssertEqual(rows["items"], [.object([("a " + name, "</script>"), ("n", .null)])], name)
        }
        XCTAssertEqual(tables.first { $0["name"] == "plain" }?["rows"], 0, "an empty one")
        XCTAssertEqual(try f.studio("db/rows?table=plain")["items"], [])
    }

    /// Reading leaves the connection as it was, whatever happened: the app goes on writing with it.
    /// The ones before it stay, the one that failed leaves nothing, and the ones after it wait.
    func testAMigrationThatFails() throws {
        let f = try FullApp(self)
        let dir = f.dir + "/database/migrations"
        try "CREATE TABLE half (a);\nINSERT INTO nowhere VALUES ('redis://app:S3cr/et@1@cache.example');\n-- down\nDROP TABLE half;\n".write(toFile: dir + "/003_broken.sql", atomically: true, encoding: .utf8)
        try "CREATE TABLE later (a);\n".write(toFile: dir + "/004_later.sql", atomically: true, encoding: .utf8)
        let said = try f.refused("migrations/run", "{}")
        XCTAssertTrue(said.hasPrefix("500 ") && said.contains("nowhere") && !said.contains("S3cr"), said)
        XCTAssertEqual(try f.studio("migrations")["migrations"]?.arrayValue?.map { $0["status"] }, ["ran", "ran", "pending", "pending"])
        XCTAssertFalse(try Db.connection().hasTable("half")); XCTAssertFalse(try Db.connection().hasTable("later")); XCTAssertTrue(try Db.connection().hasTable("notes"))
        try "CREATE TABLE half (a);\n-- down\nDROP TABLE nothing;\n".write(toFile: dir + "/003_broken.sql", atomically: true, encoding: .utf8)
        XCTAssertEqual(try f.studio("migrations/run", [:])["applied"], ["003_broken.sql", "004_later.sql"])
        // And back: 004 has nothing to do for that, 003's fails and stays
        XCTAssertTrue(try f.refused("migrations/rollback", "{}").hasPrefix("500 "))
        XCTAssertTrue(try Db.connection().hasTable("half")); XCTAssertEqual(try f.studio("migrations")["migrations"]?.arrayValue?.map { $0["status"] }, ["ran", "ran", "ran", "pending"])
    }

    func testAFailedReadLeavesTheConnectionWritable() throws {
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        XCTAssertTrue(try f.refused("db/query", #"{"sql": "SELECT nope"}"#).hasPrefix("500"))
        XCTAssertTrue(try f.refused("db/query", #"{"sql": "SELECT abs(-9223372036854775807 - 1)"}"#).hasPrefix("500"))
        try Db.table("notes").insert(["title": "after"])
        XCTAssertEqual(try Db.table("notes").count(), 1)
        // A function that writes is stopped by the connection itself
        XCTAssertThrowsError(try Db.connection().readOnly("INSERT INTO notes (title) VALUES ('x')", keep: 1))
        try Db.table("notes").insert(["title": "again"])
        XCTAssertEqual(try Db.table("notes").count(), 2)
    }

    func testAnAppThatDecidesItselfWhoIsSignedInCantBeSwitched() throws {
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        try FullApp.fill()
        Auth.configure(sessionUserResolver: { ["id": 1, "name": "Ada"] })
        XCTAssertTrue(try f.refused("impersonation/start", #"{"id": 77}"#).hasPrefix("404"))
        let answer = f.ask("impersonation/start", #"{"id": 2}"#)
        XCTAssertTrue([200, 409].contains(answer.status), answer.body)
    }

    /// A database file that is damaged in one place.
    func testATableThatCantBeReadDoesntHideTheOthers() throws {
        let f = try FullApp(self), path = f.dir + "/damaged.sqlite"
        try Db.connect("sqlite:\(path)", wal: false)
        for sql in ["CREATE TABLE a (id INTEGER PRIMARY KEY)", "INSERT INTO a DEFAULT VALUES", "CREATE TABLE broken (id INTEGER PRIMARY KEY, name TEXT)", "INSERT INTO broken (name) VALUES ('x')", "CREATE TABLE c (id INTEGER PRIMARY KEY)"] { try Db.execute(sql) }
        let page = try XCTUnwrap(try Db.query("SELECT rootpage FROM sqlite_master WHERE name = 'broken'").first?["rootpage"]?.int64Value)
        let size = try XCTUnwrap(try Db.query("PRAGMA page_size").first?["page_size"]?.int64Value)
        try Db.connection().close()
        let file = try XCTUnwrap(FileHandle(forUpdatingAtPath: path))
        try file.seek(toOffset: UInt64((page - 1) * size)); try file.write(contentsOf: Data(repeating: 0xFF, count: Int(size))); try file.close()
        try Db.connect("sqlite:\(path)", wal: false)
        let tables = try XCTUnwrap(try f.studio("db/tables")["tables"]?.arrayValue)
        XCTAssertEqual(tables.map { $0["name"] }, ["a", "broken", "c"]); XCTAssertEqual(tables.map { $0["rows"] }, [1, .null, 0])
        XCTAssertTrue(tables[1]["error"]?.stringValue?.contains("malformed") ?? false, "\(tables[1])"); XCTAssertNil(tables[0]["error"])
        XCTAssertTrue(try f.refused("db/rows?table=broken").hasPrefix("500 ")); XCTAssertEqual(try f.studio("db/rows?table=a")["items"]?.arrayValue?.count, 1)
    }

    func testTwoAtOnceDoTheWorkOnce() throws {
        FullApp.gitHub()
        let f = try FullApp(self), app = f.app
        func both(_ action: String, _ body: LynValue) -> [Int] {
            let out = Locked<[Int]>([])
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                let r = AppTester(app).post("/_lyn/studio/api/\(action)", body: body.toJSONString(), headers: [Studio.headerName: "1", "Content-Type": "application/json"])
                out.withLock { $0.append(r.status == 200 ? ((try? r.json())?["applied"]?.arrayValue?.count ?? 1) : 0) }
            }
            return out.current.sorted()
        }
        XCTAssertEqual(both("migrations/run", [:]).reduce(0, +), 2, "each file once")
        Queue.register("broken") { _, _ in throw LynFrameworkError("no") }
        try Queue.dispatch("broken", maxAttempts: 1)
        try Queue.work()
        let id = try XCTUnwrap(Queue.failed(limit: 1).first?["id"])
        XCTAssertEqual(both("queue/retry", ["id": id]), [0, 0, 0, 1])
        XCTAssertEqual(both("ui/add", ["name": "Pagination"]), [0, 0, 0, 1])
        XCTAssertEqual(both("ui/remote/install", ["file": "kit.lyn-ui.json"]), [0, 0, 0, 1])
    }
}
