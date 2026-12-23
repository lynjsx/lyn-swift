import Foundation

/// Thrown by `Page.notFound()` to invoke `NotFound.lyns` with HTTP 404.
public struct PageNotFoundSignal: Error, Sendable {}

/// Thrown by `Page.redirect(...)` with H-08 control-char and H-09 open-redirect validation.
public struct PageRedirectSignal: Error, Sendable {
    public let url: String
    public let status: Int
    public let external: Bool

    public init(url: String, status: Int = 302, external: Bool = false) throws {
        if url.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) {
            throw LynFrameworkError("Refused a redirect: its address has control characters in it")
        }
        self.url = url
        self.status = status
        self.external = external
    }

    /// Extracts a foreign host if URL specifies a scheme or protocol-relative host (`//host`, `/\host`, `\\host`).
    /// Returns `nil` for safe relative paths, `""` for schemed URLs without host (`javascript:`, `mailto:`), or lowercase host.
    public static func targetHost(of rawUrl: String) -> String? {
        var s = Html.signs(rawUrl)
        while let first = s.first, first == " " || first == "\t" { s.removeFirst() }
        let norm = s.replacingOccurrences(of: "\\", with: "/")
        if norm.hasPrefix("//") {
            let rest = norm.dropFirst(2)
            let hostPart = rest.split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" }).first.map(String.init) ?? ""
            let cleanHost = hostPart.split(separator: "@").last.map(String.init) ?? hostPart
            let bare = cleanHost.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
            return bare
        }
        if let colon = norm.firstIndex(of: ":") {
            let before = norm[..<colon]
            if !before.isEmpty, let first = before.first,
               ((first >= "a" && first <= "z") || (first >= "A" && first <= "Z")),
               before.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") || $0 == "+" || $0 == "-" || $0 == "." }) {
                if let url = URL(string: norm), let h = url.host?.lowercased(), !h.isEmpty {
                    return h
                }
                return ""
            }
        }
        return nil
    }

    /// Enforces H-09 same-origin redirect policy unless `external: true`.
    public func validateSameOrigin(currentHost: String?) throws {
        if external { return }
        // (browsers leave out white space in front: " //evil.example" is another site's. It isn't trimmed: who sends one may hide more)
        if let first = url.unicodeScalars.first, first.properties.isWhitespace { throw LynFrameworkError("Refused a redirect: its address begins with white space (pass external: true for another site's)") }
        guard let target = Self.targetHost(of: url) else { return }
        let siteHost = currentHost.flatMap { Request.hostOnly($0) }
        if target.isEmpty || siteHost == nil || target != siteHost {
            throw LynFrameworkError("Refused cross-origin redirect to '\(url)' (pass external: true to allow)")
        }
    }
}

/// Request-scoped page metadata API (`Page.title()`, `Page.meta()`, `Page.head()`, `Page.path()`, `Page.redirect()`, `Page.notFound()`).
public enum Page {
    public struct PageState: Sendable {
        public var title: String?
        public var titleLayer: Int = Int.max
        public var status: Int = 200
        public var headTags: [String] = []
        public var currentPath: String = "/"
        public var currentHost: String?
        public var currentLayer: Int = 0
        public var routeLookup: (@Sendable (String, [String: LynValue]) -> String?)?
    }

    private static let store = PerRequest(PageState())

    public static func beginRequest(path: String, host: String?, routeLookup: (@Sendable (String, [String: LynValue]) -> String?)? = nil) {
        store.withLock {
            $0 = PageState(currentPath: path, currentHost: host, currentLayer: 0, routeLookup: routeLookup)
        }
    }

    public static func withLayer<T>(_ layer: Int, _ body: () throws -> T) rethrows -> T {
        let prev = store.withLock { st -> Int in
            let p = st.currentLayer
            st.currentLayer = layer
            return p
        }
        defer { store.withLock { $0.currentLayer = prev } }
        return try body()
    }

    public static func title(_ title: String) {
        store.withLock { st in
            if st.currentLayer <= st.titleLayer {
                st.title = title
                st.titleLayer = st.currentLayer
            }
        }
    }

    public static func status(_ code: Int) {
        guard (100...599).contains(code) else { return }
        store.withLock { $0.status = code }
    }

    public static func head(_ html: String) {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.withLock { st in
            if !st.headTags.contains(trimmed) {
                st.headTags.append(trimmed)
            }
        }
    }

    public static func meta(_ name: String, _ content: String) {
        let lower = name.lowercased()
        let isProperty = ["og:", "article:", "book:", "profile:", "music:", "video:", "fb:"].contains { lower.hasPrefix($0) }
        let attr = isProperty ? "property" : "name"
        head("<meta \(attr)=\"\(Html.escape(name))\" content=\"\(Html.escape(content))\">")
    }

    public static func path() -> String {
        store.withLock { $0.currentPath }
    }

    public static func redirect(_ url: String, status: Int = 302, external: Bool = false) throws -> Never {
        let sig = try PageRedirectSignal(url: url, status: status, external: external)
        let host = store.withLock { $0.currentHost }
        try sig.validateSameOrigin(currentHost: host)
        throw sig
    }

    public static func notFound() throws -> Never {
        throw PageNotFoundSignal()
    }

    public static func url(_ component: String, props: [String: LynValue] = [:]) -> String {
        if let resolved = store.withLock({ $0.routeLookup?(component, props) }) {
            return resolved
        }
        return "/"
    }

    public static func snapshot() -> PageState {
        store.current
    }
}

/// Renders complete HTML5 documents with `<lyn-slot>`, runtime scripts, CSP nonces,
/// `<meta name="lyn-permissions">`, and H-27 safe inline component scripts.
public enum PageRenderer {
    public struct DocumentOptions: Sendable {
        public var title: String
        public var headTags: [String]
        public var bodyHtml: String
        public var componentScript: String
        public var hasInteractiveIslands: Bool
        public var hasLiveSubscriptions: Bool
        public var rpcPath: String
        public var runtimePath: String
        public var navigation: String // "spa" | "mpa"
        public var layouts: [String]
        public var hmrPath: String?
        public var cspNonce: String?
        public var lang: String

        public init(
            title: String = "Lyn Swift",
            headTags: [String] = [],
            bodyHtml: String,
            componentScript: String = "",
            hasInteractiveIslands: Bool = false,
            hasLiveSubscriptions: Bool = false,
            rpcPath: String = ServerRegistry.defaultPath,
            runtimePath: String = BrowserRuntime.defaultPath,
            navigation: String = "spa",
            layouts: [String] = [],
            hmrPath: String? = nil,
            cspNonce: String? = nil,
            lang: String = "en"
        ) {
            self.title = title
            self.headTags = headTags
            self.bodyHtml = bodyHtml
            self.componentScript = componentScript
            self.hasInteractiveIslands = hasInteractiveIslands
            self.hasLiveSubscriptions = hasLiveSubscriptions
            self.rpcPath = rpcPath
            self.runtimePath = runtimePath
            self.navigation = navigation
            self.layouts = layouts
            self.hmrPath = hmrPath
            self.cspNonce = cspNonce
            self.lang = lang
        }
    }

    public static func renderDocument(_ opts: DocumentOptions) -> String {
        let ver = BrowserRuntime.version
        let nonceAttr = opts.cspNonce.map { " nonce=\"\(Html.escape($0))\"" } ?? ""

        var headParts: [String] = [
            "<meta charset=\"utf-8\">",
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
            "<title>\(Html.escape(opts.title))</title>",
            "<style>lyn-slot{display:contents}</style>",
            "<meta name=\"lyn-rpc\" content=\"\(Html.escape(opts.rpcPath))\">",
            "<meta name=\"lyn-navigation\" content=\"\(Html.escape(opts.navigation))\">",
            "<meta name=\"lyn-layouts\" content=\"\(Html.escape(opts.layouts.joined(separator: ",")))\">",
            "<meta name=\"lyn-version\" content=\"\(Html.escape(ver))\">"
        ]
        if let hmr = opts.hmrPath {
            headParts.append("<meta name=\"lyn-hmr\" content=\"\(Html.escape(hmr))\">")
        }
        if let csrf = Session.csrfTokenOfActive {
            headParts.append("<meta name=\"csrf-token\" content=\"\(Html.escape(csrf))\">")
        }
        // (only browser code that asks for a permission reads the list, which takes the visitor's user and their roles)
        if opts.componentScript.contains("is_allowed") && Permissions.isActive() {
            let perms = Permissions.effectivePermissions()
            let permsJson = LynValue.array(perms.map { .string($0) }).toJSONString()
            headParts.append("<meta name=\"lyn-permissions\" content=\"\(Html.escape(permsJson))\">")
        }
        headParts.append(contentsOf: opts.headTags)

        var scripts = ""
        let needsCoreRuntime = opts.hasInteractiveIslands || opts.navigation == "spa" || opts.hmrPath != nil
        if needsCoreRuntime {
            scripts += "\n<script src=\"\(Html.escape(opts.runtimePath))?v=\(Html.escape(ver))\" data-lyn-runtime\(nonceAttr)></script>"
        }
        if opts.navigation == "spa" || opts.hmrPath != nil { // (hot reloading swaps pages with it)
            scripts += "\n<script src=\"\(Html.escape(opts.runtimePath))?part=nav&amp;v=\(Html.escape(ver))\" data-lyn-runtime\(nonceAttr)></script>"
        }
        if opts.hmrPath != nil {
            scripts += "\n<script src=\"\(Html.escape(opts.runtimePath))?part=hmr&amp;v=\(Html.escape(ver))\" data-lyn-runtime\(nonceAttr)></script>"
        }
        if opts.hasInteractiveIslands && !opts.componentScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let prelude = BrowserRuntime.inlinePrelude(for: opts.componentScript, forceLive: opts.hasLiveSubscriptions)
            let fullJs = prelude.isEmpty ? opts.componentScript : "\(prelude)\n\(opts.componentScript)"
            scripts += "\n<script data-lyn-components\(nonceAttr)>\(Html.safeInlineScript(fullJs))</script>"
        }

        return """
        <!DOCTYPE html>
        <html lang="\(Html.escape(opts.lang))">
        <head>
        \(headParts.joined(separator: "\n"))
        </head>
        <body><lyn-slot data-pe-slot="">\(opts.bodyHtml)</lyn-slot>\(scripts)
        </body>
        </html>
        """
    }
}
