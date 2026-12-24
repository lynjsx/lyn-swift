import Foundation

/// The console's items: which functions it shows, how, and what runs when somebody uses one.
extension AdminPanel {
    // MARK: Which there are

    /// What `@Admin` and `Admin.register` name, and what the console finds by its name or URL.
    public func discoverItems() -> [RegisteredAdminItem] {
        let endpoints = Dictionary(routes.endpoints.map { ($0.name, $0) }) { a, _ in a }
        var items: [RegisteredAdminItem] = []
        var seen = Set<String>()
        for item in Admin.allItems() {
            seen.insert(item.fn.lowercased())
            if item.spec.hidden { continue }
            guard item.handler == nil else { items.append(item); continue }
            let entry = ServerRegistry.get(item.fn)
            let endpoint = endpoints[item.fn]
            let (method, path) = (endpoint?.method ?? item.method, endpoint?.path ?? item.path)
            items.append(RegisteredAdminItem(
                id: item.id, kind: kind(item.fn, item.attributes, isEndpoint: path != nil, takesFiles: item.params.contains { (item.fieldSpecs[$0.name]?.input ?? Self.input($0)) == "file" }), fn: item.fn, method: method, path: path,
                spec: item.spec, params: item.params, fieldSpecs: item.fieldSpecs, attributes: item.attributes, discovery: item.discovery,
                source: item.source.isEmpty ? entry?.sourceFile ?? endpoint?.sourceFile ?? "" : item.source, isPublic: item.isPublic
            ))
        }
        guard config.autoDiscover else { return sorted(items) }
        func found(_ name: String, _ attributes: HandlerAttributes, _ params: [RpcParamSpec], _ source: String?, _ endpoint: EndpointRoute?) {
            let words = Self.snake(name), title = Self.humanize(name), method = endpoint?.method ?? "POST"
            let files = endpoint != nil && params.contains { Self.input($0) == "file" }
            let danger = method == "DELETE" || Self.has(words, "delete|remove|purge|prune|flush|revoke|reset|drop|destroy|ban|suspend")
            items.append(RegisteredAdminItem(
                id: endpoint.map { "endpoint:\($0.method):\($0.path)" } ?? name, kind: kind(name, attributes, isEndpoint: endpoint != nil, takesFiles: files),
                fn: name, method: method, path: endpoint?.path,
                spec: AdminSpec(
                    group: endpoint.map { Self.group(of: $0.path) } ?? "General", type: Self.type(words, method, endpoint?.path ?? "", files, hasParams: !params.isEmpty),
                    title: title, ability: attributes.authAbility, confirm: danger ? "Are you sure you want to run \(title)?" : nil, danger: danger
                ),
                params: params, attributes: attributes, discovery: "convention", source: source ?? ""
            ))
        }
        func isForAdmins(_ name: String, _ attributes: HandlerAttributes) -> Bool {
            Self.snake(name).hasPrefix("admin_") || (attributes.authAbility?.lowercased().contains("admin") ?? false)
        }
        for e in routes.endpoints where !seen.contains(e.name.lowercased()) {
            let path = e.path.lowercased() + "/"
            guard path.contains("/admin/") || isForAdmins(e.name, e.attributes) else { continue }
            seen.insert(e.name.lowercased())
            found(e.name, e.attributes, e.params, e.sourceFile, e)
        }
        for e in ServerRegistry.all() where !seen.contains(e.name.lowercased()) && isForAdmins(e.name, e.attributes) { found(e.name, e.attributes, e.params, e.sourceFile, nil) }
        return sorted(items)
    }

    private func sorted(_ items: [RegisteredAdminItem]) -> [RegisteredAdminItem] {
        items.sorted { ($0.spec.order, title($0).lowercased(), $0.id) < ($1.spec.order, title($1).lowercased(), $1.id) }
    }

    /// How the page runs an item. It calls a URL or a server function as any page of the app does, as the app's user. Who
    /// signed in at the console is nobody there, so what asks who it is goes through the console.
    private func kind(_ fn: String, _ attributes: HandlerAttributes, isEndpoint: Bool, takesFiles: Bool) -> String {
        if isEndpoint { return attributes.isGuarded && !takesFiles ? "admin_rpc" : "endpoint" }
        return ServerRegistry.get(fn)?.exposed == true && !attributes.isGuarded && !Admin.isPrivate(fn, attributes) ? "rpc" : "admin_rpc"
    }

    private func title(_ item: RegisteredAdminItem) -> String { item.spec.title.flatMap { $0.isEmpty ? nil : $0 } ?? Self.humanize(item.fn) }

    static func has(_ text: String, _ words: String) -> Bool { text.range(of: "(\(words))", options: .regularExpression) != nil }

    /// `listUsers` and `list_users`, as `list_users`.
    private static func snake(_ name: String) -> String {
        name.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1_$2", options: .regularExpression).lowercased()
    }

    static func humanize(_ name: String) -> String {
        snake(name).split { "_-. ".contains($0) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private static func group(of path: String) -> String {
        var parts = path.split(separator: "/").filter { !$0.hasPrefix("{") }[...]
        while let first = parts.first, ["api", "admin"].contains(first.lowercased()) { parts = parts.dropFirst() }
        return parts.first.map { humanize(String($0)) } ?? "General"
    }

    private static func type(_ name: String, _ method: String, _ path: String, _ takesFiles: Bool, hasParams: Bool) -> AdminRendererType {
        if takesFiles && has("\(name) \(path.lowercased())", "import|csv|bulk") || has(name, "^import_|^csv_import|^bulk_import") { return .import }
        if has(name, "stats|metrics|kpi|summary|overview|counts") { return .stats }
        if has(name, "audit|log|activity|activities|events|feed|history") { return .log }
        if has(name, "chart|breakdown|series|trend|distribution") { return .chart }
        if has(name, "health|status|info|config|detail|inspect|get_|show_") { return .detail }
        if method == "GET" || has(name, "^(admin_)?(list|all|search|find|browse|fetch)_") { return .table }
        if method == "DELETE" || has(name, "^(admin_)?(delete|remove|purge|prune|clear|reset|flush|run|trigger|dispatch|revoke|suspend|ban)_") { return .action }
        return hasParams ? .form : .action
    }

    // MARK: How they are shown

    /// Whether somebody sees and may run an item. While developing without a sign-in all are there; a function's own
    /// guards are asked when it runs.
    private func mayUse(_ item: RegisteredAdminItem, _ user: [String: LynValue]?) -> Bool {
        guard let needed = item.spec.ability ?? item.attributes.authAbility, !needed.isEmpty else { return true }
        if ability != nil || config.guardFn != nil || user != nil { return Auth.can(needed, user: user) }
        return isDevelopersOnly
    }

    func schema(_ user: [String: LynValue]?) -> LynValue {
        if let project { _ = Permissions.discoverInProject(project) }
        let items = discoverItems().filter { ability == nil && config.guardFn == nil || mayUse($0, user) }
        let named = Admin.allGroups()

        struct Tab { var name, slug, icon, description: String; var order: Int; var count = 0; var types: [String: Int] = [:] }
        var tabs: [String: Tab] = [:]
        for item in items {
            let key = item.spec.group.lowercased(), meta = named[key], order = item.spec.groupOrder
            var tab = tabs[key] ?? Tab(name: meta?.name ?? item.spec.group, slug: "", icon: meta?.icon ?? "", description: meta?.description ?? "", order: meta?.order ?? order ?? item.spec.order)
            if meta == nil, let order { tab.order = min(tab.order, order) }
            tab.count += 1
            tab.types[item.spec.type.rawValue, default: 0] += 1
            tabs[key] = tab
        }
        let keys = tabs.keys.sorted { (tabs[$0]!.order, $0) < (tabs[$1]!.order, $1) }
        // Two groups never share a tab, and none takes the place of the console's own: "R&D" and "R D", or two names
        // without a Latin letter, would come to the same address
        var taken: Set<String> = ["overview", "rbac", "docs"]
        for key in keys {
            let base = Self.slug(tabs[key]!.name)
            var slug = base, n = 2
            while !taken.insert(slug).inserted { slug = "\(base)-\(n)"; n += 1 }
            tabs[key]!.slug = slug
        }
        func types(_ counts: [String: Int]) -> LynValue { .object(OrderedMap(counts.sorted { $0.key < $1.key }.map { ($0.key, .int(Int64($0.value))) })) }
        func number(_ n: Int) -> LynValue { .int(Int64(n)) }
        func count(_ kind: String) -> LynValue { number(items.filter { $0.kind == kind }.count) }
        let mayManageAccess = (try? rbacAccess(user)) != nil

        return .object([
            ("ok", true), ("title", .string(title)), ("prefix", .string(prefix)), ("rpcPath", .string(ServerRegistry.defaultPath)),
            ("studioUrl", config.studioUrl.map { .string($0) } ?? .null), ("mode", hasExplicitAccess ? "guarded" : "dev-loopback"),
            ("loggedIn", .bool(user != nil)), ("loginAvailable", .bool(config.builtInLogin && (config.authenticate != nil || Self.hasPassword || Auth.hasTable))),
            ("user", user.map(Self.shown) ?? .null),
            ("framework", PortInfo.framework(project?.config.fileExtension)), ("features", .array(PortInfo.adminFeatures.filter { mayManageAccess || !$0.hasPrefix("rbac") }.map { .string($0) })), ("text", PortInfo.json(PortInfo.adminText)),
            ("rbacSummary", ["permissions": number(Permissions.allPermissionObjects().count), "roles": number(Permissions.allRoles().count), "groups": number(Permissions.allGroups().count)]),
            ("counts", ["total": number(items.count), "groups": number(tabs.count), "endpoints": count("endpoint"), "rpcs": count("rpc"), "adminRpcs": count("admin_rpc"),
                        "byType": types(Dictionary(grouping: items, by: \.spec.type.rawValue).mapValues(\.count))]),
            ("groups", .array(keys.compactMap { tabs[$0] }.map { t in
                .object([("name", .string(t.name)), ("slug", .string(t.slug)), ("icon", .string(t.icon)), ("order", number(t.order)), ("description", .string(t.description)), ("count", number(t.count)), ("types", types(t.types))])
            })),
            ("items", .array(items.map { shown($0, tab: tabs[$0.spec.group.lowercased()]!.slug) }))
        ])
    }

    static func slug(_ name: String) -> String {
        let words = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return words.isEmpty ? "general" : words.joined(separator: "-")
    }

    private func shown(_ item: RegisteredAdminItem, tab: String) -> LynValue {
        let spec = item.spec
        let inPath = item.path.map { RouteTable.parseSegments($0).compactMap(\.name) } ?? []
        let params = item.params.map { shown($0, item, isInPath: inPath.contains($0.name)) }
        // (what needs to be filled in first can't load by itself)
        let isReady = !params.contains { $0["required"] == true && [LynValue.null, ""].contains($0["default"] ?? .null) }
        let button: String
        switch spec.type {
        case .table, .log: button = "Load"
        case .stats, .chart, .detail: button = "Fetch"
        case .form: button = "Submit"
        case .action: button = "Run Action"
        case .import: button = "Import CSV"
        case .custom: button = "Execute"
        }
        func text(_ t: String?) -> LynValue { t.map { .string($0) } ?? .null }
        func texts(_ list: [String]) -> LynValue { .array(list.map { .string($0) }) }
        return .object([
            ("id", .string(item.id)), ("kind", .string(item.kind)), ("group", .string(spec.group)), ("groupSlug", .string(tab)), ("groupOrder", spec.groupOrder.map { .int(Int64($0)) } ?? .null),
            ("type", .string(spec.type.rawValue)), ("title", .string(title(item))), ("description", .string(spec.description)), ("icon", .string(spec.icon)), ("order", .int(Int64(spec.order))),
            ("ability", text(spec.ability ?? item.attributes.authAbility)), ("method", .string(item.method)), ("path", text(item.path)), ("fn", .string(item.fn)), ("placeholders", texts(inPath)),
            ("hasUpload", .bool(params.contains { $0["input"] == "file" })), ("columns", texts(spec.columns)), ("attributes", texts(item.attributes.describe())),
            ("source", .string(project?.relativePath(item.source) ?? item.source)), ("confirm", text(spec.confirm)), ("danger", .bool(spec.danger)),
            ("autoLoad", .bool([.table, .stats, .chart, .log, .detail].contains(spec.type) && (spec.autoLoad ?? isReady))),
            ("submitLabel", .string(spec.submitLabel.flatMap { $0.isEmpty ? nil : $0 } ?? button)), ("discovery", .string(item.discovery)), ("params", .array(params))
        ])
    }

    private func shown(_ p: RpcParamSpec, _ item: RegisteredAdminItem, isInPath: Bool) -> LynValue {
        let field = item.fieldSpecs[p.name]
        let type = [.double: "float", .any: "mixed"][p.type] ?? p.type.rawValue
        let input = field?.input ?? (field?.options.isEmpty == false ? "select" : Self.input(p))
        let source: String
        if item.path == nil { source = "arg" } else if isInPath { source = "path" } else if ["GET", "DELETE"].contains(item.method) { source = "query" } else { source = input == "file" ? "file" : "body" }
        let step: LynValue = p.type == .int ? "1" : p.type == .double ? "any" : .null
        return .object([
            ("name", .string(p.name)), ("label", .string(field?.label ?? item.spec.fields[p.name] ?? Self.humanize(p.name))), ("valueType", .string(type)), ("input", .string(input)), ("source", .string(source)),
            ("required", .bool(field?.required ?? (!p.optional && p.defaultValue == nil))), ("nullable", .bool(p.optional && p.defaultValue == nil)), ("default", (field?.defaultValue ?? p.defaultValue ?? .null).pageSafe),
            ("placeholder", .string(field?.placeholder ?? "")), ("help", .string(field?.help ?? "")),
            ("options", .array((field?.options ?? []).map { ["value": .string($0), "label": .string($0)] })),
            ("min", field?.min ?? .null), ("max", field?.max ?? .null), ("step", field?.step ?? step), ("rows", .int(Int64(field?.rows ?? 3)))
        ])
    }

    /// The input that a parameter's type and name ask for.
    private static func input(_ p: RpcParamSpec) -> String {
        switch p.type {
        case .bool: return "checkbox"
        case .int, .double: return "number"
        case .array, .object: return "json"
        case .string, .any: break
        }
        let name = snake(p.name)
        if p.type == .any && has(name, "^file$|_file$|^upload") { return "file" }
        if has(name, "password|passwd|secret|token") { return "password" }
        if name.contains("email") { return "email" }
        if has(name, "^date$|_date$") { return "date" }
        if has(name, "^url$|_url$|website|endpoint|webhook") { return "url" }
        return has(name, "body|content|description|notes|bio|message|reason|sql|json|payload|markdown|html") ? "textarea" : "text"
    }

    // MARK: Running one

    func invoke(_ request: Request, _ user: [String: LynValue]?) throws -> Response {
        let body = try JsonBody(request, required: true)
        let id = try body.trimmed("id")
        if id.isEmpty { return error("Specify an admin item id", 400) }
        let args: [String: LynValue]
        switch body["args"] {
        case .object(let given): args = given.dictionary
        case .null: args = [:]
        case .array(let list) where list.isEmpty: args = [:]
        default: throw RpcError("\"args\" must be an object with the parameters' names", status: 422)
        }
        guard let item = discoverItems().first(where: { $0.id == id }) else { return error("Unknown admin action '\(id.prefix(200))'", 404) }
        guard mayUse(item, user) else { return error("Forbidden", 403) }

        let start = Date()
        func answer(_ status: Int, _ more: [(String, LynValue)]) -> Response {
            let ms = Profiler.rounded(Date().timeIntervalSince(start) * 1000)
            return Response.json(.object([("ok", .bool(status < 400)), ("status", .int(Int64(status)))] + more + [("durationMs", .double(ms))]), status: status >= 400 ? status : 200)
        }
        func failed(_ message: String, _ status: Int, _ data: [String: LynValue]?) -> Response {
            var more: [(String, LynValue)] = [("error", .string(Mask.message(message)))]
            if let errors = data?["errors"] { more.append(("errors", errors)) } else if let data { more.append(("data", .object(data))) }
            return answer(status, more)
        }
        do {
            if let handler = item.handler {
                let result = try Attributes.callForRpc(name: item.id, attributes: item.attributes, request: request, namedArgs: args) { try handler(args, request) }
                return answer(200, [("result", result.pageSafe)])
            }
            if let path = item.path, let endpoint = routes.endpoints.first(where: { $0.name == item.fn && $0.path == path && $0.method == item.method }) {
                let result = try call(endpoint, args, request)
                let value = (try? LynValue.parseJSON(result.body)) ?? .string(result.bodyString)
                if result.status >= 400 { return failed(value["error"]?.stringValue ?? "Failed", result.status, (value["data"] ?? value["errors"].map { ["errors": $0] })?.dictionaryValue) }
                return answer(result.status, [("result", result.body.isEmpty ? .null : value.pageSafe)])
            }
            let result = ServerRegistry.invokeSingle(fn: item.fn, rawArgs: .object(args), request: request)
            return result.ok ? answer(200, [("result", result.result.pageSafe)]) : failed(result.error ?? "Failed", result.status, result.data)
        } catch let e as ValidationError {
            return failed(e.message, 422, e.rpcData)
        } catch let e as RpcError {
            return failed(e.message, e.status, e.data)
        } catch {
            return failed(ErrorLog.text(error, at: "admin item \(item.id)"), 500, nil)
        }
    }

    /// Runs an endpoint as its URL would, for who is signed in at the console.
    private func call(_ endpoint: EndpointRoute, _ args: [String: LynValue], _ from: Request) throws -> Response {
        var rest = args
        let path = "/" + endpoint.segments.map { segment -> String in
            switch segment {
            case .literal(let text): return text
            case .param(let name, _): return Self.encoded(rest.removeValue(forKey: name)?.coercedString ?? "")
            case .catchAll(let name): return (rest.removeValue(forKey: name)?.coercedString ?? "").split(separator: "/").map { Self.encoded(String($0)) }.joined(separator: "/")
            }
        }.joined(separator: "/")
        var uri = path, body = Data()
        var headers = from.headers.filter { !["content-type", "content-length", "transfer-encoding", Self.headerName.lowercased()].contains($0.key.lowercased()) }
        if ["GET", "DELETE"].contains(endpoint.method) {
            let query = rest.sorted { $0.key < $1.key }.filter { !$0.value.isNull }.map { "\(Self.encoded($0.key))=\(Self.encoded($0.value.coercedString))" }
            if !query.isEmpty { uri += "?" + query.joined(separator: "&") }
        } else {
            headers["content-type"] = "application/json"
            body = LynValue.object(rest).toJSONData()
        }
        let request = Request(method: endpoint.method, uri: uri, headers: headers, body: body, remoteAddr: from.remoteAddr, scheme: from.scheme)
        let only = RouteTable()
        only.addEndpoint(endpoint)
        return only.handleEndpoint(request) ?? error("The URL \(path) isn't one of \(endpoint.path)", 404)
    }

    private static func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
}
