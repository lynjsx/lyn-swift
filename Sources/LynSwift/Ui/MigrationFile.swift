import Foundation

/// The SQL files that `make:migration`, `make:crud`, `make:model -m` and Studio write.
enum MigrationFile {
    /// `2026_12_24_231527`, in UTC: later than every name that is there, so that they run in the order in which they were made.
    static func stamp(after names: [String], now: Date = Date()) -> String {
        let form = DateFormatter()
        form.locale = Locale(identifier: "en_US_POSIX")
        form.timeZone = TimeZone(secondsFromGMT: 0)
        form.dateFormat = "yyyy_MM_dd_HHmmss"
        let newest = names.filter { $0.contains(/^\d{4}_\d{2}_\d{2}_\d{6}(_|\.)/) }.compactMap { form.date(from: String($0.prefix(17))) }.max()
        let time = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        return form.string(from: newest.map { max(time, $0.addingTimeInterval(1)) } ?? time)
    }

    static let types = "string, text, int, float, decimal, bool, date, datetime, email"

    /// A type of `--fields` as SQL has it, without `:nullable`; nil for one that isn't known.
    static func sql(_ type: String) -> String? {
        switch base(type) {
        case "", "string", "email": return "VARCHAR(255)"
        case "text": return "TEXT"
        case "int", "integer", "bigint", "smallint": return "INTEGER"
        case "bool", "boolean", "tinyint(1)": return "BOOLEAN"
        case "float", "double", "real": return "REAL"
        case "decimal", "numeric", "number": return "NUMERIC"
        case "date": return "DATE"
        case "datetime", "timestamp": return "DATETIME"
        case let other: return other.wholeMatch(of: /(var)?char\([1-9]\d{0,8}\)/) != nil ? other.uppercased() : nil
        }
    }
    private static func base(_ type: String) -> String {
        let t = type.lowercased().trimmingCharacters(in: .whitespaces)
        return t == "nullable" ? "" : t.hasSuffix(":nullable") ? String(t.dropLast(9)) : t
    }

    /// The migration that makes a table with these fields, an id and the times of `ModelSchema(timestamps: true)`.
    static func create(_ table: String, _ fields: [(name: String, type: String)]) -> String {
        let own = Set(fields.map { $0.name.lowercased() })
        let columns = ["id INTEGER PRIMARY KEY AUTOINCREMENT"]
            + fields.filter { $0.name.lowercased() != "id" }.map { "\"\($0.name)\" \(sql($0.type) ?? "TEXT") \($0.type.lowercased().hasSuffix("nullable") ? "NULL" : "NOT NULL")" }
            + (own.contains("created_at") ? [] : ["created_at TEXT NULL DEFAULT CURRENT_TIMESTAMP"]) + (own.contains("updated_at") ? [] : ["updated_at TEXT NULL"])
        return "-- up\nCREATE TABLE \"\(table)\" (\n    \(columns.joined(separator: ",\n    "))\n);\n\n-- down\nDROP TABLE \"\(table)\";\n"
    }
}

extension LynProject {
    /// Writes a new migration, and returns its file.
    /// - folder: another folder than lyn.json's `migrations`
    func newMigration(_ name: String, _ sql: String, folder: String? = nil) throws -> String {
        try whileChanging {
            let dir = folder ?? config.migrationsDir
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            let file = (dir as NSString).appendingPathComponent("\(MigrationFile.stamp(after: names))_\(name.prefix(180)).sql")
            try Files.write(sql, to: file, what: "Migration")
            return file
        }
    }

    /// The migration that makes a table, by its text; nil when none does.
    func migration(making table: String) -> String? {
        let dir = config.migrationsDir, name = NSRegularExpression.escapedPattern(for: table)
        for file in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() where file.hasSuffix(".sql") {
            let path = (dir as NSString).appendingPathComponent(file)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            if text.range(of: "(?im)^\\s*create\\s+table\\s+(if\\s+not\\s+exists\\s+)?[\"`\\[]?\(name)[\"`\\]]?\\s*\\(", options: .regularExpression) != nil { return path }
        }
        return nil
    }
}

/// What `make:crud` made, and what to do next.
struct MadeCrud {
    let page: CrudPage
    /// The migration that was written for the table
    let migration: String?
    /// The one that was there already, and hasn't run
    let waiting: String?

    /// Who may open the page, in a sentence.
    var access: String {
        switch page.access {
        case .everyone: return "Everyone can open it and change the rows: put @Auth on its functions and the page before others can reach the app."
        case .signedIn: return "Whoever is signed in can open it and change the rows."
        case .admins: return "Only admins can open it (@Auth(\"admin\"))."
        }
    }

    /// - lyns: how the command is called
    func nextSteps(_ project: LynProject, lyns: String, from folder: String) -> String {
        let at = "http://127.0.0.1:\(project.config.port)", routes = Set(project.routePlan(project.compileAll().files).pages.map(\.pattern))
        var steps = Files.real(folder) == Files.real(project.rootDir) ? [] : ["cd \(Shell.quote(project.rootDir))"]
        if migration != nil || waiting != nil { steps.append("\(lyns) migrate") }
        steps.append("\(lyns) serve")
        var out = waiting.map { "\($0) makes the table '\(page.table)' already, so no other was written: its columns have to be those of the page.\n" } ?? ""
        out += "Next:\n" + steps.map { "  \($0)\n" }.joined() + "Then open \(at)\(page.path)\n" + access
        guard page.access != .everyone else { return out }
        let login = Auth.loginRedirectPath
        guard routes.contains(login) else {
            return out + " This app has no sign-in page (\(login)), so nobody can yet: make one (docs/auth-and-middleware.md, \"Signing in\"), or open the page to everyone with --public --force."
        }
        out += routes.contains("/register") ? " Sign up at \(at)/register, or sign in at \(at)\(login)." : " Sign in at \(at)\(login)."
        guard page.access == .admins else { return out }
        out += "\nTo make an account an admin, run this in Studio (\(at)/_lyn/studio, Database, with \"Allow write queries\"):\n  UPDATE users SET role = 'admin' WHERE email = 'you@example.com'"
        if !project.swiftFiles().contains(where: { ((try? String(contentsOfFile: $0, encoding: .utf8)) ?? "").contains("defineGate(\"admin\"") }) {
            out += "\nThis app doesn't say who is an admin yet. Put this into its bootstrap function (app/bootstrap.swift):\n  Auth.defineGate(\"admin\") { user, _ in (try? db(\"users\").where(\"id\", user[\"id\"] ?? .null).first())?[\"role\"]?.stringValue == \"admin\" }"
        }
        return out
    }
}
