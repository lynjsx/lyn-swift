import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Fixed-window Rate Limiter (H-14):
/// - Bounded in-memory mode (`maxMemoryBuckets = 10_000`, evicting expired first, then oldest)
/// - Optional file-backed directory mode (`0700` directory with atomic writes)
/// - Keyed on trusted client IP or explicit param
public enum RateLimiter {
    public static let maxMemoryBuckets = 10_000

    public struct Result: Sendable {
        public let allowed: Bool
        public let limit: Int
        public let remaining: Int
        public let retryAfter: Int
    }

    private struct Bucket: Sendable {
        var hits: Int
        var resetAt: TimeInterval
    }

    private struct State {
        var buckets: [ExactText: Bucket] = [:]
        var insertionOrder: [ExactText] = []
        var directory: String?
    }

    private static let state = Locked(State())

    public static func reset() {
        state.withLock { st in
            st.buckets.removeAll()
            st.insertionOrder.removeAll()
            st.directory = nil
        }
    }

    public static func useDirectory(_ dir: String?) {
        if let d = dir {
            try? FilePermissions.ensurePrivateDirectory(d)
        }
        state.withLock { $0.directory = dir }
    }

    public static func bucketCount() -> Int {
        state.withLock { $0.buckets.count }
    }

    /// Attempts to consume 1 hit from `key` within `decaySeconds` window up to `maxAttempts`.
    public static func attempt(key: String, maxAttempts: Int, decaySeconds: Int) -> Result {
        let limit = max(1, maxAttempts)
        let window = max(1, decaySeconds)
        let now = Date().timeIntervalSince1970

        if let dir = state.withLock({ $0.directory }) {
            return attemptFileBacked(dir: dir, key: key, limit: limit, window: window, now: now)
        }

        let key = ExactText(key)
        return state.withLock { st in
            if var existing = st.buckets[key] {
                if existing.resetAt <= now {
                    existing = Bucket(hits: 1, resetAt: now + Double(window))
                    st.buckets[key] = existing
                    return Result(allowed: true, limit: limit, remaining: max(0, limit - 1), retryAfter: 0)
                }
                if existing.hits >= limit {
                    let retry = max(1, Int(ceil(existing.resetAt - now)))
                    return Result(allowed: false, limit: limit, remaining: 0, retryAfter: retry)
                }
                existing.hits += 1
                st.buckets[key] = existing
                return Result(allowed: true, limit: limit, remaining: max(0, limit - existing.hits), retryAfter: 0)
            }

            // Bounded memory eviction (H-14)
            if st.buckets.count >= maxMemoryBuckets {
                // 1. Evict expired buckets first
                var keptOrder: [ExactText] = []
                for k in st.insertionOrder {
                    if let b = st.buckets[k], b.resetAt > now {
                        keptOrder.append(k)
                    } else {
                        st.buckets.removeValue(forKey: k)
                    }
                }
                st.insertionOrder = keptOrder
                // 2. If still at cap, evict oldest
                while st.buckets.count >= maxMemoryBuckets, !st.insertionOrder.isEmpty {
                    let oldest = st.insertionOrder.removeFirst()
                    st.buckets.removeValue(forKey: oldest)
                }
            }

            st.buckets[key] = Bucket(hits: 1, resetAt: now + Double(window))
            st.insertionOrder.append(key)
            return Result(allowed: true, limit: limit, remaining: max(0, limit - 1), retryAfter: 0)
        }
    }

    /// How often `key` was used in its window, without using it.
    static func hits(key: String) -> Int {
        let now = Date().timeIntervalSince1970
        return state.withLock { st in
            if let dir = st.directory { return stored(path(dir, key), now)?.hits ?? 0 }
            return st.buckets[ExactText(key)].flatMap { $0.resetAt > now ? $0.hits : nil } ?? 0
        }
    }

    /// An address as limits count it: an IPv6 visitor has a /64 network of addresses to change between.
    static func addressKey(_ ip: String) -> String {
        var a = in6_addr()
        guard ip.contains(":"), inet_pton(AF_INET6, ip, &a) == 1 else { return ip }
        let b = withUnsafeBytes(of: &a) { Array($0) }
        if b[..<10].allSatisfy({ $0 == 0 }) {
            if b[10] == 0xff && b[11] == 0xff { return b[12...].map(String.init).joined(separator: ".") }
            if b[10...] == [0, 0, 0, 0, 0, 1] { return "::1" }
        }
        return b[..<8].map { String(format: "%02x", $0) }.joined() + "/64"
    }

    private static func path(_ dir: String, _ key: String) -> String { (dir as NSString).appendingPathComponent("rl_\(LynCrypto.sha256Hex(key)).json") }

    private static func stored(_ path: String, _ now: TimeInterval) -> (hits: Int, resetAt: TimeInterval)? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let obj = (try? LynValue.parseJSON(data))?.objectValue,
              let resetAt = obj["resetAt"]?.doubleValue, let hits = obj["hits"]?.intValue, resetAt > now else { return nil }
        return (hits, resetAt)
    }

    public static func clear(key: String) {
        state.withLock { st in
            st.buckets.removeValue(forKey: ExactText(key))
            st.insertionOrder.removeAll { $0 == ExactText(key) }
            if let dir = st.directory { try? FileManager.default.removeItem(atPath: path(dir, key)) }
        }
    }

    private static func attemptFileBacked(dir: String, key: String, limit: Int, window: Int, now: TimeInterval) -> Result {
        try? FilePermissions.ensurePrivateDirectory(dir)
        let path = path(dir, key)
        return state.withLock { _ in
            var (hits, resetAt) = stored(path, now) ?? (0, now + Double(window))
            if hits >= limit {
                let retry = max(1, Int(ceil(resetAt - now)))
                return Result(allowed: false, limit: limit, remaining: 0, retryAfter: retry)
            }
            hits += 1
            let payload = LynValue.object([("hits", .int(Int64(hits))), ("resetAt", .double(resetAt))]).toJSONData()
            try? FilePermissions.writePrivateFile(payload, to: path)
            return Result(allowed: true, limit: limit, remaining: max(0, limit - hits), retryAfter: 0)
        }
    }
}
