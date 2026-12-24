import XCTest
@testable import LynSwift

/// The way from `lyns new` to an app that people sign in to, as somebody goes it who has only what the commands print.
final class FirstInstallTests: ServerTestCase {
    private let fm = FileManager.default
    private func read(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }
    private func said(_ body: () throws -> Void) -> String { do { try body(); return "fine" } catch { return error.localizedDescription } }
    private func names(_ dir: String) throws -> [String] { try fm.contentsOfDirectory(atPath: dir).sorted() }
    private func lyns(_ args: String...) -> Int32 { CliApplication.run(args: ["lyns"] + args) }

    /// Runs a command of the shell in a folder, and returns its exit code and what it printed.
    private func shell(_ command: String, in dir: String, _ environment: [String: String] = [:]) throws -> (code: Int32, out: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", command]; p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }

    // MARK: Next steps

    /// The lines after "Next:", run as they stand. The last one, which serves, runs with a wrong port: it ends before it builds.
    func testThePrintedStepsRun() throws {
        let bin = RunningApp.repo + "/bin"
        guard fm.isExecutableFile(atPath: RunningApp.repo + "/.build/debug/lyns") || fm.isExecutableFile(atPath: RunningApp.repo + "/.build/release/lyns") else { throw XCTSkip("swift build makes the command first") }
        let dir = try folder(), plain = ["PATH": "/usr/bin:/bin"]
        try fm.createDirectory(atPath: dir + "/links", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dir + "/links/lyns", withDestinationPath: bin + "/lyns")
        let ways: [(call: String, environment: [String: String], shown: String)] = [
            (Shell.quote(bin + "/lyns"), plain, Shell.quote(bin + "/lyns")), ("lyns", ["PATH": bin + ":/usr/bin:/bin"], "lyns"),
            ("lyns", ["PATH": dir + "/links:/usr/bin:/bin"], "lyns"), ("./links/lyns", plain, Shell.quote(bin + "/lyns"))
        ]
        for (i, way) in ways.enumerated() {
            let made = try shell("\(way.call) new 'my shop \(i)' --saas", in: dir, way.environment)
            XCTAssertEqual(made.code, 0, made.out)
            let steps = made.out.split(separator: "\n").drop { $0 != "Next:" }.dropFirst().prefix { $0.hasPrefix("  ") }.map { $0.dropFirst(2) }
            XCTAssertEqual(steps, ["cd 'my shop \(i)'", "\(way.shown) migrate", "\(way.shown) serve"], made.out)
            let run = try shell(steps.joined(separator: " && ") + " --port=x", in: dir, way.environment)
            XCTAssertTrue(run.out.contains("Ran 2 migration(s)") && run.out.contains("--port takes a number"), run.out)
            let crud = try shell(steps[0] + " && \(way.shown) make:crud Tea --fields=name:string,price:float && \(way.shown) migrate", in: dir, way.environment)
            XCTAssertTrue(crud.out.contains("Next:\n  \(way.shown) migrate\n  \(way.shown) serve\nThen open http://127.0.0.1:8080/teas") && crud.out.contains("Ran 1 migration(s)"), crud.out)
        }
        XCTAssertEqual(try names(dir), ["keep", "links"] + ways.indices.map { "my shop \($0)" }, "a link to the command leaves nothing")
    }

    func testTheCommandsName() throws {
        let dir = try folder(["a/lyns": "#!/bin/sh\n", "b/lyns": "#!/bin/sh\n", "c/keep": ""])
        for f in ["a", "b"] { chmod(dir + "/\(f)/lyns", 0o755) }
        func name(_ path: String, _ given: String? = nil) -> String { Shell.command(environment: ["PATH": path, "LYNS_COMMAND": given ?? ""], program: dir + "/b/lyns") }
        XCTAssertEqual(name("\(dir)/c:\(dir)/b"), "lyns"); XCTAssertEqual(name("\(dir)/a:\(dir)/b"), Shell.quote(dir + "/b/lyns"), "the shell runs the first one")
        XCTAssertEqual(name("b:/bin"), Shell.quote(dir + "/b/lyns"), "a relative folder is another one after cd")
        XCTAssertEqual(name("\(dir)/a", dir + "/a/lyns"), "lyns"); XCTAssertEqual(name("/bin", dir + "/a/lyns"), Shell.quote(dir + "/a/lyns")); XCTAssertEqual(name("/bin", "lyns"), Shell.quote(dir + "/b/lyns"))
        XCTAssertEqual(["my-app", "my shop", "it's", "$HOME", ""].map(Shell.quote), ["my-app", "'my shop'", "'it'\\''s'", "'$HOME'", "''"])
        XCTAssertTrue(Scaffold.nextSteps(".", "minimal", lyns: "lyns").hasPrefix("Next:\n  lyns serve\n")); XCTAssertTrue(Scaffold.nextSteps("x", "api", lyns: "lyns").contains("/api/health"))
    }

    // MARK: What is refused

    func testUnknownOptionsAndCommandsDoNothing() throws {
        let dir = try folder(), app = dir + "/app"
        for args in [["--foo"], ["--saas", "--api"], ["--preset=blog"], ["--preset"], ["--ext"], ["--minimal=1"], ["-x"], ["second"]] { XCTAssertEqual(CliApplication.run(args: ["lyns", "new", app] + args), 1, "\(args)") }
        XCTAssertFalse(fm.fileExists(atPath: app))
        XCTAssertEqual(lyns("new", app, "--preset=minimal"), 0)
        let before = try names(app)
        for args in [["check", "--jsn"], ["serve", "--prot=1"], ["serve", "--port", "abc"], ["serve", "--port=70000"], ["migrate", "--back"], ["make:crud", "Tea", "--fields=a", "--privat"], ["make:page", "tea", "--x"], ["ui:add", "--every"],
                     ["ui:list", "--x"], ["schedule:list", "--x"], ["clear", "--all"], ["make:crud", "Tea", "--fields=a", "--public", "--auth"]] {
            XCTAssertEqual(CliApplication.run(args: ["lyns"] + args + ["--dir=" + app]), 1, "\(args)")
        }
        XCTAssertEqual(try names(app), before); XCTAssertEqual(try names(app + "/ui/pages"), ["about.lyns", "index.lyns", "layout.lyns", "not_found.lyns"])
        XCTAssertEqual(said { try CommandOptions.check("make", ["Card", "--isle"]) }, "Unknown option --isle for lyns make. There are --island, --force (see lyns help make)")
        XCTAssertTrue(said { try CommandOptions.check("clear", ["--x"]) }.contains("It has none"))
        XCTAssertEqual(said { try CommandOptions.check("check", ["--format", "--json"]) }, "--format needs a value: --format=…")
        for (command, options) in CommandOptions.known { XCTAssertNotNil(CliApplication.usage(of: command), command); XCTAssertEqual(said { try CommandOptions.check(command, options.map { $0.hasSuffix("=") ? $0 + "1" : $0 }) }, "fine") }
        // And of a built app: a misspelled command served
        XCTAssertEqual(CompiledApp.main(arguments: ["app", "migrat"], dir: app, register: { _ in }), 1)
        XCTAssertEqual(CompiledApp.main(arguments: ["app", "--prot", "1"], dir: app, register: { _ in }), 1)
    }

    func testAFolderWithoutAnApp() throws {
        let dir = try folder(["empty/a": "", "app/lyn.json": "{}", "app/deep/er/a": "", "old/ui/pages/index.lyns": "func Index() -> LynNode { return (<p>Hi</p>) }\n"])
        try fm.removeItem(atPath: dir + "/empty/a")
        for args in [["check"], ["list"], ["serve"], ["build"], ["cache"], ["clear"], ["migrate"], ["migrate:rollback"], ["migrate:status"], ["make:page", "a"], ["make:component", "A"], ["make:model", "A"], ["make:migration", "a"], ["make:crud", "A", "--fields=a"],
                     ["ui:add", "DataTable"], ["ui:add", "--all"], ["queue:work"], ["schedule:run"], ["split:plan"]] {
            fm.changeCurrentDirectoryPath(dir + "/empty")
            XCTAssertEqual(CliApplication.run(args: ["lyns"] + args), 1, "\(args)")
        }
        XCTAssertEqual(try names(dir + "/empty"), [])
        XCTAssertTrue(said { _ = try AppFolder.find(dir + "/empty") }.hasPrefix("There is no lyn.json in \(URL(fileURLWithPath: dir).standardizedFileURL.path)/empty or above: ")); XCTAssertTrue(said { _ = try AppFolder.find(dir + "/empty") }.hasSuffix(" new my-app makes an app"))
        XCTAssertTrue(try AppFolder.find(dir + "/app/deep/er").hasSuffix("/app")); XCTAssertEqual(lyns("check", dir + "/old"), 0, "sources without lyn.json are an app")
    }

    func testNewWantsAnEmptyFolder() throws {
        let dir = try folder(["git/.git/HEAD": "", "git/.DS_Store": "", "full/README.md": "Mine"])
        XCTAssertEqual(lyns("new", dir + "/git"), 0); XCTAssertEqual(lyns("new", dir + "/full"), 1); XCTAssertEqual(lyns("new", dir + "/git"), 1)
        XCTAssertEqual(try names(dir + "/full"), ["README.md"])
        XCTAssertEqual(try fm.attributesOfItem(atPath: dir + "/git/.env")[.posixPermissions] as? Int, 0o600)
        for ignored in [".env", ".lyn-cache/", "dist/", "build/", "*.sqlite", "storage/"] { XCTAssertTrue(try read(dir + "/git/.gitignore").contains(ignored + "\n"), ignored) }
    }

    // MARK: Migrations

    func testMigrationsRunInTheOrderInWhichTheyWereMade() throws {
        let day = Date(timeIntervalSince1970: 1_766_618_127.9)
        XCTAssertEqual(MigrationFile.stamp(after: [], now: day), "2025_12_24_231527", "in UTC")
        XCTAssertEqual(MigrationFile.stamp(after: ["2025_12_24_231527_z.sql", "001_a.sql", "notes.sql", "2025_99_99_999999_x.sql"], now: day), "2025_12_24_231528")
        XCTAssertEqual(MigrationFile.stamp(after: ["2027_01_31_235959_z.sql"], now: day), "2027_02_01_000000"); XCTAssertEqual(MigrationFile.stamp(after: ["2024_01_01_000001_z.sql"], now: day), "2025_12_24_231527")
        let app = try folder() + "/app"
        XCTAssertEqual(lyns("new", app, "--minimal"), 0)
        for name in ["zebras", "yaks"] { XCTAssertEqual(lyns("make:migration", "create_\(name)", app), 0) }
        XCTAssertEqual(lyns("make:model", "Xerus", app, "-m"), 0); XCTAssertEqual(lyns("make:crud", "Ape", app, "--fields=name"), 0)
        let f = try names(app + "/database/migrations").filter { $0.hasSuffix(".sql") }
        XCTAssertEqual(f.map { $0.dropFirst(18) }, ["create_zebras.sql", "create_yaks.sql", "create_xeruses_table.sql", "create_apes_table.sql"]); XCTAssertEqual(Set(f.map { $0.prefix(17) }).count, 4)
        XCTAssertEqual(lyns("migrate", app), 0); XCTAssertEqual(try Db.connection().tables().filter { !$0.hasPrefix("_") }.sorted(), ["apes", "xeruses", "yaks", "zebras"])
        XCTAssertEqual(try Migrator.status(directory: app + "/database/migrations").filter(\.ran).count, 4)
        // Rolled back stays rolled back, and runs again
        XCTAssertEqual(lyns("migrate:rollback", app), 0); XCTAssertEqual(try Migrator.status(directory: app + "/database/migrations").filter(\.ran).count, 0); XCTAssertEqual(lyns("migrate", app), 0)
    }

    // MARK: make:crud

    func testCrudWritesTheTable() throws {
        let app = try folder() + "/app"
        XCTAssertEqual(lyns("new", app), 0); XCTAssertEqual(lyns("migrate", app), 0)
        for wrong in ["a:foo", "a,A", "a:string:null", "a:char(0)", "a b"] { XCTAssertEqual(lyns("make:crud", "Thing", app, "--fields=" + wrong), 1, wrong) }
        XCTAssertFalse(try names(app + "/ui/pages").contains("ThingManager.lyns")); XCTAssertEqual(try names(app + "/database/migrations").count, 1)
        XCTAssertEqual(lyns("make:crud", "Order", app, "--auth", "--fields=order:int,name:varchar(40),note:text:nullable,paid:bool,day:date,mail:email:nullable,price:decimal"), 0)
        let project = LynProject(rootDir: app), sql = try read(app + "/database/migrations/" + names(app + "/database/migrations").last!)
        XCTAssertTrue(sql.contains("\"order\" INTEGER NOT NULL,\n    \"name\" VARCHAR(40) NOT NULL,\n    \"note\" TEXT NULL,\n    \"paid\" BOOLEAN NOT NULL,\n    \"day\" DATE NOT NULL,\n    \"mail\" VARCHAR(255) NULL,\n    \"price\" NUMERIC NOT NULL"), sql)
        // Again before `migrate`: no second one that makes the table
        let again = try UiKit.generateWithTable(model: "Order", fields: [("order", "int")], in: project, isPublic: true, virtual: false, force: true)
        XCTAssertNil(again.migration); XCTAssertTrue(again.nextSteps(project, lyns: "lyns", from: app).contains("makes the table 'orders' already")); XCTAssertTrue(again.nextSteps(project, lyns: "lyns", from: app).contains("Next:\n  lyns migrate\n"))
        XCTAssertTrue(again.access.hasPrefix("Everyone")); XCTAssertEqual(lyns("migrate", app), 0)
        let known = try UiKit.generateWithTable(model: "Order", fields: [], in: project, isPublic: false, virtual: false, force: true)
        XCTAssertTrue(known.nextSteps(project, lyns: "lyns", from: "/").hasPrefix("Next:\n  cd \(Shell.quote(project.rootDir))\n  lyns serve\nThen open http://127.0.0.1:8080/orders\nWhoever is signed in")); XCTAssertTrue(known.nextSteps(project, lyns: "lyns", from: "/").contains("/register"))
        // The accounts
        let users = try UiKit.generateWithTable(model: "User", fields: [], in: project, isPublic: false, virtual: false, force: false), text = try read(users.page.file)
        XCTAssertEqual(text.components(separatedBy: "@Auth(\"admin\")\nfunc ").count, 5); XCTAssertTrue(users.nextSteps(project, lyns: "lyns", from: app).contains("UPDATE users SET role = 'admin'")); XCTAssertFalse(users.nextSteps(project, lyns: "lyns", from: app).contains("defineGate"))
        XCTAssertFalse(try read(UiKit.generateWithTable(model: "User", fields: [], in: project, isPublic: true, virtual: false, force: true).page.file).contains("@Auth(\"admin\")\nfunc"))
        // An app without sign-in, and one without the rule
        let bare = try folder() + "/bare"
        XCTAssertEqual(lyns("new", bare, "--minimal"), 0)
        XCTAssertTrue(try UiKit.generateWithTable(model: "Tea", fields: [("a", "string")], in: LynProject(rootDir: bare), isPublic: false, virtual: false, force: false).nextSteps(LynProject(rootDir: bare), lyns: "lyns", from: bare).contains("no sign-in page (/login), so nobody can yet"))
        try "import LynSwift\nfunc bootstrap(_ app: LynApp) throws {}\n".write(toFile: app + "/app/bootstrap.swift", atomically: true, encoding: .utf8)
        XCTAssertTrue(users.nextSteps(project, lyns: "lyns", from: app).contains("Auth.defineGate(\"admin\")"))
    }

    func testOtherGenerators() throws {
        let app = try folder() + "/app"
        XCTAssertEqual(lyns("new", app, "--minimal"), 0)
        for page in ["terms", "blog/[slug]", "/shop/index", "a-b/2026"] { XCTAssertEqual(lyns("make:page", page, app), 0, page) }
        for page in ["../x", "a//b", "[1]", "", "terms", "a.b"] { XCTAssertEqual(lyns("make:page", page, app), 1, page) }
        XCTAssertEqual(lyns("make:page"), 1); XCTAssertEqual(lyns("make:component", "Card", app), 0)
        XCTAssertEqual(lyns("ui:add", "--all", app), 0); XCTAssertEqual(lyns("ui:add", "--all", app), 0, "those that are there stay"); XCTAssertEqual(try names(app + "/ui/components"), ["Card.lyns", "Counter.lyns", "DataTable.lyns", "Pagination.lyns", "VirtualList.lyns"])
        let p = LynProject(rootDir: app)
        XCTAssertEqual(p.check().map(\.message), []); XCTAssertEqual(Set(p.routePlan(p.compileAll().files).pages.map(\.pattern)), ["/", "/about", "/terms", "/blog/{slug}", "/shop", "/a-b/2026"])
    }

    // MARK: The starters, used

    /// Signs up, out and in, as the pages do it.
    func testTheSaasStarterKeepsPeopleApart() throws {
        let dir = try folder() + "/our shop", log = dir + "/.lyn-cache/log.txt"
        XCTAssertEqual(lyns("new", dir, "--saas"), 0); XCTAssertEqual(lyns("make:crud", "Tea", dir, "--fields=name,price:float"), 0); XCTAssertEqual(lyns("migrate", dir), 0); XCTAssertEqual(lyns("make:crud", "User", dir), 0)
        try "func Plain() -> LynNode { return (<p>Untitled</p>) }\n".write(toFile: dir + "/ui/pages/plain.lyns", atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: dir + "/.lyn-cache", withIntermediateDirectories: true)
        let app = try RunningApp(dir, log: log)
        defer { app.stop() }
        let guest = app.visitor(), ann = app.visitor(), bob = app.visitor()
        for page in ["/", "/about", "/login", "/register"] { try guest.get(page).assertOk() }
        try guest.get("/").assertSee("<title>Our Shop</title>"); try guest.get("/plain").assertSee("<title>Our Shop</title>"); try guest.get("/nothing").assertNotFound().assertSee("here</h1>")
        for page in ["/dashboard", "/projects", "/settings", "/teas", "/users"] { try guest.get(page).assertRedirect("/login") }
        for (name, args) in [("addProject", ["x"]), ("removeProject", [1]), ("saveName", ["x"]), ("listTeas", ["", 1]), ("saveTea", ["new", [:]]), ("listUsers", ["", 1])] as [(String, [LynValue])] { try guest.rpc(name, args: args).assertUnauthorized() }

        try ann.rpc("signUp", args: ["Ann", "ann@example.com", "short"]).assertStatus(422)
        XCTAssertTrue(try ann.rpc("signUp", args: ["Ann", " Ann@Example.com ", "correct horse"]).assertOk().header("set-cookie") != nil)
        try bob.rpc("signUp", args: ["Bob", "ann@example.com", "another one"]).assertStatus(422).assertRpcError("There is an account with this email")
        try bob.rpc("signUp", args: ["Bob", "bob@example.com", "another one"]).assertOk()
        try ann.get("/dashboard").assertOk().assertSee("Hello, Ann"); try ann.get("/login").assertRedirect("/dashboard")
        XCTAssertEqual(try ann.rpc("addProject", args: ["Hers"]).rpcResult()[0]?["name"], "Hers"); try ann.rpc("addProject", args: [" "]).assertStatus(422)
        XCTAssertEqual(try bob.rpc("addProject", args: ["His"]).rpcResult().arrayValue?.count, 1)
        try bob.rpc("removeProject", args: [1]).assertStatus(404); try bob.get("/projects").assertSee("His").assertDontSee("Hers"); try ann.get("/projects").assertSee("Hers").assertDontSee("His")
        XCTAssertEqual(try ann.rpc("removeProject", args: [1]).rpcResult(), [])
        try ann.rpc("saveName", args: ["Anna"]).assertOk(); try ann.get("/dashboard").assertSee("Hello, Anna"); try bob.get("/dashboard").assertSee("Hello, Bob")

        // The page of make:crud: whoever is signed in. That of the accounts: admins, made as the command says
        XCTAssertEqual(try bob.rpc("saveTea", args: ["new", ["name": "Assam", "price": "4.5"]]).rpcResult(), "1"); try bob.get("/teas").assertOk().assertSee("Assam")
        try ann.get("/users").assertForbidden(); try ann.rpc("listUsers", args: ["", 1]).assertForbidden()
        try guest.postJson("/_lyn/studio/api/db/query", ["sql": "UPDATE users SET role = 'admin' WHERE email = 'ann@example.com'", "allowWrite": true], headers: ["x-lyn-studio": "1"]).assertOk()
        try ann.get("/users").assertOk().assertSee("bob@example.com").assertDontSee("pbkdf2"); try bob.get("/users").assertForbidden()

        try ann.rpc("signOut").assertOk(); try ann.get("/dashboard").assertRedirect("/login")
        try ann.rpc("signIn", args: ["ann@example.com", "wrong"]).assertUnauthorized(); try ann.rpc("signIn", args: ["nobody@example.com", "wrong"]).assertUnauthorized()
        try ann.rpc("signIn", args: ["ANN@example.com ", "correct horse"]).assertOk(); try ann.get("/dashboard").assertOk()
        XCTAssertTrue((0..<12).contains { _ in ann.rpc("signIn", args: ["bob@example.com", "guess"]).status == 429 }, "tries are limited")
        try guest.browser("/login").type("input", "bob@example.com").assertSee("Sign up").assertNoErrors().run(repoRoot: RunningApp.repo)
        XCTAssertTrue(try read(log).contains("Admin:")); try guest.get("/_lyn/admin").assertOk()
    }

    // MARK: Built, moved

    func testABuiltAppIsForProduction() throws {
        defer { Env.isProductionByDefault.current = false }
        Env.set("LYN_ENV", nil); Env.set("APP_ENV", nil)
        guard ProcessInfo.processInfo.environment["LYN_ENV"] == nil, ProcessInfo.processInfo.environment["APP_ENV"] == nil else { throw XCTSkip("set outside") }
        XCTAssertFalse(Env.isProduction())
        Env.isProductionByDefault.current = true
        XCTAssertTrue(Env.isProduction()); Env.set("APP_ENV", "development"); XCTAssertFalse(Env.isProduction()); Env.set("APP_ENV", nil)
        // Its name is the app's where lyn.json isn't
        let dir = try folder(), project = LynProject(rootDir: dir)
        XCTAssertEqual(project.appName, (dir as NSString).lastPathComponent)
        Env.set("APP_NAME", "From env"); XCTAssertEqual(project.appName, "From env"); project.builtName.current = "Tea"; XCTAssertEqual(project.appName, "Tea")
        XCTAssertEqual(LynApp(project: project).routes.appName.current, "Tea")
        XCTAssertEqual(CompiledApp.main(arguments: ["app", "migrate:status"], dir: dir, name: "Tea", isBuilt: true, register: { _ in }), 0, "a server's folder has no lyn.json")
    }

    func testAMovedAppIsCompiledAgain() throws {
        let dir = try folder() + "/one", calls = Locked<[[String]]>([])
        XCTAssertEqual(lyns("new", dir, "--minimal"), 0)
        func build(_ dir: String, _ status: Int32 = 0) throws -> String {
            let b = AppBuilder(project: LynProject(rootDir: dir), release: true, scratch: nil, product: "App") { args in calls.withLock { $0.append(args) }; return (status, "/bin") }
            b.isBuild = true
            return try b.build()
        }
        XCTAssertEqual(try build(dir), "/bin/App")
        let kept = "/.lyn-cache/app/.build/kept", other = (dir as NSString).deletingLastPathComponent + "/two"
        XCTAssertTrue(try read(dir + "/.lyn-cache/app/Sources/App/App.swift").contains("name: \"One\", isBuilt: true"))
        try fm.createDirectory(atPath: dir + kept, withIntermediateDirectories: true)
        _ = try build(dir); XCTAssertTrue(fm.fileExists(atPath: dir + kept), "it stays where it is")
        try fm.copyItem(atPath: dir, toPath: other)
        _ = try build(other); XCTAssertFalse(fm.fileExists(atPath: other + kept)); XCTAssertTrue(fm.fileExists(atPath: dir + kept))
        XCTAssertTrue(said { _ = try build(dir, 127) }.hasPrefix("The Swift compiler isn't here"))
    }

    func testAPortThatIsTakenIsSaidBeforeTheBuild() throws {
        let app = try folder() + "/app", server = HttpServer(host: "127.0.0.1", port: 0) { _ in Response.noContent() }
        XCTAssertEqual(lyns("new", app, "--minimal"), 0)
        try server.start(blocking: false); defer { server.stop() }
        XCTAssertEqual(lyns("serve", app, "--port=\(server.boundPort)"), 1); XCTAssertFalse(fm.fileExists(atPath: app + "/.lyn-cache/app"))
    }
}
