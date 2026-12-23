import XCTest
@testable import LynSwift

/// Run now in an app that `lyns` made: the task runs in a process of its own. lyn-php's docs/studio-api.md, "Activity".
final class RunNowTests: ServerTestCase {
    private static let names = ["fine", "throws", "ends", "ends well", "crashes", "slow", "leaves", "goes on", "who", "alone", "clears", "clears and ends", "clears and throws"]
    private static let bootstrap = """
    import Foundation
    import LynSwift

    func note(_ what: String) {
        let old = (try? String(contentsOfFile: "runs.txt", encoding: .utf8)) ?? ""
        try? (old + what + "\\n").write(toFile: "runs.txt", atomically: true, encoding: .utf8)
    }
    func wait(_ file: String) { for _ in 0..<3000 { if FileManager.default.fileExists(atPath: file) { return }; Thread.sleep(forTimeInterval: 0.01) } }

    func bootstrap(_ app: LynApp) throws {
        // (nothing is there before a request or a task asks for the time that it takes to start)
        if FileManager.default.fileExists(atPath: "slow-start"), CommandLine.arguments.contains("schedule:run") { Thread.sleep(forTimeInterval: 1) }
        Schedule.call("fine") {
            note("fine in \\(getpid())")
            print("the task says hello")
            try Mailer.send(MailMessage().from("shop@example.com").to("ann@example.com").subject("From a task").text("hello"))
            _ = Live.publish(channel: "news", event: "ran", payload: ["n": 1])
        }
        Schedule.call("throws") { throw LynFrameworkError("redis://app:S3cr/et@1@cache.example refused") }
        Schedule.call("ends") { note("ends"); exit(5) }
        Schedule.call("ends well") { exit(0) }
        Schedule.call("crashes") { fatalError("on purpose") }
        Schedule.call("slow") { note("slow began"); wait("go"); note("slow ended") }
        Schedule.call("leaves") {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "while [ -e lyn.json ] && [ ! -e stop ]; do sleep 0.05; done"]
            try p.run()
            note("leaves")
            exit(3)
        }.withoutOverlapping()
        Schedule.call("goes on") {
            try "\\(ProcessInfo.processInfo.processIdentifier)".write(toFile: "pid", atomically: true, encoding: .utf8)
            atexit { while access("end", F_OK) != 0 { usleep(20_000) } }
        }
        Schedule.call("who") { note(Auth.user() == nil ? "nobody" : "somebody") }
        Schedule.call("alone") { note("alone") }.withoutOverlapping()
        Schedule.call("clears") {
            let file = CommandLine.arguments.first { $0.hasPrefix("--studio=") }!.dropFirst(9)
            try FileManager.default.removeItem(atPath: (String(file) as NSString).deletingLastPathComponent)
        }
        for name in ["clears and ends", "clears and throws"] {
            Schedule.call(name) {
                let file = CommandLine.arguments.first { $0.hasPrefix("--studio=") }!.dropFirst(9)
                try FileManager.default.removeItem(atPath: (String(file) as NSString).deletingLastPathComponent)
                if name == "clears and ends" { exit(4) }
                throw LynFrameworkError("it threw")
            }
        }
        app.routes.addEndpoint(EndpointRoute(pattern: "/signin", name: "signin", params: []) { request, _ in
            Auth.login(["id": "7", "name": "Ann"], request: request)
            return Response.text("in")
        })
    }
    """

    private func makeApp() throws -> String {
        try folder(["lyn.json": "{ \"pages\": \"ui/pages\", \"bootstrap\": \"app/bootstrap.swift\" }", "app/bootstrap.swift": Self.bootstrap, "ui/pages/index.lyns": "import LynSwift\n\nfunc Home() -> LynNode { return (<p>home</p>) }\n"])
    }
    private func ask(_ t: AppTester, _ action: String, _ body: LynValue? = nil) throws -> LynValue {
        let headers = [Studio.headerName: "1", "Content-Type": "application/json"]
        let r = body.map { t.post("/_lyn/studio/api/\(action)", body: $0.toJSONString(), headers: headers) } ?? t.get("/_lyn/studio/api/\(action)", headers: headers)
        XCTAssertEqual(r.status, 200, "\(action): \(r.body)")
        return try r.json()
    }
    private static func id(_ name: String) -> LynValue { .string("\(names.firstIndex(of: name)!):\(name)") }
    private func run(_ t: AppTester, _ name: String) throws -> LynValue { try ask(t, "schedules/run", ["id": Self.id(name)]) }
    private func task(_ t: AppTester, _ name: String) throws -> LynValue { try XCTUnwrap(try ask(t, "schedules")["tasks"]?.arrayValue?.first { $0["name"] == .string(name) }) }
    private func runs(_ dir: String) -> [String] { ((try? String(contentsOfFile: dir + "/runs.txt", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    private func waitUntil(_ what: String, _ ok: () throws -> Bool) rethrows {
        for _ in 0..<1000 { if try ok() { return }; Thread.sleep(forTimeInterval: 0.01) }
        XCTFail(what)
    }
    private func leftovers() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: TestFolders.all).filter { $0.range(of: "^lyn-run-now-\\w{6}$", options: .regularExpression) != nil })
    }

    /// (a folder of an app that isn't this test's comes and goes)
    private func noRequestStaysBehind(_ before: Set<String>) throws {
        let new = try leftovers().subtracting(before)
        try waitUntil("no request stays behind") { try leftovers().isDisjoint(with: new) }
    }

    func testInTheRealServer() throws {
        let dir = try makeApp(), log = dir + "/log.txt", before = try leftovers()
        let app = try RunningApp(dir, [], [:], log: log)
        defer { app.stop() }
        let t = app.visitor()
        XCTAssertEqual(try ask(t, "schedules")["scope"], "shared", "the last runs are kept for every process")
        _ = try ask(t, "mail"); _ = try ask(t, "live") // (what is kept is kept while somebody looks)

        let fine = try run(t, "fine")
        XCTAssertEqual(fine["status"], "ran"); XCTAssertEqual(fine["ok"], true); XCTAssertEqual(fine["error"], .null); XCTAssertNotNil(fine["durationMs"]?.doubleValue)
        XCTAssertEqual(runs(dir).count, 1); XCTAssertNotEqual(runs(dir).first, "fine in \(app.process.processIdentifier)", "in a process of its own")
        try waitUntil("what it printed is in the server's log") { try String(contentsOfFile: log, encoding: .utf8).contains("the task says hello") }
        let mail = try XCTUnwrap(try ask(t, "mail")["messages"]?.arrayValue); XCTAssertEqual(mail.map { $0["subject"] }, ["From a task"], "mail from another process is kept too")
        XCTAssertEqual(try ask(t, "live")["events"]?.arrayValue?.filter { $0["event"] == "ran" }.count, 1)

        let failed = try run(t, "throws")
        XCTAssertEqual(failed["status"], "failed"); XCTAssertEqual(failed["ok"], false); XCTAssertEqual(failed["error"], "redis://••••••••@cache.example refused")
        try waitUntil("the log says it") { try String(contentsOfFile: log, encoding: .utf8).contains("the scheduled task 'throws'") }

        XCTAssertEqual(try run(t, "ends")["error"], "The task ended its process (exit code 5)")
        XCTAssertEqual(try run(t, "ends well")["error"], "The task ended its process (exit code 0)", "exit(0) isn't the end of a task")
        XCTAssertTrue(try run(t, "crashes")["error"]?.stringValue?.hasPrefix("The task ended its process (signal ") ?? false)
        let clears = try run(t, "clears")
        XCTAssertEqual(clears["status"], "ran", "how it went is known, though the task cleared the temporary files: \(clears)"); XCTAssertEqual(clears["error"], .null); XCTAssertNotNil(clears["durationMs"]?.doubleValue)
        XCTAssertEqual(try task(t, "clears")["lastRun"]?["status"], "ran")
        XCTAssertEqual(try run(t, "clears and ends")["error"], "The task ended its process (exit code 4)", "not how it went before")
        XCTAssertEqual(try run(t, "clears and throws")["error"], "it threw")
        XCTAssertEqual(try task(t, "clears")["running"], false)
        for name in ["ends", "ends well", "crashes"] { XCTAssertEqual(try task(t, name)["lastRun"]?["status"], "failed", name); XCTAssertEqual(try task(t, name)["running"], false, name) }
        XCTAssertTrue(app.process.isRunning)

        // Somebody is signed in to the app, but not in the task
        try t.get("/signin").assertOk()
        XCTAssertEqual(try run(t, "who")["status"], "ran"); XCTAssertEqual(runs(dir).last, "nobody")
        try noRequestStaysBehind(before)

        // A new server knows the mail and the last runs
        app.stop()
        let again = try RunningApp(dir)
        defer { again.stop() }
        XCTAssertEqual(try ask(again.visitor(), "mail")["messages"]?.arrayValue?.count, 1)
        XCTAssertEqual(try task(again.visitor(), "fine")["lastRun"]?["status"], "ran")
        XCTAssertEqual(try task(again.visitor(), "throws")["lastRun"]?["error"], failed["error"])
    }

    func testAtOnceInTheRealServer() throws {
        let dir = try makeApp(), app = try RunningApp(dir)
        defer { app.stop(); try? "".write(toFile: dir + "/stop", atomically: true, encoding: .utf8) }
        let t = app.visitor(), first = Locked<LynValue?>(nil), ended = DispatchSemaphore(value: 0)
        let origin = app.origin
        let headers = [Studio.headerName: "1", "Content-Type": "application/json"], body = LynValue.object(["id": Self.id("slow")]).toJSONString()
        Thread.detachNewThread { first.current = try? AppTester(origin: origin).post("/_lyn/studio/api/schedules/run", body: body, headers: headers).json(); ended.signal() }
        try waitUntil("it began") { runs(dir) == ["slow began"] }
        XCTAssertEqual(try task(t, "slow")["running"], true)
        XCTAssertEqual(try run(t, "slow"), ["ok": false, "status": "skipped", "durationMs": .null, "error": "Not run: it is still running"])
        XCTAssertEqual(try run(t, "who")["status"], "ran", "another one isn't held up")
        try "".write(toFile: dir + "/go", atomically: true, encoding: .utf8)
        XCTAssertEqual(ended.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(first.current?["status"], "ran"); XCTAssertEqual(try task(t, "slow")["running"], false)
        XCTAssertEqual(runs(dir), ["slow began", "nobody", "slow ended"])

        // The task's process is gone, what it started goes on: that has none of its locks
        for _ in 0..<2 { XCTAssertEqual(try run(t, "leaves")["error"], "The task ended its process (exit code 3)") }
        XCTAssertEqual(runs(dir).filter { $0 == "leaves" }.count, 2)
        XCTAssertEqual(try task(t, "leaves")["running"], false)
        XCTAssertEqual(try run(t, "alone")["status"], "ran")
    }

    /// Without the server: how long Studio waits is given.
    func testATaskThatGoesOnWhenStudioHasStoppedWaiting() throws {
        let dir = try makeApp(), program = try RunningApp.build(dir), store = ActivityStore(cacheDir: dir + "/.lyn-cache")
        let locks = try folder(), before = try leftovers()
        Schedule.setLockDirectory(locks)
        RunNow.app.current = .init(program: program, root: dir, service: nil); RunNow.seconds.current = 0.2
        for name in Self.names { Schedule.call(name) { XCTFail("not in this process") } }
        func start(_ name: String) throws -> RunNow.Result { let (i, task) = try XCTUnwrap(RunNow.find("\(Self.names.firstIndex(of: name)!):\(name)")); return RunNow.start(RunNow.id(i, task), task, store) }
        func last(_ name: String) -> ActivityStore.LastRun? { RunNow.find("\(Self.names.firstIndex(of: name)!):\(name)")?.task.known.current.last }

        // One that needs longer to start than Studio waits: its request is there until it reads it
        try "".write(toFile: dir + "/slow-start", atomically: true, encoding: .utf8)
        XCTAssertEqual(try start("who").status, "running")
        XCTAssertEqual(try start("who").status, "skipped", "also before its process runs it")
        waitUntil("it ran") { last("who") != nil }
        XCTAssertNil(last("who")?.error); XCTAssertEqual(runs(dir), ["nobody"], "once")
        try FileManager.default.removeItem(atPath: dir + "/slow-start")

        XCTAssertEqual(try start("slow").status, "running")
        waitUntil("it began") { runs(dir).contains("slow began") }
        XCTAssertEqual(try start("slow").status, "skipped")
        try "".write(toFile: dir + "/go", atomically: true, encoding: .utf8)
        waitUntil("it ended") { last("slow") != nil }
        XCTAssertEqual(runs(dir), ["nobody", "slow began", "slow ended"]); XCTAssertEqual(last("slow")?.status, "ran")
        try noRequestStaysBehind(before)

        // It runs in another process already: another server's, or the scheduler's
        RunNow.seconds.current = 20
        let release = try XCTUnwrap(store.once(ActivityStore.taskKeys(Self.names)[Self.names.firstIndex(of: "who")!]))
        XCTAssertEqual(try start("who").status, "skipped"); release()
        XCTAssertEqual(try start("who").status, "ran")

        // The server that asked is gone, and the task ends its process
        let alone = try folder() + "/run", file = alone + "/run.json", p = Process()
        try FileManager.default.createDirectory(atPath: alone, withIntermediateDirectories: true)
        try LynValue.object(["id": Self.id("ends"), "server": 1]).toJSONString().write(toFile: file, atomically: true, encoding: .utf8)
        p.executableURL = URL(fileURLWithPath: program); p.arguments = ["schedule:run", RunNow.flag + file, "--dir", dir]
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 5, "it ran"); XCTAssertEqual(runs(dir).last, "ends")
        XCTAssertFalse(FileManager.default.fileExists(atPath: alone), "nobody else would remove its request")

        // Its server ends while the task runs: the request is removed when the task has ended
        let orphan = try folder() + "/run", request = orphan + "/run.json", server = Process()
        try FileManager.default.createDirectory(atPath: orphan, withIntermediateDirectories: true)
        try FileManager.default.removeItem(atPath: dir + "/go")
        server.executableURL = URL(fileURLWithPath: "/bin/sh"); server.arguments = ["-c", "printf '{\"id\": \"\(Self.names.firstIndex(of: "slow")!):slow\", \"server\": %s}' $$ > '\(request)'; '\(program)' schedule:run '\(RunNow.flag)\(request)' --dir '\(dir)' & wait"]
        let began = runs(dir).filter { $0 == "slow began" }.count
        try server.run()
        waitUntil("it began") { runs(dir).filter { $0 == "slow began" }.count == began + 1 }
        XCTAssertTrue(FileManager.default.fileExists(atPath: request), "its server may still read it")
        kill(server.processIdentifier, SIGKILL); server.waitUntilExit() // (terminate() would end the task too)
        try "".write(toFile: dir + "/go", atomically: true, encoding: .utf8)
        waitUntil("its request is removed") { !FileManager.default.fileExists(atPath: orphan) }
        XCTAssertEqual(runs(dir).last, "slow ended")

        // A process that goes on when its task has ended: the system is told that somebody noticed its end
        XCTAssertEqual(try start("goes on").status, "ran")
        let pid = try XCTUnwrap(pid_t(try String(contentsOfFile: dir + "/pid", encoding: .utf8)))
        XCTAssertEqual(kill(pid, 0), 0, "it goes on")
        try "".write(toFile: dir + "/end", atomically: true, encoding: .utf8)
        waitUntil("no process is left, not one that has ended either") { kill(pid, 0) != 0 }

        // A task that the bootstrap doesn't know, and a program that isn't there
        let other = Schedule.call("made elsewhere") {}
        XCTAssertEqual(RunNow.start("\(Self.names.count):made elsewhere", other, store).error, "`schedule:run` doesn't know this task: register it in the bootstrap")
        RunNow.app.current = .init(program: dir + "/gone", root: dir, service: nil)
        XCTAssertTrue(try start("who").error?.contains("Can't start") ?? false)
        RunNow.app.current = .init(program: "/usr/bin/true", root: dir, service: nil)
        XCTAssertEqual(try start("who").error, "The app ended before it ran the task (exit code 0): the server's log may say why")
    }

    func testRequestsOfServersThatEndedAreRemoved() throws {
        let all = FilePermissions.temporaryFolder.current, old = Date().addingTimeInterval(-120)
        func request(_ name: String, _ said: String?, made: Date) throws -> String {
            let folder = all + name
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(atPath: folder) }
            try said?.write(toFile: folder + "/run.json", atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: made], ofItemAtPath: folder)
            return folder
        }
        let gone = Process(); gone.executableURL = URL(fileURLWithPath: "/usr/bin/true"); try gone.run(); gone.waitUntilExit()
        let ended = gone.processIdentifier
        let removed = [
            try request("lyn-run-now-aaaaaa", "{\"id\": \"0:a\", \"server\": \(ended)}", made: old), try request("lyn-run-now-aaaaab", "{\"status\": \"running\", \"server\": \(ended)}", made: old),
            try request("lyn-run-now-aaaaac", "{\"id\": \"0:a\", \"server\": \(getpid())}", made: old), try request("lyn-run-now-aaaaad", nil, made: old), try request("lyn-run-now-aaaaae", "{\"id\"", made: old),
        ]
        let kept = [
            try request("lyn-run-now-aaaaba", "{\"id\": \"0:a\", \"server\": \(getppid())}", made: old), try request("lyn-run-now-aaaabb", "{\"id\": \"0:a\", \"server\": \(ended)}", made: Date()),
            try request("lyn-run-now-aaaabc", nil, made: Date()), try request("lyn-run-now-of-mine", nil, made: old),
        ]
        RunNow.removeOldRequests()
        for f in removed { XCTAssertFalse(FileManager.default.fileExists(atPath: f), f) }
        for f in kept { XCTAssertTrue(FileManager.default.fileExists(atPath: f), f) }
    }

    func testAProgramThatATaskStartsHasNoneOfItsLocks() throws {
        let path = try folder() + "/a.lock"
        guard case .taken(let lock) = FileLock.take(path) else { return XCTFail("not taken") }
        var pid: pid_t = 0
        let arguments = [strdup("sleep"), strdup("60"), nil]
        XCTAssertEqual(posix_spawn(&pid, "/bin/sleep", nil, nil, arguments, nil), 0)
        defer { for a in arguments { free(a) }; kill(pid, SIGKILL); var status: Int32 = 0; waitpid(pid, &status, 0) }
        guard case .busy = FileLock.take(path) else { return XCTFail("taken twice") }
        lock.release()
        guard case .taken(let again) = FileLock.take(path) else { return XCTFail("the program holds it") }
        again.release()
    }

    func testTheCommandIsForStudio() throws {
        let file = try folder() + "/run.json"
        XCTAssertEqual(RunNow.child(file, cacheDir: file), 1)
        try "{}".write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(RunNow.child(file, cacheDir: file), 1)
        try #"{"id": "0:none"}"#.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(RunNow.child(file, cacheDir: file), 1)
        XCTAssertEqual(try LynValue.parseJSON(Data(contentsOf: URL(fileURLWithPath: file)))["status"], "failed")
        // The server that asked has gone before this began: who reads the request removes it
        try #"{"id": "0:none", "server": 1}"#.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(RunNow.child(file, cacheDir: file), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
    }
}
