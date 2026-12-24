import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// What Lyn Studio keeps itself so that its Activity pages have something to show: the last mails, and the last run of each
/// scheduled task. In files in the cache folder (.lyn-cache/studio), because mail is mostly sent by `lyns queue:work` and
/// tasks run in `lyns schedule:work`, which are other processes than the dev server.
///
/// Mails hold sign-in and reset links and people's addresses, so nothing is kept unless all of this is so:
/// - it isn't production;
/// - on.json says so, for this machine and a time that isn't over. The dev server writes it when it starts, and each request
///   that Studio answers makes it last 24 hours from then. A process without APP_ENV can't tell where it is, and a folder
///   copied to a server would go on collecting mail there;
/// - the process is the dev server or one of the `lyns` commands (`keepIn`), not a test run.
///
/// Keeping never changes what the app does: every failure here is silent, and no lock is waited for longer than half a second.
struct ActivityStore: Sendable {
    private static let keepSeconds: Int64 = 24 * 3600
    private static let maxMails = 50, maxBody = 256 << 10, maxText = 1000, maxItems = 100, maxBytes = 8 << 20

    // The texts of docs/studio-api.md, the same in every Lyn port
    static let stillRunning = "Not run: it is still running"
    private static let taskDied = "The task's process ended before it finished"

    /// The folder `studio` in a project's cache folder. Nothing is made until something is kept.
    private let dir: String
    init(cacheDir: String) { dir = (cacheDir as NSString).appendingPathComponent("studio") }
    private func path(_ name: String) -> String { dir + "/" + name }

    private static let kept = Locked<ActivityStore?>(nil)
    /// For tests: microseconds since 1970, and what this computer is called
    static let clock = Locked<(@Sendable () -> Int64)?>(nil), machine = Locked<String?>(nil)

    /// Makes this process keep mails and runs in `cacheDir`, as long as `keeping()` finds that it may; nil ends that.
    static func keepIn(_ cacheDir: String?) { kept.current = cacheDir.map(ActivityStore.init) }
    static var isKeeping: Bool { kept.current != nil }

    /// Whether a test runner started this: what an app's tests send isn't mail anybody looks for.
    static var isTestRun: Bool { NSClassFromString("XCTestCase") != nil || NSClassFromString("XCTest.XCTestCase") != nil }

    /// The store of this process, or nil when it keeps nothing (any more).
    static func keeping() -> ActivityStore? {
        guard let store = kept.current, !Env.isProduction(), let on = store.read(store.path("on.json")), let until = on["until"]?.int64Value else { return nil }
        if until <= now() / 1_000_000 {
            store.clearMails() // nobody looks at them any more
            return nil
        }
        return on["machine"]?.stringValue == name() && isPrivate(store.dir) ? store : nil
    }

    /// Studio is in use here: this computer keeps mails and runs for the next 24 hours.
    func renew() {
        if Env.isProduction() { return }
        let until = Self.now() / 1_000_000 + Self.keepSeconds
        let on = read(path("on.json"))
        if let on, on["machine"]?.stringValue == Self.name(), let had = on["until"]?.int64Value, abs(had - until) < 60 { return } // (a page of Studio makes several requests)
        guard folder(nil) != nil else { return }
        write(["machine": .string(Self.name()), "until": .int(until)], to: path("on.json"))
    }

    /// This computer's name. (A Mac's can change with the network it is on: the next request to Studio puts it right.)
    private static func name() -> String {
        if let name = machine.current { return name }
        var bytes = [CChar](repeating: 0, count: 257)
        gethostname(&bytes, 256)
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static let last = Locked<Int64>(0)
    /// The time now. Never twice the same in this process, so that what is kept in one moment has an order.
    static func now() -> Int64 {
        if let clock = clock.current { return clock() }
        return last.withLock { l in l = max(l + 1, Int64(Date().timeIntervalSince1970 * 1_000_000)); return l }
    }

    // MARK: Mails

    /// A mail that the app's mailer handed over at `at`. status: sent, logged or failed; then error says why.
    func add(_ m: MailMessage, from: MailAddress?, headers: [(String, String)], transport: String, status: String, error: (any Error)?, at: Int64) {
        guard let folder = folder("mail") else { return }
        func text(_ s: String) -> String { Mask.cut(Mask.start(s, 4 * Self.maxText), Self.maxText) }
        func some(_ s: String?, _ cut: (String) -> String) -> LynValue { s.flatMap { $0.isEmpty ? nil : .string(cut($0)) } ?? .null }
        func shown(_ a: MailAddress) -> String { a.name.flatMap { $0.isEmpty ? nil : "\($0) <\(a.email)>" } ?? a.email }
        func isTooLong(_ s: String?) -> Bool { (s?.utf8.count ?? 0) > Self.maxBody }
        let to = m.to.map(shown), cc = m.cc.map(shown), bcc = m.bcc.map(shown)
        func shortened(_ list: [String]) -> LynValue { .array(list.prefix(Self.maxItems).map { .string(text($0)) }) }
        let own: Set<String> = ["from", "to", "cc", "bcc", "reply-to", "subject"]
        var why = LynValue.null
        if status == "failed" {
            let said = error.map(Mask.message) ?? ""
            why = .string(said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "The mail wasn't sent" : said)
        }
        write([
            "sentAt": .int(at / 1_000_000), "from": some(from.map(shown), text), "replyTo": some(m.replyTo.map(shown), text), "to": shortened(to), "cc": shortened(cc), "bcc": shortened(bcc),
            "recipients": .int(Int64(to.count + cc.count + bcc.count)), "subject": .string(text(m.subject)), "transport": .string(text(transport)), "status": .string(status), "error": why,
            "text": some(m.textBody) { Mask.start($0, Self.maxBody) }, "html": some(m.htmlBody) { Mask.start($0, Self.maxBody) }, "cut": .bool(isTooLong(m.textBody) || isTooLong(m.htmlBody)),
            "headers": .array(headers.filter { !own.contains($0.0.lowercased()) }.prefix(Self.maxItems).map { ["name": .string(text($0.0)), "value": .string(text($0.1))] }),
            "attachments": .array(m.attachments.prefix(Self.maxItems).map { ["name": .string(text($0.filename)), "type": some($0.mimeType, text), "bytes": .int(Int64($0.data.count))] })
        ], to: folder + "/" + Self.stamp(at) + ".json")
        prune()
    }

    /// The kept mails with their `id`, newest first, after those that are too old or too many are gone.
    func mails() -> [LynValue] {
        prune().compactMap { file in
            guard let m = read(path("mail/" + file))?.objectValue, m["sentAt"]?.int64Value != nil, ["sent", "logged", "failed"].contains(m["status"]?.stringValue ?? ""),
                  ["to", "cc", "bcc", "headers", "attachments"].allSatisfy({ m[$0]?.arrayValue != nil }) else { return nil } // not one that this version wrote
            return .object(OrderedMap([("id", .string(String(file.dropLast(5))))] + m.map { ($0.0, $0.1) }))
        }
    }

    /// Empties the list.
    func clearMails() { for file in files("mail", ".json") + files("mail", ".tmp") { unlink(path("mail/" + file)) } }

    /// Deletes the mails that are too old or too many, and gives the files that stay, newest first.
    @discardableResult
    func prune() -> [String] {
        let now = Self.now()
        for file in files("mail", ".tmp") { // of a process that died while it wrote
            if let info = Self.info(path("mail/" + file)), Self.modified(info) < Double(now) / 1_000_000 - 60 { unlink(path("mail/" + file)) }
        }
        let oldest = Self.digits(now - Self.keepSeconds * 1_000_000)
        var stay: [String] = [], size = 0
        for file in files("mail", ".json").reversed() {
            size += Self.info(path("mail/" + file)).map { Int($0.st_size) } ?? 0
            if stay.count >= Self.maxMails || size > Self.maxBytes || file < oldest { unlink(path("mail/" + file)) } else { stay.append(file) }
        }
        return stay
    }

    // MARK: Runs

    /// How a task's last run that ended went.
    struct LastRun: Sendable {
        /// Unix seconds
        var startedAt: Int64
        var durationMs: Double?
        /// Nil when it didn't fail
        var error: String?

        /// A run that started at `startedAt` (`now()`) and ended just now.
        static func ended(startedAt: Int64, durationMs: Double, failed: (any Error)?) -> LastRun {
            LastRun(startedAt: startedAt / 1_000_000, durationMs: Profiler.rounded(durationMs), error: failed.map(reason))
        }
        /// What a failed task is shown with: there is always a text.
        static func reason(_ error: any Error) -> String {
            let said = Mask.message(error)
            return said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "The task failed" : said
        }

        var status: String { error == nil ? "ran" : "failed" }
        var json: LynValue {
            ["startedAt": .int(startedAt), "status": .string(status), "durationMs": durationMs.map { .double($0) } ?? .null, "error": error.map { .string($0) } ?? .null]
        }
    }

    /// What is known of a task's runs.
    struct TaskState { var isRunning = false; var last: LastRun? }

    /// A key for each task that stays the same when another one is added or moved: its name, and which one of that name.
    static func taskKeys(_ names: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return names.map { name in
            seen[name, default: 0] += 1
            return String(LynCrypto.sha256Hex("\(name)\n\(seen[name]!)").prefix(40))
        }
    }

    /// A run that goes on. It holds a lock that the system gives back when this process dies, so a run that never ends isn't
    /// taken for one that goes on.
    struct Run {
        let store: ActivityStore, lock: FileLock, task: String, at: String

        /// Notes how it ended. tasks: the keys of all tasks there are; others are forgotten.
        func ended(_ last: LastRun, among tasks: [String]) {
            store.remember(task, ["at": .string(at), "status": .string(last.status), "durationMs": last.durationMs.map { .double($0) } ?? .null, "error": last.error.map { .string($0) } ?? .null], tasks)
            unlink(lock.path)
            lock.release()
        }
    }

    /// Notes that the task with this key starts; nil when that can't be kept.
    func runStarted(_ task: String) -> Run? {
        guard let folder = folder("runs") else { return nil }
        let at = Self.stamp(Self.now())
        guard case .taken(let lock) = FileLock.soon("\(folder)/\(at)-\(task).run") else { return nil }
        _ = Foundation.write(lock.fd, "1", 1) // (empty: not locked yet)
        return Run(store: self, lock: lock, task: task, at: at)
    }

    /// What is known of each task's runs, by key.
    func runs() -> [String: TaskState] {
        let marks = marks()
        var out: [String: TaskState] = [:]
        for (task, run) in Self.newest(lastRuns(), marks.dead) {
            out[task, default: TaskState()].last = Self.lastRun(run)
        }
        for task in marks.going { out[task, default: TaskState()].isRunning = true }
        return out
    }

    /// The last run of a task that came to its end; nil when none is kept.
    func lastEnd(of task: ScheduledTask) -> LastRun? {
        let all = Schedule.list(), keys = Self.taskKeys(all.map(\.name))
        return all.firstIndex { $0 === task }.flatMap { lastRuns()[keys[$0]] }.map(Self.lastRun)
    }

    private static func lastRun(_ run: LynValue) -> LastRun {
        let at = Int64(run["at"]?.stringValue?.prefix(16) ?? "") ?? 0
        return LastRun(startedAt: at / 1_000_000, durationMs: run["durationMs"]?.doubleValue, error: run["error"]?.stringValue)
    }

    /// Takes the lock of Run now for the task with this key; nil while somebody else has it. Without a folder for locks there
    /// is none to wait for.
    func once(_ task: String) -> (() -> Void)? {
        guard let folder = folder("runs") else { return {} }
        switch FileLock.take("\(folder)/\(task).lock") {
        case .taken(let lock): return { lock.release() }
        case .busy: return nil
        case .impossible: return {}
        }
    }

    private func remember(_ task: String, _ run: LynValue, _ tasks: [String]) {
        guard case .taken(let lock) = FileLock.soon(path("schedule.lock")) else { return } // the task isn't held up for longer
        defer { lock.release() }
        let marks = marks()
        let all = Self.newest(Self.newest(lastRuns(), marks.dead), [task: run]).filter { tasks.contains($0.key) }
        write(.object(all), to: path("schedule.json"))
        for file in marks.gone { unlink(path("runs/" + file)) }
    }

    /// What schedule.json says; what can't be read isn't there.
    private func lastRuns() -> [String: LynValue] {
        guard let all = read(path("schedule.json"))?.objectValue else { return [:] }
        var out: [String: LynValue] = [:]
        for (task, run) in all {
            let isFailed = run["status"]?.stringValue == "failed"
            guard run["at"]?.stringValue?.wholeMatch(of: /[0-9]{16}-[0-9a-f]{8}/) != nil, isFailed || run["status"]?.stringValue == "ran", isFailed == (run["error"]?.stringValue != nil) else { continue }
            out[task] = run
        }
        return out
    }

    /// Of each task the run that started last.
    private static func newest(_ runs: [String: LynValue], _ others: [String: LynValue]) -> [String: LynValue] {
        runs.merging(others) { a, b in (b["at"]?.stringValue ?? "") > (a["at"]?.stringValue ?? "") ? b : a }
    }

    /// The files of runs that have no end yet: the tasks whose process still holds one, the last run of tasks whose process is
    /// gone, and the files of those.
    private func marks() -> (going: Set<String>, dead: [String: LynValue], gone: [String]) {
        var going: Set<String> = [], dead: [String: LynValue] = [:], gone: [String] = []
        for file in files("runs", ".run") {
            guard let m = file.wholeMatch(of: /([0-9]{16}-[0-9a-f]{8})-([0-9a-f]{40})\.run/), let isHeld = FileLock.isHeld(path("runs/" + file)) else { continue }
            if isHeld { going.insert(String(m.2)); continue }
            dead = Self.newest(dead, [String(m.2): ["at": .string(String(m.1)), "status": "failed", "durationMs": .null, "error": .string(Self.taskDied)]])
            gone.append(file)
        }
        return (going, dead, gone)
    }

    // MARK: Files

    /// The store's folder, or one in it, that only this user can open, made if needed; nil when there can't be one.
    private func folder(_ name: String?) -> String? {
        try? FileManager.default.createDirectory(atPath: (dir as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let all = name.map { [dir, path($0)] } ?? [dir]
        for d in all {
            if mkdir(d, 0o700) != 0, errno == EEXIST, let info = Self.info(d), info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 != 0o700 { chmod(d, 0o700) }
            if !Self.isPrivate(d) { return nil }
        }
        return all.last
    }

    /// Whether it is a folder of this account's (not a link) that no other account can write to.
    private static func isPrivate(_ path: String) -> Bool {
        guard let info = info(path) else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid() && info.st_mode & 0o022 == 0
    }

    private static func info(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }
    private static func modified(_ info: stat) -> Double {
        #if canImport(Darwin)
        return Double(info.st_mtimespec.tv_sec)
        #else
        return Double(info.st_mtim.tv_sec)
        #endif
    }

    private static func digits(_ n: Int64) -> String { let s = String(max(0, n)); return String(repeating: "0", count: max(0, 16 - s.count)) + s }
    /// A name that sorts by time: 16 digits of microseconds, and something that no other has.
    private static func stamp(_ at: Int64) -> String { digits(at) + "-" + LynCrypto.randomHex(4) }

    /// The names of the files here with this ending, oldest first: only ours, as the cache folder can be one that others use too.
    private func files(_ folder: String, _ end: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path(folder))) ?? []).filter { $0.hasSuffix(end) && CacheFolder.isActivity($0) }.sorted()
    }

    private func write(_ value: LynValue, to path: String) { try? FilePermissions.writePrivateFile(value.toJSONData(), to: path) }

    /// A JSON object from a file; nil when there is none. (A pipe or a link that somebody put there isn't read.)
    private func read(_ path: String) -> LynValue? {
        guard let info = Self.info(path), info.st_mode & S_IFMT == S_IFREG, let data = FileManager.default.contents(atPath: path), let value = try? LynValue.parseJSON(data), value.objectValue != nil else { return nil }
        return value
    }
}

/// A lock on a file, that the system gives back when this process ends. (Not one of `fcntl`: those don't tell two threads of
/// a process apart.) Programs that this one starts don't inherit it.
struct FileLock: Sendable {
    enum Try { case taken(FileLock), busy, impossible(String) }
    let path: String
    fileprivate let fd: Int32

    /// Makes the file if needed and locks it, or says at once that somebody else has it.
    static func take(_ path: String) -> Try {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return .impossible(String(cString: strerror(errno))) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return .taken(FileLock(path: path, fd: fd)) }
        let why = errno
        close(fd)
        return why == EWOULDBLOCK ? .busy : .impossible(String(cString: strerror(why)))
    }

    /// `take`, tried for at most half a second: enough on a busy computer.
    static func soon(_ path: String) -> Try {
        let end = ContinuousClock.now + .milliseconds(500)
        while true {
            let found = take(path)
            guard case .busy = found, ContinuousClock.now < end else { return found }
            usleep(5000)
        }
    }

    func release() { close(fd) }

    /// Whether a process has the file locked; nil when it is gone, or empty: not locked yet.
    static func isHeld(_ path: String) -> Bool? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) != 0 { return errno == EWOULDBLOCK ? true : nil }
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_size > 0 && access(path, F_OK) == 0 ? false : nil
    }
}
