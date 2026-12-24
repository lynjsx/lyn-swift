import Foundation

/// The commands that work with an app's own database, jobs and scheduled tasks. `lyns queue:work` builds the app and runs
/// the command in it, as `dist/app queue:work` does by itself.
enum AppCommands {
    /// Runs a command in the project's app: its jobs are Swift of its own.
    static func inApp(_ command: String, _ args: [String]) throws -> Int32 {
        var names = CliApplication.positionals(args)
        var rest: [String] = []
        if command == "queue:retry", let id = names.first, id == "all" || Int64(id) != nil {
            rest.append(id)
            names.removeFirst()
        }
        let dir = CliApplication.flagValue("--dir", in: args) ?? names.first ?? FileManager.default.currentDirectoryPath
        let project = try CliApplication.opened(dir)
        for (i, a) in args.enumerated() where a.hasPrefix("--") && !a.hasPrefix("--dir") {
            rest.append(a)
            if ["--queue", "--max-jobs"].contains(a), i + 1 < args.count { rest.append(args[i + 1]) }
        }
        let exe = try AppBuilder(project: project, release: Env.isProduction()).build()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.currentDirectoryURL = URL(fileURLWithPath: project.rootDir)
        p.arguments = [command] + rest + ["--dir", project.rootDir, "--supervised"]
        let input = Pipe() // (the app ends when this end closes: with this program)
        p.standardInput = input
        try p.run()
        p.waitUntilExit()
        withExtendedLifetime(input) {}
        return p.terminationStatus
    }

    /// A command, inside the app.
    static func run(_ command: String, _ args: [String]) throws -> Int32 {
        Terminal.showLinesAtOnce()
        switch command {
        case "queue:work": return try work(args)
        case "queue:status": print(LynValue.object(try Queue.counts()).toJSONString(pretty: true))
        case "queue:failed" where try !args.contains("--json") && Queue.lastFailed(1).isEmpty: print("No failed jobs.")
        case "queue:failed": print(LynValue.array(try Queue.lastFailed(50).map { .object($0) }).toJSONString(pretty: true))
        case "queue:retry":
            let id = CliApplication.positionals(args).first ?? "all"
            guard id == "all" || Int64(id) != nil else { throw LynFrameworkError("queue:retry takes a job's id, or all") }
            print("Retried \(try Queue.retryFailed(id: Int64(id))) failed job(s).")
        case "schedule:list":
            if Schedule.list().isEmpty { print("No scheduled tasks.") }
            for t in Schedule.list() { print("  \(t.expression)  \(t.name)\(t.withoutOverlappingFlag ? " [no-overlap]" : "")\(t.problem.map { " [never runs: \($0)]" } ?? "")") }
        case "schedule:run": return due()
        case "schedule:work":
            if args.contains("--once") { return due() }
            print("Running scheduled tasks every minute. Stop with Ctrl+C.")
            while true {
                _ = due()
                // To the start of the next minute
                Thread.sleep(forTimeInterval: 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60) + 0.05)
            }
        default: throw LynFrameworkError("Unknown command '\(command)'")
        }
        return 0
    }

    /// How long a worker waits for a database that doesn't answer, in seconds
    static let patience = Locked(30.0)

    private static func work(_ args: [String]) throws -> Int32 {
        let queues = (CliApplication.flagValue("--queue", in: args) ?? "default").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let maxText = CliApplication.flagValue("--max-jobs", in: args) ?? "0"
        guard let limit = Int(maxText), limit >= 0 else { throw LynFrameworkError("--max-jobs takes a number") }
        let stop = args.contains("--stop-when-empty")
        if !stop { print("Working on \(queues.joined(separator: ", ")). Stop with Ctrl+C.") }
        var done = 0, away: Date?
        while limit == 0 || done < limit {
            // One at a time, so a job in an earlier queue goes first
            var ran = 0
            do {
                for q in queues where ran == 0 { ran = try Queue.work(queue: q, maxJobs: 1) }
                away = nil
            } catch {
                // The database is started again, or somebody holds it: that ends in a moment, and no worker is there if this one goes
                if away == nil { ErrorLog.report(error, at: "queue:work, which tries again for \(Int(patience.current)) seconds") }
                let since = away ?? Date()
                if Date().timeIntervalSince(since) >= patience.current { throw error }
                away = since
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }
            done += ran
            if ran == 0 {
                if stop { break }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        print("Processed \(done) job(s) on \(queues.joined(separator: ", ")).")
        return 0
    }

    private static func due() -> Int32 {
        let results = Schedule.runDue()
        for r in results { print("  [\(r.status)] \(r.name)\(r.error.map { ": \($0)" } ?? "")") }
        return results.contains { $0.status == "failed" } ? 1 : 0
    }

    /// The migrations need no code of the app, only its database (lyn.json's, or DB_DSN).
    /// - app: a built app's own project, whose folder needs no lyn.json
    static func migrate(_ command: String, _ args: [String], in app: LynProject? = nil) throws -> Int32 {
        let project = try app ?? CliApplication.opened(CliApplication.targetDir(from: args))
        guard FileManager.default.changeCurrentDirectoryPath(project.rootDir) else { throw LynFrameworkError("No such folder: \(project.rootDir)") }
        if !Db.isConnected() { Db.register(dsn: project.config.dsn) }
        let folder = CliApplication.flagValue("--path", in: args) ?? project.config.migrationsDir
        switch command {
        case "migrate":
            let ran = try Migrator.migrate(directory: folder)
            print(ran.isEmpty ? "Nothing to migrate." : "Ran \(ran.count) migration(s): \(ran.joined(separator: ", "))")
        case "migrate:rollback":
            guard let steps = Int(CliApplication.flagValue("--steps", in: args) ?? "1"), steps > 0 else { throw LynFrameworkError("--steps takes a number") }
            print("Rolled back \(try Migrator.rollback(directory: folder, steps: steps).count) migration(s).")
        default:
            let all = try Migrator.status(directory: folder)
            if all.isEmpty { print("No migrations in \(folder)") }
            for st in all { print("  [\(st.ran ? "ran" : "pending")] \(st.name)\(st.batch.map { " (batch \($0))" } ?? "")") }
        }
        return 0
    }
}
