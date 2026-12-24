import Foundation

/// Structured HTTP 422 validation error (converts cleanly into RPC/Endpoint error JSON).
public struct ValidationError: Error, Sendable, LocalizedError {
    public let errors: [String: [String]]

    public init(_ errors: [String: [String]]) {
        self.errors = errors
    }

    public var message: String {
        let flat = errors.keys.sorted().flatMap { errors[$0] ?? [] }
        guard let first = flat.first else { return "Validation failed." }
        let extra = flat.count - 1
        return extra > 0 ? "\(first) (and \(extra) more error\(extra == 1 ? "" : "s"))" : first
    }

    public var errorDescription: String? { message }

    public var rpcData: [String: LynValue] {
        var map = OrderedMap()
        for k in errors.keys.sorted() {
            map[k] = .array((errors[k] ?? []).map { .string($0) })
        }
        return ["errors": .object(map)]
    }

    public func toRpcError() -> RpcError {
        RpcError(message, status: 422, data: rpcData)
    }
}

/// Custom closure rule `(field, value, fail, allData)`.
public typealias ValidationClosure = @Sendable (String, LynValue, (String) -> Void, [String: LynValue]) -> Void

public enum ValidationRuleItem: Sendable {
    case string(String)
    case closure(ValidationClosure)
}

/// Full-stack input validator matching `phpeir` `Validator`:
/// returns ONLY validated keys, enforces H-23 numeric vs string vs explicit-array sizing,
/// rejects unknown rules with an error, and supports dot/wildcard paths (`items.*.qty`).
public enum Validator {
    /// Convenience entry accepting pipe-delimited rule strings like `["email": "required|email", "age": "required|integer|min:18"]`.
    public static func validate(_ data: [String: LynValue], rules: [String: String]) throws -> [String: LynValue] {
        var wrapped: [String: [ValidationRuleItem]] = [:]
        for (k, v) in rules {
            wrapped[k] = splitRuleString(v).map { .string($0) }
        }
        return try validate(data, rules: wrapped)
    }

    public static func validate(_ data: [String: LynValue], rules: [String: [ValidationRuleItem]]) throws -> [String: LynValue] {
        var errors: [String: [String]] = [:]
        var validated: [String: LynValue] = [:]

        for (pattern, ruleItems) in rules {
            let expanded = expandFieldPattern(pattern, in: data)
            if expanded.isEmpty && pattern.contains("*") {
                // Missing wildcard parent fails if `required` and not `sometimes`
                let names = ruleItems.compactMap { item -> String? in
                    if case .string(let s) = item { return s.split(separator: ":").first.map(String.init) }
                    return nil
                }
                if names.contains("required") && !names.contains("sometimes") {
                    errors[pattern, default: []].append("The \(pattern) field is required.")
                }
                continue
            }

            for (field, exists, value) in expanded {
                let ruleNames = ruleItems.compactMap { item -> String? in
                    if case .string(let s) = item { return s.split(separator: ":").first.map { String($0).lowercased() } }
                    return nil
                }
                let isSometimes = ruleNames.contains("sometimes")
                let isNullable = ruleNames.contains("nullable")
                let isNumericField = ruleNames.contains("int") || ruleNames.contains("integer") || ruleNames.contains("numeric") || ruleNames.contains("float")
                let isArrayField = ruleNames.contains("array")

                if isSometimes && !exists { continue }
                if isNullable && (!exists || value.isNull) {
                    setDotValue(&validated, path: field, value: .null)
                    continue
                }

                var fieldErrors: [String] = []
                for item in ruleItems {
                    switch item {
                    case .closure(let fn):
                        fn(field, value, { msg in fieldErrors.append(msg) }, data)
                    case .string(let rawRule):
                        let (ruleName, param) = splitRuleNameAndParam(rawRule)
                        try checkSingleRule(
                            ruleName: ruleName,
                            param: param,
                            field: field,
                            exists: exists,
                            value: value,
                            data: data,
                            isNumericField: isNumericField,
                            isArrayField: isArrayField,
                            errors: &fieldErrors
                        )
                    }
                }

                if !fieldErrors.isEmpty {
                    errors[field, default: []].append(contentsOf: fieldErrors)
                } else if exists {
                    setDotValue(&validated, path: field, value: value)
                }
            }
        }

        if !errors.isEmpty {
            throw ValidationError(errors)
        }
        return validated
    }

    private static func checkSingleRule(
        ruleName: String,
        param: String?,
        field: String,
        exists: Bool,
        value: LynValue,
        data: [String: LynValue],
        isNumericField: Bool,
        isArrayField: Bool,
        errors: inout [String]
    ) throws {
        let lower = ruleName.lowercased()
        switch lower {
        case "nullable", "sometimes":
            return
        case "required":
            if !exists || value.isNull || (value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true) || (value.arrayValue?.isEmpty == true) {
                errors.append("The \(field) field is required.")
            }
            return
        default:
            break
        }

        // Non-required empty/absent values pass subsequent format rules
        if !exists || value.isNull { return }
        if case .string(let s) = value, s.isEmpty { return }

        switch lower {
        case "string":
            if case .string = value {} else { errors.append("The \(field) must be a string.") }
        case "int", "integer":
            if !isIntegerValue(value) { errors.append("The \(field) must be an integer.") }
        case "float", "numeric":
            if numericValue(of: value) == nil { errors.append("The \(field) must be a number.") }
        case "bool", "boolean":
            if !isBooleanValue(value) { errors.append("The \(field) must be true or false.") }
        case "array":
            if case .array = value {} else if case .object = value {} else {
                errors.append("The \(field) must be an array.")
            }
        case "email":
            guard case .string(let s) = value, isValidEmail(s) else {
                errors.append("The \(field) must be a valid email address.")
                return
            }
        case "url":
            guard case .string(let s) = value,
                  let u = URL(string: s),
                  let sch = u.scheme?.lowercased(), (sch == "http" || sch == "https"),
                  let host = u.host, !host.isEmpty
            else {
                errors.append("The \(field) must be a valid http(s) URL.")
                return
            }
        case "uuid":
            guard case .string(let s) = value,
                  matches(s, "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}\\z")
            else {
                errors.append("The \(field) must be a valid UUID.")
                return
            }
        case "ip":
            guard case .string(let s) = value, Request.bareIp(s) != nil, s.lowercased() != "localhost" else {
                errors.append("The \(field) must be a valid IP address.")
                return
            }
        case "alpha":
            guard case .string(let s) = value, matches(s, "^[A-Za-z]+\\z") else {
                errors.append("The \(field) may only contain letters.")
                return
            }
        case "alpha_num":
            guard case .string(let s) = value, matches(s, "^[A-Za-z0-9]+\\z") else {
                errors.append("The \(field) may only contain letters and numbers.")
                return
            }
        case "slug":
            guard case .string(let s) = value, matches(s, "^[a-z0-9]+(?:-[a-z0-9]+)*\\z") else {
                errors.append("The \(field) must be a valid slug.")
                return
            }
        case "date":
            guard case .string(let s) = value, isValidDate(s) else {
                errors.append("The \(field) is not a valid date.")
                return
            }
        case "min":
            guard let p = param, let limit = Double(p) else {
                throw LynFrameworkError("Validation rule 'min' requires a numeric parameter")
            }
            if let sz = measuredSize(of: value, isNumericField: isNumericField, isArrayField: isArrayField), sz < limit {
                errors.append("The \(field) must be at least \(p).")
            } else if measuredSize(of: value, isNumericField: isNumericField, isArrayField: isArrayField) == nil {
                errors.append("The \(field) has an invalid type for min:\(p).")
            }
        case "max":
            guard let p = param, let limit = Double(p) else {
                throw LynFrameworkError("Validation rule 'max' requires a numeric parameter")
            }
            if let sz = measuredSize(of: value, isNumericField: isNumericField, isArrayField: isArrayField), sz > limit {
                errors.append("The \(field) must not exceed \(p).")
            } else if measuredSize(of: value, isNumericField: isNumericField, isArrayField: isArrayField) == nil {
                errors.append("The \(field) has an invalid type for max:\(p).")
            }
        case "between":
            let parts = (param ?? "").split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2 else {
                throw LynFrameworkError("Validation rule 'between' requires two numeric parameters")
            }
            if let sz = measuredSize(of: value, isNumericField: isNumericField, isArrayField: isArrayField) {
                if sz < parts[0] || sz > parts[1] {
                    errors.append("The \(field) must be between \(parts[0]) and \(parts[1]).")
                }
            } else {
                errors.append("The \(field) has an invalid type for between.")
            }
        case "in":
            let allowed = (param ?? "").split(separator: ",").map { String($0) }
            if !allowed.containsExactly(value.coercedString) {
                errors.append("The selected \(field) is invalid.")
            }
        case "not_in":
            let blocked = (param ?? "").split(separator: ",").map { String($0) }
            if blocked.containsExactly(value.coercedString) {
                errors.append("The selected \(field) is not allowed.")
            }
        case "regex":
            guard let rawPat = param, !rawPat.isEmpty else {
                throw LynFrameworkError("Validation rule 'regex' requires a pattern")
            }
            let pat = stripRegexDelimiters(rawPat)
            guard case .string(let s) = value, matches(s, pat) else {
                errors.append("The \(field) format is invalid.")
                return
            }
        case "confirmed":
            let confVal = getDotValue(in: data, path: "\(field)_confirmation")
            if confVal != value {
                errors.append("The \(field) confirmation does not match.")
            }
        case "same":
            guard let other = param else { throw LynFrameworkError("Validation rule 'same' requires a field name") }
            if getDotValue(in: data, path: other) != value {
                errors.append("The \(field) and \(other) must match.")
            }
        case "different":
            guard let other = param else { throw LynFrameworkError("Validation rule 'different' requires a field name") }
            if getDotValue(in: data, path: other) == value {
                errors.append("The \(field) and \(other) must be different.")
            }
        case "unique":
            guard let p = param, !p.isEmpty else { throw LynFrameworkError("Validation rule 'unique' requires a table name") }
            let parts = p.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            let table = parts[0]
            let col = parts.count > 1 && !parts[1].isEmpty ? parts[1] : field
            let exceptId = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
            let idCol = parts.count > 3 && !parts[3].isEmpty ? parts[3] : "id"
            if Db.isConnected() {
                var q = Db.table(table).where(col, value)
                if let exceptId { q = q.where(idCol, "!=", .string(exceptId)) }
                if try q.count() > 0 { // (a table that can't be read isn't "free")
                    errors.append("The \(field) has already been taken.")
                }
            }
        case "exists":
            guard let p = param, !p.isEmpty else { throw LynFrameworkError("Validation rule 'exists' requires a table name") }
            let parts = p.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            let table = parts[0]
            let col = parts.count > 1 && !parts[1].isEmpty ? parts[1] : field
            if Db.isConnected() {
                if try Db.table(table).where(col, value).count() == 0 {
                    errors.append("The selected \(field) does not exist.")
                }
            }
        default:
            // H-23: Unknown rule MUST throw, never silently pass!
            throw LynFrameworkError("Unknown validation rule '\(ruleName)'")
        }
    }

    /// H-23: Numeric rules compare numeric values, strings compare UTF-8 character count,
    /// arrays compare element count ONLY when field explicitly declares `array` rule.
    private static func measuredSize(of value: LynValue, isNumericField: Bool, isArrayField: Bool) -> Double? {
        if isNumericField {
            return numericValue(of: value)
        }
        switch value {
        case .int(let i): return Double(i)
        case .double(let d): return d
        case .string(let s): return Double(s.count)
        case .array(let a): return isArrayField ? Double(a.count) : nil
        case .object(let o): return isArrayField ? Double(o.count) : nil
        default: return nil
        }
    }

    private static func isIntegerValue(_ value: LynValue) -> Bool {
        switch value {
        case .int: return true
        case .string(let s): return matches(s, "^-?[0-9]+\\z")
        default: return false
        }
    }

    private static func numericValue(of value: LynValue) -> Double? {
        switch value {
        case .int(let i): return Double(i)
        case .double(let d): return d.isFinite ? d : nil
        case .string(let s):
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let d = Double(trimmed), d.isFinite else { return nil }
            return d
        default: return nil
        }
    }

    private static func isBooleanValue(_ value: LynValue) -> Bool {
        switch value {
        case .bool: return true
        case .int(let i): return i == 0 || i == 1
        case .string(let s): return ["0", "1", "true", "false"].contains(s.lowercased())
        default: return false
        }
    }

    private static func isValidEmail(_ s: String) -> Bool {
        matches(s, "^[^\\s@\"<>()\\[\\]\\\\,;:\\x00-\\x1F]+@[^\\s@\"<>()\\[\\]\\\\,;:\\x00-\\x1F]+\\.[^\\s@\"<>()\\[\\]\\\\,;:\\x00-\\x1F]{2,}\\z")
    }

    private static func isValidDate(_ s: String) -> Bool {
        let iso = ISO8601DateFormatter()
        if iso.date(from: s) != nil { return true }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd", "yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd"] {
            df.dateFormat = fmt
            if df.date(from: s) != nil { return true }
        }
        return false
    }

    /// (\z, not $: that is also before a line break at the end, and "ann@x.example\n" is no address)
    private static func matches(_ s: String, _ pattern: String) -> Bool {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return false }
        return rx.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// Pipe-aware splitter that keeps `|` inside `regex:/a|b/` intact.
    private static func splitRuleString(_ s: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inRegex = false
        var regexDelim: Character?
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if !inRegex && current.lowercased() == "regex:" {
                inRegex = true
                regexDelim = ch
                current.append(ch)
                i = s.index(after: i)
                continue
            }
            if inRegex {
                current.append(ch)
                if ch == "\\" && s.index(after: i) < s.endIndex {
                    i = s.index(after: i)
                    current.append(s[i])
                } else if ch == regexDelim {
                    inRegex = false
                }
                i = s.index(after: i)
                continue
            }
            if ch == "|" {
                let t = current.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { out.append(t) }
                current = ""
            } else {
                current.append(ch)
            }
            i = s.index(after: i)
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { out.append(last) }
        return out
    }

    private static func splitRuleNameAndParam(_ rule: String) -> (String, String?) {
        guard let colon = rule.firstIndex(of: ":") else { return (rule, nil) }
        return (String(rule[..<colon]), String(rule[rule.index(after: colon)...]))
    }

    private static func stripRegexDelimiters(_ raw: String) -> String {
        if raw.count >= 2, let first = raw.first, first == "/" || first == "#" || first == "~",
           let lastDelim = raw.lastIndex(of: first), lastDelim > raw.startIndex {
            return String(raw[raw.index(after: raw.startIndex)..<lastDelim])
        }
        return raw
    }

    private static func expandFieldPattern(_ pattern: String, in data: [String: LynValue]) -> [(field: String, exists: Bool, value: LynValue)] {
        if !pattern.contains("*") {
            if let v = getDotValue(in: data, path: pattern) {
                return [(pattern, true, v)]
            }
            return [(pattern, false, .null)]
        }
        let segments = pattern.split(separator: ".").map(String.init)
        var results: [(String, Bool, LynValue)] = []
        expandRecursive(prefix: [], segments: segments, current: .object(data), results: &results)
        return results
    }

    private static func expandRecursive(prefix: [String], segments: [String], current: LynValue, results: inout [(String, Bool, LynValue)]) {
        guard let head = segments.first else {
            results.append((prefix.joined(separator: "."), true, current))
            return
        }
        let rest = Array(segments.dropFirst())
        if head == "*" {
            if case .array(let arr) = current {
                for (idx, item) in arr.enumerated() {
                    expandRecursive(prefix: prefix + [String(idx)], segments: rest, current: item, results: &results)
                }
            }
        } else {
            if case .object(let map) = current, let next = map[head] {
                expandRecursive(prefix: prefix + [head], segments: rest, current: next, results: &results)
            } else if rest.isEmpty {
                results.append(((prefix + [head]).joined(separator: "."), false, .null))
            }
        }
    }

    private static func getDotValue(in data: [String: LynValue], path: String) -> LynValue? {
        let parts = path.split(separator: ".").map(String.init)
        var curr: LynValue = .object(data)
        for p in parts {
            switch curr {
            case .object(let map):
                guard let next = map[p] else { return nil }
                curr = next
            case .array(let arr):
                guard let idx = Int(p), idx >= 0 && idx < arr.count else { return nil }
                curr = arr[idx]
            default:
                return nil
            }
        }
        return curr
    }

    private static func setDotValue(_ target: inout [String: LynValue], path: String, value: LynValue) {
        let parts = path.split(separator: ".").map(String.init)
        if parts.count == 1 {
            target[parts[0]] = value
            return
        }
        target[path] = value
    }
}

/// Global validation helper matching `phpeir` `validate($data, $rules)`.
public func validate(_ data: [String: LynValue], _ rules: [String: String]) throws -> [String: LynValue] {
    try Validator.validate(data, rules: rules)
}
