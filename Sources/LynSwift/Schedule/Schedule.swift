import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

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
        // Vixie cron semantics: when both DOM & DOW are restricted, match if EITHER matches
        if !domWildcard && !dowWildcard {
            return daysOfMonth.contains(dom) || daysOfWeek.contains(dow)
        }
        return daysOfMonth.contains(dom) && daysOfWeek.contains(dow)
    }

    public func nextRunDate(after date: Date = Date(), timeZone: TimeZone = TimeZone(identifier: "UTC")!) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        // Round up to next whole minute
        let sec = cal.component(.second, from: date)
        var probe = date.addingTimeInterval(Double(60 - sec))
        for _ in 0..<(366 * 24 * 60) {
            if isDue(at: probe, timeZone: timeZone) { return probe }
            probe = probe.addingTimeInterval(60)
        }
        return nil
    }

    private static func parseField(_ field: String, min: Int, max: Int) throws -> Set<Int> {
        var out = Set<Int>()
        for part in field.split(separator: ",") {
            let stepParts = part.split(separator: "/")
            guard (1...2).contains(stepParts.count) else { throw LynFrameworkError("Invalid cron field '\(field)'") }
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
            var v = lo
            while v <= hi {
                out.insert(v)
                v += step
            }
        }
        guard !out.isEmpty else { throw LynFrameworkError("Empty cron field '\(field)'") }
        return out
    }
}

public final class ScheduledTask: @unchecked Sendable {
    public let name: String
    public let description: String
    public private(set) var cron: CronExpression
    public private(set) var timeZone: TimeZone = TimeZone(identifier: "UTC")!
    public private(set) var withoutOverlappingFlag: Bool = false
    /// What is wrong with its time: then it never runs, and the app doesn't start
    public private(set) var problem: String?
    private var whenGuard: (@Sendable () -> Bool)?
    private let action: @Sendable () throws -> Void

    public init(name: String, expression: String = "* * * * *", description: String = "", action: @escaping @Sendable () throws -> Void) {
        self.name = name
        self.description = description
        self.action = action
        do { cron = try CronExpression(expression) } catch {
            cron = try! CronExpression("0 0 31 2 *") // (never)
            problem = error.localizedDescription
        }
    }

    @discardableResult public func cron(_ expr: String) throws -> ScheduledTask { self.cron = try CronExpression(expr); problem = nil; return self }
    @discardableResult public func everyMinute() -> ScheduledTask { self.cron = try! CronExpression("* * * * *"); return self }
    @discardableResult public func everyFiveMinutes() -> ScheduledTask { self.cron = try! CronExpression("*/5 * * * *"); return self }
    @discardableResult public func hourly() -> ScheduledTask { self.cron = try! CronExpression("0 * * * *"); return self }
    @discardableResult public func daily() -> ScheduledTask { self.cron = try! CronExpression("0 0 * * *"); return self }
    @discardableResult public func dailyAt(_ hour: Int, _ minute: Int = 0) -> ScheduledTask {
        self.cron = try! CronExpression("\(max(0, min(59, minute))) \(max(0, min(23, hour))) * * *"); return self
    }
    @discardableResult public func weeklyOn(_ dow: Int, hour: Int = 0, minute: Int = 0) -> ScheduledTask {
        do { cron = try CronExpression("\(minute) \(hour) * * \(dow)") } catch { problem = error.localizedDescription }
        return self
    }
    @discardableResult public func weekdays() -> ScheduledTask { self.cron = try! CronExpression("0 9 * * 1-5"); return self }
    @discardableResult public func timezone(_ id: String) -> ScheduledTask {
        if let tz = TimeZone(identifier: id) { self.timeZone = tz } else { problem = "There is no time zone '\(id)': write it as Europe/Berlin" }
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

/// Scheduled Cron Task Runner with non-blocking `flock` overlap protection.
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

    /// What to ask of fcntl for a lock (or none) on all of a file.
    private static func wholeFile(_ type: Int32) -> flock {
        var all = flock()
        all.l_type = Int16(type)
        all.l_whence = Int16(SEEK_SET)
        return all
    }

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

    /// Throws what is wrong with the times of the tasks. The app asks before it starts.
    public static func check() throws {
        for t in list() { if let p = t.problem { throw LynFrameworkError("Scheduled task '\(t.name)': \(p)") } }
    }

    @discardableResult
    public static func runDue(at date: Date = Date(), forceAll: Bool = false) -> [RunResult] {
        let (tasks, lockDir) = state.withLock { ($0.tasks, $0.lockDir) }
        var results: [RunResult] = []
        for task in tasks where forceAll || task.problem != nil || task.isDue(at: date) {
            if let p = task.problem {
                results.append(RunResult(name: task.name, status: "failed", error: p))
                continue
            }
            if task.withoutOverlappingFlag {
                try? FilePermissions.ensurePrivateDirectory(lockDir)
                let lockPath = (lockDir as NSString).appendingPathComponent("\(LynCrypto.sha256Hex(task.name)).lock")
                let fd = FilePermissions.isOurs(lockDir) ? open(lockPath, O_CREAT | O_RDWR, 0o600) : -1
                guard fd >= 0 else {
                    results.append(RunResult(name: task.name, status: "skipped_lock", error: "Could not open lock file"))
                    continue
                }
                var fl = Self.wholeFile(F_WRLCK)
                if fcntl(fd, F_SETLK, &fl) != 0 {
                    _ = close(fd)
                    results.append(RunResult(name: task.name, status: "skipped_lock", error: nil))
                    continue
                }
                defer {
                    var unl = Self.wholeFile(F_UNLCK)
                    _ = fcntl(fd, F_SETLK, &unl)
                    _ = close(fd)
                }
                do {
                    try task.run()
                    results.append(RunResult(name: task.name, status: "ran", error: nil))
                } catch {
                    results.append(RunResult(name: task.name, status: "failed", error: error.localizedDescription))
                }
            } else {
                do {
                    try task.run()
                    results.append(RunResult(name: task.name, status: "ran", error: nil))
                } catch {
                    results.append(RunResult(name: task.name, status: "failed", error: error.localizedDescription))
                }
            }
        }
        return results
    }
}
