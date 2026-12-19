import Foundation
#if !canImport(Darwin)
import Glibc
#endif

/// A connection to another server (Redis, SMTP) that can be encrypted from the start or later (STARTTLS), and read to
/// the end of a line or for a number of bytes.
///
/// What encrypts it is `TlsStream`: Secure Transport on macOS, OpenSSL on Linux. The server's certificate must be trusted
/// by this computer, or signed by `caFile`, and be for `host`.
final class Connection {
    let host: String
    private var fd: Int32
    private var tls: TlsStream?
    private var buffer = Data()
    private let name: String

    /// name: what is at the other end, for messages ("Redis").
    init(_ host: String, _ port: UInt16, timeoutSeconds: Int, name: String) throws {
        self.host = host
        self.name = name
        do { fd = try Sockets.connect(host, port, timeoutSeconds: timeoutSeconds) } catch { throw LynFrameworkError("\(name): \(error.localizedDescription)") }
    }

    deinit { close() }

    func close() {
        tls?.close()
        tls = nil
        if fd >= 0 { Sockets.close(fd) }
        fd = -1
    }

    /// Encrypts the connection from here on. Throws when the certificate isn't one for this host that can be trusted:
    /// nothing has been sent then.
    func startTls(caFile: String? = nil) throws {
        // What came before the handshake isn't from the server the certificate speaks for
        guard buffer.isEmpty else { throw LynFrameworkError("\(name): \(host) sent something before the encrypted part began") }
        tls = try TlsStream(fd, host: host, caFile: caFile, name: name)
    }

    func write(_ data: Data) throws {
        if let tls { try tls.write(data) } else { try Sockets.write(fd, data) }
    }

    /// More bytes into the buffer.
    private func fill() throws {
        var bytes = [UInt8](repeating: 0, count: 16_384)
        var n = 0
        if let tls {
            n = try tls.read(&bytes)
        } else {
            repeat { n = recv(fd, &bytes, bytes.count, 0) } while n < 0 && errno == EINTR
            guard n > 0 else { throw LynFrameworkError("\(name): \(host) \(n == 0 ? "closed the connection" : "didn't answer in time")") }
        }
        buffer.append(contentsOf: bytes[0..<n])
    }

    /// The next line, without its end.
    func line(max: Int = 100_000) throws -> String {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                var text = buffer[buffer.startIndex..<end]
                if text.last == 0x0D { text.removeLast() }
                let line = String(decoding: text, as: UTF8.self)
                buffer = Data(buffer[buffer.index(after: end)...])
                return line
            }
            guard buffer.count < max else { throw LynFrameworkError("\(name): \(host) sent a line that is too long") }
            try fill()
        }
    }

    func bytes(_ count: Int) throws -> Data {
        while buffer.count < count { try fill() }
        let out = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return out
    }
}
