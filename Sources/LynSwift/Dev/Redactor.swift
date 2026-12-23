import Foundation

/// Takes the secrets out of what the profiler keeps of one request. A value under a sensitive name is masked, and then wherever
/// else the request has it: the URL, a header, an SQL binding, an error's text.
struct Redactor {
    static let mask = Mask.text
    /// A statement is kept up to this length
    private static let longestSql = 100_000
    private static let longestText = 16_384
    private static let words = ["password", "passwd", "pwd", "passphrase", "secret", "token", "apikey", "privatekey", "credential", "authorization", "creditcard", "cardnumber", "cvv"]
    private static let headers: Set<String> = ["cookie", "set-cookie", "authorization", "x-csrf-token", "x-api-key", "proxy-authorization"]

    /// The values masked so far
    private(set) var secrets: Set<String> = []
    /// The settings that are secret
    private let known = Mask.known()

    /// Whether a value of this name is a secret: apiKey, api_key and api-key are one name.
    static func isSensitive(_ name: String) -> Bool {
        let plain = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.isASCII && $0.properties.isAlphabetic || ("0"..."9").contains($0) })).lowercased()
        if words.contains(where: plain.contains) { return true }
        return plain.contains("ssn") && name.range(of: "(?<![A-Za-z])[sS][sS][nN](?![a-z])", options: .regularExpression) != nil // (not className)
    }

    // MARK: Learning

    mutating func remember(_ value: LynValue) {
        switch value {
        case .string(let s) where !s.isEmpty: secrets.insert(s)
        case .int, .double: if value.coercedString.count >= 4 { secrets.insert(value.coercedString) }
        case .array(let list): for v in list { remember(v) }
        case .object(let map): for (_, v) in map { remember(v) }
        default: break
        }
    }

    /// Remembers the values that have a sensitive name, at any depth.
    mutating func learn(_ value: LynValue, depth: Int = 0) {
        if depth > 12 { return }
        switch value {
        case .object(let map): for (k, v) in map { if Self.isSensitive(k) { remember(v) } else { learn(v, depth: depth + 1) } }
        case .array(let list): for v in list { learn(v, depth: depth + 1) }
        default: break
        }
    }

    // MARK: Masking

    /// Data as it is kept: secrets masked, long texts cut, lists and depth limited.
    func clean(_ value: LynValue, depth: Int = 0) -> LynValue {
        if depth > 6 { return .string("…") }
        switch value {
        case .object(let map):
            var out = OrderedMap()
            for (k, v) in map {
                if out.count == 100 { out["…"] = .string("(\(map.count - 100) more)"); break }
                out[k] = Self.isSensitive(k) ? .string(Self.mask) : clean(v, depth: depth + 1)
            }
            return .object(out)
        case .array(let list):
            return .array(list.prefix(100).map { clean($0, depth: depth + 1) } + (list.count > 100 ? [.string("… (\(list.count - 100) more)")] : []))
        case .string(let s): return .string(Self.cut(Mask.url(forget(s)), 1024, "…"))
        case .int, .double: return secrets.contains(value.coercedString) ? .string(Self.mask) : value.pageSafe
        default: return value
        }
    }

    /// The arguments of a call of a server function, by its parameters' names: the browser sends them by position.
    /// `parameters` gives them, or nil for a function that isn't known: then no text is kept.
    mutating func call(_ payload: LynValue, parameters: (String) -> [String]?) -> LynValue {
        guard case .object(var map) = payload else { return payload }
        if let batch = map["batch"]?.arrayValue {
            map["batch"] = .array(batch.map { call($0, parameters: parameters) })
            return .object(map)
        }
        guard let args = map["args"]?.arrayValue else { return payload }
        let names = map["fn"]?.stringValue.flatMap(parameters)
        map["args"] = .array(args.enumerated().map { i, value in
            let hide = names.map { $0.isEmpty ? false : Self.isSensitive($0[min(i, $0.count - 1)]) } ?? (value.stringValue != nil || value.arrayValue != nil || value.objectValue != nil)
            if !hide { return value }
            remember(value)
            return .string(Self.mask)
        })
        return .object(map)
    }

    /// A text without the values masked elsewhere, the addresses' passwords and the secret settings. (Not values so short
    /// that they are in every text.)
    func forget(_ text: String) -> String {
        var text = text
        for secret in secrets.filter({ $0.utf8.count >= 4 }).sorted(by: { $0.count > $1.count }) {
            let json = String(LynValue.string(secret).toJSONString().dropFirst().dropLast())
            let percent = secret.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? secret
            for form in Set([secret, percent, percent.replacingOccurrences(of: "%20", with: "+"), json, Html.escape(secret)]) where text.contains(form) {
                text = text.replacingOccurrences(of: form, with: Self.mask)
            }
        }
        return Mask.secrets(text, known: known)
    }
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Text that isn't parsed: JSON that is cut off or broken, a form or a URL's query, the parts of a multipart body, the
    /// fields of a page; and tokens and password hashes anywhere.
    ///
    /// More than its start isn't read: nobody sees the rest, and a visitor chooses how long it is.
    func text(_ given: String) -> String {
        var text = forget(Self.cut(given, Self.longestText, "…"))
        // "password": "abc, the end may be missing
        text = Self.replace(#"("((?:[^"\\]|\\.)*+)"\s*:\s*)(?:"(?:[^"\\]|\\.)*+"?|[^\s,}\]"\[{]+)"#, in: text) { $0.count > 2 && (Self.isSensitive($0[2]) || Mask.holdsSecret($0[0])) ? $0[1] + Self.mask : $0[0] }
        // "tokens": [... or "args": [...: where it ends isn't known, and arguments go by position. All that follows goes
        if let list = Self.matches(#""((?:[^"\\]|\\.)*+)"\s*:\s*[\[{]"#, in: text).first(where: { $0.groups[1] == "args" || Self.isSensitive($0.groups[1]) }) {
            text = String(text[..<list.range.upperBound]) + Self.mask
        }
        text = Self.replace(#"((?:^|[?&;\s])([^=&?;\s"<>]{1,200})=)[^&;\s"<>]+"#, in: text) { Self.isSensitive(Mask.decoded($0[2])) || Mask.holdsSecret(String($0[0].dropFirst($0[1].count))) ? $0[1] + Self.mask : $0[0] }
        text = Self.replace(#"(\bname="([^"]*)"[^\r\n]*(?:\r?\n[^\r\n]+)*\r?\n\r?\n)(?:(?!\r?\n--)[\s\S])+"#, in: text) { Self.isSensitive($0[2]) ? $0[1] + Self.mask : $0[0] }
        text = Self.replace(#"(\bname="([^"]*)"[^<>]*?\s(?:value|content)=")[^"]+"#, in: text) { Self.isSensitive($0[2]) ? $0[1] + Self.mask : $0[0] }
        return Self.replace(#"pbkdf2_sha256\$[^\s"'<>&]+|\$(?:2[abxy]|argon2id?)\$[^\s"'<>&]+|\beyJ[\w-]+\.[\w-]+\.[\w-]*"#, in: text) { _ in Self.mask }
    }

    /// (Referer and Location have URLs with tokens in them)
    func header(_ name: String, _ value: String) -> String {
        Self.headers.contains(name.lowercased()) || Self.isSensitive(name) ? Self.mask : text(value)
    }

    /// A statement as it is kept: the texts in it that are secret are gone, and what is too long is cut.
    func sql(_ sql: String) -> String { Mask.cut(forget(sql), Self.longestSql, "… (cut at 100,000 characters)") }

    /// A query's values: hidden when a column they are stored in or compared with is a sensitive one, or may be; when they
    /// are masked elsewhere; and password hashes.
    func bindings(_ sql: String, _ values: [LynValue], columns: (String) -> [String]) -> [LynValue] {
        if values.isEmpty { return [] }
        let names = SqlPlaceholders.columns(sql, count: values.count, tableColumns: columns)
        return zip(values, names).map { value, names in
            if value.isNull { return .null }
            if names.contains(where: Self.isSensitive) { return .string(Self.mask) }
            guard let s = value.stringValue else {
                if case .bool = value { return value }
                return secrets.contains(value.coercedString) ? .string(Self.mask) : value.pageSafe
            }
            return secrets.contains(s) || names.contains(SqlPlaceholders.unknown) ? .string(Self.mask) : .string(Self.cut(text(s), 1024, "…"))
        }
    }

    /// The first `count` bytes of a text, without half a character at the end.
    static func cut(_ text: String, _ count: Int, _ end: String) -> String {
        if text.utf8.count <= count { return text }
        var at = text.utf8.index(text.startIndex, offsetBy: count)
        while at.samePosition(in: text.unicodeScalars) == nil { at = text.utf8.index(before: at) }
        return String(text.unicodeScalars[..<at]) + end
    }

    // MARK: Regular expressions

    private static func matches(_ pattern: String, in text: String) -> [(range: Range<String.Index>, groups: [String])] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let range = Range(m.range, in: text) else { return nil }
            return (range, (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" })
        }
    }

    private static func replace(_ pattern: String, in text: String, _ with: ([String]) -> String) -> String {
        var out = "", at = text.startIndex
        for m in matches(pattern, in: text) {
            out += text[at..<m.range.lowerBound] + with(m.groups)
            at = m.range.upperBound
        }
        return out + text[at...]
    }
}
