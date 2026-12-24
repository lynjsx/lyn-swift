import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Files that more than one program or request can write at once.
enum Files {
    /// Runs `body` while nobody else holds the lock at `path`, in this program or another. (It is let go when the program ends.)
    static func locked<T>(_ path: String, _ body: () throws -> T) throws -> T {
        try makeFolder((path as NSString).deletingLastPathComponent)
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LynFrameworkError("Can't write \(path): \(problem())") }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 { guard errno == EINTR else { throw LynFrameworkError("Can't lock \(path): \(problem())") } }
        return try body()
    }

    /// Writes a file that isn't there yet, with these rights from its first byte on.
    static func writeNew(_ text: String, to path: String, mode: mode_t) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw LynFrameworkError("Can't write \(path): \(problem())") }
        defer { close(fd) }
        guard Array(text.utf8).withUnsafeBytes({ Foundation.write(fd, $0.baseAddress, $0.count) }) == text.utf8.count else { throw LynFrameworkError("Can't write \(path): \(problem())") }
    }

    static func makeFolder(_ path: String) throws {
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch {
            throw LynFrameworkError("Can't make the folder \(path): \(problem())")
        }
    }

    /// Writes a file whole or not at all. Without `overwrite`, of two at once one writes it and the other says that it exists.
    /// Never through a symbolic link: that would change a file elsewhere.
    static func write(_ text: String, to path: String, overwrite: Bool = false, what: String = "File", hint: String = "pass --force to overwrite") throws {
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { throw LynFrameworkError("\(path) is a symbolic link: nothing is written through it") }
        let folder = (path as NSString).deletingLastPathComponent
        try makeFolder(folder)
        let part = (folder as NSString).appendingPathComponent(".\((path as NSString).lastPathComponent.prefix(60)).\(LynCrypto.randomHex(6)).part")
        defer { unlink(part) }
        do { try Data(text.utf8).write(to: URL(fileURLWithPath: part)) } catch { throw LynFrameworkError("Can't write \(path): \(problem())") }
        if overwrite {
            guard rename(part, path) == 0 else { throw LynFrameworkError("Can't write \(path): \(problem())") }
        } else if link(part, path) != 0 {
            if errno == EEXIST { throw LynFrameworkError("\(what) already exists: \(path) (\(hint))") }
            // (a disk without hard links)
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw LynFrameworkError(errno == EEXIST ? "\(what) already exists: \(path) (\(hint))" : "Can't write \(path): \(problem())") }
            defer { close(fd) }
            guard Array(text.utf8).withUnsafeBytes({ Foundation.write(fd, $0.baseAddress, $0.count) }) == text.utf8.count else { throw LynFrameworkError("Can't write \(path): \(problem())") }
        }
    }

    private static func problem() -> String { String(cString: strerror(errno)) }

    /// The whole path of a file that is there, without symbolic links and `..`; nil when it isn't.
    static func real(_ path: String) -> String? {
        guard let found = realpath(path, nil) else { return nil }
        defer { free(found) }
        return String(cString: found)
    }
}

/// Work that calls itself for each level of what it reads, as the compiler does.
enum DeepWork {
    private final class Result<T>: @unchecked Sendable { var value: Swift.Result<T, Error>? }
    private static let size = 64 << 20

    /// Runs `body` with room for its calls. A request's thread has half a megabyte, which the compiler can use up on an
    /// ordinary page; and that ends the app.
    static func run<T>(_ body: @escaping () throws -> T) throws -> T {
        if Thread.current.stackSize >= size { return try body() }
        nonisolated(unsafe) let work = body
        let result = Result<T>(), done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result.value = Swift.Result { try work() }
            done.signal()
        }
        thread.stackSize = size
        thread.start()
        done.wait()
        return try result.value!.get()
    }
}
