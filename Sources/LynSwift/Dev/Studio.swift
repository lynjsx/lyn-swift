import Foundation

/// Lyn Studio (`/_lyn/studio`), the developer's tools: the page is the same in every Lyn port, and this is its API
/// (lyn-php's docs/studio-api.md). It runs SQL, changes who is signed in and reveals secrets, so only the developer at
/// this computer gets it, never in production.
public final class Studio: @unchecked Sendable {
    public static let prefix = "/_lyn/studio"
    public static let headerName = "X-Lyn-Studio"
    public static let hostsEnv = "LYN_STUDIO_HOSTS"

    public let project: LynProject?
    public let routes: RouteTable
    public let profiler: Profiler
    public let allowedHosts: [String]
    public let guardFn: (@Sendable (Request) -> Bool)?
    public let globalMiddlewareNames: [String]
    public let adminPrefix: String?

    /// - allowedHosts: names that Studio answers to besides localhost and IP addresses (also LYN_STUDIO_HOSTS in .env)
    /// - guard: who may open it, instead of the developer at this computer
    public init(
        project: LynProject? = nil,
        routes: RouteTable,
        profiler: Profiler = Profiler(),
        allowedHosts: [String] = [],
        guard guardFn: (@Sendable (Request) -> Bool)? = nil,
        globalMiddlewareNames: [String] = [],
        adminPrefix: String? = nil
    ) throws {
        if Env.isProduction() {
            throw LynFrameworkError("Lyn Studio cannot be enabled in production (H-01)\(Env.unknownStageNote)")
        }
        self.project = project
        self.routes = routes
        self.profiler = profiler
        self.allowedHosts = allowedHosts
        self.guardFn = guardFn
        self.globalMiddlewareNames = globalMiddlewareNames
        self.adminPrefix = adminPrefix
    }

    // MARK: Who may ask

    /// Why a request to Studio or another tool for the developer (`/_lyn/hmr`) is refused, or nil: a Host that DNS
    /// rebinding could use, or a request that another site's page sent.
    public func refuseRequest(_ request: Request) -> Response? {
        if Env.isProduction() { return refusal("Lyn Studio is off in production") }
        if let e = hostError(request) { return refusal(e) }
        // (what a browser says about its own pages; "cross-site", or anything no browser sends, is refused)
        let site = request.header("sec-fetch-site")?.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).lowercased() ?? ""
        if !["", "same-origin", "same-site", "none"].contains(site) { return refusal("Lyn dev tools do not answer requests from other sites. Open the URL directly.") }
        return request.hasForeignOrigin ? refusal("Cross-origin requests to Lyn Studio are not allowed") : nil
    }

    /// Whether the visitor may use the developer's tools: the guard says so or, without one, it is this computer.
    func refuseVisitor(_ request: Request) -> Response? {
        if let guardFn { return guardFn(request) ? nil : refusal("Forbidden") }
        return LocalVisitor.isLocal(request) ? nil : refusal("Lyn Studio is restricted to localhost unless an explicit guard is configured" + LocalVisitor.reason(request))
    }

    /// Studio answers to names that nobody can point elsewhere: localhost, *.localhost, IP addresses, and those the
    /// developer allowed. With a guard, only when names are allowed.
    private func hostError(_ request: Request) -> String? {
        let allowed = Request.hostNames(allowedHosts, env: Self.hostsEnv)
        if guardFn != nil && allowed.isEmpty { return nil }
        guard let shown = request.unknownHost(allowed: allowed, local: guardFn == nil) else { return nil }
        return "Lyn Studio doesn't answer to the host name '\(shown)': only to localhost, *.localhost, IP addresses and the names you allow,"
            + " so that a page on another site can't reach it through DNS rebinding. To open Studio at this name, add \(Self.hostsEnv)=\(shown) to .env"
            + " (or pass allowedHosts to app.enableStudio())."
    }

    private func refuseCall(_ request: Request) -> Response? { request.foreignCall(header: Self.headerName, to: "Lyn Studio").map { refusal($0) } }

    private func refusal(_ message: String, _ status: Int = 403) -> Response { Response.json(["error": .string(message)], status: status) }

    // MARK: Answers

    public func handle(_ request: Request) -> Response {
        let answer = answer(request)
        // (a demo's page has headers of its own)
        if answer.header("Content-Security-Policy") != nil { return answer }
        return answer.withHeader("Cache-Control", "no-store").withHeader("X-Content-Type-Options", "nosniff")
            .withHeader("X-Frame-Options", "DENY").withHeader("Referrer-Policy", "no-referrer")
    }

    private func answer(_ request: Request) -> Response {
        if let refused = refuseRequest(request) ?? refuseVisitor(request) { return refused }
        store?.renew() // (Studio is in use: mails and runs are kept for the next day)
        let sub = String(request.path.dropFirst(Self.prefix.count))
        if sub.isEmpty || sub == "/" { return Response.html(SharedPages.studio()) }
        guard sub.hasPrefix("/api/") else { return Response.text("Not Found", status: 404) }
        let action = String(sub.dropFirst(5))
        do {
            if let run = reads[action] { return Response.json(try run(request)) }
            if let run = changes[action] {
                guard request.method == "POST" else { return Response.json(["error": "Method Not Allowed"], status: 405, headers: [("Allow", "POST")]) }
                if let refused = refuseCall(request) { return refused }
                return Response.json(try run(JsonBody(request)))
            }
            switch action {
            // An <img> or <script> on any page can send a GET to 127.0.0.1. These hold what the app sent to people:
            case "live": return refuseCall(request) ?? Response.json(live())
            case "mail": return refuseCall(request) ?? Response.json(mail())
            case "mail/message": return try refuseCall(request) ?? Response.json(mailMessage(request))
            // These get code from GitHub, and the demo runs it:
            case "ui/remote": return try refuseCall(request) ?? Response.json(remote(request))
            case "ui/remote/preview": return try refuseCall(request) ?? Response.json(remotePreview(request))
            case "ui/remote/demo": return remoteDemo(request)
            default: return refusal("Unknown studio endpoint", 404)
            }
        } catch let e as RpcError {
            return refusal(Mask.message(e.message), e.status) // what is wrong with the request
        } catch let e as CompileError {
            return refusal(Mask.message("\(e.file.isEmpty ? "" : "\(shown(e.file)):\(e.line): ")\(e.message)"), 500)
        } catch {
            return refusal(Mask.message(error), 500)
        }
    }

    private typealias Read = (Request) throws -> LynValue
    private typealias Change = (JsonBody) throws -> LynValue

    private var reads: [String: Read] {
        [
            "overview": { _ in try self.overview() }, "routes": { _ in self.routeList() }, "graph": { _ in try self.theProject().graph() },
            "services": { _ in self.services() }, "middlewares": { _ in self.middlewares() },
            "impersonation": { _ in LynValue.object(self.identity() + [("accounts", .array(try Auth.accounts(limit: 50).map { LynValue.object($0).pageSafe }))]) },
            "db/connections": { _ in self.connections() }, "schedules": { _ in self.schedules() },
            "db/tables": { try self.tables(self.connection($0)) }, "db/rows": { try self.rows($0, self.connection($0)) }, "migrations": { try self.migrations(self.connection($0)) },
            "queue": { _ in try self.queue() }, "cache": { _ in self.cache() }, "profiler": { _ in ["entries": .array(self.profiler.entries())] },
            "ui/catalog": { _ in try self.catalog() }, "diagnostics": { _ in try self.diagnostics() }
        ]
    }

    private var changes: [String: Change] {
        [
            "impersonation/start": { try self.impersonate($0) },
            "impersonation/stop": { _ in Auth.stopImpersonating(); return LynValue.object([("ok", true)] + self.identity()) },
            "env/reveal": { try self.reveal($0) }, "db/query": { try self.query($0, self.connection($0)) },
            "migrations/run": { try self.migrate(self.connection($0), back: false) }, "migrations/rollback": { try self.migrate(self.connection($0), back: true) },
            "live/send": { try self.liveSend($0) }, "schedules/run": { try self.runTask($0) }, "mail/clear": { _ in self.store?.clearMails(); return ["ok": true] },
            "queue/work": { try self.work($0) }, "queue/retry": { try self.retry($0) }, "queue/forget": { try self.forget($0) },
            "cache/forget": { body in
                let key = try body.text("key")
                if key.isEmpty { throw RpcError("Missing key", status: 422) }
                let kept = Cache.store
                if let kept = kept as? any CacheDropping { try kept.drop(key) } else { kept.forget(key) }
                return ["ok": true]
            },
            "cache/flush": { _ in
                let kept = Cache.store
                if let kept = kept as? any CacheDropping { try kept.dropAll() } else { kept.flush() }
                return ["ok": true]
            },
            "profiler/clear": { _ in self.profiler.clear(); return ["ok": true] },
            "ui/remote/install": { try self.remoteInstall($0) }, "ui/add": { try self.add($0) }, "ui/crud": { try self.crud($0) },
            "ui/export": { try self.export($0) }, "ui/install": { try self.install($0) }
        ]
    }

    private func theProject() throws -> LynProject {
        guard let project else { throw RpcError("Studio has no project to read: start the app with `lyns serve`", status: 409) }
        return project
    }

    /// A path in the project, as the page shows it.
    private func shown(_ path: String) -> String { project?.relativePath(path) ?? path }

    // MARK: Overview, routes, middleware

    private func overview() throws -> LynValue {
        let start = Date()
        let source = project?.source()
        let refreshMs = Profiler.rounded(Date().timeIntervalSince(start) * 1000)
        if let source, profiler.lastCompile.isNull { profiler.recordCompile(durationMs: source.durationMs, compiledFiles: source.files.count, totalFiles: source.paths.count) }
        else if let source, source.changed > 0, refreshMs >= Profiler.rounded(source.durationMs) { profiler.recordCompile(durationMs: source.durationMs, compiledFiles: source.changed, totalFiles: source.paths.count) }
        // What the program registered itself counts too
        let known = Set(source?.components.map(\.name) ?? [])
        let others = ComponentRegistry.all().filter { !known.contains($0.name) && $0.sourceFile.map { !FileManager.default.fileExists(atPath: $0) } ?? true }
        let components = known.count + others.count
        let interactive = (source?.components.filter(\.isInteractive).count ?? 0) + others.filter(\.isInteractive).count
        let entries = profiler.entries()
        // This is what Studio asks for first, so a database that can't be reached is no error here
        let tables = Db.isConnected() ? try? Db.connection().tableNames().count : nil
        return [
            "root": .string(project?.rootDir ?? FileManager.default.currentDirectoryPath),
            "navigation": .string(routes.navigationMode == "mpa" ? "mpa" : "spa"),
            "filesCount": .int(Int64(source?.paths.count ?? 0)),
            "componentsCount": .int(Int64(components)), "interactiveComponentsCount": .int(Int64(interactive)), "staticComponentsCount": .int(Int64(components - interactive)),
            "pagesCount": .int(Int64(routes.pages.count)), "endpointsCount": .int(Int64(routes.endpoints.count)), "serverFunctionsCount": .int(Int64(serverFunctions().count)),
            "dbConnected": .bool(tables != nil), "dbDriver": Db.driver(of: "default").map { .string($0) } ?? .null, "tablesCount": .int(Int64(tables ?? 0)),
            "recentRequests": .int(Int64(entries.count)),
            "recentErrors": .int(Int64(entries.filter { ($0["status"]?.intValue ?? 0) >= 500 || !($0["error"] ?? .null).isNull }.count)),
            "lastCompile": profiler.lastCompile, "refreshMs": .double(refreshMs),
            // A secret's middle is hidden here; its full value is only sent by env/reveal
            "env": .array(Env.partlyMasked().map { ["key": .string($0.key), "value": .string($0.value), "masked": .bool($0.masked)] }),
            "framework": PortInfo.framework(project?.config.fileExtension), "features": .array(PortInfo.studioFeatures.map { .string($0) }), "text": PortInfo.json(PortInfo.studioText)
        ]
    }

    private struct Function { let name: String, path: String, line: Int, callers: [String], types: [(name: String, type: String, optional: Bool)], returns: String; let attributes: HandlerAttributes }

    /// The functions that browser code calls: from the source, and those that the program registered itself.
    private func serverFunctions() -> [Function] {
        var out: [String: Function] = [:]
        for f in project?.source().serverFunctions ?? [] {
            let d = f.function.decl
            out[f.function.name] = Function(
                name: f.function.name, path: f.file, line: f.function.sourceLine, callers: f.callers,
                types: d.params.map { ($0.name, $0.typeText, $0.defaultText != nil || $0.type.isOptional) }, returns: d.returnText, attributes: f.function.attributes
            )
        }
        for e in ServerRegistry.all() where e.exposed && out[e.name] == nil && !Admin.isPrivate(e.name, e.attributes) {
            out[e.name] = Function(name: e.name, path: e.sourceFile.map(shown) ?? "", line: 0, callers: [], types: e.params.map { ($0.name, Self.swift($0.type), $0.optional) }, returns: "", attributes: e.attributes)
        }
        return out.values.sorted { $0.name < $1.name }
    }

    private static func swift(_ type: RpcParamType) -> String {
        switch type {
        case .int: return "Int"
        case .double: return "Double"
        case .string: return "String"
        case .bool: return "Bool"
        case .array: return "[LynValue]"
        case .object: return "[String: LynValue]"
        case .any: return "LynValue"
        }
    }

    private static func strings(_ list: [String]) -> LynValue { .array(list.map { .string($0) }) }

    private func routeList() -> LynValue {
        [
            "pages": .array(routes.pages.map { ["method": "GET", "path": .string($0.path), "component": .string($0.componentName), "layouts": Self.strings($0.layouts), "attributes": Self.strings($0.attributes.describe())] }),
            "endpoints": .array(routes.endpoints.map { e in
                [
                    "method": .string(e.method), "path": .string(e.path), "function": .string(e.name), "attributes": Self.strings(e.attributes.describe()),
                    "params": .array(e.params.map { ["name": .string($0.name), "type": .string(Self.swift($0.type)), "optional": .bool($0.optional)] })
                ]
            }),
            "serverFunctions": .array(serverFunctions().map { f in
                [
                    "function": .string(f.name), "path": .string(f.path), "line": .int(Int64(f.line)), "callers": Self.strings(f.callers),
                    "signature": .string("\(f.name)(\(f.types.map { "\($0.name): \($0.type)" }.joined(separator: ", ")))\(f.returns.isEmpty || f.returns == "Void" ? "" : " -> \(f.returns)")"),
                    "attributes": Self.strings(f.attributes.describe()),
                    "params": .array(f.types.map { ["name": .string($0.name), "type": .string($0.type), "optional": .bool($0.optional)] })
                ]
            })
        ]
    }

    private func middlewares() -> LynValue {
        func row(_ kind: String, _ method: String, _ target: String, _ symbol: String, _ a: HandlerAttributes) -> LynValue {
            ["kind": .string(kind), "method": .string(method), "target": .string(target), "symbol": .string(symbol), "middlewares": Self.strings(a.describe()), "protected": .bool(a.authRequired)]
        }
        return [
            "global": Self.strings(globalMiddlewareNames), "builtin": PortInfo.builtinMiddleware,
            "routes": .array(
                routes.pages.map { row("page", "GET", $0.path, $0.componentName, $0.attributes) }
                    + routes.endpoints.map { row("endpoint", $0.method, $0.path, $0.name, $0.attributes) }
                    + serverFunctions().map { row("rpc", "RPC", $0.name + "()", $0.name, $0.attributes) }
            )
        ]
    }

    private func services() -> LynValue {
        let isSigned = ["INTERNAL_SERVICE_KEY", "LYN_SERVICE_SIGNING_KEY"].contains { !(Env.get($0) ?? "").isEmpty }
        return ["self": .string(Mesh.selfName()), "services": .array(Mesh.services().map { s in
            [
                "name": .string(s.name), "url": .string(s.urls.first ?? ""), "urls": Self.strings(s.urls), "replicas": .int(Int64(s.urls.count)), "prefixes": Self.strings(s.prefixes),
                "timeoutSeconds": .double(s.timeout), "retries": .int(Int64(s.retries)), "signed": .bool(isSigned)
            ]
        })]
    }

    private func diagnostics() throws -> LynValue {
        let source = try theProject().source()
        var found: [String: Int] = [:]
        for path in source.paths { found[shown(path)] = 0 }
        for p in source.problems { found[shown(p.file), default: 0] += 1 } // (also lyn.json)
        // (its check knows errors only)
        return [
            "files": .int(Int64(source.paths.count)),
            "checked": .array(found.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { ["file": .string($0.key), "errors": .int(Int64($0.value)), "warnings": 0] }),
            "problems": .array(source.problems.map { ["message": .string($0.message), "file": .string(shown($0.file)), "line": .int(Int64($0.line)), "column": .int(Int64($0.column))] })
        ]
    }

    // MARK: Who is signed in, .env

    private func identity() -> [(String, LynValue)] {
        [
            ("currentUser", Auth.user().map { LynValue.object($0).pageSafe } ?? .null), ("isImpersonating", .bool(Auth.isImpersonating())),
            ("impersonatorId", Auth.impersonatorId().pageSafe)
        ]
    }

    private func impersonate(_ body: JsonBody) throws -> LynValue {
        let id = try body.id(), email = try body.trimmed("email")
        if id == nil && email.isEmpty { throw RpcError("Specify an account id or email to impersonate", status: 400) }
        _ = try Auth.accounts(limit: 1) // (a database that can't be read isn't "no such account")
        // Nothing about the session changes before there is an account to change to
        guard let account = id.map({ Auth.account(id: $0.coercedString) }) ?? Auth.account(email: email) else {
            throw RpcError("No account with \(id.map { "the id '\($0.coercedString)'" } ?? "the email '\(email)'")", status: 404)
        }
        guard Auth.canImpersonate() else {
            throw RpcError("The app decides itself who is signed in (a stateless token), so Studio can't switch the account.", status: 409)
        }
        Auth.impersonate(account)
        return LynValue.object([("ok", true)] + identity())
    }

    private func reveal(_ body: JsonBody) throws -> LynValue {
        let key = try body.text("key")
        guard !key.isEmpty, let value = Env.loaded(key) else { throw RpcError("Unknown .env variable", status: 404) }
        return ["key": .string(key), "value": .string(value)]
    }

    // MARK: Database

    private func database(_ name: String = "default") throws -> DbConnection {
        guard Db.isConnected(name) else { throw RpcError("Database is not connected", status: 400) }
        return try Db.connection(name)
    }

    /// The connection a request names, exactly as the app registered it; the default one when it names none.
    private func connection(_ request: Request) throws -> String { try connection(named: request.query["connection"] ?? "") }
    private func connection(_ body: JsonBody) throws -> String { try connection(named: body.text("connection")) }
    private func connection(named given: String) throws -> String {
        if given.isEmpty { return "default" }
        guard let name = Db.connectionNames().first(where: { $0.utf8.elementsEqual(given.utf8) }) else { throw RpcError("No connection is called \"\(Mask.cut(given, 100))\"", status: 404) }
        return name
    }

    private func connections() -> LynValue {
        let names = Db.connectionNames()
        return ["default": names.contains("default") ? "default" : .null, "connections": .array(names.map { ["name": .string($0), "driver": Db.driver(of: $0).map { .string($0) } ?? .null] })]
    }

    private func columns(_ db: DbConnection, _ table: String) throws -> LynValue {
        .array(try db.describe(table).map { ["name": .string($0.name), "type": .string($0.type), "nullable": .bool($0.nullable), "default": $0.fallback.isNull ? .null : .string($0.fallback.coercedString), "pk": .bool($0.isKey)] })
    }

    private func tables(_ connection: String) throws -> LynValue {
        guard Db.isConnected(connection) else { return ["connected": false, "tables": []] }
        let db = try Db.connection(connection)
        return ["connected": true, "driver": .string(db.dialect.rawValue), "tables": .array(try db.tableNames().map { name in
            do {
                // (another database than the app's own can have tables of billions: they aren't counted)
                let count = connection == "default" ? try db.query("SELECT COUNT(*) AS n FROM \(DbConnection.quoted(name))").first?["n"] ?? 0 : .null
                return ["name": .string(name), "rows": count.pageSafe, "columns": try columns(db, name)]
            } catch {
                // One that can't be read doesn't hide the others
                return ["name": .string(name), "rows": .null, "columns": [], "error": .string(Mask.message(error))]
            }
        })]
    }

    private func rows(_ request: Request, _ connection: String) throws -> LynValue {
        let db = try database(connection)
        guard let table = request.query["table"], try db.tableNames().contains(table) else { throw RpcError("Unknown table", status: 404) }
        func number(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int { min(range.upperBound, max(range.lowerBound, Int(request.query[key] ?? "") ?? fallback)) }
        let page = number("page", 1, 1...1_000_000_000), per = number("perPage", 25, 1...100)
        let from = DbConnection.quoted(table)
        let total = try db.query("SELECT COUNT(*) AS n FROM \(from)").first?["n"]?.intValue ?? 0
        let listing = try db.readOnly("SELECT * FROM \(from) LIMIT ? OFFSET ?", [.int(Int64(per)), .int(Int64((page - 1) * per))], keep: per)
        return [
            "items": .array(listing.rows.map(\.pageSafe)), "total": .int(Int64(total)), "page": .int(Int64(page)), "perPage": .int(Int64(per)),
            "lastPage": .int(Int64(max(1, (total + per - 1) / per))), "hasMore": .bool(page * per < total), "columns": try columns(db, table)
        ]
    }

    /// How long a statement of the SQL Runner may take: the app's requests wait for their turn on the same connection
    static let sqlSeconds = Locked(5.0)

    private func query(_ body: JsonBody, _ connection: String) throws -> LynValue {
        let db = try database(connection)
        let sql = try body.trimmed("sql"), mayWrite = try body.flag("allowWrite")
        if sql.isEmpty { throw RpcError("SQL query is required", status: 400) }
        let problem = SqlGuard.problem(sql)
        if let problem, !mayWrite { throw RpcError("Not run, because \(problem). To run it anyway, enable \"Allow write queries\"", status: 403) }
        let start = Date()
        func ms() -> LynValue { .double(Profiler.rounded(Date().timeIntervalSince(start) * 1000)) }
        if problem == nil {
            let read = try db.within(seconds: Self.sqlSeconds.current) { try db.readOnly(sql, keep: 200) }
            return ["type": "select", "rows": .array(read.rows.map(\.pageSafe)), "count": .int(Int64(read.count)), "durationMs": ms()]
        }
        return ["type": "statement", "affected": .int(Int64(try db.executeTyped(sql, seconds: Self.sqlSeconds.current))), "durationMs": ms()]
    }

    private func migrationsDir() throws -> String { try theProject().config.migrationsDir }

    private func migrationList(_ connection: String) throws -> LynValue {
        .array(try Migrator.status(directory: migrationsDir(), connection: connection).map {
            ["migration": .string($0.name), "status": $0.ran ? "ran" : "pending", "batch": $0.batch.map { .int(Int64($0)) } ?? .null, "ran_at": $0.ranAt.map { .string($0) } ?? .null]
        })
    }

    private func migrations(_ connection: String) throws -> LynValue {
        guard Db.isConnected(connection) else { return ["connected": false, "migrations": []] }
        return ["connected": true, "directory": .string(try migrationsDir()), "runnable": true, "migrations": try migrationList(connection)]
    }

    /// (Migrations are files of SQL: each statement goes to the connection that they run on, and none to another.)
    private func migrate(_ connection: String, back: Bool) throws -> LynValue {
        _ = try database(connection)
        let done = try back ? Migrator.rollback(directory: migrationsDir(), steps: 1, connection: connection) : Migrator.migrate(directory: migrationsDir(), connection: connection)
        return ["ok": true, back ? "rolledBack" : "applied": Self.strings(done), "migrations": try migrationList(connection)]
    }

    // MARK: Queue and cache

    private func queue() throws -> LynValue {
        guard Db.isConnected() else { return ["connected": false, "initialized": false, "stats": .null, "jobs": [], "failed": [], "progress": []] }
        let there = Set(try Db.connection().tableNames()), known = Mask.known()
        func masked(_ v: LynValue?) -> LynValue { v?.stringValue.map { .string(Mask.secrets($0, known: known)) } ?? v ?? .null }
        guard there.contains("_lyn_jobs") else {
            return ["connected": true, "initialized": false, "stats": ["pending": 0, "delayed": 0, "reserved": 0, "failed": 0, "queues": [:]], "jobs": [], "failed": [], "progress": []]
        }
        func json(_ v: LynValue?) -> LynValue { v?.stringValue.flatMap { try? LynValue.parseJSON($0) } ?? v ?? .null }
        func text(_ v: LynValue?) -> LynValue { v.map { $0.isNull ? "" : .string($0.coercedString) } ?? "" }
        let jobs: [LynValue] = try Db.query("SELECT * FROM _lyn_jobs ORDER BY id DESC LIMIT 50").map { r in
            [
                "id": r["id"] ?? .null, "queue": r["queue"] ?? "", "name": r["name"] ?? "", "payload": json(r["payload"]), "attempts": r["attempts"] ?? 0, "maxAttempts": r["max_attempts"] ?? 0,
                "priority": r["priority"] ?? 0, "availableAt": r["available_at"] ?? 0, "reservedAt": r["reserved_at"] ?? .null, "reservedBy": r["reserved_by"] ?? .null,
                "uniqueKey": r["unique_key"] ?? .null, "lastError": masked(r["last_error"]), "createdAt": r["created_at"] ?? 0
            ]
        }
        let failed: [LynValue] = try Queue.lastFailed(50).map { r in
            [
                "id": r["id"] ?? .null, "queue": r["queue"] ?? "", "name": r["name"] ?? "", "payload": text(r["payload"]), "attempts": r["attempts"] ?? 0,
                "exception_class": text(r["exception_class"] ?? r["exception"]), "error_message": masked(text(r["error_message"] ?? r["error"])), "trace": masked(r["trace"]), "failed_at": r["failed_at"] ?? 0
            ]
        }
        let progress: [LynValue] = !there.contains("_lyn_job_progress") ? [] : try Db.query("SELECT * FROM _lyn_job_progress ORDER BY updated_at DESC, id DESC LIMIT 25").map { r in
            [
                "jobId": r["job_id"] ?? .null, "queue": r["queue"] ?? "", "name": r["name"] ?? "", "status": r["status"] ?? "", "progress": r["progress"] ?? 0, "message": masked(text(r["message"])),
                "result": json(r["result"]), "error": masked(r["error"]), "updatedAt": r["updated_at"] ?? 0
            ]
        }
        return ["connected": true, "initialized": true, "stats": .object(try Queue.counts()), "jobs": .array(jobs.map(\.pageSafe)), "failed": .array(failed.map(\.pageSafe)), "progress": .array(progress.map(\.pageSafe))]
    }

    private func work(_ body: JsonBody) throws -> LynValue {
        _ = try database()
        var queues = try body.trimmed("queue").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if queues.isEmpty { queues = try Queue.counts()["queues"]?.objectValue?.map(\.0) ?? [] }
        let most = try body.number("maxJobs", default: 25, in: 1...100)
        let done = try Queue.work(queues: queues.isEmpty ? ["default"] : queues, maxJobs: most)
        return ["ok": true, "processed": .int(Int64(done)), "stats": .object(try Queue.counts())]
    }

    private func failedJob(_ body: JsonBody) throws -> Int64 {
        guard let id = try body.rowId() else { throw RpcError("Specify a failed job id or all=true", status: 400) }
        return id
    }
    private func isGone(_ id: Int64) -> RpcError { RpcError("There is no failed job \(id): it was retried or removed already", status: 404) }

    private func retry(_ body: JsonBody) throws -> LynValue {
        _ = try database()
        if try body.flag("all") { return ["ok": true, "retried": .int(Int64(try Queue.retryFailed())), "stats": .object(try Queue.counts())] }
        let id = try failedJob(body)
        guard let new = try Queue.retry(id) else { throw isGone(id) }
        return ["ok": true, "retried": 1, "jobId": LynValue.int(new).pageSafe, "stats": .object(try Queue.counts())]
    }

    private func forget(_ body: JsonBody) throws -> LynValue {
        _ = try database()
        if try body.flag("all") { return ["ok": true, "removed": .int(Int64(try Queue.forgetAllFailed())), "stats": .object(try Queue.counts())] }
        let id = try failedJob(body)
        guard try Queue.forgetFailed(id: id) > 0 else { throw isGone(id) }
        return ["ok": true, "removed": 1, "stats": .object(try Queue.counts())]
    }

    /// The keys of the cache, not the values: those may be what one visitor saw.
    private func cache() -> LynValue {
        let store = Cache.store, listing = store as? any CacheListing
        var entries: [LynValue] = [], problem = LynValue.null
        do { entries = try listing?.entries(limit: 200).map { ["key": .string($0.key), "bytes": .int(Int64($0.bytes)), "expiresAt": $0.expiresAt.map { .int(Int64($0)) } ?? .null] } ?? [] } catch { problem = .string(Mask.message(error)) }
        return ["store": .string("\(type(of: store))"), "listed": .bool(listing != nil), "entries": .array(entries), "now": .int(Int64(Date().timeIntervalSince1970)), "error": problem]
    }

    // MARK: UI kit

    private func target(_ project: LynProject) -> [(String, LynValue)] {
        [("componentsDir", .string(project.config.componentsDir)), ("componentsNamespace", .string(namespace(project)))]
    }
    /// The module that lyn.json gives the folder for components. (A project's files are one module, so it is only a name.)
    private func namespace(_ project: LynProject) -> String { project.moduleName(for: project.path(project.config.componentsDir) + "/a.\(SourceFile.extensions[0])") }

    private func has(_ project: LynProject, _ name: String) -> LynValue {
        .bool(FileManager.default.fileExists(atPath: SourceFile.target(project.path(project.config.componentsDir), name, project.config.fileExtension)))
    }

    private func made(_ project: LynProject, _ path: String) -> LynValue {
        ["ok": true, "path": .string(project.relativePath(path)), "namespace": .string(namespace(project))]
    }

    private func catalog() throws -> LynValue {
        let project = try theProject()
        let tables = Db.isConnected() ? (try? Db.connection().tableNames().filter { !CrudPage.isFrameworks($0) }) ?? [] : []
        return .object(target(project) + [
            ("catalog", .array(UiKit.catalog().map { ["name": .string($0.name), "version": .string($0.version), "category": .string($0.category), "description": .string($0.description), "tags": Self.strings($0.tags), "installed": has(project, $0.name)] })),
            ("tables", Self.strings(tables)), ("files", Self.strings(project.discoverSourceFiles().map(project.relativePath).sorted()))
        ])
    }

    private func add(_ body: JsonBody) throws -> LynValue {
        let name = try body.trimmed("name"), force = try body.flag("force")
        if name.isEmpty { throw RpcError("Component name is required", status: 400) }
        let project = try theProject()
        return made(project, try UiKit.add(name, toProjectDir: project.rootDir, force: force))
    }

    private func crud(_ body: JsonBody) throws -> LynValue {
        let model = try body.trimmed("model"), fields = try body.trimmed("fields")
        let isVirtual = try body.flag("virtual"), needsAuth = try !body.has("auth") || body.flag("auth"), force = try body.flag("force")
        if model.isEmpty { throw RpcError("Model or table name is required", status: 400) }
        let project = try theProject()
        // (the accounts are for admins, whatever the box says)
        let made = try UiKit.generateWithTable(model: model, fields: CrudPage.fields(fields), in: project, isPublic: !needsAuth, guardsAccounts: true, virtual: isVirtual, force: force), page = made.page
        // Who may open it, and what is left to do, stand in `mode`: the answer has the same keys in every port
        let access = switch page.access { case .signedIn: ""; case .admins: ", for admins only"; case .everyone: ", which everyone can open and change: put @Auth on it before others can reach the app" }
        let migration = (made.migration ?? made.waiting).map { ", with the migration \(project.relativePath($0)) to run" } ?? ""
        let out = OrderedMap([
            ("ok", true), ("path", .string(project.relativePath(page.file))), ("component", .string(page.component)), ("table", .string(page.table)), ("route", .string(page.path)),
            ("mode", .string((isVirtual ? "VirtualList" : "Paginated DataTable") + access + migration))
        ])
        return .object(out)
    }

    private func export(_ body: JsonBody) throws -> LynValue {
        let given = String(try body.trimmed("file").drop { $0 == "/" || $0 == "\\" })
        if given.isEmpty || given.contains("..") { throw RpcError("Valid project .lyns or .lswift file is required", status: 400) }
        let project = try theProject()
        let known = Set(project.discoverSourceFiles().compactMap(Files.real))
        guard let root = Files.real(project.rootDir), !given.contains("\0"), let file = Files.real((project.rootDir as NSString).appendingPathComponent(given)),
              SourceFile.isSource(file), file.hasPrefix(root + "/"), known.contains(file) else {
            throw RpcError("Only .lyns and .lswift files inside configured project sources can be exported", status: 404)
        }
        let name = try body.trimmed("name"), version = try body.trimmed("version"), description = try body.trimmed("description")
        let bundle = try UiKit.bundle(
            file, name: name.isEmpty ? nil : name, version: version.isEmpty ? "1.0.0" : version, author: try body.trimmed("author"), description: description.isEmpty ? nil : description, project: project
        )
        return ["ok": true, "bundle": .object(bundle)]
    }

    private func install(_ body: JsonBody) throws -> LynValue {
        let bundle = try body.trimmed("bundle"), force = try body.flag("force")
        if bundle.isEmpty { throw RpcError("Paste a .lyn-ui.json bundle to install", status: 400) }
        let project = try theProject()
        return made(project, try UiKit.install(bundle, in: project, force: force))
    }

    // MARK: Online Explorer

    private func source(_ request: Request) -> (repo: String, branch: String) {
        func text(_ key: String, _ fallback: String) -> String {
            let given = request.query[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return given.isEmpty ? fallback : given
        }
        return (text("repo", RemoteRegistry.defaultRepo), text("branch", RemoteRegistry.defaultBranch))
    }

    private func remote(_ request: Request) throws -> LynValue {
        let project = try theProject(), from = source(request)
        var list = try RemoteRegistry.list(repo: from.repo, branch: from.branch, cacheDir: project.cacheDir, refresh: request.query["refresh"] == "1")
        list["items"] = .array((list["items"]?.arrayValue ?? []).map { item in
            var item = item
            item["installed"] = has(project, item["name"]?.stringValue ?? "")
            return item
        })
        for (k, v) in target(project) { list[k] = v }
        return .object(list)
    }

    private func remotePreview(_ request: Request) throws -> LynValue {
        let file = request.query["file"]?.trimmingCharacters(in: .whitespaces) ?? "", from = source(request)
        if file.isEmpty { throw RpcError("File parameter is required", status: 400) }
        let f = try RemoteRegistry.preview(file, repo: from.repo, branch: from.branch)
        return [
            "file": .string(f.file), "kind": .string(f.kind), "source": .string(f.source), "bundle": f.bundle ?? .null, "repo": .string(f.repo), "branch": .string(f.branch),
            "commit": .string(f.commit), "url": .string(f.url), "sha256": .string(f.sha256)
        ]
    }

    /// A page for Studio's frame, which can't send a header: the browser has to say that the request came from the same origin.
    /// Without that (an old browser, or a script) it is refused, because it runs code.
    private func remoteDemo(_ request: Request) -> Response {
        func text(_ message: String, _ status: Int) -> Response { Response.text(message, status: status, headers: RemoteDemo.headers) }
        guard request.header("sec-fetch-site")?.lowercased() == "same-origin" else {
            return text("Lyn Studio only shows this page inside Studio itself (it needs a browser that sends Sec-Fetch-Site: same-origin).", 403)
        }
        if request.hasForeignOrigin { return text("Cross-origin requests to Lyn Studio are not allowed", 403) }
        let file = request.query["file"]?.trimmingCharacters(in: .whitespaces) ?? "", demo = request.query["demo"]?.trimmingCharacters(in: .whitespaces) ?? "", from = source(request)
        if file.isEmpty || demo.isEmpty { return text("Both file and demo parameters are required", 400) }
        do {
            let project = try theProject()
            let component = try RemoteRegistry.preview(file, repo: from.repo, branch: from.branch)
            let example = try RemoteRegistry.preview(demo, repo: from.repo, branch: component.commit)
            let page = try RemoteDemo.page(component: component.source, demo: example.source, title: RemoteRegistry.baseName(file) + " Demo", project: project, scratch: demoScratch)
            return Response(status: 200, headers: [("Content-Type", "text/html; charset=utf-8")] + RemoteDemo.headers, body: Data(page.utf8))
        } catch {
            return text(Mask.message(error), 500)
        }
    }
    /// Where demos are compiled: with the app itself (the tests' apps share a folder)
    var demoScratch: String?

    private func remoteInstall(_ body: JsonBody) throws -> LynValue {
        let file = try body.trimmed("file"), repo = try body.trimmed("repo"), branch = try body.trimmed("branch"), force = try body.flag("force")
        if file.isEmpty { throw RpcError("Component file is required", status: 400) }
        // The commit that the user looked at, not whatever the branch is at by now
        let commit = try body.text("commit")
        if !commit.isEmpty && (!RemoteRegistry.isCommit(commit) || commit != commit.lowercased()) { throw RpcError("\"commit\" must be a full commit id (40 or 64 hexadecimal digits)", status: 422) }
        let project = try theProject()
        let done = try RemoteRegistry.install(
            file, repo: repo.isEmpty ? RemoteRegistry.defaultRepo : repo, branch: branch.isEmpty ? RemoteRegistry.defaultBranch : branch, commit: commit.isEmpty ? nil : commit, in: project, force: force
        )
        return .object([
            ("ok", true), ("path", .string(project.relativePath(done.path))), ("namespace", .string(namespace(project))), ("commit", .string(done.commit)), ("sha256", .string(done.sha256))
        ])
    }
}
