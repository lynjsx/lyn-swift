import XCTest
@testable import LynSwift

/// The edge cases of `lyns lsp`: what swiftc says of odd text, files outside a project or beside the page, no swiftc,
/// a check that a close or a newer change makes stale, and the protocol around it (stdio included).
final class LspEdgeCaseTests: XCTestCase {
    private static let clean = """
    import LynSwift

    func Index() -> LynNode {
        var count = state(0)
        let label = "items"
        Page.title("Index")
        return (
            <div><p>{label}</p><button onClick={() => count += 1}>{count}</button></div>
        )
    }

    """
    private static let undefined = clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(nosuchvar)")

    private func said(_ diags: [LynValue]) -> [String] {
        diags.map { d in
            let at = { (p: String) in d["range"]?[p]?["character"]?.intValue ?? -1 }
            return "\(d["range"]?["start"]?["line"]?.intValue ?? -1):\(at("start"))-\(at("end")) \(d["source"]?.stringValue ?? "") \(d["message"]?.stringValue ?? "")"
        }
    }

    /// What swiftc says. (A Linux without what it needs to check skips the test; a Mac doesn't.)
    private func swiftc(_ lsp: LspServer, _ uri: String, _ text: String) throws -> [String] {
        do {
            return said(try lsp.swiftDiagnostics(uri: uri, text: text))
        } catch let e as SwiftCheck.Unavailable {
            #if os(Linux)
            throw XCTSkip("swiftc can't check here: \(e)")
            #else
            throw e
            #endif
        }
    }

    /// A project with `ui/pages/index.lyns`, the clean page.
    private func project() throws -> (dir: String, uri: String) {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("lyn lsp edge \(LynCrypto.randomHex(6))")
        try FileManager.default.createDirectory(atPath: dir + "/ui/pages", withIntermediateDirectories: true)
        try "{}".write(toFile: dir + "/lyn.json", atomically: true, encoding: .utf8)
        try Self.clean.write(toFile: dir + "/ui/pages/index.lyns", atomically: true, encoding: .utf8)
        return (SwiftCheck.standard(dir), URL(fileURLWithPath: dir + "/ui/pages/index.lyns").absoluteString)
    }

    private func message(_ method: String, id: Int? = nil, _ params: [(String, LynValue)]) -> LynValue {
        var m: [(String, LynValue)] = [("jsonrpc", .string("2.0")), ("method", .string(method)), ("params", .object(params))]
        if let id { m.append(("id", .int(Int64(id)))) }
        return .object(m)
    }
    private func open(_ uri: String, _ text: String) -> LynValue {
        message("textDocument/didOpen", [("textDocument", .object([("uri", .string(uri)), ("text", .string(text))]))])
    }
    private func at(_ method: String, _ uri: String, _ line: Int, _ character: Int, id: Int = 9) -> LynValue {
        message(method, id: id, [("textDocument", .object([("uri", .string(uri))])),
                                 ("position", .object([("line", .int(Int64(line))), ("character", .int(Int64(character)))]))])
    }

    /// A server whose notifications are kept, and a wait for them.
    private final class Notes: @unchecked Sendable {
        let got = Locked<[LynValue]>([])
        func send(_ m: LynValue) { got.withLock { $0.append(m) } }
        /// The diagnostics of each notification, once there are `n` or after `seconds`
        func wait(for n: Int, _ seconds: TimeInterval) -> [[String]] {
            let until = Date().addingTimeInterval(seconds)
            while got.current.count < n && Date() < until { Thread.sleep(forTimeInterval: 0.05) }
            return got.current.map { m in
                (m["params"]?["diagnostics"]?.arrayValue ?? []).map { "\($0["range"]?["start"]?["line"]?.intValue ?? -1) \($0["source"]?.stringValue ?? "") \($0["message"]?.stringValue ?? "")" }
            }
        }
    }

    // MARK: What swiftc says of odd text

    func testNonAsciiTextWindowsLineEndingsAndANameTwiceOnALine() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let lsp = LspServer()
        // Columns are UTF-16 units, as LSP counts them: "Ünïcödé 😀" is 10 of them, and 12 with its quotes
        let unicode = Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(\"Ünïcödé 😀\" + nosuchvar)")
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: unicode).count, 0)
        XCTAssertEqual(try swiftc(lsp, uri, unicode), ["5:30-39 swiftc cannot find 'nosuchvar' in scope"])
        // Windows line endings: the same line, and the \r isn't in the range
        let crlf = Self.undefined.replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: crlf).count, 0)
        XCTAssertEqual(try swiftc(lsp, uri, crlf), ["5:15-24 swiftc cannot find 'nosuchvar' in scope"])
        let crlfLast = Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(nosuchvar + nosuchvar)").replacingOccurrences(of: "\n", with: "\r\n")
        // A name that is twice on its line: the whole line, without its indent and \r
        XCTAssertEqual(Set(try swiftc(lsp, uri, crlfLast)), ["5:4-37 swiftc cannot find 'nosuchvar' in scope"])
        // (lines are split at \n and \r\n alike, also on Linux, where "\r\n" is one Character)
        XCTAssertEqual(LspServer.lines("a\r\nb\n\nc é\r\n"), ["a", "b", "", "c é", ""])
        XCTAssertEqual(LspServer.lines(""), [""])
        // A text that differs from the file on disk only in the editor: the editor's text is checked
        XCTAssertEqual(try String(contentsOfFile: dir + "/ui/pages/index.lyns", encoding: .utf8), Self.clean)
    }

    // MARK: Where the page is

    func testAFileOutsideAnyProjectIsCompiledAloneAndNotCheckedBySwiftc() throws {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("lyn lsp alone \(LynCrypto.randomHex(6))")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let uri = URL(fileURLWithPath: dir + "/loose.lyns").absoluteString
        let lsp = LspServer()
        XCTAssertNil(lsp.projectOf(dir + "/loose.lyns"))
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: Self.undefined).count, 0)
        XCTAssertEqual(try lsp.swiftDiagnostics(uri: uri, text: Self.undefined).count, 0)
        // Lyn's own errors are still shown
        XCTAssertEqual(said(lsp.diagnostics(uri: uri, text: Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(\"Index\") +"))),
                       ["5:24-34 lyn-swift expected expression after operator"])
    }

    func testTheWorkspaceProjectAndOthersAreFoundOnce() throws {
        let (dir, _) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let workspace = LynProject(rootDir: dir)
        let lsp = LspServer(project: workspace)
        XCTAssertTrue(lsp.projectOf(dir + "/ui/pages/index.lyns") === workspace)
        let (other, _) = try project()
        defer { try? FileManager.default.removeItem(atPath: other) }
        let found = lsp.projectOf(other + "/ui/pages/index.lyns")
        XCTAssertEqual(found?.config.rootDir, other)
        XCTAssertTrue(lsp.projectOf(other + "/ui/pages/deeper.lyns") === found)
        // (a file in no project: the workspace's)
        XCTAssertTrue(lsp.projectOf("/no/such/folder/page.lyns") === workspace)
    }

    func testOtherFilesOfTheProjectAreCheckedButTheirErrorsAreNotThePages() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let lsp = LspServer()
        try FileManager.default.createDirectory(atPath: dir + "/app", withIntermediateDirectories: true)
        // The page uses a function of a plain .swift file of the project
        try "func shout(_ s: String) -> String { s.uppercased() }\n".write(toFile: dir + "/app/helpers.swift", atomically: true, encoding: .utf8)
        let page = Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(shout(\"Index\"))")
        XCTAssertEqual(try swiftc(lsp, uri, page), [])
        // An error in that file, or in another page, is theirs: nothing on this page
        try "func shout(_ s: String) -> String { s.uppercased() }\nfunc broken() -> Int { nosuch }\n".write(toFile: dir + "/app/helpers.swift", atomically: true, encoding: .utf8)
        try Self.undefined.replacingOccurrences(of: "func Index", with: "func Other").write(toFile: dir + "/ui/pages/other.lyns", atomically: true, encoding: .utf8)
        XCTAssertEqual(try swiftc(lsp, uri, page), [])
        // ... and this page's own error is still found
        XCTAssertEqual(try swiftc(lsp, uri, Self.undefined), ["5:15-24 swiftc cannot find 'nosuchvar' in scope"])
        // The Swift of a page that is gone isn't left in the cache to be checked
        let cache = dir + "/.lyn-cache/lsp"
        try "this is no Swift".write(toFile: cache + "/file99.swift", atomically: true, encoding: .utf8)
        XCTAssertEqual(try swiftc(lsp, uri, Self.clean), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache + "/file99.swift"))
    }

    // MARK: When swiftc can't check

    func testWithoutSwiftcTheServerShowsLynsErrorsOnly() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let empty = dir + "/empty"
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        setenv("PATH", empty, 1)
        defer { setenv("PATH", path, 1) }

        XCTAssertThrowsError(try LspServer().swiftDiagnostics(uri: uri, text: Self.undefined)) { e in
            XCTAssertEqual("\(e)", "there is no swiftc")
        }
        let notes = Notes()
        let lsp = LspServer(sendNotification: { notes.send($0) }, hostChecks: true)
        _ = lsp.handleMessage(open(uri, Self.undefined))
        XCTAssertEqual(notes.wait(for: 2, 2), [[]])
        _ = lsp.handleMessage(open(uri, Self.undefined))
        XCTAssertEqual(notes.wait(for: 3, 2), [[], []])
    }

    func testACommandThatTakesTooLongIsStopped() {
        let start = Date()
        XCTAssertThrowsError(try SwiftCheck.run(["sleep", "30"], timeout: 0.3)) { e in
            XCTAssertEqual("\(e)", "sleep took more than 0 s")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertThrowsError(try SwiftCheck.run(["no-such-program-lyn"], timeout: 5)) { e in
            XCTAssertEqual("\(e)", "there is no no-such-program-lyn")
        }
        XCTAssertEqual(try SwiftCheck.run(["sh", "-c", "echo out; echo err >&2; exit 3"], timeout: 5).0, 3)
    }

    func testWhichOfSwiftcsErrorsAreThePages() throws {
        let output = """
        /p/ui/pages/index.lyns:6:16: error: cannot find 'x' in scope
        /p/ui/pages/index.lyns:6:16: error: cannot find 'x' in scope
        /p/ui/pages/index.lyns:6:16: note: did you mean 'y'?
        /p/app/helpers.swift:2:1: error: missing return
        /p/.lyn-cache/lsp/file0.swift:40:2: error: in Swift that Lyn wrote
        <unknown>:0: error: could not find module 'LynSwift'
        /usr/lib/swift/LynSwift.swiftinterface:3:1: error: compiled with another Swift
        """
        let found = SwiftCheck.parse(output)
        XCTAssertEqual(found.map { "\($0.file):\($0.line):\($0.column) \($0.message)" }, [
            "/p/ui/pages/index.lyns:6:16 cannot find 'x' in scope", "/p/app/helpers.swift:2:1 missing return",
            "/p/.lyn-cache/lsp/file0.swift:40:2 in Swift that Lyn wrote", "/usr/lib/swift/LynSwift.swiftinterface:3:1 compiled with another Swift"
        ])
        let ours: Set<String> = ["/p/ui/pages/index.lyns", "/p/ui/pages/other.lyns", "/p/app/helpers.swift"]
        let mine = { (f: [CompileError], path: String) in try SwiftCheck.mine(f, output: output, path: path, ours: ours, generated: "/p/.lyn-cache/lsp") }
        // The page's, of all
        XCTAssertEqual(try mine(found, "/p/ui/pages/index.lyns").map(\.line), [6])
        // Another file's only: nothing for this one
        XCTAssertEqual(try mine(found, "/p/ui/pages/other.lyns"), [])
        // Only in Swift that Lyn wrote: nothing to say about the page
        XCTAssertEqual(try mine(found.filter { $0.file.hasPrefix("/p/.lyn-cache") }, "/p/ui/pages/index.lyns"), [])
        // Only outside the project, or none that can be read: swiftc can't check
        XCTAssertThrowsError(try mine(found.filter { $0.file.hasPrefix("/usr") }, "/p/ui/pages/index.lyns")) { e in
            XCTAssertTrue("\(e)".hasPrefix("/p/ui/pages/index.lyns:6:16: error: cannot find 'x' in scope"))
        }
        XCTAssertThrowsError(try mine([], "/p/ui/pages/index.lyns"))
    }

    // MARK: The server's flow

    func testCloseClearsTheDiagnosticsAndDropsAPendingCheck() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try swiftc(LspServer(), uri, Self.clean)
        let notes = Notes()
        let lsp = LspServer(sendNotification: { notes.send($0) }, hostChecks: true)
        _ = lsp.handleMessage(open(uri, Self.undefined))
        _ = lsp.handleMessage(message("textDocument/didClose", [("textDocument", .object([("uri", .string(uri))]))]))
        // Lyn's (none), then the close's: nothing, and the check that was waiting says nothing
        XCTAssertEqual(notes.wait(for: 3, 3), [[], []])
        // Closed and opened again with a clean text before the check runs: the old text's check says nothing
        notes.got.current = []
        _ = lsp.handleMessage(open(uri, Self.undefined))
        _ = lsp.handleMessage(message("textDocument/didClose", [("textDocument", .object([("uri", .string(uri))]))]))
        _ = lsp.handleMessage(open(uri, Self.clean))
        XCTAssertEqual(notes.wait(for: 4, 3), [[], [], []])
        // Opened again, the check is made
        notes.got.current = []
        _ = lsp.handleMessage(open(uri, Self.undefined))
        XCTAssertEqual(notes.wait(for: 2, 120), [[], ["5 swiftc cannot find 'nosuchvar' in scope"]])
    }

    func testChangesAndSavesAreCheckedAndOnlyTheNewestCounts() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try swiftc(LspServer(), uri, Self.clean)
        let notes = Notes()
        let lsp = LspServer(sendNotification: { notes.send($0) }, hostChecks: true)
        func change(_ text: String) -> LynValue {
            message("textDocument/didChange", [("textDocument", .object([("uri", .string(uri))])),
                                               ("contentChanges", .array([.object([("text", .string("old"))]), .object([("text", .string(text))])]))])
        }
        _ = lsp.handleMessage(open(uri, Self.clean))
        // Typing: each change but the last is stale when its check would start
        for n in 1...5 { _ = lsp.handleMessage(change(Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(nosuchva\(n))"))) }
        let typed = notes.wait(for: 7, 120)
        XCTAssertEqual(typed.count, 7)
        XCTAssertEqual(typed.last, ["5 swiftc cannot find 'nosuchva5' in scope"])
        // A save without its text checks the text the server has
        notes.got.current = []
        _ = lsp.handleMessage(message("textDocument/didSave", [("textDocument", .object([("uri", .string(uri))]))]))
        XCTAssertEqual(notes.wait(for: 2, 120), [[], ["5 swiftc cannot find 'nosuchva5' in scope"]])
        // ... and with its text, that one
        notes.got.current = []
        _ = lsp.handleMessage(message("textDocument/didSave", [("textDocument", .object([("uri", .string(uri))])), ("text", .string(Self.clean))]))
        XCTAssertEqual(notes.wait(for: 2, 3), [[]])
        // A change without text is ignored
        notes.got.current = []
        _ = lsp.handleMessage(message("textDocument/didChange", [("textDocument", .object([("uri", .string(uri))])), ("contentChanges", .array([]))]))
        XCTAssertEqual(notes.wait(for: 1, 1), [])
    }

    func testAPageThatLynRejectsAndAHugePage() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let lsp = LspServer()
        // Lyn's own error: swiftc isn't asked (its errors would be about Swift that isn't the app)
        let bad = Self.undefined.replacingOccurrences(of: "<div>", with: "<div><iframe srcdoc={label}></iframe>")
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: bad).count, 1)
        XCTAssertEqual(try swiftc(lsp, uri, bad), [])
        // 3000 lines of functions: the error is still at its line
        var huge = Self.undefined
        for n in 0..<1000 { huge += "\nfunc helper\(n)(_ x: Int) -> Int {\n    x + \(n)\n}" }
        huge += "\nfunc last() -> Int { nosuchvar2 }\n"
        XCTAssertEqual(lsp.diagnostics(uri: uri, text: huge).count, 0)
        XCTAssertEqual(try swiftc(lsp, uri, huge), ["5:15-24 swiftc cannot find 'nosuchvar' in scope", "3011:21-31 swiftc cannot find 'nosuchvar2' in scope"])
    }

    // MARK: The protocol

    func testTheProtocolsOtherRequests() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try """
        @Route("/save")
        func saveItem(name: String) -> Int {
            1
        }

        """.write(toFile: dir + "/ui/data.lyns", atomically: true, encoding: .utf8)
        let lsp = LspServer()
        // Not a request: an error for one with an id, nothing for a notification
        XCTAssertEqual(lsp.handleMessage(.object([("jsonrpc", .string("2.0")), ("id", .int(1))]))?["error"]?["code"]?.intValue, -32600)
        XCTAssertNil(lsp.handleMessage(.object([("jsonrpc", .string("2.0"))])))
        // initialize reads the workspace's project, and says this version
        let reply = lsp.handleMessage(message("initialize", id: 2, [("rootUri", .string(URL(fileURLWithPath: dir).absoluteString))]))
        XCTAssertEqual(reply?["result"]?["serverInfo"]?["version"]?.stringValue, CliApplication.version)
        XCTAssertEqual(LspServer.serverVersion, CliApplication.version)
        for method in ["initialized", "$/cancelRequest", "$/setTrace", "exit"] { XCTAssertNil(lsp.handleMessage(message(method, [])), method) }
        XCTAssertEqual(lsp.handleMessage(message("shutdown", id: 3, []))?["result"], .null)
        XCTAssertNil(lsp.handleMessage(message("shutdown", [])))
        XCTAssertEqual(lsp.handleMessage(message("no/such", id: 4, []))?["error"]?["code"]?.intValue, -32601)
        XCTAssertNil(lsp.handleMessage(message("no/such", [])))

        let page = Self.clean.replacingOccurrences(of: "Page.title(\"Index\")", with: "Page.title(\"Index\")\n    let n = saveItem(name: \"x\")\n    Page.")
        _ = lsp.handleMessage(open(uri, page))
        let labels = { (line: Int, c: Int) in (lsp.handleMessage(self.at("textDocument/completion", uri, line, c))?["result"]?["items"]?.arrayValue ?? []).compactMap { $0["label"]?.stringValue } }
        XCTAssertEqual(labels(7, 9), ["title", "meta", "head", "path", "redirect", "notFound"])
        _ = lsp.handleMessage(open(uri, "@\n<\nx"))
        XCTAssertTrue(labels(0, 1).contains("Auth"))
        XCTAssertTrue(labels(1, 1).contains("div"))
        XCTAssertTrue(labels(2, 1).contains("onClick") && labels(2, 1).contains("state"))
        XCTAssertTrue(labels(9, 0).contains("state"))
        _ = lsp.handleMessage(open(uri, page))
        let hover = { (line: Int, c: Int) in lsp.handleMessage(self.at("textDocument/hover", uri, line, c))?["result"]?["contents"]?["value"]?.stringValue }
        XCTAssertEqual(hover(3, 17)?.hasPrefix("**`state`** (Lyn Builtin)"), true)
        XCTAssertEqual(hover(6, 14)?.hasPrefix("**`func saveItem(name: string)`** (Server Function)"), true, hover(6, 14) ?? "")
        XCTAssertEqual(hover(6, 14)?.hasSuffix("data.lyns:2`"), true, hover(6, 14) ?? "")
        if let fn = BrowserRuntime.stdlibFunctionNames().first {
            _ = lsp.handleMessage(open(uri, fn))
            XCTAssertEqual(hover(0, 0)?.contains("__pe.swift.\(fn)"), true)
            _ = lsp.handleMessage(open(uri, page))
        }
        // Windows line endings: the same lines and words
        _ = lsp.handleMessage(open(uri, page.replacingOccurrences(of: "\n", with: "\r\n")))
        XCTAssertEqual(hover(3, 17)?.hasPrefix("**`state`** (Lyn Builtin)"), true)
        XCTAssertEqual(hover(6, 14)?.hasPrefix("**`func saveItem("), true)
        XCTAssertEqual(labels(7, 9).first, "title")
        _ = lsp.handleMessage(open(uri, page))
        XCTAssertNil(hover(6, 8))   // `n`: nothing known
        XCTAssertNil(hover(1, 0))   // an empty line
        XCTAssertNil(hover(40, 0))  // no such line
        XCTAssertNil(hover(0, 99))  // past the line
        let definition = { (line: Int, c: Int) in lsp.handleMessage(self.at("textDocument/definition", uri, line, c))?["result"] }
        XCTAssertEqual(definition(6, 14)?["uri"]?.stringValue, "file://" + dir + "/ui/data.lyns")
        XCTAssertEqual(definition(6, 14)?["range"]?["start"]?["line"]?.intValue, 1)
        XCTAssertEqual(definition(6, 8), .null)
        XCTAssertEqual(definition(1, 0), .null)
        let symbols = lsp.handleMessage(message("textDocument/documentSymbol", id: 5, [("textDocument", .object([("uri", .string(uri))]))]))?["result"]?.arrayValue ?? []
        XCTAssertEqual(symbols.map { "\($0["name"]?.stringValue ?? "") \($0["detail"]?.stringValue ?? "") \($0["kind"]?.intValue ?? 0)" }, ["Index Component 5"])
        _ = lsp.handleMessage(open(uri, try String(contentsOfFile: dir + "/ui/data.lyns", encoding: .utf8)))
        let routes = lsp.handleMessage(message("textDocument/documentSymbol", id: 6, [("textDocument", .object([("uri", .string(uri))]))]))?["result"]?.arrayValue ?? []
        XCTAssertEqual(routes.map { "\($0["name"]?.stringValue ?? "") \($0["detail"]?.stringValue ?? "") \($0["kind"]?.intValue ?? 0)" }, ["saveItem GET /save 12"])
        _ = lsp.handleMessage(open(uri, "func ("))
        XCTAssertEqual(lsp.handleMessage(message("textDocument/documentSymbol", id: 7, [("textDocument", .object([("uri", .string(uri))]))]))?["result"], .array([]))
        XCTAssertEqual(LspServer.uriToPath("untitled:Untitled-1"), "untitled:Untitled-1")
        // Requests without their file or position: nothing found, no error
        for (n, method) in ["textDocument/completion", "textDocument/hover", "textDocument/definition", "textDocument/documentSymbol"].enumerated() {
            let reply = lsp.handleMessage(message(method, id: 20 + n, []))
            XCTAssertNil(reply?["error"], method)
            XCTAssertNotNil(reply?["result"], method)
        }
        XCTAssertNil(hover(0, -1))
        // Without a project: the file alone
        let alone = LspServer()
        _ = alone.handleMessage(open(uri, Self.clean))
        let own = alone.handleMessage(message("textDocument/documentSymbol", id: 30, [("textDocument", .object([("uri", .string(uri))]))]))?["result"]?.arrayValue ?? []
        XCTAssertEqual(own.compactMap { $0["name"]?.stringValue }, ["Index"])
        // A file:// URI that isn't one is taken as a path
        XCTAssertEqual(alone.diagnostics(uri: "file://%zz/a b.lyns", text: Self.clean).count, 0)
        XCTAssertEqual(try alone.swiftDiagnostics(uri: "file://%zz/a b.lyns", text: Self.clean).count, 0)
    }

    /// `lyns lsp` itself: frames on stdin and stdout, swiftc's errors after Lyn's, and LYN_LSP_SWIFTC=0.
    func testTheServerOnItsPipes() throws {
        let (dir, uri) = try project()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try swiftc(LspServer(), uri, Self.clean)
        func session(_ environment: [String: String], _ messages: [LynValue], bad: Bool, until: ([LynValue]) -> Bool) -> [LynValue] {
            let input = Pipe(), output = Pipe()
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                LspServer().runStdio(input: input.fileHandleForReading, output: output.fileHandleForWriting, environment: environment)
                done.signal()
            }
            if bad { input.fileHandleForWriting.write(Data("Content-Length: 5\r\n\r\n{nope".utf8)) }
            for m in messages { LspServer.writeFrame(m, to: input.fileHandleForWriting) }
            var buffer = Data(), got: [LynValue] = []
            let reader = output.fileHandleForReading
            let deadline = Date().addingTimeInterval(120)
            while !until(got) && Date() < deadline {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let (payload, used) = LspServer.extractFrame(from: buffer) {
                    buffer.removeFirst(used)
                    if let v = try? LynValue.parseJSON(payload) { got.append(v) }
                }
            }
            LspServer.writeFrame(message("exit", []), to: input.fileHandleForWriting)
            XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
            return got
        }
        let hello = message("initialize", id: 1, [("rootUri", .string(URL(fileURLWithPath: dir).absoluteString))])
        let sources = { (got: [LynValue]) in got.flatMap { ($0["params"]?["diagnostics"]?.arrayValue ?? []).compactMap { $0["source"]?.stringValue } } }
        let on = session([:], [hello, open(uri, Self.undefined)], bad: true) { sources($0).contains("swiftc") }
        XCTAssertEqual(on.first?["error"]?["code"]?.intValue, -32700)
        XCTAssertEqual(on.dropFirst().first?["result"]?["serverInfo"]?["name"]?.stringValue, LspServer.serverName)
        XCTAssertEqual(sources(on), ["swiftc"])
        // Turned off: Lyn's diagnostics only, and no swiftc after them
        let off = session(["LYN_LSP_SWIFTC": "0"], [hello, open(uri, Self.undefined), message("shutdown", id: 2, [])], bad: false) { $0.count >= 3 }
        XCTAssertEqual(off.count, 3)
        XCTAssertEqual(sources(off), [])
        XCTAssertEqual(off.last?["id"]?.intValue, 2)
    }
}
