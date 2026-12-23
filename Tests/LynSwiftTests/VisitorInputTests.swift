import XCTest
import Foundation
@testable import LynSwift

/// What a visitor sends may be refused. It may never trap: that would stop the app for everybody.
final class VisitorInputTests: LynTestCase {
    override func setUp() {
        super.setUp()
        Env.reset(); Auth.reset(); Session.reset(); ServerRegistry.reset(); ComponentRegistry.reset(); Permissions.reset(); Db.reset()
        RateLimiter.reset(); Admin.reset(); Attributes.resetMiddlewares(); Request.resetTrustedProxies()
    }
    override func tearDown() { Request.resetTrustedProxies(); super.tearDown() }

    func testNumbersAtTheEdgeOfAnInt() throws {
        for (json, want) in [("9223372036854775808.0", nil), ("9.223372036854775808e18", nil), ("-9223372036854775808.0", Int.min), ("1e300", nil), ("2.5", nil), ("7.0", 7), ("9223372036854775807", Int.max)] as [(String, Int?)] {
            let v = try LynValue.parseJSON(json)
            XCTAssertEqual(v.intValue, want, json)
            XCTAssertEqual(v.int64Value, want.map(Int64.init), json)
        }
    }

    func testAddressesThatAreNone() throws {
        Request.trustProxies(["127.0.0.1"])
        for text in [":", "::", "[", "[]", "]", ":80", "1.2.3.4:", "[::1", ",", " ", "%", "\u{0}"] {
            _ = Request.bareIp(text)
            _ = Request.hostOnly(text)
            let r = Request(uri: "/", headers: ["Host": text, "Origin": text, "X-Forwarded-For": text, "X-Forwarded-Proto": text])
            _ = (r.clientIp(), r.isLocal, r.isCrossSite(), r.isSecure())
            if ["::", "1.2.3.4:"].contains(text) { continue } // (addresses, after all)
            XCTAssertThrowsError(try Validator.validate(["ip": .string(text)], rules: ["ip": "required|ip"]), text) { e in
                XCTAssertTrue(e is ValidationError)
            }
        }
    }

    func testPagesOfRowsInStudioAndQueries() throws {
        Env.set("LYN_ENV", "development")
        try Db.connect("sqlite::memory:")
        try Schema.create("t") { t in t.id() }
        let app = LynApp()
        try app.enableStudio()
        for page in ["9223372036854775807", "-9223372036854775808", "0", "x"] {
            XCTAssertEqual(AppTester(app).get("/_lyn/studio/api/db/rows?table=t&page=\(page)&perPage=\(page)").status, 200, page)
            XCTAssertNoThrow(try Db.table("t").paginate(page: Int(page) ?? 1, perPage: Int(page) ?? 1))
        }
    }

    /// Bytes of every kind, where a request's parts are read.
    func testRandomRequests() throws {
        Request.trustProxies(["*", "127.0.0.1", "10.0.0.0/8", "::/0"])
        let app = LynApp()
        app.routes.addEndpoint(EndpointRoute(method: "POST", pattern: "/e/{id}", name: "e", params: [RpcParamSpec("id", type: .int), RpcParamSpec("n", type: .double, optional: true)], acceptsRawRequestOrUpload: true) { r, args in
            _ = (try? r.json())?["a"]?.intValue
            return Response.json(.object(args))
        })
        var seed: UInt64 = 42
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        let parts = ["/", "//", "?", "&", "=", "%", "%2", "%00", "%ff", "\\", "..", ":", "::", "[", "]", "{", "}", "\"", "\\u", "\\ud800", "\\", "e", "-", ".", "9223372036854775808.0", "1e999", "0", ",", "\r\n", "\n",
                     "--b", "--b--", "name=\"", "filename=\"", ";", "é", "\u{0}", "a", "boundary=", "Content-Disposition: form-data; ", "\r\n\r\n", "http://", "#", "@", " ", "/_lyn/rpc", "/_lyn/live?channels=", "since=", "/e/"]
        func text(_ n: Int) -> String { (0..<next(n)).map { _ in parts[next(parts.count)] }.joined() }
        let names = ["Host", "Origin", "Cookie", "X-Forwarded-For", "X-Forwarded-Proto", "Authorization", "Content-Length", "X-Lyn-Hop", "Last-Event-ID", "Accept", "Sec-Fetch-Site", "X-Lyn-Rpc"]
        for i in 0..<4000 {
            var headers = Dictionary(uniqueKeysWithValues: names.filter { _ in next(3) == 0 }.map { ($0, text(5)) })
            headers["Content-Type"] = ["application/json", "multipart/form-data; boundary=b", "application/x-www-form-urlencoded", text(4)][next(4)]
            let uri = [text(8), "/e/" + text(4), "/_lyn/rpc", "/_lyn/live?" + text(6)][i % 4]
            let request = Request(method: i % 3 == 0 ? "GET" : "POST", uri: uri, headers: headers, body: Data(text(14).utf8), remoteAddr: ["127.0.0.1", text(3)][next(2)])
            _ = (request.clientIp(), request.isLocal)
            XCTAssertGreaterThanOrEqual(app.handle(request).status, 200)
        }
    }

    private func connection(_ server: HttpServer) -> Int32 {
        let fd = socket(AF_INET, Sockets.stream, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = server.boundPort.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let connected = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        XCTAssertEqual(connected, 0)
        return fd
    }

    /// Visitors who connect and say nothing: more than the computer has processors.
    func testSlowVisitorsDontKeepOthersOut() throws {
        let server = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { _ in Response.text("ok") }
        try server.start(blocking: false)
        defer { server.stop() }
        let slow = (0..<40).map { _ in connection(server) }
        defer { slow.forEach { _ = close($0) } }
        let start = Date()
        XCTAssertEqual(try String(contentsOf: URL(string: "http://127.0.0.1:\(server.boundPort)/")!, encoding: .utf8), "ok")
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "before the slow ones' 15 seconds are over")
    }

    /// Someone who asks for a lot and goes away before it arrives.
    func testAVisitorWhoLeavesEarly() throws {
        let server = HttpServer(host: "127.0.0.1", port: 0, publicDir: nil) { r in
            if r.path == "/ok" { return Response.text("ok") }
            return Response(status: 200, body: Data(count: 20_000_000))
        }
        try server.start(blocking: false)
        defer { server.stop() }
        for _ in 0..<5 {
            let fd = connection(server)
            let ask = Array("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
            _ = send(fd, ask, ask.count, 0)
            usleep(30_000)
            close(fd)
        }
        usleep(200_000)
        XCTAssertEqual(try String(contentsOf: URL(string: "http://127.0.0.1:\(server.boundPort)/ok")!, encoding: .utf8), "ok")
    }
}
