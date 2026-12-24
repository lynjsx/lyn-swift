import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation
@testable import LynSwift

/// An app of our own, as `lyns serve` makes it: its Swift compiled, served over HTTP, and clicked through in Node with
/// the real browser runtime.
final class CompiledAppTests: LynTestCase {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path

    struct Seen { let label: String?; let title: String; let html: String }
    struct Page { let uri: String; let source: String; let seen: [Seen]; let errors: [String]; let said: [String] }

    /// The app, built once for these tests.
    final class Running: @unchecked Sendable {
        let dir: String
        let origin: String
        let app: RunningApp
        var process: Process { app.process }
        init(_ dir: String, _ app: RunningApp) { self.dir = dir; origin = app.origin; self.app = app }
    }
    nonisolated(unsafe) static var app: Result<Running, Error>?

    static func write(_ files: [String: String]) throws -> String {
        let dir = (TestFolders.all as NSString).appendingPathComponent("lyn-app-\(UUID().uuidString)")
        for (path, text) in files {
            let full = (dir as NSString).appendingPathComponent(path)
            try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: full, atomically: true, encoding: .utf8)
        }
        return dir
    }

    private static func start() throws -> Running {
        let dir = try write(TestPages.files)
        let app = try RunningApp(dir, ["--admin"], ["ADMIN_PASSWORD": "sesame"])
        return Running(dir, app)
    }

    private func app() throws -> Running {
        if Self.app == nil {
            Self.app = Result { try Self.start() }
            if case .failure(let e) = Self.app { XCTFail(e.localizedDescription) } // (once)
        }
        do { return try Self.app!.get() } catch { throw XCTSkip("no app") }
    }

    override class func tearDown() {
        if case .success(let r)? = app {
            r.process.terminate()
            try? FileManager.default.removeItem(atPath: r.dir)
        }
        app = nil
        super.tearDown()
    }

    private func request(_ path: String, _ method: String = "GET", _ body: String? = nil, _ headers: [String: String] = [:]) throws -> (status: Int, body: String) {
        var req = URLRequest(url: URL(string: try app().origin + path)!)
        req.httpMethod = method
        req.httpBody = body.map { Data($0.utf8) }
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let out = Locked<(Int, String)>((0, ""))
        let done = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: req) { d, r, _ in
            out.current = ((r as? HTTPURLResponse)?.statusCode ?? 0, d.map { String(decoding: $0, as: UTF8.self) } ?? "")
            done.signal()
        }.resume()
        done.wait()
        return out.current
    }

    private func rpc(_ fn: String, _ args: String) throws -> (status: Int, body: String) {
        try request("/_lyn/rpc", "POST", "{\"fn\":\"\(fn)\",\"args\":\(args)}", ["X-Lyn-Rpc": "1"])
    }

    /// Opens pages and clicks; a step is a selector, or a selector and what to type there.
    private func drive(_ pages: [(uri: String, steps: [String])], _ headers: [String: String] = [:]) throws -> [String: Page] {
        let spec = LynValue.object([
            ("origin", .string(try app().origin)), ("runtime", .string(Self.repo + "/runtime/dist/lyn.js")),
            ("pages", .array(pages.map { p in .object([("uri", .string(p.uri)), ("headers", .object(headers.mapValues { .string($0) })), ("steps", .array(p.steps.map { s in
                let parts = s.components(separatedBy: "=")
                return parts.count == 2 ? .array([.string(parts[0]), .string(parts[1])]) : .string(s)
            }))]) }))
        ])
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["node", Self.repo + "/test/drive.js"]
        let (input, output) = (Pipe(), Pipe())
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        DispatchQueue.global().async {
            input.fileHandleForWriting.write(spec.toJSONData())
            try? input.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        var out: [String: Page] = [:]
        for v in try LynValue.parseJSON(data, maxDepth: 64).arrayValue ?? [] {
            let uri = v["uri"]!.stringValue!
            out[uri] = Page(
                uri: uri, source: v["source"]!.stringValue!,
                seen: v["seen"]!.arrayValue!.map { Seen(label: $0["label"]?.stringValue, title: $0["title"]!.stringValue!, html: $0["html"]!.stringValue!) },
                errors: v["errors"]!.arrayValue!.compactMap(\.stringValue), said: v["said"]!.arrayValue!.compactMap(\.stringValue)
            )
        }
        return out
    }

    func testTextAreasWithAValueKeepIt() throws {
        let source = try request("/filled").body
        XCTAssertTrue(source.contains("<textarea class=\"lines\">\n\nsecond\nthird</textarea>"), "a browser leaves out the first line break")
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["node", Self.repo + "/test/textareas.mjs", try app().origin + "/filled"]
        p.standardOutput = out; p.standardError = out
        try p.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(said, "fine\n")
    }

    /// What a visitor typed or chose before the page's scripts ran stays, in the small DOM and in jsdom.
    func testWhatWasTypedBeforeThePageStarted() throws {
        var page = try request("/typed").body
        XCTAssertTrue(page.contains("<input id=\"keep-text\" value=\"saved\""), page)
        // (its scripts are put into it, instead of their addresses; without those for navigation and hot reload: the small DOM has no address)
        let address = try NSRegularExpression(pattern: "<script[^>]*\\ssrc=\"([^\"]*)\"[^>]*></script>")
        while let m = address.firstMatch(in: page, range: NSRange(page.startIndex..., in: page)), let all = Range(m.range, in: page), let src = Range(m.range(at: 1), in: page) {
            if ["part=nav", "part=hmr"].contains(where: page[src].contains) { page.removeSubrange(all); continue }
            page.replaceSubrange(all, with: "<script>" + (try request(String(page[src]).replacingOccurrences(of: "&amp;", with: "&")).body).replacingOccurrences(of: "</script", with: "<\\/script") + "</script>")
        }
        let file = try app().dir + "/typed.html"
        try page.write(toFile: file, atomically: true, encoding: .utf8)
        for dom in ["fake", "jsdom"] {
            for name in ["inputs", "untouched", "typed", "reported", "chosen", "anotherState", "anotherChoice", "chosenFile", "mixedText"] {
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = ["node", Self.repo + "/test/typed-before.js", file, name, dom]
                p.standardOutput = out; p.standardError = out
                try p.run()
                let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                XCTAssertEqual(said, "\(name): ok\n", dom)
            }
        }
    }

    // MARK: The server runs the app's own code

    func testTheServerRunsTheAppsOwnSwift() throws {
        let pages = try drive([("/own", ["#rpc", "#fetch"])])
        let p = pages["/own"]!
        XCTAssertEqual(p.errors, [])
        XCTAssertTrue(p.source.contains("<h1>mine 42 of 2</h1>"), "a value a component computes")
        XCTAssertEqual(p.seen.map(\.label), ["", "HEARD HEY", "HEARD HEY"])
        XCTAssertTrue(p.seen[2].html.contains("<p id=\"fetched\"><!--pe:t:2-->6") || p.seen[2].html.contains(">6<"), "call() with a function of the app")
        XCTAssertEqual(try rpc("shout", "[\"straße\"]").body, "{\"ok\":true,\"result\":\"HEARD STRASSE\"}")
        // Arguments are the types the function takes, and errors are the function's own
        XCTAssertEqual(try rpc("shout", "[5]").status, 400)
        XCTAssertEqual(try rpc("pick", "[[1,2],9]").body, "{\"ok\":false,\"error\":\"No item 9\"}")
        XCTAssertEqual(try rpc("pick", "[[1,2],9]").status, 404)
        XCTAssertEqual(try rpc("pick", "[[\"a\"]]").status, 400)
        XCTAssertEqual(try rpc("pick", "[[7,8]]").body, "{\"ok\":true,\"result\":{\"id\":7,\"label\":\"#7\",\"half\":3.5}}")
    }

    /// Only the functions that browser code calls are there for POST /_lyn/rpc, whoever asks. The rest answer as a name
    /// that doesn't exist does.
    func testOnlyWhatBrowserCodeCallsCanBeCalled() throws {
        let ann = try cookie("admin"), admin = try console()
        for who in [[:], ann, admin] {
            func ask(_ fn: String, _ args: String = "[]") throws -> (status: Int, body: String) {
                try request("/_lyn/rpc", "POST", "{\"fn\":\"\(fn)\",\"args\":\(args)}", who.merging(["X-Lyn-Rpc": "1"]) { $1 })
            }
            XCTAssertEqual(try ask("shout", "[\"a\"]").body, "{\"ok\":true,\"result\":\"HEARD A\"}", "called by a handler")
            XCTAssertEqual(try ask("fetched", "[2]").body, "{\"ok\":true,\"result\":4}", "called by call()")
            XCTAssertEqual(try ask("people").status, 200, "called by live()")
            // used by nobody, by the server, private, a component, an endpoint, the admin console's
            for fn in ["uncalled", "loadSecret", "item", "hidden", "Own", "Secret", "health", "wipeShop", "admin_wipe", "WIPESHOP", "nothing"] {
                let r = try ask(fn)
                XCTAssertEqual(r.status, 404, fn)
                XCTAssertEqual(r.body, "{\"ok\":false,\"error\":\"Unknown server function '\(fn)'\"}")
            }
            let batch = try request("/_lyn/rpc", "POST", "{\"batch\":[{\"fn\":\"wipeShop\",\"args\":[]},{\"fn\":\"uncalled\",\"args\":[]}]}", who.merging(["X-Lyn-Rpc": "1"]) { $1 })
            XCTAssertEqual(batch.body.components(separatedBy: "Unknown server function").count - 1, 2, batch.body)
        }
        // The console's are the console's, behind its sign-in
        func invoke(_ h: [String: String], _ id: String) throws -> (status: Int, body: String) {
            try request("/_lyn/admin/api/invoke", "POST", "{\"id\":\"\(id)\",\"args\":{}}", h.merging(["X-Lyn-Admin": "1"]) { $1 })
        }
        XCTAssertEqual(try invoke([:], "wipeShop").status, 401)
        XCTAssertEqual(try invoke(ann, "wipeShop").status, 401)
        XCTAssertTrue(try invoke(admin, "wipeShop").body.contains("\"result\":\"wiped\""))
        XCTAssertEqual(try invoke(admin, "uncalled").status, 404)
        XCTAssertEqual(try request("/api/g/auth", "GET", nil, ann).status, 200)
        XCTAssertEqual(try request("/api/g/auth", "GET", nil, admin).status, 401, "who signed in at the console is nobody in the app")
    }

    /// The cookie of who signs in to the app, with a permission.
    private func cookie(_ may: String) throws -> [String: String] { ["Cookie": try setCookie("/signin?may=\(may)", nil, [:])] }
    /// The cookie of who signs in to the admin console.
    private func console() throws -> [String: String] {
        ["Cookie": try setCookie("/_lyn/admin/api/login", "{\"username\":\"admin\",\"password\":\"sesame\"}", ["X-Lyn-Admin": "1", "Content-Type": "application/json"])]
    }
    private func setCookie(_ path: String, _ body: String?, _ headers: [String: String]) throws -> String {
        var req = URLRequest(url: URL(string: try app().origin + path)!)
        req.httpMethod = body == nil ? "GET" : "POST"
        req.httpBody = body.map { Data($0.utf8) }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let out = Locked("")
        let done = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: req) { _, r, _ in
            out.current = ((r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie") ?? "").components(separatedBy: ";")[0]
            done.signal()
        }.resume()
        done.wait()
        return out.current
    }

    func testEndpointsTakeTheirParametersTypes() throws {
        XCTAssertEqual(try request("/api/item/3?times=2").body, "{\"id\":6,\"label\":\"#6\",\"half\":3.0,\"next\":7}")
        XCTAssertEqual(try request("/api/item/3?times=x").status, 400)
        XCTAssertEqual(try request("/api/item/x").status, 404)
    }

    func testRequestsSideBySideKeepToThemselves() throws {
        // Each page has its own title and script, whatever is rendered next to it
        let origin = try app().origin
        let wrong = Locked<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 120) { i in
            let path = i % 2 == 0 ? "slowa" : "slowb"
            let html = (try? String(contentsOf: URL(string: "\(origin)/\(path)")!, encoding: .utf8)) ?? ""
            let (mine, other) = i % 2 == 0 ? ("SlowA", "SlowB") : ("SlowB", "SlowA")
            if !html.contains("<title>\(mine)</title>") || !html.contains("register(\"\(mine)\"") || html.contains(other) { wrong.withLock { $0.append(path) } }
        }
        XCTAssertEqual(wrong.current, [])
    }

    func testABuildsErrorsPointAtTheLynsFile() throws {
        let dir = try Self.write(["lyn.json": "{}", "ui/pages/index.lyns": "import LynSwift\n\n@Route(\"/\")\nfunc Index() -> LynNode {\n    let x: Int = \"no\"\n    return (\n        <main>\n            <p>{x}</p>\n            <p>{missing}</p>\n        </main>\n    )\n}\n"])
        defer { try? FileManager.default.removeItem(atPath: dir) }
        // The app's own build folder, which has the framework compiled already
        let cache = (dir as NSString).appendingPathComponent(".lyn-cache/app")
        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        XCTAssertThrowsError(try RunningApp.build(dir)) { e in
            let errors = (e as? AppBuilder.Failure)?.errors ?? []
            XCTAssertEqual(errors.map(\.line), [5, 9], e.localizedDescription)
            XCTAssertTrue(errors.allSatisfy { $0.file.hasSuffix("ui/pages/index.lyns") })
            XCTAssertTrue(errors.last?.message.contains("cannot find 'missing' in scope") ?? false)
        }
    }

    // MARK: The app's own jobs

    func testTheAppsProgramTellsHowItIsUsed() throws {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: try app().process.executableURL!.path)
        p.arguments = ["--help"]
        p.standardOutput = out
        try p.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if p.isRunning { p.terminate() } } // (it served)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertTrue(text.contains("[--port 8080]") && text.contains("queue:work"), text)
        XCTAssertTrue(try command(["migrate", "--help"]).out.contains("migrate:status"))
        XCTAssertTrue(try command(["migrate:status"]).out.contains("[pending] 001_notes"), "asking for help ran it")
    }

    /// Runs the app's program with a command, and gives what it printed.
    private func command(_ args: [String]) throws -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try app().process.executableURL!.path)
        p.arguments = args + ["--dir", try app().dir]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testMigrationsJobsAndScheduledTasksOfTheApp() throws {
        XCTAssertTrue(try command(["migrate:status"]).out.contains("[pending] 001_notes"))
        XCTAssertTrue(try command(["migrate"]).out.contains("Ran 1 migration(s)"))
        XCTAssertEqual(try command(["migrate"]).out, "Nothing to migrate.\n")
        XCTAssertEqual(try request("/api/notes", "POST", "{\"text\":\"one\"}").status, 200)
        XCTAssertEqual(try request("/api/notes", "POST", "{\"text\":\"two\"}").status, 200)
        XCTAssertEqual(try request("/api/notes").body, "[]", "a worker runs them, not the request")
        XCTAssertTrue(try command(["queue:status"]).out.contains("\"pending\": 2"))
        XCTAssertTrue(try command(["queue:work", "--max-jobs", "1"]).out.contains("Processed 1 job(s)"))
        XCTAssertEqual(try request("/api/notes").body, "[\"HEARD ONE\"]")
        XCTAssertTrue(try command(["schedule:list"]).out.contains("* * * * *  tick"))
        XCTAssertTrue(try command(["schedule:run"]).out.contains("[ran] tick"))
        // As `lyns queue:work` does: the app is built, and the command runs in it
        XCTAssertEqual(CliApplication.run(args: ["lyns", "queue:work", try app().dir, "--queue", "low,default", "--stop-when-empty"]), 0)
        XCTAssertEqual(try request("/api/notes").body, "[\"HEARD ONE\",\"HEARD TICK\",\"HEARD TWO\"]")
        XCTAssertTrue(try command(["migrate:rollback"]).out.contains("Rolled back 1"))
    }

    // MARK: An `if` follows state

    func testEveryFormOfIfFollowsState() throws {
        let pages = try drive(TestPages.conditions.map { ("/\($0.key)", ["#inc", "#inc"]) })
        for (name, c) in TestPages.conditions {
            let p = pages["/\(name)"]!
            XCTAssertEqual(p.errors, [], name)
            XCTAssertEqual(p.seen.map { name == "ttl" || name == "ttlret" ? $0.title : $0.label ?? "nothing" }, c.want, "\(name):\n\(c.body)")
        }
    }

    /// The browser's answer for a state is the server's when it renders that state.
    func testTheBrowserComputesWhatSwiftDoes() throws {
        let last = 3
        let pages = try drive([("/parity", Array(repeating: "#inc", count: last))] + (0...last).map { ("/parity?start=\($0)", []) })
        let clicked = pages["/parity"]!
        XCTAssertEqual(clicked.errors, [])
        for n in 0...last {
            let server = pages["/parity?start=\(n)"]!
            let browser = clicked.seen[n].label!.components(separatedBy: "; ")
            let first = server.seen[0].label!.components(separatedBy: "; ")
            XCTAssertEqual(browser.count, TestPages.expressions.count)
            for (i, e) in TestPages.expressions.enumerated() { XCTAssertEqual(browser[i], first[i], "\(e) for n = \(n)") }
        }
    }

    /// As `LynValue` does on the server: null becomes an object, and what is no object stays as it was, with a line that says so.
    func testAKeyForAJSONValueThatIsNoObject() throws {
        let p = try drive([("/shapes", ["#set", "#drop"])])["/shapes"]!
        XCTAssertEqual(p.seen.map { $0.label ?? "none" }, [
            #"["x"] ab 5  {"a":1,"b":2} still null"#, #"["x"] ab 5 {"k":"v"} {"a":1,"b":2,"k":"v"} still null"#, #"["x"] ab 5 {"k":"v"} {"b":2,"k":"v"} still null"#
        ])
        XCTAssertEqual(p.errors, [])
        XCTAssertEqual(p.said, Array(repeating: #"LynValue: this isn't an object, so "k" isn't set"#, count: 6))
    }

    func testComponentsListsAndFormsInTheBrowser() throws {
        let p = try drive([("/parts", ["#add", "#draft=bee", "#go", "#x1", "#open", "#count", "#add", "#open"])])["/parts"]!
        XCTAssertEqual(p.errors, [])
        func text(_ i: Int, _ id: String) -> String {
            let html = p.seen[i].html
            guard let r = html.range(of: "id=\"\(id)\"[^>]*>", options: .regularExpression) else { return "none" }
            let rest = html[r.upperBound...]
            let end = rest.range(of: "</section>")?.lowerBound ?? rest.endIndex
            return rest[..<end].replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        }
        XCTAssertEqual(text(0, "list"), "1. ax")
        XCTAssertEqual(text(1, "total"), "tea 1")
        XCTAssertEqual(text(3, "list"), "1. ax2. BEEx")
        XCTAssertEqual(text(4, "list"), "1. ax", "the second one's own button")
        XCTAssertEqual(text(5, "panel"), "count 2/4b1")
        XCTAssertEqual(text(6, "panel"), "count 3/6b1", "state of its own")
        XCTAssertEqual(text(7, "panel"), "count 3/6b2", "kept when its neighbour changes")
        XCTAssertEqual(text(8, "panel"), "none")
    }

    // MARK: What a visitor isn't shown

    func testWhatAVisitorIsNotShownIsNotInThePage() throws {
        let names = TestPages.secrets.map(\.key)
        let steps = ["#b", "#inc", "#b", "#inc"]
        let pages = try drive(names.flatMap { [("/\($0)", steps), ("/\($0)?admin=true", steps)] })
        for (name, c) in TestPages.secrets {
            let guest = pages["/\(name)"]!
            let admin = pages["/\(name)?admin=true"]!
            let code = "\(name):\n\(c)"
            XCTAssertFalse(guest.source.contains(TestPages.secret), "a guest's page has the secret: " + code)
            XCTAssertFalse(guest.seen.contains { $0.html.contains(TestPages.secret) || $0.title.contains(TestPages.secret) }, "a guest is shown the secret: " + code)
            XCTAssertTrue(guest.seen[0].html.contains("data-pe-id"), "no island: " + code)
            let last = admin.seen.last!
            XCTAssertTrue(last.html.contains(TestPages.secret) || last.title.contains(TestPages.secret), "an admin never sees it: " + code)
            let body = admin.seen[0].html.replacingOccurrences(of: "<script[^>]*>.*?</script>", with: "", options: .regularExpression)
            XCTAssertFalse(body.contains(TestPages.secret), "an admin sees it before the state says so: " + code)
            XCTAssertEqual(guest.errors + admin.errors, [], code)
        }
    }

    func testOfARowOnlyTheFieldsThePageReadsAreSent() throws {
        let names = ["direct", "local", "nested", "cond", "first", "stated", "lived", "child", "dict", "dictlocal", "value"]
        let pages = try drive(names.map { ("/rows/\($0)", ["#inc"]) } + [("/rows/cond?admin=true", ["#inc"])])
        for n in names {
            let p = pages["/rows/\(n)"]!
            XCTAssertEqual(p.errors, [], n)
            XCTAssertEqual(p.seen.map(\.label), ["Ann 0", "Ann 1"], n)
            XCTAssertFalse(p.source.contains(TestPages.hash), "\(n): the page has a field it doesn't show")
        }
        XCTAssertEqual(pages["/rows/cond?admin=true"]!.seen.map(\.label), ["Ann 0" + TestPages.hash, "Ann 1" + TestPages.hash])
    }

    // MARK: Guards

    func testEveryGuardRuns() throws {
        let ann = try cookie("nothing"), seer = try cookie("p.see"), team = ["X-Team": "1"]
        func through(_ name: String, _ headers: [String: String]) throws -> [Bool] {
            [
                try request("/g/\(name)", "GET", nil, headers).body.contains("through"),
                try request("/api/g/\(name)", "GET", nil, headers).body.contains("through"),
                try request("/_lyn/rpc", "POST", "{\"fn\":\"call_\(name)\",\"args\":[]}", headers.merging(["X-Lyn-Rpc": "1"]) { $1 }).body.contains("through")
            ]
        }
        let no = [false, false, false], yes = [true, true, true]
        XCTAssertEqual(try through("auth", [:]), no)
        XCTAssertEqual(try through("auth", ann), yes)
        XCTAssertEqual(try through("perm", ann), no)
        XCTAssertEqual(try through("perm", seer), yes)
        XCTAssertEqual(try through("team", [:]), no)
        XCTAssertEqual(try through("team", team), yes)
        XCTAssertEqual([try through("rate", [:]), try through("rate", [:]), try through("rate", [:])], [yes, yes, no])
        // A layout's guard is its pages'
        XCTAssertFalse(try request("/staff").body.contains("staff only"))
        XCTAssertTrue(try request("/staff", "GET", nil, ann).body.contains("staff only"))
        // A component's hides it
        func parts(_ h: [String: String]) throws -> [Bool] { let b = try request("/g/parts", "GET", nil, h).body; return ["here", "member", "see part"].map(b.contains) }
        XCTAssertEqual(try parts([:]), [true, false, false])
        XCTAssertEqual(try parts(ann), [true, true, false])
        XCTAssertEqual(try parts(seer), [true, true, true])
        // In markup the browser renders too
        XCTAssertEqual(try drive([("/g/later", ["#inc"])])["/g/later"]!.seen.map(\.label), ["", ""])
        XCTAssertEqual(try drive([("/g/later", ["#inc"])], seer)["/g/later"]!.seen.map(\.label), ["", "see part"])
        // The console lists the permissions the code names
        XCTAssertTrue(try request("/_lyn/admin/api/rbac", "GET", nil, try console().merging(["X-Lyn-Admin": "1"]) { $1 }).body.contains("p.see"))
        // live() loads what its function guards
        XCTAssertFalse(try request("/g/live").body.contains("ann 100"))
        XCTAssertTrue(try request("/g/live", "GET", nil, ann).body.contains("ann 100"))
    }

    func testALinkFromAStaticPageToAnInteractiveOneAndTextAfterAValue() throws {
        let pages = try drive([("/home", ["#link", "#inc", "#inc"]), ("/counted", ["#inc", "#inc"])])
        XCTAssertFalse(pages["/home"]!.source.contains("data-lyn-components"), "the first page has no code of its own")
        XCTAssertEqual(pages["/home"]!.errors, [])
        XCTAssertEqual(pages["/home"]!.seen.map(\.label), [nil, "0 items", "1 items", "2 items"])
        XCTAssertEqual(pages["/counted"]!.seen.map(\.label), ["0 items", "1 items", "2 items"])
        XCTAssertTrue(pages["/counted"]!.seen[1].html.contains("1 of them</b>"))
        XCTAssertTrue(pages["/counted"]!.seen[2].html.contains("2 of them, many</b>"))
    }

    /// What the page still gets, as the docs say.
    func testTheTextOfEveryBranchIsInThePagesCode() throws {
        let source = try request("/whole").body
        XCTAssertTrue(source.contains("a branch's own text"), "the text of every branch is in the page's code")
    }

    /// A component's guard holds for what stands inside its tag too: nothing of it is in the page, the data neither.
    func testAGuardedComponentsChildrenStayOnTheServer() throws {
        let nobody = AppTester(origin: try app().origin), ann = AppTester(origin: try app().origin)
        let refused = try nobody.get("/g/frames").assertOk().body
        XCTAssertFalse(refused.contains(TestPages.secret), refused)
        XCTAssertFalse(refused.replacingOccurrences(of: "(?s)<script.*?</script>", with: "", options: .regularExpression).contains("of those who may"))
        try nobody.browser("/g/frames").click("#inc").assertSee("1").assertNoErrors().run(repoRoot: RunningApp.repo)
        try ann.get("/signin?may=p.see").assertOk()
        XCTAssertEqual(try ann.get("/g/frames").assertOk().body.components(separatedBy: "<u>" + TestPages.secret).count - 1, 3)
        try ann.browser("/g/frames").click("#inc").click("#inc").assertSee("2: \(TestPages.secret)2").assertNoErrors().run(repoRoot: RunningApp.repo)
    }
}
