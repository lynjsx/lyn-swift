import Foundation

// MARK: - JSX AST

public enum JsxAttrKind: Sendable, Equatable {
    case bool
    case string(String)
    case expr(String)
}

public struct JsxAttribute: Sendable, Equatable {
    public let name: String
    public let kind: JsxAttrKind
    public let offset: Int
    /// Where the value's code starts, for `name={code}`.
    public let valueOffset: Int

    public init(name: String, kind: JsxAttrKind, offset: Int, valueOffset: Int = -1) {
        self.name = name
        self.kind = kind
        self.offset = offset
        self.valueOffset = valueOffset
    }

    public var isEvent: Bool {
        Html.isEventAttr(name)
    }

    public var domEventName: String {
        let lower = String(name.dropFirst(2)).lowercased()
        return lower == "doubleclick" ? "dblclick" : lower
    }
}

public indirect enum JsxNode: Sendable, Equatable {
    case text(String, offset: Int)
    case expr(String, offset: Int)
    case element(JsxElement)
}
public typealias JsxChild = JsxNode

public struct JsxElement: Sendable, Equatable {
    public let tag: String              // "" for fragments <>...</>
    public let attributes: [JsxAttribute]
    public let children: [JsxNode]
    public let offset: Int
    public let endOffset: Int

    public var isFragment: Bool { tag.isEmpty }
    public var isComponent: Bool {
        guard let first = tag.first else { return false }
        return first >= "A" && first <= "Z"
    }
}

public struct ExtractedJsx: Sendable {
    public let id: Int
    public let element: JsxElement
    public let startOffset: Int
    public let endOffset: Int
}

public struct JsxExtractionResult: Sendable {
    public let swiftWithPlaceholders: String
    public let trees: [Int: ExtractedJsx]

    public var rewrittenSource: String { swiftWithPlaceholders }
    public var blocks: [Int: JsxElement] {
        var out: [Int: JsxElement] = [:]
        for (k, v) in trees { out[k] = v.element }
        return out
    }
}

/// Full JSX-in-Swift parser for `.lyns` files.
/// Enforces all security and syntax compile errors from `phpeir`:
/// - `srcdoc={...}` forbidden on lowercase HTML elements (H-25)
/// - lowercase `on*={...}` forbidden on lowercase HTML elements (H-25)
/// - `html={...}` with children forbidden
/// - spread attributes `{...}` forbidden
/// - duplicate attribute names, mismatched closing tags, empty `{}` attrs rejected
public enum JsxParser {
    private static let exprStartTokens: Set<String> = [
        "", "return", "throw", "yield", "case", "else", "in",
        "=>", "??", "&&", "||", "=", "(", "[", "{", ",", ";", "?", ":", "!"
    ]

    /// Extracts all top-level JSX elements from a `.lyns` Swift source file, replacing each with
    /// `/*__LYN_JSX_{id}__*/` while preserving line numbers (newlines retained in whitespace padding).
    public static func extractJsx(from source: String, file: String = "<input>") throws -> JsxExtractionResult {
        let chars = Array(source)
        var i = 0
        var out = ""
        var trees: [Int: ExtractedJsx] = [:]
        var nextId = 0
        var lastToken = ""

        while i < chars.count {
            let c = chars[i]
            // Line comment //
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                while i < chars.count && chars[i] != "\n" {
                    out.append(chars[i])
                    i += 1
                }
                continue
            }
            // Block comment /* ... */
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                out.append(chars[i]); out.append(chars[i + 1]); i += 2
                var depth = 1
                while i < chars.count && depth > 0 {
                    if chars[i] == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                        depth += 1; out.append("/*"); i += 2
                    } else if chars[i] == "*" && i + 1 < chars.count && chars[i + 1] == "/" {
                        depth -= 1; out.append("*/"); i += 2
                    } else {
                        out.append(chars[i]); i += 1
                    }
                }
                continue
            }
            // String literal, with what its interpolations hold
            if let end = stringEnd(chars, i) {
                out.append(String(chars[i..<end]))
                i = end
                lastToken = "STRING"
                continue
            }

            // Potential JSX start `<`
            if c == "<" && canStartJsx(afterToken: lastToken, chars: chars, at: i) {
                let start = i
                var parser = Parser(source: source, chars: chars, pos: i, file: file)
                let element = try parser.parseElement()
                let end = parser.pos
                let id = nextId
                nextId += 1
                trees[id] = ExtractedJsx(id: id, element: element, startOffset: start, endOffset: end)
                let newlineCount = chars[start..<end].filter { $0 == "\n" }.count
                out.append("/*__LYN_JSX_\(id)__*/")
                if newlineCount > 0 {
                    out.append(String(repeating: "\n", count: newlineCount))
                }
                i = end
                lastToken = "JSX"
                continue
            }

            // Track previous significant token
            if c.isWhitespace {
                out.append(c); i += 1
                continue
            }
            if c.isLetter || c == "_" {
                let start = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    out.append(chars[i]); i += 1
                }
                lastToken = String(chars[start..<i])
                continue
            }
            if c.isNumber {
                while i < chars.count && (chars[i].isNumber || chars[i] == "." || chars[i] == "_") {
                    out.append(chars[i]); i += 1
                }
                lastToken = "NUMBER"
                continue
            }
            // Two-char operators
            if i + 1 < chars.count {
                let two = String([c, chars[i + 1]])
                if two == "=>" || two == "??" || two == "&&" || two == "||" || two == "->" || two == "==" || two == "!=" || two == "<=" || two == ">=" {
                    out.append(two); i += 2
                    lastToken = two
                    continue
                }
            }
            out.append(c); i += 1
            lastToken = String(c)
        }

        return JsxExtractionResult(swiftWithPlaceholders: out, trees: trees)
    }

    /// The end of the Swift string literal that starts at i (nil: none does): plain, multi-line or raw, and past the
    /// code in its interpolations, which can hold strings of its own.
    static func stringEnd(_ chars: [Character], _ start: Int) -> Int? {
        var i = start
        var hashes = 0
        while i < chars.count && chars[i] == "#" { hashes += 1; i += 1 }
        guard i < chars.count && chars[i] == "\"" else { return nil }
        let multi = i + 2 < chars.count && chars[i + 1] == "\"" && chars[i + 2] == "\""
        let quotes = multi ? 3 : 1
        i += quotes
        func all(_ c: Character, _ n: Int, at p: Int) -> Bool {
            p + n <= chars.count && (p..<(p + n)).allSatisfy { chars[$0] == c }
        }
        while i < chars.count {
            if chars[i] == "\\" && all("#", hashes, at: i + 1) {
                i += 1 + hashes
                if i < chars.count && chars[i] == "(" {
                    var depth = 0
                    while i < chars.count {
                        if let end = stringEnd(chars, i) { i = end; continue }
                        if chars[i] == "(" { depth += 1 } else if chars[i] == ")" { depth -= 1 }
                        i += 1
                        if depth == 0 { break }
                    }
                } else {
                    i += 1
                }
                continue
            }
            if all("\"", quotes, at: i) && all("#", hashes, at: i + quotes) { return i + quotes + hashes }
            if !multi && chars[i] == "\n" { return i }
            i += 1
        }
        return chars.count
    }

    /// Where the code of a string literal's interpolations is.
    static func interpolations(_ chars: [Character], _ r: Range<Int>) -> [Range<Int>] {
        var i = r.lowerBound
        var hashes = 0
        while i < r.upperBound && chars[i] == "#" { hashes += 1; i += 1 }
        var out: [Range<Int>] = []
        while i < r.upperBound {
            guard chars[i] == "\\", i + hashes + 1 < r.upperBound, (1...max(hashes, 1)).allSatisfy({ hashes == 0 || chars[i + $0] == "#" }) else { i += 1; continue }
            i += hashes + 1
            guard chars[i] == "(" else { i += 1; continue }
            let from = i + 1
            var depth = 0
            while i < r.upperBound {
                if let end = stringEnd(chars, i) { i = end; continue }
                if chars[i] == "(" { depth += 1 } else if chars[i] == ")" { depth -= 1 }
                if depth == 0 { break }
                i += 1
            }
            out.append(from..<max(from, min(i, r.upperBound)))
            i += 1
        }
        return out
    }

    /// The element that starts at pos, and where it ends.
    static func parseElement(source: String, chars: [Character], at pos: Int, file: String) throws -> (JsxElement, Int) {
        var p = Parser(source: source, chars: chars, pos: pos, file: file)
        let el = try p.parseElement()
        return (el, p.pos)
    }

    static func canStartJsx(afterToken prev: String, chars: [Character], at index: Int) -> Bool {
        guard exprStartTokens.contains(prev) else { return false }
        guard index + 1 < chars.count else { return false }
        let next = chars[index + 1]
        // Fragment `<>`
        if next == ">" { return true }
        // Tag name: `[A-Za-z_][A-Za-z0-9_-]*` followed by whitespace, `>`, or `/`
        guard (next >= "a" && next <= "z") || (next >= "A" && next <= "Z") || next == "_" else {
            return false
        }
        var j = index + 2
        while j < chars.count {
            let ch = chars[j]
            if (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9") || ch == "_" || ch == "-" {
                j += 1
            } else {
                break
            }
        }
        guard j < chars.count else { return false }
        let afterName = chars[j]
        return afterName.isWhitespace || afterName == ">" || afterName == "/"
    }

    public static func parseElement(_ jsx: String, file: String = "<input>") throws -> JsxElement {
        try parseSingle(jsx, file: file)
    }

    public static func parseSingle(_ jsx: String, file: String = "<input>") throws -> JsxElement {
        let chars = Array(jsx)
        var pos = 0
        while pos < chars.count && chars[pos].isWhitespace { pos += 1 }
        var p = Parser(source: jsx, chars: chars, pos: pos, file: file)
        return try p.parseElement()
    }

    private struct Parser {
        let source: String
        let chars: [Character]
        var pos: Int
        let file: String

        func error(_ message: String, at offset: Int? = nil) -> CompileError {
            let off = offset ?? pos
            let byteOff = String(chars[0..<min(off, chars.count)]).utf8.count
            let (line, col) = lineAndColumn(in: source, byteOffset: byteOff)
            return CompileError(message, file: file, line: line, column: col, offset: byteOff)
        }

        mutating func skipWS() {
            while pos < chars.count && chars[pos].isWhitespace { pos += 1 }
        }

        mutating func parseElement() throws -> JsxElement {
            let start = pos
            guard pos < chars.count && chars[pos] == "<" else {
                throw error("Expected '<' to start JSX element")
            }
            pos += 1

            // Fragment `<>...</>`
            if pos < chars.count && chars[pos] == ">" {
                pos += 1
                let children = try parseChildren(closingTag: "", rawText: false)
                return JsxElement(tag: "", attributes: [], children: children, offset: start, endOffset: pos)
            }

            let tag = try parseTagName()
            let isComponent = tag.first.map { $0 >= "A" && $0 <= "Z" } ?? false
            var attrs: [JsxAttribute] = []
            var seenNames = Set<String>()
            var hasHtmlAttr = false

            while pos < chars.count {
                skipWS()
                guard pos < chars.count else { throw error("Unclosed JSX opening tag <\(tag)>", at: start) }
                if chars[pos] == ">" {
                    pos += 1
                    break
                }
                if chars[pos] == "/" && pos + 1 < chars.count && chars[pos + 1] == ">" {
                    pos += 2
                    return JsxElement(tag: tag, attributes: attrs, children: [], offset: start, endOffset: pos)
                }
                if chars[pos] == "{" {
                    if pos + 3 < chars.count && chars[pos + 1] == "." && chars[pos + 2] == "." && chars[pos + 3] == "." {
                        throw error("Spread attributes ({...}) are not supported in Lyn JSX", at: pos)
                    }
                    throw error("Unexpected '{' in JSX attribute list", at: pos)
                }

                let attrOffset = pos
                let attrName = try parseAttrName()
                let normalizedKey = Html.normalizeAttrName(attrName).lowercased()
                if seenNames.contains(normalizedKey) {
                    throw error("Duplicate JSX attribute '\(attrName)' on <\(tag)>", at: attrOffset)
                }
                seenNames.insert(normalizedKey)
                if normalizedKey == "html" { hasHtmlAttr = true }

                skipWS()
                let kind: JsxAttrKind
                var valueOffset = -1
                if pos < chars.count && chars[pos] == "=" {
                    pos += 1
                    skipWS()
                    guard pos < chars.count else {
                        throw error("Expected attribute value after '\(attrName)='", at: attrOffset)
                    }
                    if chars[pos] == "\"" || chars[pos] == "'" {
                        let str = try parseQuotedString()
                        kind = .string(decodeHtmlEntities(str))
                    } else if chars[pos] == "{" {
                        valueOffset = pos + 1
                        let expr = try parseBracedExpr()
                        if expr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            throw error("Empty expression '{}' for attribute '\(attrName)'", at: attrOffset)
                        }
                        kind = .expr(expr)
                    } else {
                        throw error("Attribute '\(attrName)' value must be quoted or wrapped in {...}", at: pos)
                    }
                } else {
                    kind = .bool
                }

                // H-25 security compile errors on lowercase HTML elements
                if !isComponent {
                    if case .expr = kind {
                        if normalizedKey == "srcdoc" {
                            throw error("Dynamic srcdoc={...} is forbidden on <\(tag)> for XSS safety (use a literal string or src)", at: attrOffset)
                        }
                        if attrName.count >= 3 && attrName.lowercased().hasPrefix("on") && !Html.isEventAttr(attrName) {
                            let rest = attrName.dropFirst(2)
                            let suggestion = "on" + rest.prefix(1).uppercased() + rest.dropFirst()
                            throw error("Lowercase event attribute '\(attrName)={...}' is forbidden; use '\(suggestion)={...}'", at: attrOffset)
                        }
                    }
                }

                attrs.append(JsxAttribute(name: attrName, kind: kind, offset: attrOffset, valueOffset: valueOffset))
            }

            let lowerTag = tag.lowercased()
            if !isComponent && Html.voidElements.contains(lowerTag) {
                return JsxElement(tag: tag, attributes: attrs, children: [], offset: start, endOffset: pos)
            }

            let isRawText = !isComponent && (lowerTag == "style" || lowerTag == "script")
            let children = try parseChildren(closingTag: tag, rawText: isRawText)
            if hasHtmlAttr && !children.isEmpty {
                throw error("Element <\(tag) html={...}> cannot also have children", at: start)
            }
            return JsxElement(tag: tag, attributes: attrs, children: children, offset: start, endOffset: pos)
        }

        mutating func parseTagName() throws -> String {
            let start = pos
            guard pos < chars.count && ((chars[pos] >= "a" && chars[pos] <= "z") || (chars[pos] >= "A" && chars[pos] <= "Z") || chars[pos] == "_") else {
                throw error("Expected JSX tag name")
            }
            while pos < chars.count {
                let c = chars[pos]
                if (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "_" || c == "-" {
                    pos += 1
                } else {
                    break
                }
            }
            return String(chars[start..<pos])
        }

        mutating func parseAttrName() throws -> String {
            let start = pos
            guard pos < chars.count && (chars[pos].isLetter || chars[pos] == "_") else {
                throw error("Expected attribute name")
            }
            while pos < chars.count {
                let c = chars[pos]
                if c.isLetter || c.isNumber || c == "_" || c == "-" || c == ":" {
                    pos += 1
                } else {
                    break
                }
            }
            return String(chars[start..<pos])
        }

        mutating func parseQuotedString() throws -> String {
            let quote = chars[pos]
            let start = pos
            pos += 1
            var out = ""
            while pos < chars.count && chars[pos] != quote {
                if chars[pos] == "\\" && pos + 1 < chars.count {
                    pos += 1
                    switch chars[pos] {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    default: out.append(chars[pos])
                    }
                    pos += 1
                } else {
                    out.append(chars[pos])
                    pos += 1
                }
            }
            guard pos < chars.count && chars[pos] == quote else {
                throw error("Unterminated string literal in JSX attribute", at: start)
            }
            pos += 1
            return out
        }

        mutating func parseBracedExpr() throws -> String {
            let start = pos
            guard pos < chars.count && chars[pos] == "{" else {
                throw error("Expected '{'")
            }
            pos += 1
            var depth = 1
            var prev = ""
            let exprStart = pos
            while pos < chars.count && depth > 0 {
                let c = chars[pos]
                if c == "/" && pos + 1 < chars.count && chars[pos + 1] == "/" {
                    while pos < chars.count && chars[pos] != "\n" { pos += 1 }
                    continue
                }
                if c == "/" && pos + 1 < chars.count && chars[pos + 1] == "*" {
                    pos += 2
                    while pos + 1 < chars.count && !(chars[pos] == "*" && chars[pos + 1] == "/") { pos += 1 }
                    pos = min(chars.count, pos + 2)
                    continue
                }
                if let end = JsxParser.stringEnd(chars, pos) {
                    pos = end
                    prev = "STRING"
                    continue
                }
                // Markup in the expression: its text can hold quotes and braces of its own
                if c == "<" && JsxParser.canStartJsx(afterToken: prev, chars: chars, at: pos) {
                    _ = try parseElement()
                    prev = "JSX"
                    continue
                }
                if c.isWhitespace { pos += 1; continue }
                if c.isLetter || c == "_" || c.isNumber {
                    let from = pos
                    while pos < chars.count && (chars[pos].isLetter || chars[pos].isNumber || chars[pos] == "_") { pos += 1 }
                    prev = String(chars[from..<pos])
                    continue
                }
                if pos + 1 < chars.count, ["=>", "??", "&&", "||"].contains(String([c, chars[pos + 1]])) {
                    prev = String([c, chars[pos + 1]])
                    pos += 2
                    continue
                }
                if c == "{" { depth += 1 }
                else if c == "}" { depth -= 1; if depth == 0 { break } }
                prev = String(c)
                pos += 1
            }
            guard depth == 0 && pos < chars.count else {
                throw error("Unclosed '{' in JSX expression", at: start)
            }
            let expr = String(chars[exprStart..<pos])
            pos += 1
            return expr
        }

        mutating func parseChildren(closingTag: String, rawText: Bool) throws -> [JsxNode] {
            var nodes: [JsxNode] = []
            let closeSeq = "</\(closingTag)>"
            let closeChars = Array(closeSeq)

            while pos < chars.count {
                // Closing tag?
                if chars[pos] == "<" && pos + 1 < chars.count && chars[pos + 1] == "/" {
                    if rawText {
                        if matchesCaseInsensitive(closeChars, at: pos) {
                            pos += closeChars.count
                            return nodes
                        }
                    } else {
                        let closeStart = pos
                        pos += 2
                        if closingTag.isEmpty {
                            guard pos < chars.count && chars[pos] == ">" else {
                                throw error("Expected '</>' to close JSX fragment", at: closeStart)
                            }
                            pos += 1
                            return nodes
                        }
                        let found = try parseTagName()
                        skipWS()
                        guard pos < chars.count && chars[pos] == ">" else {
                            throw error("Expected '>' after closing tag </\(found)", at: closeStart)
                        }
                        pos += 1
                        if found != closingTag {
                            throw error("Mismatched closing tag </\(found)> for <\(closingTag)>", at: closeStart)
                        }
                        return nodes
                    }
                }

                // Child JSX expression `{...}`
                if chars[pos] == "{" {
                    let exprStart = pos
                    let expr = try parseBracedExpr()
                    let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && !(trimmed.hasPrefix("/*") && trimmed.hasSuffix("*/")) {
                        nodes.append(.expr(expr, offset: exprStart))
                    }
                    continue
                }

                // Nested element (not inside rawText `<style>`/`<script>`)
                if !rawText && chars[pos] == "<" {
                    // HTML comment `<!-- ... -->`
                    if pos + 3 < chars.count && chars[pos + 1] == "!" && chars[pos + 2] == "-" && chars[pos + 3] == "-" {
                        pos += 4
                        while pos + 2 < chars.count && !(chars[pos] == "-" && chars[pos + 1] == "-" && chars[pos + 2] == ">") {
                            pos += 1
                        }
                        pos = min(chars.count, pos + 3)
                        continue
                    }
                    let child = try parseElement()
                    nodes.append(.element(child))
                    continue
                }

                // Text segment
                let textStart = pos
                while pos < chars.count {
                    if chars[pos] == "{" { break }
                    if chars[pos] == "<" {
                        if !rawText { break }
                        if matchesCaseInsensitive(closeChars, at: pos) { break }
                    }
                    pos += 1
                }
                let rawSegment = String(chars[textStart..<pos])
                if rawText {
                    if !rawSegment.isEmpty {
                        nodes.append(.text(rawSegment, offset: textStart))
                    }
                } else {
                    let normalized = normalizeJsxText(rawSegment)
                    if !normalized.isEmpty {
                        nodes.append(.text(decodeHtmlEntities(normalized), offset: textStart))
                    }
                }
            }
            let expected = closingTag.isEmpty ? "</>" : "</\(closingTag)>"
            throw error("Unclosed JSX element; expected \(expected)")
        }

        func matchesCaseInsensitive(_ seq: [Character], at index: Int) -> Bool {
            guard index + seq.count <= chars.count else { return false }
            for k in 0..<seq.count {
                if chars[index + k].lowercased() != seq[k].lowercased() { return false }
            }
            return true
        }

        func normalizeJsxText(_ text: String) -> String {
            if !text.contains("\n") && !text.contains("\r") {
                return text
            }
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            var kept: [String] = []
            for (idx, rawLine) in lines.enumerated() {
                var line = String(rawLine)
                if idx > 0 {
                    while let f = line.first, f == " " || f == "\t" { line.removeFirst() }
                }
                if idx < lines.count - 1 {
                    while let l = line.last, l == " " || l == "\t" { line.removeLast() }
                }
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    kept.append(line)
                }
            }
            return kept.joined(separator: " ")
        }

        func decodeHtmlEntities(_ s: String) -> String {
            guard s.contains("&") else { return s }
            return s
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&#039;", with: "'")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
                .replacingOccurrences(of: "&times;", with: "×")
                .replacingOccurrences(of: "&minus;", with: "−")
                .replacingOccurrences(of: "&mdash;", with: "—")
                .replacingOccurrences(of: "&ndash;", with: "–")
                .replacingOccurrences(of: "&hellip;", with: "…")
                .replacingOccurrences(of: "&middot;", with: "·")
                .replacingOccurrences(of: "&copy;", with: "©")
                .replacingOccurrences(of: "&rarr;", with: "→")
                .replacingOccurrences(of: "&larr;", with: "←")
        }
    }
}
