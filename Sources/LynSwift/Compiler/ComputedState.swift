import Foundation

/// Which of a component's `state()` variables its body computes, and which its event handlers change.
///
/// A variable that the body gives its value is computed: it is followed as the same code with a plain variable is, and
/// `state()` only holds its first value. One that handlers change too has no single place that decides it: an error.
struct StateChanges {
    /// By name: where the body first changes it
    private(set) var inBody: [String: Int] = [:]
    private(set) var inHandlers: Set<String> = []

    /// What a stretch of code changes, and the names it reads (functions of the component may change more).
    private final class Unit {
        var changes: [(name: String, at: Int)] = []
        var uses: [(name: String, at: Int)] = []
    }
    private let src: Src
    private let body = Unit()
    private let handlers = Unit()
    private var functions: [String: Unit] = [:]
    /// The statement the body is at
    private var at: Int?

    /// Methods that change what they are called on
    private static let mutating: Set<String> = [
        "append", "insert", "remove", "removeAll", "removeFirst", "removeLast", "removeValue", "updateValue", "popFirst", "popLast",
        "toggle", "negate", "round", "reverse", "sort", "shuffle", "swapAt", "partition", "replaceSubrange", "merge", "subtract",
        "formUnion", "formIntersection", "formSymmetricDifference", "formTruncatingRemainder"
    ]

    init(_ stmts: [Stmt], _ src: Src) {
        self.src = src
        for s in stmts {
            at = s.r.lowerBound
            var bound: Set<String> = []
            walk([s], &bound, body, top: true)
        }
        for c in reached(body) where inBody[c.name] == nil { inBody[c.name] = c.at }
        inHandlers = Set(reached(handlers).map(\.name))
    }

    /// The changes of a unit and of the functions it comes to, those at the place that calls them.
    private func reached(_ unit: Unit) -> [(name: String, at: Int)] {
        var out = unit.changes
        for use in unit.uses {
            var seen: Set<String> = []
            var look = [use.name]
            while let n = look.popLast() {
                guard let f = functions[n], seen.insert(n).inserted else { continue }
                out += f.changes.map { ($0.name, use.at) }
                look += f.uses.map(\.name)
            }
        }
        return out.sorted { $0.at < $1.at }
    }

    private static func root(_ e: Ex) -> String? {
        switch e.k {
        case .id(let n): return n
        case .member(let b, _, _), .index(let b, _, _), .force(let b), .paren(let b): return root(b)
        default: return nil
        }
    }

    private mutating func walk(_ stmts: [Stmt], _ bound: inout Set<String>, _ unit: Unit, top: Bool = false) {
        for s in stmts {
            let here = unit === body ? at ?? s.r.lowerBound : s.r.lowerBound
            switch s.k {
            case .local(let names, _, let value, _):
                if let value, names.count == 1, case .closure(let c) = value.bare.k {
                    function(names[0], Set(c.params), c.body, bound)
                    continue
                }
                if let value { walk(value, bound, unit, here) }
                if !top { bound.formUnion(names) }
            case .assign(_, let target, let value):
                change(target, bound, unit, s.r.lowerBound)
                walk(target, bound, unit, here)
                walk(value, bound, unit, here)
            case .expr(let e):
                if case .call(let f, _) = e.bare.k, case .member(let on, let m, _) = f.k, case .id = on.k, !ComponentCompiler.totalMethods.contains(m), !SwiftParser.pureMethods.contains(m) {
                    change(on, bound, unit, s.r.lowerBound)
                }
                walk(e, bound, unit, here)
            case .ret(let e): if let e { walk(e, bound, unit, here) }
            case .ifs(let conds, let a, let b):
                var inner = bound
                walk(conds, &inner, unit, here)
                walk(a, &inner, unit)
                var other = bound
                if let b { walk(b, &other, unit) }
            case .guards(let conds, let b):
                var inner = bound
                walk(b, &inner, unit)
                walk(conds, &bound, unit, here)
            case .function(let name, let params, _, let b): function(name, Set(params.map(\.name)), b, bound)
            case .forIn(let n, let e, let b):
                walk(e, bound, unit, here)
                var inner = bound.union([n])
                walk(b, &inner, unit)
            case .doCatch(let a, let catches):
                var inner = bound
                walk(a, &inner, unit)
                for c in catches {
                    var inner = bound.union([c.name])
                    walk(c.body, &inner, unit)
                }
            case .other(let names, let changed, _):
                unit.uses += names.filter { !bound.contains($0) }.map { ($0, here) }
                unit.changes += changed.filter { !bound.contains($0) }.map { ($0, s.r.lowerBound) }
            }
        }
    }

    private mutating func function(_ name: String, _ params: Set<String>, _ stmts: [Stmt], _ bound: Set<String>) {
        let f = functions[name] ?? Unit()
        functions[name] = f
        var inner = bound.union(params)
        walk(stmts, &inner, f)
    }

    private mutating func walk(_ conds: [Cond], _ bound: inout Set<String>, _ unit: Unit, _ here: Int) {
        for c in conds {
            switch c.k {
            case .test(let e): walk(e, bound, unit, here)
            case .bind(let n, let e): walk(e, bound, unit, here); bound.insert(n)
            case .bad: unread(c.r, bound, unit, here)
            }
        }
    }

    private func change(_ target: Ex, _ bound: Set<String>, _ unit: Unit, _ here: Int) {
        if let n = Self.root(target), !bound.contains(n) { unit.changes.append((n, here)) }
    }

    /// Code the parser doesn't know: by its tokens.
    private func unread(_ r: Range<Int>, _ bound: Set<String>, _ unit: Unit, _ here: Int) {
        guard let (names, changed, _) = try? SwiftParser.scan(src, r) else { return }
        unit.uses += names.filter { !bound.contains($0) }.map { ($0, here) }
        unit.changes += changed.filter { !bound.contains($0) }.map { ($0, here) }
    }

    private mutating func walk(_ e: Ex, _ bound: Set<String>, _ unit: Unit, _ here: Int) {
        switch e.k {
        case .int, .double, .bool, .null, .dot: break
        case .string(let parts): for case .code(let x) in parts { walk(x, bound, unit, here) }
        case .id(let n): if !bound.contains(n) { unit.uses.append((n, here)) }
        case .member(let b, _, _): walk(b, bound, unit, here)
        case .call(let f, let args):
            if case .member(let on, let m, _) = f.k, Self.mutating.contains(m) { change(on, bound, unit, here) }
            walk(f, bound, unit, here)
            for a in args { walk(a.value, bound, unit, here) }
        case .index(let b, let args, _):
            walk(b, bound, unit, here)
            for a in args { walk(a.value, bound, unit, here) }
        case .unary(let op, let x):
            if op == "&" { change(x, bound, unit, here) }
            walk(x, bound, unit, here)
        case .force(let x), .trying(_, let x), .paren(let x): walk(x, bound, unit, here)
        case .binary(_, let a, let b): walk(a, bound, unit, here); walk(b, bound, unit, here)
        case .assign(_, let a, let b):
            change(a, bound, unit, here)
            walk(a, bound, unit, here)
            walk(b, bound, unit, here)
        case .ternary(let a, let b, let c): for x in [a, b, c] { walk(x, bound, unit, here) }
        case .array(let xs), .tuple(let xs): for x in xs { walk(x, bound, unit, here) }
        case .dict(let ps): for (k, v) in ps { walk(k, bound, unit, here); walk(v, bound, unit, here) }
        case .closure(let c):
            var inner = bound.union(c.params)
            walk(c.body, &inner, unit)
        case .jsx(let j): walk(j, bound, unit, here)
        case .bad: unread(e.r, bound, unit, here)
        }
    }

    private mutating func walk(_ j: Jsx, _ bound: Set<String>, _ unit: Unit, _ here: Int) {
        for a in j.attrs {
            switch a.value {
            case .flag, .text: break
            case .code(let e): walk(e, bound, unit, here)
            case .handler(let h):
                var inner = h.param.map { bound.union([$0]) } ?? bound
                walk(h.body, &inner, handlers)
            }
        }
        for k in j.kids {
            switch k {
            case .text: break
            case .code(let e): walk(e, bound, unit, here)
            case .element(let x): walk(x, bound, unit, here)
            }
        }
    }
}

extension ComponentCompiler {
    /// Which `state()` variables are computed in the body, from the code as it is written.
    func findComputed(_ stmts: [Stmt]) throws {
        var kinds: [String: String] = [:]
        for s in stmts {
            guard case .local(let names, _, let value?, _) = s.k, let (kind, _, _) = Self.hook(value) else { continue }
            for n in names where kinds[n] == nil { kinds[n] = kind }
        }
        if kinds.isEmpty { return }
        let changes = StateChanges(stmts, src)
        for (name, at) in changes.inBody.sorted(by: { $0.value < $1.value }) {
            guard let kind = kinds[name] else { continue }
            if kind != "state" { throw error("'\(name)' is state: change it in an event handler, not while the component renders", at) }
            if changes.inHandlers.contains(name) {
                throw error("state variable '\(name)' is computed in the component body and also changed in an event handler. Change it in one place: compute it in the body, or let handlers change it and compute a second variable from it", at)
            }
            computedStates.insert(name)
        }
    }

    /// The first value of a `state()` variable that the body computes: its declaration is that of a plain variable.
    func firstValue(_ names: [String], _ value: Ex?) -> Ex? {
        guard names.count == 1, computedStates.contains(names[0]), let value, let (kind, args, _) = Self.hook(value), kind == "state", args.count == 1 else { return nil }
        return args[0].value
    }
}
