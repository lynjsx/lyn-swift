import Foundation

/// 5-field Vixie Cron Expression parser & evaluator supporting `*`, `*/n`, `a-b`, `a,b`,
/// aliases (`@yearly`, `@annually`, `@monthly`, `@weekly`, `@daily`, `@midnight`, `@hourly`, `@every_minute`),
/// Vixie DOM/DOW OR semantics, and DST-safe matching.
public struct CronExpression: Sendable, Equatable {
    public let expression: String
    private let minutes: Set<Int>
    private let hours: Set<Int>
    private let daysOfMonth: Set<Int>
    private let months: Set<Int>
    private let daysOfWeek: Set<Int>
    private let domWildcard: Bool
    private let dowWildcard: Bool

    public init(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded: String
        switch trimmed.lowercased() {
        case "@yearly", "@annually": expanded = "0 0 1 1 *"
        case "@monthly": expanded = "0 0 1 * *"
        case "@weekly": expanded = "0 0 * * 0"
        case "@daily", "@midnight": expanded = "0 0 * * *"
        case "@hourly": expanded = "0 * * * *"
        case "@every_minute": expanded = "* * * * *"
        default: expanded = trimmed
        }
        let fields = expanded.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count == 5 else {
            throw LynFrameworkError("Invalid 5-field cron expression '\(raw)'")
        }
        self.expression = expanded
        self.minutes = try Self.parseField(fields[0], min: 0, max: 59)
        self.hours = try Self.parseField(fields[1], min: 0, max: 23)
        self.daysOfMonth = try Self.parseField(fields[2], min: 1, max: 31)
        self.months = try Self.parseField(fields[3], min: 1, max: 12)
        var rawDow = try Self.parseField(fields[4], min: 0, max: 7)
        if rawDow.contains(7) { rawDow.remove(7); rawDow.insert(0) }
        self.daysOfWeek = rawDow
        self.domWildcard = fields[2].hasPrefix("*")
        self.dowWildcard = fields[4].hasPrefix("*")
    }

    public func isDue(at date: Date = Date(), timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.minute, .hour, .day, .month, .weekday], from: date)
        guard let min = comps.minute, let hr = comps.hour, let dom = comps.day, let mon = comps.month, let wd = comps.weekday else {
            return false
        }
        // Calendar weekday: Sunday = 1..Saturday = 7 -> cron 0..6
        let dow = wd - 1
        guard minutes.contains(min) && hours.contains(hr) && months.contains(mon) else {
            return false
        }
        return isDay(dom, dow)
    }

    /// Vixie cron semantics: when both the day of the month and the weekday are restricted, either one is enough.
    private func isDay(_ dom: Int, _ dow: Int) -> Bool {
        if !domWildcard && !dowWildcard { return daysOfMonth.contains(dom) || daysOfWeek.contains(dow) }
        return daysOfMonth.contains(dom) && daysOfWeek.contains(dow)
    }

    /// The next whole minute after `date` that the expression matches, or nil when there is none within four years (29
    /// February comes only that often).
    public func nextRunDate(after date: Date = Date(), timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var probe = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60 + 60)
        let end = probe.addingTimeInterval(1461 * 86_400)
        while probe < end {
            // (the start of the day after it: at midnight itself, or later where the clocks skip midnight)
            let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: probe)).map(cal.startOfDay(for:)) ?? probe
            let next = tomorrow > probe ? tomorrow : probe.addingTimeInterval(60)
            let c = cal.dateComponents([.day, .month, .weekday], from: probe)
            guard months.contains(c.month ?? 0) && isDay(c.day ?? 0, (c.weekday ?? 1) - 1) else { probe = next; continue }
            // (each minute of the day is asked for by itself: where the clocks change, an hour comes twice or not at all)
            while probe < next {
                if isDue(at: probe, timeZone: timeZone) { return probe }
                probe = probe.addingTimeInterval(60)
            }
        }
        return nil
    }

    private static func parseField(_ field: String, min: Int, max: Int) throws -> Set<Int> {
        var out = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let stepParts = part.split(separator: "/", omittingEmptySubsequences: false)
            guard (1...2).contains(stepParts.count), !stepParts.contains("") else { throw LynFrameworkError("Invalid cron field '\(field)'") }
            let step = stepParts.count == 2 ? (Int(stepParts[1]) ?? -1) : 1
            guard step >= 1 else { throw LynFrameworkError("Invalid cron step in '\(field)'") }

            let rangeStr = String(stepParts[0])
            let lo: Int
            let hi: Int
            if rangeStr == "*" {
                lo = min; hi = max
            } else if rangeStr.contains("-") {
                let bounds = rangeStr.split(separator: "-")
                guard bounds.count == 2, let a = Int(bounds[0]), let b = Int(bounds[1]), a >= min, b <= max, a <= b else {
                    throw LynFrameworkError("Invalid cron range '\(rangeStr)'")
                }
                lo = a; hi = b
            } else {
                guard let single = Int(rangeStr), single >= min && single <= max else {
                    throw LynFrameworkError("Invalid cron value '\(rangeStr)'")
                }
                lo = single
                hi = stepParts.count == 2 ? max : single
            }
            out.formUnion(stride(from: lo, through: hi, by: step)) // (`through` stops by itself, also with a step near Int.max)
        }
        guard !out.isEmpty else { throw LynFrameworkError("Empty cron field '\(field)'") }
        return out
    }
}

public final class ScheduledTask: @unchecked Sendable {
    public let name: String
    public let description: String
    public private(set) var cron: CronExpression
    /// When it runs, as it was written: `0 3 * * *`, `@daily`
    public private(set) var expression: String
    public private(set) var timeZone: TimeZone = TimeZone(identifier: "UTC")!
    public private(set) var withoutOverlappingFlag: Bool = false
    /// What is wrong with its time: then it never runs. The app says so when it starts, and so do `schedule:run` and Lyn Studio
    public var problem: String? { wrongTime ?? wrongZone }
    private var wrongTime: String?, wrongZone: String?
    private var whenGuard: (@Sendable () -> Bool)?
    private let action: @Sendable () throws -> Void
    /// What this process knows of its runs, for Lyn Studio
    let known = Locked<(going: Int, last: ActivityStore.LastRun?)>((0, nil))

    public init(name: String, expression: String = "* * * * *", description: String = "", action: @escaping @Sendable () throws -> Void) {
        self.name = name
        self.description = description
        self.action = action
        self.expression = expression
        cron = try! CronExpression("0 0 31 2 *") // (never)
        cron(expression)
    }

    @discardableResult public func cron(_ expr: String) -> ScheduledTask { at(expr) }
    private func at(_ expression: String) -> ScheduledTask {
        self.expression = expression
        do { cron = try CronExpression(expression); wrongTime = nil } catch { wrongTime = error.localizedDescription }
        return self
    }
    @discardableResult public func everyMinute() -> ScheduledTask { at("* * * * *") }
    @discardableResult public func everyFiveMinutes() -> ScheduledTask { at("*/5 * * * *") }
    @discardableResult public func hourly() -> ScheduledTask { at("0 * * * *") }
    @discardableResult public func daily() -> ScheduledTask { at("0 0 * * *") }
    @discardableResult public func dailyAt(_ hour: Int, _ minute: Int = 0) -> ScheduledTask { at("\(max(0, min(59, minute))) \(max(0, min(23, hour))) * * *") }
    @discardableResult public func weeklyOn(_ dow: Int, hour: Int = 0, minute: Int = 0) -> ScheduledTask { at("\(minute) \(hour) * * \(dow)") }
    @discardableResult public func weekdays() -> ScheduledTask { at("0 9 * * 1-5") }
    @discardableResult public func timezone(_ id: String) -> ScheduledTask {
        if let tz = TimeZone(identifier: id) { timeZone = tz; wrongZone = nil } else { wrongZone = "There is no time zone '\(id)': write it as Europe/Berlin" }
        return self
    }
    @discardableResult public func withoutOverlapping() -> ScheduledTask { self.withoutOverlappingFlag = true; return self }
    @discardableResult public func when(_ fn: @escaping @Sendable () -> Bool) -> ScheduledTask { self.whenGuard = fn; return self }

    public func isDue(at date: Date = Date()) -> Bool {
        guard problem == nil, cron.isDue(at: date, timeZone: timeZone) else { return false }
        if let g = whenGuard, !g() { return false }
        return true
    }

    public func run() throws {
        try action()
    }
}

/// Runs the scheduled tasks. A task that must not overlap holds a lock (`flock`) that the system gives back with the process.
public enum Schedule {
    public struct RunResult: Sendable {
        public let name: String
        public let status: String // ran | skipped_lock | failed
        public let error: String?
    }

    private struct State {
        var tasks: [ScheduledTask] = []
        var lockDir: String = FilePermissions.temporary("lyn-schedule-locks")
    }

    private static let state = Locked(State())

    public static func reset() {
        state.withLock { $0.tasks.removeAll() }
    }

    public static func setLockDirectory(_ dir: String) {
        state.withLock { $0.lockDir = dir }
    }

    @discardableResult
    public static func call(_ name: String, expression: String = "* * * * *", description: String = "", _ action: @escaping @Sendable () throws -> Void) -> ScheduledTask {
        let task = ScheduledTask(name: name, expression: expression, description: description, action: action)
        state.withLock { $0.tasks.append(task) }
        return task
    }

    @discardableResult
    public static func job(_ name: String, jobName: String, payload: [String: LynValue] = [:], expression: String = "* * * * *") -> ScheduledTask {
        call(name, expression: expression) {
            _ = try Queue.dispatch(jobName, payload: payload)
        }
    }

    public static func list() -> [ScheduledTask] {
        state.withLock { $0.tasks }
    }

    /// Throws what is wrong with the times of the tasks: for a bootstrap whose app shouldn't start then.
    public static func check() throws {
        for t in list() { if let p = t.problem { throw LynFrameworkError("Scheduled task '\(t.name)': \(p)") } }
    }

    @discardableResult
    public static func runDue(at date: Date = Date(), forceAll: Bool = false) -> [RunResult] {
        var results: [RunResult] = []
        // (one after the other: a condition may ask for what the task before it did)
        for task in list() where forceAll || task.problem != nil || task.isDue(at: date) {
            if let p = task.problem { results.append(RunResult(name: task.name, status: "failed", error: p)); continue }
            switch runNow(task) {
            case .ended(let run, let error): results.append(RunResult(name: task.name, status: run.status, error: error?.localizedDescription))
            case .isRunning: results.append(RunResult(name: task.name, status: "skipped_lock", error: nil))
            case .noLock(let why): results.append(RunResult(name: task.name, status: "failed", error: why))
            }
        }
        return results
    }

    enum Outcome { case ended(ActivityStore.LastRun, (any Error)?), isRunning, noLock(String) }

    /// Runs a task as the scheduler does, whatever its time says, and notes how it went.
    /// - started: what to do once its lock is taken
    static func runNow(_ task: ScheduledTask, started: () -> Void = {}) -> Outcome {
        var lock: FileLock?
        if task.withoutOverlappingFlag {
            let dir = state.withLock { $0.lockDir }
            try? FilePermissions.ensurePrivateDirectory(dir)
            guard FilePermissions.isOurs(dir) else { return .noLock("Not run: \(dir), where its lock is, belongs to another user") }
            switch FileLock.take((dir as NSString).appendingPathComponent("\(LynCrypto.sha256Hex(task.name)).lock")) {
            case .taken(let taken): lock = taken
            case .busy: return .isRunning
            // (what can't be known isn't taken for "still running": nobody would look why it never runs again)
            case .impossible(let why): return .noLock("Not run: its lock can't be made in \(dir) (\(why))")
            }
        }
        started()

        let keys = ActivityStore.taskKeys(list().map(\.name)), mine = list().firstIndex { $0 === task }.map { keys[$0] }
        task.known.withLock { $0.going += 1 }
        let mark = mine.flatMap { ActivityStore.keeping()?.runStarted($0) }
        let startedAt = ActivityStore.now(), clock = ContinuousClock.now
        let before = Set(Db.opened().filter(\.isInOwnTransaction).map(ObjectIdentifier.init))
        var failure: (any Error)?
        do { try task.run() } catch { failure = error }
        // What it left open isn't the next task's
        for db in Db.opened() where !before.contains(ObjectIdentifier(db)) { db.rollBackWhatIsOpen() }
        let took = clock.duration(to: .now).components
        let last = ActivityStore.LastRun.ended(startedAt: startedAt, durationMs: Double(took.seconds) * 1000 + Double(took.attoseconds) / 1e15, failed: failure)
        lock?.release() // (first: who sees that it has ended can start it again)
        task.known.withLock { $0.going -= 1; $0.last = last }
        mark?.ended(last, among: keys)
        return .ended(last, failure)
    }
}
