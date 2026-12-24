import XCTest
import Foundation
@testable import LynSwift

/// `Live.push()`: events over a connection that stays open.
final class LivePushTests: ServerTestCase {
    private var server: HttpServer!
    private var app: LynApp!

    private func start(max: Int = 500) throws {
        Live.push(maxConnections: max)
        app = LynApp()
        server = try app.serve(port: 0, blocking: false)
    }
    override func tearDown() { server?.stop(); server = nil; app = nil; super.tearDown() }

    private func listen(_ query: String, cookie: String? = nil) throws -> Connection {
        let c = try Connection("127.0.0.1", server.boundPort, timeoutSeconds: 5, name: "test")
        try c.write(Data("GET /_lyn/live?\(query) HTTP/1.1\r\nHost: 127.0.0.1\r\n\(cookie.map { "Cookie: \($0)\r\n" } ?? "")\r\n".utf8))
        return c
    }
    private func data(_ c: Connection) throws -> LynValue {
        while true { let l = try c.line(); if l.hasPrefix("data: ") { return try LynValue.parseJSON(String(l.dropFirst(6))) } }
    }
    private func waitUntil(_ what: String, _ ok: () -> Bool) {
        for _ in 0..<300 where !ok() { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(ok(), what)
    }

    /// A page that was away for a while: all that waits comes at once, not a hundred at a time.
    func testMoreThanAHundredThatWait() throws {
        try Db.connect("sqlite:" + TestFolders.all + "push-\(UUID().uuidString).sqlite")
        Live.channel("news") { _, _ in true }
        try start()
        let first = Live.publish(channel: "news", payload: 0).id
        try Db.transaction { for i in 1...450 { Live.publish(channel: "news", payload: .int(Int64(i))) } }
        let begin = Date(), c = try listen("channels=news&since=\(first)&stream=1")
        for i in 1...450 { XCTAssertEqual(try data(c)["payload"], .int(Int64(i))) }
        XCTAssertLessThan(Date().timeIntervalSince(begin), 5)
        c.close()
        for _ in 0..<3 { Live.publish(channel: "news", payload: "bye"); Thread.sleep(forTimeInterval: 0.05) }
        waitUntil("the closed connection is given back") { LivePush.shared.count == 0 }
    }

    func testEventsArriveAtOnceAndInOrder() throws {
        try Db.connect("sqlite:" + TestFolders.all + "push-\(UUID().uuidString).sqlite")
        Live.channel("news") { _, _ in true }
        Live.channel("secret") { _, _ in false }
        try start()
        Live.publish(channel: "news", payload: "zero")
        let asked = try AppTester(origin: "http://127.0.0.1:\(server.boundPort)").get("/_lyn/live?channels=news&since=0").json()
        XCTAssertEqual(asked["events"]?.arrayValue?.count, 1)
        let at = try XCTUnwrap(asked["cursor"]?.int64Value), url = try XCTUnwrap(asked["hubUrl"]?.stringValue)
        XCTAssertEqual(url, "/_lyn/live?channels=news&since=\(at)&stream=1")

        let c = try listen("channels=news&since=\(at)&stream=1")
        XCTAssertEqual(try c.line(), "HTTP/1.1 200 OK")
        var head: [String] = []
        while let l = try? c.line(), !l.isEmpty { head.append(l.lowercased()) }
        XCTAssertTrue(head.contains("content-type: text/event-stream; charset=utf-8"))
        XCTAssertFalse(head.contains { $0.hasPrefix("content-length") })
        let begin = Date()
        for i in 1...250 {
            Live.publish(channel: "news", payload: .int(Int64(i)))
            Live.publish(channel: "secret", payload: "no")
        }
        for i in 1...250 { XCTAssertEqual(try data(c)["payload"], .int(Int64(i))) }
        XCTAssertLessThan(Date().timeIntervalSince(begin), 5)
        // As another process does it: nothing here wakes the listeners
        _ = try Db.execute("INSERT INTO _lyn_live_events (channel, event, payload, created_at) VALUES ('news', 'change', '\"elsewhere\"', 0)")
        XCTAssertEqual(try data(c)["payload"], "elsewhere")
        c.close()
        // Who has gone is noticed when the next event can't be sent
        for _ in 0..<3 { Live.publish(channel: "news", payload: "bye"); Thread.sleep(forTimeInterval: 0.05) }
        waitUntil("the closed connection is given back") { LivePush.shared.count == 0 }
    }

    func testNobodyListensToWhatIsNotTheirs() throws {
        Live.channel("orders") { user, _ in user?["id"] == 7 }
        try start(max: 1)
        for query in ["channels=orders&stream=1", "channels=none&stream=1", "channels=orders,none&stream=1"] {
            XCTAssertEqual(try listen(query).line(), "HTTP/1.1 403 Forbidden")
        }
        XCTAssertEqual(LivePush.shared.count, 0)

        // Signed in, and then out: the connection ends
        _ = Session.start(from: Request(uri: "/"))
        Auth.login(["id": 7])
        let id = Session.id()
        let c = try listen("channels=orders&stream=1", cookie: "\(Session.cookieName)=\(id)")
        XCTAssertEqual(try c.line(), "HTTP/1.1 200 OK")
        waitUntil("listening") { LivePush.shared.count == 1 }
        Live.publish(channel: "orders", payload: "one")
        XCTAssertEqual(try data(c)["payload"], "one")
        // No room for a second: it is told to ask now and then
        let other = "\(Session.cookieName)=\(id)"
        XCTAssertEqual(try listen("channels=orders&stream=1", cookie: other).line(), "HTTP/1.1 503 Service Unavailable")
        let asked = AppTester(origin: "http://127.0.0.1:\(server.boundPort)").withHeader("Cookie", other).get("/_lyn/live?channels=orders")
        XCTAssertEqual(asked.status, 200)
        XCTAssertNil(try asked.json()["hubUrl"])
        Auth.logout()
        Live.publish(channel: "orders", payload: "two")
        XCTAssertThrowsError(try data(c), "nothing after signing out")
        waitUntil("ended") { LivePush.shared.count == 0 }
    }

    func testMoreEventsThanOneAnswerHoldsAreNotSkipped() throws {
        Live.channel("news") { _, _ in true }
        for connected in [false, true] {
            if connected { try Db.connect("sqlite::memory:") }
            for i in 1...130 { Live.publish(channel: "news", payload: .int(Int64(i))) }
            let t = AppTester(LynApp())
            let first = try t.live(channels: ["news"], since: 0).json()
            XCTAssertEqual(first["events"]?.arrayValue?.count, 100)
            XCTAssertNil(first["hubUrl"], "not without push()")
            let rest = try t.live(channels: ["news"], since: first["cursor"]?.int64Value ?? 0).json()
            XCTAssertEqual(rest["events"]?.arrayValue?.compactMap { $0["payload"]?.intValue }, Array(101...130))
        }
    }
}
