import Foundation

extension LynProject {
    /// The component graph Lyn Studio draws: every component with its props, the components it renders (and the props
    /// it passes them), the pages and layouts, and the contexts each component reads or writes: shared browser state
    /// (`context("key", first)`) and request values on the server (`Context.get("key")`).
    ///
    /// `{components: [{id, name, file, line, kind, route, layouts, props, renders, contexts}], contexts: [{id, key, kind,
    /// default, readers, writers}], problems: [{file, line, message}]}`, the same in every Lyn port.
    public func graph() -> LynValue {
        let (symbols, declared) = declarations()
        var problems = declared
        var scans: [(path: String, scan: FileScan)] = []
        var compiled: [String: CompiledFile] = [:]
        for path in discoverSourceFiles() {
            // (a file that can't be read is among what declarations() found wrong)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8), let scan = try? FileScan(Src(text, file: path)) else { continue }
            scans.append((path, scan))
            do {
                compiled[path] = try compile(path, symbols)
            } catch let e as CompileError {
                problems.append(e)
            } catch {
                problems.append(CompileError(error.localizedDescription, file: path))
            }
        }

        // Pages and layouts, as the app's routes have them (a file that doesn't compile still has its routes)
        let outlines = scans.filter { compiled[$0.path] == nil }.map { FileCompiler.outline($0.scan, filePath: $0.path, moduleName: moduleName(for: $0.path)) }
        let plan = routePlan(Array(compiled.values) + outlines)
        var routeOf: [String: String] = [:]
        var layoutsOf: [String: [String]] = [:]
        var layouts = Set(plan.rootLayout.map { [$0] } ?? [])
        for p in plan.pages where routeOf[p.component.name] == nil {
            routeOf[p.component.name] = p.pattern
            layoutsOf[p.component.name] = p.layouts
            layouts.formUnion(p.layouts)
        }

        var contexts: [String: (key: String, kind: String, first: String?, readers: [String], writers: [String])] = [:]
        func use(_ kind: String, _ key: String, _ who: String, _ access: String, first: String? = nil) {
            let id = kind + ":" + key
            var c = contexts[id] ?? (key, kind, nil, [], [])
            if c.first == nil { c.first = first }
            if access == "write" {
                if !c.writers.contains(who) { c.writers.append(who) }
            } else if !c.readers.contains(who) {
                c.readers.append(who)
            }
            contexts[id] = c
        }

        var components: [(file: String, line: Int, value: LynValue)] = []
        for (path, scan) in scans {
            let file = relativePath(path)
            let compiledFunctions = Dictionary((compiled[path]?.functions ?? []).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            for f in scan.functions {
                let code = f.src[f.start..<min(f.body.upperBound, f.src.chars.count)]
                // Request values on the server: any function can read or set them
                let server = Self.serverContextUses(code)
                for (key, access) in server { use("server", key, f.name, access) }
                guard f.isComponent else { continue }

                let walk = GraphWalk(f.src, symbols)
                walk.code(f.body)

                var uses: [LynValue] = []
                // What the compiler found, or for a file that doesn't compile, the declarations as written
                let declaredContexts = compiled[path] != nil ? compiledFunctions[f.name]?.contextDecls ?? [] : Self.contextDeclarations(f.src[f.body])
                for c in declaredContexts {
                    // (`var cart = context(...)` itself is a change the compiler's scan counts)
                    let declaredByAssigning = Self.count(#"\b(?:var|let)\s+\#(NSRegularExpression.escapedPattern(for: c.name))\s*="#, in: f.src[f.body])
                    let writes = walk.changed.filter { $0 == c.name }.count > declaredByAssigning
                    use("client", c.key, f.name, "read", first: c.defaultExpr)
                    if writes { use("client", c.key, f.name, "write") }
                    uses.append(.object([
                        ("id", .string("client:" + c.key)), ("key", .string(c.key)), ("kind", "client"),
                        ("access", .string(writes ? "write" : "read")), ("variable", .string(c.name))
                    ]))
                }
                for (key, access) in server {
                    uses.append(.object([("id", .string("server:" + key)), ("key", .string(key)), ("kind", "server"), ("access", .string(access))]))
                }

                let props: [LynValue] = f.params.map { p in
                    .object([
                        ("name", .string(p.name)), ("type", .string(p.typeText)),
                        ("required", .bool(p.defaultText == nil && !p.type.isOptional)),
                        ("default", p.defaultText.map { .string($0) } ?? .null)
                    ])
                }
                let kind = routeOf[f.name] != nil ? "page" : layouts.contains(f.name) ? "layout" : "component"
                components.append((file, f.line, .object([
                    ("id", .string(f.name)), ("name", .string(f.name)), ("file", .string(file)), ("line", .int(Int64(f.line))),
                    ("kind", .string(kind)), ("route", routeOf[f.name].map { .string($0) } ?? .null),
                    ("layouts", .array((layoutsOf[f.name] ?? []).map { .string($0) })),
                    ("props", .array(props)), ("renders", .array(walk.renders)), ("contexts", .array(uses))
                ])))
            }
        }

        // What the bootstrap file sets for every request
        if let b = config.bootstrap, let text = try? String(contentsOfFile: b, encoding: .utf8) {
            for (key, access) in Self.serverContextUses(text) { use("server", key, relativePath(b), access) }
        }

        components.sort { ($0.file, $0.line) < ($1.file, $1.line) }
        let contextList: [LynValue] = contexts.keys.sorted().map { id in
            let c = contexts[id]!
            return .object([
                ("id", .string(id)), ("key", .string(c.key)), ("kind", .string(c.kind)), ("default", c.first.map { .string($0) } ?? .null),
                ("readers", .array(c.readers.map { .string($0) })), ("writers", .array(c.writers.map { .string($0) }))
            ])
        }
        let problemList: [LynValue] = problems.map { e in
            .object([("file", .string(relativePath(e.file))), ("line", .int(Int64(e.line))), ("message", .string(e.message))])
        }
        return .object([("components", .array(components.map(\.value))), ("contexts", .array(contextList)), ("problems", .array(problemList))])
    }

    /// [key, read|write] for each `Context.get/has/use/set/define/forget` with a literal key.
    static func serverContextUses(_ code: String) -> [(String, String)] {
        guard let re = try? NSRegularExpression(pattern: #"\bContext\.(get|has|use|set|define|forget)\(\s*"([^"\\]+)""#) else { return [] }
        var out: [(String, String)] = []
        for m in re.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            guard let fn = Range(m.range(at: 1), in: code), let key = Range(m.range(at: 2), in: code) else { continue }
            let use = (String(code[key]), ["get", "has", "use"].contains(String(code[fn])) ? "read" : "write")
            if !out.contains(where: { $0 == use }) { out.append(use) }
        }
        return out
    }

    /// `var cart: [String] = context("cart", [])`, read from the text.
    static func contextDeclarations(_ code: String) -> [(name: String, key: String, defaultExpr: String)] {
        let pattern = #"(?m)^\s*(?:var|let)\s+(\w+)\s*(?::[^=\n]+)?=\s*(?:try\s+)?context\(\s*"([^"\\]+)"\s*,\s*(.*)\)\s*;?\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { m in
            guard let n = Range(m.range(at: 1), in: code), let k = Range(m.range(at: 2), in: code), let d = Range(m.range(at: 3), in: code) else { return nil }
            return (String(code[n]), String(code[k]), code[d].trimmingCharacters(in: .whitespaces))
        }
    }

    private static func count(_ pattern: String, in text: String) -> Int {
        (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
    }
}

/// Walks a component's code with the compiler's lexer: the component tags of its markup, nested ones (in attribute
/// values and `{...}`) included, and the names its code changes (handlers too).
private final class GraphWalk {
    let src: Src
    let symbols: Symbols
    var renders: [LynValue] = []
    var changed: [String] = []

    init(_ src: Src, _ symbols: Symbols) { self.src = src; self.symbols = symbols }

    func code(_ range: Range<Int>) {
        guard !range.isEmpty, range.upperBound <= src.chars.count else { return }
        if let scan = try? SwiftParser.scan(src, range) { changed += scan.changed }
        guard let toks = try? Lexer.tokens(src, range) else { return }
        for t in toks { if let j = t.jsx { element(j) } }
    }

    private func element(_ j: JsxElement) {
        if j.isComponent {
            var props = j.attributes.map(\.name)
            let hasChildren = j.children.contains { if case .text(let s, _) = $0 { return !s.allSatisfy(\.isWhitespace) } else { return true } }
            if hasChildren && !props.contains("children") { props.append("children") }
            var seen: Set<String> = []
            props = props.filter { seen.insert($0).inserted }
            renders.append(.object([
                ("component", symbols.functions[j.tag]?.isComponent == true ? .string(j.tag) : .null),
                ("tag", .string(j.tag)), ("props", .array(props.map { .string($0) })), ("line", .int(Int64(src.line(j.offset))))
            ]))
        }
        for a in j.attributes {
            if case .expr(let value) = a.kind, a.valueOffset >= 0 { code(a.valueOffset..<(a.valueOffset + value.count)) }
        }
        for k in j.children {
            switch k {
            case .element(let x): element(x)
            case .expr(let value, let o): code((o + 1)..<(o + 1 + value.count))
            case .text: break
            }
        }
    }
}
