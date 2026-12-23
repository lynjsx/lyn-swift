import XCTest
@testable import LynSwift

/// The component graph Lyn Studio draws: props, what renders what (with the props passed), pages, layouts and contexts.
final class StudioGraphTests: XCTestCase {
    private func project(_ files: [String: String]) throws -> (LynProject, String) {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("lyn-graph-\(UUID().uuidString)")
        for (rel, text) in files {
            let path = (dir as NSString).appendingPathComponent(rel)
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return (LynProject(rootDir: dir), dir)
    }

    private static let files: [String: String] = [
        "lyn.json": #"{ "sources": { "ui": "App" }, "pages": "ui/pages", "bootstrap": "app/bootstrap.swift" }"#,
        "app/bootstrap.swift": """
        import LynSwift

        func bootstrap(_ app: LynApp) throws {
            Context.define("locale") { .string("en") }
        }
        """,
        "ui/components/card.lyns": """
        func Card(title: String, count: Int = 0, note: String? = nil, children: LynNode) -> LynNode {
            return (<div><h2>{title} {count}</h2>{children}</div>)
        }

        func Unused() -> LynNode {
            return (<p>x</p>)
        }
        """,
        "ui/pages/layout.lyns": """
        func Layout(children: LynNode) throws -> LynNode {
            let locale = try Context.get("locale")
            var cart: [String] = context("cart", [])
            return (<main lang={locale.stringValue ?? "en"}><span>{cart.count}</span>{children}</main>)
        }
        """,
        "ui/pages/index.lyns": """
        func Index() -> LynNode {
            var cart: [String] = context("cart", [])
            return (
                <section>
                    <Card title="Cart" count={cart.count}>
                        <button onClick={() => cart.append("tea")}>Add</button>
                    </Card>
                    {["a", "b"].map { t in <Card title={t}>{t}</Card> }}
                    <Missing />
                </section>
            )
        }

        func Missing() -> LynNode {
            return (<p>here</p>)
        }
        """
    ]

    func testComponentGraph() throws {
        let (project, dir) = try project(Self.files)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let graph = project.graph()
        XCTAssertEqual(graph["problems"]?.arrayValue?.count, 0, "\(graph["problems"] ?? .null)")
        let list = graph["components"]?.arrayValue ?? []
        XCTAssertEqual(list.compactMap { $0["id"]?.stringValue }, ["Card", "Unused", "Index", "Missing", "Layout"], "by file, then line")
        var byId: [String: LynValue] = [:]
        for c in list { byId[c["id"]?.stringValue ?? ""] = c }

        let card = try XCTUnwrap(byId["Card"])
        XCTAssertEqual(card["kind"], "component")
        XCTAssertEqual(card["file"], "ui/components/card.lyns")
        XCTAssertEqual(card["line"], 1)
        XCTAssertEqual(card["route"], .null)
        XCTAssertEqual(card["props"], [
            .object([("name", "title"), ("type", "String"), ("required", true), ("default", .null)]),
            .object([("name", "count"), ("type", "Int"), ("required", false), ("default", "0")]),
            .object([("name", "note"), ("type", "String?"), ("required", false), ("default", "nil")]),
            .object([("name", "children"), ("type", "LynNode"), ("required", true), ("default", .null)])
        ])
        XCTAssertEqual(card["contexts"], [])

        let index = try XCTUnwrap(byId["Index"])
        XCTAssertEqual(index["kind"], "page")
        XCTAssertEqual(index["route"], "/")
        XCTAssertEqual(index["layouts"], ["Layout"])
        XCTAssertEqual(index["renders"], [
            .object([("component", "Card"), ("tag", "Card"), ("props", ["title", "count", "children"]), ("line", 5)]),
            .object([("component", "Card"), ("tag", "Card"), ("props", ["title", "children"]), ("line", 8)]),
            .object([("component", "Missing"), ("tag", "Missing"), ("props", []), ("line", 9)])
        ], "tags inside {...} count too")
        XCTAssertEqual(index["contexts"], [.object([("id", "client:cart"), ("key", "cart"), ("kind", "client"), ("access", "write"), ("variable", "cart")])], "a handler changes it")

        let layout = try XCTUnwrap(byId["Layout"])
        XCTAssertEqual(layout["kind"], "layout")
        XCTAssertEqual(layout["contexts"], [
            .object([("id", "client:cart"), ("key", "cart"), ("kind", "client"), ("access", "read"), ("variable", "cart")]),
            .object([("id", "server:locale"), ("key", "locale"), ("kind", "server"), ("access", "read")])
        ])
        XCTAssertEqual(byId["Missing"]?["kind"], "component", "a second component in a page's file is no page")

        let contexts = graph["contexts"]?.arrayValue ?? []
        XCTAssertEqual(contexts.compactMap { $0["id"]?.stringValue }, ["client:cart", "server:locale"])
        XCTAssertEqual(contexts[0]["default"], "[]")
        XCTAssertEqual(contexts[0]["writers"], ["Index"])
        XCTAssertEqual(contexts[0]["readers"], ["Index", "Layout"])
        XCTAssertEqual(contexts[1]["writers"], ["app/bootstrap.swift"], "the bootstrap file sets it")
        XCTAssertEqual(contexts[1]["readers"], ["Layout"])

        // An unknown tag has no component; a broken file is reported and the rest is still drawn
        try "func Broken() -> LynNode {\n    return (<div>)\n}\n".write(toFile: dir + "/ui/components/broken.lyns", atomically: true, encoding: .utf8)
        let again = project.graph()
        let problems = again["problems"]?.arrayValue ?? []
        XCTAssertEqual(problems.count, 1, "\(problems)")
        XCTAssertEqual(problems.first?["file"], "ui/components/broken.lyns")
        XCTAssertEqual(again["components"]?.arrayValue?.count, 5)

        // A file that doesn't compile keeps its route and its contexts, and says what is wrong
        let indexFile = dir + "/ui/pages/index.lyns"
        try (Self.files["ui/pages/index.lyns"]! + "\nfunc Other() -> String {\n    return \"x\"\n}\n").write(toFile: indexFile, atomically: true, encoding: .utf8)
        let third = project.graph()
        XCTAssertTrue((third["problems"]?.arrayValue ?? []).contains { $0["file"] == "ui/pages/index.lyns" }, "\(third["problems"] ?? .null)")
        let page = third["components"]?.arrayValue?.first { $0["id"] == "Index" }
        XCTAssertEqual(page?["kind"], "page")
        XCTAssertEqual(page?["contexts"]?[0]?["access"], "write")
    }

    func testStudioHasTheComponentsTab() throws {
        let (project, dir) = try project(Self.files)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let app = LynApp(project: project)
        _ = try app.enableStudio()
        let tester = AppTester(app)
        try tester.get("/_lyn/studio").assertOk()
            .assertSee("data-tab=\"graph\"")
            .assertSee("window.LynGraph = { mount, layout };")
        let res = tester.get("/_lyn/studio/api/graph")
        try res.assertOk()
        let data = try res.json()
        XCTAssertEqual(data["components"]?.arrayValue?.filter { $0["kind"] == "page" }.count, 1)
        XCTAssertEqual(data["problems"]?.arrayValue?.count, 0)
    }
}
