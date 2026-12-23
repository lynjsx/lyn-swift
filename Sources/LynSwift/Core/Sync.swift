import Foundation

/// Thread-safe lock-protected state container compatible with Swift 6 strict concurrency.
public final class Locked<Value>: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var value: Value

    public init(_ value: Value) {
        self.value = value
    }

    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    public var current: Value {
        get { withLock { $0 } }
        set { withLock { $0 = newValue } }
    }
}

/// Standard framework error for user-facing RPC and HTTP errors.
public struct RpcError: Error, Sendable, LocalizedError {
    public let message: String
    public let status: Int
    public let data: [String: LynValue]?

    public init(_ message: String, status: Int = 400, data: [String: LynValue]? = nil) {
        self.message = message
        self.status = status
        self.data = data
    }

    public var errorDescription: String? { message }
}

/// Framework configuration / logic error (equivalent to PHP LogicException / RuntimeException).
public struct LynFrameworkError: Error, Sendable, LocalizedError {
    public let message: String
    public let status: Int
    /// What SQLite calls it (its extended result code), when it comes from the database
    public private(set) var sqliteCode: Int32?

    public init(_ message: String, status: Int = 500) {
        self.message = message
        self.status = status
    }

    init(_ message: String, sqlite code: Int32) {
        self.init(message)
        sqliteCode = code
    }

    /// The same error with more in front of its message.
    func said(in place: String) -> LynFrameworkError {
        var e = LynFrameworkError("\(place): \(message)", status: status)
        e.sqliteCode = sqliteCode
        return e
    }

    public var errorDescription: String? { message }
}

/// Compilation error with exact file:line:column location.
public struct CompileError: Error, Sendable, LocalizedError, Equatable {
    public let message: String
    public let file: String
    public let line: Int
    public let column: Int
    public let offset: Int

    public init(_ message: String, file: String = "<input>", line: Int = 1, column: Int = 1, offset: Int = 0) {
        self.message = message
        self.file = file
        self.line = max(1, line)
        self.column = max(1, column)
        self.offset = max(0, offset)
    }

    public var errorDescription: String? {
        "\(file):\(line):\(column): \(message)"
    }
}

/// Computes 1-based line and column for a UTF-8 byte offset in a string.
public func lineAndColumn(in source: String, byteOffset: Int) -> (line: Int, column: Int) {
    let bytes = Array(source.utf8)
    let limit = max(0, min(byteOffset, bytes.count))
    var line = 1
    var col = 1
    for i in 0..<limit {
        if bytes[i] == 0x0A {
            line += 1
            col = 1
        } else {
            col += 1
        }
    }
    return (line, col)
}

/// Levenshtein edit distance for helpful compiler and Context strict-mode suggestions.
public func levenshteinDistance(_ a: String, _ b: String) -> Int {
    let aChars = Array(a.lowercased())
    let bChars = Array(b.lowercased())
    if aChars.isEmpty { return bChars.count }
    if bChars.isEmpty { return aChars.count }
    var prev = Array(0...bChars.count)
    var curr = Array(repeating: 0, count: bChars.count + 1)
    for (i, ac) in aChars.enumerated() {
        curr[0] = i + 1
        for (j, bc) in bChars.enumerated() {
            let cost = ac == bc ? 0 : 1
            curr[j + 1] = min(prev[j + 1] + 1, curr[j] + 1, prev[j] + cost)
        }
        swap(&prev, &curr)
    }
    return prev[bChars.count]
}

/// POSIX file permission helper (H-30: 0700 dirs, 0600 files).
public enum FilePermissions {
    public static func ensurePrivateDirectory(_ path: String) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    /// The folder that a file is in; "" for a name alone. By bytes: a name may begin with a combining mark, which makes one
    /// character of it and the `/`, and Foundation on Linux then takes the folder above.
    static func folder(of path: String) -> String {
        path.utf8.lastIndex(of: UInt8(ascii: "/")).map { $0 == path.startIndex ? "/" : String(path[..<$0]) } ?? ""
    }

    /// The folder for temporary files, with a slash at its end: TMPDIR, or the system's. (The tests have one of their own.)
    static let temporaryFolder = Locked(folder(ProcessInfo.processInfo.environment["TMPDIR"]))

    static func folder(_ own: String?) -> String {
        var isFolder: ObjCBool = false
        guard let own, own.hasPrefix("/"), FileManager.default.fileExists(atPath: own, isDirectory: &isFolder), isFolder.boolValue else { return NSTemporaryDirectory() }
        return own.hasSuffix("/") ? own : own + "/"
    }

    /// On macOS each user has a temporary folder of their own. Any other, such as Linux's /tmp, may be for all users.
    private static func isForAll(_ folder: String) -> Bool {
        #if canImport(Darwin)
        return folder != NSTemporaryDirectory()
        #else
        return true
        #endif
    }

    /// A folder for the app in the folder for temporary files. Where all users have that one, its name has the user's
    /// number in it, and `isOurs` says whether someone else made it first.
    static func temporary(_ name: String) -> String {
        let all = temporaryFolder.current
        return all + (isForAll(all) ? "\(name)-\(geteuid())" : name)
    }

    /// Whether nobody else can change what is in a folder that `temporary` named. (Yes for any other folder: the app chose it.)
    static func isOurs(_ path: String) -> Bool {
        let all = temporaryFolder.current
        guard isForAll(all) && path.hasPrefix(all) else { return true }
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid() && info.st_mode & 0o022 == 0
    }

    public static func writePrivateFile(_ data: Data, to path: String) throws {
        let dir = folder(of: path)
        if !dir.isEmpty {
            try ensurePrivateDirectory(dir)
        }
        let tmp = "\(path).\(LynCrypto.randomHex(8)).tmp"
        // (nobody else can read it, from its first byte on)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        var isWhole = fd >= 0
        if fd >= 0 {
            isWhole = data.withUnsafeBytes { bytes in
                var at = 0
                while at < bytes.count {
                    let n = Foundation.write(fd, bytes.baseAddress! + at, bytes.count - at)
                    if n > 0 { at += n } else if errno != EINTR { return false }
                }
                return true
            }
            close(fd)
        }
        if !isWhole || rename(tmp, path) != 0 {
            unlink(tmp)
            throw LynFrameworkError("Failed to atomically write file at \(path)")
        }
    }
}
