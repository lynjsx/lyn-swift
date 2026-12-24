import XCTest
@testable import LynSwift

/// lyn.json and the folders, which are the same in every Lyn port (docs/project-structure.md): how it is read, what
/// `lyns new` writes, and the commands that make and move things in a project.
final class ProjectFormatTests: ServerTestCase {
    override func setUp() { super.setUp(); Cache.reset() }
    override func tearDown() { Cache.reset(); super.tearDown() }

    private func root(_ files: [String: String] = [:]) throws -> String { try URL(fileURLWithPath: folder(files)).standardizedFileURL.path }
    private func config(_ json: String, _ files: [String: String] = [:]) throws -> LynProjectConfig { LynProjectConfig.load(from: try root(files.merging(["lyn.json": json]) { $1 })) }
    private func said(_ body: () throws -> Any) -> String { do { return "fine: \(try body())" } catch { return error.localizedDescription } }
    private func read(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }
    private func write(_ text: String, _ path: String) throws { try text.write(toFile: path, atomically: true, encoding: .utf8) }
    private func there(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    // MARK: Reading lyn.json

    func testWithoutAFileAndWithEveryKey() throws {
        let dir = try root(), c = LynProjectConfig.load(from: dir)
        XCTAssertNil(c.name); XCTAssertEqual(c.sources, ["ui": "App"]); XCTAssertEqual(c.pagesDir, "ui/pages"); XCTAssertEqual(c.componentsDir, "ui/components")
        XCTAssertEqual(c.cacheDir, dir + "/.lyn-cache"); XCTAssertEqual(c.publicDir, dir + "/public"); XCTAssertEqual(c.navigation, "spa"); XCTAssertNil(c.bootstrap); XCTAssertEqual(c.port, 8080)
        XCTAssertEqual(c.database, dir + "/database/app.sqlite"); XCTAssertEqual(c.migrationsDir, dir + "/database/migrations"); XCTAssertEqual(c.dsn, "sqlite:\(dir)/database/app.sqlite")
        XCTAssertNil(c.problem); XCTAssertEqual(c.wrongKeys.count + c.notices.count, 0)

        let all = try config("""
        \u{FEFF}{\r
          "name": " Zoë's \\"shop\\" 🍵 ", "sources": { "src/ui": "Shop.Ui", "src/more": "Shop.More" }, "pages": "src/ui/screens/", "components": "src/ui/parts", "public": "web", "cache": "tmp/lyn cache",\r
          "navigation": "ssr", "bootstrap": "app/start.swift", "database": "data/shop.sqlite", "migrations": "data/steps", "port": 9000, "unknown": { "a": 1 }, "reactivity": "x"\r
        }\r
        """, ["app/start.swift": ""])
        XCTAssertEqual(all.name, "Zoë's \"shop\" 🍵"); XCTAssertEqual(all.sourceFolders, ["src/ui", "src/more"]); XCTAssertEqual(all.pagesDir, "src/ui/screens"); XCTAssertEqual(all.componentsDir, "src/ui/parts")
        XCTAssertEqual(all.cacheDir, all.rootDir + "/tmp/lyn cache"); XCTAssertEqual(all.navigation, "mpa", "its old name"); XCTAssertEqual(all.bootstrap, all.rootDir + "/app/start.swift"); XCTAssertEqual(all.port, 9000)
        XCTAssertEqual(all.database, all.rootDir + "/data/shop.sqlite"); XCTAssertEqual(all.migrationsDir, all.rootDir + "/data/steps")
        XCTAssertNil(all.problem); XCTAssertNil(all.missingBootstrap); XCTAssertEqual(all.wrongKeys.map(\.message), [], "a key that isn't known is nobody's business")

        XCTAssertEqual(all.notices, [])
        XCTAssertEqual(try config(#"{ "bootstap": "app/bootstrap.swift", "ports": 1, "x": 1 }"#).notices, ["\"bootstap\" is ignored. Did you mean \"bootstrap\"?", "\"ports\" is ignored. Did you mean \"port\"?"])

        // Another first source folder, whose pages and components are in it; a list of folders; no pages
        XCTAssertEqual(try config(#"{ "sources": ["web", "web", "lib"] }"#).sourceFolders, ["web", "lib"])
        XCTAssertEqual(try config(#"{ "sources": ["web"] }"#).pagesDir, "web/pages")
        XCTAssertNil(try config(#"{ "pages": false }"#).pagesDir)
        XCTAssertEqual(try config("{ \"database\": \"/var/data/x.sqlite\", \"migrations\": \"../steps\" }").database, "/var/data/x.sqlite")
        Env.set("DB_DSN", "sqlite::memory:")
        XCTAssertEqual(c.dsn, "sqlite::memory:")
    }

    func testAFileThatIsNoJsonStopsTheAppAndSaysWhere() throws {
        for (text, line) in [("{", 1), ("", 1), ("nope", 1), ("[]", 1), ("7", 1), ("null", 1), ("{\n  \"name\": \"A\",\n}", 3), ("{\r\n  \"name\": \"A\"\r\n  \"port\": 1\r\n}", 3), ("{} x", 1), ("{\n // no comments\n}", 2)] {
            let c = try config(text), p = try XCTUnwrap(c.problem, text)
            XCTAssertEqual(p.line, line, "\(text.debugDescription): \(p.message)"); XCTAssertTrue(p.file.hasSuffix("/lyn.json"))
            XCTAssertTrue(LynProject(rootDir: c.rootDir).check().contains { $0.message == p.message })
        }
        let dir = try root()
        try Data([0x7B, 0xFF, 0x7D]).write(to: URL(fileURLWithPath: dir + "/lyn.json"))
        XCTAssertTrue(LynProjectConfig.load(from: dir).problem?.message.contains("UTF-8") ?? false)
        // Which code runs has to be known
        for json in [#"{ "sources": "ui" }"#, #"{ "sources": {} }"#, #"{ "sources": [7] }"#, #"{ "sources": { "ui": 7 } }"#, #"{ "sources": { "": "App" } }"#, #"{ "bootstrap": 7 }"#, #"{ "bootstrap": "" }"#, #"{ "bootstrap": false }"#] { XCTAssertNotNil(try config(json).problem, json) }
        XCTAssertEqual(try config(#"{ "bootstrap": "app/gone.swift" }"#).missingBootstrap?.message, "There is no app/gone.swift")
    }

    func testAKeyOfTheWrongTypeIsNamedAndItsDefaultUsed() throws {
        for (key, values) in ["name": ["7", "\"\"", "null", "[]"], "pages": ["7", "true", "\"\"", "null", "{}"], "components": ["7", "false", "\" \""], "public": ["7", "[]"], "cache": ["7", "\"a\\u0000b\""], "navigation": ["\"x\"", "true", "7"], "database": ["7", "{}"], "migrations": ["[]", "\"a\\nb\""], "port": ["\"8080\"", "0", "65536", "-1", "80.5", "true"]] {
            for value in values {
                let c = try config("{\n  \"\(key)\": \(value)\n}")
                XCTAssertEqual(c.wrongKeys.count, 1, "\(key) \(value)")
                XCTAssertTrue(c.wrongKeys.first?.message.hasPrefix("\"\(key)\" must be") ?? false, "\(key) \(value): \(c.wrongKeys)"); XCTAssertEqual(c.wrongKeys.first?.line, 2)
                XCTAssertNil(c.problem); XCTAssertEqual(c.port, 8080); XCTAssertEqual(c.pagesDir, "ui/pages"); XCTAssertEqual(c.navigation, "spa"); XCTAssertEqual(c.cacheDir, c.rootDir + "/.lyn-cache")
            }
        }
        // The cache is removed by `lyns clear`: never a folder that has something else in it
        for cache in [".", "", "/", "..", "ui", "ui/pages", "database", "public", "./", "ui/../"] where !cache.isEmpty { XCTAssertEqual(try config("{ \"cache\": \"\(cache)\" }").wrongKeys.count, 1, cache) }
        XCTAssertEqual(try config("{ \"cache\": \"uix\" }").wrongKeys.count, 0)
    }

    /// `ui/Pages` was the default once.
    func testOldFoldersStillWorkAndAreNamedOnce() throws {
        let page = "func Index() -> LynNode { return (<p>Hi</p>) }\n"
        let old = try root(["ui/Pages/index.lyns": page, "ui/Components/card.lyns": "func Card() -> LynNode { return (<b>c</b>) }\n"]), p = LynProject(rootDir: old)
        XCTAssertEqual(p.config.pagesDir, "ui/Pages"); XCTAssertEqual(p.config.componentsDir, "ui/Components"); XCTAssertEqual(p.config.notices.count, 2)
        try p.refresh(force: true)
        XCTAssertEqual(p.routes.pages.map(\.path), ["/"])
        // Named as it was, with the new folder there: the one that lyn.json names, by the letters on the disk
        let named = try config(#"{ "pages": "ui/Pages" }"#, ["ui/Pages/index.lyns": page])
        XCTAssertEqual(named.pagesDir, "ui/Pages"); XCTAssertEqual(named.notices, [])
        // A project from before with its sources elsewhere and the pages in ui
        let moved = try config(#"{ "sources": { "src": "App" } }"#, ["ui/pages/index.lyns": page])
        XCTAssertEqual(moved.pagesDir, "ui/pages"); XCTAssertTrue(moved.notices[0].contains("ui/pages is now src/pages"))
        let both = try config(#"{ "sources": { "src": "App" } }"#, ["ui/pages/index.lyns": page, "src/pages/index.lyns": page])
        XCTAssertEqual(both.pagesDir, "src/pages"); XCTAssertEqual(both.notices, [])
    }

    func testFoldersWithSpacesAndLinks() throws {
        let dir = try root(["my app 🍵/lyn.json": #"{ "sources": { "the ui": "App" } }"#, "my app 🍵/the ui/pages/a b.lyns": "func AB() -> LynNode { return (<p>Hi</p>) }\n", "shared/card.lyns": "func Card() -> LynNode { return (<b>c</b>) }\n"]) + "/my app 🍵"
        try FileManager.default.createSymbolicLink(atPath: dir + "/the ui/shared", withDestinationPath: "../../shared")
        try FileManager.default.createSymbolicLink(atPath: dir + "/the ui/loop", withDestinationPath: "..")
        let p = LynProject(rootDir: dir + "/../my app 🍵/")
        XCTAssertEqual(p.rootDir, dir)
        try p.refresh(force: true)
        XCTAssertEqual(p.routes.pages.count, 1)
        // A generator never writes through a link, or out of the project
        XCTAssertThrowsError(try Files.write("x", to: dir + "/the ui/loop", overwrite: true))
        try write(#"{ "components": "../elsewhere" }"#, dir + "/lyn.json")
        XCTAssertTrue(said { try UiKit.add("DataTable", toProjectDir: dir) }.contains("elsewhere") || !there(dir + "/../elsewhere"))
    }

    // MARK: A new project

    func testNewWritesTheLayoutOfEveryPort() throws {
        let dir = try root()
        for (preset, more) in [("default", ["ui/pages/index.lyns", "ui/components/Counter.lyns", "database/migrations/2026_01_01_000001_create_users_table.sql"]), ("minimal", ["ui/pages/index.lyns", "database/migrations/.gitkeep"]), ("saas", ["ui/pages/about.lyns"]), ("api", ["ui/api/items.lyns", "ui/pages/.gitkeep", "ui/components/.gitkeep"])] {
            let app = "\(dir)/my-\(preset) app"
            try CliApplication.scaffoldProject(at: app, preset: preset)
            for file in ["lyn.json", ".env", ".gitignore", "app/bootstrap.swift", "public/app.css"] + more { XCTAssertTrue(there("\(app)/\(file)"), "\(preset): \(file)") }
            let json = try LynValue.parseJSON(read(app + "/lyn.json"))
            XCTAssertEqual(json.objectValue?.map(\.0), ["name", "sources", "pages", "components", "extension", "public", "cache", "navigation", "bootstrap", "database", "migrations", "port"])
            XCTAssertEqual(json["name"], .string("My \(preset.prefix(1).uppercased() + preset.dropFirst()) App"))
            XCTAssertEqual(LynProject(rootDir: app).check().map(\.message), [], preset)
            XCTAssertEqual(LynProject(rootDir: app).config.notices, [])
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: app + "/.env")[.posixPermissions] as? Int, 0o600)
        }
        XCTAssertNotEqual(try read(dir + "/my-api app/.env"), try read(dir + "/my-saas app/.env").replacingOccurrences(of: "Saas", with: "Api"), "a key of its own")
        // Odd names stay what they are, as text
        for (folder, name) in ["a\"b$c": "A\"b$c", "日本-🍵": "日本 🍵", "...": "My App", "it's": "It's"] {
            try CliApplication.scaffoldProject(at: "\(dir)/\(folder)", preset: "minimal")
            XCTAssertEqual(LynProjectConfig.load(from: "\(dir)/\(folder)").name, name)
            Env.reset(); Env.load("\(dir)/\(folder)/.env")
            XCTAssertEqual(Env.get("APP_NAME"), name)
        }
    }

    func testNewInAFolderThatIsThere() throws {
        let dir = try root(["empty/.git/HEAD": "", "mine/README.md": "Mine", "taken/lyn.json": "{}", "taken/public/app.css": "mine", "file": "x"])
        try CliApplication.scaffoldProject(at: dir + "/empty")
        XCTAssertTrue(said { try CliApplication.scaffoldProject(at: dir + "/mine") }.contains("README.md already: nothing was changed"))
        XCTAssertTrue(said { try CliApplication.scaffoldProject(at: dir + "/empty") }.contains("already: nothing was changed"))
        XCTAssertTrue(said { try CliApplication.scaffoldProject(at: dir + "/taken") }.contains("lyn.json, public already"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir + "/taken").sorted(), ["lyn.json", "public"])
        XCTAssertTrue(said { try CliApplication.scaffoldProject(at: dir + "/file") }.contains("is a file"))
        guard getuid() != 0 else { return } // (root may write anywhere)
        chmod(dir + "/taken", 0o500); defer { chmod(dir + "/taken", 0o700) }
        XCTAssertFalse(said { try CliApplication.scaffoldProject(at: dir + "/taken/new") }.hasPrefix("fine"))
    }

    // MARK: The commands

    @discardableResult
    private func lyns(_ args: String...) -> Int32 { CliApplication.run(args: ["lyns"] + args) }

    func testTheCommandsOfAProject() throws {
        let dir = try root() + "/shop"
        XCTAssertEqual(lyns("new", dir), 0)
        XCTAssertEqual(lyns("new", dir), 1)
        XCTAssertEqual(lyns("new"), 1)
        for format in ["text", "json", "github"] { XCTAssertEqual(lyns("check", dir, "--format=\(format)"), 0) }
        XCTAssertEqual(lyns("list", dir), 0); XCTAssertEqual(lyns("list", dir, "--json"), 0)
        XCTAssertEqual(lyns("make", "Card", dir), 0); XCTAssertEqual(lyns("make", "cards/Tile.lyns", dir, "--island"), 0); XCTAssertEqual(lyns("make", "Card", dir), 1); XCTAssertEqual(lyns("make", "Card", dir, "--force"), 0)
        for name in ["card", "../Card", "/Card", "a/../Card", "Card-x", "日本", ""] { XCTAssertEqual(lyns("make", name, dir), 1, name) }
        XCTAssertTrue(there(dir + "/ui/components/cards/Tile.lyns"))
        XCTAssertEqual(lyns("make:model", "BlogPost", dir, "-m"), 0); XCTAssertEqual(lyns("make:model", "post", dir), 1); XCTAssertEqual(lyns("make:model"), 1)
        XCTAssertTrue(try read(dir + "/app/models/BlogPost.swift").contains("table: \"blog_posts\""))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir + "/database/migrations").contains { $0.hasSuffix("_create_blog_posts_table.sql") })
        XCTAssertEqual(lyns("make:migration", "Add Things!", dir), 0); XCTAssertEqual(lyns("make:migration"), 1); XCTAssertEqual(lyns("make"), 1); XCTAssertEqual(lyns("make:crud"), 1)

        try FileManager.default.contentsOfDirectory(atPath: dir + "/database/migrations").filter { !$0.contains("users") }.forEach { try FileManager.default.removeItem(atPath: dir + "/database/migrations/" + $0) }
        XCTAssertEqual(lyns("migrate:status", dir), 0); XCTAssertEqual(lyns("migrate", dir), 0); XCTAssertEqual(lyns("migrate", dir), 0)
        XCTAssertTrue(there(dir + "/database/app.sqlite"), "the file that lyn.json names")
        XCTAssertEqual(lyns("make:crud", "User", dir), 0); XCTAssertEqual(lyns("make:crud", "User", dir), 1); XCTAssertEqual(lyns("make:crud", "Task", dir, "--fields", "title,done:bool", "--virtual", "--public"), 0)
        XCTAssertTrue(try read(dir + "/ui/pages/TaskManager.lyns").contains("onScroll")); XCTAssertFalse(try read(dir + "/ui/pages/UserManager.lyns").contains("\"password\":"))
        XCTAssertEqual(lyns("migrate:rollback", dir, "--steps", "x"), 1); XCTAssertEqual(lyns("migrate:rollback", dir), 0)

        XCTAssertEqual(lyns("ui:list"), 0); XCTAssertEqual(lyns("ui:add", "DataTable", dir), 0); XCTAssertEqual(lyns("ui:add", "Nope", dir), 1); XCTAssertEqual(lyns("ui:add"), 1)
        XCTAssertEqual(lyns("ui:export", dir + "/ui/components/Card.lyns", "--out", dir + "/out/card.lyn-ui.json"), 0); XCTAssertEqual(lyns("ui:export", dir + "/ui/components/Card.lyns"), 0); XCTAssertEqual(lyns("ui:export"), 1)
        try FileManager.default.removeItem(atPath: dir + "/ui/components/Card.lyns")
        XCTAssertEqual(lyns("ui:install", dir + "/out/card.lyn-ui.json", dir), 0); XCTAssertTrue(there(dir + "/ui/components/Card.lyns")); XCTAssertEqual(lyns("ui:install"), 1)

        XCTAssertEqual(lyns("compile", dir + "/ui/components/Card.lyns"), 0); XCTAssertEqual(lyns("compile"), 1)
        XCTAssertEqual(lyns("compile", dir + "/ui/components/Counter.lyns", "--out-swift", dir + "/out/c.swift", "--out-js", dir + "/out/c.js"), 0); XCTAssertTrue(try read(dir + "/out/c.js").contains("count"))
        XCTAssertEqual(lyns("cache", dir), 0); XCTAssertTrue(there(dir + "/.lyn-cache")); XCTAssertEqual(lyns("clear", dir), 0); XCTAssertFalse(there(dir + "/.lyn-cache"))
        XCTAssertEqual(lyns("split:plan", dir), 0); XCTAssertEqual(lyns("service:keygen", "shop"), 0); XCTAssertEqual(lyns("hmr"), 0)
        XCTAssertEqual(lyns("help"), 0); XCTAssertEqual(lyns("--version"), 0); XCTAssertEqual(lyns("nope"), 1)
        XCTAssertEqual(lyns("serve", dir, "--split", "--replicas=0"), 1); XCTAssertEqual(lyns("serve", dir, "--split", "--service", "a"), 1)

        // A mistake in the code, and one in lyn.json
        try write("func Bad() -> LynNode { return (<p>) }\n", dir + "/ui/components/Bad.lyns")
        for format in ["text", "json", "github"] { XCTAssertEqual(lyns("check", dir, "--format", format), 1) }
        try FileManager.default.removeItem(atPath: dir + "/ui/components/Bad.lyns")
        try write(#"{ "port": "x" }"#, dir + "/lyn.json")
        XCTAssertEqual(lyns("check", dir), 1); XCTAssertEqual(lyns("build", dir), 1); XCTAssertEqual(lyns("cache", dir), 1)
        try write("{", dir + "/lyn.json")
        for command in ["check", "list", "build", "migrate", "cache"] { XCTAssertEqual(lyns(command, dir), 1, command); XCTAssertEqual(lyns(command, dir + "/gone"), 1, command) }
    }

    /// A project that can't be written says so, and Studio goes on.
    func testAFolderThatCantBeWritten() throws {
        guard getuid() != 0 else { throw XCTSkip("root may write anywhere") }
        let f = try FullApp(self)
        try f.studio("migrations/run", [:])
        for folder in ["/ui/components", "/ui/pages", "/.lyn-cache", ""] { chmod(f.dir + folder, 0o500) }
        defer { for folder in ["", "/.lyn-cache", "/ui/components", "/ui/pages"] { chmod(f.dir + folder, 0o700) } }
        for (action, body) in [("ui/add", #"{"name": "DataTable"}"#), ("ui/crud", #"{"model": "notes"}"#), ("ui/install", ##"{"bundle": "{\"schema\": \"lyn-ui/v1\", \"name\": \"A\", \"source\": \"func A() -> LynNode { return (<p />) }\"}"}"##)] {
            let answer = try f.refused(action, body)
            XCTAssertTrue(answer.hasPrefix("500 Can't"), "\(action): \(answer)")
        }
        for action in ["overview", "graph", "diagnostics", "routes"] { try f.studio(action) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.dir + "/ui/components").sorted(), ["rights.lyns", "shop.lyns"])
    }

    // MARK: Files

    func testOneOfManyWritesAFile() throws {
        let dir = try root(), won = Locked(0)
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            if (try? Files.write("\(i)", to: dir + "/a/b/x.txt")) != nil { won.withLock { $0 += 1 } }
        }
        XCTAssertEqual(won.current, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir + "/a/b"), ["x.txt"], "and leaves nothing behind")
        try Files.write("new", to: dir + "/a/b/x.txt", overwrite: true)
        XCTAssertEqual(try read(dir + "/a/b/x.txt"), "new")
        XCTAssertTrue(said { try Files.write("x", to: dir + "/a/b/x.txt/y") }.hasPrefix("Can't"))
        let inside = Locked((now: 0, most: 0))
        DispatchQueue.concurrentPerform(iterations: 6) { _ in
            try? Files.locked(dir + "/lock") {
                inside.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                usleep(2000)
                inside.withLock { $0.now -= 1 }
            }
        }
        XCTAssertEqual(inside.current.most, 1)
        XCTAssertNil(Files.real(dir + "/gone"))
    }

    /// A page that is nested deeper than a request's thread has room for is compiled, and doesn't end the app.
    func testDeepCodeOnASmallStack() throws {
        let deep = String(repeating: "<div>", count: 120) + "{(\(String(repeating: "(", count: 60))1\(String(repeating: ")", count: 60)))}" + String(repeating: "</div>", count: 120)
        let done = expectation(description: "compiled"), html = Locked("")
        DispatchQueue.global().async {
            html.current = (try? FileCompiler.compile(source: "func Deep() -> LynNode { return (\(deep)) }\n").swiftCode) ?? ""
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
        XCTAssertTrue(html.current.contains("Deep"))
        XCTAssertThrowsError(try DeepWork.run { throw LynFrameworkError("passed on") })
        XCTAssertEqual(try DeepWork.run { try DeepWork.run { 7 } }, 7)
    }
}
