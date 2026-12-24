import Foundation

/// Where `LynPlace.at()` goes in a function: in front of each statement that can fail, so that an error which nobody
/// catches can name its line. Errors in Swift don't say where they are from.
struct PlaceMarks {
    private let src: Src
    /// Offset of a statement, and whether it is what the function returns without the word (`{ try load() }`)
    private(set) var at: [Int: Bool] = [:]

    init(_ f: FuncDecl) {
        src = f.src
        guard let body = try? SwiftParser.statements(src, f.body) else { return }
        list(body, isValue: f.returns != .void && !f.isComponent)
    }

    private func canFail(_ r: Range<Int>) -> Bool {
        ((try? Lexer.tokens(src, r)) ?? []).contains { $0.kind == .ident && ($0.text == "try" || $0.text == "throw") || $0.jsx != nil }
    }

    /// - isValue: a single statement here is the block's value, and must stay the only one
    private mutating func list(_ statements: [Stmt], isValue: Bool) {
        if isValue, statements.count == 1, let s = statements.first {
            switch s.k {
            case .expr: if canFail(s.r) { at[s.r.lowerBound] = true }; return
            case .ret, .guards, .forIn, .doCatch, .function, .assign, .local: break
            case .ifs, .other: // (it may be an expression, unless something in it returns)
                let words = (try? Lexer.tokens(src, s.r)) ?? []
                guard words.first?.text == "throw" || words.contains(where: { $0.kind == .ident && $0.text == "return" }) else { return }
            }
        }
        for s in statements { statement(s) }
    }

    private mutating func statement(_ s: Stmt) {
        guard canFail(s.r) else { return }
        if case .function(_, _, let returns, let body) = s.k { return list(body, isValue: returns != nil && returns != "Void") }
        if case .other = s.k {
            guard let words = try? Lexer.tokens(src, s.r), let first = words.first, first.kind == .ident else { return }
            switch first.text {
            case "throw", "for", "while", "repeat", "do", "defer", "if", "guard", "switch", "let", "var", "return": break
            default: if !words.contains(where: { $0.text == "=" }) { return } // (a type, or something this doesn't know)
            }
            if ["struct", "class", "enum", "extension", "func", "actor", "protocol", "case", "default"].contains(first.text) { return }
            at[s.r.lowerBound] = false
            if ["for", "while", "repeat", "do", "defer", "if", "guard"].contains(first.text) { blocks(words) }
            if first.text == "switch" { cases(words) }
            return
        }
        if !s.isElseIf { at[s.r.lowerBound] = false }
        switch s.k {
        case .ifs(_, let a, let b): list(a, isValue: false); list(b ?? [], isValue: false)
        case .guards(_, let b), .forIn(_, _, let b): list(b, isValue: false)
        case .doCatch(let a, let handlers): list(a, isValue: false); for h in handlers { list(h.body, isValue: false) }
        default: break
        }
    }

    /// The blocks of a statement that the parser keeps as text: each `{ … }` that isn't in brackets.
    private mutating func blocks(_ words: [Tok]) {
        var depth = 0, open: Int?
        for w in words where w.kind == .punct {
            if "([{".contains(w.text) {
                if depth == 0 && w.text == "{" { open = w.range.upperBound }
                depth += 1
            } else if ")]}".contains(w.text) {
                depth -= 1
                if depth == 0, let from = open {
                    inside(from..<w.range.lowerBound)
                    open = nil
                }
            }
        }
    }

    private mutating func inside(_ r: Range<Int>) {
        if !r.isEmpty, let body = try? SwiftParser.statements(src, r) { list(body, isValue: false) }
    }

    /// The code behind each `case …:` of a switch.
    private mutating func cases(_ words: [Tok]) {
        var depth = 0, from: Int?, inLabel = false
        for w in words {
            if w.kind == .punct, "([{".contains(w.text) { depth += 1; continue }
            if w.kind == .punct, ")]}".contains(w.text) {
                depth -= 1
                if depth == 0, let start = from { inside(start..<w.range.lowerBound); from = nil }
                continue
            }
            guard depth == 1 else { continue }
            if w.kind == .ident, w.newline, w.text == "case" || w.text == "default" {
                if let start = from { inside(start..<w.range.lowerBound); from = nil }
                inLabel = true
            } else if inLabel, w.text == ":" {
                from = w.range.upperBound
                inLabel = false
            }
        }
    }
}
