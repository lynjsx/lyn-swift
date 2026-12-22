import Foundation

// The part of Swift's syntax the compiler has to understand: what a component's body assigns, asks and returns, and
// the code the browser runs. Everything else is left to swiftc: a statement or an expression this parser doesn't know
// is kept as a range of source (Stmt.other, Ex.bad). The server runs it as written, and only code for the browser that
// needs it is a compile error.

/// A `.lyns` file, with positions as indexes into its characters.
final class Src {
    let file: String
    let text: String
    let chars: [Character]
    private var lineStarts: [Int] = [0]

    init(_ source: String, file: String) {
        self.file = file
        text = source.contains("\r") ? source.replacingOccurrences(of: "\r\n", with: "\n") : source
        chars = Array(text)
        for (i, c) in chars.enumerated() where c == "\n" { lineStarts.append(i + 1) }
    }

    func line(_ offset: Int) -> Int {
        var lo = 0
        var hi = lineStarts.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if lineStarts[mid] <= offset { lo = mid } else { hi = mid }
        }
        return lo + 1
    }

    func error(_ message: String, _ offset: Int) -> CompileError {
        let at = max(0, min(offset, chars.count))
        let ln = line(at)
        return CompileError(message, file: file, line: ln, column: at - lineStarts[ln - 1] + 1, offset: at)
    }

    subscript(_ r: Range<Int>) -> String { String(chars[r]) }
}

// MARK: - Tokens

struct Tok {
    enum Kind { case ident, int, double, string, op, punct, jsx, end }
    let kind: Kind
    let text: String
    let range: Range<Int>
    let newline: Bool // on a new line
    let space: Bool   // after a space
    var jsx: JsxElement?
}

enum Lexer {
    private static let ops = [
        "...", "..<", "===", "!==", "=>", "->", "==", "!=", "<=", ">=", "&&", "||", "??", "+=", "-=", "*=", "/=", "%=",
        "&+", "&-", "&*", "<<", ">>"
    ]

    static func tokens(_ src: Src, _ range: Range<Int>) throws -> [Tok] {
        let c = src.chars
        var out: [Tok] = []
        var i = range.lowerBound
        var newline = false
        var space = false
        var prev = ""
        func push(_ kind: Tok.Kind, _ end: Int, _ jsx: JsxElement? = nil) {
            let text = kind == .jsx || kind == .string ? "" : String(c[i..<end])
            out.append(Tok(kind: kind, text: text, range: i..<end, newline: newline, space: space, jsx: jsx))
            prev = kind == .ident || kind == .op || kind == .punct ? text : "VALUE"
            i = end
            newline = false
            space = false
        }
        while i < range.upperBound {
            let ch = c[i]
            if ch.isWhitespace {
                if ch.isNewline { newline = true }
                space = true
                i += 1
                continue
            }
            if ch == "/" && i + 1 < range.upperBound && c[i + 1] == "/" {
                while i < range.upperBound && c[i] != "\n" { i += 1 }
                space = true
                continue
            }
            if ch == "/" && i + 1 < range.upperBound && c[i + 1] == "*" {
                var depth = 0
                repeat {
                    if i + 1 < range.upperBound && c[i] == "/" && c[i + 1] == "*" { depth += 1; i += 2 }
                    else if i + 1 < range.upperBound && c[i] == "*" && c[i + 1] == "/" { depth -= 1; i += 2 }
                    else { i += 1 }
                } while depth > 0 && i < range.upperBound
                space = true
                continue
            }
            if ch == "\"" || ch == "#", let end = JsxParser.stringEnd(c, i) {
                push(.string, min(end, range.upperBound))
                continue
            }
            if ch == "<" && JsxParser.canStartJsx(afterToken: prev, chars: c, at: i) {
                let (el, end) = try JsxParser.parseElement(source: src.text, chars: c, at: i, file: src.file)
                push(.jsx, end, el)
                continue
            }
            if ch.isLetter || ch == "_" || ch == "$" || ch == "@" || ch == "#" || ch == "`" {
                var j = i + 1
                while j < range.upperBound && (c[j].isLetter || c[j].isNumber || c[j] == "_") { j += 1 }
                if ch == "`" && j < range.upperBound && c[j] == "`" { j += 1 }
                if ch.isUppercase && j < range.upperBound && c[j] == "<", let g = genericEnd(c, j, range.upperBound) { j = g }
                push(.ident, j)
                continue
            }
            if ch.isNumber {
                var j = i + 1
                var double = false
                if ch == "0" && j < range.upperBound && "xob".contains(c[j]) {
                    while j < range.upperBound && (c[j].isHexDigit || "xob_".contains(c[j])) { j += 1 }
                } else {
                    while j < range.upperBound {
                        if c[j].isNumber || c[j] == "_" { j += 1 }
                        else if c[j] == "." && !double && j + 1 < range.upperBound && c[j + 1].isNumber { double = true; j += 1 }
                        else if "eE".contains(c[j]), j + 1 < range.upperBound, c[j + 1].isNumber || "+-".contains(c[j + 1]) { double = true; j += 2 }
                        else { break }
                    }
                }
                push(double ? .double : .int, j)
                continue
            }
            if "(){}[],;:".contains(ch) {
                push(.punct, i + 1)
                continue
            }
            if let op = ops.first(where: { i + $0.count <= range.upperBound && String(c[i..<(i + $0.count)]) == $0 }) {
                push(.op, i + op.count)
                continue
            }
            push(.op, i + 1)
        }
        i = range.upperBound
        push(.end, range.upperBound)
        return out
    }

    /// The end of `<...>` in `Set<Int>(...)` or `[Array<String>]`: type arguments, not a comparison.
    private static func genericEnd(_ c: [Character], _ start: Int, _ limit: Int) -> Int? {
        var depth = 0
        var i = start
        while i < limit {
            let ch = c[i]
            if ch == "<" { depth += 1 }
            else if ch == ">" {
                depth -= 1
                if depth == 0 {
                    guard i + 1 < limit else { return i + 1 }
                    return "().,[]?:>".contains(c[i + 1]) || c[i + 1].isNewline ? i + 1 : nil
                }
            } else if !(ch.isLetter || ch.isNumber || "_,:?.[] ".contains(ch)) { return nil }
            i += 1
        }
        return nil
    }
}

// MARK: - Trees

struct Arg { let label: String?; let value: Ex }

final class Closure {
    let params: [String]
    let body: [Stmt]
    let bodyRange: Range<Int>
    init(params: [String], body: [Stmt], bodyRange: Range<Int>) { self.params = params; self.body = body; self.bodyRange = bodyRange }
    /// The value of `{ x in value }`.
    var single: Ex? {
        guard body.count == 1 else { return nil }
        switch body[0].k {
        case .expr(let e): return e
        case .ret(let e): return e
        default: return nil
        }
    }
}

final class Ex {
    enum Part { case text(String); case code(Ex) }
    enum K {
        case int(String), double(String), bool(Bool), null
        case string([Part])
        case id(String)
        case member(Ex, String, optional: Bool)
        case call(Ex, [Arg])
        case index(Ex, [Arg], optional: Bool)
        case unary(String, Ex)
        case binary(String, Ex, Ex)
        case ternary(Ex, Ex, Ex)
        case assign(String, Ex, Ex)
        case array([Ex])
        case dict([(Ex, Ex)])
        case closure(Closure)
        case force(Ex)
        case trying(String, Ex)
        case dot(String)
        case jsx(Jsx)
        case paren(Ex)
        case tuple([Ex])
        case bad(names: [String]) // Swift this parser doesn't know, and the names in it
    }
    let k: K
    let r: Range<Int>
    init(_ k: K, _ r: Range<Int>) { self.k = k; self.r = r }

    /// `_`, in `_ = save()`
    var isDiscard: Bool { if case .id("_") = k { return true } else { return false } }

    /// Without the parentheses and `try` around it.
    var bare: Ex {
        switch k {
        case .paren(let e): return e.bare
        case .trying("try", let e): return e.bare
        default: return self
        }
    }
}

/// `catch { }`, `catch let e { }`, or `catch let e as RpcError { }`: what the server answered, not what went wrong in the browser
struct Catch { let name: String; let onlyServer: Bool; let body: [Stmt] }

final class Handler {
    let param: String?
    let body: [Stmt]
    let r: Range<Int>
    init(param: String?, body: [Stmt], r: Range<Int>) { self.param = param; self.body = body; self.r = r }
}

final class Jsx {
    enum Value { case flag; case text(String); case code(Ex); case handler(Handler) }
    struct Attr { let name: String; let value: Value; let offset: Int }
    enum Kid { case text(String); case code(Ex); case element(Jsx) }
    let tag: String
    let attrs: [Attr]
    let kids: [Kid]
    let r: Range<Int>
    var isComponent: Bool { tag.first.map { $0.isUppercase } ?? false }
    init(tag: String, attrs: [Attr], kids: [Kid], r: Range<Int>) { self.tag = tag; self.attrs = attrs; self.kids = kids; self.r = r }
}

struct Cond {
    enum K { case test(Ex); case bind(String, Ex); case bad([String]) }
    let k: K
    let r: Range<Int>
}

final class Stmt {
    enum K {
        case local(names: [String], type: String?, value: Ex?, isVar: Bool)
        case assign(String, Ex, Ex)
        case ifs([Cond], [Stmt], [Stmt]?)
        case guards([Cond], [Stmt])
        case ret(Ex?)
        case expr(Ex)
        case function(name: String, params: [(name: String, type: String)], ret: String?, body: [Stmt])
        case forIn(String, Ex, [Stmt])
        case doCatch([Stmt], [Catch])
        case other(names: [String], changed: [String], returns: Bool)
    }
    let k: K
    let r: Range<Int>
    /// Where the code in its braces starts, and the else's: names bound by a condition exist from there
    var inner: Int = 0
    /// The `if` of an `else if`: no code can go in front of it
    var isElseIf = false
    init(_ k: K, _ r: Range<Int>) { self.k = k; self.r = r }
}

// MARK: - Parser

struct SwiftParser {
    private struct Unknown: Error {}

    let src: Src
    private var toks: [Tok]
    private var i = 0
    private var noTrailing = 0 // in a condition, `{` starts the block

    init(_ src: Src, _ range: Range<Int>) throws {
        self.src = src
        toks = try Lexer.tokens(src, range)
    }

    private var t: Tok { toks[i] }
    private var last: Int { i == 0 ? toks[0].range.lowerBound : toks[i - 1].range.upperBound }
    private func at(_ k: Int) -> Tok { toks[min(i + k, toks.count - 1)] }
    private func isPunct(_ s: String) -> Bool { t.kind == .punct && t.text == s }
    private func isOp(_ s: String) -> Bool { t.kind == .op && t.text == s }
    private func isWord(_ s: String) -> Bool { t.kind == .ident && t.text == s }
    private mutating func skip(_ s: String) -> Bool {
        if (t.kind == .punct || t.kind == .op || t.kind == .ident) && t.text == s { i += 1; return true }
        return false
    }
    private mutating func expect(_ s: String) throws { if !skip(s) { throw Unknown() } }
    private mutating func name() throws -> String {
        guard t.kind == .ident else { throw Unknown() }
        i += 1
        return toks[i - 1].text.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
    }

    // MARK: Entry points

    /// The statements of a body.
    static func statements(_ src: Src, _ range: Range<Int>) throws -> [Stmt] {
        var p = try SwiftParser(src, range)
        return try p.statements(until: nil)
    }

    /// The expression in `{...}`.
    static func expression(_ src: Src, _ range: Range<Int>) throws -> Ex {
        var p = try SwiftParser(src, range)
        do {
            let e = try p.expr()
            if p.t.kind == .end { return e }
        } catch is Unknown {}
        return Ex(.bad(names: p.names(0, p.toks.count)), range)
    }

    /// `() => ...`, `(e) => { ... }`, `e => ...`, `{ e in ... }`, `e in ...`, or statements.
    static func handler(_ src: Src, _ range: Range<Int>) throws -> Handler {
        var p = try SwiftParser(src, range)
        var param: String?
        var body = range
        func close(_ p: SwiftParser, from: Int) -> Range<Int> {
            // Without the braces around it
            let end = p.toks.count - 2
            if end >= from, p.toks[from].text == "{", p.toks[from].kind == .punct, p.matching(from) == end {
                return p.toks[from].range.upperBound..<p.toks[end].range.lowerBound
            }
            return (from < p.toks.count ? p.toks[from].range.lowerBound : range.upperBound)..<range.upperBound
        }
        if let arrow = p.toks.firstIndex(where: { $0.kind == .op && $0.text == "=>" }), arrow <= 3 {
            let names = p.toks[..<arrow].filter { $0.kind == .ident }
            if names.count > 1 { throw src.error("An event handler takes one parameter, the event", p.toks[0].range.lowerBound) }
            param = names.first?.text
            body = close(p, from: arrow + 1)
        } else {
            var from = 0
            if p.toks.count > 2, p.toks[0].text == "{", p.toks[0].kind == .punct, p.matching(0) == p.toks.count - 2 {
                body = p.toks[0].range.upperBound..<p.toks[p.toks.count - 2].range.lowerBound
                from = 1
            }
            if p.toks.count > from + 1, p.toks[from].kind == .ident, p.toks[from + 1].text == "in", p.toks[from + 1].kind == .ident {
                param = p.toks[from].text
                body = p.toks[from + 1].range.upperBound..<body.upperBound
            }
        }
        p = try SwiftParser(src, body)
        return Handler(param: param, body: try p.statements(until: nil), r: range)
    }

    /// The names source code reads, those it may change, and whether it can return.
    static func scan(_ src: Src, _ range: Range<Int>) throws -> (names: [String], changed: [String], returns: Bool) {
        let p = try SwiftParser(src, range)
        let n = p.toks.count - 1
        return (p.names(0, n), p.changed(0, n), p.returns(0, n))
    }

    private func matching(_ open: Int) -> Int {
        var depth = 0
        for k in open..<toks.count where toks[k].kind == .punct {
            if "([{".contains(toks[k].text) { depth += 1 }
            if ")]}".contains(toks[k].text) { depth -= 1; if depth == 0 { return k } }
        }
        return toks.count - 1
    }

    /// The names that tokens from..<to read, and those in their markup.
    private func names(_ from: Int, _ to: Int) -> [String] {
        var out: [String] = []
        for k in from..<max(from, min(to, toks.count)) {
            let tok = toks[k]
            if tok.kind == .ident && !(k > 0 && toks[k - 1].text == "." && toks[k - 1].kind == .op) { out.append(tok.text) }
            if tok.kind == .string {
                // (of any string literal, also one this parser doesn't take apart)
                for code in JsxParser.interpolations(src.chars, tok.range) { if let e = try? SwiftParser.expression(src, code) { out += Reads.names(e) } }
            }
            if let el = tok.jsx, let j = try? jsx(el, tok.range) { out += Reads.names(Ex(.jsx(j), tok.range)) }
        }
        return out
    }

    // MARK: Statements

    private mutating func statements(until close: String?) throws -> [Stmt] {
        var out: [Stmt] = []
        while t.kind != .end {
            if let close, isPunct(close) { break }
            if skip(";") { continue }
            let from = i
            let start = t.range.lowerBound
            do {
                let s = try statement()
                guard t.kind == .end || t.newline || isPunct(";") || isPunct("}") else { throw Unknown() }
                out.append(s)
            } catch is Unknown {
                i = from
                let known = declaration(from: from)
                skipStatement(close)
                if i == from { i += 1 }
                if let (k, r) = known {
                    out.append(Stmt(k(Ex(.bad(names: names(from, i)), r..<last)), start..<last))
                } else {
                    out.append(Stmt(.other(names: names(from, i), changed: changed(from, i), returns: returns(from, i)), start..<last))
                }
            }
        }
        return out
    }

    /// `let x =` and `x =` in front of an expression this parser doesn't know.
    private func declaration(from: Int) -> ((Ex) -> Stmt.K, Int)? {
        var k = from
        if toks[k].text == "let" || toks[k].text == "var" {
            let isVar = toks[k].text == "var"
            guard toks[k + 1].kind == .ident else { return nil }
            let name = toks[k + 1].text
            k += 2
            var type: String?
            if toks[k].text == ":" {
                let a = k + 1
                var depth = 0
                k += 1
                while toks[k].kind != .end && !(depth == 0 && toks[k].text == "=") {
                    if "([<".contains(toks[k].text) { depth += 1 } else if ")]>".contains(toks[k].text) { depth -= 1 }
                    if toks[k].newline && depth == 0 { return nil }
                    k += 1
                }
                type = src[toks[a].range.lowerBound..<toks[k - 1].range.upperBound]
            }
            guard toks[k].text == "=" else { return nil }
            return ({ .local(names: [name], type: type, value: $0, isVar: isVar) }, toks[k + 1].range.lowerBound)
        }
        if toks[k].kind == .ident, toks[k + 1].text == "=", toks[k + 1].kind == .op {
            let target = Ex(.id(toks[k].text), toks[k].range)
            return ({ .assign("=", target, $0) }, toks[k + 2].range.lowerBound)
        }
        return nil
    }

    /// To the end of a statement that isn't understood: its line, with the brackets and continuations it has.
    private mutating func skipStatement(_ close: String?) {
        var depth = 0
        var first = true
        while t.kind != .end {
            if depth == 0 && !first && t.newline {
                let continues = t.kind == .op && t.text != "!" || isPunct("{") && !last(isClose: true)
                    || isWord("else") || isWord("catch") || ["??", "&&", "||", "=", "+", ",", "->", ":"].contains(toks[i - 1].text)
                if !continues { return }
            }
            if depth == 0 && isPunct(";") { return }
            if t.kind == .punct && "([{".contains(t.text) { depth += 1 }
            if t.kind == .punct && ")]}".contains(t.text) {
                if depth == 0 { return }
                depth -= 1
            }
            first = false
            i += 1
        }
    }
    private func last(isClose: Bool) -> Bool { i > 0 && toks[i - 1].kind == .punct && ")]}".contains(toks[i - 1].text) }

    private static let pureMethods: Set<String> = [
        "count", "isEmpty", "map", "filter", "compactMap", "flatMap", "reduce", "contains", "first", "last", "joined", "sorted",
        "reversed", "enumerated", "prefix", "suffix", "dropFirst", "dropLast", "uppercased", "lowercased", "hasPrefix", "hasSuffix",
        "description", "keys", "values", "indices", "firstIndex", "allSatisfy", "min", "max", "split", "components",
        "trimmingCharacters", "replacingOccurrences", "rounded", "forEach"
    ]

    /// The names a statement that isn't understood may change: `x = `, `x[i] += `, `x.append(`, `&x`.
    private func changed(_ from: Int, _ to: Int) -> [String] {
        var out: [String] = []
        for k in from..<min(to, toks.count) where toks[k].kind == .ident && !(k > 0 && toks[k - 1].text == ".") {
            if k > 0 && toks[k - 1].text == "&" && toks[k - 1].kind == .op { out.append(toks[k].text); continue }
            var j = k + 1
            var changes = false
            while j < to {
                if toks[j].text == ".", toks[j].kind == .op, toks[j + 1].kind == .ident {
                    if toks[j + 2].text == "(" && !Self.pureMethods.contains(toks[j + 1].text) { changes = true }
                    j += 2
                } else if toks[j].text == "[" && toks[j].kind == .punct && !toks[j].newline {
                    j = matching(j) + 1
                } else if (toks[j].text == "?" || toks[j].text == "!") && !toks[j].space {
                    j += 1
                } else { break }
            }
            if j < to, toks[j].kind == .op, ["=", "+=", "-=", "*=", "/=", "%="].contains(toks[j].text) { changes = true }
            if changes { out.append(toks[k].text) }
        }
        return out
    }

    private func returns(_ from: Int, _ to: Int) -> Bool {
        (from..<min(to, toks.count)).contains { toks[$0].kind == .ident && toks[$0].text == "return" }
    }

    private mutating func block() throws -> ([Stmt], Int) {
        guard isPunct("{") else { throw Unknown() }
        let start = t.range.upperBound
        i += 1
        let outer = noTrailing
        noTrailing = 0
        defer { noTrailing = outer }
        let body = try statements(until: "}")
        try expect("}")
        return (body, start)
    }

    private mutating func statement() throws -> Stmt {
        let start = t.range.lowerBound
        if t.kind == .ident {
            switch t.text {
            case "let", "var":
                let isVar = t.text == "var"
                i += 1
                var names: [String] = []
                if skip("(") {
                    repeat { names.append(try name()) } while skip(",")
                    try expect(")")
                } else {
                    names = [try name()]
                }
                var type: String?
                if skip(":") { type = try typeText() }
                let value = skip("=") ? try expr() : nil
                if isPunct(",") || isPunct("{") { throw Unknown() }
                return Stmt(.local(names: names, type: type, value: value, isVar: isVar), start..<last)
            case "if": return try ifStatement()
            case "guard":
                i += 1
                let conds = try conditions()
                try expect("else")
                let (body, inner) = try block()
                let s = Stmt(.guards(conds, body), start..<last)
                s.inner = inner
                return s
            case "return":
                i += 1
                if t.kind == .end || t.newline || isPunct("}") || isPunct(";") { return Stmt(.ret(nil), start..<last) }
                let e = try expr()
                return Stmt(.ret(e), start..<last)
            case "func":
                i += 1
                let n = try name()
                try expect("(")
                var params: [(name: String, type: String)] = []
                while !isPunct(")") {
                    var p = try name()
                    if t.kind == .ident { p = try name() }
                    try expect(":")
                    params.append((p, try typeText()))
                    if isOp("=") { throw Unknown() }
                    if !skip(",") { break }
                }
                try expect(")")
                if isWord("throws") { i += 1 }
                let ret = skip("->") ? try typeText() : nil
                let (body, _) = try block()
                return Stmt(.function(name: n, params: params, ret: ret, body: body), start..<last)
            case "for":
                i += 1
                let n = try name()
                if n == "case" || n == "try" { throw Unknown() }
                try expect("in")
                noTrailing += 1
                defer { noTrailing -= 1 }
                let seq = try expr()
                let (body, inner) = try block()
                let s = Stmt(.forIn(n, seq, body), start..<last)
                s.inner = inner
                return s
            case "do":
                i += 1
                let (body, _) = try block()
                var handlers: [Catch] = []
                while skip("catch") {
                    var name = "error", server = false
                    if skip("let") {
                        guard t.kind == .ident else { throw Unknown() }
                        name = t.text
                        i += 1
                        if skip("as") {
                            guard skip("RpcError") else { throw Unknown() }
                            server = true
                        }
                    }
                    guard isPunct("{") else { throw Unknown() }
                    handlers.append(Catch(name: name, onlyServer: server, body: try block().0))
                }
                return Stmt(.doCatch(body, handlers), start..<last)
            case "switch", "while", "repeat", "defer", "throw", "break", "continue", "fallthrough", "struct", "class", "enum",
                 "typealias", "import", "extension", "#if", "lazy", "weak", "static", "private":
                throw Unknown()
            default: break
            }
        }
        let e = try expr()
        if case .assign(let op, let target, let value) = e.k { return Stmt(.assign(op, target, value), start..<last) }
        return Stmt(.expr(e), start..<last)
    }

    private mutating func ifStatement() throws -> Stmt {
        let start = t.range.lowerBound
        i += 1
        let conds = try conditions()
        let (then, inner) = try block()
        var other: [Stmt]?
        if skip("else") {
            if isWord("if") {
                let next = try ifStatement()
                next.isElseIf = true
                other = [next]
            } else { other = try block().0 }
        }
        let s = Stmt(.ifs(conds, then, other), start..<last)
        s.inner = inner
        return s
    }

    private mutating func conditions() throws -> [Cond] {
        noTrailing += 1
        defer { noTrailing -= 1 }
        var out: [Cond] = []
        repeat {
            let start = t.range.lowerBound
            if isWord("let") || isWord("var") {
                i += 1
                let at = t.range
                let n = try name()
                var value = Ex(.id(n), at)
                if skip(":") { _ = try typeText() }
                if skip("=") { value = try expr() }
                out.append(Cond(k: .bind(n, value), r: start..<last))
            } else if isWord("case") || t.text.hasPrefix("#") {
                let from = i
                var depth = 0
                while t.kind != .end {
                    if depth == 0 && (isPunct("{") || isPunct(",") || isWord("else")) { break }
                    if t.kind == .punct && "([{".contains(t.text) { depth += 1 }
                    if t.kind == .punct && ")]}".contains(t.text) { depth -= 1 }
                    i += 1
                }
                out.append(Cond(k: .bad(names(from, i)), r: start..<last))
            } else {
                let e = try expr()
                out.append(Cond(k: .test(e), r: start..<last))
            }
        } while skip(",")
        return out
    }

    /// The text of a type, up to what can't be part of one.
    private mutating func typeText() throws -> String {
        let start = t.range.lowerBound
        func primary(_ p: inout SwiftParser) throws {
            if p.isPunct("[") || p.isPunct("(") {
                p.i = p.matching(p.i) + 1
                if p.skip("->") { try primary(&p) }
            } else {
                if p.isWord("inout") || p.isWord("any") || p.isWord("some") { p.i += 1 }
                _ = try p.name()
                if p.isOp("<") && !p.t.space {
                    var depth = 0
                    while p.t.kind != .end {
                        if p.isOp("<") { depth += 1 }
                        if p.isOp(">") { depth -= 1 }
                        if p.isOp(">>") { depth -= 2 }
                        p.i += 1
                        if depth <= 0 { break }
                    }
                }
                while p.isOp(".") && p.at(1).kind == .ident { p.i += 2 }
            }
            while (p.isOp("?") || p.isOp("!")) && !p.t.space { p.i += 1 }
        }
        try primary(&self)
        return src[start..<last]
    }

    // MARK: Expressions

    private static let precedence: [String: Int] = [
        "||": 20, "&&": 30, "==": 40, "!=": 40, "===": 40, "!==": 40, "<": 40, ">": 40, "<=": 40, ">=": 40,
        "??": 50, "...": 70, "..<": 70, "+": 80, "-": 80, "&+": 80, "&-": 80, "|": 80, "^": 80,
        "*": 90, "/": 90, "%": 90, "&*": 90, "&": 90, "<<": 100, ">>": 100
    ]

    /// Words that begin a statement, and never an expression
    private static let startsStatement: Set<String> = ["var", "let", "func", "return", "guard", "struct", "class", "enum", "while", "for", "import", "defer", "break", "continue", "throw", "repeat"]

    private mutating func expr() throws -> Ex {
        let start = t.range.lowerBound
        let left = try ternary()
        if t.kind == .op, ["=", "+=", "-=", "*=", "/=", "%="].contains(t.text) {
            let op = t.text
            i += 1
            let right = try expr()
            return Ex(.assign(op, left, right), start..<last)
        }
        return left
    }

    private mutating func ternary() throws -> Ex {
        let start = t.range.lowerBound
        let c = try binary(0)
        if isOp("?") && t.space {
            i += 1
            let a = try ternary()
            try expect(":")
            let b = try ternary()
            return Ex(.ternary(c, a, b), start..<last)
        }
        return c
    }

    private mutating func binary(_ min: Int) throws -> Ex {
        let start = t.range.lowerBound
        var left = try unary()
        while true {
            if isWord("as") || isWord("is") { throw Unknown() }
            guard t.kind == .op, let p = Self.precedence[t.text], p >= min else { return left }
            let op = t.text
            let at = t.range.lowerBound
            i += 1
            // (`x +` with nothing after it, or a declaration on the next line, is no Swift: what swiftc says. `<` and
            // `>` are left out, as they close generic types too)
            if op != "<" && op != ">" && (t.kind == .end || t.kind == .punct && [")", "]", "}", ",", ";"].contains(t.text)
                || t.newline && t.kind == .ident && Self.startsStatement.contains(t.text)) {
                throw src.error("expected expression after operator", at)
            }
            let right = try binary(op == "??" ? p : p + 1)
            left = Ex(.binary(op, left, right), start..<last)
        }
    }

    private mutating func unary() throws -> Ex {
        let start = t.range.lowerBound
        if t.kind == .op, ["!", "-", "+"].contains(t.text) {
            let op = t.text
            i += 1
            let e = try unary()
            return op == "+" ? e : Ex(.unary(op, e), start..<last)
        }
        if isWord("try") {
            i += 1
            var kind = "try"
            if (isOp("?") || isOp("!")) && !t.space { kind += t.text; i += 1 }
            let e = try ternary() // try covers everything to its right
            return Ex(.trying(kind, e), start..<last)
        }
        if isWord("await") { throw Unknown() }
        return try postfix(try primary())
    }

    private mutating func arguments(_ close: String) throws -> [Arg] {
        let outer = noTrailing
        noTrailing = 0
        defer { noTrailing = outer }
        var out: [Arg] = []
        while !isPunct(close) {
            var label: String?
            if t.kind == .ident && at(1).kind == .punct && at(1).text == ":" { label = t.text; i += 2 }
            if t.kind == .op && at(1).kind == .punct && (at(1).text == close || at(1).text == ",") {
                // an operator as a function: sorted(by: <)
                out.append(Arg(label: label, value: Ex(.id(t.text), t.range)))
                i += 1
            } else {
                out.append(Arg(label: label, value: try expr()))
            }
            if !skip(",") { break }
        }
        try expect(close)
        return out
    }

    private mutating func postfix(_ first: Ex) throws -> Ex {
        var e = first
        let start = first.r.lowerBound
        while true {
            var optional = false
            if isOp("?") && !t.space && (at(1).text == "." || at(1).text == "[") && !at(1).space { optional = true; i += 1 }
            if isOp(".") && (t.newline || !t.space) {
                i += 1
                if t.kind == .int { throw Unknown() }
                e = Ex(.member(e, try name(), optional: optional), start..<last)
            } else if isPunct("(") && !t.newline && !t.space {
                i += 1
                e = Ex(.call(e, try arguments(")")), start..<last)
            } else if isPunct("[") && !t.newline && !t.space {
                i += 1
                e = Ex(.index(e, try arguments("]"), optional: optional), start..<last)
            } else if isOp("!") && !t.space {
                i += 1
                e = Ex(.force(e), start..<last)
            } else if isPunct("{") && noTrailing == 0 && !t.newline && callable(e) {
                let c = try closure()
                if case .call(let f, let args) = e.k { e = Ex(.call(f, args + [Arg(label: nil, value: c)]), start..<last) }
                else { e = Ex(.call(e, [Arg(label: nil, value: c)]), start..<last) }
                if t.kind == .ident && at(1).text == ":" && !t.newline { throw Unknown() }
            } else {
                return e
            }
        }
    }

    private func callable(_ e: Ex) -> Bool {
        switch e.k {
        case .id, .member, .call: return true
        default: return false
        }
    }

    private mutating func closure() throws -> Ex {
        let start = t.range.lowerBound
        let end = matching(i)
        let close = toks[end].range.lowerBound
        i += 1
        var params: [String] = []
        // `x in`, `x, y in`, `(x, y) in`
        var k = i
        var found: [String] = []
        let paren = toks[k].text == "(" && toks[k].kind == .punct
        if paren { k += 1 }
        while toks[k].kind == .ident && toks[k].text != "in" {
            found.append(toks[k].text)
            k += 1
            if paren && toks[k].text == ":" { // (e: Event)
                k += 1
                while k < end && ![",", ")"].contains(toks[k].text) { k += 1 }
            }
            if toks[k].text == "," { k += 1 } else { break }
        }
        if paren && toks[k].text == ")" { k += 1 }
        if toks[k].kind == .ident && toks[k].text == "in" && k < end { params = found; i = k + 1 }
        else if (i..<end).contains(where: { toks[$0].text == "in" && toks[$0].kind == .ident && !toks[i..<$0].contains { $0.text == "{" || $0.text == "for" } }) { throw Unknown() }
        let bodyStart = t.range.lowerBound
        if params.isEmpty {
            // (in its strings and markup too)
            if let n = names(i, end).compactMap({ $0.hasPrefix("$") ? Int($0.dropFirst()) : nil }).max() { params = (0...n).map { "$\($0)" } }
        }
        let outer = noTrailing
        noTrailing = 0
        defer { noTrailing = outer }
        let body = try statements(until: "}")
        try expect("}")
        return Ex(.closure(Closure(params: params, body: body, bodyRange: bodyStart..<close)), start..<last)
    }

    private mutating func primary() throws -> Ex {
        let tok = t
        switch tok.kind {
        case .int: i += 1; return Ex(.int(tok.text.replacingOccurrences(of: "_", with: "")), tok.range)
        case .double: i += 1; return Ex(.double(tok.text.replacingOccurrences(of: "_", with: "")), tok.range)
        case .string: i += 1; return Ex(.string(try interpolated(tok)), tok.range)
        case .jsx: i += 1; return Ex(.jsx(try jsx(tok.jsx!, tok.range)), tok.range)
        case .ident:
            switch tok.text {
            case "true", "false": i += 1; return Ex(.bool(tok.text == "true"), tok.range)
            case "nil", "null": i += 1; return Ex(.null, tok.range)
            case "if" where i == 0 || ["=", "return", "("].contains(toks[i - 1].text): return try ifExpression()
            case "if", "switch", "let", "var", "in", "else", "return", "super", "inout", "func", "case": throw Unknown()
            default:
                if tok.text.hasPrefix("@") || tok.text.hasPrefix("#") { throw Unknown() }
                i += 1
                return Ex(.id(tok.text.trimmingCharacters(in: CharacterSet(charactersIn: "`"))), tok.range)
            }
        case .punct where tok.text == "(":
            i += 1
            let outer = noTrailing
            noTrailing = 0
            defer { noTrailing = outer }
            var items: [Ex] = []
            while !isPunct(")") {
                if t.kind == .ident && at(1).text == ":" && at(1).kind == .punct { throw Unknown() }
                items.append(try expr())
                if !skip(",") { break }
            }
            try expect(")")
            return Ex(items.count == 1 ? .paren(items[0]) : .tuple(items), tok.range.lowerBound..<last)
        case .punct where tok.text == "[":
            i += 1
            let outer = noTrailing
            noTrailing = 0
            defer { noTrailing = outer }
            if isPunct(":") && at(1).text == "]" { i += 2; return Ex(.dict([]), tok.range.lowerBound..<last) }
            var items: [Ex] = []
            var pairs: [(Ex, Ex)] = []
            while !isPunct("]") {
                let e = try expr()
                if skip(":") { pairs.append((e, try expr())) } else { items.append(e) }
                if !skip(",") { break }
            }
            try expect("]")
            if !pairs.isEmpty && !items.isEmpty { throw Unknown() }
            return Ex(pairs.isEmpty ? .array(items) : .dict(pairs), tok.range.lowerBound..<last)
        case .punct where tok.text == "{":
            return try closure()
        case .op where tok.text == "\\" && at(1).text == "." && at(2).kind == .ident: // \.name is { $0.name }
            i += 1
            var e = Ex(.id("$0"), tok.range)
            while isOp(".") && at(1).kind == .ident {
                i += 1
                e = Ex(.member(e, try name(), optional: false), tok.range.lowerBound..<last)
            }
            let r = tok.range.lowerBound..<last
            return Ex(.closure(Closure(params: ["$0"], body: [Stmt(.expr(e), r)], bodyRange: r)), r)
        case .op where tok.text == "." && at(1).kind == .ident:
            i += 1
            return Ex(.dot(try name()), tok.range.lowerBound..<last)
        default:
            throw Unknown()
        }
    }

    /// `if a { x } else { y }` as a value: a ? x : y
    private mutating func ifExpression() throws -> Ex {
        let start = t.range.lowerBound
        i += 1
        var tests: [Ex] = []
        for c in try conditions() { if case .test(let e) = c.k { tests.append(e) } else { throw Unknown() } }
        func value(_ p: inout SwiftParser) throws -> Ex {
            let (body, _) = try p.block()
            guard body.count == 1, case .expr(let e) = body[0].k else { throw Unknown() }
            return e
        }
        let a = try value(&self)
        try expect("else")
        let b = isWord("if") ? try ifExpression() : try value(&self)
        let test = tests.dropFirst().reduce(tests[0]) { Ex(.binary("&&", $0, $1), $0.r.lowerBound..<$1.r.upperBound) }
        return Ex(.ternary(test, a, b), start..<last)
    }

    /// The parts of a string literal.
    private func interpolated(_ tok: Tok) throws -> [Ex.Part] {
        let c = src.chars
        var a = tok.range.lowerBound
        var hashes = 0
        while c[a] == "#" { hashes += 1; a += 1 }
        let multi = a + 5 < tok.range.upperBound && c[a + 1] == "\"" && c[a + 2] == "\""
        a += multi ? 3 : 1
        var end = tok.range.upperBound - hashes - (multi ? 3 : 1)
        if end < a { throw Unknown() }
        var indent = 0
        if multi {
            // Its lines, without the indentation of the closing quotes
            guard c[a] == "\n" else { throw Unknown() }
            while end > a && c[end - 1] != "\n" { end -= 1; indent += 1 }
            a += 1
            end -= 1
            if end < a { return [] }
        }
        var parts: [Ex.Part] = []
        var text = ""
        var lineStart = multi
        while a < end {
            if lineStart {
                lineStart = false
                var k = 0
                while k < indent && a < end && c[a] != "\n" { a += 1; k += 1 }
                continue
            }
            if multi && c[a] == "\n" { lineStart = true }
            if c[a] == "\\" && hashes == 0 {
                let n = c[a + 1]
                a += 2
                switch n {
                case "(":
                    var depth = 1
                    let from = a
                    while a < end {
                        if let e = JsxParser.stringEnd(c, a) { a = e; continue }
                        if c[a] == "(" { depth += 1 } else if c[a] == ")" { depth -= 1; if depth == 0 { break } }
                        a += 1
                    }
                    if !text.isEmpty { parts.append(.text(text)); text = "" }
                    parts.append(.code(try SwiftParser.expression(src, from..<a)))
                    a += 1
                case "n": text.append("\n")
                case "t": text.append("\t")
                case "r": text.append("\r")
                case "\n": lineStart = multi // (a line that goes on)
                case "0": text.append("\0")
                case "u":
                    guard c[a] == "{", let close = c[a...].firstIndex(of: "}"),
                          let code = UInt32(String(c[(a + 1)..<close]), radix: 16), let u = Unicode.Scalar(code) else { throw Unknown() }
                    text.unicodeScalars.append(u)
                    a = close + 1
                default: text.append(n)
                }
            } else if c[a] == "\\" {
                throw Unknown()
            } else {
                text.append(c[a])
                a += 1
            }
        }
        if !text.isEmpty { parts.append(.text(text)) }
        return parts
    }

    private func jsx(_ el: JsxElement, _ r: Range<Int>) throws -> Jsx {
        var attrs: [Jsx.Attr] = []
        for a in el.attributes {
            switch a.kind {
            case .bool: attrs.append(.init(name: a.name, value: .flag, offset: a.offset))
            case .string(let s): attrs.append(.init(name: a.name, value: .text(s), offset: a.offset))
            case .expr(let code):
                let range = a.valueOffset..<(a.valueOffset + Array(code).count)
                let value: Jsx.Value = Html.isEventAttr(a.name)
                    ? .handler(try SwiftParser.handler(src, range))
                    : .code(try SwiftParser.expression(src, range))
                attrs.append(.init(name: a.name, value: value, offset: a.offset))
            }
        }
        var kids: [Jsx.Kid] = []
        for k in el.children {
            switch k {
            case .text(let s, _): kids.append(.text(s))
            case .element(let e): kids.append(.element(try jsx(e, e.offset..<e.endOffset)))
            case .expr(let code, let offset):
                kids.append(.code(try SwiftParser.expression(src, (offset + 1)..<(offset + 1 + Array(code).count))))
            }
        }
        return Jsx(tag: el.tag, attrs: attrs, kids: kids, r: r)
    }
}

// MARK: - What code reads

enum Reads {
    /// The names an expression reads, in its markup too, without those its closures bind.
    static func names(_ e: Ex, handlers: Bool = true) -> [String] {
        var out: [String] = []
        visit(e, bound: [], handlers: handlers) { n, _ in out.append(n) }
        return out
    }

    static func visit(_ e: Ex, bound: Set<String>, handlers: Bool, _ see: (String, Ex) -> Void) {
        func go(_ x: Ex) { visit(x, bound: bound, handlers: handlers, see) }
        switch e.k {
        case .int, .double, .bool, .null, .dot: break
        case .string(let parts): for case .code(let x) in parts { go(x) }
        case .id(let n): if !bound.contains(n) { see(n, e) }
        case .member(let b, _, _): go(b)
        case .call(let f, let args): go(f); args.forEach { go($0.value) }
        case .index(let b, let args, _): go(b); args.forEach { go($0.value) }
        case .unary(_, let x), .force(let x), .trying(_, let x), .paren(let x): go(x)
        case .binary(_, let a, let b), .assign(_, let a, let b): go(a); go(b)
        case .ternary(let a, let b, let c): go(a); go(b); go(c)
        case .array(let xs), .tuple(let xs): xs.forEach(go)
        case .dict(let ps): ps.forEach { go($0.0); go($0.1) }
        case .closure(let c): visit(c.body, bound: bound.union(c.params), handlers: handlers, see)
        case .jsx(let j): visit(j, bound: bound, handlers: handlers, see)
        case .bad(let names): names.filter { !bound.contains($0) }.forEach { see($0, e) }
        }
    }

    static func visit(_ j: Jsx, bound: Set<String>, handlers: Bool, _ see: (String, Ex) -> Void) {
        for a in j.attrs {
            switch a.value {
            case .code(let e): visit(e, bound: bound, handlers: handlers, see)
            case .handler(let h) where handlers:
                visit(h.body, bound: h.param.map { bound.union([$0]) } ?? bound, handlers: handlers, see)
            default: break
            }
        }
        for k in j.kids {
            switch k {
            case .text: break
            case .code(let e): visit(e, bound: bound, handlers: handlers, see)
            case .element(let x): visit(x, bound: bound, handlers: handlers, see)
            }
        }
    }

    static func visit(_ body: [Stmt], bound outer: Set<String>, handlers: Bool, _ see: (String, Ex) -> Void) {
        var bound = outer
        func go(_ e: Ex) { visit(e, bound: bound, handlers: handlers, see) }
        func conds(_ cs: [Cond]) {
            for c in cs {
                switch c.k {
                case .test(let e): go(e)
                case .bind(let n, let e): go(e); bound.insert(n)
                case .bad(let names): names.filter { !bound.contains($0) }.forEach { see($0, Ex(.bad(names: names), c.r)) }
                }
            }
        }
        for s in body {
            switch s.k {
            case .local(let names, _, let v, _): if let v { go(v) }; bound.formUnion(names)
            case .assign(_, let a, let b): go(a); go(b)
            case .ifs(let cs, let a, let b):
                let before = bound
                conds(cs)
                visit(a, bound: bound, handlers: handlers, see)
                bound = before
                if let b { visit(b, bound: bound, handlers: handlers, see) }
            case .guards(let cs, let b):
                visit(b, bound: bound, handlers: handlers, see)
                conds(cs)
            case .ret(let e): if let e { go(e) }
            case .expr(let e): go(e)
            case .function(let n, let ps, _, let b):
                bound.insert(n)
                visit(b, bound: bound.union(ps.map(\.name)), handlers: handlers, see)
            case .forIn(let n, let e, let b): go(e); visit(b, bound: bound.union([n]), handlers: handlers, see)
            case .doCatch(let a, let b):
                visit(a, bound: bound, handlers: handlers, see)
                for c in b { visit(c.body, bound: bound.union([c.name]), handlers: handlers, see) }
            case .other(let names, _, _): names.filter { !bound.contains($0) }.forEach { see($0, Ex(.bad(names: names), s.r)) }
            }
        }
    }

    /// Whether there is markup in an expression, and whether that has event handlers.
    static func markup(_ e: Ex) -> (any: Bool, events: Bool) {
        var any = false
        var events = false
        eachJsx(e) { j in
            any = true
            if j.attrs.contains(where: { if case .handler = $0.value { return true } else { return false } }) { events = true }
        }
        return (any, events)
    }

    static func eachJsx(_ e: Ex, _ see: (Jsx) -> Void) {
        func inJsx(_ j: Jsx) {
            see(j)
            for a in j.attrs { if case .code(let x) = a.value { eachJsx(x, see) } }
            for k in j.kids {
                switch k {
                case .element(let x): inJsx(x)
                case .code(let x): eachJsx(x, see)
                case .text: break
                }
            }
        }
        each(e) { if case .jsx(let j) = $0.k { inJsx(j); return false } else { return true } }
    }

    static func eachJsx(_ body: [Stmt], _ see: (Jsx) -> Void) {
        eachEx(body) { eachJsx($0, see) }
    }

    /// The expressions of statements, not those inside them.
    static func eachEx(_ body: [Stmt], _ f: (Ex) -> Void) {
        func conds(_ cs: [Cond]) {
            for c in cs {
                switch c.k {
                case .test(let e), .bind(_, let e): f(e)
                case .bad: break
                }
            }
        }
        for s in body {
            switch s.k {
            case .local(_, _, let v, _): if let v { f(v) }
            case .assign(_, let a, let b): f(a); f(b)
            case .ifs(let cs, let a, let b): conds(cs); eachEx(a, f); if let b { eachEx(b, f) }
            case .guards(let cs, let b): conds(cs); eachEx(b, f)
            case .ret(let e): if let e { f(e) }
            case .expr(let e): f(e)
            case .function(_, _, _, let b): eachEx(b, f)
            case .forIn(_, let e, let b): f(e); eachEx(b, f)
            case .doCatch(let a, let b): eachEx(a, f); b.forEach { eachEx($0.body, f) }
            case .other: break
            }
        }
    }

    /// e and what is in it, but not in its markup; see returns whether to go on inside.
    static func each(_ e: Ex, _ see: (Ex) -> Bool) {
        guard see(e) else { return }
        switch e.k {
        case .int, .double, .bool, .null, .dot, .id, .jsx, .bad: break
        case .string(let parts): for case .code(let x) in parts { each(x, see) }
        case .member(let b, _, _): each(b, see)
        case .call(let f, let args): each(f, see); args.forEach { each($0.value, see) }
        case .index(let b, let args, _): each(b, see); args.forEach { each($0.value, see) }
        case .unary(_, let x), .force(let x), .trying(_, let x), .paren(let x): each(x, see)
        case .binary(_, let a, let b), .assign(_, let a, let b): each(a, see); each(b, see)
        case .ternary(let a, let b, let c): each(a, see); each(b, see); each(c, see)
        case .array(let xs), .tuple(let xs): xs.forEach { each($0, see) }
        case .dict(let ps): ps.forEach { each($0.0, see); each($0.1, see) }
        case .closure(let c): eachEx(c.body) { each($0, see) }
        }
    }
}
