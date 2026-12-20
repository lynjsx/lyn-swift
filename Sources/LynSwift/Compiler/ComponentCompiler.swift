import Foundation

// What a component's body computes, followed statement by statement through its `if`s.
//
// The server runs the body once, as the Swift it is. The browser runs none of it: when state changes it recomputes
// only the values and the markup that depend on it. This file says what those are. It goes through the body
// symbolically, so at each statement every local has a Val:
//
//  - slot: the server computed it, and the browser gets the value if its code reads it;
//  - ex: an expression the browser computes again, with the locals as they were there;
//  - cond: the branches of an `if` gave it different values;
//  - opaque: changed in a way the browser can't follow. Browser code that reads it is a compile error.
//
// A condition that reads no state can't change in the browser: the server decides it, and only its answer is sent.
// Each use of a value has a formula: the answers under which browser code can come to it, where a condition on state
// counts as one that can go either way, but the same way each time it is asked. With the conditions on state
// quantified out, what is left says which visitors' pages get the value (see Capture.need).

final class Slot {
    let name: String
    let type: Type
    let at: Int // the end of the statement that gave it its value
    let order: Int
    var capture: Capture?
    init(name: String, type: Type, at: Int, order: Int) { self.name = name; self.type = type; self.at = at; self.order = order }
}

/// What the server sends to the browser.
class Origin {
    /// When all of it is used, whatever fields it has
    var whole: Bdd.F = Bdd.no
}

/// A value the server may send: a local, an expression the browser's code reads, or a condition's answer.
final class Capture: Origin {
    let id: Int
    let key: String
    var need: Bdd.F = Bdd.no
    var isDecision = false
    var variable: Int?
    var problem: CompileError?
    enum Source { case none, name(String), ex(Ex), some(Ex), show(Ex), permission(Ex), auth(String?) }
    var source = Source.none
    init(id: Int, key: String) { self.id = id; self.key = key }
}

final class StateVar: Origin {
    enum Kind { case state, context(String), live, call }
    let name: String
    let kind: Kind
    let type: Type
    let initial: Ex?
    var need: Bdd.F = Bdd.no
    init(name: String, kind: Kind, type: Type, initial: Ex?) { self.name = name; self.kind = kind; self.type = type; self.initial = initial }
}

final class LocalFunction {
    let name: String
    let params: [(name: String, type: Type)]
    let returns: Type
    let body: [Stmt]
    let range: Range<Int>
    let names: [String: Int]
    init(name: String, params: [(name: String, type: Type)], returns: Type, body: [Stmt], range: Range<Int>, names: [String: Int]) {
        self.name = name; self.params = params; self.returns = returns; self.body = body; self.range = range; self.names = names
    }
}

/// What browser code reads of values with fields: the keys that lead there, from any value the server sends, and
/// whether all of what is there is used. The server leaves the other fields out (LynPlan.fields).
struct Use: Hashable { let path: [String]; let whole: Bool }

struct Locals {
    var names: [String: Int] = [:]
    var vals: [Int: Val] = [:]
    subscript(_ name: String) -> Val? { names[name].flatMap { vals[$0] } }
}

/// Where code stands: whether the server certainly runs it (given the answers it was reached with), and the statement
/// before which the server can compute what the browser needs when it doesn't.
struct Site { var certain: Bool; var anchor: Int }

final class Val {
    enum K {
        case state(StateVar)
        case slot(Slot)
        case ex(Ex, Locals, Site)
        case cond(Test, Val, Val)
        case opaque(String, Int)
        case bound(String)
        case function(LocalFunction)
        case runner(Int)
        case unset
        case null
    }
    let id: Int
    let k: K
    let type: Type
    var reactive: Bool?
    init(id: Int, _ k: K, _ type: Type) { self.id = id; self.k = k; self.type = type }
}

/// An `if`'s condition.
final class Test {
    indirect enum Part {
        case ex(Ex)
        case some(Ex)          // `let x = ex`: whether it isn't nil
        case marked(Capture)   // one only Swift can ask: the server notes it in the branch
        case all([Part])
    }
    let part: Part
    let env: Locals
    let site: Site
    let phi: Bdd.F
    let isStatic: Bool
    init(_ part: Part, env: Locals, site: Site, phi: Bdd.F, isStatic: Bool) {
        self.part = part; self.env = env; self.site = site; self.phi = phi; self.isStatic = isStatic
    }
}

/// What the component returns: a tree of its conditions, with a return (or the end of the body) at each leaf.
final class Tree {
    enum K { case falls; case leaf(Leaf); case cond(Test, Tree, Tree) }
    let k: K
    init(_ k: K) { self.k = k }
}
final class Leaf {
    let ex: Ex?
    let halts: Bool
    let env: Locals
    let phi: Bdd.F
    let site: Site
    init(ex: Ex?, halts: Bool, env: Locals, phi: Bdd.F, site: Site) { self.ex = ex; self.halts = halts; self.env = env; self.phi = phi; self.site = site }
}

struct Flow { var env: Locals; var phi: Bdd.F; var site: Site; var top: Bool }

/// What reading code for the browser needs to know about where it is.
struct Cx {
    var env: Locals
    var phi: Bdd.F
    var site: Site
    var handler = false
    /// Conditions on state have one answer within an epoch: one for all the markup, a new one each time a handler asks
    var epoch = 0
}

/// Changes to the source that make it the Swift the server runs.
struct Edits {
    /// (capture: the value the code keeps for the browser; without a use there, the code is left out)
    var wraps: [(range: Range<Int>, open: String, close: String, capture: Int?)] = []
    var after: [(at: Int, code: String, capture: Int?)] = []
    var hoists: [(anchor: Int, code: String, line: Int, capture: Int)] = []
    var blanks: [Range<Int>] = []
    var replaced: [(range: Range<Int>, code: String)] = []
    /// Markup with bindings: elements, texts and blocks have numbers, by position
    var islands: Set<Int> = []
    var elements: [Int: Int] = [:]
    var texts: [Int: Int] = [:]
    var blocks: [Int: Int] = [:]
}

final class ComponentCompiler {
    let fn: FuncDecl
    let src: Src
    let symbols: Symbols
    /// In the form the browser renders itself, as part of other markup it renders (`__pe.c`): nothing comes from the
    /// server but its props
    let client: Bool

    var bdd = Bdd()
    var atoms: [Capture?] = [] // a formula's variables: nil for a condition on state
    var atomIds: [String: Int] = [:]
    var captures: [Capture] = []
    var captureKeys: [String: Capture] = [:]
    var usedKeys: Set<String> = []
    var states: [StateVar] = []
    /// `state()` variables the body gives their value: plain variables in all but the declaration
    var computedStates: Set<String> = []
    var calls: [CallBindingSpec] = []
    var callExprs: [(url: Ex, env: Locals, site: Site, options: [(String, Ex)])] = []
    var edits = Edits()
    var heldRanges: [String: Capture] = [:]
    var hoisted: Set<String> = []
    var nextVal = 0
    var nextVar = 0
    var nextEpoch = 0
    var dry = 0
    var liveRpc: [String: (rpc: String, args: [Ex], channel: Ex?)] = [:]

    // The browser code
    var definitions: [(name: String, code: String)] = []
    var definitionIndex: [String: Int] = [:]
    var valNames: [Int: String] = [:]
    var done: Set<String> = []
    var working: Set<String> = []
    var events: [(el: Int, event: String, js: String)] = []
    var textJs: [(Int, String)] = []
    var attrJs: [(el: Int, name: String, js: String)] = []
    var blockJs: [(Int, String)] = []
    /// The parts of the source files that the browser's code was made of, by file
    var shownSources: [String: SourceMap.Shown] = [:]
    var pageJs: [(kind: String, js: String)] = []
    var usesPath = false
    var called: Set<String> = []
    var asyncFunctions: Set<String> = []
    var clientComponents: [String: String] = [:]
    var clientStack: [String] = []
    var uses: [Use: Bdd.F] = [:]
    var clientUses: [String: Set<Use>] = [:]
    var bounds: [Int: (path: [String], origin: Origin?)] = [:]
    var valOrigins: [Int: Origin] = [:]
    /// Markup of this component inside another one's tag, which that component must not take for its own
    var markedChildren: [(component: String, offset: Int)] = []
    /// Locals the server shows as they are, by value
    var shown: [Int: (name: String, offset: Int)] = [:]
    var headSlots: [(name: String, kind: String)] = []
    var permissions: [(key: String, kind: String, line: Int)] = []
    var isInteractive = false
    /// Whether the code being translated calls the server, so is async; and whether it is in an event handler
    var awaits = false
    var handlerDepth = 0
    var stateInits: [(StateVar, Ex, Locals)] = []

    init(_ fn: FuncDecl, symbols: Symbols, client: Bool = false) {
        self.fn = fn
        self.src = fn.src
        self.symbols = symbols
        self.client = client
    }

    // MARK: Values

    func val(_ k: Val.K, _ type: Type) -> Val { nextVal += 1; return Val(id: nextVal, k, type) }
    func declare(_ name: String, _ v: Val, _ env: inout Locals) {
        nextVar += 1
        env.names[name] = nextVar
        env.vals[nextVar] = v
    }
    func slot(_ name: String, _ type: Type, at: Int) -> Val {
        nextVal += 1
        return Val(id: nextVal, .slot(Slot(name: name, type: type, at: at, order: nextVal)), type)
    }

    func isReactive(_ v: Val) -> Bool {
        if let r = v.reactive { return r }
        v.reactive = false // (a function that calls itself)
        let r: Bool
        switch v.k {
        case .state, .runner, .bound: r = true
        case .slot, .unset, .null: r = false
        case .opaque: r = true
        case .ex(let e, let env, _): r = reads(e, env).reactive
        case .cond(let t, let a, let b): r = !t.isStatic || isReactive(a) || isReactive(b)
        case .function(let f):
            var any = false
            Reads.visit(f.body, bound: Set(f.params.map(\.name)), handlers: false) { n, _ in
                if let id = f.names[n], let x = self.allVals[id], self.isReactive(x) { any = true }
            }
            r = any
        }
        v.reactive = r
        return r
    }
    /// The last value of each variable, for functions written in the component
    var allVals: [Int: Val] = [:]

    /// Whether only the server's values are read, and whether state is (or the markup has handlers).
    func reads(_ e: Ex, _ env: Locals) -> (isStatic: Bool, reactive: Bool) {
        var isStatic = true
        var reactive = false
        Reads.visit(e, bound: [], handlers: false) { n, _ in
            guard let v = env[n] else {
                // (`window` in a handler: the browser's, so the server can't decide it)
                if self.client || self.handlerDepth > 0 && Self.browserGlobals.contains(n) { isStatic = false }
                return
            }
            if case .slot = v.k { return }
            if case .null = v.k { return }
            isStatic = false
            if self.isReactive(v) { reactive = true }
        }
        if asksPath(e) || src[e.r].contains("Page.path(") { isStatic = false; reactive = true }
        let m = Reads.markup(e)
        if m.events { isStatic = false; reactive = true }
        if m.any {
            // A component's tag with state in its props is in what Reads.visit saw
            if client { isStatic = false }
        }
        return (isStatic, reactive)
    }

    private func asksPath(_ e: Ex) -> Bool {
        var found = false
        func look(_ x: Ex) -> Bool {
            if case .call(let f, _) = x.k, case .member(let b, "path", _) = f.k, case .id("Page") = b.k { found = true }
            return true
        }
        Reads.each(e, look)
        Reads.eachJsx(e) { j in
            for a in j.attrs { if case .code(let x) = a.value { Reads.each(x, look) } }
            for k in j.kids { if case .code(let x) = k { Reads.each(x, look) } }
        }
        return found
    }

    /// Whether the server can compute it ahead of time: it can't fail, and does nothing else.
    func isTotal(_ e: Ex) -> Bool {
        switch e.k {
        case .int, .double, .bool, .null, .id, .dot: return true
        case .string(let parts): return parts.allSatisfy { if case .code(let x) = $0 { return isTotal(x) } else { return true } }
        case .member(let b, _, _): return isTotal(b)
        case .paren(let x), .unary(_, let x): return isTotal(x)
        case .binary(let op, let a, let b):
            if op == "/" || op == "%" {
                guard case .int(let n) = b.k, Int(n) != 0 else { if case .double = b.k { return isTotal(a) } else { return false } }
            }
            return op != "..." && op != "..<" && op != "<<" && op != ">>" && isTotal(a) && isTotal(b)
        case .ternary(let a, let b, let c): return isTotal(a) && isTotal(b) && isTotal(c)
        case .array(let xs): return xs.allSatisfy(isTotal)
        case .call(let f, let args):
            guard args.allSatisfy({ isTotal($0.value) }) else { return false }
            switch f.k {
            case .id(let n): return Self.totalFunctions.contains(n) && symbols.functions[n] == nil
            case .member(let b, let m, _): return Self.totalMethods.contains(m) && isTotal(b)
            default: return false
            }
        case .closure(let c): return c.single.map(isTotal) ?? false
        default: return false
        }
    }
    static let totalFunctions: Set<String> = [
        "max", "min", "abs", "String", "Double", "formatNumber", "encodeURIComponent", "decodeURIComponent", "isAllowed", "is_allowed",
        "zIndex", "z_index", "floor", "ceil", "round", "sqrt", "clamp", "sum"
    ]
    static let totalMethods: Set<String> = [
        "uppercased", "lowercased", "hasPrefix", "hasSuffix", "contains", "map", "filter", "compactMap", "joined", "sorted", "reversed",
        "first", "firstIndex", "allSatisfy", "prefix", "suffix", "dropFirst", "dropLast", "trimmingCharacters", "replacingOccurrences",
        "components", "split", "min", "max", "rounded", "enumerated"
    ]

    // MARK: The body

    func error(_ message: String, _ at: Int) -> CompileError { src.error(message, at) }

    func compile() throws {
        var stmts = try SwiftParser.statements(src, fn.body)
        // `{ (<p>..</p>) }`: the value of a body that is one expression
        if stmts.count == 1, case .expr(let e) = stmts[0].k, Reads.markup(e).any {
            stmts = [Stmt(.ret(e), stmts[0].r)]
            edits.wraps.append((stmts[0].r, "return ", "", nil))
        }

        try findComputed(stmts)
        var env = Locals()
        for p in fn.params {
            let isChildren = p.name == "children"
            if client {
                declare(p.name, val(.bound("p[\(js(p.name))]"), isChildren ? .node : p.type), &env)
            } else {
                declare(p.name, slot(p.name, isChildren ? .node : p.type, at: fn.body.lowerBound), &env)
            }
        }
        headSlots = []
        var flow = Flow(env: env, phi: Bdd.yes, site: Site(certain: true, anchor: fn.body.lowerBound), top: true)
        nextVar += 1
        flow.env.names["$title"] = nextVar
        flow.env.vals[nextVar] = val(.unset, .string)
        let (tree, _) = try run(stmts[...], &flow)
        tree_ = tree
        for v in flow.env.vals { allVals[v.key] = v.value }
        dropUnusedFunctions(stmts)
        if client { return }

        let root = isReactiveTree(tree)
        if root {
            blockJs.append((0, try treeJs(tree)))
            for s in returns { edits.wraps.append((s, "__lyn.rootBlock(", ")", nil)) }
        } else {
            for s in returns { edits.wraps.append((s, "__lyn.root(", ")", nil)) }
            for leaf in leaves(tree) {
                guard let ex = leaf.ex, !leaf.halts else { continue }
                try bindRoot(ex, Cx(env: leaf.env, phi: leaf.phi, site: leaf.site))
            }
        }
        try bindPage(tree)
        try bindCalls()
        try finish()
    }

    var tree_: Tree!
    /// The expressions after `return`
    var returns: [Range<Int>] = []

    private func leaves(_ t: Tree) -> [Leaf] {
        var seen: Set<ObjectIdentifier> = []
        var out: [Leaf] = []
        func go(_ t: Tree) {
            guard seen.insert(ObjectIdentifier(t)).inserted else { return }
            switch t.k {
            case .falls: break
            case .leaf(let l): out.append(l)
            case .cond(_, let a, let b): go(a); go(b)
            }
        }
        go(t)
        return out
    }

    func isReactiveTree(_ t: Tree) -> Bool {
        var seen: Set<ObjectIdentifier> = []
        func go(_ t: Tree) -> Bool {
            guard seen.insert(ObjectIdentifier(t)).inserted, case .cond(let test, let a, let b) = t.k else { return false }
            return !test.isStatic || go(a) || go(b)
        }
        return go(t)
    }

    private func subst(_ t: Tree, _ rest: Tree) -> Tree {
        switch t.k {
        case .falls: return rest
        case .leaf: return t
        case .cond(let c, let a, let b):
            let (x, y) = (subst(a, rest), subst(b, rest))
            return x === a && y === b ? t : Tree(.cond(c, x, y))
        }
    }

    /// Goes through statements; returns the tree of what they return, and whether their end can be reached.
    func run(_ stmts: ArraySlice<Stmt>, _ f: inout Flow) throws -> (Tree, Bool) {
        for (i, s) in zip(stmts.indices, stmts) {
            if f.site.certain && !s.isElseIf { f.site.anchor = s.r.lowerBound }
            switch s.k {
            case .local(let names, let type, let value, let isVar):
                try local(s, names, type, value, isVar, &f)
                try changedInside(s, s.r, Set(names), &f)
            case .assign(let op, let target, let value):
                try assign(s, op, target, value, &f)
                try changedInside(s, s.r, root(target).map { [$0] } ?? [], &f)
            case .expr(let e):
                appended = nil
                if let halt = try statement(s, e, &f) { return (halt, false) }
                try changedInside(s, s.r, appended.map { [$0] } ?? [], &f)
            case .function(let name, let params, let ret, let body):
                let names = f.env.names
                declare(name, val(.unset, .unknown), &f.env)
                var own = names
                own[name] = f.env.names[name]
                let fnv = LocalFunction(
                    name: name, params: params.map { ($0.name, $0.type == "Event" || $0.type == "LynEvent" ? .event : Type.parse($0.type)) },
                    returns: ret.map(Type.parse) ?? .void, body: body, range: s.r, names: own
                )
                f.env.vals[f.env.names[name]!] = val(.function(fnv), fnv.returns)
                for v in f.env.vals { allVals[v.key] = v.value }
            case .ret(let e):
                guard let e else { throw error("Return markup, or nil for nothing", s.r.lowerBound) }
                returns.append(e.r)
                return (leaf(e, f), false)
            case .ifs(let conds, let then, let other):
                for c in conds { try changedInside(s, c.r, [], &f) }
                let (tree, falls) = try branch(s, conds, then, other, &f)
                if case .falls = tree.k { continue }
                if !falls { return (tree, false) }
                let (rest, restFalls) = try run(stmts[(i + 1)...], &f)
                return (subst(tree, rest), restFalls)
            case .guards(let conds, let body):
                for c in conds { try changedInside(s, c.r, [], &f) }
                let (tree, falls) = try guarded(s, conds, body, &f)
                if !falls { return (tree, false) }
                let (rest, restFalls) = try run(stmts[(i + 1)...], &f)
                return (subst(tree, rest), restFalls)
            case .forIn, .doCatch, .other:
                try opaque(s, &f)
            }
        }
        return (Tree(.falls), true)
    }

    /// `return c ? <A/> : <B/>` is the `if` it stands for.
    private func leaf(_ e: Ex, _ f: Flow) -> Tree {
        if case .ternary(let c, let a, let b) = e.bare.k, Reads.markup(a).any || Reads.markup(b).any {
            let r = reads(c, f.env)
            let test = Test(.ex(c), env: f.env, site: f.site, phi: f.phi, isStatic: r.isStatic)
            let t = formula(test)
            var fa = f, fb = f
            fa.phi = bdd.and(f.phi, t)
            fb.phi = bdd.and(f.phi, bdd.not(t))
            if !r.isStatic { fa.site.certain = false; fb.site.certain = false }
            return Tree(.cond(test, leaf(a, fa), leaf(b, fb)))
        }
        return Tree(.leaf(Leaf(ex: e, halts: false, env: f.env, phi: f.phi, site: f.site)))
    }

    // MARK: Declarations and assignments

    static func hook(_ e: Ex) -> (String, [Arg], Ex)? {
        guard case .call(let f, let args) = e.bare.k else { return nil }
        switch f.k {
        case .id(let n) where ["state", "context", "live", "call"].contains(n): return (n, args, f)
        case .member(let b, let n, _) where ["state", "context", "live", "call"].contains(n):
            if case .id("lyn") = b.k { return (n, args, f) }
            return nil
        default: return nil
        }
    }

    private func local(_ s: Stmt, _ names: [String], _ type: String?, _ value: Ex?, _ isVar: Bool, _ f: inout Flow) throws {
        var value = value
        if f.top, let first = firstValue(names, value), case (_, _, let callee)? = Self.hook(value!) {
            if fn.params.contains(where: { $0.name == names[0] }) { throw error("State variable '\(names[0])' collides with component parameter", s.r.lowerBound) }
            if f.env[names[0]] != nil { throw error("Duplicate state variable '\(names[0])'", s.r.lowerBound) }
            edits.replaced.append((callee.r, ""))
            value = first
        }
        if let value, let (kind, args, callee) = Self.hook(value) {
            try hook(s, kind, names, type.map(Type.parse), args, callee, value, &f)
            return
        }
        guard names.count == 1 else {
            guard let value, reads(value, f.env).isStatic, f.site.certain else {
                for n in names where n != "_" {
                    declare(n, val(.opaque("'\(n)' comes from a tuple, which the browser can't compute again. Assign it on its own", s.r.lowerBound), .unknown), &f.env)
                }
                return
            }
            for n in names where n != "_" { declare(n, slot(n, .unknown, at: s.r.upperBound), &f.env) }
            return
        }
        let name = names[0]
        if let v = f.env[name], case .state = v.k { throw error("'\(name)' is state already: give this one another name", s.r.lowerBound) }
        let declared = type.map(Type.parse)
        guard let value else {
            // (a `var x: Int?` without a value is nil)
            let v = declared?.isOptional == true && isVar ? val(.ex(Ex(.null, s.r.upperBound..<s.r.upperBound), f.env, f.site), declared!) : val(.unset, declared ?? .unknown)
            declare(name, v, &f.env)
            return
        }
        try checkNoHook(value)
        let v = computed(name, value, declared, at: s.r.upperBound, f)
        if name == "_" { return }
        declare(name, v, &f.env)
    }

    /// The value of a local that gets e at the end of a statement.
    private func computed(_ name: String, _ e: Ex, _ type: Type?, at: Int, _ f: Flow) -> Val {
        let t = type ?? infer(e, f.env)
        if f.site.certain && !client && !Reads.markup(e).any && reads(e, f.env).isStatic { return slot(name, t, at: at) }
        return val(.ex(e, f.env, f.site), t)
    }

    private func assign(_ s: Stmt, _ op: String, _ target: Ex, _ value: Ex, _ f: inout Flow) throws {
        try checkNoHook(value)
        guard case .id(let name) = target.k else {
            var root = target
            while true {
                if case .member(let b, _, _) = root.k { root = b } else if case .index(let b, _, _) = root.k { root = b } else { break }
            }
            guard case .id(let n) = root.k, let id = f.env.names[n], let old = f.env.vals[id] else { return }
            if case .state = old.k { throw error("'\(n)' is state: change it in an event handler, not while the component renders", s.r.lowerBound) }
            changed(n, id, old, s, reads(target, f.env).isStatic && reads(value, f.env).isStatic, "is changed in place here", &f)
            return
        }
        guard let id = f.env.names[name], let old = f.env.vals[id] else { return }
        if case .state = old.k { throw error("'\(name)' is state: change it in an event handler, not while the component renders", s.r.lowerBound) }
        var e = value
        if op != "=" {
            let here = s.r.lowerBound..<s.r.lowerBound
            e = Ex(.binary(String(op.dropLast()), target, value), here)
        }
        f.env.vals[id] = computed(name, e, old.type == .unknown ? nil : old.type, at: s.r.upperBound, f)
    }

    /// A local changed by something other than `=`.
    private func changed(_ name: String, _ id: Int, _ old: Val, _ s: Stmt, _ isStatic: Bool, _ how: String, _ f: inout Flow) {
        if isStatic && f.site.certain && !client, !isReactive(old) {
            f.env.vals[id] = slot(name, old.type, at: s.r.upperBound)
        } else {
            f.env.vals[id] = val(.opaque("'\(name)' \(how), which the browser can't follow when state changes. Give it its value with `=`, in an `if` if it needs one", s.r.lowerBound), old.type)
        }
    }

    /// Locals that a statement changes on the way: in a closure (`items.forEach { total += $0 }`), by a method that
    /// mutates (`stack.popLast()`), with `&`, or by a function written in the component.
    private func changedInside(_ s: Stmt, _ r: Range<Int>, _ handled: Set<String>, _ f: inout Flow) throws {
        let (names, direct, _) = try SwiftParser.scan(src, r)
        var all = Set(direct)
        for n in names { if let v = f.env[n], case .function(let fn) = v.k { all.formUnion(try SwiftParser.scan(src, fn.range).changed) } }
        for n in all.subtracting(handled).sorted() {
            guard let id = f.env.names[n], let old = f.env.vals[id] else { continue }
            switch old.k {
            case .slot, .ex, .cond: break
            default: continue // (state in a function that only handlers call; a name without a value)
            }
            let isStatic = names.allSatisfy { x in f.env[x].map { if case .slot = $0.k { return true } else { return !isReactive($0) } } ?? true }
            changed(n, id, old, s, isStatic, "is changed here", &f)
        }
    }
    private func root(_ e: Ex) -> String? {
        switch e.k {
        case .id(let n): return n
        case .member(let b, _, _), .index(let b, _, _), .force(let b), .paren(let b): return root(b)
        default: return nil
        }
    }

    private var appended: String?

    private func checkNoHook(_ e: Ex) throws {
        var at: Int?
        Reads.each(e) { x in if Self.hook(x) != nil, case .call(let f, _) = x.k, case .id(let n) = f.k, self.symbols.functions[n] == nil { at = x.r.lowerBound }; return true }
        if let at { throw error("state(), context(), live() and call() stand alone: `var x = state(...)`, at the top level of the component", at) }
    }

    private func opaque(_ s: Stmt, _ f: inout Flow) throws {
        let (names, changes, returnsHere) = try SwiftParser.scan(src, s.r)
        let hookNames: Set<String> = ["state", "context", "live", "call"]
        if let h = names.first(where: { hookNames.contains($0) && f.env[$0] == nil && symbols.functions[$0] == nil }), src[s.r].contains("= \(h)(") {
            throw error("Hooks (state/context/live) must be declared at the top level of component '\(fn.name)'", s.r.lowerBound)
        }
        let body = src[s.r]
        let isStatic = !client && names.allSatisfy { n in
            guard let v = f.env[n] else { return true }
            if case .slot = v.k { return true }
            return !isReactive(v)
        } && !body.contains("Page.path()")
        let word = body.prefix { $0.isLetter }
        if returnsHere {
            if !states.isEmpty || !isStatic || !f.site.certain || hasHandlers(s.r) {
                throw error("This component has state, and a `return` inside `\(word)` can't be followed in the browser. Choose what to return with if/else or `?:`", s.r.lowerBound)
            }
            returns.append(contentsOf: innerReturns(s))
        }
        if hasHandlers(s.r) { throw error("Markup with event handlers can't be made inside `\(word)`: put it in the returned markup, in a `.map { }` or a `?:`", s.r.lowerBound) }
        var seen: Set<String> = []
        for n in changes where seen.insert(n).inserted {
            guard let id = f.env.names[n], let old = f.env.vals[id] else { continue }
            if case .state = old.k { throw error("'\(n)' is state: change it in an event handler, not while the component renders", s.r.lowerBound) }
            if case .unset = old.k, isStatic && f.site.certain {
                f.env.vals[id] = slot(n, old.type, at: s.r.upperBound)
                continue
            }
            changed(n, id, old, s, isStatic, "is changed inside `\(word)` here", &f)
        }
    }

    private func hasHandlers(_ r: Range<Int>) -> Bool {
        guard let toks = try? Lexer.tokens(src, r) else { return false }
        func events(_ el: JsxElement) -> Bool {
            el.attributes.contains { Html.isEventAttr($0.name) } || el.children.contains {
                switch $0 {
                case .element(let x): return events(x)
                case .expr(let code, let o): return hasHandlers((o + 1)..<(o + 1 + Array(code).count))
                case .text: return false
                }
            }
        }
        return toks.contains { $0.jsx.map(events) ?? false }
    }

    /// Where the values returned inside a loop or a switch are (there, the body is the server's alone).
    private func innerReturns(_ s: Stmt) -> [Range<Int>] {
        guard let toks = try? Lexer.tokens(src, s.r) else { return [] }
        var out: [Range<Int>] = []
        for (i, t) in toks.enumerated() where t.kind == .ident && t.text == "return" {
            var depth = 0
            var j = i + 1
            while toks[j].kind != .end {
                if toks[j].kind == .punct {
                    if "([{".contains(toks[j].text) { depth += 1 }
                    if ")]}".contains(toks[j].text) { depth -= 1; if depth < 0 { break } }
                    if toks[j].text == ";" && depth == 0 { break }
                }
                if depth == 0 && toks[j].newline && j > i + 1 && toks[j].kind != .op { break }
                j += 1
            }
            if j > i + 1 { out.append(toks[i + 1].range.lowerBound..<toks[j - 1].range.upperBound) }
        }
        return out
    }

    // MARK: Expressions as statements

    private func statement(_ s: Stmt, _ e: Ex, _ f: inout Flow) throws -> Tree? {
        try checkNoHook(e)
        let b = e.bare
        if case .call(let callee, let args) = b.k, case .member(let on, let method, _) = callee.k {
            if case .id("Page") = on.k { return try page(s, b, method, args, &f) }
            if case .id(let n) = on.k, let id = f.env.names[n], let old = f.env.vals[id] {
                if case .state = old.k, !Self.totalMethods.contains(method) { throw error("'\(n)' is state: change it in an event handler, not while the component renders", s.r.lowerBound) }
                if method == "append", args.count == 1, args[0].label == nil, case .array = old.type {
                    let here = s.r.lowerBound..<s.r.lowerBound
                    let plus = Ex(.binary("+", on, Ex(.array([args[0].value]), here)), here)
                    f.env.vals[id] = computed(n, plus, old.type, at: s.r.upperBound, f)
                    appended = n
                }
            }
        }
        return nil
    }

    private func page(_ s: Stmt, _ e: Ex, _ method: String, _ args: [Arg], _ f: inout Flow) throws -> Tree? {
        let argsReactive = args.contains { reads($0.value, f.env).reactive }
        switch method {
        case "title":
            guard args.count == 1 else { return nil }
            f.env.vals[f.env.names["$title"]!] = val(.ex(args[0].value, f.env, f.site), .string)
        case "head":
            guard args.count == 1 else { return nil }
            let slotName = "$head\(headSlots.count)"
            headSlots.append((slotName, "head"))
            declare(slotName, val(.ex(args[0].value, f.env, f.site), .string), &f.env)
        case "redirect", "notFound":
            if case .trying = s.kEx?.k {} else { edits.wraps.append((e.r, "try ", "", nil)) }
            if method == "notFound" {
                if !f.site.certain { throw error("Page.notFound() can't depend on state: the server sends the status with the page", s.r.lowerBound) }
            } else if args.count >= 1 {
                if args.dropFirst().contains(where: { $0.label == "external" }) && (!f.site.certain || argsReactive) {
                    throw error("Page.redirect(external:) can't depend on state: call it in an event handler", s.r.lowerBound)
                }
                let slotName = "$redirect\(headSlots.count)"
                headSlots.append((slotName, "redirect"))
                declare(slotName, val(.ex(args[0].value, f.env, f.site), .string), &f.env)
            }
            return Tree(.leaf(Leaf(ex: nil, halts: true, env: f.env, phi: f.phi, site: f.site)))
        default:
            if argsReactive || !f.site.certain, ["meta", "status"].contains(method) {
                throw error(method == "meta"
                    ? "Page.meta() doesn't follow state: use Page.head(\"<meta ...>\"), which does"
                    : "Page.status() can't depend on state: the server sends the status with the page", s.r.lowerBound)
            }
        }
        return nil
    }

    // MARK: Conditions

    private func test(_ s: Stmt, _ conds: [Cond], _ f: Flow, markAt: Int?) throws -> (Test, [(String, Ex)]) {
        var env = f.env
        var parts: [Test.Part] = []
        var isStatic = true
        var bindings: [(String, Ex)] = []
        for c in conds {
            switch c.k {
            case .test(let e):
                try checkNoHook(e)
                if !reads(e, env).isStatic { isStatic = false }
                parts.append(.ex(e))
            case .bind(let n, let e):
                try checkNoHook(e)
                if !reads(e, env).isStatic { isStatic = false }
                parts.append(.some(e))
                bindings.append((n, e))
                declare(n, val(.ex(Ex(.force(e), e.r.lowerBound..<e.r.lowerBound), env, f.site), infer(e, env).wrapped), &env)
            case .bad(let names):
                guard !client, f.site.certain, names.allSatisfy({ n in env[n].map { if case .slot = $0.k { return true } else { return false } } ?? true }), let markAt else {
                    throw error("The browser can't follow this condition when state changes: use a comparison, or `if let`", c.r.lowerBound)
                }
                _ = markAt
                parts.append(.ex(Ex(.bad(names: names), c.r)))
            }
        }
        let onlySwift = parts.contains { if case .ex(let e) = $0, case .bad = e.k { return true } else { return false } }
        if onlySwift || (isStatic && bindings.count > 0 && conds.count > 1) {
            guard isStatic, f.site.certain, let markAt else {
                throw error("The browser can't follow this condition when state changes: ask what reads state in an `if` of its own", s.r.lowerBound)
            }
            // The server notes in the branch that it came there
            let c = capture("if", key: "mark:\(s.r.lowerBound)")
            decision(c)
            edits.after.append((markAt, " __lyn.mark(\(c.id));", c.id))
            return (Test(.marked(c), env: f.env, site: f.site, phi: f.phi, isStatic: true), bindings)
        }
        return (Test(parts.count == 1 ? parts[0] : .all(parts), env: f.env, site: f.site, phi: f.phi, isStatic: isStatic && !client), bindings)
    }

    /// The names a condition binds, in the branch where it holds (from `at`).
    private func bind(_ bindings: [(String, Ex)], _ t: Test, at: Int, _ f: inout Flow) {
        for (n, e) in bindings {
            let type = infer(e, f.env).wrapped
            if t.isStatic && t.site.certain && reads(e, f.env).isStatic && !Reads.markup(e).any {
                declare(n, slot(n, type, at: at), &f.env)
            } else {
                declare(n, val(.ex(Ex(.force(e), e.r.lowerBound..<e.r.lowerBound), f.env, f.site), type), &f.env)
            }
        }
    }

    private func branch(_ s: Stmt, _ conds: [Cond], _ then: [Stmt], _ other: [Stmt]?, _ f: inout Flow) throws -> (Tree, Bool) {
        let (t, bindings) = try test(s, conds, f, markAt: s.inner)
        let holds = formula(t)
        var fa = f
        var fb = f
        fa.top = false
        fb.top = false
        if !t.isStatic { fa.site.certain = false; fb.site.certain = false }
        fa.phi = bdd.and(f.phi, holds)
        fb.phi = bdd.and(f.phi, bdd.not(holds))
        bind(bindings, t, at: s.inner, &fa)
        let (ta, aFalls) = try run(then[...], &fa)
        let (tb, bFalls) = try run((other ?? [])[...], &fb)
        func returnsIn(_ t: Tree) -> Bool { if case .falls = t.k { return false } else { return true } }
        let anyReturn = returnsIn(ta) || returnsIn(tb)
        // After it: what the server is sure to run, and the locals
        var certain = f.site.certain
        if t.isStatic {
            if aFalls && !fa.site.certain { certain = false }
            if bFalls && !fb.site.certain { certain = false }
        } else if anyReturn {
            certain = false
        }
        merge(s, t, fa, fb, aFalls, bFalls, certain, &f)
        f.phi = bdd.or(aFalls ? fa.phi : Bdd.no, bFalls ? fb.phi : Bdd.no)
        if f.site.certain && !certain { f.site.certain = false }
        if !anyReturn { return (Tree(.falls), true) }
        return (Tree(.cond(t, ta, tb)), aFalls || bFalls)
    }

    private func guarded(_ s: Stmt, _ conds: [Cond], _ body: [Stmt], _ f: inout Flow) throws -> (Tree, Bool) {
        let (t, bindings) = try test(s, conds, f, markAt: s.r.upperBound)
        let holds = formula(t)
        var fb = f
        fb.top = false
        if !t.isStatic { fb.site.certain = false }
        fb.phi = bdd.and(f.phi, bdd.not(holds))
        let (tb, _) = try run(body[...], &fb)
        f.phi = bdd.and(f.phi, holds)
        if !t.isStatic { f.site.certain = false }
        bind(bindings, t, at: s.r.upperBound, &f)
        return (Tree(.cond(t, Tree(.falls), tb)), true)
    }

    private func merge(_ s: Stmt, _ t: Test, _ a: Flow, _ b: Flow, _ aFalls: Bool, _ bFalls: Bool, _ certain: Bool, _ f: inout Flow) {
        // Names declared in a branch end with it; head() calls in one count for the page
        for flow in [a, b] {
            for (n, id) in flow.env.names where n.hasPrefix("$") && f.env.names[n] == nil {
                f.env.names[n] = id
                f.env.vals[id] = val(.unset, .string)
            }
        }
        for (name, id) in f.env.names {
            let va = a.env.vals[id] ?? val(.unset, .string)
            let vb = b.env.vals[id] ?? val(.unset, .string)
            if !aFalls && !bFalls { continue }
            if !aFalls { f.env.vals[id] = vb; continue }
            if !bFalls { f.env.vals[id] = va; continue }
            if va === vb { f.env.vals[id] = va; continue }
            func held(_ v: Val) -> Bool {
                if case .slot = v.k { return true }
                if case .ex(let e, _, _) = v.k, case .null = e.k { return true }
                return false
            }
            let type = va.type == .unknown ? vb.type : va.type
            if t.isStatic && certain && !client && !name.hasPrefix("$") && held(va) && held(vb) {
                f.env.vals[id] = slot(name, type, at: s.r.upperBound)
            } else {
                f.env.vals[id] = val(.cond(t, va, vb), type)
            }
        }
    }

    // MARK: Hooks

    private func hook(_ s: Stmt, _ kind: String, _ names: [String], _ type: Type?, _ args: [Arg], _ callee: Ex, _ value: Ex, _ f: inout Flow) throws {
        guard f.top else { throw error("Hooks (state/context/live) must be declared at the top level of component '\(fn.name)'", s.r.lowerBound) }
        guard f.site.certain else {
            throw error("\(kind)() comes after a return that depends on state, so the server may never come to it: move it above that `if`", s.r.lowerBound)
        }
        func add(_ name: String, _ kind: StateVar.Kind, _ t: Type, _ initial: Ex?) throws {
            if f.env.names[name] != nil {
                if fn.params.contains(where: { $0.name == name }) { throw error("State variable '\(name)' collides with component parameter", s.r.lowerBound) }
                throw error("Duplicate state variable '\(name)'", s.r.lowerBound)
            }
            let v = StateVar(name: name, kind: kind, type: t, initial: initial)
            states.append(v)
            declare(name, val(.state(v), t), &f.env)
            if let initial { stateInits.append((v, initial, f.env)) }
        }
        if kind == "call" { try callHook(s, names, args, value, &f); return }
        guard names.count == 1 else { throw error("\(kind)() gives one value: `var x = \(kind)(...)`", s.r.lowerBound) }
        let name = names[0]
        var tryWord = "try "
        var value = value
        if case .trying = value.k { tryWord = ""; value = value.bare }
        switch kind {
        case "state":
            guard args.count == 1 else { throw error("state() takes one argument, the first value", value.r.lowerBound) }
            let e = args[0].value
            let t = type ?? infer(e, f.env)
            try add(name, .state, t, e)
            edits.replaced.append((callee.r, "__lyn.state"))
            edits.after.append((e.r.lowerBound, "\(swiftLiteral(name)), \(swiftLiteral(t.kindCode ?? "")), ", nil))
        case "context":
            guard let first = args.first, case .string(let parts) = first.value.k, parts.count == 1, case .text(let key) = parts[0] else {
                throw error("context() key must be a string literal", s.r.lowerBound)
            }
            guard let c = key.first, c.isLetter || c == "_", key.allSatisfy({ $0.isLetter || $0.isNumber || "_.-".contains($0) }) else {
                throw error("Invalid context key '\(key)'", s.r.lowerBound)
            }
            guard args.count == 2 else { throw error("context() takes a key and the value to start with", value.r.lowerBound) }
            let t = type ?? infer(args[1].value, f.env)
            try add(name, .context(key), t, args[1].value)
            edits.replaced.append((callee.r, tryWord + "__lyn.context"))
            edits.after.append((first.value.r.lowerBound, "\(swiftLiteral(name)), \(swiftLiteral(t.kindCode ?? "")), ", nil))
        default:
            guard args.count == 1 || args.count == 2 else { throw error("live() requires at least 1 argument", value.r.lowerBound) }
            if client { throw error("<\(fn.name)> uses live(), so the browser can't render it: keep it out of markup that state changes", s.r.lowerBound) }
            let e = args.last!.value
            let t = type ?? infer(e, f.env)
            if args.contains(where: { reads($0.value, f.env).reactive }) { throw error("live() can't read state: the server loads it once, and the browser asks again with the same arguments", s.r.lowerBound) }
            try add(name, .live, t, nil)
            var code = "__lyn.live(\(swiftLiteral(name)), \(swiftLiteral(t.kindCode ?? "")), "
            if args.count == 2 { code += "channel: " + src[args[0].value.r] + ", " }
            if case .call(let g, let rpcArgs) = e.bare.k, case .id(let fnName) = g.k, let target = symbols.functions[fnName], !target.isComponent {
                called.insert(fnName)
                code += "rpc: \(swiftLiteral(fnName)), args: { [\(rpcArgs.map { "try LynJson.encode(\(src[$0.value.r]))" }.joined(separator: ", "))] }, "
            }
            edits.replaced.append((value.r.lowerBound..<e.r.lowerBound, tryWord + code + "{ try "))
            edits.replaced.append((e.r.upperBound..<value.r.upperBound, " })"))
        }
    }

    private func callHook(_ s: Stmt, _ names: [String], _ args: [Arg], _ value: Ex, _ f: inout Flow) throws {
        if client { throw error("<\(fn.name)> uses call(), so the browser can't render it: keep it out of markup that state changes", s.r.lowerBound) }
        guard names.count <= 6, let target = args.first, target.label == nil else {
            throw error("call() is `let (data, status, error, loading, run, progress) = call(url, ...)`", s.r.lowerBound)
        }
        let known: Set<String> = ["method", "lazy", "initial", "body", "headers", "credentials"]
        for a in args.dropFirst() where a.label == nil || !known.contains(a.label!) {
            throw error("call() doesn't take '\(a.label ?? "an argument without a name")': it takes \(known.sorted().joined(separator: ", "))", a.value.r.lowerBound)
        }
        func option(_ n: String) -> Ex? { args.dropFirst().first { $0.label == n }?.value }
        func text(_ e: Ex?) -> String? {
            guard let e, case .string(let p) = e.k, p.count == 1, case .text(let t) = p[0] else { return nil }
            return t
        }
        if let m = option("method"), text(m) == nil { throw error("call(method:) is a string literal", m.r.lowerBound) }
        let method = (text(option("method")) ?? "GET").uppercased()
        var lazy = method != "GET" && method != "HEAD"
        if let l = option("lazy") {
            guard case .bool(let b) = l.k else { throw error("call(lazy:) is true or false", l.r.lowerBound) }
            lazy = b
        }
        func nameAt(_ i: Int) -> String? { i < names.count && names[i] != "_" ? names[i] : nil }
        let initial = option("initial")
        let index = calls.count
        calls.append(CallBindingSpec(
            dataVar: nameAt(0), statusVar: nameAt(1), errorVar: nameAt(2), loadingVar: nameAt(3), runVar: nameAt(4), progressVar: nameAt(5),
            targetExpr: src[target.value.r], method: method, lazy: lazy, initialExpr: initial.map { src[$0.r] } ?? "nil"
        ))
        let before = f.env
        callExprs.append((target.value, before, f.site, args.dropFirst().compactMap { a in ["body", "headers", "credentials"].contains(a.label!) ? (a.label!, a.value) : nil }))
        let types: [(Int, Type, String)] = [(0, .value, initial.map { "LynJson.value(\(src[$0.r]))" } ?? "LynValue.null"), (1, .string, "\"idle\""), (2, .optional(.string), "Optional<String>.none"), (3, .bool, "false"), (5, .int, "0")]
        var parts = [String](repeating: "()", count: names.count)
        for (i, t, v) in types where i < names.count {
            if let n = nameAt(i) {
                if f.env.names[n] != nil { throw error("Duplicate state variable '\(n)'", s.r.lowerBound) }
                let sv = StateVar(name: n, kind: .call, type: t, initial: nil)
                states.append(sv)
                declare(n, val(.state(sv), t), &f.env)
                parts[i] = "__lyn.state(\(swiftLiteral(n)), \(swiftLiteral(t.kindCode ?? "")), \(v))"
            } else { parts[i] = v }
        }
        if let run = nameAt(4) { declare(run, val(.runner(index), .unknown), &f.env) }
        edits.replaced.append((value.r, names.count == 1 ? parts[0] : "(\(parts.joined(separator: ", ")))"))
    }

    /// Functions written in the component that only handlers call, also through each other: the server has no use for them.
    private func dropUnusedFunctions(_ stmts: [Stmt]) {
        var unused: [String: Stmt] = [:]
        for s in stmts { if case .function(let name, _, _, _) = s.k { unused[name] = s } }
        var look = stmts.filter { s in !unused.values.contains { $0 === s } }
        while let s = look.popLast() {
            Reads.visit([s], bound: [], handlers: false) { n, _ in
                if let f = unused.removeValue(forKey: n) { look.append(f) }
            }
        }
        for s in unused.values { edits.blanks.append(s.r) }
    }

    // MARK: Formulas

    func atom(_ key: String, _ c: Capture? = nil) -> Bdd.F {
        // (a statement that waits for the server: state can change between two conditions in it)
        if key.hasSuffix("@-1") { return atom("\(key)#\(newEpoch())") }
        if let v = atomIds[key] { return bdd.variable(v) }
        atoms.append(c)
        atomIds[key] = atoms.count - 1
        return bdd.variable(atoms.count - 1)
    }

    func decision(_ c: Capture) {
        guard c.variable == nil else { return }
        c.isDecision = true
        _ = atom("d\(c.id)", c)
        c.variable = atomIds["d\(c.id)"]
    }

    func formula(_ t: Test) -> Bdd.F { formula(t.part, Cx(env: t.env, phi: t.phi, site: t.site)) }

    func formula(_ p: Test.Part, _ cx: Cx) -> Bdd.F {
        switch p {
        case .marked(let c): return bdd.variable(c.variable!)
        case .ex(let e): return formula(e, cx)
        case .some(let e):
            if reads(e, cx.env).isStatic, !client { return bdd.variable(staticBool(e, cx, notNil: true).variable!) }
            return atom("nil?\(canon(e, cx.env))@\(cx.epoch)")
        case .all(let parts):
            var out = Bdd.yes
            var c = cx
            for x in parts {
                let f = formula(x, c)
                if !partIsStatic(x, c) { c.site.certain = false }
                out = bdd.and(out, f)
                c.phi = bdd.and(c.phi, f)
            }
            return out
        }
    }
    func partIsStatic(_ p: Test.Part, _ cx: Cx) -> Bool {
        switch p {
        case .marked: return true
        case .ex(let e), .some(let e): return reads(e, cx.env).isStatic && !client
        case .all(let ps): return ps.allSatisfy { partIsStatic($0, cx) }
        }
    }

    /// What must be answered for e to be true.
    func formula(_ e: Ex, _ cx: Cx) -> Bdd.F {
        switch e.k {
        case .bool(let b): return b ? Bdd.yes : Bdd.no
        case .paren(let x): return formula(x, cx)
        case .unary("!", let x): return bdd.not(formula(x, cx))
        default: break
        }
        if !client && reads(e, cx.env).isStatic { return bdd.variable(staticBool(e, cx).variable!) }
        switch e.k {
        case .binary("&&", let a, let b):
            let fa = formula(a, cx)
            return bdd.and(fa, formula(b, after(a, fa, cx)))
        case .binary("||", let a, let b):
            let fa = formula(a, cx)
            return bdd.or(fa, formula(b, after(a, bdd.not(fa), cx)))
        case .ternary(let c, let a, let b):
            let fc = formula(c, cx)
            let fa = formula(a, after(c, fc, cx))
            let fb = formula(b, after(c, bdd.not(fc), cx))
            return bdd.ite(fc, fa, fb)
        case .binary("==", let a, let b), .binary("!=", let a, let b):
            var same: Bdd.F
            if infer(a, cx.env) == .bool && infer(b, cx.env) == .bool {
                let (fa, fb) = (formula(a, cx), formula(b, cx))
                same = bdd.ite(fa, fb, bdd.not(fb))
            } else {
                let (x, y) = (canon(a, cx.env), canon(b, cx.env))
                same = atom("\(min(x, y))==\(max(x, y))@\(cx.epoch)")
            }
            if case .binary("!=", _, _) = e.k { same = bdd.not(same) }
            return same
        case .binary(let op, let a, let b) where ["<", ">", "<=", ">="].contains(op):
            // `a <= b` is `!(b < a)`, but not for Doubles, where both can be false
            let (x, y) = (canon(a, cx.env), canon(b, cx.env))
            let ordered = [Type.int, .string].contains(infer(a, cx.env)) && [Type.int, .string].contains(infer(b, cx.env))
            switch op {
            case "<": return atom("\(x)<\(y)@\(cx.epoch)")
            case ">": return atom("\(y)<\(x)@\(cx.epoch)")
            case "<=": return ordered ? bdd.not(atom("\(y)<\(x)@\(cx.epoch)")) : atom("\(x)<=\(y)@\(cx.epoch)")
            default: return ordered ? bdd.not(atom("\(x)<\(y)@\(cx.epoch)")) : atom("\(y)<=\(x)@\(cx.epoch)")
            }
        case .id(let n):
            if let v = cx.env[n] { return formula(v, cx) }
        default: break
        }
        return atom("\(canon(e, cx.env))@\(cx.epoch)")
    }

    func formula(_ v: Val, _ cx: Cx) -> Bdd.F {
        switch v.k {
        case .ex(let e, let env, let site):
            return formula(e, Cx(env: env, phi: cx.phi, site: site, handler: false, epoch: cx.epoch))
        case .cond(let t, let a, let b):
            let ft = formula(t.part, Cx(env: t.env, phi: cx.phi, site: t.site, handler: false, epoch: cx.epoch))
            return bdd.ite(ft, formula(a, cx), formula(b, cx))
        case .state(let s): return atom("s:\(s.name)@\(cx.epoch)")
        case .slot(let s): return bdd.variable(slotCapture(s, decision: true).variable!)
        case .unset, .null: return Bdd.no
        default: return atom("v\(v.id)@\(cx.epoch)")
        }
    }

    /// cx for code that runs when `answer` was true: after a condition on state, the server may not come there.
    func after(_ c: Ex, _ answer: Bdd.F, _ cx: Cx) -> Cx {
        var out = cx
        out.phi = bdd.and(cx.phi, answer)
        if !reads(c, cx.env).isStatic { out.site.certain = false }
        return out
    }

    /// An expression in a form where two that ask the same are the same.
    func canon(_ e: Ex, _ env: Locals) -> String {
        func c(_ x: Ex) -> String { canon(x, env) }
        func args(_ a: [Arg]) -> String { a.map { ($0.label.map { $0 + ":" } ?? "") + c($0.value) }.joined(separator: ",") }
        switch e.k {
        case .int(let s), .double(let s): return s
        case .bool(let b): return "\(b)"
        case .null: return "nil"
        case .string(let ps): return "\"" + ps.map { if case .code(let x) = $0 { return "\\(" + c(x) + ")" } else if case .text(let t) = $0 { return js(t) } else { return "" } }.joined() + "\""
        case .id(let n):
            guard let v = env[n] else { return n }
            if case .state(let s) = v.k { return "s:\(s.name)" }
            return "v\(v.id)"
        case .member(let b, let n, let o): return c(b) + (o ? "?." : ".") + n
        case .call(let f, let a): return c(f) + "(" + args(a) + ")"
        case .index(let b, let a, let o): return c(b) + (o ? "?" : "") + "[" + args(a) + "]"
        case .unary(let op, let x): return op + c(x)
        case .binary(let op, let a, let b): return "(" + c(a) + op + c(b) + ")"
        case .ternary(let a, let b, let d): return "(" + c(a) + "?" + c(b) + ":" + c(d) + ")"
        case .array(let xs): return "[" + xs.map(c).joined(separator: ",") + "]"
        case .force(let x): return c(x) + "!"
        case .paren(let x): return c(x)
        case .trying(_, let x): return c(x)
        case .dot(let n): return "." + n
        default: return "@\(src.file):\(e.r.lowerBound):\(e.r.upperBound)" // only the same as itself
        }
    }

    // MARK: What the server sends

    func capture(_ hint: String, key: String) -> Capture {
        if let c = captureKeys[key] { return c }
        var name = hint.isEmpty ? "c" : hint
        var n = 2
        while usedKeys.contains(name) { name = "\(hint)_\(n)"; n += 1 }
        usedKeys.insert(name)
        let c = Capture(id: captures.count, key: name)
        captures.append(c)
        captureKeys[key] = c
        return c
    }

    func slotCapture(_ s: Slot, decision isDecision: Bool = false) -> Capture {
        if s.capture == nil {
            let c = capture(s.name, key: "slot\(s.order)")
            s.capture = c
            c.source = .name(s.name)
            
            let hold = "__lyn.hold(\(c.id), \(swiftLiteral(s.type.kindCode ?? "")), \(s.name))"
            edits.after.append((s.at, s.at > 0 && src.chars[s.at - 1] == "{" ? " \(hold);" : "; \(hold)", c.id))
        }
        if isDecision { decision(s.capture!) }
        return s.capture!
    }

    /// The answer of a condition only the server's values are in.
    func staticBool(_ e: Ex, _ cx: Cx, notNil: Bool = false) -> Capture {
        if !notNil, case .id(let n) = e.bare.k, let v = cx.env[n], case .slot(let s) = v.k { return slotCapture(s, decision: true) }
        let c = held(e, cx, kind: "bool", notNil: notNil, hint: "if")
        decision(c)
        return c
    }

    /// The capture for a static expression, evaluated where the server comes to it, or ahead of the code that state
    /// decides about.
    func held(_ e: Ex, _ cx: Cx, kind: String, notNil: Bool = false, show: Bool = false, hint: String) -> Capture {
        let total = isTotal(e)
        let flavor = notNil ? "?" : show ? "$" : ""
        let key = total ? "\(flavor)\(canon(e, cx.env))" : "\(flavor)@\(e.r)"
        let c = capture(hint, key: key)
        c.source = notNil ? .some(e) : show ? .show(e) : .ex(e)
        guard dry == 0 else { return c }
        let method = notNil ? "some" : show ? "show" : "hold"
        // A slice or a Substring, as the Array or the String it is a part of, which JSON has
        var (before, behind) = ("", "")
        if method == "hold", case .call(let f, _) = e.bare.k, case .member(_, let m, _) = f.k, ["prefix", "suffix", "dropFirst", "dropLast", "reversed", "split"].contains(m) {
            switch infer(e, cx.env) {
            case .string: (before, behind) = ("String(", ")")
            case .array(let t): (before, behind) = t == .string ? ("(", ").map { String($0) }") : ("Array(", ")")
            default: break
            }
        }
        let kindArg = notNil || show ? "" : "\(swiftLiteral(kind)), "
        if cx.site.certain && !cx.handler {
            let mark = "\(method)\(c.id):\(e.r)"
            if hoisted.insert(mark).inserted { edits.wraps.append((e.r, "__lyn.\(method)(\(c.id), \(kindArg)\(before)", "\(behind))", c.id)) }
        } else if total {
            if hoisted.insert("\(method)\(c.id)@\(cx.site.anchor)").inserted {
                edits.hoists.append((cx.site.anchor, "_ = __lyn.\(method)(\(c.id), \(kindArg)\(before)\(src[e.r])\(behind))", src.line(e.r.lowerBound), c.id))
            }
        } else if c.problem == nil {
            c.problem = error("The server has to know this before state decides whether it comes here, and it can fail or do more than compute a value. Compute it in a `let` above the first `if` or markup that reads state: \(src[e.r].prefix(60))", e.r.lowerBound)
        }
        return c
    }

    func need(_ c: Capture, _ phi: Bdd.F) throws {
        guard dry == 0 else { return }
        if let p = c.problem { throw p }
        c.need = bdd.or(c.need, phi)
    }

    // MARK: Bindings

    private func bindRoot(_ ex: Ex, _ cx: Cx) throws {
        let e = ex.bare
        if case .jsx(let j) = e.k {
            edits.islands.insert(j.r.lowerBound)
            try bind(j, cx)
        } else if case .null = e.k {
        } else if reads(e, cx.env).reactive {
            let n = blockJs.count
            blockJs.append((n, try child(e, cx)))
            edits.wraps.append((ex.r, "__lyn.block(\(n), ", ")", nil))
        }
    }

    var elementCount = 0

    func bind(_ j: Jsx, _ outer: Cx) throws {
        var cx = outer
        if let p = j.attrs.first(where: { $0.name == "permission" }) {
            let key: Ex
            switch p.value {
            case .text(let s): key = Ex(.string([.text(s)]), p.offset..<p.offset)
            case .code(let e): key = e
            default: throw error("permission={...} is a permission's name", p.offset)
            }
            if reads(key, cx.env).reactive { throw error("permission={...} can't read state: use {isAllowed(key) ? ... : nil}", p.offset) }
            cx.phi = bdd.and(cx.phi, bdd.variable(try permission(p, cx).variable!))
        }
        if j.isComponent {
            for c in guards(j, cx) { cx.phi = bdd.and(cx.phi, bdd.variable(c.variable!)) }
            for a in j.attrs where a.name != "permission" && a.name != "key" {
                if case .handler = a.value { throw error("<\(j.tag)> can't take an event handler (\(a.name)): components get values. Put the handler on an element, or share state with context()", a.offset) }
            }
            for k in j.kids {
                switch k {
                case .text: break
                case .element(let x):
                    let before = (events.count, textJs.count, attrJs.count, blockJs.count)
                    try bind(x, cx)
                    if before != (events.count, textJs.count, attrJs.count, blockJs.count) { markedChildren.append((j.tag, x.r.lowerBound)) }
                case .code(let e):
                    if try bindCode(e, cx) { markedChildren.append((j.tag, e.r.lowerBound)) }
                }
            }
            return
        }
        var index: Int?
        func number() -> Int {
            if let i = index { return i }
            index = elementCount
            elementCount += 1
            edits.elements[j.r.lowerBound] = index
            return index!
        }
        for a in j.attrs {
            switch a.value {
            case .handler(let h):
                let el = number()
                var ev = String(a.name.dropFirst(2)).lowercased()
                if ev == "doubleclick" { ev = "dblclick" }
                events.append((el, ev, try handler(h, cx)))
            case .code(let e) where a.name != "permission" && a.name != "key":
                if reads(e, cx.env).reactive { attrJs.append((number(), Html.normalizeAttrName(a.name), try attribute(e, cx, a))) }
            default: break
            }
        }
        for k in j.kids {
            switch k {
            case .text: break
            case .element(let x):
                if x.isComponent && componentIsReactive(x, cx) {
                    let n = blockJs.count
                    blockJs.append((n, try node(x, cx)))
                    edits.blocks[x.r.lowerBound] = n
                } else { try bind(x, cx) }
            case .code(let e): _ = try bindCode(e, cx)
            }
        }
    }

    private func componentIsReactive(_ j: Jsx, _ cx: Cx) -> Bool {
        j.attrs.contains { if case .code(let e) = $0.value { return reads(e, cx.env).reactive } else { return false } }
    }

    private func bindCode(_ e: Ex, _ cx: Cx) throws -> Bool {
        guard reads(e, cx.env).reactive else {
            Reads.visit(e, bound: [], handlers: false) { n, _ in if let v = cx.env[n] { self.shown[v.id] = (n, e.r.lowerBound) } }
            return false
        }
        if isMarkup(e, cx.env) {
            let n = blockJs.count
            blockJs.append((n, "")) // (its number comes before those inside it)
            blockJs[n].1 = try child(e, cx)
            edits.blocks[e.r.lowerBound] = n
        } else {
            let n = textJs.count
            textJs.append((n, try text(e, cx)))
            edits.texts[e.r.lowerBound] = n
        }
        return true
    }

    func isMarkup(_ e: Ex, _ env: Locals) -> Bool {
        if Reads.markup(e).any { return true }
        func node(_ t: Type) -> Bool {
            switch t {
            case .node: return true
            case .optional(let x), .array(let x): return node(x)
            default: return false
            }
        }
        var found = node(infer(e, env))
        Reads.visit(e, bound: [], handlers: false) { n, _ in if let v = env[n], node(v.type), v.type != .unknown { found = true } }
        return found
    }

    /// What a component's own guards (@Permission, @Auth) say: its tag's children and values are for those it lets in.
    func guards(_ j: Jsx, _ cx: Cx) -> [Capture] {
        guard let d = symbols.functions[j.tag], d.isComponent, let a = ((try? Directives(d)) ?? nil)?.attributes else { return [] }
        var out: [Capture] = []
        for p in a.permissions where p.enforce {
            out.append(asked("allowed:\(js(p.key))", "Permissions.allowed(\(swiftLiteral(p.key)))", .permission(Ex(.string([.text(p.key)]), j.r.lowerBound..<j.r.lowerBound)), j.r.lowerBound, cx))
        }
        if a.authRequired {
            let code = a.authAbility.map { "Auth.can(\(swiftLiteral($0)))" } ?? "Auth.check()"
            out.append(asked("auth:\(a.authAbility ?? "")", code, .auth(a.authAbility), j.r.lowerBound, cx))
        }
        return out
    }

    /// A question about the visitor, which the server answers before the return.
    private func asked(_ key: String, _ code: String, _ source: Capture.Source, _ offset: Int, _ cx: Cx) -> Capture {
        let c = capture("if", key: key)
        decision(c)
        c.source = source
        if dry == 0, hoisted.insert("\(key)\(c.id)@\(cx.site.anchor)").inserted {
            edits.hoists.append((cx.site.anchor, "_ = __lyn.hold(\(c.id), \"bool\", \(code))", src.line(offset), c.id))
        }
        return c
    }

    func permission(_ p: Jsx.Attr, _ cx: Cx) throws -> Capture {
        let code: String
        let key: String
        switch p.value {
        case .text(let s): code = swiftLiteral(s); key = js(s)
        case .code(let e): code = src[e.r]; key = canon(e, cx.env)
        default: throw error("permission={...} is a permission's name", p.offset)
        }
        var asks = Ex(.string([.text("")]), p.offset..<p.offset)
        if case .code(let e) = p.value { asks = e } else if case .text(let s) = p.value { asks = Ex(.string([.text(s)]), p.offset..<p.offset) }
        return asked("allowed:\(key)", "Permissions.allowed(\(code))", .permission(asks), p.offset, cx)
    }

    private func bindPage(_ tree: Tree) throws {
        // Page.title(): the last one on the way to the return that applies
        let leaves = leaves(tree)
        for (name, kind) in [("$title", "title")] + headSlots.map({ ($0.name, $0.kind) }) {
            func value(_ l: Leaf) -> Val? { l.env[name] }
            let set = leaves.compactMap(value).filter { if case .unset = $0.k { return false } else { return true } }
            if set.isEmpty { continue }
            let ids = Set(leaves.map { value($0)?.id ?? 0 })
            let depends = isReactiveTree(tree) && ids.count > 1
            guard depends || set.contains(where: isReactive) else { continue }
            let code = try pageCode(tree, name)
            pageJs.append((kind, code))
        }
    }

    private func pageCode(_ t: Tree, _ name: String) throws -> String {
        try walk(t, "page" + name) { l in
            guard let v = l.env[name] else { return "null" }
            if case .unset = v.k { return "null" }
            let cx = Cx(env: l.env, phi: l.phi, site: l.site)
            return try self.valueText(v, cx, self.fn.start)
        }
    }

    func treeJs(_ t: Tree) throws -> String {
        try walk(t, "root") { l in
            guard let e = l.ex, !l.halts else { return "null" }
            return try self.child(e, Cx(env: l.env, phi: l.phi, site: l.site))
        }
    }

    /// The tree as `c ? a : b`; a part that several branches lead to is a function of its own.
    private func walk(_ t: Tree, _ what: String, _ leaf: (Leaf) throws -> String) throws -> String {
        var uses: [ObjectIdentifier: Int] = [:]
        func count(_ t: Tree) {
            uses[ObjectIdentifier(t), default: 0] += 1
            if uses[ObjectIdentifier(t)] == 1, case .cond(_, let a, let b) = t.k { count(a); count(b) }
        }
        count(t)
        var names: [ObjectIdentifier: String] = [:]
        func go(_ t: Tree) throws -> String {
            if let n = names[ObjectIdentifier(t)] { return "\(n)(s,p)" }
            let code: String
            switch t.k {
            case .falls: return "null"
            case .leaf(let l): code = try leaf(l)
            case .cond(let c, let a, let b): code = "(\(try test(c, Cx(env: c.env, phi: c.phi, site: c.site)))?\(try go(a)):\(try go(b)))"
            }
            if uses[ObjectIdentifier(t)]! > 1 {
                let n = define(code)
                names[ObjectIdentifier(t)] = n
                return "\(n)(s,p)"
            }
            return code
        }
        return try go(t)
    }

    /// at: the place in the source that the code computes, for the source map.
    func define(_ code: String, at: Int? = nil) -> String {
        let n = "$\(definitions.count)"
        let value = code.hasPrefix("{") ? "(\(code))" : code
        definitions.append((n, "(s,p)=>\(at.map { mark($0) + value + SourceMap.line } ?? value)"))
        return n
    }

    var callJs: [String] = []
    private func bindCalls() throws {
        for (c, x) in zip(calls, callExprs) {
            var vars: [String] = []
            for (slot, v) in [("data", c.dataVar), ("status", c.statusVar), ("error", c.errorVar), ("loading", c.loadingVar), ("progress", c.progressVar)] {
                if let v { vars.append("\(slot):\(js(v))") }
            }
            let cx = Cx(env: x.env, phi: Bdd.yes, site: Site(certain: false, anchor: x.site.anchor), handler: true, epoch: newEpoch())
            var parts = ["vars:{\(vars.joined(separator: ","))}", "lazy:\(c.lazy)"]
            if case .call(let f, _) = x.url.bare.k, case .id(let name) = f.k, let d = symbols.functions[name], !d.isComponent {
                // A function of the app, called as from a handler
                if let o = x.options.first { throw error("call(\(name)(...)) calls a server function, which has no \(o.0)", o.1.r.lowerBound) }
                parts.append("fn:async(s,p)=>\(try code(x.url, cx).js)")
                callJs.append("{\(parts.joined(separator: ","))}")
                awaits = false
                continue
            }
            parts += ["url:(s,p)=>(\(try text(x.url, cx)))", "method:(s,p)=>\(js(c.method))"]
            for (n, e) in x.options { parts.append("\(n):(s,p)=>(\(try code(e, cx).js))") }
            if awaits { throw error("call()'s URL and options can't come from a server function: compute them in a `let` that reads no state, or call the function itself: call(load(...))", x.url.r.lowerBound) }
            callJs.append("{\(parts.joined(separator: ","))}")
        }
    }

    func newEpoch() -> Int { nextEpoch += 1; return nextEpoch }

    /// Which captures and state go out, and the checks that need all of the component.
    private func finish() throws {
        isInteractive = !(events.isEmpty && textJs.isEmpty && attrJs.isEmpty && blockJs.isEmpty && pageJs.isEmpty && calls.isEmpty)
            || states.contains { if case .live = $0.kind { return $0.need != Bdd.no } else { return false } }
        if bdd.overflow { throw error("<\(fn.name)> has more conditions than the compiler can follow: split it into smaller components", fn.start) }
        for (id, at) in shown where valNames[id] != nil && exWithComponent(id) {
            throw error("'\(at.name)' has a component in it, and is shown both here and in markup that state changes: give each its own", at.offset)
        }
        for c in captures where c.need != Bdd.no { c.need = decided(c.need) }
        // A context is the page's, shared by every component that names it: one that reads it always gets its value
        for s in states { if case .context = s.kind, s.need != Bdd.no { s.need = Bdd.yes } else { s.need = decided(s.need) } }
        for (u, f) in uses { uses[u] = decided(f) }
        for c in captures { c.whole = decided(c.whole) }
        for s in states { s.whole = decided(s.whole) }
        for f in captures.flatMap { [$0.need, $0.whole] } + states.flatMap { [$0.need, $0.whole] } + uses.values {
            for way in bdd.ways(f) { for (v, _) in way { wanted.insert(atoms[v]!.id) } }
        }
        wanted.formUnion(captures.filter { $0.need != Bdd.no }.map(\.id))
        // A condition the server can't answer in time matters when what is sent depends on it
        for f in captures.flatMap { [$0.need, $0.whole] } + states.flatMap { [$0.need, $0.whole] } + uses.values {
            for way in bdd.ways(f) { for (v, _) in way { if let p = atoms[v]?.problem { throw p } } }
        }
    }

    private func exWithComponent(_ id: Int) -> Bool {
        guard let v = browserVals[id], case .ex(let e, _, _) = v.k else { return false }
        var found = false
        Reads.eachJsx(e) { if $0.isComponent { found = true } }
        return found
    }
    /// The locals the browser computes, and where their markup is: components there are part of what it builds
    var browserVals: [Int: Val] = [:]
    func isBrowserMarkup(at offset: Int) -> Bool {
        browserVals.values.contains { if case .ex(let e, _, _) = $0.k { return e.r.contains(offset) } else { return false } }
    }

    /// The captures whose values the server needs to keep
    var wanted: Set<Int> = []

    func decided(_ f: Bdd.F) -> Bdd.F { bdd.exists(f) { self.atoms[$0] == nil } }

    /// A formula as Swift: the ways it is true, each the answers it needs (id, or -id - 1 for no).
    func literal(_ f: Bdd.F) -> String {
        "[" + bdd.ways(f).map { "[" + $0.map { v, yes in "\(yes ? atoms[v]!.id : -atoms[v]!.id - 1)" }.joined(separator: ", ") + "]" }.joined(separator: ", ") + "]"
    }
}

extension Stmt {
    /// The expression that is the statement.
    var kEx: Ex? { if case .expr(let e) = k { return e } else { return nil } }
}

func js(_ s: String) -> String { LynValue.string(s).toJSONString() }

func swiftLiteral(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
        switch u {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        case _ where u.value < 0x20 || u.value == 0x7F || u.value == 0x2028 || u.value == 0x2029: out += "\\u{\(String(u.value, radix: 16))}"
        default: out.unicodeScalars.append(u)
        }
    }
    return out + "\""
}
