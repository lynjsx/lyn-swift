import XCTest
@testable import LynSwift

/// What the browser can't follow is an error at its line, with what to do: never a page that goes stale.
final class CompileErrorTests: LynTestCase {
    private static let shown = "return (<main><button onClick={() => n = n + 1}>{n}</button><p>{label}</p></main>)"

    /// (the component's body from its second line, the line of the error in it, part of the message)
    private let cases: [(body: String, line: Int, message: String)] = [
        ("var label = \"a\"\nfor _ in 0..<n { label += \"x\" }\n\(shown)", 2, "'label' is changed inside `for` here"),
        ("var label = \"a\"\nswitch n {\ncase 0: label = \"z\"\ndefault: label = \"m\"\n}\n\(shown)", 2, "'label' is changed inside `switch` here"),
        ("switch n {\ncase 0: return <p>z</p>\ndefault: return <p>m</p>\n}", 1, "a `return` inside `switch` can't be followed"),
        ("var label = \"\"\n[1, 2].forEach { label += \"\\($0 + n)\" }\n\(shown)", 2, "'label' is changed here"),
        ("var label = \"\"\nif n > 0 { label = load() }\n\(shown)", 2, "load() runs on the server"),
        ("if n > 0 { return <p onClick={() => n = 0}>x</p> }\nlet label = load()\n\(shown)", 2, "load() runs on the server"),
        ("if n > 0 { return <p>x</p> }\nvar k = state(1)\nlet label = k\n\(shown)", 2, "state() comes after a return that depends on state"),
        ("if true { var k = state(1) }\nlet label = 1\n\(shown)", 1, "top level of component"),
        ("n = 4\nlet label = 1\n\(shown)", 1, "'n' is state: change it in an event handler"),
        ("var label = \"a\"\nreturn (<button onClick={() => label = \"b\"}>{n}{label}</button>)", 2, "'label' isn't state"),
        ("let label = Double(n) * 2 + n\n\(shown)", 1, "`+` can't take a Double and an Int"),
        ("let label = n ? \"a\" : \"b\"\n\(shown)", 1, "A condition is a Bool, and this is an Int"),
        ("let label = n || 0\n\(shown)", 1, "A condition is a Bool"),
        ("let m: Int? = n > 1 ? n : nil\nlet label = \"\\(m)\"\n\(shown)", 2, "unwrap it with `??`"),
        ("let label = n * 9007199254740993\n\(shown)", 1, "up to 2^53"),
        ("let label = \"\\(n)\".data(using: .utf8)?.count ?? 0\n\(shown)", 1, "can't run `.data()`"),
        ("let label = (n as Any) is Int ? \"a\" : \"b\"\n\(shown)", 1, "The browser can't run this Swift"),
        ("let label = try? load2(n)\n\(shown)", 1, "The browser can't run this Swift"),
        ("Page.meta(\"a\", \"\\(n)\")\nlet label = 1\n\(shown)", 1, "Page.meta() doesn't follow state"),
        ("let label = 1\nreturn (<button onClick={() => nope()}>{n}{label}</button>)", 2, "There is no function nope()"),
        ("let label = 1\nreturn (<button onClick={() => save(5)}>{n}{label}</button>)", 2, "This is an Int, and save()'s 's' is a String"),
        ("var l = state([\"x\"])\nlet label = 1\nreturn (<button onClick={() => { l[\"k\"] = \"z\" }}>{n}{l.count}</button>)", 3, "An array's index is an Int, and this is a String"),
        ("var d = state([\"a\": 1])\nlet label = 1\nreturn (<button onClick={() => { d[0] = 2 }}>{n}{d.count}</button>)", 3, "This dictionary's keys are Strings, and this is an Int"),
        ("var v: LynValue = state([\"a\": 1])\nlet label = 1\nreturn (<button onClick={() => { v[0] = 2 }}>{n}{v}</button>)", 3, "by a text key only"),
        ("return (<p>{n > 0 && <b>x</b>}</p>)", 1, "condition ? <markup/> : nil"),
        ("return (<main>{n > 0 ? children : nil}</main>)", 1, "can't make this markup again"),
        ("return (<main><Nope /></main>)", 1, "There is no component <Nope>"),
        ("return (<main><Kid nope=\"x\" /></main>)", 1, "<Kid> has no 'nope'"),
        ("return (<main><Kid /></main>)", 1, "<Kid> needs 't'"),
        ("return (<main><Kid t=\"x\" onClick={() => n = 1} /></main>)", 1, "can't take an event handler"),
        ("let u = User(name: \"x\")\nreturn (<main>{[u].map { x in \"\\(n)\" + x.shout }.joined()}</main>)", 2, "no stored property 'shout'"),
        ("let c = Coded(name: \"x\")\nreturn (<main>{[c].map { x in \"\\(n)\" + x.name }.joined()}</main>)", 2, "its own CodingKeys")
    ]

    func testWhatTheBrowserCantFollowIsAnErrorAtItsLine() throws {
        let before = """
        struct User: Codable { let name: String; var shout: String { name.uppercased() } }
        struct Coded: Codable { let name: String; enum CodingKeys: String, CodingKey { case name = "full_name" } }
        func load() -> String { return "s" }
        func load2(_ n: Int) throws -> Int { return n }
        func save(_ s: String) -> Int { return 1 }
        func Kid(t: String) -> LynNode { return (<i>{t}</i>) }
        func T(children: LynNode = "") -> LynNode {
        var n = state(0)

        """
        for c in cases {
            let errors = try check(["ui/a.lyns": before + c.body + "\n}\n"])
            XCTAssertEqual(errors.first?.line, 8 + c.line, "\(c.body)\n\(errors)")
            XCTAssertTrue(errors.first?.message.contains(c.message) ?? false, "\(c.message)\n\(errors)")
        }
    }

    private func check(_ files: [String: String]) throws -> [CompileError] {
        let dir = try CompiledAppTests.write(files)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        return LynProject(rootDir: dir).check()
    }

    func testAGuardThatWouldNeverRunIsAnError() throws {
        for (source, message) in [
            ("@RateLimit(max: 1)\nfunc Part() -> LynNode { return (<p>x</p>) }", "Part is no page or layout"),
            ("@Middleware(\"M\")\nfunc Part() -> LynNode { return (<p>x</p>) }", "Part is no page or layout"),
            ("@Admin(group: \"x\")\nfunc Part() -> LynNode { return (<p>x</p>) }", "@Admin is for functions"),
            ("@Route(\"POST\", \"/x\")\nfunc Part() -> LynNode { return (<p>x</p>) }", "A page answers GET"),
            ("@Auth\nfunc pay() -> Int { return 5 }\n@Route(\"/x\")\nfunc Part() -> LynNode { let p = pay(); return (<p>{p}</p>) }", "no event handler or live() calls pay()"),
            ("@Admin(group: \"x\")\nfunc wipe() -> Int { return 5 }\n@Route(\"/x\")\nfunc Part() -> LynNode { return (<p onClick={() => wipe()}>x</p>) }", "wipe() is for the admin console"),
            ("@RateLimit(max: limit)\nfunc pay() -> Int { return 5 }", "values are written out"),
            ("@RateLimit(maximum: 5)\nfunc pay() -> Int { return 5 }", "@RateLimit has no 'maximum'"),
            ("@Auth\nlet x = 5", "goes in front of a function"),
            ("//lyn:guard x\nfunc pay() -> Int { return 5 }", "no directive //lyn:guard")
        ] {
            let errors = try check(["ui/a.lyns": source + "\n"])
            XCTAssertEqual(errors.count, 1, source)
            XCTAssertTrue(errors.first?.message.contains(message) ?? false, "\(message)\n\(errors)")
        }
        XCTAssertEqual(try check(["ui/a.lyns": "@Auth\nfunc pay() -> Int { return 5 }\n"]), [], "one nobody calls yet")
    }

    func testNamesAreTheProjects() throws {
        let errors = try check(["ui/a.lyns": "func Part() -> LynNode { return (<p>a</p>) }\n", "ui/b.lyns": "\nfunc Part() -> LynNode { return (<p>b</p>) }\n"])
        XCTAssertEqual(errors.map(\.line), [2])
        XCTAssertTrue(errors[0].message.contains("Part is declared in ui/a.lyns:1 too"))
        // A component, a function and a type from other files, also .swift ones
        XCTAssertEqual(try check([
            "ui/a.lyns": "func A() -> LynNode { var n = state(0); let d = dog(); return (<p onClick={() => n = bark(d.age)}>{n}{n > 0 ? <B t=\"x\" /> : nil}{n > 0 ? \"\\([d].map { x in x.name }.joined())\" : \"\"}</p>) }\n",
            "ui/b.lyns": "func B(t: String) -> LynNode { return (<b>{t}</b>) }\nfunc bark(_ n: Int) -> Int { return n }\nfunc dog() -> Dog { return Dog(name: \"d\", age: 1) }\n",
            "app/dog.swift": "struct Dog: Codable { let name: String; let age: Int }\n"
        ]), [])
    }
}
