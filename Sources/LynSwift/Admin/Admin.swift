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
    /// Limits of a number's input, and the lines of a textarea's
    public let min: LynValue?
    public let max: LynValue?
    public let step: LynValue?
    public let rows: Int?

    public init(
        name: String,
        label: String? = nil,
        input: String? = nil,
        options: [String] = [],
        placeholder: String? = nil,
        help: String? = nil,
        defaultValue: LynValue? = nil,
        required: Bool? = nil,
        min: LynValue? = nil,
        max: LynValue? = nil,
        step: LynValue? = nil,
        rows: Int? = nil
    ) {
        self.min = min
        self.max = max
        self.step = step
        self.rows = rows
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
    /// Whether a request to a function's own URL is refused: it is the console's, and this isn't somebody who may use the console.
    static func refuses(_ fn: String, _ attributes: HandlerAttributes, _ request: Request) -> Bool {
        isPrivate(fn, attributes) && AdminPanel.serving.current?.admits(request) != true
    }

    public static func allItems() -> [RegisteredAdminItem] { state.withLock { Array($0.items.values) } }
}
