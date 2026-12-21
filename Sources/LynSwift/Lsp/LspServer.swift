import Foundation

/// Built-in LSP 3.17 Language Server for `.lyns` files (`lyns lsp`).
/// Supports full document sync, live compile diagnostics, completions, hover, go-to-definition, and document symbols.
public final class LspServer: @unchecked Sendable {
    public static let serverName = "lyn-swift-lsp"
    public static let serverVersion = "0.4.0"

    private var project: LynProject?
    private var openDocs: [String: String] = [:] // uri -> text
    private var shutdownRequested = false
    private let sendNotification: (@Sendable (LynValue) -> Void)?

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

    public init(project: LynProject? = nil, sendNotification: (@Sendable (LynValue) -> Void)? = nil) {
        self.project = project
        self.sendNotification = sendNotification
    }

    /// Runs the JSON-RPC 2.0 `Content-Length` framed loop on stdin/stdout.
    public func runStdio() {
        let stdin = FileHandle.standardInput
        let stdout = FileHandle.standardOutput
        let sender: @Sendable (LynValue) -> Void = { msg in
            Self.writeFrame(msg, to: stdout)
        }
        let runtimeServer = LspServer(project: project, sendNotification: sender)

        var buffer = Data()
        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)

            while let (payload, consumed) = Self.extractFrame(from: buffer) {
                buffer.removeFirst(consumed)
                guard let parsed = try? LynValue.parseJSON(payload) else {
                    Self.writeFrame(.object([
                        ("jsonrpc", .string("2.0")), ("id", .null),
                        ("error", .object([("code", .int(-32700)), ("message", .string("Parse error"))]))
                    ]), to: stdout)
                    continue
                }
                if let reply = runtimeServer.handleMessage(parsed) {
                    Self.writeFrame(reply, to: stdout)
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

    public func diagnostics(uri: String, text: String) -> [LynValue] {
        let path = Self.uriToPath(uri) ?? uri
        do {
            _ = try project?.compileFileBuffer(path: path, text: text) ?? FileCompiler.compile(source: text, filePath: path)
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

    private func publishDiagnostics(uri: String, text: String) {
        let diags = diagnostics(uri: uri, text: text)
        sendNotification?(.object([
            ("jsonrpc", .string("2.0")),
            ("method", .string("textDocument/publishDiagnostics")),
            ("params", .object([("uri", .string(uri)), ("diagnostics", .array(diags))]))
        ]))
    }

    private func completions(uri: String, line: Int, character: Int) -> [LynValue] {
        let text = openDocs[uri] ?? ""
        let lines = text.components(separatedBy: "\n")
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
        let lines = text.components(separatedBy: "\n")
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

    public static func uriToPath(_ uri: String) -> String? {
        if uri.hasPrefix("file://") {
            return URL(string: uri)?.path
        }
        return uri
    }
}
