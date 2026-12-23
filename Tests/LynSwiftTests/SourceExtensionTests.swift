import XCTest
@testable import LynSwift

/// Source files end in .lyns or .lswift: both are read, side by side, and lyn.json says which one the generators write. And
/// two files for one place are an error, whatever they end in.
final class SourceExtensionTests: ServerTestCase {
    private func project(_ files: [String: String], _ settings: String = "") throws -> LynProject {
        LynProject(rootDir: try folder(files.merging(["lyn.json": #"{"sources": {"ui": "App"}\#(settings)}"#]) { a, _ in a }))
    }
    private func problems(_ p: LynProject) -> String { p.check().map(\.message).joined(separator: "\n") }
    private func written(_ root: String, _ ext: String) -> [String] { (FileManager.default.enumerator(atPath: root)?.allObjects as? [String] ?? []).filter { $0.hasSuffix("." + ext) && !$0.hasPrefix(".lyn-cache") }.sorted() }

    func testNames() {
        for (path, name) in [("ui/pages/index.lyns", "ui/pages/index"), ("a.lyns/B.lswift", "a.lyns/B"), ("Two.lyns.lswift", "Two.lyns"), ("Kärtchen.lswift", "Kärtchen"), ("[id].lswift", "[id]")] {
            XCTAssertTrue(SourceFile.isSource(path), path); XCTAssertEqual(SourceFile.withoutExtension(path), name)
        }
        for path in ["Card.swift", "Card.lyns.bak", "Card.lswift~", "Card.lyn-ui.json", "Card.LSWIFT", "lswift", ".lswift", "ui/.lyns", "Cardlswift", "", "x.lyns/", "Card.lswift.txt"] {
            XCTAssertFalse(SourceFile.isSource(path), path); XCTAssertEqual(SourceFile.withoutExtension(path), path)
        }
    }

    func testAProjectOfBoth() throws {
        func card(_ name: String) -> String { "func \(name)(text: String) -> LynNode { var n = state(0)\n return (<b onClick={() => n = n + 1}>\(name): {text} {n}</b>) }\n" }
        let p = try project([
            "ui/pages/layout.lswift": "func Layout(children: LynNode) -> LynNode { return (<main id=\"own\">{children}</main>) }\n",
            "ui/pages/index.lyns": "func Index() -> LynNode { return (<New text=\"from lyns\" />) }\n",
            "ui/pages/blog/[slug].lswift": "func Post(slug: String) -> LynNode { return (<Old text={slug} />) }\n",
            "ui/pages/not_found.lswift": "func NotFound() -> LynNode { return (<p>nothing here</p>) }\n",
            "ui/components/New.lswift": card("New"), "ui/components/Old.lyns": card("Old"), "ui/components/notes.lswift.txt": "not a source", "ui/components/.lswift": "nor this"
        ])
        XCTAssertEqual(problems(p), ""); XCTAssertEqual(p.discoverSourceFiles().count, 6)
        try p.refresh()
        let plan = p.routePlan()
        XCTAssertEqual(plan.pages.map(\.pattern).sorted(), ["/", "/blog/{slug}"]); XCTAssertEqual(plan.rootLayout, "Layout"); XCTAssertEqual(plan.notFound, "NotFound")
        // A rename changes no address and leaves nothing of the old file
        let ui = p.rootDir + "/ui/", generated = p.config.cacheDir + "/generated"
        func made() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: generated).filter { $0.contains("Old") } }
        let old = try made()
        XCTAssertEqual(old.count, 1)
        try FileManager.default.moveItem(atPath: ui + "components/Old.lyns", toPath: ui + "components/Old.lswift")
        try FileManager.default.moveItem(atPath: ui + "pages/index.lyns", toPath: ui + "pages/index.lswift")
        try p.refresh()
        XCTAssertEqual(problems(p), ""); XCTAssertEqual(p.routePlan().pages.map(\.pattern).sorted(), ["/", "/blog/{slug}"])
        let new = try made()
        XCTAssertEqual(new.count, 1); XCTAssertNotEqual(new, old)
        XCTAssertThrowsError(try FileCompiler.compile(source: "func A() -> LynNode { return (<p>x</b>) }", filePath: ui + "A.lswift")) { XCTAssertTrue(($0 as? CompileError)?.file.hasSuffix("A.lswift") ?? false) }
    }

    func testTwoFilesForOnePlace() throws {
        func page(_ name: String, _ params: String = "") -> String { "func \(name)(\(params)) -> LynNode { return (<p>x</p>) }\n" }
        let layout = "(children: LynNode) -> LynNode { return (<main>{children}</main>) }\n"
        for (files, said) in [
            (["ui/pages/about.lyns": page("About"), "ui/pages/about.lswift": page("About")], ["About is declared in ui/pages/about.lswift:1 too"]),
            (["ui/pages/about.lyns": page("About"), "ui/pages/about.lswift": page("Other")], ["Other", "About", "ui/pages/about.lswift", "/about", "only one of them would answer"]),
            (["ui/pages/about.lyns": page("About"), "ui/pages/about/index.lyns": page("AboutIndex")], ["address /about", "ui/pages/about"]),
            (["ui/pages/shop/[id].lyns": page("ById", "id: String"), "ui/pages/shop/[slug].lyns": page("BySlug", "slug: String")], ["address /shop/{slug}", "ById in ui/pages/shop/[id].lyns"]),
            (["ui/pages/a.lyns": page("Aa"), "ui/b.lyns": "@Route(\"/a/\")\n" + page("Bb")], ["address /a", "Bb in ui/b.lyns"]),
            (["ui/a.lyns": "@Route(\"/api/x\")\nfunc one() -> String { return \"1\" }\n@Route(\"/api/x\")\nfunc two() -> String { return \"2\" }\n"], ["two has the address /api/x, and so has one in ui/a.lyns"]),
            (["ui/pages/layout.lyns": "func LayoutA" + layout, "ui/pages/layout.lswift": "func LayoutB" + layout, "ui/pages/index.lyns": page("Index")], ["ui/pages/layout.lswift is the layout of this folder too"]),
            (["ui/pages/not_found.lyns": page("NotFound"), "ui/pages/notfound.lswift": page("Missing")], ["is the page for what isn't found too"])
        ] {
            let p = try project(files), all = problems(p)
            for part in said { XCTAssertTrue(all.contains(part), "\(files.keys.sorted()): \(all)") }
            XCTAssertThrowsError(try p.refresh())
        }
        // Not the same: a number and a text, another method, a folder's own layout
        XCTAssertEqual(problems(try project([
            "ui/pages/shop/[id].lyns": page("ById", "id: Int"), "ui/pages/shop/[slug].lyns": page("BySlug", "slug: String"), "ui/pages/shop/new.lyns": page("New"),
            "ui/pages/layout.lyns": "func LayoutA" + layout, "ui/pages/shop/layout.lswift": "func LayoutB" + layout,
            "ui/api.lyns": "@Route(\"/api/x\")\nfunc one() -> String { return \"1\" }\n@Route(\"POST\", \"/api/x\")\nfunc two() -> String { return \"2\" }\n"
        ])), "")
    }

    func testTheSetting() throws {
        for (setting, ext) in [("", "lyns"), (#", "extension": "lyns""#, "lyns"), (#", "extension": "lswift""#, "lswift")] {
            let p = try project([:], setting)
            XCTAssertEqual(p.config.fileExtension, ext, setting); XCTAssertEqual(problems(p), "", setting)
            XCTAssertEqual(PortInfo.framework(p.config.fileExtension)["fileExt"], .string("." + ext))
        }
        for wrong in [#""swift""#, #"".lswift""#, #""LSWIFT""#, "7", "null", #"["lyns"]"#, #""""#, #""../lyns""#] {
            let p = try project([:], ", \"extension\": " + wrong)
            XCTAssertEqual(p.config.fileExtension, "lyns", wrong); XCTAssertEqual(p.check().filter { $0.message.contains(#""extension" must be "lyns" or "lswift""#) }.count, 1, wrong)
        }
    }

    func testGenerators() throws {
        let p = try project([:], #", "extension": "lswift""#), dir = p.rootDir
        func run(_ args: String...) -> Int32 { CliApplication.run(args: ["lyns"] + args) }
        XCTAssertEqual(run("make", "cards/Tile", dir), 0)
        XCTAssertEqual(run("make", "cards/Badge.lyns", dir), 0, "the project's extension counts")
        XCTAssertEqual(run("make", "cards/Tile", dir), 1)
        try FileManager.default.moveItem(atPath: dir + "/ui/components/cards/Tile.lswift", toPath: dir + "/ui/components/cards/Tile.lyns")
        XCTAssertEqual(run("make", "cards/Tile", dir), 1, "it is there, with the other extension")
        XCTAssertEqual(run("make", "cards/Tile", dir, "--force", "--island"), 0)
        XCTAssertTrue(try String(contentsOfFile: dir + "/ui/components/cards/Tile.lyns", encoding: .utf8).contains("state(0)"), "written over, not beside")
        XCTAssertEqual(written(dir, "lyns"), ["ui/components/cards/Tile.lyns"])
        try FileManager.default.removeItem(atPath: dir + "/ui/components/cards/Tile.lyns")

        XCTAssertEqual(run("ui:add", "DataTable", dir), 0); XCTAssertEqual(run("ui:add", "DataTable", dir), 1)
        XCTAssertTrue(try UiKit.generateCrud(model: "Gadget", fields: UiKit.crudFields("name"), projectDir: dir).hasSuffix("/GadgetManager.lswift"))
        XCTAssertThrowsError(try UiKit.generateCrud(model: "Gadget", fields: UiKit.crudFields("name"), projectDir: dir)) { XCTAssertTrue($0.localizedDescription.contains("GadgetManager.lswift"), $0.localizedDescription) }
        XCTAssertEqual(run("ui:export", dir + "/ui/components/cards/Badge.lswift", "--out=" + dir + "/b.lyn-ui.json"), 0)
        try FileManager.default.removeItem(atPath: dir + "/ui/components/cards/Badge.lswift")
        XCTAssertEqual(run("ui:install", dir + "/b.lyn-ui.json", dir), 0)

        // From a repository, whatever its file ends in
        FullApp.gitHub { url in url.contains("/other/") ? Outbound.HTTPResult(status: 200, headers: [:], body: Data("func Chip() -> LynNode { return (<i>chip</i>) }\n".utf8)) : nil }
        defer { RemoteRegistry.reset() }
        let installed = try RemoteRegistry.install("components/Feedback/StatusBadge/component/StatusBadge.lyns", repo: RemoteRegistry.defaultRepo, branch: "main", commit: nil, in: p, force: false)
        XCTAssertEqual(installed.path, dir + "/ui/components/StatusBadge.lswift")
        let other = try RemoteRegistry.install("other/Chip.lswift", repo: RemoteRegistry.defaultRepo, branch: "main", commit: nil, in: p, force: false)
        XCTAssertEqual(other.path, dir + "/ui/components/Chip.lswift")
        for wrong in ["components/Chip.swift", "components/../Chip.lswift", "Chip.lswift.swift"] { XCTAssertThrowsError(try RemoteRegistry.install(wrong, repo: RemoteRegistry.defaultRepo, branch: "main", commit: nil, in: p, force: false), wrong) }
        XCTAssertEqual(written(dir, "lyns"), [], "nothing with the other extension"); XCTAssertEqual(problems(LynProject(rootDir: dir)), "")
    }

    func testNewApps() throws {
        let dir = try folder()
        for preset in ["--default", "--minimal", "--api", "--saas"] {
            XCTAssertEqual(CliApplication.run(args: ["lyns", "new", dir + "/" + preset, preset, "--ext=lswift"]), 0)
            let p = LynProject(rootDir: dir + "/" + preset)
            XCTAssertEqual(written(p.rootDir, "lyns"), []); XCTAssertFalse(written(p.rootDir, "lswift").isEmpty); XCTAssertEqual(p.config.fileExtension, "lswift"); XCTAssertEqual(problems(p), "", preset)
        }
        for wrong in ["swift", ".lswift", "", "../x", "LYNS"] {
            XCTAssertEqual(CliApplication.run(args: ["lyns", "new", dir + "/wrong", "--ext=" + wrong]), 1, wrong)
            XCTAssertThrowsError(try Scaffold.write(at: dir + "/wrong", ext: wrong)) { XCTAssertEqual($0.localizedDescription, "Unknown extension '\(wrong)': Lyn's source files end in .lyns or .lswift") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/wrong"))
        try Scaffold.write(at: dir + "/usual")
        XCTAssertTrue(try String(contentsOfFile: dir + "/usual/lyn.json", encoding: .utf8).contains("\"components\": \"ui/components\",\n  \"extension\": \"lyns\",\n  \"public\""))
    }

    func testStudioReloadingAndTheEditor() throws {
        let p = try project([
            "ui/pages/index.lyns": "import LynSwift\nfunc Index() -> LynNode { return (<Tag />) }\n", "ui/components/Tag.lswift": "import LynSwift\nfunc Tag() -> LynNode { return (<i>x</i>) }\n", "ui/notes.txt": "a"
        ], #", "extension": "lswift""#), dir = p.rootDir
        let print = { Hmr(project: p).fingerprint().code }
        let before = print()
        try "b, longer".write(toFile: dir + "/ui/notes.txt", atomically: true, encoding: .utf8); XCTAssertEqual(print(), before, "not a source")
        try "import LynSwift\nfunc Tag() -> LynNode { return (<i>changed</i>) }\n".write(toFile: dir + "/ui/components/Tag.lswift", atomically: true, encoding: .utf8); XCTAssertNotEqual(print(), before, "a save is seen")

        let studio = try Studio(project: p, routes: p.routes)
        func ask(_ action: String, _ body: LynValue? = nil) throws -> LynValue {
            let r = studio.handle(Request(method: body == nil ? "GET" : "POST", uri: "/_lyn/studio/api/" + action, headers: ["host": "localhost", "x-lyn-studio": "1", "content-type": "application/json"], body: Data((body ?? .null).toJSONString().utf8), remoteAddr: "127.0.0.1"))
            return try LynValue.parseJSON(r.body)
        }
        XCTAssertEqual(try ask("overview")["framework"]?["fileExt"], ".lswift")
        XCTAssertEqual(try ask("ui/export", ["file": "ui/components/Tag.lswift"])["bundle"]?["name"], "Tag")
        XCTAssertNotNil(try ask("ui/export", ["file": "ui/notes.txt"])["error"])

        let lsp = LspServer(), index = "import LynSwift\nfunc Index() -> LynNode { return (<Tag />) }\n"
        func send(_ method: String, _ id: Int?, _ params: LynValue) -> LynValue? { lsp.handleMessage(["jsonrpc": "2.0", "method": .string(method), "id": id.map { .int(Int64($0)) } ?? .null, "params": params]) }
        _ = send("initialize", 1, ["rootUri": .string(URL(fileURLWithPath: dir).absoluteString)])
        let uri = URL(fileURLWithPath: dir + "/ui/pages/index.lyns").absoluteString, tag = URL(fileURLWithPath: dir + "/ui/components/Tag.lswift").absoluteString
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: index).count, 0)
        _ = send("textDocument/didOpen", nil, ["textDocument": ["uri": .string(uri), "text": .string(index)]])
        let at = send("textDocument/definition", 2, ["textDocument": ["uri": .string(uri)], "position": ["line": 1, "character": 37]])
        XCTAssertTrue(at?.toJSONString().contains("Tag.lswift") ?? false, at?.toJSONString() ?? "-")
        XCTAssertEqual(lsp.diagnostics(uri: tag, text: "import LynSwift\nfunc Tag() -> LynNode { return (<i>x</b>) }\n").count, 1)
    }

    /// The compiled app: pages of both, and an error is at its line of the file as it is called.
    func testAnAppOfBothRuns() throws {
        let dir = try folder() + "/both"
        try Scaffold.write(at: dir, ext: "lswift")
        try "func AboutToo() throws -> LynNode {\n    let n = try Db.query(\"SELECT nothing\")\n    return (<p>{n.count}</p>)\n}\n".write(toFile: dir + "/ui/pages/wrong.lyns", atomically: true, encoding: .utf8)
        try "func Fine() throws -> LynNode {\n    let n = try Db.query(\"SELECT nothing\")\n    return (<p>{n.count}</p>)\n}\n".write(toFile: dir + "/ui/pages/worse.lswift", atomically: true, encoding: .utf8)
        let app = try RunningApp(dir)
        defer { app.stop() }
        let t = app.visitor()
        try t.browser("/").assertSee("Welcome to Lyn Swift").clickText("+").assertNoErrors().run(repoRoot: RunningApp.repo)
        try t.get("/wrong").assertStatus(500).assertSee("wrong.lyns:2"); try t.get("/worse").assertStatus(500).assertSee("worse.lswift:2")
    }
}
