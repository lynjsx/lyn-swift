import Foundation

/// The JSON object that Studio's and the admin console's pages send with an action, read by type: a field of another type is
/// a 422 that names it, never a value that means something else. `"false"` doesn't switch anything on.
struct JsonBody {
    private let fields: OrderedMap

    private init(_ fields: OrderedMap) { self.fields = fields }

    /// A URL's query, read as a body.
    init(_ query: [String: String]) { fields = OrderedMap(query.mapValues { .string($0) }) }

    var isEmpty: Bool { fields.isEmpty }

    /// The request's body; an empty one has no fields. Invalid JSON, a list or a plain value: 400.
    init(_ request: Request, required: Bool = false) throws {
        let empty = request.body.allSatisfy { $0 == 0x20 || (0x09...0x0D).contains($0) }
        if empty && !required { fields = OrderedMap(); return }
        guard !empty, let object = try? request.json().objectValue else { throw RpcError("Send a JSON object", status: 400) }
        fields = object
    }

    /// Whether the field was sent with a value other than null.
    func has(_ key: String) -> Bool { !(fields[key] ?? .null).isNull }

    subscript(_ key: String) -> LynValue { fields[key] ?? .null }

    /// Text (or a number, as text); "" when it is missing or null.
    func text(_ key: String) throws -> String {
        switch self[key] {
        case .null: return ""
        case .string(let s): return s
        case .int(let i): return String(i)
        case let number where number.doubleValue != nil: return number.coercedString
        default: throw RpcError("\"\(key)\" must be text", status: 422)
        }
    }

    /// `text(_:)` without the spaces around it.
    func trimmed(_ key: String) throws -> String { try text(key).trimmingCharacters(in: .whitespacesAndNewlines) }

    /// An id as it was sent, a number or text: "7" and 7 can be different ids. Nil when it is missing, null or "".
    func id(_ key: String = "id") throws -> LynValue? {
        switch self[key] {
        case .null: return nil
        case .int(let i): return .int(i)
        case .string(let s): return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .string(s)
        default: throw RpcError("\"\(key)\" must be an id: a whole number or text", status: 422)
        }
    }

    /// The id of a row whose ids count up from 1. Nil when it is missing, null, "" or 0.
    func rowId(_ key: String = "id") throws -> Int64? {
        guard let value = try id(key), value != .int(0) else { return nil }
        guard let number = Self.wholeNumber(value), number >= 1 else {
            throw RpcError("\"\(key)\" must be a whole number, 1 or more", status: 422)
        }
        return number
    }

    func number(_ key: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard has(key) else { return fallback }
        guard let number = Self.wholeNumber(self[key]) else { throw RpcError("\"\(key)\" must be a whole number", status: 422) }
        return Int(max(Int64(range.lowerBound), min(Int64(range.upperBound), number)))
    }

    /// True only for true (also 1 and "1"): a field that switches something on must not do so by its type.
    func flag(_ key: String) throws -> Bool {
        switch self[key] {
        case .bool(true), .int(1), .string("1"): return true
        case .null, .bool(false), .int(0), .string("0"), .string(""): return false
        default: throw RpcError("\"\(key)\" must be true or false", status: 422)
        }
    }

    /// A list of texts or whole numbers, as text; [] when it is missing or null.
    func texts(_ key: String) throws -> [String] {
        guard has(key) else { return [] }
        guard let list = self[key].arrayValue else { throw RpcError("\"\(key)\" must be a list", status: 422) }
        return try list.map { value in
            switch value {
            case .string(let s): return s
            case .int(let i): return String(i)
            default: throw RpcError("\"\(key)\" must hold only texts and whole numbers", status: 422)
            }
        }
    }

    /// A list of row ids (see `rowId`).
    func rowIds(_ key: String) throws -> [Int64] {
        try texts(key).map { text in
            guard let id = try JsonBody(OrderedMap([("id", .string(text))])).rowId() else { throw RpcError("\"\(key)\" must hold ids", status: 422) }
            return id
        }
    }

    private static func wholeNumber(_ value: LynValue) -> Int64? {
        switch value {
        case .int(let i): return i
        case .string(let s):
            let digits = s.trimmingCharacters(in: .whitespaces)
            // ("+7", "007" and "7e3" are texts, not the number 7)
            return Int64(digits).flatMap { String($0) == digits ? $0 : nil }
        default: return nil
        }
    }
}

extension LynValue {
    /// With whole numbers that JavaScript would round (past 2^53) as text, for a page that shows them or sends them back.
    var pageSafe: LynValue {
        switch self {
        case .int(let i) where i.magnitude > 9_007_199_254_740_991: return .string(String(i))
        case .array(let list): return .array(list.map(\.pageSafe))
        case .object(let map): return .object(OrderedMap(map.map { ($0.0, $0.1.pageSafe) }))
        default: return self
        }
    }
}
