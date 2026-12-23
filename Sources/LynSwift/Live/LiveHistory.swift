import Foundation

/// What Lyn Studio's Live Hub needs of a transport: the events that it keeps, on every channel, and to hear when an event
/// wasn't published (`publish` hides that from the app). Reading makes nothing, no table either.
protocol LiveHistory: LiveTransportProtocol {
    /// memory, database, redis or mercure
    var kind: String { get }
    /// Whether every process of the app has the same events
    var isShared: Bool { get }
    /// The newest events, newest first, at most `limit`; and the channels of the newest 1,000, latest event first.
    func kept(_ limit: Int) throws -> (events: [KeptEvent], channels: [String])
    func add(channel: String, event: String, payload: LynValue) throws -> LiveEvent
}

/// An event as a transport keeps it: the payload is its JSON text.
struct KeptEvent {
    let id: Int64, channel: String, event: String, payload: String, createdAt: Int64?

    init(id: Int64, channel: String, event: String, payload: String, createdAt: Int64?) {
        self.id = id; self.channel = channel; self.event = event; self.payload = payload; self.createdAt = createdAt
    }
    init(_ e: LiveEvent) { self.init(id: e.id, channel: e.channel, event: e.event, payload: e.payload.toJSONString(), createdAt: e.createdAt == 0 ? nil : e.createdAt) }

    /// How many events are looked at for their channels
    static let looked = 1000
}

extension DefaultLiveTransport: LiveHistory {
    var isShared: Bool { Db.isConnected() }
    var kind: String { isShared ? "database" : "memory" }

    func kept(_ limit: Int) throws -> (events: [KeptEvent], channels: [String]) {
        guard Db.isConnected() else {
            let all = remembered(KeptEvent.looked)
            var seen: Set<String> = []
            return (all.prefix(limit).map(KeptEvent.init), all.map(\.channel).filter { seen.insert($0).inserted })
        }
        let db = try Db.connection()
        guard try db.hasTable(Self.table) else { return ([], []) }
        // (a payload can be a megabyte: a little more than Studio shows is enough)
        let events = try db.query("SELECT id, channel, event, substr(payload, 1, 8193) AS payload, created_at FROM \(Self.table) ORDER BY id DESC LIMIT ?", [.int(Int64(limit))]).compactMap { row -> KeptEvent? in
            guard let id = row["id"]?.int64Value else { return nil }
            return KeptEvent(id: id, channel: row["channel"]?.coercedString ?? "", event: row["event"]?.coercedString ?? "", payload: row["payload"]?.coercedString ?? "", createdAt: row["created_at"]?.int64Value)
        }
        let channels = try db.query("SELECT channel FROM (SELECT id, channel FROM \(Self.table) ORDER BY id DESC LIMIT \(KeptEvent.looked)) GROUP BY channel ORDER BY MAX(id) DESC").compactMap { $0["channel"]?.coercedString }
        return (events, channels)
    }

    func add(channel: String, event: String, payload: LynValue) throws -> LiveEvent {
        Db.isConnected() ? try store(channel, event, payload) : remember(channel, event, payload)
    }
}

extension RedisLiveTransport: LiveHistory {
    var kind: String { "redis" }
    var isShared: Bool { true }

    func kept(_ limit: Int) throws -> (events: [KeptEvent], channels: [String]) {
        let start = "\(prefix):ch:"
        let pattern = start.map { "*?[]\\".contains($0) ? "\\\($0)" : String($0) }.joined() + "*"
        var keys: Set<String> = [], cursor = "0"
        repeat {
            guard let part = try client.command(["SCAN", cursor, "MATCH", pattern, "COUNT", "1000"]).arrayValue, part.count == 2, let next = part[0].stringValue else { break }
            for key in (part[1].arrayValue ?? []).compactMap(\.stringValue) where key.hasPrefix(start) { keys.insert(key) }
            if keys.count > 1000 { throw LynFrameworkError("More than 1000 channels: too many to list") }
            cursor = next
        } while cursor != "0"
        var events: [KeptEvent] = [], last: [(channel: String, id: Int64)] = []
        for key in keys {
            let channel = String(key.dropFirst(start.count))
            let mine = (try client.command(["ZREVRANGE", key, "0", String(limit - 1)]).arrayValue ?? []).compactMap { text -> KeptEvent? in
                guard let e = text.stringValue.flatMap({ try? LynValue.parseJSON($0) }), let id = e["id"]?.int64Value else { return nil }
                return KeptEvent(id: id, channel: channel, event: e["event"]?.stringValue ?? "", payload: (e["payload"] ?? .null).toJSONString(), createdAt: e["createdAt"]?.int64Value)
            }
            guard let newest = mine.first else { continue }
            last.append((channel, newest.id))
            events += mine
        }
        return (Array(events.sorted { ($0.id, $0.channel) > ($1.id, $1.channel) }.prefix(limit)), last.sorted { ($0.id, $0.channel) > ($1.id, $1.channel) }.map(\.channel))
    }

    /// Numbers an event, keeps it and tells who listens to Redis, in one step. In several, a page that asks in between could
    /// get a later event first, and would never ask for this one.
    ///
    /// KEYS: the last number, the channel's events, who listens. ARGV: the event as JSON without its number, how many events a
    /// channel keeps, for how many seconds, the clock.
    static let publishing = """
        local id = redis.call('INCR', KEYS[1])
        if id < tonumber(ARGV[4]) then
            id = tonumber(ARGV[4])
            redis.call('SET', KEYS[1], string.format('%.0f', id))
        end
        local event = '{"id":' .. string.format('%.0f', id) .. ',' .. string.sub(ARGV[1], 2)
        redis.call('ZADD', KEYS[2], string.format('%.0f', id), event)
        redis.call('ZREMRANGEBYRANK', KEYS[2], 0, -(tonumber(ARGV[2]) + 1))
        redis.call('EXPIRE', KEYS[2], ARGV[3])
        redis.call('PUBLISH', KEYS[3], event)
        return id
        """

    /// KEYS: the last number, the events of each channel. ARGV: after which number, how many of each channel.
    static let reading = """
        local found = {redis.call('GET', KEYS[1])}
        for i = 2, #KEYS do
            found[i] = redis.call('ZRANGEBYSCORE', KEYS[i], '(' .. ARGV[1], '+inf', 'LIMIT', 0, ARGV[2])
        end
        return found
        """

    func add(channel: String, event: String, payload: LynValue) throws -> LiveEvent {
        let now = Int64(Date().timeIntervalSince1970)
        let json = LynValue.object([("channel", .string(channel)), ("event", .string(event)), ("payload", payload), ("createdAt", .int(now))]).toJSONString()
        guard let id = try client.command(["EVAL", Self.publishing, "3", "\(prefix):seq", "\(prefix):ch:\(channel)", "\(prefix):pubsub:\(channel)", json, "500", "3600", String(LiveEvent.clock)]).int64Value else { throw LynFrameworkError("Redis gave the event no number") }
        return LiveEvent(id: id, channel: channel, event: event, payload: payload, createdAt: now)
    }
}

extension MercureLiveTransport: LiveHistory {
    var kind: String { "mercure" }
    var isShared: Bool { false }

    func kept(_ limit: Int) throws -> (events: [KeptEvent], channels: [String]) {
        throw LynFrameworkError("The events are with the Mercure hub, which gives no list of them")
    }

    func add(channel: String, event: String, payload: LynValue) throws -> LiveEvent {
        let (ev, answer) = try hand(channel, event, payload)
        guard (200...299).contains(answer.status) else { throw LynFrameworkError("The Mercure hub answered \(answer.status)") }
        return ev
    }
}

extension Live {
    /// Whether a name stands for many channels (`orders:{id}`), as `channel(_:guard:)` reads it.
    static func isPattern(_ name: String) -> Bool { name.contains(#/\{[^}]*\}/#) }

    /// Publishes for Studio: throws where the transport can say that it didn't.
    static func send(channel: String, payload: LynValue) throws {
        defer { LivePush.shared.wake() }
        if let t = transport as? any LiveHistory { _ = try t.add(channel: channel, event: "change", payload: payload) }
        else { _ = transport.publish(channel: channel, event: "change", payload: payload) }
    }
}
