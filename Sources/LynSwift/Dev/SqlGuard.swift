import Foundation

/// A piece of an SQL statement: a word, a quoted name, a string or another mark. Comments and spaces are left out.
struct SqlToken: Equatable {
    enum Kind { case word, name, string, mark }
    let kind: Kind
    let text: String

    /// A name without its quotes, a word as it is.
    var plain: String {
        guard kind == .name || kind == .string, let close = text.last else { return text }
        return String(text.dropFirst().dropLast()).replacingOccurrences(of: "\(close)\(close)", with: "\(close)")
    }

    struct Unclear: Error { let reason: String }

    /// The pieces of `sql`, or why they can't be told for sure.
    static func all(_ sql: String) throws -> [SqlToken] {
        let bytes = Array(sql.utf8)
        func at(_ i: Int) -> UInt8 { i < bytes.count ? bytes[i] : 0 }
        func text(_ r: Range<Int>) -> String { String(decoding: bytes[r], as: UTF8.self) }
        func isWord(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x5F || c >= 0x80 }
        if bytes.contains(0) { throw Unclear(reason: "it contains a NUL byte") }
        var out: [SqlToken] = []
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            if c == 0x20 || (0x09...0x0D).contains(c) { i += 1; continue }
            if c == 0x2D && at(i + 1) == 0x2D { // --
                let end = bytes[i...].firstIndex(of: 0x0A) ?? bytes.count
                if text(i..<end).utf8.dropLast(at(end - 1) == 0x0D ? 1 : 0).contains(0x0D) { throw Unclear(reason: "a comment contains a carriage return") }
                i = end
                continue
            }
            if c == 0x2F && at(i + 1) == 0x2A { // /*
                var end = i + 2
                while end < bytes.count && !(bytes[end] == 0x2A && at(end + 1) == 0x2F) {
                    if bytes[end] == 0x2F && at(end + 1) == 0x2A { throw Unclear(reason: "a comment is nested, not closed, or one that the server runs (/*! */)") }
                    end += 1
                }
                if end >= bytes.count || at(i + 2) == 0x21 { throw Unclear(reason: "a comment is nested, not closed, or one that the server runs (/*! */)") }
                i = end + 2
                continue
            }
            if c == 0x27 || c == 0x22 || c == 0x60 || c == 0x5B { // ' " ` [
                let close: UInt8 = c == 0x5B ? 0x5D : c
                var end = i + 1
                while end < bytes.count && !(bytes[end] == close && (close == 0x5D || at(end + 1) != close)) { end += bytes[end] == close ? 2 : 1 }
                if end >= bytes.count { throw Unclear(reason: "a quote is not closed") }
                out.append(SqlToken(kind: c == 0x27 ? .string : .name, text: text(i..<(end + 1))))
                i = end + 1
                continue
            }
            if isWord(c) {
                var end = i + 1
                while end < bytes.count && (isWord(bytes[end]) || bytes[end] == 0x24) { end += 1 }
                let word = text(i..<end)
                if word.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control }) { throw Unclear(reason: "it has a space outside quotes that is not an ordinary one") }
                out.append(SqlToken(kind: .word, text: word))
                i = end
                continue
            }
            out.append(SqlToken(kind: .mark, text: text(i..<(i + 1))))
            i += 1
        }
        return out
    }
}

/// Which SQL Studio runs without "Allow write queries": one statement that only reads. It says no whenever it isn't sure, and
/// what it lets through still runs on a connection that refuses to write.
enum SqlGuard {
    private static let words = Set("""
        INSERT UPDATE DELETE MERGE UPSERT CREATE DROP ALTER TRUNCATE RENAME ATTACH DETACH VACUUM REINDEX ANALYZE ANALYSE GRANT REVOKE INTO COPY CALL \
        EXEC EXECUTE DO LOCK UNLOCK SET RESET LOAD HANDLER PREPARE BEGIN COMMIT ROLLBACK SAVEPOINT RELEASE UESCAPE
        """.split(separator: " ").map(String.init))
    /// Functions that read or write files, wait, or run code
    private static let functions: Set<String> = ["LOAD_EXTENSION", "LOAD_FILE", "READFILE", "WRITEFILE", "EDIT", "FTS3_TOKENIZER"]
    /// These take a table's or an index's name in parentheses; for the others, parentheses set the value
    private static let pragmasOfTable: Set<String> = [
        "table_info", "table_xinfo", "index_list", "index_info", "index_xinfo", "foreign_key_list", "foreign_key_check", "integrity_check", "quick_check"
    ]
    private static let pragmas: Set<String> = pragmasOfTable.union([
        "database_list", "collation_list", "compile_options", "function_list", "module_list", "pragma_list", "table_list", "user_version", "schema_version",
        "application_id", "page_count", "page_size", "freelist_count", "encoding", "journal_mode", "foreign_keys", "data_version", "auto_vacuum",
        "cache_size", "synchronous", "busy_timeout", "query_only"
    ])

    /// Why `sql` can't run as a read, or nil when it can.
    static func problem(_ sql: String) -> String? {
        var tokens: [SqlToken]
        do { tokens = try SqlToken.all(sql) } catch { return (error as? SqlToken.Unclear)?.reason ?? "it can't be read" }
        while tokens.last?.text == ";" { tokens.removeLast() }
        if tokens.contains(SqlToken(kind: .mark, text: ";")) { return "only one statement at a time" }
        let first = tokens.first?.kind == .word ? tokens[0].text.uppercased() : ""
        if first == "PRAGMA" { return pragmaProblem(Array(tokens.dropFirst())) }
        guard ["SELECT", "WITH", "VALUES", "EXPLAIN"].contains(first) else { return "a read starts with SELECT, WITH, VALUES, EXPLAIN or PRAGMA" }
        for (i, t) in tokens.enumerated() {
            let upper = t.plain.trimmingCharacters(in: .whitespaces).uppercased()
            // (SQLite reads 1INTO as 1 INTO)
            if t.kind == .word, i > 0, let word = [upper, String(upper.drop { $0.isNumber })].first(where: words.contains) { return "\(word) is not for reading" }
            if t.kind == .word || t.kind == .name, i + 1 < tokens.count, tokens[i + 1].text == "(", functions.contains(upper) { return "\(upper)() does more than read the database" }
        }
        return nil
    }

    private static func pragmaProblem(_ given: [SqlToken]) -> String? {
        var tokens = given
        if tokens.count > 1 && tokens[1].text == "." { tokens.removeFirst(2) } // main.
        let name = tokens.first?.text.lowercased() ?? ""
        guard tokens.first?.kind == .word, pragmas.contains(name) else { return "PRAGMA \(name) is not one of those that only read" }
        let rest = tokens.dropFirst().map { $0 }
        if rest.isEmpty { return nil }
        let ofTable = rest.count == 3 && rest[0].text == "(" && rest[1].kind != .mark && rest[2].text == ")" && pragmasOfTable.contains(name)
        return ofTable ? nil : "PRAGMA \(name) would set a value"
    }

    /// The column that each binding of `sql` is compared with or written to, in the order of the bindings; nil where it isn't
    /// known. `columns` says which columns a table has, for an INSERT that doesn't name them.
    static func bindingColumns(_ sql: String, columns: (String) -> [String]) -> [String?] {
        guard let tokens = try? SqlToken.all(sql) else { return [] }
        var out: [String?] = []
        var named: [String: Int] = [:]
        func add(_ column: String?, _ parameter: String) {
            // ?2 is the second binding, wherever it stands; :name is one binding, however often it stands
            var index = out.count
            if let n = Int(parameter.dropFirst()), n > 0, n < 10_000 { index = n - 1 } else if parameter.count > 1 { index = named[parameter] ?? out.count; named[parameter] = index }
            while out.count <= index { out.append(nil) }
            if out[index] == nil { out[index] = column }
        }
        func word(_ i: Int) -> String { i < tokens.count && i >= 0 && tokens[i].kind == .word ? tokens[i].text.uppercased() : "" }
        func isName(_ i: Int) -> Bool { i >= 0 && i < tokens.count && (tokens[i].kind == .name || tokens[i].kind == .word && tokens[i].text.first?.isNumber == false && !keywords.contains(tokens[i].text.uppercased())) }
        func text(_ i: Int) -> String { i >= 0 && i < tokens.count ? tokens[i].text : "" }

        // INSERT INTO table (a, b) VALUES (?, 1), (…): the n-th value of a row goes to the n-th column
        var into: [String] = [], valuesAt = Int.max
        if let i = tokens.indices.first(where: { word($0) == "INTO" }), ["INSERT", "REPLACE"].contains(word(0)) || word(0) == "WITH" {
            var at = i + 1
            if text(at + 1) == "." { at += 2 }
            let table = at < tokens.count ? tokens[at].plain : ""
            at += 1
            if word(at) == "AS" { at += 2 }
            if text(at) == "(" {
                at += 1
                while at < tokens.count && tokens[at].text != ")" { if tokens[at].text != "," { into.append(tokens[at].plain) }; at += 1 }
                at += 1
            } else { into = columns(table) }
            if word(at) == "VALUES" { valuesAt = at }
        }

        var depth = 0, position = 0
        var compared: (column: String, depth: Int)?, between = false
        for i in tokens.indices {
            let t = tokens[i]
            let inValues = i > valuesAt
            switch t.text {
            case "(": depth += 1; if inValues && depth == 1 { position = 0 }
            case ")": depth -= 1
            case ",": if inValues && depth == 1 { position += 1 } else if let c = compared, depth <= c.depth { compared = nil }
            case "?", ":", "@", "$":
                guard t.kind == .mark else { break }
                let isPlain = t.text == "?" && !(i + 1 < tokens.count && tokens[i + 1].kind == .word && Int(tokens[i + 1].text) != nil)
                let parameter = t.text + (isPlain ? "" : text(i + 1))
                let after = i + (isPlain ? 1 : 2)
                if inValues { add(position < into.count ? into[position] : nil, parameter); break }
                // `? = column`
                let operators = ["=", "<", ">", "!"]
                if compared == nil, operators.contains(text(after)), let n = [after + 1, after + 2].first(where: { !operators.contains(text($0)) }), isName(n) {
                    add(text(n + 1) == "." ? tokens[min(n + 2, tokens.count - 1)].plain : tokens[n].plain, parameter)
                } else { add(compared?.column, parameter) }
            default:
                let upper = word(i)
                if inValues && depth == 0 && (upper == "ON" || upper == "RETURNING") { valuesAt = .max }
                if upper == "BETWEEN" { between = true } else if upper == "AND" && between { between = false } else if ["AND", "OR", "WHERE", "SET", "HAVING", "LIMIT", "OFFSET", "ORDER", "GROUP", "WHEN", "THEN", "ELSE", "SELECT", "FROM"].contains(upper) { compared = nil }
                guard isName(i) else { break }
                let next = word(i + 1) == "NOT" ? word(i + 2) : word(i + 1)
                if ["=", "<", ">", "!"].contains(text(i + 1)) || ["LIKE", "GLOB", "IN", "IS", "BETWEEN", "REGEXP", "MATCH"].contains(next) { compared = (t.plain, depth) }
            }
        }
        return out
    }

    private static let keywords: Set<String> = ["AND", "OR", "NOT", "WHERE", "SET", "SELECT", "FROM", "VALUES", "IN", "LIKE", "IS", "NULL", "BETWEEN", "LIMIT", "OFFSET", "ON", "BY", "AS", "CASE", "WHEN", "THEN", "ELSE", "END"]
}

extension DbConnection {
    /// Rows as Studio shows them, with their columns in order: the first `keep`, and how many there are.
    struct Listing { let columns: [String]; let rows: [LynValue]; let count: Int }

    /// Reads for Studio: on this connection, which refuses to write meanwhile and is as it was afterwards.
    func readOnly(_ sql: String, _ bindings: [LynValue] = [], keep: Int) throws -> Listing {
        try exclusively {
            let before = try query("PRAGMA query_only").first?["query_only"]?.intValue ?? 0
            _ = try query("PRAGMA query_only = 1")
            defer { _ = try? query("PRAGMA query_only = \(before)") }
            return try list(sql, bindings, keep: keep)
        }
    }

    /// A name in quotes, whatever is in it: `order-items`, `select`, one with a quote.
    static func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// A table's columns as Studio's API has them.
    func describe(_ table: String) throws -> [(name: String, type: String, nullable: Bool, fallback: LynValue, isKey: Bool)] {
        try list("PRAGMA table_info(\(Self.quoted(table)))", keep: .max).rows.map { c in
            let isKey = (c["pk"]?.intValue ?? 0) > 0
            return (c["name"]?.coercedString ?? "", c["type"]?.coercedString ?? "", c["notnull"]?.intValue == 0, c["dflt_value"].map { $0.isNull ? .null : .string($0.coercedString) } ?? .null, isKey)
        }
    }
}
