import Foundation

/// Swift values as the JSON the browser gets, and back: any Codable type, with a struct's keys in their order.
public enum LynJson {
    /// The value as a LynValue. An integer past what a browser's number holds is an error, not another number.
    public static func encode<T: Encodable>(_ value: T) throws -> LynValue {
        try encodeAny(value)
    }

    /// For values whose type only says LynValue.
    public static func value(_ v: LynValue) -> LynValue { v }

    public static func decode<T: Decodable>(_ value: LynValue, as type: T.Type = T.self) throws -> T {
        if let v = value as? T { return v }
        if case .null = value, let none = Optional<Any>.none as? T { return none }
        switch value {
        case .string(let s): if let v = s as? T { return v }
        case .bool(let b): if let v = b as? T { return v }
        case .int(let i): if T.self == Int.self { return Int(i) as! T }; if T.self == Double.self { return Double(i) as! T }
        case .double(let d): if let v = d as? T { return v }
        default: break
        }
        do {
            return try JSONDecoder().decode(T.self, from: value.toJSONData())
        } catch let e as DecodingError {
            throw RpcError("Expected \(T.self)\(path(e))", status: 400)
        }
    }

    private static func path(_ e: DecodingError) -> String {
        let c: DecodingError.Context
        switch e {
        case .typeMismatch(_, let x), .valueNotFound(_, let x), .keyNotFound(_, let x), .dataCorrupted(let x): c = x
        @unknown default: return ""
        }
        return c.codingPath.isEmpty ? "" : " (at \(c.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")))"
    }

    fileprivate static func simple(_ value: Any) throws -> LynValue? {
        switch value {
        case let v as LynValue: return v
        case let v as String: return .string(v)
        case let v as Bool: return .bool(v)
        case let v as Int: return .int(Int64(v))
        case let v as Double: return .double(v)
        case let v as Float: return .double(Double("\(v)") ?? Double(v))
        case let v as any FixedWidthInteger & Encodable:
            guard let i = Int64(exactly: v) else { throw RpcError("\(v) doesn't fit the browser's numbers: send it as a String", status: 500) }
            return .int(i)
        case let v as [LynValue]: return .array(v)
        case let v as [String: LynValue]: return .object(v)
        default: return nil
        }
    }
}

private final class JsonBox {
    var value: LynValue = .null
    var items: [JsonBox]?
    var fields: [(String, JsonBox)]?
    func resolved() -> LynValue {
        if let items { return .array(items.map { $0.resolved() }) }
        if let fields {
            var m = OrderedMap()
            for (k, b) in fields { m[k] = b.resolved() }
            return .object(m)
        }
        return value
    }
}

private struct JsonEncoder: Encoder {
    let box: JsonBox
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        if box.fields == nil { box.fields = [] }
        return KeyedEncodingContainer(Keyed<Key>(box: box, codingPath: codingPath))
    }
    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        if box.items == nil { box.items = [] }
        return Unkeyed(box: box, codingPath: codingPath)
    }
    func singleValueContainer() -> any SingleValueEncodingContainer { Single(box: box, codingPath: codingPath) }

    static func put<T: Encodable>(_ v: T, _ box: JsonBox, _ path: [any CodingKey]) throws {
        if let s = try LynJson.simple(v) { box.value = s; return }
        if let d = v as? Date { box.value = .string(ISO8601DateFormatter().string(from: d)); return }
        if let u = v as? URL { box.value = .string(u.absoluteString); return }
        try v.encode(to: JsonEncoder(box: box, codingPath: path))
        box.value = box.resolved()
        box.items = nil
        box.fields = nil
    }

    struct Keyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
        let box: JsonBox
        let codingPath: [any CodingKey]
        private func add(_ key: Key) -> JsonBox {
            let b = JsonBox()
            box.fields!.append((key.stringValue, b))
            return b
        }
        mutating func encodeNil(forKey key: Key) { add(key).value = .null }
        mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws { try put(value, add(key), codingPath + [key]) }
        mutating func encodeIfPresent<T: Encodable>(_ value: T?, forKey key: Key) throws {
            if let value { try encode(value, forKey: key) } else { encodeNil(forKey: key) }
        }
        mutating func nestedContainer<K: CodingKey>(keyedBy: K.Type, forKey key: Key) -> KeyedEncodingContainer<K> {
            JsonEncoder(box: add(key), codingPath: codingPath + [key]).container(keyedBy: K.self)
        }
        mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
            JsonEncoder(box: add(key), codingPath: codingPath + [key]).unkeyedContainer()
        }
        mutating func superEncoder() -> any Encoder { JsonEncoder(box: box, codingPath: codingPath) }
        mutating func superEncoder(forKey key: Key) -> any Encoder { JsonEncoder(box: add(key), codingPath: codingPath + [key]) }
    }

    struct Unkeyed: UnkeyedEncodingContainer {
        let box: JsonBox
        let codingPath: [any CodingKey]
        var count: Int { box.items!.count }
        private func add() -> JsonBox {
            let b = JsonBox()
            box.items!.append(b)
            return b
        }
        mutating func encodeNil() { add().value = .null }
        mutating func encode<T: Encodable>(_ value: T) throws { try put(value, add(), codingPath) }
        mutating func nestedContainer<K: CodingKey>(keyedBy: K.Type) -> KeyedEncodingContainer<K> {
            JsonEncoder(box: add(), codingPath: codingPath).container(keyedBy: K.self)
        }
        mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { JsonEncoder(box: add(), codingPath: codingPath).unkeyedContainer() }
        mutating func superEncoder() -> any Encoder { JsonEncoder(box: add(), codingPath: codingPath) }
    }

    struct Single: SingleValueEncodingContainer {
        let box: JsonBox
        let codingPath: [any CodingKey]
        mutating func encodeNil() { box.value = .null }
        mutating func encode<T: Encodable>(_ value: T) throws { try put(value, box, codingPath) }
    }
}

extension LynJson {
    /// encode(), for a value held as `any Encodable`.
    static func encodeAny(_ value: any Encodable) throws -> LynValue {
        let box = JsonBox()
        func go<T: Encodable>(_ v: T) throws { try JsonEncoder.put(v, box, []) }
        try go(value)
        return box.value
    }
}

extension LynValue: Codable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([LynValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: LynValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        switch self {
        case .object(let m):
            var c = encoder.container(keyedBy: Key.self)
            for (k, v) in m { try c.encode(v, forKey: Key(stringValue: k)) }
        case .array(let a):
            var c = encoder.unkeyedContainer()
            for v in a { try c.encode(v) }
        default:
            var c = encoder.singleValueContainer()
            switch self {
            case .bool(let b): try c.encode(b)
            case .int(let i): try c.encode(i)
            case .double(let d): try c.encode(d)
            case .string(let s): try c.encode(s)
            default: try c.encodeNil()
            }
        }
    }
}
