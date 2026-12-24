import Foundation

/// Order-preserving dictionary for deterministic JSON serialization and SSR/browser parity.
public struct OrderedMap: Sendable, Equatable, Sequence {
    public private(set) var keys: [String] = []
    public private(set) var storage: [String: LynValue] = [:]

    public init() {}

    public init(_ pairs: [(String, LynValue)]) {
        for (k, v) in pairs {
            self[k] = v
        }
    }

    public init(_ dict: [String: LynValue]) {
        for k in dict.keys.sorted() {
            self[k] = dict[k]
        }
    }

    public subscript(key: String) -> LynValue? {
        get { storage[key] }
        set {
            if let value = newValue {
                if storage[key] == nil {
                    keys.append(key)
                }
                storage[key] = value
            } else {
                if storage.removeValue(forKey: key) != nil {
                    keys.removeAll { $0 == key }
                }
            }
        }
    }

    public var count: Int { keys.count }
    public var isEmpty: Bool { keys.isEmpty }

    public func makeIterator() -> IndexingIterator<[(String, LynValue)]> {
        keys.compactMap { k in storage[k].map { (k, $0) } }.makeIterator()
    }

    public var dictionary: [String: LynValue] { storage }
}

/// Dynamic JSON-safe value type used across Lyn state, RPC, ORM, Validation, Admin, and Studio.
public enum LynValue: Sendable, Equatable, CustomStringConvertible {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([LynValue])
    case object(OrderedMap)

    public static func object(_ dict: [String: LynValue]) -> LynValue {
        .object(OrderedMap(dict))
    }

    public static func object(_ pairs: [(String, LynValue)]) -> LynValue {
        .object(OrderedMap(pairs))
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d): return Int(exactly: d)
        default: return nil
        }
    }

    public var int64Value: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int64(exactly: d)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var arrayValue: [LynValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: OrderedMap? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var dictionaryValue: [String: LynValue]? {
        if case .object(let o) = self { return o.dictionary }
        return nil
    }

    public var coercedString: String {
        switch self {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d):
            if d.isFinite && d.rounded() == d && abs(d) < 1e15 {
                return String(Int64(d))
            }
            return String(d)
        case .string(let s): return s
        case .array, .object: return toJSONString()
        }
    }

    public var isTruthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .double(let d): return d != 0 && !d.isNaN
        case .string(let s): return !s.isEmpty && s != "0"
        case .array(let a): return !a.isEmpty
        case .object(let o): return !o.isEmpty
        }
    }

    /// `.null` becomes an object when it gets a key. A list, a text or a number has no keys: it stays as it is, and the log says so.
    public subscript(key: String) -> LynValue? {
        get {
            if case .object(let o) = self { return o[key] }
            return nil
        }
        set {
            if case .object(var o) = self {
                o[key] = newValue
                self = .object(o)
            } else if case .null = self {
                if let newValue { self = .object([(key, newValue)]) }
            } else {
                Terminal.error("[error] LynValue: this isn't an object, so \"\(key)\" isn't set\n")
            }
        }
    }

    public subscript(index: Int) -> LynValue? {
        if case .array(let a) = self, index >= 0 && index < a.count {
            return a[index]
        }
        return nil
    }

    public var description: String { coercedString }

    /// Maximum JSON nesting depth enforced across parser and serializer (H-06).
    public static let maxJsonDepth = 64

    /// Validates that a value is safe to serialize for browser hydration (H-27).
    public func assertBrowserSafe(depth: Int = 0) throws {
        if depth > Self.maxJsonDepth {
            throw RpcError("Browser state exceeds maximum nesting depth of \(Self.maxJsonDepth)", status: 500)
        }
        switch self {
        case .int(let i):
            if i.magnitude > 9_007_199_254_740_991 {
                throw RpcError("\(i) is past 2^53, where the browser's numbers lose digits: send it as a String", status: 500)
            }
        case .double(let d):
            if !d.isFinite {
                throw RpcError("Cannot serialize non-finite floating point value (NaN/Inf)", status: 500)
            }
        case .array(let items):
            for item in items { try item.assertBrowserSafe(depth: depth + 1) }
        case .object(let map):
            for (_, v) in map { try v.assertBrowserSafe(depth: depth + 1) }
        default:
            break
        }
    }

    /// JSON serializer supporting both standard API JSON and HTML-safe embedded script JSON (H-27).
    public func toJSONString(htmlSafe: Bool = false, pretty: Bool = false) -> String {
        var out = ""
        serialize(into: &out, htmlSafe: htmlSafe, pretty: pretty, indent: 0)
        return out
    }

    public func toJSONData(htmlSafe: Bool = false, pretty: Bool = false) -> Data {
        Data(toJSONString(htmlSafe: htmlSafe, pretty: pretty).utf8)
    }

    private func serialize(into out: inout String, htmlSafe: Bool, pretty: Bool, indent: Int) {
        switch self {
        case .null:
            out.append("null")
        case .bool(let b):
            out.append(b ? "true" : "false")
        case .int(let i):
            out.append(String(i))
        case .double(let d):
            if !d.isFinite {
                out.append("null")
            } else {
                let s = String(d)
                out.append(s)
            }
        case .string(let s):
            Self.escapeJSONString(s, htmlSafe: htmlSafe, into: &out)
        case .array(let items):
            if items.isEmpty {
                out.append("[]")
                return
            }
            out.append("[")
            for (idx, item) in items.enumerated() {
                if idx > 0 { out.append(",") }
                if pretty {
                    out.append("\n")
                    out.append(String(repeating: "  ", count: indent + 1))
                }
                item.serialize(into: &out, htmlSafe: htmlSafe, pretty: pretty, indent: indent + 1)
            }
            if pretty {
                out.append("\n")
                out.append(String(repeating: "  ", count: indent))
            }
            out.append("]")
        case .object(let map):
            if map.isEmpty {
                out.append("{}")
                return
            }
            out.append("{")
            var first = true
            for (k, v) in map {
                if !first { out.append(",") }
                first = false
                if pretty {
                    out.append("\n")
                    out.append(String(repeating: "  ", count: indent + 1))
                }
                Self.escapeJSONString(k, htmlSafe: htmlSafe, into: &out)
                out.append(pretty ? ": " : ":")
                v.serialize(into: &out, htmlSafe: htmlSafe, pretty: pretty, indent: indent + 1)
            }
            if pretty {
                out.append("\n")
                out.append(String(repeating: "  ", count: indent))
            }
            out.append("}")
        }
    }

    /// Escapes JSON strings, including `<`, `>`, `&`, `'`, U+2028, and U+2029 when `htmlSafe` (H-27).
    public static func escapeJSONString(_ s: String, htmlSafe: Bool, into out: inout String) {
        out.append("\"")
        for scalar in s.unicodeScalars {
            let v = scalar.value
            switch v {
            case 0x22: out.append(htmlSafe ? "\\u0022" : "\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x3C where htmlSafe: out.append("\\u003C")
            case 0x3E where htmlSafe: out.append("\\u003E")
            case 0x26 where htmlSafe: out.append("\\u0026")
            case 0x27 where htmlSafe: out.append("\\u0027")
            case 0x2028: out.append("\\u2028")
            case 0x2029: out.append("\\u2029")
            case 0x00..<0x20:
                out.append(String(format: "\\u%04x", v))
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }

    /// Parses UTF-8 JSON bytes with strict depth limit (H-06) and key-order preservation.
    public static func parseJSON(_ data: Data, maxDepth: Int = maxJsonDepth) throws -> LynValue {
        let str = String(decoding: data, as: UTF8.self)
        return try parseJSON(str, maxDepth: maxDepth)
    }

    public static func parseJSON(_ text: String, maxDepth: Int = maxJsonDepth) throws -> LynValue {
        var parser = StrictJSONParser(text, maxDepth: maxDepth)
        return try parser.parse()
    }

    /// What is wrong with a JSON text, and at which byte.
    static func problem(inJSON text: String) -> (message: String, offset: Int)? {
        var parser = StrictJSONParser(text, maxDepth: maxJsonDepth)
        do { _ = try parser.parse(); return nil } catch { return (error.localizedDescription, parser.pos) }
    }

    /// Converts Any Foundation JSON object to LynValue.
    public static func fromFoundation(_ any: Any) -> LynValue {
        if any is NSNull { return .null }
        if let v = any as? LynValue { return v }
        if let n = any as? NSNumber {
            #if canImport(Darwin)
            let isBool = CFGetTypeID(n) == CFBooleanGetTypeID()
            #else
            let isBool = String(cString: n.objCType) == "c" // (there only a Bool is: an Int8 is an "i")
            #endif
            if isBool { return .bool(n.boolValue) }
            let d = n.doubleValue
            if d.isFinite && d.rounded() == d && d >= Double(Int64.min) && d < Double(Int64.max) {
                let objCType = String(cString: n.objCType)
                if objCType != "d" && objCType != "f" {
                    return .int(n.int64Value)
                }
            }
            return .double(d)
        }
        if let b = any as? Bool { return .bool(b) }
        if let i = any as? Int { return .int(Int64(i)) }
        if let i64 = any as? Int64 { return .int(i64) }
        if let d = any as? Double { return .double(d) }
        if let s = any as? String { return .string(s) }
        if let arr = any as? [Any] { return .array(arr.map(fromFoundation)) }
        if let dict = any as? [String: Any] {
            var map = OrderedMap()
            for k in dict.keys.sorted() {
                map[k] = fromFoundation(dict[k]!)
            }
            return .object(map)
        }
        return .string(String(describing: any))
    }
}

extension LynValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}
extension LynValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}
extension LynValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .int(Int64(value)) }
}
extension LynValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}
extension LynValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}
extension LynValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: LynValue...) { self = .array(elements) }
}
extension LynValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, LynValue)...) {
        self = .object(OrderedMap(elements))
    }
}

/// Strict RFC 8259 JSON parser that preserves object key order, rejects trailing garbage,
/// and enforces maximum nesting depth (H-06) before allocating deep trees.
private struct StrictJSONParser {
    private let bytes: [UInt8]
    private(set) var pos: Int = 0
    private let maxDepth: Int

    init(_ text: String, maxDepth: Int) {
        self.bytes = Array(text.utf8)
        self.maxDepth = maxDepth
    }

    mutating func parse() throws -> LynValue {
        skipWhitespace()
        let val = try parseValue(depth: 0)
        skipWhitespace()
        if pos != bytes.count {
            throw RpcError("Invalid JSON: unexpected trailing characters", status: 400)
        }
        return val
    }

    private mutating func skipWhitespace() {
        while pos < bytes.count {
            let b = bytes[pos]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                pos += 1
            } else {
                break
            }
        }
    }

    private mutating func parseValue(depth: Int) throws -> LynValue {
        if depth > maxDepth {
            throw RpcError("Invalid JSON: maximum nesting depth of \(maxDepth) exceeded", status: 400)
        }
        guard pos < bytes.count else {
            throw RpcError("Invalid JSON: unexpected end of input", status: 400)
        }
        switch bytes[pos] {
        case 0x7B: return try parseObject(depth: depth + 1)
        case 0x5B: return try parseArray(depth: depth + 1)
        case 0x22: return .string(try parseString())
        case 0x74: return try parseLiteral("true", value: .bool(true))
        case 0x66: return try parseLiteral("false", value: .bool(false))
        case 0x6E: return try parseLiteral("null", value: .null)
        case 0x2D, 0x30...0x39: return try parseNumber()
        default:
            throw RpcError("Invalid JSON: unexpected token at byte \(pos)", status: 400)
        }
    }

    private mutating func parseLiteral(_ literal: String, value: LynValue) throws -> LynValue {
        let litBytes = Array(literal.utf8)
        guard pos + litBytes.count <= bytes.count else {
            throw RpcError("Invalid JSON: truncated literal", status: 400)
        }
        for i in 0..<litBytes.count where bytes[pos + i] != litBytes[i] {
            throw RpcError("Invalid JSON: invalid literal", status: 400)
        }
        pos += litBytes.count
        return value
    }

    private mutating func parseObject(depth: Int) throws -> LynValue {
        if depth > maxDepth {
            throw RpcError("Invalid JSON: maximum nesting depth of \(maxDepth) exceeded", status: 400)
        }
        pos += 1 // '{'
        skipWhitespace()
        var map = OrderedMap()
        if pos < bytes.count && bytes[pos] == 0x7D {
            pos += 1
            return .object(map)
        }
        while true {
            skipWhitespace()
            guard pos < bytes.count && bytes[pos] == 0x22 else {
                throw RpcError("Invalid JSON: expected object key string", status: 400)
            }
            let key = try parseString()
            skipWhitespace()
            guard pos < bytes.count && bytes[pos] == 0x3A else {
                throw RpcError("Invalid JSON: expected ':' after key", status: 400)
            }
            pos += 1
            skipWhitespace()
            let val = try parseValue(depth: depth)
            // H-26 defense-in-depth: keep valid JSON keys but downstream mergers reject prototype keys
            map[key] = val
            skipWhitespace()
            guard pos < bytes.count else {
                throw RpcError("Invalid JSON: unterminated object", status: 400)
            }
            if bytes[pos] == 0x7D {
                pos += 1
                return .object(map)
            }
            guard bytes[pos] == 0x2C else {
                throw RpcError("Invalid JSON: expected ',' or '}'", status: 400)
            }
            pos += 1
        }
    }

    private mutating func parseArray(depth: Int) throws -> LynValue {
        if depth > maxDepth {
            throw RpcError("Invalid JSON: maximum nesting depth of \(maxDepth) exceeded", status: 400)
        }
        pos += 1 // '['
        skipWhitespace()
        var items: [LynValue] = []
        if pos < bytes.count && bytes[pos] == 0x5D {
            pos += 1
            return .array(items)
        }
        while true {
            skipWhitespace()
            items.append(try parseValue(depth: depth))
            skipWhitespace()
            guard pos < bytes.count else {
                throw RpcError("Invalid JSON: unterminated array", status: 400)
            }
            if bytes[pos] == 0x5D {
                pos += 1
                return .array(items)
            }
            guard bytes[pos] == 0x2C else {
                throw RpcError("Invalid JSON: expected ',' or ']'", status: 400)
            }
            pos += 1
        }
    }

    private mutating func parseString() throws -> String {
        pos += 1 // '"'
        var outBytes: [UInt8] = []
        while pos < bytes.count {
            let b = bytes[pos]
            if b == 0x22 {
                pos += 1
                return String(decoding: outBytes, as: UTF8.self)
            }
            if b < 0x20 {
                throw RpcError("Invalid JSON: unescaped control character in string", status: 400)
            }
            if b == 0x5C {
                pos += 1
                guard pos < bytes.count else {
                    throw RpcError("Invalid JSON: unterminated escape", status: 400)
                }
                let esc = bytes[pos]
                pos += 1
                switch esc {
                case 0x22: outBytes.append(0x22)
                case 0x5C: outBytes.append(0x5C)
                case 0x2F: outBytes.append(0x2F)
                case 0x62: outBytes.append(0x08)
                case 0x66: outBytes.append(0x0C)
                case 0x6E: outBytes.append(0x0A)
                case 0x72: outBytes.append(0x0D)
                case 0x74: outBytes.append(0x09)
                case 0x75:
                    let u1 = try parseHex4()
                    if u1 >= 0xD800 && u1 <= 0xDBFF {
                        // Surrogate pair
                        guard pos + 2 <= bytes.count && bytes[pos] == 0x5C && bytes[pos + 1] == 0x75 else {
                            throw RpcError("Invalid JSON: lone high surrogate", status: 400)
                        }
                        pos += 2
                        let u2 = try parseHex4()
                        guard u2 >= 0xDC00 && u2 <= 0xDFFF else {
                            throw RpcError("Invalid JSON: invalid low surrogate", status: 400)
                        }
                        let cp = 0x10000 + ((UInt32(u1) - 0xD800) << 10) + (UInt32(u2) - 0xDC00)
                        if let scalar = UnicodeScalar(cp) {
                            outBytes.append(contentsOf: String(scalar).utf8)
                        }
                    } else if let scalar = UnicodeScalar(UInt32(u1)) {
                        outBytes.append(contentsOf: String(scalar).utf8)
                    } else {
                        throw RpcError("Invalid JSON: invalid unicode scalar", status: 400)
                    }
                default:
                    throw RpcError("Invalid JSON: invalid escape sequence", status: 400)
                }
            } else {
                outBytes.append(b)
                pos += 1
            }
        }
        throw RpcError("Invalid JSON: unterminated string", status: 400)
    }

    private mutating func parseHex4() throws -> UInt16 {
        guard pos + 4 <= bytes.count else {
            throw RpcError("Invalid JSON: truncated \\u escape", status: 400)
        }
        var value: UInt16 = 0
        for i in 0..<4 {
            let b = bytes[pos + i]
            let digit: UInt16
            switch b {
            case 0x30...0x39: digit = UInt16(b - 0x30)
            case 0x41...0x46: digit = UInt16(b - 0x41 + 10)
            case 0x61...0x66: digit = UInt16(b - 0x61 + 10)
            default: throw RpcError("Invalid JSON: invalid hex digit", status: 400)
            }
            value = (value << 4) | digit
        }
        pos += 4
        return value
    }

    private mutating func parseNumber() throws -> LynValue {
        let start = pos
        if bytes[pos] == 0x2D { pos += 1 }
        guard pos < bytes.count else { throw RpcError("Invalid JSON: invalid number", status: 400) }
        if bytes[pos] == 0x30 {
            pos += 1
        } else if bytes[pos] >= 0x31 && bytes[pos] <= 0x39 {
            while pos < bytes.count && bytes[pos] >= 0x30 && bytes[pos] <= 0x39 { pos += 1 }
        } else {
            throw RpcError("Invalid JSON: invalid number", status: 400)
        }
        var isFloat = false
        if pos < bytes.count && bytes[pos] == 0x2E {
            isFloat = true
            pos += 1
            let fracStart = pos
            while pos < bytes.count && bytes[pos] >= 0x30 && bytes[pos] <= 0x39 { pos += 1 }
            if pos == fracStart { throw RpcError("Invalid JSON: expected digit after '.'", status: 400) }
        }
        if pos < bytes.count && (bytes[pos] == 0x65 || bytes[pos] == 0x45) {
            isFloat = true
            pos += 1
            if pos < bytes.count && (bytes[pos] == 0x2B || bytes[pos] == 0x2D) { pos += 1 }
            let expStart = pos
            while pos < bytes.count && bytes[pos] >= 0x30 && bytes[pos] <= 0x39 { pos += 1 }
            if pos == expStart { throw RpcError("Invalid JSON: expected exponent digit", status: 400) }
        }
        let slice = String(decoding: bytes[start..<pos], as: UTF8.self)
        if !isFloat, let i = Int64(slice) {
            return .int(i)
        }
        if !isFloat {
            // Preserve huge integers as string like PHP JSON_BIGINT_AS_STRING
            return .string(slice)
        }
        guard let d = Double(slice), d.isFinite else {
            throw RpcError("Invalid JSON: number out of range", status: 400)
        }
        return .double(d)
    }
}
