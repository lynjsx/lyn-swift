import Foundation
import Darwin
import Security

/// A connection to another server (Redis, SMTP) that can be encrypted from the start or later (STARTTLS), and read to
/// the end of a line or for a number of bytes.
///
/// TLS is the system's Secure Transport: the one API of macOS that can encrypt a connection that is open already. It
/// speaks TLS 1.2. The server's certificate must be trusted by this Mac, or signed by `caFile`, and be for `host`.
final class Connection {
    let host: String
    private var fd: Int32
    private var tls: SSLContext?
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
        if let tls { SSLClose(tls) }
        tls = nil
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }

    /// Encrypts the connection from here on. Throws when the certificate isn't one for this host that can be trusted:
    /// nothing has been sent then.
    func startTls(caFile: String? = nil) throws {
        // What came before the handshake isn't from the server the certificate speaks for
        guard buffer.isEmpty else { throw LynFrameworkError("\(name): \(host) sent something before the encrypted part began") }
        guard let ssl = SSLCreateContext(nil, .clientSide, .streamType) else { throw LynFrameworkError("\(name): no TLS here") }
        SSLSetIOFuncs(ssl, Self.read, Self.write)
        SSLSetConnection(ssl, UnsafeRawPointer(bitPattern: Int(fd) + 1)) // (+ 1: 0 would be a null pointer)
        var status = SSLSetProtocolVersionMin(ssl, .tlsProtocol12)
        if status == noErr { status = SSLSetPeerDomainName(ssl, host, host.utf8.count) }
        if status == noErr, caFile != nil { status = SSLSetSessionOption(ssl, .breakOnServerAuth, true) }
        guard status == noErr else { throw failure("couldn't set up TLS", status) }
        let anchors = try caFile.map(Self.certificates)
        repeat {
            status = SSLHandshake(ssl)
            if status == errSSLPeerAuthCompleted {
                guard let anchors, try Self.isTrusted(ssl, host, anchors) else { throw LynFrameworkError("\(name): the certificate of \(host) isn't signed by the CA file, or is for another name") }
                status = SSLHandshake(ssl)
            }
        } while status == errSSLWouldBlock
        guard status == noErr else { throw failure("TLS failed", status) }
        tls = ssl
    }

    private func failure(_ what: String, _ status: OSStatus) -> LynFrameworkError {
        let why = SecCopyErrorMessageString(status, nil) as String? ?? "error"
        return LynFrameworkError("\(name): \(what) with \(host): \(why) (\(status))")
    }

    private static func isTrusted(_ ssl: SSLContext, _ host: String, _ anchors: [SecCertificate]) throws -> Bool {
        var trust: SecTrust?
        guard SSLCopyPeerTrust(ssl, &trust) == noErr, let trust,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == noErr,
              SecTrustSetAnchorCertificates(trust, anchors as CFArray) == noErr,
              SecTrustSetAnchorCertificatesOnly(trust, true) == noErr else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    private static func certificates(_ path: String) throws -> [SecCertificate] {
        let text: String
        do { text = try String(contentsOfFile: path, encoding: .utf8) } catch { throw LynFrameworkError("Can't read the CA file \(path)") }
        let found = text.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { part -> SecCertificate? in
            guard let body = part.components(separatedBy: "-----END CERTIFICATE-----").first,
                  let der = Data(base64Encoded: body, options: .ignoreUnknownCharacters) else { return nil }
            return SecCertificateCreateWithData(nil, der as CFData)
        }
        if found.isEmpty { throw LynFrameworkError("There is no certificate in the CA file \(path)") }
        return found
    }

    // Secure Transport reads and writes the socket through these. All it asked for, or an error.
    private static let read: SSLReadFunc = { connection, data, length in
        let fd = Int32(Int(bitPattern: connection) - 1), wanted = length.pointee
        var got = 0
        while got < wanted {
            let n = recv(fd, data.advanced(by: got), wanted - got, 0)
            if n > 0 { got += n; continue }
            if n < 0, errno == EINTR { continue }
            length.pointee = got
            return n == 0 ? errSSLClosedGraceful : errSSLClosedAbort
        }
        return noErr
    }
    private static let write: SSLWriteFunc = { connection, data, length in
        let fd = Int32(Int(bitPattern: connection) - 1), wanted = length.pointee
        var sent = 0
        while sent < wanted {
            let n = send(fd, data.advanced(by: sent), wanted - sent, 0)
            if n > 0 { sent += n; continue }
            if n < 0, errno == EINTR { continue }
            length.pointee = sent
            return errSSLClosedAbort
        }
        return noErr
    }

    func write(_ data: Data) throws {
        guard let tls else { return try Sockets.write(fd, data) }
        try data.withUnsafeBytes { p in
            var sent = 0
            while sent < data.count {
                var n = 0
                let status = SSLWrite(tls, p.baseAddress!.advanced(by: sent), data.count - sent, &n)
                guard status == noErr, n > 0 else { throw LynFrameworkError("The connection was closed") }
                sent += n
            }
        }
    }

    /// More bytes into the buffer.
    private func fill() throws {
        var bytes = [UInt8](repeating: 0, count: 16_384)
        var n = 0
        if let tls {
            let status = SSLRead(tls, &bytes, bytes.count, &n)
            guard n > 0 else { throw status == noErr ? LynFrameworkError("\(name): \(host) closed the connection") : failure("reading failed", status) }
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
