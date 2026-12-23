import Foundation

public struct LiveEvent: Sendable {
    public let id: Int64
    public let channel: String
    public let event: String
    public let payload: LynValue
    public let createdAt: Int64

    public func toLynValue() -> LynValue {
        .object([
            ("id", .int(id)),
            ("channel", .string(channel)),
            ("event", .string(event)),
            ("payload", payload),
            ("createdAt", .int(createdAt))
        ])
    }

    static var clock: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    /// The number of the event after `last`: at least the clock's milliseconds, wherever events are kept. A page that is open
    /// asks for what came after the last number it saw, also when the app was started again, or its store begins empty.
    static func number(after last: Int64) -> Int64 { max(last + 1, clock) }
}

public protocol LiveTransportProtocol: Sendable {
    func publish(channel: String, event: String, payload: LynValue) -> LiveEvent
    func since(channels: [String], after: Int64, limit: Int) -> (cursor: Int64, events: [LiveEvent])
    func currentCursor() -> Int64
    func hubConnection(for channels: [String]) -> (hub: String?, token: String?, hubUrl: String?)
}

/// Default SQL/Memory Live transport (`_lyn_live_events` when DB is connected, else in-memory ring).
public final class DefaultLiveTransport: LiveTransportProtocol, @unchecked Sendable {
    private struct MemState {
        /// The last number given
        var seq = LiveEvent.clock
        /// Events up to this number aren't here: they are from before this process, or had to go
        var gone: Int64
        var events: [LiveEvent] = []
        init() { gone = seq }
    }
    private let mem = Locked(MemState())

    static let table = "_lyn_live_events"

    public init() {}

    public func ensureTable() {
        guard Db.isConnected() else { return }
        try? makeTable()
    }

    private func makeTable() throws {
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS _lyn_live_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                channel VARCHAR(191) NOT NULL,
                event VARCHAR(120) NOT NULL,
                payload TEXT NOT NULL,
                created_at INTEGER NOT NULL
            )
        """)
    }

    public func publish(channel: String, event: String, payload: LynValue) -> LiveEvent {
        if Db.isConnected(), let kept = try? store(channel, event, payload) { return kept }
        return remember(channel, event, payload)
    }

    func store(_ channel: String, _ event: String, _ payload: LynValue) throws -> LiveEvent {
        let now = Int64(Date().timeIntervalSince1970)
        try makeTable()
        // (sqlite_sequence has the last number, also when its row is gone)
        let id = try Db.insertGetId("""
            INSERT INTO \(Self.table) (id, channel, event, payload, created_at)
            VALUES (MAX(?, (SELECT COALESCE(MAX(seq), 0) + 1 FROM sqlite_sequence WHERE name = '\(Self.table)')), ?, ?, ?, ?)
            """, [.int(LiveEvent.clock), .string(channel), .string(event), .string(payload.toJSONString()), .int(now)])
        return LiveEvent(id: Int64(id), channel: channel, event: event, payload: payload, createdAt: now)
    }

    /// The newest events in memory, newest first.
    func remembered(_ count: Int) -> [LiveEvent] { mem.withLock { $0.events.suffix(count).reversed() } }

    func remember(_ channel: String, _ event: String, _ payload: LynValue) -> LiveEvent {
        let now = Int64(Date().timeIntervalSince1970)
        return mem.withLock { st in
            st.seq = LiveEvent.number(after: st.seq)
            let ev = LiveEvent(id: st.seq, channel: channel, event: event, payload: payload, createdAt: now)
            st.events.append(ev)
            if st.events.count > 2000 { st.gone = st.events.removeFirst().id }
            return ev
        }
    }

    public func since(channels: [String], after: Int64, limit: Int = 100) -> (cursor: Int64, events: [LiveEvent]) {
        let chSet = Set(channels)
        if Db.isConnected() {
            let cur: Int64, rows: [[String: LynValue]]
            do {
                try makeTable()
                cur = try newest()
                guard !channels.isEmpty else { return (cur, []) }
                rows = try Db.table("_lyn_live_events")
                    .whereIn("channel", channels.map { .string($0) })
                    .where("id", ">", .int(after))
                    .orderBy("id", "ASC")
                    .limit(limit)
                    .get()
            } catch {
                ErrorLog.reportNowAndThen(error, at: "reading live events")
                return (after, []) // (nothing was seen: the page asks for the same again)
            }
            let evs = rows.compactMap { row -> LiveEvent? in
                guard let id = row["id"]?.int64Value, let ch = row["channel"]?.stringValue, let ev = row["event"]?.stringValue else { return nil }
                let payload = row["payload"]?.stringValue.flatMap { try? LynValue.parseJSON($0) } ?? .null
                return LiveEvent(id: id, channel: ch, event: ev, payload: payload, createdAt: row["created_at"]?.int64Value ?? 0)
            }
            return (evs.count == limit ? evs[limit - 1].id : max(cur, evs.last?.id ?? after), evs) // (the rest comes next time)
        }
        return mem.withLock { st in
            let evs = Array(st.events.filter { $0.id > after && chSet.contains($0.channel) }.prefix(limit))
            let cursor = evs.count == limit ? evs[limit - 1].id : st.seq
            guard after > 0, after < st.gone else { return (cursor, evs) }
            // What came in between isn't known: the other channels may have changed too. The page hears that once
            let known = Set(evs.map(\.channel)), now = Int64(Date().timeIntervalSince1970)
            return (cursor, evs + channels.filter { !known.contains($0) }.map { LiveEvent(id: cursor, channel: $0, event: "change", payload: .null, createdAt: now) })
        }
    }

    public func currentCursor() -> Int64 {
        guard Db.isConnected() else { return mem.withLock { $0.seq } }
        do { try makeTable(); return try newest() } catch {
            ErrorLog.reportNowAndThen(error, at: "reading live events")
            return 0 // (a page that starts with it hears of everything that is kept)
        }
    }

    private func newest() throws -> Int64 { try Db.query("SELECT COALESCE(MAX(id), 0) AS c FROM _lyn_live_events").first?["c"]?.int64Value ?? 0 }

    public func hubConnection(for channels: [String]) -> (hub: String?, token: String?, hubUrl: String?) {
        (nil, nil, nil)
    }
}

/// Scale-out Redis RESP2 Live transport (ZSET + PubSub + optional signed Hub token).
public final class RedisLiveTransport: LiveTransportProtocol, @unchecked Sendable {
    public let client: RedisResp2Client
    public let prefix: String
    public let hubUrl: String?
    public let hubSecret: String?

    public convenience init(host: String = "127.0.0.1", port: UInt16 = 6379, password: String? = nil, prefix: String = "lyn:live", hubUrl: String? = nil, hubSecret: String? = nil) {
        self.init(RedisResp2Client(host: host, port: port, password: password), prefix: prefix, hubUrl: hubUrl, hubSecret: hubSecret)
    }

    public init(_ client: RedisResp2Client, prefix: String = "lyn:live", hubUrl: String? = nil, hubSecret: String? = nil) {
        self.client = client
        self.prefix = prefix
        self.hubUrl = hubUrl
        self.hubSecret = hubSecret
    }

    public func publish(channel: String, event: String, payload: LynValue) -> LiveEvent {
        do { return try add(channel: channel, event: event, payload: payload) } catch {
            ErrorLog.report(error, at: "an event on \(channel)")
            let now = Int64(Date().timeIntervalSince1970)
            return LiveEvent(id: now, channel: channel, event: event, payload: payload, createdAt: now)
        }
    }

    public func since(channels: [String], after: Int64, limit: Int = 100) -> (cursor: Int64, events: [LiveEvent]) {
        // In one step: read one by one, a channel may get an event after its turn, and the next channel a later one. Then
        // nobody would ask for the first
        let keys = ["\(prefix):seq"] + channels.map { "\(prefix):ch:\($0)" }
        guard let answer = try? client.command(["EVAL", Self.reading, String(keys.count)] + keys + [String(after), String(limit)]).arrayValue else { return (after, []) }
        var collected: [LiveEvent] = []
        for (ch, rows) in zip(channels, answer.dropFirst()) {
            for case .string(let text) in rows.arrayValue ?? [] {
                guard let parsed = try? LynValue.parseJSON(text), let id = parsed["id"]?.int64Value, let event = parsed["event"]?.stringValue else { continue }
                collected.append(LiveEvent(id: id, channel: ch, event: event, payload: parsed["payload"] ?? .null, createdAt: parsed["createdAt"]?.int64Value ?? 0))
            }
        }
        collected.sort { $0.id < $1.id }
        // (nothing found: the last number isn't "seen", as a process with an older version takes it before its event is there)
        let found = Array(collected.prefix(limit))
        return (found.last?.id ?? (after > 0 ? after : answer.first?.stringValue.flatMap(Int64.init) ?? 0), found)
    }

    public func currentCursor() -> Int64 {
        do { return try client.command(["GET", "\(prefix):seq"]).stringValue.flatMap(Int64.init) ?? 0 } catch {
            ErrorLog.reportNowAndThen(error, at: "reading live events")
            return 0
        }
    }

    public func hubConnection(for channels: [String]) -> (hub: String?, token: String?, hubUrl: String?) {
        guard let url = hubUrl, let secret = hubSecret else { return (nil, nil, nil) }
        let exp = Int64(Date().timeIntervalSince1970) + 300
        let payload = LynValue.object([("channels", .array(channels.map { .string($0) })), ("exp", .int(exp))])
        let b64 = LynCrypto.base64URLEncode(payload.toJSONData())
        let sig = LynCrypto.hmacSHA256Base64URL(b64, key: secret)
        return (url, "\(b64).\(sig)", nil)
    }
}

/// Scale-out Mercure Hub Live transport (HS256 publisher/subscriber JWTs via hardened `Outbound`, H-31).
public final class MercureLiveTransport: LiveTransportProtocol, @unchecked Sendable {
    public let hubUrl: String
    public let publisherKey: String
    public let subscriberKey: String
    public let topicPrefix: String
    private let cursorSeq = Locked<Int64>(0)

    public init(hubUrl: String, publisherKey: String, subscriberKey: String? = nil, topicPrefix: String = "https://lyn.local/live/") {
        self.hubUrl = hubUrl
        self.publisherKey = publisherKey
        self.subscriberKey = subscriberKey ?? publisherKey
        self.topicPrefix = topicPrefix
    }

    public func publish(channel: String, event: String, payload: LynValue) -> LiveEvent {
        do {
            let (ev, answer) = try hand(channel, event, payload)
            if !(200...299).contains(answer.status) { ErrorLog.report(LynFrameworkError("The Mercure hub answered \(answer.status)"), at: "an event on \(channel)") }
            return ev
        } catch {
            ErrorLog.report(error, at: "an event on \(channel)")
            return LiveEvent(id: currentCursor(), channel: channel, event: event, payload: payload, createdAt: Int64(Date().timeIntervalSince1970))
        }
    }

    /// Hands an event to the hub.
    func hand(_ channel: String, _ event: String, _ payload: LynValue) throws -> (event: LiveEvent, answer: Outbound.HTTPResult) {
        let now = Int64(Date().timeIntervalSince1970)
        let id = cursorSeq.withLock { c -> Int64 in c = LiveEvent.number(after: c); return c }
        let ev = LiveEvent(id: id, channel: channel, event: event, payload: payload, createdAt: now)
        let topic = topicPrefix + channel
        let jwt = signHs256Jwt(claims: ["mercure": .object(["publish": .array([.string(topic)])]), "exp": .int(now + 60)], secret: publisherKey)
        let body = Outbound.form([("topic", topic), ("data", ev.toLynValue().toJSONString()), ("id", "\(id)-\(LynCrypto.randomHex(4))"), ("private", "on")])
        return (ev, try Outbound.request(
            method: "POST",
            url: hubUrl,
            headers: ["Authorization": "Bearer \(jwt)", "Content-Type": "application/x-www-form-urlencoded"],
            body: body,
            timeout: 10
        ))
    }

    public func since(channels: [String], after: Int64, limit: Int) -> (cursor: Int64, events: [LiveEvent]) {
        (currentCursor(), [])
    }

    public func currentCursor() -> Int64 {
        cursorSeq.current
    }

    public func hubConnection(for channels: [String]) -> (hub: String?, token: String?, hubUrl: String?) {
        let topics = channels.map { topicPrefix + $0 }
        let exp = Int64(Date().timeIntervalSince1970) + 300
        let jwt = signHs256Jwt(claims: ["mercure": .object(["subscribe": .array(topics.map { .string($0) })]), "exp": .int(exp)], secret: subscriberKey)
        let query = String(decoding: Outbound.form(topics.map { ("topic", $0) } + [("authorization", jwt)]), as: UTF8.self)
        return (hubUrl, jwt, "\(hubUrl)?\(query)")
    }

    public func signHs256Jwt(claims: [String: LynValue], secret: String) -> String {
        let header = LynCrypto.base64URLEncode(LynValue.object([("alg", .string("HS256")), ("typ", .string("JWT"))]).toJSONData())
        let body = LynCrypto.base64URLEncode(LynValue.object(claims).toJSONData())
        let sig = LynCrypto.hmacSHA256Base64URL("\(header).\(body)", key: secret)
        return "\(header).\(body).\(sig)"
    }
}

/// Realtime `live()` subscription hub (H-19 deny-by-default channels, auto table tracking, ETag 304, native SSE).
public enum Live {
    public static let path = "/_lyn/live"
    public static let maxChannels = 32

    public typealias ChannelGuard = @Sendable ([String: LynValue]?, [String: String]) -> Bool

    private struct ChannelRule {
        let pattern: String
        let regex: NSRegularExpression
        let paramNames: [String]
        let guardFn: ChannelGuard
        func matches(_ channel: String) -> Bool { regex.firstMatch(in: channel, range: NSRange(channel.startIndex..., in: channel)) != nil }
    }

    private struct State {
        var rules: [ChannelRule] = []
        var watchedTables: Set<String> = []
        var transport: any LiveTransportProtocol = DefaultLiveTransport()
    }

    private static let state = Locked(State())
    static var transport: any LiveTransportProtocol { state.withLock { $0.transport } }
    /// The names and patterns that pages may follow, in the order the app registered them, each once.
    static var registered: [String] {
        var seen: Set<String> = []
        return state.withLock { $0.rules.map(\.pattern) }.filter { seen.insert($0).inserted }
    }
    /// Whether the app registered a channel or pattern that this name matches (whoever may follow it).
    static func isRegistered(_ channel: String) -> Bool { canHave(channel) && state.withLock { $0.rules }.contains { $0.matches(channel) } }
    static func matches(_ channel: String, pattern: String) -> Bool { state.withLock { $0.rules }.contains { $0.pattern == pattern && $0.matches(channel) } }
    private static func canHave(_ channel: String) -> Bool { !channel.isEmpty && channel.count <= 191 && !Response.hasControlChars(channel) }

    private static let reads = PerRequest<(tracking: Bool, channels: [String])>((false, []))

    public static func reset() {
        state.withLock { $0 = State() }
        LivePush.shared.allow(0)
    }

    public static func useTransport(_ transport: any LiveTransportProtocol) {
        state.withLock { $0.transport = transport }
    }

    public static func useRedis(host: String = "127.0.0.1", port: UInt16 = 6379, password: String? = nil, prefix: String = "lyn:live", hubUrl: String? = nil, hubSecret: String? = nil) {
        useTransport(RedisLiveTransport(host: host, port: port, password: password, prefix: prefix, hubUrl: hubUrl, hubSecret: hubSecret))
    }

    /// `redis://:password@10.0.0.5:6379/0`, or `rediss://...` for an encrypted connection.
    public static func useRedis(url: String, prefix: String = "lyn:live", caFile: String? = nil) throws {
        useTransport(RedisLiveTransport(try RedisResp2Client(url: url, caFile: caFile), prefix: prefix))
    }

    public static func useMercure(hubUrl: String, publisherKey: String, subscriberKey: String? = nil, topicPrefix: String = "https://lyn.local/live/") {
        useTransport(MercureLiveTransport(hubUrl: hubUrl, publisherKey: publisherKey, subscriberKey: subscriberKey, topicPrefix: topicPrefix))
    }

    /// Sends events to the pages at once, over a connection that each page keeps open, instead of when they ask next.
    /// Pages over `maxConnections` ask every few seconds, as without this.
    ///
    /// A browser opens 6 connections to a server that speaks HTTP/1.1, for all its tabs: put a proxy with HTTP/2 in front.
    public static func push(maxConnections: Int = 500) { LivePush.shared.allow(maxConnections) }

    /// Registers an authorized channel pattern (`orders`, `orders:{id}`, `job:{id}`) — deny-by-default (H-19).
    public static func channel(_ pattern: String, guard guardFn: @escaping ChannelGuard) {
        var paramNames: [String] = []
        var regexStr = "^"
        var i = pattern.startIndex
        while i < pattern.endIndex {
            if pattern[i] == "{", let close = pattern[i...].firstIndex(of: "}") {
                let pName = String(pattern[pattern.index(after: i)..<close])
                paramNames.append(pName)
                regexStr += "([^/:]+)"
                i = pattern.index(after: close)
            } else {
                regexStr += NSRegularExpression.escapedPattern(for: String(pattern[i]))
                i = pattern.index(after: i)
            }
        }
        regexStr += "$"
        guard let rx = try? NSRegularExpression(pattern: regexStr) else { return }
        state.withLock { st in
            st.rules.append(ChannelRule(pattern: pattern, regex: rx, paramNames: paramNames, guardFn: guardFn))
            // Auto-watch base table name if simple identifier or `table:{id}`
            let base = String(pattern.split(separator: ":").first ?? "")
            if DbConnection.isValidIdent(base) { st.watchedTables.insert(base) }
        }
    }

    public static func watch(_ table: String) {
        state.withLock { _ = $0.watchedTables.insert(table) }
    }

    /// Denies by default unless a registered channel guard returns strictly `true` (H-19).
    public static func canSubscribe(_ channel: String, user: [String: LynValue]?) -> Bool {
        guard canHave(channel) else { return false }
        let rules = state.withLock { $0.rules }
        let ns = channel as NSString
        for rule in rules {
            if let m = rule.regex.firstMatch(in: channel, range: NSRange(location: 0, length: ns.length)) {
                var params: [String: String] = [:]
                for (idx, pName) in rule.paramNames.enumerated() where idx + 1 < m.numberOfRanges {
                    params[pName] = ns.substring(with: m.range(at: idx + 1))
                }
                if rule.guardFn(user, params) { return true }
            }
        }
        return false
    }

    @discardableResult
    public static func publish(channel: String, event: String = "change", payload: LynValue = .object([:])) -> LiveEvent {
        defer { LivePush.shared.wake() }
        return transport.publish(channel: channel, event: event, payload: payload)
    }

    public static func currentCursor() -> Int64 {
        transport.currentCursor()
    }

    /// The number that the live values of this page start with: one for all of them, from before the first component that has
    /// some ran its code. A list that a component read and hands on to another is older than this number would be later.
    private static let pageStart = PerRequest<Int64?>(nil)
    static func clearRequest() { pageStart.clear() }
    static func pageCursor() -> Int64 {
        guard RequestScope.isActive else { return currentCursor() }
        if let taken = pageStart.current { return taken }
        let now = currentCursor()
        pageStart.current = now
        return now
    }

    /// Prunes expired realtime events older than `olderThanSeconds` from `_lyn_live_events`.
    @discardableResult
    public static func prune(olderThanSeconds: Int = 3600) -> Int {
        guard Db.isConnected() else { return 0 }
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(max(1, olderThanSeconds))
        return (try? Db.execute("DELETE FROM _lyn_live_events WHERE created_at < ?", [.int(cutoff)])) ?? 0
    }

    /// Tracks queried DB tables & row IDs during SSR for zero-channel `live(list_orders())`.
    public static func trackReads<T>(_ body: () throws -> T) throws -> (T, [String]) {
        let outer = reads.current
        reads.current = (true, [])
        defer { reads.current = outer }
        let value = try body()
        let channels = Array(Set(reads.current.channels)).sorted()
        return (value, channels)
    }

    public static func recordTableRead(table: String, rowId: String?) {
        guard reads.current.tracking else { return }
        if let rid = rowId, !rid.isEmpty {
            reads.current.channels.append("\(table):\(rid)")
        } else {
            reads.current.channels.append(table)
        }
    }

    /// The tables that SQL written by hand reads, as far as a channel lets somebody follow them.
    static func noteTables(in sql: String) {
        guard reads.current.tracking else { return }
        let watched = state.withLock { $0.watchedTables }
        for m in sql.matches(of: /(?i)\b(?:from|join)\s+["`\[]?([a-z_]\w*)/) where watched.contains(String(m.1)) {
            recordTableRead(table: String(m.1), rowId: nil)
        }
    }

    public static func noteRead(table: String, rowIds: [String]) {
        if rowIds.isEmpty {
            recordTableRead(table: table, rowId: nil)
        } else {
            for rid in rowIds { recordTableRead(table: table, rowId: rid) }
        }
    }

    public static func notifyTableWrite(table: String, event: String, rowId: String?, connection: DbConnection) {
        guard transport is DefaultLiveTransport, let store = try? Db.connection(), store !== connection else {
            return connection.afterCommit { notifyTableWrite(table: table, event: event, rowId: rowId) }
        }
        // The events are kept in the default database, and this write is in another one: what happens to a transaction that is
        // open in either isn't the other's. (One begun with BEGIN: its event comes at its end, however it ends)
        connection.afterCommit {
            connection.whenFree { store.whenFree { notifyTableWrite(table: table, event: event, rowId: rowId) } }
        }
    }

    public static func notifyTableWrite(table: String, event: String, rowId: String?) {
        let watched = state.withLock { $0.watchedTables.contains(table) }
        guard watched else { return }
        // Never leak raw WHERE filter values in published payloads
        _ = publish(channel: table, event: event, payload: .object(["table": .string(table), "event": .string(event)]))
        if let rid = rowId, !rid.isEmpty {
            _ = publish(channel: "\(table):\(rid)", event: event, payload: .object(["table": .string(table), "id": .string(rid), "event": .string(event)]))
        }
    }

    /// Handles `GET /_lyn/live?channels=a,b&since=N[&stream=1]` with H-19 auth, ETag 304, and SSE.
    public static func handle(_ request: Request) -> Response {
        guard request.method == "GET" else {
            return Response.json(["error": .string("Method not allowed")], status: 405, headers: [("Allow", "GET")])
        }
        let rawCh = request.query["channels"] ?? ""
        var seen = Set<String>()
        var channels: [String] = []
        for part in rawCh.split(separator: ",") {
            let c = String(part).trimmingCharacters(in: .whitespaces)
            if !c.isEmpty && !seen.contains(c) {
                seen.insert(c)
                channels.append(c)
            }
        }
        guard !channels.isEmpty, channels.count <= maxChannels else {
            return Response.json(["error": .string("Provide 1..\(maxChannels) channels")], status: 400)
        }

        let user = Auth.user()
        for ch in channels {
            if !canSubscribe(ch, user: user) {
                return Response.json(["error": .string("Forbidden channel '\(ch)'")], status: 403)
            }
        }

        var since = Int64(request.query["since"] ?? "0") ?? 0
        if since <= 0, let lastId = request.header("last-event-id"), let parsed = Int64(lastId) {
            since = parsed
        }
        since = max(0, since)

        let transport = transport
        let (cursor, events) = transport.since(channels: channels, after: since, limit: LivePush.atOnce)
        let hubInfo = transport.hubConnection(for: channels)
        let isSse = request.query["stream"] == "1" || (request.header("accept") ?? "").lowercased().contains("text/event-stream")

        if isSse {
            let first = "retry: 1500\n" + (events.isEmpty ? ": cursor \(cursor)\n\n" : events.map(LivePush.line).joined())
            var answer = Response.sse(first)
            guard LivePush.shared.isOn else { return answer }
            guard LivePush.shared.hasRoom else {
                return Response.json(["error": .string("Too many live connections")], status: 503, headers: [("Retry-After", "10")])
            }
            let after = events.last?.id ?? (since > 0 ? since : cursor)
            // Signing out ends it; everything else about the user is asked again with the next connection
            let session = user == nil ? nil : request.cookie(Session.cookieName)
            answer.stream = { [channels] write in
                LivePush.shared.serve(channels, after: after, first, write: write, mayGoOn: {
                    (session.map(Session.sessionExists) ?? true) && channels.allSatisfy { canSubscribe($0, user: user) }
                }, events: { transport.since(channels: channels, after: $0, limit: LivePush.atOnce).events })
            }
            return answer
        }

        let etag = "W/\"live-\(cursor)\""
        let pushes = hubInfo.hub == nil && hubInfo.hubUrl == nil && LivePush.shared.hasRoom
        if hubInfo.hub == nil && !pushes && events.isEmpty && request.header("if-none-match") == etag {
            return Response(status: 304, headers: [("ETag", etag), ("Cache-Control", "no-store")])
        }

        var payload = OrderedMap([
            ("cursor", .int(cursor)),
            ("events", .array(events.map { $0.toLynValue() }))
        ])
        if let h = hubInfo.hub { payload["hub"] = .string(h) }
        if let t = hubInfo.token { payload["token"] = .string(t) }
        if let hu = hubInfo.hubUrl { payload["hubUrl"] = .string(hu) }
        if pushes {
            let list = String(decoding: Outbound.form([("channels", channels.joined(separator: ",")), ("since", String(cursor)), ("stream", "1")]), as: UTF8.self)
            payload["hubUrl"] = .string("\(path)?\(list)")
        }

        return Response.json(.object(payload), status: 200, headers: [
            ("ETag", etag),
            ("Cache-Control", "no-store")
        ])
    }
}
