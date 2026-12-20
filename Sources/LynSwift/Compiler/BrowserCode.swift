import Foundation

// Swift to JavaScript, for what the browser computes: the expressions and markup that depend on state, and event
// handlers. The types come along, because the same signs mean different things for an Int and a Double. What has no
// translation that gives Swift's answer is a compile error at its line, never a guess.

struct Code {
    var js: String
    var type: Type
    /// A number written in the source, which is an Int or a Double as needed
    var literal = false
    /// Where the value is in what the server sent, when it is part of that: the keys that lead to it
    var path: [String] = []
    var origin: Origin?
    init(_ js: String, _ type: Type, literal: Bool = false, path: [String] = [], origin: Origin? = nil) {
        self.js = js; self.type = type; self.literal = literal; self.path = path; self.origin = origin
    }
    /// other's place, for a value that is part of the same.
    func at(_ other: Code) -> Code { var c = self; c.path = other.path; c.origin = other.origin; return c }
}

extension ComponentCompiler {
    /// The type an expression has, or .unknown.
    func infer(_ e: Ex, _ env: Locals) -> Type {
        dry += 1
        defer { dry -= 1 }
        var cx = Cx(env: env, phi: Bdd.yes, site: Site(certain: false, anchor: 0))
        cx.handler = true // (so what only handlers can call has a type too)
        return ((try? code(e, cx)) ?? Code("", .unknown)).type
    }

    private func sw(_ name: String, _ args: String...) -> String { "__pe.swift.\(name)(\(args.joined(separator: ",")))" }

    // MARK: Types

    /// c as a value of another type, where Swift would take it.
    func converted(_ c: Code, to t: Type, _ at: Ex, _ what: String) throws -> String {
        if c.type == t || dry > 0 { return c.js }
        switch (c.type, t) {
        case (_, .unknown): return c.js
        case (.int, .double) where c.literal: return c.js
        case (.null, .optional): return "null"
        case (.optional(let a), .optional(let b)): return try converted(Code(c.js, a, literal: c.literal), to: b, at, what)
        case (_, .optional(let b)): return try converted(c, to: b, at, what)
        case (.array(let a), .array(let b)) where a == .unknown || a == .null || (c.literal && a == .int && b == .double): return c.js
        case (.dict(let k, let v), .dict(let k2, let v2)) where (k == .unknown || k == k2) && (v == .unknown || (c.literal && v == .int && v2 == .double)): return c.js
        case (.int, .value) where c.literal, (.double, .value) where c.literal, (.string, .value) where c.literal, (.bool, .value) where c.literal, (.null, .value): return c.js
        case (.array(let a), .value) where c.literal && a != .unknown, (.array(let a), .value) where a == .unknown: return c.js
        case (.array(let a), .array(let b)): _ = try converted(Code(c.js, a), to: b, at, what); return c.js
        case (.unknown, _):
            throw error("The type of this isn't known here, and \(what) is \(article(t)). Say what it is: \(t.name)(...), or a local with a type (`let x: \(t.name) = ...`)", at.r.lowerBound)
        default:
            throw error("This is \(article(c.type)), and \(what) is \(article(t))", at.r.lowerBound)
        }
    }

    private func article(_ t: Type) -> String {
        switch t {
        case .event, .target: return t.name
        case _ where !t.isKnown: return "of a type the compiler doesn't know"
        case .null: return "nil"
        default: return ("AEIO".contains(t.name.first ?? "x") ? "an " : "a ") + t.name
        }
    }

    private func bool(_ e: Ex, _ cx: Cx) throws -> String {
        let c = try code(e, cx)
        if c.type != .bool && dry == 0 { throw error(c.type == .unknown ? "This condition's type isn't known: compare it with something, or give it a type" : "A condition is a Bool, and this is \(article(c.type))", e.r.lowerBound) }
        return c.js
    }

    // MARK: Values of locals

    func value(_ v: Val, _ cx: Cx, _ at: Int) throws -> Code {
        switch v.k {
        case .state(let s):
            if dry == 0 { s.need = bdd.or(s.need, cx.phi) }
            return Code("s[\(js(s.name))]".simplified, v.type, origin: s)
        case .slot(let s):
            if dry > 0 { return Code("", v.type) }
            if s.type == .node { throw error("The browser can't make this markup again: '\(s.name)' is the server's. Show and hide an element around it instead, with `hidden={!open}`", at) }
            let c = slotCapture(s)
            try need(c, cx.phi)
            return Code("p[\(js(c.key))]".simplified, v.type, origin: c)
        case .bound(let name): return Code(name.simplified, v.type, path: bounds[v.id]?.path ?? [], origin: bounds[v.id]?.origin)
        case .unset, .null: return Code("null", .null)
        case .opaque(let message, let line):
            if dry > 0 { return Code("", v.type) }
            throw CompileError(message, file: src.file, line: src.line(line), column: error("", line).column, offset: line)
        case .function(let f): throw error("Call \(f.name)(), or give it to an event as `onClick={\(f.name)}`", at)
        case .runner: throw error("Call it in an event handler", at)
        case .ex(let e, _, _):
            switch e.k { // written out where it is used
            case .int(let n): return Code(n, v.type)
            case .bool(let b): return Code("\(b)", v.type)
            case .null: return Code("null", v.type)
            default: break
            }
            fallthrough
        case .cond:
            if dry > 0 { return Code("", v.type) }
            let name = try computed(v, cx)
            return Code("\(name)(s,p)", v.type, origin: valOrigins[v.id])
        }
    }

    /// The function that computes a local again. Its code is the same for each use, but each use has its own formula.
    private func computed(_ v: Val, _ cx: Cx) throws -> String {
        let key = "\(v.id):\(cx.phi):\(cx.epoch)"
        if let n = valNames[v.id], done.contains(key) { return n }
        let body: String
        var place: Int?
        switch v.k {
        case .ex(let e, let env, let site):
            place = e.r.lowerBound
            let c = Cx(env: env, phi: cx.phi, site: site, handler: false, epoch: cx.epoch)
            body = v.type == .node || isMarkup(e, env) ? try child(e, c) : try converted(kept(e, c, v), to: v.type, e, "this local")
        case .cond(let t, let a, let b):
            if case .ex(let e) = t.part { place = e.r.lowerBound }
            let tcx = Cx(env: t.env, phi: cx.phi, site: t.site, handler: false, epoch: cx.epoch)
            let f = formula(t.part, tcx)
            var ca = cx, cb = cx
            ca.phi = bdd.and(cx.phi, f)
            cb.phi = bdd.and(cx.phi, bdd.not(f))
            body = "(\(try test(t, tcx))?\(try value(a, ca, fn.start).js):\(try value(b, cb, fn.start).js))"
        default: body = "null"
        }
        done.insert(key)
        if let n = valNames[v.id] { return n }
        let n = define(body, at: place)
        browserVals[v.id] = v
        valNames[v.id] = n
        return n
    }

    func test(_ t: Test, _ cx: Cx) throws -> String { try test(t.part, cx) }

    private func test(_ p: Test.Part, _ cx: Cx) throws -> String {
        switch p {
        case .marked(let c):
            try need(c, cx.phi)
            return "p[\(js(c.key))]".simplified
        case .ex(let e): return try condition(e, cx)
        case .some(let e):
            if !client && reads(e, cx.env).isStatic { return try decided(staticBool(e, cx, notNil: true), cx) }
            return "(\(try passed(e, cx).js)!=null)"
        case .all(let parts):
            var out: [String] = []
            var c = cx
            for x in parts {
                out.append(try test(x, c))
                c.phi = bdd.and(c.phi, formula(x, c))
                if !partIsStatic(x, c) { c.site.certain = false }
            }
            return "(\(out.joined(separator: "&&")))"
        }
    }

    private func decided(_ c: Capture, _ cx: Cx) throws -> String {
        try need(c, cx.phi)
        return "p[\(js(c.key))]".simplified
    }

    /// A condition: what reads no state is the server's answer.
    private func condition(_ e: Ex, _ cx: Cx) throws -> String {
        switch e.k {
        case .bool(let b): return "\(b)"
        case .paren(let x): return try condition(x, cx)
        default: break
        }
        if dry == 0 && !client && reads(e, cx.env).isStatic { return try decided(staticBool(e, cx), cx) }
        return try bool(e, cx)
    }

    // MARK: Expressions

    /// A value used as a whole: shown, compared, sent to a function.
    func code(_ e: Ex, _ cx: Cx) throws -> Code {
        let c = try part(e, cx)
        use(c, whole: true, cx)
        return c
    }

    /// A value whose fields are read from here on: only those are sent (see Use).
    private func passed(_ e: Ex, _ cx: Cx) throws -> Code {
        var c = try part(e, cx)
        use(c, whole: false, cx)
        c.path = []
        c.origin = nil
        return c
    }

    /// passed(), for a local that is all of something the server sent, or rows of it: what reads the local reads that.
    private func kept(_ e: Ex, _ cx: Cx, _ v: Val) throws -> Code {
        let c = try part(e, cx)
        if c.path.isEmpty, let o = c.origin { valOrigins[v.id] = o } else { use(c, whole: false, cx) }
        return c
    }

    private func part(_ e: Ex, _ cx: Cx) throws -> Code {
        if dry == 0 && !client, let c = try fromServer(e, cx) { return c }
        return try translated(e, cx)
    }

    /// Whether a value of this type can have fields the page doesn't read.
    static func hasFields(_ t: Type) -> Bool {
        switch t {
        case .named(let n): return n != "Error"
        case .dict, .value, .unknown: return true
        case .optional(let x), .array(let x): return hasFields(x)
        default: return false
        }
    }

    private func use(_ c: Code, whole: Bool, _ cx: Cx) {
        guard dry == 0 else { return }
        let scalar = !Self.hasFields(c.type)
        if c.path.isEmpty {
            guard whole && !scalar else { return }
            if let o = c.origin { o.whole = bdd.or(o.whole, cx.phi); return }
        }
        let u = Use(path: c.path, whole: whole || scalar)
        uses[u] = bdd.or(uses[u] ?? Bdd.no, cx.phi)
    }

    /// A value that reads only what the server has comes from it.
    private func fromServer(_ e: Ex, _ cx: Cx) throws -> Code? {
        if e.r.isEmpty { return nil }
        switch e.k {
        case .int, .double, .bool, .null, .closure, .dot, .array, .dict, .paren, .jsx: return nil
        case .string(let parts) where parts.allSatisfy({ if case .text = $0 { return true } else { return false } }): return nil
        case .id(let n):
            if cx.env[n] != nil || (cx.handler && Self.browserGlobals.contains(n)) { return nil }
        case .member(let b, _, _), .call(let b, _):
            if cx.handler, case .id(let n) = root(b).k, cx.env[n] == nil, Self.browserGlobals.contains(n) { return nil }
        default: break
        }
        if case .call(let f, _) = e.k, case .member(_, "enumerated", _) = f.k { return nil } // (pairs, for the map after it)
        guard reads(e, cx.env).isStatic, !Reads.names(e).isEmpty || !isTotal(e), !isMarkup(e, cx.env) else { return nil }
        if cx.handler, case .call(let f, _) = e.k {
            // Calls in handlers happen then
            if case .id(let n) = f.k, symbols.functions[n] != nil || ["print", "navigate"].contains(n) { return nil }
            if case .member(let b, _, _) = f.k, case .id("Page") = b.k { return nil }
        }
        if !isTotal(e) && !(cx.site.certain && !cx.handler) {
            // Not one the server can compute ahead: its parts, if the browser can put them together
            if case .bad = e.k { throw notTranslated(e, cx) }
            return nil
        }
        let type = infer(e, cx.env)
        if type == .bool { return Code(try decided(staticBool(e, cx), cx), .bool) }
        let c = held(e, cx, kind: type.kindCode ?? "", hint: hint(e))
        try need(c, cx.phi)
        return Code("p[\(js(c.key))]".simplified, type, origin: c)
    }

    private func hint(_ e: Ex) -> String {
        switch e.k {
        case .id(let n): return n
        case .member(let b, let n, _): return hint(b).isEmpty ? n : "\(hint(b))_\(n)"
        default: return ""
        }
    }
    private func root(_ e: Ex) -> Ex {
        switch e.k {
        case .member(let b, _, _), .call(let b, _), .index(let b, _, _), .force(let b): return root(b)
        default: return e
        }
    }

    static let browserGlobals: Set<String> = [
        "window", "document", "navigator", "location", "localStorage", "sessionStorage", "console", "history", "alert", "confirm", "prompt",
        "setTimeout", "clearTimeout"
    ]

    /// The browser's own functions, and what they give.
    private static let browserFunctions: [String: Type] = ["alert": .void, "confirm": .bool, "prompt": .optional(.string), "setTimeout": .unknown, "clearTimeout": .void]

    private func notTranslated(_ e: Ex, _ cx: Cx) -> CompileError {
        let text = src[e.r].replacingOccurrences(of: "\n", with: " ").prefix(60)
        return error(cx.handler
            ? "The browser can't run this Swift: `\(text)`. Put it in a function of its own, which runs on the server"
            : "The browser can't run this Swift, and it has to when state changes: `\(text)`. Compute it in a `let` of its own that reads no state", e.r.lowerBound)
    }

    private func translated(_ e: Ex, _ cx: Cx) throws -> Code {
        switch e.k {
        case .int(let s):
            let n = s.hasPrefix("0x") || s.hasPrefix("0b") || s.hasPrefix("0o") ? Int(s.dropFirst(2), radix: s.hasPrefix("0x") ? 16 : s.hasPrefix("0b") ? 2 : 8) : Int(s)
            guard let n, abs(n) <= 9007199254740991 else { throw error("The browser's numbers hold integers up to 2^53: \(s) isn't one it can compute with", e.r.lowerBound) }
            return Code("\(n)", .int, literal: true)
        case .double(let s): return Code(s, .double, literal: true)
        case .bool(let b): return Code("\(b)", .bool, literal: true)
        case .null: return Code("null", .null)
        case .paren(let x):
            let c = try part(x, cx)
            return Code("(\(c.js))", c.type, literal: c.literal).at(c)
        case .string(let parts):
            var out: [String] = []
            for p in parts {
                switch p {
                case .text(let t): out.append(js(t))
                case .code(let x):
                    if dry > 0 { continue }
                    let c = try code(x, cx)
                    if c.type.isOptional { throw error("In a string this would show as \"Optional(...)\": unwrap it with `??`", x.r.lowerBound) }
                    out.append(try show(c, x))
                }
            }
            if out.isEmpty { return Code("\"\"", .string, literal: true) }
            if out.count == 1 { return Code(out[0], .string, literal: !parts.contains { if case .code = $0 { return true } else { return false } }) }
            return Code("(\(out.joined(separator: "+")))", .string)
        case .id(let n):
            if let v = cx.env[n] { return try value(v, cx, e.r.lowerBound) }
            if cx.handler && Self.browserGlobals.contains(n) { return Code(n, .unknown) }
            if let t = symbols.globals[n], dry > 0 { return Code("", t) }
            if dry > 0 { return Code("", .unknown) }
            if client { throw error("<\(fn.name)> is rendered by the browser where it is in markup that state changes, and '\(n)' is only on the server: pass it as a prop", e.r.lowerBound) }
            throw error("'\(n)' isn't something the browser has", e.r.lowerBound)
        case .unary("!", let x): return Code("!\(try bool(x, cx))", .bool)
        case .unary(_, let x):
            let c = try code(x, cx)
            if !c.type.isNumber && dry == 0 { throw error("`-` needs a number, and this is \(article(c.type))", x.r.lowerBound) }
            return Code("(-\(c.js))", c.type, literal: c.literal)
        case .binary(let op, let a, let b): return try binary(e, op, a, b, cx)
        case .ternary(let c, let a, let b):
            let test = dry > 0 ? "" : try condition(c, cx)
            let f = dry > 0 ? Bdd.yes : formula(c, cx)
            let x = try passed(a, dry > 0 ? cx : after(c, f, cx))
            let y = try passed(b, dry > 0 ? cx : after(c, bdd.not(f), cx))
            let t = try common(x, y, e)
            return Code("(\(test)?\(try converted(x, to: t, a, "the other branch")):\(try converted(y, to: t, b, "the other branch")))", t)
        case .array(let xs):
            var t = Type.unknown
            var out: [Code] = []
            for x in xs { out.append(try code(x, cx)) }
            if var first = out.first {
                for c in out.dropFirst() { first = Code("", try common(first, c, e), literal: first.literal && c.literal) }
                t = first.type
            }
            return Code("[\(try zip(out, xs).map { try converted($0, to: t, $1, "the array's first element") }.joined(separator: ","))]", .array(t), literal: out.allSatisfy(\.literal))
        case .dict(let ps):
            var kt = Type.unknown, vt = Type.unknown
            var out: [String] = []
            for (k, v) in ps {
                let a = try code(k, cx), b = try code(v, cx)
                if a.type != .string && dry == 0 { throw error("In the browser, a dictionary's keys are Strings", k.r.lowerBound) }
                (kt, vt) = (a.type, vt == .unknown ? b.type : vt)
                out.append("[\(a.js)]:\(try converted(b, to: vt, v, "the first value"))")
            }
            return Code("{\(out.joined(separator: ","))}", .dict(kt, vt), literal: true)
        case .force(let x):
            let c = try part(x, cx)
            return Code(sw("swUnwrap", c.js), c.type.wrapped).at(c)
        case .trying(let kind, let x):
            if kind == "try" { return try part(x, cx) }
            if kind == "try?" && cx.handler {
                let c = try code(x, cx)
                return Code("(await (async()=>{try{return \(c.js)}catch(_){return null}})())", .optional(c.type.wrapped))
            }
            throw notTranslated(e, cx)
        case .member(let b, let n, let opt): return try member(e, b, n, opt, cx)
        case .index(let b, let args, let opt): return try index(e, b, args, opt, cx)
        case .call(let f, let args): return try call(e, f, args, cx)
        case .jsx(let j): return Code(dry > 0 ? "" : try node(j, cx), .node)
        case .assign: throw error("An assignment stands alone", e.r.lowerBound)
        case .closure(let c) where cx.handler: return try listener(c, cx)
        case .closure: throw error("The browser can only run a closure given to map, filter and the like", e.r.lowerBound)
        case .tuple, .dot, .bad, .unary: throw notTranslated(e, cx)
        }
    }

    /// The type of `c ? x : y`.
    private func common(_ x: Code, _ y: Code, _ e: Ex) throws -> Type {
        if x.type == y.type { return x.type }
        if x.type == .null { return y.type.isOptional ? y.type : .optional(y.type) }
        if y.type == .null { return x.type.isOptional ? x.type : .optional(x.type) }
        if x.literal && x.type == .int && y.type == .double { return .double }
        if y.literal && y.type == .int && x.type == .double { return .double }
        if case .optional(let t) = x.type, t == y.type { return x.type }
        if case .optional(let t) = y.type, t == x.type { return y.type }
        if case .array(.unknown) = x.type { return y.type }
        if case .array(.unknown) = y.type { return x.type }
        if case .dict(.unknown, _) = x.type { return y.type }
        if case .dict(.unknown, _) = y.type { return x.type }
        if x.type == .unknown || y.type == .unknown { return .unknown }
        if dry > 0 { return .unknown }
        throw error("The two sides have different types: \(x.type.name) and \(y.type.name)", e.r.lowerBound)
    }

    private func binary(_ e: Ex, _ op: String, _ a: Ex, _ b: Ex, _ cx: Cx) throws -> Code {
        if op == "&&" || op == "||" {
            if dry > 0 { return Code("", .bool) }
            let l = try condition(a, cx)
            let f = formula(a, cx)
            if Reads.markup(b).any { throw error("`\(op)` gives a Bool: write `condition ? <markup/> : nil`", b.r.lowerBound) }
            return Code("(\(l)\(op)\(try condition(b, after(a, op == "&&" ? f : bdd.not(f), cx))))", .bool)
        }
        if op == "??" {
            let l = try passed(a, cx)
            let nilAtom = dry > 0 ? Bdd.yes : bdd.not(formula(.some(a), cx))
            let r = try passed(b, dry > 0 ? cx : after(a, nilAtom, cx))
            let t = r.type.isOptional ? r.type : (l.type.wrapped == .null || l.type.wrapped == .unknown ? r.type : l.type.wrapped)
            return Code("(\(l.js)??\(try converted(r, to: t, b, "what it stands in for")))", t)
        }
        // (compared with nil, or put together in one list, they stay what they are)
        func isNil(_ x: Ex) -> Bool { if case .null = x.bare.k { return true } else { return false } }
        let keeps = isNil(a) || isNil(b) || op == "+"
        var l = try keeps ? passed(a, cx) : code(a, cx)
        var r = try keeps ? passed(b, cx) : code(b, cx)
        if dry == 0 && (l.type == .unknown || r.type == .unknown) && !(["==", "!="].contains(op) && (l.type == .null || r.type == .null)) {
            throw error("The type of `\(src[(l.type == .unknown ? a : b).r].prefix(40))` isn't known here, and `\(op)` depends on it. Give it one: `let x: Int = ...`, or Int(...), Double(...), String(...)", e.r.isEmpty ? a.r.lowerBound : e.r.lowerBound)
        }
        if l.type == .int && l.literal && r.type == .double { l.type = .double }
        if r.type == .int && r.literal && l.type == .double { r.type = .double }
        let literal = l.literal && r.literal
        func mismatch() -> CompileError {
            let hint = l.type.isNumber && r.type.isNumber ? ". Convert one of them, with Double(...) or Int(...)"
                : l.type.isOptional || r.type.isOptional ? ". Unwrap it with `??`" : ""
            return error("`\(op)` can't take \(article(l.type)) and \(article(r.type))\(hint)", e.r.isEmpty ? a.r.lowerBound : e.r.lowerBound)
        }
        switch op {
        case "+":
            if l.type == .string && r.type == .string { return Code("(\(l.js)+\(r.js))", .string) }
            if case .array(let x) = l.type, case .array(let y) = r.type {
                if x != y && x != .unknown && y != .unknown && !(r.literal && x == .double && y == .int) && dry == 0 { throw mismatch() }
                return Code("[...\(l.js),...\(r.js)]", .array(x == .unknown ? y : x))
            }
            fallthrough
        case "-", "*":
            if l.type == .int && r.type == .int { return Code(sw("swInt", "\(l.js)\(op)\(r.js)"), .int, literal: literal) }
            if l.type == .double && r.type == .double { return Code("(\(l.js)\(op)\(r.js))", .double, literal: literal) }
        case "/":
            if l.type == .int && r.type == .int { return Code(sw("swDiv", l.js, r.js), .int) }
            if l.type == .double && r.type == .double { return Code("(\(l.js)/\(r.js))", .double) }
        case "%":
            if l.type == .int && r.type == .int { return Code(sw("swMod", l.js, r.js), .int) }
        case "==", "!=":
            let no = op == "!=" ? "!" : ""
            if l.type == .null || r.type == .null { return Code("(\(l.type == .null ? r.js : l.js)\(op)null)", .bool) }
            let (x, y) = (l.type.wrapped, r.type.wrapped)
            if x != y && !(l.literal && x == .int && y == .double) && !(r.literal && y == .int && x == .double) && dry == 0 {
                if !(x == .value && r.literal) && !(y == .value && l.literal) { throw mismatch() }
            }
            func ascii(_ c: Code) -> Bool { c.literal && c.js.allSatisfy(\.isASCII) }
            if [.int, .double, .bool].contains(x) && x == y || x == .string && (ascii(l) || ascii(r)) {
                if l.type.isOptional || r.type.isOptional { return Code("((\(l.js)??null)\(op)=(\(r.js)??null))", .bool) }
                return Code("(\(l.js)\(op)=\(r.js))", .bool)
            }
            return Code(no + sw("swSame", l.js, r.js), .bool)
        case "<", ">", "<=", ">=":
            if l.type == r.type && l.type.isNumber { return Code("(\(l.js)\(op)\(r.js))", .bool) }
            if l.type == .string && r.type == .string { return Code("(\(sw("swOrder", l.js, r.js))\(op)0)", .bool) }
        case "...", "..<":
            if l.type == .int && r.type == .int { return Code(sw("swRange", l.js, r.js, op == "..." ? "1" : "0"), .array(.int)) }
        default: throw notTranslated(e, cx)
        }
        if dry > 0 { return Code("", l.type == r.type ? l.type : .unknown) }
        throw mismatch()
    }

    private func index(_ e: Ex, _ b: Ex, _ args: [Arg], _ opt: Bool, _ cx: Cx) throws -> Code {
        let base = try part(b, cx)
        let i = try code(args.first?.value ?? Ex(.null, e.r), cx)
        let at = args.first?.value ?? e
        func wrap(_ f: (String) -> String) -> String { opt ? "((v)=>v==null?null:\(f("v")))(\(base.js))" : f(base.js) }
        // `row["name"]` is a field; a key that isn't written out can be any
        var path = base.path
        if case .array = base.type.wrapped {} else {
            if case .string(let p)? = args.first?.value.k, p.count == 1, case .text(let key) = p[0] { path.append(key) } else { use(base, whole: true, cx) }
        }
        func found(_ js: String, _ t: Type) -> Code {
            let c = Code(js, t, path: path, origin: base.origin)
            if !Self.hasFields(t) { use(c, whole: true, cx) }
            return c
        }
        switch base.type.wrapped {
        case .array(let t) where args.count == 1:
            if i.type != .int && dry == 0 { throw error("An array's index is an Int, and this is \(article(i.type))", at.r.lowerBound) }
            return found(wrap { sw("swAt", $0, i.js) }, opt ? .optional(t.wrapped) : t)
        case .dict(let k, let v):
            if i.type != .string && dry == 0 { throw error(k == .string ? "This dictionary's keys are Strings, and this is \(article(i.type))" : "In the browser, a dictionary's keys are Strings", at.r.lowerBound) }
            if args.count == 2, args[1].label == "default" {
                return found("(\(wrap { sw("swGet", $0, i.js) })??\(try converted(code(args[1].value, cx), to: v, args[1].value, "the dictionary's value")))", v)
            }
            return found(wrap { sw("swGet", $0, i.js) }, .optional(v.wrapped))
        case .value: return found(sw("swGet", base.js, i.js), .optional(.value))
        case .unknown:
            if cx.handler { return found("\(base.js)\(opt ? "?." : "")[\(i.js)]", .unknown) }
            if dry > 0 { return Code("", .unknown) }
            throw error("The type of `\(src[b.r].prefix(40))` isn't known here. Give it one: `var x: [String] = ...`", b.r.lowerBound)
        default: throw notTranslated(e, cx)
        }
    }

    private static let eventTypes: [String: Type] = [
        "key": .string, "code": .string, "ctrlKey": .bool, "shiftKey": .bool, "altKey": .bool, "metaKey": .bool, "repeat": .bool,
        "clientX": .double, "clientY": .double, "pageX": .double, "pageY": .double, "offsetX": .double, "offsetY": .double,
        "deltaX": .double, "deltaY": .double, "button": .int, "target": .target, "currentTarget": .target
    ]
    private static let targetTypes: [String: Type] = [
        "value": .string, "checked": .bool, "name": .string, "id": .string, "type": .string, "textContent": .string, "innerText": .string,
        "scrollTop": .double, "scrollLeft": .double, "scrollHeight": .double, "clientHeight": .double, "clientWidth": .double,
        "offsetHeight": .double, "offsetWidth": .double, "selectedIndex": .int
    ]

    private func member(_ e: Ex, _ b: Ex, _ n: String, _ opt: Bool, _ cx: Cx) throws -> Code {
        if cx.handler, case .id(let g) = b.k, cx.env[g] == nil, Self.browserGlobals.contains(g) { return Code("\(g).\(n)", .unknown) }
        let base = try part(b, cx)
        // `a?.b`, and what follows it
        let chained = opt || chain(b)
        if base.type.isOptional && !chained && dry == 0 { throw error("This can be nil: use `?.\(n)`, or unwrap it with `??`", e.r.lowerBound) }
        func out(_ f: (String) -> String, _ t: Type) -> Code {
            // (an element of a list is where the list is; its length is nobody's field)
            use(base, whole: false, cx)
            return chained ? Code("((v)=>v==null?null:\(f("v")))(\(base.js))", .optional(t.wrapped)).at(base) : Code(f(base.js), t).at(base)
        }
        func plain(_ t: Type) -> Code {
            let c = Code("\(base.js)\(chained ? "?." : ".")\(n)", chained ? .optional(t.wrapped) : t, path: base.path + [n], origin: base.origin)
            if !Self.hasFields(t) { use(c, whole: true, cx) }
            return c
        }
        switch base.type.wrapped {
        case .string:
            switch n {
            case "count": return out({ sw("swLength", $0) }, .int)
            case "isEmpty": return out({ "(\($0)===\"\")" }, .bool)
            case "first", "last": return out({ sw(n, $0) }, .optional(.string))
            case "description": return out({ $0 }, .string)
            default: break
            }
        case .array(let t):
            switch n {
            case "count": return out({ "\($0).length" }, .int)
            case "isEmpty": return out({ "(\($0).length===0)" }, .bool)
            case "first", "last": return out({ sw(n, $0) }, .optional(t.wrapped))
            case "indices": return out({ sw("swRange", "0", "\($0).length", "0") }, .array(.int))
            default: break
            }
        case .dict(let k, let v):
            use(base, whole: true, cx)
            switch n {
            case "count": return out({ "Object.keys(\($0)).length" }, .int)
            case "isEmpty": return out({ "(Object.keys(\($0)).length===0)" }, .bool)
            case "keys", "values": // in no order in Swift: only to be sorted, or counted
                return out({ sw(n, $0) }, .array(n == "keys" ? k : v))
            default: break
            }
        case .int, .double:
            if n == "description" { return out({ (try? self.show(Code($0, base.type.wrapped), b)) ?? $0 }, .string) }
        case .value:
            use(base, whole: n == "coercedString", cx)
            switch n {
            case "stringValue": return Code(sw("swAs", base.js, "\"string\""), .optional(.string))
            case "intValue", "int64Value": return Code(sw("swAs", base.js, "\"int\""), .optional(.int))
            case "doubleValue": return Code(sw("swAs", base.js, "\"number\""), .optional(.double))
            case "boolValue": return Code(sw("swAs", base.js, "\"boolean\""), .optional(.bool))
            case "arrayValue": return Code(sw("swAs", base.js, "\"array\""), .optional(.array(.value))).at(base)
            case "isNull": return Code("(\(base.js)==null)", .bool)
            case "coercedString": return Code(sw("swText", base.js), .string)
            default: break
            }
        case .event: return Code("\(base.js).\(n)", Self.eventTypes[n] ?? .unknown)
        case .target: return Code("\(base.js).\(n)", Self.targetTypes[n] ?? .unknown)
        // What a server function threw, with RpcError's status and data; status is nil for an error of the browser's own
        case .named("Error") where ["localizedDescription", "message"].contains(n): return Code("\(base.js).message", .string)
        case .named("Error") where n == "status": return Code("(\(base.js).status||null)", .optional(.int))
        case .named("Error") where n == "data": return Code("(\(base.js).data??null)", .value)
        case .named(let name):
            if let d = symbols.types[name] {
                if d.codesItself && dry == 0 { throw error("\(name) has its own CodingKeys or encode(to:), so the compiler can't tell what '\(n)' is in its JSON. Compute it in a `let`, or make rows of another struct", e.r.lowerBound) }
                if let t = d.field(n) { return plain(t) }
                if dry == 0 { throw error("\(name) has no stored property '\(n)', and a computed one is only on the server", e.r.lowerBound) }
            }
            else if dry == 0 { throw error("The compiler doesn't know \(name), so not what the browser has of it: declare the struct in a .lyns or .swift file of the project", e.r.lowerBound) }
            return plain(.unknown)
        case .unknown:
            if cx.handler || dry > 0 { return plain(.unknown) }
            throw error("The type of `\(src[b.r].prefix(40))` isn't known here. Give it one, so the browser computes the same: `let x: Product = ...`", b.r.lowerBound)
        default: break
        }
        if dry > 0 { return Code("", .unknown) }
        throw error("The browser can't compute `.\(n)` of \(article(base.type.wrapped)). Compute it in a `let` that reads no state", e.r.lowerBound)
    }

    private func chain(_ e: Ex) -> Bool {
        switch e.k {
        case .member(let b, _, let o), .index(let b, _, let o): return o || chain(b)
        case .call(let b, _): return chain(b)
        default: return false
        }
    }

    // MARK: Calls

    /// A closure given to map and the like, as a JavaScript function of its parameters.
    private func function(_ a: Arg, _ params: [Type], _ cx: Cx, of list: Code? = nil) throws -> Code {
        guard case .closure(let c) = a.value.k else {
            if case .id(let op) = a.value.k, ["<", ">"].contains(op), params.count == 2 {
                let call = params[0] == .string ? sw("swOrder", "a", "b") : "(a-b)"
                return Code("((a,b)=>\(call)\(op)0)", .bool)
            }
            throw error("Write this as a closure: { x in ... }", a.value.r.lowerBound)
        }
        var inner = cx
        inner.site.certain = false
        var names: [String] = []
        for (i, t) in params.enumerated() where i < max(c.params.count, 1) {
            let n = i < c.params.count ? c.params[i] : "_"
            let name = n == "_" ? "_\(i)" : "b_" + n.replacingOccurrences(of: "$", with: "$_")
            names.append(name)
            if n != "_" {
                let v = val(.bound(name), t)
                if let list { bounds[v.id] = (list.path, list.origin) }
                declare(n, v, &inner.env)
            }
        }
        if c.params.count > params.count { throw error("This closure takes \(params.count) value\(params.count == 1 ? "" : "s")", a.value.r.lowerBound) }
        // `let`s, then the value
        var locals = ""
        var value: Ex?
        for (i, s) in c.body.enumerated() {
            switch s.k {
            case .local(let names, let type, let e?, _) where names.count == 1 && i < c.body.count - 1:
                let t = type.map(Type.parse) ?? infer(e, inner.env)
                let v = isMarkup(e, inner.env) ? Code(dry > 0 ? "" : try child(e, inner), .node) : try part(e, inner)
                let name = "l_\(names[0])_\(newEpoch())"
                locals += "const \(name)=\(v.type == .node ? v.js : try converted(v, to: t, e, "'\(names[0])'"));"
                let local = val(.bound(name), t)
                bounds[local.id] = (v.path, v.origin)
                declare(names[0], local, &inner.env)
            case .ret(let e?) where i == c.body.count - 1: value = e
            case .expr(let e) where i == c.body.count - 1: value = e
            default: throw error("In the browser, a closure here is `let`s and a value: write what it decides with `?:`", s.r.lowerBound)
            }
        }
        guard let body = value else { throw error("This closure gives no value", a.value.r.lowerBound) }
        let wantsNode = isMarkup(body, inner.env)
        let r = wantsNode ? Code(dry > 0 ? "" : try child(body, inner), .node) : try part(body, inner)
        let js = r.js.hasPrefix("{") ? "(\(r.js))" : r.js
        if !Self.hasFields(r.type) { use(r, whole: true, inner) }
        return Code("((\(names.joined(separator: ",")))=>\(locals.isEmpty ? js : "{\(locals)return \(r.js)}"))", r.type).at(r)
    }

    private func call(_ e: Ex, _ f: Ex, _ args: [Arg], _ cx: Cx) throws -> Code {
        func arg(_ i: Int) throws -> Code {
            guard i < args.count else { throw error("This call needs \(i + 1) arguments", e.r.lowerBound) }
            return try code(args[i].value, cx)
        }
        switch f.k {
        case .id(let n):
            if let v = cx.env[n] {
                switch v.k {
                case .function(let lf): return try local(lf, args, e, cx)
                case .runner(let i):
                    guard cx.handler else { throw error("\(n)() starts the request: call it in an event handler", e.r.lowerBound) }
                    let a = try args.map { try code($0.value, cx).js }
                    return Code("s.__call(\(([String(i)] + a).joined(separator: ",")))", .unknown)
                default: throw error("The browser can call a function written as `func \(n)(...) { ... }` in the component, and '\(n)' isn't one", e.r.lowerBound)
                }
            }
            if let d = symbols.functions[n] { return try server(d, args, e, cx) }
            if let t = symbols.swiftFunctions[n] {
                if dry > 0 { return Code("", t) }
                throw error("\(n)() is in a .swift file, so only the server has it. Compute it in a `let` that reads no state, or call it in a function of a .lyns file, which an event handler can call", e.r.lowerBound)
            }
            if cx.handler, let t = Self.browserFunctions[n] { return Code("\(n)(\(try args.map { try code($0.value, cx).js }.joined(separator: ",")))", t) }
            return try builtin(e, n, args, arg, cx)
        case .member(let b, let n, let opt):
            if case .id("Page") = b.k { return try page(e, n, args, cx) }
            if cx.handler, case .id(let g) = root(b).k, cx.env[g] == nil, Self.browserGlobals.contains(g) {
                let base = try code(b, cx).js
                // (a closure given to the browser runs when its event does)
                return Code("\(base).\(n)(\(try args.map { try code($0.value, cx).js }.joined(separator: ",")))", Self.browserFunctions[n] ?? .unknown)
            }
            return try method(e, b, n, opt, args, cx)
        case .dot(let n):
            // LynValue.string(x) and the like
            if ["string", "int", "double", "bool", "array"].contains(n), args.count == 1 { return Code(try arg(0).js, .value) }
            throw notTranslated(e, cx)
        default: throw notTranslated(e, cx)
        }
    }

    private func builtin(_ e: Ex, _ n: String, _ args: [Arg], _ arg: (Int) throws -> Code, _ cx: Cx) throws -> Code {
        func number(_ i: Int) throws -> String { try converted(arg(i), to: .double, args[i].value, "\(n)()'s argument") }
        switch n {
        case "max", "min":
            var all = try args.map { try code($0.value, cx) }
            guard all.count > 1 else { break }
            let t = all.contains { $0.type == .double } ? Type.double : all[0].type
            if t == .string && dry == 0 { throw notTranslated(e, cx) }
            for i in all.indices { all[i].js = try converted(all[i], to: t, args[i].value, "the other argument") }
            return Code(sw(n, all.map(\.js).joined(separator: ",")), t, literal: all.allSatisfy(\.literal))
        case "abs":
            let c = try arg(0)
            if !c.type.isNumber && dry == 0 { throw error("abs() needs a number", e.r.lowerBound) }
            return Code("Math.abs(\(c.js))", c.type)
        case "String":
            if args.count == 1 && args[0].label == nil {
                let c = try arg(0)
                if c.type.isOptional && dry == 0 { throw error("Unwrap it first, with `??`", e.r.lowerBound) }
                return Code(dry > 0 ? "" : c.type == .unknown && cx.handler ? sw("str", c.js) : try show(c, args[0].value), .string)
            }
            if args.count >= 1, args[0].label == "format", case .string(let p) = args[0].value.k, p.count == 1, case .text(let fmt) = p[0] {
                guard fmt.range(of: "^([^%]|%%|%[0-9.]*[dfxX@]|%[0-9.]*l[dfx])*$", options: .regularExpression) != nil else { break }
                return Code(sw("swFormat", ([js(fmt)] + (try args.dropFirst().map { try code($0.value, cx).js })).joined(separator: ",")), .string)
            }
            if args.count == 2, args[0].label == "repeating", args[1].label == "count" { return Code("\(try arg(0).js).repeat(\(try arg(1).js))", .string) }
        case "Int":
            guard args.count == 1 else { break }
            let c = try arg(0)
            switch c.type {
            case .int: return c
            case .double: return Code(sw("swTrunc", c.js), .int)
            case .string: return Code(sw("swParseInt", c.js), .optional(.int))
            default: if cx.handler { return Code(sw("swTrunc", "Number(\(c.js))"), .int) }
            }
        case "Double":
            guard args.count == 1 else { break }
            let c = try arg(0)
            switch c.type {
            case .int, .double: return Code(c.js, .double)
            case .string: return Code(sw("swParseDouble", c.js), .optional(.double))
            default: if cx.handler { return Code("Number(\(c.js))", .double) }
            }
        case "Bool":
            if args.count == 1, cx.handler { return Code("Boolean(\(try arg(0).js))", .bool) }
        case "formatNumber":
            let c = try arg(0)
            if !c.type.isNumber && dry == 0 { throw error("formatNumber() needs a number", e.r.lowerBound) }
            return Code(sw("formatNumber", c.js, args.count > 1 ? try arg(1).js : "0"), .string)
        case "floor", "ceil", "sqrt": return Code("Math.\(n)(\(try number(0)))", .double)
        case "round": return Code(sw("swRound", try number(0)), .double)
        case "pow": return Code("Math.pow(\(try number(0)),\(try number(1)))", .double)
        case "clamp":
            let c = try arg(0)
            return Code("Math.min(\(try converted(arg(2), to: c.type, args[2].value, "the first argument")),Math.max(\(try converted(arg(1), to: c.type, args[1].value, "the first argument")),\(c.js)))", c.type)
        case "sum":
            let c = try arg(0)
            switch c.type { case .array(let t) where t.isNumber: return Code("\(c.js).reduce((a,b)=>a+b,0)", t)
            case .dict(_, let t) where t.isNumber: return Code("Object.values(\(c.js)).reduce((a,b)=>a+b,0)", t)
            default: if dry == 0 { throw error("sum() adds up an array or a dictionary of numbers, and this is \(article(c.type))", e.r.lowerBound) } }
        case "encodeURIComponent", "decodeURIComponent": return Code(sw(n, try converted(arg(0), to: .string, args[0].value, "\(n)()'s argument")), .string)
        case "isAllowed", "is_allowed": return Code(sw("is_allowed", try arg(0).js), .bool)
        case "zIndex", "z_index": return Code(sw("z_index", try args.map { try code($0.value, cx).js }.joined(separator: ",")), .int)
        case "zIndexNext", "z_index_next", "zIndexCurrent", "z_index_current": return Code(sw(n, try args.map { try code($0.value, cx).js }.joined(separator: ",")), .int)
        case "zIndexRelease", "z_index_release": return Code(sw(n, try args.map { try code($0.value, cx).js }.joined(separator: ",")), .bool)
        case "print" where cx.handler: return Code("console.log(\(try args.map { try code($0.value, cx).js }.joined(separator: ",")))", .void)
        case "navigate":
            guard cx.handler else { throw error("navigate() goes in an event handler. To send a visitor elsewhere while rendering, use Page.redirect()", e.r.lowerBound) }
            var options: [String] = []
            for a in args.dropFirst() {
                switch a.label {
                case "replace", "reload", "shallow": options.append("\(a.label!):\(try bool(a.value, cx))")
                case "title": options.append("title:\(try converted(code(a.value, cx), to: .string, a.value, "the title"))")
                default: throw error("navigate(url) takes replace:, reload:, shallow: and title:", a.value.r.lowerBound)
                }
            }
            return Code("window.__lyn.navigate(\(try converted(arg(0), to: .string, args[0].value, "navigate()'s argument"))\(options.isEmpty ? "" : ",{\(options.joined(separator: ","))}"))", .void)
        default:
            if dry > 0 { return Code("", symbols.types[n] != nil ? .named(n) : .unknown) }
            if n.first?.isUppercase == true { throw notTranslated(e, cx) }
            if client { throw error("<\(fn.name)> is rendered by the browser where it is in markup that state changes, and it can't call \(n)() there: pass it the value as a prop", e.r.lowerBound) }
            throw error(cx.handler
                ? "There is no function \(n)() in the project's .lyns files, so a handler can't call it on the server"
                : "\(n)() runs on the server, and this is computed again in the browser when state changes. Call it in a `let` that reads no state", e.r.lowerBound)
        }
        if dry > 0 { return Code("", .unknown) }
        throw notTranslated(e, cx)
    }

    private func page(_ e: Ex, _ n: String, _ args: [Arg], _ cx: Cx) throws -> Code {
        if n == "path" {
            if dry == 0 { usesPath = true }
            return Code("location.pathname", .string)
        }
        guard cx.handler, let first = args.first else { throw error("Page.\(n)() stands alone in the component's body", e.r.lowerBound) }
        let v = try text(first.value, cx)
        switch n {
        case "title": return Code("(document.title=\(v))", .void)
        case "head": return Code("window.__lyn.head(\(v))", .void)
        case "redirect":
            var external = false
            for a in args.dropFirst() {
                if a.label == "external", case .bool(let b) = a.value.k { external = b }
                else if a.label != "status" { throw error("Page.redirect(external:) is true or false", a.value.r.lowerBound) }
            }
            return Code("window.__lyn.navigate(\(v),{replace:true,sameOrigin:\(!external)})", .void)
        default: throw error("Page.\(n)() is for the server's render, not for a handler", e.r.lowerBound)
        }
    }

    /// A function of the project: handlers call it over the network.
    private func server(_ d: FuncDecl, _ args: [Arg], _ e: Ex, _ cx: Cx) throws -> Code {
        if dry > 0 { return Code("", d.returns) }
        if d.isComponent { throw error("\(d.name) is a component: write <\(d.name) ... />", e.r.lowerBound) }
        guard cx.handler, !client || handlerDepth > 0 else {
            if client { throw error("<\(fn.name)> is rendered by the browser where it is in markup that state changes, and it can't call \(d.name)() there: pass it the value as a prop", e.r.lowerBound) }
            throw error("\(d.name)() runs on the server, and this is computed again in the browser when state changes. Call it in a `let` that reads no state, above what depends on state, or in an event handler", e.r.lowerBound)
        }
        if d.isPrivate && d.src !== src && d.src.file != src.file { throw error("\(d.name)() is private to \(d.src.file)", e.r.lowerBound) }
        if d.isGeneric { throw error("\(d.name)() is generic, so a handler can't call it: the server has to know its types", e.r.lowerBound) }
        // In Swift's order; `name:` may be left out, as in the first examples of .lyns
        var given: [(ParamDecl, String)] = []
        var next = 0
        var gap = false
        for a in args {
            var i = next
            if let l = a.label {
                guard let k = d.params[min(next, d.params.count)...].firstIndex(where: { $0.label == l || $0.name == l }) else {
                    throw error("\(d.name)() has no parameter '\(l)' here: it takes (\(d.params.map { "\($0.label ?? "_"): \($0.typeText)" }.joined(separator: ", ")))", a.value.r.lowerBound)
                }
                i = k
            }
            guard i < d.params.count else { throw error("\(d.name)() takes \(d.params.count) argument\(d.params.count == 1 ? "" : "s")", a.value.r.lowerBound) }
            if i > next { gap = true }
            for p in d.params[next..<i] where p.defaultText == nil { throw error("\(d.name)() needs '\(p.name)'", e.r.lowerBound) }
            let c = try code(a.value, cx)
            given.append((d.params[i], try c.type == .unknown ? c.js : converted(c, to: d.params[i].type, a.value, "\(d.name)()'s '\(d.params[i].name)'")))
            next = i + 1
        }
        for p in d.params[next...] where p.defaultText == nil { throw error("\(d.name)() needs '\(p.name)'", e.r.lowerBound) }
        called.insert(d.name)
        awaits = true
        let list = gap ? "{\(given.map { "\(js($0.0.name)):\($0.1)" }.joined(separator: ","))}" : "[\(given.map(\.1).joined(separator: ","))]"
        return Code("(await window.__lyn.callServer(\(js(d.name)),\(list)))", d.returns)
    }

    private func method(_ e: Ex, _ b: Ex, _ n: String, _ opt: Bool, _ args: [Arg], _ cx: Cx) throws -> Code {
        let base = try part(b, cx)
        let chained = opt || chain(b)
        if case .array = base.type.wrapped { use(base, whole: false, cx) } else { use(base, whole: true, cx) }
        if base.type.isOptional && !chained && dry == 0 { throw error("This can be nil: use `?.\(n)()`, or unwrap it with `??`", e.r.lowerBound) }
        func out(_ t: Type, of part: Code? = nil, _ f: (String) throws -> String) rethrows -> Code {
            chained ? Code("((v)=>v==null?null:\(try f("v")))(\(base.js))", .optional(t.wrapped)).at(part ?? base) : Code(try f(base.js), t).at(part ?? base)
        }
        func arg(_ i: Int, _ t: Type) throws -> String {
            guard i < args.count else { throw error("\(n)() needs an argument here", e.r.lowerBound) }
            return try converted(code(args[i].value, cx), to: t, args[i].value, "\(n)()'s argument")
        }
        let label = args.first?.label
        switch base.type.wrapped {
        case .string:
            switch n {
            case "uppercased": return out(.string) { "\($0).toUpperCase()" }
            case "lowercased": return out(.string) { "\($0).toLowerCase()" }
            case "hasPrefix": return try out(.bool) { "\($0).startsWith(\(try arg(0, .string)))" }
            case "hasSuffix": return try out(.bool) { "\($0).endsWith(\(try arg(0, .string)))" }
            case "contains" where label == nil: return try out(.bool) { "\($0).includes(\(try arg(0, .string)))" }
            case "trimmingCharacters":
                if case .dot(let set)? = args.first?.value.k {
                    if set == "whitespacesAndNewlines" { return out(.string) { sw("swTrim", $0, "1") } }
                    if set == "whitespaces" { return out(.string) { sw("swTrim", $0, "0") } }
                }
            case "replacingOccurrences" where args.count == 2: return try out(.string) { sw("swReplace", $0, try arg(0, .string), try arg(1, .string)) }
            case "components" where label == "separatedBy": return try out(.array(.string)) { sw("swComponents", $0, try arg(0, .string)) }
            case "split" where label == "separator" && args.count == 1: return try out(.array(.string)) { "\($0).split(\(try arg(0, .string))).filter((x)=>x!==\"\")" }
            case "prefix", "suffix", "dropFirst", "dropLast":
                return try out(.string) { sw("sw" + n.prefix(1).uppercased() + n.dropFirst(), $0, args.isEmpty ? "1" : try arg(0, .int)) }
            default: break
            }
        case .array(let t):
            func closure(_ i: Int, _ types: [Type]) throws -> Code { try function(args[i], types, cx, of: base) }
            // (compared as a whole)
            func whole() { use(base, whole: true, cx) }
            switch n {
            case "map" where args.count == 1:
                let (over, types) = enumerated(b, t, cx.env)
                let f = try closure(0, types)
                return out(.array(f.type), of: f) { over ? "\($0).map((x)=>(\(f.js))(x[0],x[1]))" : "\($0).map((x)=>\(f.js)(x))" }
            case "compactMap" where args.count == 1:
                let f = try closure(0, [t])
                return out(.array(f.type.wrapped), of: f) { "\($0).map((x)=>\(f.js)(x)).filter((x)=>x!=null)" }
            case "flatMap" where args.count == 1:
                let f = try closure(0, [t])
                return out(f.type, of: f) { "\($0).flatMap((x)=>\(f.js)(x))" }
            case "filter" where args.count == 1:
                let f = try predicate(closure(0, [t]), args[0])
                return out(.array(t)) { "\($0).filter((x)=>\(f)(x))" }
            case "allSatisfy" where args.count == 1:
                let f = try predicate(closure(0, [t]), args[0])
                return out(.bool) { "\($0).every((x)=>\(f)(x))" }
            case "contains" where args.count == 1:
                if label == "where" || { if case .closure = args[0].value.k { return true } else { return false } }() {
                    let f = try predicate(closure(0, [t]), args[0])
                    return out(.bool) { "\($0).some((x)=>\(f)(x))" }
                }
                whole()
                let x = try arg(0, t)
                return out(.bool) { sw("swIndexOf", $0, x) + ">=0" }
            case "firstIndex" where args.count == 1:
                if label == "of" { whole(); let x = try arg(0, t); return out(.optional(.int)) { "((i)=>i<0?null:i)(\(sw("swIndexOf", $0, x)))" } }
                let f = try predicate(closure(0, [t]), args[0])
                return out(.optional(.int)) { "((i)=>i<0?null:i)(\($0).findIndex((x)=>\(f)(x)))" }
            case "first" where args.count == 1:
                let f = try predicate(closure(0, [t]), args[0])
                return out(.optional(t.wrapped)) { "(\($0).find((x)=>\(f)(x))??null)" }
            case "reduce" where args.count == 2:
                let a = try code(args[0].value, cx)
                let start = a.literal && a.type == .int && t == .double ? Type.double : a.type
                if case .id(let op) = args[1].value.k, ["+", "*"].contains(op), start == t, t.isNumber || t == .string && op == "+" {
                    return out(t) { "\($0).reduce((a,b)=>a\(op)b,\(a.js))" }
                }
                if Self.hasFields(t) { whole() } // (what it adds up to can be any part of them)
                let f = try closure(1, [start, t])
                return out(start) { "\($0).reduce((a,x)=>\(f.js)(a,x),\(a.js))" }
            case "joined" where t == .string: return try out(.string) { "\($0).join(\(args.isEmpty ? "\"\"" : try arg(0, .string)))" }
            case "sorted":
                if args.isEmpty { return out(.array(t)) { t == .string ? "[...\($0)].sort((a,b)=>\(sw("swOrder", "a", "b")))" : "[...\($0)].sort((a,b)=>a-b)" } }
                let f = try predicate(function(args[0], [t, t], cx, of: base), args[0])
                return out(.array(t)) { "[...\($0)].sort((a,b)=>\(f)(a,b)?-1:\(f)(b,a)?1:0)" }
            case "reversed" where args.isEmpty: return out(.array(t)) { "[...\($0)].reverse()" }
            case "enumerated" where args.isEmpty: return out(.array(.unknown)) { "\($0).map((x,i)=>[i,x])" }
            case "prefix", "suffix", "dropFirst", "dropLast":
                return try out(.array(t)) { sw("sw" + n.prefix(1).uppercased() + n.dropFirst(), $0, args.isEmpty ? "1" : try arg(0, .int)) }
            case "min", "max":
                if args.isEmpty, t.isNumber { return out(.optional(t)) { "((a)=>a.length?Math.\(n)(...a):null)(\($0))" } }
            default: break
            }
        case .double:
            if n == "rounded" && args.isEmpty { return out(.double) { sw("swRound", $0) } }
        case .event where cx.handler, .target where cx.handler, .unknown where cx.handler:
            return Code("\(base.js)\(chained ? "?." : ".")\(n)(\(try args.map { try code($0.value, cx).js }.joined(separator: ",")))", .unknown)
        default: break
        }
        if dry > 0 { return Code("", .unknown) }
        if base.type == .unknown {
            throw error("The type of `\(src[b.r].prefix(40))` isn't known here. Give it one, so the browser computes the same: `var x: [String] = ...`", b.r.lowerBound)
        }
        throw error("The browser can't run `.\(n)()` on \(article(base.type.wrapped)). Compute it in a `let` that reads no state, or in a server function", e.r.lowerBound)
    }

    /// A closure as a value in a handler: a listener (`document.addEventListener("keydown", onKey)`), or what onMount runs
    /// when the element goes.
    private func listener(_ c: Closure, _ outer: Cx) throws -> Code {
        if dry > 0 { return Code("", .unknown) }
        var cx = outer
        cx.epoch = newEpoch()
        cx.phi = decided(outer.phi)
        for p in c.params { declare(p, val(.bound("l_\(p)"), .event), &cx.env) }
        let before = awaits
        awaits = false
        defer { awaits = before }
        let body = try block(c.body, cx, returns: .void)
        return Code("(\(awaits ? "async" : "")(\(c.params.map { "l_\($0)" }.joined(separator: ",")))=>\(body))", .unknown)
    }

    private func predicate(_ c: Code, _ a: Arg) throws -> String {
        if c.type != .bool && dry == 0 { throw error("This closure gives a Bool", a.value.r.lowerBound) }
        return c.js
    }

    /// `xs.enumerated().map { i, x in ... }`
    private func enumerated(_ b: Ex, _ t: Type, _ env: Locals) -> (Bool, [Type]) {
        if case .call(let f, _) = b.k, case .member(let xs, "enumerated", _) = f.k {
            if case .array(let x) = infer(xs, env).wrapped { return (true, [.int, x]) }
        }
        return (false, [t])
    }

    /// A function written in the component.
    private func local(_ f: LocalFunction, _ args: [Arg], _ e: Ex, _ cx: Cx) throws -> Code {
        if dry > 0 { return Code("", f.returns) }
        guard args.count == f.params.count else { throw error("\(f.name)() takes \(f.params.count) argument\(f.params.count == 1 ? "" : "s")", e.r.lowerBound) }
        var given = ["s", "p"]
        for (a, p) in zip(args, f.params) { given.append(try converted(code(a.value, cx), to: p.type, a.value, "\(f.name)()'s '\(p.name)'")) }
        let isAsync = try functionCode(f, cx, e)
        let call = "f_\(f.name)(\(given.joined(separator: ",")))"
        if isAsync { awaits = true }
        return Code(isAsync ? "(await \(call))" : call, f.returns)
    }

    private func functionCode(_ f: LocalFunction, _ cx: Cx, _ e: Ex) throws -> Bool {
        let name = "f_\(f.name)"
        let key = "\(name):\(cx.phi):\(cx.handler)"
        if done.contains(key) { return asyncFunctions.contains(name) }
        if working.contains(name) { return false }
        working.insert(name)
        defer { working.remove(name) }
        var inner = cx
        inner.site.certain = false
        inner.env.names = f.names
        for (n, id) in f.names where inner.env.vals[id] == nil { _ = n; inner.env.vals[id] = allVals[id] }
        for p in f.params { declare(p.name, val(.bound("l_\(p.name)"), p.type), &inner.env) }
        let outer = awaits
        awaits = false
        show(f.range)
        let body = try block(f.body, inner, returns: f.returns)
        let isAsync = awaits
        awaits = outer
        if isAsync && !cx.handler { throw error("\(f.name)() calls the server, so only an event handler can call it", e.r.lowerBound) }
        if isAsync { asyncFunctions.insert(name) }
        done.insert(key)
        let code = "\(isAsync ? "async" : "")(\((["s", "p"] + f.params.map { "l_\($0.name)" }).joined(separator: ",")))=>\(body)"
        if !definitions.contains(where: { $0.name == name }) { definitions.append((name, code)) }
        return isAsync
    }

    // MARK: Event handlers

    func handler(_ h: Handler, _ outer: Cx) throws -> String {
        show(h.r)
        // The markup was there when the event came, whatever state says now
        var cx = outer
        cx.handler = true
        cx.site.certain = false
        cx.phi = decided(outer.phi)
        cx.epoch = newEpoch()
        handlerDepth += 1
        defer { handlerDepth -= 1 }
        var env = cx.env
        if let p = h.param { declare(p, val(.bound("e"), .event), &env) }
        cx.env = env
        let outerAwaits = awaits
        awaits = false
        defer { awaits = outerAwaits }
        // onClick={save}
        if h.body.count == 1, h.param == nil, case .expr(let e) = h.body[0].k, case .id(let n) = e.k {
            if let v = cx.env[n], case .function(let f) = v.k {
                guard f.params.count <= 1 else { throw error("\(n)() as a handler takes one parameter, the event", e.r.lowerBound) }
                let isAsync = try functionCode(LocalFunction(name: f.name, params: f.params.map { ($0.name, .event) }, returns: f.returns, body: f.body, range: f.range, names: f.names), cx, e)
                return "\(isAsync ? "async" : "")(s,p,e)=>{\(SourceMap.line)\(isAsync ? "await " : "")f_\(n)(s,p\(f.params.isEmpty ? "" : ",e"));\(SourceMap.line)}"
            }
            if let v = cx.env[n], case .runner(let i) = v.k { return "(s,p,e)=>{s.__call(\(i));}" }
            if let d = symbols.functions[n], !d.isComponent {
                let c = try server(d, [], e, cx)
                return "async(s,p,e)=>{\(mark(e.r.lowerBound))\(c.js);\(SourceMap.line)}"
            }
            throw error("'\(n)' isn't a function: write onClick={() => ...}", e.r.lowerBound)
        }
        let body = try block(h.body, cx, returns: .void, last: true)
        return "\(awaits ? "async" : "")(s,p,e)=>\(body)"
    }

    /// What comes next in the code is from here in the source.
    func mark(_ at: Int) -> String {
        if shownSources[src.file] == nil { shownSources[src.file] = .init(src: src, ranges: []) }
        return SourceMap.mark(src, at)
    }
    private func show(_ r: Range<Int>) { shownSources[src.file, default: .init(src: src, ranges: [])].ranges.append(r) }

    /// The statements of a handler, as `{ ... }`.
    private func block(_ stmts: [Stmt], _ outer: Cx, returns: Type, last: Bool = false) throws -> String {
        var cx = outer
        var out = ""
        // A single expression is a function's value
        if stmts.count == 1, case .expr(let e) = stmts[0].k, returns != .void {
            return "{\(mark(e.r.lowerBound))return \(try converted(code(e, cx), to: returns, e, "what it returns"));\(SourceMap.line)}"
        }
        for s in stmts {
            if cx.handler { cx.epoch = waits(s, cx) ? -1 : newEpoch() }
            out += mark(s.r.lowerBound)
            switch s.k {
            case .local(let names, let type, let value, _):
                guard names.count == 1 else { throw error("In a handler, a local is one name", s.r.lowerBound) }
                let n = names[0]
                var t = type.map(Type.parse)
                var init_ = ""
                if let value {
                    let c = try passed(value, cx)
                    init_ = "=\(try converted(c, to: t ?? c.type, value, "'\(n)'"))"
                    t = t ?? c.type
                }
                let name = "l_\(n)"
                if n == "_" { out += "\(init_.dropFirst());"; continue }
                declare(n, val(.bound(name), t ?? .unknown), &cx.env)
                out += "let \(name)\(init_);"
            case .assign("=", let target, let value) where target.isDiscard: out += try code(value, cx).js + ";"
            case .assign(let op, let target, let value): out += try change(op, target, value, s, cx) + ";"
            case .expr(let e):
                if let m = try mutation(e, cx) { out += m + ";" } else { out += try code(e, cx).js + ";" }
            case .ret(let e):
                if let e { out += "return \(returns == .void ? try code(e, cx).js : try converted(code(e, cx), to: returns, e, "what it returns"));" } else { out += "return;" }
            case .ifs(let conds, let a, let b):
                var inner = cx
                let (test, declared) = try conditions(conds, &inner)
                var other = cx
                let f = try conditionFormula(conds, cx)
                other.phi = bdd.and(cx.phi, bdd.not(f))
                out += "\(declared)if(\(test))\(try block(a, inner, returns: returns))"
                if let b { out += "else\(b.count == 1 ? " " : "")\(try block(b, other, returns: returns))" }
            case .guards(let conds, let b):
                // What it binds is for the rest of the block
                var inner = cx
                let (test, declared) = try conditions(conds, &inner)
                var other = cx
                other.phi = bdd.and(cx.phi, bdd.not(try conditionFormula(conds, cx)))
                out += "\(declared)if(!(\(test)))\(try block(b, other, returns: returns))"
                cx = inner
            case .forIn(let n, let e, let b):
                let seq = try passed(e, cx)
                guard case .array(let t) = seq.type else { throw error("A handler can loop over an array or a range, and this is \(article(seq.type))", e.r.lowerBound) }
                var inner = cx
                if n != "_" { declare(n, val(.bound("l_\(n)"), t), &inner.env) }
                out += "for(const \(n == "_" ? "_x" : "l_\(n)") of \(seq.js))\(try block(b, inner, returns: returns))"
            case .doCatch(let a, let catches):
                out += "try\(try block(a, cx, returns: returns))"
                if catches.isEmpty { out += "finally{}"; continue }
                var rest = "throw l_error;"
                for c in catches.reversed() {
                    var inner = cx
                    declare(c.name, val(.bound("l_\(c.name)"), .named("Error")), &inner.env)
                    let body = "\(c.name == "error" ? "" : "const l_\(c.name)=l_error;")\(try block(c.body, inner, returns: returns))"
                    rest = c.onlyServer ? "if(l_error.name===\"LynServerError\"){\(body)}else{\(rest)}" : body
                }
                out += "catch(l_error){\(rest)}"
            case .function: throw error("Write this function at the top of the component, or as a server function", s.r.lowerBound)
            case .other: throw notTranslated(Ex(.null, s.r), cx)
            }
        }
        return "{\(out)\(SourceMap.line)}"
    }

    /// Whether a statement may wait for the server in the middle.
    private func waits(_ s: Stmt, _ cx: Cx) -> Bool {
        var found = false
        Reads.visit([s], bound: [], handlers: true) { n, _ in
            if let v = cx.env[n] { switch v.k { case .function, .runner: found = true; default: break } } else if self.symbols.functions[n] != nil { found = true }
        }
        return found
    }

    private func conditions(_ conds: [Cond], _ cx: inout Cx) throws -> (String, String) {
        var tests: [String] = []
        var declared = ""
        for c in conds {
            switch c.k {
            case .test(let e):
                tests.append(try condition(e, cx))
                cx.phi = bdd.and(cx.phi, formula(e, cx))
            case .bind(let n, let e):
                let v = try passed(e, cx)
                cx.phi = bdd.and(cx.phi, formula(.some(e), cx))
                // Read once, in the condition
                let name = "l_\(n)_\(newEpoch())"
                tests.append("(\(name)=\(v.js))!=null")
                declared += "let \(name);"
                declare(n, val(.bound(name), v.type.wrapped), &cx.env)
            case .bad: throw error("The browser can't follow this condition: use a comparison, or `if let`", c.r.lowerBound)
            }
        }
        return (tests.joined(separator: "&&"), declared)
    }
    private func conditionFormula(_ conds: [Cond], _ cx: Cx) throws -> Bdd.F {
        var out = Bdd.yes
        for c in conds {
            guard case .test(let e) = c.k else { return bdd.and(out, atom("bind\(c.r)@\(cx.epoch)")) }
            out = bdd.and(out, formula(e, cx))
        }
        return out
    }

    /// `target op= value` in a handler: state changes by getting a new value, so the page sees it.
    private func change(_ op: String, _ target: Ex, _ value: Ex, _ s: Stmt, _ cx: Cx) throws -> String {
        if cx.handler, case .id(let g) = root(target).k, cx.env[g] == nil, Self.browserGlobals.contains(g) {
            return "\(try code(target, cx).js)\(op)\(try code(value, cx).js)"
        }
        let t = try place(target, cx)
        var v: Code
        if op == "=" {
            v = try t.shared ? code(value, cx) : passed(value, cx)
        } else {
            let here = s.r.lowerBound..<s.r.lowerBound
            v = try code(Ex(.binary(String(op.dropLast()), target, value), here), cx)
        }
        if v.type == .void { throw error("This function returns nothing", value.r.lowerBound) }
        // `count += 1` for a dictionary's entry works on its value with a default
        v.js = try converted(v, to: t.type, value, "'\(src[target.r])'")
        return t.set(v.js)
    }

    /// shared: other components read it, so it keeps all of its fields
    private struct Place { let type: Type; var shared = false; let set: (String) -> String }

    private func place(_ e: Ex, _ cx: Cx) throws -> Place {
        switch e.k {
        case .paren(let x): return try place(x, cx)
        case .id(let n):
            guard let v = cx.env[n] else { throw error("There is no '\(n)' to change here", e.r.lowerBound) }
            switch v.k {
            case .state(let s):
                var shared = false
                if case .context = s.kind { shared = true }
                return Place(type: v.type, shared: shared) { "\("s[\(js(s.name))]".simplified)=\($0)" }
            case .bound(let name) where name.hasPrefix("l_"): return Place(type: v.type) { "\(name)=\($0)" }
            case .slot, .ex, .cond, .opaque, .unset:
                throw error("'\(n)' isn't state, so changing it wouldn't change the page: declare it as `var \(n) = state(...)`", e.r.lowerBound)
            default: throw error("'\(n)' can't be changed", e.r.lowerBound)
            }
        case .member(let b, let f, false):
            let base = try passed(b, cx)
            if base.type == .event || base.type == .target || base.type == .unknown {
                return Place(type: infer(e, cx.env)) { "\(base.js).\(f)=\($0)" }
            }
            let p = try place(b, cx)
            let t = infer(e, cx.env)
            return Place(type: t, shared: p.shared) { p.set("{...\(base.js),\(js(f)):\($0)}") }
        case .index(let b, let args, false) where !args.isEmpty:
            let base = try passed(b, cx)
            let p = try place(b, cx)
            let i = try code(args[0].value, cx)
            let t = infer(e, cx.env)
            return Place(type: t, shared: p.shared) { p.set(self.sw("swSet", base.js, i.js, $0)) }
        default: throw error("A handler can't assign to this", e.r.lowerBound)
        }
    }

    /// `items.append(x)` and the like on state.
    private func mutation(_ e: Ex, _ cx: Cx) throws -> String? {
        guard case .call(let f, let args) = e.bare.k, case .member(let on, let n, false) = f.k,
              ["append", "insert", "remove", "removeAll", "removeFirst", "removeLast", "toggle", "reverse", "sort", "removeValue"].contains(n) else { return nil }
        if case .id(let g) = root(on).k, cx.env[g] == nil { return nil }
        let base = try passed(on, cx)
        if [.event, .target, .unknown].contains(base.type) { return nil }
        let p = try place(on, cx)
        func arg(_ i: Int, _ t: Type) throws -> String { try converted(p.shared ? code(args[i].value, cx) : passed(args[i].value, cx), to: t, args[i].value, "\(n)()'s argument") }
        switch (base.type, n) {
        case (.bool, "toggle"): return p.set("!\(base.js)")
        case (.string, "append") where args.count == 1: return p.set("(\(base.js)+\(try arg(0, .string)))")
        case (.array(let t), "append") where args.count == 1:
            if args[0].label == "contentsOf" { return p.set("[...\(base.js),...\(try arg(0, base.type))]") }
            return p.set("[...\(base.js),\(try arg(0, t))]")
        case (.array(let t), "insert") where args.count == 2: return p.set(sw("swInsert", base.js, try arg(1, .int), try arg(0, t)))
        case (.array, "remove") where args.count == 1 && args[0].label == "at": return p.set(sw("swRemove", base.js, try arg(0, .int)))
        case (.array(let t), "removeAll"):
            if args.isEmpty { return p.set("[]") }
            let f = try predicate(function(args[0], [t], cx), args[0])
            return p.set("\(base.js).filter((x)=>!\(f)(x))")
        case (.array, "removeFirst") where args.isEmpty: return p.set(sw("swRemove", base.js, "0"))
        case (.array, "removeLast") where args.isEmpty: return p.set(sw("swRemove", base.js, "\(base.js).length-1"))
        case (.array, "reverse"): return p.set("[...\(base.js)].reverse()")
        case (.dict, "removeAll"): return p.set("{}")
        case (.dict, "removeValue") where args.count == 1: return p.set(sw("swSet", base.js, try arg(0, .string), "null"))
        default: throw error("The browser can't run `.\(n)()` like this on \(article(base.type)): assign a new value instead", e.r.lowerBound)
        }
    }

    // MARK: Text, attributes and markup

    /// A value as the text Swift shows for it.
    func show(_ c: Code, _ at: Ex) throws -> String {
        switch c.type {
        case .string: return c.js
        case .int: return "String(\(c.js))"
        case .double: return sw("swDouble", c.js)
        case .bool: return "(\(c.js)?\"true\":\"false\")"
        case .value: return sw("swText", c.js)
        case .null: return "\"\""
        case .optional(let t):
            let inner = try show(Code("v", t), at)
            return t == .string || t == .value ? "(\(c.js)??\"\")" .valueText(t, sw("swText", c.js)) : "((v)=>v==null?\"\":\(inner))(\(c.js))"
        case .unknown:
            throw error("The type of this isn't known here, so the browser can't show it as Swift would. Give it one: a local with a type (`let x: Int = ...`), or a `return` type", at.r.lowerBound)
        default:
            throw error("This is \(article(c.type)), which has no text of its own: show its parts, or make a String of it", at.r.lowerBound)
        }
    }

    /// An expression in the markup, as text.
    func text(_ e: Ex, _ cx: Cx) throws -> String {
        switch e.k {
        case .paren(let x): return try text(x, cx)
        case .ternary(let c, let a, let b) where client || !reads(e, cx.env).isStatic:
            let f = formula(c, cx)
            return "(\(try condition(c, cx))?\(try text(a, after(c, f, cx))):\(try text(b, after(c, bdd.not(f), cx))))"
        default: break
        }
        if !client && !e.r.isEmpty && reads(e, cx.env).isStatic {
            let t = infer(e, cx.env)
            // The server shows what only it knows the type of
            if !t.isKnown || { if case .named = t.wrapped { return true } else { return false } }(), isTotal(e) || cx.site.certain && !cx.handler {
                let c = held(e, cx, kind: "", show: true, hint: hint(e))
                try need(c, cx.phi)
                return "p[\(js(c.key))]".simplified
            }
        }
        return try show(code(e, cx), e)
    }

    func valueText(_ v: Val, _ cx: Cx, _ at: Int) throws -> String {
        switch v.k {
        case .unset: return "null"
        case .ex(let e, let env, let site): return try text(e, Cx(env: env, phi: cx.phi, site: site, handler: false, epoch: cx.epoch))
        case .cond(let t, let a, let b):
            let tcx = Cx(env: t.env, phi: cx.phi, site: t.site, handler: false, epoch: cx.epoch)
            let f = formula(t.part, tcx)
            var ca = cx, cb = cx
            ca.phi = bdd.and(cx.phi, f)
            cb.phi = bdd.and(cx.phi, bdd.not(f))
            return "(\(try test(t, tcx))?\(try valueText(a, ca, at)):\(try valueText(b, cb, at)))"
        default: return try show(value(v, cx, at), Ex(.null, at..<at))
        }
    }

    func attribute(_ e: Ex, _ cx: Cx, _ a: Jsx.Attr) throws -> String {
        switch e.k {
        case .paren(let x): return try attribute(x, cx, a)
        case .ternary(let c, let x, let y) where client || !reads(e, cx.env).isStatic:
            let f = formula(c, cx)
            return "(\(try condition(c, cx))?\(try attribute(x, after(c, f, cx), a)):\(try attribute(y, after(c, bdd.not(f), cx), a)))"
        default: break
        }
        let c = try code(e, cx)
        switch c.type.wrapped {
        case .bool, .string, .null: return c.js
        case .int, .double: return c.type.isOptional ? "((v)=>v==null?null:\(try show(Code("v", c.type.wrapped), e)))(\(c.js))" : try show(c, e)
        case .array(.string) where ["class", "className", "rel"].contains(a.name): return "\(c.js).join(\" \")"
        case .dict(.string, .string) where a.name == "style": return c.js
        case .unknown:
            if !client && reads(e, cx.env).isStatic { return try text(e, cx) }
            throw error("The type of \(a.name)'s value isn't known here: give it one (`let x: String = ...`)", e.r.lowerBound)
        default: return try show(c, e)
        }
    }

    /// An expression among an element's children, in markup the browser builds.
    func child(_ e: Ex, _ cx: Cx) throws -> String {
        switch e.k {
        case .paren(let x): return try child(x, cx)
        case .null: return "null"
        case .array(let xs) where xs.isEmpty: return "null"
        case .ternary(let c, let a, let b) where client || !reads(e, cx.env).isStatic || Reads.markup(e).any:
            let f = formula(c, cx)
            return "(\(try condition(c, cx))?\(try child(a, after(c, f, cx))):\(try child(b, after(c, bdd.not(f), cx))))"
        default: break
        }
        guard isMarkup(e, cx.env) else {
            if case .array(let t) = infer(e, cx.env) {
                let c = try code(e, cx)
                return "\(c.js).map((x)=>\(try show(Code("x", t), e)))"
            }
            return try text(e, cx)
        }
        return try code(e, cx).js
    }

    /// Markup the browser builds: `__pe.h("p", {class: ...}, ...)`.
    func node(_ j: Jsx, _ outer: Cx) throws -> String {
        var cx = outer
        var allowed: String?
        if let p = j.attrs.first(where: { $0.name == "permission" }) {
            if client {
                switch p.value {
                case .text(let s): allowed = sw("is_allowed", js(s))
                case .code(let e): allowed = sw("is_allowed", try code(e, cx).js)
                default: break
                }
            } else {
                if case .code(let e) = p.value, !reads(e, cx.env).isStatic { throw error("permission={...} can't read state: use {isAllowed(key) ? ... : nil}", p.offset) }
                let c = try permission(p, cx)
                allowed = try decided(c, cx)
                cx.phi = bdd.and(cx.phi, bdd.variable(c.variable!))
            }
        }
        if j.isComponent, !client {
            for c in guards(j, cx) {
                allowed = try [allowed, decided(c, cx)].compactMap { $0 }.joined(separator: "&&")
                cx.phi = bdd.and(cx.phi, bdd.variable(c.variable!))
            }
        }
        let kids = try j.kids.map { k -> String in
            switch k {
            case .text(let s): return js(s)
            case .element(let x): return try node(x, cx)
            case .code(let e): return try child(e, cx)
            }
        }
        var out: String
        if j.tag.isEmpty {
            out = "__pe.frag(\(kids.joined(separator: ",")))"
        } else if j.isComponent {
            out = try component(j, kids, cx)
        } else {
            var attrs: [String] = []
            for a in j.attrs where a.name != "permission" {
                let name = js(Html.normalizeAttrName(a.name))
                switch a.value {
                case .flag: attrs.append("\(name):true")
                case .text(let s): attrs.append("\(name):\(js(s))")
                case .handler(let h): attrs.append("\(name):\(try handler(h, cx))")
                case .code(let e): attrs.append("\(name):\(try attribute(e, cx, a))")
                }
            }
            out = "__pe.h(\(([js(j.tag), attrs.isEmpty ? "null" : "{\(attrs.joined(separator: ","))}"] + kids).joined(separator: ",")))"
        }
        if let allowed { out = "(\(allowed)?\(out):null)" }
        return out
    }

    /// A component in markup the browser builds: its own code comes along, in the form the browser renders.
    private func component(_ j: Jsx, _ kids: [String], _ cx: Cx) throws -> String {
        guard let d = symbols.functions[j.tag] else {
            throw error(symbols.complete ? "There is no component <\(j.tag)> in the project" : "<\(j.tag)> is in markup that state changes, so the browser needs its code, and it isn't in this file", j.r.lowerBound)
        }
        var props: [String] = []
        var key = "undefined"
        var seen: Set<String> = []
        for a in j.attrs where a.name != "permission" {
            if a.name == "key" {
                switch a.value {
                case .text(let s): key = js(s)
                case .code(let e): key = try code(e, cx).js
                default: break
                }
                continue
            }
            guard let p = d.params.first(where: { $0.name == a.name }) else { throw error("<\(j.tag)> has no '\(a.name)': it takes \(d.params.map(\.name).joined(separator: ", "))", a.offset) }
            seen.insert(a.name)
            let v: String
            switch a.value {
            case .flag: v = "true"
            case .text(let s): v = js(s)
            case .code(let e): v = try converted(passed(e, cx), to: p.type, e, "<\(j.tag)>'s '\(p.name)'")
            case .handler: throw error("<\(j.tag)> can't take an event handler (\(a.name)): components get values. Put the handler on an element, or share state with context()", a.offset)
            }
            props.append("\(js(p.name)):\(v)")
        }
        for p in d.params where p.defaultText == nil && !seen.contains(p.name) && p.name != "children" && !p.type.isOptional {
            throw error("<\(j.tag)> needs '\(p.name)'", j.r.lowerBound)
        }
        try clientComponent(d, j)
        for u in clientUses[d.name] ?? [] { uses[u] = bdd.or(uses[u] ?? Bdd.no, cx.phi) }
        return "__pe.c(C_\(d.name),{\(props.joined(separator: ","))},\(kids.isEmpty ? "undefined" : "[\(kids.joined(separator: ","))]"),\(key))"
    }

    private func clientComponent(_ d: FuncDecl, _ j: Jsx) throws {
        if clientComponents[d.name] != nil || clientStack.contains(d.name) { return }
        let c = ComponentCompiler(d, symbols: symbols, client: true)
        c.clientStack = clientStack + [d.name]
        c.clientComponents = clientComponents
        c.clientUses = clientUses
        do {
            try c.compile()
            let code = try c.clientCode()
            clientComponents = c.clientComponents
            clientComponents[d.name] = code
            clientUses = c.clientUses
            clientUses[d.name] = Set(c.uses.keys)
            called.formUnion(c.called)
            for (file, s) in c.shownSources { shownSources[file, default: .init(src: s.src, ranges: [])].ranges += s.ranges }
            usesPath = usesPath || c.usesPath
        } catch let e as CompileError {
            throw CompileError("\(e.message) (the browser renders <\(d.name)> because it is in markup that state changes, at \((src.file as NSString).lastPathComponent):\(src.line(j.r.lowerBound)))", file: e.file, line: e.line, column: e.column, offset: e.offset)
        }
    }

    /// This component as `__pe.c` takes it.
    func clientCode() throws -> String {
        guard pageJs.isEmpty, !headSlots.isEmpty == false, tree_ != nil else {
            throw error("<\(fn.name)> sets the page's head, which a component the browser renders can't", fn.start)
        }
        if let a = fn.directives.first(where: { !$0.text.hasPrefix("@Permission") && !$0.text.hasPrefix("@Route") && !$0.text.hasPrefix("//lyn:route") && !$0.text.hasPrefix("//lyn:permission") }) {
            throw error("\(a.text) can't guard a component the browser renders", a.offset)
        }
        let env = Locals()
        var defaults: [String] = []
        for p in fn.params {
            guard let t = p.defaultText else { if p.type.isOptional { defaults.append("\(js(p.name)):null") }; continue }
            if p.name == "children" { continue }
            let range = p.offset..<(fn.afterParams)
            guard let at = src[range].range(of: t) else { continue }
            let from = range.lowerBound + src[range].distance(from: src[range].startIndex, to: at.lowerBound)
            let e = try SwiftParser.expression(src, from..<(from + t.count))
            defaults.append("\(js(p.name)):\(try converted(code(e, Cx(env: env, phi: Bdd.yes, site: Site(certain: false, anchor: 0))), to: p.type, e, "'\(p.name)'"))")
        }
        let body = try treeJs(tree_)
        var parts = ["name:\(js(fn.name))", "d:()=>({\(defaults.joined(separator: ","))})"]
        if !states.isEmpty {
            // Each state can read the ones before it
            var inits = ""
            for (v, e, env) in stateInits {
                let c = try converted(code(e, Cx(env: env, phi: Bdd.yes, site: Site(certain: false, anchor: 0))), to: v.type, e, "'\(v.name)'")
                inits += "s[\(js(v.name))]=\(c);"
            }
            parts.append("init:(p)=>{const s={};\(inits)return s;}")
        }
        let contexts = states.compactMap { v -> String? in if case .context(let k) = v.kind { return "\(js(v.name)):\(js(k))" } else { return nil } }
        if !contexts.isEmpty { parts.append("context:{\(contexts.joined(separator: ","))}") }
        let gates = DirectiveArguments.permissions(fn)
        let render = gates.isEmpty ? body : "(\(gates.map { sw("is_allowed", js($0)) }.joined(separator: "&&"))?\(body):null)"
        parts.append("render:(s,p)=>\(render)")
        let defs = definitions.map { "\($0.name)=\($0.code)" }
        return "(()=>{\(defs.isEmpty ? "" : "const \(defs.joined(separator: ","));")return{\(parts.joined(separator: ","))};})()"
    }
}

extension String {
    /// `s["name"]` as `s.name` when that is the same.
    var simplified: String {
        guard let open = firstIndex(of: "["), hasSuffix("\"]") else { return self }
        let name = self[index(open, offsetBy: 2)..<index(endIndex, offsetBy: -2)]
        guard let first = name.first, first.isASCII && first.isLetter || first == "_", name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "_" }) else { return self }
        return "\(self[..<open]).\(name)"
    }
    fileprivate func valueText(_ t: Type, _ other: String) -> String { t == .value ? other : self }
}
