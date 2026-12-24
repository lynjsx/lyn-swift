import Foundation

/// A project's settings, from `lyn.json` in its folder: the same file and keys in every Lyn port (docs/project-structure.md).
///
/// A key with a wrong value is a problem that is named once, and its default is used. Only what decides which code runs
/// (`sources`, `bootstrap`, a file that isn't JSON) stops the app: without its bootstrap it would run without its access rules.
public struct LynProjectConfig: Sendable {
    public let rootDir: String
    /// The app's name: the admin console's title
    public let name: String?
    /// The source folders, as lyn.json has them, each with its module name (which Swift doesn't use)
    public let sources: [String: String]
    /// Their order in lyn.json
    let sourceFolders: [String]
    /// As it is on the disk; nil when `"pages": false`
    public let pagesDir: String?
    public let componentsDir: String
    /// What the generators' files end in, without the dot: "lyns" or "lswift" (the compiler reads both)
    public let fileExtension: String
    public let cacheDir: String
    /// The cache folder as lyn.json has it, also when that can't be used
    let cacheGiven: String
    public let publicDir: String
    /// "spa" or "mpa"
    public let navigation: String
    public let bootstrap: String?
    /// The SQLite file that the app uses when neither its bootstrap nor DB_DSN names a database
    public let database: String
    public let migrationsDir: String
    /// What `lyns serve` and the built app listen on without `--port`
    public let port: UInt16
    /// What is wrong with lyn.json so that the app can't run
    let problem: CompileError?
    /// The bootstrap file isn't there: only the compiler needs it
    let missingBootstrap: CompileError?
    /// Keys with a wrong value, whose default is used
    let wrongKeys: [CompileError]
    /// Old folders that still work and misspelled keys, one line each
    let notices: [String]

    /// The database of an app: DB_DSN, or lyn.json's `database`.
    var dsn: String { Env.get("DB_DSN").flatMap { $0.isEmpty ? nil : $0 } ?? "sqlite:\(database)" }

    public static func load(from rootDir: String) -> LynProjectConfig {
        let root = URL(fileURLWithPath: rootDir).standardizedFileURL.path
        let path = (root as NSString).appendingPathComponent("lyn.json")
        var reader = Reader(root: root, path: path)
        reader.read()

        var folders = ["ui"], sources = ["ui": "App"]
        if let given = reader.sources() { (folders, sources) = given }
        let first = folders[0]
        func inside(_ folder: String) -> String { (first as NSString).appendingPathComponent(folder) }

        var notices: [String] = []
        /// A folder by the name it has on the disk: `ui/Pages` was the default once, and on a Mac `ui/pages` finds it too.
        func actual(_ folder: String, _ old: String? = nil) -> String {
            for wanted in [folder] + [old].compactMap({ $0 }) {
                guard let found = nameOnDisk(wanted, in: root) else { continue }
                if found != folder { notices.append("\(found) is now \(folder): rename the folder (both work)") }
                return found
            }
            return folder
        }

        var pages: String?
        switch reader.value("pages") {
        case .bool(false)?: break
        case let given?:
            if let s = reader.path(given) { pages = actual(s) } else { reader.wrong("pages", "\"pages\" must be a folder, or false for none: \"pages\": \"ui/pages\""); pages = actual(inside("pages")) }
        case nil: pages = actual(inside("pages"), first == "ui" ? nil : "ui/pages")
        }
        let components = reader.folder("components").map { actual($0) } ?? actual(inside("components"), first == "ui" ? nil : "ui/components")
        var fileExtension = SourceFile.extensions[0]
        if let given = reader.value("extension") {
            if let e = given.stringValue, SourceFile.extensions.contains(e) { fileExtension = e } else { reader.wrong("extension", "\"extension\" must be \"lyns\" or \"lswift\", not \(given.toJSONString().prefix(60))") }
        }
        let publicDir = reader.folder("public") ?? "public"
        let database = reader.folder("database", "a file") ?? "database/app.sqlite"
        let migrations = reader.folder("migrations") ?? "database/migrations"

        var cache = reader.folder("cache") ?? ".lyn-cache"
        let cacheGiven = cache
        // (`lyns clear` removes it)
        let cachePath = resolve(cache, in: root)
        if ([root] + (folders + [publicDir, database, migrations, components] + [pages].compactMap { $0 }).map { resolve($0, in: root) }).contains(where: { ($0 + "/").hasPrefix(cachePath == "/" ? "/" : cachePath + "/") }) {
            reader.wrong("cache", "\"cache\" must be a folder of its own, which `lyns clear` can remove: \"cache\": \".lyn-cache\"")
            cache = ".lyn-cache"
        }

        // Keys that Lyn doesn't know are nobody's business, but `bootstap` would leave the app without its access rules
        let known = ["name", "sources", "pages", "components", "extension", "public", "cache", "navigation", "bootstrap", "database", "migrations", "port"]
        for (key, _) in reader.object where !known.contains(key) {
            if let meant = known.first(where: { (1...2).contains(key.difference(from: $0).count) }) { notices.append("\"\(key)\" is ignored. Did you mean \"\(meant)\"?") }
        }

        var navigation = "spa"
        switch reader.value("navigation") {
        case nil, .string("spa")?: break
        case .string("mpa")?, .string("ssr")?: navigation = "mpa"
        case let other?: reader.wrong("navigation", "\"navigation\" must be \"spa\" or \"mpa\", not \(other.toJSONString().prefix(60))")
        }

        var port: UInt16 = 8080
        if let given = reader.value("port") {
            if let n = given.intValue, (1...65535).contains(n) { port = UInt16(n) } else { reader.wrong("port", "\"port\" must be a number from 1 to 65535") }
        }

        var name: String?
        if let given = reader.value("name") {
            let text = given.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.isEmpty { reader.wrong("name", "\"name\" must be a text: \"name\": \"My app\"") } else { name = text }
        }

        var bootstrap: String?, missing: CompileError?
        if let given = reader.value("bootstrap") {
            if let s = reader.path(given) {
                bootstrap = resolve(s, in: root)
                if !FileManager.default.fileExists(atPath: bootstrap!) { missing = reader.error("There is no \(s)", at: "bootstrap") }
            } else { reader.stop("bootstrap", "\"bootstrap\" must be a Swift file: \"bootstrap\": \"app/bootstrap.swift\"") }
        }

        return LynProjectConfig(
            rootDir: root, name: name, sources: sources, sourceFolders: folders, pagesDir: pages, componentsDir: components, fileExtension: fileExtension,
            cacheDir: resolve(cache, in: root), cacheGiven: cacheGiven, publicDir: resolve(publicDir, in: root), navigation: navigation, bootstrap: bootstrap,
            database: resolve(database, in: root), migrationsDir: resolve(migrations, in: root), port: port,
            problem: reader.problem, missingBootstrap: missing, wrongKeys: reader.wrongKeys, notices: notices
        )
    }

    /// A path of lyn.json: relative to the project's folder, or absolute.
    static func resolve(_ path: String, in root: String) -> String {
        URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: root, isDirectory: true)).standardizedFileURL.path
    }

    /// The same path with the letters it has on the disk, or nil when it isn't there.
    private static func nameOnDisk(_ path: String, in root: String) -> String? {
        if path.hasPrefix("/") || path.contains("..") { return FileManager.default.fileExists(atPath: resolve(path, in: root)) ? path : nil }
        var found: [String] = []
        for part in path.split(separator: "/").map(String.init) where part != "." {
            let dir = (root as NSString).appendingPathComponent(found.joined(separator: "/"))
            let there = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            guard let name = there.contains(part) ? part : there.sorted().first(where: { $0.lowercased() == part.lowercased() }) else { return nil }
            found.append(name)
        }
        return found.joined(separator: "/")
    }

    /// lyn.json's text and values, and what is wrong with them.
    private struct Reader {
        let root: String
        let path: String
        var text = ""
        var object = OrderedMap()
        var problem: CompileError?
        var wrongKeys: [CompileError] = []

        init(root: String, path: String) { self.root = root; self.path = path }

        mutating func read() {
            guard FileManager.default.fileExists(atPath: path) else { return }
            guard let data = FileManager.default.contents(atPath: path), let given = String(data: data, encoding: .utf8) else {
                problem = CompileError("lyn.json can't be read as UTF-8 text", file: path)
                return
            }
            text = given.hasPrefix("\u{FEFF}") ? String(given.unicodeScalars.dropFirst()) : given
            if let (message, offset) = LynValue.problem(inJSON: text) { problem = error(message, atByte: offset) }
            else if let o = (try? LynValue.parseJSON(text))?.objectValue { object = o }
            else { problem = error("lyn.json is an object: { … }", atByte: 0) }
        }

        func value(_ key: String) -> LynValue? { object[key] }

        /// A text that can be a path
        func path(_ value: LynValue) -> String? {
            guard let s = value.stringValue, !s.trimmingCharacters(in: .whitespaces).isEmpty, !s.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
            return s.count > 1 && s.hasSuffix("/") ? String(s.dropLast()) : s
        }

        mutating func folder(_ key: String, _ what: String = "a folder") -> String? {
            guard let given = value(key) else { return nil }
            if let s = path(given) { return s }
            wrong(key, "\"\(key)\" must be \(what), as a text: \"\(key)\": \"…\"")
            return nil
        }

        /// An object with a module name for each folder, or a list of folders.
        mutating func sources() -> ([String], [String: String])? {
            guard let given = value("sources") else { return nil }
            let pairs: [(LynValue, LynValue)] = given.objectValue.map { $0.map { (.string($0.0), $0.1) } } ?? given.arrayValue?.map { ($0, "App") } ?? []
            var folders: [String] = [], modules: [String: String] = [:]
            for (folder, module) in pairs {
                guard let f = path(folder), let m = module.stringValue else { folders = []; break }
                if modules[f] == nil { folders.append(f) }
                modules[f] = m
            }
            if folders.isEmpty { stop("sources", "\"sources\" must be the source folders: \"sources\": { \"ui\": \"App\" }, or [\"ui\"]"); return nil }
            return (folders, modules)
        }

        mutating func wrong(_ key: String, _ message: String) { wrongKeys.append(error(message, at: key)) }
        mutating func stop(_ key: String, _ message: String) { if problem == nil { problem = error(message, at: key) } }

        func error(_ message: String, at key: String) -> CompileError {
            let found = text.range(of: "\"\(key)\"\\s*:", options: .regularExpression)
            return error(message, atByte: found.map { text.utf8.distance(from: text.startIndex, to: $0.lowerBound) } ?? 0)
        }

        private func error(_ message: String, atByte offset: Int) -> CompileError {
            let before = Array(text.utf8.prefix(offset))
            return CompileError(message, file: path, line: before.filter { $0 == 10 }.count + 1, column: before.reversed().prefix { $0 != 10 }.count + 1)
        }
    }
}
