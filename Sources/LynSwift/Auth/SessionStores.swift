import Foundation

/// What a session holds, as a store keeps it.
public struct SessionData: Sendable {
    public var data: [String: LynValue] = [:]
    public var flash: [String: LynValue] = [:]
    public var csrfToken: String
    public var expiresAt: TimeInterval
    /// When the browser last got the cookie, which expires there by itself
    public var cookieAt: TimeInterval

    public init(csrfToken: String, expiresAt: TimeInterval, cookieAt: TimeInterval = Date().timeIntervalSince1970) {
        self.csrfToken = csrfToken
        self.expiresAt = expiresAt
        self.cookieAt = cookieAt
    }

    public func toJSON() -> String {
        LynValue.object(OrderedMap([
            ("data", .object(data)), ("flash", .object(flash)), ("csrf", .string(csrfToken)),
            ("expires", .double(expiresAt)), ("cookie", .double(cookieAt)),
        ])).toJSONString()
    }

    /// nil when the text isn't a session, or is one whose time is over.
    public init?(json: String) {
        guard let map = (try? LynValue.parseJSON(json))?.dictionaryValue, let csrf = map["csrf"]?.stringValue, !csrf.isEmpty,
              let expires = map["expires"]?.doubleValue, expires > Date().timeIntervalSince1970 else { return nil }
        self.init(csrfToken: csrf, expiresAt: expires, cookieAt: map["cookie"]?.doubleValue ?? 0)
        data = map["data"]?.dictionaryValue ?? [:]
        flash = map["flash"]?.dictionaryValue ?? [:]
    }
}

/// Where sessions are kept. `key` is a hash of the id in the visitor's cookie: who reads the store can't use a session.
/// A session whose time is over is as good as gone.
public protocol SessionStore: Sendable {
    func load(_ key: String) throws -> SessionData?
    func save(_ key: String, _ session: SessionData) throws
    /// Changes a session that is there, and gives it as it is now; nil when it is gone. It never brings one back that a
    /// sign-out deleted meanwhile.
    func change(_ key: String, _ body: (inout SessionData) -> Void) throws -> SessionData?
    func delete(_ key: String) throws
}

/// In the memory of this process: a restart ends every session.
public final class MemorySessions: SessionStore {
    private let all = Locked<[String: SessionData]>([:])

    public init() {}

    public func load(_ key: String) -> SessionData? {
        all.withLock { Self.live($0[key]) }
    }

    public func save(_ key: String, _ session: SessionData) {
        let now = Date().timeIntervalSince1970
        all.withLock { all in
            if all.count > 1000 { all = all.filter { $0.value.expiresAt > now } }
            all[key] = session
        }
    }

    public func change(_ key: String, _ body: (inout SessionData) -> Void) -> SessionData? {
        all.withLock { all in
            guard var s = Self.live(all[key]) else { return nil }
            body(&s)
            all[key] = s
            return s
        }
    }

    public func delete(_ key: String) { _ = all.withLock { $0.removeValue(forKey: key) } }

    private static func live(_ s: SessionData?) -> SessionData? {
        guard let s, s.expiresAt > Date().timeIntervalSince1970 else { return nil }
        return s
    }
}

/// In the table `_lyn_sessions`: they outlive a restart, and the processes that share the database share them.
public final class DatabaseSessions: SessionStore {
    private let connection: String
    private let isReady: Locked<Bool>

    public init(connection: String = "default") throws {
        self.connection = connection
        isReady = Locked(true)
        try Self.createTable(connection)
    }

    /// Opens the database with the first session, not before.
    init(whenUsed connection: String) {
        self.connection = connection
        isReady = Locked(false)
    }

    private func db() throws -> DbConnection {
        try isReady.withLock { ready in
            if ready { return }
            try Self.createTable(connection)
            ready = true
        }
        return try Db.connection(connection)
    }

    private static func createTable(_ connection: String) throws {
        let db = try Db.connection(connection)
        _ = try db.execute("CREATE TABLE IF NOT EXISTS _lyn_sessions (id TEXT PRIMARY KEY, data TEXT NOT NULL, expires_at INTEGER NOT NULL)")
        _ = try db.execute("CREATE INDEX IF NOT EXISTS _lyn_sessions_expires ON _lyn_sessions (expires_at)")
    }

    public func load(_ key: String) throws -> SessionData? {
        try db().query("SELECT data FROM _lyn_sessions WHERE id = ?", [.string(key)])
            .first?["data"]?.stringValue.flatMap { SessionData(json: $0) }
    }

    public func save(_ key: String, _ session: SessionData) throws {
        let db = try self.db()
        if Int.random(in: 0..<100) == 0 {
            _ = try db.execute("DELETE FROM _lyn_sessions WHERE expires_at < ?", [.int(Int64(Date().timeIntervalSince1970))])
        }
        _ = try db.execute(
            "INSERT INTO _lyn_sessions (id, data, expires_at) VALUES (?, ?, ?) ON CONFLICT (id) DO UPDATE SET data = excluded.data, expires_at = excluded.expires_at",
            [.string(key), .string(session.toJSON()), .int(Int64(session.expiresAt.rounded(.up)))]
        )
    }

    public func change(_ key: String, _ body: (inout SessionData) -> Void) throws -> SessionData? {
        // The write lock first: another process' change is read here, not overwritten
        try db().transaction {
            guard var s = try load(key) else { return nil }
            body(&s)
            try save(key, s)
            return s
        }
    }

    public func delete(_ key: String) throws {
        _ = try db().execute("DELETE FROM _lyn_sessions WHERE id = ?", [.string(key)])
    }
}

/// In Redis (or Valkey), for an app on several servers. Two requests of one visitor that change the session in the same
/// millisecond can lose one of the changes.
public final class RedisSessions: SessionStore {
    private let redis: RedisResp2Client
    private let prefix: String

    public init(_ redis: RedisResp2Client, prefix: String = "lyn:session:") {
        self.redis = redis
        self.prefix = prefix
    }

    public func load(_ key: String) throws -> SessionData? {
        try redis.command(["GET", prefix + key]).stringValue.flatMap { SessionData(json: $0) }
    }

    public func save(_ key: String, _ session: SessionData) throws { _ = try write(key, session) }

    public func change(_ key: String, _ body: (inout SessionData) -> Void) throws -> SessionData? {
        guard var s = try load(key) else { return nil }
        body(&s)
        return try write(key, s, "XX") ? s : nil
    }

    public func delete(_ key: String) throws { _ = try redis.command(["DEL", prefix + key]) }

    private func write(_ key: String, _ session: SessionData, _ option: String...) throws -> Bool {
        let seconds = max(1, Int((session.expiresAt - Date().timeIntervalSince1970).rounded(.up)))
        return try !redis.command(["SET", prefix + key, session.toJSON(), "EX", String(seconds)] + option).isNull
    }
}
