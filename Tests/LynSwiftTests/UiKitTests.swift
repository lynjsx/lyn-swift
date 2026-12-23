import XCTest
@testable import LynSwift

/// The components of `lyns ui:add` and the page of `lyns make:crud`, in an app that is compiled and used in a browser.
final class UiKitTests: ServerTestCase {
    private let table = """
    CREATE TABLE products (id INTEGER PRIMARY KEY, title VARCHAR(80) NOT NULL, price REAL NOT NULL, stock INTEGER, active BOOLEAN NOT NULL DEFAULT 1, notes TEXT, key_hash TEXT, created_at INTEGER NOT NULL);
    CREATE TABLE users (id INTEGER PRIMARY KEY, email VARCHAR(80) NOT NULL, password_hash TEXT NOT NULL, password_salt TEXT, remember_token TEXT, otp TEXT, role VARCHAR(20) NOT NULL DEFAULT 'member', roles TEXT, is_admin BOOLEAN NOT NULL DEFAULT 0, isStaff BOOLEAN, is_superuser BOOLEAN, admin BOOLEAN, permissions TEXT, administers TEXT, parole TEXT);
    CREATE TABLE vault (id INTEGER PRIMARY KEY, api_token TEXT NOT NULL, role TEXT);
    """

    func testTheComponentsAndTheCrudPageShowRows() throws {
        let dir = try folder([
            "lyn.json": "{ \"bootstrap\": \"app/bootstrap.swift\" }", "database/migrations/001.sql": table,
            "app/bootstrap.swift": """
            import LynSwift
            func bootstrap(_ app: LynApp) throws {
                try Migrator.migrate(directory: "database/migrations")
                for i in 1...47 { try db("products").insert(["title": .string("Tea \\(i)"), "price": .double(Double(i) / 2), "key_hash": .string("HID" + "DEN"), "created_at": 1]) }
                try db("users").insert(["email": "ann@example.com", "password_hash": .string("HID" + "DEN1"), "password_salt": .string("HID" + "DEN2"), "remember_token": .string("HID" + "DEN3"), "otp": .string("HID" + "DEN4"), "role": .string("HID" + "DEN5"), "permissions": .string("HID" + "DEN6"), "administers": "the garden"])
            }
            """,
            "ui/pages/index.lyns": """
            func Index(page: Int = 1) throws -> LynNode {
                return (<main>
                    <DataTable rows={try db("products").get()} columns={["id", "title", "price"]} title="Products" perPage={10} />
                    <Pagination page={page} last={12} url="/?page=" />
                    <VirtualList lines={(1...5000).map { "Line no \\($0)" }} />
                </main>)
            }
            @Route("GET", "/in")
            func signIn() -> String { Auth.login(["id": 1]); return "in" }
            @Route("GET", "/rights")
            func rights() throws -> String {
                let user = try db("users").first() ?? [:]
                return ["email", "role", "is_admin", "password_hash"].map { user[$0]?.coercedString ?? "-" }.joined(separator: " ")
            }
            """
        ])
        for name in UiKit.catalog().map(\.name) { try UiKit.add(name, toProjectDir: dir) }
        try Db.connect("sqlite::memory:")
        for one in table.components(separatedBy: ";\n") where !one.isEmpty { try Db.execute(one) }
        let page = try UiKit.generateCrud(model: "Product", projectDir: dir)
        XCTAssertTrue(page.hasSuffix("ui/pages/ProductManager.lyns"))
        XCTAssertTrue(try String(contentsOfFile: page, encoding: .utf8).contains("// Left out: key_hash"))
        XCTAssertThrowsError(try UiKit.generateCrud(model: "Product", projectDir: dir), "it is there")
        XCTAssertThrowsError(try UiKit.generateCrud(model: "Order", projectDir: dir)) { XCTAssertTrue($0.localizedDescription.contains("There is no table 'orders'"), $0.localizedDescription) }
        XCTAssertThrowsError(try UiKit.add("CrudPanel", toProjectDir: dir)) { XCTAssertTrue($0.localizedDescription.contains("make:crud")) }

        // Secrets and rights stay out; what must have a value is named
        let users = try String(contentsOfFile: UiKit.generateCrud(model: "users", projectDir: dir), encoding: .utf8)
        XCTAssertTrue(users.contains("\n// Left out: password_hash (can't be empty), password_salt, remember_token, otp, role, roles, is_admin, isStaff, is_superuser, admin, permissions. Columns that hold secrets or rights by their names, or files.\n// A new row needs a value for what can't be empty: give it one in saveUser.\n"), String(users.prefix(900)))
        XCTAssertTrue(users.contains(".select(\"id\", \"email\", \"administers\", \"parole\")"))
        XCTAssertThrowsError(try UiKit.generateCrud(model: "vault", projectDir: dir)) { XCTAssertTrue($0.localizedDescription.contains("api_token, role hold secrets or rights") && $0.localizedDescription.contains("--fields"), $0.localizedDescription) }
        let named = try String(contentsOfFile: UiKit.generateCrud(model: "vault", fields: UiKit.crudFields("role, api_token"), projectDir: try folder(["lyn.json": "{}"])), encoding: .utf8)
        XCTAssertTrue(named.contains(".select(\"id\", \"role\", \"api_token\")") && !named.contains("Left out"), "columns that are named are taken")

        let app = try RunningApp(dir)
        defer { app.stop() }
        let t = app.visitor()
        let home = try t.get("/?page=6").assertOk().assertSee("<td>Tea 1</td>").assertDontSee("<td>Tea 11</td>").assertDontSee("HIDDEN").assertSee("href=\"/?page=7\"").body
        XCTAssertEqual(home.components(separatedBy: "Line no").count - 1 < 5100, true)
        XCTAssertTrue(home.contains("<li style=\"height:32px") && home.contains("Page 1 of 5, 47 rows"))
        try t.browser("/").type("input[type=\"search\"]", "tea 4").assertSee("Page 1 of 1, 9 rows").type("input[type=\"search\"]", "").clickText("Title").clickText("Title").assertSee("Tea 9")
            .clickText("Next").assertSee("Page 2 of 5").assertNoErrors().run(repoRoot: RunningApp.repo)

        // Nobody in particular can't
        try t.get("/products").assertRedirect()
        try t.rpc("listProducts", args: ["", 1]).assertStatus(401)
        try t.rpc("deleteProduct", args: [1]).assertStatus(401)
        try t.get("/in").assertOk()
        try t.get("/products").assertOk().assertSee("Tea 47").assertDontSee("HIDDEN")
        try t.rpc("saveProduct", args: [0, ["title": "", "price": "x"]]).assertStatus(422)
        XCTAssertEqual(try t.rpc("saveProduct", args: [0, ["title": "Oolong", "price": "4.5", "active": "1", "key_hash": "mine"]]).rpcResult(), 48)
        for text in ["007", "1.50", "+63917", "1e5"] { // (as they were typed)
            try t.rpc("saveProduct", args: [47, ["title": .string(text), "price": "5", "active": "0"]]).assertOk()
            try t.rpc("listProducts", args: [.string(text), 1]).assertOk().assertSee("\"title\":\"\(text)\"")
        }
        try t.rpc("saveProduct", args: [47, ["title": "Tea 47", "price": "5", "active": "0"]]).assertOk()
        try t.rpc("saveProduct", args: [48, ["title": "Oolong 2", "price": "5", "active": "0", "stock": "3"]]).assertOk()
        let row = try t.rpc("listProducts", args: ["oolong", 1]).rpcResult()["rows"]?.arrayValue?.first
        XCTAssertEqual(row?["title"], "Oolong 2")
        XCTAssertEqual(row?["stock"], 3)
        XCTAssertNil(row?["key_hash"])
        try t.get("/users").assertOk().assertSee("ann@example.com").assertSee("the garden").assertDontSee("HIDDEN").assertDontSee("assword").assertDontSee("Is admin")
        try t.rpc("listUsers", args: ["", 1]).assertOk().assertSee("ann@example.com").assertDontSee("HIDDEN").assertDontSee("password").assertDontSee("\"role\"")
        try t.rpc("listUsers", args: ["HIDDEN", 1]).assertOk().assertDontSee("ann@example.com") // (nor can one search in them)
        try t.rpc("saveUser", args: [1, ["email": "ann@example.org", "role": "admin", "is_admin": "1", "password_hash": "mine", "administers": "", "parole": ""]]).assertOk().assertDontSee("HIDDEN")
        try t.get("/rights").assertOk().assertSee("ann@example.org HIDDEN5 0 HIDDEN1")
        try t.rpc("deleteProduct", args: [48]).assertOk()
        try t.rpc("saveProduct", args: [48, ["title": "Oolong 2", "price": "5", "active": "0"]]).assertStatus(404)
        try t.browser("/products").clickText("New").assertSee("Cancel").type("input[type=\"search\"]", "tea 47").submit("form").assertSee("Page 1 of 1, 1 rows").assertNoErrors().run(repoRoot: RunningApp.repo)
    }

    func testTheNamesOfACrudPage() throws {
        let dir = try folder()
        for (model, file, path) in [("BlogPost", "BlogPost", "/blog-posts"), ("blog_posts", "BlogPost", "/blog-posts"), ("Category", "Category", "/categories"), ("categories", "Category", "/categories"), ("Address", "Address", "/addresses")] {
            let made = try UiKit.generateCrud(model: model, fields: UiKit.crudFields("title, price:float:nullable, in_stock:bool"), projectDir: dir, isPublic: true, force: true)
            let text = try String(contentsOfFile: made, encoding: .utf8)
            XCTAssertTrue(made.hasSuffix("/\(file)Manager.lyns"), "\(model): \(made)")
            XCTAssertTrue(text.contains("@Route(\"\(path)\")"), "\(model)")
            XCTAssertFalse(text.contains("\n@Auth"))
            XCTAssertTrue(text.contains("\"price\": \"nullable|numeric\""))
        }
        XCTAssertThrowsError(try UiKit.generateCrud(model: "X", fields: [("a b", "string")], projectDir: dir))
        XCTAssertThrowsError(try UiKit.generateCrud(model: "9", fields: [("a", "string")], projectDir: dir))
    }
}
