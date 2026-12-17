import Foundation

/// Full `lyns` CLI implementing all 29 commands matching `phpeir` `bin/lyn`:
/// `new`, `check`, `list`, `serve` (`--split`, `--replicas`, `--service`, `--admin`), `build`, `compile`,
/// `cache`, `clear`, `migrate`, `migrate:rollback`, `migrate:status`, `make`, `make:model`, `make:crud`,
/// `make:migration`, `queue:work|status|failed|retry`, `schedule:list|run|work`, `split:plan`,
/// `service:keygen`, `ui:list|add|export|install`, `lsp`, `hmr`.
public enum CliApplication {
    public static let version = "0.1.0"

    @discardableResult
    public static func run(args rawArgs: [String]) -> Int32 {
        let args = Array(rawArgs.dropFirst())
        guard let cmd = args.first else {
            printUsage()
            return 0
        }
        let rest = Array(args.dropFirst())
        do {
            switch cmd {
            case "-h", "--help", "help":
                printUsage(); return 0
            case "-v", "--version", "version":
                print("lyn-swift \(version) (.lyns)"); return 0
            case "new": return try cmdNew(rest)
            case "check": return try cmdCheck(rest)
            case "list": return try cmdList(rest)
            case "serve": return try cmdServe(rest)
            case "build": return try cmdBuild(rest)
            case "compile": return try cmdCompile(rest)
            case "cache": return try cmdCache(rest)
            case "clear": return try cmdClear(rest)
            case "migrate": return try cmdMigrate(rest)
            case "migrate:rollback": return try cmdMigrateRollback(rest)
            case "migrate:status": return try cmdMigrateStatus(rest)
            case "make": return try cmdMakeComponent(rest)
            case "make:model": return try cmdMakeModel(rest)
            case "make:crud": return try cmdMakeCrud(rest)
            case "make:migration": return try cmdMakeMigration(rest)
            case "queue:work": return try cmdQueueWork(rest)
            case "queue:status": return try cmdQueueStatus(rest)
            case "queue:failed": return try cmdQueueFailed(rest)
            case "queue:retry": return try cmdQueueRetry(rest)
            case "schedule:list": return cmdScheduleList()
            case "schedule:run": return cmdScheduleRun()
            case "schedule:work": return cmdScheduleWork(rest)
            case "split:plan": return try cmdSplitPlan(rest)
            case "service:keygen": return cmdServiceKeygen(rest)
            case "ui:list": return cmdUiList()
            case "ui:add": return try cmdUiAdd(rest)
            case "ui:export": return try cmdUiExport(rest)
            case "ui:install": return try cmdUiInstall(rest)
            case "lsp":
                let server = LspServer()
                server.runStdio()
                return 0
            case "hmr":
                print("Lyn-Swift built-in native SSE HMR is active on GET /_lyn/hmr (no external binary required).")
                return 0
            default:
                fputs("Unknown command '\(cmd)'. Run `lyns --help` for usage.\n", stderr)
                return 1
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    public static func printUsage() {
        print("""
        Lyn-Swift CLI (lyns v\(version)) — Full-stack reactive Swift web apps (.lyns)

        Usage: lyns <command> [options]

        Project & Build:
          new <dir> [--minimal|--api|--saas]    Scaffold a new Lyn-Swift project
          check [dir] [--format=text|github|json] Check all .lyns files for errors
          list [dir] [--json]                   List pages, endpoints, components, RPCs
          serve [dir] [--host --port --admin --service NAME --no-hot]  Build the project's app and run it; rebuild on changes
          build [dir] [--out=dist]              Build the app as one program, dist/app
          compile <file.lyns> [--out-swift --out-js]
          cache [dir]                           Compile and freeze production cache
          clear [dir]                           Delete compiled .lyn-cache

        Database, Queue & Scheduler:
          migrate [dir]                         Run pending SQL migrations
          migrate:rollback [dir] [--steps=1]    Rollback last migration batch
          migrate:status [dir]                  Show migration status
          queue:work [dir] [--queue=default --max-jobs=0]
          queue:status [dir]                    Show queue metrics
          queue:failed [dir]                    List dead-letter failed jobs
          queue:retry <id|all> [dir]            Retry failed job(s)
          schedule:list | schedule:run | schedule:work

        Generators, UI Kit, Mesh & Tooling:
          make <Name> [dir] [--island]          Create a .lyns component
          make:model <Name> [dir] [-m]          Create an ActiveRecord model (+ migration)
          make:crud <Model> [dir] [--virtual --auth --force]
          make:migration <name> [dir]           Create timestamped SQL migration
          ui:list | ui:add <Name> | ui:export <file> | ui:install <bundle>
          split:plan [dir] [--replicas=1]       Print microservice --split topology
          service:keygen [name]                 Generate Ed25519 microservice keypair
          lsp                                   Start LSP 3.17 server on stdio
          hmr                                   Show native SSE HMR status
        """)
    }

    // MARK: - Scaffolding (`lyns new`)

    public static func scaffoldProject(at dir: String, preset: String = "default") throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: dir).standardizedFileURL.path
        let appKey = LynCrypto.randomHex(32) // 64 hex chars (>= 32 bytes for H-03)

        // Never over an app that is there
        let pages = ["ui/pages/layout.lyns", "ui/pages/index.lyns", "ui/pages/about.lyns"]
        let there = ([".env", ".gitignore", "lyn.json", "public/app.css"] + (preset == "api" ? ["ui/api.lyns"] : pages))
            .filter { fm.fileExists(atPath: (root as NSString).appendingPathComponent($0)) }
        if !there.isEmpty { throw LynFrameworkError("\(dir) has \(there.joined(separator: ", ")) already: nothing was changed. Make the app in another folder, or move what is there first") }

        try fm.createDirectory(atPath: (root as NSString).appendingPathComponent("ui/pages"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: (root as NSString).appendingPathComponent("public"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: (root as NSString).appendingPathComponent("database/migrations"), withIntermediateDirectories: true)

        try """
        .env
        .env.*
        !.env.example
        .lyn-cache/
        dist/
        *.sqlite
        *.db
        *.pem
        *.key
        storage/
        """.write(toFile: (root as NSString).appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)

        try """
        APP_NAME=LynSwiftApp
        APP_ENV=development
        APP_KEY=\(appKey)
        DB_DSN=sqlite:database/app.sqlite
        """.write(toFile: (root as NSString).appendingPathComponent(".env"), atomically: true, encoding: .utf8)

        let pagesVal = preset == "api" ? "false" : "\"ui/pages\""
        try """
        {
          "sources": { "ui": "App" },
          "pages": \(pagesVal),
          "cache": ".lyn-cache",
          "public": "public",
          "navigation": "spa"
        }
        """.write(toFile: (root as NSString).appendingPathComponent("lyn.json"), atomically: true, encoding: .utf8)

        try """
        body{font-family:ui-sans-serif,system-ui,sans-serif;max-width:860px;margin:40px auto;padding:0 20px;color:#0f172a;background:#f8fafc}
        .card{background:#fff;border:1px solid #e2e8f0;border-radius:12px;padding:24px;box-shadow:0 1px 3px rgba(0,0,0,.05)}
        button{background:#0284c7;color:#fff;border:0;padding:8px 14px;border-radius:8px;cursor:pointer;font-weight:600}
        """.write(toFile: (root as NSString).appendingPathComponent("public/app.css"), atomically: true, encoding: .utf8)

        if preset == "api" {
            // H-04: health endpoint never exposes runtime versions
            try """
            import LynSwift

            @Route("GET", "/api/health")
            func api_health() -> LynValue {
                return .object(["status": .string("ok")])
            }
            """.write(toFile: (root as NSString).appendingPathComponent("ui/api.lyns"), atomically: true, encoding: .utf8)
            return
        }

        try """
        import LynSwift

        func Layout(children: String = "") -> LynNode {
            Page.head("<link rel=\\"stylesheet\\" href=\\"/app.css\\">")
            return (
                <div class="shell">
                    <nav style="display:flex;gap:14px;margin-bottom:24px">
                        <a href="/">Home</a>
                        <a href="/about">About (0 JS)</a>
                        <a href="/_lyn/studio">Studio</a>
                    </nav>
                    <main>{children}</main>
                </div>
            )
        }
        """.write(toFile: (root as NSString).appendingPathComponent("ui/pages/layout.lyns"), atomically: true, encoding: .utf8)

        try """
        import LynSwift

        func save_greeting(name: String) -> String {
            return "Hello, \\(name) from Swift!"
        }

        @Route("/")
        func Index() -> LynNode {
            Page.title("Lyn-Swift App")
            var name = state("Swift")
            var count = state(1)
            var saved = state("")
            return (
                <article class="card">
                    <h1>Welcome to Lyn-Swift (.lyns)</h1>
                    <p>Count: <strong>{count}</strong></p>
                    <div style="display:flex;gap:8px;margin-bottom:12px">
                        <button onClick={() => count = max(0, count - 1)}>−</button>
                        <button onClick={() => count = count + 1}>+</button>
                    </div>
                    <input value={name} onInput={(e) => name = e.target.value} />
                    <button onClick={() => saved = save_greeting(name)}>Call Server RPC</button>
                    <p>{saved}</p>
                </article>
            )
        }
        """.write(toFile: (root as NSString).appendingPathComponent("ui/pages/index.lyns"), atomically: true, encoding: .utf8)

        try """
        import LynSwift

        @Route("/about")
        func About() -> LynNode {
            Page.title("About · Zero JS")
            return (
                <article class="card">
                    <h1>Zero JavaScript Static Page</h1>
                    <p>This .lyns component has no reactive state, so Lyn-Swift ships 0 bytes of component JS.</p>
                </article>
            )
        }
        """.write(toFile: (root as NSString).appendingPathComponent("ui/pages/about.lyns"), atomically: true, encoding: .utf8)

        if preset == "default" || preset == "saas" {
            try """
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
            """.write(toFile: (root as NSString).appendingPathComponent("database/migrations/2026_01_01_000001_create_users_table.sql"), atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Subcommand Implementations

    /// The project in a folder, which has to be there.
    private static func existing(_ dir: String) throws -> LynProject {
        let project = LynProject(rootDir: dir)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project.rootDir, isDirectory: &isFolder), isFolder.boolValue else { throw LynFrameworkError("No such folder: \(dir)") }
        return project
    }

    /// Writes a new file; one that is there stays, unless --force says otherwise.
    private static func create(_ path: String, _ text: String, _ args: [String]) throws {
        if FileManager.default.fileExists(atPath: path) && !args.contains("--force") { throw LynFrameworkError("\(path) is there already (--force writes over it)") }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        print("Created \(path)")
    }

    private static func cmdNew(_ args: [String]) throws -> Int32 {
        guard let dir = positionals(args).first else {
            fputs("Usage: lyns new <dir> [--minimal|--api|--saas]\n", stderr); return 1
        }
        let preset = args.contains("--minimal") ? "minimal" : (args.contains("--api") ? "api" : (args.contains("--saas") ? "saas" : "default"))
        try scaffoldProject(at: dir, preset: preset)
        print("Created Lyn-Swift (\(preset)) project in \(dir)")
        return 0
    }

    private static func cmdCheck(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let format = flagValue("--format", in: args) ?? "text"
        let project = try existing(dir)
        let errors = project.check()
        if format == "json" {
            let arr = errors.map { LynValue.object([("file", .string($0.file)), ("line", .int(Int64($0.line))), ("column", .int(Int64($0.column))), ("message", .string($0.message))]) }
            print(LynValue.array(arr).toJSONString(pretty: true))
        } else if format == "github" {
            for e in errors { print("::error file=\(e.file),line=\(e.line),col=\(e.column)::\(e.message)") }
        } else {
            if errors.isEmpty {
                print("OK: \(project.discoverSourceFiles().count) .lyns file(s) checked with 0 errors.")
            } else {
                for e in errors { print(e.errorDescription ?? e.message) }
            }
        }
        return errors.isEmpty ? 0 : 1
    }

    private static func cmdList(_ args: [String]) throws -> Int32 {
        let project = try existing(targetDir(from: args))
        _ = try project.refresh(force: true)
        let functions = project.compiledFiles.flatMap(\.serverFunctions).sorted { $0.name < $1.name }
        let endpoints = functions.compactMap { f in f.route.map { (method: $0.method, path: $0.path, name: f.name) } }.sorted { ($0.path, $0.method) < ($1.path, $1.method) }
        // Those that browser code calls: no other can be called from outside
        let called = Set(project.compiledFiles.flatMap(\.calledServerFunctions))
        let rpcs = functions.filter { called.contains($0.name) }
        if args.contains("--json") {
            print(LynValue.object([
                ("pages", .array(project.routes.pages.map { .object([("path", .string($0.path)), ("component", .string($0.componentName))]) })),
                ("endpoints", .array(endpoints.map { .object([("method", .string($0.method)), ("path", .string($0.path)), ("name", .string($0.name))]) })),
                ("rpcs", .array(rpcs.map { .string($0.name) }))
            ]).toJSONString(pretty: true))
        } else {
            func guards(_ f: CompiledFunction) -> String { f.attributes.describe().map { " " + $0 }.joined() }
            print("Pages (\(project.routes.pages.count)):")
            for p in project.routes.pages { print("  GET \(p.path) -> \(p.componentName)\(p.attributes.describe().map { " " + $0 }.joined())") }
            print("Endpoints (\(endpoints.count)):")
            for e in endpoints { print("  \(e.method) \(e.path) -> \(e.name)\(functions.first { $0.name == e.name }.map(guards) ?? "")") }
            print("Functions that browser code calls (\(rpcs.count)):")
            for r in rpcs { print("  \(r.name)\(guards(r))") }
        }
        return 0
    }

    private static func cmdServe(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let host = flagValue("--host", in: args) ?? "127.0.0.1"
        let port = UInt16(flagValue("--port", in: args) ?? "8080") ?? 8080
        let enableAdmin = args.contains("--admin")
        let noHot = args.contains("--no-hot")
        if let svc = flagValue("--service", in: args) {
            Env.set("LYN_SERVICE", svc)
        }

        let project = LynProject(rootDir: dir)
        guard FileManager.default.fileExists(atPath: project.rootDir) else { fputs("No such folder: \(dir)\n", stderr); return 1 }
        let detectedDemo = DemoBootstrap.detect(projectDir: project.rootDir)
        if detectedDemo == nil {
            // The project's own app, compiled
            var rest = ["--host", host, "--port", flagValue("--port", in: args) ?? "8080"]
            if let s = flagValue("--service", in: args) { rest += ["--service", s] }
            rest += args.filter { $0 == "--admin" || $0 == "--no-hot" }
            return try AppBuilder(project: project, release: Env.isProduction()).serve(rest)
        }
        _ = try project.refresh(force: true)

        let app = LynApp(project: project)
        if let demo = detectedDemo {
            print("  Demo:   \(demo.rawValue) (full SQLite-backed showcase runtime enabled)")
        }
        if !Env.isProduction() {
            if !noHot { _ = try app.hot() }
            _ = try app.enableStudio()
        }
        if enableAdmin {
            _ = try app.enableAdmin(AdminPanelConfig(requireLogin: Env.isProduction()))
        }

        print("Lyn-Swift serving \(project.rootDir) at http://\(host):\(port)")
        if app.studio != nil { print("  Studio: http://\(host):\(port)\(Studio.prefix)") }
        if app.adminPanel != nil { print("  Admin:  http://\(host):\(port)\(AdminPanel.defaultPrefix)") }
        _ = try app.serve(host: host, port: port, blocking: true)
        return 0
    }

    private static func cmdBuild(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let outDir = flagValue("--out", in: args) ?? (dir as NSString).appendingPathComponent("dist")
        let project = LynProject(rootDir: dir)
        if DemoBootstrap.detect(projectDir: project.rootDir) == nil {
            print("Building \(project.rootDir) (optimized: this takes a minute or two the first time)")
            let exe = try AppBuilder(project: project, release: true).build()
            try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
            let dest = (outDir as NSString).appendingPathComponent("app")
            try? FileManager.default.removeItem(atPath: dest)
            try FileManager.default.copyItem(atPath: exe, toPath: dest)
            print("Built \(dest). Run it in the project's folder, or with --dir: LYN_ENV=production \(dest) --port 8080")
            return 0
        }
        // A showcase app, whose code is in this CLI: its first page
        _ = try project.refresh(force: true)
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let app = LynApp(project: project)
        let html = app.handle(Request(method: "GET", uri: "/")).bodyString
        try html.write(toFile: (outDir as NSString).appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        if let lynJs = BrowserRuntime.source(for: "lyn") {
            try lynJs.write(toFile: (outDir as NSString).appendingPathComponent("lyn.js"), atomically: true, encoding: .utf8)
        }
        print("Built static bundle into \(outDir)")
        return 0
    }

    private static func cmdCompile(_ args: [String]) throws -> Int32 {
        guard let file = positionals(args).first else {
            fputs("Usage: lyns compile <file.lyns> [--out-swift=path] [--out-js=path]\n", stderr); return 1
        }
        let source = try String(contentsOfFile: file, encoding: .utf8)
        let compiled = try FileCompiler.compile(source: source, filePath: file)
        if let outSwift = flagValue("--out-swift", in: args) {
            try compiled.swiftCode.write(toFile: outSwift, atomically: true, encoding: .utf8)
        } else {
            print(compiled.swiftCode)
        }
        if let outJs = flagValue("--out-js", in: args) {
            try compiled.jsCode.write(toFile: outJs, atomically: true, encoding: .utf8)
        }
        return 0
    }

    private static func cmdCache(_ args: [String]) throws -> Int32 {
        let project = LynProject(rootDir: targetDir(from: args))
        try project.freeze()
        print("Cached \(project.compiledFiles.count) compiled .lyns file(s) in \(project.cacheDir)")
        return 0
    }

    private static func cmdClear(_ args: [String]) throws -> Int32 {
        let project = LynProject(rootDir: targetDir(from: args))
        try project.clear()
        print("Cleared cache at \(project.cacheDir)")
        return 0
    }

    private static func cmdMigrate(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let migDir = flagValue("--dir", in: args) ?? (dir as NSString).appendingPathComponent("database/migrations")
        _ = LynProject(rootDir: dir)
        if !Db.isConnected() { _ = try Db.connect(Env.get("DB_DSN") ?? "sqlite:\((dir as NSString).appendingPathComponent("database/app.sqlite"))") }
        let ran = try Migrator.migrate(directory: migDir)
        print("Ran \(ran.count) migration(s): \(ran.joined(separator: ", "))")
        return 0
    }

    private static func cmdMigrateRollback(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let steps = Int(flagValue("--steps", in: args) ?? "1") ?? 1
        let migDir = flagValue("--dir", in: args) ?? (dir as NSString).appendingPathComponent("database/migrations")
        _ = LynProject(rootDir: dir)
        if !Db.isConnected() { _ = try Db.connect(Env.get("DB_DSN") ?? "sqlite:\((dir as NSString).appendingPathComponent("database/app.sqlite"))") }
        let rolled = try Migrator.rollback(directory: migDir, steps: steps)
        print("Rolled back \(rolled.count) migration(s).")
        return 0
    }

    private static func cmdMigrateStatus(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let migDir = flagValue("--dir", in: args) ?? (dir as NSString).appendingPathComponent("database/migrations")
        _ = LynProject(rootDir: dir)
        if !Db.isConnected() { _ = try Db.connect(Env.get("DB_DSN") ?? "sqlite:\((dir as NSString).appendingPathComponent("database/app.sqlite"))") }
        for st in try Migrator.status(directory: migDir) {
            print("  [\(st.ran ? "ran" : "pending")] \(st.name)\(st.batch.map { " (batch \($0))" } ?? "")")
        }
        return 0
    }

    private static func cmdMakeComponent(_ args: [String]) throws -> Int32 {
        guard let name = positionals(args).first else { fputs("Usage: lyns make <ComponentName> [--island]\n", stderr); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let island = args.contains("--island")
        let clean = name.replacingOccurrences(of: ".lyns", with: "")
        let compName = (clean as NSString).lastPathComponent
        let dest = (dir as NSString).appendingPathComponent("ui/components/\(clean).lyns")
        let src = island
            ? "import LynSwift\n\nfunc \(compName)() -> LynNode {\n    var count = state(0)\n    return (<div class=\"card\"><h3>\(compName)</h3><button onClick={() => count = count + 1}>Count: {count}</button></div>)\n}\n"
            : "import LynSwift\n\nfunc \(compName)(title: String = \"\(compName)\") -> LynNode {\n    return (<section class=\"card\"><h3>{title}</h3></section>)\n}\n"
        try create(dest, src, args)
        return 0
    }

    private static func cmdMakeModel(_ args: [String]) throws -> Int32 {
        guard let name = positionals(args).first else { fputs("Usage: lyns make:model <Name> [dir] [-m]\n", stderr); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let table = name.lowercased() + "s"
        let modelsDir = (dir as NSString).appendingPathComponent("app/Models")
        let dest = (modelsDir as NSString).appendingPathComponent("\(name).swift")
        let code = """
        import LynSwift

        public enum \(name)Model {
            public static let repo = ModelRepo(ModelSchema(
                table: "\(table)",
                fillable: ["name"],
                casts: [:],
                timestamps: true
            ))
        }
        """
        try create(dest, code, args)
        if args.contains("-m") || args.contains("--migration") {
            _ = try cmdMakeMigration(["create_\(table)_table", dir])
        }
        return 0
    }

    private static func cmdMakeCrud(_ args: [String]) throws -> Int32 {
        guard let model = positionals(args).first else { fputs("Usage: lyns make:crud <Model>\n", stderr); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let path = try UiKit.generateCrud(model: model, fields: [], projectDir: dir, useVirtualList: args.contains("--virtual"), requireAuth: args.contains("--auth"), force: args.contains("--force"))
        print("Generated CRUD page: \(path)")
        return 0
    }

    private static func cmdMakeMigration(_ args: [String]) throws -> Int32 {
        guard let rawName = positionals(args).first else { fputs("Usage: lyns make:migration <name> [dir]\n", stderr); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let migDir = flagValue("--dir", in: args) ?? (dir as NSString).appendingPathComponent("database/migrations")
        try FileManager.default.createDirectory(atPath: migDir, withIntermediateDirectories: true)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy_MM_dd_HHmmss"
        let slug = rawName.lowercased().replacingOccurrences(of: "[^a-z0-9_]", with: "_", options: .regularExpression)
        let dest = (migDir as NSString).appendingPathComponent("\(fmt.string(from: Date()))_\(slug).sql")
        try "-- up\n\n-- down\n".write(toFile: dest, atomically: true, encoding: .utf8)
        print("Created migration \(dest)")
        return 0
    }

    private static func cmdQueueWork(_ args: [String]) throws -> Int32 {
        let queue = flagValue("--queue", in: args) ?? "default"
        let maxJobs = Int(flagValue("--max-jobs", in: args) ?? "0") ?? 0
        let n = try Queue.work(queue: queue, maxJobs: maxJobs)
        print("Processed \(n) job(s) on queue '\(queue)'.")
        return 0
    }

    private static func cmdQueueStatus(_ args: [String]) throws -> Int32 {
        print(LynValue.object(Queue.stats()).toJSONString(pretty: true))
        return 0
    }

    private static func cmdQueueFailed(_ args: [String]) throws -> Int32 {
        print(LynValue.array(Queue.failed().map { .object($0) }).toJSONString(pretty: true))
        return 0
    }

    private static func cmdQueueRetry(_ args: [String]) throws -> Int32 {
        let arg = args.first ?? "all"
        let id = arg == "all" ? nil : Int64(arg)
        let n = try Queue.retryFailed(id: id)
        print("Retried \(n) failed job(s).")
        return 0
    }

    private static func cmdScheduleList() -> Int32 {
        for t in Schedule.list() {
            print("  \(t.cron.expression)  \(t.name)\(t.withoutOverlappingFlag ? " [no-overlap]" : "")")
        }
        return 0
    }

    private static func cmdScheduleRun() -> Int32 {
        let results = Schedule.runDue()
        var failed = false
        for r in results {
            print("  [\(r.status)] \(r.name)\(r.error.map { " — \($0)" } ?? "")")
            if r.status == "failed" { failed = true }
        }
        return failed ? 1 : 0
    }

    private static func cmdScheduleWork(_ args: [String]) -> Int32 {
        _ = cmdScheduleRun()
        return 0
    }

    private static func cmdSplitPlan(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let host = flagValue("--host", in: args) ?? "127.0.0.1"
        let basePort = Int(flagValue("--port", in: args) ?? "8080") ?? 8080
        let replicas = max(1, Int(flagValue("--replicas", in: args) ?? "1") ?? 1)
        let project = LynProject(rootDir: dir)
        _ = try project.refresh(force: true)

        var serviceFns: [String: [String]] = [:]
        for cf in project.compiledFiles {
            for fn in cf.functions {
                if let svc = fn.attributes.service, !svc.isEmpty {
                    serviceFns[svc, default: []].append(fn.name)
                }
            }
        }
        var plan = OrderedMap()
        var nextPort = basePort + 1
        for svc in serviceFns.keys.sorted() {
            var urls: [LynValue] = []
            for _ in 0..<replicas {
                urls.append(.string("http://\(host):\(nextPort)/_lyn/rpc"))
                nextPort += 1
            }
            plan[svc] = .array(urls)
        }
        print("Discovered @Service groups: \(serviceFns.keys.sorted().joined(separator: ", "))")
        print("LYN_SPLIT_SERVICES=\(LynValue.object(plan).toJSONString())")
        return 0
    }

    private static func cmdServiceKeygen(_ args: [String]) -> Int32 {
        let name = positionals(args).first ?? "gateway"
        let kp = ServiceAuth.generateKeypair()
        print("LYN_SERVICE_SIGNING_KEY=\(kp.privateKeyBase64)")
        print("LYN_SERVICE_PUBLIC_KEYS=\(name):\(kp.publicKeyBase64)")
        return 0
    }

    private static func cmdUiList() -> Int32 {
        for c in UiKit.catalog() {
            print("  \(c.name) — \(c.description)")
        }
        return 0
    }

    private static func cmdUiAdd(_ args: [String]) throws -> Int32 {
        guard let name = positionals(args).first else { fputs("Usage: lyns ui:add <Component> [dir]\n", stderr); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let dest = try UiKit.add(name, toProjectDir: dir, force: args.contains("--force"))
        print("Installed \(name) to \(dest)")
        return 0
    }

    private static func cmdUiExport(_ args: [String]) throws -> Int32 {
        guard let file = positionals(args).first else { fputs("Usage: lyns ui:export <file.lyns>\n", stderr); return 1 }
        let bundle = try UiKit.exportBundle(sourceFile: file, name: flagValue("--name", in: args), version: flagValue("--version", in: args) ?? "1.0.0")
        if let out = flagValue("--out", in: args) {
            let folder = (out as NSString).deletingLastPathComponent
            if !folder.isEmpty { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
            try bundle.write(toFile: out, atomically: true, encoding: .utf8)
            print("Exported bundle to \(out)")
        } else {
            print(bundle)
        }
        return 0
    }

    private static func cmdUiInstall(_ args: [String]) throws -> Int32 {
        guard let bundleFile = positionals(args).first else { fputs("Usage: lyns ui:install <bundle.lyn-ui.json>\n", stderr); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let json = try String(contentsOfFile: bundleFile, encoding: .utf8)
        let dest = try UiKit.installBundle(jsonString: json, toProjectDir: dir, force: args.contains("--force"))
        print("Installed bundle to \(dest)")
        return 0
    }

    static func targetDir(from args: [String]) -> String {
        if let explicit = flagValue("--dir", in: args) { return explicit }
        return positionals(args).first ?? FileManager.default.currentDirectoryPath
    }

    /// Flags that take a value as the next argument (`--port 8080`), which is not a folder or a name.
    private static let valueFlags: Set<String> = [
        "--host", "--port", "--replicas", "--service", "--out", "--format", "--queue", "--max-jobs", "--steps",
        "--dir", "--name", "--version", "--out-swift", "--out-js", "--status"
    ]

    /// The arguments that are neither flags nor the values of flags.
    static func positionals(_ args: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            if valueFlags.contains(args[i]) { i += 2; continue }
            if !args[i].hasPrefix("-") { out.append(args[i]) }
            i += 1
        }
        return out
    }

    static func flagValue(_ flag: String, in args: [String]) -> String? {
        for (i, a) in args.enumerated() {
            if a.hasPrefix(flag + "=") { return String(a.dropFirst(flag.count + 1)) }
            if a == flag && i + 1 < args.count { return args[i + 1] }
        }
        return nil
    }
}
