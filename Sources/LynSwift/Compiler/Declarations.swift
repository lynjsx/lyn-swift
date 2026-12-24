import Foundation

/// The type of a value, as far as code for the browser needs it: `7 / 2` is 3 for Ints, and a Double 5 shows as 5.0.
indirect enum Type: Equatable, Hashable, Sendable {
    case int, double, string, bool, node, value, void, null
    case optional(Type), array(Type), dict(Type, Type)
    case named(String)
    case event, target
    case unknown

    static func parse(_ text: String) -> Type {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["any ", "some ", "LynSwift.", "Swift."] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        if t.hasSuffix("?") { return .optional(parse(String(t.dropLast()))) }
        if t.hasPrefix("Optional<") && t.hasSuffix(">") { return .optional(parse(String(t.dropFirst(9).dropLast()))) }
        if t.hasPrefix("Array<") && t.hasSuffix(">") { return .array(parse(String(t.dropFirst(6).dropLast()))) }
        if t.hasPrefix("[") && t.hasSuffix("]") {
            let inner = t.dropFirst().dropLast()
            var depth = 0
            for (i, c) in zip(inner.indices, inner) {
                if "[(<".contains(c) { depth += 1 } else if "])>".contains(c) { depth -= 1 }
                if c == ":" && depth == 0 { return .dict(parse(String(inner[..<i])), parse(String(inner[inner.index(after: i)...]))) }
            }
            return .array(parse(String(inner)))
        }
        switch t {
        case "Int", "Int64", "Int32", "Int16", "Int8", "UInt", "UInt8", "UInt16", "UInt32", "UInt64": return .int
        case "Double", "CGFloat": return .double
        case "String", "Substring": return .string
        case "Bool": return .bool
        case "LynNode": return .node
        case "LynValue": return .value
        case "Void", "()": return .void
        default: return t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." } ? .named(t) : .unknown
        }
    }

    var name: String {
        switch self {
        case .int: return "Int"
        case .double: return "Double"
        case .string: return "String"
        case .bool: return "Bool"
        case .node: return "LynNode"
        case .value: return "LynValue"
        case .void: return "Void"
        case .null: return "nil"
        case .optional(let t): return "\(t.name)?"
        case .array(let t): return "[\(t.name)]"
        case .dict(let k, let v): return "[\(k.name): \(v.name)]"
        case .named(let n): return n
        case .event: return "the event"
        case .target: return "the event's target"
        case .unknown: return "unknown"
        }
    }

    var wrapped: Type { if case .optional(let t) = self { return t } else { return self } }
    var isOptional: Bool { if case .optional = self { return true } else { return self == .null } }
    var isNumber: Bool { self == .int || self == .double }
    /// Known all the way down.
    var isKnown: Bool {
        switch self {
        case .unknown: return false
        case .optional(let t), .array(let t): return t.isKnown
        case .dict(let k, let v): return k.isKnown && v.isKnown
        default: return true
        }
    }
    /// What the server checks this type against when it sends a value (see LynKind): nothing for what isn't a scalar.
    var kindCode: String? {
        switch self {
        case .int: return "int"
        case .double: return "double"
        case .string: return "string"
        case .bool: return "bool"
        default: return nil
        }
    }
}

struct ParamDecl {
    let label: String? // nil for `_`
    let name: String
    let typeText: String
    let type: Type
    let defaultText: String?
    let offset: Int
    let typeOffset: Int
}

struct FuncDecl {
    let name: String
    let params: [ParamDecl]
    let returnText: String
    let returns: Type
    let throwsErrors: Bool
    let isPrivate: Bool
    let isGeneric: Bool
    let src: Src
    let line: Int
    /// Positions in the file: the `func` keyword, `(`, where `throws` goes, the body without its braces
    let start: Int
    let paren: Int
    let afterParams: Int
    let body: Range<Int>
    /// Its directives' text (`@Route("/")`), and their places, which swiftc must not see
    let directives: [(text: String, offset: Int)]
    var isComponent: Bool { name.first.map { $0.isUppercase } ?? false }
    var rpcParams: [RpcParamSpec] {
        params.map { p in
            let t: RpcParamType
            switch p.type.wrapped {
            case .int: t = .int
            case .double: t = .double
            case .string: t = .string
            case .bool: t = .bool
            case .array: t = .array
            case .dict: t = .object
            default: t = .any
            }
            return RpcParamSpec(p.name, type: t, optional: p.defaultText != nil || p.type.isOptional, defaultValue: p.defaultText.flatMap(FileScan.literal))
        }
    }
}

struct TypeDecl {
    let name: String
    let fields: [(name: String, type: Type)]
    /// Whether it says itself how it is written as JSON: then the names there aren't its properties'
    var codesItself = false
    func field(_ n: String) -> Type? { fields.first { $0.name == n }?.type }
}

/// What the files of a project declare: the names code in one file can use from another.
struct Symbols {
    var functions: [String: FuncDecl] = [:]
    var types: [String: TypeDecl] = [:]
    var globals: [String: Type] = [:]
    /// What the functions of the project's .swift files return
    var swiftFunctions: [String: Type] = [:]
    /// Whether every file of the project is here: then a component nobody declares is an error
    var complete = false

    mutating func add(_ scan: FileScan) {
        for f in scan.functions where functions[f.name] == nil { functions[f.name] = f }
        for t in scan.types { types[t.name] = t }
        for (n, t) in scan.globals { globals[n] = t }
    }

    /// Whether a component has live values, or one that its markup names, or one of theirs. (By the text of the code: a page
    /// that takes a number it doesn't need loses nothing.)
    func hasLive(_ fn: FuncDecl) -> Bool {
        var seen: Set<String> = [fn.name], next = [fn]
        while let f = next.popLast() {
            let text = f.src[f.body]
            if text.contains(/\blive\s*\(/) { return true }
            for m in text.matches(of: /<([A-Z]\w*)/) where seen.insert(String(m.1)).inserted { if let g = functions[String(m.1)] { next.append(g) } }
        }
        return false
    }
}

/// The declarations at the top of a `.lyns` file.
struct FileScan {
    let src: Src
    var functions: [FuncDecl] = []
    var types: [TypeDecl] = []
    var globals: [String: Type] = [:]
    /// Directives in front of something they can't be on
    static let directiveNames: Set<String> = ["@Route", "@Auth", "@Permission", "@RateLimit", "@Middleware", "@Service", "@Admin"]

    static func literal(_ text: String) -> LynValue? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s == "nil" { return .null }
        if s == "true" || s == "false" { return .bool(s == "true") }
        if let i = Int64(s) { return .int(i) }
        if let d = Double(s) { return .double(d) }
        if s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") && !s.dropFirst().dropLast().contains(where: { $0 == "\"" || $0 == "\\" }) {
            return .string(String(s.dropFirst().dropLast()))
        }
        if s == "[]" { return .array([]) }
        if s == "[:]" { return .object([:]) }
        return nil
    }

    init(_ src: Src) throws {
        self.src = src
        let toks = try Lexer.tokens(src, 0..<src.chars.count)
        func match(_ open: Int) -> Int? {
            var depth = 0
            for k in open..<toks.count where toks[k].kind == .punct {
                if "([{".contains(toks[k].text) { depth += 1 }
                if ")]}".contains(toks[k].text) { depth -= 1; if depth == 0 { return k } }
            }
            return nil
        }
        var i = 0
        var gap = 0 // where the text since the last declaration starts
        var directives: [(text: String, offset: Int)] = []
        var isPrivate = false
        while toks[i].kind != .end {
            let t = toks[i]
            if t.kind == .ident && t.text.hasPrefix("@") {
                var end = i
                if toks[i + 1].text == "(" && !toks[i + 1].newline {
                    guard let close = match(i + 1) else { throw src.error("Unclosed '(' after \(t.text)", t.range.lowerBound) }
                    end = close
                }
                if Self.directiveNames.contains(t.text) {
                    directives.append((src[t.range.lowerBound..<toks[end].range.upperBound], t.range.lowerBound))
                }
                i = end + 1
                continue
            }
            if t.kind == .ident && ["public", "internal", "open", "static", "final", "nonisolated", "indirect"].contains(t.text) { i += 1; continue }
            if t.kind == .ident && (t.text == "private" || t.text == "fileprivate") { isPrivate = true; i += 1; continue }
            if t.kind == .ident && t.text == "func" {
                // `//lyn:route GET /x` lines in front of it
                var pos = gap
                for line in src[gap..<t.range.lowerBound].split(separator: "\n", omittingEmptySubsequences: false) {
                    let s = line.trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix("//lyn:") { directives.append((s, pos)) }
                    pos += line.count + 1
                }
                let (f, end) = try Self.function(src, toks, i, match, directives, isPrivate)
                functions.append(f)
                directives = []
                isPrivate = false
                i = end + 1
                gap = toks[end].range.upperBound
                continue
            }
            if let d = directives.first { throw src.error("\(d.text.prefix { $0 != "(" }) goes in front of a function", d.offset) }
            if t.kind == .ident, ["struct", "class", "enum", "extension", "actor", "protocol"].contains(t.text), toks[i + 1].kind == .ident {
                let name = toks[i + 1].text
                var j = i + 2
                while toks[j].kind != .end && toks[j].text != "{" { j += 1 }
                guard let close = match(j) else { throw src.error("Unclosed '{' after \(t.text) \(name)", t.range.lowerBound) }
                if t.text == "struct" {
                    let own = toks[j..<close].contains { $0.kind == .ident && ["CodingKeys", "encode"].contains($0.text) }
                    types.append(TypeDecl(name: name, fields: Self.fields(src, toks, j + 1, close), codesItself: own))
                }
                i = close + 1
                gap = toks[close].range.upperBound
                isPrivate = false
                continue
            }
            if t.kind == .ident, t.text == "let" || t.text == "var", toks[i + 1].kind == .ident {
                let name = toks[i + 1].text
                var type = Type.unknown
                if toks[i + 2].text == ":" { type = .parse(Self.typeText(src, toks, i + 3).0) }
                else if toks[i + 2].text == "=" { type = Self.valueType(src, toks, i + 3) }
                globals[name] = type
            }
            isPrivate = false
            if t.kind == .punct && "([{".contains(t.text), let close = match(i) { i = close + 1; gap = toks[close].range.upperBound } else { i += 1 }
        }
        if let d = directives.first { throw src.error("\(d.text.prefix { $0 != "(" }) goes in front of a function", d.offset) }
    }

    /// The type of `var x = value`, where the value at token k says it by itself: `false`, `[1, 2]`, `[String]()`, `Item(id: 1)`.
    private static func valueType(_ src: Src, _ toks: [Tok], _ k: Int) -> Type {
        var depth = 0
        var j = k
        while toks[j].kind != .end, j == k || depth > 0 || !(toks[j].newline || [";", "}", "{"].contains(toks[j].text)) {
            if toks[j].kind == .punct { if "([{".contains(toks[j].text) { depth += 1 } else if ")]}".contains(toks[j].text) { depth -= 1 } }
            if depth < 0 { break }
            j += 1
        }
        guard j > k, let e = try? SwiftParser.expression(src, toks[k].range.lowerBound..<toks[j - 1].range.upperBound) else { return .unknown }
        func named(_ e: Ex) -> String? { if case .id(let n) = e.k, n.first?.isUppercase == true { return n } else { return nil } }
        func type(_ e: Ex) -> Type {
            switch e.k {
            case .int: return .int
            case .double: return .double
            case .bool: return .bool
            case .string: return .string
            case .paren(let x), .unary("-", let x): return type(x)
            case .array(let xs):
                let all = xs.map(type)
                return all.first.map { f in all.allSatisfy { $0 == f } ? .array(f) : all.allSatisfy(\.isNumber) ? .array(.double) : .unknown } ?? .unknown
            case .dict(let xs):
                let all = xs.map { type($0.1) }
                return all.first.map { f in all.allSatisfy { $0 == f } && xs.allSatisfy { type($0.0) == .string } ? .dict(.string, f) : .unknown } ?? .unknown
            case .call(let f, _):
                if let n = named(f) { return .parse(n) }
                if case .array(let xs) = f.k, xs.count == 1, named(xs[0]) != nil { return .parse(src[f.r]) }
                if case .dict(let xs) = f.k, xs.count == 1, named(xs[0].0) != nil { return .parse(src[f.r]) }
                return .unknown
            default: return .unknown
            }
        }
        return type(e)
    }

    /// A type's text from token k, and the token after it.
    private static func typeText(_ src: Src, _ toks: [Tok], _ k: Int) -> (String, Int) {
        var depth = 0
        var j = k
        while toks[j].kind != .end {
            let x = toks[j]
            if depth == 0 && (x.text == "," || x.text == ";" || x.text == ")" || x.text == "=" || x.text == "{" || x.text == "}" || (j > k && x.newline) || x.text == "where") { break }
            if "([<".contains(x.text) && !x.text.isEmpty { depth += 1 }
            if ")]>".contains(x.text) && !x.text.isEmpty { depth -= 1 }
            j += 1
        }
        return (j > k ? src[toks[k].range.lowerBound..<toks[j - 1].range.upperBound] : "", j)
    }

    private static func fields(_ src: Src, _ toks: [Tok], _ from: Int, _ to: Int) -> [(name: String, type: Type)] {
        var out: [(name: String, type: Type)] = []
        var depth = 0
        for k in from..<to {
            if toks[k].kind == .punct { if "([{".contains(toks[k].text) { depth += 1 } else if ")]}".contains(toks[k].text) { depth -= 1 } }
            guard depth == 0, toks[k].kind == .ident, toks[k].text == "let" || toks[k].text == "var", toks[k + 1].kind == .ident else { continue }
            if k > from && toks[k - 1].text == "static" { continue }
            if toks[k + 2].text == ":" {
                let (text, next) = typeText(src, toks, k + 3)
                if toks[next].text == "{" { continue } // computed: not in its JSON
                out.append((toks[k + 1].text, .parse(text)))
            } else {
                out.append((toks[k + 1].text, toks[k + 2].text == "=" ? valueType(src, toks, k + 3) : .unknown))
            }
        }
        return out
    }

    private static func function(
        _ src: Src, _ toks: [Tok], _ at: Int, _ match: (Int) -> Int?, _ directives: [(text: String, offset: Int)], _ isPrivate: Bool
    ) throws -> (FuncDecl, Int) {
        let start = toks[at].range.lowerBound
        guard toks[at + 1].kind == .ident else { throw src.error("Expected a function name after 'func'", start) }
        let name = toks[at + 1].text
        var k = at + 2
        var generic = name.contains("<")
        while toks[k].kind != .end && toks[k].text != "(" { generic = true; k += 1 }
        guard toks[k].text == "(", let close = match(k) else { throw src.error("Expected '(' after func \(name)", start) }
        var params: [ParamDecl] = []
        var j = k + 1
        while j < close {
            let first = toks[j]
            var label: String? = first.text
            var pname = first.text
            var colon = j + 1
            if toks[j + 1].kind == .ident { label = first.text == "_" ? nil : first.text; pname = toks[j + 1].text; colon = j + 2 }
            guard first.kind == .ident, toks[colon].text == ":" else { throw src.error("func \(name): expected `name: Type`", first.range.lowerBound) }
            let (typeText, next) = Self.typeText(src, toks, colon + 1)
            j = next
            var def: String?
            if toks[j].text == "=" {
                let from = j + 1
                var depth = 0
                j += 1
                while j < close && !(depth == 0 && toks[j].text == "," && toks[j].kind == .punct) {
                    if toks[j].kind == .punct { if "([{".contains(toks[j].text) { depth += 1 } else if ")]}".contains(toks[j].text) { depth -= 1 } }
                    j += 1
                }
                def = src[toks[from].range.lowerBound..<toks[j - 1].range.upperBound]
            }
            params.append(ParamDecl(label: label, name: pname, typeText: typeText, type: .parse(typeText), defaultText: def, offset: first.range.lowerBound, typeOffset: toks[colon + 1].range.lowerBound))
            if toks[j].text == "," { j += 1 }
        }
        k = close + 1
        var throwsErrors = false
        while toks[k].kind == .ident {
            if toks[k].text == "async" { throw src.error("'async' functions are not supported in .lyns components/handlers; server RPCs auto-await", start) }
            if toks[k].text == "throws" || toks[k].text == "rethrows" { throwsErrors = true } else { break }
            k += 1
        }
        var ret = "Void"
        if toks[k].text == "->" {
            (ret, k) = typeText(src, toks, k + 1)
        }
        if toks[k].text == "where" { generic = true; while toks[k].kind != .end && toks[k].text != "{" { k += 1 } }
        guard toks[k].text == "{" else { throw src.error("Missing function body '{' for '\(name)'", start) }
        guard let end = match(k) else { throw src.error("Unclosed function body '{' for '\(name)'", toks[k].range.lowerBound) }
        let f = FuncDecl(
            name: name, params: params, returnText: ret, returns: .parse(ret), throwsErrors: throwsErrors, isPrivate: isPrivate, isGeneric: generic,
            src: src, line: src.line(start), start: start, paren: toks[close].range.lowerBound, afterParams: toks[close].range.upperBound,
            body: toks[k].range.upperBound..<toks[end].range.lowerBound, directives: directives
        )
        return (f, end)
    }
}

// MARK: - Formulas

/// Formulas over the answers of conditions, as reduced ordered binary decision diagrams: two formulas that mean the
/// same are the same number. A condition the server decides is a variable, and so is each condition on state, so
/// that one asked twice has one answer.
struct Bdd {
    typealias F = Int
    static let no = 0, yes = 1
    private struct Node: Hashable { let v: Int, lo: F, hi: F }
    private var nodes: [Node] = [Node(v: .max, lo: 0, hi: 0), Node(v: .max, lo: 1, hi: 1)]
    private var ids: [Node: F] = [:]
    private var iteMemo: [[Int]: F] = [:]
    private(set) var overflow = false

    mutating func make(_ v: Int, _ lo: F, _ hi: F) -> F {
        if lo == hi { return lo }
        let n = Node(v: v, lo: lo, hi: hi)
        if let id = ids[n] { return id }
        if nodes.count > 200_000 { overflow = true }
        nodes.append(n)
        ids[n] = nodes.count - 1
        return nodes.count - 1
    }
    mutating func variable(_ v: Int) -> F { make(v, Self.no, Self.yes) }
    mutating func ite(_ c: F, _ a: F, _ b: F) -> F {
        if c == Self.yes { return a }
        if c == Self.no { return b }
        if a == b { return a }
        if a == Self.yes && b == Self.no { return c }
        if overflow { return Self.yes }
        if let m = iteMemo[[c, a, b]] { return m }
        let v = min(nodes[c].v, nodes[a].v, nodes[b].v)
        func side(_ f: F, _ hi: Bool) -> F { nodes[f].v == v ? (hi ? nodes[f].hi : nodes[f].lo) : f }
        let (c0, a0, b0, c1, a1, b1) = (side(c, false), side(a, false), side(b, false), side(c, true), side(a, true), side(b, true))
        let lo = ite(c0, a0, b0)
        let hi = ite(c1, a1, b1)
        let r = make(v, lo, hi)
        iteMemo[[c, a, b]] = r
        return r
    }
    mutating func and(_ a: F, _ b: F) -> F { ite(a, b, Self.no) }
    mutating func or(_ a: F, _ b: F) -> F { ite(a, Self.yes, b) }
    mutating func not(_ a: F) -> F { ite(a, Self.no, Self.yes) }
    /// What must hold for some answer of the variables that gone() names: they are quantified out.
    mutating func exists(_ f: F, _ gone: (Int) -> Bool) -> F {
        var memo: [F: F] = [:]
        func go(_ f: F, _ s: inout Bdd) -> F {
            if f < 2 { return f }
            if let m = memo[f] { return m }
            let n = s.nodes[f]
            let lo = go(n.lo, &s)
            let hi = go(n.hi, &s)
            let r: F
            if gone(n.v) { r = s.or(lo, hi) } else { let x = s.variable(n.v); r = s.ite(x, hi, lo) }
            memo[f] = r
            return r
        }
        return go(f, &self)
    }
    /// The ways f is true: the answers each needs.
    func ways(_ f: F) -> [[(Int, Bool)]] {
        if f == Self.no { return [] }
        if f == Self.yes { return [[]] }
        let n = nodes[f]
        return ways(n.lo).map { [(n.v, false)] + $0 } + ways(n.hi).map { [(n.v, true)] + $0 }
    }
}

// MARK: - Directives

/// `@RateLimit(max: 60, decaySeconds: 60)` and its kind, and `//lyn:ratelimit 60 60`. A value that isn't written out in
/// the source is an error: a limit or a guard the compiler read as something else would be worse than none.
struct DirectiveArguments {
    enum Value { case string(String), int(Int), bool(Bool), name(String), list([String]) }
    let name: String
    let args: [(label: String?, value: Value)]

    init?(_ src: Src, _ d: (text: String, offset: Int)) throws {
        guard d.text.hasPrefix("@") else { return nil }
        let toks = try Lexer.tokens(src, d.offset..<(d.offset + d.text.count))
        name = String(toks[0].text.dropFirst())
        var out: [(label: String?, value: Value)] = []
        var i = 2
        func fail(_ t: Tok) -> CompileError { src.error("\(toks[0].text)'s values are written out (a string, a number, true or false): it is read before the app runs", t.range.lowerBound) }
        while toks.count > 2 && i < toks.count - 2 {
            var label: String?
            if toks[i].kind == .ident && toks[i + 1].text == ":" { label = toks[i].text; i += 2 }
            let t = toks[i]
            switch t.kind {
            case .string:
                guard case .string(let s)? = FileScan.literal(src[t.range]) else { throw fail(t) }
                out.append((label, .string(s)))
            case .int: out.append((label, .int(Int(t.text.replacingOccurrences(of: "_", with: "")) ?? 0)))
            case .ident where t.text == "true" || t.text == "false": out.append((label, .bool(t.text == "true")))
            case .ident where t.text == "nil": break
            case .op where t.text == "." && toks[i + 1].kind == .ident: i += 1; out.append((label, .name(toks[i].text)))
            case .punct where t.text == "[":
                var items: [String] = []
                i += 1
                while toks[i].text != "]" || toks[i].kind != .punct {
                    if toks[i].text == "," && toks[i].kind == .punct { i += 1; continue }
                    guard toks[i].kind == .string, case .string(let s)? = FileScan.literal(src[toks[i].range]) else { throw fail(toks[i]) }
                    items.append(s)
                    i += 1
                }
                out.append((label, .list(items)))
            default: throw fail(t)
            }
            i += 1
            guard toks[i].text == "," || toks[i].text == ")" else { throw fail(toks[i]) }
            i += 1
        }
        args = out
    }

    func allow(_ labels: [String], positional: Int, _ src: Src, _ offset: Int) throws {
        if args.filter({ $0.label == nil }).count > positional { throw src.error("@\(name) has an argument too many", offset) }
        for a in args { if let l = a.label, !labels.contains(l) { throw src.error("@\(name) has no '\(l)': it takes \(labels.joined(separator: ", "))", offset) } }
    }
    func string(_ label: String?, _ position: Int = 0) -> String? {
        let x = label == nil ? args.filter { $0.label == nil }.dropFirst(position).first : args.first { $0.label == label }
        switch x?.value {
        case .string(let s)?, .name(let s)?: return s
        default: return nil
        }
    }
    func int(_ label: String) -> Int? { if case .int(let i)? = args.first(where: { $0.label == label })?.value { return i } else { return nil } }
    func bool(_ label: String) -> Bool? { if case .bool(let b)? = args.first(where: { $0.label == label })?.value { return b } else { return nil } }
    func list(_ label: String) -> [String]? { if case .list(let l)? = args.first(where: { $0.label == label })?.value { return l } else { return nil } }

    /// The permissions a component asks for before it renders.
    static func permissions(_ f: FuncDecl) -> [String] {
        ((try? Directives(f)) ?? nil)?.attributes.permissions.filter(\.enforce).map(\.key) ?? []
    }
}

struct Directives {
    var route: RouteDirective?
    var attributes: HandlerAttributes
    var admin: AdminSpec?

    init(_ f: FuncDecl) throws {
        var auth = false
        var ability: String?
        var permissions: [PermissionSpec] = []
        var limits: [RateLimitSpec] = []
        var middleware: [String] = []
        var service: String?
        for d in f.directives {
            func bad(_ why: String) -> CompileError { f.src.error(why, d.offset) }
            if let a = try DirectiveArguments(f.src, d) {
                switch a.name {
                case "Route":
                    try a.allow([], positional: 2, f.src, d.offset)
                    guard let first = a.string(nil) else { throw bad("@Route needs a path: @Route(\"/about\")") }
                    let methods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
                    if let second = a.string(nil, 1) {
                        route = methods.contains(first.uppercased()) ? RouteDirective(method: first, path: second) : RouteDirective(method: second, path: first)
                    } else { route = RouteDirective(path: first) }
                    guard route!.path.hasPrefix("/"), methods.contains(route!.method) else { throw bad("@Route takes a path that starts with /, and a method: @Route(\"GET\", \"/api/items\")") }
                case "Auth":
                    try a.allow([], positional: 1, f.src, d.offset)
                    auth = true
                    ability = a.string(nil) ?? ability
                case "Permission":
                    try a.allow(["label", "group", "description", "fallback", "enforce"], positional: 1, f.src, d.offset)
                    guard let key = a.string(nil), !key.isEmpty else { throw bad("@Permission needs a key: @Permission(\"orders.view\")") }
                    permissions.append(PermissionSpec(
                        key: key, label: a.string("label") ?? "", group: a.string("group") ?? "", description: a.string("description") ?? "",
                        fallback: a.string("fallback") ?? "", enforce: a.bool("enforce") ?? true
                    ))
                case "RateLimit":
                    try a.allow(["max", "decaySeconds", "decay", "by"], positional: 0, f.src, d.offset)
                    limits.append(RateLimitSpec(max: a.int("max") ?? 60, decaySeconds: a.int("decaySeconds") ?? a.int("decay") ?? 60, by: a.string("by") ?? "ip"))
                case "Middleware":
                    try a.allow([], positional: 1, f.src, d.offset)
                    guard let n = a.string(nil) else { throw bad("@Middleware needs a name") }
                    middleware.append(n)
                case "Service":
                    try a.allow([], positional: 1, f.src, d.offset)
                    guard let n = a.string(nil) else { throw bad("@Service needs a name") }
                    service = n
                default:
                    try a.allow(["group", "type", "title", "description", "icon", "order", "groupOrder", "ability", "columns", "confirm", "danger", "autoLoad", "submitLabel", "hidden"], positional: 0, f.src, d.offset)
                    guard let type = AdminPanelType(rawValue: (a.string("type") ?? "action").lowercased()) else {
                        throw bad("@Admin(type:) is one of \(AdminPanelType.allCases.map(\.rawValue).joined(separator: ", "))")
                    }
                    admin = AdminSpec(
                        group: a.string("group") ?? "General", type: type, title: a.string("title"), description: a.string("description") ?? "",
                        icon: a.string("icon") ?? "", order: a.int("order") ?? 100, groupOrder: a.int("groupOrder"), ability: a.string("ability"), columns: a.list("columns") ?? [],
                        confirm: a.string("confirm"), danger: a.bool("danger") ?? false, autoLoad: a.bool("autoLoad"), submitLabel: a.string("submitLabel"),
                        hidden: a.bool("hidden") ?? false
                    )
                }
                continue
            }
            // //lyn:name words
            let words = d.text.dropFirst(6).split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            let rest = Array(words.dropFirst())
            switch words.first {
            case "route":
                guard let last = rest.last, last.hasPrefix("/") else { throw bad("//lyn:route needs a path: //lyn:route GET /about") }
                route = RouteDirective(method: rest.count > 1 ? rest[0] : "GET", path: last)
            case "auth": auth = true; ability = rest.first ?? ability
            case "permission":
                guard let key = rest.first else { throw bad("//lyn:permission needs a key") }
                permissions.append(PermissionSpec(key: key, label: "", group: "", description: "", fallback: "", enforce: !rest.contains("enforce=false")))
            case "ratelimit":
                let n = rest.prefix(2).map { Int($0) }
                if n.contains(where: { $0 == nil }) { throw bad("//lyn:ratelimit takes numbers: //lyn:ratelimit 60 60 ip") }
                limits.append(RateLimitSpec(max: n.first.flatMap { $0 } ?? 60, decaySeconds: n.count > 1 ? n[1]! : 60, by: rest.count > 2 ? rest[2] : "ip"))
            case "middleware":
                guard let n = rest.first else { throw bad("//lyn:middleware needs a name") }
                middleware.append(n)
            case "service":
                guard let n = rest.first else { throw bad("//lyn:service needs a name") }
                service = n
            case "admin": throw bad("Write this as @Admin(group: ..., type: ...)")
            default: throw bad("There is no directive //lyn:\(words.first ?? "")")
            }
        }
        attributes = HandlerAttributes(authRequired: auth, authAbility: ability, permissions: permissions, rateLimits: limits, middlewareNames: middleware, service: service)
    }
}
