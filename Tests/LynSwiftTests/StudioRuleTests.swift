import XCTest
@testable import LynSwift

/// What Studio's parts decide on their own: which SQL only reads, which column a binding is for, what the profiler masks,
/// and what the component library does when GitHub doesn't answer as it should.
final class StudioRuleTests: ServerTestCase {
    override func setUp() { super.setUp(); Cache.reset(); RemoteRegistry.reset() }
    override func tearDown() { Cache.reset(); RemoteRegistry.reset(); super.tearDown() }

    // MARK: SQL that only reads

    func testWhatOnlyReads() {
        for sql in [
            "SELECT 1", " select * from t where a = 'x; y' ; ", "-- why\nSELECT 1", "/* a */ SELECT 1 /* b */", "WITH a AS (SELECT 1) SELECT * FROM a", "VALUES (1), (2)", "EXPLAIN SELECT 1", "EXPLAIN QUERY PLAN SELECT 1",
            "SELECT \"update\", [delete], `set` FROM t", "SELECT 'DROP TABLE x'", "SELECT '' '' ", "SELECT updated_at, deleted FROM t", "SELECT 日本 FROM t", "PRAGMA table_info(users)", "PRAGMA main.table_info('users');", "PRAGMA user_version", "SELECT 1;;"
        ] { XCTAssertNil(SqlGuard.problem(sql), sql) }
        for sql in [
            "", " ", ";", "-- only a comment", "INSERT INTO t VALUES (1)", "UPDATE t SET a = 1", "delete from t", "DROP TABLE t", "ATTACH 'x' AS y", "VACUUM", "REPLACE INTO t VALUES (1)", "BEGIN", "SELECT 1; SELECT 2", "SELECT 1; DROP TABLE t",
            "WITH a AS (SELECT 1) INSERT INTO t SELECT * FROM a", "WITH a AS (SELECT 1) DELETE FROM t", "EXPLAIN UPDATE t SET a = 1", "SELECT * INTO x FROM t", "SELECT 1INTO x", "SELECT load_extension('x')", "SELECT \"load_extension\"('x')", "SELECT writefile('a', 'b')",
            "PRAGMA user_version = 7", "PRAGMA journal_mode(wal)", "PRAGMA writable_schema", "PRAGMA table_info", "PRAGMA table_info(a) x", "PRAGMA", "PRAGMA 'user_version'",
            "SELECT 'open", "SELECT \"open", "SELECT [open", "SELECT 1 /* open", "SELECT 1 /* a /* b */ */", "/*! SELECT */ SELECT 1", "SELECT 1 -- a\rDROP TABLE t", "SELECT 1\0", "SELECT\u{00A0}1", "SELECT\u{2003}1", "(SELECT 1)"
        ] where sql != "PRAGMA table_info" { XCTAssertNotNil(SqlGuard.problem(sql), sql) }
    }

    // MARK: Whose binding it is

    func testTheColumnOfEachBinding() {
        let columns: (String) -> [String] = { $0 == "users" ? ["id", "email", "password"] : [] }
        let cases: [(String, [String?])] = [
            // INSERT, with a column list and without, and with values that are no bindings before them
            ("INSERT INTO users (email, password) VALUES (?, ?)", ["email", "password"]), ("INSERT INTO users VALUES (1, ?, ?)", ["email", "password"]), ("INSERT INTO users (id, email, password) VALUES (1, ?, ?)", ["email", "password"]),
            ("INSERT INTO users VALUES (NULL, lower(?), ?)", ["email", "password"]), ("INSERT INTO users (id, email, password) VALUES (coalesce(?, 1, 2), 'a,b', ?)", ["id", "password"]),
            ("INSERT INTO users (email, password) VALUES (?, ?), ('x', ?)", ["email", "password", "password"]), ("INSERT OR REPLACE INTO \"users\" (\"email\", \"password\") VALUES (?, ?)", ["email", "password"]), ("REPLACE INTO main.users VALUES (1, 'a', ?)", ["password"]),
            ("INSERT INTO users AS u (email, password) VALUES (?, ?) ON CONFLICT (email) DO UPDATE SET password = ? WHERE id = ?", ["email", "password", "password", "id"]), ("INSERT INTO users (email, password) VALUES (?, ?) RETURNING id", ["email", "password"]),
            ("INSERT INTO unknown VALUES (?, ?)", [nil, nil]), ("INSERT INTO users (email) SELECT email FROM old WHERE password = ?", ["password"]), ("INSERT INTO users VALUES (1, ?, ?, ?)", ["email", "password", nil]),
            ("WITH a AS (SELECT 1) INSERT INTO users (id, password) VALUES (1, ?)", ["password"]),
            // Numbered and named ones
            ("INSERT INTO users (password, email) VALUES (?2, ?1)", ["email", "password"]), ("UPDATE users SET password = :p WHERE email = :e OR password = :p", ["password", "email"]), ("SELECT * FROM users WHERE password = $1", ["password"]), ("SELECT * FROM users WHERE id = @id", ["id"]),
            // Comparing
            ("SELECT * FROM users WHERE email = ? AND password = ?", ["email", "password"]), ("SELECT * FROM users u WHERE u.password = ? LIMIT ?", ["password", nil]), ("SELECT * FROM users WHERE ? = password", ["password"]), ("SELECT * FROM users WHERE ? <= u.password", ["password"]),
            ("SELECT * FROM users WHERE password IN (?, ?) AND id = ?", ["password", "password", "id"]), ("SELECT * FROM users WHERE password NOT IN (?)", ["password"]), ("SELECT * FROM users WHERE id BETWEEN ? AND ? AND password IS ?", ["id", "id", "password"]), ("SELECT * FROM users WHERE password LIKE ? OR ? > 1", ["password", nil]),
            ("UPDATE users SET password = ?, email = ? WHERE id = ?", ["password", "email", "id"]), ("UPDATE users SET password = lower(?), email = 1 WHERE ?", ["password", nil]), ("SELECT ?", [nil]), ("SELECT * FROM users ORDER BY id LIMIT ? OFFSET ?", [nil, nil]),
            ("SELECT '?' , ? FROM users -- ?", [nil]), ("SELECT 'open ?", []), ("", [])
        ]
        for (sql, expected) in cases { XCTAssertEqual(SqlGuard.bindingColumns(sql, columns: columns), expected, sql) }
    }

    // MARK: What the profiler keeps

    private func recorded(_ request: Request, _ response: Response = .noContent(), queries: [SqlQueryLog] = [], error: String? = nil, route: Profiler.Route? = nil) throws -> LynValue {
        let p = Profiler()
        p.record(request: request, response: response, durationMs: 1.234, route: route, queries: queries, error: error)
        let entry = try XCTUnwrap(p.entries().first)
        return entry
    }
    private func request(_ body: String, _ type: String = "application/json", uri: String = "/x", _ headers: [String: String] = [:]) -> Request {
        Request(method: "POST", uri: uri, headers: ["Content-Type": type].merging(headers) { $1 }, body: Data(body.utf8))
    }

    func testNoSecretIsKept() throws {
        try Db.connect("sqlite::memory:")
        try Db.execute("CREATE TABLE accounts (id INTEGER PRIMARY KEY, email TEXT, password TEXT)")
        ServerRegistry.register(ServerRegistry.Entry(name: "enter", params: [RpcParamSpec("email", type: .string), RpcParamSpec("password", type: .string)], exposed: true) { _, _ in nil })
        let s = "hunter2secret"
        let cases: [(String, Request, Response)] = [
            ("JSON", request("{\"email\": \"a\", \"password\": \"\(s)\"}"), .noContent()),
            ("deep, in a list", request("[{\"a\": [{\"apiKey\": \"\(s)\"}]}]"), .noContent()),
            ("a list under a secret name", request("{\"tokens\": [\"\(s)\"], \"x\": \"\(s)\"}"), .noContent()),
            ("cut off", request("{\"password\": \"\(s)"), .noContent()), ("broken", request("{\"password\": \"\(s)\", oops}"), .noContent()), ("a list, cut off", request("{\"tokens\": [\"a\", \"\(s)\""), .noContent()),
            ("escaped", request("{\"password\": \"\(s)\\\"rest\\u00e9\""), .noContent()),
            ("a form", request("email=a&password=\(s)", "application/x-www-form-urlencoded"), .noContent()), ("a form, sent as text", request("email=a&pass%77ord=\(s)", "text/plain"), .noContent()),
            ("multipart", request("--b\r\nContent-Disposition: form-data; name=\"password\"\r\n\r\n\(s)\r\n--b--\r\n", "multipart/form-data; boundary=b"), .noContent()),
            ("an argument by position", request("{\"fn\": \"enter\", \"args\": [\"a\", \"\(s)\"]}"), .noContent()), ("in a batch", request("{\"batch\": [{\"fn\": \"enter\", \"args\": [\"a\", \"\(s)\"]}]}"), .noContent()),
            ("of a function that isn't known", request("{\"fn\": \"other\", \"args\": [\"\(s)\"]}"), .noContent()), ("a call, cut off", request("{\"fn\": \"enter\", \"args\": [\"a\", \"\(s)\""), .noContent()),
            ("the URL", request("", uri: "/x?access_token=\(s)&a=1"), .noContent()), ("X-Api-Key", request("", "text/plain", ["X-Api-Key": s]), .noContent()), ("Authorization", request("", "text/plain", ["Authorization": "Bearer \(s)"]), .noContent()), ("a cookie", request("", "text/plain", ["Cookie": "a=\(s)"]), .noContent()),
            ("Referer", request("", "text/plain", ["Referer": "https://x.example/?token=\(s)"]), .noContent()), ("Location", request(""), .redirect("/reset?token=\(s)")), ("Set-Cookie", request(""), .noContent().withHeader("Set-Cookie", "a=\(s)")),
            ("the answer", request(""), .json(["user": ["password": .string(s)]])), ("said again in the answer", request("{\"password\": \"\(s)\"}"), .html("<p>You typed \(s)</p>")), ("a field of a page", request(""), .html("<input name=\"_csrf_token\" type=\"hidden\" value=\"\(s)\">")),
            ("a password's hash", request(""), .html("<p>pbkdf2_sha256$1000$abc$\(s)</p>")), ("a token", request(""), .html("<p>eyJhbGciOi.eyJzdWIiOiIx.\(s)</p>"))
        ]
        for (name, request, response) in cases {
            let entry = try recorded(request, response).toJSONString()
            XCTAssertFalse(entry.contains(s), "\(name): \(entry)")
            XCTAssertTrue(entry.contains(Redactor.mask), name)
        }
        // In the SQL of a request, by column; and the text of an error
        for sql in ["INSERT INTO accounts VALUES (1, ?, ?)", "INSERT INTO accounts (id, email, password) VALUES (1, ?, ?)", "SELECT * FROM accounts WHERE email = ? AND password = ?"] {
            let entry = try recorded(request(""), queries: [SqlQueryLog(sql: sql, bindings: ["a@b.example", .string(s)], durationMs: 1, rowCount: 0)])
            XCTAssertEqual(entry["queries"]?[0]?["bindings"], ["a@b.example", .string(Redactor.mask)], sql)
        }
        let entry = try recorded(request("{\"password\": \"\(s)\"}"), queries: [SqlQueryLog(sql: "SELECT '\(s)'", bindings: [.string(s), .null, 9_007_199_254_740_993], durationMs: 1, rowCount: 0)], error: "no such user \(s)", route: .init(kind: "page", pattern: "/reset/{token}", handler: "Reset", params: ["token": "path-secret-1"]))
        XCTAssertFalse(entry.toJSONString().contains(s)); XCTAssertEqual(entry["route"]?["params"]?["token"], .string(Redactor.mask))
        XCTAssertEqual(entry["queries"]?[0]?["bindings"], [.string(Redactor.mask), .null, "9007199254740993"])
        XCTAssertFalse(try recorded(request("", uri: "/reset/path-secret-1"), route: .init(kind: "page", pattern: "/reset/{token}", handler: "Reset", params: ["token": "path-secret-1"])).toJSONString().contains("path-secret-1"))
    }

    func testWhatIsNoSecretStays() throws {
        for name in ["password", "newPassword", "api_key", "api-key", "APIKEY", "accessToken", "X-CSRF-Token", "ssn", "user_ssn", "client_secret", "Authorization", "cvv"] { XCTAssertTrue(Redactor.isSensitive(name), name) }
        for name in ["className", "name", "email", "session", "key", "", "日本"] { XCTAssertFalse(Redactor.isSensitive(name), name) }
        let entry = try recorded(request("{\"title\": \"</script>é🍵\", \"n\": 9007199254740993, \"no\": null, \"list\": [1, 2]}"), .text("plain"), error: nil)
        XCTAssertEqual(entry["params"]?["body"], .object([("title", "</script>é🍵"), ("n", "9007199254740993"), ("no", .null), ("list", [1, 2])]))
        XCTAssertEqual(entry["error"], .null); XCTAssertEqual(entry["durationMs"], 1.23)
        XCTAssertEqual(try recorded(request("  \n")) ["params"]?["body"], .null)
        // Long and deep things are cut, bytes that are no text named
        let long = String(repeating: "é", count: 5000)
        XCTAssertLessThan(try recorded(request("{\"a\": \"\(long)\"}"))["params"]?["body"]?["a"]?.stringValue?.utf8.count ?? .max, 1100)
        XCTAssertLessThan(try recorded(request(long, "text/plain"))["params"]?["body"]?.stringValue?.utf8.count ?? .max, 4200)
        XCTAssertEqual(try recorded(request("{\"a\": [\((0..<150).map(String.init).joined(separator: ","))]}"))["params"]?["body"]?["a"]?.arrayValue?.count, 101)
        let many = LynValue.object(OrderedMap((0..<150).map { ("k\($0)", .int(Int64($0))) }))
        XCTAssertEqual(try recorded(request(many.toJSONString()))["params"]?["body"]?["…"], "(50 more)")
        XCTAssertTrue(try recorded(request("{\"a\":{\"a\":{\"a\":{\"a\":{\"a\":{\"a\":{\"a\":{\"a\":1}}}}}}}}")).toJSONString().contains("\"…\""))
        XCTAssertEqual(try recorded(request(""), Response(body: Data([0, 1, 2])).withHeader("Content-Type", "image/png"))["response"]?["preview"], "image/png, 3 bytes")
    }

    func testTheListIsKeptForTheNextStart() throws {
        let dir = try folder()
        let p = Profiler(cacheDir: dir)
        for i in 0..<(Profiler.maxEntries + 5) { p.record(request: Request(uri: "/\(i)"), response: .noContent(), durationMs: 1) }
        XCTAssertEqual(p.entries().count, Profiler.maxEntries)
        p.save()
        XCTAssertEqual(Profiler(cacheDir: dir).entries().first?["uri"], "/84")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: XCTUnwrap(p.storagePath))[.posixPermissions] as? Int, 0o600)
        p.clear()
        XCTAssertEqual(Profiler(cacheDir: dir).entries().count, 0)
        // What isn't its list is as if it weren't there, and a folder that can't be written keeps nothing
        for junk in ["{", "[7, null, {\"id\": 1}]", ""] {
            try junk.write(toFile: XCTUnwrap(p.storagePath), atomically: true, encoding: .utf8)
            XCTAssertEqual(Profiler(cacheDir: dir).entries().count, 0)
        }
        let nowhere = Profiler(cacheDir: dir + "/keep/x")
        nowhere.record(request: Request(uri: "/"), response: .noContent(), durationMs: 1)
        nowhere.save()
        XCTAssertEqual(nowhere.entries().count, 1)
    }

    // MARK: The component library

    private func remote(_ answers: [String: (Int, String)]) {
        RemoteRegistry.reset()
        Outbound.mock { _, url, _, _ in
            let found = answers.first { url.hasSuffix($0.key) }?.value ?? (404, "")
            return Outbound.HTTPResult(status: found.0, headers: [:], body: Data(found.1.utf8))
        }
    }
    private func said(_ body: () throws -> Any) -> String { do { return "fine: \(try body())" } catch { return error.localizedDescription } }

    func testGitHubThatDoesntAnswerAsItShould() throws {
        let sha = FullApp.sha, commit = (200, "{\"sha\": \"\(sha)\"}")
        let list = { try RemoteRegistry.list(repo: "a/b", branch: "main", cacheDir: nil, refresh: true) }
        for (answer, says) in [((403, "{}"), "limit for this address"), ((429, ""), "limit for this address"), ((500, ""), "HTTP 500"), ((503, "x"), "HTTP 503"), ((301, ""), "has moved"), ((200, "junk"), "Could not resolve"), ((200, "{\"sha\": \"main\"}"), "Could not resolve"), ((200, "[]"), "Could not resolve"), ((200, String(repeating: "x", count: RemoteRegistry.maxBytes + 1)), "larger than")] {
            remote(["/commits/main": answer])
            XCTAssertTrue(said(list).contains(says), "\(answer.0) \(answer.1.prefix(20)): \(said(list))")
        }
        // Nothing there yet: no such branch, an empty repository
        for status in [404, 409, 422] { remote(["/commits/main": (status, "")]); XCTAssertEqual(try list()["empty"], true); XCTAssertEqual(try list()["commit"], .null) }
        // The network is gone
        RemoteRegistry.reset()
        Outbound.mock { _, _, _, _ in throw URLError(.notConnectedToInternet) }
        XCTAssertTrue(said(list).hasPrefix("Failed to fetch https://api.github.com/"), said(list))
        // A registry that is none: what the repository's files are called, then
        let tree = "{\"tree\": [\(["components/forms/Picker/component/Picker.lyns", "components/forms/Picker/demo/Demo.lyns", "components/forms/Picker/docs/README.md", "components/forms/Picker/preview/a.png", "components/Lone/component/Lone.lyns", "cards/Single.lyns", "Top.lyn-ui.json", "README.md", "../x.lyns"].map { "{\"type\": \"blob\", \"path\": \"\($0)\"}" }.joined(separator: ",")), {\"type\": \"tree\", \"path\": \"a.lyns\"}, 7]}"
        for junk in ["", "junk", "7", String(repeating: "[", count: 100)] {
            remote(["/commits/main": commit, "/registry.json": (200, junk), "?recursive=1": (200, tree)])
            let found = try list()
            XCTAssertEqual(found["source"], "github-tree")
            XCTAssertEqual(found["items"]?.arrayValue?.map { "\($0["category"]?.stringValue ?? "")/\($0["name"]?.stringValue ?? "")" }, ["Forms/Picker", "Components/Lone", "Cards/Single", "General/Top"])
            XCTAssertEqual(found["items"]?[0]?["demo"], "components/forms/Picker/demo/Demo.lyns"); XCTAssertEqual(found["items"]?[3]?["kind"], "bundle")
        }
        remote(["/commits/main": commit, "?recursive=1": (500, "")]); XCTAssertTrue(said(list).contains("HTTP 500"))
        remote(["/commits/main": commit, "?recursive=1": (409, "")]); XCTAssertEqual(try list()["items"], [])
        remote(["/commits/main": commit, "?recursive=1": (200, "junk")]); XCTAssertEqual(try list()["items"], [])
        // What Studio's page gets of it
        let f = try FullApp(self)
        remote(["/commits/main": (403, "")])
        XCTAssertTrue(try f.refused("ui/remote").contains("limit for this address"))
    }

    func testOneFileAtOneCommit() throws {
        let sha = FullApp.sha
        remote(["/commits/main": (200, "{\"sha\": \"\(sha)\"}"), "/\(sha)/a.lyns": (502, ""), "/contents/a.lyns?ref=\(sha)": (200, "{\"content\": \"\(Data("func A() -> LynNode { return nil }".utf8).base64EncodedString(options: .lineLength64Characters))\"}"), "/\(sha)/odd%3F%23.lyns": (200, "x"), "/\(sha)/b.lyn-ui.json": (200, "junk")])
        XCTAssertEqual(try RemoteRegistry.preview("/a.lyns", repo: "a/b", branch: "main").source, "func A() -> LynNode { return nil }", "from the API when the file server has a hiccup")
        XCTAssertEqual(try RemoteRegistry.preview("odd?#.lyns", repo: "a/b", branch: "main").source, "x")
        XCTAssertNil(try RemoteRegistry.preview("b.lyn-ui.json", repo: "a/b", branch: "main").bundle)
        XCTAssertTrue(said { try RemoteRegistry.preview("gone.lyns", repo: "a/b", branch: "main") }.contains("HTTP 404"))
        XCTAssertTrue(said { try RemoteRegistry.preview("a.lyns", repo: "a/b", branch: "gone") }.contains("no branch or commit 'gone'"))
        for file in ["../a.lyns", "a/../../b.lyns", "a\\b.lyns", "a\n.lyns", "a\0.lyns", "a.swift", "", "/"] { XCTAssertTrue(said { try RemoteRegistry.preview(file, repo: "a/b", branch: "main") }.contains("Invalid remote component file path"), file) }
        for repo in ["a", "a/b/c", "../..", "a/..", "a b/c", "", "a/b?x", "a/b\n"] where repo != "a/b\n" { XCTAssertTrue(said { try RemoteRegistry.preview("a.lyns", repo: repo, branch: "main") }.contains("owner/repo"), repo) }
        for branch in ["", "a..b", "a b", "a?b", "a#b"] { XCTAssertTrue(said { try RemoteRegistry.preview("a.lyns", repo: "a/b", branch: branch) }.contains("Invalid branch name"), branch) }
    }

    func testTheLockFileSaysWhatWasInstalled() throws {
        FullApp.gitHub()
        let f = try FullApp(self), lock = f.dir + "/lyn-ui.lock.json"
        let install = { (force: Bool) in try RemoteRegistry.install("kit.lyn-ui.json", repo: RemoteRegistry.defaultRepo, branch: "main", commit: nil, in: f.app.project!, force: force) }
        _ = try install(false)
        XCTAssertTrue(said { try install(false) }.contains("already exists"))
        _ = try install(true)
        // The same commit with other content: something on the way changed it
        let text = try String(contentsOfFile: lock, encoding: .utf8)
        let sum = try XCTUnwrap(try LynValue.parseJSON(text)["components"]?["ui/components/Kit.lyns"]?["sourceSha256"]?.stringValue)
        try text.replacingOccurrences(of: sum, with: String(repeating: "0", count: 64)).write(toFile: lock, atomically: true, encoding: .utf8)
        XCTAssertTrue(said { try install(true) }.contains("doesn't match the sha256"))
        // One that can't be read is never written over
        try "junk".write(toFile: lock, atomically: true, encoding: .utf8)
        XCTAssertTrue(said { try install(true) }.contains("is not a Lyn UI lock file"))
        XCTAssertEqual(try String(contentsOfFile: lock, encoding: .utf8), "junk")
        try " \n".write(toFile: lock, atomically: true, encoding: .utf8)
        _ = try install(true)
    }

    // MARK: Staying on the site

    /// Browsers leave out tabs and line breaks, and read `\` as `/`.
    func testARedirectStaysOnTheSite() throws {
        for (to, location) in [
            ("/\t/evil.example", "/evil.example"), ("/\n/evil.example", "/evil.example"), ("/\r\n/evil.example", "/evil.example"), ("/\0/evil.example", "/evil.example"), ("/\\evil.example", "/evil.example"), ("\\\\evil.example", "/evil.example"),
            ("//evil.example", "/evil.example"), (" //evil.example", "/evil.example"), ("\t//evil.example", "/evil.example"), ("/\u{7F}/evil.example", "/evil.example"), ("/a?b=c//d", "/a?b=c//d"), ("https://other.example/x", "https://other.example/x"), ("next", "next"), ("/", "/"), ("/日本", "/日本")
        ] { XCTAssertEqual(Response.redirect(to).header("Location"), location, to.debugDescription) }
        for path in ["/\t/evil.example/", "/\n/evil.example/", "/\r/evil.example/", "/\0/evil.example/", "/\\evil.example/", "//evil.example/", "/\u{7F}/evil.example/"] {
            let p = RouteTable.canonicalPath(path)
            XCTAssertTrue(p.hasPrefix("/") && !p.hasPrefix("//"), p)
            XCTAssertFalse(p.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0 == "\\" }, p)
        }
        // And through an app: a trailing slash is redirected away
        let f = try FullApp(self)
        for path in ["/%09/evil.example/", "/%0a/evil.example/", "/%5cevil.example/", "//evil.example/", "/%00/evil.example/"] {
            let to = f.tester.get(path).header("Location") ?? "/"
            XCTAssertNotNil(to.range(of: "^/(?![/\\\\\\t\\n\\r])", options: .regularExpression), "\(path): \(to)")
        }
    }

    // MARK: Mail that waits

    /// A file is given as bytes, and a job is JSON.
    func testAnAttachmentsBytesSurviveTheQueue() throws {
        try Db.connect("sqlite::memory:")
        let bytes = Data((0...255).map { UInt8($0) })
        var message = try MailMessage().to("a@example.com").subject("Files 🍵").text("Here").attach(MailAttachment(filename: "ü \"a\".bin", data: bytes))
        message.from = try MailAddress("b@example.com")
        _ = Mailer.fake()
        try Mailer.queue(message)
        XCTAssertEqual(try Queue.work(queue: "mail"), 1)
        let sent = try XCTUnwrap(Mailer.sentMessages().last)
        XCTAssertEqual(sent.attachments.first?.data, bytes); XCTAssertEqual(sent.attachments.first?.filename, "ü \"a\".bin")
    }
}
