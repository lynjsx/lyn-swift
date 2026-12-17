import Foundation

/// Fluent assertion wrapper over HTTP/RPC `Response` (matches `phpeir` `TestResponse`).
public struct TestResponse: Sendable {
    public let response: Response

    public var status: Int { response.status }
    public var body: String { response.bodyString }

    public func header(_ name: String) -> String? { response.header(name) }

    public func json() throws -> LynValue {
        try LynValue.parseJSON(response.body)
    }

    public func rpcResult() throws -> LynValue {
        let j = try json()
        return j["result"] ?? .null
    }

    @discardableResult
    public func assertStatus(_ expected: Int) throws -> TestResponse {
        guard status == expected else {
            throw LynFrameworkError("Expected HTTP status \(expected), got \(status). Body: \(body.prefix(300))")
        }
        return self
    }

    @discardableResult public func assertOk() throws -> TestResponse { try assertStatus(200) }
    @discardableResult public func assertCreated() throws -> TestResponse { try assertStatus(201) }
    @discardableResult public func assertNoContent() throws -> TestResponse { try assertStatus(204) }
    @discardableResult public func assertUnauthorized() throws -> TestResponse { try assertStatus(401) }
    @discardableResult public func assertForbidden() throws -> TestResponse { try assertStatus(403) }
    @discardableResult public func assertNotFound() throws -> TestResponse { try assertStatus(404) }

    @discardableResult
    public func assertRedirect(_ expectedLocation: String? = nil) throws -> TestResponse {
        guard (300...399).contains(status) else {
            throw LynFrameworkError("Expected redirect status (3xx), got \(status)")
        }
        if let loc = expectedLocation {
            let actual = header("Location")
            guard actual == loc else {
                throw LynFrameworkError("Expected redirect Location '\(loc)', got '\(actual ?? "<nil>")'")
            }
        }
        return self
    }

    @discardableResult
    public func assertHeader(_ name: String, _ expected: String? = nil) throws -> TestResponse {
        guard let actual = header(name) else {
            throw LynFrameworkError("Expected header '\(name)' to be present")
        }
        if let exp = expected, actual != exp {
            throw LynFrameworkError("Expected header '\(name)' == '\(exp)', got '\(actual)'")
        }
        return self
    }

    @discardableResult
    public func assertSee(_ needle: String) throws -> TestResponse {
        guard body.contains(needle) else {
            throw LynFrameworkError("Expected response body to contain '\(needle)'")
        }
        return self
    }

    @discardableResult
    public func assertDontSee(_ needle: String) throws -> TestResponse {
        guard !body.contains(needle) else {
            throw LynFrameworkError("Expected response body NOT to contain '\(needle)'")
        }
        return self
    }

    @discardableResult
    public func assertJsonPath(_ dotPath: String, _ expected: LynValue) throws -> TestResponse {
        let root = try json()
        var curr = root
        for seg in dotPath.split(separator: ".").map(String.init) {
            if let next = curr[seg] { curr = next }
            else if let idx = Int(seg), let next = curr[idx] { curr = next }
            else { throw LynFrameworkError("JSON path '\(dotPath)' not found in response") }
        }
        guard curr == expected else {
            throw LynFrameworkError("Expected JSON path '\(dotPath)' == \(expected.toJSONString()), got \(curr.toJSONString())")
        }
        return self
    }

    @discardableResult
    public func assertRpcOk() throws -> TestResponse {
        try assertOk()
        let j = try json()
        guard j["ok"]?.boolValue == true else {
            throw LynFrameworkError("Expected RPC ok=true, got \(body)")
        }
        return self
    }

    @discardableResult
    public func assertRpcError(_ contains: String? = nil) throws -> TestResponse {
        let j = try json()
        guard j["ok"]?.boolValue == false else {
            throw LynFrameworkError("Expected RPC ok=false, got \(body)")
        }
        if let needle = contains {
            let err = j["error"]?.stringValue ?? ""
            guard err.localizedCaseInsensitiveContains(needle) else {
                throw LynFrameworkError("Expected RPC error containing '\(needle)', got '\(err)'")
            }
        }
        return self
    }
}

/// In-process HTTP/RPC/Multipart/Live testing client (`AppTester`, matching `phpeir` `src/Testing/AppTester.php`).
public final class AppTester: @unchecked Sendable {
    public let app: LynApp
    private var defaultHeaders: [String: String] = ["Host": "127.0.0.1:8080"]
    private var actingUser: [String: LynValue]?
    private var remoteAddr: String = "127.0.0.1"
    private var cookies: [String: String] = [:]

    public init(_ app: LynApp) {
        self.app = app
    }

    @discardableResult
    public func actingAs(_ user: [String: LynValue]) -> AppTester {
        self.actingUser = user
        return self
    }

    @discardableResult
    public func guest() -> AppTester {
        self.actingUser = nil
        return self
    }

    @discardableResult
    public func fromIp(_ ip: String) -> AppTester {
        self.remoteAddr = ip
        return self
    }

    @discardableResult
    public func withHeader(_ name: String, _ value: String) -> AppTester {
        defaultHeaders[name] = value
        return self
    }

    public func request(method: String, uri: String, headers: [String: String] = [:], body: Data = Data()) -> TestResponse {
        var merged = defaultHeaders
        if !cookies.isEmpty {
            merged["Cookie"] = cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        }
        for (k, v) in headers { merged[k] = v }

        let prevUser = Auth.user()
        defer { Auth.setPropagatedUser(prevUser) }

        let req = Request(method: method, uri: uri, headers: merged, body: body, remoteAddr: remoteAddr)
        let res = RequestScope.run {
            if let u = actingUser { Auth.setPropagatedUser(u) }
            return app.handle(req)
        }

        // Persist Set-Cookie values across requests in the same tester session
        for sc in res.allHeaders("Set-Cookie") {
            if let firstPart = sc.split(separator: ";").first, let eq = firstPart.firstIndex(of: "=") {
                let k = String(firstPart[..<eq]).trimmingCharacters(in: .whitespaces)
                let v = String(firstPart[firstPart.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if sc.lowercased().contains("max-age=0") { cookies.removeValue(forKey: k) }
                else { cookies[k] = v }
            }
        }
        return TestResponse(response: res)
    }

    public func get(_ uri: String, headers: [String: String] = [:]) -> TestResponse {
        request(method: "GET", uri: uri, headers: headers)
    }

    public func post(_ uri: String, body: String = "", headers: [String: String] = [:]) -> TestResponse {
        request(method: "POST", uri: uri, headers: headers, body: Data(body.utf8))
    }

    public func postJson(_ uri: String, _ payload: LynValue, headers: [String: String] = [:]) -> TestResponse {
        var h = headers; h["Content-Type"] = "application/json"; h["Accept"] = "application/json"
        return request(method: "POST", uri: uri, headers: h, body: payload.toJSONData())
    }

    public func putJson(_ uri: String, _ payload: LynValue, headers: [String: String] = [:]) -> TestResponse {
        var h = headers; h["Content-Type"] = "application/json"; h["Accept"] = "application/json"
        return request(method: "PUT", uri: uri, headers: h, body: payload.toJSONData())
    }

    public func patchJson(_ uri: String, _ payload: LynValue, headers: [String: String] = [:]) -> TestResponse {
        var h = headers; h["Content-Type"] = "application/json"; h["Accept"] = "application/json"
        return request(method: "PATCH", uri: uri, headers: h, body: payload.toJSONData())
    }

    public func delete(_ uri: String, headers: [String: String] = [:]) -> TestResponse {
        request(method: "DELETE", uri: uri, headers: headers)
    }

    /// Sends an RFC 7578 `multipart/form-data` upload request.
    public func upload(_ uri: String, files: [UploadedFile], fields: [String: String] = [:], headers: [String: String] = [:]) -> TestResponse {
        let boundary = "LynBoundary\(LynCrypto.randomHex(8))"
        var body = Data()
        for (k, v) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8))
        }
        for file in files {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(file.fieldName)\"; filename=\"\(file.name)\"\r\nContent-Type: \(file.clientMime)\r\n\r\n".utf8))
            body.append(file.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        var h = headers
        h["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
        return request(method: "POST", uri: uri, headers: h, body: body)
    }

    public func rpc(_ fn: String, args: [LynValue] = [], headers: [String: String] = [:]) -> TestResponse {
        var h = headers
        h["Content-Type"] = "application/json"
        h["Accept"] = "application/json"
        h[ServerRegistry.headerName] = "1"
        return request(method: "POST", uri: app.rpcPath, headers: h, body: LynValue.object([("fn", .string(fn)), ("args", .array(args))]).toJSONData())
    }

    public func live(channels: [String], since: Int64 = 0, stream: Bool = false) -> TestResponse {
        var q = "channels=\(channels.joined(separator: ","))&since=\(since)"
        if stream { q += "&stream=1" }
        return get("\(Live.path)?\(q)")
    }

    public func browser(_ startUri: String, extraUris: [String] = []) -> BrowserSession {
        BrowserSession(tester: self, startUri: startUri, extraUris: extraUris)
    }
}

/// Headless Browser E2E test session executing real `runtime/dist/lyn.js` + modules in Node.js DOM (`test/fake-browser.js`).
public final class BrowserSession: @unchecked Sendable {
    private let tester: AppTester
    private let startUri: String
    private let extraUris: [String]
    private var actions: [LynValue] = []
    private var mockRpcs: [LynValue] = []
    private var assertNoErrorsFlag: Bool = true

    public init(tester: AppTester, startUri: String, extraUris: [String] = []) {
        self.tester = tester
        self.startUri = startUri
        self.extraUris = extraUris
    }

    @discardableResult public func mockRpc(_ fnContains: String, result: LynValue, ok: Bool = true, error: String? = nil) -> BrowserSession {
        mockRpcs.append(.object([("match", .string(fnContains)), ("ok", .bool(ok)), ("result", result), ("error", error.map { .string($0) } ?? .null)]))
        return self
    }
    @discardableResult public func click(_ selector: String) -> BrowserSession { actions.append(.object([("op", .string("click")), ("selector", .string(selector))])); return self }
    @discardableResult public func clickText(_ text: String, tag: String = "button") -> BrowserSession { actions.append(.object([("op", .string("clickText")), ("text", .string(text)), ("tag", .string(tag))])); return self }
    @discardableResult public func type(_ selector: String, _ value: String) -> BrowserSession { actions.append(.object([("op", .string("type")), ("selector", .string(selector)), ("value", .string(value))])); return self }
    @discardableResult public func dragAndDrop(_ src: String, _ dst: String) -> BrowserSession { actions.append(.object([("op", .string("dnd")), ("source", .string(src)), ("target", .string(dst))])); return self }
    @discardableResult public func wait(_ ms: Int = 20) -> BrowserSession { actions.append(.object([("op", .string("wait")), ("ms", .int(Int64(ms)))])); return self }
    @discardableResult public func assertSee(_ text: String) -> BrowserSession { actions.append(.object([("op", .string("assertSee")), ("text", .string(text))])); return self }
    @discardableResult public func assertNoErrors(_ enabled: Bool = true) -> BrowserSession { assertNoErrorsFlag = enabled; return self }

    public func run(repoRoot: String = FileManager.default.currentDirectoryPath) throws -> (title: String, bodyText: String, errors: [String]) {
        var pages: [String: LynValue] = [:]
        for uri in [startUri] + extraUris {
            let res = tester.get(uri)
            var hdrs: [String: LynValue] = [:]
            for (k, v) in res.response.headers { hdrs[k] = .string(v) }
            pages[uri] = .object([
                ("status", .int(Int64(res.status))),
                ("headers", .object(hdrs)),
                ("body", .string(res.body))
            ])
        }
        let runtimePath = (repoRoot as NSString).appendingPathComponent("runtime/dist/lyn.js")
        let fakeBrowserPath = (repoRoot as NSString).appendingPathComponent("test/fake-browser.js")

        let spec = LynValue.object([
            ("startUri", .string(startUri)),
            ("pages", .object(pages)),
            ("runtimePath", .string(runtimePath)),
            ("mockRpcs", .array(mockRpcs)),
            ("actions", .array(actions)),
            ("assertNoErrors", .bool(assertNoErrorsFlag)),
            ("fakeBrowserPath", .string(fakeBrowserPath))
        ])

        let script = """
        const fs = require('node:fs');
        const spec = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
        const { installBrowser, settle } = require(spec.fakeBrowserPath);
        (async () => {
          const b = installBrowser(spec.pages, spec.startUri, 'http://127.0.0.1:8080');
          const origFetch = global.fetch;
          global.fetch = async (url, init) => {
            const u = String(url);
            if (u.includes('/_lyn/rpc')) {
              const body = JSON.parse(init?.body || '{}');
              for (const m of spec.mockRpcs) {
                if ((body.fn || '').includes(m.match)) {
                  const resObj = m.ok ? { ok: true, result: m.result } : { ok: false, error: m.error || 'err' };
                  return { ok: m.ok, status: m.ok ? 200 : 400, headers: { get: () => 'application/json' }, json: async () => resObj, text: async () => JSON.stringify(resObj) };
                }
              }
              return { ok: true, status: 200, headers: { get: () => 'application/json' }, json: async () => ({ ok: true, result: null }), text: async () => '{"ok":true,"result":null}' };
            }
            if (u.includes('/_lyn/live')) {
              return { ok: true, status: 200, headers: { get: () => 'application/json' }, json: async () => ({ cursor: 0, events: [] }), text: async () => '{"cursor":0,"events":[]}' };
            }
            return origFetch(url, init);
          };
          b.start(spec.runtimePath);
          await settle(15);
          const findEl = (sel) => {
            if (sel.startsWith('#')) {
              const id = sel.slice(1);
              return b.$('[id="' + id + '"]');
            }
            return b.$(sel);
          };
          for (const act of spec.actions) {
            if (act.op === 'click') {
              const target = findEl(act.selector);
              if (!target) throw new Error('Selector not found: ' + act.selector);
              target.dispatchEvent({ type: 'click', bubbles: true, target });
            } else if (act.op === 'clickText') {
              const btn = b.$$(act.tag || 'button').find(el => (el.textContent || '').includes(act.text));
              if (!btn) throw new Error('Button not found: ' + act.text);
              btn.dispatchEvent({ type: 'click', bubbles: true, target: btn });
            } else if (act.op === 'type') {
              const inp = findEl(act.selector);
              if (!inp) throw new Error('Input not found: ' + act.selector);
              inp.value = act.value;
              inp.dispatchEvent({ type: 'input', bubbles: true, target: inp });
            } else if (act.op === 'wait') {
              await settle(act.ms || 20);
            } else if (act.op === 'assertSee') {
              const txt = b.document.body.textContent || '';
              if (!txt.includes(act.text)) throw new Error('Expected body to see: ' + act.text + ' (got: ' + txt.slice(0, 200) + ')');
            }
            await settle(15);
          }
          if (spec.assertNoErrors && b.errors.length > 0) {
            throw new Error('Browser errors: ' + b.errors.join('; '));
          }
          process.stdout.write(JSON.stringify({ title: b.document.title || '', bodyText: b.document.body.textContent || '', errors: b.errors }), () => process.exit(0));
        })().catch(e => { process.stderr.write(String(e.stack || e)); process.exit(1); });
        """

        let specFile = (NSTemporaryDirectory() as NSString).appendingPathComponent("lyn-browser-spec-\(UUID().uuidString).json")
        try spec.toJSONData().write(to: URL(fileURLWithPath: specFile))
        defer { try? FileManager.default.removeItem(atPath: specFile) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["node", "-e", script, specFile]
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()

        let outBox = Locked(Data())
        let errBox = Locked(Data())
        let dg = DispatchGroup()
        dg.enter()
        DispatchQueue.global().async {
            outBox.current = outPipe.fileHandleForReading.readDataToEndOfFile()
            dg.leave()
        }
        dg.enter()
        DispatchQueue.global().async {
            errBox.current = errPipe.fileHandleForReading.readDataToEndOfFile()
            dg.leave()
        }
        proc.waitUntilExit()
        dg.wait()

        let outData = outBox.current
        let errData = errBox.current
        guard proc.terminationStatus == 0 else {
            throw LynFrameworkError("BrowserSession failed: \(String(decoding: errData, as: UTF8.self))")
        }
        let res = try LynValue.parseJSON(outData)
        return (
            res["title"]?.stringValue ?? "",
            res["bodyText"]?.stringValue ?? "",
            (res["errors"]?.arrayValue ?? []).compactMap(\.stringValue)
        )
    }
}
