import Foundation

/// Tells which columns the values of a statement belong to: those a value is stored in or compared with. The profiler hides
/// the values of sensitive ones. It reads the statement's words, not its grammar: a value belongs to every column of its
/// expression, on both sides of the `=` (`COALESCE(token, '') = ?`), and to all those of a comparison of several
/// (`(token, id) = (?, ?)`). Where it can't tell, it says so (`unknown`), and the value is treated as one that could be a
/// secret. (lyn-php reads them in the same way, with the same tests; this one knows SQLite's names and parameters.)
struct SqlPlaceholders {
    /// Stands for a column whose name the statement doesn't tell, as in `INSERT INTO users SELECT ?, ?`.
    static let unknown = "?"
    /// Longer statements aren't read (a request must not wait for its profile), nor are those with more brackets in one another.
    private static let longest = 200_000, deepest = 500
    /// A longer text isn't looked at for the name of a secret.
    private static let longestName = 200
    /// An expression with more columns than this has `unknown` for the rest.
    private static let most = 50

    /// The columns of each value, in the order they are bound. What a statement says nothing of has none; all are unknown
    /// when it can't be read, or is wrong.
    /// - tableColumns: the columns of a table, for an INSERT that doesn't name them
    static func columns(_ sql: String, count: Int, tableColumns: (String) -> [String] = { _ in [] }) -> [[String]] {
        let none = Array(repeating: [unknown], count: count)
        guard sql.utf8.count <= longest, let tokens = tokens(sql) else { return none }
        return withoutActuallyEscaping(tableColumns) { table in
            var reader = SqlPlaceholders(tokens: tokens, tableColumns: table)
            guard var found = reader.read() else { return none }
            if found.count < count { found += none[found.count...] }
            return Array(found[..<count])
        }
    }

    // MARK: Words

    private enum Kind { case text, quoted, word, place, rest }
    private struct Token {
        let kind: Kind
        /// Of a name in quotes: without them. Of a text: with them, when it is short
        let text: String
        /// Of a word or a sign: in capitals
        let says: String
    }

    /// The pieces of a statement; nil when a quote isn't closed.
    private static func tokens(_ sql: String) -> [Token]? {
        let b = Array(sql.utf8), n = b.count
        func at(_ i: Int) -> UInt8 { i < n ? b[i] : 0 }
        func text(_ r: Range<Int>) -> String { String(decoding: b[r], as: UTF8.self) }
        func isDigit(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) }
        func starts(_ c: UInt8) -> Bool { (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x5F || c >= 0x80 }
        func isIn(_ c: UInt8) -> Bool { starts(c) || isDigit(c) || c == 0x24 }
        var out: [Token] = [], i = 0
        while i < n {
            let c = b[i]
            var end = i + 1
            defer { i = end }
            if c == 0x20 || (0x09...0x0D).contains(c) { continue }
            if c == 0x2D && at(i + 1) == 0x2D { // --
                while end < n && b[end] != 0x0A { end += 1 }
            } else if c == 0x2F && at(i + 1) == 0x2A { // /*
                end = i + 2
                while end < n && !(b[end] == 0x2A && at(end + 1) == 0x2F) { end += 1 }
                end = min(n, end + 2)
            } else if c == 0x27 || c == 0x22 || c == 0x60 || c == 0x5B { // ' " ` [
                let close: UInt8 = c == 0x5B ? 0x5D : c
                while end < n && !(b[end] == close && (close == 0x5D || at(end + 1) != close)) { end += b[end] == close ? 2 : 1 }
                if end >= n { return nil }
                end += 1
                let q = String(decoding: [close], as: UTF8.self)
                out.append(c == 0x27 ? Token(kind: .text, text: end - i <= longestName ? text(i..<end) : "", says: "") : Token(kind: .quoted, text: text((i + 1)..<(end - 1)).replacingOccurrences(of: q + q, with: q), says: ""))
            } else if starts(c) {
                while end < n && isIn(b[end]) { end += 1 }
                let word = text(i..<end)
                out.append(Token(kind: .word, text: word, says: word.uppercased()))
            } else if c == 0x3F || (c == 0x3A || c == 0x40 || c == 0x24) && isIn(at(i + 1)) { // ? ?2 :name @name $name
                while end < n && (c == 0x3F ? isDigit(b[end]) : isIn(b[end])) { end += 1 }
                out.append(Token(kind: .place, text: text(i..<end), says: ""))
            } else {
                if isDigit(c) { while end < n && (isIn(b[end]) || b[end] == 0x2E) { end += 1 } }
                out.append(Token(kind: .rest, text: "", says: text(i..<end)))
            }
        }
        return out
    }

    private enum Does { case any, query, tables, nothing }
    /// Words that aren't columns. Those of the first three lists begin another expression: `any` anywhere; `query` only as a
    /// part of a query; `tables` as that, and what follows is where the rows come from.
    private static let words: [String: Does] = {
        var all: [String: Does] = [:]
        for (does, list) in [
            (Does.any, "AND OR WHERE ON HAVING SELECT LIMIT OFFSET ORDER GROUP PARTITION RETURNING UNION INTERSECT EXCEPT UPDATE DELETE VALUES WHEN THEN ELSE"),
            (.query, "SET WINDOW"), (.tables, "FROM JOIN USING WITH"),
            (.nothing, "LIKE IN BETWEEN IS REGEXP GLOB MATCH NOT NULL ALL DISTINCT AS TRUE FALSE DEFAULT ESCAPE COLLATE BY ASC DESC RECURSIVE END ISNULL NOTNULL")
        ] { for w in list.split(separator: " ") { all[String(w)] = does } }
        return all
    }()
    /// The words between INSERT and the table.
    private static let beforeTable: Set<String> = ["OR", "REPLACE", "IGNORE", "ROLLBACK", "ABORT", "FAIL", "INTO"]

    // MARK: What is read

    /// Names in the order they came, each with the number of the bracket in the expression that it is from: 0 none (it is the
    /// expression's own), -1 several.
    private struct Names {
        private(set) var list: [(name: String, from: Int)] = []
        var isEmpty: Bool { list.isEmpty }
        mutating func add(_ given: String, _ bracket: Int) {
            var name = given
            if let i = list.firstIndex(where: { $0.name == name }) { if list[i].from != bracket { list[i].from = -1 }; return }
            if list.count >= SqlPlaceholders.most { name = SqlPlaceholders.unknown }
            if let i = list.firstIndex(where: { $0.name == name }) { if list[i].from != bracket { list[i].from = -1 }; return }
            list.append((name, bracket))
        }
        mutating func putFirst(_ name: String) {
            list.removeAll { $0.name == name }
            list.insert((name, 0), at: 0)
        }
    }

    /// An expression that holds a placeholder or a bracket.
    private struct Expression {
        var names = Names()
        /// The expression its bracket is a part of, and that bracket's number
        var within: Int?, bracket = 0
        /// Whether it takes over only the columns from other brackets there
        var seesBrackets = false
    }

    /// An open bracket (the statement itself is the first), and the expression in it that is read now.
    private struct Open {
        var isCase = false
        var isRow = false
        var number = 0
        var within: Int?
        /// When it is one of a query's tables: the word before them
        var source: String?
        var isQuery = false
        /// The columns whose values it stands for
        var given = Names()
        /// The columns that the SELECT in it is stored in
        var into: [String]?
        /// The columns of a row's values, or where they will be told; and which value comes now
        var list: List?
        var item = 0
        /// The expression that the WHENs of `CASE a WHEN …` are compared with
        var kept: Kept?
        // the expression that is read now
        var names = Names(), places: [Int] = [], at: Int?
        var between = false, gives = false, fresh = false
        var tables: String?
    }
    private enum List { case names([String?]), later(Int) }
    private struct Kept { var names = Names(), places: [Int] = [], at: Int?; var isEmpty: Bool { names.isEmpty && places.isEmpty && at == nil } }

    private let tokens: [Token]
    private let tableColumns: (String) -> [String]
    /// The value that each placeholder stands for, and the expression it is in
    private var values: [Int] = [], places: [Int] = []
    private var named: [String: Int] = [:], mostValue = 0
    private var expressions: [Expression?] = []
    /// The expressions that are alike: a statement may have thousands of placeholders
    private var alike: [String: Int] = [:]
    private var open: [Open] = []
    private var brackets = 0, rowsInRows = 0
    private var isTooDeep = false
    /// Whether something is where it can't be: a bracket or CASE that ends without a beginning or the other way round, or a query's word in a CASE
    private var isBroken = false
    /// The columns that another name stands for: `SELECT token AS t`
    private var aliases: [String: Names] = [:]
    /// The columns that are told after the rows: `WITH source (id, token) AS (VALUES (?, ?))` has them before
    private var later: [[String?]] = []

    private init(tokens: [Token], tableColumns: @escaping (String) -> [String]) { self.tokens = tokens; self.tableColumns = tableColumns }

    private var top: Open {
        get { open[open.count - 1] }
        _modify { yield &open[open.count - 1] }
    }

    /// Whether token `i` is this word or sign (not in quotes).
    private func isToken(_ i: Int, _ text: String) -> Bool { i >= 0 && i < tokens.count && tokens[i].says == text }

    private mutating func read() -> [[String]]? {
        push(isCase: false, isStatement: true)
        var i = 0
        while i < tokens.count && !isTooDeep { i = token(i) + 1 }
        if isTooDeep || isBroken || open.count > 1 { return nil }
        endOfExpression()
        return result()
    }

    /// Reads token `i` and returns the last one that was read with it.
    private mutating func token(_ i: Int) -> Int {
        let t = tokens[i]
        switch t.kind {
        case .place: place(t.text)
        case .quoted, .word: return word(i)
        case .text:
            // The key of a secret in JSON: data->>'token' = ?, json_set(data, '$.token', ?)
            if !t.text.isEmpty && Redactor.isSensitive(t.text) { top.names.add(t.text, 0) }
        case .rest:
            switch t.says {
            case "(": push()
            case ")":
                isBroken = isBroken || open.count == 1
                pop()
            case "," where top.isQuery: endOfExpression(); top.item += 1
            case ";":
                isBroken = isBroken || open.count > 1
                clause("")
                top.into = nil
            case "*" where (isToken(i - 1, ".") || isToken(i - 1, ",") || isToken(i - 1, "SELECT") || isToken(i - 1, "DISTINCT") || isToken(i - 1, "ALL")):
                top.names.add(Self.unknown, 0) // (SELECT * FROM t) = ?
                if top.list != nil { top.list = .names([]) } // SELECT u.*, ?: how many columns come before it isn't known
            default: break
            }
        }
        return i
    }

    /// ? is the value after the last one so far, ?2 the second, and :name one value however often it stands.
    private mutating func place(_ text: String) {
        let value: Int
        if text == "?" { value = mostValue }
        else if text.hasPrefix("?") { value = max(0, min(Int(text.dropFirst()) ?? 1, 65_536) - 1) }
        else { value = named[text] ?? mostValue; named[text] = value }
        mostValue = max(mostValue, value + 1)
        top.places.append(values.count)
        values.append(value)
        places.append(0)
    }

    private mutating func word(_ i: Int) -> Int {
        let t = tokens[i], says = t.says
        let does = t.kind == .quoted ? nil : Self.words[says]
        if says == "INSERT" || says == "REPLACE" { return insert(i) }
        if says == "VALUES" && isToken(i + 1, "(") { return values(i) }
        if says == "CASE" {
            push(isCase: true)
            // CASE a WHEN …: what a is compared with is one expression with it
            top.kept = isToken(i + 1, "WHEN") ? nil : Kept()
        } else if says == "END" && top.isCase {
            pop()
        } else if does == nil || does == .nothing {
            if says == "BETWEEN" { top.between = true }
            // (a name before a bracket is a function's, one before a dot a table's)
            if does == nil && !isToken(i + 1, "(") && !isToken(i + 1, ".") {
                if top.isQuery && top.tables == nil && !top.names.isEmpty && isToken(i - 1, "AS") {
                    for (name, _) in top.names.list { aliases[t.text.uppercased(), default: Names()].add(name, 0) }
                }
                top.names.add(t.text, 0)
                top.fresh = false
            } else if does == nil && isToken(i + 1, "(") && Redactor.isSensitive(t.text) {
                top.names.add(t.text, 0) // set_password(?, ?)
            }
        } else if says == "AND" && top.between {
            top.between = false // BETWEEN ? AND ?
        } else if top.isCase && ["WHEN", "THEN", "ELSE"].contains(says) {
            when(says)
        } else if says == "AND" || says == "OR" {
            endOfExpression()
        } else if (does == .any || top.isQuery) && !(says == "FROM" && isToken(i - 1, "DISTINCT")) && (says != "WITH" || top.names.isEmpty && top.places.isEmpty) || says == "WITH" && top.fresh {
            clause(says)
        }
        return i
    }

    /// What begins with one of a query's words.
    private mutating func clause(_ word: String) {
        endOfExpression()
        isBroken = isBroken || top.isCase
        top.isQuery = top.isQuery || ["SELECT", "WITH", "UPDATE", "DELETE", "VALUES"].contains(word)
        top.gives = word == "SELECT" || word == "VALUES" || !top.isQuery
        top.list = word == "SELECT" ? top.into.map { .names($0) } : nil
        top.item = 0
        top.tables = Self.words[word] == .tables ? word : nil
        top.fresh = ["UNION", "INTERSECT", "EXCEPT"].contains(word)
    }

    /// CASE [a] WHEN … THEN … ELSE …: its value is one after THEN or ELSE, the others are only looked at.
    private mutating func when(_ word: String) {
        if let kept = top.kept {
            if word == "WHEN" && !kept.isEmpty {
                endOfExpression()
                (top.names, top.places, top.at) = (kept.names, kept.places, kept.at)
                top.kept = Kept()
            } else if word != "WHEN" && !top.gives {
                top.kept = Kept(names: top.names, places: top.places, at: top.at)
                (top.names, top.places, top.at) = (Names(), [], nil)
            } else if word != "WHEN" { endOfExpression() }
        } else { endOfExpression() }
        top.gives = word != "WHEN"
    }

    private mutating func push(isCase: Bool = false, row: List? = nil, isStatement: Bool = false) {
        if open.count > Self.deepest { isTooDeep = true; return }
        brackets += 1
        var new = Open(isCase: isCase, isRow: row != nil, number: brackets, isQuery: isStatement || row != nil, list: row, gives: !isCase && row == nil && !isStatement, fresh: !isCase && row == nil)
        if !open.isEmpty {
            if top.at == nil { expressions.append(nil); top.at = expressions.count - 1 }
            new.within = top.at
            new.source = top.tables ?? (top.isQuery && row == nil ? nil : top.source)
            new.into = !isCase && row == nil && top.fresh ? top.into : nil
        }
        if isStatement { new.fresh = false }
        open.append(new)
    }

    private mutating func pop() {
        guard open.count > 1 else { return }
        endOfExpression()
        if let kept = top.kept, !kept.isEmpty {
            (top.names, top.places, top.at) = (kept.names, kept.places, kept.at)
            top.gives = false
            endOfExpression()
        }
        let closed = open.removeLast()
        for (name, _) in closed.given.list { top.names.add(name, closed.number) } // LOWER(token) = ?
        top.fresh = false
    }

    private mutating func endOfExpression() {
        if top.gives { for (name, _) in top.names.list { top.given.add(name, 0) } }
        if !top.places.isEmpty || top.at != nil {
            var names = top.names
            if top.tables != nil && top.at != nil { names.add(Self.unknown, 0) } // FROM json_each(?) AS new
            // A value of a query that is one of the tables of another: where that puts it isn't followed
            let isValue = top.source != nil && top.isQuery && (top.list != nil || top.gives)
            if isValue { names.putFirst(Self.unknown) }
            switch top.list {
            case .later(let n)?: names.putFirst("\0\(n) \(top.item)")
            case .names(let list)?: names.putFirst((top.item < list.count ? list[top.item] : nil) ?? Self.unknown)
            case nil: break
            }
            let e = Expression(
                names: names, within: top.source != nil && top.isQuery && !isValue ? nil : top.within,
                bracket: top.given.isEmpty && !top.isCase ? 0 : top.number, seesBrackets: isValue
            )
            if let at = top.at { expressions[at] = e } else {
                let key = "\(e.within ?? -1) \(e.bracket) \(e.seesBrackets)\0" + names.list.map(\.name).joined(separator: "\0")
                let at = alike[key] ?? expressions.count
                if at == expressions.count { expressions.append(e); alike[key] = at }
                top.at = at
            }
            for p in top.places { places[p] = top.at! }
        }
        (top.names, top.places, top.at) = (Names(), [], nil)
        (top.between, top.fresh) = (false, false)
    }

    private func result() -> [[String]] {
        var around: [Names] = [], known: [String: Names] = [:], columns: [[String]] = []
        for e in expressions {
            let e = e ?? Expression()
            var outside = Names()
            if let within = e.within, let outer = expressions[within]?.names { // (what a bracket is in has a lower number)
                let bracket = outer.list.contains { $0.from == e.bracket } ? e.bracket : 0
                let key = "\(within) \(bracket) \(e.seesBrackets)"
                if let had = known[key] { outside = had } else {
                    // Without what the others have from this bracket itself: in (a = ? OR token = ?) the first value isn't the token
                    outside = around[within]
                    for (name, from) in outer.list where (bracket == 0 || from != bracket) && (!e.seesBrackets || from != 0) { outside.add(name, 0) }
                    known[key] = outside
                }
            }
            around.append(outside)
            var all = Names(), next = 0
            for (name, _) in outside.list + e.names.list { all.add(told(name), 0) }
            while next < all.list.count && !aliases.isEmpty {
                for (name, _) in aliases[all.list[next].name.uppercased()]?.list ?? [] { all.add(name, 0) }
                next += 1
            }
            columns.append(all.list.map(\.name))
        }
        // (a number that stands nowhere: ?3 alone has two values before it)
        let used = Set(values)
        var out = (0..<mostValue).map { used.contains($0) ? [String]() : [Self.unknown] }
        for (i, value) in values.enumerated() {
            let mine = columns[places[i]]
            if out[value].isEmpty { out[value] = mine } else { out[value] += mine.filter { !out[value].contains($0) } }
        }
        return out
    }

    /// (a name that came after the rows, in its place)
    private func told(_ name: String) -> String {
        guard name.hasPrefix("\0") else { return name }
        let numbers = name.dropFirst().split(separator: " ").compactMap { Int($0) }
        guard numbers.count == 2, numbers[1] < later[numbers[0]].count else { return Self.unknown }
        return later[numbers[0]][numbers[1]] ?? Self.unknown
    }

    /// INSERT [OR …] INTO table [AS alias] [(columns)], then VALUES (…), (…), or SELECT …
    private mutating func insert(_ at: Int) -> Int {
        var i = at + 1
        if isToken(i, "(") { return at } // the function REPLACE(…)
        while i < tokens.count && tokens[i].kind == .word && Self.beforeTable.contains(tokens[i].says) { i += 1 }
        while isToken(i + 1, ".") { i += 2 } // schema.table
        let table = i < tokens.count ? tokens[i].text : ""
        i += isToken(i + 1, "AS") ? 3 : 1
        let given = names(i)
        let columns = given?.names ?? tableColumns(table).map { $0 }
        i = given?.after ?? i
        top.isQuery = true
        (top.source, top.within) = (nil, nil) // (WITH x AS (INSERT …): the values are stored, whatever x is used for)
        if isToken(i, "VALUES") { return rows(i + 1, .names(columns)) }
        clause("")
        top.fresh = true
        top.into = columns.map { $0 ?? Self.unknown }
        return i - 1
    }

    /// Rows of values from token `i` on. Returns the last token.
    private mutating func rows(_ from: Int, _ columns: List) -> Int {
        // (this calls itself for rows in rows, on a request's small stack)
        rowsInRows += 1
        defer { rowsInRows -= 1 }
        if rowsInRows > 30 { isTooDeep = true; return from }
        clause("VALUES")
        let depth = open.count
        var i = from
        while isToken(i, "(") {
            push(row: columns)
            if isTooDeep { return i }
            i += 1
            while i < tokens.count && !isTooDeep && !(isToken(i, ")") && open.count == depth + 1) { i = token(i) + 1 }
            if isTooDeep { return i }
            isBroken = isBroken || i >= tokens.count
            while open.count > depth { pop() }
            guard isToken(i + 1, ",") else { return i }
            i += 2
        }
        return i - 1
    }

    /// VALUES that aren't an INSERT's: `(VALUES (?, ?)) AS source (id, token)`
    private mutating func values(_ i: Int) -> Int {
        if let into = top.into { return rows(i + 1, .names(into)) }
        let number = later.count
        later.append([])
        let end = rows(i + 1, .later(number))
        if !isTooDeep, isToken(end + 1, ")"), let names = names(end + (isToken(end + 2, "AS") ? 4 : 3)) {
            later[number] = names.names
            pop()
            return names.after - 1
        }
        return end
    }

    /// The names in the bracket at `i`, and what comes after it; nil when it isn't a list of names.
    private func names(_ from: Int) -> (names: [String?], after: Int)? {
        guard isToken(from, "(") else { return nil }
        var names: [String?] = [nil], i = from + 1
        while i < tokens.count && !isToken(i, ")") {
            let t = tokens[i]
            if t.kind == .word || t.kind == .quoted, names[names.count - 1] == nil { names[names.count - 1] = t.text }
            else if isToken(i, ",") { names.append(nil) } else { return nil }
            i += 1
        }
        return (names, i + 1)
    }
}
