import XCTest
@testable import LynSwift

/// The pages of Studio and the Admin Console with what this port really answers, for an app with something in every section
/// and for one with nothing. The scripts in test/pages are lyn-php's (its tests/js), unchanged: smoke.js opens every view;
/// pages.js, access.js and activity.js use them as a person does, in the small DOM of dom.js. The cases of activity.js run
/// once more in jsdom, which reads and writes HTML as a browser does (`npm ci --ignore-scripts`; CI has it).
final class SharedPagesUseTests: ServerTestCase {
    private static let commit = String(repeating: "a1b2c3d4", count: 5), badge = "components/Feedback/StatusBadge"
    private static let scripts = RunningApp.repo + "/test/pages", pages = RunningApp.repo + "/Sources/LynSwift/Resources/ui"

    override func setUp() { super.setUp(); Cache.reset(); RemoteRegistry.reset() }
    override func tearDown() { Cache.reset(); RemoteRegistry.reset(); ActivityStore.keepIn(nil); super.tearDown() }

    private func node(_ arguments: [String], dom: String? = nil) throws -> (status: Int32, output: String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["node", Self.scripts + "/" + arguments[0]] + arguments.dropFirst()
        if let dom { p.environment = ProcessInfo.processInfo.environment.merging(["LYN_TEST_DOM": dom]) { $1 } }
        p.standardOutput = out; p.standardError = out
        try p.run()
        let text = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: text, as: UTF8.self))
    }

    private func write(_ answers: LynValue, _ name: String) throws -> String {
        let file = try folder() + "/" + name
        try answers.toJSONData().write(to: URL(fileURLWithPath: file))
        return file
    }

    private func smoke(_ answers: LynValue, _ name: String, atLeast: Int) throws {
        let r = try node(["smoke.js", try write(answers, name), Self.pages])
        XCTAssertEqual(r.status, 0, "\(name): \(r.output)"); XCTAssertTrue(r.output.contains(" views, nothing wrong"), r.output)
        XCTAssertGreaterThanOrEqual(Int(r.output.prefix { $0.isNumber }) ?? 0, atLeast, r.output)
    }

    /// The names of a script's cases, so that none is left out.
    private func cases(_ script: String) throws -> [String] {
        let text = try String(contentsOfFile: Self.scripts + "/" + script, encoding: .utf8)
        let names = text.matches(of: #/(?m)^ {2,4}async (\w+)\(\) \{$/#).map { String($0.output.1) }
        XCTAssertGreaterThan(names.count, 10, script)
        return names
    }

    private func use(_ answers: String, _ names: [String], dom: String? = nil) throws {
        let r = try node(["pages.js", Self.pages, answers] + (dom == nil ? [] : ["activity"]), dom: dom)
        var seen: Set<String> = [], wrong: [String] = []
        for line in r.output.split(separator: "\n") {
            guard let one = try? LynValue.parseJSON(String(line)), let name = one["name"]?.stringValue else { return XCTFail("pages.js: \(r.output.prefix(3000))") }
            seen.insert(name)
            if one["ok"] != true { wrong.append("\(name): \(one["message"]?.stringValue ?? "?")") }
        }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
        XCTAssertEqual(seen.sorted(), Set(names).sorted(), "every case ran")
    }

    // MARK: Nothing

    private func ask(_ t: AppTester, _ side: String, _ action: String, _ body: LynValue? = nil) throws -> LynValue {
        let h = [side == "studio" ? Studio.headerName : AdminPanel.headerName: "1", "Sec-Fetch-Site": "same-origin", "Content-Type": "application/json"]
        let r = body.map { t.post("/_lyn/\(side)/api/\(action)", body: $0.toJSONString(), headers: h) } ?? t.get("/_lyn/\(side)/api/\(action)", headers: h)
        XCTAssertEqual(r.status, 200, "\(action): \(r.body.prefix(500))")
        return try r.json()
    }

    private func answersOfNothing(_ database: String?) throws -> LynValue {
        tearDown(); setUp()
        let project = LynProject(rootDir: try folder(["lyn.json": #"{ "name": "Empty", "sources": { "ui": "" } }"#]))
        try project.refresh(force: true)
        if let database { try Db.connect("sqlite:" + database, wal: false) }
        Outbound.mock { _, url, _, _ in url.hasSuffix("/registry.json") ? .init(status: 200, body: Data(#"{"components":[]}"#.utf8)) : Self.gitHub(url) }
        let app = LynApp(project: project), t = AppTester(app)
        try app.enableStudio(); try app.enableAdmin()
        var studio = OrderedMap(), admin = OrderedMap()
        for a in ["overview", "routes", "graph", "services", "middlewares", "impersonation", "db/connections", "db/tables", "migrations", "queue", "live", "schedules", "mail", "cache", "profiler", "ui/catalog",
                  "ui/remote?repo=lynjsx/swift-components&branch=main", "diagnostics"] { studio[a] = try ask(t, "studio", a) }
        for a in ["schema", "docs", "rbac"] { admin[a] = try ask(t, "admin", a) }
        return ["studio": .object(studio), "admin": .object(admin)]
    }

    func testAnAppWithNothing() throws {
        try smoke(answersOfNothing(nil), "nothing.json", atLeast: 18)
        let empty = try folder() + "/empty.sqlite"
        FileManager.default.createFile(atPath: empty, contents: Data())
        try smoke(answersOfNothing(empty), "empty.json", atLeast: 18)
        Db.reset()
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: empty)).count, 0, "reading everything wrote nothing to the database")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: (empty as NSString).deletingLastPathComponent).sorted(), ["empty.sqlite", "keep"], "nor beside it")
    }

    // MARK: Everything

    private static func gitHub(_ url: String) -> Outbound.HTTPResult {
        func ok(_ text: String) -> Outbound.HTTPResult { .init(status: 200, headers: [:], body: Data(text.utf8)) }
        if url.hasPrefix("https://api.github.com/repos/") { return ok("{\"sha\": \"\(commit)\"}") }
        for (end, body) in [
            ("/registry.json", """
            {"components": [{"name": "StatusBadge", "version": "1.1.0", "category": "Feedback", "author": "Jane Dev", "website": "https://janedev.example", "contributedAt": "2026-12-10", "description": "A small pill", "tags": ["badge", "status"],
              "file": "\(badge)/component/StatusBadge.lyns", "demo": "\(badge)/demo/Demo.lyns", "docs": "\(badge)/docs/README.md", "faq": "\(badge)/faq/FAQ.md", "image": "\(badge)/preview.png"}]}
            """),
            ("/component/StatusBadge.lyns", "func StatusBadge(label: String) -> LynNode { return (<span>{label}</span>) }\n"),
            ("/demo/Demo.lyns", "// (the cases look for this: function Demo)\nfunc Demo() -> LynNode { return (<StatusBadge label=\"Online\" />) }\n"),
            ("/docs/README.md", "# StatusBadge\n\nA **pill**.\n"), ("/faq/FAQ.md", "## Why?\n\nBecause.\n")
        ] where url.hasSuffix(end) { return ok(body) }
        return .init(status: 404, headers: [:], body: Data("404: Not Found".utf8))
    }

    private struct Down: MailTransportProtocol {
        func send(_ message: MailMessage, defaultFrom: MailAddress?) throws { throw LynFrameworkError("smtp://app:S3cr/et@1@mail.example.com doesn't answer") }
    }

    private func shop() throws -> (app: LynApp, dir: String) {
        let dir = try URL(fileURLWithPath: folder([
            "lyn.json": #"{ "name": "Shop", "sources": { "ui": "Shop.Ui" }, "navigation": "mpa" }"#,
            ".env": "APP_NAME=Shop\nAPP_SECRET=0123456789abcdef0123456789abcdef\n",
            "ui/pages/layout.lyns": "func Layout(children: LynNode) -> LynNode {\n    var cart: [String] = context(\"cart\", [])\n    return (<main><span>{cart.count}</span>{children}</main>)\n}\n",
            "ui/pages/index.lyns": "func Index() -> LynNode {\n    var cart: [String] = context(\"cart\", [])\n    return (<section><b>{cart.count}</b><Card title=\"Cart\" count={2}><Add /></Card></section>)\n}\n",
            "ui/components/Card.lyns": """
            func Card(title: String, count: Int? = 0, children: LynNode) throws -> LynNode {
                let locale = try Context.get("locale")
                return (<div lang={locale.stringValue ?? ""} permission="cards.view"><h2>{title}</h2>{children}</div>)
            }
            func Add() -> LynNode { return (<button onClick={() => save_card("x")}>Add</button>) }
            @Auth("admin")
            @Admin(group: "Cards", type: .action, title: "Save a card", confirm: "Sure?", danger: true)
            func save_card(title: String, copies: Int = 1) -> String { return String(repeating: title, count: copies) }
            """,
            "ui/api/cards.lyns": """
            @Route("GET", "/api/cards")
            func cards(status: String = "open", page: Int = 1) -> [String: LynValue] { return [:] }

            @Admin(group: "Cards", type: .import, title: "Import cards", columns: ["title", "n"])
            @Route("POST", "/api/cards/import")
            func import_cards(file: UploadedFile, dryRun: Bool = false) -> [String: LynValue] { return ["imported": 0] }

            @Admin(group: "Reports", type: .stats, title: "Numbers", icon: "chart", groupOrder: 3)
            func card_numbers() -> [String: LynValue] { return ["cards": 2, "open": true] }
            """,
            "database/migrations/001_create_notes.sql": "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);\n-- down\nDROP TABLE notes;\n"
        ])).resolvingSymlinksInPath().path
        Env.load(dir + "/.env")
        try Db.connect("sqlite::memory:")
        try Db.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT, password TEXT)")
        for (i, (name, role)) in [("Ada", "admin"), ("Bob", "editor"), ("Cy", "viewer")].enumerated() {
            try Db.table("users").insert(["id": .int(Int64(i + 1)), "name": .string(name), "email": .string(name.lowercased() + "@example.com"), "role": .string(role), "password": "x"])
        }
        try Mesh.register(name: "billing", urls: ["http://127.0.0.1:9/rpc"], prefixes: ["billing_"])
        Context.define("locale") { "en" }
        Auth.defineGate("admin") { user, _ in user["role"] == "admin" }
        Admin.group("Cards", icon: "tasks", order: 1, description: "Every card")
        Admin.register("rebuild", group: "Maintenance", title: "Rebuild the index") { _, _ in ["ok": true] }
        Admin.registerEndpoint(
            id: "endpoint:GET:/api/cards", method: "get", path: "/api/cards", fn: "cards", spec: AdminSpec(group: "Cards", type: .table, title: "All cards", columns: ["title", "n"]),
            params: [RpcParamSpec("status", type: .string, defaultValue: "open"), RpcParamSpec("page", type: .int, defaultValue: 1)],
            fields: [AdminFieldSpec(name: "status", label: "Status", input: "select", options: ["open", "done"], placeholder: "any", help: "Which ones")]
        )
        Cache.put("cards.all", [1, 2], ttlSeconds: 60); Cache.put("cards.kept", [1])

        let project = LynProject(rootDir: dir)
        try project.refresh(force: true)
        let app = LynApp(project: project)
        app.use(SecurityHeaders())
        try app.enableStudio(); try app.enableAdmin()
        ServerRegistry.register(ServerRegistry.Entry(name: "save_card", params: [RpcParamSpec("title", type: .string), RpcParamSpec("copies", type: .int, defaultValue: 1)], attributes: HandlerAttributes(authRequired: true, authAbility: "admin"), sourceFile: dir + "/ui/components/Card.lyns", exposed: true) { a, _ in a[0] })
        ServerRegistry.register(ServerRegistry.Entry(name: "card_numbers", sourceFile: dir + "/ui/api/cards.lyns") { _, _ in ["cards": 2, "open": true] })
        app.routes.addEndpoint(EndpointRoute(pattern: "/api/cards", name: "cards", params: [RpcParamSpec("status", type: .string, defaultValue: "open"), RpcParamSpec("page", type: .int, defaultValue: 1)]) { _, _ in Response.json([:]) })
        app.routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/api/cards/import", name: "import_cards", params: [RpcParamSpec("dryRun", type: .bool, defaultValue: false)]) { _, _ in Response.json(["imported": 0]) })
        ComponentRegistry.register(ComponentRegistry.Entry(name: "Index", renderer: { _, _ in "<p>Home</p>" }))
        ComponentRegistry.register(ComponentRegistry.Entry(name: "Layout", renderer: { p, _ in p["children"]?.coercedString ?? "" }))

        // A job that waits, one that failed, one that says how far it is
        Queue.register("fails") { _, _ in throw LynFrameworkError("No paper") }
        Queue.register("counts") { _, job in job.progress(50, message: "Half") }
        try Queue.dispatch("fails", payload: ["n": 1], maxAttempts: 1); try Queue.dispatch("counts", payload: ["n": 2])
        try Queue.work()
        try Queue.dispatch("waits", payload: ["n": 3], delaySeconds: 3600)

        _ = try Permissions.save("cards.print", label: "Print cards", category: "Cards", description: "On paper")
        let role = try Permissions.createRole(name: "Editors", description: "Who edit", permissions: ["cards.view", "cards.print"])
        try Db.execute("DELETE FROM _lyn_live_events") // (the app's own only: a job tells how far it is, too)
        try Permissions.createUserGroup(name: "Desk", description: "The desk", roleIds: [role.id], memberIds: ["2"])

        // Events, tasks that ran, failed and can't run, and mail of every kind
        Live.channel("orders") { _, _ in true }; Live.channel("orders:{id}") { _, _ in true }
        Live.publish(channel: "orders", payload: ["id": 1, "note": "</script>"]); Live.publish(channel: "job:17", event: "finished", payload: .null)
        ActivityStore(cacheDir: project.cacheDir).renew()
        ActivityStore.keepIn(project.cacheDir)
        Schedule.call("clean-up", expression: "0 3 * * *", description: "Old <files> go") {}.timezone("Asia/Tokyo")
        Schedule.call("report", expression: "0 0 31 2 *") { throw LynFrameworkError("No space left") }
        Schedule.call("odd", expression: "not a cron") {}
        for task in Schedule.list().prefix(2) { _ = Schedule.runNow(task) }
        try Mailer.defaultFrom("shop@example.com", name: "Shop")
        Mailer.use(ArrayMailTransport())
        try Mailer.send(MailMessage().to("ann@example.com", name: "Ann").to("bob@example.com").cc("cy@example.com").bcc("di@example.com").replyTo("desk@example.com", name: "Desk").subject("Your order").text("It is on its way")
            .html("<h1>Hello</h1><p><a href=\"https://shop.example/reset?token=abc\">Choose a new password</a></p>").header("X-Order", "7").attach(MailAttachment(filename: "invoice.pdf", mimeType: "application/pdf", data: Data("%PDF-1.7 secret content".utf8))))
        Mailer.use(Down())
        XCTAssertThrowsError(try Mailer.send(MailMessage().from("shop@example.com").to("eve@example.com").subject("").text("Hi")))
        Outbound.mock { _, url, _, _ in Self.gitHub(url) }

        // Requests for the profiler: a page, a server function and one that is refused
        let t = AppTester(app)
        _ = t.get("/?q=1", headers: ["Accept": "text/html"]); _ = t.rpc("save_card", args: ["x"], headers: ["Sec-Fetch-Site": "same-origin"]); _ = t.get("/api/cards")
        return (app, dir)
    }

    private func answers() throws -> LynValue {
        let (app, dir) = try shop(), t = AppTester(app)
        var studio = OrderedMap(), admin = OrderedMap()
        for a in ["overview", "routes", "services", "middlewares", "impersonation", "db/connections", "db/tables", "db/rows?table=users&page=1", "migrations", "queue", "live", "schedules", "mail", "cache", "ui/catalog",
                  "ui/remote?repo=lynjsx/php-components&branch=main"] { studio[a] = try ask(t, "studio", a) }
        for m in studio["mail"]?["messages"]?.arrayValue ?? [] { let a = "mail/message?id=\(m["id"]!.stringValue!)"; studio[a] = try ask(t, "studio", a) }
        // With a file that doesn't compile and one that uses a component there isn't
        let broken = dir + "/ui/components/Broken.lyns", lost = dir + "/ui/components/Lost.lyns"
        try "func Broken() -> LynNode { return (<div>) }\n".write(toFile: broken, atomically: true, encoding: .utf8)
        try "func Lost() -> LynNode { return (<Missing title=\"x\" />) }\n".write(toFile: lost, atomically: true, encoding: .utf8)
        for a in ["graph", "diagnostics"] { studio[a] = try ask(t, "studio", a) }
        for file in [broken, lost] { try FileManager.default.removeItem(atPath: file) }
        for file in ["component/StatusBadge.lyns", "demo/Demo.lyns", "docs/README.md", "faq/FAQ.md"] {
            let a = "ui/remote/preview?file=\(Self.badge)/\(file)&repo=lynjsx/php-components&branch=\(Self.commit)"
            studio[a] = try ask(t, "studio", a)
        }
        studio["profiler"] = try ask(t, "studio", "profiler") // (before the console's: they are requests too)
        admin["dev-login"] = try ask(t, "admin", "dev-login", ["id": "1"])
        for a in ["schema", "docs", "rbac", "rbac/inspect?userId=2&check=cards.view"] { admin[a] = try ask(t, "admin", a) }
        return ["studio": .object(studio), "admin": .object(admin)]
    }

    /// The cases look for lyn-php's words; each port has its own for what is wrong with a file or a task's time, and here
    /// every transport has a name.
    private func inPhpsWords(_ full: LynValue) throws -> LynValue {
        var text = full.toJSONString()
        for (ours, theirs) in [("Invalid 5-field cron expression", "Invalid cron expression:"), ("Unclosed JSX element; expected </div>", "<div> is never closed"), ("\"transport\":\"Down\"", "\"transport\":\"custom\"")] {
            XCTAssertTrue(text.contains(ours), ours)
            text = text.replacingOccurrences(of: ours, with: theirs)
        }
        return try LynValue.parseJSON(text)
    }

    func testAnAppWithSomethingEverywhere() throws {
        let full = try answers()
        try smoke(full, "answers.json", atLeast: 60)
        XCTAssertFalse(full.toJSONString().contains("S3cr"), "no answer has the password")
        let file = try write(try inPhpsWords(full), "answers.json"), activity = try cases("activity.js")
        try use(file, activity + cases("pages.js") + cases("access.js"))
        if FileManager.default.fileExists(atPath: RunningApp.repo + "/node_modules/jsdom") { try use(file, activity, dom: "./jsdom.js") } else {
            XCTAssertNil(ProcessInfo.processInfo.environment["CI"], "CI has jsdom (npm ci --ignore-scripts)")
            print("without jsdom: npm ci --ignore-scripts")
        }
        // It does find what is wrong
        guard case .object(var all) = full, case .object(var studio)? = all["studio"] else { return XCTFail() }
        studio["mail"] = nil
        all["studio"] = .object(studio)
        let r = try node(["smoke.js", try write(.object(all), "broken.json"), Self.pages])
        XCTAssertEqual(r.status, 1); XCTAssertTrue(r.output.contains("studio activity/mail: there is no answer for mail"), r.output)
    }
}
