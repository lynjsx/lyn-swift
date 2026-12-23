import XCTest
@testable import LynSwift

/// Guards on pages, endpoints and functions; other sites; calls between services; signing in elsewhere; uploads; settings.
final class GuardsAndServicesTests: ServerTestCase {
    override func tearDown() { ServiceAuth.reset(); OAuth.reset(); Config.reset(); super.tearDown() }

    private let ran = Locked(0)

    /// An app whose page, endpoint and function have these guards.
    private func app(_ attributes: HandlerAttributes, _ params: [RpcParamSpec] = []) -> AppTester {
        RateLimiter.reset(); ran.current = 0
        let app = LynApp(), ran = self.ran
        ComponentRegistry.register(ComponentRegistry.Entry(name: "Guarded", renderer: { _, _ in ran.withLock { $0 += 1 }; return "<p>in</p>" }))
        ServerRegistry.register(ServerRegistry.Entry(name: "guarded", params: params, attributes: attributes) { _, _ in ran.withLock { $0 += 1 }; return "in" })
        app.routes.addPage(PageRoute(pattern: "/page", componentName: "Guarded", attributes: attributes))
        for (method, pattern) in [("GET", "/url"), ("POST", "/url"), ("GET", "/url/{who}")] {
            app.routes.addEndpoint(EndpointRoute(method: method, pattern: pattern, name: "guardedUrl", attributes: attributes, acceptsRawRequestOrUpload: true) { _, _ in
                ran.withLock { $0 += 1 }; return Response.text("in")
            })
        }
        return AppTester(app)
    }

    /// What each way in answers: the page, the page as JSON, the endpoint, the function.
    private func answers(_ t: AppTester) -> [String] {
        let all = [t.get("/page"), t.get("/page", headers: ["Accept": "application/json"]), t.get("/url"), t.rpc("guarded")]
        return all.map { r in
            let error = r.header("Content-Type")?.contains("json") == true ? (try? r.json())?["error"]?.stringValue : nil
            return "\(r.status) \(r.header("Location") ?? error ?? (r.body.contains("in</p>") || r.body == "in" || r.body.contains("\"in\"") ? "in" : r.body))"
        }
    }

    // MARK: Guards

    func testEachGuardStopsThePageTheEndpointAndTheFunction() throws {
        let passes = ["200 in", "200 in", "200 in", "200 in"], noUser = ["302 /login", "401 Unauthenticated", "401 Unauthenticated", "401 Unauthenticated"]
        Auth.defineGate("reports") { user, _ in user["role"] == "boss" }
        let ann: [String: LynValue] = ["id": "1", "role": "member"], boss: [String: LynValue] = ["id": "2", "role": "boss", "permissions": ["reports.*"]]
        for (guards, member) in [
            (HandlerAttributes(authRequired: true), passes),
            (HandlerAttributes(authRequired: true, authAbility: "reports"), ["403 Forbidden"] + Array(repeating: "403 Forbidden: missing ability 'reports'", count: 3)),
            (HandlerAttributes(permissions: [PermissionSpec(key: "reports.view")]), ["403 Forbidden"] + Array(repeating: "403 Missing permission 'reports.view'", count: 3)),
            // (one that only declares the key lets everybody in)
            (HandlerAttributes(permissions: [PermissionSpec(key: "reports.view", enforce: false)]), passes)
        ] {
            let open = !guards.isGuarded
            var t = app(guards)
            XCTAssertEqual(answers(t), open ? passes : noUser, "\(guards.describe())"); XCTAssertEqual(ran.current, open ? 4 : 0)
            t = app(guards).actingAs(ann)
            XCTAssertEqual(answers(t), member, "\(guards.describe())"); XCTAssertEqual(ran.current, member == passes ? 4 : 0)
            t = app(guards).actingAs(boss)
            XCTAssertEqual(answers(t), passes, "\(guards.describe())"); XCTAssertEqual(ran.current, 4)
        }
    }

    func testAMiddlewareThatRefuses() throws {
        let named = HandlerAttributes(middlewareNames: ["Key"])
        // One that nobody registered refuses all
        let unknown = answers(app(named))
        XCTAssertTrue(unknown.allSatisfy { $0.hasPrefix("500 ") }, "\(unknown)"); XCTAssertTrue(unknown[2...].allSatisfy { $0 == "500 Unknown middleware 'Key'" }, "\(unknown)"); XCTAssertEqual(ran.current, 0)
        for (answer, page, function) in [
            (Response.json(["error": "Wrong key"], status: 401), "401 Wrong key", "401 Wrong key"),
            (Response.text("Wrong key", status: 403), "403 Wrong key", "403 Wrong key"),
            (Response(status: 403), "403 ", "403 Blocked by middleware")
        ] {
            Attributes.registerMiddleware("Key", ClosureMiddleware { request, next in request.header("x-key") == "k" ? try next(request) : answer })
            XCTAssertEqual(answers(app(named)), [page, page, page, function]); XCTAssertEqual(ran.current, 0)
            XCTAssertEqual(answers(app(named).withHeader("X-Key", "k")), Array(repeating: "200 in", count: 4)); XCTAssertEqual(ran.current, 4)
        }
        // They stand around each other in their order, and those of `middlewares` come first
        let order = Locked<[String]>([])
        func note(_ name: String) -> ClosureMiddleware { ClosureMiddleware(name: name) { r, next in order.withLock { $0.append(name) }; defer { order.withLock { $0.append("/" + name) } }; return try next(r) } }
        Attributes.registerMiddleware("Key", note("named"))
        XCTAssertEqual(app(HandlerAttributes(middlewareNames: ["Key"], middlewares: [note("first")])).rpc("guarded").status, 200)
        XCTAssertEqual(order.current, ["first", "named", "/named", "/first"])
    }

    func testALimitCountsByAddress() throws {
        let guards = HandlerAttributes(rateLimits: [RateLimitSpec(max: 2, decaySeconds: 60)])
        for (what, call) in [("page", { $0.get("/page") }), ("url", { $0.get("/url") }), ("function", { $0.rpc("guarded") })] as [(String, (AppTester) -> TestResponse)] {
            let t = app(guards).fromIp("203.0.113.7")
            XCTAssertEqual([call(t).status, call(t).status], [200, 200], what)
            let refused = call(t)
            XCTAssertEqual(refused.status, 429, what); XCTAssertEqual(ran.current, 2, what)
            if what == "function" { XCTAssertEqual(try refused.json()["error"], "Too many requests"); XCTAssertTrue((1...60).contains(try refused.json()["data"]?["retryAfter"]?.intValue ?? 0)) } else {
                XCTAssertTrue((1...60).contains(Int(refused.header("Retry-After") ?? "") ?? 0)); XCTAssertEqual([refused.header("X-RateLimit-Limit"), refused.header("X-RateLimit-Remaining")], ["2", "0"])
                XCTAssertEqual(what == "page" ? refused.body : try refused.json()["error"]?.stringValue, what == "page" ? "Too Many Requests" : "Too many requests")
            }
            XCTAssertEqual(call(t.fromIp("203.0.113.8")).status, 200, what)
            // An IPv6 visitor has a network of addresses, and an IPv4 address may be written as one of IPv6
            XCTAssertEqual(call(t.fromIp("2001:db8:1:2::1")).status, 200, what); XCTAssertEqual(call(t.fromIp("2001:db8:1:2:ffff::9")).status, 200, what)
            XCTAssertEqual(call(t.fromIp("2001:db8:1:2::3")).status, 429, what); XCTAssertEqual(call(t.fromIp("2001:db8:1:3::1")).status, 200, what)
            XCTAssertEqual(call(t.fromIp("::ffff:203.0.113.7")).status, 429, what)
        }
    }

    /// `by: "email"`: the argument, wherever the call has it. Another value beside it, or another address, gives no more calls.
    func testALimitCountsByAnArgument() throws {
        let guards = HandlerAttributes(rateLimits: [RateLimitSpec(max: 2, decaySeconds: 60, by: "email")]), form = ["Content-Type": "application/x-www-form-urlencoded"]
        let ways: [(String, (AppTester, String, Int) -> TestResponse)] = [
            ("JSON", { t, email, _ in t.postJson("/url", ["email": .string(email)]) }),
            ("JSON, with another in the URL", { t, email, n in t.postJson("/url?email=\(["a", "x"][n % 2])\(n)", ["email": .string(email)]) }), // (before it in the alphabet, and after)
            ("form", { t, email, n in t.post("/url?email=x\(n)", body: "email=\(email.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)", headers: form) }),
            ("query", { t, email, _ in t.get("/url?email=" + email.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!) }),
            ("function", { t, email, _ in t.rpc("guarded", args: [.string(email)]) })
        ]
        for (what, call) in ways {
            let t = app(guards, [RpcParamSpec("email", type: .string)])
            for (n, status) in [200, 200, 429, 429].enumerated() {
                XCTAssertEqual(call(t.fromIp("203.0.113.\(n)"), ["ann@x.example", " Ann@X.example "][n % 2], n).status, status, "\(what) \(n)")
            }
            XCTAssertEqual(ran.current, 2, what); XCTAssertEqual(call(t, "bob@x.example", 9).status, 200, what)
        }
        // Two that look the same are two, and each counts: beside another one it gives no more calls either
        for body in ["\u{E9}@x.example", "e\u{301}@x.example"] {
            let t = app(guards, [RpcParamSpec("email", type: .string)]), beside = body.unicodeScalars.count == 11 ? "e%CC%81@x.example" : "%C3%A9@x.example"
            XCTAssertEqual((0..<4).map { n in t.fromIp("203.0.113.\(n)").postJson("/url?email=\(n < 2 ? beside : "x\(n)")", ["email": .string(body)]).status }, [200, 200, 429, 429], body)
        }
        // Without the argument: by address
        let t = app(guards).fromIp("203.0.113.7")
        XCTAssertEqual((0..<3).map { _ in t.postJson("/url", ["email": .null]).status }, [200, 200, 429]); XCTAssertEqual(t.fromIp("203.0.113.8").get("/url").status, 200)
        // A part of the path
        let path = app(HandlerAttributes(rateLimits: [RateLimitSpec(max: 1, by: "who")]))
        XCTAssertEqual([path.get("/url/ann").status, path.get("/url/bob").status, path.get("/url/ANN").status], [200, 200, 429])
    }

    // MARK: Other sites

    func testWhatOtherSitesMayRead() throws {
        XCTAssertThrowsError(try Cors(allowCredentials: true)) { XCTAssertTrue($0.localizedDescription.contains("wildcard '*'")) }
        let page = "Access-Control-Allow-"
        func headers(_ cors: Cors, _ method: String, _ origin: String?) throws -> (Int, [String: String]) {
            let res = try cors.handle(Request(method: method, uri: "/", headers: origin.map { ["Origin": $0] } ?? [:])) { _ in Response.text("x", headers: [("Vary", "X-Lyn-Navigate")]) }
            return (res.status, Dictionary(uniqueKeysWithValues: res.headers.filter { $0.0.hasPrefix("Access-") || $0.0 == "Vary" }.map { ($0.0, $0.1) }))
        }
        let all = try Cors(), some = try Cors(allowedOrigins: ["https://a.example"], allowedMethods: ["GET"], allowedHeaders: ["X-A"], allowCredentials: true, maxAge: 5)
        var (status, sent) = try headers(all, "GET", "https://b.example")
        XCTAssertEqual(status, 200); XCTAssertEqual(sent, [page + "Origin": "*", "Vary": "X-Lyn-Navigate"])
        XCTAssertEqual(try headers(all, "GET", nil).1, ["Vary": "X-Lyn-Navigate"])
        (status, sent) = try headers(all, "OPTIONS", "https://b.example")
        XCTAssertEqual(status, 204); XCTAssertEqual(sent[page + "Origin"], "*"); XCTAssertEqual(sent["Access-Control-Max-Age"], "600"); XCTAssertNil(sent["Vary"])
        // A list: the site itself, and caches keep an answer for each
        XCTAssertEqual(try headers(some, "GET", "https://A.example").1, [page + "Origin": "https://A.example", page + "Credentials": "true", "Vary": "X-Lyn-Navigate, Origin"])
        for origin in ["https://b.example", "https://a.example.evil.example", "null", nil] { XCTAssertEqual(try headers(some, "GET", origin).1, ["Vary": "X-Lyn-Navigate, Origin"], origin ?? "none") }
        (status, sent) = try headers(some, "OPTIONS", "https://a.example")
        XCTAssertEqual(status, 204); XCTAssertEqual(sent, [page + "Origin": "https://a.example", page + "Methods": "GET", page + "Headers": "X-A", page + "Credentials": "true", "Access-Control-Max-Age": "5", "Vary": "Origin"])
        (status, sent) = try headers(some, "OPTIONS", "https://b.example")
        XCTAssertEqual(status, 204); XCTAssertEqual(sent, ["Vary": "Origin"])
    }

    func testTheHeadersThatAnAppSetsItself() {
        let own = SecurityHeaders(["x-frame-options": "DENY", "Referrer-Policy": "", "X-Own": "1", "X-None": "", "Strict-Transport-Security": "max-age=1"])
        func sent(_ response: Response) -> [String: String] { Dictionary(uniqueKeysWithValues: own.apply(to: response, request: Request(scheme: "https")).headers.map { ($0.0, $0.1) }) }
        let plain = sent(.text("x"))
        XCTAssertEqual([plain["X-Frame-Options"], plain["Referrer-Policy"], plain["X-Own"], plain["X-None"], plain["Strict-Transport-Security"], plain["X-Content-Type-Options"]], ["DENY", nil, "1", nil, "max-age=1", "nosniff"])
        // HTTPS only is for sites that have it, unless the app wants something else
        for (headers, https, http) in [(SecurityHeaders(), "max-age=31536000", nil), (SecurityHeaders(hstsMaxAge: 5), "max-age=5", nil), (SecurityHeaders(hstsMaxAge: nil), nil, nil), (SecurityHeaders(["strict-transport-security": ""]), nil, nil)] as [(SecurityHeaders, String?, String?)] {
            XCTAssertEqual(["https", "http"].map { headers.apply(to: .text("x"), request: Request(scheme: $0)).header("Strict-Transport-Security") }, [https, http])
        }
        // What a response says itself stays
        let set = sent(.text("x", headers: [("X-Frame-Options", "SAMEORIGIN"), ("X-Own", "2"), ("Strict-Transport-Security", "max-age=2")]))
        XCTAssertEqual([set["X-Frame-Options"], set["X-Own"], set["Strict-Transport-Security"]], ["SAMEORIGIN", "2", "max-age=2"])
    }

    // MARK: Services

    private let key = String(repeating: "s", count: 32), body = Data("{\"fn\":\"charge\"}".utf8)

    private func refusal(_ token: String, _ target: String = "billing") -> String {
        do { _ = try ServiceAuth.check(token: token, rawBody: body, targetService: target); return "" } catch let e as RpcError { return "\(e.status) \(e.message)" } catch { return "\(error)" }
    }

    func testWhichServiceCallsAreRefused() throws {
        ServiceAuth.configure(secret: key)
        let now = Int64(Date().timeIntervalSince1970)
        func token(_ change: [String: LynValue?] = [:]) -> String {
            var claims: [String: LynValue] = ["typ": .string(Auth.tokenService), "aud": "billing", "svc": "gateway", "bh": .string(LynCrypto.sha256Hex(body)), "jti": .string(LynCrypto.randomHex(16)), "exp": .int(now + 60)]
            for (k, v) in change { claims[k] = v }
            let text = LynCrypto.base64URLEncode(LynValue.object(OrderedMap(claims)).toJSONData())
            return text + "." + LynCrypto.hmacSHA256Base64URL(text, key: key)
        }
        for (change, message) in [
            ([:], ""), (["exp": .int(now - 20)], ""), // (clocks differ a little)
            (["exp": .int(now - 40)], "401 Service token expired"), (["exp": nil], "401 Service token expired"),
            (["typ": .string(Auth.tokenAccess)], "401 Invalid service token type"), (["typ": nil], "401 Invalid service token type"),
            (["aud": "mail"], "401 Service token audience mismatch"), (["aud": nil], "401 Service token audience mismatch"),
            (["bh": "0"], "401 Service token body hash mismatch"), (["bh": nil], "401 Service token body hash mismatch"),
            (["jti": nil], "401 Missing service token claims"), (["svc": ""], "401 Missing service token claims")
        ] as [([String: LynValue?], String)] { XCTAssertEqual(refusal(token(change)), message, "\(change)") }
        let good = token(), parts = good.split(separator: ".").map(String.init)
        for bad in ["", "x", "a.b.c", parts[0] + ".x", parts[0] + "." + LynCrypto.hmacSHA256Base64URL(parts[0], key: "another key")] { XCTAssertTrue(refusal(bad).hasPrefix("401 "), bad) }
        // Once only, unless the app keeps the used ones itself or wants none kept
        XCTAssertEqual([refusal(good), refusal(good)], ["", "401 Service token replay detected"])
        let used = Locked<[String: Double]>([:])
        ServiceAuth.preventReplay { id, until in used.withLock { if $0[id] != nil { return false }; $0[id] = until; return true } }
        let other = token(["jti": "one", "exp": .int(now + 60)])
        XCTAssertEqual([refusal(other), refusal(other)], ["", "401 Service token replay detected"]); XCTAssertEqual(used.current, ["one": Double(now + 90)])
        ServiceAuth.allowReplay()
        XCTAssertEqual([refusal(other), refusal(other)], ["", ""])
        // Only services on the list, and none without a key
        ServiceAuth.configure(allowedServices: ["shop"])
        XCTAssertEqual(refusal(token()), "403 Service 'gateway' is not permitted to call 'billing'"); XCTAssertEqual(refusal(token(["svc": "shop"])), "")
        ServiceAuth.reset()
        XCTAssertEqual(refusal(token()), "500 Service authentication secret not configured")
    }

    func testServicesWithAKeyPairEach() throws {
        let gateway = ServiceAuth.generateKeypair(), other = ServiceAuth.generateKeypair()
        func token(_ key: String, _ caller: String = "gateway") throws -> String {
            ServiceAuth.configure(ed25519SigningKey: key)
            return try ServiceAuth.sign(callerService: caller, targetService: "billing", rawBody: body)
        }
        Env.set("LYN_SERVICE_PUBLIC_KEYS", " gateway : \(other.publicKeyBase64) , gateway:\(gateway.publicKeyBase64), nonsense ")
        XCTAssertEqual(refusal(try token(gateway.privateKeyBase64)), ""); XCTAssertEqual(refusal(try token(other.privateKeyBase64)), "", "the old key and the new one, while they change")
        XCTAssertEqual(refusal(try token(gateway.privateKeyBase64, "shop")), "401 No trusted Ed25519 public key for caller 'shop'")
        XCTAssertEqual(refusal(try token(ServiceAuth.generateKeypair().privateKeyBase64)), "401 Invalid Ed25519 service signature")
        XCTAssertEqual(refusal("ed25519.x"), "401 Malformed Ed25519 service token"); XCTAssertEqual(refusal("ed25519.x.y"), "401 Invalid Ed25519 service token")
        // A token of the shared key isn't enough where there are key pairs
        ServiceAuth.reset(); ServiceAuth.configure(secret: key)
        XCTAssertEqual(refusal(try ServiceAuth.sign(callerService: "gateway", targetService: "billing", rawBody: body)), "401 HMAC service tokens are rejected when Ed25519 public keys are configured")
    }

    func testUsedTokensAreForgottenWhenTheyAreOver() throws {
        ServiceAuth.configure(secret: key)
        let dir = FilePermissions.temporary("lyn-service-jti")
        try FilePermissions.ensurePrivateDirectory(dir)
        let old = "\(dir)/test-old-\(LynCrypto.randomHex(6))", valid = "\(dir)/test-valid-\(LynCrypto.randomHex(6))"
        defer { unlink(valid) }
        let now = Int(Date().timeIntervalSince1970)
        try "\(now - 5)".write(toFile: old, atomically: false, encoding: .utf8); try "\(now + 60)".write(toFile: valid, atomically: false, encoding: .utf8)
        let token = try ServiceAuth.sign(callerService: "gateway", targetService: "billing", rawBody: body)
        XCTAssertEqual(refusal(token), "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old)); XCTAssertTrue(FileManager.default.fileExists(atPath: valid))
        XCTAssertEqual(refusal(token), "401 Service token replay detected")
    }

    func testACallToAService() throws {
        ServiceAuth.configure(secret: key)
        let seen = Locked<[(url: String, headers: [String: String], body: String)]>([]), answers = Locked<[Result<Outbound.HTTPResult, Error>]>([])
        Outbound.mock { _, url, headers, body in
            seen.withLock { $0.append((url, headers, String(decoding: body ?? Data(), as: UTF8.self))) }
            return try answers.withLock { $0.isEmpty ? .success(.init(body: Data("{\"ok\":true,\"result\":7}".utf8))) : $0.removeFirst() }.get()
        }
        func answer(_ status: Int, _ text: String) -> Result<Outbound.HTTPResult, Error> { .success(.init(status: status, body: Data(text.utf8))) }
        Mesh.register(name: "billing", urls: ["http://a.test/rpc", "http://b.test/rpc"], prefixes: ["bill_"])
        ServerRegistry.register(ServerRegistry.Entry(name: "charge", attributes: HandlerAttributes(service: "billing")) { _, _ in XCTFail("runs there, not here"); return .null })
        let tester = AppTester(LynApp()).fromIp("203.0.113.7").actingAs(["id": "1", "password": "secret"])
        func call(_ fn: String = "charge") throws -> String {
            let res = tester.rpc(fn, args: [5]), said = try res.json()
            return "\(res.status) \((said["result"] ?? said["error"] ?? .null).coercedString)\(said["data"].map { " " + $0.toJSONString() } ?? "")"
        }
        // Each in turn, with a token of its own that says for whom
        XCTAssertEqual([try call(), try call(), try call("bill_all")], ["200 7", "200 7", "200 7"])
        XCTAssertEqual(seen.current.map(\.url), ["http://a.test/rpc", "http://b.test/rpc", "http://a.test/rpc"])
        let first = seen.current[0]
        XCTAssertEqual(first.body, "{\"fn\":\"charge\",\"args\":[5]}"); XCTAssertEqual([first.headers["X-Lyn-Hop"], first.headers["X-Lyn-Service"], first.headers["X-Lyn-Rpc"]], ["1", "app", "1"])
        let who = try ServiceAuth.check(token: String(first.headers["Authorization"]!.dropFirst(7)), rawBody: Data(first.body.utf8), targetService: "billing")
        XCTAssertEqual(who.user, ["id": "1"], "without the password"); XCTAssertEqual(who.clientIp, "203.0.113.7")
        // One that is down: the other answers
        seen.current = []; answers.current = [answer(503, "down")]
        XCTAssertEqual(try call(), "200 7"); XCTAssertEqual(seen.current.map(\.url), ["http://b.test/rpc", "http://a.test/rpc"]); XCTAssertNotEqual(seen.current[0].headers["Authorization"], seen.current[1].headers["Authorization"])
        answers.current = [.failure(LynFrameworkError("no route to 10.0.0.7"))]
        XCTAssertEqual(try call(), "200 7")
        // What it refuses is the caller's error, and isn't asked again
        seen.current = []; answers.current = [answer(422, "{\"ok\":false,\"error\":\"No card\",\"data\":{\"field\":\"card\"}}")]
        XCTAssertEqual(try call(), "422 No card {\"field\":\"card\"}"); XCTAssertEqual(seen.current.count, 1)
        // What isn't an answer is the service's mistake
        for (status, text, said) in [(503, "<h1>Bad gateway</h1>", "503"), (404, "", "404"), (200, "<p>hello</p>", "502"), (302, "", "502"), (200, "{\"ok\":false}", "502"), (200, "[]", "502")] {
            answers.current = [answer(status, text), answer(status, text)]
            XCTAssertEqual(try call(), "\(said) Service 'billing' call to charge() failed (HTTP \(status))"); answers.current = []
        }
        // None answers: only the developer reads why
        for (env, peer, said) in [("development", "127.0.0.1", "no route to 10.0.0.7"), ("development", "192.0.2.7", "Remote service 'billing' unavailable"), ("production", "127.0.0.1", "Remote service 'billing' unavailable")] {
            Env.set("LYN_ENV", env); ServerRegistry.configure(debug: true)
            answers.current = Array(repeating: .failure(LynFrameworkError("no route to 10.0.0.7")), count: 2)
            tester.fromIp(peer)
            XCTAssertEqual(try call(), "502 \(said)", "\(env) \(peer)")
        }
    }

    func testServicesFromTheEnvironment() throws {
        for (text, services) in [
            ("billing=http://a.test/rpc, http://b.test/rpc; mail = http://c.test/rpc ;broken;=x", ["billing: http://a.test/rpc http://b.test/rpc", "mail: http://c.test/rpc"]),
            (" {\"billing\": [\"http://a.test/rpc\"], \"mail\": \"http://c.test/rpc\", \"none\": [], \"odd\": 1}", ["billing: http://a.test/rpc", "mail: http://c.test/rpc"]),
            ("", [])
        ] {
            Mesh.reset(); Env.set("LYN_SPLIT_SERVICES", text); Env.set("LYN_SERVICE", "billing")
            XCTAssertEqual(Mesh.services().map { "\($0.name): \($0.urls.joined(separator: " "))" }, services); XCTAssertEqual(Mesh.isSplit(), !services.isEmpty)
            XCTAssertEqual(Mesh.selfName(), "billing"); XCTAssertTrue(Mesh.isIsolatedService())
        }
        XCTAssertThrowsError(try Mesh.call(service: "mail", fn: "send", args: [], request: Request())) { XCTAssertEqual(($0 as? RpcError)?.message, "Service 'mail' has no configured replica URLs") }
    }

    // MARK: Signing in elsewhere

    func testASignInThatIsRefused() throws {
        let secret = String(repeating: "o", count: 32)
        OAuth.setStateSecret(secret)
        OAuth.configureGitHub(clientId: "id", clientSecret: "s", redirectUri: "https://app.test/cb"); OAuth.configureGoogle(clientId: "id", clientSecret: "s", redirectUri: "https://app.test/cb")
        let asked = Locked(0), answers = Locked<[(Int, String)]>([])
        Outbound.mock { _, _, _, _ in asked.withLock { $0 += 1 }; let (s, b) = answers.withLock { $0.removeFirst() }; return .init(status: s, body: Data(b.utf8)) }
        let start = try OAuth.authorize(provider: "github")
        func back(_ query: String, _ cookie: String? = nil, _ provider: String = "github") -> String {
            do { return try OAuth.handleCallback(provider: provider, request: Request(uri: "/cb?" + query, headers: ["Cookie": "\(OAuth.stateCookieName)=\(cookie ?? start.stateCookie.value)"])).id } catch let e as RpcError { return "\(e.status) \(e.message)" } catch { return "\(error)" }
        }
        func signed(_ change: [String: LynValue?], _ key: String = String(repeating: "o", count: 32)) -> String {
            var claims: [String: LynValue] = ["typ": .string(OAuth.stateType), "p": "github", "s": .string(start.state), "v": "v", "exp": .int(Int64(Date().timeIntervalSince1970) + 60)]
            for (k, v) in change { claims[k] = v }
            let text = LynCrypto.base64URLEncode(LynValue.object(OrderedMap(claims)).toJSONData())
            return text + "." + LynCrypto.hmacSHA256Base64URL(text, key: key)
        }
        let good = "code=c&state=\(start.state)"
        for (query, cookie, provider, said) in [
            ("state=\(start.state)", nil, "github", "400 Missing OAuth code or state parameter"), ("code=c", nil, "github", "400 Missing OAuth code or state parameter"),
            (good, "", "github", "403 Missing OAuth state cookie"), (good, "x", "github", "403 Malformed OAuth state"), (good, "a.b", "github", "403 Invalid OAuth state signature"),
            (good, signed([:], "another key"), "github", "403 Invalid OAuth state signature"), (good, signed(["typ": "access"]), "github", "403 Invalid OAuth state token type"),
            (good, signed(["exp": 1]), "github", "403 OAuth state expired"), (good, signed(["exp": nil]), "github", "403 OAuth state expired"),
            (good, nil, "google", "403 OAuth provider mismatch"), ("code=c&state=another", nil, "github", "403 OAuth state mismatch"), (good, signed(["s": nil]), "github", "403 OAuth state mismatch"),
            (good, nil, "none", "400 Unknown OAuth provider 'none'")
        ] as [(String, String?, String, String)] { XCTAssertEqual(back(query, cookie, provider), said) }
        XCTAssertEqual(asked.current, 0, "nobody is asked before the state is right")
        for (all, said) in [
            ([(400, "{\"error\":\"bad code\"}")], "401 OAuth token exchange failed"), ([(200, "{}")], "401 OAuth token exchange failed"), ([(200, "access_token=t")], "401 OAuth token exchange failed"),
            ([(200, "{\"access_token\":\"t\"}"), (500, "")], "401 Failed to fetch OAuth user profile"), ([(200, "{\"access_token\":\"t\"}"), (200, "[]")], "401 Failed to fetch OAuth user profile"),
            ([(200, "{\"access_token\":\"t\"}"), (200, "{\"id\":7}"), (500, "")], "7")
        ] as [([(Int, String)], String)] { answers.current = all; XCTAssertEqual(back(good), said); XCTAssertTrue(answers.current.isEmpty) }
        XCTAssertThrowsError(try OAuth.authorize(provider: "none"))
        OAuth.setStateSecret("short"); Env.set("LYN_ENV", "production")
        XCTAssertThrowsError(try OAuth.authorize(provider: "github")) { XCTAssertTrue($0.localizedDescription.contains("at least 32 bytes")) }
        OAuth.setStateSecret(nil)
        XCTAssertThrowsError(try OAuth.authorize(provider: "github")) { XCTAssertTrue($0.localizedDescription.contains("is required in production")) }
    }

    /// An address is the user's only when the provider says that it checked it.
    func testWhichEmailAddressesAreVerified() throws {
        OAuth.setStateSecret(String(repeating: "o", count: 32))
        OAuth.configureGitHub(clientId: "id", clientSecret: "s", redirectUri: "https://app.test/cb"); OAuth.configureGoogle(clientId: "id", clientSecret: "s", redirectUri: "https://app.test/cb")
        OAuth.configureDiscord(clientId: "id", clientSecret: "s", redirectUri: "https://app.test/cb"); OAuth.configureMicrosoft(clientId: "id", clientSecret: "s", redirectUri: "http://app.test/cb", tenant: "org")
        OAuth.registerProvider(OAuthProviderConfig(name: "Own", clientId: "id", clientSecret: "a&b", redirectUri: "https://app.test/cb", authorizeUrl: "https://own.test/a", tokenUrl: "https://own.test/t", userUrl: "https://own.test/u", scopes: ["a", "b"], extraParams: ["x": "1"], usePkce: false))
        let mail = "ann@x.example"
        for (provider, profile, emails, id, name, verified, other) in [
            ("github", "{\"id\":7,\"login\":\"ann\",\"email\":\"\(mail)\"}", "[{\"email\":\"\(mail)\",\"verified\":false,\"primary\":true}]", "7", "ann", nil, mail),
            ("github", "{\"id\":7,\"name\":\"Ann\"}", "[{\"email\":\"b@x.example\",\"verified\":true},{\"email\":\"\(mail)\",\"verified\":true,\"primary\":true}]", "7", "Ann", mail, nil),
            ("google", "{\"sub\":\"g1\",\"email\":\"\(mail)\",\"email_verified\":true}", "", "g1", nil, mail, nil), ("google", "{\"sub\":\"g1\",\"email\":\"\(mail)\",\"email_verified\":\"true\"}", "", "g1", nil, mail, nil),
            ("google", "{\"sub\":\"g1\",\"email\":\"\(mail)\"}", "", "g1", nil, nil, mail),
            ("discord", "{\"id\":\"9\",\"username\":\"ann\",\"email\":\"\(mail)\",\"verified\":true}", "", "9", "ann", mail, nil), ("discord", "{\"id\":\"9\",\"email\":\"\(mail)\",\"verified\":false}", "", "9", nil, nil, mail),
            ("microsoft", "{\"id\":\"m\",\"displayName\":\"Ann\",\"mail\":\"\(mail)\",\"email_verified\":true}", "", "m", "Ann", nil, mail), ("microsoft", "{\"id\":\"m\",\"userPrincipalName\":\"\(mail)\"}", "", "m", nil, nil, mail),
            ("own", "{\"sub\":\"o\",\"email\":\"\(mail)\",\"email_verified\":true}", "", "o", nil, mail, nil), ("own", "{\"sub\":\"o\",\"email\":\"\(mail)\",\"email_verified\":1}", "", "o", nil, nil, mail)
        ] as [(String, String, String, String, String?, String?, String?)] {
            let sent = Locked("")
            Outbound.mock { method, url, headers, body in
                if method == "POST" { sent.current = String(decoding: body ?? Data(), as: UTF8.self); return .init(body: Data("{\"access_token\":\"t\"}".utf8)) }
                XCTAssertEqual(headers["Authorization"], "Bearer t")
                return .init(body: Data((url.hasSuffix("/user/emails") ? emails : profile).utf8))
            }
            let start = try OAuth.authorize(provider: provider)
            XCTAssertEqual(start.stateCookie.secure, provider != "microsoft", "over HTTPS"); XCTAssertTrue(start.stateCookie.httpOnly)
            let user = try OAuth.handleCallback(provider: provider, request: Request(uri: "/cb?code=c%26&state=\(start.state)", headers: ["Cookie": "\(OAuth.stateCookieName)=\(start.stateCookie.value)"]))
            XCTAssertEqual([user.provider, user.id, user.name, user.email, user.unverifiedEmail, user.accessToken], [provider, id, name, verified, other, "t"], profile)
            XCTAssertTrue(sent.current.contains("&code=c%26&"), sent.current); XCTAssertEqual(sent.current.contains("&code_verifier="), provider != "own"); XCTAssertEqual(start.url.contains("code_challenge="), provider != "own")
            if provider == "own" { XCTAssertTrue(sent.current.contains("client_secret=a%26b&")); XCTAssertTrue(start.url.hasPrefix("https://own.test/a?client_id=id&")); XCTAssertTrue(start.url.hasSuffix("&x=1")) }
            if provider == "microsoft" { XCTAssertTrue(start.url.hasPrefix("https://login.microsoftonline.com/org/")) }
        }
        XCTAssertEqual(OAuth.clearStateCookie().maxAge, 0)
    }

    // MARK: Uploads

    func testWhatAFileIsAndWhetherItMayCome() throws {
        func bytes(_ start: [UInt8], _ more: String = "") -> Data { Data(start) + Data(more.utf8) + Data(repeating: 0, count: 12) }
        for (data, name, type, ending) in [
            (bytes([0xFF, 0xD8, 0xFF]), "a.exe", "image/jpeg", "jpg"), (bytes([], "GIF89a"), "a", "image/gif", "gif"), (bytes([], "RIFF1234WEBP"), "a", "image/webp", "webp"), (bytes([], "BM"), "a", "image/bmp", "bmp"),
            (bytes([], "%PDF-1.7"), "a", "application/pdf", "pdf"), (bytes([0x50, 0x4B, 0x03, 0x04]), "a.docx", "application/zip", "zip"), (bytes([0x1F, 0x8B]), "a", "application/gzip", "gz"),
            (bytes([0, 0, 0, 24], "ftypmp42"), "a", "video/mp4", "mp4"), (bytes([], "ID3"), "a", "audio/mpeg", "mp3"), (bytes([0xFF, 0xFB]), "a", "audio/mpeg", "mp3"),
            (Data("<?xml version=\"1.0\"?><svg/>".utf8), "a.png", "image/svg+xml", "bin"), (Data("<!DOCTYPE html>".utf8), "a.txt", "text/html", "bin"), (Data(" <script>".utf8), "a.png", "text/html", "bin"),
            (Data("{\"a\":1}".utf8), "a", "application/json", "json"), (Data("{a".utf8), "a", "text/plain", "txt"), (Data("a,b".utf8), "a.CSV", "text/csv", "csv"), (Data("a".utf8), "a.php", "text/plain", "txt"),
            (Data([0, 1, 2]), "a.png", "application/octet-stream", "bin"), (Data(), "a", "text/plain", "txt")
        ] {
            let file = UploadedFile(originalName: name, clientMime: "image/png", data: data)
            XCTAssertEqual([file.sniffedMime, file.safeExtension()], [type, ending], name); XCTAssertTrue(file.safeStoredName(prefix: "/a/").range(of: "^a/[0-9a-f]{24}\\.\(ending)$", options: .regularExpression) != nil)
        }
        for (raw, safe) in [("C:\\fakepath\\a.png", "a.png"), ("a\u{0}\n\u{7f}.png", "a.png"), (" .. .env", "env"), ("../..", "upload.bin"), ("", "upload.bin"), ("é.png", "é.png")] { XCTAssertEqual(UploadedFile.safeName(raw), safe) }
        let long = UploadedFile.safeName(String(repeating: "é", count: 150))
        XCTAssertEqual(long, String(repeating: "é", count: 100), "200 bytes, and no half letter")

        let gif = UploadedFile(originalName: "a.gif", data: bytes([], "GIF89a"))
        for (max, types, endings, problem) in [
            (100, ["image/*"], [".GIF", "png"], nil), (100, ["Image/GIF"], [], nil), (100, [], [], nil), (10, [], [], "File exceeds maximum allowed size of 10 bytes."), (100, ["image/png", "video/*"], [], "File type 'image/gif' is not allowed."),
            (100, [], ["png"], "File extension '.gif' is not allowed.")
        ] as [(Int, [String], [String], String?)] {
            do { try gif.validate(maxBytes: max, allowedMimes: types, allowedExtensions: endings, field: "photo"); XCTAssertNil(problem) } catch let e as RpcError {
                XCTAssertEqual(e.message, problem); XCTAssertEqual(e.status, 422); XCTAssertEqual(e.data?["errors"]?["photo"]?.arrayValue?.first?.stringValue, problem)
            }
        }
    }

    // MARK: Settings

    func testHowEnvIsRead() throws {
        let text = "\u{FEFF}# a comment\r\nPLAIN = a b  # said\r\nexport EXPORTED=1\nHASH=a#b\nEMPTY=\nQUOTED=\"a # b\\n\\t\\\"\\\\ c\" # said\nSINGLE='a ${PLAIN} \\n' x\n"
            + "MANY=\"one\ntwo\"\nJOINED=${PLAIN}/${NONE:-x:-y}/${NONE}\nSELF=${SELF}\nOPEN=${PLAIN\nno line\n=x\nLAST=\"open\nend"
        setenv("T_STARTED", "with", 1); setenv("T_NOTHING", "", 1); defer { unsetenv("T_STARTED"); unsetenv("T_NOTHING") }
        // One that stands further down, one that the program was started with, and one that names itself
        XCTAssertEqual(Env.parse("URL=http://localhost:${PORT}\nPORT=\"${BASE}80\"\nBASE=80\nT_STARTED=file\nHOW=${T_STARTED}\nT_NOTHING=file\nNONE=${T_NOTHING:-none}\nTEXT='${BASE}'\nSAME=${TEXT}\nA=${B:-b}\nB=${A:-a}\nBASE=81"), [
            "URL": "http://localhost:8180", "PORT": "8180", "BASE": "81", "T_STARTED": "file", "HOW": "with", "T_NOTHING": "file", "NONE": "none", "TEXT": "${BASE}", "SAME": "${BASE}", "A": "a", "B": "b"
        ])
        XCTAssertEqual(Env.parse(text), [
            "PLAIN": "a b", "EXPORTED": "1", "HASH": "a#b", "EMPTY": "", "QUOTED": "a # b\n\t\"\\ c", "SINGLE": "a ${PLAIN} \\n", "MANY": "one\ntwo",
            "JOINED": "a b/x:-y/", "SELF": "", "OPEN": "${PLAIN", "LAST": "open\nend"
        ])
        for (text, bool, int) in [("1", true, 1), (" On ", true, 5), ("yes", true, 5), ("false", false, 5), ("0", false, 0), ("off", false, 5), ("maybe", true, 5), ("", true, 5), (" 12 ", true, 12)] {
            Env.set("T_VALUE", text)
            XCTAssertEqual(Env.bool("T_VALUE", default: true), bool, text); XCTAssertEqual(Env.int("T_VALUE", default: 5), int, text)
        }
        XCTAssertEqual(env("T_NONE", "x"), "x"); XCTAssertFalse(Env.bool("T_NONE")); XCTAssertEqual(Env.int("T_NONE"), 0)
        let dir = try folder([".env": "T_FILE=one\n"])
        XCTAssertEqual(Env.load(dir + "/none"), [:]); Env.load(dir + "/.env"); try "T_FILE=two\n".write(toFile: dir + "/.env", atomically: true, encoding: .utf8)
        Env.load(dir + "/.env"); XCTAssertEqual(Env.get("T_FILE"), "one"); Env.load(dir + "/.env", overrideExisting: true); XCTAssertEqual(Env.get("T_FILE"), "two")
    }

    func testTheAppsOwnSettings() {
        Config.load(["shop": ["name": "Tea"], "debug": true]); Config.set("shop.hours.open", 9); Config.set("debug.level", 2); Config.set("", 1); Config.merge(["new": 1])
        XCTAssertEqual(config("shop.name"), "Tea"); XCTAssertEqual(config("shop.hours"), ["open": 9]); XCTAssertEqual(config("debug"), ["level": 2]); XCTAssertEqual(config("new"), 1)
        XCTAssertEqual(config("shop.name.more", "none"), "none"); XCTAssertEqual(config("", "none"), "none")
        XCTAssertTrue(Config.has("shop.hours.open")); for path in ["shop.hours.close", "none", ""] { XCTAssertFalse(Config.has(path), path) }
    }
}
