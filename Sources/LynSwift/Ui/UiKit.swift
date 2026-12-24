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

    /// How far the numbers of a layer go, as many as fit below the next one of the default layers. After that they begin
    /// again: neither they nor the memory they take grow for as long as the server runs.
    private static let maxOpen = 99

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
            var val = top + 1
            if val > base + maxOpen { // nothing on the server gives them back: they came from components, one for each page view
                st.stacks[layer] = nil
                val = base + 1
            }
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
    public var version = "1.0.0"
    public let category: String
    public let description: String
    public let tags: [String]
    public let source: String
}

public enum UiKit {
    public static let schema = "lyn-ui/v1"
    /// The largest source of a component to install
    static let maxSource = 512 * 1024

    public static func catalog() -> [UiComponentSpec] {
        [
            UiComponentSpec(
                name: "DataTable", category: "Data",
                description: "Rows with a search box, columns to sort by and pages, in the browser.",
                tags: ["table", "search", "sort", "pagination"],
                source: dataTableSource
            ),
            UiComponentSpec(
                name: "Pagination", category: "Navigation",
                description: "Links to the pages of a list, without JavaScript.",
                tags: ["pagination", "navigation", "static"],
                source: paginationSource
            ),
            UiComponentSpec(
                name: "VirtualList", category: "Data",
                description: "A long list that scrolls, with a search box: only the lines in view are in the page.",
                tags: ["virtual", "list", "performance"],
                source: virtualListSource
            )
        ]
    }

    public static func get(_ name: String) -> UiComponentSpec? {
        catalog().first { $0.name.lowercased() == name.lowercased() }
    }

    /// Puts a component of the kit into the folder for components that lyn.json names. Returns its file.
    @discardableResult
    public static func add(_ name: String, toProjectDir projectDir: String, force: Bool = false) throws -> String {
        if name.lowercased() == "crudpanel" { throw LynFrameworkError("There is no CrudPanel: `lyns make:crud <Model>` writes a page for a table") }
        guard let spec = get(name) else {
            throw LynFrameworkError("Unknown UI component '\(name)'. Available: \(catalog().map(\.name).joined(separator: ", "))")
        }
        return try write(spec.source, name: spec.name, in: LynProject(rootDir: projectDir), force: force)
    }

    /// A component's file as a `.lyn-ui.json` bundle.
    public static func exportBundle(
        sourceFile: String,
        name: String? = nil,
        version: String = "1.0.0",
        author: String = "",
        description: String = "",
        tags: [String] = [],
        project: LynProject? = nil
    ) throws -> String {
        try LynValue.object(bundle(sourceFile, name: name, version: version, author: author, description: description, tags: tags, project: project)).toJSONString(pretty: true)
    }

    /// In a project, the file may use the project's other components: the bundle names them as what it requires.
    static func bundle(
        _ sourceFile: String, name: String?, version: String, author: String, description: String?, tags: [String] = [], project: LynProject?
    ) throws -> OrderedMap {
        let source = try String(contentsOfFile: sourceFile, encoding: .utf8)
        let symbols = project?.declarations().0
        let compiled = try symbols.map { try FileCompiler.compile(source: source, filePath: sourceFile, moduleName: "App", symbols: $0) } ?? FileCompiler.compile(source: source, filePath: sourceFile)
        guard !compiled.components.isEmpty else { throw LynFrameworkError("There is no component in \(sourceFile)") }
        let title = try safeName(name ?? compiled.components.first?.name ?? "")
        let own = Set(compiled.functions.map(\.name))
        var uses: Set<String> = []
        if let symbols {
            for f in compiled.functions { uses.formUnion(LynProject.names(in: f.decl.src, f.decl.body).filter { symbols.functions[$0] != nil && !own.contains($0) }) }
        }
        var out = OrderedMap([
            ("schema", .string(schema)),
            ("name", .string(title)),
            ("version", .string(version)),
            ("description", .string(description ?? "Shareable Lyn UI component (\(title))")),
            ("author", .string(author)),
            ("license", .string("MIT")),
            ("tags", .array((tags.isEmpty ? ["lyn-ui"] : tags).map { .string($0) })),
            ("components", .array(compiled.components.map { .string($0.name) })),
            ("source", .string(source))
        ])
        if !uses.isEmpty { out["requires"] = .array(uses.sorted().map { .string($0) }) }
        return out
    }

    @discardableResult
    public static func installBundle(jsonString: String, toProjectDir projectDir: String, force: Bool = false) throws -> String {
        try install(jsonString, in: LynProject(rootDir: projectDir), force: force)
    }

    static func install(_ json: String, in project: LynProject, force: Bool) throws -> String {
        let parsed: LynValue
        do { parsed = try LynValue.parseJSON(json, maxDepth: 32) } catch { throw LynFrameworkError("Invalid .lyn-ui.json bundle: \(error.localizedDescription)") }
        guard parsed["schema"]?.stringValue == schema else { throw LynFrameworkError("Unsupported UI bundle schema (expected \(schema))") }
        for key in ["name", "source"] where parsed[key]?.stringValue == nil && !(parsed[key] ?? .null).isNull {
            throw LynFrameworkError("The UI bundle's \"\(key)\" must be text")
        }
        guard let source = parsed["source"]?.stringValue, !source.isEmpty else { throw LynFrameworkError("UI bundle is missing component source") }
        return try write(source, name: safeName(parsed["name"]?.stringValue ?? ""), in: project, requires: (parsed["requires"]?.arrayValue ?? []).compactMap(\.stringValue), force: force)
    }

    /// Writes a component that compiles in the project, with the project's others.
    static func write(_ source: String, name: String, in project: LynProject, requires: [String] = [], force: Bool) throws -> String {
        guard source.utf8.count <= maxSource else { throw LynFrameworkError("\(name) is larger than \(maxSource) bytes, the most a component to install may have") }
        let file = SourceFile.target(project.path(project.config.componentsDir), name, project.config.fileExtension)
        // (one at a time: two that declare the same name would both compile, and the project then wouldn't)
        return try project.whileChanging {
            if !force, FileManager.default.fileExists(atPath: file) { throw LynFrameworkError("Component already exists: \(file) (pass --force to overwrite)") }
            do { try project.checkFits(file, source) } catch let e as CompileError {
                let known = project.declarations().0.functions
                let missing = requires.filter { known[$0] == nil }
                if missing.isEmpty { throw e }
                throw LynFrameworkError("\(name) needs \(missing.joined(separator: ", ")), which this project doesn't have: install that first (\(e.message))")
            }
            try Files.write(source, to: file, overwrite: force, what: "Component")
            return file
        }
    }

    static func safeName(_ name: String) throws -> String {
        let clean = name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        guard !name.contains("/"), !name.contains("\\"), !name.contains(".."), let first = clean.first, first.isLetter, clean.count <= 100 else {
            throw LynFrameworkError("Invalid component name: '\(name.prefix(100))'")
        }
        return first.uppercased() + clean.dropFirst()
    }

    /// A page to find, add, change and delete the rows of a model's table, as a `.lyns` file in the folder for pages.
    /// - fields: what the form asks for, as (name, type), where the type may end with `:nullable`. Empty: the table's
    ///   columns, from the default database.
    /// - virtual: one list that scrolls, instead of pages
    @discardableResult
    public static func generateCrud(
        model: String,
        fields: [(name: String, type: String)] = [],
        projectDir: String,
        isPublic: Bool = false,
        virtual: Bool = false,
        force: Bool = false
    ) throws -> String {
        try generate(model: model, fields: fields, in: LynProject(rootDir: projectDir), isPublic: isPublic, virtual: virtual, force: force).file
    }

    /// The page, and the migration for its table when there is no such table.
    static func generateWithTable(model: String, fields: [(name: String, type: String)], in project: LynProject, isPublic: Bool, guardsAccounts: Bool = false, virtual: Bool, force: Bool) throws -> MadeCrud {
        var waiting: String?
        let page = try generate(model: model, fields: fields, in: project, isPublic: isPublic, guardsAccounts: guardsAccounts, virtual: virtual, force: force) { waiting = project.migration(making: $0); return waiting == nil }
        if page.isThere || waiting != nil { return MadeCrud(page: page, migration: nil, waiting: page.isThere ? nil : waiting) }
        return MadeCrud(page: page, migration: try project.newMigration("create_\(page.table)_table", MigrationFile.create(page.table, fields)), waiting: nil)
    }

    /// - makesTable: asked for a table that isn't there: whether a migration is written for it
    static func generate(model: String, fields: [(name: String, type: String)], in project: LynProject, isPublic: Bool, guardsAccounts: Bool = false, virtual: Bool, force: Bool, makesTable: (String) -> Bool = { _ in false }) throws -> CrudPage {
        guard let pages = project.config.pagesDir else { throw LynFrameworkError("lyn.json says that this project has no pages (\"pages\": false)") }
        let page = try CrudPage(model: model, fields: fields, pagesDir: project.path(pages), fileExtension: project.config.fileExtension, isPublic: isPublic, guardsAccounts: guardsAccounts, virtual: virtual, makesTable: makesTable)
        return try project.whileChanging {
            if !force, FileManager.default.fileExists(atPath: page.file) { throw LynFrameworkError("CRUD page already exists: \(page.file) (pass --force to overwrite)") }
            try project.checkFits(page.file, page.source, url: page.path)
            try Files.write(page.source, to: page.file, overwrite: force, what: "CRUD page")
            return page
        }
    }

    /// `title,price:float,notes:text:nullable`
    static func crudFields(_ text: String) -> [(name: String, type: String)] { CrudPage.fields(text) }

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
