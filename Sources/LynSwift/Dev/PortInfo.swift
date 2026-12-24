import Foundation

/// What Studio's and the admin console's pages show that differs between Lyn's ports: the framework's name, language and file
/// extension, the sections this port has, and the texts and code samples in Swift. The pages themselves (Resources/ui) are the
/// same files in every port: lyn-php's docs/studio-api.md says what they ask for.
///
/// The texts are HTML that is written here, never somebody's data: the pages put them in as they are.
enum PortInfo {
    /// Every section of Studio (tab.section); the page hides those a port leaves out.
    static let studioFeatures = [
        "overview.summary", "overview.env", "overview.cache",
        "routes.pages", "routes.endpoints", "routes.rpc", "routes.services", "routes.playground",
        "graph",
        "auth.impersonation", "auth.matrix", "auth.global", "auth.builtin",
        "db.tables", "db.sql", "db.migrations", "db.queue", "db.connections",
        "activity.live", "activity.schedules", "activity.mail", // (Lyn Swift has no durable workflows and no tracing)
        "ui.catalog", "ui.remote", "ui.crud", "ui.export", "ui.install",
        "profiler",
        "diagnostics", "diagnostics.files"
    ]

    /// Every feature of the admin console; the page hides the tabs of those a port leaves out.
    static let adminFeatures = ["groups", "login", "devLogin", "rbac", "rbac.inspect", "docs", "csv.import", "csv.export"]

    /// ext: what the project's generators write, without the dot.
    static func framework(_ ext: String?) -> LynValue { [
        "name": "Lyn Swift", "id": "lyn-swift", "lang": "swift", "version": .string(CliApplication.version), "fileExt": .string("." + (ext ?? SourceFile.extensions[0])),
        "runtime": "Swift", "runtimeVersion": .string(swiftVersion), "componentsRepo": .string(RemoteRegistry.defaultRepo),
        "keywords": .array(["func", "let", "var", "struct", "enum", "class", "guard", "return", "import", "throws", "try", "public", "static", "some", "nil", "String", "Int", "Bool", "Double", "LynNode", "LynValue", "state", "lyns", "swift", "swiftpm"])
    ] }

    private static var swiftVersion: String {
        #if swift(>=6.6)
        return "6.6+"
        #elseif swift(>=6.5)
        return "6.5"
        #elseif swift(>=6.4)
        return "6.4"
        #elseif swift(>=6.3)
        return "6.3"
        #elseif swift(>=6.2)
        return "6.2"
        #elseif swift(>=6.1)
        return "6.1"
        #else
        return "6.0"
        #endif
    }

    static let studioText: [String: String] = [
        "envEmpty": "No .env variables loaded. Put them in <code>.env</code>, in the project's folder.",
        "cacheEmpty": "Nothing is cached. Keep a slow result with <code>try Cache.remember(\"report\", ttlSeconds: 60) { try makeReport() }</code>.",
        "servicesEmpty": "No remote services. Put <code>@Service(\"billing\")</code> on server functions and start with <code>lyns serve --split</code>, or call <code>Mesh.register(name: \"billing\", urls: [\"http://10.0.0.7:8080/_lyn/rpc\"])</code> in app/bootstrap.swift.",
        "rpcPlaceholder": "Server function name (e.g. saveNote)",
        "middlewareEmpty": "No global middleware. Add one with <code>app.use(SecurityHeaders())</code> in app/bootstrap.swift.",
        "accountsEmpty": "No accounts. Make the table <code>users</code> (<code>lyns migrate</code>), or list your own with <code>Auth.configure(userLoader: findMember, accountsLoader: listMembers)</code>.",
        "dbNotConnected": "No database connected. Call <code>try Db.connect(\"sqlite:database/app.sqlite\")</code> in app/bootstrap.swift, or name the file in lyn.json: <code>\"database\": \"database/app.sqlite\"</code>.",
        "queueEmpty": "No active or delayed jobs. Dispatch one with <code>try dispatch(\"send-receipt\", payload: [\"order\": 7])</code>.",
        "queueProgressEmpty": "No tracked progress yet. Call <code>job.progress(40, message: \"Half way\")</code> in a job's handler.",
        "liveEmpty": "No channels. Pages may follow one after <code>Live.channel(\"orders\") { user, _ in user != nil }</code> in app/bootstrap.swift.",
        "liveEventsEmpty": "No events yet. The app sends one with <code>Live.publish(channel: \"orders\", payload: [\"id\": 1])</code>.",
        "schedulesEmpty": "No scheduled tasks. Add one with <code>Schedule.call(\"clean-up\") { try cleanUp() }.dailyAt(3)</code> in app/bootstrap.swift.",
        "schedulesNote": "Due tasks run while <code>lyns schedule:work</code> runs, or when cron calls <code>lyns schedule:run</code> every minute. The dev server doesn't start them.",
        "mailEmpty": "No mail yet. Mail sent with <code>try Mailer.send(message)</code> shows here; queued mail does once <code>lyns queue:work</code> has sent it.",
        "crudAuthLabel": "Protect with <code>@Auth</code>",
        "bundlePlaceholder": "{\"schema\":\"lyn-ui/v1\",\"name\":\"MyCard\",\"source\":\"import LynSwift\\n\\nfunc MyCard() -> LynNode { ... }\"}"
    ]

    static let adminText: [String: String] = [
        "emptyTitle": "Quickstart — Mark Endpoints &amp; Functions with @Admin",
        "emptyIntro": "No admin endpoints or functions were found yet. Add <code>@Admin(...)</code> above any <code>@Route</code> endpoint or plain function of a <code>.lyns</code> file (or make endpoints under <code>/api/admin/*</code>):",
        "emptyCode": """
            // ui/api/admin.lyns
            import LynSwift

            @Admin(group: "Users", type: .table, title: "All users")
            @Auth("admin")
            @Route("GET", "/api/admin/users")
            func listUsers(search: String = "") throws -> [[String: LynValue]] {
                try db("users").select("id", "name", "email", "role").where("name", "LIKE", "%\\(search)%").get()
            }

            @Admin(group: "Users", type: .import, title: "Import users", columns: ["name", "email", "role"])
            func importUsers(csv: String, dryRun: Bool = false) throws -> String {
                let rows = Csv.parse(csv).rows
                return "\\(rows.count) rows\\(dryRun ? " checked" : "")"
            }
            """,
        "discoveryAttribute": "@Admin",
        "discoveryRegistered": "Admin.register()",
        // {name} raw; {nameJson}, {iconJson}, {descriptionJson} as JSON strings; {order}, {nextOrder} numbers; {slug} the group's
        // slug and {slugIdent} the slug with _ for what isn't a letter or digit
        "groupSnippet": """
            // app/bootstrap.swift, in bootstrap(): the tab "{name}"
            Admin.group({nameJson}, icon: {iconJson}, order: {order}, description: {descriptionJson})

            // ui/api/admin.lyns: another function in this tab
            @Admin(group: {nameJson}, type: .table, title: "New panel", order: {nextOrder})
            func example_{slugIdent}() -> [[String: LynValue]] {
                [["name": "First"]]
            }
            """,
        "permissionAttr": "@Permission",
        "rbacDbWarn": "<strong>Database not connected:</strong> Roles and User Groups are kept until the app restarts. Name a database in lyn.json, or connect one with <code>try Db.connect(\"sqlite:database/app.sqlite\")</code>.",
        "rbacNoPermissions": "No permission objects match. Add <code>@Permission(\"key\")</code> to a function, <code>&lt;div permission=\"key\"&gt;</code> or <code>isAllowed(\"key\")</code> in a <code>.lyns</code> component, or define a custom permission object in the Permission Objects tab."
    ]

    static func json(_ texts: [String: String]) -> LynValue { .object(texts.mapValues { .string($0) }) }

    /// The "Built-in" list of Studio's Auth & Middleware tab.
    static let builtinMiddleware: LynValue = .array([
        ("SecurityHeaders", "app.use(SecurityHeaders([\"X-Frame-Options\": \"DENY\"]))", "Every answer gets X-Content-Type-Options, X-Frame-Options, Referrer-Policy, a Content-Security-Policy and more, and HSTS over HTTPS. Add it yourself only to change one"),
        ("Cors", "app.use(try Cors(allowedOrigins: [\"https://example.com\"]))", "CORS headers for the origins you name, and the answers to preflight requests"),
        ("@Auth", "@Auth or @Auth(\"admin\")", "Needs a signed-in user, and optionally an ability: 401 and 403, or the sign-in page on pages"),
        ("@Permission", "@Permission(\"orders.refund\")", "Needs a permission that a role of the user has"),
        ("@RateLimit", "@RateLimit(max: 60, decaySeconds: 60)", "At most so many requests in so many seconds from one address, then 429 with Retry-After"),
        ("@Middleware", "@Middleware(\"audit\")", "Runs a middleware that the bootstrap registered under this name around a page, endpoint or server function")
    ].map { ["name": .string($0.0), "usage": .string($0.1), "description": .string($0.2)] })

    /// The sections of the admin console's Docs tab: HTML with the tokens that the page fills in.
    static func adminDocs() -> LynValue {
        LynResources.text("ui/admin-docs.json").flatMap { try? LynValue.parseJSON($0) }?["sections"] ?? []
    }
}

/// The pages that every Lyn port serves: the same files, with a few placeholders.
enum SharedPages {
    static func studio() -> String {
        fill(file("studio.html"), ["__STUDIO_GRAPH_JS__": file("studio-graph.js")])
    }

    static func admin(prefix: String, title: String) -> String { page("admin.html", prefix, title, [:]) }

    static func signIn(prefix: String, title: String, login: LynValue) -> String {
        page("admin-login.html", prefix, title, ["__LOGIN_JSON__": login.toJSONString(htmlSafe: true)])
    }

    static func forbidden(prefix: String, title: String, reason: String) -> String {
        page("admin-forbidden.html", prefix, title, ["__REASON__": Html.escape(reason)])
    }

    private static func page(_ name: String, _ prefix: String, _ title: String, _ more: [String: String]) -> String {
        fill(file(name), more.merging([
            "__BASE_JSON__": LynValue.string(prefix).toJSONString(htmlSafe: true), "__ADMIN_TITLE__": Html.escape(title), "__ADMIN_PREFIX__": Html.escape(prefix)
        ]) { a, _ in a })
    }

    static func file(_ name: String) -> String { LynResources.text("ui/\(name)") ?? "" }

    /// Fills the placeholders in one pass: a value that has another placeholder's name in it stays as it is.
    static func fill(_ page: String, _ values: [String: String]) -> String {
        var out = ""
        var rest = page[...]
        while let at = rest.range(of: "__") {
            out += rest[..<at.lowerBound]
            rest = rest[at.lowerBound...]
            if let (name, value) = values.first(where: { rest.hasPrefix($0.key) }) {
                out += value
                rest = rest.dropFirst(name.count)
            } else {
                out += "_"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }
}
