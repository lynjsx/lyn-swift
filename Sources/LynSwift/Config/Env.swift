import Foundation

/// Environment & `.env` loader with production detection (H-02), secret length validation (H-03),
/// and secret redaction for Lyn Studio (`Env.masked()`).
public enum Env {
    public static let minSecretBytes = 32

    private struct State {
        var loaded: [String: String] = [:]
        var overrides: [String: String?] = [:]
        var problem: LynFrameworkError?
    }

    private static let state = Locked(State())

    private static let sensitiveSubstrings = [
        "SECRET", "KEY", "PASSWORD", "PASS", "TOKEN", "AUTH", "PRIVATE", "CREDENTIAL", "DSN", "WEBHOOK"
    ]

    /// Why a `.env` that is there couldn't be read, or nil. Commands and servers stop with it, and until then the app counts
    /// as production: the file may say so.
    public static var problem: Error? { state.withLock { $0.problem } }
    static func checkFile() throws { if let p = problem { throw p } }

    /// Loads a `.env` file into the Env store (supports BOM, `export`, multiline quotes, escapes, `${VAR:-fallback}`).
    /// A file that isn't there has no values; one that is there and can't be read is a `problem`.
    @discardableResult
    public static func load(_ path: String, overrideExisting: Bool = false) -> [String: String] {
        guard (try? FileManager.default.attributesOfItem(atPath: path)) != nil else { return [:] }
        let parsed: [String: String]
        do {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { throw LynFrameworkError("this program may not read it, or it isn't a file") }
            guard let raw = text(data) else { throw LynFrameworkError("it isn't text in UTF-8 (UTF-16? Save it as UTF-8)") }
            var open: Int?
            parsed = parse(raw, open: &open)
            if let open { throw LynFrameworkError("the quote that line \(open) opens isn't closed there, so what the lines after it say isn't known") }
        } catch {
            let problem = LynFrameworkError("Can't read \(path): \(error.localizedDescription). Nothing starts without it: it may say that this is production")
            state.withLock { $0.problem = problem }
            return [:]
        }
        state.withLock { st in
            for (k, v) in parsed {
                if overrideExisting || st.loaded[k] == nil {
                    st.loaded[k] = v
                }
            }
        }
        return parsed
    }

    /// The bytes as text. A line that isn't UTF-8 is read as Latin-1, so that no value is cut or changed. Nil for other text.
    private static func text(_ data: Data) -> String? {
        if data.contains(0) { return nil }
        if let all = String(data: data, encoding: .utf8) { return all }
        return data.split(separator: 10, omittingEmptySubsequences: false)
            .map { String(data: $0, encoding: .utf8) ?? String(String.UnicodeScalarView($0.map { UnicodeScalar($0) })) }.joined(separator: "\n")
    }

    /// Parses `.env` content into key-value pairs. `${NAME}` is what the program was started with, or else the file's value,
    /// also when it stands further down.
    public static func parse(_ rawContent: String) -> [String: String] {
        var open: Int?
        return parse(rawContent, open: &open)
    }

    /// - open: the line of a quote that isn't closed, or only by one that belongs to a later line
    private static func parse(_ rawContent: String, open: inout Int?) -> [String: String] {
        var content = rawContent.replacingOccurrences(of: "\r\n", with: "\n")
        if content.hasPrefix("\u{FEFF}") {
            content.removeFirst()
        }
        var result: [String: String] = [:]
        var plain: Set<String> = [] // (in single quotes: `${…}` is text)
        let chars = Array(content)
        var i = 0

        func skipSpaces() {
            while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        }
        func skipLine() {
            while i < chars.count && chars[i] != "\n" { i += 1 }
            if i < chars.count && chars[i] == "\n" { i += 1 }
        }

        while i < chars.count {
            skipSpaces()
            if i >= chars.count { break }
            if chars[i] == "\n" || chars[i] == "\r" { i += 1; continue }
            if chars[i] == "#" { skipLine(); continue }

            // Read key (optionally prefixed with "export ")
            let lineStart = i
            var keyChars: [Character] = []
            while i < chars.count && chars[i] != "=" && chars[i] != "\n" && chars[i] != "\r" {
                keyChars.append(chars[i])
                i += 1
            }
            if i >= chars.count || chars[i] != "=" {
                skipLine()
                continue
            }
            i += 1 // '='
            var key = String(keyChars).trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("export ") {
                key = String(key.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
            if key.isEmpty || lineStart < 0 { skipLine(); continue }

            skipSpaces()
            var value = ""
            let isPlain = i < chars.count && chars[i] == "'"
            let valueStart = i
            /// Goes to the next line, from behind the value's closing quote (or from the end, when there is none).
            func endQuoted(_ quote: Character) {
                let closed = i < chars.count && chars[i] == quote
                if closed { i += 1 }
                skipSpaces()
                let rest = i < chars.count && chars[i] != "\n" && chars[i] != "\r" && chars[i] != "#"
                if open == nil, !closed || rest && chars[valueStart..<i].contains("\n") { open = chars[..<valueStart].count { $0 == "\n" } + 1 }
                skipLine()
            }
            if i < chars.count && chars[i] == "\"" {
                i += 1
                while i < chars.count && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < chars.count {
                        let next = chars[i + 1]
                        i += 2
                        switch next {
                        case "n": value.append("\n")
                        case "r": value.append("\r")
                        case "t": value.append("\t")
                        case "\"": value.append("\"")
                        case "\\": value.append("\\")
                        case "$": value.append("$")
                        default: value.append(next)
                        }
                    } else {
                        value.append(chars[i])
                        i += 1
                    }
                }
                endQuoted("\"")
            } else if i < chars.count && chars[i] == "'" {
                i += 1
                while i < chars.count && chars[i] != "'" {
                    value.append(chars[i])
                    i += 1
                }
                endQuoted("'")
            } else {
                var valChars: [Character] = []
                while i < chars.count && chars[i] != "\n" && chars[i] != "\r" {
                    if chars[i] == "#" && (valChars.isEmpty || valChars.last == " " || valChars.last == "\t") {
                        skipLine()
                        break
                    }
                    valChars.append(chars[i])
                    i += 1
                }
                if i < chars.count && (chars[i] == "\n" || chars[i] == "\r") { i += 1 }
                value = String(valChars).trimmingCharacters(in: .whitespaces)
            }
            result[key] = value
            if isPlain { plain.insert(key) } else { plain.remove(key) }
        }
        return Dictionary(uniqueKeysWithValues: result.map { ($0, plain.contains($0) ? $1 : interpolate($1, in: result, plain, visiting: [$0])) })
    }

    private static func interpolate(_ value: String, in map: [String: String], _ plain: Set<String>, visiting: Set<String>) -> String {
        guard value.contains("${") else { return value }
        var out = ""
        let chars = Array(value)
        var i = 0
        while i < chars.count {
            if chars[i] == "$" && i + 1 < chars.count && chars[i + 1] == "{" {
                var j = i + 2
                while j < chars.count && chars[j] != "}" { j += 1 }
                if j < chars.count && chars[j] == "}" {
                    let expr = String(chars[(i + 2)..<j])
                    let parts = expr.components(separatedBy: ":-")
                    let name = parts[0]
                    let fallback = parts.count > 1 ? parts.dropFirst().joined(separator: ":-") : ""
                    var found = ProcessInfo.processInfo.environment[name]
                    if found == nil, !visiting.contains(name), let own = map[name] { found = plain.contains(name) ? own : interpolate(own, in: map, plain, visiting: visiting.union([name])) }
                    out.append(found.flatMap { $0.isEmpty ? nil : $0 } ?? fallback)
                    i = j + 1
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    /// Sets an in-process override (useful for tests & CLI runners).
    public static func set(_ key: String, _ value: String?) {
        state.withLock { $0.overrides[key] = value }
    }

    /// Clears loaded `.env` and test overrides.
    public static func reset() {
        state.withLock {
            $0.loaded.removeAll()
            $0.overrides.removeAll()
            $0.problem = nil
        }
    }

    /// Reads an environment value: overrides -> process environment -> loaded `.env` -> default. What a program is started
    /// with wins over the file, so `APP_ENV=production ./app` is production whatever `.env` says.
    public static func get(_ key: String, default defaultValue: String? = nil) -> String? {
        let found: String? = state.withLock { st in
            if let ov = st.overrides[key] {
                return ov
            }
            return ProcessInfo.processInfo.environment[key] ?? st.loaded[key]
        }
        if let v = found {
            return v
        }
        return defaultValue
    }

    public static func bool(_ key: String, default defaultValue: Bool = false) -> Bool {
        guard let raw = get(key)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return defaultValue
        }
        switch raw {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return defaultValue
        }
    }

    public static func int(_ key: String, default defaultValue: Int = 0) -> Int {
        guard let raw = get(key)?.trimmingCharacters(in: .whitespacesAndNewlines), let n = Int(raw) else {
            return defaultValue
        }
        return n
    }

    /// Names of an environment in which somebody develops or tests, and those of production, in any case of the letters
    private static let development = ["development", "dev", "local", "test", "testing"], production = ["production", "prod"]

    /// Production detection (H-02): what the first of `LYN_ENV` and `APP_ENV` says that isn't empty, in what the program was
    /// started with and then in `.env`. A name that isn't one of development, dev, local, test and testing counts as production
    /// (`staging`, or a misspelled `prodution`), and a line on standard error says so once. Without a name it is development,
    /// unless there is a `.env` that can't be read: it may say that this is production.
    public static func isProduction() -> Bool {
        guard let stage = stage() else { return problem != nil || isProductionByDefault.current }
        if development.contains(stage.name.lowercased()) { return false }
        if let note = unknownStage(stage), saidUnknown.withLock({ let isNew = $0 != note; $0 = note; return isNew }), !CommandLine.arguments.contains("--supervised") { // (`lyns serve` said it)
            Terminal.error("[lyn] \(note)\n")
        }
        return true
    }
    /// In a program that `lyns build` made: it was built for that
    static let isProductionByDefault = Locked(false)
    private static let saidUnknown = Locked<String?>(nil)

    /// What to tell the developer when this counts as production only because the name of the environment isn't known.
    static var unknownStage: String? { stage().flatMap(unknownStage) }
    /// The same, to put behind the message of a refusal.
    static var unknownStageNote: String { unknownStage.map { ". " + $0 } ?? "" }

    private static func unknownStage(_ stage: (key: String, name: String)) -> String? {
        if (development + production).contains(stage.name.lowercased()) { return nil }
        // (from outside, perhaps: no control characters, and not a whole file)
        let name = String(String.UnicodeScalarView(stage.name.unicodeScalars.prefix(60).map { (0x20...0x7E).contains($0.value) ? $0 : "?" }))
        return "\(stage.key)=\(name) counts as production. Where you develop, write local, development or test"
    }

    /// The variable that names the environment, and the name.
    private static func stage() -> (key: String, name: String)? {
        func said(_ key: String, _ value: String?) -> (key: String, name: String)? {
            let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (key, text)
        }
        let keys = ["LYN_ENV", "APP_ENV"], started = ProcessInfo.processInfo.environment
        return state.withLock { st in
            for key in keys { if let v = said(key, st.overrides[key] ?? nil) { return v } }
            for from in [started, st.loaded] {
                for key in keys where st.overrides[key] == nil { if let v = said(key, from[key]) { return v } }
            }
            return nil
        }
    }

    /// Enforces minimum 32-byte secret length in production (H-03). Never invents fallback secrets.
    public static func checkSecret(_ secret: String?, what: String) throws -> String {
        guard let s = secret, !s.isEmpty else {
            throw LynFrameworkError("\(what) is not configured (set APP_KEY or explicit secret)")
        }
        if isProduction() && s.utf8.count < minSecretBytes {
            throw LynFrameworkError("\(what) must be at least \(minSecretBytes) bytes in production")
        }
        return s
    }

    /// Returns all loaded `.env` + relevant `LYN_`/`APP_` vars with sensitive keys redacted for Lyn Studio.
    public static func masked() -> [(key: String, value: String, redacted: Bool)] {
        var combined: [String: String] = [:]
        for (k, v) in ProcessInfo.processInfo.environment where isOurs(k) {
            combined[k] = v
        }
        state.withLock { st in
            for (k, v) in st.loaded { combined[k] = ProcessInfo.processInfo.environment[k] ?? v }
            for (k, ov) in st.overrides {
                if let v = ov { combined[k] = v } else { combined.removeValue(forKey: k) }
            }
        }
        return combined.keys.sorted().map { key in
            let val = combined[key] ?? ""
            let sensitive = isSecretKey(key)
            if val.isEmpty {
                return (key, "(empty)", sensitive)
            }
            return (key, sensitive ? "••••••••" : val, sensitive)
        }
    }

    /// The same variables as `masked()` for Studio's `.env` view, but a secret's value has only its middle hidden
    /// (`sk_l••••••••3f9a`) and `masked` says so. The full value is only sent when asked for, through `loaded(_:)`.
    public static func partlyMasked() -> [(key: String, value: String, masked: Bool)] {
        masked().map { item in
            let full = get(item.key) ?? ""
            guard isSecretKey(item.key) && !full.isEmpty else { return (item.key, item.value, false) }
            return (item.key, maskMiddle(full), true)
        }
    }

    /// Hides the middle of a value, keeping a few characters at each end so two values can be told apart. Values
    /// under 8 characters are hidden whole, so the ends never give most of them away. Counts characters, not bytes.
    public static func maskMiddle(_ value: String) -> String {
        let chars = Array(value)
        if chars.count < 8 { return "••••••••" }
        let keep = chars.count >= 16 ? 4 : 2
        return String(chars.prefix(keep)) + "••••••••" + String(chars.suffix(keep))
    }

    /// The value Studio shows for a variable that was loaded from a `.env` file (or set in-process), or nil for one
    /// that only the process environment has.
    public static func loaded(_ key: String) -> String? {
        let known = state.withLock { st in st.loaded[key] != nil || (st.overrides[key] ?? nil) != nil }
        return known ? get(key) : nil
    }

    /// The settings whose values are secret, for `Mask`: all of .env's, and of the program's own environment those that
    /// `masked()` lists too.
    static func secrets() -> [(key: String, value: String)] {
        let started = ProcessInfo.processInfo.environment
        return state.withLock { st in
            var all = started.filter { k, _ in isOurs(k) || st.loaded[k] != nil }.map { ($0.key, $0.value) } + st.loaded.map { ($0.key, $0.value) }
            for (k, v) in st.overrides { if let v { all.append((k, v)) } }
            return all.filter { isSecretKey($0.0) }
        }
    }
    private static func isOurs(_ key: String) -> Bool { ["LYN_", "APP_", "DB_", "MAIL_", "S3_"].contains(where: key.hasPrefix) }

    /// Whether Studio hides the value of this key.
    public static func isSecretKey(_ key: String) -> Bool {
        let upper = key.uppercased()
        return sensitiveSubstrings.contains { upper.contains($0) }
    }
}

/// Global `.env` helper matching `phpeir`'s `env()`.
public func env(_ key: String, _ defaultValue: String = "") -> String {
    Env.get(key, default: defaultValue) ?? defaultValue
}

/// Hierarchical dot-notation application configuration store (`Config::get('a.b')`).
public enum Config {
    private static let store = Locked<OrderedMap>(OrderedMap())

    public static func reset() {
        store.withLock { $0 = OrderedMap() }
    }

    public static func load(_ dict: [String: LynValue]) {
        store.withLock { $0 = OrderedMap(dict) }
    }

    public static func merge(_ dict: [String: LynValue]) {
        store.withLock { st in
            for (k, v) in dict { st[k] = v }
        }
    }

    public static func set(_ dotPath: String, _ value: LynValue) {
        let parts = dotPath.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return }
        store.withLock { st in
            st = setNested(st, parts: parts, value: value)
        }
    }

    private static func setNested(_ map: OrderedMap, parts: [String], value: LynValue) -> OrderedMap {
        var copy = map
        let head = parts[0]
        if parts.count == 1 {
            copy[head] = value
            return copy
        }
        let existing = copy[head]?.objectValue ?? OrderedMap()
        copy[head] = .object(setNested(existing, parts: Array(parts.dropFirst()), value: value))
        return copy
    }

    public static func get(_ dotPath: String, default defaultValue: LynValue = .null) -> LynValue {
        let parts = dotPath.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return defaultValue }
        return store.withLock { st in
            var curr: LynValue = .object(st)
            for p in parts {
                guard let next = curr[p] else { return defaultValue }
                curr = next
            }
            return curr
        }
    }

    public static func has(_ dotPath: String) -> Bool {
        let parts = dotPath.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return false }
        return store.withLock { st in
            var curr: LynValue = .object(st)
            for p in parts {
                guard let next = curr[p] else { return false }
                curr = next
            }
            return true
        }
    }
}

public func config(_ dotPath: String, _ defaultValue: LynValue = .null) -> LynValue {
    Config.get(dotPath, default: defaultValue)
}
