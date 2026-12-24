import Foundation

/// Cache store protocol supporting TTLs and tag invalidation.
public protocol CacheStoreProtocol: Sendable {
    func get(_ key: String) -> LynValue?
    func put(_ key: String, _ value: LynValue, ttlSeconds: Int?)
    func forget(_ key: String)
    func flush()
}

/// What a cache keeps under a key, without the value.
public struct CacheEntry: Sendable, Equatable {
    public let key: String
    public let bytes: Int
    /// Seconds since 1970, or nil for one that stays
    public let expiresAt: Int64?

    public init(key: String, bytes: Int, expiresAt: Int64?) { self.key = key; self.bytes = bytes; self.expiresAt = expiresAt }
}

/// A store that can say what it keeps: Lyn Studio lists the keys.
public protocol CacheListing {
    /// Some of what the store keeps, at most `limit`.
    func entries(limit: Int) throws -> [CacheEntry]
}

/// A store that can fail to forget: Lyn Studio says so. (`forget` and `flush` hide it from the app.)
protocol CacheDropping {
    func drop(_ key: String) throws
    func dropAll() throws
}

/// Thread-safe in-memory cache with TTL expiry and tag flushing.
public final class MemoryCache: CacheStoreProtocol, CacheListing, @unchecked Sendable {
    private struct Entry {
        let value: LynValue
        let expiresAt: TimeInterval?
    }
    private struct State {
        var entries: [ExactText: Entry] = [:]
        var tags: [ExactText: Set<ExactText>] = [:]
    }
    private let state = Locked(State())

    public init() {}

    public func get(_ key: String) -> LynValue? {
        let now = Date().timeIntervalSince1970
        return state.withLock { st in
            guard let entry = st.entries[ExactText(key)] else { return nil }
            if let exp = entry.expiresAt, exp <= now {
                st.entries.removeValue(forKey: ExactText(key))
                return nil
            }
            return entry.value
        }
    }

    public func put(_ key: String, _ value: LynValue, ttlSeconds: Int? = nil) {
        let exp = ttlSeconds.map { Date().timeIntervalSince1970 + Double(max(1, $0)) }
        state.withLock { $0.entries[ExactText(key)] = Entry(value: value, expiresAt: exp) }
    }

    public func putTagged(_ key: String, _ value: LynValue, tags: [String], ttlSeconds: Int? = nil) {
        let exp = ttlSeconds.map { Date().timeIntervalSince1970 + Double(max(1, $0)) }
        state.withLock { st in
            st.entries[ExactText(key)] = Entry(value: value, expiresAt: exp)
            for t in tags { st.tags[ExactText(t), default: []].insert(ExactText(key)) }
        }
    }

    public func flushTag(_ tag: String) {
        state.withLock { st in
            guard let keys = st.tags.removeValue(forKey: ExactText(tag)) else { return }
            for k in keys { st.entries.removeValue(forKey: k) }
        }
    }

    public func forget(_ key: String) {
        _ = state.withLock { $0.entries.removeValue(forKey: ExactText(key)) }
    }

    public func entries(limit: Int) -> [CacheEntry] {
        let now = Date().timeIntervalSince1970
        return state.withLock { st in
            st.entries.filter { ($0.value.expiresAt ?? .infinity) > now }.keys.sorted { $0.text < $1.text }.prefix(limit).map { key in
                CacheEntry(key: key.text, bytes: st.entries[key]!.value.toJSONData().count, expiresAt: st.entries[key]!.expiresAt.map { Int64($0) })
            }
        }
    }

    public func flush() {
        state.withLock { st in
            st.entries.removeAll()
            st.tags.removeAll()
        }
    }
}

/// File-backed cache using `0700` dir and `0600` atomic files (H-30).
public final class FileCache: CacheStoreProtocol, CacheListing, CacheDropping, @unchecked Sendable {
    public let directory: String
    private let lock = NSRecursiveLock()

    public init(directory: String) {
        self.directory = directory
        try? FilePermissions.ensurePrivateDirectory(directory)
    }

    private func filePath(for key: String) -> String {
        (directory as NSString).appendingPathComponent("cache_\(LynCrypto.sha256Hex(key)).json")
    }

    public func get(_ key: String) -> LynValue? {
        lock.lock(); defer { lock.unlock() }
        let path = filePath(for: key)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let parsed = try? LynValue.parseJSON(data),
              let obj = parsed.objectValue
        else { return nil }
        if let exp = obj["exp"]?.doubleValue, exp <= Date().timeIntervalSince1970 {
            try? FileManager.default.removeItem(atPath: path)
            return nil
        }
        return obj["val"]
    }

    public func put(_ key: String, _ value: LynValue, ttlSeconds: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        var map = OrderedMap([("val", value), ("key", .string(key))])
        if let ttl = ttlSeconds {
            map["exp"] = .double(Date().timeIntervalSince1970 + Double(max(1, ttl)))
        }
        try? FilePermissions.writePrivateFile(LynValue.object(map).toJSONData(), to: filePath(for: key))
    }

    public func forget(_ key: String) { try? drop(key) }

    func drop(_ key: String) throws {
        lock.lock(); defer { lock.unlock() }
        try remove(filePath(for: key))
    }
    private func remove(_ path: String) throws {
        if unlink(path) != 0 && errno != ENOENT { throw LynFrameworkError("The cache's file wasn't deleted: \(String(cString: strerror(errno)))") }
    }

    public func entries(limit: Int) throws -> [CacheEntry] {
        lock.lock(); defer { lock.unlock() }
        var out: [CacheEntry] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: directory).sorted() where name.hasPrefix("cache_") && name.hasSuffix(".json") {
            if out.count == limit { break }
            guard let data = FileManager.default.contents(atPath: (directory as NSString).appendingPathComponent(name)), let entry = try? LynValue.parseJSON(data) else { continue }
            let expires = entry["exp"]?.doubleValue
            if let expires, expires <= Date().timeIntervalSince1970 { continue }
            // (files that an older version wrote don't say their key)
            out.append(CacheEntry(key: entry["key"]?.stringValue ?? name, bytes: data.count, expiresAt: expires.map { Int64($0) }))
        }
        return out.sorted { $0.key < $1.key }
    }

    public func flush() { try? dropAll() }

    func dropAll() throws {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: directory) else { return }
        var failed: (any Error)?
        for item in try FileManager.default.contentsOfDirectory(atPath: directory) where item.hasPrefix("cache_") && item.hasSuffix(".json") {
            do { try remove((directory as NSString).appendingPathComponent(item)) } catch { failed = error } // (the others go)
        }
        if let failed { throw failed }
    }
}

/// A small Redis (or Valkey) client: `RedisCache`, `RedisSessions` and `RedisLiveTransport` use it. It keeps one
/// connection open and opens another when that one fails.
public final class RedisResp2Client: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    public let username: String?
    public let password: String?
    public let db: Int
    public let tls: Bool
    public let caFile: String?
    private let lock = NSRecursiveLock()
    private var open: Connection?
    private var lastUse = Date.distantPast

    /// tls: encrypt the connection. caFile: a PEM file with the CA that signed the server's certificate, when this
    /// Mac doesn't trust it by itself.
    public init(host: String = "127.0.0.1", port: UInt16 = 6379, password: String? = nil, db: Int = 0, username: String? = nil, tls: Bool = false, caFile: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.db = db
        self.tls = tls
        self.caFile = caFile
    }

    /// `redis://[user:password@]host[:port][/database]`, or `rediss://...` for an encrypted connection.
    public convenience init(url: String, caFile: String? = nil) throws {
        guard let u = URLComponents(string: url), let scheme = u.scheme?.lowercased(), ["redis", "rediss"].contains(scheme), let host = u.host, !host.isEmpty,
              let port = UInt16(exactly: u.port ?? 6379), let db = u.path.count > 1 ? Int(u.path.dropFirst()) : 0, db >= 0
        else { throw LynFrameworkError("Not the address of a Redis: it looks like redis://:password@host:6379/0") } // (without the text: it may have the password)
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        self.init(host: bare, port: port, password: u.password, db: db, username: u.user.flatMap { $0.isEmpty ? nil : $0 }, tls: scheme == "rediss", caFile: caFile)
    }

    /// Length-prefixed RESP2 command encoder (immune to CRLF smuggling, H-08).
    public static func encodeCommand(_ args: [String]) -> Data {
        var out = "*\(args.count)\r\n"
        for arg in args {
            out += "$\(arg.utf8.count)\r\n\(arg)\r\n"
        }
        return Data(out.utf8)
    }

    public func command(_ args: [String], timeoutSeconds: Int = 5) throws -> LynValue {
        try send(args, timeoutSeconds: timeoutSeconds)
    }

    public func send(_ args: [String], timeoutSeconds: Int = 5) throws -> LynValue {
        lock.lock(); defer { lock.unlock() }
        // A server closes a connection that is idle for long, and that only shows at the next command
        if Date().timeIntervalSince(lastUse) > 30 { open = nil }
        let connection = try open ?? connect(timeoutSeconds)
        open = nil // until the answer is read to its end: after an error the rest of it could be taken for the next one
        try connection.write(Self.encodeCommand(args))
        let answer = try Self.value(connection)
        open = connection
        lastUse = Date()
        if case .failure(let message) = answer { throw LynFrameworkError("Redis error: \(message)") }
        return Self.plain(answer)
    }

    private func connect(_ timeoutSeconds: Int) throws -> Connection {
        let c = try Connection(host, port, timeoutSeconds: timeoutSeconds, name: "Redis")
        if tls { try c.startTls(caFile: caFile) }
        func ask(_ args: [String]) throws {
            try c.write(Self.encodeCommand(args))
            if case .failure(let message) = try Self.value(c) { throw LynFrameworkError("Redis error: \(message)") }
        }
        if let password, !password.isEmpty { try ask(["AUTH"] + (username.map { [$0] } ?? []) + [password]) }
        if db > 0 { try ask(["SELECT", String(db)]) }
        return c
    }

    private indirect enum Answer { case value(LynValue), failure(String), list([Answer]) }

    private static func plain(_ a: Answer) -> LynValue {
        switch a {
        case .value(let v): return v
        case .failure: return .null
        case .list(let items): return .array(items.map(plain))
        }
    }

    private static func value(_ c: Connection, depth: Int = 0) throws -> Answer {
        let line = try c.line()
        let rest = String(line.dropFirst())
        switch line.first {
        case "+": return .value(.string(rest))
        case "-": return .failure(rest)
        case ":": return .value(.int(Int64(rest) ?? 0))
        case "$":
            guard let length = Int(rest), length >= 0 else { return .value(.null) }
            let text = try c.bytes(length)
            _ = try c.bytes(2) // \r\n
            return .value(.string(String(decoding: text, as: UTF8.self)))
        case "*":
            guard let count = Int(rest), count >= 0 else { return .value(.null) }
            guard depth < 8 else { throw LynFrameworkError("Redis sent lists that are too deep") }
            var items: [Answer] = []
            for _ in 0..<count { items.append(try value(c, depth: depth + 1)) }
            return .list(items)
        default: throw LynFrameworkError("Redis sent an answer that isn't one")
        }
    }
}

/// Keeps values in Redis (or Valkey), for an app on several servers. Every key starts with `prefix`, and `flush()`
/// deletes only those. When Redis can't be reached there is nothing in the cache: pages get slower, and the log says why.
public final class RedisCache: CacheStoreProtocol, CacheListing, CacheDropping, @unchecked Sendable {
    private let redis: RedisResp2Client
    private let prefix: String

    public init(_ redis: RedisResp2Client, prefix: String) throws {
        guard !prefix.isEmpty else { throw LynFrameworkError("RedisCache needs a prefix, such as \"shop:\": without one, flush() could delete what others keep there") }
        self.redis = redis
        self.prefix = prefix
    }

    /// `redis://:password@10.0.0.5:6379/0`, or `rediss://...` for an encrypted connection.
    public convenience init(url: String, prefix: String, caFile: String? = nil) throws {
        try self.init(RedisResp2Client(url: url, caFile: caFile), prefix: prefix)
    }

    private func ask(_ args: [String]) -> LynValue? {
        do { return try redis.command(args) } catch {
            ErrorLog.report(error, at: "the cache")
            return nil
        }
    }

    public func get(_ key: String) -> LynValue? {
        ask(["GET", prefix + key])?.stringValue.flatMap { try? LynValue.parseJSON($0) }
    }

    public func put(_ key: String, _ value: LynValue, ttlSeconds: Int? = nil) {
        _ = ask(["SET", prefix + key, value.toJSONString()] + (ttlSeconds.map { ["EX", String(max(1, $0))] } ?? []))
    }

    public func forget(_ key: String) { _ = ask(["DEL", prefix + key]) }
    func drop(_ key: String) throws { _ = try redis.command(["DEL", prefix + key]) }

    private var pattern: String { prefix.unicodeScalars.map { "*?[]\\".unicodeScalars.contains($0) ? "\\\($0)" : String($0) }.joined() + "*" }

    public func entries(limit: Int) throws -> [CacheEntry] {
        var out: [CacheEntry] = [], seen: Set<ExactText> = [], cursor = "0"
        repeat {
            guard let part = try redis.command(["SCAN", cursor, "MATCH", pattern, "COUNT", "200"]).arrayValue, part.count == 2, let next = part[0].stringValue else { break }
            for key in (part[1].arrayValue ?? []).compactMap(\.stringValue) where key.startsExactly(with: prefix) && out.count < limit && seen.insert(ExactText(key)).inserted {
                let left = try redis.command(["TTL", key]).int64Value ?? -2
                if left == -2 { continue } // (gone meanwhile)
                out.append(CacheEntry(key: String(decoding: key.utf8.dropFirst(prefix.utf8.count), as: UTF8.self), bytes: try redis.command(["STRLEN", key]).intValue ?? 0, expiresAt: left < 0 ? nil : Int64(Date().timeIntervalSince1970) + left))
            }
            cursor = next
        } while cursor != "0" && out.count < limit
        return out.sorted { $0.key < $1.key }
    }

    public func flush() { do { try dropAll() } catch { ErrorLog.report(error, at: "the cache") } }

    func dropAll() throws {
        var cursor = "0"
        repeat {
            guard let part = try redis.command(["SCAN", cursor, "MATCH", pattern, "COUNT", "500"]).arrayValue, part.count == 2, let next = part[0].stringValue else { return }
            let keys = (part[1].arrayValue ?? []).compactMap(\.stringValue).filter { $0.startsExactly(with: prefix) }
            if !keys.isEmpty { _ = try redis.command(["DEL"] + keys) }
            cursor = next
        } while cursor != "0"
    }
}

/// Global Cache facade (`Cache.get`/`put`/`remember`/`forget`/`flush`).
public enum Cache {
    private static let storeBox = Locked<any CacheStoreProtocol>(MemoryCache())

    public static func use(_ store: any CacheStoreProtocol) {
        storeBox.current = store
    }

    static var store: any CacheStoreProtocol { storeBox.current }

    public static func reset() {
        storeBox.current = MemoryCache()
    }

    public static func get(_ key: String) -> LynValue? {
        storeBox.current.get(key)
    }

    public static func put(_ key: String, _ value: LynValue, ttlSeconds: Int? = nil) {
        storeBox.current.put(key, value, ttlSeconds: ttlSeconds)
    }

    public static func remember(_ key: String, ttlSeconds: Int? = nil, compute: () throws -> LynValue) throws -> LynValue {
        if let existing = get(key) { return existing }
        let fresh = try compute()
        put(key, fresh, ttlSeconds: ttlSeconds)
        return fresh
    }

    public static func forget(_ key: String) {
        storeBox.current.forget(key)
    }

    public static func flush() {
        storeBox.current.flush()
    }
}
