import Foundation

/// A piece of an SQL statement: a word, a quoted name, a string or another mark. Comments and spaces are left out.
struct SqlToken: Equatable {
    enum Kind { case word, name, string, mark }
    let kind: Kind
    let text: String

    /// A name without its quotes, a word as it is.
    var plain: String {
        guard kind == .name || kind == .string, let close = text.last else { return text }
        return String(text.dropFirst().dropLast()).replacingOccurrences(of: "\(close)\(close)", with: "\(close)", options: .literal)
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
    static func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\"" }

    /// A table's columns as Studio's API has them.
    func describe(_ table: String) throws -> [(name: String, type: String, nullable: Bool, fallback: LynValue, isKey: Bool)] {
        try list("PRAGMA table_info(\(Self.quoted(table)))", keep: .max).rows.map { c in
            let isKey = (c["pk"]?.intValue ?? 0) > 0
            return (c["name"]?.coercedString ?? "", c["type"]?.coercedString ?? "", c["notnull"]?.intValue == 0, c["dflt_value"].map { $0.isNull ? .null : .string($0.coercedString) } ?? .null, isKey)
        }
    }
}
