import Foundation

/// All 9 typed Admin Console renderers matching `phpeir` `Admin::TYPES`.
public enum AdminRendererType: String, Sendable, CaseIterable {
    case table, stats, chart, log, detail, form, `import`, action, custom
}
public typealias AdminPanelType = AdminRendererType

/// `@Admin` attribute specification (all 15 fields matching `phpeir` `src/Admin.php`).
public struct AdminSpec: Sendable {
    public let group: String
    public let type: AdminRendererType
    public let title: String?
    public let description: String
    public let icon: String
    public let order: Int
    public let groupOrder: Int?
    public let ability: String?
    public let fields: [String: String]
    public let columns: [String]
    public let confirm: String?
    public let danger: Bool
    public let autoLoad: Bool?
    public let submitLabel: String?
    public let hidden: Bool

    public init(
        group: String = "General",
        type: AdminRendererType = .action,
        title: String? = nil,
        description: String = "",
        icon: String = "",
        order: Int = 100,
        groupOrder: Int? = nil,
        ability: String? = nil,
        fields: [String: String] = [:],
        columns: [String] = [],
        confirm: String? = nil,
        danger: Bool = false,
        autoLoad: Bool? = nil,
        submitLabel: String? = nil,
        hidden: Bool = false
    ) {
        self.group = group
        self.type = type
        self.title = title
        self.description = description
        self.icon = icon
        self.order = order
        self.groupOrder = groupOrder
        self.ability = ability
        self.fields = fields
        self.columns = columns
        self.confirm = confirm
        self.danger = danger
        self.autoLoad = autoLoad
        self.submitLabel = submitLabel
        self.hidden = hidden
    }
}

/// Per-handler rate limit declaration (`@RateLimit(max: 60, decaySeconds: 60, by: "ip")`).
public struct RateLimitSpec: Sendable, Equatable {
    public let max: Int
    public let decaySeconds: Int
    public let by: String

    public init(max: Int = 60, decaySeconds: Int = 60, by: String = "ip") {
        self.max = max
        self.decaySeconds = decaySeconds
        self.by = by
    }
}

/// Unified security & middleware attribute bundle enforced identically on Pages, Layouts, Endpoints, and RPCs (H-13).
public struct HandlerAttributes: Sendable {
    public var authRequired: Bool
    public var authAbility: String?
    public var permissions: [PermissionSpec]
    public var rateLimits: [RateLimitSpec]
    public var middlewareNames: [String]
    public var middlewares: [any MiddlewareProtocol]
    public var service: String?

    /// Whether something decides who may pass (a rate limit only says how often).
    public var isGuarded: Bool {
        authRequired || permissions.contains(where: \.enforce) || !middlewareNames.isEmpty || !middlewares.isEmpty
    }

    public init(
        authRequired: Bool = false,
        authAbility: String? = nil,
        permissions: [PermissionSpec] = [],
        rateLimits: [RateLimitSpec] = [],
        middlewareNames: [String] = [],
        middlewares: [any MiddlewareProtocol] = [],
        service: String? = nil
    ) {
        self.authRequired = authRequired
        self.authAbility = authAbility
        self.permissions = permissions
        self.rateLimits = rateLimits
        self.middlewareNames = middlewareNames
        self.middlewares = middlewares
        self.service = service
    }

    public var isProtected: Bool {
        authRequired || authAbility != nil || !permissions.isEmpty || !rateLimits.isEmpty || !middlewareNames.isEmpty || !middlewares.isEmpty
    }

    public func describe() -> [String] {
        var list: [String] = []
        if authRequired {
            list.append(authAbility.map { "@Auth(\"\($0)\")" } ?? "@Auth")
        }
        for p in permissions { list.append("@Permission(\"\(p.key)\")") }
        for r in rateLimits { list.append("@RateLimit(max: \(r.max), decaySeconds: \(r.decaySeconds)\(r.by == "ip" || r.by.isEmpty ? "" : ", by: \"\(r.by)\""))") }
        for m in middlewareNames { list.append("@Middleware(\"\(m)\")") }
        for m in middlewares { list.append("@Middleware(\"\(m.middlewareName)\")") }
        if let s = service { list.append("@Service(\"\(s)\")") }
        return list
    }
}

/// Unified attribute enforcement engine (`RateLimit` -> `Auth` -> `Permission` -> `Middleware`, H-13).
public enum Attributes {
    private static let namedMiddlewares = Locked<[String: any MiddlewareProtocol]>([:])

    public static func registerMiddleware(_ name: String, _ middleware: any MiddlewareProtocol) {
        namedMiddlewares.withLock { $0[name] = middleware }
    }

    public static func resetMiddlewares() {
        namedMiddlewares.withLock { $0.removeAll() }
    }

    private static func resolveMiddlewares(_ attrs: HandlerAttributes) throws -> [any MiddlewareProtocol] {
        var resolved = attrs.middlewares
        for name in attrs.middlewareNames {
            // H-13 fail-closed: unknown named middleware denies execution
            guard let mw = namedMiddlewares.withLock({ $0[name] }) else {
                throw RpcError("Unknown middleware '\(name)'", status: 500)
            }
            resolved.append(mw)
        }
        return resolved
    }

    /// Uses up one call of a limit and says whether there was one. It counts by the visitor's address, or with `by` by the
    /// argument of that name. A call may give several values for it, in the URL and in the body, and only the function
    /// knows which it reads: each of them counts.
    private static func attempt(_ spec: RateLimitSpec, scope: String, request: Request, given: [LynValue?]) -> RateLimiter.Result {
        var counters = ["\(scope):\(spec.decaySeconds)s:\(RateLimiter.addressKey(request.clientIp()))"]
        if spec.by != "ip" && !spec.by.isEmpty {
            let values = Set(given.compactMap { $0 == .null ? nil : $0?.coercedString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            if !values.isEmpty { counters = values.sorted().map { "\(scope):\(spec.decaySeconds)s:\(spec.by)=\(LynCrypto.sha256Hex($0))" } }
        }
        let results = counters.map { RateLimiter.attempt(key: $0, maxAttempts: spec.max, decaySeconds: spec.decaySeconds) }
        return results.first { !$0.allowed } ?? results[0]
    }

    /// Enforces attributes for HTTP pages, layouts, and endpoints (H-13). `sent` is what the body has as JSON.
    public static func wrapHttp(
        scope: String,
        attributes: HandlerAttributes,
        request: Request,
        isPage: Bool,
        sent: [String: LynValue] = [:],
        handler: @escaping @Sendable (Request) throws -> Response
    ) throws -> Response {
        // 1. RateLimit
        for rl in attributes.rateLimits {
            let inUrl = [request.routeParams[rl.by], request.query[rl.by], request.formFields[rl.by]].map { $0.map(LynValue.string) }
            let res = attempt(rl, scope: scope, request: request, given: inUrl + [sent[rl.by]])
            if !res.allowed {
                let headers: [(String, String)] = [
                    ("Retry-After", String(res.retryAfter)),
                    ("X-RateLimit-Limit", String(res.limit)),
                    ("X-RateLimit-Remaining", "0")
                ]
                if isPage && !request.expectsJson {
                    return Response.text("Too Many Requests", status: 429, headers: headers)
                }
                return Response.json(["error": .string("Too many requests"), "retryAfter": .int(Int64(res.retryAfter))], status: 429, headers: headers)
            }
        }

        // 2. Auth
        if attributes.authRequired {
            guard let user = Auth.user(from: request) else {
                if isPage && !request.expectsJson {
                    return Response.redirect(Auth.loginRedirectPath, status: 302, external: true)
                }
                return Response.json(["error": .string("Unauthenticated")], status: 401)
            }
            if let ability = attributes.authAbility, !Auth.can(ability, user: user, request: request) {
                if isPage && !request.expectsJson {
                    return Response.text("Forbidden", status: 403)
                }
                return Response.json(["error": .string("Forbidden: missing ability '\(ability)'")], status: 403)
            }
        }

        // 3. Permission (fail-closed)
        for perm in attributes.permissions where perm.enforce {
            guard let user = Auth.user(from: request) else {
                if isPage && !request.expectsJson {
                    return Response.redirect(Auth.loginRedirectPath, status: 302, external: true)
                }
                return Response.json(["error": .string("Unauthenticated")], status: 401)
            }
            if !Permissions.allowed(perm.key, user: user) {
                if isPage && !request.expectsJson {
                    return Response.text("Forbidden", status: 403)
                }
                return Response.json(["error": .string("Missing permission '\(perm.key)'")], status: 403)
            }
        }

        // 4. Middleware stack
        let mws = try resolveMiddlewares(attributes)
        if mws.isEmpty {
            return try handler(request)
        }
        return try Pipeline.run(request: request, middlewares: mws, destination: handler)
    }

    /// Enforces attributes for RPC server functions and Admin invocations (H-13).
    public static func callForRpc(
        name: String,
        attributes: HandlerAttributes,
        request: Request,
        namedArgs: [String: LynValue] = [:],
        invoke: @escaping @Sendable () throws -> LynValue
    ) throws -> LynValue {
        // 1. RateLimit
        for rl in attributes.rateLimits {
            let res = attempt(rl, scope: "rpc:\(name)", request: request, given: [namedArgs[rl.by]])
            if !res.allowed {
                throw RpcError("Too many requests", status: 429, data: ["retryAfter": .int(Int64(res.retryAfter))])
            }
        }

        // 2. Auth
        if attributes.authRequired {
            guard let user = Auth.user(from: request) else {
                throw RpcError("Unauthenticated", status: 401)
            }
            if let ability = attributes.authAbility, !Auth.can(ability, user: user, request: request) {
                throw RpcError("Forbidden: missing ability '\(ability)'", status: 403)
            }
        }

        // 3. Permission
        for perm in attributes.permissions where perm.enforce {
            guard let user = Auth.user(from: request) else {
                throw RpcError("Unauthenticated", status: 401)
            }
            if !Permissions.allowed(perm.key, user: user) {
                throw RpcError("Missing permission '\(perm.key)'", status: 403)
            }
        }

        // 4. Middleware
        let mws = try resolveMiddlewares(attributes)
        if mws.isEmpty {
            return try invoke()
        }
        let resultBox = Locked<LynValue>(.null)
        let response = try Pipeline.run(request: request, middlewares: mws) { _ in
            let v = try invoke()
            resultBox.current = v
            return Response.noContent()
        }
        if response.status >= 400 {
            let said = (try? LynValue.parseJSON(response.body))?["error"]?.stringValue ?? response.bodyString
            throw RpcError(said.isEmpty ? "Blocked by middleware" : said, status: response.status)
        }
        return resultBox.current
    }
}
