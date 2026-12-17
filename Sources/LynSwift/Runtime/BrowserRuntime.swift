import Foundation

/// Serves embedded minified browser runtime assets (`lyn.js`, `nav.js`, `hmr.js`),
/// detects needed inline modules (`blocks`, `components`, `context`, `live`, `call`, `server`),
/// and tree-shakes `__pe.swift.*` stdlib functions per page using `swift.json`.
public enum BrowserRuntime {
    public static let defaultPath = "/_lyn/lyn.js"
    public static let servedParts: Set<String> = ["nav", "hmr"]
    public static let inlineModules = ["blocks", "components", "context", "live", "call", "server"]

    private struct SwiftStdlibBundle: Sendable {
        let params: String
        let helpers: [String: String]
        let functions: [String: String]
        let needs: [String: [String]]
    }

    private struct Cache {
        var files: [String: String] = [:]
        var version: String = ""
        var stdlib: SwiftStdlibBundle?
        var loaded: Bool = false
    }

    private static let cache = Locked(Cache())

    private static func ensureLoaded() {
        cache.withLock { c in
            guard !c.loaded else { return }
            c.loaded = true
            let allNames = ["lyn", "nav", "hmr", "blocks", "components", "context", "live", "call", "server"]
            for name in allNames {
                if let content = readResource(name: name, ext: "js") {
                    c.files[name] = content
                }
            }
            if let rawJson = readResource(name: "swift", ext: "json"),
               let parsed = try? LynValue.parseJSON(rawJson),
               let obj = parsed.objectValue {
                let params = obj["params"]?.stringValue ?? "{php,global}"
                var helpers: [String: String] = [:]
                if let h = obj["helpers"]?.objectValue {
                    for (k, v) in h { if let s = v.stringValue { helpers[k] = s } }
                }
                var functions: [String: String] = [:]
                if let f = obj["functions"]?.objectValue {
                    for (k, v) in f { if let s = v.stringValue { functions[k] = s } }
                }
                var needs: [String: [String]] = [:]
                if let n = obj["needs"]?.objectValue {
                    for (k, v) in n {
                        if let arr = v.arrayValue {
                            needs[k] = arr.compactMap(\.stringValue)
                        }
                    }
                }
                c.stdlib = SwiftStdlibBundle(params: params, helpers: helpers, functions: functions, needs: needs)
            }
            // Compute 12-hex content hash across all built files
            var combined = ""
            for k in c.files.keys.sorted() {
                combined += k + ":" + (c.files[k] ?? "") + "\n"
            }
            c.version = String(LynCrypto.sha256Hex(combined).prefix(12))
        }
    }

    private static func readResource(name: String, ext: String) -> String? {
        if let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "runtime"),
           let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        // Fallback for local dev when running outside standard bundle layout
        let cwd = FileManager.default.currentDirectoryPath
        for candidate in [
            "\(cwd)/runtime/dist/\(name).\(ext)",
            "\(cwd)/Sources/LynSwift/Resources/runtime/\(name).\(ext)"
        ] {
            if let str = try? String(contentsOfFile: candidate, encoding: .utf8) {
                return str
            }
        }
        return nil
    }

    public static var version: String {
        ensureLoaded()
        return cache.withLock { $0.version }
    }

    public static func isPart(_ part: String) -> Bool {
        servedParts.contains(part)
    }

    public static func source(for name: String) -> String? {
        ensureLoaded()
        return cache.withLock { $0.files[name] }
    }

    public static func stdlibFunctionNames() -> [String] {
        ensureLoaded()
        return cache.withLock { $0.stdlib?.functions.keys.sorted() ?? [] }
    }

    /// Handles `GET /_lyn/lyn.js[?part=nav|hmr][&v=<hash>]`.
    public static func handleRequest(_ request: Request) -> Response {
        ensureLoaded()
        let name: String
        if let part = request.query["part"], !part.isEmpty {
            guard isPart(part) else {
                return Response.text("Not Found", status: 404)
            }
            name = part
        } else {
            name = "lyn"
        }
        guard let js = source(for: name) else {
            return Response.text("Runtime asset missing", status: 500)
        }
        let currentV = version
        let cacheControl = (request.query["v"] == currentV && !currentV.isEmpty)
            ? "public, max-age=31536000, immutable"
            : "no-cache"
        return Response(
            status: 200,
            headers: [
                ("Content-Type", "application/javascript; charset=utf-8"),
                ("Cache-Control", cacheControl),
                ("X-Content-Type-Options", "nosniff")
            ],
            body: Data(js.utf8)
        )
    }

    /// Detects required inline runtime modules (`blocks`, `components`, `context`, `live`, `call`, `server`)
    /// and tree-shakes only the `__pe.swift.*` / `__pe.php.*` functions called by `componentJs`.
    public static func inlinePrelude(for componentJs: String, forceLive: Bool = false) -> String {
        ensureLoaded()
        var pieces: [String] = []

        if componentJs.contains("__pe.h(") || componentJs.contains("__pe.frag(") || componentJs.contains("__pe.t(") || componentJs.contains("__pe.l(") || componentJs.contains("blocks:") {
            if let s = source(for: "blocks") { pieces.append(s) }
        }
        if componentJs.contains("__pe.c(") {
            if let s = source(for: "components") { pieces.append(s) }
        }
        if componentJs.contains("context:") || componentJs.contains("context :") || componentJs.contains("\"context\"") {
            if let s = source(for: "context") { pieces.append(s) }
        }
        if forceLive || componentJs.contains("live:true") || componentJs.contains("live: true") || componentJs.contains("\"live\":true") {
            if let s = source(for: "live") { pieces.append(s) }
        }
        if componentJs.contains("calls:") || componentJs.contains("s.__call(") {
            if let s = source(for: "call") { pieces.append(s) }
        }
        if componentJs.contains("callServer(") || componentJs.contains("serverValue(") || forceLive {
            if let s = source(for: "server") { pieces.append(s) }
        }

        // Tree-shake __pe.swift.<fn> and __pe.php.<fn> calls
        if let ext = treeShakeSwiftFunctions(in: componentJs) {
            pieces.append(ext)
        }
        return pieces.joined(separator: "\n")
    }

    /// Generates `__pe.swift.extend(({...}) => { ... return { ... }; });` containing ONLY called functions + transitive deps.
    public static func treeShakeSwiftFunctions(in js: String) -> String? {
        ensureLoaded()
        guard let bundle = cache.withLock({ $0.stdlib }) else { return nil }
        let pattern = try? NSRegularExpression(pattern: "__pe\\.(?:swift|php)\\.([A-Za-z_][A-Za-z0-9_]*)")
        let nsJs = js as NSString
        let matches = pattern?.matches(in: js, range: NSRange(location: 0, length: nsJs.length)) ?? []

        var neededFuncs = Set<String>()
        var neededHelpers = Set<String>()
        var queue: [String] = []
        for m in matches {
            let fnName = nsJs.substring(with: m.range(at: 1))
            if bundle.functions[fnName] != nil && !neededFuncs.contains(fnName) {
                neededFuncs.insert(fnName)
                queue.append(fnName)
            }
        }
        while let current = queue.popLast() {
            for dep in bundle.needs[current] ?? [] {
                if bundle.helpers[dep] != nil {
                    if !neededHelpers.contains(dep) {
                        neededHelpers.insert(dep)
                        queue.append(dep)
                    }
                } else if bundle.functions[dep] != nil {
                    if !neededFuncs.contains(dep) {
                        neededFuncs.insert(dep)
                        queue.append(dep)
                    }
                }
            }
        }
        guard !neededFuncs.isEmpty else { return nil }
        let helpersJs = neededHelpers.sorted().compactMap { bundle.helpers[$0] }.joined(separator: "\n")
        let funcsJs = neededFuncs.sorted().compactMap { bundle.functions[$0] }.joined(separator: ",")
        return "__pe.swift.extend((\(bundle.params))=>{\(helpersJs)\nreturn{\(funcsJs)};});"
    }
}
