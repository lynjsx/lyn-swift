import XCTest
import Foundation
@testable import LynSwift

final class SecurityHardeningTests: LynTestCase {
    override func setUp() {
        super.setUp()
        Env.reset()
        Session.reset()
        Auth.reset()
        OAuth.reset()
        RateLimiter.reset()
        Permissions.reset()
        Live.reset()
        Mesh.reset()
        ServiceAuth.reset()
        Request.resetTrustedProxies()
        ServerRegistry.reset()
        ComponentRegistry.reset()
        Outbound.mock(nil)
    }

    func testH01StudioAndHmrSecurityGates() throws {
        let routes = RouteTable()
        let app = LynApp(routes: routes)
        _ = try app.enableStudio()
        _ = app.use(try Cors(allowedOrigins: ["*"])) // Studio MUST NOT be covered by app CORS!

        let tester = AppTester(app)
        // Loopback + localhost succeeds
        try tester.get("/_lyn/studio/api/overview").assertOk()
        // Non-loopback peer refused
        try tester.fromIp("203.0.113.5").get("/_lyn/studio/api/overview").assertForbidden()
        // DNS rebinding Host refused
        try tester.fromIp("127.0.0.1").get("/_lyn/studio/api/overview", headers: ["Host": "evil.attacker.com"]).assertForbidden()
        // Cross-site Sec-Fetch-Site refused even on reads
        try tester.get("/_lyn/studio/api/overview", headers: ["Sec-Fetch-Site": "cross-site"]).assertForbidden()
        // Foreign Origin refused & no CORS wildcard header leaked
        let crossOrigin = tester.get("/_lyn/studio/api/overview", headers: ["Origin": "https://evil.example"])
        try crossOrigin.assertForbidden()
        XCTAssertNil(crossOrigin.header("Access-Control-Allow-Origin"))
        // Mutation without X-Lyn-Studio header refused
        try tester.post("/_lyn/studio/api/profiler/clear").assertForbidden()

        // Production refuses Studio, hot(), and unguarded Admin
        Env.set("LYN_ENV", "production")
        XCTAssertTrue(Env.isProduction())
        XCTAssertThrowsError(try LynApp(routes: routes).enableStudio())
        XCTAssertThrowsError(try LynApp(routes: routes).enableAdmin())
    }

    func testH02H03ProductionDetectionAndSecretLength() throws {
        Env.set("LYN_ENV", "prod")
        XCTAssertTrue(Env.isProduction())
        ServerRegistry.configure(debug: true)
        ComponentRegistry.configure(debug: true)
        XCTAssertFalse(ServerRegistry.isDebug())
        XCTAssertFalse(ComponentRegistry.isDebug())

        // Short secret refused in production
        XCTAssertThrowsError(try Env.checkSecret("too-short", what: "APP_KEY"))
        let goodSecret = String(repeating: "a", count: 32)
        XCTAssertEqual(try Env.checkSecret(goodSecret, what: "APP_KEY"), goodSecret)
    }

    func testH05DefaultSecurityHeadersAndHttpsOnlyHsts() throws {
        let routes = RouteTable()
        routes.addEndpoint(EndpointRoute(method: "GET", pattern: "/ping", name: "ping") { _, _ in
            Response.json(["ok": .bool(true)])
        })
        let app = LynApp(routes: routes)
        let httpRes = app.handle(Request(method: "GET", uri: "/ping", scheme: "http"))
        XCTAssertEqual(httpRes.header("X-Content-Type-Options"), "nosniff")
        XCTAssertEqual(httpRes.header("X-Frame-Options"), "SAMEORIGIN")
        XCTAssertEqual(httpRes.header("Cross-Origin-Opener-Policy"), "same-origin")
        XCTAssertNil(httpRes.header("Strict-Transport-Security"))
        XCTAssertNil(httpRes.header("X-Powered-By"))

        let httpsRes = app.handle(Request(method: "GET", uri: "/ping", scheme: "https"))
        XCTAssertEqual(httpsRes.header("Strict-Transport-Security"), "max-age=31536000")

        let noSec = LynApp(routes: routes).withoutSecurityHeaders()
        XCTAssertNil(noSec.handle(Request(method: "GET", uri: "/ping")).header("X-Frame-Options"))
    }

    func testH06JsonDepthAndMultipartPartCap() throws {
        // Depth 70 rejected (max 64)
        let deep = String(repeating: "[", count: 70) + "1" + String(repeating: "]", count: 70)
        XCTAssertThrowsError(try LynValue.parseJSON(deep))

        // Multipart > 1000 parts capped
        let boundary = "B123"
        var body = Data()
        for i in 0..<1050 {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"f\(i)\"\r\n\r\nv\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        let parsed = Request.parseMultipart(body: body, boundary: boundary)
        XCTAssertEqual(parsed.fields.count, Request.maxMultipartParts)
        XCTAssertGreaterThan(parsed.ignoredCount, 0)
    }

    func testH07RpcTransportChecksAndH24StrictTyping() throws {
        ServerRegistry.register("add", params: [RpcParamSpec("a", type: .int), RpcParamSpec("b", type: .int)]) { args in
            .int((args[0].int64Value ?? 0) + (args[1].int64Value ?? 0))
        }
        let app = LynApp()
        let tester = AppTester(app)

        // GET -> 405
        try tester.get("/_lyn/rpc").assertStatus(405)
        // Missing X-Lyn-Rpc -> 403
        try tester.postJson("/_lyn/rpc", .object(["fn": .string("add"), "args": .array([.int(1), .int(2)])])).assertForbidden()
        // Cross-site -> 403
        try tester.rpc("add", args: [.int(1), .int(2)], headers: ["Sec-Fetch-Site": "cross-site"]).assertForbidden()
        // Valid RPC -> 200
        let ok = tester.rpc("add", args: [.int(2), .int(3)])
        try ok.assertRpcOk()
        XCTAssertEqual(try ok.rpcResult(), .int(5))
        // Wrong type (string instead of int) -> 400 (H-24)
        try tester.rpc("add", args: [.string("2"), .int(3)]).assertStatus(400)
        // Unknown named arg -> 400
        let badNamed = tester.postJson("/_lyn/rpc", .object(["fn": .string("add"), "args": .object(["a": .int(1), "b": .int(2), "extra": .int(9)])]), headers: ["X-Lyn-Rpc": "1"])
        try badNamed.assertStatus(400)
        // Batch RPC
        let batch = tester.postJson("/_lyn/rpc", .object(["batch": .array([
            .object(["fn": .string("add"), "args": .array([.int(10), .int(5)])]),
            .object(["fn": .string("unknown"), "args": .array([])])
        ])]), headers: ["X-Lyn-Rpc": "1"])
        try batch.assertOk()
        try batch.assertJsonPath("results.0.result", .int(15))
        try batch.assertJsonPath("results.1.status", .int(404))
    }

    func testH08H09HeadersOpenRedirectsAndCanonicalPaths() throws {
        // H-08 header sanitization strips CR/LF/NUL
        var res = Response.text("ok")
        res.setHeader("X-Test", "good\r\nSet-Cookie: evil=1")
        XCTAssertEqual(res.header("X-Test"), "goodSet-Cookie: evil=1")

        // H-09 Page.redirect refuses cross-origin & protocol-relative & backslash tricks unless external: true
        Page.beginRequest(path: "/", host: "app.example.com")
        XCTAssertThrowsError(try Page.redirect("https://evil.example/phish"))
        XCTAssertThrowsError(try Page.redirect("//evil.example/phish"))
        XCTAssertThrowsError(try Page.redirect("/\\evil.example/phish"))
        XCTAssertThrowsError(try Page.redirect("javascript:alert(1)"))
        XCTAssertThrowsError(try Page.redirect("/ok\r\nInject: 1"))

        // Relative and explicit external redirects work (throwing PageRedirectSignal)
        do { try Page.redirect("/dashboard") } catch let sig as PageRedirectSignal {
            XCTAssertEqual(sig.url, "/dashboard")
        }
        do { try Page.redirect("https://stripe.com/checkout", external: true) } catch let sig as PageRedirectSignal {
            XCTAssertEqual(sig.url, "https://stripe.com/checkout")
        }

        // Canonical path never yields //host or /\host
        XCTAssertEqual(RouteTable.canonicalPath("//evil.com/path/"), "/evil.com/path")
        XCTAssertEqual(RouteTable.canonicalPath("/\\evil.com"), "/%5Cevil.com")
    }

    func testH10StaticFileTraversalDotfilesAndSymlinks() throws {
        let tmp = (TestFolders.all as NSString).appendingPathComponent("lyn-static-\(LynCrypto.randomHex(6))")
        let pub = (tmp as NSString).appendingPathComponent("public")
        let outside = (tmp as NSString).appendingPathComponent("secret.txt")
        try FileManager.default.createDirectory(atPath: (pub as NSString).appendingPathComponent(".well-known"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        try "body{}".write(toFile: (pub as NSString).appendingPathComponent("app.css"), atomically: true, encoding: .utf8)
        try "SECRET=1".write(toFile: (pub as NSString).appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try "acme-ok".write(toFile: (pub as NSString).appendingPathComponent(".well-known/acme"), atomically: true, encoding: .utf8)
        try "OUTSIDE".write(toFile: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: (pub as NSString).appendingPathComponent("escape.txt"), withDestinationPath: outside)

        XCTAssertEqual(HttpServer.serveStaticFile(path: "/app.css", publicDir: pub)?.status, 200)
        XCTAssertEqual(HttpServer.serveStaticFile(path: "/.well-known/acme", publicDir: pub)?.status, 200)
        XCTAssertNil(HttpServer.serveStaticFile(path: "/.env", publicDir: pub))
        XCTAssertNil(HttpServer.serveStaticFile(path: "/%2e%2e/secret.txt", publicDir: pub))
        XCTAssertNil(HttpServer.serveStaticFile(path: "/escape.txt", publicDir: pub))
    }

    func testH11H12H14H15H16H17AuthSessionRateLimitTokensAndOAuth() throws {
        // H-12 trusted proxy right-to-left XFF
        let reqUntrusted = Request(headers: ["X-Forwarded-For": "1.2.3.4"], remoteAddr: "198.51.100.10")
        XCTAssertEqual(reqUntrusted.clientIp(), "198.51.100.10")
        Request.trustProxies(["10.0.0.0/8"])
        let reqTrusted = Request(headers: ["X-Forwarded-For": "203.0.113.9, 10.1.2.3"], remoteAddr: "10.0.0.1")
        XCTAssertEqual(reqTrusted.clientIp(), "203.0.113.9")

        // H-11 session rotation & invalidation
        let sid1 = Session.start(from: Request())
        let csrf1 = Session.csrfToken()
        let sid2 = Session.regenerate()
        XCTAssertNotEqual(sid1, sid2)
        XCTAssertNotEqual(csrf1, Session.csrfToken())
        XCTAssertFalse(Session.sessionExists(sid1))
        Session.invalidate()
        XCTAssertFalse(Session.sessionExists(sid2))

        // H-15 PBKDF2-HMAC-SHA256 >= 600k + constant time + rehash check
        let hash = LynCrypto.hashPassword("super-secret-pass", iterations: 100_000)
        XCTAssertTrue(LynCrypto.verifyPassword("super-secret-pass", against: hash))
        XCTAssertFalse(LynCrypto.verifyPassword("wrong-pass", against: hash))
        XCTAssertTrue(LynCrypto.passwordNeedsRehash(hash))

        // H-17 token purpose isolation & revocation
        let secret = String(repeating: "k", count: 32)
        let accessTok = try Auth.issueToken(payload: ["sub": .string("u1"), "p": .string("github"), "s": .string("abc")], ttlSeconds: 300, type: Auth.tokenAccess, secret: secret)
        let verified = try Auth.verifyToken(accessTok, expectedType: Auth.tokenAccess, secret: secret)
        XCTAssertEqual(verified["sub"]?.stringValue, "u1")
        // Wrong purpose refused
        XCTAssertThrowsError(try Auth.verifyToken(accessTok, expectedType: "password-reset", secret: secret))
        // Cannot substitute Auth access token as OAuth state cookie!
        XCTAssertThrowsError(try OAuth.verifyStateCookie(accessTok, provider: "github", incomingState: "abc", secret: secret))
        // Revocation works
        Auth.revokeToken(jti: verified["jti"]!.stringValue!)
        XCTAssertThrowsError(try Auth.verifyToken(accessTok, expectedType: Auth.tokenAccess, secret: secret))

        // H-14 RateLimiter enforces limit and bounds memory
        for _ in 0..<3 { XCTAssertTrue(RateLimiter.attempt(key: "k1", maxAttempts: 3, decaySeconds: 60).allowed) }
        XCTAssertFalse(RateLimiter.attempt(key: "k1", maxAttempts: 3, decaySeconds: 60).allowed)

        // H-20 OAuth verified emails only
        OAuth.setStateSecret(secret)
        OAuth.configureGitHub(clientId: "cid", clientSecret: "csec", redirectUri: "https://app.test/cb")
        let authz = try OAuth.authorize(provider: "github")
        XCTAssertTrue(authz.url.contains("code_challenge_method=S256"))
        Outbound.mock { _, url, _, _ in
            if url.contains("access_token") {
                return Outbound.HTTPResult(status: 200, headers: [:], body: Data("{\"access_token\":\"tok123\"}".utf8))
            }
            if url.contains("/user/emails") {
                return Outbound.HTTPResult(status: 200, headers: [:], body: Data("[{\"email\":\"unver@x.com\",\"verified\":false,\"primary\":true},{\"email\":\"ver@x.com\",\"verified\":true,\"primary\":false}]".utf8))
            }
            return Outbound.HTTPResult(status: 200, headers: [:], body: Data("{\"id\":42,\"login\":\"octo\",\"email\":\"unver@x.com\"}".utf8))
        }
        let cbReq = Request(uri: "/cb?code=c1&state=\(authz.state)", headers: ["Cookie": "\(OAuth.stateCookieName)=\(authz.stateCookie.value)"])
        let oauthUser = try OAuth.handleCallback(provider: "github", request: cbReq)
        XCTAssertEqual(oauthUser.email, "ver@x.com")
    }

    func testH18ServiceAuthHmacEd25519ReplayAndMeshHopCap() throws {
        let key = String(repeating: "s", count: 32)
        let body = Data("{\"fn\":\"bill\",\"args\":[]}".utf8)

        // HMAC + replay cache ON by default
        ServiceAuth.configure(secret: key)
        let tok = try ServiceAuth.sign(callerService: "gateway", targetService: "billing", rawBody: body, user: ["id": .string("7")], clientIp: "198.51.100.2")
        let ok = try ServiceAuth.check(token: tok, rawBody: body, targetService: "billing")
        XCTAssertEqual(ok.callerService, "gateway")
        XCTAssertEqual(ok.clientIp, "198.51.100.2")
        // Second use of same single-use token is rejected (replay protection!)
        XCTAssertThrowsError(try ServiceAuth.check(token: tok, rawBody: body, targetService: "billing"))
        // Tampered body rejected
        let tok2 = try ServiceAuth.sign(callerService: "gateway", targetService: "billing", rawBody: body)
        XCTAssertThrowsError(try ServiceAuth.check(token: tok2, rawBody: Data("{}".utf8), targetService: "billing"))

        // Ed25519 asymmetric signing & verification via CryptoKit
        ServiceAuth.reset()
        let kp = ServiceAuth.generateKeypair()
        ServiceAuth.configure(ed25519SigningKey: kp.privateKeyBase64, ed25519PublicKeys: ["gateway": [kp.publicKeyBase64]])
        let edTok = try ServiceAuth.sign(callerService: "gateway", targetService: "billing", rawBody: body)
        XCTAssertTrue(edTok.hasPrefix("ed25519."))
        let edOk = try ServiceAuth.check(token: edTok, rawBody: body, targetService: "billing")
        XCTAssertEqual(edOk.callerService, "gateway")

        // X-Lyn-Hop loop detection -> 508
        Mesh.register(name: "billing", urls: ["http://127.0.0.1:9999/_lyn/rpc"])
        Mesh.setCurrentHop(4)
        XCTAssertThrowsError(try Mesh.call(service: "billing", fn: "charge", args: .array([]), request: Request())) { err in
            XCTAssertEqual((err as? RpcError)?.status, 508)
        }
    }

    func testH23H25H27H28H29H30H31ValidationUrlsJsonSmtpUploadsStorageOutbound() throws {
        // H-23 Validator numeric sizing & unknown rule throws
        XCTAssertThrowsError(try validate(["age": .int(15)], ["age": "required|integer|min:18"])) { err in
            XCTAssertEqual((err as? ValidationError)?.toRpcError().status, 422)
        }
        XCTAssertThrowsError(try validate(["x": .string("hi")], ["x": "nonexistent_rule"]))

        // H-25 URL sanitization incl. srcset & data:image restriction
        XCTAssertEqual(Html.safeUrl("javascript:alert(1)", attr: "href"), "about:blank")
        XCTAssertEqual(Html.safeUrl("  java\nscript:alert(1)", attr: "href"), "about:blank")
        XCTAssertEqual(Html.safeUrl("data:image/png;base64,AAA", attr: "href"), "about:blank")
        XCTAssertEqual(Html.safeUrl("data:image/png;base64,AAA", attr: "src"), "data:image/png;base64,AAA")
        XCTAssertEqual(Html.safeUrl("https://ok.com/a.png 1x, javascript:evil() 2x", attr: "srcset"), "about:blank")

        // H-27 Embedded HTML-safe JSON escapes <, >, &, ', "
        let htmlJson = LynValue.string("</script><img & 'x'>").toJSONString(htmlSafe: true)
        XCTAssertFalse(htmlJson.contains("<"))
        XCTAssertFalse(htmlJson.contains(">"))
        XCTAssertFalse(htmlJson.contains("&"))

        // H-28 SMTP bare CR/LF normalization before dot-stuffing
        let stuffed = SmtpMailTransport.dataSection("Hello\r.\rWorld\n.hidden")
        XCTAssertTrue(stuffed.contains("\r\n..\r\nWorld\r\n..hidden\r\n.\r\n"))

        // H-29 Upload safeName & SVG excluded from image/*
        XCTAssertEqual(UploadedFile.safeName("../../.htaccess"), "htaccess")
        XCTAssertEqual(UploadedFile.safeName(". .\t.a b. "), "a b.")
        // A name of 2,000,000 dots costs no time: it took minutes when they were removed one at a time
        let started = Date()
        XCTAssertEqual(UploadedFile.safeName(String(repeating: ".", count: 2_000_000) + "a"), "a")
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        let svgFile = UploadedFile(originalName: "evil.svg", clientMime: "image/png", data: Data("<svg onload=alert(1)></svg>".utf8))
        XCTAssertEqual(svgFile.sniffedMime, "image/svg+xml")
        XCTAssertThrowsError(try svgFile.validate(allowedMimes: ["image/*"]))
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let pngFile = UploadedFile(originalName: "photo.php", clientMime: "application/x-php", data: pngData)
        XCTAssertEqual(pngFile.safeExtension(), "png")
        try pngFile.validate(allowedMimes: ["image/*"])

        // H-30 LocalDisk symlink containment & HMAC temporary URL
        let tmp = (TestFolders.all as NSString).appendingPathComponent("lyn-disk-\(LynCrypto.randomHex(6))")
        let rootDir = (tmp as NSString).appendingPathComponent("storage")
        let outside = (tmp as NSString).appendingPathComponent("outside.txt")
        try FileManager.default.createDirectory(atPath: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        try "secret".write(toFile: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: (rootDir as NSString).appendingPathComponent("link.txt"), withDestinationPath: outside)

        let disk = try LocalDisk(root: rootDir, signingKey: String(repeating: "z", count: 32))
        XCTAssertThrowsError(try disk.get("../outside.txt"))
        XCTAssertThrowsError(try disk.get("link.txt"))
        try disk.put("notes/a.txt", data: Data("hello".utf8))
        XCTAssertEqual(try disk.get("notes/a.txt"), Data("hello".utf8))
        let tempUrl = try disk.temporaryUrl("notes/a.txt", ttlSeconds: 60)
        XCTAssertTrue(tempUrl.contains("signature="))

        // H-31 Outbound rejects CR/LF header injection
        XCTAssertThrowsError(try Outbound.validateHeaders(["X-Bad": "ok\r\nEvil: 1"]))
    }

    /// The folder for temporary files may be everyone's, as on Linux: what someone else could have put there isn't used.
    func testATemporaryFolderIsOnlyUsedWhenItIsOurs() throws {
        let path = FilePermissions.temporary("lyn-test-\(UUID().uuidString)"), link = path + "-link"
        defer { for p in [path, link] { try? FileManager.default.removeItem(atPath: p) } }
        try FilePermissions.ensurePrivateDirectory(path)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o700)
        XCTAssertTrue(FilePermissions.isOurs(path))
        XCTAssertTrue(FilePermissions.isOurs("/srv/locks"), "a folder that the app names is the app's business")
        XCTAssertTrue(path.hasSuffix("-\(geteuid())"))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        XCTAssertFalse(FilePermissions.isOurs(link), "a link")
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: path)
        XCTAssertFalse(FilePermissions.isOurs(path), "a folder that others can write to")
        // TMPDIR says which it is, when there is such a folder
        let all = FilePermissions.temporaryFolder.current
        XCTAssertEqual(FilePermissions.folder(all), all); XCTAssertEqual(FilePermissions.folder(String(all.dropLast())), all)
        #if canImport(Darwin)
        // Each user has one on macOS: there the names need no number, and nobody else could have made one
        let own = NSTemporaryDirectory()
        XCTAssertNotEqual(own, all)
        for none in [nil, "", "tmp", "/no/such/folder", #filePath] { XCTAssertEqual(FilePermissions.folder(none), own, none ?? "none") }
        FilePermissions.temporaryFolder.current = own; defer { FilePermissions.temporaryFolder.current = all }
        XCTAssertEqual(FilePermissions.temporary("lyn-x"), own + "lyn-x"); XCTAssertTrue(FilePermissions.isOurs(own + "lyn-x"))
        #endif
    }
}
