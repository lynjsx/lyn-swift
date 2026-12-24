import Foundation

/// The `lyns` command: `usage` lists what it does, and `CommandOptions` the options of each command.
public enum CliApplication {
    public static let version = "0.7.0"

    @discardableResult
    public static func run(args rawArgs: [String]) -> Int32 {
        let args = Array(rawArgs.dropFirst())
        guard let cmd = args.first else {
            printUsage()
            return 0
        }
        let rest = Array(args.dropFirst())
        // Asked for how a command is used: it isn't run (`lyns migrate --help` ran the migrations)
        if let asked = cmd == "help" ? rest.first : rest.contains(where: { $0 == "--help" || $0 == "-h" }) ? cmd : nil, let text = usage(of: asked) {
            print(text)
            return 0
        }
        do {
            try CommandOptions.check(cmd, rest)
            switch cmd {
            case "-h", "--help", "help":
                printUsage(); return 0
            case "-v", "--version", "version":
                print("lyn-swift \(version) (.lyns)"); return 0
            case "new": return try cmdNew(rest)
            case "check": return try cmdCheck(rest)
            case "list": return try cmdList(rest)
            case "serve", "dev": return try cmdServe(rest)
            case "build": return try cmdBuild(rest)
            case "compile": return try cmdCompile(rest)
            case "cache": return try cmdCache(rest)
            case "clear": return try cmdClear(rest)
            case "make", "make:component": return try cmdMakeComponent(rest)
            case "make:page": return try cmdMakePage(rest)
            case "make:model": return try cmdMakeModel(rest)
            case "make:crud": return try cmdMakeCrud(rest)
            case "make:migration": return try cmdMakeMigration(rest)
            case "migrate", "migrate:rollback", "migrate:status": return try AppCommands.migrate(cmd, rest)
            case "queue:work", "queue:status", "queue:failed", "queue:retry", "schedule:list", "schedule:run", "schedule:work":
                return try AppCommands.inApp(cmd, rest)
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
            case RemoteDemo.jailFlag: return RemoteDemo.jail(rest)
            case "hmr":
                print("Lyn-Swift built-in native SSE HMR is active on GET /_lyn/hmr (no external binary required).")
                return 0
            default:
                Terminal.error("Unknown command '\(cmd)' (see lyns help)\n")
                return 1
            }
        } catch {
            Terminal.error("Error: \(error.localizedDescription)\n")
            return 1
        }
    }

    /// The lines of the usage about one command, or nil when there is no such command.
    static func usage(of given: String) -> String? {
        let command = CommandOptions.aliases[given] ?? given
        var lines: [Substring] = [], isIt = false
        for line in usage.split(separator: "\n") {
            let indent = line.prefix { $0 == " " }.count
            // (a line that begins further right goes on with the one above)
            if indent <= 2 {
                let names = line.dropFirst(2).components(separatedBy: " | ").map { $0.prefix { $0 != " " } }
                isIt = indent == 2 && names.contains { $0 == command }
            }
            if isIt { lines.append(line) }
        }
        if lines.isEmpty { return nil }
        return "Usage: lyns <command> [options]\n\n\(lines.joined(separator: "\n"))\n\nEvery command: lyns --help."
    }

    public static func printUsage() { print(usage) }

    static let usage = """
    Lyn-Swift CLI (lyns v\(version)) — Full-stack reactive Swift web apps (.lyns, .lswift)

    Usage: lyns <command> [options]

    Project & Build:
      new <dir> [--minimal|--api|--saas] [--ext=lyns|lswift]
                                            Make an app: with sign-in, or without a database, without pages, or with projects too
      check [dir] [--format=text|github|json] Check all source files for errors
      list [dir] [--json]                   List pages, endpoints, components, RPCs
      serve [dir] [--host --port --admin --service NAME --no-hot]  Build the project's app and run it; rebuild on changes
      serve [dir] --split [--replicas=1]    The same, with each @Service in a program of its own
      build [dir] [--out=dist]              Build the app as one program, dist/app
      compile <file.lyns> [--out-swift --out-js]
      cache [dir]                           Compile and freeze production cache
      clear [dir]                           Delete compiled .lyn-cache

    Database, Queue & Scheduler:
      migrate [dir] [--path=database/migrations]  Run pending SQL migrations
      migrate:rollback [dir] [--steps=1]    Rollback last migration batch
      migrate:status [dir]                  Show migration status
      queue:work [dir] [--queue=high,default --max-jobs=N --stop-when-empty]
                                            Run the app's jobs until you stop it
      queue:status [dir]                    Show queue metrics
      queue:failed [dir]                    List dead-letter failed jobs
      queue:retry <id|all> [dir]            Retry failed job(s)
      schedule:list | schedule:run | schedule:work [dir] [--once]
                                            The app's tasks: list them, run those that are due, or run them every minute

    Generators, UI Kit, Mesh & Tooling:
      make:page <path> [dir]                Create a page: about, or blog/[slug]
      make:component <Name> [dir] [--island]  Create a component (make does the same)
      make:model <Name> [dir] [-m]          Create a model in app/models (+ migration)
      make:crud <Model> [dir] [--fields=name:string,price:float --virtual --public --auth --force]
                                            A page to find, add, change and delete a table's rows, and the table's migration
      make:migration <name> [dir]           Create timestamped SQL migration
      ui:list | ui:add <Name|--all> | ui:export <file> | ui:install <bundle>
      split:plan [dir] [--replicas=1]       Print microservice --split topology
      service:keygen [name]                 Generate Ed25519 microservice keypair
      lsp                                   Start LSP 3.17 server on stdio
      hmr                                   Show native SSE HMR status
      version                               Show the version
      help [command]                        Show this, or one command
    """

    // MARK: - Scaffolding (`lyns new`)

    public static func scaffoldProject(at dir: String, preset: String = "default") throws { try Scaffold.write(at: dir, preset: preset) }

    // MARK: - Subcommand Implementations

    /// The project in a folder, with a lyn.json that can be used.
    static func opened(_ dir: String) throws -> LynProject {
        let project = try existing(dir)
        project.announce()
        if let p = project.config.problem { throw p }
        return project
    }

    /// The project in a folder, which has to be there.
    private static func existing(_ dir: String) throws -> LynProject {
        let project = try LynProject(rootDir: AppFolder.find(dir))
        try Env.checkFile()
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
        let names = positionals(args)
        guard let dir = names.first else {
            Terminal.error("Usage: lyns new <dir> [--minimal|--api|--saas] [--ext=lyns|lswift]\n"); return 1
        }
        if names.count > 1 { throw LynFrameworkError("One folder at a time: \(names.joined(separator: ", "))") }
        var presets = Scaffold.presets.filter { args.contains("--" + $0) }
        if let given = flagValue("--preset", in: args) { presets.append(given) }
        guard presets.count < 2 else { throw LynFrameworkError("One preset at a time: \(presets.joined(separator: ", "))") }
        let preset = presets.first ?? "default"
        try Scaffold.write(at: dir, preset: preset, ext: flagValue("--ext", in: args) ?? SourceFile.extensions[0])
        print("Created \(Scaffold.appName((URL(fileURLWithPath: dir).standardizedFileURL.path as NSString).lastPathComponent)) (\(preset)) in \(dir)")
        print(Scaffold.nextSteps(dir, preset, lyns: Shell.lyns))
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
                print("OK: \(project.discoverSourceFiles().count) source file(s) checked with 0 errors. (Mistakes that only the Swift compiler sees show in lyns serve and lyns build.)")
            } else {
                for e in errors { print(e.errorDescription ?? e.message) }
            }
        }
        return errors.isEmpty ? 0 : 1
    }

    private static func cmdList(_ args: [String]) throws -> Int32 {
        let project = try opened(targetDir(from: args))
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
        // (a problem in lyn.json is shown in the terminal and put right while it runs, as one in a page)
        let project = try existing(targetDir(from: args))
        project.announce()
        let host = flagValue("--host", in: args) ?? "127.0.0.1"
        guard let port = flagValue("--port", in: args).map({ UInt16($0) }) ?? project.config.port else { throw LynFrameworkError("--port takes a number from 0 to 65535") }
        // (before the build, which takes a while)
        if port != 0 { let probe = HttpServer(host: host, port: port) { _ in Response.noContent() }; try probe.start(blocking: false); probe.stop() }
        var rest = ["--host", host, "--port", "\(port)"]
        if let s = flagValue("--service", in: args) { rest += ["--service", s] }
        rest += args.filter { $0 == "--admin" || $0 == "--no-hot" }
        guard args.contains("--split") else { return try AppBuilder(project: project, release: Env.isProduction()).serve(rest) }
        if rest.contains("--service") { Terminal.error("--split starts all services and the app: leave --service out\n"); return 1 }
        guard let n = Int(flagValue("--replicas", in: args) ?? "1"), (1...16).contains(n) else { Terminal.error("--replicas is a number from 1 to 16\n"); return 1 }
        return try AppBuilder(project: project, release: Env.isProduction()).serve(rest, replicas: n)
    }

    private static func cmdBuild(_ args: [String]) throws -> Int32 {
        let dir = targetDir(from: args)
        let project = try opened(dir)
        let outDir = flagValue("--out", in: args) ?? (project.rootDir as NSString).appendingPathComponent("dist")
        if !project.config.wrongKeys.isEmpty { throw AppBuilder.Failure(errors: project.config.wrongKeys, output: "") }
        print("Building \(project.rootDir) (optimized: this takes a minute or two the first time)")
        let builder = AppBuilder(project: project, release: true)
        builder.isBuild = true
        let exe = try builder.build()
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let dest = (outDir as NSString).appendingPathComponent("app")
        try? FileManager.default.removeItem(atPath: dest)
        try FileManager.default.copyItem(atPath: exe, toPath: dest)
        let program = Shell.quote(URL(fileURLWithPath: dest).standardizedFileURL.path)
        print("Built \(dest)")
        print("Next, in the folder of the app (or with --dir; .env or the environment needs an APP_KEY):\n  LYN_ENV=production \(program) migrate\n  LYN_ENV=production \(program) --port \(project.config.port)")
        return 0
    }

    private static func cmdCompile(_ args: [String]) throws -> Int32 {
        guard let file = positionals(args).first else {
            Terminal.error("Usage: lyns compile <file.lyns> [--out-swift=path] [--out-js=path]\n"); return 1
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
        let project = try opened(targetDir(from: args))
        if !project.config.wrongKeys.isEmpty { throw AppBuilder.Failure(errors: project.config.wrongKeys, output: "") }
        try project.freeze()
        print("Cached \(project.compiledFiles.count) compiled source file(s) in \(project.cacheDir)")
        return 0
    }

    private static func cmdClear(_ args: [String]) throws -> Int32 {
        let project = try opened(targetDir(from: args))
        try project.clear()
        print("Cleared cache at \(project.cacheDir)")
        return 0
    }

    private static func cmdMakeComponent(_ args: [String]) throws -> Int32 {
        guard let name = positionals(args).first else { Terminal.error("Usage: lyns make:component <Name> [dir] [--island]\n"); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let island = args.contains("--island")
        let clean = SourceFile.withoutExtension(name)
        let folders = clean.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let compName = folders.last ?? ""
        guard compName.wholeMatch(of: /[A-Z][A-Za-z0-9_]*/) != nil, folders.dropLast().allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil }) else {
            throw LynFrameworkError("'\(name)' isn't a component's name: Card, or cards/Card")
        }
        let project = try opened(dir)
        let dest = SourceFile.target(try generatedFolder(project, \.componentsDir), clean, project.config.fileExtension)
        let src = island
            ? "import LynSwift\n\nfunc \(compName)() -> LynNode {\n    var count = state(0)\n    return (<div class=\"card\"><h3>\(compName)</h3><button onClick={() => count = count + 1}>Count: {count}</button></div>)\n}\n"
            : "import LynSwift\n\nfunc \(compName)(title: String = \"\(compName)\") -> LynNode {\n    return (<section class=\"card\"><h3>{title}</h3></section>)\n}\n"
        try create(dest, src, args)
        return 0
    }

    /// `about`, `blog/[slug]`: the file is the address.
    private static func cmdMakePage(_ args: [String]) throws -> Int32 {
        guard let name = positionals(args).first else { Terminal.error("Usage: lyns make:page <path> [dir]\n"); return 1 }
        let project = try opened(positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath)
        guard let pages = project.config.pagesDir else { throw LynFrameworkError("lyn.json says that this project has no pages (\"pages\": false)") }
        let clean = SourceFile.withoutExtension(name.hasPrefix("/") ? String(name.dropFirst()) : name)
        let parts = clean.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9_-]+|\[[A-Za-z_][A-Za-z0-9_]*\]/) != nil }), clean.contains(/[A-Za-z]/) else {
            throw LynFrameworkError("'\(name)' isn't a page's path: about, or blog/[slug]")
        }
        let params = parts.filter { $0.hasPrefix("[") }.map { String($0.dropFirst().dropLast()) }
        // (a component's name is the project's own: blog/index is BlogIndex)
        let words = parts.flatMap { $0.split { !$0.isLetter && !$0.isNumber } }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        let component = (words.first?.isLetter ?? false ? "" : "Page") + words + "Page"
        let title = parts.last { !$0.hasPrefix("[") && $0 != "index" }.map(CrudPage.Field.label) ?? "Home"
        let source = """
        import LynSwift

        func \(component)(\(params.map { $0 + ": String" }.joined(separator: ", "))) -> LynNode {
            Page.title("\(title.replacingOccurrences(of: "-", with: " "))")
            return (
                <main>
                    <h1>\(title.replacingOccurrences(of: "-", with: " "))</h1>\(params.map { "\n            <p>\($0): {\($0)}</p>" }.joined())
                </main>
            )
        }

        """
        let file = SourceFile.target(project.path(pages), clean, project.config.fileExtension)
        guard file.hasPrefix(project.rootDir + "/") else { throw LynFrameworkError("\(file) is outside the project, so nothing was written there") }
        try create(file, source, args)
        let address = "/" + parts.map { $0.hasPrefix("[") ? "{" + $0.dropFirst().dropLast() + "}" : $0 }.joined(separator: "/")
        print("Its address: \(address == "/index" ? "/" : address.hasSuffix("/index") ? String(address.dropLast(6)) : address)")
        return 0
    }

    private static func cmdMakeModel(_ args: [String]) throws -> Int32 {
        guard let name = positionals(args).first else { Terminal.error("Usage: lyns make:model <Name> [dir] [-m]\n"); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        guard name.wholeMatch(of: /[A-Z][A-Za-z0-9_]*/) != nil else { throw LynFrameworkError("'\(name)' isn't a model's name: Post, BlogPost") }
        let table = CrudPage.table(of: name)
        let modelsDir = (try opened(dir).rootDir as NSString).appendingPathComponent("app/models")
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
            _ = try cmdMakeMigration(["create_\(table)_table", dir], fields: [("name", "string")])
        }
        return 0
    }

    private static func cmdMakeCrud(_ args: [String]) throws -> Int32 {
        guard let model = positionals(args).first else { Terminal.error("Usage: lyns make:crud <Model> [dir] [--fields=name:string,price:float] [--virtual] [--public] [--force]\n"); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        if args.contains("--public") && args.contains("--auth") { throw LynFrameworkError("--public opens the page to everyone, and --auth asks for a sign-in: take one of them") }
        let project = try opened(dir), folder = FileManager.default.currentDirectoryPath
        guard FileManager.default.changeCurrentDirectoryPath(project.rootDir) else { throw LynFrameworkError("No such folder: \(dir)") }
        if !Db.isConnected() { Db.register(dsn: project.config.dsn) }
        let made = try UiKit.generateWithTable(
            model: model, fields: UiKit.crudFields(flagValue("--fields", in: args) ?? ""), in: project, isPublic: args.contains("--public"), virtual: args.contains("--virtual"), force: args.contains("--force")
        )
        print("Created \(made.page.file)")
        if let m = made.migration { print("Created \(m)") }
        print(made.nextSteps(project, lyns: Shell.lyns, from: folder))
        return 0
    }

    private static func cmdMakeMigration(_ args: [String], fields: [(name: String, type: String)] = []) throws -> Int32 {
        guard let rawName = positionals(args).first else { Terminal.error("Usage: lyns make:migration <name> [dir]\n"); return 1 }
        let dir = positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath
        let project = try opened(dir)
        let slug = rawName.lowercased().replacingOccurrences(of: "[^a-z0-9_]", with: "_", options: .regularExpression)
        // create_orders and create_orders_table make the table; any other name says what it does itself
        let table = slug.wholeMatch(of: /create_([a-z_][a-z0-9_]*?)(_table)?/).map { String($0.1) }
        print("Created \(try project.newMigration(slug, table.map { MigrationFile.create($0, fields) } ?? "-- up\n\n-- down\n", folder: flagValue("--dir", in: args)))")
        return 0
    }

    private static func cmdSplitPlan(_ args: [String]) throws -> Int32 {
        let project = try opened(targetDir(from: args))
        let host = flagValue("--host", in: args) ?? "127.0.0.1"
        let basePort = flagValue("--port", in: args).flatMap { Int($0) } ?? Int(project.config.port)
        let replicas = max(1, Int(flagValue("--replicas", in: args) ?? "1") ?? 1)
        _ = try project.refresh(force: true)

        let serviceFns = project.serviceFunctions()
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
        var names = positionals(args)
        if args.contains("--all") {
            let dir = try opened(names.first ?? targetDir(from: args)).rootDir
            for c in UiKit.catalog() {
                do { print("Installed \(c.name) to \(try UiKit.add(c.name, toProjectDir: dir, force: args.contains("--force")))") } catch let e as LynFrameworkError where e.localizedDescription.hasPrefix("Component already exists") {
                    print("\(c.name) is there already (--force writes over it)")
                }
            }
            return 0
        }
        guard !names.isEmpty else { Terminal.error("Usage: lyns ui:add <Component|--all> [dir]\n"); return 1 }
        let name = names.removeFirst(), dir = try opened(names.first ?? targetDir(from: [])).rootDir
        let dest = try UiKit.add(name, toProjectDir: dir, force: args.contains("--force"))
        print("Installed \(name) to \(dest)")
        return 0
    }

    private static func cmdUiExport(_ args: [String]) throws -> Int32 {
        guard let file = positionals(args).first else { Terminal.error("Usage: lyns ui:export <file.lyns>\n"); return 1 }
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
        guard let bundleFile = positionals(args).first else { Terminal.error("Usage: lyns ui:install <bundle.lyn-ui.json>\n"); return 1 }
        let dir = try opened(positionals(args).dropFirst().first ?? FileManager.default.currentDirectoryPath).rootDir
        let json = try String(contentsOfFile: bundleFile, encoding: .utf8)
        let dest = try UiKit.installBundle(jsonString: json, toProjectDir: dir, force: args.contains("--force"))
        print("Installed bundle to \(dest)")
        return 0
    }

    /// A folder of lyn.json that the generators write in: inside the project.
    static func generatedFolder(_ project: LynProject, _ folder: KeyPath<LynProjectConfig, String>) throws -> String {
        let path = project.path(project.config[keyPath: folder])
        guard path.hasPrefix(project.rootDir + "/") else { throw LynFrameworkError("\(path) is outside the project, so nothing was written there", status: 422) }
        return path
    }

    static func targetDir(from args: [String]) -> String {
        if let explicit = flagValue("--dir", in: args) { return explicit }
        return positionals(args).first ?? FileManager.default.currentDirectoryPath
    }

    /// Flags that take a value as the next argument (`--port 8080`), which is not a folder or a name.
    private static let valueFlags: Set<String> = [
        "--host", "--port", "--replicas", "--service", "--out", "--format", "--queue", "--max-jobs", "--steps",
        "--dir", "--name", "--version", "--out-swift", "--out-js", "--status", "--path", "--fields", "--preset", "--ext"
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
