import Foundation

/// What `lyns new` writes: the layout that every Lyn port has (docs/project-structure.md).
enum Scaffold {
    /// The app's name, from its folder: `my-shop` is "My Shop".
    static func appName(_ folder: String) -> String {
        let words = folder.split { $0 == "-" || $0 == "_" || $0 == "." || $0.isWhitespace || $0.isNewline }
        return words.isEmpty ? "My App" : words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    static let presets = ["default", "minimal", "api", "saas"]
    /// What a folder may have that an app is made in
    private static let notFiles: Set<String> = [".git", ".DS_Store"]

    /// Writes an app into a new folder, or one without files (`.git` alone is fine).
    static func write(at dir: String, preset: String = "default", ext: String = SourceFile.extensions[0]) throws {
        guard SourceFile.extensions.contains(ext) else { throw SourceFile.unknown(ext) }
        guard presets.contains(preset) else { throw LynFrameworkError("Unknown preset '\(preset)'. There are \(presets.joined(separator: ", "))") }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: dir).standardizedFileURL.path
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: root, isDirectory: &isFolder) {
            if !isFolder.boolValue { throw LynFrameworkError("\(dir) is a file, not a folder") }
            let there = try fm.contentsOfDirectory(atPath: root).filter { !notFiles.contains($0) }.sorted()
            if !there.isEmpty {
                throw LynFrameworkError("\(dir) has \(there.prefix(5).joined(separator: ", "))\(there.count > 5 ? " and \(there.count - 5) more" : "") already: nothing was changed. Make the app in another folder, or move what is there first")
            }
        }
        for (name, text) in files(appName((root as NSString).lastPathComponent), preset, ext) {
            let path = SourceFile.isSource(name) ? SourceFile.withoutExtension(name) + "." + ext : name, full = (root as NSString).appendingPathComponent(path)
            try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            // (nobody else on this computer reads the key, from its first byte on)
            try Files.writeNew(text, to: full, mode: path == ".env" ? 0o600 : 0o666)
        }
    }

    /// What to do after `lyns new`: each line works when it is copied.
    static func nextSteps(_ dir: String, _ preset: String, lyns: String, port: Int = 8080) -> String {
        let at = "http://127.0.0.1:\(port)", isHere = URL(fileURLWithPath: dir).standardizedFileURL.path == URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path
        var steps = isHere ? [] : ["cd \(Shell.quote(dir))"]
        if preset != "minimal" { steps.append("\(lyns) migrate") }
        steps.append("\(lyns) serve")
        let app = preset == "api" ? "\(at)/api/health" : "\(at)/"
        let more = preset == "api" || preset == "minimal" ? "" : "\nSign up at \(at)/register: no account is made in advance."
        return "Next:\n" + steps.map { "  \($0)\n" }.joined() + "Then open \(app), and Studio at \(at)/_lyn/studio.\(more)"
    }

    private static func files(_ name: String, _ preset: String, _ ext: String) -> [(path: String, text: String)] {
        let quoted = name.map { "\"\\$".contains($0) ? "\\\($0)" : String($0) }.joined()
        let hasAccounts = preset == "default" || preset == "saas"
        let links = (hasAccounts ? ["{Auth.check() ? <a href=\"/dashboard\">Dashboard</a> : <a href=\"/login\">Sign in</a>}"] : [])
            + (preset == "saas" ? ["{Auth.check() ? <a href=\"/projects\">Projects</a> : nil}", "{Auth.check() ? <a href=\"/settings\">Settings</a> : nil}"] : [])
        let nav = links.map { "\n                " + $0 }.joined()
        var out: [(String, String)] = [
            ("lyn.json", """
            {
              "name": \(LynValue.string(name).toJSONString()),
              "sources": { "ui": "App" },
              "pages": "ui/pages",
              "components": "ui/components",
              "extension": "\(ext)",
              "public": "public",
              "cache": ".lyn-cache",
              "navigation": "spa",
              "bootstrap": "app/bootstrap.swift",
              "database": "database/app.sqlite",
              "migrations": "database/migrations",
              "port": 8080
            }

            """),
            (".env", """
            APP_NAME="\(quoted)"
            APP_ENV=development
            # Signs sessions, tokens and links. Each server has a key of its own: make one with `openssl rand -hex 32`
            APP_KEY=\(LynCrypto.randomHex(32))
            # The database is the file that lyn.json names. This names another one:
            # DB_DSN=sqlite:database/app.sqlite

            """),
            (".gitignore", """
            .env
            .env.*
            !.env.example
            .lyn-cache/
            dist/
            build/
            *.sqlite
            *.sqlite-*
            storage/
            .DS_Store
            *.pem
            *.key

            """),
            ("app/bootstrap.swift", """
            import LynSwift

            /// Runs before the app serves its first request: sign-in, middleware, jobs, scheduled tasks and mail go here.
            func bootstrap(_ app: LynApp) throws {\(hasAccounts ? "\n    // @Auth(\"admin\"), as on a page made by `lyns make:crud User`: the accounts whose role is admin now, not when they signed in\n    Auth.defineGate(\"admin\") { user, _ in (try? db(\"users\").where(\"id\", user[\"id\"] ?? .null).first())?[\"role\"]?.stringValue == \"admin\" }" : "")
            }

            """),
            ("public/app.css", """
            body { font-family: ui-sans-serif, system-ui, sans-serif; max-width: 860px; margin: 40px auto; padding: 0 20px; color: #0f172a; background: #f8fafc; }
            nav { display: flex; gap: 14px; margin-bottom: 24px; }
            .error { color: #b91c1c; }
            label { display: block; margin-bottom: 12px; }
            input { display: block; padding: 8px; border: 1px solid #cbd5e1; border-radius: 8px; }
            .card { background: #fff; border: 1px solid #e2e8f0; border-radius: 12px; padding: 24px; margin-bottom: 16px; box-shadow: 0 1px 3px rgba(0, 0, 0, .05); }
            button { background: #0284c7; color: #fff; border: 0; padding: 8px 14px; border-radius: 8px; cursor: pointer; font-weight: 600; }

            """)
        ]
        if preset == "api" {
            return out + [
                ("ui/pages/.gitkeep", ""), ("ui/components/.gitkeep", ""),
                // (no runtime versions here: H-04)
                ("ui/api/health.lyns", """
                import LynSwift

                @Route("GET", "/api/health")
                func health() -> [String: String] { ["status": "ok"] }

                """),
                ("ui/api/items.lyns", """
                import LynSwift

                @Route("GET", "/api/items")
                func listItems() throws -> Response {
                    Response.json(["items": .array(try db("items").orderBy("id").get().map { .object($0) })])
                }

                @Route("POST", "/api/items")
                func createItem(name: String, qty: Int = 1) throws -> Response {
                    let clean = try validate(["name": .string(name)], ["name": "required|max:80"])
                    let id = try db("items").insert(["name": clean["name"] ?? .null, "qty": .int(Int64(qty))])
                    return Response.json(["id": .int(Int64(id))], status: 201)
                }

                """),
                ("database/migrations/2026_01_01_000001_create_items_table.sql", """
                CREATE TABLE items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name VARCHAR(80) NOT NULL,
                    qty INTEGER NOT NULL DEFAULT 1
                );
                -- down
                DROP TABLE items;

                """)
            ]
        }
        out += [
            ("ui/pages/layout.lyns", """
            import LynSwift

            func Layout(children: String = "") -> LynNode {
                Page.head("<link rel=\\"stylesheet\\" href=\\"/app.css\\">")
                return (
                    <div class="shell">
                        <nav>
                            <a href="/">Home</a>
                            <a href="/about">About (0 JS)</a>\(nav)
                            {Env.isProduction() ? nil : <a href="/_lyn/studio">Studio</a>}
                        </nav>
                        <main>{children}</main>
                    </div>
                )
            }

            """),
            ("ui/pages/index.lyns", """
            import LynSwift

            func greeting(name: String) -> String {
                return "Hello, \\(name) from Swift!"
            }

            func Index() -> LynNode {
                Page.title(\(swiftLiteral(name)))
                var name = state("Swift")
                var answer = state("")
                return (
                    <article class="card">
                        <h1>Welcome to Lyn Swift</h1>
                        <input value={name} onInput={(e) => name = e.target.value} />
                        <button onClick={() => answer = greeting(name)}>Ask the server</button>
                        <p>{answer}</p>
                        <Counter start={1} />
                    </article>
                )
            }

            """),
            ("ui/pages/about.lyns", """
            import LynSwift

            func About() -> LynNode {
                Page.title("About")
                return (
                    <article class="card">
                        <h1>A page without JavaScript</h1>
                        <p>This component has no state, so the browser gets only its HTML.</p>
                    </article>
                )
            }

            """),
            ("ui/components/Counter.lyns", """
            import LynSwift

            func Counter(start: Int = 0) -> LynNode {
                var count = state(start)
                return (
                    <p>
                        <button onClick={() => count = max(0, count - 1)}>−</button>
                        <strong> {count} </strong>
                        <button onClick={() => count = count + 1}>+</button>
                    </p>
                )
            }

            """),
            ("ui/pages/not_found.lyns", """
            import LynSwift

            func NotFound() -> LynNode {
                Page.title("Not found")
                return (
                    <article class="card">
                        <h1>This page isn't here</h1>
                        <p><a href="/">Home</a></p>
                    </article>
                )
            }

            """)
        ]
        if preset == "minimal" { return out + [("database/migrations/.gitkeep", "")] }
        return out + accounts + (preset == "saas" ? projects : [])
    }
}
