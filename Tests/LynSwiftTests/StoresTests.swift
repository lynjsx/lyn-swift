import XCTest
import Foundation
@testable import LynSwift

/// Sessions and the cache in their stores, and the encrypted connections to Redis and mail servers.
final class StoresTests: ServerTestCase {
    private func message() throws -> MailMessage { try MailMessage().from("shop@example.com").to("ann@example.com").subject("Hi").text("Hello") }

    func testMailOverTls() throws {
        let fake = try FakeServers()
        for (name, encryption) in [("starttls", SmtpMailTransport.Encryption.tls), ("ssl", .ssl)] {
            Mailer.useSmtp(host: "localhost", port: fake.port(name), username: "u", password: "p", encryption: encryption, caFile: fake.ca)
            try Mailer.send(message())
            let heard = try fake.heard()
            XCTAssertTrue(heard.contains("tls AUTH PLAIN AHUAcA=="), "\(name): \(heard)")
            XCTAssertTrue(heard.contains("tls SGVsbG8="), "\(name): \(heard)") // (Hello, in base64)
            XCTAssertEqual(heard.filter { $0.hasPrefix("plain ") }, name == "ssl" ? [] : ["plain EHLO example.com", "plain STARTTLS"], "nothing else unencrypted")
        }
    }

    /// The server has the mail by then: an error would have it sent again.
    func testAServerThatHangsUpAfterTheMail() throws {
        let fake = try FakeServers()
        Mailer.useSmtp(host: "localhost", port: fake.port("rude"), encryption: .none)
        try Mailer.send(message())
        XCTAssertTrue(try fake.heard().contains("plain QUIT"))
    }

    func testMailIsNotSentWhenTheServerIsNotTheOneAskedFor() throws {
        let fake = try FakeServers()
        func refused(_ host: String, _ name: String, _ encryption: SmtpMailTransport.Encryption, _ ca: String?, _ why: String, line: UInt = #line) throws {
            Mailer.useSmtp(host: host, port: fake.port(name), username: "u", password: "p", encryption: encryption, caFile: ca)
            XCTAssertThrowsError(try Mailer.send(message()), line: line) { XCTAssertTrue($0.localizedDescription.contains(why), $0.localizedDescription, line: line) }
            XCTAssertFalse(try fake.heard().contains { $0.contains("AUTH") || $0.contains("MAIL") }, "the password and the mail stay here", line: line)
        }
        for (name, encryption) in [("starttls", SmtpMailTransport.Encryption.tls), ("ssl", .ssl)] {
            try refused("localhost", name, encryption, nil, "TLS failed") // not a CA this Mac knows
            try refused("127.0.0.1", name, encryption, fake.ca, "another name")
        }
        try refused("localhost", "bare", .tls, fake.ca, "doesn't offer encryption")
        try refused("localhost", "early", .tls, fake.ca, "before the encrypted part")
        try refused("localhost", "ssl", .ssl, fake.dir + "/key.pem", "no certificate in the CA file")
        Mailer.useSmtp(host: "mail.example.com", username: "u", password: "p", encryption: .none)
        XCTAssertThrowsError(try Mailer.send(message())) { XCTAssertTrue($0.localizedDescription.contains("plaintext AUTH is refused")) }
    }

    func testRedisConnections() throws {
        let fake = try FakeServers()
        let redis = fake.redis()
        for i in 0..<5 { _ = try redis.command(["SET", "k\(i)", "v\(i)\r\nä"]) }
        XCTAssertEqual(try redis.command(["GET", "k4"]), "v4\r\nä")
        XCTAssertEqual(try redis.command(["CONNECTIONS"]), 1, "one connection for all of them")
        XCTAssertThrowsError(try redis.command(["NOPE"])) { XCTAssertTrue($0.localizedDescription.contains("unknown command")) }
        XCTAssertEqual(try redis.command(["ODD"]), [1, nil, "ok"])
        XCTAssertEqual(try redis.command(["GET", "k1"]), "v1\r\nä", "an error in an answer doesn't shift the next ones")
        XCTAssertThrowsError(try redis.command(["DROP"]))
        XCTAssertEqual(try redis.command(["GET", "k2"]), "v2\r\nä", "a new connection after the old one broke")

        let safe = try RedisResp2Client(url: "rediss://app:secret@localhost:\(fake.port("rediss"))/2", caFile: fake.ca)
        XCTAssertEqual(try safe.command(["GET", "k0"]), "v0\r\nä")
        let long = String(repeating: "0123456789abcdef", count: 20_000) // (many TLS records)
        _ = try safe.command(["SET", "long", long])
        XCTAssertEqual(try safe.command(["GET", "long"]).stringValue, long)
        XCTAssertThrowsError(try RedisResp2Client(url: "rediss://app:secret@localhost:\(fake.port("rediss"))").command(["GET", "k0"]), "a certificate nobody vouches for")
        XCTAssertThrowsError(try RedisResp2Client(url: "redis://:wrong@127.0.0.1:\(fake.port("redis"))").command(["GET", "k0"])) { XCTAssertFalse($0.localizedDescription.contains("wrong")) }
        for bad in ["", "localhost:6379", "http://localhost", "redis://:pass@host:99999", "redis://:pass@host/one"] {
            XCTAssertThrowsError(try RedisResp2Client(url: bad), bad) { XCTAssertFalse($0.localizedDescription.contains("pass@")) }
        }
    }

    func testTheCacheInRedis() throws {
        let fake = try FakeServers()
        let url = "redis://:secret@127.0.0.1:\(fake.port("redis"))"
        Cache.use(try RedisCache(url: url, prefix: "shop[1]*:"))
        defer { Cache.reset() }
        let other = try RedisCache(url: url, prefix: "shop1x:")
        other.put("k", "stays")
        var runs = 0
        for _ in 0..<2 { XCTAssertEqual(try Cache.remember("rates", ttlSeconds: 60) { runs += 1; return ["usd": 1.5, "list": [1, nil, "ä"]] }["usd"], 1.5) }
        XCTAssertEqual(runs, 1)
        Cache.forget("rates")
        XCTAssertNil(Cache.get("rates"))
        for i in 0..<9 { Cache.put("k\(i)", .int(Int64(i))) }
        Cache.flush()
        XCTAssertNil(Cache.get("k1"))
        XCTAssertNil(Cache.get("k8"))
        XCTAssertEqual(other.get("k"), "stays", "flush() takes only what starts with its prefix")
        XCTAssertThrowsError(try RedisCache(url: url, prefix: ""))
        // Without Redis the page is slower, and there
        Cache.use(try RedisCache(url: "redis://127.0.0.1:1", prefix: "x:"))
        XCTAssertEqual(try Cache.remember("rates") { "fresh" }, "fresh")
    }

    /// What every store of sessions does the same.
    private func rules(_ store: any SessionStore, line: UInt = #line) throws {
        Session.reset()
        Session.use(store)
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(pattern: "/in", name: "in") { r, _ in Auth.login(["id": 1, "name": "Änn", "score": 1.5], request: r); Session.flash("note", "Hi"); return Response.text("in") })
        app.routes.addEndpoint(EndpointRoute(pattern: "/out", name: "out") { r, _ in Auth.logout(request: r); return Response.text("out") })
        app.routes.addEndpoint(EndpointRoute(pattern: "/who", name: "who") { _, _ in
            Response.text("\(Auth.user()?["name"]?.stringValue ?? "nobody") \(Auth.user()?["score"]?.doubleValue ?? 0) \(Session.pullFlash("note")?.stringValue ?? "-")")
        })
        app.routes.addEndpoint(EndpointRoute(pattern: "/keep", name: "keep") { _, _ in Session.put("seen", 1); return Response.text("kept") })
        func ask(_ path: String, _ cookie: String? = nil) -> (body: String, cookie: String?) {
            let r = app.handle(Request(uri: path, headers: cookie.map { ["cookie": "lyn_session=\($0)"] } ?? [:]))
            let set = r.header("Set-Cookie").flatMap { $0.components(separatedBy: ";").first }.map { String($0.dropFirst("lyn_session=".count)) }
            return (r.bodyString, set)
        }
        let guest = try XCTUnwrap(ask("/keep").cookie, line: line)
        XCTAssertNil(ask("/keep", guest).cookie, "the guest's session is there", line: line)
        let user = try XCTUnwrap(ask("/in", guest).cookie, line: line)
        XCTAssertNotEqual(user, guest, line: line)
        XCTAssertEqual(ask("/who", user).body, "Änn 1.5 Hi", line: line)
        XCTAssertEqual(ask("/who", user).body, "Änn 1.5 -", "a flash is read once", line: line)
        XCTAssertEqual(ask("/who", guest).body, "nobody 0.0 -", "the id from before signing in is worth nothing", line: line)
        let made = String(repeating: "a", count: 64)
        XCTAssertNotEqual(ask("/keep", made).cookie, nil, "an id the visitor made up isn't taken", line: line)
        XCTAssertNotEqual(ask("/keep", made).cookie, made, line: line)
        // The store never sees an id that a cookie would be accepted with
        XCTAssertNil(try store.load(user), line: line)
        XCTAssertNotNil(try store.load(LynCrypto.sha256Hex(user)), line: line)

        // A request that is still running when the user signs out doesn't bring the session back
        let key = LynCrypto.sha256Hex(user)
        XCTAssertEqual(ask("/out", user).cookie, "", line: line)
        XCTAssertEqual(ask("/who", user).body, "nobody 0.0 -", line: line)
        XCTAssertNil(try store.change(key) { $0.data["x"] = 1 }, line: line)
        XCTAssertNil(try store.load(key), line: line)

        // Over is over
        try store.save("old", SessionData(csrfToken: "t", expiresAt: Date().timeIntervalSince1970 - 1))
        XCTAssertNil(try store.load("old"), line: line)
        XCTAssertNil(try store.change("old") { $0.expiresAt += 1000 }, line: line)
    }

    func testEveryStoreKeepsSessions() throws {
        try Db.connect("sqlite::memory:")
        let fake = try FakeServers()
        try rules(MemorySessions())
        try rules(DatabaseSessions())
        try rules(RedisSessions(fake.redis(), prefix: "shop:session:"))
    }

    func testSessionsInTheDatabaseOutliveARestart() throws {
        let dir = try folder()
        try Db.connect("sqlite:\(dir)/app.sqlite")
        Session.useDefault(DatabaseSessions(whenUsed: "default"))
        let id = Session.start(from: Request())
        Session.put("theme", "dark")
        // Another process
        Db.reset(); Session.reset()
        try Db.connect("sqlite:\(dir)/app.sqlite")
        Session.useDefault(DatabaseSessions(whenUsed: "default"))
        XCTAssertEqual(Session.start(from: Request(headers: ["cookie": "lyn_session=\(id)"])), id)
        XCTAssertEqual(Session.get("theme"), "dark")
        XCTAssertFalse(try Db.query("SELECT * FROM _lyn_sessions").description.contains(id))
        // The bootstrap file's choice stays
        Session.use(MemorySessions())
        Session.useDefault(DatabaseSessions(whenUsed: "none"))
        XCTAssertNil(Session.get("theme"))
    }

    private final class Broken: SessionStore {
        struct Down: Error {}
        func load(_ key: String) throws -> SessionData? { throw Down() }
        func save(_ key: String, _ session: SessionData) throws { throw Down() }
        func change(_ key: String, _ body: (inout SessionData) -> Void) throws -> SessionData? { throw Down() }
        func delete(_ key: String) throws { throw Down() }
    }

    func testAStoreThatIsDownDoesNotSignAnyoneOutForGood() throws {
        Session.use(Broken())
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(pattern: "/who", name: "who") { _, _ in Session.put("a", 1); return Response.text("\(Session.get("a")?.intValue ?? 0) \(Auth.id() ?? "nobody")") })
        let r = app.handle(Request(uri: "/who", headers: ["cookie": "lyn_session=abc"]))
        XCTAssertEqual(r.bodyString, "1 nobody")
        XCTAssertNil(r.header("Set-Cookie"), "their cookie stays, for when the store is back")
    }

    func testASessionBeginsWhenSomethingIsKeptInIt() throws {
        try Db.connect("sqlite::memory:")
        try Session.use(DatabaseSessions())
        let app = LynApp()
        func add(_ path: String, _ body: @escaping @Sendable () -> String) { app.routes.addEndpoint(EndpointRoute(pattern: path, name: path) { _, _ in Response.text(body()) }) }
        add("/plain") { "hi" }
        add("/reads") { "\(Session.get("theme") ?? "none") \(Session.pullFlash("note") ?? "none") \(Auth.id() ?? "nobody") \(Session.verifyCsrf(nil))" }
        add("/keeps") { Session.put("theme", "dark"); return "kept" }
        add("/form") { Session.csrfToken() }
        add("/in") { Auth.login(["id": 7]); return "in" }
        func sessions() throws -> Int { try Db.connection().tables().contains("_lyn_sessions") ? try db("_lyn_sessions").count() : 0 }

        for (path, text) in [("/plain", "hi"), ("/reads", "none none nobody false")] {
            for headers in [[:], ["cookie": "lyn_session=of-long-ago"]] {
                let r = app.handle(Request(uri: path, headers: headers))
                XCTAssertEqual(r.bodyString, text)
                XCTAssertNil(r.header("Set-Cookie"), path)
            }
        }
        XCTAssertEqual(try sessions(), 0, "nothing was kept")
        for (n, path) in ["/keeps", "/form", "/in"].enumerated() {
            let r = app.handle(Request(uri: path, headers: ["cookie": "lyn_session=mine"]))
            let cookie = try XCTUnwrap(r.header("Set-Cookie")?.split(separator: ";").first.map(String.init), path)
            XCTAssertNotEqual(cookie, "lyn_session=mine", "an id that the visitor made up isn't taken")
            XCTAssertEqual(try sessions(), n + 1)
            let again = app.handle(Request(uri: path == "/form" ? path : "/reads", headers: ["cookie": cookie]))
            XCTAssertEqual(again.bodyString, ["dark none nobody false", r.bodyString, "none none 7 false"][n])
            XCTAssertNil(again.header("Set-Cookie"))
        }
        XCTAssertEqual(try sessions(), 3)
    }

    func testAPageHasTheTokenOfASessionAndThePermissionsOnlyWhereTheyAreUsed() throws {
        let asked = Locked(0)
        Permissions.resolveUsing { _ in asked.withLock { $0 += 1 }; return ["notes.edit"] }
        defer { Permissions.reset() }
        let app = LynApp()
        func add(_ path: String, _ script: String) {
            app.routes.addEndpoint(EndpointRoute(pattern: path, name: path) { _, _ in
                Response.html(PageRenderer.renderDocument(.init(title: "T", bodyHtml: "<p>x</p>", componentScript: script, hasInteractiveIslands: !script.isEmpty)))
            })
        }
        add("/still", ""); add("/counts", "s.n = s.n + 1"); add("/asks", "__pe.swift.is_allowed(\"notes.edit\")")
        app.routes.addEndpoint(EndpointRoute(pattern: "/in", name: "in") { _, _ in Auth.login(["id": 7]); return Response.text("in") })
        for path in ["/still", "/counts"] {
            let page = app.handle(Request(uri: path))
            XCTAssertFalse(page.bodyString.contains("lyn-permissions") || page.bodyString.contains("csrf-token"), path)
            XCTAssertNil(page.header("Set-Cookie"))
        }
        XCTAssertEqual(asked.current, 0)
        XCTAssertTrue(app.handle(Request(uri: "/asks")).bodyString.contains("<meta name=\"lyn-permissions\" content=\"[&quot;notes.edit&quot;]\">"))
        XCTAssertEqual(asked.current, 1)
        let cookie = try XCTUnwrap(app.handle(Request(uri: "/in")).header("Set-Cookie")?.split(separator: ";").first.map(String.init))
        XCTAssertTrue(app.handle(Request(uri: "/still", headers: ["cookie": cookie])).bodyString.contains("<meta name=\"csrf-token\" content=\""))
    }

    func testQueriesWithGroupsAndSums() throws {
        try Db.connect("sqlite::memory:")
        try Db.connection().executeScript("""
        CREATE TABLE orders (id INTEGER PRIMARY KEY, shop INTEGER, status TEXT, total REAL, owner TEXT);
        CREATE TABLE shops (id INTEGER PRIMARY KEY, name TEXT);
        INSERT INTO shops VALUES (1, 'north'), (2, 'south');
        INSERT INTO orders VALUES (1, 1, 'open', 10, 'ann'), (2, 1, 'paid', 5.5, 'bo'), (3, 1, 'paid', 4.5, 'ann'), (4, 2, 'open', 99, 'ann');
        """)
        func mine() -> QueryBuilder { db("orders").where("shop", 1).where { $0.where("status", "open").orWhere("owner", "=", "ann") } }
        XCTAssertEqual(try mine().orderBy("id").pluck("id"), [1, 3], "the other shop's order isn't in it")
        XCTAssertEqual(try mine().sum("total"), 14.5)
        XCTAssertEqual(try mine().count(), 2)
        XCTAssertEqual(try db("orders").where("status", "gone").sum("total"), 0)
        XCTAssertNil(try db("orders").where("status", "gone").avg("total"))
        XCTAssertNil(try db("orders").where("status", "gone").max("total"))
        XCTAssertEqual(try db("orders").avg("total"), 29.75)
        XCTAssertEqual(try db("orders").min("total"), 4.5)
        XCTAssertEqual(try db("orders").max("owner"), "bo")
        XCTAssertTrue(try mine().exists())
        XCTAssertFalse(try db("orders").where("shop", 3).exists())
        XCTAssertEqual(try db("orders").distinct().select("owner").count(), 2)
        XCTAssertEqual(try db("orders").select("shop").groupBy("shop").count(), 2)
        XCTAssertEqual(try db("orders").join("shops", "orders.shop", "=", "shops.id").where("shops.name", "south").count(), 1)
        XCTAssertEqual(try db("orders").join("shops", "orders.shop", "=", "shops.id").where("shops.name", "north").orderBy("orders.id").pluck("shops.name"), ["north", "north", "north"])
        XCTAssertEqual(try db("orders").where("id", 4).orWhere { $0.where("shop", 1).where("status", "open") }.orderBy("id").pluck("id"), [1, 4])
        // A filter that can't be part of the query is an error, not left out
        XCTAssertThrowsError(try db("orders").where { _ in }.delete())
        XCTAssertThrowsError(try db("orders").where { $0.where("no; DROP", 1) }.delete())
        XCTAssertThrowsError(try db("orders").sum("total); DROP TABLE orders; --"))
        XCTAssertThrowsError(try db("orders").groupBy("shop").sum("total"))
        XCTAssertEqual(try db("orders").count(), 4)
    }
}
