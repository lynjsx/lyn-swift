import XCTest
@testable import LynSwift

/// Pages, server functions, sign-in, models and queries when something goes wrong or is out of the ordinary.
final class BehaviourTests: ServerTestCase {
    private static let secret = "0123456789abcdef0123456789abcdef-0123456789abcdef"

    private func database() throws -> DbConnection { try Db.connect("sqlite:" + folder() + "/app.sqlite") }

    // MARK: Pages

    private func component(_ name: String, _ body: @escaping @Sendable ([String: LynValue]) throws -> String) {
        ComponentRegistry.register(.init(name: name, renderer: { props, _ in try body(props) }))
    }
    private func pages(_ all: [(String, String)], layouts: [String] = []) -> AppTester {
        let app = LynApp()
        for (pattern, name) in all { app.routes.addPage(PageRoute(pattern: pattern, componentName: name, layouts: layouts)) }
        return AppTester(app)
    }

    func testAKeyForAValueThatIsntAnObject() {
        var v = LynValue.null
        v["a"] = nil; XCTAssertTrue(v.isNull)
        v["a"] = 1; v["b"] = 2; XCTAssertEqual(v.toJSONString(), #"{"a":1,"b":2}"#)
        for same in [LynValue.array(["x"]), "x", 5] as [LynValue] { var w = same; w["k"] = 1; XCTAssertEqual(w, same) }
    }

    func testAPageThatIsntFound() throws {
        component("Item") { props in
            guard props["id"]?.stringValue == "1" else { try Page.notFound() }
            return "<p>one</p>"
        }
        component("Shell") { "<main>\($0["children"]?.stringValue ?? "")</main>" }
        component("Missing") { _ in Page.title("Nothing here"); return "<h1>No \(Html.escape(Page.path()))</h1>" }
        let t = pages([("/item/{id}", "Item")])
        try t.get("/item/1").assertOk().assertSee("<p>one</p>")
        for path in ["/item/2", "/nowhere"] { XCTAssertEqual(t.get(path).body, "404 Not Found", path); XCTAssertEqual(t.get(path).status, 404) }
        XCTAssertEqual(t.post("/item/1").status, 405); XCTAssertEqual(t.post("/item/1").header("Allow"), "GET, HEAD")

        // With a page of the app's own, in its layout, also when a page says so in the middle of its work
        let app = LynApp()
        app.routes.addPage(PageRoute(pattern: "/item/{id}", componentName: "Item"))
        app.routes.setRootLayout("Shell"); app.routes.setNotFound("Missing")
        for path in ["/item/2", "/nowhere"] {
            let r = AppTester(app).get(path)
            XCTAssertEqual(r.status, 404); try r.assertSee("<title>Nothing here</title>"); try r.assertSee("<h1>No \(path)</h1></lyn-slot></main>")
        }
        // One that itself finds nothing doesn't go round and round
        component("Missing") { _ in try Page.notFound() }
        XCTAssertEqual(AppTester(app).get("/nowhere").body, "404 Not Found")
    }

    func testWhatAPageSaysAboutItself() throws {
        component("Gone") { _ in
            Page.status(410); Page.status(7) // (no status of HTTP)
            Page.title("Page's"); Page.head(" <link rel=\"x\"> "); Page.head("<link rel=\"x\">"); Page.head("  ")
            Page.meta("description", "a \"b\" <c>"); Page.meta("og:title", "T")
            return "<p>\(Page.path())</p><a href=\"\(Page.url("Other", props: ["id": "a b/c", "q": "x&y", "none": ""]))\">x</a><a href=\"\(Page.url("Nobody"))\">y</a>"
        }
        component("Other") { _ in "" }
        component("Frame") { props in Page.title("Frame's"); return "<div>\(props["children"]?.stringValue ?? "")</div>" }
        let app = LynApp()
        app.routes.addPage(PageRoute(pattern: "/gone", componentName: "Gone", layouts: ["Frame"]))
        app.routes.addPage(PageRoute(pattern: "/other/{id}", componentName: "Other"))
        let r = AppTester(app).get("/gone")
        XCTAssertEqual(r.status, 410)
        try r.assertSee("<title>Page&#039;s</title>") // the page's title goes before its layout's
        XCTAssertEqual(r.body.components(separatedBy: "<link rel=\"x\">").count, 2, "once")
        try r.assertSee("<meta name=\"description\" content=\"a &quot;b&quot; &lt;c&gt;\">"); try r.assertSee("<meta property=\"og:title\" content=\"T\">")
        try r.assertSee("<p>/gone</p>"); try r.assertSee("href=\"/other/a%20b/c?q=x"); try r.assertSee("<a href=\"/\">y</a>")
        // The next page starts anew
        try AppTester(app).get("/other/1").assertDontSee("rel=\"x\"").assertDontSee("Page&#039;s").assertOk()
    }

    func testAPageThatSendsItsVisitorElsewhere() throws {
        component("Go") { props in
            let to = props["to"]?.stringValue ?? ""
            try Page.redirect(to, status: to == "/moved" ? 301 : 302, external: props["external"] != nil)
        }
        let t = pages([("/go", "Go")])
        try t.get("/go?to=/there").assertStatus(302).assertRedirect("/there"); try t.get("/go?to=/moved").assertStatus(301).assertRedirect("/moved")
        try t.get("/go?to=http://127.0.0.1:8080/here").assertRedirect("http://127.0.0.1:8080/here")
        try t.get("/go?external=1&to=https://other.example/").assertRedirect("https://other.example/")
        // Another site's address, however it is written. (A mark such as U+FE0F is left out of a host by browsers, and is one character with the slash before it in Swift)
        for to in ["https://other.example/", "//other.example", "/\\other.example", "\\\\other.example", "//\u{FE0F}other.example", "/\u{FE0F}/other.example/..", "https:\u{FE0F}other.example", "https:\u{FE0F}//other.example", "\u{2003}//other.example", "javascript:alert(1)", "javascript:\u{FF9E}=1", "//127.0.0.1@other.example", "\t//other.example"] {
            let r = t.get("/go?to=" + (to.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
            if to == "/\u{FE0F}/other.example/.." { XCTAssertEqual(r.header("Location"), "/%EF%B8%8F/other.example/..", "a path of this site"); continue }
            XCTAssertEqual(r.status, 500, to); XCTAssertNil(r.header("Location"), to)
        }
    }

    func testAPageThatFails() throws {
        struct Broken: Error {}
        component("Fails") { props in
            if props["how"]?.stringValue == "closed" { throw RpcError("Closed on Sundays", status: 503) }
            throw Broken()
        }
        let said = Locked<[String]>([])
        ErrorLog.use { e, place in said.withLock { $0.append("\(place) \(type(of: e))") } }
        defer { ErrorLog.use(nil) }
        let t = pages([("/fails", "Fails")])
        let closed = t.get("/fails?how=closed")
        XCTAssertEqual(closed.status, 503); XCTAssertEqual(closed.body, "Closed on Sundays"); XCTAssertEqual(said.current, [])
        XCTAssertEqual(t.get("/fails").status, 500); XCTAssertEqual(t.get("/fails").body, "Internal Server Error")
        XCTAssertEqual(said.current, ["page /fails Broken", "page /fails Broken"])
    }

    // MARK: Server functions

    func testArgumentsThatDontFit() throws {
        ServerRegistry.register("order", params: [
            .init("item", type: .string), .init("count", type: .int, defaultValue: 1), .init("price", type: .double, optional: true), .init("gift", type: .bool, optional: true),
        ]) { .array($0) }
        ServerRegistry.register("ping") { .array($0) }
        let t = AppTester(LynApp())
        func call(_ fn: String, _ args: LynValue) throws -> String {
            let r = t.postJson("/_lyn/rpc", ["fn": .string(fn), "args": args], headers: ["X-Lyn-Rpc": "1"]), said = try r.json()
            XCTAssertEqual(said["ok"], .bool(r.status == 200))
            return r.status == 200 ? said["result"]?.toJSONString() ?? "" : "\(r.status) \(said["error"]?.stringValue ?? "")"
        }
        XCTAssertEqual(try call("order", ["tea"]), #"["tea",1,null,null]"#)
        XCTAssertEqual(try call("order", ["tea", 2, 3, true]), #"["tea",2,3.0,true]"#)
        XCTAssertEqual(try call("order", ["price": 1.5, "item": "tea"]), #"["tea",1,1.5,null]"#, "by name")
        XCTAssertEqual(try call("order", []), "400 Missing required argument 'item'"); XCTAssertEqual(try call("order", ["count": 2]), "400 Missing required argument 'item'")
        XCTAssertEqual(try call("order", ["tea", "2"]), "400 Argument 'count' must be an integer"); XCTAssertEqual(try call("order", ["tea", 1.5]), "400 Argument 'count' must be an integer")
        XCTAssertEqual(try call("order", ["tea", 1, "x"]), "400 Argument 'price' must be a number"); XCTAssertEqual(try call("order", [["$ne": ""]]), "400 Argument 'item' must be a string")
        XCTAssertEqual(try call("order", ["tea", 1, 2, 1]), "400 Argument 'gift' must be a boolean")
        XCTAssertEqual(try call("order", ["tea", 1, 2, true, 5]), "400 Too many arguments: expected at most 4, got 5"); XCTAssertEqual(try call("order", ["item": "tea", "role": "admin"]), "400 Unknown named argument 'role'")
        XCTAssertEqual(try call("ping", ["x": 1]), "400 Unexpected named arguments for zero-parameter function"); XCTAssertEqual(try call("ping", "x"), "400 RPC 'args' must be an array or object"); XCTAssertEqual(try call("ping", .null), "[]")
        XCTAssertEqual(try call("nobody", []), "404 Unknown server function 'nobody'"); XCTAssertEqual(try call("../x", []), "404 Unknown server function '../x'")
    }

    func testAServerFunctionThatFails() throws {
        struct Full: Error {}
        ServerRegistry.register("fails") { args in
            switch args.first?.stringValue {
            case "rule": throw RpcError("Sold out", status: 409, data: ["left": 0])
            case "invalid": _ = try Validator.validate(["name": ""], rules: ["name": "required"]); return .null
            case "big": return .int(1 << 60)
            case "full": throw Full()
            default: throw LynFrameworkError("no route to redis://app:hunter22@cache.example")
            }
        }
        let said = Locked<[String]>([])
        ErrorLog.use { _, place in said.withLock { $0.append(place) } }
        defer { ErrorLog.use(nil); Env.set("LYN_ENV", "development") }
        let app = LynApp()
        ServerRegistry.configure(debug: true)
        func ask(_ how: String, from ip: String = "127.0.0.1") throws -> (Int, LynValue) { let r = AppTester(app).fromIp(ip).rpc("fails", args: [.string(how)]); return (r.status, try r.json()) }
        var (status, body) = try ask("rule")
        XCTAssertEqual(status, 409); XCTAssertEqual(body, ["ok": false, "error": "Sold out", "data": ["left": 0]])
        (status, body) = try ask("invalid")
        XCTAssertEqual(status, 422); XCTAssertNotNil(body["data"]?["errors"]?["name"])
        XCTAssertEqual(said.current, [], "what the app says to its visitors isn't in the log")
        XCTAssertEqual(try ask("big").0, 500)

        // The rest is for the developer at this computer, and for the log
        for (env, ip, knows) in [("development", "127.0.0.1", true), ("development", "203.0.113.9", false), ("production", "127.0.0.1", false)] {
            Env.set("LYN_ENV", env); said.current = []
            (status, body) = try ask("other", from: ip)
            XCTAssertEqual(status, 500); XCTAssertEqual(body["error"]?.stringValue, knows ? "fails(): no route to redis://\(Mask.text)@cache.example" : "Server function fails() failed", "\(env) \(ip)")
            XCTAssertEqual(said.current.count, 1)
        }
        ServerRegistry.configure(exceptionMapper: { $0 is Full ? RpcError("The disk is full", status: 507) : nil })
        XCTAssertEqual(try ask("full").0, 507); XCTAssertEqual(try ask("full").1["error"], "The disk is full"); XCTAssertEqual(try ask("other").0, 500)
        ServerRegistry.configure(guard: { _, args in args.first != "rule" })
        XCTAssertEqual(try ask("rule").0, 403); XCTAssertEqual(try ask("full").0, 507)
    }

    func testSeveralCallsAtOnce() throws {
        ServerRegistry.register("twice", params: [.init("n", type: .int)]) { .int(($0[0].int64Value ?? 0) * 2) }
        let t = AppTester(LynApp())
        func batch(_ calls: LynValue) -> TestResponse { t.postJson("/_lyn/rpc", ["batch": calls], headers: ["X-Lyn-Rpc": "1"]) }
        let r = try batch([["fn": "twice", "args": [2]], ["fn": "none"], 5, ["fn": "twice", "args": ["x"]], ["fn": "twice", "args": ["n": 4]]]).json()
        XCTAssertEqual(r["results"], [
            ["ok": true, "result": 4], ["ok": false, "error": "Unknown server function 'none'", "status": 404], ["ok": false, "error": "Invalid batch item", "status": 400],
            ["ok": false, "error": "Argument 'n' must be an integer", "status": 400], ["ok": true, "result": 8],
        ], "one that fails leaves the others alone")
        for bad in [LynValue.array([]), "x", .array(Array(repeating: ["fn": "twice", "args": [1]], count: 101))] { XCTAssertEqual(batch(bad).status, 400) }
        XCTAssertEqual(batch(.array(Array(repeating: ["fn": "twice", "args": [1]], count: 100))).status, 200)
        for body in ["[1]", "{", "{}", #"{"fn": 5}"#] { XCTAssertEqual(t.post("/_lyn/rpc", body: body, headers: ["X-Lyn-Rpc": "1", "Content-Type": "application/json"]).status, 400, body) }
    }

    // MARK: Signing in

    func testTokensThatArentGood() throws {
        func refused(_ token: String, type: String = "token", audience: String? = nil) -> String {
            do { _ = try Auth.verifyToken(token, expectedType: type, expectedAudience: audience, secret: Self.secret); return "fine" } catch { return (error as? RpcError).map { "\($0.status) \($0.message)" } ?? "\(error)" }
        }
        func made(_ claims: LynValue) -> String {
            let payload = LynCrypto.base64URLEncode(claims.toJSONData())
            return payload + "." + LynCrypto.hmacSHA256Base64URL(payload, key: Self.secret)
        }
        let now = Int64(Date().timeIntervalSince1970), good = try Auth.issueToken(payload: ["sub": "7", "typ": "mine"], secret: Self.secret)
        XCTAssertEqual(refused(good), "fine"); XCTAssertEqual(refused(good, type: "mine"), "401 Token purpose mismatch", "what the payload says isn't its purpose")
        XCTAssertEqual(refused(good, audience: "shop"), "401 Token audience mismatch")
        let shop = try Auth.issueToken(payload: [:], audience: "shop", secret: Self.secret)
        XCTAssertEqual(refused(shop), "401 Unexpected token audience"); XCTAssertEqual(refused(shop, audience: "shop"), "fine")
        XCTAssertEqual(refused("abc"), "401 Malformed token"); XCTAssertEqual(refused(good + ".x"), "401 Malformed token"); XCTAssertEqual(refused(good + "x"), "401 Invalid token signature"); XCTAssertEqual(refused("." + good.split(separator: ".")[1]), "401 Invalid token signature")
        XCTAssertEqual(refused(made("text")), "401 Invalid token payload"); XCTAssertEqual(refused(made(["typ": "token"])), "401 Token expired"); XCTAssertEqual(refused(made(["typ": "token", "exp": .int(now - 3600)])), "401 Token expired")
        XCTAssertEqual(refused(made(["typ": "token", "exp": .int(now + 60), "nbf": .int(now + 3600)])), "401 Token not yet valid"); XCTAssertEqual(refused(made(["typ": "token", "exp": .int(now + 7200), "iat": .int(now + 3600)])), "401 Token issued in the future")
        XCTAssertThrowsError(try Auth.verifyToken(good, secret: Self.secret + "x"))
    }

    func testTokensThatAreTakenBack() throws {
        for store in [FileTokenRevocations(directory: try folder() + "/revoked") as any TokenRevocationStore, MemoryTokenRevocations()] {
            Auth.reset()
            Auth.configure(revocations: store)
            func isGood(_ token: String) -> Bool { (try? Auth.verifyToken(token, secret: Self.secret)) != nil }
            let one = try Auth.issueToken(payload: ["sub": "7"], secret: Self.secret), two = try Auth.issueToken(payload: ["sub": "7"], secret: Self.secret), other = try Auth.issueToken(payload: ["sub": "8"], secret: Self.secret)
            let id = try XCTUnwrap(try Auth.verifyToken(one, secret: Self.secret)["jti"]?.stringValue)
            Auth.revokeToken(jti: id)
            XCTAssertFalse(isGood(one)); XCTAssertTrue(isGood(two)); XCTAssertNoThrow(try Auth.verifyToken(one, secret: Self.secret, checkRevoked: false))
            Auth.revokeUserTokens(userId: "7")
            XCTAssertFalse(isGood(two)); XCTAssertTrue(isGood(other), "somebody else's")
            usleep(10)
            XCTAssertTrue(isGood(try Auth.issueToken(payload: ["sub": "7"], secret: Self.secret)), "one that is made afterwards")
            // What is over isn't kept
            store.revoke(key: "old", value: "1", until: Date().timeIntervalSince1970 - 1); XCTAssertNil(store.lookup(key: "old")); XCTAssertNil(store.lookup(key: "never"))
            store.clear(); XCTAssertTrue(isGood(one))
            store.revoke(key: "again", value: "2", until: Date().timeIntervalSince1970 + 9); XCTAssertEqual(store.lookup(key: "again"), "2")
        }
    }

    /// A file of the list that is damaged, or that this user may not read, doesn't make a token good again.
    func testTokensThatAreTakenBackAndAListThatCantBeRead() throws {
        let folder = try folder() + "/revoked", store = FileTokenRevocations(directory: folder)
        Auth.reset(); Auth.configure(revocations: store)
        func isGood(_ token: String) -> Bool { (try? Auth.verifyToken(token, secret: Self.secret)) != nil }
        let one = try Auth.issueToken(payload: ["sub": "7"], secret: Self.secret), all = try Auth.issueToken(payload: ["sub": "8"], secret: Self.secret)
        Auth.revokeToken(jti: try XCTUnwrap(try Auth.verifyToken(one, secret: Self.secret)["jti"]?.stringValue)); Auth.revokeUserTokens(userId: "8")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder).map { folder + "/" + $0 }
        XCTAssertEqual(files.count, 2)
        for damage in ["", "{", "[]", #"{"v": "soon", "until": 9999999999}"#, #"{"v": "1"}"#] {
            for file in files { try damage.write(toFile: file, atomically: false, encoding: .utf8) }
            XCTAssertFalse(isGood(one), damage); XCTAssertFalse(isGood(all), damage)
        }
        for file in files { chmod(file, 0) } // (whoever runs as root can read it all the same)
        XCTAssertFalse(isGood(one)); XCTAssertFalse(isGood(all))
        XCTAssertTrue(isGood(try Auth.issueToken(payload: ["sub": "9"], secret: Self.secret)), "of whom nothing was taken back")
        Auth.revokeUserTokens(userId: "8"); usleep(10)
        XCTAssertTrue(isGood(try Auth.issueToken(payload: ["sub": "8"], secret: Self.secret)), "taken back anew, the file is whole again")
    }

    func testAskingForAnAbility() throws {
        Auth.defineGate("edit") { user, args in user["id"] == args.first }
        func refused(_ body: () throws -> Void) -> String { do { try body(); return "fine" } catch { return (error as? RpcError).map { "\($0.status) \($0.message)" } ?? "\(error)" } }
        try RequestScope.run(Request()) {
            XCTAssertEqual(refused { try Auth.authorize("edit", args: [7]) }, "401 Unauthenticated"); XCTAssertFalse(Auth.can("edit", args: [7]))
            Auth.login(["id": 7, "password": "x"], request: Request())
            XCTAssertEqual(refused { try Auth.authorize("Edit", args: [7]) }, "fine"); XCTAssertEqual(refused { try Auth.authorize("edit", args: [8]) }, "403 Forbidden: missing ability 'edit'")
            XCTAssertEqual(refused { try Auth.authorize("unknown", args: [7]) }, "403 Forbidden: missing ability 'unknown'", "what nobody defined is allowed to nobody")
            XCTAssertNil(Auth.user()?["password"])
        }
        let hash = Auth.hash("Ann knows")
        XCTAssertTrue(Auth.verify("Ann knows", against: hash)); XCTAssertFalse(Auth.verify("ann knows", against: hash)); XCTAssertFalse(Auth.verify("Ann knows", against: "")); XCTAssertFalse(Auth.verify("", against: hash)); XCTAssertFalse(Auth.needsRehash(hash)); XCTAssertTrue(Auth.needsRehash("pbkdf2$1$a$b"))
    }

    /// An app's own function that finds accounts may give the nearest, or the first: that isn't who was asked for.
    func testAnotherAccountThanTheOneAskedFor() throws {
        Auth.configure(userLoader: { id in id == "7" ? ["id": 7, "name": "Ann", "password": "x"] : id == "plain" ? ["name": "No id"] : ["id": 1, "name": "Root"] })
        XCTAssertEqual(Auth.account(id: "7")?["name"], "Ann"); XCTAssertNil(Auth.account(id: "7")?["password"])
        XCTAssertNil(Auth.account(id: "8"), "it gave account 1"); XCTAssertNil(Auth.account(id: "7x"))
        RequestScope.run(Request()) { XCTAssertNil(Auth.impersonate(userIdOrEmail: "8")); XCTAssertNil(Auth.user()); XCTAssertEqual(Auth.impersonate(userIdOrEmail: "7")?["name"], "Ann"); XCTAssertEqual(Auth.user()?["name"], "Ann") }
    }

    func testCountersInMemoryHaveAnEnd() {
        XCTAssertTrue(RateLimiter.attempt(key: "first", maxAttempts: 1, decaySeconds: 60).allowed); XCTAssertFalse(RateLimiter.attempt(key: "first", maxAttempts: 1, decaySeconds: 60).allowed)
        for i in 0..<9_999 { _ = RateLimiter.attempt(key: "k\(i)", maxAttempts: 5, decaySeconds: i < 5 ? 1 : 60) }
        Thread.sleep(forTimeInterval: 1.1)
        _ = RateLimiter.attempt(key: "n", maxAttempts: 5, decaySeconds: 60)
        // It is full: what is over goes first, and then the oldest
        XCTAssertEqual(RateLimiter.hits(key: "first"), 1); XCTAssertEqual(RateLimiter.hits(key: "k3"), 0)
        for i in 0..<20 { _ = RateLimiter.attempt(key: "n\(i)", maxAttempts: 5, decaySeconds: 60) }
        XCTAssertEqual(RateLimiter.hits(key: "first"), 0); XCTAssertEqual(RateLimiter.hits(key: "k9998"), 1); XCTAssertEqual(RateLimiter.hits(key: "n19"), 1)
    }

    // MARK: Secrets

    /// `"password": {"new": "x"}`: what is within is the secret, also where else the request has it.
    func testValuesWithinASecret() {
        var redactor = Redactor()
        redactor.learn(["password": ["new": "Tr0ub4dor", "old": ["hunter22", 73_519]], "name": "Ann"])
        let kept = redactor.clean(["note": "from hunter22 to Tr0ub4dor, 73519", "n": 73_519, "name": "Ann", "password": ["new": "Tr0ub4dor"]])
        XCTAssertEqual(kept, ["note": .string("from \(Mask.text) to \(Mask.text), \(Mask.text)"), "n": .string(Mask.text), "name": "Ann", "password": .string(Mask.text)])
    }

    // MARK: Models and queries

    func testARecordKnowsWhatChanged() throws {
        let db = try database()
        try db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, title TEXT, tags TEXT, pinned INTEGER, rate REAL, owner TEXT, created_at TEXT, updated_at TEXT, deleted_at TEXT)")
        let notes = ModelRepo(ModelSchema(table: "notes", fillable: ["title", "tags", "pinned", "rate"], hidden: ["owner"], casts: ["tags": .json, "pinned": .bool, "rate": .double, "title": .string], softDeletes: true))
        var note = try notes.create(["title": 5, "tags": ["a", "b"], "pinned": "off", "rate": "1.5", "owner": "me"])
        XCTAssertEqual(note["title"], "5"); XCTAssertEqual(note["pinned"], false); XCTAssertEqual(note["rate"], 1.5); XCTAssertNil(note["owner"], "it isn't fillable"); XCTAssertFalse(note.isDirty)
        note = try notes.findOrFail(1)
        XCTAssertEqual(note["tags"], ["a", "b"]); XCTAssertEqual(try db.query("SELECT tags FROM notes").first?["tags"], #"["a","b"]"#)
        note["title"] = "5"; XCTAssertFalse(note.isDirty, "the same again")
        note["pinned"] = "yes"; note["owner"] = "you"
        XCTAssertEqual(note.dirtyAttributes, ["pinned": true, "owner": "you"])
        try db.execute("UPDATE notes SET title = 'changed elsewhere', updated_at = 'old'")
        try notes.save(&note)
        XCTAssertFalse(note.isDirty); XCTAssertNil(note.toDictionary()["owner"]); XCTAssertEqual(note.toValue()["pinned"], true)
        let row = try XCTUnwrap(try db.query("SELECT * FROM notes").first)
        XCTAssertEqual(row["title"], "changed elsewhere", "only what changed is written"); XCTAssertEqual(row["pinned"], 1); XCTAssertEqual(row["owner"], "you"); XCTAssertNotEqual(row["updated_at"], "old")
        try db.execute("UPDATE notes SET updated_at = 'old'"); try notes.save(&note)
        XCTAssertEqual(try db.query("SELECT updated_at FROM notes").first?["updated_at"], "old", "nothing changed, so nothing is written")
        XCTAssertThrowsError(try notes.findOrFail(9)) { XCTAssertEqual(($0 as? RpcError)?.status, 404) }
        XCTAssertThrowsError(try ModelRepo(ModelSchema(table: "notes")).create(["title": "x"])) { XCTAssertTrue($0.localizedDescription.contains("guarded")) }
    }

    func testRecordsThatAreInTheBin() throws {
        let db = try database()
        try db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, title TEXT, deleted_at TEXT)")
        let notes = ModelRepo(ModelSchema(table: "notes", fillable: ["title"], timestamps: false, softDeletes: true))
        var a = try notes.create(["title": "a"]), b = try notes.create(["title": "b"])
        try notes.delete(&a)
        XCTAssertTrue(a.exists); XCTAssertNotNil(a["deleted_at"]?.stringValue)
        XCTAssertNil(try notes.find(1)); XCTAssertEqual(try notes.get().map { $0["title"] }, ["b"]); XCTAssertEqual(try notes.withTrashed().orderBy("id", "DESC").get().map { $0["title"] }, ["b", "a"]); XCTAssertEqual(try notes.onlyTrashed().get().map { $0["title"] }, ["a"])
        try notes.restore(&a)
        XCTAssertEqual(try notes.find(1)?["title"], "a"); XCTAssertEqual(a["deleted_at"], .null)
        try notes.forceDelete(&b)
        XCTAssertFalse(b.exists); XCTAssertEqual(try db.query("SELECT id FROM notes").count, 1)

        XCTAssertEqual(try notes.firstOrCreate(where: ["title": "a"], values: ["title": "never"])["id"], 1); XCTAssertEqual(try notes.firstOrCreate(where: ["title": "c"])["title"], "c")
        XCTAssertEqual(try notes.updateOrCreate(where: ["title": "c"], values: ["title": "d"])["title"], "d"); XCTAssertEqual(try notes.updateOrCreate(where: ["title": "e"], values: [:])["title"], "e")
        XCTAssertEqual(try notes.where("id", ">", 1).limit(5).get().map { $0["title"] }, ["d", "e"])
        // Without a bin, it is gone at once
        let plain = ModelRepo(ModelSchema(table: "notes", timestamps: false))
        var e = try XCTUnwrap(try plain.where("title", "=", "e").first()); try plain.delete(&e)
        XCTAssertFalse(e.exists); XCTAssertEqual(try db.query("SELECT title FROM notes ORDER BY id").map { $0["title"] }, ["a", "d"])
    }

    func testQueriesByWhatIsMissing() throws {
        let db = try database()
        try db.execute("CREATE TABLE stock (sku TEXT UNIQUE, n INTEGER, place TEXT)")
        for (sku, n, place) in [("a", 1, LynValue.null), ("b", 2, "x"), ("c", 3, "y")] { try Db.table("stock").insert(["sku": .string(sku), "n": .int(Int64(n)), "place": place]) }
        func skus(_ q: QueryBuilder) throws -> [LynValue] { try q.orderBy("sku").pluck("sku") }
        XCTAssertEqual(try skus(Db.table("stock").whereNotIn("sku", ["a", "b"])), ["c"]); XCTAssertEqual(try skus(Db.table("stock").whereNotIn("sku", [])), ["a", "b", "c"], "nobody is left out")
        XCTAssertEqual(try skus(Db.table("stock").whereIn("sku", ["a", "z"])), ["a"]); XCTAssertEqual(try skus(Db.table("stock").whereIn("sku", [])), [], "none, and not all")
        XCTAssertEqual(try skus(Db.table("stock").whereNotNull("place")), ["b", "c"]); XCTAssertEqual(try skus(Db.table("stock").whereNull("place")), ["a"])
        XCTAssertThrowsError(try Db.table("stock").whereNotIn("sku\"--", ["a"]).delete(), "a filter that can't be is no delete of all"); XCTAssertThrowsError(try Db.table("stock").whereNotNull("a b").get())
        XCTAssertEqual(try Db.table("stock").count(), 3)

        XCTAssertEqual(try Db.table("stock").where("sku", "b").increment("n", by: 5), 1); XCTAssertEqual(try Db.table("stock").where("sku", "c").decrement("n"), 1); XCTAssertEqual(try Db.table("stock").where("sku", "z").increment("n"), 0)
        XCTAssertEqual(try Db.table("stock").orderBy("sku").pluck("n"), [1, 7, 2])

        try Db.table("stock").upsert(["sku": "b", "n": 0, "place": "z"], uniqueBy: ["sku"], updateColumns: ["n"]); try Db.table("stock").upsert(["sku": "d", "n": 9], uniqueBy: ["sku"])
        try Db.table("stock").upsert(["sku": "d"], uniqueBy: ["sku"]) // (nothing to change)
        XCTAssertEqual(try Db.query("SELECT sku, n, place FROM stock WHERE sku > 'a' ORDER BY sku").map { [$0["sku"], $0["n"], $0["place"]] }, [["b", 0, "x"], ["c", 2, "y"], ["d", 9, .null]])
        XCTAssertThrowsError(try Db.table("stock").upsert([:], uniqueBy: ["sku"])); XCTAssertThrowsError(try Db.table("stock").upsert(["sku": "e"], uniqueBy: []))
    }

    /// An UPDATE or DELETE has no LIMIT, OFFSET, JOIN or GROUP BY: leaving one out would change every row that matches.
    func testChangesRefuseWhatTheyWouldLeaveOut() throws {
        let db = try database()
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

    // MARK: Values and markup

    /// What a visitor wrote may begin with a combining mark: a `>` before it still ends the tag, and the island is the outer element.
    func testAnIslandWhoseTextBeginsWithAMark() throws {
        for (name, html, at) in [("Plain", "<p>\u{301}Ann <b title=\"x\">b</b></p>", "<p data-pe-id="), ("Closed", "<P class='a>b'>\u{301}</P>", "<P class='a>b' data-pe-id="), ("Two", "<p>\u{301}</p><p>x</p>", "<div data-pe-id="), ("Empty", "<br/>", "<br data-pe-id="), ("Words", "a <b>b</b>", "<div data-pe-id=")] {
            ComponentRegistry.register(.init(name: name, renderer: { _, c in c.begin(LynPlan(interactive: true)); return html }, isInteractive: true))
            let out = try RequestScope.run(Request()) { ComponentRegistry.beginRenderSession(); return try ComponentRegistry.render(name) }
            XCTAssertTrue(out.utf8.starts(with: at.utf8), out); XCTAssertEqual(out.components(separatedBy: "data-pe-id").count, 2, out)
        }
    }

    func testValuesForTheBrowser() throws {
        struct Point: Codable, Equatable { var x: Int8; var at: Date?; var link: URL?; var more: [String: [Float]] }
        struct Named: Codable { var id: UUID; var name: String? }
        final class Animal: Encodable { func encode(to e: any Encoder) throws { var c = e.unkeyedContainer(); try c.encodeNil(); try c.encode(1); var in1 = c.nestedUnkeyedContainer(); try in1.encode("deep"); var o = c.nestedContainer(keyedBy: Key.self); try o.encodeNil(forKey: .a); try o.encode(true, forKey: .b); var l = o.nestedUnkeyedContainer(forKey: .c); try l.encode(2); var m = o.nestedContainer(keyedBy: Key.self, forKey: .d); try m.encode("x", forKey: .a) } }
        enum Key: String, CodingKey { case a, b, c, d }
        let point = Point(x: 3, at: Date(timeIntervalSince1970: 0), link: URL(string: "https://a.example/b"), more: ["k": [0.1]])
        XCTAssertEqual(try LynJson.encode(point).toJSONString(), #"{"x":3,"at":"1970-01-01T00:00:00Z","link":"https://a.example/b","more":{"k":[0.1]}}"#, "a struct's keys in their order, and 0.1 of a Float is 0.1")
        XCTAssertEqual(try LynJson.encode(Animal()).toJSONString(), #"[null,1,["deep"],{"a":null,"b":true,"c":[2],"d":{"a":"x"}}]"#)
        XCTAssertThrowsError(try LynJson.encode(["n": UInt64.max])) { XCTAssertTrue((($0 as? RpcError)?.message ?? "").contains("send it as a String")) }
        XCTAssertEqual(try LynJson.decode(["a": 1, "b": [true, .null, 1.5, "x"]], as: LynValue.self), ["a": 1, "b": [true, .null, 1.5, "x"]])
        XCTAssertEqual(try JSONDecoder().decode(LynValue.self, from: Data(#"{"a":[1,2.5,"x",null,true]}"#.utf8)), ["a": [1, 2.5, "x", .null, true]])
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(LynValue.object(["a": [1, 2.5, "x", .null, true]])), as: UTF8.self), #"{"a":[1,2.5,"x",null,true]}"#)
        XCTAssertNil(try LynJson.decode(.null, as: String?.self)); XCTAssertEqual(try LynJson.decode(2, as: Double.self), 2); XCTAssertEqual(try LynJson.decode([1, 2], as: [Int].self), [1, 2])
        for (value, said) in [(["id": "no", "name": .null] as LynValue, "Expected Named (at id)"), (["name": "x"], "Expected Named"), ("x", "Expected Named")] {
            XCTAssertThrowsError(try LynJson.decode(value, as: Named.self)) { XCTAssertEqual(($0 as? RpcError)?.message, said); XCTAssertEqual(($0 as? RpcError)?.status, 400) }
        }
        XCTAssertThrowsError(try LynJson.decode([["id": 5]], as: [Named].self)) { XCTAssertTrue((($0 as? RpcError)?.message ?? "").contains("(at 0.id)")) }
    }

    func testArgumentsOfAnEndpoint() throws {
        XCTAssertNil(try LynArg.value(["a": .null], "a", as: Int.self)); XCTAssertEqual(try LynArg.required(["a": 5], "a", as: Int.self), 5)
        XCTAssertThrowsError(try LynArg.required([:], "a", as: Int.self)) { XCTAssertEqual(($0 as? RpcError)?.message, "Missing 'a'") }
        XCTAssertThrowsError(try LynArg.value(["a": "x"], "a", as: Int.self)) { XCTAssertEqual(($0 as? RpcError)?.message, "'a': Expected Int") }
        let params: [RpcParamSpec] = [.init("n", type: .int), .init("on", type: .bool), .init("d", type: .double), .init("s", type: .string)]
        let form = Request(method: "POST", uri: "/?n=5&s=7", formFields: ["d": "1.5", "on": "true", "n": "9"])
        XCTAssertEqual(try LynArg.endpoint(["n": "5", "s": "7"], params, form), ["n": 5, "s": "7", "d": 1.5, "on": true], "text becomes what the parameter is, and the URL's goes before the form's")
        for (uri, said) in [("/?n=x", "'n' must be an integer"), ("/?d=x", "'d' must be a number"), ("/?on=maybe", "'on' must be true or false")] {
            let r = Request(uri: uri)
            XCTAssertThrowsError(try LynArg.endpoint(r.query.mapValues { .string($0) }, params, r)) { XCTAssertEqual(($0 as? RpcError)?.message, said) }
        }
        XCTAssertEqual(try LynArg.response("x").bodyString, "x"); XCTAssertEqual(try LynArg.response(LynNode.text("<")).bodyString, "&lt;"); XCTAssertEqual(try LynArg.response([1]).bodyString, "[1]"); XCTAssertEqual(try LynArg.response(Response.text("t", status: 201)).status, 201)
        struct Plain {}
        XCTAssertThrowsError(try LynArg.response(Plain())) { XCTAssertTrue($0.localizedDescription.contains("this is Plain")) }
        XCTAssertEqual(LynArg.children(["children": "<b>"]).renderHtml(), "<b>"); XCTAssertEqual(LynArg.children([:]).renderHtml(), "")
    }

    func testFunctionsForComponents() {
        XCTAssertEqual(formatNumber(1_234_567.891, 2), "1,234,567.89"); XCTAssertEqual(formatNumber(-1234), "-1,234"); XCTAssertEqual(formatNumber(999), "999"); XCTAssertEqual(formatNumber(5, 2), "5.00"); XCTAssertEqual(formatNumber(-0.5, 1), "-0.5"); XCTAssertEqual(formatNumber(Double.infinity), "inf")
        XCTAssertEqual(clamp(5, 1, 3), 3); XCTAssertEqual(clamp(-1, 0, 3), 0); XCTAssertEqual(LynSwift.sum([1, 2, 3]), 6); XCTAssertEqual(LynSwift.sum(["a": 1.5, "b": 2]), 3.5)
        XCTAssertEqual(encodeURIComponent("a b&c/é'"), "a%20b%26c%2F%C3%A9'"); XCTAssertEqual(decodeURIComponent("a%20b%26"), "a b&"); XCTAssertEqual(decodeURIComponent("50%"), "50%")
    }

    func testMarkupOnTheServer() {
        func html(_ tag: String, _ attrs: [(String, LynAttrValue)] = [], _ kids: LynNode...) -> String { LynNode.element(tag: tag, attrs: attrs, children: kids).renderHtml() }
        let options: [LynNode] = ["a", "b", "c"].map { .element(tag: "option", attrs: $0 == "c" ? [("value", .string("3"))] : [], children: [.text($0)]) }
        XCTAssertEqual(html("select", [("value", .string("b"))], .fragment(options)), "<select><option>a</option><option selected>b</option><option value=\"3\">c</option></select>")
        XCTAssertEqual(html("select", [("value", .value(["a", 3]))], .fragment(options)), "<select><option selected>a</option><option>b</option><option value=\"3\" selected>c</option></select>")
        XCTAssertEqual(html("select", [("value", .value(3))], .fragment(options)), "<select><option>a</option><option>b</option><option value=\"3\" selected>c</option></select>")
        XCTAssertEqual(html("textarea", [("value", .string("\n</textarea><b>"))]), "<textarea>\n\n&lt;/textarea&gt;&lt;b&gt;</textarea>"); XCTAssertEqual(html("textarea", [("value", .bool(true))]), "<textarea>1</textarea>")
        XCTAssertEqual(html("div", [("html", .string("<b>x</b>"))], .text("never")), "<div data-pe-html><b>x</b></div>"); XCTAssertEqual(html("br", [], .text("never")), "<br>")
        XCTAssertEqual(html("style", [], .text("a > b { }"), .raw("</STYLE><script>")), "<style>a > b { }<\\/style><script></style>"); XCTAssertEqual(html("script", [], .fragment([.text("1 < 2"), .empty]), .text("</script>")), "<script>1 < 2<\\/script></script>")
        XCTAssertEqual(html("p", [("className", .string("a")), ("key", .string("k")), ("onClick", .string("x")), ("onclick", .string("x")), ("srcdoc", .string("x")), ("a b", .string("x")), ("x=\"", .string("x"))]), "<p class=\"a\"></p>")
        XCTAssertEqual(html("input", [("disabled", .bool(false)), ("checked", .value(1)), ("required", .string("")), ("hidden", .string("x")), ("aria-hidden", .bool(false)), ("draggable", .value(true)), ("spellcheck", .value(.null)), ("aria-label", .string("<"))]), "<input checked hidden aria-hidden=\"false\" draggable=\"true\" aria-label=\"&lt;\">")
        XCTAssertEqual(html("p", [("class", .value(["a": true, "b": false, "c": 1])), ("data-x", .value(["m", .null, "n"]))]), "<p class=\"a c\" data-x=\"m n\"></p>"); XCTAssertEqual(html("p", [("class", .value([:])), ("data-x", .value([])), ("title", .value(.null)), ("data-on", .value(true)), ("data-off", .value(false))]), "<p data-on></p>")
        Permissions.grant(["notes.read"])
        XCTAssertEqual(html("p", [("permission", .string("notes.write"))], .text("x")), ""); XCTAssertEqual(html("p", [("permission", .string("notes.read"))], .text("x")), "<p>x</p>")
    }

    /// A value can't end its own declaration, whatever is in it: as lyn-php's Html::cssEscape and lyn.js have it.
    func testValuesInAStyle() {
        func style(_ v: LynValue) -> String { Html.renderAttr(name: "style", value: .value(v)) ?? "-" }
        XCTAssertEqual(style(["color": "red", "width": 5, "none": .null]), "style=\"color:red;width:5;\""); XCTAssertEqual(style([:]), "-")
        for (value, out) in [("red;position:fixed", "red\\;position:fixed"), ("red\\;position:fixed", "red\\;position:fixed"), ("red\\\\;position:fixed", "red\\\\\\;position:fixed"), ("red\\", "red\\\\"), ("a}b{c", "a\\}b\\{c"), ("url(\"a\")", "url(&quot;a&quot;)")] {
            XCTAssertEqual(style(["color": .string(value)]), "style=\"color:\(out);\"", value)
        }
        XCTAssertEqual(style(["color:red;x": "1"]), "style=\"color:red\\;x:1;\"", "nor can a name")
    }

    /// Browsers and file systems see each code point; Swift's characters are several of them.
    func testMarksBehindASlashOrAColon() throws {
        func href(_ s: String) -> String { Html.safeUrl(s) }
        for bad in ["javascript:\u{FF9E}=1;alert(1)", "javascript:\u{FF9F}:alert(1)", " java\tscript:\u{301}x", "vbscript:\u{FE0F}x", "data:\u{FF9E}text/html,x", "JAVASCRIPT:alert(1)"] { 
            XCTAssertEqual(href(bad), "about:blank", bad)
            if !bad.contains("\t") { XCTAssertEqual(Html.safeUrl("/a.png 1x,\(bad)", attr: "srcset"), "about:blank") } // (a tab ends an address there)
        }
        for good in ["/a:\u{301}", "https://é.example/ü", "mailto:a@b.example", "#x", "?a=b:c", "é:x", ""] { XCTAssertEqual(href(good), good) }

        let root = try folder(["public/a.txt": "a", "disk/keep": ""])
        // (Foundation on Linux doesn't write a file with such a name itself)
        let secret = try XCTUnwrap(fopen(root + "/\u{301}secret.txt", "w")); fputs("secret", secret); fclose(secret)
        for path in ["/..%2F%CC%81secret.txt", "/../\u{301}secret.txt", "/%252e%252e/%CC%81secret.txt"] { XCTAssertNil(HttpServer.serveStaticFile(path: path, publicDir: root + "/public"), path) }
        XCTAssertEqual(HttpServer.serveStaticFile(path: "/a.txt", publicDir: root + "/public")?.bodyString, "a")
        let disk = try LocalDisk(root: root + "/disk", signingKey: Self.secret), cloud = try S3Disk(bucket: "b", region: "eu-west-1", accessKey: "k", secretKey: "s")
        for key in ["../\u{301}new.txt", "a/../\u{301}b", "./\u{301}a", "a\\\u{301}b", "..", ""] {
            XCTAssertThrowsError(try disk.put(key, data: Data("x".utf8)), key); XCTAssertThrowsError(try cloud.normalizeKey(key), key)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/\u{301}new.txt"))
        try disk.put("a/\u{301}b.txt", data: Data("x".utf8)); XCTAssertEqual(try disk.get("a/\u{301}b.txt"), Data("x".utf8), "a name may begin with one")
        try disk.put("\u{301}c.txt", data: Data("y".utf8)); XCTAssertEqual(try disk.get("\u{301}c.txt"), Data("y".utf8))
        // A link in the storage folder that leads out of it isn't followed, whatever the name behind it begins with
        try FileManager.default.createSymbolicLink(atPath: root + "/disk/out", withDestinationPath: root)
        for key in ["out/new.txt", "out/\u{301}new.txt", "out/\u{301}secret.txt", "out/public/a.txt"] {
            XCTAssertThrowsError(try disk.put(key, data: Data("x".utf8)), key); XCTAssertThrowsError(try disk.get(key), key)
        }

        // A secret of .env is masked with one behind it too
        Env.set("MAIL_PASSWORD", "Tr0ub4dor")
        XCTAssertFalse(Mask.secrets("refused Tr0ub4dor\u{301} at once").unicodeScalars.map(String.init).joined().contains("Tr0ub4dor"))
    }
}
