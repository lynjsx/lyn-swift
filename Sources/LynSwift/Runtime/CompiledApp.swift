import Foundation

/// The app `lyns serve` and `lyns build` make: a program with the project's own Swift in it, which serves it.
public enum CompiledApp {
    /// dir: the project's folder, or nil for the one it is started in (or `--dir`).
    public static func main(
        arguments: [String] = CommandLine.arguments, dir: String? = nil,
        permissions: [(key: String, kind: String, file: String, line: Int)] = [],
        register: (RouteTable) throws -> Void, bootstrap: (LynApp) throws -> Void = { _ in }
    ) -> Int32 {
        let args = Array(arguments.dropFirst())
        do {
            let root = dir ?? CliApplication.flagValue("--dir", in: args) ?? FileManager.default.currentDirectoryPath
            guard FileManager.default.changeCurrentDirectoryPath(root) else { throw LynFrameworkError("No such folder: \(root)") }
            let project = LynProject(rootDir: root)
            if let p = project.config.problem { throw p }
            project.isCompiled = true
            project.namedPermissions.current = permissions
            if !permissions.isEmpty { _ = Permissions.discoverInProject(project) }
            if let service = CliApplication.flagValue("--service", in: args) { Env.set("LYN_SERVICE", service) }
            if !Db.isConnected() {
                let dsn = Env.get("DB_DSN") ?? "sqlite:database/app.sqlite"
                if dsn.hasPrefix("sqlite:") {
                    let folder = (String(dsn.dropFirst(7)) as NSString).deletingLastPathComponent
                    if !folder.isEmpty { try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
                }
                _ = try Db.connect(dsn)
            }
            let command = args.first ?? ""
            if args.contains("--supervised") { exitWithParent() }
            if command.hasPrefix("migrate") { return try AppCommands.migrate(command, Array(args.dropFirst())) }
            let app = LynApp(project: project)
            try register(app.routes)
            try bootstrap(app)
            // In the database, so that a restart (each change, under lyns serve) doesn't sign everyone out
            if Env.get("LYN_SERVICE") == nil { try Session.useDefault { try DatabaseSessions() } }
            // `app queue:work`: the jobs and the tasks that the bootstrap set up
            if command.hasPrefix("queue:") || command.hasPrefix("schedule:") { return try AppCommands.run(command, Array(args.dropFirst())) }

            let production = Env.isProduction()
            if !production {
                app.buildStatus = CliApplication.flagValue("--status", in: args)
                if !args.contains("--no-hot") { try app.hot() }
                try app.enableStudio()
            }
            if args.contains("--admin") && app.adminPanel == nil { try app.enableAdmin(AdminPanelConfig(requireLogin: production)) }

            let host = CliApplication.flagValue("--host", in: args) ?? "127.0.0.1"
            let portText = CliApplication.flagValue("--port", in: args) ?? "8080"
            guard let port = UInt16(portText) else { throw LynFrameworkError("Not a port: \(portText)") }
            Terminal.showLinesAtOnce()
            try app.serve(host: host, port: port, blocking: true) {
                print("Lyn-Swift serving \(root) at http://\(host):\(port)\(production ? " (production)" : "")")
                if app.studio != nil { print("  Studio: http://\(host):\(port)\(Studio.prefix)") }
                if app.adminPanel != nil { print("  Admin:  http://\(host):\(port)\(AdminPanel.defaultPrefix)") }
            }
            return 0
        } catch {
            Terminal.error("Error: \(error.localizedDescription)\n")
            return 1
        }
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
