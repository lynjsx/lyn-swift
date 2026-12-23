import XCTest
@testable import LynSwift

/// Parts that Studio, the console and the server are made of, one by one.
final class PartsTests: ServerTestCase {
    override func tearDown() { Cache.reset(); super.tearDown() }

    // MARK: Stores

    func testWhatIsInTheCache() throws {
        let fake = try FakeServers(), dir = try folder(["cache/note.txt": "not of the cache", "cache/cache_broken.json": "{", "cache/cache_old.json": #"{"val": 1}"#])
        let redis = try RedisCache(url: "redis://:secret@127.0.0.1:\(fake.port("redis"))", prefix: "shop:")
        try RedisCache(url: "redis://:secret@127.0.0.1:\(fake.port("redis"))", prefix: "other:").put("k", 1)
        for (name, store) in [("memory", MemoryCache()), ("files", FileCache(directory: dir + "/cache")), ("redis", redis)] as [(String, any CacheStoreProtocol & CacheListing)] {
            Cache.use(store)
            for key in ["tea 🍵", "a\"b", "</script>"] { store.put(key, ["n": 1], ttlSeconds: 60) }
            store.put("for ever", "x", ttlSeconds: nil)
            store.put("short", "x", ttlSeconds: 1)
            Thread.sleep(forTimeInterval: 1.1)
            let all = try store.entries(limit: 200)
            XCTAssertEqual(all.map(\.key).filter { $0 != "cache_old.json" }, ["</script>", "a\"b", "for ever", "tea 🍵"], name)
            XCTAssertEqual(all.contains { $0.key == "cache_old.json" }, name == "files", "a file of an older version has no key, and shows")
            for entry in all {
                XCTAssertGreaterThan(entry.bytes, 0, name)
                XCTAssertEqual(entry.expiresAt == nil, ["for ever", "cache_old.json"].contains(entry.key), "\(name) \(entry.key)")
                if let at = entry.expiresAt { XCTAssertEqual(Double(at), Date().timeIntervalSince1970 + 60, accuracy: 5, name) }
            }
            XCTAssertEqual(try store.entries(limit: 2).count, 2, name)
        }
    }

    func testLimitsInAFolder() throws {
        let dir = try folder()
        RateLimiter.useDirectory(dir + "/limits")
        XCTAssertEqual(RateLimiter.hits(key: "k"), 0)
        for left in [1, 0] { XCTAssertEqual(RateLimiter.attempt(key: "k", maxAttempts: 2, decaySeconds: 60).remaining, left) }
        let over = RateLimiter.attempt(key: "k", maxAttempts: 2, decaySeconds: 60)
        XCTAssertFalse(over.allowed)
        XCTAssertTrue((1...60).contains(over.retryAfter))
        XCTAssertEqual(RateLimiter.hits(key: "k"), 2, "looking uses nothing")
        XCTAssertEqual(RateLimiter.hits(key: "other"), 0)
        RateLimiter.reset(); RateLimiter.useDirectory(dir + "/limits")
        XCTAssertFalse(RateLimiter.attempt(key: "k", maxAttempts: 2, decaySeconds: 60).allowed, "the next start knows it")
        RateLimiter.clear(key: "k")
        XCTAssertTrue(RateLimiter.attempt(key: "k", maxAttempts: 2, decaySeconds: 60).allowed)
        for file in try FileManager.default.contentsOfDirectory(atPath: dir + "/limits") { try "{".write(toFile: "\(dir)/limits/\(file)", atomically: true, encoding: .utf8) }
        XCTAssertTrue(RateLimiter.attempt(key: "k", maxAttempts: 1, decaySeconds: 60).allowed, "a broken file is as none")
    }

    func testAnAddressIsCountedOnce() {
        XCTAssertEqual(RateLimiter.addressKey("::ffff:203.0.113.9"), "203.0.113.9", "the same visitor, over IPv6")
        XCTAssertEqual(RateLimiter.addressKey("203.0.113.9"), "203.0.113.9")
        XCTAssertEqual(RateLimiter.addressKey("0:0::1"), "::1")
        XCTAssertNotEqual(RateLimiter.addressKey("::2"), "::1")
        XCTAssertEqual(RateLimiter.addressKey("a:b"), "a:b", "no address stays as it is")
    }

    // MARK: Accounts and Access Control

    /// Without a database the console keeps them until the app ends, with the same rules.
    func testRolesAndGroupsWithAndWithoutADatabase() throws {
        func says(_ status: Int, _ part: String, line: UInt = #line, _ body: () throws -> Void) {
            XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual(($0 as? RpcError)?.status, status, line: line); XCTAssertTrue($0.localizedDescription.contains(part), $0.localizedDescription, line: line) }
        }
        for connected in [false, true] {
            Permissions.reset()
            if connected { try Db.connect("sqlite::memory:") }
            let desk = try Permissions.createRole(name: "Desk", permissions: ["tea.sell, tea.read"]), boss = try Permissions.createRole(name: "Boss", permissions: ["*"], isSystem: true)
            XCTAssertEqual(desk.permissions, ["tea.read", "tea.sell"])
            let again = try Permissions.createRole(name: "Desk", description: "At the door", permissions: ["tea.read"])
            XCTAssertEqual(again.id, desk.id, "a bootstrap file runs at every start")
            XCTAssertEqual(Permissions.allRoles().map(\.description), ["At the door", ""])
            says(422, "There is a role 'desk' already") { _ = try Permissions.createRole(name: "Desk", slug: nil, description: "", permissions: [], isSystem: false, replace: false) }
            says(422, "Another role is called 'boss'") { try Permissions.updateRole(id: desk.id, name: "Desk", slug: "Boss") }
            says(422, "Role #77 not found.") { try Permissions.updateRole(id: 77, name: "x") }
            XCTAssertEqual(try Permissions.updateRole(id: desk.id, name: "Front desk", permissions: ["tea.sell"]).slug, "desk", "its slug stays")
            try Permissions.setRolePermissions(roleId: desk.id, permissions: ["tea.sell", "tea.count"])
            XCTAssertEqual(Permissions.allRoles().first?.permissions, ["tea.count", "tea.sell"])
            XCTAssertEqual(Permissions.allRoles().map(\.isSystem), [false, true])

            says(422, "Role #77 not found.") { try Permissions.createUserGroup(name: "Morning", roleIds: [desk.id, 77]) }
            let morning = try Permissions.createUserGroup(name: "Morning", roleIds: [desk.id], memberIds: ["1", "1"])
            XCTAssertEqual(try Permissions.createUserGroup(name: "Morning", description: "Until noon", roleIds: [desk.id], memberIds: ["1"]).id, morning.id)
            let night = try Permissions.createUserGroup(name: "Night")
            says(422, "There is a group 'morning' already") { _ = try Permissions.createUserGroup(name: "Morning", slug: nil, description: "", roleIds: [], memberIds: [], replace: false) }
            says(422, "Another group is called 'night'") { try Permissions.updateUserGroup(id: morning.id, name: "x", slug: "Night") }
            says(422, "Role #77 not found.") { try Permissions.updateUserGroup(id: morning.id, name: "x", roleIds: [77]) }
            says(422, "User group #77 not found.") { try Permissions.updateUserGroup(id: 77, name: "x") }
            says(422, "User group #77 not found.") { try Permissions.assignRoleToGroup(groupId: 77, roleId: desk.id) }
            says(422, "User group #77 not found.") { try Permissions.addUserToGroup(groupId: 77, userId: "1") }
            says(422, "Role #77 not found.") { try Permissions.assignRoleToGroup(groupId: morning.id, roleId: 77) }
            says(422, "Role #77 not found.") { try Permissions.assignRoleToUser(userId: "1", roleId: 77) }
            XCTAssertEqual(try Permissions.updateUserGroup(id: night.id, name: "Late", memberIds: ["3"]).slug, "night")
            for _ in 0..<2 {
                try Permissions.assignRoleToGroup(groupId: night.id, roleId: desk.id)
                try Permissions.addUserToGroup(groupId: night.id, userId: "2")
                try Permissions.assignRoleToUser(userId: "2", roleId: boss.id)
            }
            let late = try XCTUnwrap(Permissions.allGroups().first { $0.id == night.id })
            XCTAssertEqual(late.name, "Late"); XCTAssertEqual(late.roleIds, [desk.id]); XCTAssertEqual(late.memberIds.sorted(), ["2", "3"])

            let two = Permissions.inspectUser(userId: "2", testExpr: "money.move")
            XCTAssertEqual(two["user"], ["id": "2"], "an account that isn't in a table")
            XCTAssertEqual(two["check"]?["allowed"], true)
            XCTAssertEqual(two["roles"]?.arrayValue?.map { $0["sources"] }, [["group: Late"], ["direct assignment"]])
            XCTAssertEqual(Permissions.inspectUser(userId: "3", testExpr: "money.move")["check"]?["allowed"], false)

            XCTAssertTrue(try Permissions.deleteRole(id: desk.id))
            XCTAssertFalse(try Permissions.deleteRole(id: desk.id))
            XCTAssertEqual(Permissions.allGroups().map(\.roleIds), [[], []])
            XCTAssertTrue(try Permissions.deleteUserGroup(id: night.id))
            XCTAssertFalse(try Permissions.deleteUserGroup(id: night.id))
            XCTAssertEqual(Permissions.allGroups().map(\.name), ["Morning"])
        }
        // A permission that only the database knows of (another program wrote it)
        try Db.execute("INSERT INTO lyn_permission_objects (perm_key, label, category, description, is_custom) VALUES ('tea.brew', 'Brew', 'Kitchen', '', 1)")
        XCTAssertEqual(Permissions.allPermissionObjects().first { $0.key == "tea.brew" }?.label, "Brew")
    }

    func testAnAppThatKeepsItsAccountsItself() throws {
        let people: [[String: LynValue]] = [["id": 1, "email": "Ada@example.com", "name": "Ada", "password": "hash"], ["id": "b-2", "email": "bob@example.com", "name": "Bob"]]
        Auth.configure(accountsLoader: { _ in people })
        XCTAssertEqual(Auth.impersonatableAccounts(limit: 1).count, 1)
        XCTAssertNil(Auth.impersonatableAccounts().first?["password"], "no hash leaves")
        XCTAssertEqual(Auth.account(email: "ada@EXAMPLE.com")?["name"], "Ada")
        XCTAssertEqual(Auth.account(id: "b-2")?["name"], "Bob")
        XCTAssertNil(Auth.account(id: "1.0"))
        Auth.configure(userLoader: { id in people.first { $0["id"]?.coercedString == id } })
        XCTAssertEqual(Auth.account(id: "1")?["name"], "Ada")
        XCTAssertNil(Auth.account(id: "1")?["password"])
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(pattern: "/as", name: "as") { r, _ in
            Response.json(["found": .bool(Auth.impersonate(userIdOrEmail: r.query["who"] ?? "") != nil), "who": Auth.user()?["name"] ?? .null])
        })
        let t = AppTester(app)
        XCTAssertEqual(try t.get("/as?who=nobody").json(), ["found": false, "who": .null])
        XCTAssertEqual(try t.get("/as?who=bob@example.com").json(), ["found": true, "who": "Bob"])
        Env.set("LYN_ENV", "production")
        XCTAssertEqual(try AppTester(app).get("/as?who=1").json(), ["found": false, "who": .null], "only while developing")
    }

    func testSigningInFromCode() throws {
        try Db.connect("sqlite::memory:")
        try Db.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, password TEXT)")
        try Db.table("users").insert(["name": "Ada", "email": "ada@example.com", "password": .string(LynCrypto.hashPassword("Ada knows"))])
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(pattern: "/in", name: "in") { r, _ in
            let user = Auth.attempt(identifier: "ada@example.com", password: r.query["p"] ?? "", request: r)
            return Response.json(["user": user.map { .object(OrderedMap($0.sorted { $0.key < $1.key })) } ?? .null, "signedIn": .bool(Auth.check())])
        })
        XCTAssertEqual(try AppTester(app).get("/in?p=wrong").json(), ["signedIn": false, "user": .null])
        XCTAssertEqual(try AppTester(app).get("/in?p=Ada%20knows").json(), ["signedIn": true, "user": ["email": "ada@example.com", "id": 1, "name": "Ada"]])
    }

    // MARK: The server

    private func raw(_ port: UInt16, _ bytes: Data) throws -> Int {
        let fd = try Sockets.connect("127.0.0.1", port, timeoutSeconds: 10)
        defer { close(fd) }
        try Sockets.write(fd, bytes)
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buf, buf.count)
        return n <= 0 ? 0 : Int(String(decoding: buf[0..<n], as: UTF8.self).split(separator: " ").dropFirst().first ?? "") ?? 0
    }

    func testRequestsThatArentOne() throws {
        let server = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { r in Response.text(r.header("x-a") ?? "-", status: r.header("cookie") == "a=1; b=2" && r.header("x-a") == "1, 2" ? 201 : 200) }
        try server.start(blocking: false)
        defer { server.stop() }
        for (text, status) in [
            ("GET / HTTP/1.1\r\nHost: x\r\nCookie: a=1\r\nCookie: b=2\r\nX-A: 1\r\nx-a: 2\r\n\r\n", 201),
            ("GET\r\n\r\n", 400), ("GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", 400), ("GET / HTTP/1.1\r\nHost: a\r\nX-A 1\r\n\r\n", 400), ("GET / HTTP/1.1\r\nHost: a\r\nX-A: 1\n2\r\n\r\n", 400),
            ("GET / HTTP/1.1\r\nHost: a\r\nX-A: 1\0\r\n\r\n", 400), ("GET / HTTP/1.1\r\nHost: a\r\n: 1\r\n\r\n", 400), ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab", 400),
            ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: -1\r\n\r\n", 400), ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: x\r\n\r\n", 400), ("GET / HTTP/1.1\r\nX: \(String(repeating: "x", count: 70_000))", 431)
        ] { XCTAssertEqual(try raw(server.boundPort, Data(text.utf8)), status, String(text.prefix(60))) }
    }

    func testAPortOrAddressThatCantBeUsed() throws {
        let server = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { _ in Response.text("ok") }
        try server.start(blocking: false)
        defer { server.stop() }
        XCTAssertThrowsError(try HttpServer(host: "localhost", port: server.boundPort, publicDir: nil) { _ in Response.text("") }.start(blocking: false)) {
            XCTAssertEqual($0.localizedDescription, "Port \(server.boundPort) is in use: another program listens there. Stop it, or take another port with --port")
        }
        XCTAssertThrowsError(try HttpServer(host: "203.0.113.9", port: 0, publicDir: nil) { _ in Response.text("") }.start(blocking: false)) { // (an address that this computer doesn't have)
            XCTAssertTrue($0.localizedDescription.hasPrefix("Can't listen on 203.0.113.9:0: "), $0.localizedDescription)
        }
    }

    /// A body that is too large for Studio or the console isn't read, and one that nearly is changes nothing it shouldn't.
    func testBodiesThatAreTooLarge() throws {
        let f = try FullApp(self), app = f.app
        try f.app.enableAdmin(AdminPanelConfig(requireLogin: false))
        let server = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { app.handle($0) }
        try server.start(blocking: false)
        defer { server.stop() }
        for (path, header) in [("/_lyn/studio/api/db/query", Studio.headerName), ("/_lyn/admin/api/invoke", AdminPanel.headerName)] {
            let head = "POST \(path) HTTP/1.1\r\nHost: localhost:\(server.boundPort)\r\n\(header): 1\r\nContent-Type: application/json\r\nContent-Length: "
            XCTAssertEqual(try raw(server.boundPort, Data((head + "2000000\r\n\r\n").utf8)), 413, path)
            XCTAssertEqual(try raw(server.boundPort, Data((head + "99999999999999999999\r\n\r\n").utf8)), 413, path)
            let long = "{\"sql\": \"\(String(repeating: "x", count: 1_000_000))\", \"id\": \"\(String(repeating: "y", count: 1000))\"}"
            let status = try raw(server.boundPort, Data((head + "\(long.utf8.count)\r\n\r\n" + long).utf8))
            XCTAssertTrue([400, 403, 404, 422].contains(status), "\(path): \(status)")
        }
    }

    // MARK: Studio and the console

    func testOneOddTableDoesntHideTheOthers() throws {
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        try Db.execute("CREATE VIEW gone AS SELECT * FROM notes")
        try Db.execute("CREATE TABLE \"tea \"\"cups\"\" 🍵\" (a)")
        let tables = try XCTUnwrap(try f.studio("db/tables")["tables"]?.arrayValue)
        XCTAssertTrue(tables.contains { $0["name"] == "tea \"cups\" 🍵" })
        XCTAssertTrue(tables.contains { $0["name"] == "notes" })
    }

    func testAnotherDatabasesAddressIsNoFile() throws {
        for dsn in ["postgres://u:p@localhost/shop", "mysql:host=localhost"] {
            XCTAssertThrowsError(try Db.connect(dsn)) {
                XCTAssertTrue($0.localizedDescription.contains("Lyn Swift works with SQLite"), $0.localizedDescription)
                XCTAssertFalse($0.localizedDescription.contains("u:p"))
            }
        }
    }

    func testPlaceholders() {
        XCTAssertEqual(SharedPages.fill("a__b __X__ ___X__ __", ["__X__": "__X__$&"]), "a__b __X__$& ___X__$& __")
    }

    func testASessionThatIsOver() throws {
        let f = try FullApp(self)
        try Migrator.migrate(directory: f.dir + "/database/migrations")
        try FullApp.fill()
        let store = MemorySessions()
        Session.use(store)
        let h = [AdminPanel.headerName: "1", "Content-Type": "application/json"]
        XCTAssertEqual(f.tester.request(method: "POST", uri: "/_lyn/admin/api/login", headers: h, body: Data(#"{"email": "ada@example.com", "password": "Ada knows"}"#.utf8)).status, 200)
        XCTAssertEqual(f.tester.get("/_lyn/admin/api/schema", headers: h).status, 200)
        let id = try XCTUnwrap(f.tester.cookieHeader.components(separatedBy: "; ").first { $0.hasPrefix("lyn_session=") }?.dropFirst("lyn_session=".count))
        XCTAssertNotNil(store.change(LynCrypto.sha256Hex(String(id))) { $0.expiresAt = Date().timeIntervalSince1970 - 1 })
        XCTAssertEqual(f.tester.get("/_lyn/admin/api/schema", headers: h).status, 401)
    }
}
