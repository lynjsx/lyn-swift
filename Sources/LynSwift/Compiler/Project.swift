import Foundation

/// Multi-file `.lyns` project compiler, incremental cache manager, route builder, and symbol resolver.
public final class LynProject: @unchecked Sendable {
    private let settings: Locked<LynProjectConfig>
    public var config: LynProjectConfig { settings.current }
    /// Reads lyn.json again.
    func reloadConfig() { settings.current = LynProjectConfig.load(from: rootDir) }
    public let routes: RouteTable

    private struct State {
        var compiledFiles: [String: CompiledFile] = [:] // absPath -> CompiledFile
        var fileMtimes: [String: Date] = [:]
        var compiledToSource: [String: String] = [:]
        var lastCompileMs: Double = 0
        var lastCompileCount: Int = 0
        var frozen: Bool = false
        var symbols: Symbols?
    }

    private let state = Locked(State())
    /// What source() read last
    let scanned = Locked<(stamps: [String: String], source: ProjectSource)?>(nil)

    /// Whether the project's components and functions are in this program, compiled: then nothing is read from its files
    public internal(set) var isCompiled: Bool {
        get { compiled.current }
        set { compiled.current = newValue }
    }
    private let compiled = Locked(false)
    /// The permissions a compiled app's code names, for the admin console
    let builtName = Locked<String?>(nil)
    let namedPermissions = Locked<[(key: String, kind: String, file: String, line: Int)]>([])

    /// Each thing that lyn.json's reader has to say, once for each program that runs.
    private static let said = Locked<Set<String>>([])

    /// Says what is wrong with lyn.json's keys and which old folders have new names, on the command line or in the web server's log.
    /// The app's name: lyn.json's, or the one it was built with, or APP_NAME, or its folder's.
    var appName: String {
        func said(_ name: String?) -> String? { name.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        return said(config.name) ?? said(builtName.current) ?? said(Env.get("APP_NAME")) ?? (config.rootDir as NSString).lastPathComponent
    }

    func announce() {
        let config = config
        for line in config.notices.map({ "lyn.json: \($0)" }) + config.wrongKeys.map({ "\($0.errorDescription ?? $0.message). Its default is used" }) {
            let isNew = Self.said.withLock { $0.insert(config.rootDir + line).inserted }
            if isNew { Terminal.error("[lyns] \(line)\n") }
        }
    }

    public convenience init(rootDir: String, routes: RouteTable = RouteTable()) { self.init(rootDir: rootDir, routes: routes, readsEnv: true) }

    init(rootDir: String, routes: RouteTable = RouteTable(), readsEnv: Bool) {
        let config = LynProjectConfig.load(from: rootDir)
        self.settings = Locked(config)
        self.routes = routes
        // Load `.env` from project root if present
        let envPath = (config.rootDir as NSString).appendingPathComponent(".env")
        if readsEnv { Env.load(envPath) }
    }

    public var rootDir: String { config.rootDir }
    public var cacheDir: String { config.cacheDir }
    public var publicDir: String { config.publicDir }

    /// A path of lyn.json as a whole path.
    func path(_ given: String) -> String { LynProjectConfig.resolve(given, in: rootDir) }

    /// Finds every `.lyns` file under configured source folders.
    public func discoverSourceFiles() -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        for folder in config.sources.keys.sorted() {
            let base = path(folder)
            guard let en = fm.enumerator(atPath: base) else { continue }
            while let rel = en.nextObject() as? String {
                if rel.hasPrefix(".") || rel.contains("/.") { continue }
                if SourceFile.isSource(rel) {
                    found.append((base as NSString).appendingPathComponent(rel))
                }
            }
        }
        return Array(Set(found)).sorted() // (one source folder can be inside another)
    }

    /// The project's own Swift: in its source folders, in `app/`, and the bootstrap file.
    func swiftFiles() -> [String] {
        var out: Set<String> = []
        for folder in config.sources.keys + ["app"] {
            let base = path(folder)
            guard let en = FileManager.default.enumerator(atPath: base) else { continue }
            while let rel = en.nextObject() as? String {
                if rel.hasSuffix(".swift") && !rel.hasPrefix(".") && !rel.contains("/.") { out.insert((base as NSString).appendingPathComponent(rel)) }
            }
        }
        if let b = config.bootstrap { out.insert(b) }
        return out.sorted()
    }

    /// What every file declares, and what is wrong with that: a file that can't be read, a name declared twice.
    func declarations(replacing: (path: String, text: String)? = nil) -> (Symbols, [CompileError]) {
        var symbols = Symbols()
        var errors = [config.problem ?? config.missingBootstrap].compactMap { $0 }
        var paths = discoverSourceFiles()
        if let r = replacing, !paths.contains(r.path) { paths.append(r.path) }
        for path in paths {
            do {
                let text = try replacing?.path == path ? replacing!.text : String(contentsOfFile: path, encoding: .utf8)
                let scan = try FileScan(Src(text, file: path))
                for f in scan.functions {
                    guard let other = symbols.functions[f.name], !f.isPrivate, !other.isPrivate, other.src !== f.src || f.isComponent else { continue }
                    errors.append(f.src.error("\(f.name) is declared in \(relativePath(other.src.file)):\(other.line) too: the project's files share their names, so give one of them another", f.start))
                }
                symbols.add(scan)
            } catch let e as CompileError { errors.append(e) } catch { errors.append(CompileError(error.localizedDescription, file: path)) }
        }
        // The project's own Swift: the fields of its types are what the browser gets, and its functions' results have types (what else is there is swiftc's)
        for path in swiftFiles() {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8), let scan = try? FileScan(Src(text, file: path)) else { continue }
            for t in scan.types where symbols.types[t.name] == nil { symbols.types[t.name] = t }
            for f in scan.functions where symbols.functions[f.name] == nil && !f.isPrivate { symbols.swiftFunctions[f.name] = f.returns }
            for (n, t) in scan.globals where symbols.globals[n] == nil { symbols.globals[n] = t }
        }
        symbols.complete = true
        return (symbols, errors)
    }

    /// Compiles every `.lyns` file and returns any `CompileError` diagnostics (used by `lyns check` and Studio).
    public func check() -> [CompileError] { config.wrongKeys + codeProblems() }

    /// What keeps the app from being built. (A wrong key of lyn.json has a default.)
    func codeProblems() -> [CompileError] {
        let all = compileAll()
        return all.declared.isEmpty ? all.problems : all.declared
    }

    func compile(_ path: String, _ symbols: Symbols) throws -> CompiledFile {
        try FileCompiler.compile(source: String(contentsOfFile: path, encoding: .utf8), filePath: path, moduleName: moduleName(for: path), symbols: symbols)
    }

    /// What only shows with every file compiled.
    func checkTogether(_ files: [CompiledFile]) -> [CompileError] {
        let components = Dictionary(files.flatMap(\.components).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var errors: [CompileError] = []
        for f in files.flatMap(\.components) {
            for m in f.component?.markedChildren ?? [] where components[m.component]?.isInteractive == true {
                errors.append(f.decl.src.error("This markup follows state or has event handlers, and it is inside <\(m.component)>, which has state of its own: the browser would look for it there. Make it a component", m.offset))
            }
        }
        errors += guardsThatNeverRun(files)
        errors += samePlaces(files)
        return errors
    }

    /// Two files for one place: one of them would never be shown, and nothing would say so.
    private func samePlaces(_ files: [CompiledFile]) -> [CompileError] {
        var errors: [CompileError] = []
        let files = files.sorted { $0.filePath < $1.filePath }
        // The layout of a folder, and the page for what isn't found
        var special: [String: CompiledFile] = [:]
        for f in files {
            guard let pages = config.pagesDir.map(path), f.filePath.hasPrefix(pages + "/"), let c = f.components.last else { continue }
            let name = (SourceFile.withoutExtension(f.filePath) as NSString).lastPathComponent.lowercased()
            let key = name == "layout" ? (f.filePath as NSString).deletingLastPathComponent : ["not_found", "notfound"].contains(name) ? "not found" : nil
            guard let key else { continue }
            if let other = special[key] {
                errors.append(c.decl.src.error("\(relativePath(other.filePath)) is \(name == "layout" ? "the layout of this folder" : "the page for what isn't found") too: keep one of them", c.decl.start))
            } else { special[key] = f }
        }
        // Addresses. (`/a/{id}` and `/a/{slug}` are one; with an Int and a text, the first takes the numbers)
        func address(_ pattern: String, _ params: [RpcParamSpec]) -> String {
            RouteTable.parseSegments(RouteTable.normalizePattern(pattern), paramTypes: Dictionary(params.map { ($0.name, $0.type) }, uniquingKeysWith: { a, _ in a })).map {
                switch $0 {
                case .literal(let text): return "/" + text
                case .param(_, let type): return [.int, .double, .bool].contains(type) ? "/{\(type)}" : "/{}"
                case .catchAll: return "/{...}"
                }
            }.joined()
        }
        var seen: [String: (what: String, file: String)] = [:]
        func add(_ method: String, _ pattern: String, _ f: CompiledFunction, _ file: String) {
            let key = method + " " + address(pattern, f.params)
            if let other = seen[key], other.what != "\(f.name)" || other.file != file {
                errors.append(f.decl.src.error("\(f.name) has the address \(pattern), and so has \(other.what) in \(relativePath(other.file)): only one of them would answer", f.decl.start))
            } else { seen[key] = (f.name, file) }
        }
        for p in routePlan(files).pages { add("page", p.pattern, p.component, p.file) }
        for f in files { for fn in f.serverFunctions { if let r = fn.route { add(r.method, r.path, fn, f.filePath) } } }
        return errors
    }

    /// A guard that nothing would run is an error, not a comment.
    private func guardsThatNeverRun(_ files: [CompiledFile]) -> [CompileError] {
        var errors: [CompileError] = []
        func at(_ f: CompiledFunction, _ names: [String]) -> (name: String, offset: Int)? {
            for d in f.decl.directives {
                let n = d.text.hasPrefix("@") ? String(d.text.dropFirst().prefix { $0.isLetter }) : String(d.text.dropFirst(6).prefix { $0.isLetter }).capitalized
                if names.contains(n) || n == "Ratelimit" && names.contains("RateLimit") { return (n == "Ratelimit" ? "RateLimit" : n, d.offset) }
            }
            return nil
        }
        let plan = routePlan(files)
        let pages = Set(plan.pages.flatMap { [$0.component.name] + $0.layouts } + [plan.rootLayout, plan.notFound].compactMap { $0 })
        for f in files.flatMap(\.components) {
            if let d = at(f, ["Admin", "Service"]) { errors.append(f.decl.src.error("@\(d.name) is for functions, and \(f.name) is a component", d.offset)) }
            if let r = f.route, r.method != "GET", let d = at(f, ["Route"]) { errors.append(f.decl.src.error("A page answers GET. For \(r.method), write a function that starts with a small letter", d.offset)) }
            if !pages.contains(f.name), let d = at(f, ["RateLimit", "Middleware"]) {
                errors.append(f.decl.src.error("@\(d.name) guards requests, and \(f.name) is no page or layout: it would never run. Put it on the page", d.offset))
            }
        }
        let called = Set(files.flatMap(\.calledServerFunctions))
        for f in files.flatMap(\.serverFunctions) where f.adminSpec != nil && called.contains(f.name) && !f.attributes.isGuarded {
            errors.append(f.decl.src.error("\(f.name)() is for the admin console, and an event handler or live() calls it too: say who else may, with @Auth or @Permission", at(f, ["Admin"])?.offset ?? f.decl.start))
        }
        var used: Set<String>?
        for f in files.flatMap(\.serverFunctions) where f.route == nil && f.adminSpec == nil && f.attributes.service == nil && !called.contains(f.name) && !f.name.hasPrefix("admin_") {
            guard let d = at(f, ["Auth", "Permission", "RateLimit", "Middleware"]) else { continue }
            if used == nil { used = Set(files.flatMap { Self.names(in: $0.source) }) }
            if used!.contains(f.name) {
                errors.append(f.decl.src.error("@\(d.name) guards calls from the browser, and no event handler or live() calls \(f.name)(): the server's own code does, which no guard stops. Guard the page or the endpoint that shows it, or ask in the function (Auth.user(), isAllowed(...))", d.offset))
            }
        }
        return errors
    }

    /// Compiles the project when a `.lyns` file changed (files use each other's declarations, so all of them), writes
    /// `.lyn-cache/generated/`, and registers components, routes and permissions.
    @discardableResult
    public func refresh(force: Bool = false) throws -> (compiledCount: Int, durationMs: Double) {
        if isCompiled || state.withLock({ $0.frozen }) && !force { return (0, 0) }
        let start = Date()
        let files = discoverSourceFiles()
        let fm = FileManager.default
        var mtimes: [String: Date] = [:]
        for path in files { mtimes[path] = (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? Date.distantPast }
        if !force && state.withLock({ $0.fileMtimes == mtimes }) { return (0, 0) }

        let (symbols, errors) = declarations()
        if let e = errors.first { throw e }
        let genDir = (config.cacheDir as NSString).appendingPathComponent("generated")
        let isOwn = CacheFolder(path: config.cacheDir).isOwn
        try? fm.createDirectory(atPath: genDir, withIntermediateDirectories: true)
        var out: [String: CompiledFile] = [:]
        var sources: [String: String] = [:]
        for path in files {
            let compiled = try compile(path, symbols)
            // (A.lyns and A.lswift have a file each)
            let ext = SourceFile.fileExtension(path).flatMap { $0 == SourceFile.extensions[0] ? nil : "." + $0 } ?? ""
            let slug = SourceFile.withoutExtension(relativePath(path)).replacingOccurrences(of: "/", with: "_") + ext + ".swift"
            let swiftOut = (genDir as NSString).appendingPathComponent(slug)
            try? compiled.swiftCode.write(toFile: swiftOut, atomically: true, encoding: .utf8)
            out[path] = compiled
            sources[swiftOut] = path
        }
        for old in (try? fm.contentsOfDirectory(atPath: genDir)) ?? [] where old.hasSuffix(".swift") { // (of files that are gone, or have another name)
            let path = (genDir as NSString).appendingPathComponent(old)
            if sources[path] == nil, isOwn || CacheFolder.isGenerated(path) { try? fm.removeItem(atPath: path) }
        }
        if let e = checkTogether(Array(out.values)).first { throw e }
        let elapsed = Date().timeIntervalSince(start) * 1000.0
        state.withLock { st in
            st.compiledFiles = out
            st.fileMtimes = mtimes
            st.compiledToSource = sources
            st.symbols = symbols
            st.lastCompileMs = elapsed
            st.lastCompileCount = files.count
        }
        rebuildRegistries()
        return (files.count, elapsed)
    }

    public func freeze() throws {
        _ = try refresh(force: true)
        state.withLock { $0.frozen = true }
    }

    /// Deletes what Lyn made in the cache folder, and never anything of the app: with a cache folder that holds the app, or one of
    /// its folders, nothing is deleted, and the error says so.
    public func clear() throws {
        for folder in [LynProjectConfig.resolve(config.cacheGiven, in: config.rootDir), config.cacheDir] {
            if let what = CacheFolder(path: folder).holds(config) { throw LynFrameworkError("lyn.json's \"cache\" is \(config.cacheGiven), which holds \(what): nothing was deleted") }
        }
        state.withLock { $0 = State() }
        try CacheFolder(path: config.cacheDir).clear()
    }

    public func sourceOfCompiled(_ compiledPath: String) -> String? {
        state.withLock { $0.compiledToSource[compiledPath] }
    }

    /// The names of the `@Service` functions of each service.
    func serviceFunctions() -> [String: [String]] {
        var out: [String: [String]] = [:]
        for fn in compiledFiles.flatMap(\.functions) {
            if let service = fn.attributes.service, !service.isEmpty { out[service, default: []].append(fn.name) }
        }
        return out
    }

    public var compiledFiles: [CompiledFile] {
        state.withLock { $0.compiledFiles.values.sorted { $0.filePath < $1.filePath } }
    }

    public var lastCompileTiming: (count: Int, ms: Double) {
        state.withLock { ($0.lastCompileCount, $0.lastCompileMs) }
    }

    /// Compiles an unsaved text buffer in-memory (for `lyns lsp` live diagnostics).
    public func compileFileBuffer(path: String, text: String) throws -> CompiledFile {
        let (symbols, _) = declarations(replacing: (path, text))
        return try FileCompiler.compile(source: text, filePath: path, moduleName: moduleName(for: path), symbols: symbols)
    }

    /// Cross-file symbol lookup (for `lyns lsp` hover & go-to-definition).
    public func lookup(symbol name: String) -> (file: String, fn: CompiledFunction)? {
        for cf in compiledFiles {
            if let found = cf.functions.first(where: { $0.name == name }) {
                return (cf.filePath, found)
            }
        }
        return nil
    }

    public func discoverPermissions() -> [(key: String, kind: String, file: String, line: Int)] {
        if isCompiled { return namedPermissions.current }
        var out: [(key: String, kind: String, file: String, line: Int)] = []
        for cf in compiledFiles {
            out.append(contentsOf: cf.discoveredPermissions)
        }
        return out
    }

    struct PlannedPage { let pattern: String; let component: CompiledFunction; let layouts: [String]; let file: String }

    /// The project's pages, with their layouts, outermost first.
    func routePlan(_ files: [CompiledFile]? = nil) -> (rootLayout: String?, notFound: String?, pages: [PlannedPage]) {
        let compiledFiles = files?.sorted { $0.filePath < $1.filePath } ?? self.compiledFiles
        let pagesAbs = config.pagesDir.map(path)
        func base(_ f: CompiledFile) -> String { ((f.filePath as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() }
        func inPages(_ f: CompiledFile) -> Bool { pagesAbs.map { f.filePath.hasPrefix($0 + "/") } ?? false }
        var layoutByDir: [String: String] = [:]
        var notFound: String?
        for f in compiledFiles where inPages(f) {
            // (a layout's file can have components of its own: the layout is the one that takes children)
            if base(f) == "layout" {
                let c = f.components.first { $0.params.contains { $0.name == "children" } } ?? f.components.last
                layoutByDir[(f.filePath as NSString).deletingLastPathComponent] = c?.name
            } else if base(f) == "not_found" || base(f) == "notfound" {
                notFound = (f.components.first { $0.name == "NotFound" } ?? f.components.last)?.name
            }
        }
        let root = pagesAbs.flatMap { layoutByDir[$0] }
        var pages: [PlannedPage] = []
        for f in compiledFiles where !["layout", "not_found", "notfound"].contains(base(f)) {
            if inPages(f), let pagesAbs {
                var dir = (f.filePath as NSString).deletingLastPathComponent
                var chain: [String] = []
                while dir.hasPrefix(pagesAbs) {
                    if let l = layoutByDir[dir] { chain.append(l) }
                    if dir == pagesAbs { break }
                    dir = (dir as NSString).deletingLastPathComponent
                }
                // Those with @Route, and the one that is the page its path says: named as the file or, without any
                // @Route there, the last
                let routed = f.components.filter { $0.route != nil }
                for c in routed { pages.append(PlannedPage(pattern: c.route!.path, component: c, layouts: chain.reversed(), file: f.filePath)) }
                func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
                let others = f.components.filter { $0.route == nil && $0.name != "NotFound" }
                if let c = others.first(where: { plain($0.name) == plain(base(f)) }) ?? (routed.isEmpty ? others.last : nil) {
                    let rel = String(f.filePath.dropFirst(pagesAbs.count + 1))
                    pages.append(PlannedPage(pattern: RouteTable.urlPath(fromRelativePagePath: rel), component: c, layouts: chain.reversed(), file: f.filePath))
                }
                if notFound == nil, let c = f.components.first(where: { $0.name == "NotFound" && $0.route == nil }) { notFound = c.name }
            } else {
                for c in f.components { if let r = c.route { pages.append(PlannedPage(pattern: r.path, component: c, layouts: root.map { [$0] } ?? [], file: f.filePath)) } }
            }
        }
        return (root, notFound, pages)
    }

    private func rebuildRegistries() {
        let called = Set(compiledFiles.flatMap(\.calledServerFunctions))
        for cf in compiledFiles {
            for comp in cf.components {
                ComponentRegistry.register(ComponentRegistry.Entry(
                    name: comp.name,
                    renderer: { props, ctx in
                        try FileCompiler.renderCompiledComponent(comp, props: props, ctx: ctx)
                    },
                    minifiedJs: comp.minifiedJs,
                    debugJs: cf.debugJsCode.isEmpty ? nil : cf.debugJsCode,
                    isInteractive: comp.isInteractive,
                    permissions: comp.attributes.permissions,
                    propNames: comp.params.map(\.name),
                    sourceFile: cf.filePath,
                    attributes: comp.attributes
                ))
            }
            // Functions run in the compiled app. Here a name is known, and a call is an error, unless the program has
            // registered the function itself
            for fn in cf.serverFunctions {
                if ServerRegistry.get(fn.name) == nil {
                    ServerRegistry.register(ServerRegistry.Entry(
                        name: fn.name,
                        params: fn.params,
                        attributes: fn.attributes,
                        sourceFile: cf.filePath,
                        exposed: called.contains(fn.name)
                    ) { _, _ in
                        throw LynFrameworkError("\(fn.name)() is Swift that has to be compiled: run the app with `lyns serve` or `lyns build`", status: 501)
                    })
                }
                if let admin = fn.adminSpec {
                    Admin.registerCompiled(id: fn.name, spec: admin, params: fn.params, attributes: fn.attributes)
                }
            }
        }

        let plan = routePlan()
        if let l = plan.rootLayout { routes.setRootLayout(l) }
        if let n = plan.notFound { routes.setNotFound(n) }
        for p in plan.pages {
            var paramTypes: [String: RpcParamType] = [:]
            for q in p.component.params { paramTypes[q.name] = q.type }
            routes.addPage(PageRoute(
                pattern: p.pattern,
                componentName: p.component.name,
                layouts: p.layouts,
                attributes: p.component.attributes,
                sourceFile: p.file,
                queryParams: p.component.params,
                paramTypes: paramTypes
            ))
        }
    }

    func moduleName(for absPath: String) -> String {
        // (the longest: one source folder can be inside another)
        let folder = config.sources.keys.filter { absPath.hasPrefix(path($0) + "/") }.max { path($0).count < path($1).count }
        return folder.flatMap { config.sources[$0] } ?? "App"
    }

    public func relativePath(_ absPath: String) -> String {
        if absPath.hasPrefix(config.rootDir + "/") {
            return String(absPath.dropFirst(config.rootDir.count + 1))
        }
        return absPath
    }
}
