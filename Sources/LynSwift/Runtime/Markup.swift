import Foundation

/// What `{...}` can show in markup.
public protocol LynRenderable {
    var lynNode: LynNode { get }
}

extension LynNode: LynRenderable { public var lynNode: LynNode { self } }
extension String: LynRenderable { public var lynNode: LynNode { .text(self) } }
extension Substring: LynRenderable { public var lynNode: LynNode { .text(String(self)) } }
extension Character: LynRenderable { public var lynNode: LynNode { .text(String(self)) } }
extension Int: LynRenderable { public var lynNode: LynNode { .text("\(self)") } }
extension Int64: LynRenderable { public var lynNode: LynNode { .text("\(self)") } }
extension Int32: LynRenderable { public var lynNode: LynNode { .text("\(self)") } }
extension UInt: LynRenderable { public var lynNode: LynNode { .text("\(self)") } }
extension Double: LynRenderable { public var lynNode: LynNode { .text("\(self)") } }
extension Float: LynRenderable { public var lynNode: LynNode { .text("\(self)") } }
extension Bool: LynRenderable { public var lynNode: LynNode { .text("\(self)") } }
extension LynValue: LynRenderable { public var lynNode: LynNode { .text(coercedString) } }
extension RawHtml: LynRenderable { public var lynNode: LynNode { .raw(html) } }
extension Optional: LynRenderable where Wrapped: LynRenderable { public var lynNode: LynNode { self?.lynNode ?? .empty } }
extension Array: LynRenderable where Element: LynRenderable { public var lynNode: LynNode { .fragment(map(\.lynNode)) } }

/// `return nil`, and text given where markup goes (`<Card>some text</Card>`).
extension LynNode: ExpressibleByNilLiteral, ExpressibleByStringLiteral {
    public init(nilLiteral: ()) { self = .empty }
    public init(stringLiteral value: String) { self = value.isEmpty ? .empty : .text(value) }
}

/// What `name={...}` can take.
public protocol LynAttributeConvertible {
    var lynAttribute: LynAttrValue { get }
}

extension String: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .string(self) } }
extension Substring: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .string(String(self)) } }
extension Int: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .string("\(self)") } }
extension Int64: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .string("\(self)") } }
extension Double: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .string("\(self)") } }
extension Bool: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .value(.bool(self)) } }
extension LynValue: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .value(self) } }
extension RawHtml: LynAttributeConvertible { public var lynAttribute: LynAttrValue { .string(html) } }
extension Optional: LynAttributeConvertible where Wrapped: LynAttributeConvertible { public var lynAttribute: LynAttrValue { self?.lynAttribute ?? .value(.null) } }
extension Array: LynAttributeConvertible where Element == String { public var lynAttribute: LynAttrValue { .string(joined(separator: " ")) } }
extension Dictionary: LynAttributeConvertible where Key == String, Value == String {
    public var lynAttribute: LynAttrValue { .value(.object(sorted { $0.key < $1.key }.map { ($0.key, LynValue.string($0.value)) })) }
}

/// Builds an element's tree. The compiler turns markup into calls of this, one statement each, so swiftc checks each
/// `{...}` on its own, at its line.
public struct LynMarkup {
    private var stack: [(tag: String, attrs: [(String, LynAttrValue)], kids: [LynNode])] = [("", [], [])]
    private let context: ComponentContext?

    public init(_ context: ComponentContext? = nil) { self.context = context }

    public mutating func open(_ tag: String, element: Int? = nil) {
        stack.append((tag, element.flatMap { i in context?.isPlain == false ? [("data-pe-e", .string("\(i)"))] : nil } ?? [], []))
    }
    public mutating func flag(_ name: String) { stack[stack.count - 1].attrs.append((name, .bool(true))) }
    public mutating func text(_ name: String, _ value: String) { stack[stack.count - 1].attrs.append((name, .string(value))) }
    public mutating func attribute<T: LynAttributeConvertible>(_ name: String, _ value: T) { stack[stack.count - 1].attrs.append((name, value.lynAttribute)) }
    public mutating func text(_ value: String) { stack[stack.count - 1].kids.append(.text(value)) }
    public mutating func child<T: LynRenderable>(_ value: T) { stack[stack.count - 1].kids.append(value.lynNode) }
    public mutating func close() {
        let e = stack.removeLast()
        stack[stack.count - 1].kids.append(e.tag.isEmpty ? .fragment(e.kids) : .element(tag: e.tag, attrs: e.attrs, children: e.kids))
    }
    /// A component's tag, which makes markup of its own.
    public mutating func component(_ name: String, plain: Bool = false, _ body: (ComponentContext) throws -> LynNode) throws {
        stack[stack.count - 1].kids.append(.raw(try ComponentRegistry.render(name, plain: plain || context?.isPlain == true, body: body)))
    }
    /// The children written between a component's tags.
    public static func children(_ context: ComponentContext? = nil, _ body: (inout LynMarkup) throws -> Void) rethrows -> LynNode {
        var m = LynMarkup(context)
        try body(&m)
        return m.node
    }
    public var node: LynNode {
        let kids = stack[0].kids
        return kids.count == 1 ? kids[0] : .fragment(kids)
    }
}

/// Which of a component's values go to the browser, and when: each with the answers it needs, and with those that need
/// all of its fields. An answer is the id of a
/// condition the server decided, or -id - 1 when it has to be no.
public struct LynPlan: Sendable {
    public let interactive: Bool
    /// Whether it has live values, or a component in its markup does
    public let live: Bool
    public let values: [(key: String, id: Int, when: [[Int]], whole: [[Int]])]
    public let states: [(name: String, when: [[Int]], whole: [[Int]])]
    /// The fields of the values that browser code reads: the keys that lead to one, from any value, and whether all that is
    /// there is used. The others stay on the server.
    public let fields: [(path: [String], whole: Bool, when: [[Int]])]
    public init(
        interactive: Bool, live: Bool = false, values: [(key: String, id: Int, when: [[Int]], whole: [[Int]])] = [], states: [(name: String, when: [[Int]], whole: [[Int]])] = [],
        fields: [(path: [String], whole: Bool, when: [[Int]])] = []
    ) {
        self.fields = fields
        self.live = live
        self.interactive = interactive
        self.values = values
        self.states = states
    }
}

/// The fields a page reads, as a tree of keys.
struct LynFields {
    private final class Node { var kids: [String: Node] = [:]; var whole = false }
    private let root = Node()

    init(_ uses: [(path: [String], whole: Bool, when: [[Int]])]) {
        for u in uses {
            var n = root
            for k in u.path {
                let next = n.kids[k] ?? Node()
                n.kids[k] = next
                n = next
            }
            if u.whole { n.whole = true }
        }
    }

    /// v with only the fields that are read. A value can go through a local, and be read from there, so a path can start
    /// at any level.
    func of(_ v: LynValue) -> LynValue { root.whole ? v : part(v, [root]) }

    private func part(_ v: LynValue, _ at: [Node]) -> LynValue {
        switch v {
        case .array(let xs): return .array(xs.map { part($0, at) })
        case .object(let m):
            if at.contains(where: \.whole) { return v }
            var out = OrderedMap()
            for (k, x) in m {
                let next = at.compactMap { $0.kids[k] }
                if !next.isEmpty { out[k] = part(x, next + [root]) }
            }
            return .object(out)
        default: return v
        }
    }
}

/// What compiled components call while they render.
extension ComponentContext {
    public func begin(_ plan: LynPlan) {
        self.plan = plan
        if plan.interactive { markInteractive() }
        if plan.live { _ = Live.pageCursor() } // (before its own code reads anything)
    }

    /// Keeps a value the browser may need. It is sent only to pages where browser code can read it.
    @discardableResult
    public func hold<T: Encodable>(_ id: Int, _ kind: String, _ value: T) -> T {
        check(T.self, kind, "a value the browser reads")
        held[id] = value
        return value
    }
    /// `let first = items.prefix(3)`, `let start = name.prefix(2)`: the browser has them as an array, and a string
    @discardableResult
    public func hold<T: Encodable>(_ id: Int, _ kind: String, _ value: ArraySlice<T>) -> ArraySlice<T> {
        hold(id, kind, Array(value))
        return value
    }
    @discardableResult
    public func hold(_ id: Int, _ kind: String, _ value: Substring) -> Substring {
        hold(id, kind, String(value))
        return value
    }
    /// Whether a value isn't nil, for a condition (`if let x = value`).
    @discardableResult
    public func some<T>(_ id: Int, _ value: T?) -> T? {
        held[id] = value != nil
        return value
    }
    /// A value as the text it shows.
    @discardableResult
    public func show<T: LynRenderable>(_ id: Int, _ value: T) -> T {
        if case .text(let s) = value.lynNode { held[id] = s } else { held[id] = "" }
        return value
    }
    public func mark(_ id: Int) { held[id] = true }

    public func state<T: Encodable>(_ name: String, _ kind: String, _ value: T) -> T {
        check(T.self, kind, "state '\(name)'")
        heldState[name] = value
        return value
    }

    public func context<T: Codable>(_ name: String, _ kind: String, _ key: String, _ initial: T) throws -> T {
        check(T.self, kind, "context '\(key)'")
        let v = try Context.use(key, default: LynJson.encode(initial), component: component)
        let value: T
        do { value = try LynJson.decode(v) } catch { throw LynFrameworkError("context(\"\(key)\") holds \(v.toJSONString().prefix(80)), and <\(component)> reads it as \(T.self)") }
        heldState[name] = value
        shared.insert(name)
        return value
    }

    public func live<T: Encodable>(
        _ name: String, _ kind: String, channel: String? = nil, rpc: String? = nil, args: () throws -> [LynValue] = { [] }, _ load: () throws -> T
    ) throws -> T {
        check(T.self, kind, "live '\(name)'")
        // The browser asks the function again as anyone can, through its guards. They decide about the first answer too
        if let rpc, let entry = ServerRegistry.get(rpc), entry.attributes.isGuarded || !entry.attributes.rateLimits.isEmpty, let request = RequestScope.request {
            _ = try Attributes.callForRpc(name: rpc, attributes: entry.attributes, request: request) { .null }
        }
        var out: T?
        if let channel {
            let cursor = Live.pageCursor(), v = try load()
            out = v
            _ = live(name, channel: channel, initial: try LynJson.encode(v), rpc: rpc, args: rpc == nil ? [] : try args(), cursor: cursor)
        } else {
            _ = try liveAuto(name, rpc: rpc, args: rpc == nil ? [] : try args()) {
                let v = try load()
                out = v
                return try LynJson.encode(v)
            }
        }
        heldState[name] = out!
        return out!
    }

    public func root<T: LynRenderable>(_ value: T) -> LynNode { value.lynNode }
    /// What a component returns when state decides which of its returns applies: the browser renders all of it.
    public func rootBlock<T: LynRenderable>(_ value: T) -> LynNode { block(0, value) }
    public func block<T: LynRenderable>(_ index: Int, _ value: T) -> LynNode {
        isPlain ? value.lynNode : .raw(reactiveBlock(index, value.lynNode.renderHtml()))
    }
    public func reactive<T: LynRenderable>(_ index: Int, _ value: T) -> LynNode {
        isPlain ? value.lynNode : .raw("<!--pe:t:\(index)-->\(value.lynNode.renderHtml())<!--/pe:t:\(index)-->")
    }

    /// The compiler worked out a type to give the browser Swift's arithmetic and text: a different one would give it
    /// other answers.
    private func check<T>(_ type: T.Type, _ kind: String, _ what: String) {
        let ok: Bool
        switch kind {
        case "int": ok = T.self is any FixedWidthInteger.Type
        case "double": ok = T.self == Double.self || T.self == CGFloat.self
        case "string": ok = T.self == String.self || T.self == Substring.self
        case "bool": ok = T.self == Bool.self
        default: ok = true
        }
        if !ok && failure == nil { failure = LynFrameworkError("<\(component)>: the compiler took \(what) for \(kind), and it is \(T.self). Write its type: `let x: \(T.self) = ...`") }
    }

    func isSent(_ when: [[Int]]) -> Bool {
        when.contains { way in way.allSatisfy { id in (held[id >= 0 ? id : -id - 1] as? Bool ?? false) == (id >= 0) } }
    }

    /// The props and the state that go into the page.
    func planned(_ plan: LynPlan) throws -> (props: OrderedMap, state: OrderedMap) {
        if let failure { throw failure }
        var props = OrderedMap()
        let read = LynFields(plan.fields.filter { isSent($0.when) })
        for v in plan.values where isSent(v.when) {
            guard let x = held[v.id] as? any Encodable else { throw LynFrameworkError("<\(component)>: the server has no value for '\(v.key)', which the browser needs (a bug in lyns)") }
            let e = try LynJson.encodeAny(x)
            props[v.key] = isSent(v.whole) ? e : read.of(e)
        }
        var out = OrderedMap()
        for s in plan.states where isSent(s.when) {
            if let x = heldState[s.name] {
                let v = try LynJson.encodeAny(x)
                out[s.name] = shared.contains(s.name) || isSent(s.whole) ? v : read.of(v)
            }
        }
        return (props, out)
    }
}

// MARK: - Functions for components, the same on the server as in the browser

/// 1234567.891 with 2 decimals is "1,234,567.89".
public func formatNumber<T: BinaryFloatingPoint>(_ n: T, _ decimals: Int = 0) -> String { grouped(String(format: "%.\(max(0, min(20, decimals)))f", Double(n))) }
public func formatNumber<T: BinaryInteger>(_ n: T, _ decimals: Int = 0) -> String {
    let d = max(0, min(20, decimals))
    return grouped("\(n)" + (d > 0 ? "." + String(repeating: "0", count: d) : ""))
}
private func grouped(_ s: String) -> String {
    let parts = s.split(separator: ".", maxSplits: 1)
    let negative = parts[0].hasPrefix("-")
    let digits = Array(negative ? parts[0].dropFirst() : parts[0])
    guard digits.allSatisfy(\.isNumber) else { return s }
    var out = ""
    for (i, c) in digits.enumerated() {
        if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
        out.append(c)
    }
    return (negative ? "-" : "") + out + (parts.count > 1 ? "." + parts[1] : "")
}

public func clamp<T: Comparable>(_ v: T, _ low: T, _ high: T) -> T { min(high, max(low, v)) }
public func sum<T: AdditiveArithmetic>(_ xs: [T]) -> T { xs.reduce(.zero, +) }
public func sum<K, T: AdditiveArithmetic>(_ xs: [K: T]) -> T { xs.values.reduce(.zero, +) }
public func encodeURIComponent(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")) ?? s
}
public func decodeURIComponent(_ s: String) -> String { s.removingPercentEncoding ?? s }

extension LynNode {
    /// One side of `cond ? <a/> : x`.
    public static func of<T: LynRenderable>(_ value: T) -> LynNode { value.lynNode }
}

/// Arguments from the network and the URL, as the types the function takes.
public enum LynArg {
    /// An argument, or nil when it wasn't given.
    public static func value<T: Decodable>(_ args: [String: LynValue], _ name: String, as type: T.Type) throws -> T? {
        guard let v = args[name], !v.isNull else { return nil }
        do { return try LynJson.decode(v, as: type) } catch let e as RpcError { throw RpcError("'\(name)': \(e.message)", status: 400) }
    }
    public static func required<T: Decodable>(_ args: [String: LynValue], _ name: String, as type: T.Type) throws -> T {
        guard let v = try value(args, name, as: type) else { throw RpcError("Missing '\(name)'", status: 400) }
        return v
    }
    /// An endpoint's arguments: the URL and forms only have text, which becomes what the parameter is.
    public static func endpoint(_ args: [String: LynValue], _ params: [RpcParamSpec], _ request: Request) throws -> [String: LynValue] {
        var out = args
        for p in params {
            let text: String
            if let q = request.query[p.name], args[p.name] == .string(q) { text = q }
            else if args[p.name] == nil, let f = request.formFields[p.name] { text = f }
            else { continue }
            guard let v = RouteTable.castUrlParam(text, type: p.type) else { throw RpcError("'\(p.name)' must be \(p.type == .int ? "an integer" : p.type == .double ? "a number" : "true or false")", status: 400) }
            out[p.name] = v
        }
        return out
    }
    /// What a page puts in its layout.
    public static func children(_ props: [String: LynValue]) -> LynNode { props["children"]?.stringValue.map { .raw($0) } ?? .empty }

    /// What an endpoint's function returned, as its answer.
    public static func response<T>(_ value: T) throws -> Response {
        if let r = value as? Response { return r }
        if let s = value as? String { return Response.text(s) }
        if let n = value as? LynNode { return Response.html(n.renderHtml()) }
        guard let e = value as? any Encodable else { throw LynFrameworkError("An endpoint returns a Response, a String, markup or a Codable value, and this is \(T.self)") }
        return Response.json(try LynJson.encodeAny(e))
    }
}
