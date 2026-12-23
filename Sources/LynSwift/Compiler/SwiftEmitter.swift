import Foundation

/// Writes a `.lyns` file as the Swift that swiftc compiles: the source as it is, line for line, with the markup turned
/// into calls and, in components, the values the browser needs kept on the way. `#sourceLocation` makes swiftc's errors
/// point at the `.lyns` file.
final class SwiftEmitter {
    private let src: Src
    private let symbols: Symbols
    private var out = ""
    private var line = 1 // of the source, where `out` is
    /// Where `LynPlace.at()` goes in the function that is written
    private var marks: [Int: Bool] = [:]

    init(_ src: Src, _ symbols: Symbols) {
        self.src = src
        self.symbols = symbols
    }

    struct Part { let fn: FuncDecl; let component: ComponentCompiler? }

    func file(_ parts: [Part]) throws -> String {
        out = ""
        put("import LynSwift; import Foundation\n")
        out += "#sourceLocation(file: \(swiftLiteral(src.file)), line: 1)\n"
        line = 1
        var pos = 0
        for p in parts {
            let fn = p.fn
            // Directives are the compiler's, not swiftc's
            for d in fn.directives.sorted(by: { $0.offset < $1.offset }) where d.text.hasPrefix("@") {
                try copy(pos..<d.offset, nil)
                pos = d.offset + d.text.count
                newlines(in: d.offset..<pos)
            }
            guard let c = p.component else {
                try copy(pos..<fn.body.lowerBound, nil)
                throwing = fn.throwsErrors
                marks = throwing ? PlaceMarks(fn).at : [:]
                try copy(fn.body, nil)
                pos = fn.body.upperBound
                continue
            }
            throwing = true
            try copy(pos..<(fn.paren - parameterLength(fn)), nil)
            // the parameters, with the component's context first
            var at = fn.paren - parameterLength(fn)
            put("_ __lyn: ComponentContext\(fn.params.isEmpty ? "" : ", ")")
            for q in fn.params where q.name == "children" {
                try copy(at..<q.typeOffset, nil)
                put("LynNode")
                at = q.typeOffset + q.typeText.count
            }
            try copy(at..<fn.afterParams, nil)
            if !fn.throwsErrors { put(" throws") }
            try copy(fn.afterParams..<fn.body.lowerBound, nil)
            put(" __lyn.begin(\(plan(c)));")
            marks = PlaceMarks(fn).at
            try copy(fn.body, c)
            pos = fn.body.upperBound
        }
        try copy(pos..<src.chars.count, nil)
        out += "\n#sourceLocation()\n"
        return out
    }

    /// From the first parameter to `)`.
    private func parameterLength(_ fn: FuncDecl) -> Int {
        guard let first = fn.params.first else { return 0 }
        return fn.paren - first.offset
    }

    private func plan(_ c: ComponentCompiler) -> String {
        let values = c.captures.filter { $0.need != Bdd.no }.map { "(\(swiftLiteral($0.key)), \($0.id), \(c.literal($0.need)), \(c.literal($0.whole)))" }
        let states = c.states.filter { $0.need != Bdd.no }.map { "(\(swiftLiteral($0.name)), \(c.literal($0.need)), \(c.literal($0.whole)))" }
        let fields = c.uses.filter { $0.value != Bdd.no }.sorted { ($0.key.path.count, $0.key.path.joined(separator: "."), $0.key.whole ? 1 : 0) < ($1.key.path.count, $1.key.path.joined(separator: "."), $1.key.whole ? 1 : 0) }
            .map { "([\($0.key.path.map(swiftLiteral).joined(separator: ", "))], \($0.key.whole), \(c.literal($0.value)))" }
        return "LynPlan(interactive: \(c.isInteractive), \(symbols.hasLive(c.fn) ? "live: true, " : "")values: [\(values.joined(separator: ", "))], states: [\(states.joined(separator: ", "))]\(fields.isEmpty ? "" : ", fields: [\(fields.joined(separator: ", "))]"))"
    }

    private var throwing = false

    private func put(_ s: String) {
        out += s
        for c in s where c == "\n" { line += 1 }
    }
    private func newlines(in r: Range<Int>) { for i in r where src.chars[i] == "\n" { put("\n") } }
    /// Goes on at the source's line, when what was written is behind it.
    private func sync(_ offset: Int) {
        let want = src.line(offset)
        while line < want { put("\n") }
    }

    // MARK: Source

    /// The source in r, with its markup as calls and a component's edits made.
    private func copy(_ r: Range<Int>, _ c: ComponentCompiler?, plain: Bool = false) throws {
        guard !r.isEmpty else { return }
        let e = c?.edits
        func keep(_ capture: Int?) -> Bool { capture == nil || c!.wanted.contains(capture!) }
        var opens: [Int: [String]] = [:]
        var closes: [Int: [String]] = [:]
        // The outermost first; of two around the same code, the one made first
        let wraps = (e?.wraps ?? []).enumerated().filter { keep($0.element.capture) && $0.element.range.lowerBound >= r.lowerBound && $0.element.range.upperBound <= r.upperBound }
            .sorted { ($0.element.range.count, -$0.offset) > ($1.element.range.count, -$1.offset) }.map(\.element)
        for w in wraps {
            opens[w.range.lowerBound, default: []].append(w.open)
            closes[w.range.upperBound, default: []].insert(w.close, at: 0)
        }
        var after: [Int: String] = [:]
        for a in e?.after ?? [] where keep(a.capture) { after[a.at, default: ""] += a.code }
        var hoists: [Int: [(String, Int)]] = [:]
        for h in e?.hoists ?? [] where keep(h.capture) { hoists[h.anchor, default: []].append((h.code, h.line)) }
        var skips: [Int: (Range<Int>, String)] = [:]
        for b in e?.blanks ?? [] { skips[b.lowerBound] = (b, "") }
        for x in e?.replaced ?? [] { skips[x.range.lowerBound] = (x.range, x.code) }
        var markup: [Int: JsxElement] = [:]
        for t in try Lexer.tokens(src, r) { if let j = t.jsx { markup[t.range.lowerBound] = j } }

        var i = r.lowerBound
        while i <= r.upperBound {
            for x in closes[i] ?? [] { put(x) }
            if i > r.lowerBound || after[i] != nil, let a = after[i] { put(a) }
            if i < r.upperBound, let isValue = marks.removeValue(forKey: i) { put(isValue ? "LynPlace.at(); return " : "LynPlace.at(); ") }
            for (code, ln) in hoists[i] ?? [] {
                out += "\n#sourceLocation(file: \(swiftLiteral(src.file)), line: \(ln))\n\(code)\n"
                out += "#sourceLocation(file: \(swiftLiteral(src.file)), line: \(src.line(i)))\n"
                line = src.line(i)
            }
            for x in opens[i] ?? [] { put(x) }
            if i == r.upperBound { break }
            if let (range, code) = skips[i], !range.isEmpty {
                put(code)
                newlines(in: range)
                i = range.upperBound
                continue
            }
            if let j = markup[i] {
                let tree = try SwiftParser.expression(src, j.offset..<j.endOffset)
                guard case .jsx(let x) = tree.k else { throw src.error("Markup", i) }
                let isIsland = c?.edits.islands.contains(i) ?? false
                let inBrowser = c != nil && !isIsland && (plain || c!.isBrowserMarkup(at: i) || (c!.isReactiveTree(c!.tree_) && c!.returns.contains { $0.contains(i) }))
                try element(x, c, plain: inBrowser)
                sync(j.endOffset)
                i = j.endOffset
                continue
            }
            let ch = src.chars[i]
            out.append(ch)
            if ch == "\n" { line += 1 }
            i += 1
        }
    }

    // MARK: Markup

    /// Markup as an expression: a closure that builds it, so each `{...}` is checked by itself.
    private func element(_ j: Jsx, _ c: ComponentCompiler?, plain: Bool) throws {
        if !throwing {
            var component: Jsx?
            Reads.eachJsx(Ex(.jsx(j), j.r)) { if $0.isComponent && component == nil { component = $0 } }
            if let component { throw src.error("<\(component.tag)> can fail while it renders: declare this function with `throws`", component.r.lowerBound) }
        }
        put("(\(throwing ? "try " : ""){ ()\(throwing ? " throws" : "") -> LynNode in var __b = LynMarkup(\(c == nil ? "" : "__lyn")); ")
        try build(j, c, plain)
        put("return __b.node }())")
    }

    private var tryWord: String { throwing ? "try " : "" }

    /// The same for code in markup. Every place that calls this is a statement of its own
    private func mark(_ r: Range<Int>) {
        if throwing, src[r].contains("try") { put("LynPlace.at(); ") }
    }

    private func build(_ j: Jsx, _ c: ComponentCompiler?, _ plain: Bool) throws {
        var closing = ""
        if let p = j.attrs.first(where: { $0.name == "permission" }) {
            put("if Permissions.allowed(")
            switch p.value {
            case .text(let s): put(swiftLiteral(s))
            case .code(let e): try code(e, c, plain)
            default: throw src.error("permission={...} is a permission's name", p.offset)
            }
            put(") { ")
            closing = "}; "
        }
        if j.isComponent {
            if let n = c?.edits.blocks[j.r.lowerBound] {
                put("\(tryWord)__b.child(__lyn.block(\(n), try LynMarkup.children(__lyn) { (__b: inout LynMarkup) throws in ")
                try component(j, c, true)
                put("})); ")
            } else { try component(j, c, plain) }
        } else if c == nil, let h = j.attrs.first(where: { if case .handler = $0.value { return true } else { return false } }) {
            throw src.error("Event handlers go in a component's markup (a function with a capital first letter), where the browser gets their code", h.offset)
        } else {
            put("__b.open(\(swiftLiteral(j.tag))\(c?.edits.elements[j.r.lowerBound].map { ", element: \($0)" } ?? "")); ")
            for a in j.attrs where a.name != "permission" && a.name != "key" {
                switch a.value {
                case .flag: put("__b.flag(\(swiftLiteral(a.name))); ")
                case .text(let s): put("__b.text(\(swiftLiteral(a.name)), \(swiftLiteral(s))); ")
                case .handler: break
                case .code(let e):
                    sync(e.r.lowerBound)
                    mark(e.r)
                    put("\(tryWord)__b.attribute(\(swiftLiteral(a.name)), ")
                    try code(e, c, plain)
                    put("); ")
                }
            }
            try children(j, c, plain)
            put("__b.close(); ")
        }
        put(closing)
    }

    private func children(_ j: Jsx, _ c: ComponentCompiler?, _ plain: Bool) throws {
        for k in j.kids {
            switch k {
            case .text(let s): put("__b.text(\(swiftLiteral(s))); ")
            case .element(let x): try build(x, c, plain)
            case .code(let e):
                sync(e.r.lowerBound)
                mark(e.r)
                put("\(tryWord)__b.child(")
                if let n = c?.edits.texts[e.r.lowerBound] {
                    put("__lyn.reactive(\(n), ")
                    try code(e, c, plain)
                    put(")")
                } else if let n = c?.edits.blocks[e.r.lowerBound] {
                    put("__lyn.block(\(n), ")
                    try code(e, c, true)
                    put(")")
                } else { try code(e, c, plain) }
                put("); ")
            }
        }
    }

    private func code(_ e: Ex, _ c: ComponentCompiler?, _ plain: Bool) throws {
        // `{cond ? <a/> : nil}`: both sides as markup, whatever their types
        if case .ternary(let t, let a, let b) = e.bare.k, Reads.markup(a).any || Reads.markup(b).any {
            put("((")
            try copy(e.bare.r.lowerBound..<t.r.upperBound, c, plain: plain)
            put(") ? ")
            for (i, x) in [a, b].enumerated() {
                if i == 1 { put(" : ") }
                sync(x.r.lowerBound)
                let isEmpty: Bool
                switch x.bare.k {
                case .null: isEmpty = true
                case .array(let items): isEmpty = items.isEmpty
                default: isEmpty = false
                }
                if isEmpty { put("LynNode.empty") } else {
                    put("(\(tryWord)LynNode.of(")
                    try code(x, c, plain)
                    put("))")
                }
            }
            put(")")
            return
        }
        try copy(e.r, c, plain: plain)
    }

    private func component(_ j: Jsx, _ c: ComponentCompiler?, _ plain: Bool) throws {
        guard let d = symbols.functions[j.tag], d.isComponent else {
            if symbols.complete { throw src.error("There is no component <\(j.tag)> in the project", j.r.lowerBound) }
            put("__b.text(\(swiftLiteral("<\(j.tag)>"))); ") // (a file on its own: only the project's compile is run)
            return
        }
        for a in j.attrs where a.name != "permission" && a.name != "key" && !d.params.contains(where: { $0.name == a.name }) {
            let names = d.params.map(\.name).filter { $0 != "children" }
            throw src.error("<\(j.tag)> has no '\(a.name)'\(names.isEmpty ? "" : ": it takes \(names.joined(separator: ", "))")", a.offset)
        }
        if !j.kids.isEmpty && !d.params.contains(where: { $0.name == "children" }) {
            throw src.error("<\(j.tag)> doesn't take what is inside its tag: give it a parameter `children: LynNode`", j.r.lowerBound)
        }
        sync(j.r.lowerBound)
        put("LynPlace.at(); try __b.component(\(swiftLiteral(j.tag)), plain: \(plain)) { __c in try \(j.tag)(__c")
        for p in d.params {
            let label = p.label.map { "\($0): " } ?? ""
            if p.name == "children" {
                if j.kids.isEmpty { if p.defaultText == nil { put(", \(label)LynNode.empty") }; continue }
                put(", \(label)try LynMarkup.children(\(c == nil ? "" : "__lyn")) { (__b: inout LynMarkup) throws in ")
                try children(j, c, plain)
                put("}")
                continue
            }
            guard let a = j.attrs.first(where: { $0.name == p.name }) else {
                if p.defaultText == nil && !p.type.isOptional { throw src.error("<\(j.tag)> needs '\(p.name)'", j.r.lowerBound) }
                if p.defaultText == nil { put(", \(label)nil") }
                continue
            }
            put(", \(label)")
            switch a.value {
            case .flag: put("true")
            case .text(let s): put(swiftLiteral(s))
            case .code(let e): put("("); try copy(e.r, c, plain: plain); put(")")
            case .handler: throw src.error("<\(j.tag)> can't take an event handler (\(a.name)): components get values", a.offset)
            }
        }
        put(") }; ")
    }
}

// MARK: - Registration

/// The code that tells the running app what a file has.
enum Registration {
    static func attributes(_ a: HandlerAttributes) -> String {
        let perms = a.permissions.map(permission).joined(separator: ", ")
        let limits = a.rateLimits.map { "RateLimitSpec(max: \($0.max), decaySeconds: \($0.decaySeconds), by: \(swiftLiteral($0.by)))" }.joined(separator: ", ")
        return "HandlerAttributes(authRequired: \(a.authRequired), authAbility: \(optional(a.authAbility)), permissions: [\(perms)], rateLimits: [\(limits)], middlewareNames: [\(a.middlewareNames.map(swiftLiteral).joined(separator: ", "))], service: \(optional(a.service)))"
    }
    private static func permission(_ p: PermissionSpec) -> String {
        "PermissionSpec(key: \(swiftLiteral(p.key)), label: \(swiftLiteral(p.label)), group: \(swiftLiteral(p.group)), description: \(swiftLiteral(p.description)), fallback: \(swiftLiteral(p.fallback)), enforce: \(p.enforce))"
    }
    private static func optional(_ s: String?) -> String { s.map(swiftLiteral) ?? "nil" }
    private static func value(_ v: LynValue) -> String {
        switch v {
        case .null: return ".null"
        case .bool(let b): return ".bool(\(b))"
        case .int(let i): return ".int(\(i))"
        case .double(let d): return ".double(\(d))"
        case .string(let s): return ".string(\(swiftLiteral(s)))"
        case .array: return ".array([])"
        case .object: return ".object([:])"
        }
    }
    static func params(_ f: FuncDecl) -> String {
        specs(zip(f.params, f.rpcParams).filter { $0.0.typeText != "Request" }.map(\.1))
    }
    static func specs(_ params: [RpcParamSpec]) -> String {
        "[" + params.map { p in
            "RpcParamSpec(\(swiftLiteral(p.name)), type: .\(p.type.rawValue), optional: \(p.optional)\(p.defaultValue.map { ", defaultValue: \(value($0))" } ?? ""))"
        }.joined(separator: ", ") + "]"
    }

    static func component(_ f: FuncDecl, _ c: ComponentCompiler, _ d: Directives, js: String, debugJs: String? = nil) -> String {
        let args = f.params.map { p -> String in
            let label = p.label.map { "\($0): " } ?? ""
            if p.name == "children" { return ", \(label)LynArg.children(props)" }
            return ", \(label)\(argument(p, "props"))"
        }.joined()
        return """
            ComponentRegistry.register(ComponentRegistry.Entry(
                name: \(swiftLiteral(f.name)),
                renderer: { props, ctx in try \(f.name)(ctx\(args)).renderHtml() },
                minifiedJs: \(swiftLiteral(js)),\(debugJs.map { "\n                debugJs: \(swiftLiteral($0))," } ?? "")
                isInteractive: \(c.isInteractive),
                permissions: [\(d.attributes.permissions.map(permission).joined(separator: ", "))],
                propNames: [\(f.params.map { swiftLiteral($0.name) }.joined(separator: ", "))],
                sourceFile: \(swiftLiteral(f.src.file)),
                attributes: \(attributes(d.attributes))
            ))

        """
    }
    private static func argument(_ p: ParamDecl, _ from: String) -> String {
        let args = "\(from), \(swiftLiteral(p.name)), as: \(p.typeText).self"
        if let d = p.defaultText { return "try (LynArg.value(\(args)) ?? (\(d)))" }
        return p.type.isOptional ? "try (LynArg.value(\(args)) ?? nil)" : "try LynArg.required(\(args))"
    }

    private static func call(_ f: FuncDecl) -> String {
        let args = f.params.map { p -> String in
            let label = p.label.map { "\($0): " } ?? ""
            if p.typeText == "Request" { return "\(label)request" }
            return "\(label)\(argument(p, "args"))"
        }.joined(separator: ", ")
        return "\(f.throwsErrors ? "try " : "")\(f.name)(\(args))"
    }

    /// A function handlers call over the network.
    static func function(_ f: FuncDecl, _ d: Directives, exposed: Bool) -> String {
        let run = f.returns == .void ? "\(call(f)); return .null" : "return try LynJson.encode(\(call(f)))"
        return """
            ServerRegistry.register(ServerRegistry.Entry(
                name: \(swiftLiteral(f.name)), params: \(params(f)), attributes: \(attributes(d.attributes)),
                sourceFile: \(swiftLiteral(f.src.file)), exposed: \(exposed)
            ) { _, args in \(run) })

        """
    }

    static func endpoint(_ f: FuncDecl, _ r: RouteDirective, _ d: Directives) -> String {
        let run = f.returns == .void ? "\(call(f)); return Response.noContent()" : "return try LynArg.response(\(call(f)))"
        return """
            routes.addEndpoint(EndpointRoute(
                method: \(swiftLiteral(r.method)), pattern: \(swiftLiteral(r.path)), name: \(swiftLiteral(f.name)), params: \(params(f)),
                attributes: \(attributes(d.attributes)), acceptsRawRequestOrUpload: \(f.params.contains { $0.typeText == "Request" }), sourceFile: \(swiftLiteral(f.src.file))
            ) { request, given in let args = try LynArg.endpoint(given, \(params(f)), request); \(run) })

        """
    }

    static func admin(_ f: FuncDecl, _ a: AdminSpec, _ d: Directives) -> String {
        let spec = "AdminSpec(group: \(swiftLiteral(a.group)), type: AdminRendererType(rawValue: \(swiftLiteral(a.type.rawValue)))!, title: \(optional(a.title)), description: \(swiftLiteral(a.description)), icon: \(swiftLiteral(a.icon)), order: \(a.order), groupOrder: \(a.groupOrder.map(String.init) ?? "nil"), ability: \(optional(a.ability)), columns: [\(a.columns.map(swiftLiteral).joined(separator: ", "))], confirm: \(optional(a.confirm)), danger: \(a.danger), autoLoad: \(a.autoLoad.map(String.init) ?? "nil"), submitLabel: \(optional(a.submitLabel)), hidden: \(a.hidden))"
        return "    Admin.registerCompiled(id: \(swiftLiteral(f.name)), spec: \(spec), params: \(params(f)), attributes: \(attributes(d.attributes)), source: \(swiftLiteral("\(f.src.file):\(f.line)")))\n"
    }
}
