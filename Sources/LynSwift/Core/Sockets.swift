import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Plain TCP to another server, with time limits: what `Connection` is made on.
enum Sockets {
    /// Writing to someone who has gone is an error, not the end of the program (SIGPIPE): on macOS the socket says so, on
    /// Linux each write does.
    static func noSigpipe(_ fd: Int32) {
        #if canImport(Darwin)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }
    #if canImport(Darwin)
    static let stream = SOCK_STREAM
    private static let sendFlags: Int32 = 0
    private static let open = Darwin.connect
    static let close = Darwin.close
    #else
    static let stream = Int32(SOCK_STREAM.rawValue)
    private static let sendFlags = Int32(MSG_NOSIGNAL)
    private static let open = Glibc.connect
    static let close = Glibc.close
    #endif

    /// A socket that programs which this one starts don't get: a scheduled task that goes on must not hold the server's port.
    static func make(_ family: Int32, _ type: Int32, _ proto: Int32) -> Int32 {
        #if canImport(Darwin)
        let fd = socket(family, type, proto)
        if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fd
        #else
        return socket(family, type | Int32(SOCK_CLOEXEC.rawValue), proto)
        #endif
    }

    /// `accept`, with such a socket.
    static func accept(_ fd: Int32, _ address: UnsafeMutablePointer<sockaddr>, _ length: UnsafeMutablePointer<socklen_t>) -> Int32 {
        #if canImport(Darwin)
        let client = Darwin.accept(fd, address, length)
        if client >= 0 { _ = fcntl(client, F_SETFD, FD_CLOEXEC) }
        return client
        #else
        return accept4(fd, address, length, Int32(SOCK_CLOEXEC.rawValue))
        #endif
    }

    /// The first of the host's addresses that answers.
    static func connect(_ host: String, _ port: UInt16, timeoutSeconds: Int) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = stream
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &found) == 0 else { throw LynFrameworkError("DNS lookup failed for \(host):\(port)") }
        defer { freeaddrinfo(found) }
        var next = found
        while let a = next?.pointee {
            next = a.ai_next
            let fd = make(a.ai_family, a.ai_socktype, a.ai_protocol)
            guard fd >= 0 else { continue }
            var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
            noSigpipe(fd)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            if open(fd, a.ai_addr, a.ai_addrlen) == 0 { return fd }
            _ = close(fd)
        }
        throw LynFrameworkError("Connection failed to \(host):\(port)")
    }

    static func write(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { p in
            var sent = 0
            while sent < data.count {
                let n = send(fd, p.baseAddress!.advanced(by: sent), data.count - sent, sendFlags)
                if n <= 0 { throw LynFrameworkError("The connection was closed") }
                sent += n
            }
        }
    }
}
