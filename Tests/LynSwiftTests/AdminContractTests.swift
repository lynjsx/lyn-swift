import XCTest
@testable import LynSwift

/// The Admin Console's API as lyn-php's docs/studio-api.md describes it, who gets in, and Access Control.
final class AdminContractTests: ServerTestCase {
    override func tearDown() { Cache.reset(); super.tearDown() }

    private static let actions = ["schema", "docs", "invoke", "rbac", "rbac/permissions", "rbac/roles", "rbac/groups", "rbac/inspect", "login", "logout", "dev-login"]

    /// An app with accounts (Ada is an admin, Bob staff, Cy a member) and notes.
    private func full(users: Bool = true) throws -> FullApp {
        let f = try FullApp(self)
        if users {
            try Migrator.migrate(directory: f.dir + "/database/migrations")
            try FullApp.fill()
        }
        return f
    }

    private func ask(_ t: AppTester, _ action: String, _ body: String? = nil, method: String? = nil, _ headers: [String: String] = [:]) -> TestResponse {
        let h = [AdminPanel.headerName: "1", "Sec-Fetch-Site": "same-origin", "Content-Type": "application/json"].merging(headers) { $1 }
        return t.request(method: method ?? (body == nil ? "GET" : "POST"), uri: "/_lyn/admin/api/\(action)", headers: h, body: Data((body ?? "").utf8))
    }

    /// An answer of the console, which must have the contract's shape.
    @discardableResult
    private func admin(_ f: FullApp, _ action: String, _ body: LynValue? = nil, method: String? = nil, _ t: AppTester? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> LynValue {
        let r = ask(t ?? f.tester, action, body?.toJSONString(), method: method)
        XCTAssertEqual(r.status, 200, "\(action): \(r.body.prefix(300))", file: file, line: line)
        let json = try r.json()
        XCTAssertEqual(f.contract.check("admin", String(action.prefix { $0 != "?" }), json), [], file: file, line: line)
        return json
    }

    @discardableResult
    private func admin(_ f: FullApp, _ action: String, _ t: AppTester, file: StaticString = #filePath, line: UInt = #line) throws -> LynValue { try admin(f, action, nil, method: nil, t, file: file, line: line) }

    private func refused(_ t: AppTester, _ action: String, _ body: String? = nil, method: String? = nil, _ headers: [String: String] = [:]) throws -> String {
        let r = ask(t, action, body, method: method, headers)
        return "\(r.status) \(try r.json()["error"]?.stringValue ?? "-")"
    }

    private func item(_ schema: LynValue, _ title: String) throws -> LynValue { try XCTUnwrap(schema["items"]?.arrayValue?.first { $0["title"] == .string(title) }, title) }

    private enum Page { case console, signIn, denied, other }
    private func page(_ t: AppTester, _ path: String = "/_lyn/admin") -> Page {
        let body = t.get(path, headers: ["Accept": "text/html"]).body
        return body.contains("<title>Sign In — ") ? .signIn : body.contains("<title>Access Denied — ") ? .denied : body.contains("id=\"admin-main\"") ? .console : .other
    }

    // MARK: The contract

    func testEveryActionAnswersInTheShapeOfTheContract() throws {
        let f = try full(users: false), t = f.tester
        XCTAssertEqual(f.contract.actions("admin"), Self.actions.sorted(), "every action is here")
        // Without accounts there is nobody to sign in as: the developer is in
        let open = try admin(f, "schema")
        XCTAssertEqual(open["loggedIn"], false); XCTAssertEqual(open["user"], .null); XCTAssertEqual(open["loginAvailable"], false); XCTAssertEqual(open["mode"], "dev-loopback")
        XCTAssertEqual(try admin(f, "rbac")["users"], [])
        XCTAssertEqual(page(t), .console)

        // With accounts, one of them has to
        try Migrator.migrate(directory: f.dir + "/database/migrations")
        try FullApp.fill()
        XCTAssertEqual(try refused(t, "schema"), "401 Unauthenticated")
        XCTAssertEqual(page(t), .signIn)
        XCTAssertEqual(try admin(f, "dev-login", ["id": 1])["user"], ["id": 1, "name": "Ada", "email": "ada@example.com", "role": "admin"])
        XCTAssertEqual(page(t), .console)
        XCTAssertNil(try f.studio("impersonation")["currentUser"]?["id"], "the console signs nobody in to the app")

        let schema = try admin(f, "schema")
        XCTAssertEqual(schema["title"], "Contract Admin"); XCTAssertEqual(schema["studioUrl"], "/_lyn/studio"); XCTAssertEqual(schema["prefix"], "/_lyn/admin")
        XCTAssertEqual(schema["features"], .array(PortInfo.adminFeatures.map { .string($0) })); XCTAssertEqual(schema["features"]?.arrayValue?.count, 8)
        XCTAssertEqual(schema["counts"]?["total"], 5); XCTAssertEqual(schema["counts"]?["byType"], ["action": 1, "form": 1, "import": 1, "stats": 1, "table": 1])
        XCTAssertEqual(schema["groups"], [["name": "Notes", "slug": "notes", "icon": "table", "order": 2, "description": "What people wrote", "count": 5, "types": ["action": 1, "form": 1, "import": 1, "stats": 1, "table": 1]]])
        let sweep = try item(schema, "Sweep")
        XCTAssertEqual(sweep["kind"], "admin_rpc"); XCTAssertEqual(sweep["discovery"], "registered"); XCTAssertEqual(sweep["confirm"], "Sure?"); XCTAssertEqual(sweep["danger"], true); XCTAssertEqual(sweep["path"], .null)
        let days = try XCTUnwrap(sweep["params"]?[0])
        XCTAssertEqual(days["valueType"], "int"); XCTAssertEqual(days["min"], 1); XCTAssertEqual(days["default"], 7); XCTAssertEqual(days["help"], "How old"); XCTAssertEqual(days["source"], "arg"); XCTAssertEqual(days["required"], false)
        XCTAssertEqual(sweep["params"]?[1]?["options"]?[0], ["value": "fast", "label": "fast"]); XCTAssertEqual(sweep["params"]?[1]?["placeholder"], "", "nothing is an empty text, not null")
        let find = try item(schema, "Find")
        XCTAssertEqual(find["placeholders"], ["team"]); XCTAssertEqual(find["ability"], "staff"); XCTAssertEqual(find["kind"], "admin_rpc", "it asks who it is, and nobody is signed in to the app")
        XCTAssertEqual(find["params"]?.arrayValue?.map { $0["source"] }, ["path", "query"])
        let counts = try item(schema, "Counts")
        XCTAssertEqual(counts["groupOrder"], 2); XCTAssertEqual(counts["autoLoad"], true); XCTAssertEqual(counts["source"], "ui/api/admin.lyns")

        func run(_ title: String, _ args: LynValue) throws -> LynValue { try admin(f, "invoke", ["id": try item(schema, title)["id"]!, "args": args]) }
        XCTAssertEqual(try run("Sweep", ["days": 3])["result"]?["days"], 3)
        XCTAssertEqual(try run("Counts", [:])["result"], ["notes": 2])
        XCTAssertEqual(try run("Find", ["team": "a/b c", "q": "irs"])["result"], ["items": [["id": 1, "title": "First"]], "team": "a/b c"])
        XCTAssertEqual(try run("Rename", ["id": 1, "title": "Longer"])["result"], ["title": "Longer"])
        XCTAssertEqual(try run("Import", ["csv": "title\nOne\n", "dryRun": true])["result"], 1)

        // Access Control: one of each, and what they add up to
        XCTAssertEqual(try admin(f, "rbac/permissions", ["key": "notes.clean", "label": "Clean", "category": "Notes", "description": "Tidy up"])["permission"]?["isCustom"], true)
        let role = try XCTUnwrap(try admin(f, "rbac/roles", ["name": "Desk", "description": "At the desk", "permissions": ["notes.clean", "cards.see"]])["role"])
        XCTAssertEqual(role["slug"], "desk"); XCTAssertEqual(role["permissions"], ["cards.see", "notes.clean"])
        let group = try XCTUnwrap(try admin(f, "rbac/groups", ["name": "Mornings", "description": "", "roleIds": [role["id"]!], "memberIds": ["2"]])["group"])
        XCTAssertEqual(group["memberCount"], 1); XCTAssertEqual(group["effectivePermissions"], ["cards.see", "notes.clean"])
        let rbac = try admin(f, "rbac")
        XCTAssertEqual(rbac["dbAvailable"], true); XCTAssertEqual(rbac["groups"]?[0]?["roles"]?[0]?["slug"], "desk"); XCTAssertEqual(rbac["users"]?.arrayValue?.map { $0["name"] }, ["Ada", "Bob", "Cy"])
        let kinds = Set((rbac["permissions"]?.arrayValue ?? []).flatMap { $0["sources"]?.arrayValue ?? [] }.compactMap { $0["kind"]?.stringValue })
        XCTAssertTrue(kinds.isSuperset(of: ["custom", "component_attr", "jsx_tag", "jsx_flow"]), "\(kinds)")
        XCTAssertEqual(try admin(f, "rbac/roles", ["id": role["id"]!, "name": "Front desk", "permissions": ["notes.clean"]])["role"]?["groupCount"], 1)
        let seen = try admin(f, "rbac/inspect?userId=2&check=notes.clean")
        XCTAssertEqual(seen["user"]?["name"], "Bob"); XCTAssertEqual(seen["roles"]?[0]?["sources"], ["group: Mornings"]); XCTAssertEqual(seen["check"], ["key": "notes.clean", "allowed": true])
        XCTAssertNil(try admin(f, "rbac/inspect?userId=2")["check"])
        XCTAssertEqual(try admin(f, "rbac/inspect?userId=3&check=notes.clean")["check"]?["allowed"], false)
        XCTAssertEqual(try admin(f, "schema")["rbacSummary"]?["roles"], 1)
        // (what is deleted is in the body, or in the query)
        XCTAssertEqual(try admin(f, "rbac/groups", ["id": group["id"]!], method: "DELETE")["deleted"], true)
        XCTAssertEqual(try admin(f, "rbac/groups", ["id": group["id"]!], method: "DELETE")["deleted"], false)
        XCTAssertEqual(try admin(f, "rbac/roles?id=\(role["id"]!.coercedString)", method: "DELETE")["deleted"], true)
        XCTAssertEqual(try admin(f, "rbac/permissions?key=notes.clean", method: "DELETE")["deleted"], true)
        XCTAssertEqual(try admin(f, "rbac/permissions", ["key": "notes.clean"], method: "DELETE")["deleted"], false)

        XCTAssertEqual(try admin(f, "docs")["sections"]?.arrayValue?.map { $0["id"] }, ["quickstart", "discovery", "attributes", "groups", "types", "fields", "csv", "rbac", "security"])
        XCTAssertEqual(try admin(f, "login", ["email": "ada@example.com", "password": "Ada knows"])["user"]?["name"], "Ada")
        try admin(f, "logout", [:])
        XCTAssertEqual(try refused(t, "schema"), "401 Unauthenticated")
        XCTAssertEqual(f.contract.unseen("admin"), [])
    }

    func testAnItemThatFailsSaysWhat() throws {
        let f = try full()
        Admin.register("fire", group: "Notes") { _, _ in throw LynFrameworkError("The printer is on fire") }
        Admin.register("monday", group: "Notes") { _, _ in throw RpcError("Not today", status: 409, data: ["until": "Monday"]) }
        Admin.register("odd", group: "Notes") { _, _ in ["big": 9_007_199_254_740_993, "text": "</script>\0é"] }
        try admin(f, "dev-login", ["id": 1])
        func failed(_ body: String) throws -> LynValue { try ask(f.tester, "invoke", body).json() }
        let short = try failed(#"{"id": "rename", "args": {"id": 1, "title": "x"}}"#)
        XCTAssertEqual(short["ok"], false); XCTAssertEqual(short["status"], 422); XCTAssertNotNil(short["errors"]?["title"]); XCTAssertNotNil(short["durationMs"])
        XCTAssertEqual(try failed(#"{"id": "monday"}"#)["data"], ["until": "Monday"])
        XCTAssertEqual(ask(f.tester, "invoke", #"{"id": "fire"}"#).status, 500)
        XCTAssertFalse(ask(f.tester, "invoke", #"{"id": "fire"}"#).body.contains("printer"), "only while hot reloading")
        XCTAssertEqual(try failed(#"{"id": "odd"}"#)["result"]?["big"], "9007199254740993")
        XCTAssertEqual(try refused(f.tester, "invoke", "{}"), "400 Specify an admin item id")
        XCTAssertEqual(try refused(f.tester, "invoke", #"{"id": "nope"}"#), "404 Unknown admin action 'nope'")
        XCTAssertTrue(try refused(f.tester, "invoke", #"{"id": "rename", "args": [1]}"#).hasPrefix("422 \"args\" must be an object"))
        XCTAssertEqual(ask(f.tester, "invoke", #"{"id": "rename", "args": []}"#).status, 422)
        // A function of a .lyns file that isn't compiled here, and one whose URL asks for more
        XCTAssertEqual(ask(f.tester, "invoke", #"{"id": "findNotes", "args": {}}"#).status, 404, "the URL without its team")
    }

    // MARK: What each action asks of a call

    func testTheHeaderItsOwnPageAndTheRightMethod() throws {
        let f = try full(), t = f.tester
        for action in Self.actions {
            XCTAssertTrue([401, 403].contains(t.get("/_lyn/admin/api/\(action)").status), action)
            try admin(f, "dev-login", ["id": 1])
            for header in ["", "yes", "0"] { XCTAssertEqual(try refused(t, action, nil, [AdminPanel.headerName: header]), "403 Missing X-Lyn-Admin header", action) }
            for site in ["cross-site", "same-site", String(decoding: [0xFF], as: UTF8.self), "same-origin, cross-site"] { XCTAssertTrue(try refused(t, action, nil, ["Sec-Fetch-Site": site]).hasPrefix("403 Cross-site"), "\(action) \(site)") }
            for origin in ["http://evil.example", "http://127.0.0.1:81", "https://localhost", "junk", String(decoding: [0xFF, 0], as: UTF8.self)] { XCTAssertTrue(try refused(t, action, nil, ["Origin": origin]).hasPrefix("403 Cross-origin"), "\(action) \(origin)") }
        }
        for (action, allowed, method) in [
            ("docs", "GET", "POST"), ("rbac", "GET", "POST"), ("rbac/inspect", "GET", "DELETE"), ("invoke", "POST", "GET"), ("rbac/roles", "POST, DELETE", "GET"), ("rbac/groups", "POST, DELETE", "PUT"),
            ("rbac/permissions", "POST, DELETE", "PATCH"), ("login", "POST", "GET"), ("logout", "POST", "GET"), ("dev-login", "POST", "GET")
        ] {
            let r = ask(t, action, "{}", method: method)
            XCTAssertEqual(r.status, 405, action); XCTAssertEqual(r.header("Allow"), allowed, action)
        }
        for action in ["nope", "rbac/nope", "schema/x", "rbacs", ""] { XCTAssertEqual(try refused(t, action), "404 Unknown admin API endpoint", action) }
        XCTAssertEqual(t.get("/_lyn/admin/nope").status, 404)
        XCTAssertNotEqual(page(t, "/_lyn/adminx"), .console)
        for path in ["/_lyn/admin", "/_lyn/admin/login"] {
            XCTAssertEqual(t.post(path).header("Allow"), "GET, HEAD")
            XCTAssertEqual(t.request(method: "HEAD", uri: path).status, 200)
            for (name, value) in [("Cache-Control", "no-store"), ("X-Frame-Options", "DENY"), ("Referrer-Policy", "no-referrer"), ("Content-Security-Policy", "frame-ancestors 'none'")] { XCTAssertEqual(t.get(path).header(name), value) }
        }
    }

    func testABodyIsAnObjectWithFieldsOfTheirTypes() throws {
        let f = try full(), t = f.tester
        try admin(f, "dev-login", ["id": 1])
        for action in ["invoke", "rbac/permissions", "rbac/roles", "rbac/groups", "login", "dev-login"] {
            for body in ["[]", "[1]", "null", "5", "\"x\"", "{", "{\"a\":}", "{\"id\": 1} x"] { XCTAssertEqual(try refused(t, action, body), "400 Send a JSON object", "\(action) \(body)"); RateLimiter.reset() }
        }
        for (action, field, values) in [
            ("invoke", "id", ["[]", "{}", "true"]), ("rbac/permissions", "key", ["[]", "{}", "true"]), ("rbac/permissions", "label", ["[]", "{}"]), ("rbac/permissions", "description", ["[\"x\"]"]),
            ("rbac/roles", "name", ["[]", "{}", "true"]), ("rbac/roles", "permissions", ["\"x\"", "{\"a\": 1}", "[[]]", "[{}]", "[true]"]), ("rbac/roles", "id", ["[]", "{}", "true", "1.5", "\"1x\"", "-1"]),
            ("rbac/groups", "roleIds", ["\"1\"", "{}", "[[]]", "[1.5]", "[true]"]), ("rbac/groups", "memberIds", ["\"1\"", "{}", "[[]]", "[null]"]),
            ("login", "email", ["[]", "{}", "true"]), ("login", "password", ["[]", "{}", "true"]), ("dev-login", "id", ["[]", "{}", "true", "1.5"])
        ] {
            for value in values {
                RateLimiter.reset()
                var base = ["name": "\"A name\"", "key": "\"a.key\"", "email": "\"ada@example.com\"", "password": "\"x\""]
                base[field] = value
                let answer = try refused(t, action, "{" + base.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ", ") + "}")
                XCTAssertTrue(answer.hasPrefix("422 ") && (answer.contains("\"\(field)\"") || answer.contains("\"id\"")), "\(action) \(field) \(value): \(answer)")
            }
        }
        XCTAssertEqual(try admin(f, "rbac")["roles"], [], "nothing of that was saved")
    }

    // MARK: Access Control

    func testAccessControlRefusesWhatItCantSave() throws {
        let f = try full(), t = f.tester
        try admin(f, "dev-login", ["id": 1])
        for (action, body, method, status) in [
            ("rbac/permissions", "{}", "POST", 422), ("rbac/permissions", #"{"key": "  "}"#, "POST", 422), ("rbac/permissions", #"{"key": "two words"}"#, "POST", 422), ("rbac/permissions", "{}", "DELETE", 400),
            ("rbac/roles", "{}", "POST", 422), ("rbac/roles", #"{"name": ""}"#, "POST", 422), ("rbac/roles", #"{"id": 999, "name": "Ghost"}"#, "POST", 422), ("rbac/roles", "{}", "DELETE", 400), ("rbac/roles", "", "DELETE", 400),
            ("rbac/groups", #"{"name": " "}"#, "POST", 422), ("rbac/groups", #"{"id": 999, "name": "Ghost"}"#, "POST", 422), ("rbac/groups", #"{"id": null}"#, "DELETE", 400),
            // Roles that don't exist
            ("rbac/groups", #"{"name": "A", "roleIds": [999]}"#, "POST", 422)
        ] {
            let answer = try refused(t, action, body, method: method)
            XCTAssertTrue(answer.hasPrefix("\(status) ") && !answer.hasSuffix(" -"), "\(action) \(body): \(answer)")
        }
        for (id, status) in [("", 400), ("%20", 400), ("99", 404), ("1x", 404), ("%00", 404), ("%F0%9F%8D%B5", 404)] { XCTAssertTrue(try refused(t, "rbac/inspect?userId=\(id)").hasPrefix("\(status) "), id) }
        let state = try admin(f, "rbac")
        XCTAssertEqual(state["roles"], []); XCTAssertEqual(state["groups"], [])
        XCTAssertEqual(try refused(t, "rbac/roles", #"{"id": 999, "name": "Ghost"}"#), "422 Role #999 not found.")
        XCTAssertEqual(try refused(t, "rbac/groups", #"{"id": 999, "name": "Ghost"}"#), "422 User group #999 not found.")
        // Members are kept as they are given: an account may be made later, or be one that only the app knows
        XCTAssertEqual(try admin(f, "rbac/groups", ["name": "A", "memberIds": ["99", "x"]])["group"]?["memberIds"], ["99", "x"])
    }

    func testNamesStayAsTypedAndSlugsApart() throws {
        let f = try full()
        try admin(f, "dev-login", ["id": 1])
        let names = ["Zoë & Söhne", "</script><b>", "🍵", "日本", "a\nb", "R&D", "'\"\\"]
        let slugs = try names.map { try admin(f, "rbac/roles", ["name": .string($0), "permissions": []])["role"]?["slug"]?.stringValue ?? "" }
        XCTAssertEqual(Set(slugs).count, names.count, "\(slugs)")
        XCTAssertTrue(try refused(f.tester, "rbac/roles", #"{"name": "R D"}"#).hasPrefix("422 "), "a name that gives a slug that is taken")
        XCTAssertEqual(try admin(f, "rbac/roles", ["name": "R D", "slug": "R D 2"])["role"]?["slug"], "r-d-2")
        XCTAssertEqual(Set(try admin(f, "rbac")["roles"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []), Set(names + ["R D"]))
    }

    func testWhatIsGoneLeavesNoHoles() throws {
        let f = try full()
        try admin(f, "dev-login", ["id": 1])
        try admin(f, "rbac/permissions", ["key": "a.b"])
        let role = try XCTUnwrap(try admin(f, "rbac/roles", ["name": "Gone soon", "permissions": ["a.b", "a.c"]])["role"]?["id"])
        let group = try XCTUnwrap(try admin(f, "rbac/groups", ["name": "Left over", "roleIds": [role, role], "memberIds": ["2", "2", "3"]])["group"])
        XCTAssertEqual(group["memberCount"], 2); XCTAssertEqual(group["roleIds"], [role])
        try admin(f, "rbac/permissions", ["key": "a.b"], method: "DELETE")
        XCTAssertEqual(try admin(f, "rbac")["roles"]?[0]?["permissions"], ["a.c"])
        try Db.table("users").where("id", 3).delete()
        XCTAssertEqual(try admin(f, "rbac/groups", ["id": group["id"]!, "name": "Left over", "roleIds": [role], "memberIds": ["2", "3"]])["group"]?["memberCount"], 2, "the page sends the whole list back")
        try admin(f, "rbac/roles", ["id": role], method: "DELETE")
        XCTAssertEqual(try admin(f, "rbac")["groups"]?[0]?["roleIds"], [])
        // A group that is gone is in no role's list either, not even when its rows with roles were left behind
        let other = try XCTUnwrap(try admin(f, "rbac/roles", ["name": "Stays"])["role"]?["id"])
        let two = try ["One", "Two"].map { try XCTUnwrap(try admin(f, "rbac/groups", ["name": .string($0), "roleIds": [other], "memberIds": ["2"]])["group"]?["id"]) }
        XCTAssertEqual(try admin(f, "rbac")["roles"]?[0]?["groupIds"], .array(two))
        try admin(f, "rbac/groups", ["id": two[0]], method: "DELETE")
        XCTAssertEqual(try admin(f, "rbac")["roles"]?[0]?["groupIds"], [two[1]])
        XCTAssertEqual(try admin(f, "rbac/inspect?userId=2")["groups"]?.arrayValue?.compactMap { $0["name"] }, ["Left over", "Two"])
    }

    /// Who may come in can't be known then: an error, and nobody is let in as if the app had no accounts.
    func testWhenTheDatabaseIsDown() throws {
        let f = try FullApp(self, FullApp.files, connected: false), signedIn = f.tester, was = f.dir + "/app.sqlite"
        Db.register(dsn: "sqlite:" + was)
        try Migrator.migrate(directory: f.dir + "/database/migrations")
        try FullApp.fill()
        try admin(f, "dev-login", ["id": 1])
        let role = try XCTUnwrap(try admin(f, "rbac/roles", ["name": "Desk", "permissions": ["a.b"]])["role"]?["id"])
        let file = f.dir + "/data/down.sqlite"
        try FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: true)
        Db.reset(); Db.register(dsn: "sqlite:" + file)
        for t in [signedIn, AppTester(f.app)] {
            for (action, body) in [("schema", nil), ("rbac", nil), ("login", #"{"email": "ada@example.com", "password": "Ada knows"}"#), ("dev-login", #"{"id": 1}"#), ("rbac/roles", #"{"name": "x"}"#)] {
                let r = ask(t, action, body)
                XCTAssertEqual(r.status, 503, "\(action): \(r.body.prefix(200))"); XCTAssertNil(try r.json()["items"])
                XCTAssertEqual(try r.json()["ok"], false, action)
                XCTAssertEqual(try r.json()["error"], "The database can't be reached, so Lyn can't check whether this console asks for a sign-in. The server's terminal or log has the details.", action)
            }
            let shown = t.get("/_lyn/admin")
            XCTAssertEqual(shown.status, 403)
            XCTAssertTrue(shown.body.contains("so Lyn can't check whether this console asks for a sign-in") || shown.body.contains("so Lyn can&#39;t check") || shown.body.contains("so Lyn can&#039;t check"), shown.body)
            XCTAssertFalse(shown.body.contains("sqlite"), "nothing of the driver's message")
            XCTAssertEqual(t.get("/_lyn/admin/login").status, 200, "the sign-in page itself")
        }
        XCTAssertThrowsError(try Permissions.createRole(name: "Lost")); XCTAssertThrowsError(try Permissions.updateRole(id: role.intValue!, name: "Lost", permissions: []))
        Db.reset(); Db.register(dsn: "sqlite:" + was)
        XCTAssertEqual(try admin(f, "rbac")["roles"]?.arrayValue?.map { $0["name"] }, ["Desk"], "and as it was, once it is there again")
    }

    /// What needs no accounts goes on while they can't be read: the console's own password, the app's rule, and no rule at all.
    func testWhatNeedsNoAccountsWorksWithoutThem() throws {
        let f = try FullApp(self, FullApp.files, connected: false), said = Locked<[String]>([])
        ErrorLog.use { e, place in said.withLock { $0.append("\(place): \(e.localizedDescription)") } }
        addTeardownBlock { ErrorLog.use(nil) }
        // A file that isn't a database, and one that is damaged: its table of tables can be read, its accounts can't
        let broken = f.dir + "/broken.sqlite", damaged = f.dir + "/damaged.sqlite"
        try Data(repeating: 0x78, count: 20_000).write(to: URL(fileURLWithPath: broken))
        for file in [broken, damaged] {
            Db.reset()
            if file == damaged {
                Db.register(dsn: "sqlite:" + file, wal: false)
                try Migrator.migrate(directory: f.dir + "/database/migrations")
                try FullApp.fill()
                let page = try XCTUnwrap(try Db.query("SELECT rootpage FROM sqlite_master WHERE name = 'users'").first?["rootpage"]?.intValue)
                let size = try XCTUnwrap(try Db.query("PRAGMA page_size").first?["page_size"]?.intValue)
                Db.reset()
                let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: file))
                try handle.seek(toOffset: UInt64((page - 1) * size)); try handle.write(contentsOf: Data(repeating: 0xFF, count: size)); try handle.close()
            }
            Db.register(dsn: "sqlite:" + file, wal: false)
            Session.reset(); Session.useDefault(DatabaseSessions(whenUsed: "default"))
            let login = #"{"email": "ada@example.com", "password": "Ada knows"}"#
            try f.app.enableAdmin()
            XCTAssertEqual(ask(AppTester(f.app), "login", login).status, 503, file)
            XCTAssertNotEqual(page(AppTester(f.app)), .console)

            Env.set("LYN_ADMIN_PASSWORD", "long-enough-password")
            try f.app.enableAdmin()
            let t = AppTester(f.app)
            t.get("/") // (a visitor with a cookie from before)
            XCTAssertEqual(ask(t, "schema").status, 401)
            XCTAssertEqual(ask(t, "login", #"{"email": "admin", "password": "wrong"}"#).status, 503, "it may be an account's password")
            XCTAssertEqual(ask(t, "login", #"{"email": "admin", "password": "long-enough-password"}"#).status, 200)
            let schema = ask(t, "schema")
            XCTAssertEqual(schema.status, 200, schema.body)
            XCTAssertEqual(try schema.json()["loggedIn"], true)
            XCTAssertEqual(try schema.json()["rbacSummary"]?["roles"], 0)
            XCTAssertEqual(page(t), .console)
            XCTAssertEqual(ask(AppTester(f.app), "schema").status, 401, "nobody else is signed in")
            XCTAssertEqual(ask(t, "logout", "{}").status, 200)
            XCTAssertEqual(ask(t, "schema").status, 401)
            Env.set("LYN_ADMIN_PASSWORD", nil)

            try f.app.enableAdmin(AdminPanelConfig(requireLogin: false))
            XCTAssertEqual(ask(AppTester(f.app), "schema").status, 200)
            try f.app.enableAdmin(AdminPanelConfig(guard: { $0.header("x-who") == "me" }))
            XCTAssertEqual(AppTester(f.app).get("/_lyn/admin/api/schema", headers: [AdminPanel.headerName: "1", "X-Who": "me"]).status, 200)
            XCTAssertEqual(ask(AppTester(f.app), "schema").status, 403)
        }
        XCTAssertTrue(said.current.contains { $0.hasPrefix("admin: reading the accounts: ") && $0.contains("database") }, "\(said.current)")
        XCTAssertLessThan(said.current.filter { $0.contains("a session: ") }.count, 6, "once a minute, not with each request: \(said.current)")
    }

    /// Roles or groups that can't be read aren't "none": whoever saves the page next would take them for that.
    func testWhenRolesOrGroupsCantBeRead() throws {
        let f = try full()
        try admin(f, "dev-login", ["id": 1])
        try admin(f, "rbac/roles", ["name": "Desk", "permissions": ["a.b"]])
        for (table, column) in [("lyn_roles", "slug"), ("lyn_role_permissions", "permission_key"), ("lyn_user_groups", "slug"), ("lyn_group_roles", "role_id"), ("lyn_user_group_members", "user_id")] {
            try Db.execute("ALTER TABLE \(table) RENAME COLUMN \(column) TO other")
            let r = ask(f.tester, "rbac")
            XCTAssertEqual(r.status, 500, table); XCTAssertNil(try r.json()["roles"], table); XCTAssertNotNil(try r.json()["error"]?.stringValue, table)
            try Db.execute("ALTER TABLE \(table) RENAME COLUMN other TO \(column)")
        }
        XCTAssertEqual(try admin(f, "rbac")["roles"]?.arrayValue?.map { $0["name"] }, ["Desk"])
    }

    /// An endpoint that the app puts into the console itself.
    func testAnEndpointThatTheAppRegisters() throws {
        let f = try full()
        Admin.registerEndpoint(id: "endpoint:PUT:/api/price", method: "put", path: "/api/price/{id}", fn: "setPrice", spec: AdminSpec(group: "Shop", type: .form, title: "Set the price"), params: [RpcParamSpec("id", type: .int), RpcParamSpec("cents", type: .int)], fields: [AdminFieldSpec(name: "cents", label: "Cents", input: "number")], isPublic: true)
        try admin(f, "dev-login", ["id": 1])
        let i = try item(try admin(f, "schema"), "Set the price")
        XCTAssertEqual(i["kind"], "endpoint"); XCTAssertEqual(i["method"], "PUT"); XCTAssertEqual(i["path"], "/api/price/{id}"); XCTAssertEqual(i["fn"], "setPrice")
        XCTAssertEqual(i["params"]?.arrayValue?.map { $0["name"] }, ["id", "cents"]); XCTAssertEqual(i["params"]?[1]?["label"], "Cents")
        XCTAssertTrue(try refused(f.tester, "invoke", #"{"id": "endpoint:PUT:/api/price", "args": {}}"#).hasPrefix("4"), "the page calls an endpoint at its own address")
    }

    func testAccessControlGivesNoMoreThanOneHas() throws {
        let f = try full()
        let clerk = try Permissions.createRole(name: "Clerk", permissions: ["admin.rbac", "notes.*"])
        try Permissions.createUserGroup(name: "Clerks", roleIds: [clerk.id], memberIds: ["2"])
        try f.app.enableAdmin(AdminPanelConfig(ability: "staff"))
        let t = AppTester(f.app)
        XCTAssertEqual(try admin(f, "login", ["email": "bob@example.com", "password": "Bob knows"], t)["user"]?["name"], "Bob")
        XCTAssertEqual(try admin(f, "schema", t)["mode"], "guarded")
        let mine = try XCTUnwrap(try admin(f, "rbac/roles", ["name": "Readers", "permissions": ["notes.read"]], t)["role"]?["id"])
        let money = try Permissions.createRole(name: "Money", permissions: ["money.move"])
        for (action, body, method) in [
            ("rbac/roles", #"{"name": "Owners", "permissions": ["notes.read", "money.move"]}"#, "POST"), ("rbac/roles", #"{"name": "All", "permissions": ["*"]}"#, "POST"),
            ("rbac/permissions", #"{"key": "money.count"}"#, "POST"), ("rbac/permissions", #"{"key": "money.move"}"#, "DELETE"),
            ("rbac/roles", #"{"id": \#(money.id), "name": "Money", "permissions": []}"#, "POST"), ("rbac/roles", #"{"id": \#(money.id)}"#, "DELETE"), ("rbac/groups", #"{"name": "Mine", "roleIds": [\#(money.id)], "memberIds": ["2"]}"#, "POST")
        ] { XCTAssertTrue(try refused(t, action, body, method: method).hasPrefix("403 "), "\(action) \(body)") }
        XCTAssertEqual(try admin(f, "rbac/roles", ["id": mine], method: "DELETE", t)["deleted"], true)
        // Somebody who may come in, but not here
        try Permissions.updateRole(id: clerk.id, name: "Clerk", permissions: ["notes.*"])
        XCTAssertFalse(try admin(f, "schema", t)["features"]?.arrayValue?.contains("rbac") ?? true)
        for (action, body) in [("rbac", nil), ("rbac/inspect?userId=1", nil), ("rbac/roles", #"{"name": "x"}"#), ("rbac/groups", #"{"name": "x"}"#)] { XCTAssertTrue(try refused(t, action, body).hasPrefix("403 Access Control is for"), action) }
        // And a member doesn't come in at all
        XCTAssertTrue(try refused(AppTester(f.app), "login", #"{"email": "cy@example.com", "password": "Cy knows"}"#).hasPrefix("403 "))
    }

    func testWithoutADatabase() throws {
        let f = try FullApp(self, [:], connected: false)
        Admin.reset()
        try f.app.enableAdmin(AdminPanelConfig(autoDiscover: false))
        XCTAssertEqual(try admin(f, "schema")["groups"], [])
        XCTAssertEqual(try admin(f, "rbac")["dbAvailable"], false)
        XCTAssertTrue(try refused(f.tester, "rbac/inspect?userId=1").hasPrefix("404 "))
        XCTAssertTrue(try refused(f.tester, "login", #"{"email": "a", "password": "b"}"#).hasPrefix("400 Nobody can sign in"))
        XCTAssertTrue(try refused(f.tester, "dev-login", #"{"id": 1}"#).hasPrefix("403 "))
        // Roles are kept until the app ends, as the page says
        XCTAssertEqual(try admin(f, "rbac/roles", ["name": "Desk"])["role"]?["slug"], "desk")
        XCTAssertEqual(try admin(f, "rbac")["roles"]?.arrayValue?.count, 1)
        try admin(f, "logout", [:])
    }

    // MARK: Signing in

    private func signIn(_ t: AppTester, _ name: String, _ password: String, _ headers: [String: String] = [:]) throws -> String {
        try refused(t, "login", LynValue.object(["email": .string(name), "password": .string(password)]).toJSONString(), headers)
    }

    func testSigningInWithAnAccountsPassword() throws {
        let f = try full(), t = f.tester
        XCTAssertEqual(try signIn(t, " ADA@example.com ", "Ada knows"), "200 -", "\(ask(t, "schema").body.prefix(200))")
        let first = t.cookieHeader
        XCTAssertEqual(try admin(f, "schema")["loggedIn"], true)
        XCTAssertEqual(try signIn(t, "ada@example.com", "Ada knows"), "200 -")
        XCTAssertNotEqual(t.cookieHeader, first, "another session each time")
        XCTAssertEqual(try refused(AppTester(f.app), "schema", nil, ["Cookie": first]), "401 Unauthenticated")
        try admin(f, "logout", [:])
        XCTAssertEqual(try refused(t, "schema"), "401 Unauthenticated")

        for body in ["{}", #"{"email": "ada@example.com"}"#, #"{"password": "x"}"#, #"{"email": " ", "password": "x"}"#, #"{"email": null, "password": null}"#] {
            XCTAssertEqual(try refused(t, "login", body), "422 Email/username and password are required.")
            RateLimiter.reset()
        }
        for (name, password) in [("ada@example.com", "wrong"), ("nobody@example.com", "x"), ("a\0da@example.com", "Ada knows"), ("' OR 1=1 --", "x"), ("🍵", "🍵"), (String(repeating: "x", count: 5000), "x")] {
            XCTAssertEqual(try signIn(t, name, password), "401 Invalid email/username or password.", String(name.prefix(30)))
            RateLimiter.reset()
        }
        XCTAssertTrue(try signIn(t, "bob@example.com", "Bob knows").hasPrefix("403 This account isn't an administrator's"))
        for body in ["{}", #"{"id": null}"#, #"{"id": ""}"#] { XCTAssertEqual(try refused(t, "dev-login", body), "422 Specify an admin account id") }
        for id in ["2", "99", "\"1 \"", "\"x\"", "9007199254740993"] { XCTAssertTrue(try refused(t, "dev-login", "{\"id\": \(id)}").hasPrefix("403 "), id) }
    }

    /// The one-click sign-in offers the administrators, not the first thousand accounts.
    func testAnAdministratorBehindAThousandCustomersIsOffered() throws {
        let f = try full(), t = f.tester
        try Db.transaction {
            for i in 100..<1200 { try Db.table("users").insert(["id": .int(Int64(i)), "name": "C", "email": .string("c\(i)@example.com"), "role": "customer"]) }
            try Db.table("users").insert(["id": 5000, "name": "Zoe", "email": "Zoe@example.com", "role": " Owner "])
        }
        XCTAssertTrue(t.get("/_lyn/admin/login").body.contains("Zoe@example.com"))
        XCTAssertEqual(try refused(t, "dev-login", #"{"id": 1199}"#).prefix(3), "403")
        try admin(f, "dev-login", ["id": 5000])
    }

    func testAnAccountThatChangedEndsItsSession() throws {
        for change in [["role": "member"], ["password": "pbkdf2_sha256$1000$x$y"], [:]] as [[String: LynValue]] {
            for quick in [true, false] {
                Db.reset(); RateLimiter.reset()
                let f = try full()
                if quick { try admin(f, "dev-login", ["id": 1]) } else { try admin(f, "login", ["email": "ada@example.com", "password": "Ada knows"]) }
                try admin(f, "schema")
                if change.isEmpty { try Db.table("users").where("id", 1).delete() } else { try Db.table("users").where("id", 1).update(change) }
                XCTAssertEqual(try refused(f.tester, "schema"), "401 Unauthenticated", "\(change) \(quick)")
                XCTAssertEqual(page(f.tester), .signIn)
            }
        }
        // A new name shows at once
        Db.reset()
        let f = try full()
        try admin(f, "dev-login", ["id": 1])
        try Db.table("users").where("id", 1).update(["name": "Countess"])
        XCTAssertEqual(try admin(f, "schema")["user"]?["name"], "Countess")
        // A cookie that somebody changed is nobody's
        let cookie = f.tester.cookieHeader
        for odd in [cookie.dropLast() + (cookie.hasSuffix("a") ? "b" : "a"), cookie + "x", "lyn_session=;", cookie.replacingOccurrences(of: "=", with: "=x")] { XCTAssertEqual(try refused(AppTester(f.app), "schema", nil, ["Cookie": String(odd)]), "401 Unauthenticated", String(odd)) }
    }

    func testTheEnvironmentsPassword() throws {
        let f = try full()
        Env.set("LYN_ADMIN_PASSWORD_HASH", Auth.hash("supersecret"))
        XCTAssertEqual(page(f.tester), .signIn)
        XCTAssertEqual(try signIn(f.tester, "admin", "wrong"), "401 Invalid email/username or password.")
        XCTAssertEqual(try signIn(f.tester, "other", "supersecret"), "401 Invalid email/username or password.")
        XCTAssertEqual(try signIn(f.tester, "Admin", "supersecret"), "200 -")
        XCTAssertEqual(try admin(f, "schema")["user"]?["id"], "env-admin")
        XCTAssertEqual(try admin(f, "schema")["mode"], "guarded")
        Env.set("LYN_ADMIN_PASSWORD_HASH", Auth.hash("supersecret"))
        XCTAssertEqual(try refused(f.tester, "schema"), "401 Unauthenticated", "another hash: sign in again")
        // The other names, with an address of its own
        Env.set("LYN_ADMIN_PASSWORD_HASH", nil)
        Env.set("ADMIN_PASSWORD", "supersecret"); Env.set("ADMIN_EMAIL", "ops@example.com")
        XCTAssertEqual(try signIn(f.tester, "ops@example.com", "supersecret"), "200 -")
        XCTAssertEqual(try signIn(f.tester, "ada@example.com", "Ada knows"), "200 -", "an administrator of the table too")
        // In production it is the way in, at any name and through a proxy
        Env.set("LYN_ENV", "production")
        let app = LynApp(project: f.app.project)
        try app.enableAdmin()
        let t = AppTester(app).fromIp("203.0.113.9").withHeader("Host", "shop.example")
        XCTAssertEqual(try refused(t, "schema"), "401 Unauthenticated")
        XCTAssertEqual(try signIn(t, "ops@example.com", "supersecret", ["Host": "shop.example"]), "200 -")
        XCTAssertEqual(ask(t, "schema").status, 200)
        XCTAssertFalse(t.get("/_lyn/admin/login").body.contains("ada@example.com"), "no quick sign-in")
        Env.set("LYN_ADMIN_HOSTS", "other.example")
        XCTAssertTrue(try refused(t, "schema").hasPrefix("403 Lyn Admin does not answer to Host 'shop.example'"))
    }

    func testProductionIsClosedWithoutARule() throws {
        let f = try full()
        Env.set("LYN_ENV", "production")
        XCTAssertThrowsError(try LynApp(project: f.app.project).enableAdmin())
        XCTAssertThrowsError(try LynApp(project: f.app.project).enableAdmin(AdminPanelConfig(requireLogin: false)))
        // Without a sign-in only while developing: a password or an authenticator doesn't open it, and the answer says why
        for config in [AdminPanelConfig(authenticate: { _, _, _ in ["id": 1] }, requireLogin: false), AdminPanelConfig(requireLogin: false)] {
            Env.set("LYN_ADMIN_PASSWORD", config.authenticate == nil ? "supersecret" : nil)
            let app = LynApp(project: f.app.project)
            try app.enableAdmin(config)
            let t = AppTester(app)
            for action in ["schema", "login"] {
                let answer = try refused(t, action, action == "login" ? #"{"email": "admin", "password": "supersecret"}"# : nil)
                XCTAssertTrue(answer.hasPrefix("403 ") && answer.contains("requireLogin: false"), answer)
            }
            XCTAssertEqual(page(t), .denied)
            XCTAssertEqual(page(t, "/_lyn/admin/login"), .denied)
        }
    }

    func testAnAppsOwnRules() throws {
        let f = try full()
        func console(_ config: AdminPanelConfig) throws -> AppTester { let app = LynApp(project: f.app.project); try app.enableAdmin(config); return AppTester(app) }
        // A guard alone
        XCTAssertEqual(try refused(try console(AdminPanelConfig(guard: { $0.header("x-team") == "ops" })).withHeader("X-Team", "ops"), "schema"), "200 -")
        let kept = try console(AdminPanelConfig(guard: { _ in false }))
        XCTAssertTrue(try refused(kept, "schema").hasPrefix("403 Your request was rejected")); XCTAssertEqual(page(kept), .denied)
        // The app's own accounts, who are kept without a mark
        let own = try console(AdminPanelConfig(authenticate: { name, password, _ in password == "pw" ? ["id": 9, "name": .string(name), "password": "x"] : nil }))
        XCTAssertEqual(try signIn(own, "ops", "no"), "401 Invalid email/username or password.")
        XCTAssertEqual(try signIn(own, "ada@example.com", "Ada knows"), "401 Invalid email/username or password.", "not the table's")
        XCTAssertEqual(try signIn(own, "ops", "pw"), "200 -")
        XCTAssertEqual(try admin(f, "schema", own)["user"], ["id": 9, "name": "ops", "email": .null, "role": .null])
        try admin(f, "rbac", own)
        // An ability, for who is signed in to the app
        let staff = try console(AdminPanelConfig(ability: "staff"))
        XCTAssertEqual(try refused(staff, "schema"), "401 Unauthenticated")
        XCTAssertEqual(staff.post("/api/enter/2").status, 200)
        XCTAssertEqual(try refused(staff, "schema"), "200 -")
        try Db.table("users").where("id", 2).update(["role": "member"])
        XCTAssertTrue(try refused(staff, "schema").hasPrefix("403 Signed-in account lacks"), "demoted, and still signed in to the app")
        // Another page for signing in
        Auth.configure(loginRedirect: "/login")
        XCTAssertEqual(try console(AdminPanelConfig(ability: "staff", builtInLogin: false)).get("/_lyn/admin", headers: ["Accept": "text/html"]).header("Location"), "/login")
        // Another place, and whoever asks for a sign-in while developing without accounts
        let elsewhere = try console(AdminPanelConfig(prefix: "back office/", title: "A & </title>", requireLogin: true))
        XCTAssertEqual(page(elsewhere, "/back%20office"), .other)
        XCTAssertTrue(elsewhere.get("/back office", headers: ["Accept": "text/html"]).body.contains("A &amp; &lt;/title&gt;"))
    }

    func testGuessingIsSlowedDown() throws {
        let f = try full(), t = f.tester
        for _ in 0..<10 { XCTAssertEqual(try signIn(t, "ada@example.com", "guess"), "401 Invalid email/username or password.") }
        let r = ask(t, "login", #"{"email": "ada@example.com", "password": "Ada knows"}"#)
        XCTAssertEqual(r.status, 429); XCTAssertNotNil(r.header("Retry-After")); XCTAssertTrue(r.body.contains("Too many login attempts"))
        // Many addresses on one account; the owner's own address isn't held up by them
        RateLimiter.reset()
        try f.app.enableAdmin(AdminPanelConfig(ability: "staff"))
        func from(_ ip: String, _ password: String) throws -> String { try signIn(AppTester(f.app).fromIp(ip), "ada@example.com", password) }
        XCTAssertEqual(try from("198.51.100.1", "Ada knows"), "200 -")
        for i in 0..<20 { XCTAssertEqual(try from("203.0.113.\(i)", "guess"), "401 Invalid email/username or password.", "\(i)") }
        XCTAssertTrue(try from("203.0.113.200", "Ada knows").hasPrefix("429 "))
        XCTAssertEqual(try from("198.51.100.1", "Ada knows"), "200 -")
        // One network of IPv6 addresses is one guesser
        XCTAssertEqual(RateLimiter.addressKey("2001:db8:1:2::1"), RateLimiter.addressKey("2001:db8:1:2:ffff::9"))
        XCTAssertNotEqual(RateLimiter.addressKey("2001:db8:1:2::1"), RateLimiter.addressKey("2001:db8:1:3::1"))
    }

    // MARK: Which items there are

    func testWhatTheConsoleFindsByItself() throws {
        let f = try full()
        Admin.reset()
        func endpoint(_ method: String, _ path: String, _ name: String, _ params: [RpcParamSpec] = [], _ a: HandlerAttributes = HandlerAttributes()) {
            f.app.routes.addEndpoint(EndpointRoute(method: method, pattern: path, name: name, params: params, attributes: a) { _, _ in Response.json("done") })
        }
        endpoint("GET", "/api/admin/orders/stats", "orderStats"); endpoint("GET", "/api/admin/orders/log", "orderEvents"); endpoint("GET", "/api/admin/orders/trend", "salesByMonth")
        endpoint("DELETE", "/api/admin/orders/{id}", "removeOrder", [RpcParamSpec("id", type: .int)]); endpoint("POST", "/api/admin/orders", "addOrder", [RpcParamSpec("customerEmail", type: .string), RpcParamSpec("dueDate", type: .string), RpcParamSpec("notes", type: .string, optional: true), RpcParamSpec("lines", type: .array), RpcParamSpec("webhookUrl", type: .string), RpcParamSpec("apiToken", type: .string), RpcParamSpec("price", type: .double), RpcParamSpec("rush", type: .bool, defaultValue: false)])
        endpoint("POST", "/api/admin/orders/csv", "bulkImport", [RpcParamSpec("file", type: .any)]); endpoint("GET", "/api/admin/health", "health"); endpoint("GET", "/api/orders", "publicOrders")
        ServerRegistry.register(ServerRegistry.Entry(name: "admin_list_users") { _, _ in [] })
        ServerRegistry.register(ServerRegistry.Entry(name: "purgeAll", attributes: HandlerAttributes(authRequired: true, authAbility: "admin.purge")) { _, _ in true })
        try admin(f, "dev-login", ["id": 1])
        let items = try admin(f, "schema")["items"]?.arrayValue ?? []
        func find(_ fn: String) -> LynValue? { items.first { $0["fn"] == .string(fn) } }
        XCTAssertNil(find("publicOrders"))
        XCTAssertEqual(["orderStats", "orderEvents", "salesByMonth", "removeOrder", "addOrder", "bulkImport", "health", "admin_list_users", "purgeAll"].map { find($0)?["type"]?.stringValue ?? "-" }, ["stats", "log", "table", "action", "form", "import", "detail", "table", "action"])
        XCTAssertEqual(find("removeOrder")?["danger"], true); XCTAssertEqual(find("removeOrder")?["confirm"], "Are you sure you want to run Remove Order?"); XCTAssertEqual(find("removeOrder")?["group"], "Orders"); XCTAssertEqual(find("removeOrder")?["discovery"], "convention")
        XCTAssertEqual(find("addOrder")?["params"]?.arrayValue?.map { $0["input"] }, ["email", "date", "textarea", "json", "url", "password", "number", "checkbox"])
        XCTAssertEqual(find("bulkImport")?["hasUpload"], true); XCTAssertEqual(find("bulkImport")?["kind"], "endpoint")
        XCTAssertEqual(find("purgeAll")?["ability"], "admin.purge")
        try f.app.enableAdmin(AdminPanelConfig(autoDiscover: false))
        XCTAssertEqual(try admin(f, "schema")["items"], [])
    }

    func testGroupsNeverShareATab() throws {
        let f = try full(users: false)
        Admin.reset()
        try f.app.enableAdmin(AdminPanelConfig(autoDiscover: false))
        for (i, group) in ["R&D", "R D", "日本", "🍵", "Overview", "docs"].enumerated() { Admin.register("i\(i)", group: group) { _, _ in nil } }
        let slugs = try admin(f, "schema")["groups"]?.arrayValue?.compactMap { $0["slug"]?.stringValue } ?? []
        XCTAssertEqual(Set(slugs).count, 6, "\(slugs)")
        XCTAssertTrue(Set(slugs).isDisjoint(with: ["overview", "docs", "rbac"]))
    }

    /// A panel's own ability holds for the console too.
    func testAnItemsAbilityHoldsInTheConsole() throws {
        let f = try full()
        Admin.register("secret", group: "Notes", title: "Secret", ability: "owners") { _, _ in "gold" }
        Auth.defineGate("owners") { user, _ in user["name"] == "Eve" }
        try f.app.enableAdmin(AdminPanelConfig(ability: "staff"))
        try admin(f, "login", ["email": "bob@example.com", "password": "Bob knows"])
        XCTAssertFalse(try admin(f, "schema")["items"]?.arrayValue?.contains { $0["title"] == "Secret" } ?? true)
        XCTAssertEqual(try refused(f.tester, "invoke", #"{"id": "secret"}"#), "403 Forbidden")
    }
}
