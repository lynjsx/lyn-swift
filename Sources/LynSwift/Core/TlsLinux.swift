#if !canImport(Darwin)
import Foundation
import Glibc
import CLynOpenSSL

/// TLS over a socket that is open, by the system's OpenSSL: TLS 1.2 or 1.3.
///
/// OpenSSL only sees memory here. What it wants to send and to receive goes through `Sockets`, so a server that is gone
/// is an error and never a SIGPIPE, which would end the program.
final class TlsStream {
    private let ssl: OpaquePointer
    private let fd: Int32
    private let host: String
    private let name: String
    private let incoming: OpaquePointer
    private let outgoing: OpaquePointer

    /// The handshake. Throws when the certificate isn't one for this host that can be trusted.
    init(_ fd: Int32, host: String, caFile: String?, name: String) throws {
        self.fd = fd
        self.host = host
        self.name = name
        ERR_clear_error()
        if let caFile { try Self.checkCertificates(caFile) }
        guard let context = SSL_CTX_new(TLS_client_method()) else { throw LynFrameworkError("\(name): no TLS here: \(Self.reason())") }
        defer { SSL_CTX_free(context) } // (the connection keeps it)
        SSL_CTX_set_verify(context, SSL_VERIFY_PEER, nil)
        let trusts = caFile.map { SSL_CTX_load_verify_locations(context, $0, nil) } ?? SSL_CTX_set_default_verify_paths(context)
        guard lyn_tls_at_least_1_2(context) == 1, trusts == 1, let ssl = SSL_new(context) else {
            throw LynFrameworkError("\(name): couldn't set up TLS with \(host): \(Self.reason())")
        }
        guard let incoming = BIO_new(BIO_s_mem()), let outgoing = BIO_new(BIO_s_mem()) else {
            SSL_free(ssl)
            throw LynFrameworkError("\(name): no memory for TLS")
        }
        SSL_set_bio(ssl, incoming, outgoing) // (which belong to it from here on)
        (self.ssl, self.incoming, self.outgoing) = (ssl, incoming, outgoing)

        // The certificate has to be for the host: by its names only, not by its subject, and `*` is a whole label
        let rules = SSL_get0_param(ssl)
        X509_VERIFY_PARAM_set_hostflags(rules, UInt32(X509_CHECK_FLAG_NEVER_CHECK_SUBJECT | X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS))
        // Every certificate in the CA file is trusted, also one that another CA signed
        var ready = caFile == nil || X509_VERIFY_PARAM_set_flags(rules, UInt(X509_V_FLAG_PARTIAL_CHAIN)) == 1
        var ip4 = in_addr(), ip6 = in6_addr()
        if inet_pton(AF_INET, host, &ip4) == 1 || inet_pton(AF_INET6, host, &ip6) == 1 {
            ready = ready && X509_VERIFY_PARAM_set1_ip_asc(rules, host) == 1
        } else {
            ready = ready && !host.isEmpty && X509_VERIFY_PARAM_set1_host(rules, host, host.utf8.count) == 1 && lyn_tls_server_name(ssl, host) == 1
        }
        guard ready else { throw LynFrameworkError("\(name): couldn't set up TLS with \(host): \(Self.reason())") } // (deinit frees it)

        SSL_set_connect_state(ssl)
        while true {
            ERR_clear_error()
            let result = SSL_do_handshake(ssl)
            let error = SSL_get_error(ssl, result)
            let verified = SSL_get_verify_result(ssl)
            let why = Self.reason()
            if result != 1, verified != Int(X509_V_OK) {
                try? flush() // (tells the server why)
                if caFile != nil { throw LynFrameworkError("\(name): the certificate of \(host) isn't signed by the CA file, or is for another name") }
                throw LynFrameworkError("\(name): TLS failed with \(host): \(String(cString: X509_verify_cert_error_string(verified)))")
            }
            try flush()
            if result == 1 { break }
            guard error == SSL_ERROR_WANT_READ else { throw LynFrameworkError("\(name): TLS failed with \(host): \(why)") }
            try receive()
        }
        guard SSL_get_verify_result(ssl) == Int(X509_V_OK) else { throw LynFrameworkError("\(name): the certificate of \(host) can't be trusted") }
    }

    deinit { SSL_free(ssl) }

    func close() {
        ERR_clear_error()
        if SSL_shutdown(ssl) >= 0 { try? flush() }
        ERR_clear_error()
    }

    func write(_ data: Data) throws {
        var sent = 0
        while sent < data.count {
            var n = 0
            ERR_clear_error()
            let result = data.withUnsafeBytes { SSL_write_ex(ssl, $0.baseAddress!.advanced(by: sent), data.count - sent, &n) }
            let error = SSL_get_error(ssl, result)
            try flush()
            if result == 1 { sent += n; continue }
            guard error == SSL_ERROR_WANT_READ else { throw LynFrameworkError("The connection was closed") }
            try receive()
        }
    }

    /// Some bytes, at least one.
    func read(_ bytes: inout [UInt8]) throws -> Int {
        while true {
            var n = 0
            ERR_clear_error()
            let result = SSL_read_ex(ssl, &bytes, bytes.count, &n)
            let error = SSL_get_error(ssl, result)
            let why = Self.reason()
            try flush()
            if result == 1, n > 0 { return n }
            switch error {
            case SSL_ERROR_WANT_READ: try receive()
            case SSL_ERROR_ZERO_RETURN: throw LynFrameworkError("\(name): \(host) closed the connection")
            default: throw LynFrameworkError("\(name): reading failed with \(host): \(why)")
            }
        }
    }

    /// Sends what OpenSSL has for the server.
    private func flush() throws {
        while BIO_ctrl_pending(outgoing) > 0 {
            var bytes = [UInt8](repeating: 0, count: 16_384)
            let n = BIO_read(outgoing, &bytes, Int32(bytes.count))
            guard n > 0 else { throw LynFrameworkError("\(name): TLS failed with \(host)") }
            try Sockets.write(fd, Data(bytes[0..<Int(n)]))
        }
    }

    /// Waits for something from the server, and gives it to OpenSSL.
    private func receive() throws {
        var bytes = [UInt8](repeating: 0, count: 16_384)
        var n = 0
        repeat { n = recv(fd, &bytes, bytes.count, 0) } while n < 0 && errno == EINTR
        guard n > 0 else { throw LynFrameworkError("\(name): \(host) \(n == 0 ? "closed the connection" : "didn't answer in time")") }
        guard BIO_write(incoming, bytes, Int32(n)) == Int32(n) else { throw LynFrameworkError("\(name): TLS failed with \(host)") }
    }

    private static func checkCertificates(_ path: String) throws {
        let text: String
        do { text = try String(contentsOfFile: path, encoding: .utf8) } catch { throw LynFrameworkError("Can't read the CA file \(path)") }
        if !text.contains("-----BEGIN CERTIFICATE-----") { throw LynFrameworkError("There is no certificate in the CA file \(path)") }
    }

    /// What went wrong, in OpenSSL's words.
    private static func reason() -> String {
        let code = ERR_peek_last_error()
        return code == 0 ? "the connection was closed" : ERR_reason_error_string(code).map { String(cString: $0) } ?? "error \(code)"
    }
}
#endif
