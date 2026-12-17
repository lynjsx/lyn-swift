import Foundation
import Darwin

public struct MailAddress: Sendable, Equatable {
    public let email: String
    public let name: String?

    public init(_ email: String, name: String? = nil) throws {
        // H-28: reject CR/LF/NUL and quoted local parts (UnicodeScalar level for Swift CRLF grapheme!)
        if Response.containsCrLfNul(email) || email.contains("\"") {
            throw LynFrameworkError("Invalid email address '\(email)'")
        }
        if let n = name, Response.containsCrLfNul(n) {
            throw LynFrameworkError("Invalid email display name (contains CR/LF/NUL)")
        }
        self.email = email.trimmingCharacters(in: .whitespaces)
        self.name = name?.trimmingCharacters(in: .whitespaces)
    }

    public func formatted() -> String {
        guard let n = name, !n.isEmpty else { return email }
        let safeName: String
        if n.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
            let escaped = n.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            safeName = "\"\(escaped)\""
        } else {
            // RFC 2047 UTF-8 Base64 encoding
            safeName = "=?UTF-8?B?\(Data(n.utf8).base64EncodedString())?="
        }
        return "\(safeName) <\(email)>"
    }
}

public struct MailAttachment: Sendable, Equatable {
    public let filename: String
    public let mimeType: String
    public let data: Data

    public init(filename: String, mimeType: String = "application/octet-stream", data: Data) {
        self.filename = UploadedFile.safeName(filename)
        self.mimeType = Response.sanitizeHeaderValue(mimeType)
        self.data = data
    }
}

/// Fluent RFC 5322 + MIME message builder supporting `.lyns` component HTML emails (H-28).
public struct MailMessage: Sendable {
    public var from: MailAddress?
    public var to: [MailAddress] = []
    public var cc: [MailAddress] = []
    public var bcc: [MailAddress] = []
    public var replyTo: MailAddress?
    public var subject: String = ""
    public var textBody: String?
    public var htmlBody: String?
    public var attachments: [MailAttachment] = []
    public var customHeaders: [(String, String)] = []

    public init() {}

    public func from(_ email: String, name: String? = nil) throws -> MailMessage {
        var copy = self; copy.from = try MailAddress(email, name: name); return copy
    }

    public func to(_ email: String, name: String? = nil) throws -> MailMessage {
        var copy = self; copy.to.append(try MailAddress(email, name: name)); return copy
    }

    public func cc(_ email: String, name: String? = nil) throws -> MailMessage {
        var copy = self; copy.cc.append(try MailAddress(email, name: name)); return copy
    }

    public func bcc(_ email: String, name: String? = nil) throws -> MailMessage {
        var copy = self; copy.bcc.append(try MailAddress(email, name: name)); return copy
    }

    public func subject(_ s: String) throws -> MailMessage {
        if Response.containsCrLfNul(s) {
            throw LynFrameworkError("Email subject cannot contain CR, LF, or NUL")
        }
        var copy = self; copy.subject = s; return copy
    }

    public func text(_ body: String) -> MailMessage {
        var copy = self; copy.textBody = body; return copy
    }

    public func html(_ body: String) -> MailMessage {
        var copy = self
        copy.htmlBody = body
        if copy.textBody == nil {
            copy.textBody = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return copy
    }

    /// Renders a registered `.lyns` component into HTML email body with auto plain-text fallback.
    public func component(_ name: String, props: [String: LynValue] = [:]) throws -> MailMessage {
        let rendered = try ComponentRegistry.render(name, props: props)
        return html(rendered)
    }

    public func header(_ name: String, _ value: String) throws -> MailMessage {
        guard Response.isValidHeaderName(name), !Response.containsCrLfNul(value) else {
            throw LynFrameworkError("Invalid email header '\(name)'")
        }
        var copy = self; copy.customHeaders.append((name, value)); return copy
    }

    public func attach(_ attachment: MailAttachment) -> MailMessage {
        var copy = self; copy.attachments.append(attachment); return copy
    }

    public func buildMime(defaultFrom: MailAddress? = nil) throws -> String {
        guard let sender = from ?? defaultFrom else {
            throw LynFrameworkError("MailMessage requires a 'from' address")
        }
        guard !to.isEmpty else {
            throw LynFrameworkError("MailMessage requires at least one 'to' recipient")
        }
        var lines: [String] = [
            "From: \(sender.formatted())",
            "To: \(to.map { $0.formatted() }.joined(separator: ", "))",
            "Subject: \(encodeHeaderSubject(subject))",
            "MIME-Version: 1.0",
            "Message-ID: <\(LynCrypto.randomHex(12))@lyn-swift.local>"
        ]
        if !cc.isEmpty { lines.append("Cc: \(cc.map { $0.formatted() }.joined(separator: ", "))") }
        if let rt = replyTo { lines.append("Reply-To: \(rt.formatted())") }
        for (hk, hv) in customHeaders { lines.append("\(hk): \(hv)") }

        if htmlBody == nil && attachments.isEmpty {
            lines.append("Content-Type: text/plain; charset=UTF-8")
            lines.append("Content-Transfer-Encoding: base64")
            lines.append("")
            lines.append(Data((textBody ?? "").utf8).base64EncodedString(options: .lineLength76Characters))
        } else {
            let boundary = "lyn-\(LynCrypto.randomHex(12))"
            lines.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
            lines.append("")
            if let txt = textBody {
                lines.append("--\(boundary)")
                lines.append("Content-Type: text/plain; charset=UTF-8")
                lines.append("Content-Transfer-Encoding: base64")
                lines.append("")
                lines.append(Data(txt.utf8).base64EncodedString(options: .lineLength76Characters))
            }
            if let h = htmlBody {
                lines.append("--\(boundary)")
                lines.append("Content-Type: text/html; charset=UTF-8")
                lines.append("Content-Transfer-Encoding: base64")
                lines.append("")
                lines.append(Data(h.utf8).base64EncodedString(options: .lineLength76Characters))
            }
            for att in attachments {
                lines.append("--\(boundary)")
                lines.append("Content-Type: \(att.mimeType); name=\"\(att.filename)\"")
                lines.append("Content-Disposition: attachment; filename=\"\(att.filename)\"")
                lines.append("Content-Transfer-Encoding: base64")
                lines.append("")
                lines.append(att.data.base64EncodedString(options: .lineLength76Characters))
            }
            lines.append("--\(boundary)--")
        }
        return lines.joined(separator: "\r\n")
    }

    private func encodeHeaderSubject(_ s: String) -> String {
        if s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) { return s }
        return "=?UTF-8?B?\(Data(s.utf8).base64EncodedString())?="
    }
}

public protocol MailTransportProtocol: Sendable {
    func send(_ message: MailMessage, defaultFrom: MailAddress?) throws
}

public final class ArrayMailTransport: MailTransportProtocol, @unchecked Sendable {
    public let sent = Locked<[MailMessage]>([])
    public init() {}
    public func send(_ message: MailMessage, defaultFrom: MailAddress?) throws {
        _ = try message.buildMime(defaultFrom: defaultFrom)
        sent.withLock { $0.append(message) }
    }
}

/// File log transport using `0700` dir and `0600` log file (H-30).
public final class LogMailTransport: MailTransportProtocol, @unchecked Sendable {
    public let logPath: String
    public let summaryOnly: Bool
    private let lock = NSRecursiveLock()

    public init(logPath: String, summaryOnly: Bool = false) {
        self.logPath = logPath
        self.summaryOnly = summaryOnly
    }

    public func send(_ message: MailMessage, defaultFrom: MailAddress?) throws {
        let mime = try message.buildMime(defaultFrom: defaultFrom)
        let entry: String
        if summaryOnly {
            entry = "[\(ISO8601DateFormatter().string(from: Date()))] MAIL to=\(message.to.map(\.email).joined(separator: ",")) subject=\(message.subject)\n"
        } else {
            entry = "=== \(ISO8601DateFormatter().string(from: Date())) ===\n\(mime)\n\n"
        }
        lock.lock(); defer { lock.unlock() }
        let dir = (logPath as NSString).deletingLastPathComponent
        if !dir.isEmpty { try FilePermissions.ensurePrivateDirectory(dir) }
        var existing = (try? Data(contentsOf: URL(fileURLWithPath: logPath))) ?? Data()
        existing.append(Data(entry.utf8))
        try FilePermissions.writePrivateFile(existing, to: logPath)
    }
}

/// Hardened SMTP transport (H-28):
/// - Normalizes ALL `\r\n`, bare `\r`, and bare `\n` before dot-stuffing (prevents SMTP smuggling!)
/// - Refuses silent STARTTLS downgrade and refuses plaintext AUTH when `encryption != .none`
public final class SmtpMailTransport: MailTransportProtocol, @unchecked Sendable {
    public enum Encryption: String, Sendable { case tls, ssl, none }

    public let host: String
    public let port: UInt16
    public let username: String?
    public let password: String?
    public let encryption: Encryption

    public init(host: String, port: UInt16 = 587, username: String? = nil, password: String? = nil, encryption: Encryption = .tls) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.encryption = encryption
    }

    /// Normalizes CR, LF, CRLF to `\n`, dot-stuffs leading `.` lines to `..`, then joins with `\r\n` (H-28).
    public static func dataSection(_ rawMime: String) -> String {
        let normalized = rawMime
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let stuffed = normalized.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let s = String(line)
            return s.hasPrefix(".") ? "." + s : s
        }
        return stuffed.joined(separator: "\r\n") + "\r\n.\r\n"
    }

    public func send(_ message: MailMessage, defaultFrom: MailAddress?) throws {
        // Enforce H-28: refuse plaintext AUTH on non-loopback or when encryption == .tls/.ssl without TLS
        if encryption != .none {
            // Require explicit STARTTLS/TLS transport verification (never silently downgrade)
            throw LynFrameworkError("SMTP \(encryption.rawValue.uppercased()) requires verified TLS relay; use HttpApiMailTransport (Resend/Postmark/Mailgun) or local relay with encryption: .none")
        }
        if username != nil && !Request.isLoopbackIp(host) {
            throw LynFrameworkError("SMTP plaintext AUTH is refused for non-loopback host '\(host)' (H-28)")
        }
        let mime = try message.buildMime(defaultFrom: defaultFrom)
        let dataPayload = Self.dataSection(mime)
        guard let sender = message.from ?? defaultFrom else {
            throw LynFrameworkError("Missing sender address")
        }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LynFrameworkError("SMTP socket error") }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, host == "localhost" ? "127.0.0.1" : host, &addr.sin_addr)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { throw LynFrameworkError("SMTP connect failed to \(host):\(port)") }

        func sendCmd(_ cmd: String) {
            let d = Data(cmd.utf8)
            d.withUnsafeBytes { p in if let base = p.baseAddress { _ = Darwin.send(fd, base, d.count, 0) } }
        }
        func readLine() -> String {
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            return n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : ""
        }
        _ = readLine()
        sendCmd("EHLO lyn-swift.local\r\n"); _ = readLine()
        sendCmd("MAIL FROM:<\(sender.email)>\r\n"); _ = readLine()
        for r in message.to + message.cc + message.bcc {
            sendCmd("RCPT TO:<\(r.email)>\r\n"); _ = readLine()
        }
        sendCmd("DATA\r\n"); _ = readLine()
        sendCmd(dataPayload); _ = readLine()
        sendCmd("QUIT\r\n")
    }
}

/// HTTP API mail transport supporting Resend, Postmark, and Mailgun via hardened `Outbound` (H-31).
public final class HttpApiMailTransport: MailTransportProtocol, @unchecked Sendable {
    public enum Provider: String, Sendable { case resend, postmark, mailgun }

    public let provider: Provider
    public let apiKey: String
    public let domain: String?

    public init(provider: Provider, apiKey: String, domain: String? = nil) {
        self.provider = provider
        self.apiKey = apiKey
        self.domain = domain
    }

    public func send(_ message: MailMessage, defaultFrom: MailAddress?) throws {
        guard let sender = message.from ?? defaultFrom else { throw LynFrameworkError("Missing 'from' address") }
        switch provider {
        case .resend:
            let payload: [String: LynValue] = [
                "from": .string(sender.formatted()),
                "to": .array(message.to.map { .string($0.email) }),
                "subject": .string(message.subject),
                "html": message.htmlBody.map { .string($0) } ?? .null,
                "text": message.textBody.map { .string($0) } ?? .null
            ]
            let res = try Outbound.request(
                method: "POST",
                url: "https://api.resend.com/emails",
                headers: ["Authorization": "Bearer \(apiKey)", "Content-Type": "application/json"],
                body: LynValue.object(payload).toJSONData(),
                timeout: 15
            )
            guard (200...299).contains(res.status) else { throw LynFrameworkError("Resend API failed (\(res.status))") }
        case .postmark:
            let payload: [String: LynValue] = [
                "From": .string(sender.formatted()),
                "To": .string(message.to.map(\.email).joined(separator: ",")),
                "Subject": .string(message.subject),
                "HtmlBody": message.htmlBody.map { .string($0) } ?? .null,
                "TextBody": message.textBody.map { .string($0) } ?? .null
            ]
            let res = try Outbound.request(
                method: "POST",
                url: "https://api.postmarkapp.com/email",
                headers: ["X-Postmark-Server-Token": apiKey, "Content-Type": "application/json", "Accept": "application/json"],
                body: LynValue.object(payload).toJSONData(),
                timeout: 15
            )
            guard (200...299).contains(res.status) else { throw LynFrameworkError("Postmark API failed (\(res.status))") }
        case .mailgun:
            guard let dom = domain, !dom.isEmpty else { throw LynFrameworkError("Mailgun requires domain") }
            let auth = Data("api:\(apiKey)".utf8).base64EncodedString()
            let form = [
                "from=\(sender.formatted())",
                "to=\(message.to.map(\.email).joined(separator: ","))",
                "subject=\(message.subject)",
                "text=\(message.textBody ?? "")",
                "html=\(message.htmlBody ?? "")"
            ].joined(separator: "&")
            let res = try Outbound.request(
                method: "POST",
                url: "https://api.mailgun.net/v3/\(dom)/messages",
                headers: ["Authorization": "Basic \(auth)", "Content-Type": "application/x-www-form-urlencoded"],
                body: Data(form.utf8),
                timeout: 15
            )
            guard (200...299).contains(res.status) else { throw LynFrameworkError("Mailgun API failed (\(res.status))") }
        }
    }
}

/// Global Mailer facade (`Mailer.send`, `Mailer.queue`, `Mailer.fake`, `Mailer.useResend`/`usePostmark`/`useMailgun`/`useSmtp`/`useLog`).
public enum Mailer {
    private struct State {
        var transport: (any MailTransportProtocol)?
        var defaultFrom: MailAddress?
        var fakeTransport: ArrayMailTransport?
    }

    private static let state = Locked(State())

    public static func reset() {
        state.withLock { $0 = State() }
    }

    public static func defaultFrom(_ email: String, name: String? = nil) throws {
        let addr = try MailAddress(email, name: name)
        state.withLock { $0.defaultFrom = addr }
    }

    @discardableResult
    public static func fake() -> ArrayMailTransport {
        let arr = ArrayMailTransport()
        state.withLock { st in
            st.fakeTransport = arr
            st.transport = arr
        }
        return arr
    }

    public static func useLog(path: String, summaryOnly: Bool = false) {
        state.withLock { $0.transport = LogMailTransport(logPath: path, summaryOnly: summaryOnly) }
    }

    public static func useSmtp(host: String, port: UInt16 = 587, username: String? = nil, password: String? = nil, encryption: SmtpMailTransport.Encryption = .tls) {
        state.withLock { $0.transport = SmtpMailTransport(host: host, port: port, username: username, password: password, encryption: encryption) }
    }

    public static func useResend(apiKey: String) {
        state.withLock { $0.transport = HttpApiMailTransport(provider: .resend, apiKey: apiKey) }
    }

    public static func usePostmark(apiKey: String) {
        state.withLock { $0.transport = HttpApiMailTransport(provider: .postmark, apiKey: apiKey) }
    }

    public static func useMailgun(apiKey: String, domain: String) {
        state.withLock { $0.transport = HttpApiMailTransport(provider: .mailgun, apiKey: apiKey, domain: domain) }
    }

    public static func send(_ message: MailMessage) throws {
        let (transport, defFrom) = state.withLock { ($0.transport, $0.defaultFrom) }
        if let transport {
            try transport.send(message, defaultFrom: defFrom)
            return
        }
        // Fail closed in production when no mail transport is configured (H-02)
        if Env.isProduction() {
            throw LynFrameworkError("Mailer transport is not configured in production")
        }
        let logFile = (NSTemporaryDirectory() as NSString).appendingPathComponent("lyn-swift-mail/mail.log")
        try LogMailTransport(logPath: logFile, summaryOnly: false).send(message, defaultFrom: defFrom)
    }

    /// Dispatches email delivery through the durable job queue (`_lyn_mail_send`).
    @discardableResult
    public static func queue(_ message: MailMessage, queueName: String = "mail") throws -> Int64 {
        Queue.register("_lyn_mail_send") { payload, _ in
            var msg = MailMessage()
            if let f = payload["from"]?.stringValue { msg = try msg.from(f) }
            for r in payload["to"]?.arrayValue ?? [] {
                if let e = r.stringValue { msg = try msg.to(e) }
            }
            msg = try msg.subject(payload["subject"]?.stringValue ?? "")
            if let h = payload["html"]?.stringValue { msg = msg.html(h) }
            if let t = payload["text"]?.stringValue { msg = msg.text(t) }
            try Mailer.send(msg)
        }
        var payload: [String: LynValue] = [
            "to": .array(message.to.map { .string($0.email) }),
            "subject": .string(message.subject)
        ]
        if let f = message.from ?? state.withLock({ $0.defaultFrom }) { payload["from"] = .string(f.email) }
        if let h = message.htmlBody { payload["html"] = .string(h) }
        if let t = message.textBody { payload["text"] = .string(t) }
        return try Queue.dispatch("_lyn_mail_send", payload: payload, queue: queueName)
    }

    public static func sentMessages() -> [MailMessage] {
        state.withLock { $0.fakeTransport?.sent.current ?? [] }
    }
}
