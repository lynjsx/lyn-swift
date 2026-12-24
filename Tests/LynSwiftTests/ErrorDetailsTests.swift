import XCTest
import Foundation
@testable import LynSwift

/// What an error tells: its line in the `.lyns` file, to the developer at this computer and to nobody else.
final class ErrorDetailsTests: ServerTestCase {
    private static let secret = "S3cr/et@1"
    /// Each `// FAIL name` stands at the line that the error of `name` has to say
    private static let files = [
        "ui/api/fail.lyns": #"""
        struct Refused: Error { let why: String }
        func refuse(_ why: String = "no route to redis://app:S3cr/et@1@cache.example") throws -> String {
            throw Refused(why: why) // FAIL one
        }
        func fine() throws -> Int { 1 }
        // (a line more)
        @Route("/fail/{at}")
        func fail(at: String) throws -> String {
            let rows = try fine()
            switch at {
            case "switch":
                _ = try fine()
                try Db.execute("SELECT nothing") // FAIL switch
            case "one": return try refuse()
            default: break
            }
            if rows == 1, at == "if" {
                _ = try fine()

                try Db.execute("SELECT nothing") // FAIL if
            } else if at == "else" {
                try Db.execute("SELECT nothing") // FAIL else
            }
            guard at != "guard" else { throw LynFrameworkError("no") } // FAIL guard
            for k in 0..<3 where at == "for" {
                if k == 2 { try Db.execute("SELECT nothing") } // FAIL for
            }
            while at == "while" {
                _ = try fine()
                try Db.execute("SELECT nothing") // FAIL while
            }
            do { _ = try Db.execute("SELECT nothing") } catch { _ = try fine() }
            func inner() throws -> String {
                let n = try fine()
                return try Db.query("SELECT nothing\(n)").first?["a"]?.coercedString ?? "" // FAIL inner
            }
            if at == "inner" { return try inner() }
            let all = try [1, 2].map { k in
                try fine() + k
            }
            defer { _ = all }
            return try Db.query("""
                SELECT nothing
                """).first?["a"]?.coercedString ?? "" // (an expression of several lines says its first)
        }
        @Route("/short") func short() throws -> String { try Db.query("SELECT nothing").first?["a"]?.coercedString ?? "" } // FAIL short
        @Route("/soldout") func soldOut() throws -> String { throw RpcError("It is sold out", status: 409) }
        """#,
        "ui/pages/index.lyns": #"""
        func save(at: Int) throws -> Int {
            // the-source-line
            try Db.execute("INSERT INTO nothing (password) VALUES ('x')") // FAIL save
            return at
        }
        func Index() -> LynNode {
            var n = state(0)
            return <main><button onClick={() => n = save(at: n)}>{n}</button></main>
        }
        """#,
        "ui/pages/boom.lyns": #"""
        func Row(name: String) throws -> LynNode {
            let had = try Db.query("SELECT 1 AS a").first?["a"]
            if name == "row" { throw LynFrameworkError("no row for \(had?.coercedString ?? "")") } // FAIL row
            return <li>{name}</li>
        }
        func load(_ at: String, _ here: String) throws -> String { if at == here { throw LynFrameworkError("not loaded: password=hunter22") }; return here } // FAIL loaded
        func Boom(at: String = "") throws -> LynNode {
            var open = state(false)
            let title = """
              Two
              lines
              """
            _ = try? load("caught", "caught")
            _ = try load(at, "loaded")
            if at == "body" { throw LynFrameworkError("no route to redis://app:S3cr/et@1@cache.example") } // FAIL body
            return (
                <main
                    title={title}
                >
                    <button onClick={() => open = !open}>{open ? "a" : "b"}</button>
                    <p title="x"
                       class={try (at == "attribute" ? Db.execute("SELECT nothing") : 1)}> // FAIL attribute
                        some text
                        {try (at == "text" ? Db.execute("SELECT nothing") : 1)} // FAIL text
                    </p>
                    <ul>
                        {["a", "b"].map { k in
                            <li>{k}</li>
                        }}
                        <Row name="a" />
                        <Row name={at} />
                    </ul>
                    {try (at == "last" ? Db.execute("SELECT nothing") : 1)} // FAIL last
                </main>
            )
        }
        """#
    ]

    /// The line that `// FAIL name` stands at.
    private func line(_ name: String) throws -> (file: String, line: Int) {
        for (file, text) in Self.files {
            for (i, l) in text.components(separatedBy: "\n").enumerated() where l.hasSuffix("// FAIL \(name)") { return (file, i + 1) }
        }
        throw LynFrameworkError("no line for \(name)")
    }

    func testARunningAppNamesTheLineToTheDeveloperOnly() throws {
        // The app's folder behind a link, as releases have it, and macOS's own temporary folder
        let real = try folder(Self.files), dir = try folder() + "/link"
        try FileManager.default.createSymbolicLink(atPath: dir, withDestinationPath: real)
        let log = try folder() + "/log.txt"
        let app = try RunningApp(dir, ["--admin"], ["DATABASE_URL": "sqlite::memory:"], log: log)
        defer { app.stop() }
        let t = app.visitor()
        let elsewhere = [["X-Forwarded-For": "192.0.2.7"], ["CF-Connecting-IP": "192.0.2.7"], ["Forwarded": "garbage"]]
        let details = [Self.secret, "redis://", "SELECT", "INSERT", "nothing", "no such table", ".lyns", "the-source-line", "Error", "hunter22"]

        for name in ["one", "switch", "if", "else", "guard", "for", "while", "inner", "short"] {
            let uri = name == "short" ? "/short" : "/fail/\(name)", want = try line(name)
            let mine = t.get(uri)
            XCTAssertEqual(mine.status, 500, name)
            XCTAssertFalse(mine.body.contains(Self.secret), mine.body)
            XCTAssertNotEqual(try mine.json()["error"], "Internal Server Error", name)
            for from in elsewhere {
                let theirs = t.get(uri, headers: from)
                XCTAssertEqual(theirs.status, 500)
                XCTAssertEqual(theirs.body, #"{"error":"Internal Server Error"}"#, name)
            }
            let said = try String(contentsOfFile: log, encoding: .utf8)
            XCTAssertTrue(said.contains("[error] GET \(uri) (\(dir)/\(want.file):\(want.line)): "), "\(name), wanted \(want), said: \(said.suffix(300))")
        }
        for name in ["body", "row", "loaded", "attribute", "text", "last"] {
            let want = try line(name), page = t.get("/boom?at=\(name)")
            XCTAssertEqual(page.status, 500, name)
            XCTAssertTrue(page.body.contains("Source: \(dir)/\(want.file):\(want.line)</h3>"), "\(name), wanted \(want): \(page.body.components(separatedBy: "Source: ").last?.prefix(100) ?? "")")
            let told = try t.get("/boom?at=\(name)", headers: ["Accept": "application/json"]).json()
            XCTAssertEqual(told["line"], .int(Int64(want.line)))
            XCTAssertEqual(told["exception"], "LynFrameworkError")
            if name == "loaded" { XCTAssertEqual(told["error"], "not loaded: password=••••••••") }
            for from in elsewhere {
                let theirs = t.get("/boom?at=\(name)", headers: from)
                XCTAssertEqual(theirs.status, 500)
                XCTAssertTrue(theirs.body.contains("<h1>Something went wrong</h1>") && theirs.body.contains("in the terminal of the development server"), theirs.body)
                for d in details { XCTAssertFalse(theirs.body.contains(d), d) }
                XCTAssertEqual(t.get("/boom?at=\(name)", headers: from.merging(["Accept": "application/json"]) { $1 }).body, #"{"error":"Internal Server Error"}"#)
            }
        }
        let body = t.get("/boom?at=body", headers: ["Proxy-Authorization": "Basic abcdef", "X-Api-Key": "k-123456", "Referer": "http://localhost/reset?token=t-123456&next=/x?token=t-654321", "X-Plain": "seen"]).body
        XCTAssertTrue(body.contains("no route to redis://••••••••@cache.example"), body)
        XCTAssertTrue(body.contains("seen") && body.contains("lines"), "the source around it, and plain headers")
        XCTAssertFalse(body.components(separatedBy: "Source: ")[0].contains(Self.secret))
        for s in ["abcdef", "k-123456", "t-123456", "t-654321"] { XCTAssertFalse(body.contains(s), s) }

        let save = try t.rpc("save", args: [.int(1)])
        XCTAssertEqual(save.status, 500)
        XCTAssertTrue(save.body.contains("save(): ") && save.body.contains("nothing"), save.body)
        for from in elsewhere {
            let theirs = t.postJson("/_lyn/rpc", ["fn": "save", "args": [.int(1)]], headers: from.merging(["X-Lyn-Rpc": "1"]) { $1 })
            XCTAssertEqual(theirs.status, 500)
            XCTAssertTrue(theirs.body.contains("Server function save() failed"), theirs.body)
            for d in details { XCTAssertFalse(theirs.body.contains(d), d) }
            let sold = t.get("/soldout", headers: from)
            XCTAssertEqual(sold.status, 409)
            XCTAssertTrue(sold.body.contains("It is sold out"), "an error made for the visitor is the same for everybody")
        }
        let want = try line("save")
        XCTAssertTrue(try String(contentsOfFile: log, encoding: .utf8).contains("save() (\(dir)/\(want.file):\(want.line)): "))
    }

    /// An address in an address keeps its secret too, in every part of a request that the profiler keeps.
    func testAddressesInAddresses() throws {
        for (given, want) in [
            ("/reset?token=abc", "/reset?token=••••••••"), ("/login?next=/reset?token=abc", "/login?next=••••••••"), ("/login?next=%2Freset%3Ftoken%3Dabc&a=1", "/login?next=••••••••&a=1"),
            ("/login?next=%252Freset%253Ftoken%253Dabc", "/login?next=••••••••"), ("/login?next=%25252525252Fa", "/login?next=••••••••"), ("/a?%74oken=abc", "/a?%74oken=••••••••"),
            ("/a?next=/b?page=2&q=100%25", "/a?next=/b?page=2&q=100%25"), ("/a?q=50%&b=%zz", "/a?q=50%&b=%zz"), ("%2Freset%3Ftoken%3Dabc", "••••••••"), ("plain text", "plain text"), ("a=b", "a=b"), ("/a?token=", "/a?token=")
        ] { XCTAssertEqual(Mask.url(given), want, given) }

        let profiler = Profiler(), form = "next=" + "/reset?token=tok-1234".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        for (uri, type, body) in [
            ("/x?next=/reset?token=tok-1234", "text/plain", ""), ("/x?next=%2Freset%3Ftoken%3Dtok-1234", "text/plain", "next=/reset?token=tok-1234"), ("/x?next=%252Freset%253Ftoken%253Dtok-1234", "application/x-www-form-urlencoded", form),
            ("/x", "application/json", #"{"next": "/reset?token=tok-1234", "ok": "seen"}"#), ("/x", "application/json", #"{"next": "/reset?token=tok-1234", "ok": "seen", "#)
        ] {
            let r = Request(method: "POST", uri: uri, headers: ["content-type": type, "referer": "http://localhost/a?next=/reset?token=tok-1234", "x-plain": "seen"], body: Data(body.utf8), remoteAddr: "127.0.0.1")
            profiler.record(request: r, response: Response.redirect("/b?next=/reset?token=tok-1234"), durationMs: 1, route: nil, queries: [], error: "at /b?next=/reset?token=tok-1234 it failed")
            let kept = profiler.entries()[0].toJSONString()
            XCTAssertFalse(kept.contains("tok-1234"), kept)
            XCTAssertTrue(kept.contains("seen") && kept.contains("it failed"), kept)
        }
        // A body made to be slow to read
        let start = Date()
        for body in [String(repeating: "\\\"", count: 20_000), (0..<4000).map { "--b\r\nContent-Disposition: form-data; name=\"f\($0)\"\r\n\r\nx\r\n" }.joined()] {
            let r = Request(method: "POST", uri: "/", headers: ["content-type": "multipart/form-data; boundary=b"], body: Data(("--b\r\nContent-Disposition: form-data; name=\"f\"; filename=\"" + body).utf8), remoteAddr: "127.0.0.1")
            profiler.record(request: r, response: Response.text(body), durationMs: 1, route: nil, queries: [], error: nil)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20) // (two seconds here; without the limit on how much is read, minutes)
    }

    /// The app without a compiled file: hot() of one's own, a page that doesn't compile, production, a service.
    func testWhoReadsAnError() throws {
        let dir = try folder(["lyn.json": "{}", "ui/pages/index.lyns": "func Index() -> LynNode {\n    return <p>the-source-line</i>\n}\n"])
        let app = LynApp(project: LynProject(rootDir: dir))
        app.routes.addEndpoint(EndpointRoute(pattern: "/api", name: "api", sourceFile: "/app/api.lyns") { _, _ in throw LynFrameworkError("why: \(Self.secret)") })
        Env.set("REDIS_PASSWORD", Self.secret)
        try app.hot()
        func ask(_ peer: String, _ path: String = "/", _ headers: [String: String] = [:]) -> Response { app.handle(Request(uri: path, headers: headers.merging(["host": "localhost"]) { a, _ in a }, remoteAddr: peer)) }
        ErrorLog.use { _, _ in }
        addTeardownBlock { ErrorLog.use(nil) }
        for peer in ["127.0.0.1", "::1", "::ffff:127.0.0.1"] {
            XCTAssertTrue(ask(peer).bodyString.contains("index.lyns:2</h3>") && ask(peer).bodyString.contains("the-source-line"), ask(peer).bodyString)
        }
        for peer in ["192.0.2.7", "", "10.0.0.4", "2001:db8::1", "::ffff:128.0.0.1"] {
            XCTAssertEqual(ask(peer).status, 500)
            XCTAssertTrue(ask(peer).bodyString.contains("Something went wrong"), peer)
            XCTAssertFalse(ask(peer).bodyString.contains("source-line") || ask(peer).bodyString.contains("lyns"), peer)
        }
        XCTAssertTrue(ask("192.0.2.7", "/", ["x-forwarded-for": "127.0.0.1"]).bodyString.contains("Something went wrong"), "nobody can claim to be local")

        try Data("func Index() -> LynNode {\n    return <p>x</p>\n}\n".utf8).write(to: URL(fileURLWithPath: dir + "/ui/pages/index.lyns"))
        XCTAssertEqual(ask("127.0.0.1", "/api").bodyString, #"{"error":"why: ••••••••"}"#)
        XCTAssertEqual(ask("192.0.2.7", "/api").bodyString, #"{"error":"Internal Server Error"}"#)
        Mesh.setSelfName("billing")
        XCTAssertEqual(ask("127.0.0.1", "/api").bodyString, #"{"error":"Internal Server Error"}"#, "the app asks here for a visitor anywhere")
        Mesh.setSelfName("app")
        Env.set("LYN_ENV", "production")
        XCTAssertEqual(ask("127.0.0.1", "/api").bodyString, #"{"error":"Internal Server Error"}"#)
        let request = Request(uri: "/", headers: ["host": "localhost"], remoteAddr: "127.0.0.1")
        let plain = ErrorPage.render(error: LynFrameworkError("why"), project: nil, request: request)
        XCTAssertEqual(plain.status, 500)
        XCTAssertFalse(plain.bodyString.contains("why") || plain.bodyString.contains("terminal"))
    }
}
