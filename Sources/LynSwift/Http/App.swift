import Foundation

/// Main Lyn-Swift HTTP Application Orchestrator matching `phpeir` `src/Http/App.php`:
/// - Production boot guards for `hot()`, `studio()`, and unguarded `admin()` (H-01, H-02)
/// - Pre-middleware Studio (`/_lyn/studio*`) and HMR (`/_lyn/hmr`) on raw socket peer IP (H-01)
/// - Global middleware pipeline + Profiler recording
/// - Core dispatch order: `POST /_lyn/rpc` -> `/_lyn/admin*` -> `GET /_lyn/live` -> `GET /_lyn/lyn.js` -> Endpoints -> Pages
/// - Default `SecurityHeaders` on every response unless overridden or disabled via `withoutSecurityHeaders()` (H-05)
public final class LynApp: @unchecked Sendable {
    public let project: LynProject?
    public let routes: RouteTable
    public private(set) var middlewares: [any MiddlewareProtocol] = []
    public private(set) var applyDefaultSecurityHeaders: Bool = true
    public private(set) var hmr: Hmr?
    public private(set) var studio: Studio?
    public private(set) var adminPanel: AdminPanel?
    public private(set) var profiler: Profiler?
    /// `spa`: links swap the page in place. `mpa`: they load it. From lyn.json, unless the bootstrap says otherwise
    public var navigation: String { get { routes.navigationMode } set { routes.navigationMode = newValue } }
    public var rpcPath: String = ServerRegistry.defaultPath
    public var runtimePath: String = BrowserRuntime.defaultPath
    public var cspNonce: String?
    /// The file where `lyns serve` says how the last build went (see AppBuilder)
    var buildStatus: String?

    public init(project: LynProject? = nil, routes: RouteTable? = nil) {
        self.project = project
        self.routes = routes ?? project?.routes ?? RouteTable()
        if let p = project {
            self.navigation = p.config.navigation
        }
    }

    @discardableResult
    public func use(_ middleware: any MiddlewareProtocol) -> LynApp {
        middlewares.append(middleware)
        return self
    }

    @discardableResult
    public func withoutSecurityHeaders() -> LynApp {
        applyDefaultSecurityHeaders = false
        return self
    }

    /// Enables hot reloading (`/_lyn/hmr`) — refuses in production (H-01/H-02).
    @discardableResult
    public func hot() throws -> LynApp {
        if Env.isProduction() {
            throw LynFrameworkError("App.hot() cannot be enabled in production (H-01)")
        }
        guard let project else {
            throw LynFrameworkError("App.hot() requires a LynProject")
        }
        self.hmr = Hmr(project: project, buildStatus: buildStatus)
        ComponentRegistry.configure(debug: true)
        ServerRegistry.configure(debug: true)
        return self
    }

    /// Enables Lyn Studio (`/_lyn/studio`) and Request/SQL Profiler — refuses in production (H-01/H-02).
    @discardableResult
    public func enableStudio(
        allowedHosts: [String] = [],
        guard guardFn: (@Sendable (Request) -> Bool)? = nil
    ) throws -> LynApp {
        if Env.isProduction() {
            throw LynFrameworkError("App.enableStudio() cannot be enabled in production (H-01)")
        }
        let prof = Profiler(cacheDir: project?.cacheDir)
        self.profiler = prof
        self.studio = try Studio(
            project: project,
            routes: routes,
            profiler: prof,
            allowedHosts: allowedHosts,
            guard: guardFn,
            globalMiddlewareNames: middlewares.map(\.middlewareName),
            adminPrefix: adminPanel?.config.prefix
        )
        // A console that the bootstrap made before links to Studio too
        if let console = adminPanel, console.config.studioUrl == nil { try enableAdmin(console.config) }
        return self
    }

    /// Enables Application Admin Console (`/_lyn/admin`) — fail-closed in production unless guarded/configured.
    @discardableResult
    public func enableAdmin(_ config: AdminPanelConfig = AdminPanelConfig()) throws -> LynApp {
        var cfg = config
        if cfg.studioUrl == nil && studio != nil {
            cfg.studioUrl = Studio.prefix
        }
        self.adminPanel = try AdminPanel(config: cfg, routes: routes, project: project)
        // Refresh studio link to admin if studio already enabled
        if let s = studio {
            self.studio = try Studio(
                project: project,
                routes: routes,
                profiler: s.profiler,
                allowedHosts: s.allowedHosts,
                guard: s.guardFn,
                globalMiddlewareNames: middlewares.map(\.middlewareName),
                adminPrefix: cfg.prefix
            )
        }
        return self
    }

    /// Dispatches a single HTTP `Request` through the complete Lyn-Swift lifecycle.
    public func handle(_ request: Request) -> Response {
        RequestScope.run(request) { handleInScope(request) }
    }

    private func handleInScope(_ request: Request) -> Response {
        let start = Date()
        Mesh.bootFromEnvIfNeeded()
        _ = Session.start(from: request)
        Auth.authenticateFromRequest(request)

        // 1. Pre-middleware dev intercepts (bypass global middleware & CORS, raw socket peer IP, H-01)
        if let studio, request.path == Studio.prefix || request.path.hasPrefix(Studio.prefix + "/") {
            return Session.applyPendingCookie(to: studio.handle(request))
        }
        if let hmr, request.path == Hmr.path {
            if let refused = studio?.refuseRequest(request) {
                return refused
            }
            if studio == nil {
                // Enforce baseline H-01 check on HMR even if Studio wasn't explicitly enabled
                if Env.isProduction() || !request.isLocal || request.isCrossSite() {
                    return Response.text("Forbidden", status: 403)
                }
            }
            return hmr.response(for: request)
        }

        // Capture SQL queries for Profiler / ErrorPage
        let capturedQueries = Locked<[SqlQueryLog]>([])
        if profiler != nil || hmr != nil {
            Db.setQueryListener { q in capturedQueries.withLock { $0.append(q) } }
        }
        defer { Db.setQueryListener(nil) }

        let meta = Locked<(kind: String, handler: String)>(("app", request.path))
        var errMsg: String?

        var response: Response
        do {
            response = try Pipeline.run(request: request, middlewares: middlewares) { req in
                try self.dispatchCore(req, meta: meta)
            }
        } catch {
            errMsg = error.localizedDescription
            if !(error is CompileError) { ErrorLog.report(error, at: "\(request.method) \(request.path)") } // (lyns serve printed those)
            if hmr != nil && !Env.isProduction() {
                response = ErrorPage.render(error: error, project: project, request: request, queries: capturedQueries.current)
            } else {
                if request.expectsJson {
                    response = Response.json(["error": .string("Internal Server Error")], status: 500, headers: [("Cache-Control", "no-store")])
                } else {
                    response = Response.html("<!doctype html><html><body><h1>500 Internal Server Error</h1></body></html>", status: 500, headers: [("Cache-Control", "no-store")])
                }
            }
        }

        // A response that shared caches may keep never carries a cookie: they would give its session to every visitor
        if response.header("Cache-Control")?.lowercased().contains("public") == true {
            response.removeHeader("Set-Cookie")
            _ = Session.applyPendingCookie(to: Response.text(""))
        } else {
            response = Session.applyPendingCookie(to: response)
        }
        response = applySecurityHeadersIfNeeded(response, request: request)

        if let profiler, !request.path.hasPrefix("/_lyn/lyn.js"), request.path != Hmr.path {
            let ms = Date().timeIntervalSince(start) * 1000.0
            let info = meta.current
            profiler.record(
                request: request,
                response: response,
                durationMs: ms,
                routeKind: info.kind,
                handler: info.handler,
                queries: capturedQueries.current,
                error: errMsg
            )
        }
        return response
    }

    private func dispatchCore(_ request: Request, meta: Locked<(kind: String, handler: String)>) throws -> Response {
        // 1. RPC endpoint (`POST /_lyn/rpc`)
        if request.path == rpcPath {
            meta.current = ("rpc", "ServerRegistry")
            return ServerRegistry.handle(request)
        }

        // 2. Application Admin Console (`/_lyn/admin*`)
        if let admin = adminPanel, request.path == admin.config.prefix || request.path.hasPrefix(admin.config.prefix + "/") {
            meta.current = ("admin", "AdminPanel")
            return admin.handle(request, rawPeerIp: request.remoteAddr)
        }

        // 3. Realtime Live Hub (`GET /_lyn/live`)
        if request.path == Live.path {
            meta.current = ("live", "Live")
            return Live.handle(request)
        }

        // 4. Embedded Browser Runtime (`GET /_lyn/lyn.js`)
        if request.path == runtimePath {
            meta.current = ("runtime", "BrowserRuntime")
            return BrowserRuntime.handleRequest(request)
        }

        // 4b. Public static files (H-10 traversal/symlink/dotfile hardened)
        if (request.method == "GET" || request.method == "HEAD"),
           let pubDir = project?.publicDir,
           let staticRes = HttpServer.serveStaticFile(path: request.path, publicDir: pubDir, headOnly: request.method == "HEAD") {
            meta.current = ("static", request.path)
            return staticRes
        }

        // A change that doesn't compile: this is the last build, so its pages say what is wrong
        if let path = buildStatus, let e = Self.buildErrors(path) { throw e }

        // 5. Dev incremental refresh + Server-Timing
        var compileTimingHeader: String?
        if hmr != nil, let project {
            let (count, ms) = try project.refresh()
            compileTimingHeader = String(format: "lyn-compile;dur=%.2f;desc=\"%d file(s)\"", ms, count)
        }

        // 6. Endpoints first, then Pages
        let renderStart = Date()
        if let epRes = routes.handleEndpoint(request) {
            meta.current = ("endpoint", request.path)
            return epRes
        }

        meta.current = ("page", request.path)
        var pageRes = routes.handlePage(
            request,
            hmrPath: hmr != nil ? Hmr.path : nil,
            rpcPath: rpcPath,
            runtimePath: runtimePath
        )
        if let ct = compileTimingHeader {
            let renderMs = Date().timeIntervalSince(renderStart) * 1000.0
            pageRes.setHeader("Server-Timing", "\(ct), lyn-render;dur=\(String(format: "%.2f", renderMs))")
        }
        return pageRes
    }

    static func buildErrors(_ path: String) -> CompileError? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), text.hasPrefix("error"),
              let json = text.split(separator: "\n", maxSplits: 1).last,
              let list = (try? LynValue.parseJSON(String(json)))?.arrayValue, let first = list.first else { return nil }
        let rest = list.dropFirst().map { "\n\($0["file"]?.coercedString ?? ""):\($0["line"]?.coercedString ?? ""): \($0["message"]?.coercedString ?? "")" }.joined()
        return CompileError((first["message"]?.coercedString ?? "") + rest, file: first["file"]?.coercedString ?? "", line: first["line"]?.intValue ?? 1, column: first["column"]?.intValue ?? 1)
    }

    /// Applies default `SecurityHeaders` unless a custom `SecurityHeaders` middleware is already in `middlewares`
    /// or `withoutSecurityHeaders()` was called (H-05).
    private func applySecurityHeadersIfNeeded(_ response: Response, request: Request) -> Response {
        guard applyDefaultSecurityHeaders else { return response }
        let hasCustom = middlewares.contains { $0 is SecurityHeaders }
        guard !hasCustom else { return response }
        return SecurityHeaders().apply(to: response, request: request)
    }

    /// Starts the built-in concurrent HTTP/1.1 server.
    @discardableResult
    public func serve(host: String = "127.0.0.1", port: UInt16 = 8080, blocking: Bool = true, ready: () -> Void = {}) throws -> HttpServer {
        try Schedule.check()
        let server = HttpServer(host: host, port: port, publicDir: project?.publicDir) { [weak self] req in
            guard let self else { return Response.text("Server stopped", status: 503) }
            return self.handle(req)
        }
        try server.start(blocking: blocking, ready: ready)
        return server
    }
}
