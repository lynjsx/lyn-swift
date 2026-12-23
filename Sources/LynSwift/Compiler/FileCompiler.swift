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

public struct CompiledFunction: @unchecked Sendable { // (its parts don't change once it is made)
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
    /// What the compiler knows about a component, for rendering it without compiled code (see Interpreter)
    let component: ComponentCompiler?
    let decl: FuncDecl
    let directives: Directives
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

public struct CompiledFile: @unchecked Sendable {
    /// The server functions this file's browser code calls
    public var calledServerFunctions: [String] { Array(Set(components.flatMap(\.calledServerFunctions))).sorted() }
    let source: Src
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
        components: [CompiledFunction]
    ) -> String {
        // Only components are the browser's: server functions, constants and types stay out of its developer tools
        let source = originalSource.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = source.components(separatedBy: "\n")
        var shown = Set<Int>()
        for f in components {
            let first = f.sourceLine
            shown.formUnion(first...(first + f.bodySource.components(separatedBy: "\n").count))
        }
        for i in lines.indices where !shown.contains(i + 1) { lines[i] = "" }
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

    /// Compiles a `.lyns` file into the Swift the server runs, the browser's JavaScript and what the app has to know
    /// about its pages, functions and permissions.
    public static func compile(source: String, filePath: String = "<input>.lyns", moduleName: String = "App") throws -> CompiledFile {
        try compile(source: source, filePath: filePath, moduleName: moduleName, symbols: Symbols())
    }

    /// symbols: what the project's other files declare.
    static func compile(source: String, filePath: String, moduleName: String, symbols outer: Symbols) throws -> CompiledFile {
        try DeepWork.run { try compiled(source, filePath, moduleName, outer) }
    }

    private static func compiled(_ source: String, _ filePath: String, _ moduleName: String, _ outer: Symbols) throws -> CompiledFile {
        let src = Src(source, file: filePath)
        let scan = try FileScan(src)
        var symbols = Symbols()
        symbols.complete = outer.complete
        symbols.add(scan) // this file's own come first
        for (n, f) in outer.functions where symbols.functions[n] == nil { symbols.functions[n] = f }
        for (n, t) in outer.types where symbols.types[n] == nil { symbols.types[n] = t }
        for (n, t) in outer.globals where symbols.globals[n] == nil { symbols.globals[n] = t }
        symbols.swiftFunctions = outer.swiftFunctions

        var functions: [CompiledFunction] = []
        var parts: [SwiftEmitter.Part] = []
        var seen: Set<String> = []
        for f in scan.functions {
            if swiftReserved.contains(f.name) { throw src.error("Cannot name a Lyn function or component after Swift reserved keyword '\(f.name)'", f.start) }
            let directives = try Directives(f)
            var component: ComponentCompiler?
            if f.isComponent {
                guard seen.insert(f.name).inserted else { throw src.error("There are two components \(f.name) in this file", f.start) }
                if f.returns != .node { throw src.error("\(f.name) starts with a capital, so it is a component, and a component returns LynNode (and `nil` for nothing)", f.start) }
                try noAsync(f)
                let c = ComponentCompiler(f, symbols: symbols)
                try c.compile()
                component = c
            } else if !f.directives.isEmpty && f.isPrivate {
                throw src.error("\(f.name)() is private, so the app can't reach it: leave `private` out", f.start)
            } else if directives.route != nil || directives.admin != nil, f.isGeneric {
                throw src.error("\(f.name)() is generic, so the app can't call it", f.start)
            }
            functions.append(compiled(f, component, directives))
            parts.append(.init(fn: f, component: component))
        }
        var swift = try SwiftEmitter(src, symbols).file(parts)
        swift += registration(filePath, functions, exposed: [])

        let components = functions.filter(\.isComponent)
        let servers = functions.filter { !$0.isComponent }
        let js = components.map(\.minifiedJs).filter { !$0.isEmpty }.joined(separator: "\n")
        let map = SourceMapGenerator.generate(sourceFile: filePath, originalSource: source, generatedJs: js, components: components)
        let debug = js.isEmpty ? "" : js + SourceMapGenerator.inlineComment(sourceFile: filePath, sourceMapJson: map)
        return CompiledFile(
            source: src, filePath: filePath, moduleName: moduleName, swiftCode: swift, jsCode: js, debugJsCode: debug, sourceMapJson: map,
            functions: functions, components: components, serverFunctions: servers,
            discoveredPermissions: functions.flatMap { f in f.discoveredPermissions.map { ($0.key, $0.kind, filePath, $0.line) } },
            sourceHash: LynCrypto.sha256Hex(source)
        )
    }

    /// What a file declares, without compiling its code: its functions with their routes and attributes, for tools
    /// (Studio's component graph) that still want the routes of a file that doesn't compile.
    static func outline(_ scan: FileScan, filePath: String, moduleName: String) -> CompiledFile {
        let functions = scan.functions.compactMap { f in (try? Directives(f)).map { compiled(f, nil, $0) } }
        return CompiledFile(
            source: scan.src, filePath: filePath, moduleName: moduleName, swiftCode: "", jsCode: "", debugJsCode: "", sourceMapJson: "",
            functions: functions, components: functions.filter(\.isComponent), serverFunctions: functions.filter { !$0.isComponent },
            discoveredPermissions: [], sourceHash: ""
        )
    }

    private static func noAsync(_ f: FuncDecl) throws {
        func look(_ r: Range<Int>) throws {
            for t in try Lexer.tokens(f.src, r) {
                if t.kind == .ident && t.text == "async" || t.kind == .ident && t.text == "await" {
                    throw f.src.error("'\(t.text)' is forbidden in .lyns components and event handlers; server RPCs await automatically", t.range.lowerBound)
                }
                if let j = t.jsx { try inside(j) }
            }
        }
        func inside(_ j: JsxElement) throws {
            for a in j.attributes { if case .expr(let code) = a.kind { try look(a.valueOffset..<(a.valueOffset + Array(code).count)) } }
            for k in j.children {
                switch k {
                case .element(let x): try inside(x)
                case .expr(let code, let o): try look((o + 1)..<(o + 1 + Array(code).count))
                case .text: break
                }
            }
        }
        try look(f.body)
    }

    private static func compiled(_ f: FuncDecl, _ c: ComponentCompiler?, _ d: Directives) -> CompiledFunction {
        var states: [(name: String, initialExpr: String)] = []
        var contexts: [(name: String, key: String, defaultExpr: String)] = []
        var lives: [(name: String, channelExpr: String?, initExpr: String, rpcName: String?)] = []
        for s in c?.states ?? [] {
            let initial = s.initial.map { f.src[$0.r] } ?? "nil"
            switch s.kind {
            case .state: states.append((s.name, initial))
            case .context(let key): contexts.append((s.name, key, initial))
            case .live: lives.append((s.name, nil, initial, nil))
            case .call: break
            }
        }
        return CompiledFunction(
            name: f.name, isComponent: f.isComponent, params: f.rpcParams, returnType: f.returnText, route: d.route, attributes: d.attributes,
            adminSpec: d.admin, isInteractive: c?.isInteractive ?? false, hasLive: !lives.isEmpty, stateDecls: states, contextDecls: contexts,
            liveDecls: lives, callDecls: c?.calls ?? [], derivedDecls: [], calledServerFunctions: (c?.called ?? []).sorted(),
            discoveredPermissions: permissions(f, d), minifiedJs: c?.registerCode() ?? "", debugJs: c?.registerCode() ?? "",
            sourceLine: f.line, bodySource: f.src[f.body], component: c, decl: f, directives: d
        )
    }

    /// The permission keys a function names, for the admin console's list.
    private static func permissions(_ f: FuncDecl, _ d: Directives) -> [(key: String, kind: String, line: Int)] {
        var out: [(key: String, kind: String, line: Int)] = d.attributes.permissions.map { ($0.key, f.isComponent ? "component_attr" : "function_attr", f.line) }
        func look(_ r: Range<Int>, _ kind: String) {
            guard let toks = try? Lexer.tokens(f.src, r) else { return }
            for (i, t) in toks.enumerated() {
                if t.kind == .ident, t.text == "isAllowed" || t.text == "is_allowed" || (t.text == "allowed" && i > 1 && toks[i - 2].text == "Permissions"),
                   i + 2 < toks.count, toks[i + 1].text == "(", toks[i + 2].kind == .string, case .string(let key)? = FileScan.literal(f.src[toks[i + 2].range]) {
                    out.append((key, kind, f.src.line(t.range.lowerBound)))
                }
                if let j = t.jsx { inside(j) }
            }
        }
        func inside(_ j: JsxElement) {
            for a in j.attributes {
                if a.name == "permission", case .string(let key) = a.kind, !key.isEmpty { out.append((key, j.isComponent ? "jsx_component" : "jsx_tag", f.src.line(a.offset))) }
                if case .expr(let code) = a.kind { look(a.valueOffset..<(a.valueOffset + Array(code).count), "jsx_flow") }
            }
            for k in j.children {
                switch k {
                case .element(let x): inside(x)
                case .expr(let code, let o): look((o + 1)..<(o + 1 + Array(code).count), "jsx_flow")
                case .text: break
                }
            }
        }
        look(f.body, "component_body")
        return out
    }

    /// The function that registers what a file has. exposed: the functions the project's browser code calls.
    static func registration(_ path: String, _ functions: [CompiledFunction], exposed: Set<String>, debugJs: (CompiledFunction) -> String? = { _ in nil }) -> String {
        var out = "\nfunc \(registerName(path))(_ routes: RouteTable) {\n"
        for f in functions {
            if let c = f.component {
                out += Registration.component(f.decl, c, f.directives, js: f.minifiedJs, debugJs: debugJs(f))
                continue
            }
            if let r = f.route { out += Registration.endpoint(f.decl, r, f.directives) }
            let isAdmin = f.adminSpec != nil || f.name.hasPrefix("admin_")
            if (exposed.contains(f.name) || isAdmin || f.attributes.service != nil), !f.decl.isGeneric, !f.decl.isPrivate || exposed.contains(f.name) {
                out += Registration.function(f.decl, f.directives, exposed: exposed.contains(f.name))
            }
            if let a = f.adminSpec { out += Registration.admin(f.decl, a, f.directives) }
        }
        return out + "}\n"
    }

    static func registerName(_ path: String) -> String {
        "__lynRegister_" + String(LynCrypto.sha256Hex(path).prefix(10))
    }
}

extension ComponentCompiler {
    /// The component as the browser's runtime takes it, or nothing when it has no part in the browser.
    func registerCode() -> String {
        guard isInteractive else { return "" }
        var parts: [String] = []
        if !events.isEmpty { parts.append("events:[\(events.map { "{el:\($0.el),event:\(js($0.event)),fn:\($0.js)}" }.joined(separator: ","))]") }
        if !textJs.isEmpty { parts.append("texts:{\(textJs.map { "\($0.0):(s,p)=>(\($0.1))" }.joined(separator: ","))}") }
        if !attrJs.isEmpty { parts.append("attrs:[\(attrJs.map { "{el:\($0.el),attr:\(js($0.name)),fn:(s,p)=>(\($0.js))}" }.joined(separator: ","))]") }
        if !blockJs.isEmpty { parts.append("blocks:{\(blockJs.map { "\($0.0):(s,p)=>(\($0.1))" }.joined(separator: ","))}") }
        let contexts = states.compactMap { s -> String? in if case .context(let k) = s.kind { return "\(js(s.name)):\(js(k))" } else { return nil } }
        if !contexts.isEmpty { parts.append("context:{\(contexts.joined(separator: ","))}") }
        if states.contains(where: { if case .live = $0.kind { return $0.need != Bdd.no } else { return false } }) { parts.append("live:true") }
        if !pageJs.isEmpty { parts.append("page:[\(pageJs.map { "{kind:\(js($0.kind)),fn:(s,p)=>(\($0.js))}" }.joined(separator: ","))]") }
        if !callJs.isEmpty { parts.append("calls:[\(callJs.joined(separator: ","))]") }
        if usesPath { parts.append("nav:true") }
        let register = "window.__lyn.register(\(js(fn.name)),{\(parts.joined(separator: ","))});"
        let consts = clientComponents.sorted { $0.key < $1.key }.map { "C_\($0.key)=\($0.value)" } + definitions.map { "\($0.name)=\($0.code)" }
        // (in lyn.guard: an error in this component's code doesn't keep the ones after it from working)
        return "window.__lyn&&window.__lyn.guard(\(js(fn.name)),()=>{\(consts.isEmpty ? "" : "const \(consts.joined(separator: ","));")\(register)});"
    }
}
