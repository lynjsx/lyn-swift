import XCTest
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import LynSwift

/// Requests as they arrive on a connection: whole, in pieces, or cut off.
final class RequestReadingTests: ServerTestCase {
    /// A server that says which body each request had, and how many there were.
    private func server(maxBodyBytes: Int = Request.defaultMaxUploadBytes, _ answer: @escaping @Sendable (Request) -> Response = { Response.text($0.bodyString) }) throws -> (HttpServer, Locked<[String]>) {
        let seen = Locked<[String]>([])
        let s = HttpServer(host: "127.0.0.1", port: 0, maxBodyBytes: maxBodyBytes, publicDir: nil) { r in
            seen.withLock { $0.append(r.bodyString) }
            return answer(r)
        }
        try s.start(blocking: false)
        addTeardownBlock { s.stop() }
        return (s, seen)
    }

    /// Sends the pieces, ends its side of the connection when `ends`, and gives the whole answer.
    private func ask(_ s: HttpServer, _ pieces: [Data], ends: Bool = false) throws -> String {
        let fd = try Sockets.connect("127.0.0.1", s.boundPort, timeoutSeconds: 20)
        defer { _ = close(fd) }
        for (i, p) in pieces.enumerated() {
            if i > 0 { usleep(i < 5 ? 20_000 : 200) }
            try Sockets.write(fd, p)
        }
        if ends { _ = shutdown(fd, Int32(SHUT_WR)) }
        var all = Data(), buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n < 0 { throw LynFrameworkError("the connection was reset (errno \(errno)) after: \(String(decoding: all, as: UTF8.self))") }
            if n == 0 { return String(decoding: all, as: UTF8.self) }
            all.append(contentsOf: buf[..<n])
        }
    }
    private func ask(_ s: HttpServer, _ text: String, ends: Bool = false) throws -> String { try ask(s, [Data(text.utf8)], ends: ends) }
    private func status(_ answer: String) -> Int { Int(answer.split(separator: " ").dropFirst().first ?? "") ?? 0 }

    func testARequestThatIsCutOffIsNotHandled() throws {
        let (s, seen) = try server()
        let form = "POST /pay HTTP/1.1\r\nHost: x\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 30\r\n\r\nnote=hi&amount=1"
        let answer = try ask(s, form, ends: true)
        XCTAssertEqual(status(answer), 400)
        XCTAssertTrue(answer.contains("ended before all of it had arrived"), answer)
        // An upload, and chunks that stop: in the size, in the data, behind the data, before the end is said
        XCTAssertEqual(status(try ask(s, "POST / HTTP/1.1\r\nHost: x\r\nContent-Type: multipart/form-data; boundary=b\r\nContent-Length: 900\r\n\r\n--b\r\nContent-Disposition: form-data; name=\"f\"; filename=\"a.txt\"\r\n\r\nhalf", ends: true)), 400)
        for part in ["1", "a\r\namount=1", "a\r\namount=100", "a\r\namount=100\r\n", "a\r\namount=100\r\n0\r\n", "0\r\nX: 1\r\n"] {
            XCTAssertEqual(status(try ask(s, "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n" + part, ends: true)), 400, part)
        }
        XCTAssertEqual(seen.current, [], "none of them reached the app")
        // One that is whole, in two pieces, does; what stands behind it doesn't
        XCTAssertTrue(try ask(s, [Data(form.utf8), Data("00&to=ann&more=x".utf8)]).hasSuffix("\r\n\r\nnote=hi&amount=100&to=ann&more"))
        XCTAssertTrue(try ask(s, "POST / HTTP/1.1\r\nHost: x\r\n\r\nno length").hasSuffix("\r\n\r\n"), "a body that no header announces is none")
        XCTAssertEqual(seen.current, ["note=hi&amount=100&to=ann&more", ""])
    }

    func testChunkedBodies() throws {
        let (s, seen) = try server()
        let head = "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: Chunked\r\n\r\n"
        let body = "a\r\namount=100\r\n6;name=\"v\"\r\n&to=ł\r\n0\r\nX-Sum: 1\r\n\r\n"
        XCTAssertTrue(try ask(s, head + body).hasSuffix("\r\n\r\namount=100&to=ł"))
        XCTAssertTrue(try ask(s, Data((head + body).utf8).map { Data([$0]) }).hasSuffix("\r\n\r\namount=100&to=ł"), "byte by byte")
        XCTAssertTrue(try ask(s, head + "0\r\n\r\n").hasSuffix("\r\n\r\n"))
        XCTAssertEqual(seen.current, ["amount=100&to=ł", "amount=100&to=ł", ""])
        for (text, code) in [
            (head + "+3\r\nabc\r\n0\r\n\r\n", 400), (head + "0x3\r\nabc\r\n0\r\n\r\n", 400), (head + "\r\n\r\n", 400), (head + "3\nabc\r\n0\r\n\r\n", 400), (head + "3\r\nabcd\r\n0\r\n\r\n", 400),
            (head + "ffffffffffffffff\r\nabc", 413), (head + "7fffffffffffffff\r\nabc", 413), (head + "200000\r\nabc", 413), (head + String(repeating: "1", count: 3000), 400),
            (head + "3;" + String(repeating: "x", count: 3000), 400), (head + "0\r\n" + String(repeating: "X-A: b\r\n", count: 3000), 400),
            ("POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: gzip, chunked\r\n\r\n0\r\n\r\n", 501),
            ("POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n0\r\n\r\n", 400)
        ] { XCTAssertEqual(status(try ask(s, text)), code, String(text.suffix(40))) }
        XCTAssertEqual(seen.current.count, 3)
        // Many small chunks take no longer than their size
        let start = Date()
        let many = head + String(repeating: "1\r\nx\r\n", count: 200_000) + "0\r\n\r\n"
        XCTAssertTrue(try ask(s, many).hasSuffix(String(repeating: "x", count: 1000)))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    /// The answer to a request that isn't read to its end arrives, though the visitor is still sending.
    func testARefusalReachesTheVisitor() throws {
        let (s, seen) = try server(maxBodyBytes: 1000)
        let big = Data(count: 6_000_000)
        for head in ["POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 6000000\r\n\r\n", "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: +1\r\n\r\n", "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n5b8d80\r\n"] {
            let answer = try ask(s, [Data(head.utf8) + big])
            XCTAssertTrue([400, 413].contains(status(answer)), answer)
            XCTAssertTrue(answer.contains("Payload Too Large") || answer.contains("Bad Request"), answer)
        }
        let long = try ask(s, [Data("GET / HTTP/1.1\r\nX: ".utf8) + Data(repeating: 0x61, count: 3_000_000)])
        XCTAssertTrue(long.hasPrefix("HTTP/1.1 431 Request Header Fields Too Large\r\n"), String(long.prefix(100)))
        XCTAssertEqual(seen.current, [])
    }

    // MARK: Headers as they are written

    func testNamesOfHeaders() {
        for bad in ["Coo\u{212A}ie: a=b", "Content-Length : 5", " X: 1", "X", ": 1", "X\tY: 1", "É: 1", "X(1): 1"] { XCTAssertNil(HttpServer.headers([bad]), bad) }
        XCTAssertEqual(HttpServer.headers(["COOKIE: a=b", "Cookie: c=d:e", "x-a_b.c~1:", "X-A: é"])?.0, ["cookie": "a=b; c=d:e", "x-a_b.c~1": "", "x-a": "é"])
        XCTAssertTrue(HttpServer.headers(["X:\u{301}5"])?.0["x"]?.isExactly("\u{301}5") == true, "the colon is one to every other server too")
        XCTAssertEqual(Request.parseQueryString("a+b=1+\u{301}2&c=%2B"), ["a b": "1 \u{301}2", "c": "+"])
    }

    /// Characters in a redirect's address that a server could write as other bytes (č ends in a line break's, į in a slash's).
    func testARedirectsAddressIsWrittenInAscii() throws {
        let app = LynApp(routes: RouteTable())
        app.routes.addEndpoint(EndpointRoute(pattern: "/go", name: "go") { r, _ in Response.redirect(r.query["next"] ?? "/") })
        app.routes.addEndpoint(EndpointRoute(pattern: "/by-hand", name: "byHand") { r, _ in Response(status: 302, headers: [("location", r.query["next"] ?? "/"), ("X-Name", "Čapek \u{1}\u{7F}\tŁ")]) })
        let (s, _) = try server { app.handle($0) }
        for (next, location) in [
            ("/%C4%8D", "/%C4%8D"), ("%C4%8D%C4%8A", nil), ("/%C4%8D%C4%8A", "/%C4%8D%C4%8A"), ("/%C4%AF/other.example", "/%C4%AF/other.example"), ("/a%2520b?c=d%23e", "/a%20b?c=d#e"), ("/%F0%9F%8D%B5?a=1", "/%F0%9F%8D%B5?a=1")
        ] as [(String, String?)] {
            let answer = try ask(s, "GET /go?next=\(next) HTTP/1.1\r\nHost: x\r\n\r\n")
            let lines = answer.components(separatedBy: "\r\n\r\n")[0].components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix("location:") }
            if let location { XCTAssertEqual(lines, ["Location: " + location]) } else { XCTAssertTrue(lines.isEmpty || lines == ["Location: %C4%8D%C4%8A"], answer) }
        }
        // One that the app sets itself: what isn't a printable character is encoded, not left out
        for (next, location) in [("/%00/other.example", "/%00/other.example"), ("/%09/other.example", "/%09/other.example"), ("%20//other.example", "%20//other.example"), ("/x%0D%0ASet-Cookie:%20a=b", "/x%0D%0ASet-Cookie:%20a=b"), ("/%C4%8D", "/%C4%8D")] {
            let head = try ask(s, "GET /by-hand?next=\(next) HTTP/1.1\r\nHost: x\r\n\r\n").components(separatedBy: "\r\n\r\n")[0].components(separatedBy: "\r\n")
            XCTAssertEqual(head.filter { $0.hasPrefix("location:") }, ["location: " + location])
            XCTAssertFalse(head.contains { $0.hasPrefix("Set-Cookie: a") })
            XCTAssertTrue(head.contains("X-Name: Čapek \tŁ"), "\(head)")
        }
        var changed = Response(status: 302)
        changed.headers.append(("Location", "/\u{0}/other.example"))
        let (t, _) = try server { [changed] _ in changed }
        XCTAssertTrue(try ask(t, "GET / HTTP/1.1\r\nHost: x\r\n\r\n").contains("\r\nLocation: /%00/other.example\r\n"), "written past setHeader")
    }

    // MARK: .env

    /// A file that is there and can't be read may say `APP_ENV=production`: nothing starts, and nothing opens as in development.
    func testAnEnvFileThatCantBeReadIsProduction() throws {
        let utf16 = try XCTUnwrap("APP_ENV=production\n".data(using: .utf16))
        let cases: [(String, Data?, String)] = [
            ("UTF-16", utf16, "isn't text in UTF-8"), ("a folder", nil, "it isn't a file"),
            ("a quote", Data("A=1\nNAME=\"open\nAPP_ENV=production\n".utf8), "line 2"), ("a single quote", Data("NAME='open\nAPP_ENV=production".utf8), "line 1"),
            ("closed by a later one", Data("\nNAME=\"open\nAPP_ENV=\"production\"\n".utf8), "line 2")
        ]
        for (what, data, why) in cases {
            for variable in ["LYN_ENV", "APP_ENV"] { Env.set(variable, nil) }
            Env.reset()
            let dir = try folder(["lyn.json": "{}"])
            if let data { try data.write(to: URL(fileURLWithPath: dir + "/.env")) } else { try FileManager.default.createDirectory(atPath: dir + "/.env", withIntermediateDirectories: true) }
            XCTAssertFalse(Env.isProduction())
            let app = LynApp(project: LynProject(rootDir: dir))
            XCTAssertTrue(Env.isProduction(), what)
            XCTAssertThrowsError(try app.enableStudio(), what)
            for start in [{ _ = try app.serve(port: 0, blocking: false) }, { _ = try CliApplication.opened(dir) }] {
                XCTAssertThrowsError(try start(), what) {
                    XCTAssertTrue($0.localizedDescription.hasPrefix("Can't read \(dir)/.env: ") && $0.localizedDescription.contains(why), $0.localizedDescription)
                }
            }
            XCTAssertEqual(CompiledApp.main(arguments: ["app", "migrate:status", "--dir", dir], register: { _ in }), 1, what)
            Env.set("APP_ENV", "development")
            XCTAssertFalse(Env.isProduction(), "what the program was told wins")
            Env.set("APP_ENV", nil)
        }
        Env.reset()
        XCTAssertNil(Env.problem)
    }

    func testAnEnvLineThatIsntUtf8IsLatin1() throws {
        Env.set("LYN_ENV", nil); Env.reset()
        let dir = try folder()
        try (Data("\u{FEFF}CITY=Zürich\nCAFE=caf".utf8) + Data([0xE9]) + Data("\r\nQUOTED=\"two\nlines\" # and more\nIT=it's\nA=\"b\" c\nAPP_ENV=\"production\"\t# live\n".utf8)).write(to: URL(fileURLWithPath: dir + "/.env"))
        let read = Env.load(dir + "/.env")
        XCTAssertEqual(read, ["CITY": "Zürich", "CAFE": "café", "QUOTED": "two\nlines", "IT": "it's", "A": "b", "APP_ENV": "production"])
        XCTAssertNil(Env.problem)
        XCTAssertTrue(Env.isProduction())
        XCTAssertEqual(Env.load(dir + "/none"), [:])
        XCTAssertNil(Env.problem)
    }
}
