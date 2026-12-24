import Foundation

/// Per-component SSR context tracking state, props, reactive text/block markers,
/// live subscriptions, `call()` bindings, and read-path projection (`sendOnly`, H-24).
public final class ComponentContext: @unchecked Sendable {
    public let id: String
    public let component: String
    public private(set) var isInteractive: Bool = false
    public private(set) var state: OrderedMap = OrderedMap()
    public private(set) var props: OrderedMap = OrderedMap()
    public private(set) var calls: OrderedMap = OrderedMap()
    public private(set) var liveEntries: OrderedMap = OrderedMap()
    public private(set) var allowedPropPaths: [String: [String]]?
    /// Whether it renders inside markup of another component that the browser builds: then that one's code renders it
    /// there, and its markup has no marks of its own.
    public let isPlain: Bool
    // What a compiled component keeps while it renders (see Markup.swift)
    var plan: LynPlan?
    var held: [Int: Any] = [:]
    var heldState: [String: any Encodable] = [:]
    var failure: LynFrameworkError?
    /// The state that other components share, which keeps all of its fields
    var shared: Set<String> = []

    public init(id: String, component: String, plain: Bool = false) {
        self.id = id
        self.component = component
        isPlain = plain
    }

    public func markInteractive() {
        isInteractive = true
    }

    public func state(_ name: String, initial: LynValue) -> LynValue {
        isInteractive = true
        state[name] = initial
        return initial
    }

    public func context(_ name: String, key: String, defaultValue: LynValue = .null) throws -> LynValue {
        isInteractive = true
        let val = try Context.use(key, default: defaultValue, component: component)
        state[name] = val
        return val
    }

    public func live(
        _ name: String,
        channel: String,
        initial: LynValue,
        rpc: String? = nil,
        args: [LynValue] = [],
        cursor: Int64? = nil
    ) -> LynValue {
        isInteractive = true
        state[name] = initial
        var entry = OrderedMap()
        entry["channel"] = .string(channel)
        entry["cursor"] = .int(cursor ?? Live.pageCursor())
        if let rpc {
            entry["rpc"] = .string(rpc)
            entry["args"] = .array(args)
        }
        liveEntries[name] = .object(entry)
        return initial
    }

    public func liveAuto(
        _ name: String,
        rpc: String? = nil,
        args: [LynValue] = [],
        loader: () throws -> LynValue
    ) throws -> LynValue {
        isInteractive = true
        let cursor = Live.pageCursor() // (from before the value is read: what changes meanwhile is still to come)
        let (value, channels) = try Live.trackReads(loader)
        state[name] = value
        var entry = OrderedMap()
        if channels.count == 1 {
            entry["channel"] = .string(channels[0])
        } else {
            entry["channels"] = .array(channels.map { .string($0) })
        }
        entry["cursor"] = .int(cursor)
        if let rpc {
            entry["rpc"] = .string(rpc)
            entry["args"] = .array(args)
        }
        liveEntries[name] = .object(entry)
        return value
    }

    public func registerCall(
        dataVar: String?,
        statusVar: String?,
        errorVar: String?,
        loadingVar: String?,
        progressVar: String?,
        initial: LynValue = .null
    ) {
        isInteractive = true
        if let d = dataVar { state[d] = initial }
        if let s = statusVar { state[s] = .string("idle") }
        if let e = errorVar { state[e] = .null }
        if let l = loadingVar { state[l] = .bool(false) }
        if let p = progressVar { state[p] = .int(0) }
    }

    public func setProp(_ name: String, _ value: LynValue) {
        props[name] = value
    }

    /// Restricts serialized prop sub-trees to only paths read by browser code (H-24).
    public func sendOnly(_ paths: [String: [String]]) {
        allowedPropPaths = paths
    }

    public func rememberCall(_ key: String, value: LynValue) {
        calls[key] = value
    }

    public func reactiveText(_ index: Int, _ value: LynValue) -> String {
        isInteractive = true
        return "<!--pe:t:\(index)-->\(Html.escape(value.coercedString))<!--/pe:t:\(index)-->"
    }

    public func reactiveBlock(_ index: Int, _ html: String) -> String {
        isInteractive = true
        return "<!--pe:b:\(index)-->\(html)<!--/pe:b:\(index)-->"
    }

    /// Wraps rendered component HTML with `data-pe-id`/`data-pe-comp` and H-27 hex-escaped JSON state script.
    public func wrapOutput(_ html: String) throws -> String {
        if let plan {
            let (p, st) = try planned(plan)
            if isPlain { return try wrapPlain(html) }
            props = p
            state = st
            for k in liveEntries.keys where st[k] == nil { liveEntries[k] = nil }
        }
        guard isInteractive else { return html }
        var filteredProps = props
        if let allowed = allowedPropPaths {
            var projected = OrderedMap()
            for (k, v) in props {
                if let subKeys = allowed[k] {
                    if subKeys.isEmpty {
                        projected[k] = v
                    } else if case .object(let obj) = v {
                        var sub = OrderedMap()
                        for sk in subKeys {
                            if let sv = obj[sk] { sub[sk] = sv }
                        }
                        projected[k] = .object(sub)
                    } else {
                        projected[k] = v
                    }
                }
            }
            filteredProps = projected
        }

        var payload = OrderedMap()
        payload["component"] = .string(component)
        payload["state"] = .object(state)
        payload["props"] = .object(filteredProps)
        if !calls.isEmpty { payload["calls"] = .object(calls) }
        if !liveEntries.isEmpty { payload["live"] = .object(liveEntries) }

        let payloadValue = LynValue.object(payload)
        try payloadValue.assertBrowserSafe()
        let json = payloadValue.toJSONString(htmlSafe: true)

        let wrapped = injectIslandAttrs(into: html)
        return "\(wrapped)<script type=\"application/json\" data-pe-state=\"\(Html.escape(id))\">\(json)</script>"
    }

    /// The state of a component inside markup the browser builds, for its first render there.
    private func wrapPlain(_ html: String) throws -> String {
        if heldState.isEmpty { return html }
        var all = OrderedMap()
        // (which of them its code reads can change with its props, so all; of a row, only the fields any of it reads)
        let read = LynFields(plan?.fields ?? [])
        for (k, v) in heldState {
            let x = try LynJson.encodeAny(v)
            all[k] = shared.contains(k) || plan?.states.contains { $0.name == k && !$0.whole.isEmpty } ?? false ? x : read.of(x)
        }
        let value = LynValue.object(all)
        try value.assertBrowserSafe()
        return inject(" data-pe-s=\"\(Html.escape(value.toJSONString()))\"", into: html)
    }

    private func injectIslandAttrs(into html: String) -> String {
        inject(" data-pe-id=\"\(Html.escape(id))\" data-pe-comp=\"\(Html.escape(component))\"", into: html)
    }

    private func inject(_ attrs: String, into html: String) -> String {
        // (by bytes: a > with a combining mark behind it, where a text begins with one, isn't Swift's character ">")
        let trimmed = Array(html.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        // Inject onto single root element if balanced, else wrap in display:contents div
        if trimmed.count > 1, trimmed[0] == UInt8(ascii: "<"), trimmed[1] != UInt8(ascii: "!"), trimmed[1] != UInt8(ascii: "/"),
           let openEnd = findOpeningTagEnd(trimmed),
           isSingleRootElement(trimmed, openEnd: openEnd) {
            let at = trimmed[openEnd - 1] == UInt8(ascii: "/") ? openEnd - 1 : openEnd
            return String(decoding: trimmed[..<at] + Array(attrs.utf8) + trimmed[at...], as: UTF8.self)
        }
        return "<div\(attrs) style=\"display:contents\">\(html)</div>"
    }

    private func findOpeningTagEnd(_ html: [UInt8]) -> Int? {
        var quote: UInt8 = 0
        for i in 1..<html.count {
            let c = html[i]
            if quote != 0 { if c == quote { quote = 0 } } else if c == UInt8(ascii: "'") || c == UInt8(ascii: "\"") { quote = c } else if c == UInt8(ascii: ">") { return i }
        }
        return nil
    }

    private func isSingleRootElement(_ html: [UInt8], openEnd: Int) -> Bool {
        // Extract root tag name
        func lower(_ b: UInt8) -> UInt8 { (0x41...0x5A).contains(b) ? b | 0x20 : b }
        let bytes = html.map(lower)
        let name = bytes[1..<openEnd].prefix { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") || $0 >= 0x80 }
        guard !name.isEmpty else { return false }
        let rootTag = String(decoding: name, as: UTF8.self)
        if Html.voidElements.contains(rootTag) || html[openEnd - 1] == UInt8(ascii: "/") {
            return openEnd == html.count - 1
        }
        let closingTag = "</\(rootTag)>"
        guard bytes.suffix(closingTag.utf8.count).elementsEqual(closingTag.utf8) else { return false }
        // Verify tag depth never drops to 0 before the final closing tag
        let openPat = Array("<\(rootTag)".utf8)
        let closePat = Array(closingTag.utf8)
        var depth = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x3C { // '<'
                if i + closePat.count <= bytes.count && Array(bytes[i..<(i + closePat.count)]) == closePat {
                    depth -= 1
                    i += closePat.count
                    if depth == 0 {
                        return i == bytes.count
                    }
                    continue
                }
                if i + openPat.count < bytes.count && Array(bytes[i..<(i + openPat.count)]) == openPat {
                    let next = bytes[i + openPat.count]
                    if next == 0x3E || next == 0x20 || next == 0x09 || next == 0x0A || next == 0x0D || next == 0x2F {
                        // Scan to '>' to check self-closing
                        var k = i + openPat.count
                        var inQ: UInt8 = 0
                        while k < bytes.count {
                            let b = bytes[k]
                            if inQ != 0 {
                                if b == inQ { inQ = 0 }
                            } else if b == 0x22 || b == 0x27 {
                                inQ = b
                            } else if b == 0x3E {
                                break
                            }
                            k += 1
                        }
                        let selfClose = k > i && k < bytes.count && bytes[k - 1] == 0x2F
                        if !selfClose { depth += 1 }
                        i = min(bytes.count, k + 1)
                        continue
                    }
                }
            }
            i += 1
        }
        return false
    }
}

/// Global registry for compiled `.lyns` components.
public enum ComponentRegistry {
    public struct Entry: Sendable {
        public let name: String
        public let renderer: @Sendable ([String: LynValue], ComponentContext) throws -> String
        public let minifiedJs: String
        public let debugJs: String?
        public let isInteractive: Bool
        public let permissions: [PermissionSpec]
        /// Its guards: @Auth hides it from others wherever it is; those of a page or a layout decide about the page
        public let attributes: HandlerAttributes
        public let propNames: [String]
        public let sourceFile: String?

        public init(
            name: String,
            renderer: @escaping @Sendable ([String: LynValue], ComponentContext) throws -> String,
            minifiedJs: String = "",
            debugJs: String? = nil,
            isInteractive: Bool = false,
            permissions: [PermissionSpec] = [],
            propNames: [String] = [],
            sourceFile: String? = nil,
            attributes: HandlerAttributes = HandlerAttributes()
        ) {
            self.attributes = attributes
            self.name = name
            self.renderer = renderer
            self.minifiedJs = minifiedJs
            self.debugJs = debugJs
            self.isInteractive = isInteractive
            self.permissions = permissions
            self.propNames = propNames
            self.sourceFile = sourceFile
        }
    }

    private struct Store {
        var entries: [String: Entry] = [:]
        var debugFlag: Bool = false
    }
    /// What the page being rendered has used so far
    private struct Session {
        var idCounter: Int = 0
        var idPrefix: String = "pe-"
        var usedScripts: [String] = []
        var usedComponents: Set<String> = []
        var hadInteractive: Bool = false
        var hadLive: Bool = false
        var hadSource: Bool = false
    }

    private static let store = Locked(Store())
    private static let session = PerRequest(Session())

    public static func reset() {
        store.withLock { $0 = Store() }
        session.clear()
    }

    public static func configure(debug: Bool) {
        store.withLock { $0.debugFlag = debug }
    }

    /// Development, for the page's helpers. Never in production (H-02).
    public static func isDebug() -> Bool {
        store.withLock { $0.debugFlag } && !Env.isProduction()
    }

    /// Source maps hold the components' source, so only the developer at this computer gets them, also in development.
    private static func showsSource() -> Bool {
        isDebug() && RequestScope.request?.isLocal == true
    }

    public static func beginRenderSession(prefix: String? = nil) {
        session.withLock { st in
            st.idCounter = 0
            st.idPrefix = prefix ?? "pe-\(LynCrypto.randomHex(3))-"
            st.usedScripts.removeAll()
            st.usedComponents.removeAll()
            st.hadInteractive = false
            st.hadLive = false
            st.hadSource = false
        }
    }

    public static func register(_ entry: Entry) {
        store.withLock { $0.entries[entry.name] = entry }
    }

    public static func get(_ name: String) -> Entry? {
        store.withLock { st in
            if let exact = st.entries[name] { return exact }
            return st.entries.values.first { $0.name.lowercased() == name.lowercased() }
        }
    }

    public static func all() -> [Entry] {
        store.withLock { $0.entries.values.sorted { $0.name < $1.name } }
    }

    public static func render(_ name: String, props: [String: LynValue] = [:]) throws -> String {
        try render(name, props: props, plain: false) { entry, ctx in try entry.renderer(props, ctx) }
    }

    /// Renders a compiled component's tag: body calls it with its typed props.
    public static func render(_ name: String, plain: Bool, body: (ComponentContext) throws -> LynNode) throws -> String {
        try render(name, props: [:], plain: plain) { _, ctx in try body(ctx).renderHtml() }
    }

    private static func render(_ name: String, props: [String: LynValue], plain: Bool, _ run: (Entry, ComponentContext) throws -> String) throws -> String {
        guard let entry = get(name) else {
            throw LynFrameworkError("Unknown component '\(name)'")
        }
        // Enforce @Permission attributes on component render
        for perm in entry.permissions where perm.enforce {
            if !Permissions.allowed(perm.key) {
                return perm.fallback
            }
        }
        if entry.attributes.authRequired {
            guard let user = Auth.user() else { return "" }
            if let ability = entry.attributes.authAbility, !Auth.can(ability, user: user) { return "" }
        }
        let id = session.withLock { st -> String in
            let next = "\(st.idPrefix)\(st.idCounter)"
            st.idCounter += 1
            return next
        }
        let ctx = ComponentContext(id: id, component: entry.name, plain: plain)
        for (k, v) in props { ctx.setProp(k, v) }
        let rawHtml = try run(entry, ctx)
        let wrapped = try ctx.wrapOutput(rawHtml)

        if !plain && (ctx.isInteractive || entry.isInteractive) {
            let debugJs = showsSource() ? entry.debugJs : nil
            session.withLock { st in
                st.hadInteractive = true
                if !ctx.liveEntries.isEmpty { st.hadLive = true }
                if !st.usedComponents.contains(entry.name) {
                    st.usedComponents.insert(entry.name)
                    let js = debugJs ?? entry.minifiedJs
                    if debugJs != nil { st.hadSource = true }
                    if !js.isEmpty { st.usedScripts.append(js) }
                }
            }
        }
        return wrapped
    }

    public static func collectRenderedAssets() -> (script: String, hasInteractive: Bool, hasLive: Bool, hasSource: Bool) {
        let debugMode = isDebug()
        return session.withLock { st in
            var fullScript = st.usedScripts.joined(separator: "\n")
            if debugMode && st.hadInteractive {
                fullScript += "\nwindow.__lyn&&(window.__lyn.islands=()=>Array.from(document.querySelectorAll('[data-pe-id]')).map(el=>({id:el.getAttribute('data-pe-id'),component:el.getAttribute('data-pe-comp'),element:el})));"
            }
            return (fullScript, st.hadInteractive, st.hadLive, st.hadSource)
        }
    }
}

/// RPC parameter declaration for strict type validation (H-24).
public enum RpcParamType: String, Sendable {
    case int, double, string, bool, array, object, any
}

public struct RpcParamSpec: Sendable {
    public let name: String
    public let type: RpcParamType
    public let optional: Bool
    public let defaultValue: LynValue?

    public init(_ name: String, type: RpcParamType = .any, optional: Bool = false, defaultValue: LynValue? = nil) {
        self.name = name
        self.type = type
        self.optional = optional
        self.defaultValue = defaultValue
    }
}

/// Server RPC Registry implementing `POST /_lyn/rpc` (single & batch up to 100),
/// exact transport security checks (H-06/H-07), strict type coercion (H-24),
/// debug redaction in production (H-02), and ServiceAuth/Mesh integration (H-18).
public enum ServerRegistry {
    public static let defaultPath = "/_lyn/rpc"
    public static let headerName = "X-Lyn-Rpc"
    public static let maxBatch = 100

    public struct Entry: Sendable {
        public let name: String
        public let params: [RpcParamSpec]
        public let attributes: HandlerAttributes
        public let handler: @Sendable ([LynValue], [String: LynValue]) throws -> LynValue
        public let sourceFile: String?
        /// Whether browsers may call it. To them, the others are unknown functions: those of the admin console, and those that
        /// no browser code of the app calls.
        public let exposed: Bool

        public init(
            name: String,
            params: [RpcParamSpec] = [],
            attributes: HandlerAttributes = HandlerAttributes(),
            sourceFile: String? = nil,
            exposed: Bool = true,
            handler: @escaping @Sendable ([LynValue], [String: LynValue]) throws -> LynValue
        ) {
            self.name = name
            self.params = params
            self.attributes = attributes
            self.sourceFile = sourceFile
            self.exposed = exposed
            self.handler = handler
        }
    }

    private struct Store {
        var entries: [String: Entry] = [:] // lowercased key -> Entry
        var maxBodyBytes: Int = Request.defaultMaxJsonBytes
        var debugFlag: Bool = false
        var guardFn: (@Sendable (String, [LynValue]) -> Bool)?
        var errorReporter: (@Sendable (Error, String) -> Void)?
        var exceptionMapper: (@Sendable (Error) -> RpcError?)?
    }

    private static let store = Locked(Store())

    public static func reset() {
        store.withLock { $0 = Store() }
    }

    public static func configure(
        maxBodyBytes: Int? = nil,
        debug: Bool? = nil,
        guard guardFn: (@Sendable (String, [LynValue]) -> Bool)? = nil,
        report: (@Sendable (Error, String) -> Void)? = nil,
        exceptionMapper: (@Sendable (Error) -> RpcError?)? = nil
    ) {
        store.withLock { st in
            if let m = maxBodyBytes { st.maxBodyBytes = max(1024, m) }
            if let d = debug { st.debugFlag = d }
            if let g = guardFn { st.guardFn = g }
            if let r = report { st.errorReporter = r }
            if let e = exceptionMapper { st.exceptionMapper = e }
        }
    }

    public static var maxBodyBytes: Int { store.withLock { $0.maxBodyBytes } }

    /// Always false in production (H-02).
    public static func isDebug() -> Bool {
        store.withLock { $0.debugFlag } && !Env.isProduction()
    }

    public static func register(_ entry: Entry) {
        store.withLock { $0.entries[entry.name.lowercased()] = entry }
    }

    public static func register(
        _ name: String,
        params: [RpcParamSpec] = [],
        attributes: HandlerAttributes = HandlerAttributes(),
        sourceFile: String? = nil,
        handler: @escaping @Sendable ([LynValue]) throws -> LynValue
    ) {
        register(Entry(name: name, params: params, attributes: attributes, sourceFile: sourceFile) { pos, _ in
            try handler(pos)
        })
    }

    public static func get(_ name: String) -> Entry? {
        store.withLock { $0.entries[name.lowercased()] }
    }

    public static func all() -> [Entry] {
        store.withLock { $0.entries.values.sorted { $0.name < $1.name } }
    }

    /// Handles `POST /_lyn/rpc` with exact transport checks matching `phpeir`.
    public static func handle(_ request: Request) -> Response {
        func rpcResponse(_ value: LynValue, status: Int, extraHeaders: [(String, String)] = []) -> Response {
            var headers = extraHeaders
            headers.append(("Content-Type", "application/json; charset=utf-8"))
            headers.append(("Cache-Control", "no-store"))
            headers.append(("X-Content-Type-Options", "nosniff"))
            return Response(status: status, headers: headers, body: value.toJSONData())
        }
        func fail(_ msg: String, status: Int, data: [String: LynValue]? = nil, extraHeaders: [(String, String)] = []) -> Response {
            var map = OrderedMap()
            map["ok"] = .bool(false)
            map["error"] = .string(msg)
            if let data { map["data"] = .object(data) }
            return rpcResponse(.object(map), status: status, extraHeaders: extraHeaders)
        }

        // 1. POST only -> 405
        Profiler.route.current = Profiler.Route(kind: "rpc", handler: "rpc")
        guard request.method == "POST" else {
            return fail("Method not allowed", status: 405, extraHeaders: [("Allow", "POST")])
        }
        // 2. Content-Type must be application/json -> 415
        guard request.baseContentType == "application/json" else {
            return fail("Content-Type must be application/json", status: 415)
        }
        // 3. X-Lyn-Rpc: 1 -> 403
        guard request.header(headerName) == "1" else {
            return fail("Missing required X-Lyn-Rpc header", status: 403)
        }
        // 4 & 5. Sec-Fetch-Site and Origin vs Host -> 403 (H-07)
        if request.isCrossSite() {
            return fail("Cross-site RPC request refused", status: 403)
        }
        // 6. Body size limit -> 413 (H-06)
        let limit = maxBodyBytes
        if request.body.count > limit {
            return fail("RPC payload exceeds \(limit) bytes", status: 413)
        }
        if let cl = request.header("content-length"), let declared = Int(cl), declared > limit {
            return fail("RPC payload exceeds \(limit) bytes", status: 413)
        }

        // 7. Propagate X-Lyn-Hop & verify ServiceAuth on isolated microservice nodes (H-18)
        let hop = Int(request.header("x-lyn-hop") ?? "0") ?? 0
        Mesh.setCurrentHop(hop)
        defer {
            Mesh.setCurrentHop(0)
            Auth.setPropagatedUser(nil)
            Request.setMeshClient(nil)
        }

        if Mesh.isIsolatedService() {
            guard let authHeader = request.header("authorization"),
                  authHeader.lowercased().hasPrefix("bearer ")
            else {
                return fail("Missing service authorization token", status: 401)
            }
            let token = String(authHeader.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            do {
                let verified = try ServiceAuth.check(token: token, rawBody: request.body, targetService: Mesh.selfName())
                if let user = verified.user { Auth.setPropagatedUser(user) }
                if let ip = verified.clientIp { Request.setMeshClient(ip) }
            } catch let err as RpcError {
                return fail(err.message, status: err.status, data: err.data)
            } catch {
                return fail("Service authentication failed", status: 500)
            }
        }

        // Parse JSON body with depth 64
        let envelope: LynValue
        do {
            envelope = try request.json(maxDepth: LynValue.maxJsonDepth)
        } catch let err as RpcError {
            return fail(err.message, status: 400)
        } catch {
            return fail("Invalid JSON payload", status: 400)
        }

        guard case .object(let envObj) = envelope else {
            return fail("RPC body must be a JSON object", status: 400)
        }

        // Batch mode
        if let batchVal = envObj["batch"] {
            guard case .array(let items) = batchVal, !items.isEmpty, items.count <= maxBatch else {
                return fail("Batch must contain 1..\(maxBatch) items", status: 400)
            }
            Profiler.route.current = Profiler.Route(kind: "rpc", handler: "batch")
            var results: [LynValue] = []
            for item in items {
                guard case .object(let itemObj) = item, let fn = itemObj["fn"]?.stringValue else {
                    results.append(.object([("ok", .bool(false)), ("error", .string("Invalid batch item")), ("status", .int(400))]))
                    continue
                }
                let rawArgs = itemObj["args"] ?? .array([])
                let outcome = invokeSingle(fn: fn, rawArgs: rawArgs, request: request, fromBrowser: !Mesh.isIsolatedService())
                if outcome.ok {
                    results.append(.object([("ok", .bool(true)), ("result", outcome.result)]))
                } else {
                    var errMap = OrderedMap([("ok", .bool(false)), ("error", .string(outcome.error ?? "RPC error")), ("status", .int(Int64(outcome.status)))])
                    if let d = outcome.data { errMap["data"] = .object(d) }
                    results.append(.object(errMap))
                }
            }
            return rpcResponse(.object([("ok", .bool(true)), ("results", .array(results))]), status: 200)
        }

        // Single call mode
        guard let fn = envObj["fn"]?.stringValue else {
            return fail("Missing 'fn' in RPC payload", status: 400)
        }
        let rawArgs = envObj["args"] ?? .array([])
        Profiler.route.current = Profiler.Route(kind: "rpc", handler: String(fn.prefix(100)))
        let outcome = invokeSingle(fn: fn, rawArgs: rawArgs, request: request, fromBrowser: !Mesh.isIsolatedService())
        if outcome.ok {
            return rpcResponse(.object([("ok", .bool(true)), ("result", outcome.result)]), status: 200)
        }
        return fail(outcome.error ?? "RPC failed", status: outcome.status, data: outcome.data)
    }

    public struct InvocationResult: Sendable {
        public let ok: Bool
        public let status: Int
        public let result: LynValue
        public let error: String?
        public let data: [String: LynValue]?
    }

    public static func invokeSingle(fn: String, rawArgs: LynValue, request: Request, fromBrowser: Bool = false) -> InvocationResult {
        // Validate function name format
        guard isValidFunctionName(fn) else {
            return InvocationResult(ok: false, status: 404, result: .null, error: "Unknown server function '\(fn)'", data: nil)
        }

        let posArgs: [LynValue]
        let namedArgs: [String: LynValue]
        switch rawArgs {
        case .array(let arr):
            posArgs = arr
            namedArgs = [:]
        case .object(let map):
            posArgs = []
            namedArgs = map.dictionary
        case .null:
            posArgs = []
            namedArgs = [:]
        default:
            return InvocationResult(ok: false, status: 400, result: .null, error: "RPC 'args' must be an array or object", data: nil)
        }

        // Check global guard with canonical name
        let entry = get(fn)
        if fromBrowser, let entry, !entry.exposed || Admin.isPrivate(entry.name, entry.attributes) {
            return InvocationResult(ok: false, status: 404, result: .null, error: "Unknown server function '\(fn)'", data: nil)
        }
        let canonicalName = entry?.name ?? fn

        if let guardFn = store.withLock({ $0.guardFn }) {
            let guardArgs = posArgs.isEmpty ? Array(namedArgs.values) : posArgs
            if !guardFn(canonicalName, guardArgs) {
                return InvocationResult(ok: false, status: 403, result: .null, error: "Forbidden", data: nil)
            }
        }

        // Isolated microservice ownership check (H-18)
        if Mesh.isIsolatedService() {
            if let svc = entry?.attributes.service, svc != Mesh.selfName() {
                return InvocationResult(ok: false, status: 403, result: .null, error: "Service '\(Mesh.selfName())' does not own '\(canonicalName)'", data: nil)
            }
        } else if let remoteService = Mesh.serviceFor(function: canonicalName, explicitService: entry?.attributes.service),
                  remoteService != Mesh.selfName(), entry == nil || Mesh.isSplit() { // (one program that isn't split runs them all)
            do {
                let remoteResult = try Mesh.call(service: remoteService, fn: canonicalName, args: rawArgs, request: request)
                return InvocationResult(ok: true, status: 200, result: remoteResult, error: nil, data: nil)
            } catch let err as RpcError {
                return InvocationResult(ok: false, status: err.status, result: .null, error: err.message, data: err.data)
            } catch {
                let msg = ErrorDetails.message(error, request) ?? "Remote service call failed"
                return InvocationResult(ok: false, status: 502, result: .null, error: msg, data: nil)
            }
        }

        guard let entry else {
            return InvocationResult(ok: false, status: 404, result: .null, error: "Unknown server function '\(fn)'", data: nil)
        }

        do {
            let (boundPos, boundNamed) = try bindAndValidateArgs(params: entry.params, positional: posArgs, named: namedArgs)
            let value = try Attributes.callForRpc(
                name: entry.name,
                attributes: entry.attributes,
                request: request,
                namedArgs: boundNamed
            ) {
                try entry.handler(boundPos, boundNamed)
            }
            try value.assertBrowserSafe()
            return InvocationResult(ok: true, status: 200, result: value, error: nil, data: nil)
        } catch let err as ValidationError {
            return InvocationResult(ok: false, status: 422, result: .null, error: err.message, data: err.rpcData)
        } catch let err as RpcError {
            return InvocationResult(ok: false, status: err.status, result: .null, error: err.message, data: err.data)
        } catch {
            if let mapped = store.withLock({ $0.exceptionMapper?(error) }) {
                return InvocationResult(ok: false, status: mapped.status, result: .null, error: mapped.message, data: mapped.data)
            }
            Profiler.failure.current = error.localizedDescription
            if let report = store.withLock({ $0.errorReporter }) { report(error, entry.name) } else { ErrorLog.report(error, at: "\(entry.name)()", source: entry.sourceFile) }
            let msg = ErrorDetails.message(error, request).map { "\(entry.name)(): \($0)" } ?? "Server function \(entry.name)() failed"
            return InvocationResult(ok: false, status: 500, result: .null, error: msg, data: nil)
        }
    }

    /// Strict argument binding & type coercion (H-24): rejects undeclared named args, excess positional args, and type mismatches.
    public static func bindAndValidateArgs(
        params: [RpcParamSpec],
        positional: [LynValue],
        named: [String: LynValue]
    ) throws -> ([LynValue], [String: LynValue]) {
        if params.isEmpty {
            if !named.isEmpty {
                throw RpcError("Unexpected named arguments for zero-parameter function", status: 400)
            }
            return (positional, [:])
        }

        var boundPos: [LynValue] = []
        var boundNamed: [String: LynValue] = [:]

        if !named.isEmpty {
            let validNames = Set(params.map(\.name))
            for k in named.keys where !validNames.contains(k) {
                throw RpcError("Unknown named argument '\(k)'", status: 400)
            }
            for param in params {
                if let raw = named[param.name] {
                    let coerced = try coerce(raw, to: param.type, paramName: param.name)
                    boundPos.append(coerced)
                    boundNamed[param.name] = coerced
                } else if let def = param.defaultValue {
                    boundPos.append(def)
                    boundNamed[param.name] = def
                } else if param.optional {
                    boundPos.append(.null)
                    boundNamed[param.name] = .null
                } else {
                    throw RpcError("Missing required argument '\(param.name)'", status: 400)
                }
            }
            return (boundPos, boundNamed)
        }

        if positional.count > params.count {
            throw RpcError("Too many arguments: expected at most \(params.count), got \(positional.count)", status: 400)
        }
        for (i, param) in params.enumerated() {
            if i < positional.count {
                let coerced = try coerce(positional[i], to: param.type, paramName: param.name)
                boundPos.append(coerced)
                boundNamed[param.name] = coerced
            } else if let def = param.defaultValue {
                boundPos.append(def)
                boundNamed[param.name] = def
            } else if param.optional {
                boundPos.append(.null)
                boundNamed[param.name] = .null
            } else {
                throw RpcError("Missing required argument '\(param.name)'", status: 400)
            }
        }
        return (boundPos, boundNamed)
    }

    private static func coerce(_ val: LynValue, to type: RpcParamType, paramName: String) throws -> LynValue {
        if case .null = val { return .null }
        switch type {
        case .any:
            return val
        case .int:
            if let i = val.int64Value { return .int(i) }
            throw RpcError("Argument '\(paramName)' must be an integer", status: 400)
        case .double:
            if let d = val.doubleValue { return .double(d) }
            throw RpcError("Argument '\(paramName)' must be a number", status: 400)
        case .string:
            if case .string = val { return val }
            throw RpcError("Argument '\(paramName)' must be a string", status: 400)
        case .bool:
            if case .bool = val { return val }
            throw RpcError("Argument '\(paramName)' must be a boolean", status: 400)
        case .array:
            if case .array = val { return val }
            throw RpcError("Argument '\(paramName)' must be an array", status: 400)
        case .object:
            if case .object = val { return val }
            throw RpcError("Argument '\(paramName)' must be an object", status: 400)
        }
    }

    private static func isValidFunctionName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 200 else { return false }
        let segments = name.split(separator: ".", omittingEmptySubsequences: false)
            .flatMap { $0.split(separator: "\\", omittingEmptySubsequences: false) }
        guard !segments.isEmpty else { return false }
        for seg in segments {
            guard let first = seg.first,
                  (first >= "a" && first <= "z") || (first >= "A" && first <= "Z") || first == "_"
            else { return false }
            if !seg.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") || $0 == "_" }) {
                return false
            }
        }
        return true
    }
}
