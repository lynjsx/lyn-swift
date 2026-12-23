import Foundation

/// Built-in LSP 3.17 Language Server for `.lyns` files (`lyns lsp`).
/// Supports full document sync, live compile diagnostics, completions, hover, go-to-definition, and document symbols.
///
/// Lyn's own errors are published at once. When there are none, and the server checks with `swiftc` (`lyns lsp` does),
/// the project's Swift is type-checked on another thread a moment after the last change, and what `swiftc` says about
/// the file is published with them: names that aren't declared, types that don't fit, Swift that doesn't parse.
public final class LspServer: @unchecked Sendable {
    public static let serverName = "lyn-swift-lsp"
    public static let serverVersion = "0.5.1"

    private var project: LynProject?
    /// The projects of files that aren't in `project`, by their folder
    private var others: [String: LynProject] = [:]
    private var openDocs: [String: String] = [:] // uri -> text
    private var shutdownRequested = false
    private let sendNotification: (@Sendable (LynValue) -> Void)?
    /// Whether `swiftc` checks the files too
    private let hostChecks: Bool
    /// How often each file has changed, been opened or closed: a check of an older text says nothing
    private let turns = Locked<[String: Int]>([:])
    private let checks = DispatchQueue(label: "lyns.lsp.swiftc")
    /// How long the editor is to be still before `swiftc` checks
    static let quiet: TimeInterval = 0.4
    /// That `swiftc` can't check is said once
    private static let said = Locked(false)

    public static let lynBuiltins: [(name: String, doc: String)] = [
        ("state", "Reactive component state declared at top level: `var count = state(0)`."),
        ("context", "Shared cross-island reactive context: `var cart = context(\"cart\", [])`."),
        ("live", "Realtime DB/channel subscription: `var orders = live(listOrders())`."),
        ("call", "Reactive HTTP/upload wrapper: `let (data, status, error, loading, run, progress) = call(\"/api/...\")`."),
        ("navigate", "SPA navigation: `navigate(\"/products\", shallow: true)`."),
        ("validate", "Rule-based validation throwing HTTP 422 `ValidationError`."),
        ("dispatch", "Dispatches a durable background queue job."),
        ("jobProgress", "Reads live progress (0..100%) for a queued job ID."),
        ("zIndex", "Returns semantic z-index value for a named layer (`modal`, `toast`, etc.)."),
        ("zIndexNext", "Allocates the next stacking z-index on a named layer."),
        ("zIndexRelease", "Releases a previously allocated z-index from a layer stack."),
        ("isAllowed", "Checks Granular RBAC permission key (`tasks.edit|tasks.manage`, wildcards supported)."),
        ("is_allowed", "Alias for `isAllowed(_:)`.")
    ]

    public static let jsxEvents = [
        "onClick", "onInput", "onChange", "onSubmit", "onKeyDown", "onKeyUp",
        "onFocus", "onBlur", "onMouseEnter", "onMouseLeave", "onScroll",
        "onDragStart", "onDragOver", "onDrop", "onDragEnd", "onMount"
    ]

    public static let htmlTags = [
        "div", "span", "p", "a", "h1", "h2", "h3", "h4", "section", "article", "header", "footer", "main", "nav", "aside",
        "ul", "ol", "li", "table", "thead", "tbody", "tr", "th", "td", "form", "label", "input", "textarea", "select",
        "option", "button", "img", "svg", "path", "strong", "em", "code", "pre", "dialog", "details", "summary"
    ]

    public init(project: LynProject? = nil, sendNotification: (@Sendable (LynValue) -> Void)? = nil, hostChecks: Bool = false) {
        self.project = project
        self.sendNotification = sendNotification
        self.hostChecks = hostChecks
    }

    /// Runs the JSON-RPC 2.0 `Content-Length` framed loop on stdin/stdout (or on `input` and `output`, for tests).
    /// `LYN_LSP_SWIFTC=0` in `environment` turns the `swiftc` checks off.
    public func runStdio(input: FileHandle = .standardInput, output: FileHandle = .standardOutput,
                         environment: [String: String] = ProcessInfo.processInfo.environment) {
        let stdin = input
        let stdout = output
        // (the checks write from another thread)
        let writing = NSLock()
        let sender: @Sendable (LynValue) -> Void = { msg in
            writing.lock()
            defer { writing.unlock() }
            Self.writeFrame(msg, to: stdout)
        }
        let runtimeServer = LspServer(project: project, sendNotification: sender, hostChecks: environment["LYN_LSP_SWIFTC"] != "0")

        var buffer = Data()
        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)

            while let (payload, consumed) = Self.extractFrame(from: buffer) {
                buffer.removeFirst(consumed)
                guard let parsed = try? LynValue.parseJSON(payload) else {
                    sender(.object([
                        ("jsonrpc", .string("2.0")), ("id", .null),
                        ("error", .object([("code", .int(-32700)), ("message", .string("Parse error"))]))
                    ]))
                    continue
                }
                if let reply = runtimeServer.handleMessage(parsed) {
                    sender(reply)
                }
                if parsed["method"]?.stringValue == "exit" {
                    return
                }
            }
        }
    }

    public static func writeFrame(_ msg: LynValue, to handle: FileHandle) {
        let body = msg.toJSONData()
        let header = "Content-Length: \(body.count)\r\n\r\n"
        handle.write(Data(header.utf8))
        handle.write(body)
    }

    public static func extractFrame(from data: Data) -> (Data, Int)? {
        let sep = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: sep) else { return nil }
        let headerStr = String(decoding: data[data.startIndex..<range.lowerBound], as: UTF8.self)
        var contentLength: Int?
        for line in headerStr.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        guard let len = contentLength, len >= 0, len < 1 << 30 else { return nil }
        // (positions in Data go on from what was taken off its front)
        let bodyStart = data.distance(from: data.startIndex, to: range.upperBound)
        guard data.count >= bodyStart + len else { return nil }
        return (Data(data[range.upperBound..<data.index(range.upperBound, offsetBy: len)]), bodyStart + len)
    }

    /// Processes a single JSON-RPC 2.0 request or notification (also used directly in unit tests).
    public func handleMessage(_ msg: LynValue) -> LynValue? {
        let id = msg["id"]
        guard let method = msg["method"]?.stringValue else {
            if let id {
                return jsonRpcError(id: id, code: -32600, message: "Invalid Request")
            }
            return nil
        }
        let params = msg["params"] ?? .object([:])

        switch method {
        case "initialize":
            if let rootUri = params["rootUri"]?.stringValue, let path = Self.uriToPath(rootUri) {
                self.project = LynProject(rootDir: path)
                _ = try? self.project?.refresh()
            }
            let result = LynValue.object([
                ("capabilities", .object([
                    ("textDocumentSync", .object([("openClose", .bool(true)), ("change", .int(1)), ("save", .object([("includeText", .bool(true))]))])),
                    ("completionProvider", .object([("triggerCharacters", .array([.string("<"), .string("."), .string(":"), .string(" "), .string("@")]))])),
                    ("hoverProvider", .bool(true)),
                    ("definitionProvider", .bool(true)),
                    ("documentSymbolProvider", .bool(true))
                ])),
                ("serverInfo", .object([("name", .string(Self.serverName)), ("version", .string(Self.serverVersion))]))
            ])
            return id.map { jsonRpcResult(id: $0, result: result) }

        case "initialized", "$/cancelRequest", "$/setTrace":
            return nil

        case "shutdown":
            shutdownRequested = true
            return id.map { jsonRpcResult(id: $0, result: .null) }

        case "exit":
            return nil

        case "textDocument/didOpen":
            if let td = params["textDocument"], let uri = td["uri"]?.stringValue, let text = td["text"]?.stringValue {
                openDocs[uri] = text
                publishDiagnostics(uri: uri, text: text)
            }
            return nil

        case "textDocument/didChange":
            if let uri = params["textDocument"]?["uri"]?.stringValue,
               let changes = params["contentChanges"]?.arrayValue,
               let text = changes.last?["text"]?.stringValue {
                openDocs[uri] = text
                publishDiagnostics(uri: uri, text: text)
            }
            return nil

        case "textDocument/didSave":
            if let uri = params["textDocument"]?["uri"]?.stringValue {
                let text = params["text"]?.stringValue ?? openDocs[uri] ?? ""
                openDocs[uri] = text
                publishDiagnostics(uri: uri, text: text)
            }
            return nil

        case "textDocument/didClose":
            if let uri = params["textDocument"]?["uri"]?.stringValue {
                openDocs.removeValue(forKey: uri)
                // (a check that is waiting says nothing, also when the file is opened again before it runs)
                turns.withLock { $0[uri, default: 0] += 1 }
                sendNotification?(.object([
                    ("jsonrpc", .string("2.0")),
                    ("method", .string("textDocument/publishDiagnostics")),
                    ("params", .object([("uri", .string(uri)), ("diagnostics", .array([]))]))
                ]))
            }
            return nil

        case "textDocument/completion":
            let uri = params["textDocument"]?["uri"]?.stringValue ?? ""
            let line = params["position"]?["line"]?.intValue ?? 0
            let char = params["position"]?["character"]?.intValue ?? 0
            let items = completions(uri: uri, line: line, character: char)
            return id.map { jsonRpcResult(id: $0, result: .object([("isIncomplete", .bool(false)), ("items", .array(items))])) }

        case "textDocument/hover":
            let uri = params["textDocument"]?["uri"]?.stringValue ?? ""
            let line = params["position"]?["line"]?.intValue ?? 0
            let char = params["position"]?["character"]?.intValue ?? 0
            let res = hover(uri: uri, line: line, character: char)
            return id.map { jsonRpcResult(id: $0, result: res) }

        case "textDocument/definition":
            let uri = params["textDocument"]?["uri"]?.stringValue ?? ""
            let line = params["position"]?["line"]?.intValue ?? 0
            let char = params["position"]?["character"]?.intValue ?? 0
            let res = definition(uri: uri, line: line, character: char)
            return id.map { jsonRpcResult(id: $0, result: res) }

        case "textDocument/documentSymbol":
            let uri = params["textDocument"]?["uri"]?.stringValue ?? ""
            let syms = documentSymbols(uri: uri)
            return id.map { jsonRpcResult(id: $0, result: .array(syms)) }

        default:
            return id.map { jsonRpcError(id: $0, code: -32601, message: "Method not found: \(method)") }
        }
    }

    /// The project a file is in: the one of the workspace, or else the nearest folder above it with a lyn.json.
    func projectOf(_ path: String) -> LynProject? {
        let path = SwiftCheck.standard(path)
        if let p = project, path.hasPrefix(p.config.rootDir + "/") { return p }
        var dir = (path as NSString).deletingLastPathComponent
        while dir.count > 1 {
            if FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent("lyn.json")) {
                if let p = others[dir] { return p }
                let p = LynProject(rootDir: dir)
                others[dir] = p
                return p
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return project
    }

    public func diagnostics(uri: String, text: String) -> [LynValue] {
        let path = SwiftCheck.standard(Self.uriToPath(uri) ?? uri)
        do {
            _ = try projectOf(path)?.compileFileBuffer(path: path, text: text) ?? FileCompiler.compile(source: text, filePath: path)
            return []
        } catch let err as CompileError {
            let l = max(0, err.line - 1)
            let c = max(0, err.column - 1)
            return [.object([
                ("range", .object([
                    ("start", .object([("line", .int(Int64(l))), ("character", .int(Int64(c)))])),
                    ("end", .object([("line", .int(Int64(l))), ("character", .int(Int64(c + 10)))]))
                ])),
                ("severity", .int(1)),
                ("source", .string("lyn-swift")),
                ("message", .string(err.message))
            ])]
        } catch {
            return [.object([
                ("range", .object([
                    ("start", .object([("line", .int(0)), ("character", .int(0))])),
                    ("end", .object([("line", .int(0)), ("character", .int(1))]))
                ])),
                ("severity", .int(1)),
                ("source", .string("lyn-swift")),
                ("message", .string(error.localizedDescription))
            ])]
        }
    }

    /// What `swiftc` says about the file, when Lyn finds nothing wrong in it. (Not on the request's thread: it takes
    /// a second or more.)
    public func swiftDiagnostics(uri: String, text: String) throws -> [LynValue] {
        try swiftDiagnostics(uri: uri, text: text, project: projectOf(Self.uriToPath(uri) ?? uri))
    }

    private func swiftDiagnostics(uri: String, text: String, project: LynProject?) throws -> [LynValue] {
        let path = SwiftCheck.standard(Self.uriToPath(uri) ?? uri)
        guard let project else { return [] }
        let lines = Self.lines(text)
        return try SwiftCheck.errors(project: project, path: path, text: text).map { e in
            let n = min(max(0, e.line - 1), max(0, lines.count - 1))
            let line = lines[n]
            // (on the name it is about, when that is in the line once; or else on the line)
            let u = Array(line.utf16)
            var range = (u.prefix { $0 == 32 || $0 == 9 }.count, u.count - (u.reversed().prefix { $0 == 32 || $0 == 9 }.count))
            if let m = e.message.firstMatch(of: /'([A-Za-z_][A-Za-z0-9_]*)'/) {
                let name = Array(String(m.1).utf16)
                let word: (UInt16) -> Bool = { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 > 127 }
                let at = (0...max(0, u.count - name.count)).filter { i in
                    i + name.count <= u.count && Array(u[i..<i + name.count]) == name && (i == 0 || !word(u[i - 1])) && (i + name.count == u.count || !word(u[i + name.count]))
                }
                if at.count == 1 { range = (at[0], at[0] + name.count) }
            }
            let pos = { (c: Int) in LynValue.object([("line", .int(Int64(n))), ("character", .int(Int64(c)))]) }
            return .object([
                ("range", .object([("start", pos(range.0)), ("end", pos(max(range.0, range.1)))])),
                ("severity", .int(1)),
                ("source", .string("swiftc")),
                ("message", .string(e.message))
            ])
        }
    }

    private func publishDiagnostics(uri: String, text: String) {
        let diags = diagnostics(uri: uri, text: text)
        let turn = turns.withLock { t -> Int in
            t[uri, default: 0] += 1
            return t[uri]!
        }
        sendNotification?(.object([
            ("jsonrpc", .string("2.0")),
            ("method", .string("textDocument/publishDiagnostics")),
            ("params", .object([("uri", .string(uri)), ("diagnostics", .array(diags))]))
        ]))
        guard hostChecks, diags.isEmpty, let send = sendNotification else { return }
        let current: @Sendable () -> Bool = { [turns] in turns.withLock { $0[uri] == turn } }
        let project = projectOf(Self.uriToPath(uri) ?? uri)
        checks.asyncAfter(deadline: .now() + Self.quiet) { [self] in
            guard current() else { return }
            let found: [LynValue]
            do { found = try swiftDiagnostics(uri: uri, text: text, project: project) } catch {
                if !Self.said.withLock({ s in defer { s = true }; return s }) {
                    FileHandle.standardError.write(Data("[lyns lsp] swiftc does not check the files: \(error)\n".utf8))
                }
                return
            }
            // (the server's thread doesn't publish while this one looks: the turn can't change in between)
            turns.withLock { t in
                guard t[uri] == turn, !found.isEmpty else { return }
                send(.object([
                    ("jsonrpc", .string("2.0")),
                    ("method", .string("textDocument/publishDiagnostics")),
                    ("params", .object([("uri", .string(uri)), ("diagnostics", .array(found))]))
                ]))
            }
        }
    }

    private func completions(uri: String, line: Int, character: Int) -> [LynValue] {
        let text = openDocs[uri] ?? ""
        let lines = Self.lines(text)
        let curLine = line < lines.count ? lines[line] : ""
        let prefix = String(curLine.prefix(character))

        var items: [LynValue] = []
        if prefix.hasSuffix("Page.") {
            for m in [("title", "Page.title($1)"), ("meta", "Page.meta(\"$1\", \"$2\")"), ("head", "Page.head(\"$1\")"), ("path", "Page.path()"), ("redirect", "Page.redirect(\"$1\")"), ("notFound", "Page.notFound()")] {
                items.append(.object([("label", .string(m.0)), ("kind", .int(2)), ("insertText", .string(m.1))]))
            }
            return items
        }
        if prefix.hasSuffix("@") {
            for attr in ["Route(\"/path\")", "Auth", "Permission(\"key\")", "RateLimit(max: 60, decaySeconds: 60)", "Middleware(\"Name\")", "Service(\"name\")", "Admin(group: \"General\", type: .table)"] {
                items.append(.object([("label", .string(attr)), ("kind", .int(14))]))
            }
            return items
        }
        if prefix.hasSuffix("<") {
            for comp in ComponentRegistry.all() {
                items.append(.object([("label", .string(comp.name)), ("kind", .int(7)), ("detail", .string("Lyn Component"))]))
            }
            for tag in Self.htmlTags {
                items.append(.object([("label", .string(tag)), ("kind", .int(10)), ("detail", .string("HTML element"))]))
            }
            return items
        }
        // Inside JSX tag or expression
        for ev in Self.jsxEvents {
            items.append(.object([("label", .string(ev)), ("kind", .int(23)), ("detail", .string("JSX Event Handler"))]))
        }
        for b in Self.lynBuiltins {
            items.append(.object([("label", .string(b.name)), ("kind", .int(3)), ("detail", .string("Lyn builtin")), ("documentation", .string(b.doc))]))
        }
        for fn in BrowserRuntime.stdlibFunctionNames() {
            items.append(.object([("label", .string(fn)), ("kind", .int(3)), ("detail", .string("Swift-in-browser (__pe.swift)"))]))
        }
        return items
    }

    private func hover(uri: String, line: Int, character: Int) -> LynValue {
        let word = wordAt(uri: uri, line: line, character: character)
        guard !word.isEmpty else { return .null }
        if let b = Self.lynBuiltins.first(where: { $0.name == word }) {
            return .object([("contents", .object([("kind", .string("markdown")), ("value", .string("**`\(b.name)`** (Lyn Builtin)\n\n\(b.doc)"))]))])
        }
        if let found = project?.lookup(symbol: word) {
            let params = found.fn.params.map { "\($0.name): \($0.type.rawValue)" }.joined(separator: ", ")
            let kind = found.fn.isComponent ? "Component" : "Server Function"
            return .object([("contents", .object([("kind", .string("markdown")), ("value", .string("**`func \(found.fn.name)(\(params))`** (\(kind))\n\nDefined at `\(found.file):\(found.fn.sourceLine)`"))]))])
        }
        if BrowserRuntime.stdlibFunctionNames().contains(word) {
            return .object([("contents", .object([("kind", .string("markdown")), ("value", .string("**`\(word)`** — compiled to `__pe.swift.\(word)` for browser reactivity."))]))])
        }
        return .null
    }

    private func definition(uri: String, line: Int, character: Int) -> LynValue {
        let word = wordAt(uri: uri, line: line, character: character)
        guard !word.isEmpty else { return .null }
        if let found = project?.lookup(symbol: word) {
            let l = max(0, found.fn.sourceLine - 1)
            return .object([
                ("uri", .string("file://\(found.file)")),
                ("range", .object([
                    ("start", .object([("line", .int(Int64(l))), ("character", .int(0))])),
                    ("end", .object([("line", .int(Int64(l))), ("character", .int(Int64(word.count)))]))
                ]))
            ])
        }
        return .null
    }

    private func documentSymbols(uri: String) -> [LynValue] {
        let text = openDocs[uri] ?? ""
        let path = Self.uriToPath(uri) ?? uri
        guard let compiled = try? project?.compileFileBuffer(path: path, text: text) ?? FileCompiler.compile(source: text, filePath: path) else { return [] }
        return compiled.functions.map { fn in
            let l = max(0, fn.sourceLine - 1)
            let range = LynValue.object([
                ("start", .object([("line", .int(Int64(l))), ("character", .int(0))])),
                ("end", .object([("line", .int(Int64(l))), ("character", .int(Int64(fn.name.count)))]))
            ])
            return .object([
                ("name", .string(fn.name)),
                ("detail", .string(fn.route.map { "\($0.method) \($0.path)" } ?? (fn.isComponent ? "Component" : "Function"))),
                ("kind", .int(fn.isComponent ? 5 : 12)),
                ("range", range),
                ("selectionRange", range)
            ])
        }
    }

    private func wordAt(uri: String, line: Int, character: Int) -> String {
        let text = openDocs[uri] ?? ""
        let lines = Self.lines(text)
        guard line >= 0 && line < lines.count else { return "" }
        let chars = Array(lines[line])
        guard character >= 0 && character <= chars.count else { return "" }
        let isWord: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "_" }
        var start = min(character, max(0, chars.count - 1))
        if start < chars.count && !isWord(chars[start]) && start > 0 { start -= 1 }
        guard start < chars.count && isWord(chars[start]) else { return "" }
        var lo = start
        while lo > 0 && isWord(chars[lo - 1]) { lo -= 1 }
        var hi = start
        while hi + 1 < chars.count && isWord(chars[hi + 1]) { hi += 1 }
        return String(chars[lo...hi])
    }

    private func jsonRpcResult(id: LynValue, result: LynValue) -> LynValue {
        .object([("jsonrpc", .string("2.0")), ("id", id), ("result", result)])
    }

    private func jsonRpcError(id: LynValue, code: Int, message: String) -> LynValue {
        .object([("jsonrpc", .string("2.0")), ("id", id), ("error", .object([("code", .int(Int64(code))), ("message", .string(message))]))])
    }

    /// The lines of a text, without their `\n` or `\r\n`. (Not with `components(separatedBy:)`: on Linux `\r\n` is one
    /// Character there, and the text one line.)
    static func lines(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { l in
            String(l.last == "\r" ? l.dropLast() : l)
        }
    }

    public static func uriToPath(_ uri: String) -> String? {
        if uri.hasPrefix("file://") {
            return URL(string: uri)?.path
        }
        return uri
    }
}
