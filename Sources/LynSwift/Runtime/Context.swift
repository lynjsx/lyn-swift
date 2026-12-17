import Foundation

/// Shared request-wide & cross-island Context store with access policies
/// (`serverOnly`, `allow` globs, `guard` closures, `readonly`, `strict`).
public enum Context {
    public struct Policy: Sendable {
        public let serverOnly: Bool
        public let allow: [String]
        public let guardFn: (@Sendable (String) -> Bool)?
        public let readonly: Bool

        public init(
            serverOnly: Bool = false,
            allow: [String] = [],
            guardFn: (@Sendable (String) -> Bool)? = nil,
            readonly: Bool = false
        ) {
            self.serverOnly = serverOnly
            self.allow = allow
            self.guardFn = guardFn
            self.readonly = readonly
        }
    }

    private struct State {
        var values: [String: LynValue] = [:]
        var resolvers: [String: @Sendable () throws -> LynValue] = [:]
        var policies: [String: Policy] = [:]
        var strictMode: Bool = false
    }

    private static let state = Locked(State())
    /// What this request set or computed: one visitor's values are not the next one's
    private static let mine = PerRequest<[String: LynValue]>([:])
    static func clearRequest() { mine.clear() }

    public static func strict(_ enabled: Bool) {
        state.withLock { $0.strictMode = enabled }
    }

    public static func isStrict() -> Bool {
        state.withLock { $0.strictMode }
    }

    public static func set(
        _ key: String,
        _ value: LynValue,
        serverOnly: Bool = false,
        allow: [String] = [],
        guard guardFn: (@Sendable (String) -> Bool)? = nil,
        readonly: Bool = false
    ) {
        state.withLock { st in
            if RequestScope.isActive { mine.current[key] = value } else { st.values[key] = value }
            st.policies[key] = Policy(serverOnly: serverOnly, allow: allow, guardFn: guardFn, readonly: readonly)
        }
    }

    public static func define(
        _ key: String,
        serverOnly: Bool = false,
        allow: [String] = [],
        guard guardFn: (@Sendable (String) -> Bool)? = nil,
        readonly: Bool = false,
        resolver: @escaping @Sendable () throws -> LynValue
    ) {
        state.withLock { st in
            st.resolvers[key] = resolver
            st.policies[key] = Policy(serverOnly: serverOnly, allow: allow, guardFn: guardFn, readonly: readonly)
        }
    }

    public static func has(_ key: String) -> Bool {
        mine.current[key] != nil || state.withLock { $0.values[key] != nil || $0.resolvers[key] != nil }
    }

    public static func isReadonly(_ key: String) -> Bool {
        state.withLock { $0.policies[key]?.readonly ?? false }
    }

    public static func canAccess(_ key: String, component: String = "", forBrowser: Bool = false) -> Bool {
        do {
            try assertAccess(key, component: component, forBrowser: forBrowser)
            return true
        } catch {
            return false
        }
    }

    public static func assertAccess(_ key: String, component: String = "", forBrowser: Bool = false) throws {
        let (policy, knownKeys, strictMode, exists) = state.withLock { st in
            (st.policies[key], Array(Set(st.values.keys).union(st.resolvers.keys)).sorted(), st.strictMode, st.values[key] != nil || st.resolvers[key] != nil || mine.current[key] != nil)
        }
        if strictMode && !exists {
            var hint = ""
            if let closest = knownKeys.min(by: { levenshteinDistance($0, key) < levenshteinDistance($1, key) }),
               levenshteinDistance(closest, key) <= 2 {
                hint = " Did you mean '\(closest)'?"
            }
            throw RpcError("Context key '\(key)' is not defined (strict mode enabled).\(hint)", status: 400)
        }
        guard let policy else { return }
        if forBrowser && policy.serverOnly {
            throw RpcError("Context key '\(key)' is server-only and cannot be exposed to the browser.", status: 403)
        }
        if !policy.allow.isEmpty {
            let cleanComp = component.trimmingCharacters(in: CharacterSet(charactersIn: "\\")).lowercased()
            let allowed = policy.allow.contains { pattern in
                globMatches(pattern: pattern.trimmingCharacters(in: CharacterSet(charactersIn: "\\")).lowercased(), value: cleanComp)
            }
            if !allowed {
                throw RpcError("Component '\(component)' is not allowed to access context '\(key)'.", status: 403)
            }
        }
        if let guardFn = policy.guardFn {
            if !guardFn(component) {
                throw RpcError("Access denied to context '\(key)' by guard policy.", status: 403)
            }
        }
    }

    /// Reads a context value on the server (`forBrowser: false`).
    public static func get(_ key: String, default defaultValue: LynValue = .null, component: String = "") throws -> LynValue {
        try resolve(key, defaultValue: defaultValue, component: component, forBrowser: false)
    }

    /// Reads a context value for browser-bound `context("key", default)` (`forBrowser: true`).
    public static func use(_ key: String, default defaultValue: LynValue = .null, component: String = "") throws -> LynValue {
        try resolve(key, defaultValue: defaultValue, component: component, forBrowser: true)
    }

    private static func resolve(_ key: String, defaultValue: LynValue, component: String, forBrowser: Bool) throws -> LynValue {
        try assertAccess(key, component: component, forBrowser: forBrowser)
        if let v = mine.current[key] { return v }
        let (existing, resolver) = state.withLock { ($0.values[key], $0.resolvers[key]) }
        if let existing { return existing }
        if let resolver {
            let computed = try resolver()
            if RequestScope.isActive { mine.current[key] = computed } else { state.withLock { $0.values[key] = computed } }
            return computed
        }
        return defaultValue
    }

    public static func forget(_ key: String) {
        mine.current[key] = nil
        state.withLock { st in
            st.values.removeValue(forKey: key)
            st.resolvers.removeValue(forKey: key)
            st.policies.removeValue(forKey: key)
        }
    }

    /// Clears per-request values while keeping `define()` resolvers and policies.
    public static func reset() {
        mine.clear()
        state.withLock { $0.values.removeAll() }
    }

    /// Clears everything including definitions and strict mode (for tests).
    public static func resetAll() {
        mine.clear()
        state.withLock { $0 = State() }
    }

    /// Returns browser-safe snapshot for Lyn Studio profiler (omitting `serverOnly` keys).
    public static func snapshot() -> [String: LynValue] {
        state.withLock { st in
            var out: [String: LynValue] = [:]
            for (k, v) in st.values.merging(mine.current, uniquingKeysWith: { $1 }) {
                if st.policies[k]?.serverOnly == true { continue }
                out[k] = v
            }
            return out
        }
    }

    private static func globMatches(pattern: String, value: String) -> Bool {
        if pattern == "*" { return true }
        let escaped = NSRegularExpression.escapedPattern(for: pattern).replacingOccurrences(of: "\\*", with: ".*")
        guard let rx = try? NSRegularExpression(pattern: "^\(escaped)$", options: [.caseInsensitive]) else {
            return false
        }
        return rx.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
    }
}
