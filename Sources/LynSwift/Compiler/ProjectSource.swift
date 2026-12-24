import Foundation

/// A project's `.lyns` files as they are on the disk now, for Studio and the generators. Nothing of it runs: in the app that
/// `lyns serve` started, what runs was compiled before.
struct ProjectSource: Sendable {
    struct ServerFunction: Sendable {
        let function: CompiledFunction
        let file: String
        /// Where browser code calls it: "ui/pages/index.lyns:12"
        let callers: [String]
    }

    let paths: [String]
    let files: [CompiledFile]
    let problems: [CompileError]
    /// How long reading them took, and how many had changed since the time before
    let durationMs: Double
    let changed: Int

    var components: [CompiledFunction] { files.flatMap(\.components) }
    let serverFunctions: [ServerFunction]
}

extension LynProject {
    /// The files as they are, read again when one changed.
    func source() -> ProjectSource {
        let start = Date()
        let paths = discoverSourceFiles()
        var stamps: [String: String] = [:]
        for path in paths + swiftFiles() + [(rootDir as NSString).appendingPathComponent("lyn.json")] {
            let a = try? FileManager.default.attributesOfItem(atPath: path)
            stamps[path] = "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0):\((a?[.size] as? NSNumber)?.intValue ?? -1)"
        }
        if let last = scanned.current, last.stamps == stamps { return last.source }
        let old = scanned.current?.stamps ?? [:]
        let (files, _, problems) = compileAll()
        var calls: [String: [String]] = [:]
        for f in files {
            for c in f.components {
                for name in c.calledServerFunctions {
                    let lines = Self.lines(calling: name, in: c.decl.src, c.decl.body)
                    calls[name, default: []] += (lines.isEmpty ? [c.sourceLine] : lines).map { "\(relativePath(f.filePath)):\($0)" }
                }
            }
        }
        let functions = files.flatMap { f in
            f.serverFunctions.compactMap { fn in calls[fn.name].map { ProjectSource.ServerFunction(function: fn, file: relativePath(f.filePath), callers: $0) } }
        }
        let source = ProjectSource(
            paths: paths, files: files, problems: config.wrongKeys + problems, durationMs: Date().timeIntervalSince(start) * 1000,
            changed: paths.filter { old[$0] != stamps[$0] }.count, serverFunctions: functions
        )
        scanned.current = (stamps, source)
        return source
    }

    /// Every file that compiles, and what is wrong with the others.
    func compileAll(replacing: (path: String, text: String)? = nil) -> (files: [CompiledFile], declared: [CompileError], problems: [CompileError]) {
        let (symbols, declared) = declarations(replacing: replacing)
        var problems = declared, files: [CompiledFile] = []
        for path in Set(discoverSourceFiles() + [replacing?.path].compactMap { $0 }).sorted() {
            do {
                if let r = replacing, r.path == path {
                    files.append(try FileCompiler.compile(source: r.text, filePath: path, moduleName: moduleName(for: path), symbols: symbols))
                } else {
                    files.append(try compile(path, symbols))
                }
            } catch let e as CompileError {
                if !problems.contains(where: { $0.file == e.file && $0.line == e.line && $0.message == e.message }) { problems.append(e) }
            } catch {
                if !problems.contains(where: { $0.file == path }) { problems.append(CompileError(error.localizedDescription, file: path)) }
            }
        }
        // (with a file missing, a guard could seem unused)
        return (files, declared, problems.isEmpty ? checkTogether(files) : problems)
    }

    /// Whether the project still builds with a new file, which another file's names or a page's URL can keep it from.
    /// What was wrong before stays out of it.
    func checkFits(_ path: String, _ text: String, url: String? = nil) throws {
        reloadConfig()
        if let p = config.problem { throw p }
        let before = compileAll().problems
        let (files, declared, after) = compileAll(replacing: (path, text))
        func has(_ list: [CompileError], _ e: CompileError) -> Bool { list.contains { $0.file == e.file && $0.message == e.message } }
        // (a file names one problem at a time: one that was broken before may name its next one now)
        let broken = Set(before.map(\.file)).subtracting([path])
        if let new = after.first(where: { !has(before, $0) && (has(declared, $0) || !broken.contains($0.file)) }) { throw new }
        guard let url else { return }
        let taken = routePlan(files).pages.first { $0.pattern == url && $0.file != path }.map(\.file)
            ?? files.first { $0.filePath != path && $0.serverFunctions.contains { $0.route?.method == "GET" && $0.route?.path == url } }?.filePath
        if let taken { throw LynFrameworkError("The page would not work here, so it was not kept: \(relativePath(taken)) has the URL \(url) already") }
    }

    /// One change of the project's files at a time, in this program and others.
    func whileChanging<T>(_ body: () throws -> T) throws -> T {
        try Files.locked((config.cacheDir as NSString).appendingPathComponent("project.lock"), body)
    }

    /// The lines where a function is called.
    private static func lines(calling name: String, in src: Src, _ range: Range<Int>) -> [Int] {
        var out: [Int] = []
        walk(src, range) { found, offset in if found == name { out.append(src.line(offset)) } }
        return Array(Set(out)).sorted()
    }

    /// The functions that code calls, and the components in its markup.
    static func names(in src: Src, _ range: Range<Int>? = nil) -> Set<String> {
        var out: Set<String> = []
        walk(src, range ?? 0..<src.chars.count) { name, _ in out.insert(name) }
        return out
    }

    private static func walk(_ src: Src, _ range: Range<Int>, _ found: (String, Int) -> Void) {
        func look(_ r: Range<Int>) {
            guard !r.isEmpty, r.upperBound <= src.chars.count, let toks = try? Lexer.tokens(src, r) else { return }
            for (i, t) in toks.enumerated() {
                if t.kind == .ident, i + 1 < toks.count, toks[i + 1].text == "(", !(i > 0 && toks[i - 1].text == "func") { found(t.text, t.range.lowerBound) }
                if let j = t.jsx { inside(j) }
            }
        }
        func inside(_ j: JsxElement) {
            if j.isComponent { found(j.tag, j.offset) }
            for a in j.attributes { if case .expr(let code) = a.kind, a.valueOffset >= 0 { look(a.valueOffset..<(a.valueOffset + code.count)) } }
            for k in j.children {
                switch k {
                case .element(let x): inside(x)
                case .expr(let code, let o): look((o + 1)..<(o + 1 + code.count))
                case .text: break
                }
            }
        }
        look(range)
    }
}
