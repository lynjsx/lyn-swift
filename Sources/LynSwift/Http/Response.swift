import Foundation

/// HTTP Cookie specification with secure defaults (H-11).
public struct Cookie: Sendable, Equatable {
    public let name: String
    public let value: String
    public let path: String
    public let domain: String?
    public let maxAge: Int?
    public let httpOnly: Bool
    public let secure: Bool
    public let sameSite: String

    public init(
        name: String,
        value: String,
        path: String = "/",
        domain: String? = nil,
        maxAge: Int? = nil,
        httpOnly: Bool = true,
        secure: Bool = false,
        sameSite: String = "Lax"
    ) {
        self.name = name
        self.value = value
        self.path = path
        self.domain = domain
        self.maxAge = maxAge
        self.httpOnly = httpOnly
        self.secure = secure
        self.sameSite = sameSite
    }

    public func headerValue() -> String {
        var parts = ["\(Response.sanitizeHeaderValue(name))=\(Response.sanitizeHeaderValue(value))"]
        parts.append("Path=\(Response.sanitizeHeaderValue(path))")
        if let d = domain, !d.isEmpty {
            parts.append("Domain=\(Response.sanitizeHeaderValue(d))")
        }
        if let age = maxAge {
            parts.append("Max-Age=\(age)")
        }
        if httpOnly { parts.append("HttpOnly") }
        if secure { parts.append("Secure") }
        if !sameSite.isEmpty {
            parts.append("SameSite=\(Response.sanitizeHeaderValue(sameSite))")
        }
        return parts.joined(separator: "; ")
    }
}

/// Hardened HTTP Response with CR/LF/NUL header-splitting protection (H-08) and `X-Powered-By` omission (H-04).
public struct Response: Sendable {
    public var status: Int
    public var headers: [(String, String)]
    public var body: Data
    /// What the server sends instead of `body`, on a thread of its own, for as long as this runs. `write` says whether
    /// the browser is still there. A test gets `body`.
    var stream: (@Sendable (_ write: (String) -> Bool) -> Void)?

    public init(status: Int = 200, headers: [(String, String)] = [], body: Data = Data()) {
        self.status = status
        self.headers = []
        self.body = body
        for (k, v) in headers {
            self.setHeader(k, v)
        }
    }

    public init(status: Int = 200, headers: [String: String], body: String = "") {
        self.status = status
        self.headers = []
        self.body = Data(body.utf8)
        for k in headers.keys.sorted() {
            if let v = headers[k] {
                self.setHeader(k, v)
            }
        }
    }

    /// Returns true if string contains CR (0x0D), LF (0x0A), or NUL (0x00) at the Unicode scalar level
    /// (crucial in Swift because `\r\n` is a single grapheme cluster!).
    public static func containsCrLfNul(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value == 0x0D || $0.value == 0x0A || $0.value == 0x00 }
    }

    /// Strips control characters (a tab stays) at the Unicode scalar level to prevent HTTP response splitting (H-08).
    public static func sanitizeHeaderValue(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.value == 0x09 || $0.value >= 0x20 && !(0x7F...0x9F).contains($0.value) }))
    }

    /// A header's value as it is written. The address in a Location has each byte that isn't printable ASCII percent-encoded:
    /// a character that were left out could turn a path of this site into another site's address.
    static func headerValue(_ name: String, _ value: String) -> String {
        guard name.lowercased() == "location" else { return sanitizeHeaderValue(value) }
        if value.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) { return value }
        return value.utf8.map { (0x21...0x7E).contains($0) ? String(UnicodeScalar($0)) : "%" + String(format: "%02X", $0) }.joined()
    }

    /// Validates header names strictly against RFC 9110 tchar tokens (H-08).
    public static func isValidHeaderName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        for b in name.utf8 {
            let ok = (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) ||
                b == 0x21 || b == 0x23 || b == 0x24 || b == 0x25 || b == 0x26 || b == 0x27 ||
                b == 0x2A || b == 0x2B || b == 0x2D || b == 0x2E || b == 0x5E || b == 0x5F ||
                b == 0x60 || b == 0x7C || b == 0x7E
            if !ok { return false }
        }
        return true
    }

    public static func hasControlChars(_ value: String) -> Bool {
        for scalar in value.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return true }
        }
        return false
    }

    public var bodyString: String {
        String(decoding: body, as: UTF8.self)
    }

    public func header(_ name: String) -> String? {
        let lower = name.lowercased()
        return headers.first { $0.0.lowercased() == lower }?.1
    }

    public func allHeaders(_ name: String) -> [String] {
        let lower = name.lowercased()
        return headers.filter { $0.0.lowercased() == lower }.map { $0.1 }
    }

    public func hasHeader(_ name: String) -> Bool {
        let lower = name.lowercased()
        return headers.contains { $0.0.lowercased() == lower }
    }

    public mutating func setHeader(_ name: String, _ value: String) {
        guard Self.isValidHeaderName(name) else { return }
        // H-04: never emit X-Powered-By
        if name.lowercased() == "x-powered-by" { return }
        let safeVal = Self.headerValue(name, value)
        let lower = name.lowercased()
        if lower == "set-cookie" {
            headers.append((name, safeVal))
            return
        }
        headers.removeAll { $0.0.lowercased() == lower }
        headers.append((name, safeVal))
    }

    public mutating func addHeader(_ name: String, _ value: String) {
        guard Self.isValidHeaderName(name) else { return }
        if name.lowercased() == "x-powered-by" { return }
        headers.append((name, Self.headerValue(name, value)))
    }

    public mutating func removeHeader(_ name: String) {
        let lower = name.lowercased()
        headers.removeAll { $0.0.lowercased() == lower }
    }

    public func withHeader(_ name: String, _ value: String) -> Response {
        var copy = self
        copy.setHeader(name, value)
        return copy
    }

    public func withCookie(_ cookie: Cookie) -> Response {
        var copy = self
        copy.addHeader("Set-Cookie", cookie.headerValue())
        return copy
    }

    /// Appends a token to the `Vary` header without clobbering existing tokens (e.g. `X-Lyn-Navigate`).
    public func addingVary(_ token: String) -> Response {
        var copy = self
        let existing = copy.header("Vary") ?? ""
        var parts = existing.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !parts.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) {
            parts.append(token)
        }
        copy.setHeader("Vary", parts.joined(separator: ", "))
        return copy
    }

    // MARK: - Factory Helpers

    public static func html(_ html: String, status: Int = 200, headers: [(String, String)] = []) -> Response {
        var res = Response(status: status, headers: headers, body: Data(html.utf8))
        res.setHeader("Content-Type", "text/html; charset=utf-8")
        return res
    }

    public static func text(_ text: String, status: Int = 200, headers: [(String, String)] = []) -> Response {
        var res = Response(status: status, headers: headers, body: Data(text.utf8))
        res.setHeader("Content-Type", "text/plain; charset=utf-8")
        return res
    }

    public static func json(_ value: LynValue, status: Int = 200, headers: [(String, String)] = []) -> Response {
        var res = Response(status: status, headers: headers, body: value.toJSONData())
        res.setHeader("Content-Type", "application/json; charset=utf-8")
        return res
    }

    public static func json(_ dict: [String: LynValue], status: Int = 200, headers: [(String, String)] = []) -> Response {
        json(.object(dict), status: status, headers: headers)
    }

    public static func noContent() -> Response {
        Response(status: 204)
    }

    /// Sends the visitor to another address of this site. An address of another site (also `//evil.example`, `/\evil.example`
    /// and one with a space in front, which browsers leave out) is an error, as in `Page.redirect`: the answer is a 500, and
    /// the log says why. `external: true` allows other sites: never with an address that a visitor sent. A control character
    /// is an error in every case.
    public static func redirect(_ location: String, status: Int = 302, external: Bool = false) -> Response {
        redirect(location, status: status, external: external, host: RequestScope.request?.host)
    }

    static func redirect(_ location: String, status: Int, external: Bool, host: String?) -> Response {
        do { try PageRedirectSignal(url: location, status: status, external: external).validateSameOrigin(currentHost: host) } catch {
            ErrorLog.report(error, at: "Response.redirect")
            return Response.text("Internal Server Error", status: 500, headers: [("Cache-Control", "no-store")])
        }
        var res = Response(status: status)
        res.setHeader("Location", location)
        return res
    }

    public static func sse(_ body: String) -> Response {
        var res = Response(status: 200, body: Data(body.utf8))
        res.setHeader("Content-Type", "text/event-stream; charset=utf-8")
        res.setHeader("Cache-Control", "no-cache, no-store")
        res.setHeader("X-Accel-Buffering", "no")
        return res
    }

    public static func statusPhrase(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 307: return "Temporary Redirect"
        case 308: return "Permanent Redirect"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 422: return "Unprocessable Entity"
        case 429: return "Too Many Requests"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        case 431: return "Request Header Fields Too Large"
        case 501: return "Not Implemented"
        case 508: return "Loop Detected"
        default: return "HTTP \(code)"
        }
    }
}
