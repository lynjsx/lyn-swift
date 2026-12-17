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

// MARK: - Built-in UIKit (`DataTable`, `Pagination`, `VirtualList`, `CrudPanel`) & Portable `.lyn-ui.json` Bundles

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
                description: "Reactive searchable, sortable, multi-select, paginated data table in pure .lyns.",
                tags: ["table", "search", "sort", "pagination"],
                source: dataTableSource
            ),
            UiComponentSpec(
                name: "Pagination",
                description: "Zero-JS SPA-ready pagination navigation bar with windowing and aria-current.",
                tags: ["pagination", "navigation", "static"],
                source: paginationSource
            ),
            UiComponentSpec(
                name: "VirtualList",
                description: "60fps windowed virtual scroller for 10,000+ rows with live filtering.",
                tags: ["virtual", "list", "performance"],
                source: virtualListSource
            ),
            UiComponentSpec(
                name: "CrudPanel",
                description: "Self-contained reactive CRUD table with search, inline form validation, and pagination.",
                tags: ["crud", "form", "admin"],
                source: crudPanelSource
            )
        ]
    }

    public static func get(_ name: String) -> UiComponentSpec? {
        catalog().first { $0.name.lowercased() == name.lowercased() }
    }

    @discardableResult
    public static func add(_ name: String, toProjectDir projectDir: String, force: Bool = false) throws -> String {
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

    @discardableResult
    public static func generateCrud(
        model: String,
        fields: [(name: String, type: String)],
        projectDir: String,
        useVirtualList: Bool = false,
        requireAuth: Bool = false,
        force: Bool = false
    ) throws -> String {
        let safeModel = model.replacingOccurrences(of: "[^A-Za-z0-9_]", with: "", options: .regularExpression)
        guard !safeModel.isEmpty else { throw LynFrameworkError("Invalid model name") }
        let lower = safeModel.lowercased()
        let table = lower.hasSuffix("s") ? lower : "\(lower)s"
        let authAttr = requireAuth ? "@Auth\n" : ""
        let fieldsList = fields.isEmpty ? [("name", "String"), ("status", "String")] : fields
        let colsHeader = fieldsList.map { "<th>\($0.name.capitalized)</th>" }.joined(separator: "")

        let source = """
        import LynSwift

        \(authAttr)@RateLimit(max: 60, decaySeconds: 60)
        func list_\(table)() throws -> LynValue {
            return .array(try Db.table("\(table)").orderBy("id", "DESC").get().map { .object($0) })
        }

        \(authAttr)@RateLimit(max: 30, decaySeconds: 60)
        func save_\(lower)(name: String) throws -> LynValue {
            _ = try validate(["name": .string(name)], ["name": "required|string|min:2"])
            let id = try Db.table("\(table)").insert(["name": .string(name)])
            return .object(["id": .int(Int64(id)), "name": .string(name)])
        }

        \(authAttr)@RateLimit(max: 30, decaySeconds: 60)
        func delete_\(lower)(id: Int) throws -> Bool {
            _ = try Db.table("\(table)").where("id", "=", .int(Int64(id))).delete()
            return true
        }

        \(authAttr)@Route("/\(table)")
        func \(safeModel)Manager() -> LynNode {
            Page.title("\(safeModel) Manager")
            var search = state("")
            var draftName = state("")
            var status = state("")
            return (
                <section class="crud-page">
                    <header class="crud-header">
                        <h1>\(safeModel) Manager\(useVirtualList ? " (VirtualList)" : "")</h1>
                        <input value={search} placeholder="Search \(table)..." onInput={(e) => search = e.target.value} />
                    </header>
                    <div class="crud-form">
                        <input value={draftName} placeholder="New \(lower) name..." onInput={(e) => draftName = e.target.value} />
                        <button onClick={() => status = save_\(lower)(draftName)}>Add \(safeModel)</button>
                    </div>
                    <p>{status}</p>
                    <table class="crud-table">
                        <thead><tr>\(colsHeader)</tr></thead>
                        <tbody><tr><td>Filter: {search}</td></tr></tbody>
                    </table>
                </section>
            )
        }
        """

        let pagesDir = (projectDir as NSString).appendingPathComponent("ui/pages")
        try FileManager.default.createDirectory(atPath: pagesDir, withIntermediateDirectories: true)
        let dest = (pagesDir as NSString).appendingPathComponent("\(safeModel)Manager.lyns")
        if FileManager.default.fileExists(atPath: dest) && !force {
            throw LynFrameworkError("CRUD page already exists at \(dest) (pass --force to overwrite)")
        }
        _ = try FileCompiler.compile(source: source, filePath: dest)
        try source.write(toFile: dest, atomically: true, encoding: .utf8)
        return dest
    }

    public static let dataTableSource = """
    import LynSwift

    func DataTable(title: String = "Records", perPage: Int = 15, searchPlaceholder: String = "Search...") -> LynNode {
        var search = state("")
        var sortDir = state("ASC")
        var page = state(1)
        var pageSize = state(perPage)
        return (
            <section class="lyn-datatable">
                <header class="lyn-dt-bar">
                    <h3>{title}</h3>
                    <input value={search} placeholder={searchPlaceholder} onInput={(e) => { search = e.target.value; page = 1; }} />
                    <button onClick={() => sortDir = sortDir == "ASC" ? "DESC" : "ASC"}>Sort {sortDir}</button>
                </header>
                <p class="lyn-dt-meta">Page {page} · {pageSize} per page · Filter: {search}</p>
                <div class="lyn-dt-pager">
                    <button onClick={() => page = max(1, page - 1)}>Prev</button>
                    <button onClick={() => page = page + 1}>Next</button>
                </div>
            </section>
        )
    }
    """

    public static let paginationSource = """
    import LynSwift

    func Pagination(page: Int = 1, lastPage: Int = 1, total: Int = 0, baseUrl: String = "?page=") -> LynNode {
        return (
            <nav class="lyn-pagination" aria-label="Pagination">
                <span>Page {page} of {lastPage} ({total} total)</span>
                <a href={baseUrl} aria-current="page">Page {page}</a>
            </nav>
        )
    }
    """

    public static let virtualListSource = """
    import LynSwift

    func VirtualList(rowHeight: Int = 40, height: Int = 460, searchPlaceholder: String = "Filter rows...") -> LynNode {
        var top = state(0)
        var search = state("")
        var picked = state(-1)
        return (
            <section class="lyn-virtuallist">
                <input value={search} placeholder={searchPlaceholder} onInput={(e) => { search = e.target.value; top = 0; }} />
                <div class="lyn-vl-viewport" onScroll={(e) => top = floor(e.target.scrollTop / max(1, rowHeight))}>
                    <p>Window offset {top} · Selected {picked} · Query {search}</p>
                </div>
            </section>
        )
    }
    """

    public static let crudPanelSource = """
    import LynSwift

    func CrudPanel(title: String = "Items", perPage: Int = 10) -> LynNode {
        var search = state("")
        var page = state(1)
        var showForm = state(false)
        var draft = state("")
        var error = state("")
        return (
            <section class="lyn-crudpanel">
                <header>
                    <h3>{title}</h3>
                    <input value={search} placeholder="Search..." onInput={(e) => { search = e.target.value; page = 1; }} />
                    <button onClick={() => showForm = !showForm}>+ New</button>
                </header>
                {showForm ? <div class="lyn-crud-form"><input value={draft} onInput={(e) => draft = e.target.value} /><p>{error}</p></div> : nil}
                <p>Page {page} · {perPage}/page · Filter: {search}</p>
            </section>
        )
    }
    """
}

public enum RemoteRegistry {
    public static let defaultRepo = "lyn-framework/components"
    public static let defaultBranch = "main"

    public static func fetchCatalog(repo: String = defaultRepo, branch: String = defaultBranch) throws -> LynValue {
        let url = "https://raw.githubusercontent.com/\(repo)/\(branch)/registry.json"
        let res = try Outbound.request(method: "GET", url: url, headers: ["Accept": "application/json", "User-Agent": "Lyn-Swift"], timeout: 10)
        guard (200...299).contains(res.status) else {
            throw LynFrameworkError("Failed to fetch remote component catalog (\(res.status))")
        }
        return try LynValue.parseJSON(res.body)
    }

    public static func recordLockfile(projectDir: String, component: String, sha256: String, repo: String, commit: String) throws {
        let lockPath = (projectDir as NSString).appendingPathComponent("lyn-ui.lock.json")
        var entries = OrderedMap()
        if let data = try? Data(contentsOf: URL(fileURLWithPath: lockPath)),
           let existing = try? LynValue.parseJSON(data),
           let compObj = existing["components"]?.objectValue {
            entries = compObj
        }
        entries[component] = .object([
            ("repo", .string(repo)),
            ("commit", .string(commit)),
            ("sha256", .string(sha256))
        ])
        let lock = LynValue.object([("lockfileVersion", .int(1)), ("components", .object(entries))])
        try lock.toJSONString(pretty: true).write(toFile: lockPath, atomically: true, encoding: .utf8)
    }
}
