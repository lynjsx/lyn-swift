import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum Spawn {
    /// Starts a program that gets no other file of this one than where it prints.
    /// - program: its whole path
    /// - group: whether it begins a process group of its own
    static func start(_ program: String, _ arguments: [String], environment: [String: String], folder: String, out: Int32, err: Int32, group: Bool) throws -> pid_t {
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t(), attributes = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out, 1)
        posix_spawn_file_actions_adddup2(&actions, err, 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder)
        var flags = group ? Int16(POSIX_SPAWN_SETPGROUP) : 0
        #if canImport(Darwin)
        flags |= Int16(POSIX_SPAWN_CLOEXEC_DEFAULT) // (on Linux each file that this program opens says so itself)
        #endif
        posix_spawnattr_setflags(&attributes, flags)
        if group { posix_spawnattr_setpgroup(&attributes, 0) }

        var pid: pid_t = 0
        let argv = ([program] + arguments).map { strdup($0) } + [nil], envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for p in argv + envp { free(p) } }
        let failed = posix_spawn(&pid, program, &actions, &attributes, argv, envp)
        guard failed == 0 else { throw LynFrameworkError("Can't start \(program): \(String(cString: strerror(failed)))") }
        return pid
    }
}

/// A program with limits: of its environment, time, output and memory. When it goes over one, it ends with everything it started.
struct LimitedProcess {
    var environment: [String: String] = [:]
    var folder: String
    var seconds: Double
    var maxBytes: Int
    var maxMemory: UInt64?

    struct Result { let status: Int32; let signal: Int32; let out: Data; let err: Data }
    enum Stopped: Error, LocalizedError {
        case time(Double), output(Int), memory(UInt64)
        var errorDescription: String? {
            switch self {
            case .time(let s): return "took longer than \(s < 1 ? "\(s)" : "\(Int(s))") seconds"
            case .output(let n): return "printed more than \(n) bytes"
            case .memory(let n): return "used more than \(n / 1_048_576) MB of memory"
            }
        }
    }

    /// - program: its whole path
    func run(_ program: String, _ arguments: [String]) throws -> Result {
        var ends: [[Int32]] = []
        for _ in 0..<2 {
            var p: [Int32] = [0, 0]
            guard pipe(&p) == 0 else { throw LynFrameworkError("Can't start \(program): \(String(cString: strerror(errno)))") }
            for fd in p { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            ends.append(p)
        }
        defer { for p in ends { close(p[0]) } }

        // (a process group of its own, so that all of it can be ended)
        let begun = Swift.Result<pid_t, any Error> { try Spawn.start(program, arguments, environment: environment, folder: folder, out: ends[0][1], err: ends[1][1], group: true) }
        for p in ends { close(p[1]) }
        let pid = try begun.get()

        var said = [Data(), Data()], open = [true, true], status: Int32 = 0, over: Stopped?
        let until = Date().addingTimeInterval(seconds)
        var buffer = [UInt8](repeating: 0, count: 65536)
        while open.contains(true), over == nil {
            var polls = (0..<2).map { pollfd(fd: open[$0] ? ends[$0][0] : -1, events: Int16(POLLIN), revents: 0) }
            _ = poll(&polls, 2, 50)
            for i in 0..<2 where polls[i].revents != 0 {
                let n = read(ends[i][0], &buffer, buffer.count)
                if n > 0 { said[i].append(contentsOf: buffer[..<n]) } else if n == 0 || errno != EINTR { open[i] = false }
            }
            if said[0].count + said[1].count > maxBytes { over = .output(maxBytes) }
            else if Date() >= until { over = .time(seconds) }
            else if let most = maxMemory, Self.memory(of: pid) > most { over = .memory(most) }
        }
        // (it can close its output and go on)
        var ended = false
        while over == nil && !ended {
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid || r < 0 && errno != EINTR { ended = true } else if Date() >= until { over = .time(seconds) } else { usleep(5000) }
        }
        kill(-pid, SIGKILL) // what it started, too
        if !ended { while waitpid(pid, &status, 0) < 0 && errno == EINTR {} }
        if let over { throw over }
        let signal = status & 0x7f
        return Result(status: signal == 0 ? (status >> 8) & 0xff : -1, signal: signal, out: said[0], err: said[1])
    }

    /// (Linux has a limit for that: see CLynJail)
    private static func memory(of pid: pid_t) -> UInt64 {
        #if canImport(Darwin)
        var usage = rusage_info_v2()
        let r = withUnsafeMutablePointer(to: &usage) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
        return r == 0 ? usage.ri_phys_footprint : 0
        #else
        return 0
        #endif
    }
}
