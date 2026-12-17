import Foundation

// MARK: - Programmatic Admin Registry (`Admin.group`, `Admin.register`)

public struct AdminGroupMeta: Sendable {
    public let name: String
    public let icon: String
    public let order: Int
    public let description: String
}

public struct AdminFieldSpec: Sendable {
    public let name: String
    public let label: String?
    public let input: String?
    public let options: [String]
    public let placeholder: String?
    public let help: String?
    public let defaultValue: LynValue?
    public let required: Bool?

    public init(
        name: String,
        label: String? = nil,
        input: String? = nil,
        options: [String] = [],
        placeholder: String? = nil,
        help: String? = nil,
        defaultValue: LynValue? = nil,
        required: Bool? = nil
    ) {
        self.name = name
        self.label = label
        self.input = input
        self.options = options
        self.placeholder = placeholder
        self.help = help
        self.defaultValue = defaultValue
        self.required = required
    }
}

public struct RegisteredAdminItem: Sendable {
    public let id: String
    public let kind: String // "endpoint" | "rpc" | "admin_rpc"
    public let fn: String
    public let method: String
    public let path: String?
    public let spec: AdminSpec
    public let params: [RpcParamSpec]
    public let fieldSpecs: [String: AdminFieldSpec]
    public let attributes: HandlerAttributes
    public let discovery: String // "attribute" | "convention" | "registered"
    public let source: String
    public let handler: (@Sendable ([String: LynValue], Request) throws -> LynValue)?
    /// Whether everyone may use its URL too (a health check that the console also shows)
    public let isPublic: Bool

    public init(
        id: String,
        kind: String = "admin_rpc",
        fn: String? = nil,
        method: String = "POST",
        path: String? = nil,
        spec: AdminSpec,
        params: [RpcParamSpec] = [],
        fieldSpecs: [String: AdminFieldSpec] = [:],
        attributes: HandlerAttributes = HandlerAttributes(),
        discovery: String = "registered",
        source: String = "",
        handler: (@Sendable ([String: LynValue], Request) throws -> LynValue)? = nil,
        isPublic: Bool = false
    ) {
        self.isPublic = isPublic
        self.id = id
        self.kind = kind
        self.fn = fn ?? id
        self.method = method
        self.path = path
        self.spec = spec
        self.params = params
        self.fieldSpecs = fieldSpecs
        self.attributes = attributes
        self.discovery = discovery
        self.source = source
        self.handler = handler
    }
}

public enum Admin {
    private struct State {
        var groups: [String: AdminGroupMeta] = [:]
        var items: [String: RegisteredAdminItem] = [:]
    }

    private static let state = Locked(State())

    public static func reset() {
        state.withLock { $0 = State() }
    }

    public static func group(_ name: String, icon: String = "dashboard", order: Int = 100, description: String = "") {
        state.withLock { $0.groups[name.lowercased()] = AdminGroupMeta(name: name, icon: icon, order: order, description: description) }
    }

    public static func register(
        _ id: String,
        group: String = "General",
        type: AdminRendererType = .action,
        title: String? = nil,
        description: String = "",
        icon: String = "",
        order: Int = 100,
        ability: String? = nil,
        columns: [String] = [],
        confirm: String? = nil,
        danger: Bool = false,
        autoLoad: Bool? = nil,
        submitLabel: String? = nil,
        params: [RpcParamSpec] = [],
        fields: [AdminFieldSpec] = [],
        attributes: HandlerAttributes = HandlerAttributes(),
        handler: @escaping @Sendable ([String: LynValue], Request) throws -> LynValue
    ) {
        let spec = AdminSpec(
            group: group, type: type, title: title ?? id, description: description, icon: icon,
            order: order, ability: ability, columns: columns, confirm: confirm, danger: danger,
            autoLoad: autoLoad, submitLabel: submitLabel, hidden: false
        )
        var fMap: [String: AdminFieldSpec] = [:]
        for f in fields { fMap[f.name] = f }
        state.withLock {
            $0.items[id] = RegisteredAdminItem(
                id: id, kind: "admin_rpc", fn: id, method: "POST", path: nil,
                spec: spec, params: params, fieldSpecs: fMap, attributes: attributes,
                discovery: "registered", source: "Admin.register", handler: handler
            )
        }
    }

    public static func registerEndpoint(
        id: String,
        method: String,
        path: String,
        fn: String,
        spec: AdminSpec,
        params: [RpcParamSpec] = [],
        fields: [AdminFieldSpec] = [],
        attributes: HandlerAttributes = HandlerAttributes(),
        source: String = "",
        isPublic: Bool = false
    ) {
        var fMap: [String: AdminFieldSpec] = [:]
        for f in fields { fMap[f.name] = f }
        state.withLock {
            $0.items[id] = RegisteredAdminItem(
                id: id, kind: "endpoint", fn: fn, method: method.uppercased(), path: path,
                spec: spec, params: params, fieldSpecs: fMap, attributes: attributes,
                discovery: "attribute", source: source, handler: nil, isPublic: isPublic
            )
        }
    }

    public static func registerCompiled(id: String, spec: AdminSpec, params: [RpcParamSpec], attributes: HandlerAttributes, kind: String = "rpc", method: String = "POST", path: String? = nil, source: String = "") {
        state.withLock { st in
            if st.items[id] == nil {
                st.items[id] = RegisteredAdminItem(
                    id: id, kind: kind, fn: id, method: method, path: path,
                    spec: spec, params: params, fieldSpecs: [:], attributes: attributes,
                    discovery: "attribute", source: source, handler: nil
                )
            }
        }
    }

    public static func allGroups() -> [String: AdminGroupMeta] { state.withLock { $0.groups } }
    /// Whether a function is the console's alone: an admin item without a guard of its own. Elsewhere, only who signed in
    /// at the console may run it.
    static func isPrivate(_ fn: String, _ attributes: HandlerAttributes) -> Bool {
        guard !attributes.isGuarded else { return false }
        let name = fn.lowercased()
        return state.withLock { $0.items.values.contains { $0.fn.lowercased() == name && !$0.isPublic } }
    }
    static var isSignedIn: Bool { Session.get(AdminPanel.sessionAuthKey) != nil }
    static func refuses(_ fn: String, _ attributes: HandlerAttributes) -> Bool { isPrivate(fn, attributes) && !isSignedIn }

    public static func allItems() -> [RegisteredAdminItem] { state.withLock { Array($0.items.values) } }
}

// MARK: - Application Admin Console (`/_lyn/admin`)

public struct AdminPanelConfig: Sendable {
    public var prefix: String
    public var title: String
    public var ability: String?
    public var guardFn: (@Sendable (Request) -> Bool)?
    public var authenticate: (@Sendable (String, String, Request) -> [String: LynValue]?)?
    public var builtInLogin: Bool
    public var requireLogin: Bool
    public var autoDiscover: Bool
    public var allowedHosts: [String]
    public var studioUrl: String?

    public init(
        prefix: String = AdminPanel.defaultPrefix,
        title: String = "Lyn Admin Console",
        ability: String? = nil,
        guard guardFn: (@Sendable (Request) -> Bool)? = nil,
        authenticate: (@Sendable (String, String, Request) -> [String: LynValue]?)? = nil,
        builtInLogin: Bool = true,
        requireLogin: Bool = true,
        autoDiscover: Bool = true,
        allowedHosts: [String] = [],
        studioUrl: String? = nil
    ) {
        self.prefix = prefix
        self.title = title
        self.ability = ability
        self.guardFn = guardFn
        self.authenticate = authenticate
        self.builtInLogin = builtInLogin
        self.requireLogin = requireLogin
        self.autoDiscover = autoDiscover
        self.allowedHosts = allowedHosts
        self.studioUrl = studioUrl
    }
}

/// Application Admin Console matching `phpeir` `src/Admin/AdminPanel.php`:
/// - Exact charcoal+indigo Dark/Light SPA UI with 32 inline SVGs (0 emojis), Overview, Group Tabs,
///   9 typed renderers, CSV Import Studio, 4-tab Granular RBAC UI, bottom Docs dock + 9 full guides
/// - Fail-closed production check, host allow-list validation, rate-limited Login + real DB Quick Admin Sign-In
public final class AdminPanel: @unchecked Sendable {
    public static let defaultPrefix = "/_lyn/admin"
    public static let headerName = "X-Lyn-Admin"
    public static let hostsEnv = "LYN_ADMIN_HOSTS"
    public static let sessionAuthKey = "_lyn_admin_auth"

    public let config: AdminPanelConfig
    public let routes: RouteTable
    public let project: LynProject?

    public init(config: AdminPanelConfig = AdminPanelConfig(), routes: RouteTable, project: LynProject? = nil) throws {
        let hasEnvPassword = Self.envPassword
        if Env.isProduction() && config.guardFn == nil && config.ability == nil && config.authenticate == nil && !hasEnvPassword {
            throw LynFrameworkError("AdminPanel refuses to boot in production without guard, ability, authenticate, or LYN_ADMIN_PASSWORD[_HASH]")
        }
        self.config = config
        self.routes = routes
        self.project = project
    }

    private func adminResponse(_ res: Response) -> Response {
        res.withHeader("Cache-Control", "no-store")
            .withHeader("X-Content-Type-Options", "nosniff")
            .withHeader("X-Frame-Options", "DENY")
            .withHeader("Content-Security-Policy", "frame-ancestors 'none'")
            .withHeader("Cross-Origin-Resource-Policy", "same-origin")
            .withHeader("Referrer-Policy", "no-referrer")
    }

    public func handle(_ request: Request, rawPeerIp: String) -> Response {
        Auth.enterConsole()
        // Host allow-list validation (DNS rebinding protection when configured or in dev loopback)
        if let hostErr = hostError(for: request) {
            return adminResponse(Response.json(["error": .string(hostErr)], status: 403))
        }

        let sub = String(request.path.dropFirst(config.prefix.count))

        if sub == "/login" && (request.method == "GET" || request.method == "HEAD") {
            return adminResponse(Response.html(renderLoginHtml(request)))
        }

        if sub.hasPrefix("/api/") {
            if let refused = checkApiTransport(request) { return adminResponse(refused) }
            let action = String(sub.dropFirst(5))
            switch action {
            case "login": return adminResponse(apiLogin(request))
            case "logout": return adminResponse(apiLogout(request))
            case "dev-login": return adminResponse(apiDevLogin(request))
            default: break
            }
            if let authErr = authorizeAdmin(request, isApi: true) { return adminResponse(authErr) }
            switch action {
            case "schema": return adminResponse(apiSchema())
            case "invoke": return adminResponse(apiInvoke(request))
            case "rbac", "rbac/permissions", "rbac/roles", "rbac/groups", "rbac/inspect": return adminResponse(apiRbac(action, request))
            default: return adminResponse(Response.json(["error": .string("Unknown admin API '\(action)'")], status: 404))
            }
        }

        if sub.isEmpty || sub == "/" {
            if let authErr = authorizeAdmin(request, isApi: false) {
                if authErr.status == 401 && config.builtInLogin {
                    return adminResponse(Response.html(renderLoginHtml(request), status: 200))
                }
                return adminResponse(authErr)
            }
            return adminResponse(Response.html(renderConsoleHtml()))
        }
        return adminResponse(Response.text("Not Found", status: 404))
    }

    // MARK: - Security & Auth Gates

    private func hostError(for request: Request) -> String? {
        var envHosts: [String] = []
        if let raw = Env.get(Self.hostsEnv), !raw.isEmpty {
            envHosts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        }
        let configured = config.allowedHosts.map { $0.lowercased() } + envHosts
        guard !configured.isEmpty else { return nil }
        guard let bareHost = Request.hostOnly(request.host) else { return "Invalid Host header" }
        if configured.contains(bareHost) || bareHost == "localhost" || bareHost.hasSuffix(".localhost") || Request.bareIp(bareHost) != nil {
            return nil
        }
        return "Disallowed Admin Host '\(bareHost)'"
    }

    private func checkApiTransport(_ request: Request) -> Response? {
        guard request.header(Self.headerName) == "1" else {
            return Response.json(["error": .string("Missing \(Self.headerName): 1 header")], status: 403)
        }
        if request.isCrossSite() {
            return Response.json(["error": .string("Cross-site Admin API request refused")], status: 403)
        }
        return nil
    }

    private static var envPassword: Bool {
        ["LYN_ADMIN_PASSWORD", "LYN_ADMIN_PASSWORD_HASH", "ADMIN_PASSWORD", "ADMIN_PASSWORD_HASH"].contains { !(Env.get($0) ?? "").isEmpty }
    }
    private var hasPassword: Bool { Self.envPassword }

    private static let adminRoles: Set<String> = ["admin", "super", "superadmin", "super_admin", "owner"]

    /// Whether an account of the app may sign in here: it has the console's ability or, without one, an admin's role.
    private func isAdminAccount(_ user: [String: LynValue]) -> Bool {
        if let ability = config.ability, !ability.isEmpty { return Auth.can(ability, user: user) }
        return Self.adminRoles.contains((user["role"]?.stringValue ?? "").lowercased())
    }

    private func canUseQuickDevLogin(_ request: Request) -> Bool {
        !Env.isProduction() && request.isLocal
    }

    private func devAdminAccounts(_ request: Request) -> [[String: LynValue]] {
        guard canUseQuickDevLogin(request) else { return [] }
        let adminRoles: Set<String> = ["admin", "super", "superadmin", "super_admin", "owner"]
        let real = Auth.impersonatableAccounts(limit: 50).filter {
            adminRoles.contains(($0["role"]?.stringValue ?? "").lowercased())
        }
        if !real.isEmpty { return real }
        return [[
            "id": .string("dev-admin"),
            "name": .string("Local Dev Admin"),
            "email": .string("admin@localhost"),
            "role": .string("admin")
        ]]
    }

    private func currentAdminUser() -> [String: LynValue]? {
        if let adminSess = Session.get(Self.sessionAuthKey)?.dictionaryValue {
            return Auth.stripPassword(adminSess)
        }
        return Auth.user()
    }

    private func authorizeAdmin(_ request: Request, isApi: Bool) -> Response? {
        if let g = config.guardFn {
            if !g(request) {
                return isApi ? Response.json(["error": .string("Forbidden")], status: 403) : Response.html(renderForbiddenHtml("Access denied by admin guard."), status: 403)
            }
            return nil
        }
        // Who signed in at the console (or used the sign-in of development). A user of the app is not an admin for being
        // signed in: only an ability, when the console asks for one, can say so
        let console = Session.get(Self.sessionAuthKey)?.dictionaryValue
        if config.ability?.isEmpty ?? true {
            if console != nil { return nil }
            if !config.requireLogin && !hasPassword && config.authenticate == nil && !Env.isProduction() && request.isLocal {
                // The console opens by itself on this machine: who uses it is signed in as its local admin
                Session.put(Self.sessionAuthKey, .object(["id": "dev-admin", "name": "Local Dev Admin", "email": "admin@localhost", "role": "admin"]))
                return nil
            }
            return isApi ? Response.json(["error": .string("Unauthenticated")], status: 401) : Response.text("Unauthenticated", status: 401)
        }
        let user = currentAdminUser()
        if user == nil {
            return isApi ? Response.json(["error": .string("Unauthenticated")], status: 401) : Response.text("Unauthenticated", status: 401)
        }
        if let ability = config.ability, !ability.isEmpty {
            guard let u = user, Auth.can(ability, user: u) else {
                let reason = "Your account does not hold the required ability '\(ability)'."
                return isApi ? Response.json(["error": .string(reason)], status: 403) : Response.html(renderForbiddenHtml(reason), status: 403)
            }
        }
        return nil
    }

    private func apiLogin(_ request: Request) -> Response {
        guard request.method == "POST" else { return Response.json(["error": .string("Method not allowed")], status: 405) }
        let rl = RateLimiter.attempt(key: "lyn_admin_login:\(request.clientIp())", maxAttempts: 10, decaySeconds: 60)
        guard rl.allowed else {
            return Response.json(["error": .string("Too many login attempts")], status: 429, headers: [("Retry-After", String(rl.retryAfter))])
        }
        let body = (try? request.json()) ?? .object([:])
        let identity = (body["email"]?.stringValue ?? body["identity"]?.stringValue ?? body["username"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        let password = body["password"]?.stringValue ?? ""
        guard !identity.isEmpty, !password.isEmpty else {
            return Response.json(["error": .string("Email/username and password are required")], status: 422)
        }
        if let authFn = config.authenticate, let u = authFn(identity, password, request) {
            return finishAdminLogin(u, request: request)
        }
        let envUser = Env.get("LYN_ADMIN_EMAIL") ?? Env.get("LYN_ADMIN_USER") ?? "admin"
        let envHash = Env.get("LYN_ADMIN_PASSWORD_HASH") ?? Env.get("ADMIN_PASSWORD_HASH") ?? ""
        let envPass = Env.get("LYN_ADMIN_PASSWORD") ?? Env.get("ADMIN_PASSWORD") ?? ""
        if !envHash.isEmpty {
            if identity.lowercased() == envUser.lowercased() && LynCrypto.verifyPassword(password, against: envHash) {
                return finishAdminLogin(["id": .string("admin"), "email": .string(envUser), "name": .string("Administrator"), "role": .string("admin")], request: request)
            }
        } else if !envPass.isEmpty {
            if identity.lowercased() == envUser.lowercased() && LynCrypto.constantTimeEquals(password, envPass) {
                return finishAdminLogin(["id": .string("admin"), "email": .string(envUser), "name": .string("Administrator"), "role": .string("admin")], request: request)
            }
        }
        if config.authenticate == nil, let dbUser = Auth.attempt(identifier: identity, password: password, request: request), isAdminAccount(dbUser) {
            return finishAdminLogin(dbUser, request: request)
        }
        return Response.json(["error": .string("Invalid credentials")], status: 401)
    }

    private func finishAdminLogin(_ user: [String: LynValue], request: Request) -> Response {
        let clean = Auth.stripPassword(user)
        Session.regenerate(request: request)
        Session.put(Self.sessionAuthKey, .object(clean))
        return Response.json(["ok": .bool(true), "user": .object(clean)])
    }

    private func apiLogout(_ request: Request) -> Response {
        guard request.method == "POST" else { return Response.json(["error": .string("Method not allowed")], status: 405) }
        Session.forget(Self.sessionAuthKey)
        Auth.logout(request: request)
        return Response.json(["ok": .bool(true)])
    }

    private func apiDevLogin(_ request: Request) -> Response {
        guard request.method == "POST" else { return Response.json(["error": .string("Method not allowed")], status: 405) }
        guard canUseQuickDevLogin(request) else {
            return Response.json(["error": .string("Quick dev login is only available on loopback in development")], status: 403)
        }
        let body = (try? request.json()) ?? .object([:])
        let targetId = body["id"]?.coercedString ?? ""
        let adminRoles: Set<String> = ["admin", "super", "superadmin", "super_admin", "owner"]
        let accounts = Auth.impersonatableAccounts(limit: 50)
        if !targetId.isEmpty && targetId != "dev-admin" {
            guard let found = accounts.first(where: { $0["id"]?.coercedString == targetId || $0["email"]?.stringValue == targetId }) else {
                return Response.json(["error": .string("Admin account not found")], status: 404)
            }
            let role = (found["role"]?.stringValue ?? "").lowercased()
            guard adminRoles.contains(role) else {
                return Response.json(["error": .string("Selected account does not hold an admin role")], status: 403)
            }
            return finishAdminLogin(found, request: request)
        }
        if let firstAdmin = accounts.first(where: { adminRoles.contains(($0["role"]?.stringValue ?? "").lowercased()) }) {
            return finishAdminLogin(firstAdmin, request: request)
        }
        return finishAdminLogin(["id": .string("dev-admin"), "name": .string("Local Dev Admin"), "email": .string("admin@localhost"), "role": .string("admin"), "permissions": .array([.string("*")])], request: request)
    }

    // MARK: - Discovery & Invoke

    public func discoverItems() -> [RegisteredAdminItem] {
        var byId: [String: RegisteredAdminItem] = [:]
        var seenFn = Set<String>()
        for item in Admin.allItems() where !item.spec.hidden {
            byId[item.id] = item
            seenFn.insert(item.fn.lowercased())
        }
        if config.autoDiscover {
            // 1. Discover /api/admin* and /admin* endpoints from RouteTable
            for ep in routes.endpoints {
                if seenFn.contains(ep.name.lowercased()) { continue }
                let p = ep.path.lowercased()
                let n = ep.name.lowercased()
                let isAdminConv = p == "/admin" || p.hasPrefix("/admin/") || p == "/api/admin" || p.hasPrefix("/api/admin/") || p.contains("/admin/") || n.hasPrefix("admin_") || (ep.attributes.authAbility?.lowercased().contains("admin") ?? false)
                guard isAdminConv else { continue }
                let inferredType = Self.inferType(name: n, method: ep.method, hasUpload: ep.acceptsRawRequestOrUpload, hasParams: !ep.params.isEmpty)
                let inferredGroup = Self.inferGroup(path: ep.path)
                let danger = ep.method == "DELETE" || n.contains("delete") || n.contains("prune") || n.contains("purge")
                let spec = AdminSpec(
                    group: inferredGroup,
                    type: inferredType,
                    title: Self.humanize(ep.name),
                    ability: ep.attributes.authAbility,
                    confirm: danger ? "Are you sure you want to run \(Self.humanize(ep.name))?" : nil,
                    danger: danger
                )
                let id = "endpoint:\(ep.method):\(ep.path)"
                byId[id] = RegisteredAdminItem(
                    id: id, kind: "endpoint", fn: ep.name, method: ep.method, path: ep.path,
                    spec: spec, params: ep.params, fieldSpecs: [:], attributes: ep.attributes,
                    discovery: "convention", source: ep.sourceFile ?? "", handler: nil
                )
                seenFn.insert(ep.name.lowercased())
            }
            // 2. Discover admin_* RPCs from ServerRegistry
            for rpc in ServerRegistry.all() {
                if byId[rpc.name] != nil || seenFn.contains(rpc.name.lowercased()) { continue }
                let lower = rpc.name.lowercased()
                let isAdminConv = lower.hasPrefix("admin_") || lower.hasPrefix("admin") || (rpc.attributes.authAbility?.lowercased().contains("admin") ?? false)
                if isAdminConv {
                    let inferredType = Self.inferType(name: lower, method: "POST", hasUpload: false, hasParams: !rpc.params.isEmpty)
                    let danger = lower.contains("delete") || lower.contains("prune") || lower.contains("purge")
                    let spec = AdminSpec(
                        group: "Operations",
                        type: inferredType,
                        title: Self.humanize(rpc.name),
                        ability: rpc.attributes.authAbility,
                        confirm: danger ? "Are you sure you want to run \(Self.humanize(rpc.name))?" : nil,
                        danger: danger
                    )
                    byId[rpc.name] = RegisteredAdminItem(
                        id: rpc.name, kind: "rpc", fn: rpc.name, method: "POST", path: nil,
                        spec: spec, params: rpc.params, fieldSpecs: [:], attributes: rpc.attributes,
                        discovery: "convention", source: rpc.sourceFile ?? "", handler: nil
                    )
                    seenFn.insert(lower)
                }
            }
        }
        return byId.values.sorted { ($0.spec.order, ($0.spec.title ?? $0.id).lowercased(), $0.id) < ($1.spec.order, ($1.spec.title ?? $1.id).lowercased(), $1.id) }
    }

    private static func inferType(name: String, method: String, hasUpload: Bool, hasParams: Bool) -> AdminRendererType {
        if hasUpload && (name.contains("import") || name.contains("csv")) { return .import }
        if name.contains("import_") || name.contains("csv_import") { return .import }
        if name.contains("stats") || name.contains("metrics") || name.contains("kpi") || name.contains("summary") || name.contains("health") { return .stats }
        if name.contains("audit") || name.contains("log") || name.contains("activity") { return .log }
        if name.contains("chart") || name.contains("breakdown") || name.contains("distribution") { return .chart }
        if name.contains("info") || name.contains("detail") || name.contains("config") { return .detail }
        if method == "GET" || name.hasPrefix("list_") || name.hasPrefix("all_") { return .table }
        if method == "DELETE" || name.hasPrefix("delete_") || name.hasPrefix("prune_") || name.hasPrefix("run_") { return .action }
        return hasParams ? .form : .action
    }

    private static func inferGroup(path: String) -> String {
        let segs = path.split(separator: "/").map(String.init)
        for seg in segs {
            let l = seg.lowercased()
            if l == "api" || l == "admin" || seg.hasPrefix("{") { continue }
            return humanize(seg)
        }
        return "General"
    }

    private static func slugify(_ s: String) -> String {
        let lower = s.lowercased()
        let cleaned = lower.replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return cleaned.isEmpty ? "general" : cleaned
    }

    private static func humanize(_ s: String) -> String {
        let spaced = s.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
        return spaced.split(separator: " ").map { w in
            let str = String(w)
            return str.prefix(1).uppercased() + str.dropFirst()
        }.joined(separator: " ")
    }

    private func apiSchema() -> Response {
        if let project { _ = Permissions.discoverInProject(project) }
        let items = discoverItems()
        let regGroups = Admin.allGroups()

        var groupOrder: [String: (name: String, slug: String, icon: String, order: Int, desc: String, count: Int, types: [String: Int])] = [:]
        var byType: [String: Int] = [:]
        var endpointsCount = 0
        var rpcsCount = 0
        var adminRpcsCount = 0

        let itemsJson: [LynValue] = items.map { it in
            let t = it.spec.type.rawValue
            byType[t, default: 0] += 1
            if it.kind == "endpoint" { endpointsCount += 1 }
            else if it.kind == "rpc" { rpcsCount += 1 }
            else { adminRpcsCount += 1 }

            let gKey = it.spec.group.lowercased()
            let gMeta = regGroups[gKey]
            let gName = gMeta?.name ?? it.spec.group
            let gSlug = Self.slugify(gName)
            var entry = groupOrder[gKey] ?? (gName, gSlug, gMeta?.icon ?? "", gMeta?.order ?? it.spec.order, gMeta?.description ?? "", 0, [:])
            entry.count += 1
            entry.types[t, default: 0] += 1
            groupOrder[gKey] = entry

            let placeholders = it.path.map { p -> [String] in
                RouteTable.parseSegments(p).compactMap { seg in
                    if case .param(let n, _) = seg { return n }
                    return nil
                }
            } ?? []
            let placeholderSet = Set(placeholders)

            var hasUpload = false
            var hasRequired = false
            let paramsJson: [LynValue] = it.params.map { p in
                let f = it.fieldSpecs[p.name]
                let input: String
                if let explicit = f?.input { input = explicit }
                else if p.name == "file" || it.spec.type == .import && p.name.lowercased().contains("file") { input = "file" }
                else if !(f?.options.isEmpty ?? true) { input = "select" }
                else if p.type == .bool { input = "checkbox" }
                else if p.type == .array || p.type == .object { input = "json" }
                else if p.type == .int || p.type == .double { input = "number" }
                else if p.name.lowercased().contains("email") { input = "email" }
                else if p.name.lowercased().contains("password") { input = "password" }
                else if p.name.lowercased().contains("date") { input = "date" }
                else { input = "text" }

                if input == "file" { hasUpload = true }
                let req = f?.required ?? (!p.optional && p.defaultValue == nil)
                let defVal = f?.defaultValue ?? p.defaultValue
                if req && (defVal == nil || defVal == .null || defVal == .string("")) { hasRequired = true }
                let source = placeholderSet.contains(p.name) ? "path" : (it.kind == "endpoint" ? (it.method == "GET" || it.method == "DELETE" ? "query" : "body") : "rpc")
                var obj = OrderedMap()
                obj["name"] = .string(p.name)
                obj["label"] = .string(f?.label ?? Self.humanize(p.name))
                obj["type"] = .string(p.type.rawValue)
                // (what the page's form makes of its text)
                obj["phpType"] = .string(p.type == .double ? "float" : p.type == .array || p.type == .object ? "array" : p.type.rawValue)
                obj["input"] = .string(input)
                obj["required"] = .bool(req)
                obj["optional"] = .bool(!req)
                obj["default"] = defVal ?? .null
                obj["source"] = .string(source)
                if let ph = f?.placeholder { obj["placeholder"] = .string(ph) }
                if let h = f?.help { obj["help"] = .string(h) }
                if let opts = f?.options, !opts.isEmpty {
                    obj["options"] = .array(opts.map { .object([("value", .string($0)), ("label", .string($0))]) })
                }
                return .object(obj)
            }

            let defaultAuto = [.table, .stats, .chart, .log, .detail].contains(it.spec.type) && !hasRequired
            let autoLoad = it.spec.autoLoad ?? defaultAuto
            let defaultSubmit: String
            switch it.spec.type {
            case .table, .log: defaultSubmit = "Load"
            case .stats, .chart, .detail: defaultSubmit = "Fetch"
            case .form: defaultSubmit = "Submit"
            case .action: defaultSubmit = "Run Action"
            case .import: defaultSubmit = "Import CSV"
            case .custom: defaultSubmit = "Execute"
            }

            return .object([
                ("id", .string(it.id)),
                ("kind", .string(it.kind)),
                ("group", .string(gName)),
                ("groupSlug", .string(gSlug)),
                ("type", .string(t)),
                ("title", .string(it.spec.title ?? Self.humanize(it.fn))),
                ("description", .string(it.spec.description)),
                ("icon", .string(it.spec.icon)),
                ("order", .int(Int64(it.spec.order))),
                ("ability", it.spec.ability.map { .string($0) } ?? .null),
                ("method", .string(it.method)),
                ("path", it.path.map { .string($0) } ?? .null),
                ("fn", .string(it.fn)),
                ("placeholders", .array(placeholders.map { .string($0) })),
                ("hasUpload", .bool(hasUpload)),
                ("params", .array(paramsJson)),
                ("columns", .array(it.spec.columns.map { .string($0) })),
                ("attributes", .array(it.attributes.describe().map { .string($0) })),
                ("source", .string(it.source)),
                ("confirm", it.spec.confirm.map { .string($0) } ?? .null),
                ("danger", .bool(it.spec.danger)),
                ("autoLoad", .bool(autoLoad)),
                ("submitLabel", .string(it.spec.submitLabel ?? defaultSubmit)),
                ("discovery", .string(it.discovery))
            ])
        }

        let sortedGroups = groupOrder.values.sorted { ($0.order, $0.name.lowercased()) < ($1.order, $1.name.lowercased()) }
        let groupsJson: [LynValue] = sortedGroups.map { g in
            var tMap = OrderedMap()
            for (k, v) in g.types { tMap[k] = .int(Int64(v)) }
            return .object([
                ("name", .string(g.name)),
                ("slug", .string(g.slug)),
                ("icon", .string(g.icon)),
                ("order", .int(Int64(g.order))),
                ("description", .string(g.desc)),
                ("count", .int(Int64(g.count))),
                ("types", .object(tMap))
            ])
        }

        var byTypeObj = OrderedMap()
        for (k, v) in byType { byTypeObj[k] = .int(Int64(v)) }

        let user = currentAdminUser()
        let permsCount = Permissions.allPermissionObjects().count
        let rolesCount = Permissions.allRoles().count
        let userGroupsCount = Permissions.allGroups().count

        return Response.json([
            "ok": .bool(true),
            "title": .string(config.title),
            "prefix": .string(config.prefix),
            "framework": .string("lyn-swift"),
            "phpVersion": .string("Swift 6"),
            "rpcPath": .string(ServerRegistry.defaultPath),
            "studioUrl": config.studioUrl.map { .string($0) } ?? .null,
            "mode": .string((config.guardFn != nil || config.ability != nil || config.authenticate != nil) ? "guarded" : "dev-loopback"),
            "loggedIn": .bool(user != nil),
            "loginAvailable": .bool(config.builtInLogin),
            "user": user.map { .object($0) } ?? .null,
            "rbac": .bool((try? rbacAccess()) != nil),
            "rbacSummary": .object([
                ("permissions", .int(Int64(permsCount))),
                ("roles", .int(Int64(rolesCount))),
                ("groups", .int(Int64(userGroupsCount)))
            ]),
            "counts": .object([
                ("total", .int(Int64(items.count))),
                ("groups", .int(Int64(sortedGroups.count))),
                ("endpoints", .int(Int64(endpointsCount))),
                ("rpcs", .int(Int64(rpcsCount))),
                ("adminRpcs", .int(Int64(adminRpcsCount))),
                ("byType", .object(byTypeObj))
            ]),
            "groups": .array(groupsJson),
            "items": .array(itemsJson)
        ])
    }

    private func apiInvoke(_ request: Request) -> Response {
        guard request.method == "POST" else { return Response.json(["error": .string("Method not allowed")], status: 405) }
        let body = (try? request.json()) ?? .object([:])
        guard let id = body["id"]?.stringValue, !id.isEmpty else {
            return Response.json(["error": .string("Missing 'id'")], status: 400)
        }
        let argsDict = body["args"]?.dictionaryValue ?? [:]
        guard let item = discoverItems().first(where: { $0.id == id || $0.fn == id }) else {
            return Response.json(["error": .string("Unknown admin panel '\(id)'")], status: 404)
        }
        if let ability = item.spec.ability, !ability.isEmpty, !Auth.can(ability, user: currentAdminUser()) {
            return Response.json(["error": .string("Forbidden: missing ability '\(ability)'")], status: 403)
        }
        let start = Date()
        do {
            let result: LynValue
            if let direct = item.handler {
                result = try Attributes.callForRpc(name: item.id, attributes: item.attributes, request: request, namedArgs: argsDict) {
                    try direct(argsDict, request)
                }
            } else {
                let outcome = ServerRegistry.invokeSingle(fn: item.fn, rawArgs: .object(argsDict), request: request)
                if !outcome.ok {
                    var errObj: [String: LynValue] = ["error": .string(outcome.error ?? "Invoke failed")]
                    if let d = outcome.data { errObj["data"] = .object(d) }
                    return Response.json(errObj, status: outcome.status)
                }
                result = outcome.result
            }
            let ms = (Date().timeIntervalSince(start) * 1000.0 * 100).rounded() / 100
            return Response.json(["ok": .bool(true), "result": result, "durationMs": .double(ms)])
        } catch let err as ValidationError {
            return Response.json(["error": .string(err.message), "data": .object(err.rpcData)], status: 422)
        } catch let err as RpcError {
            var out: [String: LynValue] = ["error": .string(err.message)]
            if let d = err.data { out["data"] = .object(d) }
            return Response.json(out, status: err.status)
        } catch {
            return Response.json(["error": .string(ErrorLog.text(error, at: "admin item \(item.id)"))], status: 500)
        }
    }

    // MARK: - Granular RBAC API (1:1 phpeir schema)

    /// The permission to manage roles, for somebody who is no admin.
    public static let rbacAbility = "admin.rbac"

    /// What the caller may change in Access Control. Getting into the console isn't enough for it: a support account could
    /// give itself every permission. Who has no full access can't give, take away or edit what they don't hold themselves.
    private struct RbacAccess {
        let user: [String: LynValue]?
        let full: Bool

        func require(_ permissions: [String]) throws {
            for key in full ? [] : permissions.flatMap(Permissions.splitKeys) where !Permissions.allowed(key, user: user) {
                throw RpcError("You don't hold the permission '\(key)' yourself", status: 403)
            }
        }
        func require(role id: Int) throws {
            if full { return }
            guard let role = Permissions.allRoles().first(where: { $0.id == id }) else { throw RpcError("There is no role \(id)", status: 403) }
            try require(role.permissions)
        }
        func require(group id: Int) throws {
            if full { return }
            guard let group = Permissions.allGroups().first(where: { $0.id == id }) else { throw RpcError("There is no group \(id)", status: 403) }
            for role in group.roleIds { try require(role: role) }
        }
    }

    private func rbacAccess() throws -> RbacAccess {
        guard let user = currentAdminUser() else {
            // The app's own guard let in somebody that it doesn't name
            if config.guardFn != nil { return RbacAccess(user: nil, full: true) }
            throw RpcError("Unauthenticated", status: 401)
        }
        let role = (user["role"]?.stringValue ?? "").lowercased()
        // `authenticate` vouches for its users when it doesn't tell them apart by role
        let vouched = config.authenticate != nil && config.ability == nil && config.guardFn == nil && role.isEmpty
        let full = Self.adminRoles.contains(role) || vouched || Permissions.allowed("*", user: user)
        guard full || Permissions.allowed(Self.rbacAbility, user: user) else {
            throw RpcError("Access Control needs an admin's role or the permission '\(Self.rbacAbility)'", status: 403)
        }
        return RbacAccess(user: user, full: full)
    }

    private func apiRbac(_ action: String, _ request: Request) -> Response {
        do {
            let access = try rbacAccess()
            switch action {
            case "rbac": return apiRbacState()
            case "rbac/permissions": return try apiRbacPermissions(request, access)
            case "rbac/roles": return try apiRbacRoles(request, access)
            case "rbac/groups": return try apiRbacGroups(request, access)
            default: return apiRbacInspect(request)
            }
        } catch let e as RpcError {
            return Response.json(["ok": .bool(false), "error": .string(e.message)], status: e.status)
        } catch {
            return Response.json(["ok": .bool(false), "error": .string(ErrorLog.text(error, at: "admin \(action)"))], status: 500)
        }
    }

    private func serializeRole(_ r: RoleRecord, groups: [UserGroupRecord]) -> LynValue {
        let gCount = groups.filter { $0.roleIds.contains(r.id) }.count
        return .object([
            ("id", .int(Int64(r.id))),
            ("slug", .string(r.slug)),
            ("name", .string(r.name)),
            ("description", .string(r.description)),
            ("isSystem", .bool(r.isSystem)),
            ("permissions", .array(r.permissions.map { .string($0) })),
            ("permissionCount", .int(Int64(r.permissions.count))),
            ("groupCount", .int(Int64(gCount)))
        ])
    }

    private func serializeGroup(_ g: UserGroupRecord, rolesById: [Int: RoleRecord]) -> LynValue {
        var eff = Set<String>()
        for rid in g.roleIds {
            if let role = rolesById[rid] { eff.formUnion(role.permissions) }
        }
        return .object([
            ("id", .int(Int64(g.id))),
            ("slug", .string(g.slug)),
            ("name", .string(g.name)),
            ("description", .string(g.description)),
            ("roleIds", .array(g.roleIds.map { .int(Int64($0)) })),
            ("memberIds", .array(g.memberIds.map { .string($0) })),
            ("memberCount", .int(Int64(g.memberIds.count))),
            ("effectivePermissions", .array(eff.sorted().map { .string($0) }))
        ])
    }

    private func apiRbacState() -> Response {
        if Db.isConnected() { try? Permissions.ensureTables() }
        if let project { _ = Permissions.discoverInProject(project) }
        let perms: [LynValue] = Permissions.allPermissionObjects().map { p in
            let structuredSources: [LynValue] = p.sources.map { s in
                .object([("kind", .string(p.isCustom ? "custom" : "discovered")), ("file", .string(s)), ("tag", .string("")), ("component", .string("")), ("line", .int(0))])
            }
            return .object([
                ("key", .string(p.key)),
                ("label", .string(p.label)),
                ("category", .string(p.category)),
                ("description", .string(p.description)),
                ("kind", .string(p.isCustom ? "custom" : "discovered")),
                ("isCustom", .bool(p.isCustom)),
                ("sources", .array(structuredSources))
            ])
        }
        let allRoles = Permissions.allRoles()
        let allGroups = Permissions.allGroups()
        var rolesById: [Int: RoleRecord] = [:]
        for r in allRoles { rolesById[r.id] = r }

        let rolesJson = allRoles.map { serializeRole($0, groups: allGroups) }
        let groupsJson = allGroups.map { serializeGroup($0, rolesById: rolesById) }
        let users: [LynValue] = Auth.impersonatableAccounts(limit: 200).map { u in
            .object([
                ("id", .string(u["id"]?.coercedString ?? "")),
                ("name", .string(u["name"]?.stringValue ?? u["email"]?.stringValue ?? "")),
                ("email", .string(u["email"]?.stringValue ?? "")),
                ("role", .string(u["role"]?.stringValue ?? ""))
            ])
        }
        return Response.json([
            "ok": .bool(true),
            "dbAvailable": .bool(Db.isConnected()),
            "permissions": .array(perms),
            "roles": .array(rolesJson),
            "groups": .array(groupsJson),
            "users": .array(users)
        ])
    }

    private func apiRbacPermissions(_ request: Request, _ access: RbacAccess) throws -> Response {
        let body = try change(request)
        if request.method == "DELETE" {
            let key = body["key"]?.stringValue ?? request.query["key"] ?? ""
            try access.require([key])
            Permissions.deleteCustomPermission(key)
            return Response.json(["ok": .bool(true), "deleted": .bool(true)])
        }
        let key = body["key"]?.stringValue ?? ""
        guard Permissions.isValidCustomKey(key) else {
            return Response.json(["ok": .bool(false), "error": .string("Invalid permission key '\(key)'")], status: 422)
        }
        let label = body["label"]?.stringValue ?? ""
        let category = body["category"]?.stringValue ?? "Custom"
        let desc = body["description"]?.stringValue ?? ""
        Permissions.define(key, label: label, category: category, description: desc, isCustom: true)
        return Response.json(["ok": .bool(true), "permission": .object([("key", .string(Permissions.normalizeKey(key))), ("label", .string(label)), ("category", .string(category)), ("description", .string(desc))])])
    }

    /// The body of a POST or DELETE: a GET changes nothing.
    private func change(_ request: Request) throws -> LynValue {
        guard ["POST", "DELETE"].contains(request.method) else { throw RpcError("Method not allowed", status: 405) }
        return request.body.isEmpty ? .object([:]) : try request.json()
    }

    private func id(_ body: LynValue, _ request: Request) throws -> Int {
        guard let id = body["id"]?.intValue ?? request.query["id"].flatMap(Int.init), id > 0 else { throw RpcError("Missing id", status: 400) }
        return id
    }

    private func apiRbacRoles(_ request: Request, _ access: RbacAccess) throws -> Response {
        let body = try change(request)
        if request.method == "DELETE" {
            let id = try id(body, request)
            try access.require(role: id)
            try Permissions.deleteRole(id: id)
            return Response.json(["ok": .bool(true), "deleted": .bool(true)])
        }
        let name = (body["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return Response.json(["ok": .bool(false), "error": .string("Role name is required")], status: 422) }
        let slug = body["slug"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let desc = body["description"]?.stringValue ?? ""
        let perms = body["permissions"]?.arrayValue?.compactMap(\.stringValue) ?? []
        try access.require(perms)
        let there = Permissions.allRoles()
        let r: RoleRecord
        if let id = body["id"]?.intValue, id > 0 {
            guard there.contains(where: { $0.id == id }) else { throw RpcError("There is no role \(id)", status: 404) }
            try access.require(role: id)
            if let slug, there.contains(where: { $0.slug == Permissions.slugify(slug) && $0.id != id }) { throw RpcError("Another role is called '\(slug)'", status: 422) }
            r = try Permissions.updateRole(id: id, name: name, description: desc, permissions: perms, slug: slug)
        } else {
            // (createRole() would change a role with this name)
            if there.contains(where: { $0.slug == Permissions.slugify(slug ?? name) }) { throw RpcError("There is a role '\(slug ?? name)' already", status: 422) }
            r = try Permissions.createRole(name: name, slug: slug, description: desc, permissions: perms)
        }
        return Response.json(["ok": .bool(true), "id": .int(Int64(r.id)), "slug": .string(r.slug), "role": serializeRole(r, groups: Permissions.allGroups())])
    }

    private func apiRbacGroups(_ request: Request, _ access: RbacAccess) throws -> Response {
        let body = try change(request)
        if request.method == "DELETE" {
            let id = try id(body, request)
            try access.require(group: id)
            try Permissions.deleteUserGroup(id: id)
            return Response.json(["ok": .bool(true), "deleted": .bool(true)])
        }
        let name = (body["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return Response.json(["ok": .bool(false), "error": .string("Group name is required")], status: 422) }
        let slug = body["slug"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let desc = body["description"]?.stringValue ?? ""
        let roleIds = body["roleIds"]?.arrayValue?.compactMap(\.intValue) ?? []
        let memberIds = body["memberIds"]?.arrayValue?.map(\.coercedString) ?? []
        for role in roleIds { try access.require(role: role) }
        let there = Permissions.allGroups()
        let g: UserGroupRecord
        if let id = body["id"]?.intValue, id > 0 {
            guard there.contains(where: { $0.id == id }) else { throw RpcError("There is no group \(id)", status: 404) }
            try access.require(group: id)
            if let slug, there.contains(where: { $0.slug == Permissions.slugify(slug) && $0.id != id }) { throw RpcError("Another group is called '\(slug)'", status: 422) }
            g = try Permissions.updateUserGroup(id: id, name: name, description: desc, roleIds: roleIds, memberIds: memberIds, slug: slug)
        } else {
            if there.contains(where: { $0.slug == Permissions.slugify(slug ?? name) }) { throw RpcError("There is a group '\(slug ?? name)' already", status: 422) }
            g = try Permissions.createUserGroup(name: name, slug: slug, description: desc, roleIds: roleIds, memberIds: memberIds)
        }
        var rolesById: [Int: RoleRecord] = [:]
        for r in Permissions.allRoles() { rolesById[r.id] = r }
        return Response.json(["ok": .bool(true), "id": .int(Int64(g.id)), "slug": .string(g.slug), "group": serializeGroup(g, rolesById: rolesById)])
    }

    private func apiRbacInspect(_ request: Request) -> Response {
        let uid = request.query["userId"] ?? currentAdminUser()?["id"]?.coercedString ?? ""
        let testKey = request.query["check"] ?? request.query["key"]
        let info = Permissions.inspectUser(userId: uid, testExpr: testKey)
        let effPerms = info["effectivePermissions"] ?? .array([])
        var out: [String: LynValue] = [
            "ok": .bool(true),
            // (who it is, not all of the row: there may be tokens in it)
            "user": .object(OrderedMap((info["user"]?.objectValue ?? OrderedMap()).filter { ["id", "name", "username", "email", "role"].contains($0.0) })),
            "groups": info["groups"] ?? .array([]),
            "roles": info["roles"] ?? .array([]),
            "permissions": effPerms,
            "effectivePermissions": effPerms,
            "matrix": info["matrix"] ?? .array([])
        ]
        if let k = testKey, !k.isEmpty {
            let allowed = info["testAllowed"]?.boolValue ?? false
            out["check"] = .object([("key", .string(k)), ("allowed", .bool(allowed))])
            out["testKey"] = .string(k)
            out["testAllowed"] = .bool(allowed)
        }
        return Response.json(out)
    }

    // MARK: - Admin Console HTML Templates (exact phpeir UI from Resources/ui/admin*.html)

    private func renderConsoleHtml() -> String {
        let baseJson = LynValue.string(config.prefix).toJSONString(htmlSafe: true)
        let titleEsc = Html.escape(config.title)
        let prefixEsc = Html.escape(config.prefix)
        if let tpl = Studio.loadUiResource("admin") {
            return tpl
                .replacingOccurrences(of: "__BASE_JSON__", with: baseJson)
                .replacingOccurrences(of: "__ADMIN_TITLE__", with: titleEsc)
                .replacingOccurrences(of: "__ADMIN_PREFIX__", with: prefixEsc)
        }
        return "<!doctype html><html><body><h1>\(titleEsc)</h1><p>Admin UI resource missing.</p></body></html>"
    }

    private func renderLoginHtml(_ request: Request) -> String {
        let baseJson = LynValue.string(config.prefix).toJSONString(htmlSafe: true)
        let titleEsc = Html.escape(config.title)
        let prefixEsc = Html.escape(config.prefix)
        let extSvg = "<svg class=\"ico\" width=\"12\" height=\"12\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6\"/><polyline points=\"15 3 21 3 21 9\"/><line x1=\"10\" y1=\"14\" x2=\"21\" y2=\"3\"/></svg>"
        let studioLink = (config.studioUrl.map { !$0.isEmpty ? "<a class=\"pill\" href=\"\(Html.escape($0))\"><span>Studio</span>\(extSvg)</a>" : "" }) ?? ""

        let devAccounts = devAdminAccounts(request)
        var devPickerHtml = ""
        if !devAccounts.isEmpty {
            let shieldSvg = "<svg class=\"ico\" width=\"13\" height=\"13\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z\"/></svg>"
            var rows = ""
            for acc in devAccounts {
                let aid = Html.escape(acc["id"]?.coercedString ?? "")
                let aname = Html.escape(acc["name"]?.stringValue ?? acc["email"]?.stringValue ?? "#\(aid)")
                let aemail = Html.escape(acc["email"]?.stringValue ?? "")
                let arole = Html.escape(acc["role"]?.stringValue ?? "admin")
                rows += "<button type=\"button\" class=\"dev-acc\" data-dev-id=\"\(aid)\">"
                    + "<span class=\"dev-acc-info\"><strong>\(aname)</strong>"
                    + (aemail.isEmpty ? "" : "<span class=\"dev-acc-mail\">\(aemail)</span>")
                    + "</span>"
                    + "<span class=\"dev-acc-right\"><span class=\"badge-admin\">\(arole)</span><span class=\"dev-go\">Sign In</span></span>"
                    + "</button>"
            }
            devPickerHtml = "<div class=\"dev-box\"><div class=\"dev-head\">\(shieldSvg)<span>Localhost Dev — Quick Admin Sign-In</span></div><div class=\"dev-list\">\(rows)</div></div>"
        }

        if let tpl = Studio.loadUiResource("admin_login") {
            return tpl
                .replacingOccurrences(of: "__BASE_JSON__", with: baseJson)
                .replacingOccurrences(of: "__ADMIN_TITLE__", with: titleEsc)
                .replacingOccurrences(of: "__ADMIN_PREFIX__", with: prefixEsc)
                .replacingOccurrences(of: "__STUDIO_LINK__", with: studioLink)
                .replacingOccurrences(of: "__DEV_PICKER__", with: devPickerHtml)
        }
        return "<!doctype html><html><body><h1>Sign in to \(titleEsc)</h1></body></html>"
    }

    private func renderForbiddenHtml(_ reason: String) -> String {
        let baseJson = LynValue.string(config.prefix).toJSONString(htmlSafe: true)
        let titleEsc = Html.escape(config.title)
        let reasonEsc = Html.escape(reason)
        if let tpl = Studio.loadUiResource("admin_forbidden") {
            return tpl
                .replacingOccurrences(of: "__BASE_JSON__", with: baseJson)
                .replacingOccurrences(of: "__ADMIN_TITLE__", with: titleEsc)
                .replacingOccurrences(of: "__REASON__", with: reasonEsc)
        }
        return "<!doctype html><html><body><h1>403 Forbidden</h1><p>\(reasonEsc)</p></body></html>"
    }

    public static func parseCsv(_ content: String) -> (headers: [String], rows: [[String: String]]) {
        Csv.parse(content)
    }
}
