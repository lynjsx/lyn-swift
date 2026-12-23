import Foundation

/// Renders a component without compiled code, for a LynProject used on its own (tests of markup, the showcase apps'
/// pages). It knows plain values, text, markup, `?:` and `if`. Anything else is an error that names the line: real Swift
/// runs in the app that `lyns serve` and `lyns build` make.
struct Interpreter {
    private let c: ComponentCompiler
    private let ctx: ComponentContext
    private var values: [String: LynValue] = [:]
    private var nodes: [String: LynNode] = [:]
    private var assigned: Set<String> = []

    static func render(_ c: ComponentCompiler, _ props: [String: LynValue], _ ctx: ComponentContext) throws -> String {
        var i = Interpreter(c: c, ctx: ctx)
        ctx.begin(LynPlan(
            interactive: c.isInteractive,
            values: c.captures.filter { $0.need != Bdd.no }.map { ($0.key, $0.id, i.when($0.need), i.when($0.whole)) },
            states: c.states.filter { $0.need != Bdd.no }.map { ($0.name, i.when($0.need), i.when($0.whole)) },
            fields: c.uses.filter { $0.value != Bdd.no }.map { ($0.key.path, $0.key.whole, i.when($0.value)) }
        ))
        for p in c.fn.params {
            if p.name == "children" { i.nodes["children"] = LynArg.children(props) }
            else if let v = props[p.name] { i.values[p.name] = v }
            else if let d = p.defaultText { i.values[p.name] = try i.value(SwiftParser.expression(Src(d, file: c.src.file), 0..<d.count)) }
            else if p.type.isOptional { i.values[p.name] = .null }
            else { throw RpcError("Missing '\(p.name)'", status: 400) }
        }
        let root = c.isReactiveTree(c.tree_)
        let stmts = try SwiftParser.statements(c.src, c.fn.body)
        let out = try i.run(stmts, root)
        return (out ?? .empty).renderHtml()
    }

    private init(c: ComponentCompiler, ctx: ComponentContext) { self.c = c; self.ctx = ctx }

    private func when(_ f: Bdd.F) -> [[Int]] { c.bdd.ways(f).map { $0.map { v, yes in yes ? c.atoms[v]!.id : -c.atoms[v]!.id - 1 } } }

    private func unsupported(_ at: Int, _ what: String) -> CompileError {
        c.src.error("\(what) needs the compiled app: run it with `lyns serve` or `lyns build`", at)
    }

    private mutating func run(_ stmts: [Stmt], _ root: Bool) throws -> LynNode? {
        for s in stmts {
            switch s.k {
            case .local(let names, _, let written?, _) where names.count == 1:
                let n = names[0]
                let value = c.firstValue(names, written) ?? written
                if let st = c.states.first(where: { $0.name == n }) {
                    switch st.kind {
                    case .state: values[n] = ctx.state(n, "", try self.value(st.initial!))
                    case .context(let key): values[n] = try ctx.context(n, "", key, try self.value(st.initial!))
                    case .live, .call: throw unsupported(s.r.lowerBound, "This")
                    }
                } else if Reads.markup(value).any { nodes[n] = try node(value, true) } else { values[n] = try self.value(value) }
            case .assign("=", let target, let value):
                guard case .id(let n) = target.k, assigned.insert(n).inserted else { throw unsupported(s.r.lowerBound, "This assignment") }
                if Reads.markup(value).any { nodes[n] = try node(value, true) } else { values[n] = try self.value(value) }
            case .local(_, _, nil, _), .function: break
            case .ifs(let conds, let a, let b):
                var holds = true
                for x in conds {
                    guard case .test(let e) = x.k else { throw unsupported(x.r.lowerBound, "This condition") }
                    if try !truth(e) { holds = false; break }
                }
                if let out = try run(holds ? a : b ?? [], root) { return out }
            case .expr(let e):
                guard case .call(let f, let args) = e.bare.k, case .member(let on, let m, _) = f.k, case .id("Page") = on.k else {
                    if stmts.count == 1, Reads.markup(e).any { return try returned(e, root) }
                    throw unsupported(e.r.lowerBound, "This")
                }
                let a = try args.map { try value($0.value).coercedString }
                switch (m, a.count) {
                case ("title", 1): Page.title(a[0])
                case ("head", 1): Page.head(a[0])
                case ("meta", 2): Page.meta(a[0], a[1])
                case ("redirect", 1): try Page.redirect(a[0])
                case ("notFound", 0): try Page.notFound()
                default: throw unsupported(e.r.lowerBound, "This")
                }
            case .ret(let e):
                guard let e else { return .empty }
                return try returned(e, root)
            default: throw unsupported(s.r.lowerBound, "This statement")
            }
        }
        return nil
    }

    private mutating func returned(_ e: Ex, _ root: Bool) throws -> LynNode {
        for x in c.captures where x.need != Bdd.no || x.isDecision {
            switch x.source {
            case .name(let n): if let v = values[n] { ctx.held[x.id] = v.boolValue as Any? ?? v }
            case .ex(let e):
                let v = try? value(e)
                if let v { ctx.held[x.id] = v.boolValue as Any? ?? v }
            case .some(let e): ctx.held[x.id] = try value(e) != .null
            case .show(let e): ctx.held[x.id] = try value(e).coercedString
            case .permission(let e): ctx.held[x.id] = Permissions.allowed(try value(e).coercedString)
            case .auth(let ability): ctx.held[x.id] = ability.map { Auth.can($0) } ?? Auth.check()
            case .none: break
            }
        }
        return root ? ctx.rootBlock(try node(e, true)) : ctx.root(try node(e, false))
    }

    // MARK: Markup

    private func node(_ e: Ex, _ plain: Bool) throws -> LynNode {
        switch e.k {
        case .paren(let x): return try node(x, plain)
        case .jsx(let j):
            var m = LynMarkup(ctx)
            try build(j, plain, &m)
            return m.node
        case .ternary(let t, let a, let b): return try node(truth(t) ? a : b, plain)
        case .null: return .empty
        case .id(let n): if let x = nodes[n] { return x }; return try value(e).lynNode
        default: return text(e, try value(e))
        }
    }

    /// A Double 5 shows as 5.0.
    private func text(_ e: Ex, _ v: LynValue) -> LynNode {
        if case .double(let d) = v { return d.lynNode }
        return v.lynNode
    }

    private func build(_ j: Jsx, _ plain: Bool, _ m: inout LynMarkup) throws {
        if let p = j.attrs.first(where: { $0.name == "permission" }) {
            switch p.value {
            case .text(let s): if !Permissions.allowed(s) { return }
            case .code(let e): if !Permissions.allowed(try value(e).coercedString) { return }
            default: break
            }
        }
        if j.isComponent {
            guard ComponentRegistry.get(j.tag) != nil, !plain else { throw unsupported(j.r.lowerBound, "<\(j.tag)>") }
            var props: [String: LynValue] = [:]
            for a in j.attrs where a.name != "permission" && a.name != "key" {
                switch a.value {
                case .flag: props[a.name] = true
                case .text(let s): props[a.name] = .string(s)
                case .code(let e): props[a.name] = try value(e)
                case .handler: throw unsupported(a.offset, "A handler here")
                }
            }
            if !j.kids.isEmpty { props["children"] = .string(try LynMarkup.children(ctx) { try kids(j, plain, &$0) }.renderHtml()) }
            m.child(LynNode.raw(try ComponentRegistry.render(j.tag, props: props)))
            return
        }
        m.open(j.tag, element: plain ? nil : c.edits.elements[j.r.lowerBound])
        for a in j.attrs where a.name != "permission" && a.name != "key" {
            switch a.value {
            case .flag: m.flag(a.name)
            case .text(let s): m.text(a.name, s)
            case .code(let e): m.attribute(a.name, try value(e))
            case .handler: break
            }
        }
        try kids(j, plain, &m)
        m.close()
    }

    private func kids(_ j: Jsx, _ plain: Bool, _ m: inout LynMarkup) throws {
        for k in j.kids {
            switch k {
            case .text(let s): m.text(s)
            case .element(let x): try build(x, plain, &m)
            case .code(let e):
                if !plain, let n = c.edits.texts[e.r.lowerBound] { m.child(ctx.reactive(n, try node(e, true))) }
                else if !plain, let n = c.edits.blocks[e.r.lowerBound] { m.child(ctx.block(n, try node(e, true))) }
                else { m.child(try node(e, true)) }
            }
        }
    }

    // MARK: Values

    private func truth(_ e: Ex) throws -> Bool {
        guard case .bool(let b) = try value(e) else { throw unsupported(e.r.lowerBound, "This condition") }
        return b
    }

    private func value(_ e: Ex) throws -> LynValue {
        switch e.k {
        case .int(let s): if let i = Int64(s) { return .int(i) }
        case .double(let s): if let d = Double(s) { return .double(d) }
        case .bool(let b): return .bool(b)
        case .null: return .null
        case .paren(let x), .trying("try", let x): return try value(x)
        case .string(let parts):
            var out = ""
            for p in parts {
                switch p {
                case .text(let t): out += t
                case .code(let x):
                    guard case .text(let t) = text(x, try value(x)) else { throw unsupported(x.r.lowerBound, "This") }
                    out += t
                }
            }
            return .string(out)
        case .id(let n): if let v = values[n] { return v }
        case .unary("!", let x): return .bool(try !truth(x))
        case .ternary(let t, let a, let b): return try value(truth(t) ? a : b)
        case .array(let xs): return .array(try xs.map(value))
        case .dict(let ps): return .object(try ps.map { (try value($0.0).coercedString, try value($0.1)) })
        case .binary("&&", let a, let b): return .bool(try truth(a) && truth(b))
        case .binary("||", let a, let b): return .bool(try truth(a) || truth(b))
        case .binary(let op, let a, let b): if let v = try binary(op, try value(a), try value(b)) { return v }
        case .call(let f, let args):
            if case .id(let n) = f.k, ["isAllowed", "is_allowed"].contains(n), args.count == 1 { return .bool(Permissions.allowed(try value(args[0].value).coercedString)) }
            if case .member(let b, "path", _) = f.k, case .id("Page") = b.k { return .string(Page.path()) }
        default: break
        }
        throw unsupported(e.r.lowerBound, "`\(c.src.chars.count >= e.r.upperBound ? String(c.src[e.r].prefix(50)) : "This")`")
    }

    private func binary(_ op: String, _ a: LynValue, _ b: LynValue) throws -> LynValue? {
        switch (a, b) {
        case (.int(let x), .int(let y)):
            switch op {
            case "+", "-", "*":
                let r = op == "+" ? x.addingReportingOverflow(y) : op == "-" ? x.subtractingReportingOverflow(y) : x.multipliedReportingOverflow(by: y)
                return r.overflow ? nil : .int(r.partialValue)
            case "/": return y == 0 ? nil : .int(x / y)
            case "%": return y == 0 ? nil : .int(x % y)
            case "==": return .bool(x == y)
            case "!=": return .bool(x != y)
            case "<": return .bool(x < y)
            case ">": return .bool(x > y)
            case "<=": return .bool(x <= y)
            case ">=": return .bool(x >= y)
            default: return nil
            }
        case (.string(let x), .string(let y)):
            switch op {
            case "+": return .string(x + y)
            case "==": return .bool(x == y)
            case "!=": return .bool(x != y)
            default: return nil
            }
        case (.bool(let x), .bool(let y)): return op == "==" ? .bool(x == y) : op == "!=" ? .bool(x != y) : nil
        default: return nil
        }
    }
}

extension FileCompiler {
    /// Renders a component of a compiled file in this process, for what the interpreter knows. (Real Swift runs in the
    /// app that `lyns serve` builds.)
    public static func renderCompiledComponent(_ fn: CompiledFunction, props: [String: LynValue], ctx: ComponentContext) throws -> String {
        guard let c = fn.component else { throw LynFrameworkError("\(fn.name) is not a component") }
        return try Interpreter.render(c, props, ctx)
    }
}
