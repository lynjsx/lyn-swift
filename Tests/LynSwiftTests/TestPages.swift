import Foundation

/// The pages of the app that CompiledAppTests builds.
enum TestPages {
    static let secret = "S3C" + "RET"

    static var files: [String: String] {
        var out = [
            "lyn.json": "{ \"pages\": \"ui/pages\", \"bootstrap\": \"app/bootstrap.swift\" }", "app/bootstrap.swift": bootstrap, "app/words.swift": "func aWord(_ i: Int) -> String { [\"zero\", \"some\"][i] }\n",
            "ui/guards.lyns": guards, "ui/pages/staff/layout.lyns": "import LynSwift\n\n@Auth\nfunc StaffLayout(children: LynNode) -> LynNode { return (<div class=\"staff\">{children}</div>) }\n",
            "ui/pages/staff/index.lyns": "import LynSwift\n\nfunc Staff() -> LynNode { return (<p>staff only</p>) }\n",
            "ui/rows.lyns": rows, "database/migrations/001_notes.sql": "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);\n-- down\nDROP TABLE notes;\n", "ui/pages/home.lyns": home,
            "ui/shared.lyns": shared, "ui/pages/own.lyns": own, "ui/pages/parts.lyns": parts, "ui/pages/parity.lyns": parity, "ui/pages/filled.lyns": filled, "ui/pages/typed.lyns": typed, "ui/pages/shapes.lyns": shapes
        ]
        for (name, c) in conditions {
            out["ui/pages/\(name).lyns"] = "import LynSwift\n\n@Route(\"/\(name)\")\nfunc P\(name)() -> LynNode {\n    var n = state(0)\n\(c.body)\n}\n"
        }
        for (name, body) in secrets {
            out["ui/pages/\(name).lyns"] = "import LynSwift\n\n@Route(\"/\(name)\")\nfunc S\(name)(admin: Bool = false) -> LynNode {\n    var n = state(0)\n    let s = loadSecret()\n\(body)\n}\n"
        }
        return out
    }

    static let shared = """
    import LynSwift

    struct Item: Codable { let id: Int; let label: String; let half: Double; let next: Int? }
    struct Account: Codable { let name: String; let secret: String }
    struct Good: Codable { let name: String; let cost: Double }

    struct Mail: Codable { var sent = false; var tries = 3; var to = ["a"]; var note: String? = nil }
    func refuse() throws -> String { throw RpcError("Full", status: 409, data: ["left": 2]) }
    func loadSecret() -> String { return ["S3C", "RET"].joined() }
    func admin_wipe() -> String { return loadSecret() }
    func uncalled() -> String { return loadSecret() }
    private func hidden() -> String { return loadSecret() }
    @Service("numbers")
    func fetched(n: Int) -> Int { return n * 2 }
    @Admin(group: "Shop")
    func wipeShop() -> String { return "wiped" }
    func shout(text: String) throws -> String { return "HEARD " + text.uppercased() }
    func item(_ id: Int) -> Item { return Item(id: id, label: "#\\(id)", half: Double(id) / 2, next: id > 5 && id != 7 ? id + 1 : nil) }
    func pick(ids: [Int], at: Int = 0) throws -> Item {
        guard at < ids.count else { throw RpcError("No item \\(at)", status: 404) }
        return item(ids[at])
    }

    @Route("POST", "/api/notes")
    func addNote(text: String) throws -> Int64 { return try Queue.dispatch("note", payload: ["text": .string(text)]) }
    @Route("GET", "/api/notes")
    func notes() throws -> [String] { return try Db.table("notes").orderBy("id").get().compactMap { $0["body"]?.stringValue } }

    @Route("GET", "/api/health")
    func health() -> [String: Bool] { return ["ok": true] }

    @Route("GET", "/api/item/{id}")
    func itemJson(id: Int, times: Int = 1) -> Item { return item(id * times) }

    func Secret(text: String) -> LynNode { return (<p id="sec">{text}</p>) }

    @Route("/slowa")
    func SlowA() -> LynNode {
        var n = state(0)
        Page.title("SlowA")
        usleep(3000)
        return (<button onClick={() => n += 1}>{n}</button>)
    }
    @Route("/slowb")
    func SlowB() -> LynNode {
        var n = state(0)
        Page.title("SlowB")
        usleep(3000)
        return (<button onClick={() => n += 1}>{n}</button>)
    }
    @Route("/whole")
    func Whole() -> LynNode {
        var n = state(0)
        let goods = [Good(name: "tea", cost: 1.5)]
        return (<main><button onClick={() => n += 1}>{n}</button><ul>{goods.map { g in <li>{g.name} {n}</li> }}</ul>{n > 9 ? <b>a branch's own text</b> : nil}</main>)
    }
    """

    static let bootstrap = """
    import LynSwift

    struct TeamOnly: MiddlewareProtocol {
        func handle(_ request: Request, next: @escaping @Sendable (Request) throws -> Response) throws -> Response {
            request.header("x-team") == "1" ? try next(request) : Response.text("Not in the team", status: 403)
        }
    }

    func bootstrap(_ app: LynApp) throws {
        Attributes.registerMiddleware("Team", TeamOnly())
        Live.channel("people") { _, _ in true }
        Queue.register("note") { payload, _ in
            try Db.execute("INSERT INTO notes (body) VALUES (?)", [.string(try shout(text: payload["text"]?.stringValue ?? ""))])
        }
        Schedule.call("tick", expression: "* * * * *") { _ = try Queue.dispatch("note", payload: ["text": "tick"], queue: "low") }
        app.routes.addEndpoint(EndpointRoute(pattern: "/signin", name: "signin", params: [RpcParamSpec("may", type: .string)]) { request, args in
            Auth.login(["id": "7", "name": "Ann", "permissions": .array([args["may"] ?? ""])], request: request)
            return Response.text("in")
        })
    }
    """

    /// One of everything, with each guard.
    static let guards: String = {
        var out = "import LynSwift\n\n"
        for (name, guardText) in [("auth", "@Auth"), ("perm", "@Permission(\"p.see\")"), ("rate", "@RateLimit(max: 2, decaySeconds: 600)"), ("team", "@Middleware(\"Team\")")] {
            out += "\(guardText)\nfunc call_\(name)() -> String { return \"through\" }\n"
            out += "@Route(\"GET\", \"/api/g/\(name)\")\n\(guardText)\nfunc url_\(name)() -> String { return \"through\" }\n"
            out += "@Route(\"/g/\(name)\")\n\(guardText)\nfunc Page_\(name)() -> LynNode { return (<p>through</p>) }\n"
        }
        out += """
        @Auth
        func MemberPart() -> LynNode { return (<i>member's part</i>) }
        @Permission("p.see")
        func SeePart() -> LynNode { return (<i>see part</i>) }
        @Auth
        func salaries() -> [String] { return ["ann 100"] }

        @Route("/g/parts")
        func Parts_g() -> LynNode { return (<main>here<MemberPart /><SeePart /></main>) }
        @Route("/g/later")
        func Later_g() -> LynNode {
            var n = state(0)
            return (<main><button id="inc" onClick={() => n += 1}>x</button><p id="label">{n > 0 ? <SeePart /> : nil}</p></main>)
        }
        func pay() -> [String] { return [loadSecret()] }
        @Permission("p.see")
        func Frame(title: String = "", children: LynNode) -> LynNode { return (<section>{title}{children}</section>) }
        @Auth
        func Members(children: LynNode) -> LynNode { return (<section>{children}</section>) }
        @Permission("p.see")
        func Pays(list: [String]) -> LynNode { return (<b>{list.joined(separator: ",")}</b>) }
        @Route("/g/frames")
        func Frames_g(which: String = "") -> LynNode {
            var n = state(0)
            let a = pay()
            let b = pay()
            let c = pay()
            let d = pay()
            return (<main><button id="inc" onClick={() => n += 1}>{n}</button>
                <Frame title="of those who may"><i id="label">{n}: {a.map { x in <u>{x}{n}</u> }}</i></Frame>
                <Members>{b.map { x in <u>{x}{n}</u> }}</Members>
                <Pays list={c.filter { !$0.isEmpty && n >= 0 }} />
                {n >= 0 ? <Frame><u>{d.first ?? ""}</u></Frame> : nil}
            </main>)
        }
        @Route("/g/live")
        func Live_g() -> LynNode {
            var rows: [String] = live(salaries())
            return (<ul>{rows.map { r in <li>{r}</li> }}</ul>)
        }
        @Route("/g/calls")
        func Calls_g() -> LynNode {
            var out = state("")
            return (<main>{out}
                <button onClick={() => out = call_auth()}>a</button><button onClick={() => out = call_perm()}>b</button>
                <button onClick={() => out = call_rate()}>c</button><button onClick={() => out = call_team()}>d</button>
            </main>)
        }
        """
        return out
    }()

    /// Rows with more than the page shows.
    static let hash = "pbk" + "df2-of-ann"
    static let rows: String = {
        func page(_ name: String, _ body: String, _ list: String) -> String {
            """

            @Route("/rows/\(name)")
            func Rows_\(name)(admin: Bool = false) -> LynNode {
                var n = state(0)
            \(body)
                return (<main><button id="inc" onClick={() => n += 1}>{n}</button><ul id="label">\(list)</ul></main>)
            }

            """
        }
        return """
        import LynSwift

        struct Person: Codable { let name: String; let age: Int; let hash: String; let boss: Boss }
        struct Boss: Codable { let name: String; let hash: String }
        func ph() -> String { return ["pbk", "df2-of-ann"].joined() }
        func people() -> [Person] { return [Person(name: "Ann", age: 31, hash: ph(), boss: Boss(name: "Bo", hash: ph()))] }
        func table() -> [[String: LynValue]] { return [["name": "Ann", "age": 31, "hash": .string(ph()), "boss": ["name": "Bo", "hash": .string(ph())]]] }
        func json() -> LynValue { return ["rows": .array(table().map { .object($0) }), "hash": .string(ph())] }
        func PersonRow(p: Person, n: Int) -> LynNode { return (<li>{p.name} {n}</li>) }

        """
        + page("direct", "    let all = people()", "{all.map { p in <li>{p.name} {n}</li> }}")
        + page("local", "    let all = people()\n    let some = all.filter { $0.age > n }.sorted { $0.name < $1.name }", "{some.map { p in <li>{p.name} {n}</li> }}")
        + page("nested", "    let all = people()", "{all.map { p in <li>{p.boss.name == \"Bo\" ? p.name : \"?\"} {n}</li> }}")
        + page("cond", "    let all = people()", "{all.map { p in <li>{p.name} {n}{admin ? p.hash : \"\"}</li> }}")
        + page("first", "    let all = people()", "{n >= 0 ? all.first?.name ?? \"\" : \"\"} {n}")
        + page("stated", "    var all = state(people())", "{all.map { p in <li>{p.name} {n}</li> }}")
        + page("lived", "    var all = live(people())", "{all.map { p in <li>{p.name} {n}</li> }}")
        + page("child", "    let all = people()", "{all.map { p in <PersonRow p={p} n={n} /> }}")
        + page("dict", "    let all = table()", "{all.map { p in <li>{p[\"name\"]?.stringValue ?? \"\"} {n}</li> }}")
        + page("dictlocal", "    let all = table()\n    let one = n >= 0 ? all[0] : all[0]", "{one[\"name\"]} {n}")
        + page("value", "    let all = json()", "{(all[\"rows\"]?.arrayValue ?? []).map { p in <li>{p[\"name\"]} {n}</li> }}")
    }()

    static let home = """
    import LynSwift

    func Home() -> LynNode { return (<main><p>All static.</p><a id="link" href="/counted">go</a></main>) }

    @Route("/counted")
    func Counted() -> LynNode {
        var count = state(0)
        return (<main><button id="inc" onClick={() => count += 1}>more</button><p id="label">{count} items</p>{count > 1 ? <b id="block">{count} of them, many</b> : <b id="block">{count} of them</b>}</main>)
    }
    """

    /// A key for a JSON value of every kind
    static let shapes = """
    import LynSwift

    @Route("/shapes")
    func Shapes() -> LynNode {
        var list: LynValue = state(LynValue.array(["x"]))
        var text: LynValue = state(LynValue.string("ab"))
        var number: LynValue = state(LynValue.int(5))
        var none: LynValue = state(LynValue.null)
        var empty: LynValue = state(LynValue.null)
        var object: LynValue = state(LynValue.object([("a", 1), ("b", 2)]))
        func set() {
            list["k"] = "v"
            text["k"] = "v"
            number["k"] = "v"
            none["k"] = "v"
            object["k"] = "v"
        }
        func drop() {
            list["k"] = nil
            text["k"] = nil
            number["k"] = nil
            object["a"] = nil
            empty["k"] = nil
        }
        return (<main><p id="label">{list.coercedString} {text.coercedString} {number.coercedString} {none.coercedString} {object.coercedString} {empty.isNull ? "still null" : "no"}</p><button id="set" onClick={set}>set</button><button id="drop" onClick={drop}>drop</button></main>)
    }
    """
    static let own = """
    import LynSwift

    @Route("/own")
    func Own() -> LynNode {
        let who = "mine \\(6 * 7)"
        let parts = who.split(separator: " ")
        var msg = state("")
        var one: Item? = state(nil)
        let (data, _, _, _, run) = call(fetched(n: 1 + msg.count / 4), lazy: true)
        return (
            <main>
                <h1>{who} of {parts.count}</h1>
                <button id="rpc" onClick={() => msg = shout("hey")}>rpc</button>
                <button onClick={() => one = try pick(ids: [4])}>pick</button>
                <p id="label">{msg}</p>
                <button id="fetch" onClick={() => run()}>fetch</button>
                <p id="fetched">{data.intValue ?? 0}</p>
                <p>{one?.label ?? "none"}</p>
            </main>
        )
    }
    """

    /// Text areas with a value, in conditions and lists: test/textareas.mjs reads them.
    static let filled = """
    import LynSwift

    struct Line: Codable { let id: Int; let text: String }

    @Route("/filled")
    func Filled() -> LynNode {
        var t = state("saved text")
        var lines: String? = state("\\nsecond\\nthird")
        var none: String? = state(nil)
        var own: String? = state("its own")
        var n = state(0)
        var shown = state(true)
        let rows = state([Line(id: 1, text: "one"), Line(id: 2, text: "two")])
        return (
            <form>
                <p>{shown ? <b>{n}<textarea class="value" value={t} onInput={e => t = e.target.value}></textarea></b> : <i>closed</i>}</p>
                <p>{shown ? <b>{n}<textarea class="lines" value={lines}></textarea><textarea class="empty" value={none}></textarea></b> : nil}</p>
                <p>{shown ? <b>{n}<textarea class="child">{t}</textarea><textarea class="both" value={t}>child {n}</textarea></b> : nil}</p>
                <p>{own != nil ? <textarea class="own" value={own}></textarea> : <textarea class="own">child {n}</textarea>}</p>
                <div>{rows.map { r in <p key={r.id}>{r.text}<textarea class={"row\\(r.id)"} value={r.text}></textarea></p> }}</div>
                <div>{shown ? <section><b>x</b><i>{n}</i>{t != "" ? <u><textarea class="hole" value={t}></textarea><textarea class="holechild">{t}</textarea></u> : nil}</section> : nil}</div>
                <textarea class="outside" value={t}></textarea>
                <b id="n">{n}</b>
                <button type="button" id="again" onClick={() => n += 1}>again</button>
                <button type="button" id="change" onClick={() => { t = "new"; lines = nil; none = "x"; own = "also" }}>change</button>
                <button type="button" id="none" onClick={() => own = nil}>none</button>
                <button type="button" id="toggle" onClick={() => shown = !shown}>toggle</button>
            </form>
        )
    }
    """

    /// Inputs in markup that the browser renders again: test/typed-before.js types into them before the scripts run. (lyn-php's
    /// tests/TypedBeforeTest.php: `keep` and `copy` are the ones that it keeps and builds again. Here the browser keeps both.)
    static let typed = """
    import LynSwift

    @Route("/typed")
    func Typed() -> LynNode {
        var n = state(0)
        let open = state(true)
        var text = state("saved")
        let mail = state("saved@example.com")
        var num = state(5)
        let day = state("2026-01-02")
        let none: String? = state(nil)
        let no = state(false)
        let zero = state(0)
        var yes = state(true)
        let pick = state("a")
        let rows = state([1, 2, 3])
        let empty = state("")
        return (
            <form>
                <p id="n">{n}</p><button type="button" onClick={() => n += 1}>again</button>
                <div>{open ? <p id="mixed">{empty}{none}<b id="bold">b</b> {n} of {num}!{none}<input id="mixed-in" value={text}/></p> : nil}</div>
                <div>{open ? <section>{n}\(fields("keep"))<input id="both-keep" type="radio" name="both" checked={pick == "b"}/></section> : nil}</div>
                <div>{open ? <section><b>x</b><i>{n}</i>{n >= 0 ? <u>\(fields("copy"))<input id="both-copy" type="radio" name="both" checked={pick == "a"}/></u> : nil}</section> : nil}</div>
                <ul>{rows.map { r in <li key={r}><b>{n}</b>{r > 0 ? <u><input id={"row-\\(r)"} type="radio" name="row" checked={r == zero + 1}/></u> : nil}</li> }}</ul>
            </form>
        )
    }
    """
    private static func fields(_ name: String) -> String {
        """
        <input id="{in}-text" value={text} onInput={e => text = e.target.value}/>
        <input id="{in}-search" type="search" value={text}/>
        <input id="{in}-email" type="email" value={mail}/>
        <input id="{in}-number" type="number" value={num} onInput={e => num = Int(e.target.value) ?? 0}/>
        <input id="{in}-range" type="range" value={num}/>
        <input id="{in}-date" type="date" value={day}/>
        <input id="{in}-null" value={none}/>
        <input id="{in}-false" value={no}/>
        <input id="{in}-zero" value={zero}/>
        <input id="{in}-true" value={yes}/>
        <input id="{in}-free" type="range"/>
        <input id="{in}-hidden" type="hidden" value={text}/>
        <input id="{in}-file" type="file"/>
        <input id="{in}-on" type="checkbox" value={text} checked={yes} onChange={e => yes = e.target.checked}/>
        <input id="{in}-off" type="checkbox" value={none} checked={no}/>
        <input id="{in}-left" type="checkbox" checked={yes}/>
        <input id="{in}-alone" type="radio" value={none} checked={yes}/>
        <input id="{in}-a" type="radio" name="{in}" value="a" checked={pick == "a"}/>
        <input id="{in}-b" type="radio" name="{in}" value="b" checked={pick == "b"}/>
        <input id="{in}-c" type="radio" name="{in}" value="c" checked={pick == "c"}/>
        """.replacingOccurrences(of: "{in}", with: name).replacingOccurrences(of: "\n", with: "")
    }

    static let parts = """
    import LynSwift

    func Count(start: Int, label: String = "count") -> LynNode {
        var n = state(start * 2)
        let twice = n * 2
        return (<button id="count" onClick={() => n += 1}>{label} {n}/{twice}</button>)
    }
    func Badge(text: String, hot: Bool = false) -> LynNode {
        return (<span class={hot ? "hot" : "cold"}>{text}</span>)
    }

    @Route("/parts")
    func Parts() -> LynNode {
        var cart: [String: Int] = context("cart", [:])
        var todo: [String] = state(["a"])
        var draft = state("")
        var open = state(false)

        func add() {
            guard !draft.isEmpty else { return }
            todo.append(draft.uppercased())
            draft = ""
        }

        return (
            <main>
                <button id="add" onClick={() => cart["tea"] = (cart["tea"] ?? 0) + 1}>add</button>
                <section id="total">{cart.keys.sorted().joined(separator: ",")} {sum(cart)}</section>
                <input id="draft" value={draft} onInput={(e) => draft = e.target.value} />
                <button id="go" onClick={add}>Add</button>
                <section id="list"><ol id="todo">{todo.enumerated().map { i, t in <li>{i + 1}. {t}<button id={"x\\(i)"} onClick={() => todo.remove(at: i)}>x</button></li> }}</ol></section>
                <button id="open" onClick={() => open.toggle()}>{open ? "Hide" : "Show"}</button>
                {open ? <section id="panel"><Count start={todo.count} /><Badge text={"b\\(cart["tea"] ?? 0)"} /></section> : nil}
            </main>
        )
    }
    """

    /// Swift that the server and the browser must agree on.
    static let expressions = [
        "n / 2", "-7 / (n + 2)", "-7 % (n + 2)", "Double(n) / 4", "Double(n) * 2", "d + 0.1 + 0.2", "d * 1e17", "d / 100000",
        "\"\\(n)-\\(d)-\\(n > 1)\"", "s.uppercased()", "s.count + n", "emoji.count + n", "s.prefix(n)", "s.dropFirst(n)", "s.suffix(n)",
        "n > 1 && d < 1 || n == 0", "max(n, 2)", "min(d, 0.5)", "abs(n - 2)", "formatNumber(d * 12345.5, 2)", "formatNumber(n * 1000)",
        "formatNumber(Double(n) + 0.5)", "String(format: \"%05.1f|%d\", d * 3, n)", "(d * 10).rounded()", "(0.5 - Double(n)).rounded()",
        "xs.map { $0 * n }.reduce(0, +)", "xs.filter { $0 > n }.count", "xs.sorted { $0 > $1 }.map { \"\\($0)\" }.joined(separator: \",\")",
        "xs.contains(n)", "xs.first { $0 > n } ?? -1", "xs.firstIndex(of: n) ?? -1", "words.sorted().joined(separator: \" \")",
        "words.filter { $0 < \"m\" }.count + n", "xs[n]", "Int(\"\\(n)\") ?? -1", "Int(\"x\\(n)\") ?? -1", "Int(d * 10)", "opt ?? \"none\"",
        "opt?.count ?? -n", "n == 1 ? opt ?? \"a\" : \"b\"", "xs.enumerated().map { i, x in \"\\(i)\\(x + n)\" }.joined()", "words.map { $0.count }.max() ?? 0",
        "\"a,b,,c\".components(separatedBy: \",\").count + n", "\" x \\(n) \".trimmingCharacters(in: .whitespaces)",
        "xs.prefix(n).map { \"\\($0)\" }.joined()", "words[n % 3].lowercased().hasPrefix(\"p\")", "clamp(n, 1, 2)", "xs.reversed().map { \"\\($0)\" }.joined()",
        "d", "(words.first ?? \"\") + \"\\(n)\"", "n.description + d.description", "floor(d) + ceil(d)", "xs.allSatisfy { $0 < 9 + n }",
        "\"e\\u{301}\" == accent ? n : -1", "xs + [n] == [3, 1, 2, 5, 3]"
    ]

    static var parity: String {
        """
        import LynSwift

        @Route("/parity")
        func Parity(start: Int = 0) -> LynNode {
            var n = state(start)
            let s = "héllo"
            let emoji = "👨‍👩‍👧x"
            let accent = "é"
            let xs = [3, 1, 2, 5]
            let words = ["pear", "Plum", "fig"]
            let d = Double(n) / 4
            let opt: String? = n > 1 ? "some" : nil
            return (<main><button id="inc" onClick={() => n += 1}>inc</button><p id="label">
        \(expressions.map { "{\($0)}; " }.joined())
            </p></main>)
        }
        """
    }

    private static func page(_ label: String, _ handler: String = "n = n + 1") -> String {
        "(<main><button id=\"inc\" onClick={() => \(handler)}>inc</button><p id=\"n\">{n}</p><p id=\"label\">\(label)</p></main>)"
    }

    static let conditions: [(key: String, value: (body: String, want: [String]))] = {
        let two = ["zero", "some", "some"], three = ["zero", "some", "many"], back = ["zero", "some", "zero"]
        return [
            ("asg", ("var label = \"zero\"\nif n > 0 { label = \"some\" }\nreturn \(page("{label}"))", two)),
            ("els", ("let label: String\nif n > 0 { label = \"some\" } else { label = \"zero\" }\nreturn \(page("{label}"))", two)),
            ("ear", ("if n > 0 { return \(page("some")) }\nreturn \(page("zero"))", two)),
            ("both", ("if n > 0 {\n return \(page("some"))\n} else {\n return \(page("zero"))\n}", two)),
            ("mar", ("var label: LynNode = <b>zero</b>\nif n > 0 { label = <b>some</b> }\nreturn \(page("{label}"))", two)),
            ("ttl", ("if n > 0 { Page.title(\"some\") } else { Page.title(\"zero\") }\nreturn \(page("x"))", two)),
            ("ttlret", ("Page.title(\"zero\")\nif n > 1 { return \(page("x")) }\nif n > 0 { Page.title(\"some\") }\nreturn \(page("y"))", back)),
            ("elif", ("var label = \"zero\"\nif n > 1 { label = \"many\" } else if n > 0 { label = \"some\" } else { label = \"zero\" }\nreturn \(page("{label}"))", three)),
            ("nest", ("var label = \"zero\"\nif n > 0 {\n if n > 1 { label = \"many\" } else { label = \"some\" }\n}\nreturn \(page("{label}"))", three)),
            ("ret", ("if n > 0 {\n if n > 1 { return \(page("many")) }\n return \(page("some"))\n}\nreturn \(page("zero"))", three)),
            ("fall", ("var label = \"zero\"\nif n > 0 {\n if n > 1 { return \(page("many")) }\n label = \"some\"\n}\nreturn \(page("{label}"))", three)),
            ("back", ("var label = \"zero\"\nif n > 0 { label = \"some\" }\nreturn \(page("{label}", "n = 1 - n"))", back)),
            ("backr", ("if n > 0 { return \(page("some", "n = 1 - n")) }\nreturn \(page("zero", "n = 1 - n"))", back)),
            ("grd", ("guard n > 0 else { return \(page("zero")) }\nreturn \(page("some"))", two)),
            ("iflet", ("let word: String? = n > 0 ? \"some\" : nil\nvar label = \"zero\"\nif let w = word { label = w }\nreturn \(page("{label}"))", two)),
            ("guardlet", ("let word: String? = n > 0 ? \"some\" : nil\nguard let w = word else { return \(page("zero")) }\nreturn \(page("{w}"))", two)),
            ("plus", ("var label = \"\"\nlabel += n > 0 ? \"so\" : \"ze\"\nlabel += n > 0 ? \"me\" : \"ro\"\nreturn \(page("{label}"))", two)),
            ("ternary", ("return n > 0 ? <main><button id=\"inc\" onClick={() => n += 1}>inc</button><p id=\"label\">some</p></main> : <main><button id=\"inc\" onClick={() => n += 1}>inc</button><p id=\"label\">zero</p></main>", two)),
            ("none", ("let shown = <p id=\"label\">some</p>\nreturn (<main><button id=\"inc\" onClick={() => n = 1 - n}>inc</button>{n > 0 ? shown : nil}</main>)", ["nothing", "some", "nothing"])),
            ("fnc", ("func word(_ k: Int) -> String {\n if k > 1 { return \"many\" }\n return k > 0 ? \"some\" : \"zero\"\n}\nreturn \(page("{word(n)}"))", three)),
            ("hand", ("var label = \"zero\"\nif n > 0 { label = \"some\" }\nvar seen = state(\"zero\")\nreturn (<main><button id=\"inc\" onClick={() => { n += 1; seen = label }}>inc</button><p id=\"label\">{seen}</p></main>)", two)),
            ("idx", ("let names = [\"zero\", \"some\", \"many\"]\nlet label = n < names.count ? names[n] : \"lots\"\nreturn \(page("{label}"))", three)),
            ("append", ("var all = [\"zero\"]\nif n > 0 { all.append(\"some\") }\nreturn \(page("{all.last ?? \"\"}"))", two)),
            ("ifexpr", ("let label = if n > 1 { \"many\" } else if n > 0 { \"some\" } else { \"zero\" }\nreturn \(page("{label}"))", three)),
            ("lines", ("let label = \"\"\"\n  \\(n > 0 ? \"so\" : \"ze\")\\\n  \\(n > 0 ? \"me\" : \"ro\")\n  \"\"\"\nreturn \(page("{label}"))", two)),
            ("keypath", ("let all = [item(1), item(2)]\nlet label = all.filter { $0.id <= n }.map(\\.label).joined(separator: \"+\")\nreturn \(page("{label}"))", ["", "#1", "#1+#2"])),
            ("lets", ("let rows = [2, 1].map { k in\n    let up = n > 0\n    let word = up ? \"so\" : \"ze\"\n    return k == 2 ? word : up ? \"me\" : \"ro\"\n}\nreturn \(page("{rows.joined()}"))", two)),
            ("letsnode", ("return (<main><button id=\"inc\" onClick={() => n += 1}>inc</button><p id=\"label\">{[1].map { k in\n    let up = n >= k\n    return <b>{up ? \"some\" : \"zero\"}</b>\n}}</p></main>)", two)),
            ("listen", ("return (<main onMount={() => { let on = { (e: Event) in n = n + 1 }; document.addEventListener(\"click\", on); return { document.removeEventListener(\"click\", on) } }}><button id=\"inc\">inc</button><p id=\"label\">{n > 0 ? \"some\" : \"zero\"}</p></main>)", two)),
            // Locals that change on the way to where they are read
            ("helpers", ("func add(_ k: Int) {\n _ = fetched(n: 1)\n n += k\n}\nfunc one() {\n add(1)\n}\nreturn (<main><button id=\"inc\" onClick={one}>inc</button><p id=\"label\">{n > 0 ? \"some\" : \"zero\"}</p></main>)", two)),
            ("slices", ("let word = \"some more\".prefix(4)\nlet all = [\"zero\", \"one\"].prefix(1)\nreturn \(page("{n > 0 ? String(word) : all.joined()}"))", two)),
            ("ownswift", ("let word = aWord(1)\nvar label = state(aWord(0))\nreturn \(page("{n > 0 ? word : label}"))", two)),
            ("shallow", ("return \(page("{n > 0 ? \"some\" : \"zero\"}", "{ n += 1; navigate(\"/shallow?n=1\", shallow: true) }"))", two)),
            ("asks", ("return (<main><button id=\"inc\" onClick={() => { if window.confirm(\"Sure?\") { n += 1 } }}>inc</button><p id=\"label\">{n > 0 ? \"some\" : \"zero\"}</p></main>)", two)),
            ("asksguard", ("return (<main><button id=\"inc\" onClick={() => { guard confirm(\"Sure?\"), Bool(window.confirm(\"Really?\")) else { return }; n += 1 }}>inc</button><p id=\"label\">{n > 0 ? \"some\" : \"zero\"}</p></main>)", two)),
            ("asksnot", ("return (<main><button id=\"inc\" onClick={() => { if n > 5 || !window.confirm(\"Sure?\") { return }; n += 1 }}>inc</button><p id=\"label\">{n > 0 ? \"some\" : \"zero\"}</p></main>)", two)),
            ("untyped", ("var one = state(Mail())\nreturn \(page("{one.sent ? \"some\" : \"zero\"}", "one.sent = one.tries + one.to.count == 4"))", two)),
            ("caught", ("var said = state(\"zero\")\nreturn (<main><button id=\"inc\" onClick={() => { do { _ = try refuse() } catch { said = \"\\(error.status ?? 0) \\(error.data[\"left\"]?.intValue ?? 0) \\(error.localizedDescription)\" } }}>inc</button><p id=\"label\">{said}</p></main>)", ["zero", "409 2 Full", "409 2 Full"])),
            ("caughtas", ("var said = state(\"zero\")\nreturn (<main><button id=\"inc\" onClick={() => { do { _ = try refuse() } catch let e as RpcError { said = e.status == 409 ? \"some\" : \"zero\" } catch { said = \"other\" } }}>inc</button><p id=\"label\">{said}</p></main>)", two)),
            ("each", ("var sum = 0\n[3, 4].forEach { sum += $0 }\nreturn \(page("{n > 0 ? \"\\(sum)\" : \"zero\"}"))", ["zero", "7", "7"])),
            ("pop", ("var xs = [\"some\", \"x\"]\nlet last = xs.popLast()\nreturn \(page("{n > 0 && last == \"x\" ? xs.joined() : \"zero\"}"))", two)),
            ("mutfn", ("var word = \"x\"\nfunc set() { word = \"some\" }\nset()\nreturn \(page("{n > 0 ? word : \"zero\"}"))", two)),
            ("field", ("var d: [String: [String]] = [\"a\": []]\nd[\"a\"]?.append(\"some\")\nreturn \(page("{n > 0 ? d[\"a\"]?.joined() ?? \"\" : \"zero\"}"))", two)),
            ("chain", ("let one = item(3)\nvar label = \"zero\"\nif one.id == 4 { label = \"x\" } else if n > 0 && one.label == \"#3\" { label = \"some\" }\nreturn \(page("{label}"))", two)),
            // Props and the server decide which return applies, and each comes alive
            ("island", ("let vip = [1, 2].count == 2\nif vip { return \(page("{n > 0 ? \"some\" : \"zero\"}")) }\nreturn (<p>no</p>)", two)),
            ("loop", ("var label = \"\"\nfor part in [\"ze\", \"ro\"] { label += part }\nif n > 0 { label = \"some\" }\nreturn \(page("{label}"))", two)),
            ("swi", ("var label = \"\"\nswitch 2 + 2 {\ncase 4: label = \"zero\"\ndefault: label = \"other\"\n}\nif n > 0 { label = \"some\" }\nreturn \(page("{label}"))", two)),
            ("ifcase", ("let m: Int? = 4\nvar label = \"x\"\nif case .some(let k) = m, k == 4 { label = \"zero\" }\nif n > 0 { label = \"some\" }\nreturn \(page("{label}"))", two))
        ]
    }()

    static let secrets: [(key: String, value: String)] = {
        let inc = "<button id=\"inc\" onClick={() => n = n + 1}>inc</button>"
        func show(_ x: String) -> String { "return (<main>\(inc)<p id=\"sec\">{\(x)}</p></main>)" }
        func ret(_ x: String) -> String { "return <main>\(inc)<p id=\"sec\">\(x)</p></main>" }
        let use = "var v = \"no\"\nif show { v = s }\n" + show("v")
        return [
            ("tern", show("admin && n > 0 ? s : \"no\"")), ("tern2", show("n > 0 && admin ? s : \"no\"")), ("tern3", show("n > 0 ? (admin ? s : \"no\") : \"no\"")),
            ("guardret", "if !admin { return <p onClick={() => n += 1}>denied {n}</p> }\nif n > 0 { \(ret("{s}")) }\n\(ret("no"))"),
            ("mixret", "if admin && n > 0 { \(ret("{s}")) }\n\(ret("no"))"), ("mixret2", "if n > 0 && admin { \(ret("{s}")) }\n\(ret("no"))"),
            ("twice", "if n > 0 && !admin { \(ret("denied")) } else if n > 0 { \(ret("{s}")) }\n\(ret("no"))"),
            ("twiceval", "var v = \"no\"\nif n > 0 && !admin { v = \"denied\" } else if n > 0 { v = s }\n" + show("v")),
            ("twicecmp", "var v = \"no\"\nif n >= 1 && !admin { v = \"denied\" } else if !(n < 1) { v = s }\n" + show("v")),
            ("label", "var v = \"no\"\nif admin { v = n > 0 ? s : \"no\" }\n" + show("v")),
            ("later", "if n > 0 { if !admin { \(ret("denied")) } }\nvar v = \"no\"\nif n > 0 { v = s }\n" + show("v")),
            ("assigned", "var show = false\nif admin { show = n > 0 }\n" + use), ("flagelse", "let show: Bool\nif admin { show = n > 0 } else { show = false }\n" + use),
            ("flagreset", "var show = n > 0\nif !admin { show = false }\n" + use), ("flagsteps", "var show = n > 0\nshow = show && admin\n" + use),
            ("flaglocal", "let show = admin && n > 0\n" + use), ("flagtern", "let show = admin ? n > 0 : false\nlet v = show ? s : \"no\"\n" + show("v")),
            ("flagtwo", "let a = admin && n > 0\nlet show = a\n" + use),
            ("hidenot", "let hide = !admin || n == 0\nvar v = \"no\"\nif !hide { v = s }\n" + show("v")), ("hideinl", "var v = \"no\"\nif !(!admin || n == 0) { v = s }\n" + show("v")),
            ("hide", "var hide = false\nif !admin { hide = true } else if n == 0 { hide = true }\nvar v = \"no\"\nif !hide { v = s }\n" + show("v")),
            ("early", "var show = n > 0\nif !admin { show = false }\nif !show { return <main>\(inc)<i>{n}</i></main> }\nlet v = s\n" + show("v")),
            ("eqtrue", "let show = admin && n > 0\nvar v = \"no\"\nif show == true { v = s }\n" + show("v")), ("nefalse", "let show = admin && n > 0\nvar v = \"no\"\nif false != show { v = s }\n" + show("v")),
            ("eqfalse", "let show = admin && n > 0\nif show == false { \(ret("no")) }\n" + show("s")),
            ("overwrite", "var v = n > 0 ? s : \"no\"\nif !admin { v = \"hidden\" }\n" + show("v")),
            ("guarded", "guard admin else { \(ret("denied {n}")) }\n" + show("n > 0 ? s : \"no\"")),
            ("secstate", "var key = state(s)\nif !admin { return <main>\(inc)<p>{n}</p></main> }\n" + show("n > 0 ? key : \"no\"")),
            ("handler", "var m = state(\"no\")\nreturn (<main>\(inc){admin ? <button id=\"b\" onClick={() => m = s}>b</button> : nil}<p id=\"sec\">{n > 0 ? m : \"no\"}</p></main>)"),
            ("handif", "var m = state(\"no\")\nreturn (<main><button id=\"inc\" onClick={() => { n += 1; if admin { m = s } }}>inc</button><p id=\"sec\">{m}</p></main>)"),
            ("handthen", "var m = state(\"no\")\nlet show = admin && n > 5\nreturn (<main><button id=\"inc\" onClick={() => { n = 9; if show { m = s } }}>inc</button><p id=\"sec\">{m}</p></main>)"),
            ("title", "if n > 0 && admin { Page.title(s) }\n" + show("n")), ("titleret", "if !admin { \(ret("{n}")) }\nif n > 0 { Page.title(\"t \" + s) }\n" + show("n")),
            ("attr", "return (<main>\(inc)<p id=\"sec\" title={admin && n > 0 ? s : \"no\"}>x</p></main>)"),
            ("markup", "var box: LynNode = <i>no</i>\nif admin && n > 0 { box = <b>{s}</b> }\nreturn (<main>\(inc)<div id=\"sec\">{box}</div></main>)"),
            ("child", "return (<main>\(inc){n > 0 && admin ? <Secret text={s} /> : <p id=\"sec\">no</p>}</main>)"),
            ("optional", "let mine: String? = admin ? s : nil\nvar v = \"no\"\nif n > 0 { if let x = mine { v = x } }\n" + show("v")),
            ("fieldof", "let u = Account(name: \"bob\", secret: s)\n" + show("n > 0 ? (admin ? u.secret : u.name) : \"no\"")),
            ("nested", "var v = \"no\"\nif n > 0 {\n if admin {\n  let t = \"<\" + s + \">\"\n  v = t\n }\n}\n" + show("v")),
            ("helper", "func text(_ ok: Bool) -> String { return ok ? s : \"no\" }\nif !admin { \(ret("{n}")) }\n" + show("text(n > 0)")),
            ("list", "let rows = admin ? [s] : []\nreturn (<main>\(inc)<ul>{n > 0 ? rows.map { r in <li>{r}</li> } : []}</ul></main>)")
        ]
    }()
}
