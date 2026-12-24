import XCTest
@testable import LynSwift

/// Two texts that Swift takes as equal are two to a database and to everything outside, and a sign with a combining mark behind
/// it is still that sign there.
final class ExactTextTests: ServerTestCase {
    override func tearDown() { Cache.reset(); super.tearDown() }
    /// é as one code point, and as an e with a mark
    private let one = "\u{E9}", two = "e\u{301}"

    func testTheHelpers() {
        XCTAssertEqual(one, two, "so it is in Swift")
        XCTAssertFalse(one.isExactly(two)); XCTAssertNotEqual(ExactText(one), ExactText(two)); XCTAssertNotEqual(ExactText("K"), ExactText("\u{212A}")); XCTAssertEqual(ExactText(two), ExactText("e\u{301}"))
        XCTAssertEqual([one, two, one].uniqueExactly.count, 2); XCTAssertFalse([one].containsExactly(two)); XCTAssertTrue("a/\u{301}".startsExactly(with: "a/"))
        XCTAssertEqual("a,\u{301}b,,c".parts(at: ",").map(\.unicodeScalars.count), [1, 2, 1]); XCTAssertEqual("a=b=c".parts(at: "=", maxSplits: 1, omittingEmpty: false), ["a", "b=c"]); XCTAssertEqual("".parts(at: ",", omittingEmpty: false), [""])
        XCTAssertEqual("a=\u{301}b".firstPlace(of: "=").map { "a=\u{301}b".rest(after: $0).unicodeScalars.count }, 2); XCTAssertNil("ab".firstPlace(of: "="))
    }

    /// The rights of one user aren't those of another whose id only looks the same, with a database and without.
    func testRightsOfAUserWhoseIdLooksTheSame() throws {
        for database in [false, true] {
            Permissions.reset()
            if database { try Db.connect("sqlite::memory:") }
            let role = try Permissions.createRole(name: "Boss", permissions: ["till.open"]), own = try Permissions.createRole(name: "Desk", permissions: ["tea.sell"])
            let group = try Permissions.createUserGroup(name: "Morning", roleIds: [role.id], memberIds: [one, one, "K"])
            try Permissions.assignRoleToUser(userId: one, roleId: own.id)
            func may(_ id: String, _ what: String) -> Bool { Permissions.allowed(what, user: ["id": .string(id)]) }
            XCTAssertTrue(may(one, "till.open") && may(one, "tea.sell") && may("K", "till.open"), "\(database)")
            for id in [two, "\u{212A}"] { XCTAssertFalse(may(id, "till.open") || may(id, "tea.sell"), "\(database) \(id)") }
            XCTAssertEqual(Permissions.inspectUser(userId: two)["groups"]?.arrayValue?.count, 0)
            XCTAssertEqual(try Permissions.updateUserGroup(id: group.id, name: "Morning", roleIds: [role.id], memberIds: [one, two, two]).memberIds.count, 2)
            XCTAssertTrue(may(two, "till.open"), "now it is in it")
            try Permissions.addUserToGroup(groupId: group.id, userId: "\u{212A}"); try Permissions.addUserToGroup(groupId: group.id, userId: "\u{212A}")
            XCTAssertEqual(Permissions.allGroups().first?.memberIds.count, 3)
        }
    }

    func testAccountsWhoseIdsLookTheSame() throws {
        try Db.connect("sqlite::memory:")
        try Db.execute("CREATE TABLE users (id TEXT PRIMARY KEY, name TEXT)")
        for (id, name) in [(one, "Ann"), (two, "Ben")] { try Db.table("users").insert(["id": .string(id), "name": .string(name)]) }
        XCTAssertEqual(Auth.account(id: one)?["name"], "Ann"); XCTAssertEqual(Auth.account(id: two)?["name"], "Ben")
        let ann = one
        Auth.configure(userLoader: { _ in ["id": .string(ann), "name": "Ann"] })
        XCTAssertEqual(Auth.account(id: two)?["name"], "Ben", "a loader that isn't exact itself gives nobody else's")
    }

    func testEntriesOfTheCacheAndLimits() throws {
        let fake = try FakeServers(), url = "redis://:secret@127.0.0.1:\(fake.port("redis"))"
        for store in [MemoryCache(), try RedisCache(url: url, prefix: "shop:")] as [any CacheStoreProtocol & CacheListing] {
            for (key, value) in [(one, 1), (two, 2), ("\u{301}x", 3)] as [(String, LynValue)] { store.put(key, value, ttlSeconds: 60) }
            XCTAssertEqual([one, two, "\u{301}x"].map { store.get($0) }, [1, 2, 3])
            XCTAssertEqual(Set(try store.entries(limit: 9).map { ExactText($0.key) }), Set([one, two, "\u{301}x"].map(ExactText.init)))
            store.forget(one); XCTAssertNil(store.get(one)); XCTAssertEqual(store.get(two), 2)
            store.flush(); XCTAssertNil(store.get("\u{301}x"), "a key that begins with a mark goes too")
        }
        let tagged = MemoryCache()
        tagged.putTagged("a", 1, tags: [one], ttlSeconds: nil); tagged.putTagged("b", 2, tags: [two], ttlSeconds: nil); tagged.flushTag(one)
        XCTAssertNil(tagged.get("a")); XCTAssertEqual(tagged.get("b"), 2)

        XCTAssertTrue(RateLimiter.attempt(key: one, maxAttempts: 1, decaySeconds: 60).allowed); XCTAssertTrue(RateLimiter.attempt(key: two, maxAttempts: 1, decaySeconds: 60).allowed)
        XCTAssertFalse(RateLimiter.attempt(key: one, maxAttempts: 1, decaySeconds: 60).allowed); XCTAssertEqual(RateLimiter.hits(key: two), 1)
        RateLimiter.clear(key: one); XCTAssertEqual([one, two].map { RateLimiter.hits(key: $0) }, [0, 1])
    }

    /// Without a database too: what is published for one channel isn't for the other, which may have another rule.
    func testLiveChannelsWhoseNamesLookTheSame() {
        Live.publish(channel: "room:\(one)", event: "x", payload: 1); Live.publish(channel: "room:\(two)", event: "x", payload: 2)
        XCTAssertEqual(Live.transport.since(channels: ["room:\(two)"], after: 0, limit: 9).events.map(\.payload), [2])
    }

    func testListsAreComparedExactly() throws {
        func fails(_ value: String, _ rule: String) -> Bool { (try? Validator.validate(["f": .string(value)], rules: ["f": rule])) == nil }
        XCTAssertFalse(fails(one, "in:\(one),b")); XCTAssertTrue(fails(two, "in:\(one),b")); XCTAssertTrue(fails(one, "not_in:\(one)")); XCTAssertTrue(fails("\u{212A}", "in:K"))
        let cors = try Cors(allowedOrigins: ["https://\(one).example", "https://k.example"])
        func allowed(_ origin: String) throws -> String? { try cors.handle(Request(uri: "/", headers: ["origin": origin])) { _ in Response.text("x") }.header("Access-Control-Allow-Origin") }
        XCTAssertEqual(try allowed("https://K.example"), "https://K.example"); XCTAssertNotNil(try allowed("https://\(one).example"))
        XCTAssertNil(try allowed("https://\(two).example"))
    }

    // MARK: A sign with a mark behind it

    func testNamesOfUploadsAndAddressesOfMail() throws {
        for (raw, name) in [("../\u{301}evil.txt", "\u{301}evil.txt"), ("a/b\\\u{FE0F}c.txt", "\u{FE0F}c.txt"), ("..\u{301}x", "\u{301}x"), ("/etc/pass wd", "pass wd"), (" .. ", "upload.bin"), ("a/\u{301}", "\u{301}")] {
            XCTAssertTrue(UploadedFile.safeName(raw).isExactly(name), "\(raw): \(UploadedFile.safeName(raw))")
        }
        for sign in [",", ";", ">", "<", "\"", " "] { XCTAssertThrowsError(try MailAddress("a@b.example\(sign)\u{301}c@d.example"), sign) }
        XCTAssertEqual(try MailAddress.list("a@b.example,\u{301}c@d.example, \"Li, Ann\" <e@f.example>").map(\.email.unicodeScalars.count), [11, 12, 11])
    }

    func testRequestsReadByCodePoints() throws {
        XCTAssertTrue(RouteTable.canonicalPath("/\u{301}x").isExactly("/\u{301}x")); XCTAssertTrue(RouteTable.canonicalPath("//a//\u{301}b/").isExactly("/a/\u{301}b")); XCTAssertEqual(RouteTable.canonicalPath(""), "/"); XCTAssertEqual(RouteTable.canonicalPath("\t/a\\"), "/%09/a%5C")
        let app = LynApp(project: LynProject(rootDir: try folder(["lyn.json": "{}"])))
        app.routes.addEndpoint(EndpointRoute(pattern: "/n/{name}", name: "n") { _, p in Response.text(p["name"]?.stringValue ?? "-") })
        XCTAssertEqual(AppTester(app).get("/\u{301}x").status, 404)
        XCTAssertTrue(AppTester(app).get("/n/\u{301}x").body.isExactly("\u{301}x"))

        let query = Request.parseQueryString("a=\u{301}1&\u{301}b=2&c=3")
        XCTAssertTrue(query["a"]?.isExactly("\u{301}1") == true); XCTAssertEqual(query["\u{301}b"], "2"); XCTAssertEqual(query["c"], "3")
        let cookies = Request.parseCookies("a=\u{301}1;\u{301}b=2; c=3")
        XCTAssertTrue(cookies["a"]?.isExactly("\u{301}1") == true); XCTAssertEqual(cookies["\u{301}b"], "2"); XCTAssertEqual(cookies["c"], "3")
        XCTAssertEqual(Request.splitTarget("/a?\u{301}b#\u{301}c").path, "/a"); XCTAssertTrue(Request.splitTarget("/a?\u{301}b#\u{301}c").query.isExactly("\u{301}b"))
        let form = Request.parseMultipart(body: Data("--b\r\nContent-Disposition: form-data; name=\"\u{301}f\"; filename=\"\u{301}a.txt\"\r\n\r\nx\r\n--b--\r\n".utf8), boundary: "b")
        XCTAssertTrue(form.files.first?.value.name.isExactly("\u{301}a.txt") == true, "\(form.files)")
    }

    func testFilesOfADiskWhoseNamesBeginWithAMark() throws {
        let disk = try LocalDisk(root: try folder() + "/disk", signingKey: String(repeating: "k", count: 32))
        try disk.put("a/\u{301}b.txt", data: Data("x".utf8)); try disk.put("c.txt", data: Data("y".utf8))
        XCTAssertEqual(try disk.list("").map { $0.precomposedStringWithCanonicalMapping.unicodeScalars.count }, [8, 5]); XCTAssertEqual(try disk.list("a").count, 1)
        // A link to a folder isn't followed, and one that leads out shows nothing
        for (name, to) in [("in", "/a"), ("file", "/c.txt"), ("out", "/../keep")] { try FileManager.default.createSymbolicLink(atPath: disk.root + "/" + name, withDestinationPath: disk.root + to) }
        XCTAssertEqual(try disk.list("").count, 3); XCTAssertEqual(try disk.list("none"), [])
        XCTAssertTrue(disk.url("a/\u{301}b.txt").hasSuffix("/a/%CC%81b.txt"), disk.url("a/\u{301}b.txt"))
    }
}
