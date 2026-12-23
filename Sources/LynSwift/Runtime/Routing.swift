import Foundation

/// Route segment representation for specificity-sorted URL matching.
public enum RouteSegment: Sendable, Equatable {
    case literal(String)
    case param(name: String, type: RpcParamType)
    case catchAll(name: String)

    /// The parameter's name, of one that has any.
    var name: String? {
        switch self {
        case .literal: return nil
        case .param(let name, _), .catchAll(let name): return name
        }
    }
}

public struct PageRoute: Sendable {
    public let pattern: String
    public let componentName: String
    public let segments: [RouteSegment]
    public let layouts: [String]
    public let attributes: HandlerAttributes
    public let sourceFile: String?
    public let queryParams: [RpcParamSpec]

    public init(
        pattern: String,
        componentName: String,
        layouts: [String] = [],
        attributes: HandlerAttributes = HandlerAttributes(),
        sourceFile: String? = nil,
        queryParams: [RpcParamSpec] = [],
        paramTypes: [String: RpcParamType] = [:]
    ) {
        self.pattern = RouteTable.normalizePattern(pattern)
        self.componentName = componentName
        self.segments = RouteTable.parseSegments(self.pattern, paramTypes: paramTypes)
        self.layouts = layouts
        self.attributes = attributes
        self.sourceFile = sourceFile
        self.queryParams = queryParams
    }

    public var path: String { pattern }

    public var specificityKey: String {
        segments.map { seg in
            switch seg {
            case .literal: return "0"
            case .param: return "1"
            case .catchAll: return "2"
            }
        }.joined() + "|\(pattern)"
    }
}

public struct EndpointRoute: Sendable {
    public let method: String
    public let pattern: String
    public let name: String
    public let segments: [RouteSegment]
    public let params: [RpcParamSpec]
    public let attributes: HandlerAttributes
    public let acceptsRawRequestOrUpload: Bool
    public let sourceFile: String?
    public let handler: @Sendable (Request, [String: LynValue]) throws -> Response

    public init(
        method: String = "GET",
        pattern: String,
        name: String,
        params: [RpcParamSpec] = [],
        attributes: HandlerAttributes = HandlerAttributes(),
        acceptsRawRequestOrUpload: Bool = false,
        sourceFile: String? = nil,
        handler: @escaping @Sendable (Request, [String: LynValue]) throws -> Response
    ) {
        self.method = method.uppercased()
        self.pattern = RouteTable.normalizePattern(pattern)
        self.name = name
        var typeMap: [String: RpcParamType] = [:]
        for p in params { typeMap[p.name] = p.type }
        self.segments = RouteTable.parseSegments(self.pattern, paramTypes: typeMap)
        self.params = params
        self.attributes = attributes
        self.acceptsRawRequestOrUpload = acceptsRawRequestOrUpload
        self.sourceFile = sourceFile
        self.handler = handler
    }

    public var path: String { pattern }

    public var specificityKey: String {
        segments.map { seg in
            switch seg {
            case .literal: return "0"
            case .param: return "1"
            case .catchAll: return "2"
            }
        }.joined() + "|\(pattern)"
    }
}

/// Manages Pages, Layouts, NotFound, and JSON/Multipart Endpoints with exact `phpeir` routing rules.
public final class RouteTable: @unchecked Sendable {
    public private(set) var pages: [PageRoute] = []
    public private(set) var endpoints: [EndpointRoute] = []
    public var notFoundComponent: String?
    public var rootLayoutComponent: String?
    public var navigationMode: String = "spa"

    private let lock = NSRecursiveLock()

    public var rootLayout: String? { lock.withLock { rootLayoutComponent } }
    public func setRootLayout(_ name: String) { lock.withLock { rootLayoutComponent = name } }
    public func setNotFound(_ name: String) { lock.withLock { notFoundComponent = name } }
    public static func urlPath(fromRelativePagePath rel: String) -> String { filePathToRoutePattern(rel) }

    public init() {}

    public func addPage(_ route: PageRoute) {
        lock.lock(); defer { lock.unlock() }
        pages.removeAll { $0.pattern == route.pattern }
        pages.append(route)
        pages.sort { $0.specificityKey < $1.specificityKey }
    }

    public func addEndpoint(_ route: EndpointRoute) {
        lock.lock(); defer { lock.unlock() }
        endpoints.removeAll { $0.method == route.method && $0.pattern == route.pattern }
        endpoints.append(route)
        endpoints.sort { $0.specificityKey < $1.specificityKey }
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        pages.removeAll()
        endpoints.removeAll()
        notFoundComponent = nil
        rootLayoutComponent = nil
    }

    /// Canonicalizes paths for H-09 (collapses `//`, strips trailing `/` except root, encodes `\` as `%5C`). Control
    /// characters are encoded too: browsers leave out tabs and line breaks, so `/<tab>/evil.example` would be another site.
    public static func canonicalPath(_ path: String) -> String {
        var p = path.unicodeScalars.map { $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F ? String(format: "%%%02X", $0.value) : String($0) }.joined()
        while p.contains("//") {
            p = p.replacingOccurrences(of: "//", with: "/")
        }
        if !p.hasPrefix("/") { p = "/" + p }
        if p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    public static func normalizePattern(_ pattern: String) -> String {
        var p = pattern.trimmingCharacters(in: .whitespaces)
        if !p.hasPrefix("/") { p = "/" + p }
        if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    public static func parseSegments(_ pattern: String, paramTypes: [String: RpcParamType] = [:]) -> [RouteSegment] {
        let trimmed = pattern.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return [] }
        return trimmed.split(separator: "/").map { raw in
            let seg = String(raw)
            if seg.hasPrefix("{") && seg.hasSuffix("}") {
                let inner = String(seg.dropFirst().dropLast())
                if inner.hasPrefix("...") {
                    return .catchAll(name: String(inner.dropFirst(3)))
                }
                return .param(name: inner, type: paramTypes[inner] ?? .string)
            }
            if seg.hasPrefix("[") && seg.hasSuffix("]") {
                let inner = String(seg.dropFirst().dropLast())
                if inner.hasPrefix("...") {
                    return .catchAll(name: String(inner.dropFirst(3)))
                }
                return .param(name: inner, type: paramTypes[inner] ?? .string)
            }
            return .literal(seg)
        }
    }

    /// Converts file path under `pagesDir` (e.g. `Products/Show.lyns` or `products/[slug].lyns`) to URL pattern.
    public static func filePathToRoutePattern(_ relativePath: String, requiredParams: [String] = []) -> String {
        var noExt = relativePath
        if noExt.hasSuffix(".lyns") { noExt = String(noExt.dropLast(5)) }
        var segs = noExt.split(separator: "/").map(String.init)
        if let last = segs.last, last.lowercased() == "index" {
            segs.removeLast()
        }
        var urlSegs: [String] = segs.map { seg in
            if (seg.hasPrefix("[") && seg.hasSuffix("]")) || (seg.hasPrefix("{") && seg.hasSuffix("}")) {
                let inner = String(seg.dropFirst().dropLast())
                return "{\(inner)}"
            }
            return pascalToKebab(seg)
        }
        let existingParams = Set(urlSegs.compactMap { s -> String? in
            s.hasPrefix("{") && s.hasSuffix("}") ? String(s.dropFirst().dropLast()) : nil
        })
        for p in requiredParams where !existingParams.contains(p) {
            urlSegs.append("{\(p)}")
        }
        return "/" + urlSegs.joined(separator: "/")
    }

    public static func pascalToKebab(_ name: String) -> String {
        var out = ""
        for (i, ch) in name.enumerated() {
            if ch.isUppercase && i > 0 {
                out.append("-")
            }
            out.append(ch.lowercased())
        }
        return out
    }

    public static func match(segments: [RouteSegment], path: String) -> [String: LynValue]? {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathSegs: [String] = trimmed.isEmpty ? [] : trimmed.split(separator: "/").map {
            let s = String($0)
            return s.removingPercentEncoding ?? s
        }
        var params: [String: LynValue] = [:]
        var pi = 0
        for (si, seg) in segments.enumerated() {
            switch seg {
            case .catchAll(let name):
                let rest = pathSegs[pi...].joined(separator: "/")
                params[name] = .string(rest)
                return params
            case .literal(let lit):
                guard pi < pathSegs.count && pathSegs[pi] == lit else { return nil }
                pi += 1
            case .param(let name, let type):
                guard pi < pathSegs.count else { return nil }
                guard let casted = castUrlParam(pathSegs[pi], type: type) else { return nil }
                params[name] = casted
                pi += 1
            }
            if si == segments.count - 1 && pi != pathSegs.count { return nil }
        }
        return pi == pathSegs.count ? params : nil
    }

    public static func castUrlParam(_ raw: String, type: RpcParamType) -> LynValue? {
        switch type {
        case .string, .any: return .string(raw)
        case .int:
            guard raw.range(of: "^-?(0|[1-9][0-9]{0,18})$", options: .regularExpression) != nil,
                  let n = Int64(raw) else { return nil }
            return .int(n)
        case .double:
            guard let d = Double(raw), d.isFinite else { return nil }
            return .double(d)
        case .bool:
            switch raw.lowercased() {
            case "1", "true", "on", "yes": return .bool(true)
            case "0", "false", "off", "no": return .bool(false)
            default: return nil
            }
        default: return .string(raw)
        }
    }

    /// Dispatches JSON / multipart endpoints (returns nil if no endpoint matches).
    public func handleEndpoint(_ request: Request) -> Response? {
        let canonical = Self.canonicalPath(request.path)
        let currentEndpoints = lock.withLock { endpoints }

        var matchedWrongMethod: [String] = []
        for ep in currentEndpoints {
            guard let pathParams = Self.match(segments: ep.segments, path: canonical) else { continue }
            if ep.method != request.method {
                matchedWrongMethod.append(ep.method)
                continue
            }

            Profiler.route.current = Profiler.Route(kind: "endpoint", pattern: ep.path, handler: ep.name, params: pathParams)
            if Admin.refuses(ep.name, ep.attributes, request) {
                return Response.json(["error": .string("This is for the admin console. To open its URL to others, give it a guard of its own (@Auth, @Permission)")], status: 403)
            }

            // H-06 body size checks (50MB for multipart, 1MB for JSON)
            let isMultipart = request.baseContentType == "multipart/form-data"
            let maxBytes = isMultipart ? Request.defaultMaxUploadBytes : ServerRegistry.maxBodyBytes
            if request.body.count > maxBytes {
                return Response.json(["error": .string("Payload too large")], status: 413)
            }

            // H-07 cross-site CSRF guard for body-bearing endpoints
            if ["POST", "PUT", "PATCH"].contains(request.method) {
                if !ep.acceptsRawRequestOrUpload && !request.body.isEmpty && !request.isJsonContentType {
                    return Response.json(["error": .string("Content-Type must be application/json")], status: 415)
                }
                if !request.isJsonContentType && request.isCrossSite() {
                    return Response.json(["error": .string("Cross-site request refused")], status: 403)
                }
            }

            var mergedArgs = pathParams
            for (k, v) in request.query where mergedArgs[k] == nil {
                mergedArgs[k] = .string(v)
            }
            var sent: [String: LynValue] = [:]
            if ["POST", "PUT", "PATCH"].contains(request.method) && !request.body.isEmpty && request.isJsonContentType {
                do {
                    let bodyJson = try request.json(maxDepth: LynValue.maxJsonDepth)
                    if case .object(let map) = bodyJson {
                        sent = map.dictionary
                        for (k, v) in map where mergedArgs[k] == nil { mergedArgs[k] = v }
                    }
                } catch let err as RpcError {
                    return Response.json(["error": .string(err.message)], status: 400)
                } catch {
                    return Response.json(["error": .string("Invalid JSON body")], status: 400)
                }
            }

            var reqWithParams = request
            for (k, v) in pathParams { reqWithParams.routeParams[k] = v.coercedString }

            let finalReq = reqWithParams
            let finalArgs = mergedArgs
            do {
                return try Attributes.wrapHttp(
                    scope: ep.name,
                    attributes: ep.attributes,
                    request: finalReq,
                    isPage: false,
                    sent: sent
                ) { _ in
                    try ep.handler(finalReq, finalArgs)
                }
            } catch let err as ValidationError {
                return Response.json(["error": .string(err.message), "data": .object(err.rpcData)], status: 422)
            } catch let err as RpcError {
                var body: [String: LynValue] = ["error": .string(err.message)]
                if let d = err.data { body["data"] = .object(d) }
                return Response.json(body, status: err.status)
            } catch {
                let msg = ErrorLog.text(error, at: "\(request.method) \(request.path)", source: ep.sourceFile)
                return Response.json(["error": .string(msg)], status: 500)
            }
        }

        if !matchedWrongMethod.isEmpty {
            let allow = Array(Set(matchedWrongMethod)).sorted().joined(separator: ", ")
            return Response.json(["error": .string("Method Not Allowed")], status: 405, headers: [("Allow", allow)])
        }
        return nil
    }

    /// Dispatches page routes with canonical 308 redirects (H-09), 405 checks, layouts `<lyn-slot>`, and `NotFound`.
    public func handlePage(_ request: Request, hmrPath: String? = nil, rpcPath: String = ServerRegistry.defaultPath, runtimePath: String = BrowserRuntime.defaultPath) -> Response {
        let canonical = Self.canonicalPath(request.path)
        // H-09 canonical redirect (never produces //host or /\host)
        if request.path != canonical && !request.path.isEmpty {
            let location = request.queryString.isEmpty ? canonical : "\(canonical)?\(request.queryString)"
            return Response.redirect(location, status: 308)
        }

        let currentPages = lock.withLock { pages }
        for page in currentPages {
            guard let pathParams = Self.match(segments: page.segments, path: canonical) else { continue }
            if request.method != "GET" && request.method != "HEAD" {
                return Response.text("Method Not Allowed", status: 405, headers: [("Allow", "GET, HEAD")])
            }
            Profiler.route.current = Profiler.Route(kind: "page", pattern: page.path, handler: page.componentName, params: pathParams)
            var reqWithParams = request
            for (k, v) in pathParams { reqWithParams.routeParams[k] = v.coercedString }

            var props = pathParams
            for (qk, qv) in request.query where props[qk] == nil && qk != "children" { // (a layout's markup, never the URL's)
                props[qk] = .string(qv)
            }
            for qp in page.queryParams {
                if let rawQ = request.query[qp.name], let casted = Self.castUrlParam(rawQ, type: qp.type) {
                    props[qp.name] = casted
                } else if props[qp.name] == nil, let def = qp.defaultValue {
                    props[qp.name] = def
                }
            }

            return renderPage(
                componentName: page.componentName,
                props: props,
                layouts: page.layouts,
                attributes: page.attributes,
                request: reqWithParams,
                defaultStatus: 200,
                hmrPath: hmrPath,
                rpcPath: rpcPath,
                runtimePath: runtimePath
            )
        }

        // Not Found
        if let nf = lock.withLock({ notFoundComponent }), ComponentRegistry.get(nf) != nil {
            let layouts = lock.withLock { rootLayoutComponent }.map { [$0] } ?? []
            return renderPage(
                componentName: nf,
                props: [:],
                layouts: layouts,
                attributes: ComponentRegistry.get(nf)?.attributes ?? HandlerAttributes(),
                request: request,
                defaultStatus: 404,
                hmrPath: hmrPath,
                rpcPath: rpcPath,
                runtimePath: runtimePath
            )
        }
        return Response.text("404 Not Found", status: 404)
    }

    private func renderPage(
        componentName: String,
        props: [String: LynValue],
        layouts: [String],
        attributes: HandlerAttributes,
        request: Request,
        defaultStatus: Int,
        hmrPath: String?,
        rpcPath: String,
        runtimePath: String
    ) -> Response {
        let navMode = lock.withLock { navigationMode }
        let pagesSnapshot = lock.withLock { pages }
        Page.beginRequest(path: request.path, host: request.host) { compName, urlProps in
            guard let target = pagesSnapshot.first(where: { $0.componentName == compName || $0.componentName.hasSuffix(".\(compName)") }) else {
                return nil
            }
            var used = Set<String>()
            var outSegs: [String] = []
            for seg in target.segments {
                switch seg {
                case .literal(let s): outSegs.append(s)
                case .param(let name, _), .catchAll(let name):
                    used.insert(name)
                    let raw = urlProps[name]?.coercedString ?? ""
                    let enc = raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
                    outSegs.append(enc)
                }
            }
            var url = "/" + outSegs.joined(separator: "/")
            var queryParts: [String] = []
            for (k, v) in urlProps.sorted(by: { $0.key < $1.key }) where !used.contains(k) {
                let sv = v.coercedString
                guard !sv.isEmpty else { continue }
                let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
                let ev = sv.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sv
                queryParts.append("\(ek)=\(ev)")
            }
            if !queryParts.isEmpty { url += "?" + queryParts.joined(separator: "&") }
            return url
        }
        ComponentRegistry.beginRenderSession()

        do {
            // The guards of its layouts, the outermost first, then the page's
            let guards = layouts.compactMap { name in ComponentRegistry.get(name).map { (name, $0.attributes) } } + [(componentName, attributes)]
            @Sendable func pass(_ i: Int, _ req: Request, _ render: @escaping @Sendable (Request) throws -> Response) throws -> Response {
                if i == guards.count { return try render(req) }
                return try Attributes.wrapHttp(scope: guards[i].0, attributes: guards[i].1, request: req, isPage: true) { try pass(i + 1, $0, render) }
            }
            return try pass(0, request) { _ in
                var html = try Page.withLayer(0) {
                    try ComponentRegistry.render(componentName, props: props)
                }
                // Wrap inside layouts innermost -> outermost with <lyn-slot data-pe-slot="Layout">
                for (offset, layoutName) in layouts.reversed().enumerated() {
                    let layer = offset + 1
                    let slotted = "<lyn-slot data-pe-slot=\"\(Html.escape(layoutName))\">\(html)</lyn-slot>"
                    html = try Page.withLayer(layer) {
                        try ComponentRegistry.render(layoutName, props: ["children": .string(slotted)])
                    }
                }
                let pageState = Page.snapshot()
                let assets = ComponentRegistry.collectRenderedAssets()
                let doc = PageRenderer.renderDocument(PageRenderer.DocumentOptions(
                    title: pageState.title ?? componentName,
                    headTags: pageState.headTags,
                    bodyHtml: html,
                    componentScript: assets.script,
                    hasInteractiveIslands: assets.hasInteractive,
                    hasLiveSubscriptions: assets.hasLive,
                    rpcPath: rpcPath,
                    runtimePath: runtimePath,
                    navigation: navMode,
                    layouts: layouts,
                    hmrPath: hmrPath
                ))
                let status = defaultStatus == 404 ? 404 : pageState.status
                var res = Response.html(doc, status: status).addingVary("X-Lyn-Navigate")
                // A page with source in it is this visitor's only: no cache may give it to another
                if assets.hasSource { res.setHeader("Cache-Control", "no-store") }
                if request.method == "HEAD" { res.body = Data() }
                return res
            }
        } catch let redirect as PageRedirectSignal {
            return Response.redirect(redirect.url, status: redirect.status, external: redirect.external, host: request.host)
        } catch is PageNotFoundSignal {
            if defaultStatus != 404, let nf = lock.withLock({ notFoundComponent }), nf != componentName {
                let rootLayouts = lock.withLock { rootLayoutComponent }.map { [$0] } ?? []
                return renderPage(
                    componentName: nf,
                    props: [:],
                    layouts: rootLayouts,
                    attributes: HandlerAttributes(),
                    request: request,
                    defaultStatus: 404,
                    hmrPath: hmrPath,
                    rpcPath: rpcPath,
                    runtimePath: runtimePath
                )
            }
            return Response.text("404 Not Found", status: 404)
        } catch let err as RpcError {
            return Response.text(err.message, status: err.status)
        } catch {
            let source = ComponentRegistry.get(componentName)?.sourceFile ?? pagesSnapshot.first { $0.componentName == componentName }?.sourceFile
            ErrorLog.report(error, at: "page \(request.path)", source: source)
            if hmrPath != nil { return ErrorPage.render(error: error, project: nil, request: request, source: source) }
            return Response.text("Internal Server Error", status: 500)
        }
    }
}

private extension NSRecursiveLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
