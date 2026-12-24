import Foundation

public struct AdminPanelConfig: Sendable {
    public var prefix: String
    /// The console's name; without one, "<name in lyn.json> Admin"
    public var title: String?
    public var ability: String?
    public var guardFn: (@Sendable (Request) -> Bool)?
    public var authenticate: (@Sendable (String, String, Request) -> [String: LynValue]?)?
    public var builtInLogin: Bool
    /// While developing without a password or a rule of your own: whether to ask who it is. By default when there are
    /// accounts (the table `users`); otherwise the console opens for the developer at this computer.
    public var requireLogin: Bool?
    public var autoDiscover: Bool
    public var allowedHosts: [String]
    public var studioUrl: String?

    public init(
        prefix: String = AdminPanel.defaultPrefix,
        title: String? = nil,
        ability: String? = nil,
        guard guardFn: (@Sendable (Request) -> Bool)? = nil,
        authenticate: (@Sendable (String, String, Request) -> [String: LynValue]?)? = nil,
        builtInLogin: Bool = true,
        requireLogin: Bool? = nil,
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

/// The admin console (`/_lyn/admin`), for an app's own admin functions, in production too: the page is the same in every
/// Lyn port, and this is its API (lyn-php's docs/studio-api.md). Who may use it is decided here; signing in is in
/// AdminSignIn.swift, the items in AdminItems.swift, roles and groups in AdminRbac.swift.
public final class AdminPanel: @unchecked Sendable {
    public static let defaultPrefix = "/_lyn/admin"
    public static let headerName = "X-Lyn-Admin"
    public static let hostsEnv = "LYN_ADMIN_HOSTS"
    public static let sessionAuthKey = "_lyn_admin_auth"

    /// The console of the app that answers this request
    static let serving = PerRequest<AdminPanel?>(nil)

    public let config: AdminPanelConfig
    public let routes: RouteTable
    public let project: LynProject?
    let title: String
    let prefix: String
    /// Whether the app reloads by itself: then it is being developed, also with a password
    private let isHot: @Sendable () -> Bool

    public convenience init(config: AdminPanelConfig = AdminPanelConfig(), routes: RouteTable, project: LynProject? = nil) throws {
        try self.init(config: config, routes: routes, project: project) { false }
    }

    init(config: AdminPanelConfig, routes: RouteTable, project: LynProject?, isHot: @escaping @Sendable () -> Bool) throws {
        self.config = config
        self.routes = routes
        self.project = project
        self.isHot = isHot
        title = config.title ?? project?.config.name.map { "\($0) Admin" } ?? "Lyn Admin"
        let path = config.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        prefix = path.isEmpty ? Self.defaultPrefix : "/\(path)"
        if Env.isProduction() && !hasExplicitAccess {
            throw LynFrameworkError("AdminPanel refuses to boot in production without guard, ability, authenticate, or LYN_ADMIN_PASSWORD[_HASH]\(Env.unknownStageNote)")
        }
    }

    public static func parseCsv(_ content: String) -> (headers: [String], rows: [[String: String]]) { Csv.parse(content) }

    func handles(_ path: String) -> Bool { path == prefix || path.hasPrefix(prefix + "/") }

    // MARK: Answers

    public func handle(_ request: Request) -> Response {
        let session = consoleUser(request)
        Auth.enterConsole(as: session)
        defer { Auth.enterConsole(as: nil) }
        return answer(request, session).withHeader("Cache-Control", "no-store").withHeader("X-Content-Type-Options", "nosniff")
            .withHeader("X-Frame-Options", "DENY").withHeader("Content-Security-Policy", "frame-ancestors 'none'")
            .withHeader("Cross-Origin-Resource-Policy", "same-origin").withHeader("Referrer-Policy", "no-referrer")
    }

    /// - session: who signed in at the console, if that still holds
    private func answer(_ request: Request, _ session: [String: LynValue]?) -> Response {
        let sub = String(request.path.dropFirst(prefix.count))
        // Before signing in too: who may not be here gets no sign-in page
        if let refused = hostError(request) ?? closedError(sub) ?? notLocalError(request) { return refused }
        let isApi = sub.hasPrefix("/api/")
        let action = String(sub.dropFirst(5))
        if sub == "/login" {
            guard ["GET", "HEAD"].contains(request.method) else { return notAllowed("GET, HEAD") }
            return Response.html(signInPage(request))
        }
        if isApi {
            if let refused = request.foreignCall(header: Self.headerName, to: "Lyn Admin") { return error(refused, 403) }
            if let change = ["login": signIn, "logout": signOut, "dev-login": quickSignIn][action] {
                return request.method == "POST" ? run(action) { try change(request) } : notAllowed("POST")
            }
        }
        let user = session ?? appUser()
        if let refused = accessError(request, session, user, isApi: isApi) { return refused }
        if sub.isEmpty || sub == "/" {
            guard ["GET", "HEAD"].contains(request.method) else { return notAllowed("GET, HEAD") }
            return Response.html(SharedPages.admin(prefix: prefix, title: title))
        }
        guard isApi else { return Response.text("Not Found", status: 404) }
        return run(action) { try api(action, request, user) }
    }

    private func api(_ action: String, _ request: Request, _ user: [String: LynValue]?) throws -> Response {
        func reads(_ answer: () throws -> LynValue) rethrows -> Response { request.method == "GET" ? Response.json(try answer()) : notAllowed("GET") }
        switch action {
        case "schema": return Response.json(schema(user))
        case "docs": return reads { ["ok": true, "sections": PortInfo.adminDocs()] }
        case "invoke": return request.method == "POST" ? try invoke(request, user) : notAllowed("POST")
        case "rbac": return try reads { try rbac(try rbacAccess(user)) }
        case "rbac/permissions": return try changePermissions(request, try rbacAccess(user))
        case "rbac/roles": return try changeRoles(request, try rbacAccess(user))
        case "rbac/groups": return try changeGroups(request, try rbacAccess(user))
        case "rbac/inspect":
            _ = try rbacAccess(user)
            return try reads { try inspect(request) }
        default: return error("Unknown admin API endpoint", 404)
        }
    }

    private func run(_ action: String, _ body: () throws -> Response) -> Response {
        do {
            return try body()
        } catch let e as RpcError {
            return error(e.message, e.status)
        } catch let e as Unreachable {
            return accountsUnreachable(e.cause, isApi: true)
        } catch {
            return self.error(ErrorLog.text(error, at: "admin \(action)"), 500)
        }
    }

    func error(_ message: String, _ status: Int, headers: [(String, String)] = []) -> Response {
        Response.json(["ok": false, "error": .string(Mask.message(message))], status: status, headers: headers)
    }
    func notAllowed(_ methods: String) -> Response { error("Method Not Allowed", 405, headers: [("Allow", methods)]) }

    private func forbidden(_ reason: String, isApi: Bool) -> Response {
        isApi ? error(reason, 403) : Response.html(SharedPages.forbidden(prefix: prefix, title: title, reason: reason), status: 403)
    }

    // MARK: Who may ask

    static var hasPassword: Bool { environment("PASSWORD_HASH") != nil || environment("PASSWORD") != nil }

    /// LYN_ADMIN_<key> or ADMIN_<key>.
    static func environment(_ key: String) -> String? {
        ["LYN_ADMIN_", "ADMIN_"].lazy.compactMap { Env.get($0 + key)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    var ability: String? { config.ability.flatMap { $0.isEmpty ? nil : $0 } }
    /// The app chose who may come in.
    private var hasOwnRule: Bool { config.guardFn != nil || ability != nil || config.authenticate != nil }
    /// Something besides being at this computer decides who gets in.
    var hasExplicitAccess: Bool { hasOwnRule || Self.hasPassword }
    /// Nothing but being at this computer decides it, which is for development only.
    var isDevelopersOnly: Bool { !hasExplicitAccess && !Env.isProduction() }
    /// Whether people have to sign in at the console (an ability can also come with an account of the app).
    private var needsSignIn: Bool { isDevelopersOnly ? config.requireLogin ?? Auth.hasTable : true }

    /// With an access rule of its own, or a password on a server, the app may be reached by any name. While it is developed
    /// a password doesn't change what the check is for: another site's page that reaches this computer.
    private func hostError(_ request: Request) -> Response? {
        let allowed = Request.hostNames(config.allowedHosts, env: Self.hostsEnv)
        let local = !hasOwnRule && (!Self.hasPassword || isHot() && !Env.isProduction())
        guard local || !allowed.isEmpty, let shown = request.unknownHost(allowed: allowed, local: local) else { return nil }
        return error("Lyn Admin does not answer to Host '\(shown)'. Add \(Self.hostsEnv)=\(shown) or pass allowedHosts to app.enableAdmin().", 403)
    }

    /// `requireLogin: false` is the developer's way in. In production it opens the console to nobody, also not with the password.
    private func closedError(_ sub: String) -> Response? {
        guard config.requireLogin == false, Env.isProduction(), config.guardFn == nil, ability == nil else { return nil }
        return forbidden("AdminPanelConfig(requireLogin: false) opens the console only while developing, and this app runs in production. Leave it out, so that people sign in, or decide with ability: or guard: who may come in.", isApi: sub.hasPrefix("/api/"))
    }

    private func notLocalError(_ request: Request) -> Response? {
        guard isDevelopersOnly, !LocalVisitor.isLocal(request) else { return nil }
        return error("Lyn Admin is restricted to localhost in dev mode unless an ability, authenticator, or guard is configured" + LocalVisitor.reason(request), 403)
    }

    private func accessError(_ request: Request, _ session: [String: LynValue]?, _ user: [String: LynValue]?, isApi: Bool) -> Response? {
        func signInFirst() -> Response {
            if isApi || request.expectsJson { return error("Unauthenticated", 401) }
            return config.builtInLogin ? Response.html(signInPage(request)) : Response.redirect(Auth.loginRedirectPath, status: 302, external: true)
        }
        if let guardFn = config.guardFn { return guardFn(request) ? nil : forbidden("Your request was rejected by the configured admin guard.", isApi: isApi) }
        // Whether people have to sign in, and who somebody is, stands in the database: when that can't be read, nobody comes in
        let isOpen = isDevelopersOnly && config.requireLogin == false
        if session == nil, ability == nil ? !isOpen : user == nil, !Self.hasPassword, config.authenticate == nil {
            do { _ = try Self.reading { try Auth.checkedTable() } } catch { return accountsUnreachable((error as? Unreachable)?.cause ?? error, isApi: isApi || request.expectsJson) }
        }
        if let ability {
            guard let user else { return signInFirst() }
            return Auth.can(ability, user: user) ? nil : forbidden("Signed-in account lacks the required '\(ability)' permission.", isApi: isApi)
        }
        return needsSignIn && session == nil ? signInFirst() : nil
    }

    /// The accounts can't be read, with the driver's reason.
    struct Unreachable: Error { let cause: any Error }
    static func reading<T>(_ body: () throws -> T) throws -> T { do { return try body() } catch { throw Unreachable(cause: error) } }

    /// Whether the app has accounts can't be told, so nobody comes in until its database answers.
    private func accountsUnreachable(_ cause: any Error, isApi: Bool) -> Response {
        ErrorLog.reportNowAndThen(cause, at: "admin: reading the accounts")
        let reason = "The database can't be reached, so Lyn can't check whether this console asks for a sign-in. The server's terminal or log has the details."
        return isApi ? error(reason, 503) : forbidden(reason, isApi: false)
    }

    /// Whether this request may use the console: its functions have URLs of their own, which are for the same people.
    func admits(_ request: Request) -> Bool {
        let session = consoleUser(request)
        // (without a sign-in, only being here lets somebody in: a page of another site that is open here must not)
        if session == nil && request.isCrossSite() { return false }
        return hostError(request) == nil && closedError("") == nil && notLocalError(request) == nil
            && accessError(request, session, session ?? appUser(), isApi: true) == nil
    }

    /// Who is signed in to the app, as their account is now: one that was deleted is nobody.
    private func appUser() -> [String: LynValue]? {
        guard let user = Auth.user(), let id = user["id"], !id.isNull, Auth.hasTable, Auth.isFromTable else { return Auth.user() }
        return Auth.row(id: id).map { user.merging(Auth.stripPassword($0)) { $1 } }
    }
}
