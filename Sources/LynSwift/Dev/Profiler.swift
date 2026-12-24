import Foundation

/// The last requests of the app in development, for Lyn Studio: what was sent and answered, the route, the user, the SQL and
/// errors, without the secrets (see `Redactor`). They are kept in the project's cache folder too, for the next start: under
/// `lyns serve` the app starts again after each change.
public final class Profiler: @unchecked Sendable {
    public static let maxEntries = 80
    public static let maxQueriesPerRequest = 50
    public static let maxBodyChars = 4096
    public static let mask = Redactor.mask

    public let storagePath: String?
    private let list: Locked<[LynValue]>
    private let isWaiting = Locked(false)
    /// Held while the file is written, so that an older list never replaces a newer one
    private let writing = NSLock()
    private let compiled = Locked<LynValue>(.null)

    public init(cacheDir: String? = nil) {
        storagePath = cacheDir.map { ($0 as NSString).appendingPathComponent("studio-profiler.json") }
        let kept = storagePath.flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? LynValue.parseJSON($0, maxDepth: 64).arrayValue }
        list = Locked(Array((kept ?? []).filter { $0["id"]?.stringValue != nil && $0["queries"]?.arrayValue != nil }.prefix(Self.maxEntries)))
    }

    /// What answered a request.
    public struct Route: Sendable {
        /// page, endpoint or rpc
        public var kind: String
        /// Its URL, with `{name}` for parameters
        public var pattern: String?
        public var handler: String
        public var params: [String: LynValue]

        public init(kind: String, pattern: String? = nil, handler: String, params: [String: LynValue] = [:]) {
            self.kind = kind; self.pattern = pattern; self.handler = handler; self.params = params
        }
    }

    /// What answers the request on this thread
    static let route = PerRequest<Route?>(nil)
    /// What went wrong in it, where the answer only says "Internal Server Error"
    static let failure = PerRequest<String?>(nil)

    public func record(request: Request, response: Response, durationMs: Double, route: Route? = nil, queries: [SqlQueryLog] = [], error: String? = nil) {
        var redactor = Redactor()
        let query = LynValue.object(request.query.mapValues { .string($0) })
        let routeParams = LynValue.object(route?.params ?? [:])
        redactor.learn(query)
        redactor.learn(routeParams)
        redactor.learn(.object(request.formFields.mapValues { .string($0) }))

        // The body: as data when it is JSON or a form, as text otherwise
        let raw = request.bodyString
        var body = LynValue.null, rpc = LynValue.null
        let isBlank = raw.allSatisfy(\.isWhitespace)
        if !isBlank, ["{", "["].contains(raw.first { !$0.isWhitespace }), let json = try? LynValue.parseJSON(raw) {
            redactor.learn(json)
            if json["fn"] != nil || json["batch"] != nil {
                rpc = redactor.call(json) { name in ServerRegistry.get(name)?.params.map(\.name) }
                rpc = redactor.clean(rpc)
                body = rpc
            } else { body = redactor.clean(json) }
        } else if !isBlank, request.baseContentType == "application/x-www-form-urlencoded" {
            body = redactor.clean(.object(request.formFields.mapValues { .string($0) }))
        } else if !isBlank {
            // (masked before it is cut: the cut could leave half a secret)
            body = .string(Redactor.cut(redactor.text(raw), Self.maxBodyChars, "… (truncated)"))
        }

        func headers(_ all: [(String, String)]) -> LynValue {
            var out = OrderedMap()
            for (k, v) in all { out[k.lowercased()] = .string(redactor.header(k, v)) }
            return .object(out)
        }
        let user = Auth.user().flatMap { u -> LynValue? in
            let shown = OrderedMap(["id", "name", "fullName", "email", "role", "status"].compactMap { k in u[k].map { (k, $0.pageSafe) } })
            return shown.isEmpty ? nil : .object(shown)
        }
        let now = Date()
        var tables: [String: [String]] = [:]
        func columns(_ table: String, of connection: String) -> [String] {
            let key = connection + "\0" + table
            if let known = tables[key] { return known }
            let found = (try? Db.connection(connection).describe(table).map(\.name)) ?? []
            tables[key] = found
            return found
        }
        let kept: [LynValue] = queries.prefix(Self.maxQueriesPerRequest).map { q in
            [
                "connection": .string(q.connection), "sql": .string(redactor.sql(q.sql)), "bindings": .array(redactor.bindings(q.sql, q.bindings) { columns($0, of: q.connection) }),
                "durationMs": .double(Self.rounded(q.durationMs)), "rows": .int(Int64(q.rowCount)), "time": .double(q.time)
            ]
        }
        add([
            "id": .string(LynCrypto.randomHex(4)), "time": .string(Self.clock(now)), "timestamp": .double(now.timeIntervalSince1970), "method": .string(request.method),
            "uri": .string(redactor.text(request.rawTarget)), "path": .string(redactor.forget(request.path)), "ip": .string(request.clientIp()), "status": .int(Int64(response.status)),
            "durationMs": .double(Self.rounded(durationMs)), "memoryMb": .double(Self.rounded(Self.memory())),
            "route": route.map { r in
                var out = OrderedMap([("kind", .string(r.kind))])
                if let p = r.pattern { out["pattern"] = .string(p) }
                out["handler"] = .string(r.handler)
                out["params"] = redactor.clean(routeParams)
                return .object(out)
            } ?? .null,
            "params": ["query": redactor.clean(query), "route": redactor.clean(routeParams), "body": body, "rpc": rpc],
            "headers": headers(request.headers.sorted { $0.key < $1.key }),
            "context": ["user": user ?? .null, "isImpersonating": .bool(Auth.isImpersonating()), "values": redactor.clean(.object(Context.snapshot()))],
            "response": [
                "status": .int(Int64(response.status)), "size": .int(Int64(response.body.count)), "headers": headers(response.headers),
                "preview": Self.preview(response, redactor)
            ],
            "queryCount": .int(Int64(queries.count)), "totalSqlMs": .double(Self.rounded(queries.reduce(0) { $0 + $1.durationMs })),
            "queries": .array(kept), "error": error.map { .string(redactor.text($0)) } ?? .null
        ])
    }

    private static func preview(_ response: Response, _ redactor: Redactor) -> LynValue {
        if response.body.isEmpty { return .null }
        let type = response.header("Content-Type")?.lowercased() ?? ""
        let first = response.body.first { $0 > 0x20 }
        if type.contains("json") || first == 0x7B || first == 0x5B, response.body.count < 1_000_000, let json = try? LynValue.parseJSON(response.body) { return redactor.clean(json) }
        if !type.isEmpty, !type.hasPrefix("text/"), !["json", "xml", "javascript", "form"].contains(where: type.contains) { return .string("\(type), \(response.body.count) bytes") }
        // (of a long page the start is enough; what is cut there is cut again after masking)
        return .string(Redactor.cut(redactor.text(String(decoding: response.body.prefix(16_384), as: UTF8.self)), 512, "…"))
    }

    private func add(_ entry: LynValue) {
        list.withLock { all in
            all.insert(entry, at: 0)
            if all.count > Self.maxEntries { all.removeLast(all.count - Self.maxEntries) }
        }
        guard storagePath != nil else { return }
        // (a busy page makes many requests: they are written together)
        let isFirst = isWaiting.withLock { waiting -> Bool in defer { waiting = true }; return !waiting }
        if isFirst { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.save() } }
    }

    /// Writes the list now. A folder that can't be written keeps nothing, and the requests stay in memory.
    func save() {
        guard let path = storagePath else { return }
        writing.lock(); defer { writing.unlock() }
        isWaiting.current = false
        try? FilePermissions.writePrivateFile(LynValue.array(list.current).toJSONData(), to: path)
    }

    /// The requests, the newest first.
    public func entries() -> [LynValue] { list.current }

    public func clear() {
        list.current = []
        save()
    }

    /// How the last build went, for Studio's overview.
    func recordCompile(durationMs: Double, compiledFiles: Int, totalFiles: Int) {
        let now = Date()
        compiled.current = [
            "durationMs": .double(Self.rounded(durationMs)), "compiledFiles": .int(Int64(compiledFiles)), "totalFiles": .int(Int64(totalFiles)),
            "time": .string(Self.clock(now)), "timestamp": .double(now.timeIntervalSince1970)
        ]
    }
    var lastCompile: LynValue { compiled.current }

    static func rounded(_ ms: Double) -> Double { (ms * 100).rounded() / 100 }

    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    /// The most memory the program has used, in megabytes.
    private static func memory() -> Double {
        #if canImport(Darwin)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576
        #else
        // VmHWM:     12345 kB
        let line = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8))?.split(separator: "\n").first { $0.hasPrefix("VmHWM:") }
        return line.flatMap { Double($0.filter(\.isNumber)) }.map { $0 / 1024 } ?? 0
        #endif
    }
}
