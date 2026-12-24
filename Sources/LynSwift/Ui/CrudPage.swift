import Foundation

/// The page that `lyns make:crud` and Studio's CRUD generator write: it finds, adds, changes and deletes the rows of a table.
struct CrudPage {
    /// The longest name of a table or column (it is in the page dozens of times), and the most fields of a page
    static let maxName = 128, maxFields = 200

    let component: String
    let path: String
    let table: String
    let source: String
    let file: String
    enum Access { case everyone, signedIn, admins }
    let access: Access
    /// Whether the database has the table
    let isThere: Bool

    /// - model: a model's name (Post, BlogPost) or a table's. A table that is there is used as it is, whatever its name.
    /// - fields: what the form asks for, as (name, type), where the type may end with `:nullable`. Empty: the table's columns.
    /// - guardsAccounts: the table of the accounts is for admins, also with isPublic
    /// - virtual: one list that scrolls instead of pages
    /// - makesTable: asked for a table that isn't there: whether a migration is written for it
    init(model given: String, fields: [(name: String, type: String)], pagesDir: String, fileExtension: String, isPublic: Bool, guardsAccounts: Bool = false, virtual: Bool, makesTable: (String) -> Bool = { _ in false }) throws {
        for name in [given] + fields.map(\.name) where name.utf8.count > Self.maxName {
            throw LynFrameworkError("A name is \(name.utf8.count) characters long: \(Self.maxName) is the most")
        }
        guard fields.count <= Self.maxFields else { throw LynFrameworkError("A page for \(fields.count) fields: \(Self.maxFields) is the most") }

        let model = given.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = model.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        let tables = Db.isConnected() ? try Db.connection().tables() : []
        guard letters.first?.isLetter ?? false else { throw LynFrameworkError("'\(model)' isn't a model's name: Post, or a table's: blog_posts") }

        // A table's own name is that table. Post and posts are the table posts, or the table post if that is there
        let snake = Self.snake(letters), single = Self.singular(letters), many = Self.plural(single)
        let wanted = [snake, Self.snake(many), Self.snake(single), snake.filter { $0 != "_" }]
        let there = tables.contains(model) ? model : wanted.lazy.compactMap { w in tables.first { $0.lowercased() == w } }.first
        let table = there ?? (model.contains("_") ? model.lowercased() : Self.table(of: letters))
        guard Self.isPlain(table) else {
            throw LynFrameworkError("The generator can't write a page for the table '\(table)': its name may only have letters, digits and underscores")
        }
        let name = single, plural = many == single ? single + "List" : many

        var all: [Field] = []
        var stamps: [(column: String, code: String)] = [], hidden: [(name: String, needed: Bool)] = []
        let columns = there == nil ? [] : try Db.connection().describe(table)
        let id = columns.first { $0.name == "id" }
        if there != nil && id == nil { throw LynFrameworkError("The table '\(table)' has no column 'id', which the page finds its rows by") }
        if fields.isEmpty {
            guard there != nil else {
                throw LynFrameworkError("There is no table '\(table)' to read the columns of\(tables.isEmpty ? "" : " (there is \(tables.filter { !Self.isFrameworks($0) }.joined(separator: ", ")))"). Run the migration that makes it first, or name the fields")
            }
            for c in columns where c.name != "id" {
                let type = c.type.lowercased(), needed = !c.nullable && c.fallback.isNull
                if ["created_at", "updated_at", "deleted_at"].contains(c.name) {
                    if c.name == "updated_at" || needed { stamps.append((c.name, "clean[\"\(c.name)\"] = \(type.contains("int") ? ".int(Int64(Date().timeIntervalSince1970))" : ".string(ISO8601DateFormatter().string(from: Date()))")")) }
                } else if Self.isKeptOff(c.name) || !Self.isPlain(c.name) || type.contains("blob") { hidden.append((c.name, needed)) } else { all.append(Field(c.name, type, needed: !c.nullable)) }
            }
            if all.isEmpty {
                let secret = hidden.map(\.name).filter(Self.isKeptOff)
                throw LynFrameworkError("The table '\(table)' has no columns to edit" + (secret.isEmpty ? "" : ": by their names, \(secret.joined(separator: ", ")) hold secrets or rights. Name those that the page shows with --fields"))
            }
        } else {
            for f in fields where f.name != "id" {
                guard Self.isPlain(f.name) else { throw LynFrameworkError("'\(f.name.prefix(60))' isn't a column's name") }
                guard MigrationFile.sql(f.type) != nil else { throw LynFrameworkError("Unknown type '\(f.type.prefix(60))' of the field \(f.name). There are \(MigrationFile.types), each with :nullable too") }
                if all.contains(where: { $0.name.lowercased() == f.name.lowercased() }) { throw LynFrameworkError("The field \(f.name) is named twice") }
                all.append(Field(f.name, f.type.lowercased(), needed: !f.type.lowercased().hasSuffix("nullable")))
            }
            if all.isEmpty { throw LynFrameworkError("Name a field besides id") }
            if there == nil, makesTable(table), !all.contains(where: { $0.name.lowercased() == "updated_at" }) { stamps.append(("updated_at", "clean[\"updated_at\"] = .string(ISO8601DateFormatter().string(from: Date()))")) }
        }
        // An id that the database makes is a number; any other is a field of a new row
        let isText = id.map { !$0.type.lowercased().contains("int") } ?? false

        self.table = table
        component = name + "Manager"
        path = "/" + table.lowercased().replacingOccurrences(of: "_", with: "-")
        file = SourceFile.target(pagesDir, component, fileExtension)

        func lines(_ fields: [Field], _ indent: Int, _ line: (Field) -> String) -> String {
            fields.map(line).joined(separator: "\n" + String(repeating: " ", count: indent))
        }
        isThere = there != nil
        // (who may see and change the accounts may sign in as anyone)
        let isAccounts = table.lowercased() == Auth.tableName.lowercased()
        access = isPublic && !(guardsAccounts && isAccounts) ? .everyone : isAccounts ? .admins : .signedIn
        let auth = access == .everyone ? "" : access == .admins ? "@Auth(\"admin\")\n" : "@Auth\n"
        let texts = all.filter { $0.kind == .text || $0.kind == .long }
        let rules = name.prefix(1).lowercased() + name.dropFirst() + "Rules"
        let search = texts.isEmpty ? "query.where(\"id\", search)" : texts.enumerated().map { "\($0.offset == 0 ? "query.where" : ".orWhere")(\"\($0.element.name)\", \"LIKE\", \"%\\(search)%\")" }.joined()
        // (as text also when it is a number: beyond 2^53 a browser would round it to the id of another row)
        let rowId = "row[\"id\"]?.coercedString ?? \"\"", key = isText ? "id" : "number"
        let stamp = { (new: Bool) in stamps.filter { ($0.column == "updated_at") != new }.map { "    " + $0.code + "\n" }.joined() }
        let shown = all.filter { $0.kind != .long }
        let cell = { (f: Field) in f.kind == .flag ? "[\"1\", \"true\"].contains(row[\"\(f.name)\"]?.coercedString ?? \"\") ? \"Yes\" : \"No\"" : "row[\"\(f.name)\"]" }
        
        let list = virtual ? """
                    <div class="crud-head">\(shown.isEmpty ? "" : "<b>Id</b>")\(shown.map { "<b>\($0.label)</b>" }.joined())</div>
                    <div class="crud-list" style="height:480px;overflow-y:auto" onScroll={(e) => top = Int(e.target.scrollTop)}>
                        <div style={"padding-top:\\(first * 40)px;height:\\((list.rows.count - first) * 40)px;overflow:hidden"}>
                            {seen.map { row in
                                <div style="display:flex;gap:12px;align-items:center;height:40px;overflow:hidden;white-space:nowrap">
                                    <span>{row["id"]}</span>
                                    \(lines(shown, 20) { "<span style=\"flex:1\">{\(cell($0))}</span>" })
                                    <button type="button" onClick={() => edit(row)}>Edit</button>
                                    <button type="button" onClick={() => remove(\(rowId))}>Delete</button>
                                </div>
                            }}
                        </div>
                    </div>
                    <footer><span>{list.rows.count} of {list.total} rows</span></footer>
        """ : """
                    <table>
                        <thead><tr><th>Id</th>\(shown.map { "<th>\($0.label)</th>" }.joined())<th></th></tr></thead>
                        <tbody>
                            {list.rows.map { row in
                                <tr key={\(rowId)}>
                                    <td>{row["id"]}</td>
                                    \(lines(shown, 20) { "<td>{\(cell($0))}</td>" })
                                    <td>
                                        <button type="button" onClick={() => edit(row)}>Edit</button>
                                        <button type="button" onClick={() => remove(\(rowId))}>Delete</button>
                                    </td>
                                </tr>
                            }}
                        </tbody>
                    </table>
                    <footer>
                        <button type="button" disabled={list.page <= 1} onClick={() => load(list.page - 1)}>Back</button>
                        <span>Page {list.page} of {list.last}, {list.total} rows</span>
                        <button type="button" disabled={list.page >= list.last} onClick={() => load(list.page + 1)}>Next</button>
                    </footer>
        """

        source = """
        import Foundation
        import LynSwift

        // Made by `lyns make:crud \(name)\(virtual ? " --virtual" : "")`. It is yours now: change it as you like.
        // \(access == .everyone ? "Everyone can change the rows: put @Auth or @Permission on the functions and the page before others can reach it." : access == .admins ? "@Auth(\"admin\") lets in admins only: the bootstrap file says who that is, with Auth.defineGate(\"admin\")." : "@Auth lets in whoever is signed in. For fewer people, put @Permission(\"\(table).edit\") in its place.")\(hidden.isEmpty ? "" : "\n// Left out: \(hidden.map { String($0.name.map { $0.isNewline ? " " : $0 }) + ($0.needed ? " (can't be empty)" : "") }.joined(separator: ", ")). Columns that hold secrets or rights by their names, or files.")\(hidden.contains(where: \.needed) ? "\n// A new row needs a value for what can't be empty: give it one in save\(name)." : "")

        private let \(rules): [String: String] = [
            \(lines(all, 4) { "\"\($0.name)\": \"\($0.rules)\"\($0.name == all.last?.name ? "" : ",")" })
        ]

        struct \(name)Page: Codable {
            var rows: [[String: LynValue]] = []
            var total: Int = 0
            var page: Int = 1
            var last: Int = 1
        }

        \(auth)func list\(plural)(search: String, page: Int) throws -> \(name)Page {
            let query = try db("\(table)").select(\((["id"] + all.map(\.name)).map { "\"\($0)\"" }.joined(separator: ", ")))
            if !search.isEmpty { \(search) }
            let found = try query.orderBy("id", "\(isText ? "ASC" : "DESC")").paginate(page: page, perPage: \(virtual ? 500 : 20))
            // (a browser rounds whole numbers beyond 9007199254740991: they go as text)
            let rows = (found["data"]?.arrayValue ?? []).map { row in
                LynValue.object((row.dictionaryValue ?? [:]).mapValues { value -> LynValue in
                    if case .int(let n) = value, n.magnitude > 9_007_199_254_740_991 { return .string(String(n)) }
                    return value
                })
            }
            return try LynJson.decode(["rows": .array(rows), "total": found["total"] ?? 0, "page": found["page"] ?? 1, "last": found["lastPage"] ?? 1])
        }

        \(isText ? "" : "/// With the id \"new\" it adds a row.\n")\(auth)func save\(name)(id: String, \(isText ? "isNew: Bool, " : "")fields: [String: String]) throws -> String {
            var given: [String: LynValue] = [:]
            for name in \(rules).keys { given[name] = fields[name].flatMap { $0.isEmpty ? nil : .string($0) } ?? .null }
            \(stamps.isEmpty && !isText ? "let" : "var") clean = try validate(given, \(rules))
        \(stamp(false))    if \(isText ? "!isNew" : "id != \"new\"") {
                guard \(isText ? "" : "let number = Int(id), ")try db("\(table)").where("id", \(key)).update(clean) > 0 else { throw RpcError("This row is gone", status: 404) }
                return id
            }
        \(stamp(true))\(isText ? """
            guard !id.isEmpty else { throw RpcError("The new row needs an id", status: 422) }
            guard try !db("\(table)").where("id", id).exists() else { throw RpcError("There is a row with this id", status: 409) }
            clean["id"] = .string(id)
            try db("\(table)").insert(clean)
            guard try db("\(table)").where("id", id).exists() else { throw RpcError("The table didn't take this row", status: 422) }
            return id
        """ : """
            let made = try db("\(table)").insert(clean)
            guard made != 0 else { throw RpcError("The table didn't take this row", status: 422) }
            return String(made)
        """)
        }

        \(auth)func delete\(name)(id: String) throws {
            guard \(isText ? "" : "let number = Int(id), ")try db("\(table)").where("id", \(key)).delete() > 0 else {
                throw RpcError("This row wasn't deleted: it isn't there any more, or the table keeps it", status: 404)
            }
        }

        @Route("\(path)")
        \(auth)func \(component)() -> LynNode {
            Page.title("\(Field.label(table))")
            var list = state(try list\(plural)(search: "", page: 1))
            var search = state("")
            \(isText ? "var editing = state(\"\")\n    var isOpen = state(false)\n    var adding = state(false)" : "var editing = state(\"\") // the id in the form, or \"new\"")
            var draft: [String: String] = state([:])
            var problem = state("")\(virtual ? """

            var top = state(0) // how far the list is scrolled: only the rows in view are in the page
            let first = max(0, min(top / 40, list.rows.count) - 5)
            let seen = list.rows.dropFirst(first).prefix(24)
        """ : "")

            func load(_ page: Int) {
                do { list = try list\(plural)(search: search, page: page); problem = "" } catch { problem = error.localizedDescription }
            }
            func add() {
                draft = [\(all.filter { $0.kind == .flag }.map { "\"\($0.name)\": \"0\"" }.joined(separator: ", ").nilIfEmpty ?? ":")]
                \(isText ? "editing = \"\"\n        adding = true\n        isOpen = true" : "editing = \"new\"")
                problem = ""
            }
            func edit(_ row: [String: LynValue]) {
                draft = [
                    \(lines(all, 12) { "\"\($0.name)\": row[\"\($0.name)\"]?.coercedString ?? \"\"\($0.name == all.last?.name ? "" : ",")" })
                ]
                editing = \(rowId)\(isText ? "\n        adding = false\n        isOpen = true" : "")
                problem = ""
            }
            func save(_ e: Event) {
                e.preventDefault()
                do {
                    _ = try save\(name)(id: editing, \(isText ? "isNew: adding, " : "")fields: draft)
                    \(isText ? "isOpen = false" : "editing = \"\"")
                    list = try list\(plural)(search: search, page: list.page)
                    problem = ""
                } catch { problem = error.localizedDescription }
            }
            func remove(_ id: String) {
                guard confirm("Delete this row?") else { return }
                do {
                    try delete\(name)(id: id)
                    list = try list\(plural)(search: search, page: list.page)
                    problem = ""
                } catch { problem = error.localizedDescription }
            }

            return (
                <main class="crud">
                    <header>
                        <h1>\(Field.label(table))</h1>
                        <form onSubmit={(e) => { e.preventDefault(); load(1) }}>
                            <input type="search" aria-label="Search" placeholder="Search" value={search} onInput={(e) => search = e.target.value} />
                            <button>Search</button>
                        </form>
                        <button type="button" onClick={add}>New</button>
                    </header>
                    {!problem.isEmpty ? <p role="alert">{problem}</p> : nil}
                    {\(isText ? "isOpen" : "!editing.isEmpty") ? (
                        <form class="crud-form" onSubmit={save}>\(isText ? "\n                    <label>Id <input value={editing} disabled={!adding} onInput={(e) => editing = e.target.value} required /></label>" : "")
                            \(lines(all, 20) { $0.input })
                            <button>Save</button>
                            <button type="button" onClick={() => \(isText ? "isOpen = false" : "editing = \"\"")}>Cancel</button>
                        </form>
                    ) : nil}
        \(list)
                </main>
            )
        }

        """
    }

    /// The framework's own tables, which nobody makes a page for.
    static func isFrameworks(_ table: String) -> Bool { table.hasPrefix("_lyn_") || Permissions.tables.contains(table) }

    /// The table of a model: `BlogPost` is `blog_posts`.
    static func table(of model: String) -> String { snake(plural(singular(model))) }

    private static func snake(_ s: String) -> String {
        s.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1_$2", options: .regularExpression).lowercased()
    }
    /// Whether a page made from a table leaves a column out: it holds a secret by its name (a password's hash, a token: the names that
    /// Studio masks), or says who may do what (role, is_admin), which a form for everybody who is signed in mustn't change.
    static func isKeptOff(_ column: String) -> Bool {
        let name = snake(column)
        return Redactor.isSensitive(column) || name.contains("hash") || name.contains(/(^|_)(salt|otp)(_|$)|^roles?$|^is_(admin|staff|superuser)$|^admin$|permissions?$/)
    }
    private static func isPlain(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil }

    static func singular(_ word: String) -> String {
        let w = word.lowercased()
        if w.contains(/[^aeiou]ies$/) { return word.dropLast(3) + "y" }
        if w.contains(/(ss|sh|ch|x|z)es$/) { return String(word.dropLast(2)) }
        if w.contains(/(ss|us|is|news|series)$/) || w == "s" { return word }
        return w.hasSuffix("s") ? String(word.dropLast()) : word
    }

    static func plural(_ word: String) -> String {
        let w = word.lowercased()
        if w.contains(/[^aeiou]y$/) { return word.dropLast() + "ies" }
        if w.contains(/(news|series)$/) { return word }
        if w.contains(/(s|sh|ch|x|z)$/) { return word + "es" }
        return word + "s"
    }

    /// `title,price:float,notes:text:nullable`
    static func fields(_ text: String) -> [(name: String, type: String)] {
        text.split(separator: ",").map { piece in
            let parts = piece.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return (parts.first ?? "", parts.count > 1 ? parts[1] : "string")
        }.filter { !$0.0.isEmpty }
    }

    /// A column of the page.
    struct Field {
        enum Kind { case text, long, whole, number, flag, date, email }
        let name: String
        let kind: Kind
        let needed: Bool
        let length: String?

        init(_ name: String, _ type: String, needed: Bool) {
            self.name = name
            self.needed = needed
            let n = name.lowercased()
            length = type.firstMatch(of: /char\((\d{1,9})\)/).map { String($0.1) }
            if type.contains("bool") || type.hasPrefix("tinyint(1)") || n.hasPrefix("is_") || n.hasPrefix("has_") { kind = .flag }
            else if type.contains("int") { kind = .whole }
            else if type.contains(/real|floa|doub|num|dec/) { kind = .number }
            else if type.hasPrefix("email") { kind = .email }
            else if type == "date" || type == "date:nullable" || n.hasSuffix("_date") || n.hasSuffix("_on") { kind = .date }
            else if length == nil, n.contains(/body|note|descr|content|text|comment|bio|address/) { kind = .long } else { kind = .text }
        }

        static func label(_ name: String) -> String {
            let words = name.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
        var label: String { Self.label(name) }
        var rules: String {
            let first = needed ? "required" : "nullable"
            switch kind {
            case .text: return "\(first)|max:\(length ?? "255")"
            case .long: return "\(first)|max:\(length ?? "20000")"
            case .whole: return first + "|integer"
            case .number: return first + "|numeric"
            case .flag: return first + "|boolean"
            case .date: return first + "|date"
            case .email: return first + "|email|max:255"
            }
        }
        var input: String {
            let value = "value={draft[\"\(name)\"] ?? \"\"} onInput={(e) => draft[\"\(name)\"] = e.target.value}\(needed ? " required" : "")"
            switch kind {
            case .flag: return "<label><input type=\"checkbox\" checked={draft[\"\(name)\"] == \"1\" || draft[\"\(name)\"] == \"true\"} onChange={(e) => draft[\"\(name)\"] = e.target.checked ? \"1\" : \"0\"} /> \(label)</label>"
            case .long: return "<label>\(label) <textarea \(value)></textarea></label>"
            case .whole: return "<label>\(label) <input type=\"number\" step=\"1\" \(value) /></label>"
            case .number: return "<label>\(label) <input type=\"number\" step=\"any\" \(value) /></label>"
            case .date: return "<label>\(label) <input type=\"date\" \(value) /></label>"
            case .email: return "<label>\(label) <input type=\"email\" \(value) /></label>"
            case .text: return "<label>\(label) <input \(value) /></label>"
            }
        }
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
