import Foundation

/// The app `lyns serve` and `lyns build` make: a program with the project's own Swift in it, which serves it.
public enum CompiledApp {
    static let usage = """
    A Lyn-Swift app. Without a command it serves:
      [--port 8080] [--host 127.0.0.1] [--dir the/app's/folder] [--admin] [--service NAME]
    Commands, with --dir as well:
      migrate | migrate:rollback [--steps=1] | migrate:status
      queue:work [--queue=high,default --max-jobs=N --stop-when-empty] | queue:status | queue:failed | queue:retry <id|all>
      schedule:list | schedule:run | schedule:work
    """

    static let commands = ["migrate", "migrate:rollback", "migrate:status", "queue:work", "queue:status", "queue:failed", "queue:retry", "schedule:list", "schedule:run", "schedule:work"]
    /// Of the app, of its commands, and of the programs that start it. Those with a value end in `=`
    private static let options = ["--port=", "--host=", "--dir=", "--admin", "--service=", "--no-hot", "--status=", "--supervised", "--render=", "--path=", "--steps=",
                                  "--queue=", "--max-jobs=", "--stop-when-empty", "--once", "--json", RunNow.flag]

    /// Refuses a command or an option that no app has: a misspelled one would serve.
    private static func check(_ args: [String]) throws {
        if let command = args.first, !command.hasPrefix("-"), !commands.contains(command) { throw LynFrameworkError("Unknown command '\(command)'. There are \(commands.joined(separator: ", ")) (see --help)") }
        for arg in args where arg.hasPrefix("--") && !options.contains(where: { $0.hasSuffix("=") ? arg.hasPrefix($0) || arg + "=" == $0 : arg == $0 }) {
            throw LynFrameworkError("Unknown option \(arg.prefix { $0 != "=" }) (see --help)")
        }
    }

    /// dir: the project's folder, or nil for the one it is started in (or `--dir`).
    /// - name: the app's name, for where lyn.json isn't
    /// - isBuilt: made by `lyns build`: production, unless APP_ENV or LYN_ENV says otherwise
    public static func main(
        arguments: [String] = CommandLine.arguments, dir: String? = nil, name: String? = nil, isBuilt: Bool = false,
        permissions: [(key: String, kind: String, file: String, line: Int)] = [],
        register: (RouteTable) throws -> Void, bootstrap: (LynApp) throws -> Void = { _ in }
    ) -> Int32 {
        var args = Array(arguments.dropFirst())
        if args.isEmpty, let page = RemoteDemo.pageToShow() { args = ["--render", page] }
        if args.first == RemoteDemo.jailFlag { return RemoteDemo.jail(Array(args.dropFirst())) }
        if args.contains("--help") || args.contains("-h") { print(usage); return 0 }
        RemoteDemo.launcher.current = Bundle.main.executablePath
        do {
            try check(args)
            let root = dir ?? CliApplication.flagValue("--dir", in: args) ?? FileManager.default.currentDirectoryPath
            guard FileManager.default.changeCurrentDirectoryPath(root) else { throw LynFrameworkError("No such folder: \(root)") }
            let project = LynProject(rootDir: root)
            project.builtName.current = name
            if isBuilt { Env.isProductionByDefault.current = true }
            let studioRun = args.first { $0.hasPrefix(RunNow.flag) }
            if !args.contains("--supervised") && studioRun == nil { project.announce() } // (`lyns serve` did)
            if let p = project.config.problem { throw p }
            try Env.checkFile()
            project.isCompiled = true
            // Mails and runs are kept for Studio while you develop (see ActivityStore)
            if !ActivityStore.isTestRun { ActivityStore.keepIn(project.cacheDir) }
            project.namedPermissions.current = permissions
            if !permissions.isEmpty { _ = Permissions.discoverInProject(project) }
            if let service = CliApplication.flagValue("--service", in: args) { Env.set("LYN_SERVICE", service) }
            // Opened by the first query; the bootstrap can connect another one
            if !Db.isConnected() { Db.register(dsn: project.config.dsn) }
            let command = args.first ?? ""
            if args.contains("--supervised") { exitWithParent() }
            if command.hasPrefix("migrate") { return try AppCommands.migrate(command, Array(args.dropFirst()), in: project) }
            let app = LynApp(project: project)
            try register(app.routes)
            try bootstrap(app)
            if let path = CliApplication.flagValue("--render", in: args) { return show(app, path) }
            // In the database, so that a restart (each change, under lyns serve) doesn't sign everyone out
            if Env.get("LYN_SERVICE") == nil { Session.useDefault(DatabaseSessions(whenUsed: "default")) }
            // `app queue:work`: the jobs and the tasks that the bootstrap set up
            if let studioRun, command == "schedule:run" { Terminal.showLinesAtOnce(); return RunNow.child(String(studioRun.dropFirst(RunNow.flag.count)), cacheDir: project.cacheDir) }
            if command.hasPrefix("queue:") || command.hasPrefix("schedule:") { return try AppCommands.run(command, Array(args.dropFirst())) }

            let production = Env.isProduction()
            if let program = Bundle.main.executablePath, !ActivityStore.isTestRun { RunNow.app.current = .init(program: program, root: project.rootDir, service: CliApplication.flagValue("--service", in: args)) }
            if !production {
                RunNow.removeOldRequests()
                app.buildStatus = CliApplication.flagValue("--status", in: args)
                if !args.contains("--no-hot") { try app.hot() }
                try app.enableStudio()
                // (for a browser at this computer only, and for admins once there are accounts)
                if app.adminPanel == nil && Env.get("LYN_SERVICE") == nil { _ = try? app.enableAdmin() }
            } else if (Env.get("APP_KEY") ?? "").utf8.count < Env.minSecretBytes {
                Terminal.error("[lyn] Warning: APP_KEY is \((Env.get("APP_KEY") ?? "").isEmpty ? "missing" : "shorter than \(Env.minSecretBytes) bytes"), so what is signed with it (tokens, OAuth, storage links) fails. Put one into .env or the environment: openssl rand -hex 32\n")
            }
            if args.contains("--admin") && app.adminPanel == nil { try app.enableAdmin() }

            let host = CliApplication.flagValue("--host", in: args) ?? "127.0.0.1"
            let portText = CliApplication.flagValue("--port", in: args) ?? "\(project.config.port)"
            guard let port = UInt16(portText) else { throw LynFrameworkError("Not a port: \(portText)") }
            Terminal.showLinesAtOnce()
            print("Lyn-Swift serving \(root) at http://\(host):\(port)\(production ? " (production)" : "")")
            if app.studio != nil { print("  Studio: http://\(host):\(port)\(Studio.prefix)") }
            if app.adminPanel != nil { print("  Admin:  http://\(host):\(port)\(app.adminPanel!.prefix)") }
            try app.serve(host: host, port: port, blocking: true)
            return 0
        } catch {
            Terminal.error("Error: \(error.localizedDescription)\n")
            return 1
        }
    }

    /// `app --render /about`: prints a page.
    private static func show(_ app: LynApp, _ path: String) -> Int32 {
        let page = app.handle(Request(uri: path, headers: ["host": "localhost"]))
        guard page.status == 200 else {
            Terminal.error("\(path) answers \(page.status)\n") // (the error itself is printed before)
            return 1
        }
        FileHandle.standardOutput.write(page.body)
        return 0
    }

    /// `lyns serve` holds the other end of stdin: when it ends, so does the app.
    private static func exitWithParent() {
        Thread.detachNewThread {
            var byte: UInt8 = 0
            while read(0, &byte, 1) > 0 {}
            exit(0)
        }
    }
}
