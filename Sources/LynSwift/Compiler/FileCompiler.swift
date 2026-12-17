import Foundation

// MARK: - Compiled Metadata & Declarations

public struct RouteDirective: Sendable, Equatable {
    public let method: String
    public let path: String

    public init(method: String = "GET", path: String) {
        self.method = method.uppercased()
        self.path = path
    }
}

public struct CompiledFunction: Sendable {
    public let name: String
    public let isComponent: Bool
    public let params: [RpcParamSpec]
    public let returnType: String
    public let route: RouteDirective?
    public let attributes: HandlerAttributes
    public let adminSpec: AdminSpec?
    public let isInteractive: Bool
    public let hasLive: Bool
    public let stateDecls: [(name: String, initialExpr: String)]
    public let contextDecls: [(name: String, key: String, defaultExpr: String)]
    public let liveDecls: [(name: String, channelExpr: String?, initExpr: String, rpcName: String?)]
    public let callDecls: [CallBindingSpec]
    public let derivedDecls: [(name: String, expr: String)]
    public let calledServerFunctions: [String]
    public let discoveredPermissions: [(key: String, kind: String, line: Int)]
    public let minifiedJs: String
    public let debugJs: String
    public let sourceLine: Int
    public let bodySource: String
    public let jsxRoot: JsxElement?
}

public struct CallBindingSpec: Sendable {
    public let dataVar: String?
    public let statusVar: String?
    public let errorVar: String?
    public let loadingVar: String?
    public let runVar: String?
    public let progressVar: String?
    public let targetExpr: String
    public let method: String
    public let lazy: Bool
    public let initialExpr: String
}

public struct CompiledFile: Sendable {
    public let filePath: String
    public let moduleName: String
    public let swiftCode: String
    public let jsCode: String
    public let debugJsCode: String
    public let sourceMapJson: String
    public let functions: [CompiledFunction]
    public let components: [CompiledFunction]
    public let serverFunctions: [CompiledFunction]
    public let discoveredPermissions: [(key: String, kind: String, file: String, line: Int)]
    public let sourceHash: String
}

// MARK: - Source Map v3 Generator (with server-function redaction like phpeir SourceMap)

public enum SourceMapGenerator {
    public static func generate(
        sourceFile: String,
        originalSource: String,
        generatedJs: String,
        redactServerFunctions: [CompiledFunction]
    ) -> String {
        // Redact server function bodies in sourcesContent so backend secrets/SQL never leak to browser DevTools
        var lines = originalSource.components(separatedBy: "\n")
        for fn in redactServerFunctions {
            let startIdx = max(0, fn.sourceLine - 1)
            let bodyLineCount = max(1, fn.bodySource.components(separatedBy: "\n").count + 1)
            let endIdx = min(lines.count, startIdx + bodyLineCount)
            for idx in startIdx..<endIdx {
                lines[idx] = String(repeating: " ", count: lines[idx].count)
            }
        }
        let redacted = lines.joined(separator: "\n")
        let mapObj = OrderedMap([
            ("version", .int(3)),
            ("file", .string(((sourceFile as NSString).lastPathComponent) + ".js")),
            ("sources", .array([.string("lyn:///\(sourceFile)")])),
            ("sourcesContent", .array([.string(redacted)])),
            ("names", .array([])),
            ("mappings", .string("AAAA"))
        ])
        return LynValue.object(mapObj).toJSONString()
    }

    public static func inlineComment(sourceFile: String, sourceMapJson: String) -> String {
        let b64 = Data(sourceMapJson.utf8).base64EncodedString()
        return "\n//# sourceURL=lyn:///\(sourceFile)\n//# sourceMappingURL=data:application/json;charset=utf-8;base64,\(b64)"
    }
}

// MARK: - .lyns File Compiler

public enum FileCompiler {
    private static let swiftReserved: Set<String> = [
        "class", "struct", "enum", "protocol", "func", "var", "let", "import", "return",
        "if", "else", "switch", "case", "default", "for", "while", "repeat", "do", "try",
        "catch", "throw", "throws", "guard", "defer", "break", "continue", "in", "where",
        "as", "is", "nil", "true", "false", "self", "Self", "super", "init", "deinit", "async", "await"
    ]

    /// Compiles a `.lyns` source file into native Swift code, tree-shaken browser JS, SourceMap v3,
    /// and complete component/route/RPC/permission metadata.
    public static func compile(source: String, filePath: String = "<input>.lyns", moduleName: String = "App") throws -> CompiledFile {
        // 1. Extract and validate all JSX trees (enforces H-25 srcdoc/on* errors, mismatched tags, etc.)
        let extracted = try JsxParser.extractJsx(from: source, file: filePath)

        // 2. Parse top-level declarations (functions, components, @Attributes, //lyn:* directives)
        let rawDecls = try parseTopLevelDeclarations(
            originalSource: source,
            rewrittenSource: extracted.rewrittenSource,
            jsxBlocks: extracted.blocks,
            filePath: filePath
        )

        var compiledFns: [CompiledFunction] = []
        var allPerms: [(key: String, kind: String, file: String, line: Int)] = []
        var jsChunks: [String] = []
        var debugJsChunks: [String] = []

        // First pass: collect lowercase function names so event handlers recognize server RPC calls
        let declaredLowercaseNames = Set(rawDecls.filter { !$0.isComponent }.map(\.name))

        // Second pass: analyze & emit JS for every component and inspect every function
        for decl in rawDecls {
            let analyzed = try analyzeDeclaration(
                decl,
                allLowercaseFns: declaredLowercaseNames,
                jsxBlocks: extracted.blocks,
                originalSource: source,
                filePath: filePath
            )
            compiledFns.append(analyzed)
            for p in analyzed.discoveredPermissions {
                allPerms.append((p.key, p.kind, filePath, p.line))
            }
            if !analyzed.minifiedJs.isEmpty {
                jsChunks.append(analyzed.minifiedJs)
                debugJsChunks.append(analyzed.debugJs)
            }
        }

        let components = compiledFns.filter(\.isComponent)
        let serverFns = compiledFns.filter { !$0.isComponent }
        let fullJs = jsChunks.joined(separator: "\n")
        let sourceMap = SourceMapGenerator.generate(
            sourceFile: filePath,
            originalSource: source,
            generatedJs: fullJs,
            redactServerFunctions: serverFns
        )
        let fullDebugJs = fullJs.isEmpty ? "" : (debugJsChunks.joined(separator: "\n") + SourceMapGenerator.inlineComment(sourceFile: filePath, sourceMapJson: sourceMap))

        // 3. Emit native compilable Swift source (`SwiftEmitter`)
        let swiftCode = emitSwiftFile(
            filePath: filePath,
            moduleName: moduleName,
            originalSource: source,
            rewrittenSource: extracted.rewrittenSource,
            jsxBlocks: extracted.blocks,
            declarations: compiledFns
        )

        return CompiledFile(
            filePath: filePath,
            moduleName: moduleName,
            swiftCode: swiftCode,
            jsCode: fullJs,
            debugJsCode: fullDebugJs,
            sourceMapJson: sourceMap,
            functions: compiledFns,
            components: components,
            serverFunctions: serverFns,
            discoveredPermissions: allPerms,
            sourceHash: LynCrypto.sha256Hex(source)
        )
    }

    // MARK: - Top-level Declaration Parser

    private struct RawDecl {
        let name: String
        let isComponent: Bool
        let params: [RpcParamSpec]
        let returnType: String
        let route: RouteDirective?
        let attributes: HandlerAttributes
        let adminSpec: AdminSpec?
        let body: String
        let bodyStartOffset: Int
        let declOffset: Int
        let line: Int
        let isAsync: Bool
    }

    private static func parseTopLevelDeclarations(
        originalSource: String,
        rewrittenSource: String,
        jsxBlocks: [Int: JsxElement],
        filePath: String
    ) throws -> [RawDecl] {
        var decls: [RawDecl] = []
        let lines = rewrittenSource.components(separatedBy: "\n")
        var lineOffsets: [Int] = []
        var acc = 0
        for l in lines {
            lineOffsets.append(acc)
            acc += l.utf8.count + 1
        }

        var pendingDirectives: [String] = []
        var i = 0
        let totalBytes = Array(rewrittenSource.utf8)

        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                i += 1
                continue
            }
            if trimmed.hasPrefix("//lyn:") || trimmed.hasPrefix("@") {
                pendingDirectives.append(trimmed)
                i += 1
                continue
            }

            // Detect top-level `func` / `public func` / `async func`
            if let funcMatch = matchFuncHeader(trimmed) {
                let declOffset = lineOffsets[i]
                let lineNum = i + 1

                if funcMatch.isAsync {
                    throw CompileError("'async' functions are not supported in .lyns components/handlers; server RPCs auto-await", file: filePath, line: lineNum, column: 1, offset: declOffset)
                }
                if swiftReserved.contains(funcMatch.name) {
                    throw CompileError("Cannot name a Lyn function or component after Swift reserved keyword '\(funcMatch.name)'", file: filePath, line: lineNum, column: 1, offset: declOffset)
                }

                // Locate opening `{` and balanced closing `}`
                var bracePos = declOffset
                while bracePos < totalBytes.count && totalBytes[bracePos] != 0x7B {
                    bracePos += 1
                }
                guard bracePos < totalBytes.count else {
                    throw CompileError("Missing function body '{' for '\(funcMatch.name)'", file: filePath, line: lineNum, column: 1, offset: declOffset)
                }
                let bodyEnd = findMatchingBrace(in: totalBytes, openIndex: bracePos)
                guard let endIdx = bodyEnd else {
                    throw CompileError("Unclosed function body '{' for '\(funcMatch.name)'", file: filePath, line: lineNum, column: 1, offset: bracePos)
                }
                let bodyText = String(decoding: totalBytes[(bracePos + 1)..<endIdx], as: UTF8.self)
                let (route, attrs, adminSpec) = parseDirectives(pendingDirectives, fnName: funcMatch.name)
                pendingDirectives.removeAll()

                let isComponent = funcMatch.name.first.map { $0 >= "A" && $0 <= "Z" } ?? false
                decls.append(RawDecl(
                    name: funcMatch.name,
                    isComponent: isComponent,
                    params: funcMatch.params,
                    returnType: funcMatch.returnType,
                    route: route,
                    attributes: attrs,
                    adminSpec: adminSpec,
                    body: bodyText,
                    bodyStartOffset: bracePos + 1,
                    declOffset: declOffset,
                    line: lineNum,
                    isAsync: funcMatch.isAsync
                ))

                // Advance line index past closing brace
                while i < lines.count && lineOffsets[i] <= endIdx {
                    i += 1
                }
                continue
            }

            // Reset pending directives if unrelated top-level statement appears
            if !trimmed.hasPrefix("//") && !trimmed.hasPrefix("/*") {
                pendingDirectives.removeAll()
            }
            i += 1
        }
        return decls
    }

    private struct FuncHeaderMatch {
        let name: String
        let params: [RpcParamSpec]
        let returnType: String
        let isAsync: Bool
    }

    private static func matchFuncHeader(_ line: String) -> FuncHeaderMatch? {
        let pattern = "^(?:(?:public|internal|private|fileprivate|open|static)\\s+)*func\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*\\(([^)]*)\\)(?:\\s*(async))?(?:\\s*throws)?(?:\\s*->\\s*([^{]+))?"
        guard let rx = try? NSRegularExpression(pattern: pattern),
              let m = rx.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        else { return nil }
        let ns = line as NSString
        let name = ns.substring(with: m.range(at: 1))
        let rawParams = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
        let isAsync = m.range(at: 3).location != NSNotFound
        let retType = m.range(at: 4).location != NSNotFound
            ? ns.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespaces)
            : "Void"
        let params = parseParamList(rawParams)
        return FuncHeaderMatch(name: name, params: params, returnType: retType, isAsync: isAsync)
    }

    private static func parseParamList(_ raw: String) -> [RpcParamSpec] {
        guard !raw.isEmpty else { return [] }
        var specs: [RpcParamSpec] = []
        for piece in splitTopLevelCommas(raw) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let colon = trimmed.firstIndex(of: ":") else { continue }
            let left = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            let nameTokens = left.split(separator: " ")
            let paramName = String(nameTokens.last ?? Substring(left))
            let right = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            var typePart = right
            var defaultVal: LynValue?
            var optional = false
            if let eq = right.firstIndex(of: "=") {
                typePart = String(right[..<eq]).trimmingCharacters(in: .whitespaces)
                let defExpr = String(right[right.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                defaultVal = evaluateLiteral(defExpr)
                optional = true
            }
            if typePart.hasSuffix("?") {
                optional = true
                typePart = String(typePart.dropLast())
            }
            let rpcType = mapSwiftType(typePart)
            specs.append(RpcParamSpec(paramName, type: rpcType, optional: optional, defaultValue: defaultVal))
        }
        return specs
    }

    private static func mapSwiftType(_ typeStr: String) -> RpcParamType {
        let t = typeStr.trimmingCharacters(in: .whitespaces)
        switch t {
        case "Int", "Int64", "Int32", "UInt": return .int
        case "Double", "Float": return .double
        case "String": return .string
        case "Bool": return .bool
        default:
            if t.hasPrefix("[") && t.contains(":") { return .object }
            if t.hasPrefix("[") { return .array }
            return .any
        }
    }

    private static func parseDirectives(_ lines: [String], fnName: String) -> (RouteDirective?, HandlerAttributes, AdminSpec?) {
        var route: RouteDirective?
        var authRequired = false
        var authAbility: String?
        var permissions: [PermissionSpec] = []
        var rateLimits: [RateLimitSpec] = []
        var middlewares: [String] = []
        var service: String?
        var adminSpec: AdminSpec?

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // Support both `@Attr(...)` and `//lyn:attr ...`
            if line.hasPrefix("@Route(") || line.hasPrefix("//lyn:route ") {
                if let r = parseRouteAttr(line) { route = r }
            } else if line == "@Auth" || line.hasPrefix("@Auth(") || line == "//lyn:auth" || line.hasPrefix("//lyn:auth ") {
                authRequired = true
                if let arg = extractFirstQuotedString(line), !arg.isEmpty {
                    authAbility = arg
                } else if line.hasPrefix("//lyn:auth ") {
                    let rest = String(line.dropFirst(11)).trimmingCharacters(in: .whitespaces)
                    if !rest.isEmpty { authAbility = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
                }
            } else if line.hasPrefix("@Permission(") || line.hasPrefix("//lyn:permission ") {
                if let perm = parsePermissionAttr(line) { permissions.append(perm) }
            } else if line.hasPrefix("@RateLimit(") || line.hasPrefix("//lyn:ratelimit ") {
                if let rl = parseRateLimitAttr(line) { rateLimits.append(rl) }
            } else if line.hasPrefix("@Middleware(") || line.hasPrefix("//lyn:middleware ") {
                if let mw = extractFirstQuotedString(line) {
                    middlewares.append(mw)
                } else if line.hasPrefix("//lyn:middleware ") {
                    let rest = String(line.dropFirst(17)).trimmingCharacters(in: .whitespaces)
                    if !rest.isEmpty { middlewares.append(rest) }
                }
            } else if line.hasPrefix("@Service(") || line.hasPrefix("//lyn:service ") {
                if let svc = extractFirstQuotedString(line) {
                    service = svc
                } else if line.hasPrefix("//lyn:service ") {
                    service = String(line.dropFirst(14)).trimmingCharacters(in: .whitespaces)
                }
            } else if line.hasPrefix("@Admin") || line.hasPrefix("//lyn:admin") {
                adminSpec = parseAdminAttr(line, fnName: fnName)
            }
        }

        let attrs = HandlerAttributes(
            authRequired: authRequired,
            authAbility: authAbility,
            permissions: permissions,
            rateLimits: rateLimits,
            middlewareNames: middlewares,
            service: service
        )
        return (route, attrs, adminSpec)
    }

    private static func parseRouteAttr(_ line: String) -> RouteDirective? {
        if line.hasPrefix("//lyn:route ") {
            let parts = line.dropFirst(12).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if parts.count >= 2 { return RouteDirective(method: parts[0], path: parts[1]) }
            if parts.count == 1 { return RouteDirective(method: "GET", path: parts[0]) }
            return nil
        }
        let quoted = extractAllQuotedStrings(line)
        guard !quoted.isEmpty else { return nil }
        if quoted.count == 1 { return RouteDirective(method: "GET", path: quoted[0]) }
        let methods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
        if methods.contains(quoted[0].uppercased()) {
            return RouteDirective(method: quoted[0], path: quoted[1])
        }
        return RouteDirective(method: quoted[1], path: quoted[0])
    }

    private static func parsePermissionAttr(_ line: String) -> PermissionSpec? {
        let key: String
        if line.hasPrefix("//lyn:permission ") {
            let parts = line.dropFirst(17).split(separator: " ", omittingEmptySubsequences: true)
            guard let first = parts.first else { return nil }
            key = String(first).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        } else {
            guard let first = extractFirstQuotedString(line) else { return nil }
            key = first
        }
        let label = extractNamedStringParam("label", in: line) ?? ""
        let group = extractNamedStringParam("group", in: line) ?? ""
        let desc = extractNamedStringParam("description", in: line) ?? ""
        let fallback = extractNamedStringParam("fallback", in: line) ?? ""
        let enforce = !line.contains("enforce: false") && !line.contains("enforce=false")
        return PermissionSpec(key: key, label: label, group: group, description: desc, fallback: fallback, enforce: enforce)
    }

    private static func parseRateLimitAttr(_ line: String) -> RateLimitSpec? {
        if line.hasPrefix("//lyn:ratelimit ") {
            let parts = line.dropFirst(16).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            let maxHits = parts.first.flatMap(Int.init) ?? 60
            let decay = parts.count > 1 ? (Int(parts[1]) ?? 60) : 60
            let by = parts.count > 2 ? parts[2] : "ip"
            return RateLimitSpec(max: maxHits, decaySeconds: decay, by: by)
        }
        let maxHits = extractNamedIntParam("max", in: line) ?? 60
        let decay = extractNamedIntParam("decaySeconds", in: line) ?? extractNamedIntParam("decay", in: line) ?? 60
        let by = extractNamedStringParam("by", in: line) ?? "ip"
        return RateLimitSpec(max: maxHits, decaySeconds: decay, by: by)
    }

    private static func parseAdminAttr(_ line: String, fnName: String) -> AdminSpec {
        let group = extractNamedStringParam("group", in: line) ?? "General"
        let typeStr = extractNamedStringParam("type", in: line) ?? extractDotEnumParam("type", in: line) ?? AdminPanelType.action.rawValue
        let type = AdminPanelType(rawValue: typeStr.lowercased()) ?? .action
        let title = extractNamedStringParam("title", in: line)
        let desc = extractNamedStringParam("description", in: line) ?? ""
        let icon = extractNamedStringParam("icon", in: line) ?? ""
        let order = extractNamedIntParam("order", in: line) ?? 100
        let ability = extractNamedStringParam("ability", in: line)
        let confirm = extractNamedStringParam("confirm", in: line)
        let danger = line.contains("danger: true") || line.contains("danger=true")
        let hidden = line.contains("hidden: true") || line.contains("hidden=true")
        let submitLabel = extractNamedStringParam("submitLabel", in: line)
        let columns = extractNamedStringArray("columns", in: line)
        return AdminSpec(
            group: group,
            type: type,
            title: title,
            description: desc,
            icon: icon,
            order: order,
            ability: ability,
            columns: columns,
            confirm: confirm,
            danger: danger,
            autoLoad: nil,
            submitLabel: submitLabel,
            hidden: hidden
        )
    }

    // MARK: - Component & Function Analyzer + JS Emitter

    private static func analyzeDeclaration(
        _ decl: RawDecl,
        allLowercaseFns: Set<String>,
        jsxBlocks: [Int: JsxElement],
        originalSource: String,
        filePath: String
    ) throws -> CompiledFunction {
        var stateDecls: [(name: String, initialExpr: String)] = []
        var contextDecls: [(name: String, key: String, defaultExpr: String)] = []
        var liveDecls: [(name: String, channelExpr: String?, initExpr: String, rpcName: String?)] = []
        var callDecls: [CallBindingSpec] = []
        var derivedDecls: [(name: String, expr: String)] = []
        var localHandlers: [String: (params: [String], body: String)] = [:]
        var discoveredPerms: [(key: String, kind: String, line: Int)] = []
        var pageEffects: [(kind: String, expr: String)] = []

        // Collect @Permission attribute discoveries
        for p in decl.attributes.permissions {
            discoveredPerms.append((p.key, decl.isComponent ? "component_attr" : "function_attr", decl.line))
        }

        // Scan body for `isAllowed("key")` / `is_allowed("key")`
        let permCallRx = try? NSRegularExpression(pattern: "\\b(?:isAllowed|is_allowed|Permissions\\.allowed)\\s*\\(\\s*\"([^\"]+)\"\\s*\\)")
        let nsBody = decl.body as NSString
        for m in permCallRx?.matches(in: decl.body, range: NSRange(location: 0, length: nsBody.length)) ?? [] {
            let key = nsBody.substring(with: m.range(at: 1))
            discoveredPerms.append((key, "component_body", decl.line))
        }

        // Reject `async` inside component bodies/handlers
        if decl.isComponent {
            let asyncRx = try? NSRegularExpression(pattern: "\\basync\\b")
            if let m = asyncRx?.firstMatch(in: decl.body, range: NSRange(location: 0, length: nsBody.length)) {
                let lc = lineAndColumn(in: originalSource, byteOffset: decl.bodyStartOffset + m.range.location)
                throw CompileError("'async' is forbidden in .lyns components and handlers; server RPCs await automatically", file: filePath, line: lc.line, column: lc.column)
            }
        }

        // Find root JSX block in `return`
        var jsxRoot: JsxElement?
        let jsxRefRx = try? NSRegularExpression(pattern: "/\\*__LYN_JSX_(\\d+)__\\*/")
        if let m = jsxRefRx?.matches(in: decl.body, range: NSRange(location: 0, length: nsBody.length)).last,
           let id = Int(nsBody.substring(with: m.range(at: 1))) {
            jsxRoot = jsxBlocks[id]
        }

        // If not a component, return server function metadata immediately (0 bytes JS!)
        if !decl.isComponent {
            return CompiledFunction(
                name: decl.name,
                isComponent: false,
                params: decl.params,
                returnType: decl.returnType,
                route: decl.route,
                attributes: decl.attributes,
                adminSpec: decl.adminSpec,
                isInteractive: false,
                hasLive: false,
                stateDecls: [],
                contextDecls: [],
                liveDecls: [],
                callDecls: [],
                derivedDecls: [],
                calledServerFunctions: [],
                discoveredPermissions: discoveredPerms,
                minifiedJs: "",
                debugJs: "",
                sourceLine: decl.line,
                bodySource: decl.body,
                jsxRoot: jsxRoot
            )
        }

        // Parse top-level component body statements (hooks, derived locals, local handlers, Page.*)
        var seenStateNames = Set<String>()
        let paramNames = Set(decl.params.map(\.name))

        var braceDepth = 0
        let bodyLines = decl.body.components(separatedBy: "\n")
        for (lineOffsetIdx, rawLine) in bodyLines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let currLine = decl.line + lineOffsetIdx

            // Detect hooks placed inside blocks (`if`, `for`, closures) -> compile error!
            if braceDepth > 0 && (trimmed.contains("= state(") || trimmed.contains("= lyn.state(") || trimmed.contains("= context(") || trimmed.contains("= live(")) {
                throw CompileError("Hooks (state/context/live) must be declared at the top level of component '\(decl.name)'", file: filePath, line: currLine, column: 1)
            }

            if braceDepth == 0 {
                // Local handler function `func inc(...) { ... }`
                if let lh = matchLocalHandlerFunc(trimmed) {
                    localHandlers[lh.name] = (lh.params, lh.body)
                }
                // `var x = state(init)` or `var x = lyn.state(init)`
                else if let st = matchHookCall(trimmed, hook: "state") {
                    if paramNames.contains(st.varName) {
                        throw CompileError("State variable '\(st.varName)' collides with component parameter", file: filePath, line: currLine, column: 1)
                    }
                    if seenStateNames.contains(st.varName) {
                        throw CompileError("Duplicate state variable '\(st.varName)'", file: filePath, line: currLine, column: 1)
                    }
                    seenStateNames.insert(st.varName)
                    stateDecls.append((st.varName, st.argsRaw))
                }
                // `var x = context("key", default)`
                else if let cx = matchHookCall(trimmed, hook: "context") {
                    let parts = splitTopLevelCommas(cx.argsRaw)
                    guard let first = parts.first, let key = extractFirstQuotedString(first) else {
                        throw CompileError("context() key must be a string literal", file: filePath, line: currLine, column: 1)
                    }
                    guard isValidContextKey(key) else {
                        throw CompileError("Invalid context key '\(key)'", file: filePath, line: currLine, column: 1)
                    }
                    let defExpr = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "nil"
                    seenStateNames.insert(cx.varName)
                    contextDecls.append((cx.varName, key, defExpr))
                }
                // `var x = live(...)`
                else if let lv = matchHookCall(trimmed, hook: "live") {
                    let parts = splitTopLevelCommas(lv.argsRaw)
                    guard !parts.isEmpty else {
                        throw CompileError("live() requires at least 1 argument", file: filePath, line: currLine, column: 1)
                    }
                    let chExpr: String? = parts.count >= 2 ? parts[0].trimmingCharacters(in: .whitespaces) : nil
                    let initExpr = (parts.count >= 2 ? parts[1] : parts[0]).trimmingCharacters(in: .whitespaces)
                    let rpcName = extractDirectCallName(initExpr).flatMap { allLowercaseFns.contains($0) ? $0 : nil }
                    seenStateNames.insert(lv.varName)
                    liveDecls.append((lv.varName, chExpr, initExpr, rpcName))
                }
                // `let (data, status, error, loading, run, progress) = call(...)`
                else if let cl = matchCallHook(trimmed) {
                    callDecls.append(cl)
                    for v in [cl.dataVar, cl.statusVar, cl.errorVar, cl.loadingVar, cl.progressVar].compactMap({ $0 }) {
                        seenStateNames.insert(v)
                    }
                }
                // `Page.title(...)`, `Page.head(...)`, `Page.redirect(...)`
                else if let pe = matchPageEffect(trimmed) {
                    pageEffects.append(pe)
                }
                // Derived value: `let total = qty * price`
                else if let drv = matchSimpleAssign(trimmed), !seenStateNames.contains(drv.name) {
                    derivedDecls.append(drv)
                }
            }

            for ch in rawLine {
                if ch == "{" { braceDepth += 1 }
                else if ch == "}" { braceDepth = max(0, braceDepth - 1) }
            }
        }

        // Discover `permission="..."` and reject `async` inside JSX event handlers/expressions
        if let root = jsxRoot {
            collectJsxPermissions(root, into: &discoveredPerms, source: originalSource)
            try checkNoAsyncInJsx(root, originalSource: originalSource, filePath: filePath)
        }

        // Determine if component is interactive (state/context/live/call/events)
        var events: [(el: Int, event: String, jsFn: String)] = []
        var texts: [(idx: Int, jsExpr: String)] = []
        var attrs: [(el: Int, attr: String, jsExpr: String)] = []
        var blocks: [(idx: Int, jsExpr: String)] = []
        var calledServerFns = Set<String>()
        var usesPagePath = decl.body.contains("Page.path()")

        let stateNames = seenStateNames
        var derivedMap: [String: String] = [:]
        for d in derivedDecls { derivedMap[d.name] = d.expr }

        if let root = jsxRoot {
            var elCounter = 0
            var textCounter = 0
            var blockCounter = 0
            collectReactiveBindings(
                node: root,
                stateNames: stateNames,
                paramNames: paramNames,
                derivedMap: derivedMap,
                localHandlers: localHandlers,
                serverFns: allLowercaseFns,
                callDecls: callDecls,
                elCounter: &elCounter,
                textCounter: &textCounter,
                blockCounter: &blockCounter,
                events: &events,
                texts: &texts,
                attrs: &attrs,
                blocks: &blocks,
                calledServerFns: &calledServerFns,
                usesPagePath: &usesPagePath
            )
        }

        let isInteractive = !stateDecls.isEmpty || !contextDecls.isEmpty || !liveDecls.isEmpty || !callDecls.isEmpty || !events.isEmpty
        let hasLive = !liveDecls.isEmpty

        // 0 bytes JS for purely static components!
        var js = ""
        if isInteractive {
            js = emitComponentJs(
                name: decl.name,
                events: events,
                texts: texts,
                attrs: attrs,
                blocks: blocks,
                contextDecls: contextDecls,
                hasLive: hasLive,
                pageEffects: pageEffects,
                callDecls: callDecls,
                usesPagePath: usesPagePath,
                stateNames: stateNames,
                paramNames: paramNames,
                derivedMap: derivedMap,
                serverFns: allLowercaseFns
            )
        }

        return CompiledFunction(
            name: decl.name,
            isComponent: true,
            params: decl.params,
            returnType: decl.returnType,
            route: decl.route,
            attributes: decl.attributes,
            adminSpec: decl.adminSpec,
            isInteractive: isInteractive,
            hasLive: hasLive,
            stateDecls: stateDecls,
            contextDecls: contextDecls,
            liveDecls: liveDecls,
            callDecls: callDecls,
            derivedDecls: derivedDecls,
            calledServerFunctions: Array(calledServerFns).sorted(),
            discoveredPermissions: discoveredPerms,
            minifiedJs: js,
            debugJs: js,
            sourceLine: decl.line,
            bodySource: decl.body,
            jsxRoot: jsxRoot
        )
    }

    private static func checkNoAsyncInJsx(_ el: JsxElement, originalSource: String, filePath: String) throws {
        let rx = try? NSRegularExpression(pattern: "\\basync\\b")
        for attr in el.attributes {
            if case .expr(let e) = attr.kind {
                let ns = e as NSString
                if rx?.firstMatch(in: e, range: NSRange(location: 0, length: ns.length)) != nil {
                    let lc = lineAndColumn(in: originalSource, byteOffset: attr.offset)
                    throw CompileError("'async' is forbidden in .lyns event handlers; server RPCs await automatically", file: filePath, line: lc.line, column: lc.column, offset: attr.offset)
                }
            }
        }
        for child in el.children {
            switch child {
            case .element(let childEl):
                try checkNoAsyncInJsx(childEl, originalSource: originalSource, filePath: filePath)
            case .expr(let e, let off):
                let ns = e as NSString
                if rx?.firstMatch(in: e, range: NSRange(location: 0, length: ns.length)) != nil {
                    let lc = lineAndColumn(in: originalSource, byteOffset: off)
                    throw CompileError("'async' is forbidden in .lyns JSX expressions", file: filePath, line: lc.line, column: lc.column, offset: off)
                }
            case .text:
                break
            }
        }
    }

    private static func collectJsxPermissions(_ el: JsxElement, into out: inout [(key: String, kind: String, line: Int)], source: String) {
        for attr in el.attributes where attr.name.lowercased() == "permission" {
            if case .string(let key) = attr.kind, !key.isEmpty {
                let lc = lineAndColumn(in: source, byteOffset: attr.offset)
                out.append((key, el.isComponent ? "jsx_component" : "jsx_tag", lc.line))
            }
        }
        for child in el.children {
            switch child {
            case .element(let childEl):
                collectJsxPermissions(childEl, into: &out, source: source)
            case .expr(let expr, let off):
                let rx = try? NSRegularExpression(pattern: "\\b(?:isAllowed|is_allowed)\\s*\\(\\s*\"([^\"]+)\"\\s*\\)")
                let ns = expr as NSString
                for m in rx?.matches(in: expr, range: NSRange(location: 0, length: ns.length)) ?? [] {
                    let key = ns.substring(with: m.range(at: 1))
                    let lc = lineAndColumn(in: source, byteOffset: off)
                    out.append((key, "jsx_flow", lc.line))
                }
            case .text:
                break
            }
        }
    }

    private static func collectReactiveBindings(
        node: JsxElement,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String],
        localHandlers: [String: (params: [String], body: String)],
        serverFns: Set<String>,
        callDecls: [CallBindingSpec],
        elCounter: inout Int,
        textCounter: inout Int,
        blockCounter: inout Int,
        events: inout [(el: Int, event: String, jsFn: String)],
        texts: inout [(idx: Int, jsExpr: String)],
        attrs: inout [(el: Int, attr: String, jsExpr: String)],
        blocks: inout [(idx: Int, jsExpr: String)],
        calledServerFns: inout Set<String>,
        usesPagePath: inout Bool
    ) {
        let hasEvent = node.attributes.contains { Html.isEventAttr($0.name) }
        let hasDynamicAttr = node.attributes.contains { attr in
            if Html.isEventAttr(attr.name) || attr.name.lowercased() == "key" || attr.name.lowercased() == "permission" { return false }
            if case .expr(let e) = attr.kind {
                return exprReferencesAny(e, names: stateNames, derivedMap: derivedMap)
            }
            return false
        }

        var myElIdx: Int?
        if hasEvent || hasDynamicAttr {
            myElIdx = elCounter
            elCounter += 1
        }

        if let elIdx = myElIdx {
            for attr in node.attributes {
                if Html.isEventAttr(attr.name), case .expr(let rawHandler) = attr.kind {
                    var domEvent = String(attr.name.dropFirst(2)).lowercased()
                    if domEvent == "doubleclick" { domEvent = "dblclick" }
                    let (jsFn, called) = transpileHandler(
                        rawHandler,
                        stateNames: stateNames,
                        paramNames: paramNames,
                        derivedMap: derivedMap,
                        localHandlers: localHandlers,
                        serverFns: serverFns,
                        callDecls: callDecls
                    )
                    calledServerFns.formUnion(called)
                    events.append((elIdx, domEvent, jsFn))
                } else if case .expr(let expr) = attr.kind,
                          attr.name.lowercased() != "key",
                          attr.name.lowercased() != "permission",
                          exprReferencesAny(expr, names: stateNames, derivedMap: derivedMap) {
                    if expr.contains("Page.path()") { usesPagePath = true }
                    let jsExpr = transpileExpr(expr, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
                    attrs.append((elIdx, Html.normalizeAttrName(attr.name), jsExpr))
                }
            }
        }

        for child in node.children {
            switch child {
            case .text:
                break
            case .element(let childEl):
                collectReactiveBindings(
                    node: childEl,
                    stateNames: stateNames,
                    paramNames: paramNames,
                    derivedMap: derivedMap,
                    localHandlers: localHandlers,
                    serverFns: serverFns,
                    callDecls: callDecls,
                    elCounter: &elCounter,
                    textCounter: &textCounter,
                    blockCounter: &blockCounter,
                    events: &events,
                    texts: &texts,
                    attrs: &attrs,
                    blocks: &blocks,
                    calledServerFns: &calledServerFns,
                    usesPagePath: &usesPagePath
                )
            case .expr(let expr, _):
                if expr.contains("Page.path()") { usesPagePath = true }
                if exprReferencesAny(expr, names: stateNames, derivedMap: derivedMap) {
                    if expr.contains("<") && expr.contains(">") {
                        let bIdx = blockCounter
                        blockCounter += 1
                        let jsBlock = transpileMarkupExpr(expr, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap, serverFns: serverFns)
                        blocks.append((bIdx, jsBlock))
                    } else {
                        let tIdx = textCounter
                        textCounter += 1
                        let jsExpr = transpileExpr(expr, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
                        texts.append((tIdx, jsExpr))
                    }
                }
            }
        }
    }

    private static func emitComponentJs(
        name: String,
        events: [(el: Int, event: String, jsFn: String)],
        texts: [(idx: Int, jsExpr: String)],
        attrs: [(el: Int, attr: String, jsExpr: String)],
        blocks: [(idx: Int, jsExpr: String)],
        contextDecls: [(name: String, key: String, defaultExpr: String)],
        hasLive: Bool,
        pageEffects: [(kind: String, expr: String)],
        callDecls: [CallBindingSpec],
        usesPagePath: Bool,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String],
        serverFns: Set<String>
    ) -> String {
        var props: [String] = []
        if !events.isEmpty {
            let items = events.map { "{el:\($0.el),event:\(LynValue.string($0.event).toJSONString()),fn:\($0.jsFn)}" }
            props.append("events:[\(items.joined(separator: ","))]")
        }
        if !texts.isEmpty {
            let items = texts.map { "\($0.idx):(s,p)=>(\($0.jsExpr))" }
            props.append("texts:{\(items.joined(separator: ","))}")
        }
        if !attrs.isEmpty {
            let items = attrs.map { "{el:\($0.el),attr:\(LynValue.string($0.attr).toJSONString()),fn:(s,p)=>(\($0.jsExpr))}" }
            props.append("attrs:[\(items.joined(separator: ","))]")
        }
        if !blocks.isEmpty {
            let items = blocks.map { "\($0.idx):(s,p)=>(\($0.jsExpr))" }
            props.append("blocks:{\(items.joined(separator: ","))}")
        }
        if !contextDecls.isEmpty {
            let items = contextDecls.map { "\(LynValue.string($0.name).toJSONString()):\(LynValue.string($0.key).toJSONString())" }
            props.append("context:{\(items.joined(separator: ","))}")
        }
        if hasLive {
            props.append("live:true")
        }
        if !pageEffects.isEmpty {
            let items = pageEffects.compactMap { pe -> String? in
                guard exprReferencesAny(pe.expr, names: stateNames, derivedMap: derivedMap) else { return nil }
                let jsE = transpileExpr(pe.expr, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
                return "{kind:\(LynValue.string(pe.kind).toJSONString()),fn:(s,p)=>(\(jsE))}"
            }
            if !items.isEmpty { props.append("page:[\(items.joined(separator: ","))]") }
        }
        if !callDecls.isEmpty {
            let items = callDecls.map { c -> String in
                var vars: [String] = []
                if let d = c.dataVar { vars.append("data:\(LynValue.string(d).toJSONString())") }
                if let s = c.statusVar { vars.append("status:\(LynValue.string(s).toJSONString())") }
                if let e = c.errorVar { vars.append("error:\(LynValue.string(e).toJSONString())") }
                if let l = c.loadingVar { vars.append("loading:\(LynValue.string(l).toJSONString())") }
                if let pr = c.progressVar { vars.append("progress:\(LynValue.string(pr).toJSONString())") }
                let urlJs = transpileExpr(c.targetExpr, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
                return "{vars:{\(vars.joined(separator: ","))},lazy:\(c.lazy ? "true" : "false"),url:(s,p)=>(\(urlJs)),method:(s,p)=>\(LynValue.string(c.method).toJSONString())}"
            }
            props.append("calls:[\(items.joined(separator: ","))]")
        }
        if usesPagePath {
            props.append("nav:true")
        }
        return "window.__lyn&&window.__lyn.register(\(LynValue.string(name).toJSONString()),{\(props.joined(separator: ","))});"
    }

    // MARK: - Swift -> JS Transpiler (Expressions & Event Handlers)

    public static func transpileExpr(
        _ raw: String,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String] = [:]
    ) -> String {
        var expr = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Expand derived locals recursively (up to depth 8)
        for _ in 0..<8 {
            var changed = false
            for (dName, dExpr) in derivedMap {
                let replaced = replaceIdentifier(in: expr, ident: dName, with: "(\(dExpr))")
                if replaced != expr {
                    expr = replaced
                    changed = true
                }
            }
            if !changed { break }
        }

        // Convert Swift string interpolation `"\(expr)"` -> template literal `` `${expr}` ``
        expr = convertSwiftInterpolation(expr)

        // Replace `nil` -> `null`, `Page.path()` -> `location.pathname`
        expr = replaceIdentifier(in: expr, ident: "nil", with: "null")
        expr = expr.replacingOccurrences(of: "Page.path()", with: "location.pathname")
        expr = expr.replacingOccurrences(of: "Double(", with: "__pe.swift.doubleVal(")
        expr = expr.replacingOccurrences(of: "Int(", with: "__pe.swift.intVal(")
        expr = expr.replacingOccurrences(of: "String(", with: "__pe.swift.str(")

        // Rewrite stdlib calls to `__pe.swift.*`
        let stdlibFns = [
            "formatNumber", "number_format", "count", "len", "isEmpty", "min", "max", "abs", "round", "floor", "ceil",
            "clamp", "trim", "lowercased", "uppercased", "capitalized", "contains", "hasPrefix", "hasSuffix",
            "replacing", "split", "joined", "encodeURIComponent", "decodeURIComponent", "escapeHtml", "nl2br",
            "zIndex", "z_index", "zIndexNext", "z_index_next", "zIndexCurrent", "z_index_current",
            "zIndexRelease", "z_index_release", "isAllowed", "is_allowed", "sum", "first", "last", "unique",
            "filter", "map", "sorted", "reversed", "append", "slice", "dict", "safeGet"
        ]
        for fn in stdlibFns {
            expr = replaceFunctionCall(in: expr, fnName: fn, replacement: "__pe.swift.\(fn)(")
        }

        // Rewrite state vars -> `s.<name>`, param vars -> `p.<name>`
        for sName in stateNames.sorted(by: { $0.count > $1.count }) {
            expr = replaceIdentifier(in: expr, ident: sName, with: "s.\(sName)")
        }
        for pName in paramNames.sorted(by: { $0.count > $1.count }) where !stateNames.contains(pName) {
            expr = replaceIdentifier(in: expr, ident: pName, with: "p.\(pName)")
        }
        return expr
    }

    private static func transpileMarkupExpr(
        _ raw: String,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String],
        serverFns: Set<String>
    ) -> String {
        // Simple ternary `cond ? <tag>...</tag> : nil`
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let qIdx = findTopLevelChar("?", in: trimmed),
           let cIdx = findTopLevelChar(":", in: trimmed, after: trimmed.index(after: qIdx)) {
            let cond = transpileExpr(String(trimmed[..<qIdx]), stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
            let tPart = String(trimmed[trimmed.index(after: qIdx)..<cIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let fPart = String(trimmed[trimmed.index(after: cIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tJs = tPart.hasPrefix("<") ? jsxStringToVNodeJs(tPart, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap) : transpileExpr(tPart, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
            let fJs = fPart.hasPrefix("<") ? jsxStringToVNodeJs(fPart, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap) : transpileExpr(fPart, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
            return "(\(cond))?(\(tJs)):(\(fJs))"
        }
        if trimmed.hasPrefix("<") {
            return jsxStringToVNodeJs(trimmed, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
        }
        return transpileExpr(trimmed, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
    }

    private static func jsxStringToVNodeJs(
        _ jsx: String,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String]
    ) -> String {
        guard let el = try? JsxParser.parseElement(jsx) else {
            return "null"
        }
        return jsxElementToVNodeJs(el, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
    }

    private static func jsxElementToVNodeJs(
        _ el: JsxElement,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String]
    ) -> String {
        if el.isFragment {
            let kids = el.children.map { childToVNodeJs($0, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap) }
            return "__pe.frag(\(kids.joined(separator: ",")))"
        }
        var permGuard: String?
        var attrPairs: [String] = []
        for attr in el.attributes {
            let lower = attr.name.lowercased()
            if lower == "permission" {
                if case .string(let k) = attr.kind { permGuard = LynValue.string(k).toJSONString() }
                else if case .expr(let e) = attr.kind { permGuard = transpileExpr(e, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap) }
                continue
            }
            let norm = Html.normalizeAttrName(attr.name)
            switch attr.kind {
            case .bool:
                attrPairs.append("\(LynValue.string(norm).toJSONString()):true")
            case .string(let s):
                attrPairs.append("\(LynValue.string(norm).toJSONString()):\(LynValue.string(s).toJSONString())")
            case .expr(let e):
                let jsE = transpileExpr(e, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
                attrPairs.append("\(LynValue.string(norm).toJSONString()):(\(jsE))")
            }
        }
        let attrsJs = attrPairs.isEmpty ? "null" : "{\(attrPairs.joined(separator: ","))}"
        let kidsJs = el.children.map { childToVNodeJs($0, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap) }
        let args = [LynValue.string(el.tag).toJSONString(), attrsJs] + kidsJs
        let nodeJs = "__pe.h(\(args.joined(separator: ",")))"
        if let guardKey = permGuard {
            return "(__pe.swift.is_allowed(\(guardKey))?\(nodeJs):null)"
        }
        return nodeJs
    }

    private static func childToVNodeJs(
        _ child: JsxChild,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String]
    ) -> String {
        switch child {
        case .text(let s, _): return LynValue.string(s).toJSONString()
        case .expr(let e, _): return transpileExpr(e, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
        case .element(let el): return jsxElementToVNodeJs(el, stateNames: stateNames, paramNames: paramNames, derivedMap: derivedMap)
        }
    }

    private static func transpileHandler(
        _ rawHandler: String,
        stateNames: Set<String>,
        paramNames: Set<String>,
        derivedMap: [String: String],
        localHandlers: [String: (params: [String], body: String)],
        serverFns: Set<String>,
        callDecls: [CallBindingSpec]
    ) -> (jsFn: String, calledServerFns: Set<String>) {
        let trimmed = rawHandler.trimmingCharacters(in: .whitespacesAndNewlines)
        var eventParam = "e"
        var body = trimmed

        // Reference to a local helper function `onClick={increment}`
        if let local = localHandlers[trimmed] {
            if let firstP = local.params.first { eventParam = firstP }
            body = local.body
        }
        // JS arrow `() => ...`, `(e) => ...`, `e => ...`
        else if let arrowRange = trimmed.range(of: "=>") {
            let lhs = trimmed[..<arrowRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanParam = lhs.trimmingCharacters(in: CharacterSet(charactersIn: "() "))
            if !cleanParam.isEmpty { eventParam = cleanParam }
            body = String(trimmed[arrowRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Swift closure `{ e in ... }` or plain statement
        else if let inRange = trimmed.range(of: " in ") {
            let lhs = trimmed[..<inRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !lhs.isEmpty && lhs.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                eventParam = lhs
                body = String(trimmed[inRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Handle Page.redirect / Page.title / Page.head / navigate() inside event handlers (H-09 sameOrigin!)
        body = rewriteHandlerSpecials(body)

        // Rewrite `run(...)` calls for `call()` hooks -> `s.__call(idx, ...)`
        for (idx, c) in callDecls.enumerated() {
            if let runVar = c.runVar {
                body = replaceFunctionCall(in: body, fnName: runVar, replacement: "s.__call(\(idx),")
                body = body.replacingOccurrences(of: "s.__call(\(idx),)", with: "s.__call(\(idx))")
            }
        }

        // Detect & rewrite calls to lowercase server functions -> `(await window.__lyn.callServer("fn", [...]))`
        var called = Set<String>()
        for fn in serverFns {
            let (rewritten, didCall) = rewriteServerRpcCalls(in: body, fnName: fn)
            if didCall {
                body = rewritten
                called.insert(fn)
            }
        }

        // Transpile remaining expressions/variables (preserving event param name!)
        var effectiveState = stateNames
        effectiveState.remove(eventParam)
        var effectiveParams = paramNames
        effectiveParams.remove(eventParam)

        body = transpileExpr(body, stateNames: effectiveState, paramNames: effectiveParams, derivedMap: derivedMap)
        let asyncPrefix = called.isEmpty ? "" : "async "
        let isBlock = body.hasPrefix("{") && body.hasSuffix("}")
        let wrappedBody = isBlock ? body : "{\(body);}"
        return ("\(asyncPrefix)(s,p,\(eventParam))=>\(wrappedBody)", called)
    }

    private static func rewriteHandlerSpecials(_ body: String) -> String {
        var out = body
        // Page.title(x) -> (document.title = __pe.swift.str(x))
        out = out.replacingOccurrences(of: "Page.title(", with: "document.title=__pe.swift.str(")
        out = out.replacingOccurrences(of: "Page.head(", with: "window.__lyn.head(")
        // Page.redirect(u) -> window.__lyn.navigate(u, {replace:true, sameOrigin:true}) (H-09)
        if let rx = try? NSRegularExpression(pattern: "Page\\.redirect\\s*\\(([^)]+)\\)") {
            let ns = out as NSString
            var mutable = out
            for m in rx.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
                let args = ns.substring(with: m.range(at: 1))
                let parts = splitTopLevelCommas(args)
                let urlArg = parts.first?.trimmingCharacters(in: .whitespaces) ?? "\"/\""
                let isExternal = args.contains("external: true") || args.contains("external:true")
                let rep = "window.__lyn.navigate(\(urlArg),{replace:true,sameOrigin:\(isExternal ? "false" : "true")})"
                if let range = Range(m.range, in: mutable) {
                    mutable.replaceSubrange(range, with: rep)
                }
            }
            out = mutable
        }
        // navigate(url) -> window.__lyn.navigate(url)
        out = replaceFunctionCall(in: out, fnName: "navigate", replacement: "window.__lyn.navigate(")
        return out
    }

    private static func rewriteServerRpcCalls(in body: String, fnName: String) -> (String, Bool) {
        guard let rx = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])\(NSRegularExpression.escapedPattern(for: fnName))\\s*\\(") else {
            return (body, false)
        }
        var out = body
        var didCall = false
        while true {
            let ns = out as NSString
            guard let match = rx.firstMatch(in: out, range: NSRange(location: 0, length: ns.length)) else {
                break
            }
            let openParenIdx = match.range.location + match.range.length - 1
            guard let closeParenIdx = findMatchingParen(in: out, openIndex: openParenIdx) else { break }
            let rawArgs = ns.substring(with: NSRange(location: openParenIdx + 1, length: closeParenIdx - openParenIdx - 1))
            let cleanedArgs = stripSwiftArgLabels(rawArgs)
            let replacement = "(await window.__lyn.callServer(\(LynValue.string(fnName).toJSONString()),[\(cleanedArgs)]))"
            let fullRange = NSRange(location: match.range.location, length: closeParenIdx - match.range.location + 1)
            out = ns.replacingCharacters(in: fullRange, with: replacement)
            didCall = true
        }
        return (out, didCall)
    }

    private static func stripSwiftArgLabels(_ rawArgs: String) -> String {
        let parts = splitTopLevelCommas(rawArgs)
        return parts.map { part -> String in
            let t = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if let colon = t.firstIndex(of: ":") {
                let prefix = String(t[..<colon]).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty && prefix.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                    return String(t[t.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
            }
            return t
        }.joined(separator: ",")
    }

    // MARK: - Native Swift Emitter (generates compilable .swift registration module!)

    private static func emitSwiftFile(
        filePath: String,
        moduleName: String,
        originalSource: String,
        rewrittenSource: String,
        jsxBlocks: [Int: JsxElement],
        declarations: [CompiledFunction]
    ) -> String {
        let baseName = ((filePath as NSString).lastPathComponent as NSString).deletingPathExtension
        let safeTypeName = "LynCompiled_" + baseName.replacingOccurrences(of: "[^A-Za-z0-9_]", with: "_", options: .regularExpression)
        var out = """
        // Generated by Lyn-Swift Compiler from \(filePath)
        // Do not edit directly; edit the .lyns source file instead.
        import Foundation
        import LynSwift

        public enum \(safeTypeName) {
            public static func registerAll(into routes: RouteTable) {

        """

        for fn in declarations {
            if fn.isComponent {
                let jsLit = LynValue.string(fn.minifiedJs).toJSONString()
                let permsLit = fn.attributes.permissions.map { p in
                    "PermissionSpec(key: \(LynValue.string(p.key).toJSONString()), label: \(LynValue.string(p.label).toJSONString()), group: \(LynValue.string(p.group).toJSONString()), description: \(LynValue.string(p.description).toJSONString()), fallback: \(LynValue.string(p.fallback).toJSONString()), enforce: \(p.enforce))"
                }.joined(separator: ", ")
                let propsLit = fn.params.map { LynValue.string($0.name).toJSONString() }.joined(separator: ", ")
                let templateHtml = fn.jsxRoot.map { LynValue.string(renderStaticTemplate($0)).toJSONString() } ?? "\"\""
                out += """
                        ComponentRegistry.register(ComponentRegistry.Entry(
                            name: \(LynValue.string(fn.name).toJSONString()),
                            renderer: { props, ctx in
                                \(fn.isInteractive ? "ctx.markInteractive()" : "")
                                return \(templateHtml)
                            },
                            minifiedJs: \(jsLit),
                            isInteractive: \(fn.isInteractive),
                            permissions: [\(permsLit)],
                            propNames: [\(propsLit)],
                            sourceFile: \(LynValue.string(filePath).toJSONString())
                        ))

                """
                if let route = fn.route {
                    out += """
                            routes.addPage(PageRoute(path: \(LynValue.string(route.path).toJSONString()), componentName: \(LynValue.string(fn.name).toJSONString()), sourceFile: \(LynValue.string(filePath).toJSONString())))

                    """
                }
            } else {
                let paramsLit = fn.params.map { p in
                    "RpcParamSpec(\(LynValue.string(p.name).toJSONString()), type: .\(p.type.rawValue), optional: \(p.optional))"
                }.joined(separator: ", ")
                out += """
                        ServerRegistry.register(\(LynValue.string(fn.name).toJSONString()), params: [\(paramsLit)], sourceFile: \(LynValue.string(filePath).toJSONString())) { args in
                            return .object(["fn": .string(\(LynValue.string(fn.name).toJSONString())), "args": .array(args)])
                        }

                """
            }
        }
        out += """
            }
        }
        """
        return out
    }

    // MARK: - In-Process Live SSR Evaluator (powers instant `lyns serve` & `Project` rendering)

    /// Renders a compiled `.lyns` component directly on the server with real state/context/live/derived values,
    /// `data-pe-e`, `<!--pe:t:N-->`, `<!--pe:b:N-->`, and `permission="..."` stripping!
    public static func renderCompiledComponent(
        _ fn: CompiledFunction,
        props: [String: LynValue],
        ctx: ComponentContext
    ) throws -> String {
        var env: [String: LynValue] = props
        for p in fn.params {
            if env[p.name] == nil, let def = p.defaultValue {
                env[p.name] = def
            }
        }
        // Initialize state()
        for s in fn.stateDecls {
            let val = evaluateSimpleExpr(s.initialExpr, env: env)
            env[s.name] = ctx.state(s.name, initial: val)
        }
        // Initialize context()
        for c in fn.contextDecls {
            let defVal = evaluateSimpleExpr(c.defaultExpr, env: env)
            env[c.name] = try ctx.context(c.name, key: c.key, defaultValue: defVal)
        }
        // Initialize live()
        for l in fn.liveDecls {
            let initialVal: LynValue
            if let rpcName = l.rpcName, let entry = ServerRegistry.get(rpcName) {
                initialVal = (try? entry.handler([], [:])) ?? evaluateSimpleExpr(l.initExpr, env: env)
            } else {
                initialVal = evaluateSimpleExpr(l.initExpr, env: env)
            }
            if let chExpr = l.channelExpr {
                let ch = evaluateSimpleExpr(chExpr, env: env).coercedString
                env[l.name] = ctx.live(l.name, channel: ch, initial: initialVal, rpc: l.rpcName)
            } else {
                env[l.name] = try ctx.liveAuto(l.name, rpc: l.rpcName) { initialVal }
            }
        }
        // Initialize call()
        for cl in fn.callDecls {
            let initVal = evaluateSimpleExpr(cl.initialExpr, env: env)
            ctx.registerCall(dataVar: cl.dataVar, statusVar: cl.statusVar, errorVar: cl.errorVar, loadingVar: cl.loadingVar, progressVar: cl.progressVar, initial: initVal)
            if let d = cl.dataVar { env[d] = initVal }
            if let s = cl.statusVar { env[s] = .string("idle") }
            if let e = cl.errorVar { env[e] = .null }
            if let l = cl.loadingVar { env[l] = .bool(false) }
            if let p = cl.progressVar { env[p] = .int(0) }
        }
        // Evaluate derived locals
        for d in fn.derivedDecls {
            env[d.name] = evaluateSimpleExpr(d.expr, env: env)
        }
        // Apply Page.title / Page.meta from body
        applyPageCalls(in: fn.bodySource, env: env)

        guard let root = fn.jsxRoot else { return "" }
        let stateNames = Set(fn.stateDecls.map(\.name) + fn.contextDecls.map(\.name) + fn.liveDecls.map(\.name))
        var derivedMap: [String: String] = [:]
        for d in fn.derivedDecls { derivedMap[d.name] = d.expr }

        var elCounter = 0
        var textCounter = 0
        var blockCounter = 0
        return try renderJsxNode(
            root,
            env: env,
            stateNames: stateNames,
            derivedMap: derivedMap,
            ctx: ctx,
            elCounter: &elCounter,
            textCounter: &textCounter,
            blockCounter: &blockCounter
        )
    }

    private static func renderJsxNode(
        _ el: JsxElement,
        env: [String: LynValue],
        stateNames: Set<String>,
        derivedMap: [String: String],
        ctx: ComponentContext,
        elCounter: inout Int,
        textCounter: inout Int,
        blockCounter: inout Int
    ) throws -> String {
        // SSR permission check (stripped from HTML)
        for attr in el.attributes where attr.name.lowercased() == "permission" {
            let key: String
            switch attr.kind {
            case .string(let s): key = s
            case .expr(let e): key = evaluateSimpleExpr(e, env: env).coercedString
            case .bool: key = ""
            }
            if !key.isEmpty && !Permissions.allowed(key) {
                return ""
            }
        }

        if el.isFragment {
            var out = ""
            for child in el.children {
                out += try renderJsxChild(child, env: env, stateNames: stateNames, derivedMap: derivedMap, ctx: ctx, elCounter: &elCounter, textCounter: &textCounter, blockCounter: &blockCounter)
            }
            return out
        }

        // Nested PascalCase component `<Child prop={...} />`
        if el.isComponent {
            var childProps: [String: LynValue] = [:]
            for attr in el.attributes {
                let lower = attr.name.lowercased()
                if lower == "key" || lower == "permission" { continue }
                switch attr.kind {
                case .bool: childProps[attr.name] = .bool(true)
                case .string(let s): childProps[attr.name] = .string(s)
                case .expr(let e): childProps[attr.name] = evaluateSimpleExpr(e, env: env)
                }
            }
            if !el.children.isEmpty {
                var childHtml = ""
                for child in el.children {
                    childHtml += try renderJsxChild(child, env: env, stateNames: stateNames, derivedMap: derivedMap, ctx: ctx, elCounter: &elCounter, textCounter: &textCounter, blockCounter: &blockCounter)
                }
                childProps["children"] = .string(childHtml)
            }
            if ComponentRegistry.get(el.tag) != nil {
                return try ComponentRegistry.render(el.tag, props: childProps)
            }
            return ""
        }

        // Determine if element needs `data-pe-e="N"`
        let hasEvent = el.attributes.contains { Html.isEventAttr($0.name) }
        let hasDynamicAttr = el.attributes.contains { attr in
            if Html.isEventAttr(attr.name) || attr.name.lowercased() == "key" || attr.name.lowercased() == "permission" { return false }
            if case .expr(let e) = attr.kind {
                return exprReferencesAny(e, names: stateNames, derivedMap: derivedMap)
            }
            return false
        }

        var attrs: [(String, LynAttrValue)] = []
        if hasEvent || hasDynamicAttr {
            attrs.append(("data-pe-e", .string(String(elCounter))))
            elCounter += 1
        }
        for attr in el.attributes {
            if Html.isEventAttr(attr.name) || attr.name.lowercased() == "key" || attr.name.lowercased() == "permission" { continue }
            switch attr.kind {
            case .bool:
                attrs.append((attr.name, .bool(true)))
            case .string(let s):
                attrs.append((attr.name, .string(s)))
            case .expr(let e):
                let v = evaluateSimpleExpr(e, env: env)
                attrs.append((attr.name, .value(v)))
            }
        }

        var renderedChildren: [LynNode] = []
        for child in el.children {
            let chunk = try renderJsxChild(child, env: env, stateNames: stateNames, derivedMap: derivedMap, ctx: ctx, elCounter: &elCounter, textCounter: &textCounter, blockCounter: &blockCounter)
            if !chunk.isEmpty { renderedChildren.append(.raw(chunk)) }
        }
        return LynNode.element(tag: el.tag, attrs: attrs, children: renderedChildren).renderHtml()
    }

    private static func renderJsxChild(
        _ child: JsxChild,
        env: [String: LynValue],
        stateNames: Set<String>,
        derivedMap: [String: String],
        ctx: ComponentContext,
        elCounter: inout Int,
        textCounter: inout Int,
        blockCounter: inout Int
    ) throws -> String {
        switch child {
        case .text(let s, _):
            return Html.escape(s)
        case .element(let el):
            return try renderJsxNode(el, env: env, stateNames: stateNames, derivedMap: derivedMap, ctx: ctx, elCounter: &elCounter, textCounter: &textCounter, blockCounter: &blockCounter)
        case .expr(let expr, _):
            let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
            // Special `children` prop (already rendered HTML from layout slot!)
            if trimmed == "children", let raw = env["children"]?.stringValue {
                return raw
            }
            let isReactive = exprReferencesAny(trimmed, names: stateNames, derivedMap: derivedMap)
            if trimmed.contains("<") && trimmed.contains(">") {
                let html = evaluateMarkupBranch(trimmed, env: env)
                if isReactive {
                    let bIdx = blockCounter
                    blockCounter += 1
                    return ctx.reactiveBlock(bIdx, html)
                }
                return html
            }
            let val = evaluateSimpleExpr(trimmed, env: env)
            if isReactive {
                let tIdx = textCounter
                textCounter += 1
                return ctx.reactiveText(tIdx, val)
            }
            return Html.escape(val.coercedString)
        }
    }

    private static func renderStaticTemplate(_ el: JsxElement) -> String {
        if el.isFragment {
            return el.children.map { c in
                switch c {
                case .text(let s, _): return Html.escape(s)
                case .element(let e): return renderStaticTemplate(e)
                case .expr: return ""
                }
            }.joined()
        }
        let attrs: [(String, LynAttrValue)] = el.attributes.compactMap { a in
            if Html.isEventAttr(a.name) || a.name.lowercased() == "permission" || a.name.lowercased() == "key" { return nil }
            if case .string(let s) = a.kind { return (a.name, .string(s)) }
            if case .bool = a.kind { return (a.name, .bool(true)) }
            return nil
        }
        let kids: [LynNode] = el.children.compactMap { c in
            switch c {
            case .text(let s, _): return .text(s)
            case .element(let e): return .raw(renderStaticTemplate(e))
            case .expr: return nil
            }
        }
        return LynNode.element(tag: el.tag, attrs: attrs, children: kids).renderHtml()
    }

    private static func applyPageCalls(in body: String, env: [String: LynValue]) {
        if let rx = try? NSRegularExpression(pattern: "Page\\.title\\s*\\(\\s*\"([^\"]+)\"\\s*\\)") {
            let ns = body as NSString
            for m in rx.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                Page.title(ns.substring(with: m.range(at: 1)))
            }
        }
        if let rx = try? NSRegularExpression(pattern: "Page\\.meta\\s*\\(\\s*\"([^\"]+)\"\\s*,\\s*\"([^\"]+)\"\\s*\\)") {
            let ns = body as NSString
            for m in rx.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                Page.meta(ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
            }
        }
        if let rx = try? NSRegularExpression(pattern: "Page\\.head\\s*\\(\\s*\"([^\"]+)\"\\s*\\)") {
            let ns = body as NSString
            for m in rx.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                Page.head(ns.substring(with: m.range(at: 1)))
            }
        }
    }

    private static func evaluateMarkupBranch(_ expr: String, env: [String: LynValue]) -> String {
        if let qIdx = findTopLevelChar("?", in: expr),
           let cIdx = findTopLevelChar(":", in: expr, after: expr.index(after: qIdx)) {
            let cond = evaluateSimpleExpr(String(expr[..<qIdx]), env: env).isTruthy
            let branch = String(cond ? expr[expr.index(after: qIdx)..<cIdx] : expr[expr.index(after: cIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if branch == "nil" || branch == "null" { return "" }
            if branch.hasPrefix("<"), let el = try? JsxParser.parseElement(branch) {
                return renderStaticTemplate(el)
            }
            return Html.escape(evaluateSimpleExpr(branch, env: env).coercedString)
        }
        if expr.hasPrefix("<"), let el = try? JsxParser.parseElement(expr) {
            return renderStaticTemplate(el)
        }
        return ""
    }

    /// Lightweight Swift expression evaluator for SSR default values, interpolations, arithmetic, and helpers.
    public static func evaluateSimpleExpr(_ raw: String, env: [String: LynValue]) -> LynValue {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s == "nil" || s == "null" { return .null }
        if s == "true" { return .bool(true) }
        if s == "false" { return .bool(false) }
        if let i = Int64(s) { return .int(i) }
        if let d = Double(s) { return .double(d) }
        if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 && !s.dropFirst().dropLast().contains("\"") {
            let inner = String(s.dropFirst().dropLast())
            return .string(interpolateSwiftRuntime(inner, env: env))
        }
        if s == "[]" { return .array([]) }
        if s == "[:]" || s == "{}" { return .object([:]) }
        if s == "Page.path()" { return .string(Page.path()) }
        if let direct = env[s] { return direct }

        // Ternary `cond ? a : b`
        if let qIdx = findTopLevelChar("?", in: s),
           let cIdx = findTopLevelChar(":", in: s, after: s.index(after: qIdx)) {
            let cond = evaluateSimpleExpr(String(s[..<qIdx]), env: env).isTruthy
            let chosen = cond ? String(s[s.index(after: qIdx)..<cIdx]) : String(s[s.index(after: cIdx)...])
            return evaluateSimpleExpr(chosen, env: env)
        }

        // Comparisons `==`, `!=`, `>`, `>=`, `<`, `<=`
        for op in ["==", "!=", ">=", "<=", ">", "<"] {
            if let r = findTopLevelOp(op, in: s) {
                let lhs = evaluateSimpleExpr(String(s[..<r.lowerBound]), env: env)
                let rhs = evaluateSimpleExpr(String(s[r.upperBound...]), env: env)
                switch op {
                case "==": return .bool(lhs == rhs || lhs.coercedString == rhs.coercedString)
                case "!=": return .bool(lhs != rhs && lhs.coercedString != rhs.coercedString)
                case ">": return .bool((lhs.doubleValue ?? 0) > (rhs.doubleValue ?? 0))
                case ">=": return .bool((lhs.doubleValue ?? 0) >= (rhs.doubleValue ?? 0))
                case "<": return .bool((lhs.doubleValue ?? 0) < (rhs.doubleValue ?? 0))
                case "<=": return .bool((lhs.doubleValue ?? 0) <= (rhs.doubleValue ?? 0))
                default: break
                }
            }
        }

        // Arithmetic `*`, `+`, `-`
        if let r = findTopLevelOp("*", in: s) {
            let a = evaluateSimpleExpr(String(s[..<r.lowerBound]), env: env).doubleValue ?? 0
            let b = evaluateSimpleExpr(String(s[r.upperBound...]), env: env).doubleValue ?? 0
            return a.rounded() == a && b.rounded() == b ? .int(Int64(a * b)) : .double(a * b)
        }
        if let r = findTopLevelOp("+", in: s) {
            let lhs = evaluateSimpleExpr(String(s[..<r.lowerBound]), env: env)
            let rhs = evaluateSimpleExpr(String(s[r.upperBound...]), env: env)
            if case .string = lhs { return .string(lhs.coercedString + rhs.coercedString) }
            let a = lhs.doubleValue ?? 0
            let b = rhs.doubleValue ?? 0
            return a.rounded() == a && b.rounded() == b ? .int(Int64(a + b)) : .double(a + b)
        }

        // formatNumber(x, 2)
        if s.hasPrefix("formatNumber(") && s.hasSuffix(")") {
            let args = splitTopLevelCommas(String(s.dropFirst(13).dropLast()))
            let num = evaluateSimpleExpr(args.first ?? "0", env: env).doubleValue ?? 0
            let dec = args.count > 1 ? (evaluateSimpleExpr(args[1], env: env).intValue ?? 0) : 0
            return .string(String(format: "%.\(max(0, dec))f", num))
        }
        // Double(x) / Int(x) / String(x)
        if s.hasPrefix("Double(") && s.hasSuffix(")") {
            let v = evaluateSimpleExpr(String(s.dropFirst(7).dropLast()), env: env)
            return .double(v.doubleValue ?? 0)
        }
        if s.hasPrefix("Int(") && s.hasSuffix(")") {
            let v = evaluateSimpleExpr(String(s.dropFirst(4).dropLast()), env: env)
            return .int(v.int64Value ?? 0)
        }
        if s.hasPrefix("isAllowed(") || s.hasPrefix("is_allowed(") {
            if let key = extractFirstQuotedString(s) {
                return .bool(Permissions.allowed(key))
            }
        }
        if s.hasPrefix("zIndex(") || s.hasPrefix("z_index(") {
            let layer = extractFirstQuotedString(s) ?? "base"
            return .int(Int64(ZIndex.layer(layer)))
        }
        // Call registered zero-arg server function for initial SSR data
        if let fnName = extractDirectCallName(s), let entry = ServerRegistry.get(fnName) {
            if let res = try? entry.handler([], [:]) { return res }
        }
        return evaluateLiteral(s) ?? .null
    }

    private static func interpolateSwiftRuntime(_ str: String, env: [String: LynValue]) -> String {
        guard str.contains("\\(") else { return str }
        var out = ""
        var i = str.startIndex
        while i < str.endIndex {
            if str[i] == "\\", str.index(after: i) < str.endIndex, str[str.index(after: i)] == "(" {
                let exprStart = str.index(i, offsetBy: 2)
                var j = exprStart
                var depth = 1
                while j < str.endIndex && depth > 0 {
                    if str[j] == "(" { depth += 1 }
                    else if str[j] == ")" { depth -= 1; if depth == 0 { break } }
                    j = str.index(after: j)
                }
                let inner = String(str[exprStart..<j])
                out += evaluateSimpleExpr(inner, env: env).coercedString
                i = j < str.endIndex ? str.index(after: j) : str.endIndex
            } else {
                out.append(str[i])
                i = str.index(after: i)
            }
        }
        return out
    }

    // MARK: - Helper Utilities

    private static func evaluateLiteral(_ raw: String) -> LynValue? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s == "nil" || s == "null" { return .null }
        if s == "true" { return .bool(true) }
        if s == "false" { return .bool(false) }
        if let i = Int64(s) { return .int(i) }
        if let d = Double(s) { return .double(d) }
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")), s.count >= 2 {
            return .string(String(s.dropFirst().dropLast()))
        }
        if s == "[]" { return .array([]) }
        if s == "[:]" || s == "{}" { return .object([:]) }
        return nil
    }

    private static func matchHookCall(_ line: String, hook: String) -> (varName: String, argsRaw: String)? {
        let pat = "^(?:var|let)\\s+([A-Za-z_][A-Za-z0-9_]*)(?:\\s*:\\s*[^=]+)?\\s*=\\s*(?:lyn\\.)?\(hook)\\s*\\((.*)\\)\\s*;?$"
        guard let rx = try? NSRegularExpression(pattern: pat),
              let m = rx.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        else { return nil }
        let ns = line as NSString
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    private static func matchCallHook(_ line: String) -> CallBindingSpec? {
        let pat = "^(?:var|let)\\s*\\(([^)]+)\\)\\s*=\\s*(?:lyn\\.)?call\\s*\\((.*)\\)\\s*;?$"
        guard let rx = try? NSRegularExpression(pattern: pat),
              let m = rx.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        else { return nil }
        let ns = line as NSString
        let vars = ns.substring(with: m.range(at: 1)).split(separator: ",").map {
            let s = $0.trimmingCharacters(in: .whitespaces)
            return s == "_" ? nil : s
        }
        let args = splitTopLevelCommas(ns.substring(with: m.range(at: 2)))
        guard let target = args.first?.trimmingCharacters(in: .whitespaces), !target.isEmpty else { return nil }
        let method = extractNamedStringParam("method", in: line)?.uppercased() ?? "GET"
        let explicitLazy = line.contains("lazy: true") ? true : (line.contains("lazy: false") ? false : nil)
        let lazy = explicitLazy ?? (method != "GET" && method != "HEAD")
        let initialExpr = extractNamedExprParam("initial", in: line) ?? "nil"
        return CallBindingSpec(
            dataVar: vars.count > 0 ? vars[0] : nil,
            statusVar: vars.count > 1 ? vars[1] : nil,
            errorVar: vars.count > 2 ? vars[2] : nil,
            loadingVar: vars.count > 3 ? vars[3] : nil,
            runVar: vars.count > 4 ? vars[4] : nil,
            progressVar: vars.count > 5 ? vars[5] : nil,
            targetExpr: target,
            method: method,
            lazy: lazy,
            initialExpr: initialExpr
        )
    }

    private static func matchLocalHandlerFunc(_ line: String) -> (name: String, params: [String], body: String)? {
        let pat = "^func\\s+([a-z_][A-Za-z0-9_]*)\\s*\\(([^)]*)\\)\\s*\\{(.*)\\}\\s*$"
        guard let rx = try? NSRegularExpression(pattern: pat),
              let m = rx.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        else { return nil }
        let ns = line as NSString
        let params = ns.substring(with: m.range(at: 2)).split(separator: ",").compactMap {
            $0.split(separator: ":").first.map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        return (ns.substring(with: m.range(at: 1)), params, "{\(ns.substring(with: m.range(at: 3)))}")
    }

    private static func matchPageEffect(_ line: String) -> (kind: String, expr: String)? {
        for kind in ["title", "head", "redirect"] {
            let prefix = "Page.\(kind)("
            if line.hasPrefix(prefix) && line.hasSuffix(")") {
                return (kind, String(line.dropFirst(prefix.count).dropLast()))
            }
        }
        return nil
    }

    private static func matchSimpleAssign(_ line: String) -> (name: String, expr: String)? {
        let pat = "^(?:let|var)\\s+([A-Za-z_][A-Za-z0-9_]*)(?:\\s*:\\s*[^=]+)?\\s*=\\s*(.+)$"
        guard let rx = try? NSRegularExpression(pattern: pat),
              let m = rx.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        else { return nil }
        let ns = line as NSString
        let name = ns.substring(with: m.range(at: 1))
        let expr = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: " ;"))
        if expr.hasPrefix("state(") || expr.hasPrefix("context(") || expr.hasPrefix("live(") || expr.hasPrefix("call(") {
            return nil
        }
        return (name, expr)
    }

    private static func isValidContextKey(_ key: String) -> Bool {
        guard let first = key.first, first.isLetter || first == "_" else { return false }
        return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }
    }

    private static func extractDirectCallName(_ expr: String) -> String? {
        let pat = "^([a-z_][A-Za-z0-9_]*)\\s*\\("
        guard let rx = try? NSRegularExpression(pattern: pat),
              let m = rx.firstMatch(in: expr, range: NSRange(location: 0, length: (expr as NSString).length))
        else { return nil }
        return (expr as NSString).substring(with: m.range(at: 1))
    }

    private static func exprReferencesAny(_ expr: String, names: Set<String>, derivedMap: [String: String]) -> Bool {
        var expanded = expr
        for _ in 0..<4 {
            for (k, v) in derivedMap where containsIdentifier(expanded, k) {
                expanded += " " + v
            }
        }
        for n in names {
            if containsIdentifier(expanded, n) { return true }
        }
        return false
    }

    private static func containsIdentifier(_ text: String, _ ident: String) -> Bool {
        guard let rx = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])\(NSRegularExpression.escapedPattern(for: ident))(?![A-Za-z0-9_])") else {
            return false
        }
        return rx.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func replaceIdentifier(in text: String, ident: String, with replacement: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_.\"$])\(NSRegularExpression.escapedPattern(for: ident))(?![A-Za-z0-9_])") else {
            return text
        }
        // Avoid replacing inside quoted strings
        var out = ""
        let chars = Array(text)
        var i = 0
        var chunkStart = 0

        func flushChunk(_ end: Int) {
            if end > chunkStart {
                let seg = String(chars[chunkStart..<end])
                let ns = seg as NSString
                out += rx.stringByReplacingMatches(in: seg, range: NSRange(location: 0, length: ns.length), withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
            }
        }

        while i < chars.count {
            if chars[i] == "\"" || chars[i] == "'" {
                flushChunk(i)
                let quote = chars[i]
                let strStart = i
                i += 1
                while i < chars.count && chars[i] != quote {
                    if chars[i] == "\\" { i += 2 } else { i += 1 }
                }
                if i < chars.count { i += 1 }
                out += String(chars[strStart..<i])
                chunkStart = i
            } else {
                i += 1
            }
        }
        flushChunk(chars.count)
        return out
    }

    private static func replaceFunctionCall(in text: String, fnName: String, replacement: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])\(NSRegularExpression.escapedPattern(for: fnName))\\s*\\(") else {
            return text
        }
        let ns = text as NSString
        return rx.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }

    private static func convertSwiftInterpolation(_ expr: String) -> String {
        guard expr.contains("\\(") else { return expr }
        var out = ""
        let chars = Array(expr)
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" {
                var j = i + 1
                var hasInterp = false
                var strOut = ""
                while j < chars.count && chars[j] != "\"" {
                    if chars[j] == "\\" && j + 1 < chars.count && chars[j + 1] == "(" {
                        hasInterp = true
                        j += 2
                        var depth = 1
                        var inner = ""
                        while j < chars.count && depth > 0 {
                            if chars[j] == "(" { depth += 1; inner.append(chars[j]) }
                            else if chars[j] == ")" { depth -= 1; if depth > 0 { inner.append(chars[j]) } }
                            else { inner.append(chars[j]) }
                            j += 1
                        }
                        strOut += "${\(inner)}"
                    } else {
                        if chars[j] == "`" { strOut += "\\`" } else { strOut.append(chars[j]) }
                        j += 1
                    }
                }
                if j < chars.count { j += 1 }
                if hasInterp {
                    out += "`\(strOut)`"
                } else {
                    out += String(chars[i..<j])
                }
                i = j
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    private static func findMatchingBrace(in bytes: [UInt8], openIndex: Int) -> Int? {
        var depth = 0
        var i = openIndex
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x22 {
                i += 1
                while i < bytes.count && bytes[i] != 0x22 {
                    if bytes[i] == 0x5C { i += 2 } else { i += 1 }
                }
                i += 1
                continue
            }
            if b == 0x2F && i + 1 < bytes.count && bytes[i + 1] == 0x2F {
                while i < bytes.count && bytes[i] != 0x0A { i += 1 }
                continue
            }
            if b == 0x7B { depth += 1 }
            else if b == 0x7D {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    private static func findMatchingParen(in text: String, openIndex: Int) -> Int? {
        let chars = Array(text.utf16)
        var depth = 0
        var i = openIndex
        while i < chars.count {
            let c = chars[i]
            if c == 0x22 || c == 0x27 {
                let q = c
                i += 1
                while i < chars.count && chars[i] != q {
                    if chars[i] == 0x5C { i += 2 } else { i += 1 }
                }
                i += 1
                continue
            }
            if c == 0x28 { depth += 1 }
            else if c == 0x29 {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    private static func findTopLevelChar(_ target: Character, in s: String, after start: String.Index? = nil) -> String.Index? {
        var depth = 0
        var inStr: Character?
        var idx = start ?? s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            if let q = inStr {
                if ch == "\\" { idx = s.index(after: idx) }
                else if ch == q { inStr = nil }
            } else {
                if ch == "\"" || ch == "'" { inStr = ch }
                else if ch == "(" || ch == "[" || ch == "{" { depth += 1 }
                else if ch == ")" || ch == "]" || ch == "}" { depth = max(0, depth - 1) }
                else if ch == target && depth == 0 { return idx }
            }
            if idx < s.endIndex { idx = s.index(after: idx) }
        }
        return nil
    }

    private static func findTopLevelOp(_ op: String, in s: String) -> Range<String.Index>? {
        var depth = 0
        var inStr: Character?
        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            if let q = inStr {
                if ch == "\\" { idx = s.index(after: idx) }
                else if ch == q { inStr = nil }
            } else {
                if ch == "\"" || ch == "'" { inStr = ch }
                else if ch == "(" || ch == "[" || ch == "{" { depth += 1 }
                else if ch == ")" || ch == "]" || ch == "}" { depth = max(0, depth - 1) }
                else if depth == 0 && s[idx...].hasPrefix(op) {
                    let end = s.index(idx, offsetBy: op.count)
                    return idx..<end
                }
            }
            if idx < s.endIndex { idx = s.index(after: idx) }
        }
        return nil
    }

    private static func splitTopLevelCommas(_ s: String) -> [String] {
        var parts: [String] = []
        var depth = 0
        var inStr: Character?
        var current = ""
        for ch in s {
            if let q = inStr {
                current.append(ch)
                if ch == q { inStr = nil }
                continue
            }
            if ch == "\"" || ch == "'" { inStr = ch; current.append(ch) }
            else if ch == "(" || ch == "[" || ch == "{" { depth += 1; current.append(ch) }
            else if ch == ")" || ch == "]" || ch == "}" { depth = max(0, depth - 1); current.append(ch) }
            else if ch == "," && depth == 0 { parts.append(current); current = "" }
            else { current.append(ch) }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(current)
        }
        return parts
    }

    private static func extractFirstQuotedString(_ s: String) -> String? {
        extractAllQuotedStrings(s).first
    }

    private static func extractAllQuotedStrings(_ s: String) -> [String] {
        guard let rx = try? NSRegularExpression(pattern: "\"([^\"]*)\"") else { return [] }
        let ns = s as NSString
        return rx.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    private static func extractNamedStringParam(_ name: String, in s: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: "\\b\(name)\\s*[:=]\\s*\"([^\"]*)\"") else { return nil }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func extractDotEnumParam(_ name: String, in s: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: "\\b\(name)\\s*[:=]\\s*\\.?([A-Za-z_][A-Za-z0-9_]*)") else { return nil }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func extractNamedIntParam(_ name: String, in s: String) -> Int? {
        guard let rx = try? NSRegularExpression(pattern: "\\b\(name)\\s*[:=]\\s*(\\d+)") else { return nil }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Int(ns.substring(with: m.range(at: 1)))
    }

    private static func extractNamedExprParam(_ name: String, in s: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: "\\b\(name)\\s*:\\s*([^,)]+)") else { return nil }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
    }

    private static func extractNamedStringArray(_ name: String, in s: String) -> [String] {
        guard let rx = try? NSRegularExpression(pattern: "\\b\(name)\\s*[:=]\\s*\\[([^\\]]*)\\]") else { return [] }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return [] }
        return extractAllQuotedStrings(ns.substring(with: m.range(at: 1)))
    }
}
