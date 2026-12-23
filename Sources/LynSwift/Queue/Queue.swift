import Foundation

/// Active job handle passed to registered Queue worker handlers with live progress reporting & lease extension.
public struct JobContext: Sendable {
    public let id: Int64
    public let queue: String
    public let name: String
    public let attempts: Int
    public let reservedBy: String
    public let owner: String?

    public func progress(_ percent: Int, message: String = "", result: LynValue? = nil) {
        let clamped = max(0, min(100, percent))
        Queue.updateProgress(jobId: id, status: "running", progress: clamped, message: message, result: result, error: nil, owner: owner)
        Queue.extendLease(job: self)
    }
}

/// Durable database-backed Job Queue with live progress streaming, atomic lease fencing,
/// priority queues, delayed jobs, `uniqueKey` deduplication, exponential backoff retries,
/// dead-letter recovery, and owner-scoped `jobGuard()` (H-19).
public enum Queue {
    public static let maxPayloadBytes = 1_048_576
    public static let defaultLeaseSeconds = 60
    public static let defaultProgressTtl = 3600

    public typealias JobHandler = @Sendable ([String: LynValue], JobContext) throws -> Void

    private struct State {
        var handlers: [String: JobHandler] = [:]
        var workerId: String = "lyn-worker-\(ProcessInfo.processInfo.processIdentifier)-\(LynCrypto.randomHex(4))"
        /// Jobs that are done, though the database couldn't be told: they must not run again
        var done: [ClaimedJob] = []
    }

    private static let state = Locked(State())

    public static func reset() {
        state.withLock { $0.handlers.removeAll(); $0.done.removeAll() }
    }

    public static func register(_ name: String, handler: @escaping JobHandler) {
        state.withLock { $0.handlers[name] = handler }
    }

    public static func ensureTables() throws {
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS _lyn_jobs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                queue VARCHAR(64) NOT NULL DEFAULT 'default',
                name VARCHAR(191) NOT NULL,
                payload TEXT NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 0,
                max_attempts INTEGER NOT NULL DEFAULT 3,
                priority INTEGER NOT NULL DEFAULT 0,
                available_at INTEGER NOT NULL,
                reserved_at INTEGER NULL,
                reserved_by VARCHAR(120) NULL,
                unique_key VARCHAR(191) NULL,
                last_error TEXT NULL,
                created_at INTEGER NOT NULL,
                owner VARCHAR(191) NULL
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS _lyn_job_unique_keys (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                queue VARCHAR(64) NOT NULL,
                unique_key VARCHAR(191) NOT NULL,
                job_id INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                UNIQUE(queue, unique_key)
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS _lyn_failed_jobs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                queue VARCHAR(64) NOT NULL,
                name VARCHAR(191) NOT NULL,
                payload TEXT NOT NULL,
                attempts INTEGER NOT NULL,
                exception_class VARCHAR(191) NOT NULL,
                error_message TEXT NOT NULL,
                trace TEXT NOT NULL,
                failed_at INTEGER NOT NULL
            )
        """)
        try Db.execute("""
            CREATE TABLE IF NOT EXISTS _lyn_job_progress (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                job_id INTEGER NOT NULL UNIQUE,
                queue VARCHAR(64) NOT NULL,
                name VARCHAR(191) NOT NULL,
                status VARCHAR(32) NOT NULL,
                progress INTEGER NOT NULL DEFAULT 0,
                message TEXT NULL,
                result TEXT NULL,
                error TEXT NULL,
                updated_at INTEGER NOT NULL,
                expires_at INTEGER NOT NULL,
                owner VARCHAR(191) NULL
            )
        """)
    }

    /// Dispatches a durable job (returns existing job ID if `uniqueKey` already active in queue).
    @discardableResult
    public static func dispatch(
        _ name: String,
        payload: [String: LynValue] = [:],
        queue: String = "default",
        delaySeconds: Int = 0,
        priority: Int = 0,
        maxAttempts: Int = 3,
        uniqueKey: String? = nil,
        owner: String? = nil
    ) throws -> Int64 {
        try ensureTables()
        let encoded = LynValue.object(payload).toJSONString()
        guard encoded.utf8.count <= maxPayloadBytes else {
            throw RpcError("Job payload exceeds maximum size of \(maxPayloadBytes) bytes", status: 413)
        }
        let now = Int64(Date().timeIntervalSince1970)
        let availableAt = now + Int64(max(0, delaySeconds))
        let resolvedOwner = owner ?? Auth.id()

        return try Db.transaction(immediate: true) {
            if let uq = uniqueKey, !uq.isEmpty {
                if let existing = try Db.table("_lyn_job_unique_keys")
                    .where("queue", "=", .string(queue))
                    .where("unique_key", "=", .string(uq))
                    .first(),
                   let existingJobId = existing["job_id"]?.int64Value {
                    return existingJobId
                }
            }
            var row: [String: LynValue] = [
                "queue": .string(queue),
                "name": .string(name),
                "payload": .string(encoded),
                "attempts": .int(0),
                "max_attempts": .int(Int64(max(1, maxAttempts))),
                "priority": .int(Int64(priority)),
                "available_at": .int(availableAt),
                "created_at": .int(now)
            ]
            if let uq = uniqueKey { row["unique_key"] = .string(uq) }
            if let own = resolvedOwner { row["owner"] = .string(own) }
            let jobId = Int64(try Db.table("_lyn_jobs").insert(row))

            if let uq = uniqueKey, !uq.isEmpty {
                _ = try Db.table("_lyn_job_unique_keys").insert([
                    "queue": .string(queue),
                    "unique_key": .string(uq),
                    "job_id": .int(jobId),
                    "created_at": .int(now)
                ])
            }
            // Seed progress row
            _ = try Db.table("_lyn_job_progress").insert([
                "job_id": .int(jobId),
                "queue": .string(queue),
                "name": .string(name),
                "status": .string("pending"),
                "progress": .int(0),
                "message": .string("Queued"),
                "updated_at": .int(now),
                "expires_at": .int(now + Int64(defaultProgressTtl)),
                "owner": resolvedOwner.map { .string($0) } ?? .null
            ])
            return jobId
        }
    }

    /// Processes up to `maxJobs` ready jobs (0 = all currently ready jobs). Returns processed count.
    @discardableResult
    public static func work(queue: String = "default", leaseSeconds: Int = defaultLeaseSeconds, maxJobs: Int = 0) throws -> Int {
        try ensureTables()
        var processed = 0
        while maxJobs == 0 || processed < maxJobs {
            guard let claimed = try reserveNext(queue: queue, leaseSeconds: leaseSeconds) else {
                break
            }
            processed += 1
            executeJob(claimed)
        }
        return processed
    }

    private struct ClaimedJob {
        let context: JobContext
        /// As it stands in the table: a failed job keeps it, whatever it is
        let payload: String
        let maxAttempts: Int
        let uniqueKey: String?
    }

    private static func reserveNext(queue: String, leaseSeconds: Int) throws -> ClaimedJob? {
        try storeDone()
        let now = Int64(Date().timeIntervalSince1970)
        let staleBefore = now - Int64(max(1, leaseSeconds))
        let workerId = state.withLock { $0.workerId }

        while true { if let found = try next() { return found.job } }
        /// The next job there is; nil when the one found was given up, and there may be another
        func next() throws -> (job: ClaimedJob?, Void)? { try Db.transaction(immediate: true) {
            let candidates = try Db.select("""
                SELECT * FROM _lyn_jobs
                WHERE queue = ? AND available_at <= ? AND (reserved_at IS NULL OR reserved_at <= ?)
                ORDER BY priority DESC, available_at ASC, id ASC
                LIMIT 1
            """, bindings: [.string(queue), .int(now), .int(staleBefore)])

            guard let row = candidates.first,
                  let id = row["id"]?.int64Value,
                  let name = row["name"]?.stringValue
            else { return (nil, ()) }

            let nextAttempts = (row["attempts"]?.intValue ?? 0) + 1
            let maxAttempts = row["max_attempts"]?.intValue ?? 3
            let owner = row["owner"]?.stringValue
            let uniqueKey = row["unique_key"]?.stringValue
            let payload = row["payload"]?.coercedString ?? ""

            // Its worker stopped in the middle of the last try: the job itself may be what stops them
            if nextAttempts > maxAttempts {
                let last = JobContext(id: id, queue: queue, name: name, attempts: nextAttempts - 1, reservedBy: row["reserved_by"]?.stringValue ?? "", owner: owner)
                let gone = LynFrameworkError("The worker stopped while the job ran, \(maxAttempts) time\(maxAttempts == 1 ? "" : "s")")
                try giveUp(ClaimedJob(context: last, payload: payload, maxAttempts: maxAttempts, uniqueKey: uniqueKey), gone)
                return nil
            }

            _ = try Db.table("_lyn_jobs").where("id", "=", .int(id)).update([
                "attempts": .int(Int64(nextAttempts)),
                "reserved_at": .int(now),
                "reserved_by": .string(workerId)
            ])
            let ctx = JobContext(id: id, queue: queue, name: name, attempts: nextAttempts, reservedBy: workerId, owner: owner)
            updateProgress(jobId: id, status: "running", progress: 0, message: "Started", result: nil, error: nil, owner: owner)
            return (ClaimedJob(context: ctx, payload: payload, maxAttempts: maxAttempts, uniqueKey: uniqueKey), ())
        } }
    }

    private static func executeJob(_ claimed: ClaimedJob) {
        let handler = state.withLock { $0.handlers[claimed.context.name] } ?? (claimed.context.name == Mailer.jobName ? Mailer.job : nil)
        do {
            guard let handler else {
                throw LynFrameworkError("No handler registered for job '\(claimed.context.name)'")
            }
            guard let payload = try? LynValue.parseJSON(claimed.payload).dictionaryValue else {
                throw LynFrameworkError("The payload of this job isn't a JSON object, so it can't run")
            }
            try handler(payload, claimed.context)
            recordSuccess(claimed)
        } catch {
            recordFailure(claimed, error: error)
        }
    }

    private static func recordSuccess(_ claimed: ClaimedJob) {
        do { try storeSuccess(claimed) } catch {
            state.withLock { $0.done.append(claimed) }
            ErrorLog.report(error, at: "job \(claimed.context.name) (#\(claimed.context.id)) is done, and that can't be stored yet")
        }
    }

    /// What this worker finished while the database was away, before it takes another job.
    private static func storeDone() throws {
        while let one = state.withLock({ $0.done.first }) {
            try storeSuccess(one)
            state.withLock { st in st.done.removeAll { $0.context.id == one.context.id && $0.context.attempts == one.context.attempts } }
        }
    }

    private static func storeSuccess(_ claimed: ClaimedJob) throws {
        let ctx = claimed.context
        try Db.transaction(immediate: true) {
            // Lease fencing: only delete if still owned by this (id, attempts, reserved_by)
            let deleted = try Db.execute(
                "DELETE FROM _lyn_jobs WHERE id = ? AND attempts = ? AND reserved_by = ?",
                bindings: [.int(ctx.id), .int(Int64(ctx.attempts)), .string(ctx.reservedBy)]
            )
            if deleted > 0 {
                if let uq = claimed.uniqueKey {
                    _ = try Db.table("_lyn_job_unique_keys").where("queue", "=", .string(ctx.queue)).where("unique_key", "=", .string(uq)).delete()
                }
                updateProgress(jobId: ctx.id, status: "completed", progress: 100, message: "Completed", result: nil, error: nil, owner: ctx.owner)
            }
        }
    }

    private static func recordFailure(_ claimed: ClaimedJob, error: Error) {
        let ctx = claimed.context
        let now = Int64(Date().timeIntervalSince1970)
        let errMsg = error.localizedDescription
        ErrorLog.report(error, at: "job \(ctx.name) (#\(ctx.id), try \(ctx.attempts) of \(claimed.maxAttempts))")
        _ = try? Db.transaction(immediate: true) {
            if ctx.attempts >= claimed.maxAttempts {
                try giveUp(claimed, error)
            } else {
                // Exponential backoff: min(3600, 5 * 2^(attempts-1))
                let backoff = min(3600, 5 * (1 << min(10, max(0, ctx.attempts - 1))))
                _ = try Db.execute(
                    "UPDATE _lyn_jobs SET reserved_at = NULL, reserved_by = NULL, available_at = ?, last_error = ? WHERE id = ? AND attempts = ? AND reserved_by = ?",
                    bindings: [.int(now + Int64(backoff)), .string(errMsg), .int(ctx.id), .int(Int64(ctx.attempts)), .string(ctx.reservedBy)]
                )
            }
        }
    }

    /// From the jobs to the failed ones.
    private static func giveUp(_ claimed: ClaimedJob, _ error: any Error) throws {
        let ctx = claimed.context
        let deleted = try Db.execute(
            "DELETE FROM _lyn_jobs WHERE id = ? AND attempts = ? AND reserved_by = ?",
            bindings: [.int(ctx.id), .int(Int64(ctx.attempts)), .string(ctx.reservedBy)]
        )
        guard deleted > 0 else { return }
        if let uq = claimed.uniqueKey {
            _ = try Db.table("_lyn_job_unique_keys").where("queue", "=", .string(ctx.queue)).where("unique_key", "=", .string(uq)).delete()
        }
        _ = try Db.table("_lyn_failed_jobs").insert([
            "queue": .string(ctx.queue),
            "name": .string(ctx.name),
            "payload": .string(claimed.payload),
            "attempts": .int(Int64(ctx.attempts)),
            "exception_class": .string(String(describing: type(of: error))),
            "error_message": .string(error.localizedDescription),
            "trace": .string(""),
            "failed_at": .int(Int64(Date().timeIntervalSince1970))
        ])
        // (pages show this one: what the job says itself, and no more)
        let said = (error as? RpcError)?.message ?? (error as? ValidationError)?.message ?? "The job failed"
        updateProgress(jobId: ctx.id, status: "failed", progress: 0, message: "Failed", result: nil, error: said, owner: ctx.owner)
    }

    public static func extendLease(job: JobContext) {
        let now = Int64(Date().timeIntervalSince1970)
        _ = try? Db.execute(
            "UPDATE _lyn_jobs SET reserved_at = ? WHERE id = ? AND attempts = ? AND reserved_by = ?",
            bindings: [.int(now), .int(job.id), .int(Int64(job.attempts)), .string(job.reservedBy)]
        )
    }

    public static func updateProgress(jobId: Int64, status: String, progress: Int, message: String, result: LynValue?, error: String?, owner: String?) {
        let now = Int64(Date().timeIntervalSince1970)
        var upd: [String: LynValue] = [
            "status": .string(status),
            "progress": .int(Int64(progress)),
            "message": .string(message),
            "updated_at": .int(now),
            "expires_at": .int(now + Int64(defaultProgressTtl))
        ]
        if let res = result { upd["result"] = .string(res.toJSONString()) }
        if let err = error { upd["error"] = .string(err) }
        _ = try? Db.table("_lyn_job_progress").where("job_id", "=", .int(jobId)).update(upd)
        Live.publish(channel: "job:\(jobId)", event: "progress", payload: .object([
            "jobId": .int(jobId), "status": .string(status), "progress": .int(Int64(progress)), "message": .string(message)
        ]))
    }

    public static func jobProgress(_ jobId: Int64) -> [String: LynValue]? {
        guard Db.isConnected() else { return nil }
        guard var row = try? Db.table("_lyn_job_progress").where("job_id", "=", .int(jobId)).first() else { return nil }
        if let resStr = row["result"]?.stringValue, let parsed = try? LynValue.parseJSON(resStr) {
            row["result"] = parsed
        }
        return row
    }

    /// Channel guard for `job:{id}` live channels (H-19): checks numeric ID + constant-time owner match.
    public static func isOwner(jobId: String, user: [String: LynValue]?, userKey: String = "id") -> Bool {
        guard jobId.range(of: "^[1-9][0-9]{0,17}$", options: .regularExpression) != nil,
              let jid = Int64(jobId),
              let uid = user?[userKey]?.coercedString, !uid.isEmpty,
              let row = jobProgress(jid),
              let owner = row["owner"]?.stringValue, !owner.isEmpty
        else { return false }
        return LynCrypto.constantTimeEquals(owner, uid)
    }

    /// How many jobs there are: `pending`, `delayed`, `reserved`, `failed`, and in `queues` those of each queue. All are 0
    /// without a database, and when it can't be read.
    public static func stats() -> [String: LynValue] { (try? counts()) ?? noCounts }

    private static let noCounts: [String: LynValue] = ["pending": 0, "delayed": 0, "reserved": 0, "failed": 0, "queues": [:]]

    /// `stats()`, for who has to know that the database can't be read. It makes no tables.
    static func counts() throws -> [String: LynValue] {
        guard Db.isConnected() else { return noCounts }
        let db = try Db.connection()
        var out = noCounts
        if try db.hasTable("_lyn_jobs") {
            let now = LynValue.int(Int64(Date().timeIntervalSince1970))
            let row = try db.query("""
                SELECT COUNT(CASE WHEN reserved_at IS NULL AND available_at <= ? THEN 1 END) AS pending,
                    COUNT(CASE WHEN reserved_at IS NULL AND available_at > ? THEN 1 END) AS delayed, COUNT(reserved_at) AS reserved FROM _lyn_jobs
                """, [now, now]).first ?? [:]
            for key in ["pending", "delayed", "reserved"] { out[key] = row[key] ?? 0 }
            out["queues"] = .object(OrderedMap(try db.query("SELECT queue, COUNT(*) AS c FROM _lyn_jobs GROUP BY queue ORDER BY queue").map { ($0["queue"]?.coercedString ?? "", $0["c"] ?? 0) }))
        }
        if try db.hasTable("_lyn_failed_jobs") { out["failed"] = try db.query("SELECT COUNT(*) AS c FROM _lyn_failed_jobs").first?["c"] ?? 0 }
        return out
    }

    /// The jobs that were given up, the newest first.
    public static func failed(limit: Int = 50) -> [[String: LynValue]] { (try? lastFailed(limit)) ?? [] }

    /// `failed()`, for who has to know that the database can't be read. It makes no tables.
    static func lastFailed(_ limit: Int) throws -> [[String: LynValue]] {
        guard Db.isConnected(), try Db.connection().hasTable("_lyn_failed_jobs") else { return [] }
        return try Db.query("SELECT * FROM _lyn_failed_jobs ORDER BY id DESC LIMIT ?", [.int(Int64(max(0, limit)))])
    }

    /// Puts a failed job, or all of them, back into its queue. Returns how many.
    @discardableResult
    public static func retryFailed(id: Int64? = nil) throws -> Int {
        try ensureTables()
        let ids = try id.map { [$0] } ?? Db.query("SELECT id FROM _lyn_failed_jobs ORDER BY id").compactMap { $0["id"]?.int64Value }
        var count = 0, refused: (any Error)?
        for one in ids {
            do { if try retry(one) != nil { count += 1 } } catch {
                // (one that can't go back doesn't keep the others here)
                refused = refused ?? error
            }
        }
        if let refused { throw refused }
        return count
    }

    /// Puts one failed job back and returns its new id; nil when there is none (any more).
    static func retry(_ id: Int64) throws -> Int64? {
        guard try Db.connection().hasTable("_lyn_failed_jobs") else { return nil }
        return try Db.transaction {
            guard let row = try Db.table("_lyn_failed_jobs").where("id", "=", .int(id)).first(), let name = row["name"]?.stringValue, let queue = row["queue"]?.stringValue,
                  // (two at once: the one that takes it away puts it back)
                  try Db.table("_lyn_failed_jobs").where("id", "=", .int(id)).delete() > 0 else { return nil }
            guard let payload = try? LynValue.parseJSON(row["payload"]?.coercedString ?? "").dictionaryValue else { throw LynFrameworkError("The payload of the failed job \(id) isn't a JSON object, so it can't run again") }
            return try dispatch(name, payload: payload, queue: queue)
        }
    }

    /// Runs ready jobs of several queues, one at a time, so that a job in an earlier queue goes first.
    static func work(queues: [String], maxJobs: Int) throws -> Int {
        var done = 0
        while done < maxJobs {
            guard try queues.contains(where: { try work(queue: $0, maxJobs: 1) > 0 }) else { break }
            done += 1
        }
        return done
    }

    /// Returns how many there were.
    @discardableResult
    public static func forgetFailed(id: Int64) throws -> Int {
        guard try Db.connection().hasTable("_lyn_failed_jobs") else { return 0 }
        return try Db.table("_lyn_failed_jobs").where("id", "=", .int(id)).delete()
    }

    @discardableResult
    public static func forgetAllFailed() throws -> Int {
        guard try Db.connection().hasTable("_lyn_failed_jobs") else { return 0 }
        return try Db.table("_lyn_failed_jobs").delete()
    }
}

@discardableResult
public func dispatch(_ name: String, payload: [String: LynValue] = [:], queue: String = "default", delaySeconds: Int = 0) throws -> Int64 {
    try Queue.dispatch(name, payload: payload, queue: queue, delaySeconds: delaySeconds)
}

public func jobProgress(_ jobId: Int64) -> [String: LynValue]? {
    Queue.jobProgress(jobId)
}
