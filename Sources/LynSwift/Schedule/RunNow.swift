import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Run now, in Lyn Studio: runs one task once, whatever its time and conditions say, as `lyns schedule:run` runs it. It runs
/// in a process of its own, so it has no request and nobody is signed in, one that calls exit() doesn't take the server
/// along, and a long one goes on when Studio has stopped waiting.
///
/// Which task it is stands in a file, and how it went is written into it: what the task prints goes to the server's log.
enum RunNow {
    /// The app's own program and folder, and its service's name. An app that `lyns` didn't make has none: its tasks run in the
    /// server's process, on a thread without a request.
    struct App { let program: String, root: String, service: String? }
    static let app = Locked<App?>(nil)
    /// How long Studio waits for the end of a task (a variable for tests)
    static let seconds = Locked(30.0)
    static let flag = "--studio="

    /// How it went, as `schedules/run` answers.
    struct Result {
        var status: String
        var durationMs: Double?
        var error: String?
        static func failed(_ why: String) -> Result { Result(status: "failed", error: why) }
        static let skipped = Result(status: "skipped", error: ActivityStore.stillRunning)

        var json: LynValue {
            ["ok": .bool(status == "ran" || status == "running"), "status": .string(status), "durationMs": durationMs.map { .double($0) } ?? .null, "error": error.map { .string($0) } ?? .null]
        }
    }

    static func id(_ index: Int, _ task: ScheduledTask) -> String { "\(index):\(task.name)" }

    /// The task with this id. One at the same place with another name isn't it.
    static func find(_ id: String) -> (index: Int, task: ScheduledTask)? {
        Schedule.list().enumerated().first { self.id($0.offset, $0.element).utf8.elementsEqual(id.utf8) }.map { ($0.offset, $0.element) }
    }

    // MARK: The server

    private static let going = Locked<Set<String>>([])

    /// Starts the task and waits for its end, for some time: what comes later is in its last run.
    static func start(_ id: String, _ task: ScheduledTask, _ store: ActivityStore) -> Result {
        guard going.withLock({ $0.insert(id).inserted }) else { return .skipped }
        let answer = Locked<Result?>(nil), done = DispatchSemaphore(value: 0), app = app.current
        let thread = Thread {
            answer.current = app.map { inProcess(of: $0, id, task, store) } ?? run(task, store)
            going.withLock { _ = $0.remove(id) }
            done.signal()
        }
        thread.stackSize = 8 << 20
        thread.start()
        _ = done.wait(timeout: .now() + seconds.current)
        return answer.current ?? Result(status: "running")
    }

    private static func inProcess(of app: App, _ id: String, _ task: ScheduledTask, _ store: ActivityStore) -> Result {
        var template = Array((FilePermissions.temporaryFolder.current as NSString).appendingPathComponent("lyn-run-now-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template) else { return .failed("Not run: there is no folder for its request (\(String(cString: strerror(errno))))") } // (only this user can open it)
        let folder = String(cString: made), file = folder + "/run.json", asked = ActivityStore.now() / 1_000_000
        defer { unlink(file); rmdir(folder) }
        do {
            try FilePermissions.writePrivateFile(LynValue.object(["id": .string(id), "server": .int(Int64(getpid()))]).toJSONData(), to: file)
            let child = try Child(app.program, ["schedule:run", flag + file, "--dir", app.root] + (app.service.map { ["--service", $0] } ?? []), folder: app.root)
            var began: Int64?
            while true {
                let ended = child.wait(seconds: 0.03)
                let found = read(file)
                began = found?.last?.startedAt ?? began
                if let found, found.status != "running" { // (the process may go on, for threads that the task started)
                    if let last = found.last { task.known.withLock { $0.last = last } }
                    if ended == nil { child.leave() }
                    return found.result
                }
                guard let ended else { continue }
                // Without the file: the task cleared the folder for temporary files. How it went is kept elsewhere too
                if found == nil, access(file, F_OK) != 0, let last = store.lastEnd(of: task), last.startedAt >= asked {
                    task.known.withLock { $0.last = last }
                    return Result(status: last.status, durationMs: last.durationMs, error: last.error)
                }
                if found == nil && access(file, F_OK) == 0 { return .failed("The app ended before it ran the task (\(ended)): the server's log may say why") }
                let why = "The task ended its process (\(ended))"
                task.known.withLock { $0.last = ActivityStore.LastRun(startedAt: began ?? ActivityStore.now() / 1_000_000, durationMs: nil, error: why) }
                return .failed(why)
            }
        } catch { return .failed(Mask.message(error)) }
    }

    /// What the file says so far; nil when its process hasn't read it yet.
    private static func read(_ file: String) -> (status: String, result: Result, last: ActivityStore.LastRun?)? {
        guard let said = FileManager.default.contents(atPath: file).flatMap({ try? LynValue.parseJSON($0) }), let status = said["status"]?.stringValue else { return nil }
        let result = Result(status: status, durationMs: said["durationMs"]?.doubleValue, error: said["error"]?.stringValue)
        return (status, result, said["startedAt"]?.int64Value.map { ActivityStore.LastRun(startedAt: $0, durationMs: result.durationMs, error: result.error) })
    }

    /// Removes the requests of servers that ended together with the task's process: nobody else does. Called when a server
    /// starts, so one with this process' number is an earlier server's (in a container they all have the same).
    static func removeOldRequests() {
        let all = FilePermissions.temporaryFolder.current, me = Int64(getpid())
        for name in (try? FileManager.default.contentsOfDirectory(atPath: all)) ?? [] where name.wholeMatch(of: /lyn-run-now-[A-Za-z0-9]{6}/) != nil {
            let folder = (all as NSString).appendingPathComponent(name), file = folder + "/run.json"
            var info = stat()
            guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { continue }
            // (one that was made just now may be without its file, or its task's process hasn't read it yet)
            guard let made = (try? FileManager.default.attributesOfItem(atPath: folder))?[.modificationDate] as? Date, Date().timeIntervalSince(made) > 60 else { continue }
            let server = FileManager.default.contents(atPath: file).flatMap { try? LynValue.parseJSON($0) }?["server"]?.int64Value
            if let server, server > 0, server != me, server <= Int64(Int32.max), kill(pid_t(server), 0) == 0 || errno == EPERM { continue }
            unlink(file); rmdir(folder)
        }
    }

    // MARK: The task's process

    /// `schedule:run --studio=<file>`: runs the one task that the file names.
    static func child(_ file: String, cacheDir: String) -> Int32 {
        signal(SIGPIPE, SIG_IGN) // (what it prints goes to a server that may end before it)
        let request = FileManager.default.contents(atPath: file).flatMap { try? LynValue.parseJSON($0) }
        // When that server is gone, nobody else removes the file: it may be gone already, and the task may end this process
        let server = request?["server"]?.int64Value
        func removeWhenAlone() { if let server, getppid() != server { unlink(file); rmdir((file as NSString).deletingLastPathComponent) } }
        removeWhenAlone()
        defer { removeWhenAlone() }
        func answer(_ r: Result, _ startedAt: Int64? = nil) {
            guard access(file, F_OK) == 0 else { return }
            let said: LynValue = ["server": server.map { .int($0) } ?? .null, "status": .string(r.status), "startedAt": startedAt.map { .int($0) } ?? .null, "durationMs": r.durationMs.map { .double($0) } ?? .null, "error": r.error.map { .string($0) } ?? .null]
            try? FilePermissions.writePrivateFile(said.toJSONData(), to: file)
        }
        guard let id = request?["id"]?.stringValue else {
            Terminal.error("\(flag)<file> is for Lyn Studio\n")
            return 1
        }
        guard let (_, task) = find(id) else {
            answer(.failed("`schedule:run` doesn't know this task: register it in the bootstrap"))
            return 1
        }
        let r = run(task, ActivityStore(cacheDir: cacheDir)) { answer(Result(status: "running"), $0) }
        answer(r, task.known.current.last?.startedAt)
        return r.status == "failed" ? 1 : 0
    }

    /// Runs a task here. One Run now of a task at a time, also of one that may overlap: a second click is a mistake.
    private static func run(_ task: ScheduledTask, _ store: ActivityStore, started: (Int64) -> Void = { _ in }) -> Result {
        let all = Schedule.list(), keys = ActivityStore.taskKeys(all.map(\.name))
        guard let i = all.firstIndex(where: { $0 === task }), let release = store.once(keys[i]) else { return .skipped }
        defer { release() }
        switch Schedule.runNow(task, started: { started(ActivityStore.now() / 1_000_000) }) {
        case .isRunning: return .skipped
        case .noLock(let why): return .failed(Mask.message(why))
        case .ended(let last, let error):
            if let error { ErrorLog.report(error, at: "the scheduled task '\(task.name)'") }
            return Result(status: last.status, durationMs: last.durationMs, error: last.error)
        }
    }
}

/// A program of the app's own that may go on by itself: what it prints goes to this one's log.
private final class Child: @unchecked Sendable {
    private var pid: pid_t = 0

    init(_ program: String, _ arguments: [String], folder: String) throws {
        var ends: [[Int32]] = []
        for _ in 0..<2 {
            var p: [Int32] = [0, 0]
            guard pipe(&p) == 0 else { throw LynFrameworkError("Can't start \(program): \(String(cString: strerror(errno)))") }
            for fd in p { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            ends.append(p)
        }
        let environment = ProcessInfo.processInfo.environment
        do { pid = try Spawn.start(program, arguments, environment: environment, folder: folder, out: ends[0][1], err: ends[1][1], group: false) } catch {
            for p in ends { close(p[0]); close(p[1]) }
            throw error
        }
        for (p, to) in zip(ends, [Int32(1), 2]) {
            close(p[1])
            let from = p[0]
            Thread.detachNewThread {
                var bytes = [UInt8](repeating: 0, count: 8192)
                while true {
                    let n = Foundation.read(from, &bytes, bytes.count)
                    if n > 0 { _ = Foundation.write(to, bytes, n) } else if n == 0 || errno != EINTR { break }
                }
                close(from)
            }
        }
    }

    /// How it ended, or nil when it hasn't after this time.
    func wait(seconds: Double) -> String? {
        let until = Date().addingTimeInterval(seconds)
        while true {
            var status: Int32 = 0
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid { return status & 0x7f == 0 ? "exit code \((status >> 8) & 0xff)" : "signal \(status & 0x7f)" }
            if r < 0 && errno != EINTR { return "its end isn't known" }
            if Date() >= until { return nil }
            usleep(3000)
        }
    }

    /// It may go on; when it ends, the system is told that somebody noticed.
    func leave() { let pid = pid; Thread.detachNewThread { var s: Int32 = 0; while waitpid(pid, &s, 0) < 0 && errno == EINTR {} } }
}
