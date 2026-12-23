import Foundation
#if canImport(FoundationNetworking)
// On Linux URLSession is a module of its own. An app gets it with `import LynSwift`, so the same code compiles on both
@_exported import FoundationNetworking
#endif

/// Middleware function signature: onion-style `(Request, next) throws -> Response`.
public protocol MiddlewareProtocol: Sendable {
    var middlewareName: String { get }
    func handle(_ request: Request, next: @escaping @Sendable (Request) throws -> Response) throws -> Response
}

public extension MiddlewareProtocol {
    var middlewareName: String { String(describing: type(of: self)) }
}

public struct ClosureMiddleware: MiddlewareProtocol {
    public let middlewareName: String
    private let fn: @Sendable (Request, @escaping @Sendable (Request) throws -> Response) throws -> Response

    public init(name: String = "ClosureMiddleware", _ fn: @escaping @Sendable (Request, @escaping @Sendable (Request) throws -> Response) throws -> Response) {
        self.middlewareName = name
        self.fn = fn
    }

    public func handle(_ request: Request, next: @escaping @Sendable (Request) throws -> Response) throws -> Response {
        try fn(request, next)
    }
}

/// Onion-style middleware pipeline runner (`Pipeline::run()`).
public enum Pipeline {
    public static func run(
        request: Request,
        middlewares: [any MiddlewareProtocol],
        destination: @escaping @Sendable (Request) throws -> Response
    ) throws -> Response {
        var chain = destination
        for mw in middlewares.reversed() {
            let next = chain
            chain = { req in try mw.handle(req, next: next) }
        }
        return try chain(request)
    }
}

/// Default security headers middleware (H-05): applied automatically to all `App` responses unless
/// overridden by an explicit `SecurityHeaders` middleware or disabled via `app.withoutSecurityHeaders()`.
public struct SecurityHeaders: MiddlewareProtocol, Sendable {
    public let overrides: [String: String]
    public let hstsMaxAge: Int?

    public static let defaultHeaders: [(String, String)] = [
        ("X-Content-Type-Options", "nosniff"),
        ("X-Frame-Options", "SAMEORIGIN"),
        ("Referrer-Policy", "strict-origin-when-cross-origin"),
        ("Cross-Origin-Opener-Policy", "same-origin"),
        ("Permissions-Policy", "camera=(), microphone=(), geolocation=()"),
        ("Content-Security-Policy", "base-uri 'self'; object-src 'none'; frame-ancestors 'self'")
    ]

    public init(_ overrides: [String: String] = [:], hstsMaxAge: Int? = 31_536_000) {
        self.overrides = overrides
        self.hstsMaxAge = hstsMaxAge
    }

    public func handle(_ request: Request, next: @escaping @Sendable (Request) throws -> Response) throws -> Response {
        let res = try next(request)
        return apply(to: res, request: request)
    }

    public func apply(to response: Response, request: Request) -> Response {
        var out = response
        var normalizedOverrides: [String: String] = [:]
        for (k, v) in overrides { normalizedOverrides[k.lowercased()] = v }

        for (name, defaultVal) in Self.defaultHeaders {
            let lower = name.lowercased()
            if let ov = normalizedOverrides[lower] {
                if !ov.isEmpty && !out.hasHeader(name) {
                    out.setHeader(name, ov)
                }
            } else if !out.hasHeader(name) {
                out.setHeader(name, defaultVal)
            }
        }
        // Apply any additional custom headers from overrides
        let knownDefaults = Set(Self.defaultHeaders.map { $0.0.lowercased() })
        for (k, v) in overrides where !knownDefaults.contains(k.lowercased()) && !v.isEmpty {
            if !out.hasHeader(k) { out.setHeader(k, v) }
        }
        // HSTS ONLY on HTTPS requests (H-05); an app's own value for it is among those above
        if request.isSecure(), let maxAge = hstsMaxAge, maxAge > 0, normalizedOverrides["strict-transport-security"] == nil, !out.hasHeader("Strict-Transport-Security") {
            out.setHeader("Strict-Transport-Security", "max-age=\(maxAge)")
        }
        return out
    }
}

/// Hardened CORS middleware: refuses wildcard `*` with `allowCredentials: true`, handles `OPTIONS` 204,
/// and preserves existing `Vary` tokens (such as `X-Lyn-Navigate`).
public struct Cors: MiddlewareProtocol, Sendable {
    public let allowedOrigins: [String]
    public let allowedMethods: [String]
    public let allowedHeaders: [String]
    public let allowCredentials: Bool
    public let maxAge: Int

    public init(
        allowedOrigins: [String] = ["*"],
        allowedMethods: [String] = ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
        allowedHeaders: [String] = ["Content-Type", "Authorization", "X-Lyn-Rpc", "X-CSRF-Token"],
        allowCredentials: Bool = false,
        maxAge: Int = 600
    ) throws {
        if allowCredentials && allowedOrigins.contains("*") {
            throw LynFrameworkError("CORS allowCredentials cannot be enabled with wildcard '*' origin")
        }
        self.allowedOrigins = allowedOrigins
        self.allowedMethods = allowedMethods
        self.allowedHeaders = allowedHeaders
        self.allowCredentials = allowCredentials
        self.maxAge = maxAge
    }

    public func handle(_ request: Request, next: @escaping @Sendable (Request) throws -> Response) throws -> Response {
        let isWildcard = allowedOrigins.contains("*")
        guard let origin = request.header("origin"), !origin.isEmpty else {
            let res = try next(request)
            return isWildcard ? res : res.addingVary("Origin") // (or a cache gives this answer, without the headers, to the sites allowed)
        }
        let matched = isWildcard || allowedOrigins.contains { $0.caseInsensitiveCompare(origin) == .orderedSame }

        if request.method == "OPTIONS" {
            var res = Response.noContent()
            if matched {
                res.setHeader("Access-Control-Allow-Origin", isWildcard && !allowCredentials ? "*" : origin)
                res.setHeader("Access-Control-Allow-Methods", allowedMethods.joined(separator: ", "))
                res.setHeader("Access-Control-Allow-Headers", allowedHeaders.joined(separator: ", "))
                res.setHeader("Access-Control-Max-Age", String(maxAge))
                if allowCredentials { res.setHeader("Access-Control-Allow-Credentials", "true") }
            }
            if !isWildcard || allowCredentials { res = res.addingVary("Origin") }
            return res
        }

        var res = try next(request)
        if matched {
            res.setHeader("Access-Control-Allow-Origin", isWildcard && !allowCredentials ? "*" : origin)
            if allowCredentials { res.setHeader("Access-Control-Allow-Credentials", "true") }
        }
        if !isWildcard || allowCredentials {
            res = res.addingVary("Origin")
        }
        return res
    }
}

/// Hardened Outbound HTTP client (H-31):
/// - NEVER follows redirects (prevents leaking Authorization/API keys to redirect targets)
/// - Enforces TLS verification & explicit timeouts
/// - Validates header names and values (H-08)
/// - Supports test mocking for deterministic unit tests (OAuth, S3, Mail API, Mercure, Mesh)
public enum Outbound {
    public struct HTTPResult: Sendable {
        public let status: Int
        public let headers: [String: String]
        public let body: Data
        public var bodyString: String { String(decoding: body, as: UTF8.self) }

        public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data()) {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

    /// `a=1&b=x%26y`: a form's fields as a request's body has them.
    public static func form(_ fields: [(String, String)]) -> Data {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
        return Data(fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&").utf8)
    }

    public typealias MockHandler = @Sendable (String, String, [String: String], Data?) throws -> HTTPResult

    private static let mockBox = Locked<MockHandler?>(nil)

    public static func mock(_ handler: MockHandler?) {
        mockBox.current = handler
    }

    /// Validates outgoing headers against CR/LF/NUL injection and RFC 9110 header name tokens (H-08).
    public static func validateHeaders(_ headers: [String: String]) throws {
        for (name, val) in headers {
            guard Response.isValidHeaderName(name) else {
                throw LynFrameworkError("Invalid outbound HTTP header name '\(name)'")
            }
            if Response.containsCrLfNul(val) {
                throw LynFrameworkError("Invalid outbound HTTP header value for '\(name)' (contains CR/LF/NUL)")
            }
        }
    }

    /// Performs an outbound HTTP request with redirects disabled (`willPerformHTTPRedirection` -> nil, H-31).
    public static func request(
        method: String,
        url urlString: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 10.0
    ) throws -> HTTPResult {
        try validateHeaders(headers)
        if Response.containsCrLfNul(urlString) {
            throw LynFrameworkError("Outbound URL contains forbidden control characters")
        }
        if let mockFn = mockBox.current {
            return try mockFn(method.uppercased(), urlString, headers, body)
        }
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            throw LynFrameworkError("Invalid outbound URL '\(urlString)'")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.httpMethod = method.uppercased()
        req.httpBody = body
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpShouldSetCookies = false
        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let sem = DispatchSemaphore(value: 0)
        let box = Locked<Result<HTTPResult, Error>?>(nil)
        let task = session.dataTask(with: req) { data, response, error in
            if let error {
                box.current = .failure(error)
            } else if let http = response as? HTTPURLResponse {
                var respHeaders: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    respHeaders[String(describing: k).lowercased()] = String(describing: v)
                }
                box.current = .success(HTTPResult(status: http.statusCode, headers: respHeaders, body: data ?? Data()))
            } else {
                box.current = .failure(LynFrameworkError("Outbound request received non-HTTP response"))
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 1.0) == .timedOut {
            task.cancel()
            throw LynFrameworkError("Outbound HTTP request timed out after \(timeout)s")
        }
        guard let result = box.current else {
            throw LynFrameworkError("Outbound HTTP request produced no result")
        }
        return try result.get()
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // H-31: Never follow redirects on outbound requests (prevents credential exfiltration).
        completionHandler(nil)
    }
}
