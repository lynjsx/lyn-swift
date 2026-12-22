import XCTest
import Foundation
@testable import LynSwift

/// Who may reach what: the admin console, its functions, the tools of development, and the data of others.
final class GuardTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Env.reset()
        Auth.reset()
        Session.reset()
        ServerRegistry.reset()
        ComponentRegistry.reset()
        Permissions.reset()
        Db.reset()
        RateLimiter.reset()
        Admin.reset()
        Attributes.resetMiddlewares()
    }

    private let ran = Locked<[String]>([])

    private func adminFunction(_ name: String, _ attributes: HandlerAttributes = HandlerAttributes()) {
        let ran = self.ran
        ServerRegistry.register(ServerRegistry.Entry(name: name, attributes: attributes) { _, _ in ran.withLock { $0.append(name) }; return .bool(true) })
        Admin.registerCompiled(id: name, spec: AdminSpec(title: name), params: [], attributes: attributes)
    }

    private func adminCall(_ tester: AppTester, _ action: String, _ body: LynValue = .object([:]), _ headers: [String: String] = [:]) -> TestResponse {
        tester.postJson("/_lyn/admin/api/\(action)", body, headers: headers.merging([AdminPanel.headerName: "1"]) { $1 })
    }

    // MARK: (1) Admin functions are the admin's

    func testAnonymousCallersCantRunAdminFunctions() throws {
        adminFunction("wipe_all")
        adminFunction("wipe_guarded", HandlerAttributes(authRequired: true))
        let app = LynApp()
        let guarded = EndpointRoute(method: "POST", pattern: "/api/wipe", name: "wipe_url") { [ran] _, _ in ran.withLock { $0.append("url") }; return Response.noContent() }
        app.routes.addEndpoint(guarded)
        Admin.registerCompiled(id: "wipe_url", spec: AdminSpec(title: "x"), params: [], attributes: HandlerAttributes(), kind: "endpoint", path: "/api/wipe")
        Env.set("LYN_ADMIN_PASSWORD", "sesame")
        try app.enableAdmin()
        let tester = AppTester(app)
        XCTAssertGreaterThanOrEqual(tester.rpc("wipe_all").status, 400)
        XCTAssertGreaterThanOrEqual(tester.rpc("wipe_guarded").status, 400)
        let batch = tester.postJson("/_lyn/rpc", .object(["batch": .array([.object(["fn": "wipe_all", "args": .array([])])])]), headers: ["X-Lyn-Rpc": "1"])
        XCTAssertFalse(batch.body.contains("\"ok\":true,\"result\""), batch.body)
        XCTAssertGreaterThanOrEqual(tester.post("/api/wipe").status, 400)
        XCTAssertEqual(ran.current, [])
        // The console runs it
        _ = tester.actingAs(["id": "u", "role": "member"]).rpc("wipe_all")
        XCTAssertEqual(ran.current, [], "nor a signed-in user who is no admin")
        tester.guest()
        XCTAssertEqual(adminCall(tester, "invoke", .object(["id": "wipe_all"])).status, 401)
        XCTAssertEqual(adminCall(tester, "login", ["username": "admin", "password": "sesame"]).status, 200)
        XCTAssertEqual(adminCall(tester, "invoke", .object(["id": "wipe_all"])).status, 200)
        XCTAssertEqual(ran.current, ["wipe_all"])
        XCTAssertEqual(tester.post("/api/wipe").status, 204, "an admin may use the URL")
    }

    // MARK: (2) The console is for admins

    func testAnOrdinaryUserIsNoAdmin() throws {
        for (what, config) in [
            ("password", AdminPanelConfig(requireLogin: true)),
            ("authenticate", AdminPanelConfig(authenticate: { u, p, _ in u == "boss" && p == "sesame" ? ["id": "1", "name": "Boss"] : nil }, requireLogin: true)),
            ("password, in development", AdminPanelConfig(requireLogin: false))
        ] {
            Env.reset()
            Session.reset()
            if what.hasPrefix("password") { Env.set("ADMIN_PASSWORD", "sesame") }
            let app = LynApp()
            try app.enableAdmin(config)
            let tester = AppTester(app).actingAs(["id": "7", "email": "ann@example.com", "role": "member"])
            for action in ["schema", "rbac", "invoke"] { XCTAssertGreaterThanOrEqual(adminCall(tester, action).status, 401, "\(what): \(action)") }
            XCTAssertFalse(tester.get("/_lyn/admin").body.contains("tb-section-menu"), what)
            // Who signs in there is
            let admin = AppTester(app)
            XCTAssertEqual(adminCall(admin, "login", .object(["username": .string(what == "authenticate" ? "boss" : "admin"), "password": "sesame"])).status, 200, what)
            XCTAssertEqual(adminCall(admin, "schema").status, 200, what)
        }
    }

    func testAnOrdinaryAccountsPasswordDoesntOpenTheConsole() throws {
        _ = try Db.connect("sqlite::memory:")
        _ = try Db.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT, password TEXT, role TEXT)")
        for (email, role) in [("ann@example.com", "member"), ("root@example.com", "admin")] {
            _ = try Db.table("users").insert(["email": .string(email), "password": .string(LynCrypto.hashPassword("pw")), "role": .string(role)])
        }
        Env.set("ADMIN_PASSWORD", "sesame")
        let app = LynApp()
        try app.enableAdmin(AdminPanelConfig(requireLogin: true))
        let ann = AppTester(app)
        XCTAssertGreaterThanOrEqual(adminCall(ann, "login", .object(["email": "ann@example.com", "password": "pw"])).status, 401)
        XCTAssertGreaterThanOrEqual(adminCall(ann, "schema").status, 401)
        let root = AppTester(app)
        XCTAssertEqual(adminCall(root, "login", .object(["email": "root@example.com", "password": "pw"])).status, 200)
        XCTAssertEqual(adminCall(root, "schema").status, 200)
    }

    // MARK: (3) Through a proxy isn't local

    func testARequestThroughAProxyIsNotLocal() throws {
        let app = LynApp(project: LynProject(rootDir: NSTemporaryDirectory()))
        try app.hot()
        try app.enableStudio()
        try app.enableAdmin(AdminPanelConfig(requireLogin: false))
        let proxied: [[String: String]] = [
            ["Host": "shop.example.com", "X-Forwarded-For": "203.0.113.9"],
            ["X-Forwarded-For": "203.0.113.9"], // nginx's own Host is the upstream's
            ["Forwarded": "for=203.0.113.9"], ["X-Real-IP": "203.0.113.9"], ["X-Forwarded-Host": "shop.example.com"],
            ["Host": "shop.example.com"]
        ]
        for headers in proxied {
            let t = AppTester(app)
            XCTAssertGreaterThanOrEqual(adminCall(t, "schema", .object([:]), headers).status, 401, "admin \(headers)")
            XCTAssertGreaterThanOrEqual(adminCall(t, "dev-login", .object([:]), headers).status, 401, "dev sign-in \(headers)")
            XCTAssertFalse(t.get("/_lyn/admin/login", headers: headers).body.contains("admin@localhost"), "dev accounts \(headers)")
            XCTAssertEqual(t.get("/_lyn/studio", headers: headers).status, 403, "studio \(headers)")
            XCTAssertEqual(t.get("/_lyn/hmr", headers: headers).status, 403, "hmr \(headers)")
        }
        let local = AppTester(app)
        XCTAssertEqual(adminCall(local, "schema").status, 200)
        XCTAssertEqual(local.get("/_lyn/studio").status, 200)
        XCTAssertEqual(local.get("/_lyn/hmr").status, 200)
    }

    // MARK: A token is its own request's

    func testOneRequestsUserIsNotTheNextOnes() throws {
        Auth.configure(secret: String(repeating: "k", count: 40))
        let token = try Auth.issueToken(payload: ["id": "1", "email": "ann@example.com", "name": "Ann"], type: Auth.tokenAccess)
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(pattern: "/me", name: "me") { _, _ in Response.text(Auth.user()?["name"]?.stringValue ?? "nobody") })
        XCTAssertEqual(app.handle(Request(method: "GET", uri: "/me", headers: ["authorization": "Bearer \(token)"])).bodyString, "Ann")
        XCTAssertEqual(app.handle(Request(method: "GET", uri: "/me")).bodyString, "nobody")
    }

    // MARK: (6) Transactions

    func testOtherThreadsStayOutOfAnOpenTransaction() throws {
        let path = NSTemporaryDirectory() + "lyn-tx-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let db = try Db.connect("sqlite:" + path)
        _ = try db.execute("CREATE TABLE notes (body TEXT)")
        let opened = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            opened.wait()
            _ = try? Db.table("notes").insert(["body": "theirs"])
            done.signal()
        }
        XCTAssertThrowsError(try db.transaction {
            _ = try Db.table("notes").insert(["body": "mine"])
            opened.signal()
            Thread.sleep(forTimeInterval: 0.15)
            throw LynFrameworkError("rolled back")
        })
        done.wait()
        XCTAssertEqual(try Db.table("notes").get().compactMap { $0["body"]?.stringValue }, ["theirs"])
        // Hooks run after the commit, and may use the database
        let seen = Locked<Int>(0)
        try db.transaction { db.afterCommit { seen.current = (try? Db.table("notes").count()) ?? -1 } }
        XCTAssertEqual(seen.current, 1)
    }

    // MARK: (7) A value is a value

    func testAValueIsNeverAnOperatorNorAFilterLost() throws {
        _ = try Db.connect("sqlite::memory:")
        _ = try Db.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)")
        for (n, a) in [("ann", 30), ("!=", 40), ("bob", 50)] { _ = try Db.table("users").insert(["name": .string(n), "age": .int(Int64(a))]) }
        let name: String = "!="
        let id = 1
        let nobody: String? = nil
        XCTAssertEqual(try Db.table("users").where("name", name).get().compactMap { $0["age"]?.intValue }, [40])
        XCTAssertEqual(try Db.table("users").where("name", "like").count(), 0)
        XCTAssertEqual(try Db.table("users").where("id", id).count(), 1, "a filter with an Int is a filter")
        XCTAssertEqual(try Db.table("users").where("name", nobody).count(), 0, "nil is NULL")
        XCTAssertEqual(try Db.table("users").where("age", ">", 30).count(), 2)
        XCTAssertEqual(try Db.table("users").where("age", ">", .null).count(), 0)
        XCTAssertEqual(try Db.table("users").where("age", "=", .int(30)).count(), 1)
        XCTAssertEqual(try Db.table("users").where("name", "!=", name).count(), 2)
        // What can't be a filter stops the query, rather than leaving it out
        XCTAssertThrowsError(try Db.table("users").whereNull("bad name").delete())
        XCTAssertThrowsError(try Db.table("users").whereIn("x\"y", [.int(1)]).delete())
        XCTAssertThrowsError(try Db.table("users").where("age", "; DROP", .int(1)).delete())
        XCTAssertThrowsError(try Db.table("users").orWhere("bad name", "=", .int(1)).get())
        XCTAssertEqual(try Db.table("users").count(), 3)
    }
}
