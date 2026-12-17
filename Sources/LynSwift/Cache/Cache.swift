import Foundation
import Darwin

/// Cache store protocol supporting TTLs and tag invalidation.
public protocol CacheStoreProtocol: Sendable {
    func get(_ key: String) -> LynValue?
    func put(_ key: String, _ value: LynValue, ttlSeconds: Int?)
    func forget(_ key: String)
    func flush()
}

/// Thread-safe in-memory cache with TTL expiry and tag flushing.
public final class MemoryCache: CacheStoreProtocol, @unchecked Sendable {
    private struct Entry {
        let value: LynValue
        let expiresAt: TimeInterval?
    }
    private struct State {
        var entries: [String: Entry] = [:]
        var tags: [String: Set<String>] = [:]
    }
    private let state = Locked(State())

    public init() {}

    public func get(_ key: String) -> LynValue? {
        let now = Date().timeIntervalSince1970
        return state.withLock { st in
            guard let entry = st.entries[key] else { return nil }
            if let exp = entry.expiresAt, exp <= now {
                st.entries.removeValue(forKey: key)
                return nil
            }
            return entry.value
        }
    }

    public func put(_ key: String, _ value: LynValue, ttlSeconds: Int? = nil) {
        let exp = ttlSeconds.map { Date().timeIntervalSince1970 + Double(max(1, $0)) }
        state.withLock { $0.entries[key] = Entry(value: value, expiresAt: exp) }
    }

    public func putTagged(_ key: String, _ value: LynValue, tags: [String], ttlSeconds: Int? = nil) {
        let exp = ttlSeconds.map { Date().timeIntervalSince1970 + Double(max(1, $0)) }
        state.withLock { st in
            st.entries[key] = Entry(value: value, expiresAt: exp)
            for t in tags { st.tags[t, default: []].insert(key) }
        }
    }

    public func flushTag(_ tag: String) {
        state.withLock { st in
            guard let keys = st.tags.removeValue(forKey: tag) else { return }
            for k in keys { st.entries.removeValue(forKey: k) }
        }
    }

    public func forget(_ key: String) {
        _ = state.withLock { $0.entries.removeValue(forKey: key) }
    }

    public func flush() {
        state.withLock { st in
            st.entries.removeAll()
            st.tags.removeAll()
        }
    }
}

/// File-backed cache using `0700` dir and `0600` atomic files (H-30).
public final class FileCache: CacheStoreProtocol, @unchecked Sendable {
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
        var map = OrderedMap([("val", value)])
        if let ttl = ttlSeconds {
            map["exp"] = .double(Date().timeIntervalSince1970 + Double(max(1, ttl)))
        }
        try? FilePermissions.writePrivateFile(LynValue.object(map).toJSONData(), to: filePath(for: key))
    }

    public func forget(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(atPath: filePath(for: key))
    }

    public func flush() {
        lock.lock(); defer { lock.unlock() }
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for item in items where item.hasPrefix("cache_") && item.hasSuffix(".json") {
            try? FileManager.default.removeItem(atPath: (directory as NSString).appendingPathComponent(item))
        }
    }
}

/// Pure-Swift TCP RESP2 Redis client (used by both `RedisCache` and `RedisLiveTransport`, zero dependencies).
public final class RedisResp2Client: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    public let password: String?
    public let db: Int
    private let lock = NSRecursiveLock()

    public init(host: String = "127.0.0.1", port: UInt16 = 6379, password: String? = nil, db: Int = 0) {
        self.host = host
        self.port = port
        self.password = password
        self.db = db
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
        let fd = try connectSocket(timeoutSeconds: timeoutSeconds)
        defer { Darwin.close(fd) }

        if let pass = password, !pass.isEmpty {
            try writeAll(fd: fd, data: Self.encodeCommand(["AUTH", pass]))
            _ = try readRespValue(fd: fd)
        }
        if db > 0 {
            try writeAll(fd: fd, data: Self.encodeCommand(["SELECT", String(db)]))
            _ = try readRespValue(fd: fd)
        }
        try writeAll(fd: fd, data: Self.encodeCommand(args))
        return try readRespValue(fd: fd)
    }

    private func connectSocket(timeoutSeconds: Int) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let info = res else {
            throw LynFrameworkError("Redis DNS lookup failed for \(host):\(port)")
        }
        defer { freeaddrinfo(res) }

        let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard fd >= 0 else { throw LynFrameworkError("Redis socket creation failed") }
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else {
            Darwin.close(fd)
            throw LynFrameworkError("Redis connection failed to \(host):\(port)")
        }
        return fd
    }

    private func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { throw LynFrameworkError("Redis socket write failed") }
                sent += n
            }
        }
    }

    private func readLine(fd: Int32) throws -> String {
        var bytes: [UInt8] = []
        var ch: UInt8 = 0
        while true {
            let n = Darwin.recv(fd, &ch, 1, 0)
            if n <= 0 { throw LynFrameworkError("Redis unexpected EOF") }
            bytes.append(ch)
            if bytes.count >= 2 && bytes[bytes.count - 2] == 0x0D && bytes[bytes.count - 1] == 0x0A {
                return String(decoding: bytes.dropLast(2), as: UTF8.self)
            }
        }
    }

    private func readExact(fd: Int32, count: Int) throws -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: min(4096, max(1, count)))
        while out.count < count {
            let need = min(buf.count, count - out.count)
            let n = Darwin.recv(fd, &buf, need, 0)
            if n <= 0 { throw LynFrameworkError("Redis unexpected EOF") }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    private func readRespValue(fd: Int32) throws -> LynValue {
        let line = try readLine(fd: fd)
        guard let prefix = line.first else { return .null }
        let rest = String(line.dropFirst())
        switch prefix {
        case "+": return .string(rest)
        case "-": throw LynFrameworkError("Redis error: \(rest)")
        case ":": return .int(Int64(rest) ?? 0)
        case "$":
            let len = Int(rest) ?? -1
            if len < 0 { return .null }
            let payload = try readExact(fd: fd, count: len)
            _ = try readExact(fd: fd, count: 2) // trailing \r\n
            return .string(String(decoding: payload, as: UTF8.self))
        case "*":
            let count = Int(rest) ?? -1
            if count < 0 { return .null }
            var items: [LynValue] = []
            for _ in 0..<count { items.append(try readRespValue(fd: fd)) }
            return .array(items)
        default:
            return .string(line)
        }
    }
}

/// Global Cache facade (`Cache.get`/`put`/`remember`/`forget`/`flush`).
public enum Cache {
    private static let storeBox = Locked<any CacheStoreProtocol>(MemoryCache())

    public static func use(_ store: any CacheStoreProtocol) {
        storeBox.current = store
    }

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
