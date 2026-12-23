import XCTest
@testable import LynSwift

/// The numbers of live events. A page that is open asks for what came after the last one it saw, so they go on: in the next
/// process, in a store that begins empty, and from one store to another.
final class LiveNumbersTests: ServerTestCase {
    override func setUp() {
        super.setUp()
        for name in ["a", "b", "c"] { Live.channel(name) { _, _ in true } }
    }

    /// What a page is told that follows `channels` and has seen the events up to `since`.
    private func ask(_ since: Int64, _ channels: [String] = ["a", "b"]) throws -> (cursor: Int64, events: [LynValue]) {
        let r = try AppTester(LynApp()).live(channels: channels, since: since).json()
        return (try XCTUnwrap(r["cursor"]?.int64Value), try XCTUnwrap(r["events"]?.arrayValue))
    }
    private func payloads(_ events: [LynValue]) -> [LynValue] { events.map { $0["payload"] ?? .null } }
    private func send(_ numbers: ClosedRange<Int64>, to channel: String = "a") { for i in numbers { Live.publish(channel: channel, payload: .int(i)) } }
    /// (many events in a millisecond are numbered ahead of the clock)
    private func untilTheClockIsPast(_ number: Int64) {
        for _ in 0..<2000 where LiveEvent.clock <= number { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertGreaterThan(LiveEvent.clock, number)
    }

    func testInMemoryTheNextProcessGoesOn() throws {
        let start = Live.currentCursor()
        XCTAssertEqual(try ask(start).events, [])
        send(1...5)
        let old = try ask(start)
        XCTAssertEqual(payloads(old.events), [1, 2, 3, 4, 5]); XCTAssertEqual(old.events.last?["id"]?.int64Value, old.cursor)
        let ids = old.events.compactMap { $0["id"]?.int64Value }
        XCTAssertEqual(ids, Array(Set(ids)).sorted()); XCTAssertEqual(try ask(old.cursor).events, [])

        untilTheClockIsPast(old.cursor)
        let before = Live.transport
        Live.useTransport(DefaultLiveTransport()) // (what the next process has)
        // What came in between isn't known: a page hears once that its channels may have changed
        let told = try ask(old.cursor)
        XCTAssertEqual(told.events.map { [$0["channel"], $0["event"], $0["payload"]] }, [["a", "change", .null], ["b", "change", .null]])
        XCTAssertGreaterThan(told.cursor, old.cursor); XCTAssertEqual(try ask(told.cursor).events, [], "once")
        XCTAssertEqual(try ask(0).events, [], "a program that asks for all there is"); XCTAssertEqual(try ask(Live.currentCursor()).events, [], "a page that comes now")
        send(6...6)
        for seen in [told.cursor, Live.currentCursor() - 1] {
            let new = try ask(seen)
            XCTAssertEqual(payloads(new.events), [6]); XCTAssertGreaterThan(new.cursor, old.cursor); XCTAssertEqual(new.cursor, Live.currentCursor())
        }
        // One that asks only now gets the event, and the note for the other channel
        XCTAssertEqual(try ask(old.cursor).events.map { [$0["channel"], $0["payload"]] }, [["a", 6], ["b", .null]])
        XCTAssertEqual(payloads(try ask(0).events), [6])
        // Of two processes that share nothing, the older one's numbers aren't behind those that a page got from the other
        let last = Live.currentCursor()
        untilTheClockIsPast(last)
        Live.useTransport(before)
        send(7...7)
        XCTAssertEqual(payloads(try ask(last).events), [7])
    }

    /// The last 2,000 are kept. A page in a tab that slept can be further behind.
    func testInMemoryWhatHadToGoIsSaidOnce() throws {
        let start = Live.currentCursor()
        send(1...1, to: "b"); send(1...1999, to: "c")
        XCTAssertEqual(try ask(start, ["b"]).events.count, 1, "all are there")
        send(2000...2001, to: "c")
        let first = try ask(start, ["b", "c"])
        XCTAssertEqual(payloads(first.events), (2...101).map { .int($0) } + [.null], "a hundred at a time"); XCTAssertEqual(first.events.last?["channel"], "b")
        XCTAssertEqual(first.events.last?["id"]?.int64Value, first.cursor); XCTAssertEqual(first.events[99]["id"]?.int64Value, first.cursor, "none of the rest is skipped")
        XCTAssertEqual(payloads(try ask(first.cursor, ["b", "c"]).events), (102...201).map { .int($0) }, "once")
        let known = try XCTUnwrap(first.events[0]["id"]?.int64Value) - 1
        XCTAssertEqual(try ask(known, ["b"]).events, [], "this page has seen all that had to go")
        XCTAssertEqual(try ask(known - 1, ["b"]).events.count, 1)
    }

    /// The same over a connection that stays open.
    func testAPageThatListensHearsItOnceToo() throws {
        Live.push(); defer { LivePush.shared.allow(0) }
        let old = Live.publish(channel: "a", payload: 1).id
        untilTheClockIsPast(old)
        Live.useTransport(DefaultLiveTransport())
        let app = LynApp(), server = try app.serve(port: 0, blocking: false)
        defer { withExtendedLifetime(app) { server.stop() } }
        let c = try Connection("127.0.0.1", server.boundPort, timeoutSeconds: 10, name: "test")
        defer { c.close() }
        try c.write(Data("GET /_lyn/live?channels=a,b&since=\(old)&stream=1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8))
        func next() throws -> LynValue { while true { let l = try c.line(); if l.hasPrefix("data: ") { return try LynValue.parseJSON(String(l.dropFirst(6))) } } }
        let told = [try next(), try next()]
        XCTAssertEqual(told.map { [$0["channel"], $0["payload"]] }, [["a", .null], ["b", .null]])
        for i in 2...4 { send(Int64(i)...Int64(i)); let e = try next(); XCTAssertEqual(e["payload"], .int(Int64(i))); XCTAssertGreaterThan(e["id"]?.int64Value ?? 0, told[1]["id"]?.int64Value ?? 0) }
    }

    func testInATableNoNumberComesAgain() throws {
        for isAnother in [false, true] {
            Db.reset(); try Db.connect("sqlite::memory:")
            send(1...5)
            let old = try ask(0)
            XCTAssertEqual(payloads(old.events), [1, 2, 3, 4, 5])
            untilTheClockIsPast(old.cursor)
            // Old events are removed, or the app has a new database
            if isAnother { Db.reset(); try Db.connect("sqlite::memory:") } else { XCTAssertEqual(try Db.execute("DELETE FROM _lyn_live_events"), 5) }
            XCTAssertEqual(try ask(old.cursor).events, []); XCTAssertEqual(try ask(old.cursor).cursor, old.cursor)
            send(6...6)
            let new = try ask(old.cursor)
            XCTAssertEqual(payloads(new.events), [6]); XCTAssertGreaterThan(new.cursor, old.cursor)
        }
        // Also when the clock was set back: a number that is gone isn't given again
        let ahead = LiveEvent.clock + 1_000_000
        try Db.execute("INSERT INTO _lyn_live_events (id, channel, event, payload, created_at) VALUES (?, 'a', 'change', '7', 0)", [.int(ahead)])
        try Db.execute("DELETE FROM _lyn_live_events")
        XCTAssertEqual(Live.publish(channel: "a", payload: 8).id, ahead + 1); XCTAssertEqual(Live.publish(channel: "a", payload: 9).id, ahead + 2)
        XCTAssertEqual(payloads(try ask(ahead).events), [8, 9])
    }

    /// A page took its number while the database was away, or before the app had one; the table has the small numbers of an older version.
    func testFromMemoryToATable() throws {
        let page = Live.currentCursor()
        untilTheClockIsPast(page)
        try Db.connect("sqlite::memory:")
        DefaultLiveTransport().ensureTable()
        try Db.execute("INSERT INTO _lyn_live_events (channel, event, payload, created_at) VALUES ('a', 'change', '1', 0)")
        XCTAssertEqual(try ask(0).cursor, 1)
        send(2...2)
        XCTAssertEqual(payloads(try ask(page).events), [2]); XCTAssertEqual(payloads(try ask(1).events), [2], "and one that was open before the update")
    }

    /// With LYN_TEST_REDIS_DSN, a real one (CI has it): what the script says is only known there.
    func testInRedisTheNumbersGoOnWhenItsDataIsGone() throws {
        let servers = try FakeServers(), own = ProcessInfo.processInfo.environment["LYN_TEST_REDIS_DSN"]
        let redis = try own.map { try RedisResp2Client(url: $0) } ?? servers.redis(), prefix = "lyn:test:\(LynCrypto.randomHex(6))"
        let hub = RedisLiveTransport(redis, prefix: prefix), clean = ["DEL", "\(prefix):seq", "\(prefix):ch:a", "\(prefix):ch:b"]
        defer { _ = try? redis.command(clean) }
        Live.useTransport(hub)
        XCTAssertEqual(Live.currentCursor(), 0); XCTAssertEqual(try ask(0).cursor, 0)
        let before = LiveEvent.clock
        let odd: LynValue = ["text": "%d %s \\ \"'\r\n\u{0}\u{1}é🍵</script>", "n": 9_007_199_254_740_993, "none": .null, "list": []]
        let ids = [try hub.add(channel: "a", event: "change", payload: odd).id, try hub.add(channel: "b", event: "own", payload: 2).id, try hub.add(channel: "a", event: "change", payload: 3).id]
        XCTAssertTrue((before...before + 60_000).contains(ids[0]), "\(ids[0]), and the clock said \(before)"); XCTAssertTrue(ids[0] < ids[1] && ids[1] < ids[2])
        let all = try ask(0)
        XCTAssertEqual(all.events.compactMap { $0["id"]?.int64Value }, ids); XCTAssertEqual(payloads(all.events), [odd, 2, 3]); XCTAssertEqual(all.events[1]["event"], "own"); XCTAssertEqual(all.cursor, ids[2])
        XCTAssertEqual(payloads(try ask(ids[0]).events), [2, 3]); XCTAssertEqual(try ask(ids[2]).cursor, ids[2]); XCTAssertEqual(Live.currentCursor(), ids[2])
        // In parts: the two channels' together, and none is skipped
        for i in 4...7 { _ = try hub.add(channel: "a", event: "change", payload: .int(Int64(i))) }
        let some = hub.since(channels: ["b", "a"], after: ids[0], limit: 3), rest = hub.since(channels: ["b", "a"], after: some.cursor, limit: 100)
        XCTAssertEqual(some.events.map(\.payload), [2, 3, 4]); XCTAssertEqual(rest.events.map(\.payload), [5, 6, 7])
        // The newest 500 of a channel, for an hour
        for i in 1...502 { _ = try hub.add(channel: "b", event: "change", payload: .int(Int64(i))) }
        XCTAssertEqual(try redis.command(["ZCARD", "\(prefix):ch:b"]), 500); XCTAssertEqual(try ask(0, ["b"]).events.first?["payload"], 3)
        XCTAssertTrue((3500...3600).contains(try redis.command(["TTL", "\(prefix):ch:b"]).intValue ?? 0)); XCTAssertEqual(try redis.command(["TTL", "\(prefix):seq"]), -1, "the last number stays")

        // Redis was started again without its data
        let old = Live.currentCursor()
        XCTAssertEqual(try redis.command(clean), 3)
        untilTheClockIsPast(old)
        XCTAssertEqual(try ask(old).cursor, old); XCTAssertEqual(try ask(old).events, [])
        Live.publish(channel: "a", payload: 6)
        let new = try ask(old)
        XCTAssertEqual(payloads(new.events), [6]); XCTAssertGreaterThan(new.cursor, old)
    }

    /// Whoever asks while others publish gets each event once, on whichever channel, and in the order of the numbers. For that,
    /// one step has all of it.
    func testNothingIsMissedWhileOthersPublish() throws {
        let servers = try FakeServers(), one = RedisLiveTransport(servers.redis(), prefix: "one")
        _ = try one.client.command(["ASKED"])
        _ = try one.add(channel: "a", event: "change", payload: 1)
        XCTAssertEqual(try one.client.command(["ASKED"]), 1); XCTAssertEqual(one.since(channels: ["a", "b", "c"], after: 0).events.count, 1); XCTAssertEqual(try one.client.command(["ASKED"]), 1)
        let own = ProcessInfo.processInfo.environment["LYN_TEST_REDIS_DSN"], prefix = "lyn:test:\(LynCrypto.randomHex(6))"
        func client() throws -> RedisResp2Client { try own.map { try RedisResp2Client(url: $0) } ?? servers.redis() }
        let reader = RedisLiveTransport(try client(), prefix: prefix), hubs = try (0..<4).map { _ in RedisLiveTransport(try client(), prefix: prefix) }
        defer { _ = try? reader.client.command(["DEL", "\(prefix):seq", "\(prefix):ch:a", "\(prefix):ch:b"]) }
        let sent = Locked<Set<Int64>>([]), done = DispatchGroup()
        for (n, hub) in hubs.enumerated() {
            done.enter()
            Thread.detachNewThread {
                for i in 0..<100 { if let e = try? hub.add(channel: ["a", "b"][(n + i) % 2], event: "change", payload: .int(Int64(i))) { sent.withLock { _ = $0.insert(e.id) } } }
                done.leave()
            }
        }
        var cursor: Int64 = 0, got: [Int64] = [], isOver = false
        while true {
            let (next, events) = reader.since(channels: ["a", "b"], after: cursor)
            got += events.map(\.id); cursor = next
            if isOver && events.isEmpty { break }
            isOver = done.wait(timeout: .now()) == .success
        }
        XCTAssertEqual(sent.current.count, 400); XCTAssertEqual(got, sent.current.sorted())
    }

    func testThroughAHubTheNextProcessGoesOn() throws {
        Outbound.mock { _, _, _, _ in .init(status: 200) }
        var last: Int64 = 0
        for _ in 0..<2 {
            Live.useMercure(hubUrl: "https://hub.example/.well-known/mercure", publisherKey: "a key of its own, long enough for it")
            for _ in 0..<5 { let id = Live.publish(channel: "a", payload: 1).id; XCTAssertGreaterThan(id, last); last = id }
            untilTheClockIsPast(last)
        }
    }

    /// What changes while a page's first value is read is still to come for it.
    func testAPagesNumberIsFromBeforeItsValue() throws {
        for connected in [false, true] {
            if connected { try Db.connect("sqlite::memory:") }
            let page = ComponentContext(id: "p", component: "P")
            let value: Int = try page.live("named", "int", channel: "a") { Live.publish(channel: "a", payload: 2); return 1 }
            let found: Int = try page.live("found", "int", rpc: "numbers") { Live.recordTableRead(table: "a", rowId: nil); Live.publish(channel: "a", payload: 3); return 1 }
            XCTAssertEqual([value, found], [1, 1])
            for (name, missed) in [("named", [2, 3]), ("found", [3])] as [(String, [LynValue])] {
                let entry = try XCTUnwrap(page.liveEntries[name])
                XCTAssertEqual(entry["channel"], "a"); XCTAssertEqual(payloads(try ask(try XCTUnwrap(entry["cursor"]?.int64Value), ["a"]).events), missed, "\(name) \(connected)")
            }
        }
    }
}
