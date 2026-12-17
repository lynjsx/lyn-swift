import Foundation
import LynSwift

/// A row of a table that keeps it as JSON (its other columns are computed from that, for queries and for Studio).
protocol Record: Codable, Sendable {
    static var table: String { get }
    /// What to call one, when it isn't there
    static var what: String { get }
    static var newestFirst: Bool { get }
    var id: Int { get }
}
extension Record { static var newestFirst: Bool { true } }

/// Something there is one of.
protocol Single: Codable, Sendable {
    static var key: String { get }
    init()
}

enum Store {
    static func all<R: Record>(_: R.Type = R.self) throws -> [R] {
        try Db.query("SELECT payload FROM \(R.table) ORDER BY id \(R.newestFirst ? "DESC" : "ASC")").map { try parse($0["payload"]) }
    }

    static func find<R: Record>(_ id: Int, as _: R.Type = R.self) throws -> R {
        guard let row = try Db.query("SELECT payload FROM \(R.table) WHERE id = ?", [.int(Int64(id))]).first else { throw RpcError("\(R.what) not found", status: 404) }
        return try parse(row["payload"])
    }

    static func get<S: Single>(_: S.Type = S.self) throws -> S {
        try Db.query("SELECT value FROM coop_state WHERE key = ?", [.string(S.key)]).first.map { try parse($0["value"]) } ?? S()
    }

    private static func parse<T: Decodable>(_ json: LynValue?) throws -> T { try LynJson.decode(LynValue.parseJSON(json?.stringValue ?? "null")) }

    // MARK: Changes, inside change { }

    /// Everything in it happens, or nothing. Others who change something wait, so what it read is still so when it writes.
    static func change<T>(_ body: () throws -> T) throws -> T { try Db.transaction(immediate: true) { try body() } }

    static func nextId<R: Record>(_: R.Type) throws -> Int {
        asInt(try Db.query("SELECT COALESCE(MAX(id), 0) + 1 AS n FROM \(R.table)").first?["n"], default: 1)
    }

    static func add<R: Record>(_ record: R) throws { try save(record) }

    static func save<R: Record>(_ record: R) throws {
        try Db.execute(
            "INSERT INTO \(R.table) (id, payload) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET payload = excluded.payload",
            [.int(Int64(record.id)), .string(LynJson.encode(record).toJSONString())]
        )
        announce(R.table)
    }

    static func set<S: Single>(_ value: S) throws {
        try Db.execute(
            "INSERT INTO coop_state (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            [.string(S.key), .string(LynJson.encode(value).toJSONString())]
        )
        announce("coop_state")
    }

    /// For the pages that show the table with live()
    private static func announce(_ table: String) { Db.afterCommit { Live.publish(channel: table) } }

    /// Puts money in a member's account (or takes it out, below 0) and writes that in their ledger.
    static func post(_ member: inout Member, _ account: Account, _ amount: Double, _ type: String, reference: String? = nil, prefix: String = "TXN", note: String) throws {
        let id = try nextId(Txn.self)
        member[account] = round2(member[account] + amount)
        try save(member)
        try add(Txn(
            id: id, memberId: member.id, accountType: account.rawValue, txnType: type, amount: round2(amount), balanceAfter: member[account],
            reference: reference ?? "\(prefix)-\(id)", note: note, createdAt: now()
        ))
    }

    static func treasury(_ change: (inout Treasury) -> Void) throws {
        var t: Treasury = try get()
        change(&t)
        t.cashOnHand = round2(max(0, t.cashOnHand))
        (t.interestEarned, t.feesEarned, t.storeRevenue, t.dividendsPaid) = (round2(t.interestEarned), round2(t.feesEarned), round2(t.storeRevenue), round2(t.dividendsPaid))
        try set(t)
    }

    static func audit(_ who: Member, _ action: String, _ target: String, _ note: String = "") throws {
        try add(AuditEntry(id: nextId(AuditEntry.self), actorId: who.id, actorName: who.name, action: action, target: target, note: note, createdAt: now()))
    }
}
