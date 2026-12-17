import Foundation

/// Configuration read from `lyn.json` in a Lyn-Swift project root.
public struct LynProjectConfig: Sendable {
    public let rootDir: String
    public let sources: [String: String]     // folder -> Swift module/namespace
    public let pagesDir: String?             // nil when `"pages": false`
    public let cacheDir: String
    public let publicDir: String
    public let navigation: String            // "spa" | "mpa"
    public let bootstrap: String?

    public static func load(from rootDir: String) -> LynProjectConfig {
        let absRoot = URL(fileURLWithPath: rootDir).standardizedFileURL.path
        let jsonPath = (absRoot as NSString).appendingPathComponent("lyn.json")
        var sources: [String: String] = ["ui": "App"]
        var pagesDir: String? = "ui/pages"
        var cacheDir = ".lyn-cache"
        var publicDir = "public"
        var navigation = "spa"
        var bootstrap: String?

        if let data = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)),
           let val = try? LynValue.parseJSON(data),
           let obj = val.objectValue {
            if let sObj = obj["sources"]?.objectValue {
                var parsed: [String: String] = [:]
                for (k, v) in sObj { if let mod = v.stringValue { parsed[k] = mod } }
                if !parsed.isEmpty { sources = parsed }
            }
            if let p = obj["pages"] {
                if case .bool(false) = p { pagesDir = nil }
                else if let ps = p.stringValue { pagesDir = ps }
            }
            if let c = obj["cache"]?.stringValue, !c.isEmpty { cacheDir = c }
            if let pub = obj["public"]?.stringValue, !pub.isEmpty { publicDir = pub }
            if let nav = obj["navigation"]?.stringValue, !nav.isEmpty { navigation = nav }
            if let boot = obj["bootstrap"]?.stringValue, !boot.isEmpty { bootstrap = boot }
        }

        // Auto-detect ui/Pages vs ui/pages capitalization
        if let p = pagesDir {
            let fullP = (absRoot as NSString).appendingPathComponent(p)
            if !FileManager.default.fileExists(atPath: fullP) {
                let alt = p == "ui/pages" ? "ui/Pages" : "ui/pages"
                if FileManager.default.fileExists(atPath: (absRoot as NSString).appendingPathComponent(alt)) {
                    pagesDir = alt
                }
            }
        }

        return LynProjectConfig(
            rootDir: absRoot,
            sources: sources,
            pagesDir: pagesDir,
            cacheDir: (absRoot as NSString).appendingPathComponent(cacheDir),
            publicDir: (absRoot as NSString).appendingPathComponent(publicDir),
            navigation: navigation,
            bootstrap: bootstrap.map { (absRoot as NSString).appendingPathComponent($0) }
        )
    }
}

/// Multi-file `.lyns` project compiler, incremental cache manager, route builder, and symbol resolver.
public final class LynProject: @unchecked Sendable {
    public let config: LynProjectConfig
    public let routes: RouteTable

    private struct State {
        var compiledFiles: [String: CompiledFile] = [:] // absPath -> CompiledFile
        var fileMtimes: [String: Date] = [:]
        var compiledToSource: [String: String] = [:]
        var lastCompileMs: Double = 0
        var lastCompileCount: Int = 0
        var frozen: Bool = false
    }

    private let state = Locked(State())

    public init(rootDir: String, routes: RouteTable = RouteTable()) {
        self.config = LynProjectConfig.load(from: rootDir)
        self.routes = routes
        // Load `.env` from project root if present
        let envPath = (self.config.rootDir as NSString).appendingPathComponent(".env")
        if FileManager.default.fileExists(atPath: envPath) {
            Env.load(envPath)
        }
    }

    public var rootDir: String { config.rootDir }
    public var cacheDir: String { config.cacheDir }
    public var publicDir: String { config.publicDir }

    /// Finds every `.lyns` file under configured source folders.
    public func discoverSourceFiles() -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        for folder in config.sources.keys.sorted() {
            let base = (config.rootDir as NSString).appendingPathComponent(folder)
            guard let en = fm.enumerator(atPath: base) else { continue }
            while let rel = en.nextObject() as? String {
                if rel.hasPrefix(".") || rel.contains("/.") { continue }
                if rel.hasSuffix(".lyns") {
                    found.append((base as NSString).appendingPathComponent(rel))
                }
            }
        }
        return found.sorted()
    }

    /// Compiles every `.lyns` file and returns any `CompileError` diagnostics (used by `lyns check` and Studio).
    public func check() -> [CompileError] {
        var errors: [CompileError] = []
        for path in discoverSourceFiles() {
            do {
                let source = try String(contentsOfFile: path, encoding: .utf8)
                _ = try FileCompiler.compile(source: source, filePath: path, moduleName: moduleName(for: path))
            } catch let err as CompileError {
                errors.append(err)
            } catch {
                errors.append(CompileError(error.localizedDescription, file: path, line: 1, column: 1))
            }
        }
        return errors
    }

    /// Compiles changed `.lyns` files, updates `.lyn-cache/generated/`, registers components/routes/permissions.
    @discardableResult
    public func refresh(force: Bool = false) throws -> (compiledCount: Int, durationMs: Double) {
        if state.withLock({ $0.frozen }) && !force {
            return (0, 0)
        }
        let start = Date()
        let files = discoverSourceFiles()
        var recompiled = 0
        let fm = FileManager.default
        let genDir = (config.cacheDir as NSString).appendingPathComponent("generated")
        try? fm.createDirectory(atPath: genDir, withIntermediateDirectories: true)

        for path in files {
            let mtime = (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? Date.distantPast
            let cachedMtime = state.withLock { $0.fileMtimes[path] }
            if !force, let cachedMtime, cachedMtime == mtime, state.withLock({ $0.compiledFiles[path] != nil }) {
                continue
            }
            let source = try String(contentsOfFile: path, encoding: .utf8)
            let compiled = try FileCompiler.compile(source: source, filePath: path, moduleName: moduleName(for: path))
            recompiled += 1

            let relSlug = relativePath(path).replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ".lyns", with: ".swift")
            let swiftOut = (genDir as NSString).appendingPathComponent(relSlug)
            try? compiled.swiftCode.write(toFile: swiftOut, atomically: true, encoding: .utf8)

            state.withLock { st in
                st.compiledFiles[path] = compiled
                st.fileMtimes[path] = mtime
                st.compiledToSource[swiftOut] = path
            }
        }

        // Remove deleted files
        let fileSet = Set(files)
        state.withLock { st in
            for existing in Array(st.compiledFiles.keys) where !fileSet.contains(existing) {
                st.compiledFiles.removeValue(forKey: existing)
                st.fileMtimes.removeValue(forKey: existing)
            }
        }

        if recompiled > 0 || force {
            rebuildRegistries()
        }

        let elapsed = Date().timeIntervalSince(start) * 1000.0
        state.withLock { st in
            st.lastCompileMs = elapsed
            st.lastCompileCount = recompiled
        }
        return (recompiled, elapsed)
    }

    public func freeze() throws {
        _ = try refresh(force: true)
        state.withLock { $0.frozen = true }
    }

    public func clear() throws {
        state.withLock { $0 = State() }
        if FileManager.default.fileExists(atPath: config.cacheDir) {
            try FileManager.default.removeItem(atPath: config.cacheDir)
        }
    }

    public func sourceOfCompiled(_ compiledPath: String) -> String? {
        state.withLock { $0.compiledToSource[compiledPath] }
    }

    public var compiledFiles: [CompiledFile] {
        state.withLock { $0.compiledFiles.values.sorted { $0.filePath < $1.filePath } }
    }

    public var lastCompileTiming: (count: Int, ms: Double) {
        state.withLock { ($0.lastCompileCount, $0.lastCompileMs) }
    }

    /// Compiles an unsaved text buffer in-memory (for `lyns lsp` live diagnostics).
    public func compileFileBuffer(path: String, text: String) throws -> CompiledFile {
        try FileCompiler.compile(source: text, filePath: path, moduleName: moduleName(for: path))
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
        var out: [(key: String, kind: String, file: String, line: Int)] = []
        for cf in compiledFiles {
            out.append(contentsOf: cf.discoveredPermissions)
        }
        return out
    }

    private func rebuildRegistries() {
        let allFiles = compiledFiles
        let pagesAbs: String? = config.pagesDir.map { (config.rootDir as NSString).appendingPathComponent($0) }

        // 1. Register every component & discover layouts/NotFound
        var layoutByDir: [String: String] = [:]
        var notFoundName: String?

        for cf in allFiles {
            for comp in cf.components {
                let captured = comp
                ComponentRegistry.register(ComponentRegistry.Entry(
                    name: comp.name,
                    renderer: { props, ctx in
                        try FileCompiler.renderCompiledComponent(captured, props: props, ctx: ctx)
                    },
                    minifiedJs: comp.minifiedJs,
                    debugJs: cf.debugJsCode.isEmpty ? nil : cf.debugJsCode,
                    isInteractive: comp.isInteractive,
                    permissions: comp.attributes.permissions,
                    propNames: comp.params.map(\.name),
                    sourceFile: cf.filePath
                ))

                if let pagesAbs, cf.filePath.hasPrefix(pagesAbs + "/") {
                    let baseName = ((cf.filePath as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
                    let dir = (cf.filePath as NSString).deletingLastPathComponent
                    if baseName == "layout" {
                        layoutByDir[dir] = comp.name
                    } else if baseName == "not_found" || baseName == "notfound" {
                        notFoundName = comp.name
                    }
                }
            }

            // Register server functions only if not already bound natively in Swift
            for fn in cf.serverFunctions {
                if ServerRegistry.get(fn.name) == nil {
                    ServerRegistry.register(ServerRegistry.Entry(
                        name: fn.name,
                        params: fn.params,
                        attributes: fn.attributes,
                        sourceFile: cf.filePath
                    ) { pos, _ in
                        return .object(["ok": .bool(true), "fn": .string(fn.name), "args": .array(pos)])
                    })
                }
                if let admin = fn.adminSpec {
                    Admin.registerCompiled(id: fn.name, spec: admin, params: fn.params, attributes: fn.attributes)
                }
            }
        }

        if let pagesAbs, let rootLay = layoutByDir[pagesAbs] {
            routes.setRootLayout(rootLay)
        }
        if let nf = notFoundName {
            routes.setNotFound(nf)
        }

        // 2. Register page routes
        for cf in allFiles {
            for comp in cf.components {
                let baseName = ((cf.filePath as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
                if baseName == "layout" || baseName == "not_found" || baseName == "notfound" { continue }

                var layouts: [String] = []
                if let pagesAbs, cf.filePath.hasPrefix(pagesAbs + "/") {
                    // Collect ancestor layouts outermost-first
                    var curr = (cf.filePath as NSString).deletingLastPathComponent
                    var chain: [String] = []
                    while curr.hasPrefix(pagesAbs) {
                        if let lay = layoutByDir[curr] { chain.append(lay) }
                        if curr == pagesAbs { break }
                        curr = (curr as NSString).deletingLastPathComponent
                    }
                    layouts = chain.reversed()

                    let rel = String(cf.filePath.dropFirst(pagesAbs.count + 1))
                    let urlPath = comp.route?.path ?? RouteTable.urlPath(fromRelativePagePath: rel)
                    var paramTypes: [String: RpcParamType] = [:]
                    for p in comp.params { paramTypes[p.name] = p.type }
                    routes.addPage(PageRoute(
                        pattern: urlPath,
                        componentName: comp.name,
                        layouts: layouts,
                        attributes: comp.attributes,
                        sourceFile: cf.filePath,
                        queryParams: comp.params,
                        paramTypes: paramTypes
                    ))
                } else if let route = comp.route {
                    if let rootLay = routes.rootLayout { layouts = [rootLay] }
                    var paramTypes: [String: RpcParamType] = [:]
                    for p in comp.params { paramTypes[p.name] = p.type }
                    routes.addPage(PageRoute(
                        pattern: route.path,
                        componentName: comp.name,
                        layouts: layouts,
                        attributes: comp.attributes,
                        sourceFile: cf.filePath,
                        queryParams: comp.params,
                        paramTypes: paramTypes
                    ))
                }
            }
        }
    }

    private func moduleName(for absPath: String) -> String {
        for (folder, mod) in config.sources {
            let base = (config.rootDir as NSString).appendingPathComponent(folder)
            if absPath.hasPrefix(base) { return mod }
        }
        return "App"
    }

    public func relativePath(_ absPath: String) -> String {
        if absPath.hasPrefix(config.rootDir + "/") {
            return String(absPath.dropFirst(config.rootDir.count + 1))
        }
        return absPath
    }
}
