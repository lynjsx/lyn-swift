import XCTest
@testable import LynSwift

/// The pages of Studio and the Admin Console are lyn-php's files, byte for byte, with only their placeholders filled in;
/// and they work with this port: test/shared-pages.mjs opens every view and uses it.
final class SharedPagesTests: ServerTestCase {
    override func setUp() { super.setUp(); Cache.reset(); RemoteRegistry.reset() }
    override func tearDown() { Cache.reset(); RemoteRegistry.reset(); super.tearDown() }

    /// lyn-php's src/Dev/ui at 526536b: the one place with their hashes. (test/fake-dom.js and test/pages are its test files of that commit.)
    private static let files = [
        "studio.html": "1af507295f019ce5d2013dccbcea52c4df0565350ab44c1b7bfd67b395355c7c",
        "studio-graph.js": "7fa92d536a4584e9d39c6a51505d993c2cf44e47338fc7f1133c532c4e035125",
        "admin.html": "f9b534977f4673dbffa9e72bfd425f4fba7b3fb0e84acf7d586c30bf368269ec",
        "admin-login.html": "5220f7b6c6574481085bf999c6433bf12d7172de22af5c00d9eecd8f4c4ddc14",
        "admin-forbidden.html": "0bed1b8ecdfe8ff33415ce8d042afc007ca486075eadeed1a5bd02b8ab32e16a"
    ]
    private static let placeholder = "__(STUDIO_GRAPH_JS|BASE_JSON|ADMIN_TITLE|ADMIN_PREFIX|LOGIN_JSON|REASON)__"

    private func html(_ t: AppTester, _ path: String) -> String { t.get(path, headers: ["Accept": "text/html"]).body }

    func testTheFilesAreLynPhps() throws {
        for (name, hash) in Self.files { XCTAssertEqual(LynCrypto.sha256Hex(SharedPages.file(name)), hash, name) }
        let folder = RunningApp.repo + "/Sources/LynSwift/Resources/ui"
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder).filter { !$0.hasPrefix(".") }.sorted(), (Self.files.keys + ["admin-docs.json"]).sorted())
        for name in Self.files.keys { XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: "\(folder)/\(name)")), Data(SharedPages.file(name).utf8), "\(name) in the bundle") }
    }

    /// The text between the placeholders is there, in its order, with nothing in between but what fills them.
    private func fillings(_ served: String, _ name: String, line: UInt = #line) throws -> Set<String> {
        let parts = try SharedPages.file(name).split(separator: Regex(Self.placeholder), omittingEmptySubsequences: false).map(String.init)
        XCTAssertGreaterThan(parts.count, 1, name, line: line)
        var rest = served[...], values = Set<String>()
        for (i, part) in parts.enumerated() {
            let at = try XCTUnwrap(i == parts.count - 1 ? rest.range(of: part, options: [.backwards, .literal]) : rest.range(of: part, options: .literal), "\(name): part \(i)", line: line)
            if i == 0 { XCTAssertEqual(at.lowerBound, rest.startIndex, line: line) } else { values.insert(String(rest[..<at.lowerBound])) }
            rest = rest[at.upperBound...]
        }
        XCTAssertEqual(rest, "", line: line)
        return values
    }

    func testWhatIsServedIsTheFileApartFromItsPlaceholders() throws {
        let f = try FullApp(self), t = f.tester
        XCTAssertEqual(try fillings(html(t, "/_lyn/studio"), "studio.html"), [SharedPages.file("studio-graph.js")])
        XCTAssertEqual(try fillings(html(t, "/_lyn/admin"), "admin.html"), ["\"/_lyn/admin\"", "Contract Admin", "/_lyn/admin"])
        let login = try fillings(html(t, "/_lyn/admin/login"), "admin-login.html")
        XCTAssertTrue(login.contains { (try? LynValue.parseJSON(Data($0.utf8))) == ["studioUrl": "/_lyn/studio", "devAccounts": []] }, "\(login)")
        try f.app.enableAdmin(AdminPanelConfig(guard: { _ in false }))
        XCTAssertTrue(try fillings(html(t, "/_lyn/admin"), "admin-forbidden.html").contains("Contract Admin"))
    }

    /// A value with a placeholder's name in it, or the end of a script, is only text.
    func testAValueIsOnlyText() throws {
        let f = try FullApp(self)
        let title = "__LOGIN_JSON__ __BASE_JSON__ </script><script>alert(1)</script> $& \\1 \"é🍵"
        try f.app.enableAdmin(AdminPanelConfig(title: title))
        for path in ["/_lyn/admin", "/_lyn/admin/login"] {
            XCTAssertTrue(html(f.tester, path).contains("__LOGIN_JSON__ __BASE_JSON__ &lt;/script&gt;&lt;script&gt;alert(1)&lt;/script&gt; $&amp; \\1 &quot;é🍵"), path)
        }
        XCTAssertEqual(SharedPages.fill("a__X____Y___", ["__X__": "__Y__", "__Y__": "2"]), "a__Y__2_")
        let accounts = SharedPages.signIn(prefix: "/a", title: "T", login: ["devAccounts": [["name": "</script><!--"]]])
        XCTAssertFalse(accounts.contains("</script><!--"))
        XCTAssertTrue(accounts.lowercased().contains(#""name":"\u003c/script\u003e\u003c!--""#) || accounts.lowercased().contains(#""name":"\u003c\/script\u003e\u003c!--""#))
    }

    private func node(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["node"] + arguments
        p.standardOutput = out; p.standardError = out
        try p.run()
        let text = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: text, as: UTF8.self))
    }

    func testTheScriptsAreOnesAsTheyAreServed() throws {
        let f = try FullApp(self)
        try Migrator.migrate(directory: f.dir + "/database/migrations")
        try FullApp.fill()
        var pages = [html(f.tester, "/_lyn/studio"), html(f.tester, "/_lyn/admin")]
        try f.app.enableAdmin(AdminPanelConfig(guard: { _ in true }))
        pages.append(html(f.tester, "/_lyn/admin"))
        var n = 0
        for page in pages {
            for m in page.matches(of: try Regex("(?s)<script>(.*?)</script>", as: (Substring, Substring).self)) {
                n += 1
                try String(m.1).write(toFile: "\(f.dir)/\(n).js", atomically: true, encoding: .utf8)
                let r = try node(["--check", "\(f.dir)/\(n).js"])
                XCTAssertEqual(r.status, 0, r.output)
            }
        }
        XCTAssertGreaterThanOrEqual(n, 3)
    }

    func testEveryViewOpensAndWhatIsClickedIsDone() throws {
        FullApp.gitHub()
        let f = try FullApp(self)
        try "func Broken() -> LynNode { return (<p>{</p>) }\n".write(toFile: f.dir + "/ui/components/broken.lyns", atomically: true, encoding: .utf8)
        try Migrator.migrate(directory: f.dir + "/database/migrations")
        try FullApp.fill()
        try Db.table("notes").insert(["title": "</script><script>alert(1)</script> 🍵"])
        try Mesh.register(name: "billing", urls: ["http://127.0.0.1:9/_lyn/rpc"], prefixes: ["billing_"])
        Queue.register("broken") { _, _ in throw LynFrameworkError("No paper") }
        try Queue.dispatch("broken", maxAttempts: 1)
        try f.studio("queue/work", [:])
        Cache.put("cards.kept", ["a": 1], ttlSeconds: 600)
        Cache.put("forever", "x")
        Live.channel("orders:{id}") { _, _ in true }
        Schedule.call("sums", expression: "@daily") { _ = try Db.query("SELECT COUNT(*) FROM users") }
        Schedule.call("stuck") { throw LynFrameworkError("No paper left") }
        ActivityStore.keepIn(f.app.project!.cacheDir); try f.studio("overview")
        Mailer.use(ArrayMailTransport())
        try Mailer.send(MailMessage().from("shop@example.com").to("ann@example.com").subject("Your order").text("It is on its way"))
        for path in ["/api/boom", "/api/notes/1?token=abc"] { _ = f.tester.get(path) }

        let server = try f.app.serve(host: "127.0.0.1", port: 0, blocking: false)
        defer { server.stop() }
        let r = try node([RunningApp.repo + "/test/shared-pages.mjs", "http://127.0.0.1:\(server.boundPort)"])
        XCTAssertEqual(r.status, 0, r.output)
        XCTAssertTrue(r.output.contains("views opened, no errors"), r.output)
    }
}
