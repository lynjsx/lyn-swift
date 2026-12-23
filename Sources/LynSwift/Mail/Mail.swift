import Foundation

public struct MailAddress: Sendable, Equatable {
    public let email: String
    public let name: String?

    public init(_ email: String, name: String? = nil) throws {
        // H-28: nothing that could be more than one address, or a command for the mail server
        let email = email.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        if email.isEmpty || Response.hasControlChars(email) || email.unicodeScalars.contains(where: { "\"<>,; ".unicodeScalars.contains($0) }) {
            throw LynFrameworkError("Invalid email address '\(email)'")
        }
        if let n = name, Response.containsCrLfNul(n) {
            throw LynFrameworkError("Invalid email display name (contains CR/LF/NUL)")
        }
        self.email = email
        self.name = name?.trimmingCharacters(in: .whitespaces)
    }

    /// The addresses of a header: `Ann <ann@x.example>, "Bo \"B\", junior" <bo@x.example>, c@x.example`.
    static func list(_ text: String) throws -> [MailAddress] {
        var out: [MailAddress] = [], name = "", email: String?, inQuotes = false, inAngles = false, escaped = false
        func end() throws {
            let plain = name.trimmingCharacters(in: .whitespaces)
            if let e = email { out.append(try MailAddress(e, name: plain.isEmpty ? nil : plain)) } else if !plain.isEmpty { out.append(try MailAddress(plain)) }
            (name, email) = ("", nil)
        }
        for u in text.unicodeScalars { // (not its characters: a comma with a combining mark behind it ends an address too)
            let c = String(u)
            if escaped { name += c; escaped = false; continue }
            switch c {
            case "\\" where inQuotes: escaped = true
            case "\"" where !inAngles: inQuotes.toggle()
            case "<" where !inQuotes: (email, inAngles) = ("", true)
            case ">" where inAngles: inAngles = false
            case "," where !inQuotes && !inAngles: try end()
            default: if inAngles { email? += c } else { name += c }
            }
        }
        if inQuotes || inAngles { throw LynFrameworkError("Invalid email addresses '\(text)'") }
        try end()
        return out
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
            copy.textBody = Self.plainText(body)
        }
        return copy
    }

    /// HTML as text: without its tags, each block on a line of its own.
    static func plainText(_ html: String) -> String {
        var t = html
        for (pattern, with) in [
            ("(?is)<(style|script|head)\\b.*?</\\1>", ""), ("\\s+", " "), ("(?i)<br\\s*/?>|</(p|div|h[1-6]|li|tr|table|ul|ol|section|article|header|footer|blockquote)>", "\n"), ("(?i)</t[dh]>", " "), ("<[^>]+>", "")
        ] { t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b, options: .literal) }
        let lines = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// The mail with what `header(_:_:)` or `customHeaders` say of people and the subject in its own place: a Bcc given as a
    /// header is delivered like any other, and nobody else sees it.
    func addressed() throws -> MailMessage {
        guard customHeaders.contains(where: { Self.ownFields.contains($0.0.lowercased()) }) else { return self }
        var out = self
        out.customHeaders = []
        for (name, value) in customHeaders {
            switch name.lowercased() {
            case "to": out.to += try MailAddress.list(value)
            case "cc": out.cc += try MailAddress.list(value)
            case "bcc": out.bcc += try MailAddress.list(value)
            case "from": out.from = try MailAddress.list(value).first ?? out.from
            case "reply-to": out.replyTo = try MailAddress.list(value).first ?? out.replyTo
            case "subject": out = try out.subject(value)
            default: out.customHeaders.append((name, value))
            }
        }
        return out
    }
    private static let ownFields: Set<String> = ["to", "cc", "bcc", "from", "reply-to", "subject"]

    public func replyTo(_ email: String, name: String? = nil) throws -> MailMessage {
        var copy = self; copy.replyTo = try MailAddress(email, name: name); return copy
    }

    public func attach(_ attachment: MailAttachment) -> MailMessage {
        var copy = self; copy.attachments.append(attachment); return copy
    }

    public func buildMime(defaultFrom: MailAddress? = nil) throws -> String {
        try addressed().mime(defaultFrom)
    }
    private func mime(_ defaultFrom: MailAddress?) throws -> String {
        guard let sender = from ?? defaultFrom else {
            throw LynFrameworkError("MailMessage requires a 'from' address")
        }
        guard !to.isEmpty else {
            throw LynFrameworkError("MailMessage requires at least one 'to' recipient")
        }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let host = sender.email.parts(at: "@").last ?? "localhost"
        var lines: [String] = [
            "From: \(sender.formatted())",
            "To: \(to.map { $0.formatted() }.joined(separator: ", "))",
            "Subject: \(encodeHeaderSubject(subject))",
            "Date: \(date.string(from: Date()))",
            "MIME-Version: 1.0",
            "Message-ID: <\(LynCrypto.randomHex(12))@\(host)>"
        ]
        if !cc.isEmpty { lines.append("Cc: \(cc.map { $0.formatted() }.joined(separator: ", "))") }
        if let rt = replyTo { lines.append("Reply-To: \(rt.formatted())") }
        for (hk, hv) in customHeaders { lines.append("\(hk): \(hv)") }

        func part(_ type: String, _ data: Data, _ more: [String] = []) -> [String] {
            ["Content-Type: \(type)"] + more + ["Content-Transfer-Encoding: base64", "", data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])]
        }
        func several(_ kind: String, _ parts: [[String]]) -> [String] {
            let boundary = "lyn-\(LynCrypto.randomHex(12))"
            return ["Content-Type: multipart/\(kind); boundary=\"\(boundary)\"", ""] + parts.flatMap { ["--\(boundary)"] + $0 } + ["--\(boundary)--"]
        }
        // The same text twice: a mail program shows the last kind it knows
        var bodies: [[String]] = []
        if let text = textBody ?? (htmlBody == nil ? "" : nil) { bodies.append(part("text/plain; charset=UTF-8", Data(text.utf8))) }
        if let h = htmlBody { bodies.append(part("text/html; charset=UTF-8", Data(h.utf8))) }
        let body = bodies.count == 1 ? bodies[0] : several("alternative", bodies)
        lines += attachments.isEmpty ? body : several("mixed", [body] + attachments.map { a in
            let name = MailMessage.parameter("filename", a.filename)
            return part(a.mimeType, a.data, ["Content-Disposition: attachment; \(name)"])
        })
        // (what is above the first empty line; a header holds no line break)
        if Mailer.headers.current != nil {
            Mailer.headers.current = lines.prefix { !$0.isEmpty }.compactMap { l in l.range(of: ": ").map { (String(l[..<$0.lowerBound]), String(l[$0.upperBound...])) } }
        }
        return lines.joined(separator: "\r\n")
    }

    /// `filename="report.pdf"`, and for a name with other letters also the form that has them (RFC 2231).
    private static func parameter(_ name: String, _ value: String) -> String {
        let ascii = String(value.unicodeScalars.map { $0.value >= 0x20 && $0.value < 0x7F && $0 != "\"" && $0 != "\\" ? Character($0) : "_" })
        if ascii == value { return "\(name)=\"\(value)\"" }
        let letters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return "\(name)=\"\(ascii)\"; \(name)*=UTF-8''\(value.addingPercentEncoding(withAllowedCharacters: letters) ?? ascii)"
    }

    private func encodeHeaderSubject(_ s: String) -> String {
        if s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) { return s }
        return "=?UTF-8?B?\(Data(s.utf8).base64EncodedString())?="
    }
}

/// A mail as a job's payload, and back.
extension MailMessage {
    var job: [String: LynValue] {
        func address(_ a: MailAddress) -> LynValue { ["email": .string(a.email), "name": a.name.map { .string($0) } ?? .null] }
        var out: [String: LynValue] = ["to": .array(to.map(address)), "cc": .array(cc.map(address)), "bcc": .array(bcc.map(address)), "subject": .string(subject)]
        out["from"] = from.map(address)
        out["replyTo"] = replyTo.map(address)
        out["text"] = textBody.map { .string($0) }
        out["html"] = htmlBody.map { .string($0) }
        out["headers"] = .array(customHeaders.map { [.string($0.0), .string($0.1)] })
        out["attachments"] = .array(attachments.map { ["name": .string($0.filename), "type": .string($0.mimeType), "data": .string($0.data.base64EncodedString())] })
        return out
    }

    init(job: [String: LynValue]) throws {
        func address(_ v: LynValue?) throws -> MailAddress? { try v?["email"]?.stringValue.map { try MailAddress($0, name: v?["name"]?.stringValue) } }
        func list(_ key: String) throws -> [MailAddress] { try (job[key]?.arrayValue ?? []).compactMap(address) }
        self.init()
        (to, cc, bcc) = (try list("to"), try list("cc"), try list("bcc"))
        from = try address(job["from"])
        replyTo = try address(job["replyTo"])
        self = try subject(job["subject"]?.stringValue ?? "")
        textBody = job["text"]?.stringValue
        htmlBody = job["html"]?.stringValue
        for h in job["headers"]?.arrayValue ?? [] { self = try header(h[0]?.stringValue ?? "", h[1]?.stringValue ?? "") }
        attachments = (job["attachments"]?.arrayValue ?? []).map {
            MailAttachment(filename: $0["name"]?.stringValue ?? "", mimeType: $0["type"]?.stringValue ?? "", data: Data(base64Encoded: $0["data"]?.stringValue ?? "") ?? Data())
        }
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
    /// A file with more bytes becomes `<logPath>.1`, in place of the one that was there, and a new one begins.
    let limit: Int?

    public convenience init(logPath: String, summaryOnly: Bool = false) { self.init(logPath: logPath, summaryOnly: summaryOnly, limit: nil) }

    init(logPath: String, summaryOnly: Bool, limit: Int?) {
        self.logPath = logPath
        self.summaryOnly = summaryOnly
        self.limit = limit
    }

    public func send(_ message: MailMessage, defaultFrom: MailAddress?) throws {
        let mime = try message.buildMime(defaultFrom: defaultFrom)
        let entry: String
        if summaryOnly {
            entry = "[\(ISO8601DateFormatter().string(from: Date()))] MAIL to=\(message.to.map(\.email).joined(separator: ",")) subject=\(message.subject)\n"
        } else {
            entry = "=== \(ISO8601DateFormatter().string(from: Date())) ===\n\(mime)\n\n"
        }
        let dir = (logPath as NSString).deletingLastPathComponent
        if !dir.isEmpty { try FilePermissions.ensurePrivateDirectory(dir) }
        guard FilePermissions.isOurs(dir) else { throw LynFrameworkError("\(dir) belongs to another user: choose a file with Mailer.useLog(path:)") }
        var tries = 0
        while try !append(Data(entry.utf8), limit: tries < 100 ? limit : nil) { tries += 1 }
    }

    /// Adds a mail at the end, under a lock: other requests and processes write there too. False when a new file has to begin first.
    private func append(_ entry: Data, limit: Int?) throws -> Bool {
        func failed() -> LynFrameworkError { LynFrameworkError("The mail can't be written to \(logPath): \(String(cString: strerror(errno)))") }
        let fd = open(logPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failed() }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 { guard errno == EINTR else { throw failed() } }
        if let limit {
            var mine = stat(), there = stat()
            guard fstat(fd, &mine) == 0 else { throw failed() }
            if stat(logPath, &there) != 0 || there.st_ino != mine.st_ino { return false } // (somebody else has just begun one)
            if mine.st_size > limit {
                guard rename(logPath, logPath + ".1") == 0 else { throw failed() }
                return false
            }
        }
        fchmod(fd, 0o600)
        try entry.withUnsafeBytes { bytes in
            var at = 0
            while at < bytes.count {
                let n = write(fd, bytes.baseAddress! + at, bytes.count - at)
                if n > 0 { at += n } else if errno != EINTR { throw failed() }
            }
        }
        return true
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
    public let caFile: String?

    /// encryption: `.tls` starts plain and must become encrypted before anything is sent (port 587), `.ssl` is encrypted
    /// from the first byte (port 465), `.none` is for a relay on this machine. caFile: a PEM file with the CA that
    /// signed the server's certificate, when this computer doesn't trust it by itself.
    public init(host: String, port: UInt16 = 587, username: String? = nil, password: String? = nil, encryption: Encryption = .tls, caFile: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.encryption = encryption
        self.caFile = caFile
    }

    /// Normalizes CR, LF, CRLF to `\n`, dot-stuffs leading `.` lines to `..`, then joins with `\r\n` (H-28).
    public static func dataSection(_ rawMime: String) -> String {
        let normalized = rawMime
            .replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
        let stuffed = normalized.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let s = String(line)
            return s.utf8.first == UInt8(ascii: ".") ? "." + s : s
        }
        return stuffed.joined(separator: "\r\n") + "\r\n.\r\n"
    }

    public func send(_ message: MailMessage, defaultFrom: MailAddress?) throws {
        if username != nil && encryption == .none && !Request.isLoopbackIp(host) {
            throw LynFrameworkError("SMTP plaintext AUTH is refused for non-loopback host '\(host)' (H-28)")
        }
        let message = try message.addressed()
        let mime = try message.buildMime(defaultFrom: defaultFrom)
        let dataPayload = Self.dataSection(mime)
        guard let sender = message.from ?? defaultFrom else {
            throw LynFrameworkError("Missing sender address")
        }
        let server = try Connection(host, port, timeoutSeconds: 15, name: "SMTP")
        if encryption == .ssl { try server.startTls(caFile: caFile) }
        /// The server's answer, of one line or several (`250-...`, then `250 ...`): another code than expected is an error.
        @discardableResult
        func answer(_ code: String, to what: String) throws -> [String] {
            var lines: [String] = []
            while true {
                let line: String
                do { line = try server.line() } catch { throw LynFrameworkError("The mail server \(host) didn't answer \(what)") }
                lines.append(line)
                guard lines.count < 200 else { throw LynFrameworkError("The mail server \(host) sent too much to \(what)") }
                if line.dropFirst(3).first == "-" { continue }
                guard line.hasPrefix(code) else { throw LynFrameworkError("The mail server \(host) refused \(what): \(line)") }
                return lines
            }
        }
        @discardableResult
        func say(_ command: String, _ code: String, _ what: String) throws -> [String] {
            do { try server.write(Data(command.utf8)) } catch { throw LynFrameworkError("The mail server \(host) closed the connection at \(what)") }
            return try answer(code, to: what)
        }
        let hello = "EHLO \(sender.email.parts(at: "@").last ?? "localhost")\r\n"
        try answer("220", to: "the connection")
        let offers = try say(hello, "250", "EHLO")
        if encryption == .tls {
            // Never on without it: someone between could have taken the offer out of the answer
            guard offers.contains(where: { $0.dropFirst(4).trimmingCharacters(in: .whitespaces).uppercased() == "STARTTLS" }) else {
                throw LynFrameworkError("The mail server \(host) doesn't offer encryption (STARTTLS), so nothing was sent: use encryption: .ssl for a port that is encrypted from the start (465)")
            }
            try say("STARTTLS\r\n", "220", "STARTTLS")
            try server.startTls(caFile: caFile)
            try say(hello, "250", "EHLO")
        }
        if let username {
            try say("AUTH PLAIN \(Data("\u{0}\(username)\u{0}\(password ?? "")".utf8).base64EncodedString())\r\n", "235", "the sign-in")
        }
        try say("MAIL FROM:<\(sender.email)>\r\n", "250", "the sender \(sender.email)")
        for r in message.to + message.cc + message.bcc { try say("RCPT TO:<\(r.email)>\r\n", "25", "the address \(r.email)") }
        try say("DATA\r\n", "354", "the mail")
        try say(dataPayload, "250", "the mail")
        try? server.write(Data("QUIT\r\n".utf8))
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
        let message = try message.addressed()
        guard let sender = message.from ?? defaultFrom else { throw LynFrameworkError("Missing 'from' address") }
        let json = ["Content-Type": "application/json", "Accept": "application/json"]
        func list(_ a: [MailAddress]) -> LynValue { .array(a.map { .string($0.formatted()) }) }
        func text(_ a: [MailAddress]) -> String { a.map { $0.formatted() }.joined(separator: ", ") }
        var body = OrderedMap()
        switch provider {
        case .resend:
            body["from"] = .string(sender.formatted())
            body["to"] = list(message.to)
            if !message.cc.isEmpty { body["cc"] = list(message.cc) }
            if !message.bcc.isEmpty { body["bcc"] = list(message.bcc) }
            if let r = message.replyTo { body["reply_to"] = .string(r.formatted()) }
            body["subject"] = .string(message.subject)
            if let h = message.htmlBody { body["html"] = .string(h) }
            if let t = message.textBody { body["text"] = .string(t) }
            if !message.customHeaders.isEmpty { body["headers"] = .object(OrderedMap(message.customHeaders.map { ($0.0, .string($0.1)) })) }
            if !message.attachments.isEmpty {
                body["attachments"] = .array(message.attachments.map { ["filename": .string($0.filename), "content": .string($0.data.base64EncodedString()), "content_type": .string($0.mimeType)] })
            }
            try post("https://api.resend.com/emails", json.merging(["Authorization": "Bearer \(apiKey)"]) { $1 }, LynValue.object(body).toJSONData())
        case .postmark:
            body["From"] = .string(sender.formatted())
            body["To"] = .string(text(message.to))
            if !message.cc.isEmpty { body["Cc"] = .string(text(message.cc)) }
            if !message.bcc.isEmpty { body["Bcc"] = .string(text(message.bcc)) }
            if let r = message.replyTo { body["ReplyTo"] = .string(r.formatted()) }
            body["Subject"] = .string(message.subject)
            if let h = message.htmlBody { body["HtmlBody"] = .string(h) }
            if let t = message.textBody { body["TextBody"] = .string(t) }
            if !message.customHeaders.isEmpty { body["Headers"] = .array(message.customHeaders.map { ["Name": .string($0.0), "Value": .string($0.1)] }) }
            if !message.attachments.isEmpty {
                body["Attachments"] = .array(message.attachments.map { ["Name": .string($0.filename), "Content": .string($0.data.base64EncodedString()), "ContentType": .string($0.mimeType)] })
            }
            try post("https://api.postmarkapp.com/email", json.merging(["X-Postmark-Server-Token": apiKey]) { $1 }, LynValue.object(body).toJSONData())
        case .mailgun:
            guard let dom = domain, !dom.isEmpty else { throw LynFrameworkError("Mailgun requires domain") }
            var fields = [("from", sender.formatted()), ("to", text(message.to)), ("subject", message.subject)]
            if !message.cc.isEmpty { fields.append(("cc", text(message.cc))) }
            if !message.bcc.isEmpty { fields.append(("bcc", text(message.bcc))) }
            if let r = message.replyTo { fields.append(("h:Reply-To", r.formatted())) }
            if let t = message.textBody { fields.append(("text", t)) }
            if let h = message.htmlBody { fields.append(("html", h)) }
            fields += message.customHeaders.map { ("h:\($0.0)", $0.1) }
            // A form with files, also without any
            let boundary = "lyn-\(LynCrypto.randomHex(16))"
            var form = Data()
            for (name, value) in fields { form.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)) }
            for a in message.attachments {
                form.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"attachment\"; filename=\"\(a.filename.replacingOccurrences(of: "\"", with: "%22", options: .literal))\"\r\nContent-Type: \(a.mimeType)\r\n\r\n".utf8))
                form.append(a.data)
                form.append(Data("\r\n".utf8))
            }
            form.append(Data("--\(boundary)--\r\n".utf8))
            let auth = Data("api:\(apiKey)".utf8).base64EncodedString()
            try post("https://api.mailgun.net/v3/\(dom)/messages", ["Authorization": "Basic \(auth)", "Content-Type": "multipart/form-data; boundary=\(boundary)"], form)
        }
    }

    private func post(_ url: String, _ headers: [String: String], _ body: Data) throws {
        let res = try Outbound.request(method: "POST", url: url, headers: headers, body: body, timeout: 15)
        guard (200...299).contains(res.status) else { throw LynFrameworkError("\(provider.rawValue.capitalized) refused the mail (\(res.status)): \(res.bodyString.prefix(300))") }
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

    public static func useSmtp(host: String, port: UInt16 = 587, username: String? = nil, password: String? = nil, encryption: SmtpMailTransport.Encryption = .tls, caFile: String? = nil) {
        state.withLock { $0.transport = SmtpMailTransport(host: host, port: port, username: username, password: password, encryption: encryption, caFile: caFile) }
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

    /// The headers of the message that is built on this thread, for Lyn Studio; nil when nobody asks.
    static let headers = PerRequest<[(String, String)]?>(nil)

    public static func send(_ given: MailMessage) throws {
        var message = given
        let (transport, defFrom, fake) = state.withLock { ($0.transport, $0.defaultFrom, $0.fakeTransport) }
        // Studio shows it while you develop. (What a test sends isn't mail that anybody looks for.)
        guard let store = fake == nil || (transport as? ArrayMailTransport) !== fake ? ActivityStore.keeping() : nil else { return try hand(message.addressed(), to: transport, from: defFrom) }
        let outer = headers.current, at = ActivityStore.now()
        headers.current = []
        defer { headers.current = outer }
        let name = kind(of: transport)
        func keep(_ status: String, _ error: (any Error)?) {
            // Where no message was built here (an API builds it), they are those that the app set
            let built = headers.current ?? []
            store.add(message, from: message.from ?? defFrom, headers: built.isEmpty ? message.customHeaders : built, transport: name, status: status, error: error, at: at)
        }
        do {
            message = try given.addressed()
            try hand(message, to: transport, from: defFrom)
        } catch {
            keep("failed", error)
            throw error
        }
        keep(["log", "memory"].contains(name) ? "logged" : "sent", nil)
    }

    /// What Studio calls a way to send mail: never its host, user or key.
    private static func kind(of transport: (any MailTransportProtocol)?) -> String {
        switch transport {
        case nil, is LogMailTransport: return "log"
        case is ArrayMailTransport: return "memory"
        case is SmtpMailTransport: return "smtp"
        case let api as HttpApiMailTransport: return api.provider.rawValue
        case .some(let own): return "\(type(of: own))"
        }
    }

    /// How many bytes the file of a developer who chose none may have.
    static let logLimit = 5_000_000

    private static func hand(_ message: MailMessage, to transport: (any MailTransportProtocol)?, from defFrom: MailAddress?) throws {
        if let transport { return try transport.send(message, defaultFrom: defFrom) }
        // Fail closed in production when no mail transport is configured (H-02)
        if Env.isProduction() {
            throw LynFrameworkError("Mailer transport is not configured in production")
        }
        let logFile = FilePermissions.temporary("lyn-swift-mail") + "/mail.log"
        try LogMailTransport(logPath: logFile, summaryOnly: false, limit: logLimit).send(message, defaultFrom: defFrom)
    }

    /// Sends through a transport of your own.
    public static func use(_ transport: any MailTransportProtocol) {
        state.withLock { $0.transport = transport }
    }

    static let jobName = "_lyn_mail_send"
    /// The job that Mailer.queue makes: every worker knows it.
    static let job: Queue.JobHandler = { payload, _ in try Mailer.send(MailMessage(job: payload)) }

    /// Dispatches email delivery through the durable job queue (`_lyn_mail_send`). With attachments it has to fit a job's
    /// payload, 1 MB.
    @discardableResult
    public static func queue(_ message: MailMessage, queueName: String = "mail") throws -> Int64 {
        var message = message
        message.from = message.from ?? state.withLock { $0.defaultFrom }
        return try Queue.dispatch(jobName, payload: message.job, queue: queueName)
    }

    public static func sentMessages() -> [MailMessage] {
        state.withLock { $0.fakeTransport?.sent.current ?? [] }
    }
}
