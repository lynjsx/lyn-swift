import Foundation

/// Lyn Studio (`/_lyn/studio`): dev-only management dashboard with full H-01 hardening
/// (production block, raw peer loopback, Host DNS-rebinding check, Sec-Fetch-Site/Origin CSRF check,
/// X-Lyn-Studio header for mutations), exact `phpeir` charcoal+indigo Dark/Light SPA UI, 7 tabs, and all APIs.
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
            throw LynFrameworkError("Lyn Studio cannot be enabled in production (H-01)")
        }
        self.project = project
        self.routes = routes
        self.profiler = profiler
        self.allowedHosts = allowedHosts
        self.guardFn = guardFn
        self.globalMiddlewareNames = globalMiddlewareNames
        self.adminPrefix = adminPrefix
    }

    /// H-01 security gate shared by Studio and `/_lyn/hmr`:
    public func refuseRequest(_ request: Request) -> Response? {
        if Env.isProduction() {
            return studioResponse(Response.text("Forbidden in production", status: 403))
        }
        if let g = guardFn {
            if !g(request) {
                return studioResponse(Response.json(["error": .string("Studio access denied")], status: 403))
            }
        } else if !Request.isLoopbackIp(request.remoteAddr) {
            return studioResponse(Response.json(["error": .string("Lyn Studio only accepts loopback connections")], status: 403))
        }
        if let err = hostError(for: request) {
            return studioResponse(Response.json(["error": .string(err)], status: 403))
        }
        if let sfs = request.header("sec-fetch-site")?.lowercased(), sfs == "cross-site" {
            return studioResponse(Response.json(["error": .string("Cross-site requests to Studio are refused")], status: 403))
        }
        if let err = crossOriginError(for: request) {
            return studioResponse(Response.json(["error": .string(err)], status: 403))
        }
        return nil
    }

    private func hostError(for request: Request) -> String? {
        guard let bareHost = Request.hostOnly(request.host) else {
            return "Invalid Host header"
        }
        var envHosts: [String] = []
        if let raw = Env.get(Self.hostsEnv), !raw.isEmpty {
            envHosts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        }
        let configured = (allowedHosts.map { $0.lowercased() } + envHosts)
        if guardFn != nil && configured.isEmpty { return nil }
        if bareHost == "localhost" || bareHost.hasSuffix(".localhost") || Request.bareIp(bareHost) != nil {
            return nil
        }
        if configured.contains(bareHost) { return nil }
        return "Disallowed Studio Host '\(bareHost)' (set \(Self.hostsEnv) to allow)"
    }

    private func crossOriginError(for request: Request) -> String? {
        guard let origin = request.header("origin")?.trimmingCharacters(in: .whitespaces), !origin.isEmpty else {
            return nil
        }
        if origin.lowercased() == "null" { return "Null Origin refused" }
        guard let oHost = Request.normalizedOriginHostPort(origin),
              let rHost = Request.normalizedHostHeader(request.host, defaultPort: request.isSecure() ? 443 : 80),
              oHost == rHost
        else {
            return "Cross-origin Studio request refused"
        }
        return nil
    }

    private func requireStudioCall(_ request: Request) -> Response? {
        guard request.header(Self.headerName) == "1" else {
            return studioResponse(Response.json(["error": .string("Missing \(Self.headerName): 1 header")], status: 403))
        }
        if let sfs = request.header("sec-fetch-site")?.lowercased(), sfs != "same-origin" && sfs != "none" {
            return studioResponse(Response.json(["error": .string("Invalid Sec-Fetch-Site")], status: 403))
        }
        if let err = crossOriginError(for: request) {
            return studioResponse(Response.json(["error": .string(err)], status: 403))
        }
        return nil
    }

    private func requireMutation(_ request: Request) -> Response? {
        guard request.method == "POST" else {
            return studioResponse(Response.json(["error": .string("Method not allowed")], status: 405))
        }
        return requireStudioCall(request)
    }

    private func studioResponse(_ res: Response) -> Response {
        res.withHeader("Cache-Control", "no-store")
            .withHeader("X-Content-Type-Options", "nosniff")
            .withHeader("X-Frame-Options", "DENY")
            .withHeader("Referrer-Policy", "no-referrer")
    }

    public func handle(_ request: Request) -> Response {
        if let refused = refuseRequest(request) { return refused }

        let sub = String(request.path.dropFirst(Self.prefix.count))
        if sub.isEmpty || sub == "/" {
            return studioResponse(Response.html(renderDashboardHtml()))
        }
        guard sub.hasPrefix("/api/") else {
            return studioResponse(Response.text("Not Found", status: 404))
        }
        let action = String(sub.dropFirst(5))

        switch action {
        case "overview": return studioResponse(apiOverview())
        case "routes": return studioResponse(apiRoutes())
        case "services": return studioResponse(apiServices())
        case "middlewares": return studioResponse(apiMiddlewares())
        case "impersonation": return studioResponse(apiImpersonation())
        case "impersonation/start":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiImpersonationStart(request))
        case "impersonation/stop":
            if let err = requireMutation(request) { return err }
            Auth.stopImpersonating()
            return studioResponse(Response.json(["ok": .bool(true)]))
        case "db/tables": return studioResponse(apiDbTables())
        case "db/rows": return studioResponse(apiDbRows(request))
        case "db/query":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiDbQuery(request))
        case "migrations": return studioResponse(apiMigrations())
        case "migrations/run":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiMigrationsRun())
        case "migrations/rollback":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiMigrationsRollback())
        case "queue": return studioResponse(apiQueue())
        case "queue/work":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiQueueWork(request))
        case "queue/retry":
            if let err = requireMutation(request) { return err }
            let body = (try? request.json()) ?? .object([:])
            let id = body["id"]?.int64Value
            let count = (try? Queue.retryFailed(id: id)) ?? 0
            return studioResponse(Response.json(["ok": .bool(true), "retried": .int(Int64(count))]))
        case "queue/forget":
            if let err = requireMutation(request) { return err }
            let body = (try? request.json()) ?? .object([:])
            if body["all"]?.boolValue == true {
                if Db.isConnected() { _ = try? Db.execute("DELETE FROM lyn_failed_jobs") }
            } else if let id = body["id"]?.int64Value {
                try? Queue.forgetFailed(id: id)
            }
            return studioResponse(Response.json(["ok": .bool(true)]))
        case "profiler":
            let list = profiler.all().map { $0.toLynValue() }
            return studioResponse(Response.json(["entries": .array(list), "requests": .array(list)]))
        case "profiler/clear":
            if let err = requireMutation(request) { return err }
            profiler.clear()
            return studioResponse(Response.json(["ok": .bool(true)]))
        case "ui/catalog": return studioResponse(apiUiCatalog())
        case "ui/remote":
            if let err = requireStudioCall(request) { return err }
            return studioResponse(apiUiRemote(request))
        case "ui/remote/preview":
            if let err = requireStudioCall(request) { return err }
            return studioResponse(Response.json(["error": .string("Remote component preview unavailable offline")], status: 502))
        case "ui/remote/demo":
            if request.header("sec-fetch-site")?.lowercased() != "same-origin" {
                return studioResponse(Response.text("Forbidden: Sec-Fetch-Site must be same-origin", status: 403))
            }
            return studioResponse(Response.html("<!doctype html><html><body><p>Preview requires network access.</p></body></html>"))
        case "ui/remote/install":
            if let err = requireMutation(request) { return err }
            return studioResponse(Response.json(["error": .string("Remote install unavailable offline")], status: 502))
        case "ui/add":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiUiAdd(request))
        case "ui/crud":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiUiCrud(request))
        case "ui/export":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiUiExport(request))
        case "ui/install":
            if let err = requireMutation(request) { return err }
            return studioResponse(apiUiInstall(request))
        case "diagnostics": return studioResponse(apiDiagnostics())
        default:
            return studioResponse(Response.json(["error": .string("Unknown Studio action '\(action)'")], status: 404))
        }
    }

    // MARK: - API Implementations (exact phpeir Studio SPA schema)

    private func apiOverview() -> Response {
        let comps = ComponentRegistry.all()
        let interactive = comps.filter(\.isInteractive).count
        let tables = (try? Db.connection().tables()) ?? []
        let driver = (try? Db.connection().dialect.rawValue) ?? "none"
        let timing = project?.lastCompileTiming ?? (0, 0)
        let filesCount = project?.discoverSourceFiles().count ?? timing.0
        let reqs = profiler.all()
        let errCount = reqs.filter { $0.status >= 400 || $0.error != nil }.count
        var envMap = OrderedMap()
        for item in Env.masked() {
            envMap[item.key] = .string(item.value)
        }
        let nowIso = ISO8601DateFormatter().string(from: Date())
        return Response.json([
            "swiftVersion": .string("Swift 6 (Lyn-Swift)"),
            "phpVersion": .string("Swift 6 (Lyn-Swift)"),
            "runtime": .string("Swift 6 (Lyn-Swift)"),
            "envName": .string(Env.get("LYN_ENV") ?? Env.get("APP_ENV") ?? "development"),
            "root": .string(project?.rootDir ?? FileManager.default.currentDirectoryPath),
            "navigation": .string(project?.config.navigation ?? routes.navigationMode),
            "filesCount": .int(Int64(filesCount)),
            "componentsCount": .int(Int64(comps.count)),
            "components": .int(Int64(comps.count)),
            "interactiveComponentsCount": .int(Int64(interactive)),
            "interactiveComponents": .int(Int64(interactive)),
            "staticComponentsCount": .int(Int64(comps.count - interactive)),
            "staticComponents": .int(Int64(comps.count - interactive)),
            "pagesCount": .int(Int64(routes.pages.count)),
            "pages": .int(Int64(routes.pages.count)),
            "endpointsCount": .int(Int64(routes.endpoints.count)),
            "endpoints": .int(Int64(routes.endpoints.count)),
            "serverFunctionsCount": .int(Int64(ServerRegistry.all().count)),
            "rpcs": .int(Int64(ServerRegistry.all().count)),
            "dbConnected": .bool(Db.isConnected()),
            "dbDriver": .string(driver),
            "tablesCount": .int(Int64(tables.count)),
            "dbTables": .int(Int64(tables.count)),
            "recentRequests": .int(Int64(reqs.count)),
            "recentErrors": .int(Int64(errCount)),
            "lastCompile": .string(nowIso),
            "compileFiles": .int(Int64(timing.0)),
            "refreshMs": .double((timing.1 * 100).rounded() / 100),
            "compileMs": .double((timing.1 * 100).rounded() / 100),
            "adminUrl": adminPrefix.map { .string($0) } ?? .null,
            "env": .object(envMap)
        ])
    }

    private func apiRoutes() -> Response {
        let pages: [LynValue] = routes.pages.map { p in
            .object([
                ("method", .string("GET")),
                ("path", .string(p.path)),
                ("component", .string(p.componentName)),
                ("layouts", .array(p.layouts.map { .string($0) })),
                ("attributes", .array(p.attributes.describe().map { .string($0) })),
                ("file", .string(p.sourceFile ?? ""))
            ])
        }
        let endpoints: [LynValue] = routes.endpoints.map { e in
            .object([
                ("method", .string(e.method)),
                ("path", .string(e.path)),
                ("name", .string(e.name)),
                ("function", .string(e.name)),
                ("params", .array(e.params.map { .object([("name", .string($0.name)), ("type", .string($0.type.rawValue)), ("optional", .bool($0.optional))]) })),
                ("attributes", .array(e.attributes.describe().map { .string($0) }))
            ])
        }
        let rpcs: [LynValue] = ServerRegistry.all().map { r in
            .object([
                ("name", .string(r.name)),
                ("function", .string(r.name)),
                ("params", .array(r.params.map { .object([("name", .string($0.name)), ("type", .string($0.type.rawValue)), ("optional", .bool($0.optional))]) })),
                ("attributes", .array(r.attributes.describe().map { .string($0) })),
                ("file", .string(r.sourceFile ?? "")),
                ("line", .int(0)),
                ("callers", .array([]))
            ])
        }
        return Response.json([
            "pages": .array(pages),
            "endpoints": .array(endpoints),
            "serverFunctions": .array(rpcs),
            "rpcs": .array(rpcs)
        ])
    }

    private func apiServices() -> Response {
        let services = Mesh.services().map { s in
            LynValue.object([
                ("name", .string(s.name)),
                ("urls", .array(s.urls.map { .string($0) })),
                ("prefixes", .array(s.prefixes.map { .string($0) })),
                ("timeout", .double(s.timeout)),
                ("retries", .int(Int64(s.retries))),
                ("signed", .bool(!(Env.get("LYN_SERVICE_SECRET") ?? "").isEmpty || !(Env.get("LYN_SERVICE_SIGNING_KEY") ?? "").isEmpty))
            ])
        }
        return Response.json(["self": .string(Mesh.selfName()), "isolated": .bool(Mesh.isIsolatedService()), "services": .array(services)])
    }

    private func apiMiddlewares() -> Response {
        var routeRows: [LynValue] = []
        for p in routes.pages {
            let mws = p.attributes.describe()
            routeRows.append(.object([
                ("kind", .string("page")),
                ("method", .string("GET")),
                ("target", .string(p.path)),
                ("symbol", .string(p.componentName)),
                ("handler", .string(p.componentName)),
                ("middlewares", .array(mws.map { .string($0) })),
                ("guards", .array(mws.map { .string($0) })),
                ("protected", .bool(p.attributes.authRequired || !p.attributes.permissions.isEmpty || !mws.isEmpty))
            ]))
        }
        for e in routes.endpoints {
            let mws = e.attributes.describe()
            routeRows.append(.object([
                ("kind", .string("endpoint")),
                ("method", .string(e.method)),
                ("target", .string(e.path)),
                ("symbol", .string(e.name)),
                ("handler", .string(e.name)),
                ("middlewares", .array(mws.map { .string($0) })),
                ("guards", .array(mws.map { .string($0) })),
                ("protected", .bool(e.attributes.authRequired || !e.attributes.permissions.isEmpty || !mws.isEmpty))
            ]))
        }
        for r in ServerRegistry.all() {
            let mws = r.attributes.describe()
            routeRows.append(.object([
                ("kind", .string("rpc")),
                ("method", .string("POST")),
                ("target", .string("/_lyn/rpc (\(r.name))")),
                ("symbol", .string(r.name)),
                ("handler", .string(r.name)),
                ("middlewares", .array(mws.map { .string($0) })),
                ("guards", .array(mws.map { .string($0) })),
                ("protected", .bool(r.attributes.authRequired || !r.attributes.permissions.isEmpty || !mws.isEmpty))
            ]))
        }
        let builtins: [LynValue] = [
            .object([("name", .string("@Auth")), ("usage", .string("@Auth(\"ability\")")), ("description", .string("Requires authenticated session or Bearer token and optional Auth.defineGate ability."))]),
            .object([("name", .string("@Permission")), ("usage", .string("@Permission(\"key\")")), ("description", .string("Enforces Granular RBAC permission object key with wildcard & OR support."))]),
            .object([("name", .string("@RateLimit")), ("usage", .string("@RateLimit(max: 60, decay: 60, by: \"ip\")")), ("description", .string("Fixed-window rate limiter returning HTTP 429 + Retry-After."))]),
            .object([("name", .string("@Middleware")), ("usage", .string("@Middleware(\"ClassName\")")), ("description", .string("Attaches a named MiddlewareProtocol pipeline stage to a page, endpoint, or RPC."))]),
            .object([("name", .string("SecurityHeaders")), ("usage", .string("Default global middleware")), ("description", .string("Sets X-Content-Type-Options, X-Frame-Options, Referrer-Policy, COOP, and HTTPS HSTS."))])
        ]
        return Response.json([
            "global": .array(globalMiddlewareNames.map { .string($0) }),
            "routes": .array(routeRows),
            "matrix": .array(routeRows),
            "builtin": .array(builtins)
        ])
    }

    private func apiImpersonation() -> Response {
        let accounts = Auth.impersonatableAccounts(limit: 50).map { LynValue.object($0) }
        let userVal: LynValue = Auth.user().map { .object($0) } ?? .null
        let imp = Auth.isImpersonating()
        return Response.json([
            "currentUser": userVal,
            "user": userVal,
            "isImpersonating": .bool(imp),
            "impersonating": .bool(imp),
            "impersonatorId": Session.get("_lyn_impersonator_id") ?? .null,
            "accounts": .array(accounts)
        ])
    }

    private func apiImpersonationStart(_ request: Request) -> Response {
        let body = (try? request.json()) ?? .object([:])
        let id = body["id"]?.coercedString ?? body["email"]?.stringValue ?? ""
        guard !id.isEmpty, let user = Auth.impersonate(userIdOrEmail: id) else {
            return Response.json(["error": .string("Account '\(id)' not found")], status: 404)
        }
        return Response.json(["ok": .bool(true), "user": .object(user)])
    }

    private func apiDbTables() -> Response {
        guard Db.isConnected(), let conn = try? Db.connection() else {
            return Response.json(["connected": .bool(false), "driver": .string("none"), "tables": .array([])])
        }
        let tables: [LynValue] = conn.tables().map { t in
            let cnt = (try? Db.table(t).count()) ?? 0
            let cols = (try? conn.columns(of: t))?.compactMap { $0["name"]?.stringValue } ?? []
            return .object([
                ("name", .string(t)),
                ("rows", .int(Int64(cnt))),
                ("columns", .array(cols.map { .string($0) }))
            ])
        }
        return Response.json([
            "connected": .bool(true),
            "driver": .string(conn.dialect.rawValue),
            "dialect": .string(conn.dialect.rawValue),
            "tables": .array(tables)
        ])
    }

    private func apiDbRows(_ request: Request) -> Response {
        guard let table = request.query["table"], DbConnection.isValidIdent(table) else {
            return Response.json(["error": .string("Invalid table name")], status: 400)
        }
        let page = max(1, Int(request.query["page"] ?? "1") ?? 1)
        let perPage = max(1, min(100, Int(request.query["perPage"] ?? request.query["limit"] ?? "25") ?? 25))
        do {
            let total = try Db.table(table).count()
            let rows = try Db.table(table).limit(perPage).offset((page - 1) * perPage).get()
            let cols = try Db.connection().columns(of: table).compactMap { $0["name"]?.stringValue }
            return Response.json([
                "table": .string(table),
                "columns": .array(cols.map { .string($0) }),
                "rows": .array(rows.map { .object($0) }),
                "total": .int(Int64(total)),
                "page": .int(Int64(page)),
                "perPage": .int(Int64(perPage))
            ])
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private static func hasUnquotedSemicolon(_ sql: String) -> Bool {
        var inSingle = false
        var inDouble = false
        let chars = Array(sql)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "'" && !inDouble {
                if inSingle && i + 1 < chars.count && chars[i + 1] == "'" { i += 2; continue }
                inSingle.toggle()
            } else if c == "\"" && !inSingle {
                inDouble.toggle()
            } else if c == ";" && !inSingle && !inDouble {
                return true
            }
            i += 1
        }
        return false
    }

    private func apiDbQuery(_ request: Request) -> Response {
        let body = (try? request.json()) ?? .object([:])
        let sql = (body["sql"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let allowWrite = body["allowWrite"]?.boolValue ?? false
        guard !sql.isEmpty else { return Response.json(["error": .string("SQL query is empty")], status: 400) }
        let trimmed = sql.hasSuffix(";") ? String(sql.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) : sql
        let upper = trimmed.uppercased()
        let isRead = upper.hasPrefix("SELECT") || upper.hasPrefix("WITH") || upper.hasPrefix("EXPLAIN") || (upper.hasPrefix("PRAGMA") && !upper.contains("="))
        if !allowWrite && (!isRead || Self.hasUnquotedSemicolon(trimmed)) {
            return Response.json(["error": .string("Write or multi-statement SQL requires allowWrite: true")], status: 403)
        }
        do {
            let start = Date()
            if isRead {
                let rows = try Db.connection().query(trimmed)
                let ms = Date().timeIntervalSince(start) * 1000.0
                return Response.json([
                    "type": .string("select"),
                    "rows": .array(rows.prefix(200).map { .object($0) }),
                    "count": .int(Int64(rows.count)),
                    "durationMs": .double((ms * 100).rounded() / 100)
                ])
            } else {
                let affected = try Db.connection().execute(trimmed)
                let ms = Date().timeIntervalSince(start) * 1000.0
                return Response.json([
                    "type": .string("statement"),
                    "affected": .int(Int64(affected)),
                    "rows": .array([]),
                    "count": .int(0),
                    "durationMs": .double((ms * 100).rounded() / 100)
                ])
            }
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private func apiMigrations() -> Response {
        let dir = project.map { ($0.rootDir as NSString).appendingPathComponent("database/migrations") } ?? "database/migrations"
        let list = (try? Migrator.status(directory: dir)) ?? []
        return Response.json([
            "connected": .bool(Db.isConnected()),
            "directory": .string(dir),
            "migrations": .array(list.map {
                .object([("name", .string($0.name)), ("ran", .bool($0.ran)), ("batch", $0.batch.map { .int(Int64($0)) } ?? .null)])
            })
        ])
    }

    private func apiMigrationsRun() -> Response {
        guard let root = project?.rootDir else { return Response.json(["ok": .bool(true), "ran": .array([])]) }
        let dir = (root as NSString).appendingPathComponent("database/migrations")
        do {
            let ran = try Migrator.migrate(directory: dir)
            return Response.json(["ok": .bool(true), "ran": .array(ran.map { .string($0) })])
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private func apiMigrationsRollback() -> Response {
        guard let root = project?.rootDir else { return Response.json(["ok": .bool(true), "rolledBack": .array([])]) }
        let dir = (root as NSString).appendingPathComponent("database/migrations")
        do {
            let rolled = try Migrator.rollback(directory: dir, steps: 1)
            return Response.json(["ok": .bool(true), "rolledBack": .array(rolled.map { .string($0) })])
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private func apiQueue() -> Response {
        let connected = Db.isConnected()
        let tables = (try? Db.connection().tables()) ?? []
        let initialized = tables.contains("lyn_jobs")
        let stats = Queue.stats()
        let failed = Queue.failed(limit: 50).map { LynValue.object($0) }
        var jobs: [LynValue] = []
        var progress: [LynValue] = []
        if initialized {
            if let rows = try? Db.query("SELECT * FROM lyn_jobs ORDER BY id DESC LIMIT 50") {
                jobs = rows.map { r -> LynValue in
                    var m = OrderedMap()
                    m["id"] = r["id"] ?? .int(0)
                    m["queue"] = r["queue"] ?? .string("default")
                    m["name"] = r["name"] ?? .string("")
                    m["payload"] = r["payload"] ?? .string("{}")
                    m["attempts"] = r["attempts"] ?? .int(0)
                    m["maxAttempts"] = r["max_attempts"] ?? .int(3)
                    m["priority"] = r["priority"] ?? .int(0)
                    m["availableAt"] = r["available_at"] ?? .int(0)
                    m["reservedAt"] = r["reserved_at"] ?? .null
                    m["reservedBy"] = r["reserved_by"] ?? .null
                    m["uniqueKey"] = r["unique_key"] ?? .null
                    m["lastError"] = r["last_error"] ?? .null
                    m["createdAt"] = r["created_at"] ?? .int(0)
                    return .object(m)
                }
            }
            if tables.contains("lyn_job_progress"),
               let pRows = try? Db.query("SELECT * FROM lyn_job_progress ORDER BY updated_at DESC LIMIT 30") {
                progress = pRows.map { LynValue.object($0) }
            }
        }
        return Response.json([
            "connected": .bool(connected),
            "initialized": .bool(initialized),
            "stats": .object(stats),
            "jobs": .array(jobs),
            "failed": .array(failed),
            "progress": .array(progress)
        ])
    }

    private func apiQueueWork(_ request: Request) -> Response {
        let body = (try? request.json()) ?? .object([:])
        let q = body["queue"]?.stringValue ?? "default"
        let maxJobs = max(1, min(100, body["max"]?.intValue ?? 20))
        let ran = (try? Queue.work(queue: q, maxJobs: maxJobs)) ?? 0
        return Response.json(["ok": .bool(true), "processed": .int(Int64(ran))])
    }

    private func apiUiCatalog() -> Response {
        let tables = (try? Db.connection().tables()) ?? []
        let files = project?.discoverSourceFiles().map { project?.relativePath($0) ?? $0 } ?? []
        let compDir = project.map { ($0.rootDir as NSString).appendingPathComponent("ui/components") } ?? "ui/components"
        let items = UiKit.catalog().map { spec -> LynValue in
            let installed = FileManager.default.fileExists(atPath: (compDir as NSString).appendingPathComponent("\(spec.name).lyns"))
            return .object([
                ("name", .string(spec.name)),
                ("version", .string("1.0.0")),
                ("category", .string("Data & Controls")),
                ("description", .string(spec.description)),
                ("tags", .array(spec.tags.map { .string($0) })),
                ("installed", .bool(installed))
            ])
        }
        return Response.json([
            "catalog": .array(items),
            "componentsDir": .string("ui/components"),
            "componentsNamespace": .string("App.Ui.Components"),
            "tables": .array(tables.map { .string($0) }),
            "files": .array(files.map { .string($0) })
        ])
    }

    private func apiUiRemote(_ request: Request) -> Response {
        let repo = request.query["repo"] ?? RemoteRegistry.defaultRepo
        let branch = request.query["branch"] ?? RemoteRegistry.defaultBranch
        do {
            let data = try RemoteRegistry.fetchCatalog(repo: repo, branch: branch)
            return Response.json(["ok": .bool(true), "repo": .string(repo), "branch": .string(branch), "catalog": data])
        } catch {
            return Response.json(["ok": .bool(false), "error": .string(error.localizedDescription), "items": .array([])], status: 502)
        }
    }

    private func apiUiAdd(_ request: Request) -> Response {
        guard let root = project?.rootDir else { return Response.json(["error": .string("No project configured")], status: 400) }
        let body = (try? request.json()) ?? .object([:])
        let name = body["name"]?.stringValue ?? ""
        let force = body["force"]?.boolValue ?? false
        do {
            let path = try UiKit.add(name, toProjectDir: root, force: force)
            return Response.json(["ok": .bool(true), "path": .string(path)])
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private func apiUiCrud(_ request: Request) -> Response {
        guard let root = project?.rootDir else { return Response.json(["error": .string("No project configured")], status: 400) }
        let body = (try? request.json()) ?? .object([:])
        let model = body["model"]?.stringValue ?? body["table"]?.stringValue ?? ""
        let virtual = body["virtual"]?.boolValue ?? false
        let withAuth = body["auth"]?.boolValue ?? false
        let force = body["force"]?.boolValue ?? false
        let parsedFields: [(name: String, type: String)] = (body["fields"]?.stringValue ?? "")
            .split(separator: ",")
            .compactMap { piece -> (name: String, type: String)? in
                let t = piece.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { return nil }
                let parts = t.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                return (name: parts[0], type: parts.count > 1 ? parts[1] : "String")
            }
        do {
            let path = try UiKit.generateCrud(model: model, fields: parsedFields, projectDir: root, useVirtualList: virtual, requireAuth: withAuth, force: force)
            return Response.json(["ok": .bool(true), "path": .string(path), "files": .array([.string(path)])])
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private func apiUiExport(_ request: Request) -> Response {
        guard let root = project?.rootDir else { return Response.json(["error": .string("No project configured")], status: 400) }
        let body = (try? request.json()) ?? .object([:])
        let rel = body["file"]?.stringValue ?? ""
        let abs = (root as NSString).appendingPathComponent(rel)
        let stdRoot = URL(fileURLWithPath: root).standardizedFileURL.path
        let stdAbs = URL(fileURLWithPath: abs).standardizedFileURL.path
        guard stdAbs.hasPrefix(stdRoot + "/") else {
            return Response.json(["error": .string("File must be inside project directory")], status: 403)
        }
        do {
            let bundle = try UiKit.exportBundle(
                sourceFile: stdAbs,
                name: body["name"]?.stringValue,
                version: body["version"]?.stringValue ?? "1.0.0",
                author: body["author"]?.stringValue ?? "",
                description: body["description"]?.stringValue ?? ""
            )
            return Response.json(["ok": .bool(true), "bundle": .string(bundle)])
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private func apiUiInstall(_ request: Request) -> Response {
        guard let root = project?.rootDir else { return Response.json(["error": .string("No project configured")], status: 400) }
        let body = (try? request.json()) ?? .object([:])
        let jsonStr = body["bundle"]?.stringValue ?? ""
        let force = body["force"]?.boolValue ?? false
        do {
            let path = try UiKit.installBundle(jsonString: jsonStr, toProjectDir: root, force: force)
            return Response.json(["ok": .bool(true), "path": .string(path)])
        } catch {
            return Response.json(["error": .string(error.localizedDescription)], status: 400)
        }
    }

    private func apiDiagnostics() -> Response {
        let files = project?.discoverSourceFiles().count ?? 0
        let errs = project?.check() ?? []
        let list: [LynValue] = errs.map { e in
            .object([("file", .string(e.file)), ("line", .int(Int64(e.line))), ("column", .int(Int64(e.column))), ("message", .string(e.message))])
        }
        return Response.json([
            "ok": .bool(errs.isEmpty),
            "files": .int(Int64(files)),
            "problems": .array(list),
            "errors": .array(list)
        ])
    }

    // MARK: - Studio Dashboard SPA HTML (exact phpeir Studio UI from Resources/ui/studio.html)

    private func renderDashboardHtml() -> String {
        if let html = Self.loadUiResource("studio") {
            return html
        }
        return "<!doctype html><html><body><h1>Lyn Studio</h1><p>UI resource missing.</p></body></html>"
    }

    internal static func loadUiResource(_ name: String) -> String? {
        if let url = Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "ui"),
           let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        let cwd = FileManager.default.currentDirectoryPath
        for candidate in [
            "\(cwd)/Sources/LynSwift/Resources/ui/\(name).html",
            "/Volumes/1tb_External/dev/lyn-swift/Sources/LynSwift/Resources/ui/\(name).html"
        ] {
            if let str = try? String(contentsOfFile: candidate, encoding: .utf8) {
                return str
            }
        }
        return nil
    }
}
