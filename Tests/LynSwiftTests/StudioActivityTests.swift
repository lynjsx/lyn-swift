import XCTest
@testable import LynSwift

/// Studio's Activity tab and its choice of a connection: lyn-php's docs/studio-api.md, "Activity" and "Connections", with
/// the cases of its checklist. Runs in a process of their own are in RunNowTests.
final class StudioActivityTests: ServerTestCase {
    private static let mask = "••••••••"

    private func waitUntil(_ what: String, _ ok: () throws -> Bool) rethrows {
        for _ in 0..<500 { if try ok() { return }; Thread.sleep(forTimeInterval: 0.01) }
        XCTFail(what)
    }
    private func task(_ f: FullApp, _ name: String) throws -> LynValue { try XCTUnwrap(try f.studio("schedules")["tasks"]?.arrayValue?.first { $0["name"] == .string(name) }) }
    @discardableResult
    private func run(_ f: FullApp, _ name: String) throws -> LynValue { try f.studio("schedules/run", ["id": try XCTUnwrap(try task(f, name)["id"])]) }

    /// Every name and type of the contract's answers was in some answer.
    func testEveryNewActionAnswersInTheShapeOfTheContract() throws {
        let f = try FullApp(self), before = try Db.connection().tableNames()
        // With nothing there, and nothing made by looking
        XCTAssertEqual(try f.studio("live"), ["transport": "database", "scope": "shared", "history": "all", "payloads": true, "error": .null, "channels": [], "events": []])
        XCTAssertEqual(try f.studio("schedules"), ["scope": "process", "tasks": []])
        XCTAssertEqual(try f.studio("mail"), ["scope": "shared", "messages": []])
        XCTAssertEqual(try f.studio("db/connections"), ["default": "default", "connections": [["name": "default", "driver": "sqlite"]]])
        XCTAssertEqual(try Db.connection().tableNames(), before, "looking makes no table")

        Live.push(); defer { LivePush.shared.allow(0) }
        Live.channel("orders:{id}") { _, _ in true }
        Live.channel("news") { _, _ in true }
        XCTAssertEqual(try f.studio("live/send", ["channel": "orders:7", "payload": #"{"n": 9007199254740993, "html": "</script>"}"#]), ["ok": true, "registered": true])
        XCTAssertEqual(try f.studio("live/send", ["channel": "nobody", "payload": " \n"]), ["ok": true, "registered": false])
        let live = try f.studio("live")
        XCTAssertEqual(live["channels"], [["name": "orders:{id}", "pattern": true, "subscribers": 0], ["name": "news", "pattern": false, "subscribers": 0], ["name": "nobody", "pattern": false, "subscribers": 0], ["name": "orders:7", "pattern": false, "subscribers": 0]])
        XCTAssertEqual(live["events"]?[0]?["payload"], "null", "an empty text is null")
        XCTAssertEqual(live["events"]?[1]?["payload"], #"{"n":9007199254740993,"html":"</script>"}"#, "a number isn't rounded")
        XCTAssertEqual(live["events"]?[1]?["event"], "change")

        ActivityStore.keepIn(f.app.project!.cacheDir)
        Schedule.call("report", expression: "@daily", description: "Sums") {}.timezone("Europe/Berlin")
        Schedule.call("broken", expression: "not a cron") {}
        Schedule.call("fails") { throw LynFrameworkError("No paper") }
        XCTAssertEqual(try run(f, "report")["status"], "ran")
        XCTAssertEqual(try run(f, "fails")["error"], "No paper")
        XCTAssertEqual(try task(f, "report")["lastRun"]?["status"], "ran"); XCTAssertEqual(try task(f, "report")["timezone"], "Europe/Berlin"); XCTAssertEqual(try task(f, "report")["description"], "Sums")
        XCTAssertNotNil(try task(f, "broken")["problem"]?.stringValue)
        try Mailer.send(MailMessage().from("shop@example.com", name: "Shop").to("ann@example.com").cc("c@example.com").bcc("b@example.com").replyTo("help@example.com").subject("Hello").text("Hi").html("<p>Hi</p>")
            .header("X-Kind", "a").attach(MailAttachment(filename: "a.pdf", mimeType: "application/pdf", data: Data("PDF".utf8))))
        Mailer.use(Refuses(why: "No route to the mail server"))
        XCTAssertThrowsError(try Mailer.send(MailMessage().from("a@b.example").to("x@y.example").subject("Lost").text("t")))
        let list = try f.studio("mail")["messages"]?.arrayValue ?? []
        XCTAssertEqual(list.map { $0["status"] }, ["failed", "logged"]); XCTAssertEqual(list[0]["transport"], "Refuses")
        for m in list { try f.studio("mail/message?id=\(m["id"]!.stringValue!)") }
        XCTAssertEqual(try f.studio("mail/clear", [:]), ["ok": true])
        XCTAssertEqual(try f.studio("mail")["messages"], [])
        XCTAssertEqual(f.contract.unseen("studio").filter { StudioContractTests.activity.contains(String($0.dropFirst("studio ".count).prefix { $0 != "." })) }, [])
    }

    private struct Refuses: MailTransportProtocol {
        let why: String
        func send(_ message: MailMessage, defaultFrom: MailAddress?) throws { throw LynFrameworkError(why) }
    }

    // MARK: Live

    func testWhatIsSentFromStudio() throws {
        let f = try FullApp(self)
        for (body, answer) in [
            (#"{}"#, "400 A channel is required"), (#"{"channel": " ", "payload": "1"}"#, "400 A channel is required"), (#"{"channel": "a", "payload": "{"}"#, "422 \"payload\" isn't valid JSON"), (#"{"channel": "a", "payload": "NaN"}"#, "422 \"payload\" isn't valid JSON"),
            (#"{"channel": "a:{id}", "payload": "1"}"#, "422 \"a:{id}\" stands for many channels: write the name of one"), (#"{"channel": "a:{}"}"#, "422 \"a:{}\" stands for many channels: write the name of one")
        ] { XCTAssertEqual(try f.refused("live/send", body), answer, body) }
        XCTAssertEqual(try f.studio("live")["events"], [], "nothing of that was sent")
        func send(_ payload: String) throws -> String { try f.refused("live/send", LynValue.object(["channel": "a", "payload": .string(payload)]).toJSONString()) }
        let most = 64 << 10
        XCTAssertEqual(try send("\"" + String(repeating: "x", count: most - 2) + "\""), "200 -")
        XCTAssertEqual(try send("\"" + String(repeating: "x", count: most - 1) + "\""), "422 \"payload\" is longer than 64 KiB")
        XCTAssertEqual(try send("\"" + String(repeating: "é", count: most / 2) + "\""), "422 \"payload\" is longer than 64 KiB", "bytes, not characters")
        XCTAssertEqual(try send(String(repeating: "[", count: 200) + String(repeating: "]", count: 200)), "422 \"payload\" isn't valid JSON")
        // Long ones are shown in part, without half a character at the end
        XCTAssertEqual(try send("\"" + String(repeating: "é", count: 5000) + "\""), "200 -")
        let shown = try XCTUnwrap(try f.studio("live")["events"]?[0]?["payload"]?.stringValue)
        XCTAssertTrue(shown.hasPrefix("\"ééé") && shown.hasSuffix("é…")); XCTAssertLessThanOrEqual(shown.utf8.count, 8 << 10 + 3)
        // NUL, a name in other letters, one that is spelled like a pattern with nothing in it
        for name in ["a\0b", "日本:🍵", "</script>"] { XCTAssertEqual(try f.studio("live/send", ["channel": .string(name), "payload": #""\u0000""#])["ok"], true); XCTAssertEqual(try f.studio("live")["events"]?[0]?["channel"], .string(name)) }
        for i in 0..<60 { try f.studio("live/send", ["channel": .string("many\(i)"), "payload": .string("\(i)")]) }
        let live = try f.studio("live")
        XCTAssertEqual(live["events"]?.arrayValue?.count, 50); XCTAssertEqual(live["events"]?[0]?["payload"], "59")
        XCTAssertTrue(live["channels"]?.arrayValue?.contains { $0["name"] == "many0" } ?? false, "the channels of more events than are shown")
    }

    func testEventsWithoutADatabaseAreThisProcesss() throws {
        let f = try FullApp(self, [:], connected: false)
        XCTAssertEqual(try f.studio("live/send", ["channel": "a", "payload": "1"])["ok"], true)
        let live = try f.studio("live")
        XCTAssertEqual(live["transport"], "memory"); XCTAssertEqual(live["scope"], "process"); XCTAssertEqual(live["events"]?[0]?["payload"], "1"); XCTAssertEqual(live["channels"]?[0]?["subscribers"], .null, "pages that ask now and then can't be counted")
        XCTAssertEqual(try f.studio("db/connections"), ["default": .null, "connections": []])
    }

    func testATransportThatCantListItsEventsOrIsDown() throws {
        let f = try FullApp(self)
        Live.channel("news") { _, _ in true }
        // The password of a Redis that nobody can reach is in no answer, and in no part
        for address in ["redis://app:S3cr/et@1@127.0.0.1:1", "redis://:S3cr%2Fet%401@127.0.0.1:1"] {
            guard (try? Live.useRedis(url: address)) != nil else { continue }
            let live = f.ask("live"), sent = f.ask("live/send", #"{"channel": "news", "payload": "1"}"#)
            XCTAssertEqual(live.status, 200); XCTAssertEqual(sent.status, 500)
            XCTAssertEqual(try live.json()["events"], .null); XCTAssertNotNil(try live.json()["error"]?.stringValue); XCTAssertEqual(try live.json()["channels"]?.arrayValue?.count, 1)
            XCTAssertTrue(sent.body.contains("The event wasn't published: the server's log says why"), sent.body)
            for part in ["S3cr", "et@1", "et%401"] { XCTAssertFalse((live.body + sent.body).contains(part), "\(live.body) \(sent.body)") }
        }
        Live.useMercure(hubUrl: "https://hub.example/.well-known/mercure", publisherKey: "k3y-of-the-hub")
        Outbound.mock { _, _, _, _ in .init(status: 401) }
        XCTAssertEqual(try f.studio("live")["error"], "The events are with the Mercure hub, which gives no list of them"); XCTAssertEqual(try f.studio("live")["scope"], "process")
        let logged = Locked<[String]>([])
        ErrorLog.use { e, place in logged.withLock { $0.append("\(place): \(e.localizedDescription)") } }
        defer { ErrorLog.use(nil) }
        XCTAssertEqual(try f.refused("live/send", #"{"channel": "news", "payload": "1"}"#), "500 The event wasn't published: the server's log says why")
        XCTAssertEqual(logged.current.first, "live/send in Lyn Studio: The Mercure hub answered 401")
        Outbound.mock { _, _, _, _ in .init(status: 200) }
        XCTAssertEqual(try f.studio("live/send", ["channel": "news", "payload": "1"])["registered"], true)
        // One whose error has a password in it
        Live.useTransport(Refusing())
        XCTAssertEqual(try f.studio("live")["error"]?.stringValue, "redis://\(Self.mask)@live.example is down")
        // The app's own
        Live.useTransport(Own())
        XCTAssertEqual(try f.studio("live")["transport"], "Own"); XCTAssertEqual(try f.studio("live")["events"], .null)
        XCTAssertEqual(try f.studio("live/send", ["channel": "news", "payload": "1"])["ok"], true)
        XCTAssertEqual(f.contract.check("studio", "live", try f.ask("live").json()), [])
    }
    private struct Refusing: LiveHistory {
        var kind: String { "redis" }
        var isShared: Bool { true }
        func kept(_ limit: Int) throws -> (events: [KeptEvent], channels: [String]) { throw LynFrameworkError("redis://app:S3cr/et@1@live.example is down") }
        func add(channel: String, event: String, payload: LynValue) throws -> LiveEvent { throw LynFrameworkError("no") }
        func publish(channel: String, event: String, payload: LynValue) -> LiveEvent { LiveEvent(id: 1, channel: channel, event: event, payload: payload, createdAt: 0) }
        func since(channels: [String], after: Int64, limit: Int) -> (cursor: Int64, events: [LiveEvent]) { (0, []) }
        func currentCursor() -> Int64 { 0 }
        func hubConnection(for channels: [String]) -> (hub: String?, token: String?, hubUrl: String?) { (nil, nil, nil) }
    }
    private struct Own: LiveTransportProtocol {
        func publish(channel: String, event: String, payload: LynValue) -> LiveEvent { LiveEvent(id: 1, channel: channel, event: event, payload: payload, createdAt: 0) }
        func since(channels: [String], after: Int64, limit: Int) -> (cursor: Int64, events: [LiveEvent]) { (0, []) }
        func currentCursor() -> Int64 { 0 }
        func hubConnection(for channels: [String]) -> (hub: String?, token: String?, hubUrl: String?) { (nil, nil, nil) }
    }

    func testTheEventsInRedis() throws {
        let servers = try FakeServers(), f = try FullApp(self)
        Live.useRedis(port: servers.port("redis"), password: "secret", prefix: "a*b[")
        for i in 1...3 { XCTAssertEqual(try f.studio("live/send", ["channel": .string("c\(i % 2)"), "payload": .string("{\"i\": \(i)}")])["ok"], true) }
        let live = try f.studio("live")
        XCTAssertEqual(live["transport"], "redis"); XCTAssertEqual(live["scope"], "shared"); XCTAssertEqual(live["error"], .null)
        XCTAssertEqual(live["events"]?.arrayValue?.map { $0["payload"] }, [#"{"i":3}"#, #"{"i":2}"#, #"{"i":1}"#]); XCTAssertEqual(live["channels"]?.arrayValue?.map { $0["name"] }, ["c1", "c0"])
    }

    func testWhoListensIsCounted() throws {
        let f = try FullApp(self)
        Live.push(); defer { LivePush.shared.allow(0) }
        Live.channel("orders:{id}") { _, _ in true }
        let server = try f.app.serve(host: "127.0.0.1", port: 0, blocking: false)
        defer { server.stop() }
        var open: [Connection] = []
        defer { open.forEach { $0.close() } }
        for channel in ["orders:1", "orders:1", "orders:2"] {
            let c = try Connection("127.0.0.1", server.boundPort, timeoutSeconds: 5, name: "test")
            try c.write(Data("GET /_lyn/live?channels=\(channel)&since=0&stream=1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
            XCTAssertEqual(try c.line(), "HTTP/1.1 200 OK"); open.append(c)
        }
        func count(_ name: String) throws -> LynValue? { try f.studio("live")["channels"]?.arrayValue?.first { $0["name"] == .string(name) }?["subscribers"] }
        try waitUntil("three listen") { try count("orders:{id}") == 3 }
        XCTAssertEqual(try count("orders:1"), 2); XCTAssertEqual(try count("orders:2"), 1)
    }

    // MARK: Schedules (in the server's process: an app that `lyns` didn't make)

    func testRunNowOfEveryKindOfTask() throws {
        let f = try FullApp(self), ran = Locked<[String]>([])
        Schedule.call("same", expression: "@hourly") { ran.withLock { $0.append("first") } }
        Schedule.call("same", expression: "@daily") { ran.withLock { $0.append("second") } }
        Schedule.call("never", expression: "0 0 31 2 *") {}
        Schedule.call("bad", expression: "61 * * * *") { ran.withLock { $0.append("bad") } }
        Schedule.call("where") {}.timezone("Moon/Base")
        Schedule.call("quiet") { throw LynFrameworkError("  ") }
        Schedule.call("says") { Env.set("PAY_TOKEN", "tok-12345678"); throw LynFrameworkError("redis://app:S3cr/et@1@cache.example refused tok-12345678 " + String(repeating: "x", count: 2000)) }
        Schedule.call("who") { ran.withLock { $0.append(Auth.user() == nil && RequestScope.request == nil ? "nobody" : "somebody") } }
        let ids = try f.studio("schedules")["tasks"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
        XCTAssertEqual(Set(ids).count, 8, "two with the same name are two")
        XCTAssertEqual(try f.studio("schedules/run", ["id": .string(ids[1])])["status"], "ran"); XCTAssertEqual(ran.current, ["second"])
        XCTAssertEqual(try task(f, "never")["nextRun"], .null); XCTAssertEqual(try task(f, "never")["problem"], .null)
        XCTAssertEqual(try task(f, "bad")["nextRun"], .null); XCTAssertTrue(try task(f, "bad")["problem"]?.stringValue?.contains("61") ?? false); XCTAssertTrue(try task(f, "where")["problem"]?.stringValue?.contains("Moon/Base") ?? false)
        XCTAssertEqual(try run(f, "quiet")["error"], "The task failed", "there is always a text")
        let said = try XCTUnwrap(try run(f, "says")["error"]?.stringValue)
        XCTAssertTrue(said.hasPrefix("redis://\(Self.mask)@cache.example refused \(Self.mask) xxx") && said.hasSuffix("…"), said); XCTAssertEqual(said.unicodeScalars.count, 1001)
        XCTAssertEqual(try task(f, "says")["lastRun"]?["error"], .string(said))
        XCTAssertEqual(try run(f, "who")["status"], "ran"); XCTAssertEqual(ran.current.last, "nobody")
        for (body, answer) in [("{}", "400 An id is required"), (#"{"id": ""}"#, "400 An id is required"), (#"{"id": "0:other"}"#, "404 No task has this id"), (#"{"id": "0:same\u0000"}"#, "404 No task has this id"), (#"{"id": "99:same"}"#, "404 No task has this id"), (#"{"id": 0}"#, "404 No task has this id")] {
            XCTAssertEqual(try f.refused("schedules/run", body), answer, body)
        }
        let next = try XCTUnwrap(try task(f, "same")["nextRun"]?.int64Value)
        XCTAssertEqual(next % 3600, 0); XCTAssertGreaterThan(next, Int64(Date().timeIntervalSince1970))
    }

    func testATaskThatTakesLongerThanStudioWaits() throws {
        let f = try FullApp(self), go = DispatchSemaphore(value: 0), runs = Locked(0)
        Schedule.call("slow") { runs.withLock { $0 += 1 }; go.wait() }
        Schedule.call("other") {}
        RunNow.seconds.current = 0.1
        XCTAssertEqual(try run(f, "slow"), ["ok": true, "status": "running", "durationMs": .null, "error": .null])
        XCTAssertEqual(try task(f, "slow")["running"], true); XCTAssertEqual(try task(f, "slow")["lastRun"], .null)
        XCTAssertEqual(try run(f, "slow"), ["ok": false, "status": "skipped", "durationMs": .null, "error": "Not run: it is still running"])
        XCTAssertEqual(try run(f, "other")["status"], "ran", "another one isn't held up")
        go.signal()
        try waitUntil("it ends") { try task(f, "slow")["running"] == false }
        XCTAssertEqual(try task(f, "slow")["lastRun"]?["status"], "ran"); XCTAssertEqual(runs.current, 1)
    }

    func testTwoAtOnce() throws {
        let f = try FullApp(self), app = f.app, count = Locked(0), both = DispatchGroup()
        both.enter(); both.enter()
        Schedule.call("once") { count.withLock { $0 += 1 }; Thread.sleep(forTimeInterval: 0.3) }
        // Two different ones run side by side: each waits for the other to have begun
        for name in ["left", "right"] { Schedule.call(name) { both.leave(); if both.wait(timeout: .now() + 5) == .timedOut { throw LynFrameworkError("alone") } } }
        func ask(_ ids: [String]) -> [String] {
            let out = Locked<[String]>([])
            DispatchQueue.concurrentPerform(iterations: ids.count) { i in
                let r = AppTester(app).post("/_lyn/studio/api/schedules/run", body: LynValue.object(["id": .string(ids[i])]).toJSONString(), headers: [Studio.headerName: "1", "Content-Type": "application/json"])
                out.withLock { $0.append((try? r.json()["status"]?.stringValue) ?? "\(r.status)") }
            }
            return out.current.sorted()
        }
        XCTAssertEqual(ask(["0:once", "0:once"]), ["ran", "skipped"]); XCTAssertEqual(count.current, 1)
        XCTAssertEqual(ask(["1:left", "2:right"]), ["ran", "ran"])
    }

    func testTheSchedulerAndStudioShareLocksAndRuns() throws {
        let f = try FullApp(self), locks = try folder(), go = DispatchSemaphore(value: 0), began = DispatchSemaphore(value: 0)
        Schedule.setLockDirectory(locks)
        ActivityStore.keepIn(f.app.project!.cacheDir)
        try f.studio("schedules") // (somebody looks: from now on runs are kept)
        Schedule.call("alone") { began.signal(); go.wait() }.withoutOverlapping()
        let scheduler = Thread { Schedule.runDue(forceAll: true) }
        scheduler.start(); XCTAssertEqual(began.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(try task(f, "alone")["running"], true)
        XCTAssertEqual(try run(f, "alone")["status"], "skipped", "the scheduler runs it in this minute")
        go.signal()
        try waitUntil("the scheduler is done") { try task(f, "alone")["lastRun"]?["status"] == "ran" }
        // The other way round
        RunNow.seconds.current = 0.05
        XCTAssertEqual(try run(f, "alone")["status"], "running"); XCTAssertEqual(began.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(Schedule.runDue(forceAll: true).map(\.status), ["skipped_lock"])
        go.signal()
        try waitUntil("Studio's run is done") { try task(f, "alone")["running"] == false }
        // A lock that can't be made is a failure, not "still running", and the others run
        let after = Locked(false)
        Schedule.call("after") { after.current = true }
        let file = locks + "/a-file"
        try "x".write(toFile: file, atomically: true, encoding: .utf8)
        Schedule.setLockDirectory(file)
        let r = Schedule.runDue(forceAll: true)
        XCTAssertEqual(r.map(\.status), ["failed", "ran"]); XCTAssertTrue(after.current); XCTAssertTrue(r[0].error?.hasPrefix("Not run: ") ?? false, r[0].error ?? "")
        XCTAssertEqual(try run(f, "alone")["status"], "failed")
        Schedule.setLockDirectory(try folder())
    }

    func testARunThatIsKeptIsThereAfterARestart() throws {
        let f = try FullApp(self), cache = f.app.project!.cacheDir
        ActivityStore.keepIn(cache)
        try f.studio("schedules")
        Schedule.call("a") { throw LynFrameworkError("no") }
        Schedule.call("b") {}
        XCTAssertEqual(Schedule.runDue(forceAll: true).map(\.status), ["failed", "ran"])
        // As a new process has it: the tasks are registered anew, in another order
        Schedule.reset()
        Schedule.call("new") {}; Schedule.call("b") {}; Schedule.call("a") {}
        XCTAssertEqual(try f.studio("schedules")["scope"], "shared")
        XCTAssertEqual(try task(f, "a")["lastRun"]?["error"], "no"); XCTAssertEqual(try task(f, "b")["lastRun"]?["status"], "ran"); XCTAssertEqual(try task(f, "new")["lastRun"], .null)
        // A process that died in the middle: its file is there, and nobody holds it
        let store = ActivityStore(cacheDir: cache), key = ActivityStore.taskKeys(["new"])[0]
        let keys = ActivityStore.taskKeys(["a", "b", "a"])
        XCTAssertEqual(Set(keys).count, 3, "two of one name have their own runs"); XCTAssertEqual(ActivityStore.taskKeys(["new", "a", "a"]).suffix(2), [keys[0], keys[2]], "and keep them when another task is added")
        let run = try XCTUnwrap(store.runStarted(key))
        XCTAssertEqual(try task(f, "new")["running"], true)
        run.lock.release()
        XCTAssertEqual(try task(f, "new")["running"], false); XCTAssertEqual(try task(f, "new")["lastRun"]?["error"], "The task's process ended before it finished")
        // Somebody has the list for a moment: the end is noted all the same. One that keeps it holds no task up
        guard case .taken(let list) = FileLock.take(cache + "/studio/schedule.lock") else { return XCTFail("the lock is free") }
        let brief = try XCTUnwrap(store.runStarted(key))
        Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.2); list.release() }
        brief.ended(.ended(startedAt: 1_700_000_000_000, durationMs: 1, failed: nil), among: [key])
        XCTAssertEqual(try task(f, "new")["lastRun"]?["status"], "ran")
        guard case .taken(let kept) = FileLock.take(cache + "/studio/schedule.lock") else { return XCTFail("the lock is free again") }
        let begun = ContinuousClock.now
        try XCTUnwrap(store.runStarted(key)).ended(.ended(startedAt: 1_700_000_000_000, durationMs: 1, failed: CancellationError()), among: [key])
        XCTAssertLessThan(ContinuousClock.now - begun, .seconds(3)); XCTAssertEqual(try task(f, "new")["lastRun"]?["status"], "ran")
        kept.release()
        // Broken files are as if they weren't there
        for text in ["", "{", "[]", #"{"x": 1}"#, "{\"\(ActivityStore.taskKeys(["a"])[0])\": {\"at\": \"../../x\", \"status\": \"ran\"}}"] {
            try text.write(toFile: cache + "/studio/schedule.json", atomically: true, encoding: .utf8)
            XCTAssertEqual(try task(f, "a")["lastRun"], .null, text)
        }
    }

    /// What a task leaves open isn't the next one's, and a run that Studio started holds up nobody's transaction.
    func testATransactionThatATaskLeavesOpenIsTakenBack() throws {
        let f = try FullApp(self)
        try Db.execute("CREATE TABLE t (a INTEGER)")
        Schedule.call("leaves") { _ = try Db.execute("BEGIN"); _ = try Db.execute("INSERT INTO t VALUES (1)") }
        Schedule.call("next") { _ = try Db.execute("INSERT INTO t VALUES (2)") }
        XCTAssertEqual(Schedule.runDue(forceAll: true).map(\.status), ["ran", "ran"])
        XCTAssertEqual(try Db.query("SELECT a FROM t").map { $0["a"] }, [2])
        XCTAssertEqual(try run(f, "leaves")["status"], "ran"); XCTAssertEqual(try run(f, "next")["status"], "ran")
        XCTAssertEqual(try Db.query("SELECT a FROM t").count, 2)
    }

    func testAFeastOnceInFourYears() throws {
        let cron = try CronExpression("0 12 29 2 *"), utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func at(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }
        XCTAssertEqual(cron.nextRunDate(after: try at("2028-02-29T12:00:00Z"), timeZone: utc), try at("2032-02-29T12:00:00Z"))
        XCTAssertNil(try CronExpression("0 0 31 2 *").nextRunDate(after: try at("2026-01-01T00:00:00Z"), timeZone: utc))
        // Berlin has no 02:30 on this day, and twice on that
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin")), night = try CronExpression("30 2 * * *")
        XCTAssertEqual(night.nextRunDate(after: try at("2026-03-28T12:00:00Z"), timeZone: berlin), try at("2026-03-30T00:30:00Z"))
        XCTAssertEqual(night.nextRunDate(after: try at("2026-10-25T00:30:00Z"), timeZone: berlin), try at("2026-10-25T01:30:00Z"))
    }

    func testTheNextRunIsTheFirstMinuteThatIsDue() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC")), noon = Date(timeIntervalSince1970: 1_798_027_200) // 23 December 2026, 12:00
        for (cron, hours) in [("@daily", 12.0), ("0 0 * * *", 12), ("0 */2 * * *", 2), ("*/20 * * * *", 1.0 / 3), ("0 0 24 12 *", 12), ("@monthly", 9 * 24 - 12)] {
            XCTAssertEqual(try CronExpression(cron).nextRunDate(after: noon, timeZone: utc), noon.addingTimeInterval(hours * 3600), cron)
        }
        let midnight = noon.addingTimeInterval(43_200)
        XCTAssertEqual(try CronExpression("*/20 * * * *").nextRunDate(after: midnight.addingTimeInterval(-600), timeZone: utc), midnight)
        XCTAssertEqual(try CronExpression("@daily").nextRunDate(after: midnight, timeZone: utc), midnight.addingTimeInterval(86_400), "the one after it, not itself")
        // Around each change of the clocks: half an hour of it, at midnight, back over midnight
        for zone in ["Europe/Berlin", "Australia/Lord_Howe", "America/Havana", "America/Santiago", "Asia/Beirut", "America/New_York", "Africa/Cairo"] {
            let tz = try XCTUnwrap(TimeZone(identifier: zone))
            var change = noon
            for _ in 0..<2 {
                change = try XCTUnwrap(tz.nextDaylightSavingTimeTransition(after: change), zone)
                let start = Date(timeIntervalSince1970: (change.timeIntervalSince1970 / 60).rounded(.down) * 60 - 26 * 3600)
                for text in ["@daily", "30 0,2 * * *", "0 */2 * * *", "*/20 23,0,1 * * *"] {
                    let cron = try CronExpression(text)
                    let due = (1...(60 * 60)).map { start.addingTimeInterval(Double($0) * 60) }.filter { cron.isDue(at: $0, timeZone: tz) }
                    XCTAssertGreaterThan(due.count, 1, "\(zone) \(text)")
                    var probe = start, found: [Date] = []
                    while let next = cron.nextRunDate(after: probe, timeZone: tz), next <= start.addingTimeInterval(60 * 3600) { found.append(next); probe = next }
                    XCTAssertEqual(found, due, "\(zone) \(text) near \(change)")
                }
            }
        }
    }

    func testStepsOfATime() throws {
        XCTAssertNoThrow(try CronExpression("1/9223372036854775807 * * * *"))
        for wrong in ["*/ * * * *", "*/x * * * *", "*/0 * * * *", "*/-1 * * * *", "1,,2 * * * *", "/5 * * * *", "1/2/3 * * * *", "*/9223372036854775808 * * * *", ", * * * *"] {
            XCTAssertThrowsError(try CronExpression(wrong), wrong)
        }
    }

    // MARK: Mail

    private func mail(_ subject: String = "Hello") throws -> MailMessage { try MailMessage().from("shop@example.com").to("ann@example.com").subject(subject).text("Hi") }
    private func keeps(_ f: FullApp) throws -> ActivityStore { ActivityStore.keepIn(f.app.project!.cacheDir); try f.studio("overview"); return try XCTUnwrap(ActivityStore.keeping()) }
    private func mails(_ f: FullApp) throws -> [LynValue] { try f.studio("mail")["messages"]?.arrayValue ?? [] }

    func testAMailAsItIsKept() throws {
        let f = try FullApp(self), store = try keeps(f)
        let out = Mailer.fake(); Mailer.reset(); Mailer.use(out)
        Env.set("SMTP_PASSWORD", "S3cr/et@1")
        let html = String(repeating: "é", count: 150 << 10), secretly = try MailAddress("b@example.com", name: "Bo \"B\"")
        var m = try mail("Line\u{2028}</script>").html(html).attach(MailAttachment(filename: "<b>.pdf", mimeType: "application/pdf", data: Data("THE-CONTENT".utf8))).header("Bcc", "hidden@example.com, more@example.com").header("X-Kind", "a")
        m.bcc = [secretly]
        try Mailer.send(m)
        let list = try mails(f), id = try XCTUnwrap(list[0]["id"]?.stringValue)
        XCTAssertEqual(list[0]["recipients"], 4); XCTAssertEqual(list[0]["status"], "logged"); XCTAssertEqual(list[0]["transport"], "memory"); XCTAssertEqual(list[0]["to"], ["ann@example.com"])
        let one = try f.studio("mail/message?id=\(id)")
        XCTAssertEqual(one["cut"], true); XCTAssertTrue(one["html"]?.stringValue?.hasSuffix("é…") ?? false); XCTAssertEqual(one["html"]?.stringValue?.utf8.count, 256 << 10 + 3)
        XCTAssertEqual(one["bcc"], ["Bo \"B\" <b@example.com>", "hidden@example.com", "more@example.com"])
        XCTAssertEqual(one["attachments"], [["name": "<b>.pdf", "type": "application/pdf", "bytes": 11]])
        let all = f.ask("mail/message?id=\(id)").body
        XCTAssertFalse(all.contains("THE-CONTENT")); XCTAssertFalse(all.contains(Data("THE-CONTENT".utf8).base64EncodedString()))
        XCTAssertTrue(one["headers"]?.arrayValue?.contains(["name": "X-Kind", "value": "a"]) ?? false); XCTAssertFalse(one["headers"]?.arrayValue?.contains { $0["name"]?.stringValue?.lowercased() == "bcc" } ?? true)
        // Only this user can read them
        let folder = f.app.project!.cacheDir + "/studio"
        func mode(_ path: String) throws -> Int { try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) }
        XCTAssertEqual(try mode(folder), 0o700); XCTAssertEqual(try mode(folder + "/mail"), 0o700); XCTAssertEqual(try mode(folder + "/mail/\(id).json"), 0o600); XCTAssertEqual(try mode(folder + "/on.json"), 0o600)
        // A driver's message repeats the address it was given
        Mailer.use(Refuses(why: "smtp://shop:S3cr/et@1@mail.example:587 said no; the password is S3cr/et@1"))
        XCTAssertThrowsError(try Mailer.send(mail()))
        let failed = try mails(f)[0]
        XCTAssertEqual(failed["error"], .string("smtp://\(Self.mask)@mail.example:587 said no; the password is \(Self.mask)")); XCTAssertEqual(failed["status"], "failed")
        Mailer.use(Refuses(why: " ")); XCTAssertThrowsError(try Mailer.send(mail())); XCTAssertEqual(try mails(f)[0]["error"], "The mail wasn't sent")
        // An id is only ever one of those that are kept
        for (query, status) in [("", 400), ("?id=", 400), ("?id=../../.env", 404), ("?id=..%2Fon", 404), ("?id=\(id)%00", 404), ("?id=\(id).json", 404), ("?id=%F0%9F%8D%B5", 404)] { XCTAssertEqual(f.ask("mail/message\(query)").status, status, query) }
        XCTAssertEqual(try f.refused("mail/message?id=nope"), "404 This mail is no longer kept")
        store.clearMails()
        XCTAssertEqual(try f.refused("mail/message?id=\(id)"), "404 This mail is no longer kept")
    }

    func testTheNewest50OfTheLastDay() throws {
        let f = try FullApp(self), store = try keeps(f)
        for i in 0..<60 { try Mailer.send(mail("n\(i)")) }
        let list = try mails(f)
        XCTAssertEqual(list.count, 50); XCTAssertEqual(list.first?["subject"], "n59"); XCTAssertEqual(list.last?["subject"], "n10")
        // 8 MB in all
        for i in 0..<40 { try Mailer.send(mail("big\(i)").html(String(repeating: "x", count: 256 << 10))) }
        let kept = try mails(f).count
        XCTAssertTrue((25...33).contains(kept), "\(kept)")
        // Files that aren't one of ours are left out, those that a process left half written go
        let folder = f.app.project!.cacheDir + "/studio/mail"
        for (name, text) in [("9999999999999999-00000000.json", "{"), ("9999999999999998-00000000.json", "{\"sentAt\": 1}")] { try text.write(toFile: "\(folder)/\(name)", atomically: true, encoding: .utf8) }
        try "x".write(toFile: folder + "/0000000000000001-00000000.json.0123456789abcdef.tmp", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: folder + "/0000000000000001-00000000.json.0123456789abcdef.tmp")
        XCTAssertEqual(try mails(f).first?["subject"], "big39"); XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/0000000000000001-00000000.json.0123456789abcdef.tmp"))
        // One that is over a day old goes, though somebody looked all the time
        let old = "\(folder)/\(String(format: "%016lld", ActivityStore.now() - 25 * 3600 * 1_000_000))-00000000.json"
        try FileManager.default.removeItem(atPath: "\(folder)/9999999999999999-00000000.json")
        _ = store.mails(); try "{\"sentAt\": 1}".write(toFile: old, atomically: true, encoding: .utf8)
        for file in try FileManager.default.contentsOfDirectory(atPath: folder) where file != (old as NSString).lastPathComponent { try FileManager.default.removeItem(atPath: folder + "/" + file) }
        store.prune(); XCTAssertFalse(FileManager.default.fileExists(atPath: old))
        try Mailer.send(mail("of today")); XCTAssertEqual(try mails(f).map { $0["subject"] }, ["of today"])
        // A day later: who looks finds nothing, and the files are gone
        let later = ActivityStore.now() + 25 * 3600 * 1_000_000
        ActivityStore.clock.current = { later }
        XCTAssertNil(ActivityStore.keeping(), "nobody looked for a day")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasPrefix("1") }, [])
        try Mailer.send(mail("after"))
        XCTAssertEqual(store.mails().count, 0)
        try f.studio("overview") // (Studio is in use again)
        try Mailer.send(mail("again"))
        XCTAssertEqual(try mails(f).map { $0["subject"] }, ["again"])
    }

    func testWhenNothingIsKept() throws {
        let f = try FullApp(self), cache = f.app.project!.cacheDir
        func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: cache + "/studio/mail")) ?? [] }
        Mailer.use(ArrayMailTransport())
        try Mailer.send(mail()); try f.studio("mail")
        try Mailer.send(mail()); XCTAssertEqual(files(), [], "this process wasn't told to")
        ActivityStore.keepIn(cache)
        XCTAssertNotNil(ActivityStore.keeping())
        Env.set("LYN_ENV", "production")
        XCTAssertNil(ActivityStore.keeping()); ActivityStore(cacheDir: cache).renew(); try Mailer.send(mail()); XCTAssertEqual(files(), [], "production")
        Env.set("LYN_ENV", "development")
        ActivityStore.machine.current = "another-computer"
        XCTAssertNil(ActivityStore.keeping()); try Mailer.send(mail()); XCTAssertEqual(files(), [], "a folder that was copied to a server")
        ActivityStore.machine.current = nil
        let own = Mailer.fake()
        try Mailer.send(mail()); XCTAssertEqual(own.sent.current.count, 1); XCTAssertEqual(files(), [], "a test's mail")
        Mailer.reset(); Mailer.use(ArrayMailTransport())
        // A folder that others can write to, or that can't be written: the mail still goes out
        chmod(cache + "/studio", 0o777)
        XCTAssertNil(ActivityStore.keeping(), "somebody else could have made it")
        try Mailer.send(mail()); XCTAssertEqual(files(), [])
        chmod(cache + "/studio", 0o700)
        // (a file where its folder should be)
        try? FileManager.default.removeItem(atPath: cache + "/studio/mail")
        try "x".write(toFile: cache + "/studio/mail", atomically: true, encoding: .utf8)
        let out = ArrayMailTransport(); Mailer.use(out)
        try Mailer.send(mail()); XCTAssertEqual(out.sent.current.count, 1); XCTAssertEqual(try f.studio("mail")["messages"], [])
        try FileManager.default.removeItem(atPath: cache + "/studio/mail")
        try Mailer.send(mail()); XCTAssertEqual(files().count, 1)
        // A link in the folder's place isn't followed
        let elsewhere = try folder()
        try FileManager.default.removeItem(atPath: cache + "/studio")
        try FileManager.default.createSymbolicLink(atPath: cache + "/studio", withDestinationPath: elsewhere)
        ActivityStore(cacheDir: cache).renew(); try Mailer.send(mail())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere), ["keep"])
        for text in ["", "{", #"{"until": "x"}"#, #"{"until": 99999999999}"#] {
            try? FileManager.default.removeItem(atPath: cache + "/studio")
            try FileManager.default.createDirectory(atPath: cache + "/studio", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try text.write(toFile: cache + "/studio/on.json", atomically: true, encoding: .utf8)
            XCTAssertNil(ActivityStore.keeping(), text)
        }
    }

    func testThisIsATestRun() { XCTAssertTrue(ActivityStore.isTestRun, "on Linux too, where the classes have other names") }

    func testAHugeMailIsSentAndKeptInPart() throws {
        let f = try FullApp(self); _ = try keeps(f)
        let out = ArrayMailTransport(); Mailer.use(out)
        let text = String(decoding: Data(repeating: 0xFF, count: 4_000_000), as: UTF8.self) // (12 MB)
        try Mailer.send(mail().html(text))
        XCTAssertEqual(out.sent.current.first?.htmlBody?.utf8.count, 12_000_000)
        let one = try f.studio("mail/message?id=\(try XCTUnwrap(try mails(f)[0]["id"]?.stringValue))")
        XCTAssertEqual(one["cut"], true); XCTAssertLessThanOrEqual(one["html"]?.stringValue?.utf8.count ?? .max, 256 << 10 + 3)
    }

    /// Requests at once: each mail with its own headers.
    func testMailsAtOnceKeepTheirOwnHeaders() throws {
        let f = try FullApp(self); _ = try keeps(f)
        let log = try folder() + "/mail.log"
        Mailer.useLog(path: log)
        let failures = Locked<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 16) { i in
            do { try Mailer.send(MailMessage().from("a@b.example").to("x\(i)@y.example").subject("n\(i)").text("t").header("X-Number", "\(i)")) } catch { failures.withLock { $0.append("\(error)") } }
        }
        XCTAssertEqual(failures.current, [])
        for m in try mails(f) {
            let one = try f.studio("mail/message?id=\(m["id"]!.stringValue!)"), n = one["subject"]!.stringValue!.dropFirst()
            XCTAssertEqual(one["headers"]?.arrayValue?.filter { $0["name"] == "X-Number" }.map { $0["value"] }, [.string(String(n))]); XCTAssertEqual(one["to"], [.string("x\(n)@y.example")])
            XCTAssertTrue(one["headers"]?.arrayValue?.contains { $0["name"] == "Message-ID" } ?? false, "\(one["headers"] ?? .null)")
        }
        XCTAssertEqual(try mails(f).count, 16)
    }

    // MARK: Connections

    /// What there is in a database: tables, how they are made, and their rows.
    private func all(_ connection: String) throws -> String {
        let made = try Db.query("SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name", connection: connection)
        return try made.map { t in "\(t["sql"]?.coercedString ?? "")\n" + (try Db.query("SELECT * FROM \"\(t["name"]!.coercedString)\"", connection: connection)).map { LynValue.object(OrderedMap($0.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })).toJSONString() }.joined(separator: "\n") }.joined(separator: "\n")
    }

    func testAnotherConnectionIsOnlyLookedAtWhenItIsAskedFor() throws {
        let f = try FullApp(self), other = f.dir + "/other.sqlite"
        try f.studio("migrations/run", [:])
        try FullApp.fill()
        try Db.connect("sqlite:\(other)", name: "reports")
        try Db.execute("CREATE TABLE sums (n INTEGER, big INTEGER)", connection: "reports")
        try Db.execute("INSERT INTO sums VALUES (1, 9007199254740993), (2, NULL)", connection: "reports")
        XCTAssertEqual(try f.studio("db/connections"), ["default": "default", "connections": [["name": "default", "driver": "sqlite"], ["name": "reports", "driver": "sqlite"]]])
        let before = (try all("default"), try all("reports"))

        let log = Locked<[String]>([])
        Db.setQueryListener { q in log.withLock { $0.append("\(q.connection) \(q.sql)") } }
        let tables = try f.studio("db/tables?connection=reports")
        XCTAssertEqual(tables["tables"]?.arrayValue?.map { $0["name"] }, ["sums"]); XCTAssertEqual(tables["tables"]?[0]?["rows"], .null)
        XCTAssertFalse(log.current.contains { $0.contains("COUNT") }, "not counted: \(log.current)"); XCTAssertFalse(log.current.contains { $0.hasPrefix("default") })
        Db.setQueryListener(nil)
        XCTAssertEqual(try f.studio("db/rows?table=sums&connection=reports")["items"]?[0]?["big"], "9007199254740993")
        XCTAssertEqual(try f.refused("db/rows?table=sums"), "404 Unknown table"); XCTAssertEqual(try f.refused("db/rows?table=users&connection=reports"), "404 Unknown table")
        XCTAssertEqual(try f.studio("db/query", ["sql": "SELECT n FROM sums", "connection": "reports"])["count"], 2)
        XCTAssertTrue(try f.refused("db/query", #"{"sql": "DELETE FROM sums", "connection": "reports"}"#).hasPrefix("403 Not run, because"))
        XCTAssertEqual(try f.studio("migrations?connection=reports")["migrations"]?.arrayValue?.map { $0["status"] }, ["pending", "pending"])
        XCTAssertEqual(try all("default"), before.0); XCTAssertEqual(try all("reports"), before.1, "looking makes nothing, no table for migrations either")

        // Changes go there and nowhere else
        XCTAssertEqual(try f.studio("db/query", ["sql": "INSERT INTO sums VALUES (3, 3)", "connection": "reports", "allowWrite": true])["affected"], 1)
        XCTAssertEqual(try f.studio("migrations/run", ["connection": "reports"])["applied"]?.arrayValue?.count, 2)
        XCTAssertEqual(try Db.table("users", connection: "reports").count(), 0); XCTAssertEqual(try all("default"), before.0)
        XCTAssertEqual(try f.studio("migrations/rollback", ["connection": "reports"])["rolledBack"]?.arrayValue?.count, 2)
        XCTAssertEqual(try all("default"), before.0); XCTAssertEqual(try f.studio("migrations")["migrations"]?.arrayValue?.map { $0["status"] }, ["ran", "ran"])

        // A name that isn't one, and one of the wrong type, on all six
        for name in ["nope", "Reports", "reports ", "reports\0", "é"] {
            let q = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            for action in ["db/tables?connection=\(q)", "db/rows?table=sums&connection=\(q)", "migrations?connection=\(q)"] { XCTAssertTrue(try f.refused(action).hasPrefix("404 No connection is called \""), action) }
            for (action, sql) in [("db/query", #""sql": "SELECT 1", "#), ("migrations/run", ""), ("migrations/rollback", "")] { XCTAssertEqual(try f.refused(action, "{\(sql)\"connection\": \(LynValue.string(name).toJSONString())}"), "404 No connection is called \"\(name)\"", action) }
        }
        for value in ["[]", "{}"] { for action in ["db/query", "migrations/run", "migrations/rollback"] { XCTAssertTrue(try f.refused(action, "{\"sql\": \"SELECT 1\", \"connection\": \(value)}").hasPrefix("422 \"connection\" must be"), action) } }
        for value in ["null", "\"\""] { XCTAssertEqual(try f.refused("db/query", "{\"sql\": \"SELECT COUNT(*) FROM users\", \"connection\": \(value)}"), "200 -") }
    }

    /// The tables that Lyn makes itself are made on each connection that needs them, one after the other too.
    func testAConnectionNeverStandsInForTheDefault() throws {
        let f = try FullApp(self, FullApp.files, connected: false)
        try Db.connect("sqlite:" + f.dir + "/only.sqlite", name: "only")
        XCTAssertEqual(try f.studio("db/connections")["default"], .null)
        XCTAssertEqual(try f.studio("overview")["dbConnected"], false); XCTAssertEqual(try f.studio("overview")["tablesCount"], 0)
        for action in ["db/tables", "migrations", "queue"] { XCTAssertEqual(try f.studio(action)["connected"], false, action) }
        for (action, body) in [("db/rows?table=x", nil), ("db/query", #"{"sql": "SELECT 1"}"#), ("migrations/run", "{}"), ("migrations/rollback", "{}"), ("queue/work", "{}"), ("queue/retry", #"{"all": true}"#), ("queue/forget", #"{"all": true}"#)] { XCTAssertEqual(try f.refused(action, body), "400 Database is not connected", action) }
        XCTAssertEqual(try f.studio("migrations/run", ["connection": "only"])["applied"]?.arrayValue?.count, 2)
        XCTAssertEqual(try f.studio("db/tables?connection=only")["connected"], true)
        try Db.connect("sqlite::memory:")
        try Queue.ensureTables(); try Migrator.ensureTable()
        XCTAssertFalse(Schema.hasTable("_lyn_jobs", connection: "only")); XCTAssertTrue(Schema.hasTable("_lyn_jobs"))
        XCTAssertEqual(try f.studio("migrations")["migrations"]?.arrayValue?.map { $0["status"] }, ["pending", "pending"])
    }

    // MARK: A database that is down

    /// overview is 200 whatever the database does, and is right again when it is back.
    func testADatabaseThatIsDownAndComesBack() throws {
        let f = try FullApp(self, FullApp.files, connected: false), file = f.dir + "/data/app.sqlite"
        try FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: true) // (a folder in its place: it can't be opened)
        Db.register(dsn: "sqlite:" + file)
        let down = try f.studio("overview")
        XCTAssertEqual(down["dbConnected"], false); XCTAssertEqual(down["dbDriver"], "sqlite"); XCTAssertEqual(down["tablesCount"], 0)
        XCTAssertEqual(try f.studio("db/connections")["connections"], [["name": "default", "driver": "sqlite"]])
        for (action, body) in [("db/tables", nil), ("db/rows?table=x", nil), ("migrations", nil), ("queue", nil), ("impersonation", nil), ("db/query", #"{"sql": "SELECT 1"}"#), ("migrations/run", "{}"), ("migrations/rollback", "{}"), ("queue/work", "{}"), ("queue/retry", #"{"all": true}"#), ("queue/forget", #"{"all": true}"#), ("live/send", #"{"channel": "a"}"#)] {
            let r = f.ask(action, body)
            XCTAssertEqual(r.status, 500, "\(action): \(r.body.prefix(200))"); XCTAssertNotNil(try r.json()["error"]?.stringValue, action)
        }
        XCTAssertNotNil(try f.studio("live")["error"]?.stringValue); XCTAssertEqual(try f.studio("live")["events"], .null)
        for action in ["routes", "graph", "cache", "profiler", "schedules", "mail", "ui/catalog"] { try f.studio(action) }
        try FileManager.default.removeItem(atPath: file)
        XCTAssertEqual(try f.studio("migrations/run", [:])["applied"]?.arrayValue?.count, 2)
        let up = try f.studio("overview")
        XCTAssertEqual(up["dbConnected"], true); XCTAssertEqual(up["tablesCount"], 3)
    }

    /// Where the statement is fine and the table isn't: an error, never an empty list.
    func testATableThatCantBeRead() throws {
        let f = try FullApp(self, FullApp.files, connected: false), file = f.dir + "/app.sqlite"
        try Db.connect("sqlite:" + file, wal: false)
        try f.studio("migrations/run", [:]); try FullApp.fill()
        try Db.execute("CREATE TABLE gone (a INTEGER)"); try Db.execute("CREATE VIEW over AS SELECT a FROM gone")
        // (the system's SQLite lets nobody write to its list of tables, so the file is changed)
        Db.reset()
        var bytes = try Data(contentsOf: URL(fileURLWithPath: file))
        let made = try XCTUnwrap(bytes.range(of: Data("CREATE TABLE gone (a INTEGER)".utf8)))
        bytes[made.upperBound - 1] = 0x28
        try bytes.write(to: URL(fileURLWithPath: file))
        Db.register(dsn: "sqlite:" + file, wal: false)
        for action in ["db/rows?table=gone", "db/rows?table=users", "db/tables", "impersonation", "queue", "migrations"] { XCTAssertEqual(f.ask(action).status, 500, action) }
        XCTAssertEqual(try f.refused("db/query", #"{"sql": "SELECT * FROM users"}"#).prefix(3), "500")
        XCTAssertEqual(try f.studio("overview")["dbConnected"], false)
    }

    func testAMistakeInAStatementSaysWhatAndNoSecret() throws {
        let f = try FullApp(self)
        Env.set("REPORT_PASSWORD", "S3cr/et@1")
        let r = try f.refused("db/query", #"{"sql": "SELECT * FROM \"S3cr/et@1\""}"#)
        XCTAssertTrue(r.hasPrefix("500 ") && r.contains(Self.mask) && !r.contains("S3cr"), r)
        // A trigger that refuses the write
        try f.studio("migrations/run", [:])
        try Db.execute("CREATE TRIGGER no BEFORE INSERT ON notes BEGIN SELECT RAISE(ABORT, 'pwd=S3cr/et@1 is wrong'); END")
        let refused = try f.refused("db/query", #"{"sql": "INSERT INTO notes (title) VALUES ('x')", "allowWrite": true}"#)
        XCTAssertTrue(refused.hasPrefix("500 ") && refused.contains("pwd=\(Self.mask)"), refused); XCTAssertFalse(refused.contains("S3cr"))
    }

    // MARK: The one function that hides secrets

    func testTheExamplesOfTheContract() {
        let m = Self.mask
        Env.set("REDIS_URL", "redis://app:S3cr/et@1@cache.example:6379"); Env.set("CACHE_PASSWORD", "S3cr/et@1"); Env.set("SHORT_KEY", "abc"); Env.set("PWD_TOKEN", NSHomeDirectory())
        for (given, shown) in [
            ("can't connect to redis://app:S3cr/et@1@cache.example:6379/0", "can't connect to redis://\(m)@cache.example:6379/0"),
            ("dial app:S3cr/et@1@cache.example: refused", "dial \(m)@cache.example: refused"),
            ("redis://:other@h", "redis://\(m)@h"), ("mysql://u:p@h:1,mysql://u2:p2@h2", "mysql://\(m)@h2"),
            ("pgsql:host=h;password=hunter2;user=a", "pgsql:host=h;password=\(m);user=a"), ("PWD = 'a b' x", "PWD = \(m) x"), (#"passwd="a;b" y"#, "passwd=\(m) y"), ("(password=abc)", "(password=\(m))"),
            ("the key is S3cr%2Fet%401", "the key is \(m)"), ("abc stays", "abc stays"), ("mail to ann@example.com", "mail to ann@example.com"), (#"{"id":7,"to":"ann@example.com"}"#, #"{"id":7,"to":"ann@example.com"}"#),
            (#"{"url":"app:s3cret@host"}"#, #"{"url":"\#(m)@host"}"#), (#"{"id":7,"url":"app:S3cr/et@1@host"}"#, #"{"id":7,"url":"\#(m)@host"}"#), (#"{"id":7,"url":":S3cr@host"}"#, #"{"id":7,"url":"\#(m)@host"}"#),
            (#"{\"id\":7,\"url\":\":S3cr@host\"}"#, #"{\"id\":7,\"url\":\"\#(m)@host\"}"#), (#"corp\:S3cr@host"#, "\(m)@host"), ("to: ann@x.example, npm:@scope/x, @1:2, 12:30 @ home, a:b", "to: ann@x.example, npm:@scope/x, @1:2, 12:30 @ home, a:b"),
            ("in \(NSHomeDirectory())/x", "in \(NSHomeDirectory())/x"), ("", ""), ("@", "@"), (":@", ":@"), ("::@", "\(m)@"), ("no\u{0}thing", "no\u{0}thing")
        ] { XCTAssertEqual(Mask.message(given), shown, given) }
        let long = String(repeating: "é", count: 1001)
        XCTAssertEqual(Mask.message(long), String(repeating: "é", count: 1000) + "…")
        XCTAssertEqual(Mask.message(String(repeating: "x", count: 990) + " S3cr/et@1").suffix(9), Substring(" " + m), "hidden before it is cut")
        let start = Date()
        for text in [String(repeating: "a:b@", count: 300_000), String(repeating: "password=", count: 100_000), String(repeating: "\"", count: 1_000_000)] { _ = Mask.message(text) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testAJobsMessagesHideThemToo() throws {
        let f = try FullApp(self)
        Env.set("MAIL_PASSWORD", "S3cr/et@1")
        Queue.register("leaks") { _, job in job.progress(10, message: "at smtp://a:S3cr/et@1@mail.example"); throw LynFrameworkError("smtp://a:S3cr/et@1@mail.example is down") }
        try Queue.dispatch("leaks", maxAttempts: 1)
        try f.studio("queue/work", [:])
        let r = f.ask("queue").body
        XCTAssertFalse(r.contains("S3cr"), r); XCTAssertTrue(r.contains("smtp:\\/\\/\(Self.mask)@mail.example") || r.contains("smtp://\(Self.mask)@mail.example"), r)
    }
}
