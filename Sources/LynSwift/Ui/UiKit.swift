import Foundation

// MARK: - Semantic Z-Index Layer Manager (exact SSR + browser parity with runtime/swift.js)

public enum ZIndex {
    public static let defaultLayers: [String: Int] = [
        "base": 0,
        "sticky": 100,
        "dropdown": 200,
        "overlay": 300,
        "drawer": 400,
        "modal": 500,
        "popover": 600,
        "toast": 700,
        "tooltip": 800
    ]

    private struct State {
        var layers: [String: Int] = ZIndex.defaultLayers
        var stacks: [String: [Int]] = [:]
    }

    private static let state = Locked(State())

    public static func reset() {
        state.withLock { $0 = State() }
    }

    public static func configure(_ custom: [String: Int], replace: Bool = false) {
        state.withLock { st in
            if replace { st.layers = custom }
            else { for (k, v) in custom { st.layers[k] = v } }
        }
    }

    public static func layer(_ name: String = "base", offset: Int = 0) -> Int {
        state.withLock { ($0.layers[name] ?? 0) + offset }
    }

    @discardableResult
    public static func next(_ layer: String = "modal") -> Int {
        state.withLock { st in
            let base = st.layers[layer] ?? 500
            let top = st.stacks[layer]?.max() ?? base
            let val = top + 1
            st.stacks[layer, default: []].append(val)
            return val
        }
    }

    public static func current(_ layer: String = "modal") -> Int {
        state.withLock { st in
            let base = st.layers[layer] ?? 500
            return st.stacks[layer]?.max() ?? base
        }
    }

    @discardableResult
    public static func release(_ layer: String, value: Int) -> Bool {
        state.withLock { st in
            guard var stack = st.stacks[layer], let idx = stack.lastIndex(of: value) else { return false }
            stack.remove(at: idx)
            st.stacks[layer] = stack
            return true
        }
    }

    public static func stack(_ layer: String) -> [Int] {
        state.withLock { $0.stacks[layer] ?? [] }
    }

    public static func cssVars(selector: String = ":root") -> String {
        let pairs = state.withLock { st in
            st.layers.keys.sorted { (st.layers[$0] ?? 0) < (st.layers[$1] ?? 0) }
                .map { "--z-\($0):\(st.layers[$0] ?? 0);" }
        }
        return "\(selector){\(pairs.joined())}"
    }
}

public func zIndex(_ layer: String = "base", offset: Int = 0) -> Int { ZIndex.layer(layer, offset: offset) }
public func z_index(_ layer: String = "base", offset: Int = 0) -> Int { ZIndex.layer(layer, offset: offset) }
public func zIndexNext(_ layer: String = "modal") -> Int { ZIndex.next(layer) }
public func z_index_next(_ layer: String = "modal") -> Int { ZIndex.next(layer) }
public func zIndexCurrent(_ layer: String = "modal") -> Int { ZIndex.current(layer) }
public func zIndexRelease(_ layer: String, value: Int) -> Bool { ZIndex.release(layer, value: value) }

// MARK: - Built-in UIKit (`DataTable`, `Pagination`, `VirtualList`) & Portable `.lyn-ui.json` Bundles

public struct UiComponentSpec: Sendable {
    public let name: String
    public let description: String
    public let tags: [String]
    public let source: String
}

public enum UiKit {
    public static let schema = "lyn-ui/v1"

    public static func catalog() -> [UiComponentSpec] {
        [
            UiComponentSpec(
                name: "DataTable",
                description: "Rows with a search box, columns to sort by and pages, in the browser.",
                tags: ["table", "search", "sort", "pagination"],
                source: dataTableSource
            ),
            UiComponentSpec(
                name: "Pagination",
                description: "Links to the pages of a list, without JavaScript.",
                tags: ["pagination", "navigation", "static"],
                source: paginationSource
            ),
            UiComponentSpec(
                name: "VirtualList",
                description: "A long list that scrolls, with a search box: only the lines in view are in the page.",
                tags: ["virtual", "list", "performance"],
                source: virtualListSource
            )
        ]
    }

    public static func get(_ name: String) -> UiComponentSpec? {
        catalog().first { $0.name.lowercased() == name.lowercased() }
    }

    @discardableResult
    public static func add(_ name: String, toProjectDir projectDir: String, force: Bool = false) throws -> String {
        if name.lowercased() == "crudpanel" { throw LynFrameworkError("There is no CrudPanel: `lyns make:crud <Model>` writes a page for a table") }
        guard let spec = get(name) else {
            throw LynFrameworkError("Unknown UIKit component '\(name)'. Available: \(catalog().map(\.name).joined(separator: ", "))")
        }
        let dir = (projectDir as NSString).appendingPathComponent("ui/components")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let dest = (dir as NSString).appendingPathComponent("\(spec.name).lyns")
        if FileManager.default.fileExists(atPath: dest) && !force {
            throw LynFrameworkError("Component already exists at \(dest) (pass --force to overwrite)")
        }
        _ = try FileCompiler.compile(source: spec.source, filePath: dest)
        try spec.source.write(toFile: dest, atomically: true, encoding: .utf8)
        return dest
    }

    public static func exportBundle(
        sourceFile: String,
        name: String? = nil,
        version: String = "1.0.0",
        author: String = "",
        description: String = "",
        tags: [String] = []
    ) throws -> String {
        let source = try String(contentsOfFile: sourceFile, encoding: .utf8)
        let compiled = try FileCompiler.compile(source: source, filePath: sourceFile)
        let bundleName = name ?? compiled.components.first?.name ?? ((sourceFile as NSString).lastPathComponent as NSString).deletingPathExtension
        let obj = OrderedMap([
            ("schema", .string(schema)),
            ("name", .string(bundleName)),
            ("version", .string(version)),
            ("description", .string(description)),
            ("author", .string(author)),
            ("license", .string("MIT")),
            ("tags", .array(tags.map { .string($0) })),
            ("components", .array(compiled.components.map { .string($0.name) })),
            ("source", .string(source))
        ])
        return LynValue.object(obj).toJSONString(pretty: true)
    }

    @discardableResult
    public static func installBundle(jsonString: String, toProjectDir projectDir: String, force: Bool = false) throws -> String {
        let parsed = try LynValue.parseJSON(jsonString)
        guard parsed["schema"]?.stringValue == schema,
              let name = parsed["name"]?.stringValue, !name.isEmpty,
              let source = parsed["source"]?.stringValue, !source.isEmpty
        else {
            throw LynFrameworkError("Invalid lyn-ui/v1 component bundle")
        }
        let safeName = name.replacingOccurrences(of: "[^A-Za-z0-9_]", with: "", options: .regularExpression)
        guard !safeName.isEmpty else { throw LynFrameworkError("Invalid bundle component name") }
        let dir = (projectDir as NSString).appendingPathComponent("ui/components")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let dest = (dir as NSString).appendingPathComponent("\(safeName).lyns")
        if FileManager.default.fileExists(atPath: dest) && !force {
            throw LynFrameworkError("Component '\(safeName)' already exists (pass --force to overwrite)")
        }
        _ = try FileCompiler.compile(source: source, filePath: dest)
        try source.write(toFile: dest, atomically: true, encoding: .utf8)
        return dest
    }

    /// A page to find, add, change and delete the rows of a model's table, as a `.lyns` file in `ui/pages`.
    /// - fields: what the form asks for, as (name, type), where the type may end with `:nullable`. Empty: the table's
    ///   columns, from the default database.
    @discardableResult
    public static func generateCrud(
        model: String,
        fields: [(name: String, type: String)] = [],
        projectDir: String,
        isPublic: Bool = false,
        force: Bool = false
    ) throws -> String {
        let letters = model.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        guard letters.first?.isLetter ?? false else { throw LynFrameworkError("'\(model)' isn't a model's name: Post, or a table's: blog_posts") }
        // Post and posts are the table posts; blog_posts stays what it is
        let tables = Db.isConnected() ? try Db.connection().tables() : []
        let snake = model.contains("_") ? model.lowercased() : letters.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1_$2", options: .regularExpression).lowercased()
        let table = tables.first { $0.lowercased() == snake } ?? (snake.hasSuffix("s") ? snake : snake.hasSuffix("y") ? snake.dropLast() + "ies" : snake + "s")
        let name = letters.hasSuffix("ies") ? letters.dropLast(3) + "y" : letters.hasSuffix("s") && !letters.hasSuffix("ss") ? String(letters.dropLast()) : letters
        let plural = name.hasSuffix("y") ? name.dropLast() + "ies" : name.hasSuffix("s") ? name + "es" : name + "s"

        let columns = tables.contains(table) ? try Db.connection().columns(of: table) : []
        var all: [CrudField] = []
        var stamps: [String] = [], hidden: [String] = []
        if fields.isEmpty {
            guard !columns.isEmpty else {
                throw LynFrameworkError("There is no table '\(table)' to read the columns of\(tables.isEmpty ? "" : " (there is \(tables.joined(separator: ", ")))"). Run the migration that makes it first")
            }
            func flag(_ c: [String: LynValue], _ key: String) -> Bool { (c[key]?.intValue ?? 0) != 0 }
            for c in columns {
                let column = c["name"]?.stringValue ?? "", type = (c["type"]?.stringValue ?? "").lowercased()
                let needed = flag(c, "notnull") && (c["dflt_value"] ?? .null).isNull
                if flag(c, "pk") { continue }
                if ["created_at", "updated_at", "deleted_at"].contains(column) {
                    if column == "updated_at" || needed { stamps.append("        clean[\"\(column)\"] = \(type.contains("int") ? ".int(Int64(Date().timeIntervalSince1970))" : ".string(ISO8601DateFormatter().string(from: Date()))")") }
                } else if column.lowercased().contains(/password|secret|token|hash/) { hidden.append(column) } else { all.append(CrudField(column, type, needed: flag(c, "notnull"))) }
            }
            guard columns.contains(where: { $0["name"]?.stringValue == "id" }) else { throw LynFrameworkError("The table '\(table)' has no column 'id', which the page finds its rows by") }
        } else {
            for f in fields {
                guard f.name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil else { throw LynFrameworkError("'\(f.name)' isn't a column's name") }
                all.append(CrudField(f.name, f.type.lowercased(), needed: !f.type.lowercased().hasSuffix("nullable")))
            }
        }
        guard !all.isEmpty else { throw LynFrameworkError("The table '\(table)' has no columns to edit") }

        func lines(_ fields: [CrudField], _ indent: Int, _ line: (CrudField) -> String) -> String {
            fields.map(line).joined(separator: "\n" + String(repeating: " ", count: indent))
        }
        let auth = isPublic ? "" : "@Auth\n"
        let texts = all.filter { $0.kind == .text || $0.kind == .long }
        let rules = lowerFirst(name) + "Rules"
        let search = texts.isEmpty ? "db(\"\(table)\").where(\"id\", search)" : texts.enumerated().map { "\($0.offset == 0 ? "query.where" : ".orWhere")(\"\($0.element.name)\", \"LIKE\", \"%\\(search)%\")" }.joined()
        let source = """
        import Foundation
        import LynSwift

        // Made by `lyns make:crud \(name)`. It is yours now: change it as you like.
        // \(isPublic ? "Everyone can change the rows: put @Auth or @Permission on the functions and the page before others can reach it." : "@Auth lets in whoever is signed in. For fewer people, put @Permission(\"\(table).edit\") in its place.")\(hidden.isEmpty ? "" : "\n// Left out: \(hidden.joined(separator: ", "))")

        private let \(rules): [String: String] = [
            \(lines(all, 4) { "\"\($0.name)\": \"\($0.rules)\"\($0.name == all.last?.name ? "" : ",")" })
        ]

        struct \(name)Page: Codable {
            var rows: [[String: LynValue]] = []
            var total: Int = 0
            var page: Int = 1
            var last: Int = 1
        }

        \(auth)func list\(plural)(search: String, page: Int) throws -> \(name)Page {
            let query = try db("\(table)").select(\((["id"] + all.map(\.name)).map { "\"\($0)\"" }.joined(separator: ", ")))
            if !search.isEmpty { \(texts.isEmpty ? "query.where(\"id\", search)" : search) }
            let found = try query.orderBy("id", "DESC").paginate(page: page, perPage: 20)
            return try LynJson.decode(["rows": found["data"] ?? [], "total": found["total"] ?? 0, "page": found["page"] ?? 1, "last": found["lastPage"] ?? 1])
        }

        /// With id 0 it adds a row.
        \(auth)func save\(name)(id: Int, fields: [String: String]) throws -> Int {
            var given: [String: LynValue] = [:]
            for name in \(rules).keys { given[name] = fields[name].flatMap { $0.isEmpty ? nil : .string($0) } ?? .null }
            \(stamps.isEmpty ? "let" : "var") clean = try validate(given, \(rules))
        \(stamps.filter { $0.contains("updated_at") }.map { $0.dropFirst(4) + "\n" }.joined())    if id > 0 {
                guard try db("\(table)").where("id", id).update(clean) > 0 else { throw RpcError("This row is gone", status: 404) }
                return id
            }
        \(stamps.filter { !$0.contains("updated_at") }.map { $0.dropFirst(4) + "\n" }.joined())    return try db("\(table)").insert(clean)
        }

        \(auth)func delete\(name)(id: Int) throws {
            try db("\(table)").where("id", id).delete()
        }

        @Route("/\(table.replacingOccurrences(of: "_", with: "-"))")
        \(auth)func \(name)Manager() -> LynNode {
            Page.title("\(CrudField.label(table))")
            var list = state(try list\(plural)(search: "", page: 1))
            var search = state("")
            var editing = state(-1) // 0: a new one
            var draft: [String: String] = state([:])
            var problem = state("")

            func load(_ page: Int) {
                do { list = try list\(plural)(search: search, page: page); problem = "" } catch { problem = error.localizedDescription }
            }
            func add() {
                draft = [\(all.filter { $0.kind == .flag }.map { "\"\($0.name)\": \"0\"" }.joined(separator: ", ").nilIfEmpty ?? ":")]
                editing = 0
                problem = ""
            }
            func edit(_ row: [String: LynValue]) {
                draft = [
                    \(lines(all, 12) { "\"\($0.name)\": row[\"\($0.name)\"]?.coercedString ?? \"\"\($0.name == all.last?.name ? "" : ",")" })
                ]
                editing = row["id"]?.intValue ?? 0
                problem = ""
            }
            func save(_ e: Event) {
                e.preventDefault()
                do {
                    _ = try save\(name)(id: editing, fields: draft)
                    editing = -1
                    list = try list\(plural)(search: search, page: list.page)
                    problem = ""
                } catch { problem = error.localizedDescription }
            }
            func remove(_ id: Int) {
                guard confirm("Delete this row?") else { return }
                do {
                    try delete\(name)(id: id)
                    list = try list\(plural)(search: search, page: list.page)
                    problem = ""
                } catch { problem = error.localizedDescription }
            }

            return (
                <main class="crud">
                    <header>
                        <h1>\(CrudField.label(table))</h1>
                        <form onSubmit={(e) => { e.preventDefault(); load(1) }}>
                            <input type="search" aria-label="Search" placeholder="Search" value={search} onInput={(e) => search = e.target.value} />
                            <button>Search</button>
                        </form>
                        <button type="button" onClick={add}>New</button>
                    </header>
                    {!problem.isEmpty ? <p role="alert">{problem}</p> : nil}
                    {editing >= 0 ? (
                        <form class="crud-form" onSubmit={save}>
                            \(lines(all, 20) { $0.input })
                            <button>Save</button>
                            <button type="button" onClick={() => editing = -1}>Cancel</button>
                        </form>
                    ) : nil}
                    <table>
                        <thead><tr><th>Id</th>\(all.filter { $0.kind != .long }.map { "<th>\($0.label)</th>" }.joined())<th></th></tr></thead>
                        <tbody>
                            {list.rows.map { row in
                                <tr key={row["id"]?.intValue ?? 0}>
                                    <td>{row["id"]}</td>
                                    \(lines(all.filter { $0.kind != .long }, 28) { "<td>{\($0.kind == .flag ? "[\"1\", \"true\"].contains(row[\"\($0.name)\"]?.coercedString ?? \"\") ? \"Yes\" : \"No\"" : "row[\"\($0.name)\"]")}</td>" })
                                    <td>
                                        <button type="button" onClick={() => edit(row)}>Edit</button>
                                        <button type="button" onClick={() => remove(row["id"]?.intValue ?? 0)}>Delete</button>
                                    </td>
                                </tr>
                            }}
                        </tbody>
                    </table>
                    <footer>
                        <button type="button" disabled={list.page <= 1} onClick={() => load(list.page - 1)}>Back</button>
                        <span>Page {list.page} of {list.last}, {list.total} rows</span>
                        <button type="button" disabled={list.page >= list.last} onClick={() => load(list.page + 1)}>Next</button>
                    </footer>
                </main>
            )
        }

        """

        let pagesDir = (projectDir as NSString).appendingPathComponent("ui/pages")
        let dest = (pagesDir as NSString).appendingPathComponent("\(name)Manager.lyns")
        if FileManager.default.fileExists(atPath: dest) && !force {
            throw LynFrameworkError("CRUD page already exists at \(dest) (pass --force to overwrite)")
        }
        _ = try FileCompiler.compile(source: source, filePath: dest)
        try FileManager.default.createDirectory(atPath: pagesDir, withIntermediateDirectories: true)
        try source.write(toFile: dest, atomically: true, encoding: .utf8)
        return dest
    }

    private static func lowerFirst(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    /// `title,price:float,notes:text:nullable`
    static func crudFields(_ text: String) -> [(name: String, type: String)] {
        text.split(separator: ",").map { piece in
            let parts = piece.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return (parts.first ?? "", parts.count > 1 ? parts[1] : "string")
        }
    }

    /// A column in the page that make:crud writes.
    private struct CrudField {
        enum Kind { case text, long, whole, number, flag, date }
        let name: String
        let kind: Kind
        let needed: Bool
        let length: String?

        init(_ name: String, _ type: String, needed: Bool) {
            self.name = name
            self.needed = needed
            let n = name.lowercased()
            length = type.firstMatch(of: /char\((\d+)\)/).map { String($0.1) }
            if type.contains("bool") || type.hasPrefix("tinyint(1)") || n.hasPrefix("is_") || n.hasPrefix("has_") { kind = .flag }
            else if type.contains("int") { kind = .whole }
            else if type.contains(/real|floa|doub|num|dec/) { kind = .number }
            else if type == "date" || type == "date:nullable" || n.hasSuffix("_date") || n.hasSuffix("_on") { kind = .date }
            else if length == nil, n.contains(/body|note|descr|content|text|comment|bio|address/) { kind = .long } else { kind = .text }
        }

        static func label(_ name: String) -> String {
            let words = name.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
        var label: String { Self.label(name) }
        var rules: String {
            let first = needed ? "required" : "nullable"
            switch kind {
            case .text: return "\(first)|max:\(length ?? "255")"
            case .long: return "\(first)|max:\(length ?? "20000")"
            case .whole: return first + "|integer"
            case .number: return first + "|numeric"
            case .flag: return first + "|boolean"
            case .date: return first + "|date"
            }
        }
        var input: String {
            let value = "value={draft[\"\(name)\"] ?? \"\"} onInput={(e) => draft[\"\(name)\"] = e.target.value}\(needed ? " required" : "")"
            switch kind {
            case .flag: return "<label><input type=\"checkbox\" checked={draft[\"\(name)\"] == \"1\" || draft[\"\(name)\"] == \"true\"} onChange={(e) => draft[\"\(name)\"] = e.target.checked ? \"1\" : \"0\"} /> \(label)</label>"
            case .long: return "<label>\(label) <textarea \(value)></textarea></label>"
            case .whole: return "<label>\(label) <input type=\"number\" step=\"1\" \(value) /></label>"
            case .number: return "<label>\(label) <input type=\"number\" step=\"any\" \(value) /></label>"
            case .date: return "<label>\(label) <input type=\"date\" \(value) /></label>"
            case .text: return "<label>\(label) <input \(value) /></label>"
            }
        }
    }

    public static let dataTableSource = #"""
    import LynSwift

    /// Rows with a search box, columns to sort by and pages, all in the browser. The page gets only the columns named here.
    ///
    ///     <DataTable rows={try db("users").get()} columns={["name", "email"]} />
    func DataTable(rows: [[String: LynValue]], columns: [String], title: String = "", perPage: Int = 15) -> LynNode {
        let cells: [[String]] = rows.map { row in columns.map { row[$0]?.coercedString ?? "" } }
        let heads: [String] = columns.map { $0.replacingOccurrences(of: "_", with: " ").capitalized }

        var search = state("")
        var sort = state(-1)
        var up = state(true)
        var page = state(1)

        let needle = search.lowercased()
        let found = cells.filter { row in needle.isEmpty || row.contains { $0.lowercased().contains(needle) } }
        let sorted = sort < 0 ? found : found.sorted { a, b in
            let x = up ? a[sort] : b[sort]
            let y = up ? b[sort] : a[sort]
            return Double(x) != nil && Double(y) != nil ? (Double(x) ?? 0) < (Double(y) ?? 0) : x.lowercased() < y.lowercased()
        }
        let last = max(1, (sorted.count + perPage - 1) / perPage)
        let at = min(page, last)

        func by(_ column: Int) {
            up = sort == column ? !up : true
            sort = column
            page = 1
        }

        return (
            <section class="lyn-table">
                <header>
                    {title.isEmpty ? nil : <h3>{title}</h3>}
                    <input type="search" aria-label="Search" placeholder="Search" value={search} onInput={(e) => { search = e.target.value; page = 1 }} />
                </header>
                <table>
                    <thead>
                        <tr>
                            {heads.enumerated().map { i, head in
                                <th aria-sort={sort == i ? (up ? "ascending" : "descending") : "none"}>
                                    <button type="button" onClick={() => by(i)}>{head} {sort == i ? (up ? "↑" : "↓") : ""}</button>
                                </th>
                            }}
                        </tr>
                    </thead>
                    <tbody>
                        {sorted.dropFirst((at - 1) * perPage).prefix(perPage).map { row in <tr>{row.map { cell in <td>{cell}</td> }}</tr> }}
                    </tbody>
                </table>
                <footer>
                    <button type="button" disabled={at <= 1} onClick={() => page = at - 1}>Back</button>
                    <span>{sorted.isEmpty ? "Nothing found" : "Page \(at) of \(last), \(sorted.count) rows"}</span>
                    <button type="button" disabled={at >= last} onClick={() => page = at + 1}>Next</button>
                </footer>
            </section>
        )
    }
    """#

    public static let paginationSource = #"""
    import LynSwift

    /// Links to the pages of a list, without JavaScript. The number comes at the end of `url`.
    ///
    ///     <Pagination page={page} last={12} url="/users?page=" />
    func Pagination(page: Int, last: Int, url: String = "?page=") -> LynNode {
        let last = max(1, last)
        let page = min(max(1, page), last) // it may come from the URL
        let from = max(1, min(page - 2, last - 4))
        let shown = Array(from...min(last, from + 4))
        return (
            <nav class="lyn-pages" aria-label="Pages">
                {page > 1 ? <a href={"\(url)\(page - 1)"} rel="prev">Back</a> : nil}
                {from > 1 ? <a href={"\(url)1"}>1</a> : nil}
                {from > 2 ? <span>…</span> : nil}
                {shown.map { n in <a href={"\(url)\(n)"} aria-current={n == page ? "page" : nil}>{n}</a> }}
                {from + 4 < last - 1 ? <span>…</span> : nil}
                {from + 4 < last ? <a href={"\(url)\(last)"}>{last}</a> : nil}
                {page < last ? <a href={"\(url)\(page + 1)"} rel="next">Next</a> : nil}
            </nav>
        )
    }
    """#

    public static let virtualListSource = #"""
    import LynSwift

    /// A long list that scrolls: of its lines only those in view are in the page. Each is `rowHeight` pixels high.
    ///
    ///     <VirtualList lines={names} />
    func VirtualList(lines: [String], rowHeight: Int = 32, height: Int = 480) -> LynNode {
        var search = state("")
        var top = state(0)

        let needle = search.lowercased()
        let found = lines.filter { needle.isEmpty || $0.lowercased().contains(needle) }
        let first = max(0, min(top / rowHeight, found.count) - 5)
        let shown = found.dropFirst(first).prefix(height / rowHeight + 10)

        return (
            <section class="lyn-list">
                <header>
                    <input type="search" aria-label="Search" placeholder="Search" value={search} onInput={(e) => { search = e.target.value; top = 0 }} />
                    <span>{found.count} of {lines.count}</span>
                </header>
                <div style={"height:\(height)px;overflow-y:auto"} onScroll={(e) => top = Int(e.target.scrollTop)}>
                    <ul style={"height:\(found.count * rowHeight - first * rowHeight)px;margin:0;padding:\(first * rowHeight)px 0 0;list-style:none;overflow:hidden"}>
                        {shown.map { line in <li style={"height:\(rowHeight)px;line-height:\(rowHeight)px;overflow:hidden;white-space:nowrap"}>{line}</li> }}
                    </ul>
                </div>
            </section>
        )
    }
    """#
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
