import Foundation

/// What `lyns new` writes: the layout that every Lyn port has (docs/project-structure.md).
enum Scaffold {
    /// The app's name, from its folder: `my-shop` is "My Shop".
    static func appName(_ folder: String) -> String {
        let words = folder.split { $0 == "-" || $0 == "_" || $0 == "." || $0.isWhitespace || $0.isNewline }
        return words.isEmpty ? "My App" : words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Writes an app into a folder, which may be there and hold other files, but not one of the app's own.
    static func write(at dir: String, preset: String = "default", ext: String = SourceFile.extensions[0]) throws {
        guard SourceFile.extensions.contains(ext) else { throw SourceFile.unknown(ext) }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: dir).standardizedFileURL.path
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: root, isDirectory: &isFolder), !isFolder.boolValue { throw LynFrameworkError("\(dir) is a file, not a folder") }
        let files = files(appName((root as NSString).lastPathComponent), preset, ext).map { (path: SourceFile.isSource($0.path) ? SourceFile.withoutExtension($0.path) + "." + ext : $0.path, text: $0.text) }
        func full(_ path: String) -> String { (root as NSString).appendingPathComponent(path) }
        let there = files.map(\.path).filter { !$0.hasSuffix(".gitkeep") && fm.fileExists(atPath: full($0)) }
        if !there.isEmpty { throw LynFrameworkError("\(dir) has \(there.joined(separator: ", ")) already: nothing was changed. Make the app in another folder, or move what is there first") }
        for (path, text) in files {
            try fm.createDirectory(atPath: (full(path) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if path == ".env" { // (nobody else on this computer reads the key)
                guard fm.createFile(atPath: full(path), contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { throw LynFrameworkError("Can't write \(full(path))") }
            } else { try text.write(toFile: full(path), atomically: true, encoding: .utf8) }
        }
    }

    private static func files(_ name: String, _ preset: String, _ ext: String) -> [(path: String, text: String)] {
        let quoted = name.map { "\"\\$".contains($0) ? "\\\($0)" : String($0) }.joined()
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
            database/*.sqlite
            database/*.sqlite-*
            storage/
            *.pem
            *.key

            """),
            ("app/bootstrap.swift", """
            import LynSwift

            /// Runs before the app serves its first request: sign-in, middleware, jobs, scheduled tasks and mail go here.
            func bootstrap(_ app: LynApp) throws {
            }

            """),
            ("public/app.css", """
            body { font-family: ui-sans-serif, system-ui, sans-serif; max-width: 860px; margin: 40px auto; padding: 0 20px; color: #0f172a; background: #f8fafc; }
            nav { display: flex; gap: 14px; margin-bottom: 24px; }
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
                            <a href="/about">About (0 JS)</a>
                            <a href="/_lyn/studio">Studio</a>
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
                Page.title("Home")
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

            """)
        ]
        if preset == "minimal" { return out + [("database/migrations/.gitkeep", "")] }
        return out + [("database/migrations/2026_01_01_000001_create_users_table.sql", """
            CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name VARCHAR(160) NOT NULL,
                email VARCHAR(190) NOT NULL UNIQUE,
                password VARCHAR(255) NOT NULL,
                role VARCHAR(64) NOT NULL DEFAULT 'member',
                created_at TEXT NULL
            );
            -- down
            DROP TABLE IF EXISTS users;

            """)]
    }
}
