import XCTest
@testable import LynSwift

/// What the commands and Studio write is compiled and used: a new project, and a page for each odd table.
final class GeneratedAppTests: ServerTestCase {
    func testANewProjectRuns() throws {
        let dir = try folder() + "/my new app"
        try CliApplication.scaffoldProject(at: dir)
        XCTAssertEqual(CliApplication.run(args: ["lyns", "make:model", "Post", dir]), 0)
        XCTAssertEqual(CliApplication.run(args: ["lyns", "make", "cards/Tile", dir, "--island"]), 0)
        let app = try RunningApp(dir)
        defer { app.stop() }
        let t = app.visitor()
        try t.browser("/").assertSee("Welcome to Lyn Swift").clickText("Ask the server").assertSee("Hello, Swift from Swift!").clickText("+").assertNoErrors().run(repoRoot: RunningApp.repo)
        try t.get("/app.css").assertOk()
        try t.get("/about").assertOk().assertSee("A page without JavaScript")
        let overview = try t.get("/_lyn/studio/api/overview").json()
        XCTAssertEqual(overview["dbConnected"], true); XCTAssertEqual(overview["name"] ?? "My New App", "My New App")
    }

    func testANewApiRuns() throws {
        let dir = try folder() + "/items"
        try CliApplication.scaffoldProject(at: dir, preset: "api")
        XCTAssertEqual(CliApplication.run(args: ["lyns", "migrate", dir]), 0)
        let app = try RunningApp(dir)
        defer { app.stop() }
        let t = app.visitor()
        XCTAssertEqual(try t.get("/api/health").json(), ["status": "ok"])
        try t.postJson("/api/items", ["name": "Tea 🍵", "qty": 2]).assertStatus(201)
        try t.postJson("/api/items", ["name": ""]).assertStatus(422)
        XCTAssertEqual(try t.get("/api/items").json()["items"]?[0]?["name"], "Tea 🍵")
    }

    private static let tables = """
    CREATE TABLE person (id INTEGER PRIMARY KEY, name TEXT NOT NULL, is_member BOOLEAN DEFAULT 0, updated_at TEXT);
    CREATE TABLE codes (id TEXT PRIMARY KEY, label VARCHAR(20) NOT NULL) WITHOUT ROWID;
    CREATE TABLE "Order_Lines" (id INTEGER PRIMARY KEY, "class" TEXT, "func" INTEGER, note TEXT, data BLOB, "odd name" TEXT);
    CREATE TABLE no_id (code TEXT, label TEXT);
    CREATE TABLE only_id (id INTEGER PRIMARY KEY);
    CREATE TABLE "bad-name" (id INTEGER PRIMARY KEY, a TEXT);
    """

    /// The page's folder, its database and its migrations are those of lyn.json; a table that is there is used as it is.
    func testAPageForEachOddTable() throws {
        let dir = try folder([
            "lyn.json": #"{ "sources": { "web": "App" }, "pages": "web/screens", "database": "data/it.sqlite", "migrations": "data/steps", "bootstrap": "app/start.swift" }"#,
            "data/steps/001_all.sql": Self.tables, "web/screens/index.lyns": "func Index() -> LynNode { return (<p>Home</p>) }\n",
            "app/start.swift": "import LynSwift\nfunc bootstrap(_ app: LynApp) throws { try Migrator.migrate(directory: \"data/steps\") }\n"
        ])
        let project = LynProject(rootDir: dir)
        Db.register(dsn: project.config.dsn)
        try FileManager.default.createDirectory(atPath: dir + "/data", withIntermediateDirectories: true)
        try Migrator.migrate(directory: project.config.migrationsDir)
        func crud(_ model: String, virtual: Bool = false, _ fields: [(name: String, type: String)] = []) throws -> String { try UiKit.generateCrud(model: model, fields: fields, projectDir: dir, isPublic: true, virtual: virtual) }
        func said(_ model: String, _ fields: [(name: String, type: String)] = []) -> String { do { return "fine: \(try crud(model, fields))" } catch { return error.localizedDescription } }

        XCTAssertTrue(try crud("Person").hasSuffix("web/screens/PersonManager.lyns"))
        XCTAssertTrue(try crud("codes").hasSuffix("web/screens/CodeManager.lyns"))
        XCTAssertTrue(try crud("OrderLine", virtual: true).hasSuffix("web/screens/OrderLineManager.lyns"))
        XCTAssertTrue(said("person").contains("exists"))
        XCTAssertTrue(said("no_id").contains("has no column 'id'")); XCTAssertTrue(said("only_id").contains("no columns to edit")); XCTAssertTrue(said("bad-name").contains("may only have letters"))
        for model in ["", " ", "9lives", "日本", "🍵", "../x"] { XCTAssertFalse(said(model).hasPrefix("fine"), model) }
        XCTAssertTrue(said(String(repeating: "A", count: 129)).contains("128 is the most"))
        XCTAssertTrue(said("Thing", (0..<201).map { ("a\($0)", "string") }).contains("200 is the most"))
        XCTAssertTrue(said("Thing", [("a\"b", "string")]).contains("isn't a column's name")); XCTAssertTrue(said("Thing", [("id", "int")]).contains("besides id"))
        XCTAssertEqual(LynProject(rootDir: dir).check().map(\.message), [], "the project still compiles")

        let app = try RunningApp(dir)
        defer { app.stop() }
        let t = app.visitor()
        // A row without a number for an id
        XCTAssertEqual(try t.rpc("saveCode", args: ["a/1", true, ["label": "First"]]).rpcResult(), "a/1")
        try t.rpc("saveCode", args: ["a/1", true, ["label": "Again"]]).assertStatus(409)
        try t.rpc("saveCode", args: ["", true, ["label": "None"]]).assertStatus(422)
        try t.rpc("saveCode", args: ["a/1", false, ["label": "Changed"]]).assertOk()
        try t.rpc("saveCode", args: ["b", false, ["label": "Gone"]]).assertStatus(404)
        try t.browser("/codes").assertSee("Changed").clickText("New").assertSee("Cancel").assertNoErrors().run(repoRoot: RunningApp.repo)
        // The table that is there, and not `people`
        XCTAssertEqual(try t.rpc("savePerson", args: ["new", ["name": "Ada", "is_member": "1"]]).rpcResult(), "1")
        try t.get("/person").assertOk().assertSee("Ada").assertSee("Yes")
        // Columns whose names are Swift's words, in a list that scrolls
        for i in 1...60 { try Db.table("Order_Lines").insert(["class": .string("c\(i)"), "func": .int(Int64(i))]) }
        let list = try t.get("/order-lines").assertOk().body
        XCTAssertTrue(list.replacingOccurrences(of: "<!--.*?-->", with: "", options: .regularExpression).contains("60 of 60 rows"))
        XCTAssertLessThan(list.components(separatedBy: ">Edit<").count, 30, "only the rows in view")
        XCTAssertFalse(list.contains("odd name"))
    }
}
