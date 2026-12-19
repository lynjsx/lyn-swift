#if canImport(Darwin)
import Foundation
import Darwin
import Security

/// TLS over a socket that is open, by the system's Secure Transport: the one API of macOS that can encrypt a connection
/// that is open already. It speaks TLS 1.2.
final class TlsStream {
    private let ssl: SSLContext
    private let host: String
    private let name: String

    /// The handshake. Throws when the certificate isn't one for this host that can be trusted.
    init(_ fd: Int32, host: String, caFile: String?, name: String) throws {
        self.host = host
        self.name = name
        guard let ssl = SSLCreateContext(nil, .clientSide, .streamType) else { throw LynFrameworkError("\(name): no TLS here") }
        self.ssl = ssl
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
    }

    func close() { SSLClose(ssl) }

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
        try data.withUnsafeBytes { p in
            var sent = 0
            while sent < data.count {
                var n = 0
                let status = SSLWrite(ssl, p.baseAddress!.advanced(by: sent), data.count - sent, &n)
                guard status == noErr, n > 0 else { throw LynFrameworkError("The connection was closed") }
                sent += n
            }
        }
    }

    /// Some bytes, at least one.
    func read(_ bytes: inout [UInt8]) throws -> Int {
        var n = 0
        let status = SSLRead(ssl, &bytes, bytes.count, &n)
        guard n > 0 else { throw status == noErr ? LynFrameworkError("\(name): \(host) closed the connection") : failure("reading failed", status) }
        return n
    }
}
#endif
