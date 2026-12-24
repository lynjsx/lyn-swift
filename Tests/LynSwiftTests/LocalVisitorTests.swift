import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import LynSwift

/// Who counts as the developer at this computer. A tunnel (ngrok, cloudflared) connects from 127.0.0.1 for visitors
/// anywhere: they must not get Studio, source maps, the Admin Console without a sign-in, or its quick sign-in.
final class LocalVisitorTests: ServerTestCase {
    private typealias Case = (name: String, headers: [String: String])

    /// What visitors of a tunnel send: its own name, or the Host rewritten to localhost, with each kind of header
    private static let tunnels: [Case] = [
        ("its own name", ["Host": "abc.example-tunnel.dev", "X-Forwarded-For": "203.0.113.9", "Origin": "https://abc.example-tunnel.dev"]),
        ("Host rewritten", ["Host": "localhost:8080", "X-Forwarded-For": "203.0.113.9"]),
        ("a visitor who says 127.0.0.1", ["X-Forwarded-For": "127.0.0.1, 203.0.113.9"]),
        ("a tunnel in front of a local proxy", ["X-Forwarded-For": "203.0.113.9:4000, 127.0.0.1"]),
        ("IPv6", ["X-Forwarded-For": "2001:db8::7"]), ("IPv6 with a port", ["X-Forwarded-For": "[2001:db8::7]:4711"]),
        ("X-Real-IP", ["X-Real-IP": "203.0.113.9"]), ("CF-Connecting-IP", ["Host": "127.0.0.1:8080", "CF-Connecting-IP": "203.0.113.9"]),
        ("True-Client-IP", ["True-Client-IP": "203.0.113.9"]), ("X-Client-IP", ["X-Client-IP": "203.0.113.9"]),
        ("X-Cluster-Client-IP", ["X-Cluster-Client-IP": "203.0.113.9"]), ("Fly-Client-IP", ["Fly-Client-IP": "203.0.113.9"]),
        ("X-Original-Forwarded-For", ["X-Original-Forwarded-For": "203.0.113.9"]), ("another name with the same end", ["X-Forwarded-For": "127.0.0.1", "x_envoy.cf-connecting-ip": "203.0.113.9"]),
        ("another spelling", ["x_forwarded.for": "203.0.113.9"]),
        ("Forwarded", ["Forwarded": "for=127.0.0.1, for=\"[2001:db8::7]:4711\";proto=https"]),
        ("a quote the visitor left open", ["Forwarded": "for=\"127.0.0.1:, for=\"203.0.113.9:4711\";host=\"localhost:8080\""]),
        ("the same with a bracket", ["Forwarded": "for=\"[::1], for=\"[2001:db8::7]:4711\""]), ("the same without quotes of its own", ["Forwarded": "for=\"127.0.0.1:, for=203.0.113.9"]),
        ("two addresses in one place", ["Forwarded": "for=127.0.0.1 for=203.0.113.9;proto=https"]), ("text after the quotes", ["Forwarded": "for=\"127.0.0.1\"x"]),
        ("an address after the quotes", ["Forwarded": "for=\"127.0.0.1\"203.0.113.9"]), ("an address after empty quotes", ["Forwarded": "proto=http;for=\"\" 203.0.113.9"]),
        ("a separator in quotes", ["Forwarded": "for=\",\""]), ("a quote that doesn't end", ["Forwarded": "for=\"127.0.0.1"]), ("a quote without its pair, and a character more", ["Forwarded": "for=\"127.0.0.11"]), ("the same at the end", ["Forwarded": "for=1127.0.0.1\""]), ("a quote left open before it", ["Forwarded": "by=\"x, For=203.0.113.9"]),
        ("Forwarded that hides the address", ["Forwarded": "for=_hidden"]), ("Forwarded without one", ["Forwarded": "proto=https"]), ("Forwarded that says nothing readable", ["Forwarded": "for=127.0.0.1, 203.0.113.9"]),
        ("more than an address", ["X-Forwarded-For": "127.0.0.1:80 203.0.113.9"]), ("a name that begins like an address", ["X-Forwarded-For": "127.0.0.1.evil.example"]), ("a name that begins like one", ["X-Forwarded-For": "127.evil.example"]),
        ("a short form", ["X-Forwarded-For": "127.1"]), ("octal", ["X-Forwarded-For": "0177.0.0.1"]), ("hex", ["X-Forwarded-For": "0x7f.0.0.1"]), ("a zone", ["X-Forwarded-For": "::1%lo0"]),
        ("unknown", ["X-Forwarded-For": "unknown"]), ("not text", ["X-Forwarded-For": String(decoding: [0xFF, 0xFE], as: UTF8.self)]), ("a NUL", ["X-Forwarded-For": "127.0.0.1\0"]),
        ("only the name", ["X-Forwarded-Host": "abc.example-tunnel.dev"]), ("only the name, in Forwarded", ["Forwarded": "proto=https;Host=\"abc.example-tunnel.dev:443\""]),
        ("the name, after a local address", ["Forwarded": "for=127.0.0.1;host=abc.example-tunnel.dev"]), ("a name that begins like a local one", ["X-Forwarded-Host": "[::1].evil.example"]),
        ("no name", ["X-Forwarded-Host": "localhost:80@evil.example"]), ("the name after a local one", ["X-Forwarded-For": "127.0.0.1", "X-Forwarded-Host": "localhost, abc.example-tunnel.dev"]),
        ("a proxy that names nobody", ["Via": "1.1 proxy"]), ("only the scheme", ["X-Forwarded-Proto": "https"])
    ]

    private static let local: [Case] = [
        ("localhost", ["Host": "localhost:8080", "Origin": "http://localhost:8080", "Sec-Fetch-Site": "same-origin"]), ("127.0.0.1", ["Host": "127.0.0.1:8080"]), ("[::1]", ["Host": "[::1]:8080"]),
        ("app.localhost", ["Host": "app.localhost"]), ("no Host", ["Host": ""]),
        ("a proxy that says 127.0.0.1", ["Host": "localhost:8080", "X-Forwarded-For": "127.0.0.1", "X-Forwarded-Host": "localhost:8080", "X-Forwarded-Proto": "http", "Via": "1.1 here"]),
        ("two local proxies", ["X-Forwarded-For": "127.0.0.1, ::1"]), ("a proxy with other headers", ["Forwarded": "for=\"[::1]:4711\";proto=http;host=localhost:8080", "X-Real-IP": "::1"]),
        ("a proxy that writes spaces", ["Forwarded": "for = \"127.0.0.1\" ; proto=http , For=127.0.0.1 ;by=\"203.0.113.1\""]),
        ("a name that only looks alike", ["xx-real": "no address", "x-not-forwarded": "for=203.0.113.9", "X-Client": "203.0.113.9"]), ("an empty header", ["X-Forwarded-For": "", "X-Forwarded-Host": " "])
    ]

    private static func request(_ headers: [String: String], peer: String = "127.0.0.1") -> Request {
        Request(headers: ["Host": "localhost:8080"].merging(headers) { $1 }, remoteAddr: peer)
    }

    // MARK: The rule

    func testAddressesAndHostsOfThisComputer() {
        for ip in ["127.0.0.1", "127.8.9.10", "::1", "0:0:0:0:0:0:0:1", "::ffff:127.0.0.1", " 127.0.0.1 ", "localhost"] { XCTAssertTrue(LocalVisitor.isLoopback(ip), ip) }
        for ip in ["", "128.0.0.1", "10.0.0.1", "0.0.0.0", "::", "::2", "::ffff:10.0.0.1", "2001:db8::1", "127.0.0.1.evil.example", "127.evil.example", "127.0.0.evil.example", "127.0.0.1%lo0", "127.1", "127.0.0.01", "0x7f.0.0.1", "0177.0.0.1", "127.0.0.300", "2130706433", "unknown", "::1%lo0", "127.0.0.1\n", "127.0.0.1\0", "é"] {
            XCTAssertFalse(LocalVisitor.isLoopback(ip), ip)
        }
        for host in ["localhost", "LOCALHOST:8080", "a.localhost", "127.0.0.1:80", "[::1]", "[::1]:80", "::1"] { XCTAssertTrue(LocalVisitor.isLocalHost(host), host) }
        for host in [
            "", ":80", "[]", "[::1", "evil.example", "localhost.evil.example", "127.evil.example:8080", "127.0.0.1.evil.example", "[127.evil.example]", "127.1", "0177.0.0.1", "0x7f.0.0.1", "evillocalhost", "192.168.1.5", "0.0.0.0", "[2001:db8::1]", "localhost\0", String(decoding: [0xFF], as: UTF8.self),
            "[::1].evil.example", "[::1]evil.example", "[::1]:80x", "[127.0.0.1]", "localhost:80evil.example", "localhost:80:80", "localhost:80@evil.example", "user:pw@localhost", "localhost:abc", "localhost/x", "localhost.", ".localhost", "*.localhost", "a b.localhost", "localhost\n", "[::1]]", "[[::1]]"
        ] { XCTAssertFalse(LocalVisitor.isLocalHost(host), host) }
    }

    func testHeadersOnlyMakeAVisitorLessLocal() {
        for c in Self.tunnels {
            XCTAssertFalse(LocalVisitor.isLocal(Self.request(c.headers)), c.name)
            XCTAssertFalse(Self.request(c.headers).isLocal, c.name)
            XCTAssertTrue(LocalVisitor.reason(Self.request(c.headers)).contains("open it at localhost"), c.name)
        }
        for c in Self.local {
            for peer in ["127.0.0.1", "::1", "::ffff:127.0.0.1"] { XCTAssertTrue(Self.request(c.headers, peer: peer).isLocal, "\(c.name) from \(peer)") }
            for peer in ["192.168.1.20", "", "unknown", "203.0.113.9"] { XCTAssertFalse(LocalVisitor.isLocal(Self.request(c.headers, peer: peer)), "\(c.name) from '\(peer)'") }
        }
        XCTAssertFalse(LocalVisitor.isLocal(Self.request(["X-Forwarded-For": "127.0.0.1"], peer: "192.168.1.20")))
        XCTAssertEqual(LocalVisitor.reason(Self.request([:])), "")
        XCTAssertLessThan(LocalVisitor.reason(Self.request(["X-Forwarded-For": String(repeating: "9", count: 5000)])).count, 320)
        // The name the app is known by, passed on by a local proxy
        let proxied = ["Host": "myapp.test", "X-Forwarded-Host": "myapp.test:443", "X-Forwarded-For": "127.0.0.1"]
        XCTAssertTrue(LocalVisitor.isLocal(Self.request(proxied)))
        XCTAssertFalse(Self.request(proxied).isLocal, "but not at a name of this computer")
    }

    func testEveryHeaderOfANameCounts() {
        func sent(_ headers: [(String, String)]) -> Bool {
            LocalVisitor.isLocal(Request(headers: ["host": "localhost"], sentHeaders: [("Host", "localhost")] + headers.map { (name: $0.0, value: $0.1) }))
        }
        XCTAssertTrue(sent([("X-Forwarded-For", "127.0.0.1"), ("X-Forwarded-For", "::1")]))
        XCTAssertFalse(sent([("X-Forwarded-For", "203.0.113.9"), ("X-Forwarded-For", "127.0.0.1")]))
        XCTAssertFalse(sent([("X-Forwarded-For", "127.0.0.1"), ("X-Forwarded-For", "203.0.113.9")]))
        XCTAssertFalse(sent([("X-Forwarded-For", "203.0.113.9"), ("X_Forwarded_For", "127.0.0.1")]))
    }

    /// The address that connected, not the one a trusted proxy names: a neighbour could name 127.0.0.1.
    func testTrustedProxiesDontMakeAVisitorLocal() {
        Request.trustProxies(["192.168.0.0/16", "127.0.0.1"])
        let r = Self.request(["X-Forwarded-For": "127.0.0.1"], peer: "192.168.1.20")
        XCTAssertEqual(r.clientIp(), "127.0.0.1")
        XCTAssertFalse(r.isLocal)
        XCTAssertFalse(Self.request(["X-Forwarded-For": "203.0.113.9"]).isLocal)
    }

    // MARK: What asks it

    private func admin(_ app: LynApp, _ action: String, _ headers: [String: String], _ body: LynValue? = nil, _ t: AppTester? = nil) -> TestResponse {
        let t = t ?? AppTester(app), h = [AdminPanel.headerName: "1", "Host": "localhost:8080"].merging(headers) { $1 }
        return body.map { t.postJson("/_lyn/admin/api/\(action)", $0, headers: h) } ?? t.get("/_lyn/admin/api/\(action)", headers: h)
    }

    private func app(users: Bool = true) throws -> LynApp {
        if users {
            try Db.connect("sqlite::memory:")
            try Db.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, password TEXT, role TEXT)")
            try Db.table("users").insert(["id": 1, "name": "Maya", "email": "maya@example.com", "password": .string(Auth.hash("secret123")), "role": "admin"])
        }
        let app = LynApp(project: LynProject(rootDir: try folder(["ui/pages/index.lyns": "func Index() -> LynNode { return (<p>Hi</p>) }\n"])))
        try app.hot()
        try app.enableStudio()
        try app.enableAdmin()
        return app
    }

    func testStudioHotReloadingAndTheQuickSignInStayHere() throws {
        let app = try app()
        func quick(_ h: [String: String]) -> Int { admin(app, "dev-login", h, ["id": 1]).status }
        func page(_ h: [String: String]) -> String { AppTester(app).get("/_lyn/admin/login", headers: ["Host": "localhost:8080"].merging(h) { $1 }).body }
        func open(_ path: String, _ h: [String: String]) -> Int { AppTester(app).get(path, headers: ["Host": "localhost:8080", Studio.headerName: "1"].merging(h) { $1 }).status }
        for c in Self.local {
            XCTAssertEqual(quick(c.headers), 200, c.name)
            XCTAssertTrue(page(c.headers).contains("maya@example.com"), c.name)
            for path in ["/_lyn/studio/api/overview", "/_lyn/hmr?poll=1"] { XCTAssertEqual(open(path, c.headers), 200, "\(path) \(c.name)") }
        }
        // Also with the tunnel's name among the allowed ones, as the refusal of an unknown Host suggests
        for hosts in ["", "abc.example-tunnel.dev, evil.example"] {
            Env.set("LYN_ADMIN_HOSTS", hosts); Env.set("LYN_STUDIO_HOSTS", hosts)
            for c in Self.tunnels + [("DNS rebinding", ["Host": "evil.example"]), ("a LAN name", ["Host": "192.168.1.5"])] {
                XCTAssertEqual(quick(c.headers), 403, "\(c.name) \(hosts)")
                XCTAssertFalse(page(c.headers).contains("maya@example.com"), "\(c.name) \(hosts)")
            }
            for c in Self.tunnels { for path in ["/_lyn/studio", "/_lyn/studio/api/overview", "/_lyn/hmr"] { XCTAssertEqual(open(path, c.headers), 403, "\(path) \(c.name)") } }
        }
        // The developer at a name of their own is told where it works; nobody else is
        Env.set("LYN_ADMIN_HOSTS", "myapp.test")
        XCTAssertTrue(page(["Host": "myapp.test"]).contains("\"openAtLocalhost\":true"))
        for h in [["Host": "localhost"], ["Host": "myapp.test", "X-Forwarded-For": "203.0.113.9"]] { XCTAssertFalse(page(h).contains("\"openAtLocalhost\":true")) }
        XCTAssertEqual(admin(app, "dev-login", ["X-Forwarded-For": "127.0.0.1"], ["id": 1], AppTester(app).fromIp("192.168.1.20")).status, 403, "from the network")
    }

    func testAnythingElseThatDecidesSwitchesTheQuickSignInOff() throws {
        let app = try app()
        for (name, value) in [("LYN_ADMIN_PASSWORD", "supersecret"), ("LYN_ADMIN_PASSWORD_HASH", Auth.hash("supersecret"))] {
            Env.set(name, value)
            for c in Self.local + Self.tunnels {
                XCTAssertEqual(admin(app, "dev-login", c.headers, ["id": 1]).status, 403, "\(name) \(c.name)")
                XCTAssertFalse(AppTester(app).get("/_lyn/admin/login", headers: c.headers).body.contains("maya@example.com"), "\(name) \(c.name)")
            }
            // A password doesn't switch the check of the Host off while the app is developed
            let tunnel = Self.tunnels[0].headers
            XCTAssertEqual(admin(app, "login", tunnel, ["email": "admin", "password": "supersecret"]).status, 403)
            Env.set("LYN_ADMIN_HOSTS", "abc.example-tunnel.dev")
            let t = AppTester(app)
            XCTAssertEqual(admin(app, "login", tunnel, ["email": "admin", "password": "supersecret"], t).status, 200, "with it, the password works through a tunnel too")
            XCTAssertEqual(admin(app, "schema", tunnel, nil, t).status, 200)
            Env.set(name, nil); Env.set("LYN_ADMIN_HOSTS", nil)
            RateLimiter.reset()
        }
        for config in [AdminPanelConfig(guard: { _ in true }), AdminPanelConfig(ability: "admin"), AdminPanelConfig(authenticate: { _, _, _ in nil })] {
            try app.enableAdmin(config)
            for c in Self.local { XCTAssertEqual(admin(app, "dev-login", c.headers, ["id": 1]).status, 403, c.name) }
        }
        try app.enableAdmin()
        Env.set("LYN_ENV", "production")
        XCTAssertEqual(admin(app, "dev-login", [:], ["id": 1]).status, 403)
    }

    func testQuickSessionsStayHere() throws {
        let app = try app(), t = AppTester(app)
        XCTAssertEqual(admin(app, "dev-login", [:], ["id": 1], t).status, 200)
        XCTAssertEqual(admin(app, "schema", [:], nil, t).status, 200)
        XCTAssertEqual(admin(app, "schema", Self.tunnels[1].headers, nil, t).status, 403, "its cookie used elsewhere")
        XCTAssertEqual(admin(app, "schema", [:], nil, t).status, 401, "and that ends it")
        XCTAssertEqual(admin(app, "dev-login", [:], ["id": 1], t).status, 200)
        Env.set("LYN_ADMIN_PASSWORD", "supersecret")
        XCTAssertEqual(admin(app, "schema", [:], nil, t).status, 401, "a password was set since")
        Env.set("LYN_ADMIN_PASSWORD", nil)
        XCTAssertEqual(admin(app, "schema", [:], nil, t).status, 401, "and the session is over")
        // One without a mark, from before sessions had one
        app.routes.addEndpoint(EndpointRoute(pattern: "/old", name: "old") { _, _ in Session.put(AdminPanel.sessionAuthKey, ["id": 1, "role": "admin"]); return Response.noContent() })
        try t.get("/old").assertNoContent()
        XCTAssertEqual(admin(app, "schema", [:], nil, t).status, 401)
    }

    func testTheConsoleWithoutASignInStaysHere() throws {
        let app = try app(users: false)
        for c in Self.local { XCTAssertEqual(admin(app, "schema", c.headers).status, 200, c.name) }
        for c in Self.tunnels { XCTAssertEqual(admin(app, "schema", c.headers).status, 403, c.name) }
        Env.set("LYN_ADMIN_HOSTS", "abc.example-tunnel.dev, myapp.test")
        let refused = admin(app, "schema", Self.tunnels[0].headers)
        XCTAssertEqual(refused.status, 403, "an allowed name isn't an allowed visitor")
        XCTAssertTrue(refused.body.contains("X-Forwarded-For: 203.0.113.9"), refused.body)
        XCTAssertEqual(admin(app, "schema", ["Host": "myapp.test"]).status, 200, "a name from /etc/hosts still works")
        for host in [String(decoding: [0x61, 0xFF], as: UTF8.self), "a\0b"] { XCTAssertEqual(admin(app, "schema", ["Host": host]).status, 403) }
        for site in ["cross-site", String(decoding: [0xFF], as: UTF8.self)] { XCTAssertEqual(admin(app, "schema", ["Sec-Fetch-Site": site]).status, 403) }
        XCTAssertEqual(admin(app, "schema", ["Origin": "http://localhost:8080\0"]).status, 403)
    }

    // MARK: Over sockets, through the real `lyns serve`

    /// The status that a request sent as these very bytes gets.
    private func raw(_ host: String, _ port: UInt16, _ path: String, _ headers: [String]) throws -> (status: Int, text: String) {
        let fd = try Sockets.connect(host, port, timeoutSeconds: 10)
        defer { close(fd) }
        try Sockets.write(fd, Data(("GET \(path) HTTP/1.1\r\n" + (headers + ["Connection: close"]).map { $0 + "\r\n" }.joined() + "\r\n").utf8))
        var out = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            out.append(contentsOf: chunk[0..<n])
        }
        let text = String(decoding: out, as: UTF8.self)
        return (Int(text.split(separator: " ").dropFirst().first ?? "") ?? 0, text)
    }

    /// An address of this computer that others reach it at, if it has one.
    static func lanAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let i = next?.pointee {
            next = i.ifa_next
            guard let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var name = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var address = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            inet_ntop(AF_INET, &address, &name, socklen_t(INET_ADDRSTRLEN))
            let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if !text.hasPrefix("127."), !text.hasPrefix("169.254.") { return text }
        }
        return nil
    }

    func testThroughTheRealServer() throws {
        let dir = try folder([
            "lyn.json": "{}", ".env": "APP_KEY=\(LynCrypto.randomHex(32))\n",
            "ui/pages/index.lyns": "import Foundation\nfunc Index() -> LynNode {\n    var n = state(41)\n    return (<button onClick={() => n = n + 1}>{n}</button>)\n}\n@Route(\"GET\", \"/end\")\nfunc end() -> String { exit(1) }\n"
        ])
        let port = try AppBuilder.freePorts(1)[0], code = Locked<Int32>(-1), ended = expectation(description: "it ended")
        nonisolated(unsafe) let builder = AppBuilder(project: LynProject(rootDir: dir), scratch: RunningApp.repo + "/.build/test-apps")
        Thread.detachNewThread {
            code.current = (try? builder.serve(["--host", "0.0.0.0", "--port", "\(port)", "--admin"])) ?? -2
            ended.fulfill()
        }
        let here = ["Host: localhost:\(port)", "\(Studio.headerName): 1", "\(AdminPanel.headerName): 1"]
        let studio = "/_lyn/studio/api/overview", console = "/_lyn/admin/api/schema"
        for _ in 0..<1800 where ((try? raw("127.0.0.1", port, studio, here).status) ?? 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }

        for path in [studio, console] {
            XCTAssertEqual(try raw("127.0.0.1", port, path, here).status, 200, "the developer: \(path)")
            XCTAssertEqual(try raw("127.0.0.1", port, path, here + ["X-Forwarded-For: 127.0.0.1"]).status, 200, path)
            for name in ["X_Forwarded_For", "X.Forwarded.For", "x-forwarded_for", "X-Forwarded-For"] {
                XCTAssertEqual(try raw("127.0.0.1", port, path, here + ["X-Forwarded-For: 203.0.113.9", "\(name): 127.0.0.1"]).status, 403, "\(name) last: \(path)")
                XCTAssertEqual(try raw("127.0.0.1", port, path, here + ["\(name): 127.0.0.1", "X-Forwarded-For: 203.0.113.9"]).status, 403, "\(name) first: \(path)")
            }
            // Lines that servers read in different ways: refused, or read so that the tunnel's header still counts
            for odd in [["X-A: b", " c"], ["X-A"], ["X-Forwarded-For : 127.0.0.1"]] {
                XCTAssertNotEqual(try raw("127.0.0.1", port, path, here + odd + ["X-Forwarded-For: 203.0.113.9"]).status, 200, "\(odd): \(path)")
            }
            XCTAssertNotEqual(try raw("127.0.0.1", port, path, ["Host: evil.example"] + here).status, 200, "two Hosts: \(path)")
            XCTAssertEqual(try raw("127.0.0.1", port, path, ["Host: evil.example"] + here.dropFirst()).status, 403)
            if let lan = Self.lanAddress() {
                for host in ["localhost:\(port)", "\(lan):\(port)"] {
                    XCTAssertEqual(try raw(lan, port, path, ["Host: \(host)"] + here.dropFirst()).status, 403, "from the network, \(host): \(path)")
                    XCTAssertEqual(try raw(lan, port, path, ["Host: \(host)", "X-Forwarded-For: 127.0.0.1"] + here.dropFirst()).status, 403)
                }
            }
        }

        // Source maps hold the source: the developer gets them, and no cache may keep the page
        let mine = try raw("127.0.0.1", port, "/", here)
        XCTAssertTrue(mine.text.contains("sourceMappingURL"), String(mine.text.prefix(300)))
        XCTAssertTrue(mine.text.lowercased().contains("cache-control: no-store"))
        XCTAssertFalse(mine.text.lowercased().contains("\netag:"))
        for headers in [here + ["X-Forwarded-For: 203.0.113.9"], ["Host: abc.example-tunnel.dev", "X-Forwarded-For: 203.0.113.9"], ["Host: myapp.test"]] {
            let theirs = try raw("127.0.0.1", port, "/", headers)
            XCTAssertEqual(theirs.status, 200)
            XCTAssertTrue(theirs.text.contains("41"))
            XCTAssertFalse(theirs.text.contains("sourceMappingURL"), "\(headers)")
        }

        // The port is in use: another app says so and ends
        let other = Process(), errors = Pipe()
        other.executableURL = URL(fileURLWithPath: try RunningApp.build(dir))
        other.arguments = ["--dir", dir, "--host", "0.0.0.0", "--port", "\(port)"]
        other.standardOutput = FileHandle.nullDevice
        other.standardError = errors
        try other.run()
        other.waitUntilExit()
        XCTAssertEqual(other.terminationStatus, 1)
        XCTAssertTrue(String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("\(port)"))

        _ = try? raw("127.0.0.1", port, "/end", here)
        wait(for: [ended], timeout: 30)
        XCTAssertEqual(code.current, 1)
    }

    /// The rule is in one place: nothing else in the framework decides by the peer's address or a proxy's headers.
    func testThereIsOneRule() throws {
        let root = RunningApp.repo + "/Sources/LynSwift"
        let files = try XCTUnwrap(FileManager.default.enumerator(atPath: root)).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") && !$0.hasSuffix("LocalVisitor.swift") }
        for file in files {
            let text = try String(contentsOfFile: root + "/" + file, encoding: .utf8)
            for word in ["\"cf-connecting-ip\"", "\"x-real-ip\"", "== \"127.0.0.1\"", "== \"::1\""] { XCTAssertFalse(text.contains(word), "\(file) has \(word)") }
        }
    }
}
