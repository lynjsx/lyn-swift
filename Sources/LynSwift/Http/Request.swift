import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Hardened HTTP Request with safe URI parsing (H-09), CSRF cross-site checks (H-07),
/// trusted-proxy client IP extraction (H-12), and bounded multipart parsing (H-06).
public struct Request: Sendable {
    public static let maxMultipartParts = 1000
    public static let defaultMaxBodyBytes = 1_048_576          // 1 MiB
    public static let defaultMaxJsonBytes = 1_048_576          // 1 MiB
    public static let defaultMaxUploadBytes = 52_428_800       // 50 MiB

    public let method: String
    public let rawTarget: String
    public let path: String
    public let queryString: String
    public let query: [String: String]
    public let headers: [String: String]      // lowercased header names
    /// The headers as they were sent: every one, also those that came more than once
    public let sentHeaders: [(name: String, value: String)]
    public let cookies: [String: String]
    public let body: Data
    public let remoteAddr: String
    public let scheme: String
    public let files: [String: UploadedFile]
    public let formFields: [String: String]
    public var routeParams: [String: String]

    private struct ProxyConfig {
        var trustedProxies: [String] = []
    }
    private static let proxyConfig = Locked(ProxyConfig())

    @TaskLocal public static var meshClientIp: String? = nil
    private static let meshClientBox = PerRequest<String?>(nil)

    public static func setMeshClient(_ ip: String?) {
        meshClientBox.current = ip
    }

    /// The name in a Host header, without its port or IPv6 brackets; nil when it isn't a name with maybe a port.
    public static func hostOnly(_ hostHeader: String) -> String? { LocalVisitor.hostName(hostHeader) }

    public static func trustProxies(_ proxies: [String]) {
        proxyConfig.withLock { $0.trustedProxies = proxies }
    }

    public static func resetTrustedProxies() {
        proxyConfig.withLock { $0.trustedProxies = [] }
    }

    public static func currentTrustedProxies() -> [String] {
        let configured = proxyConfig.withLock { $0.trustedProxies }
        if !configured.isEmpty { return configured }
        if let raw = Env.get("LYN_TRUSTED_PROXIES"), !raw.isEmpty {
            return raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }

    public init(
        method: String = "GET",
        uri: String = "/",
        headers: [String: String] = [:],
        body: Data = Data(),
        remoteAddr: String = "127.0.0.1",
        scheme: String = "http",
        files: [String: UploadedFile] = [:],
        formFields: [String: String] = [:],
        routeParams: [String: String] = [:],
        sentHeaders: [(name: String, value: String)]? = nil
    ) {
        self.method = method.uppercased()
        self.rawTarget = uri

        var normalizedHeaders: [String: String] = [:]
        for (k, v) in headers {
            normalizedHeaders[k.lowercased()] = v
        }
        self.headers = normalizedHeaders
        self.sentHeaders = sentHeaders ?? headers.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) }
        self.body = body
        self.remoteAddr = remoteAddr
        self.scheme = scheme.lowercased()
        self.routeParams = routeParams

        let (p, qs) = Self.splitTarget(uri)
        self.path = p
        self.queryString = qs
        self.query = Self.parseQueryString(qs)
        self.cookies = Self.parseCookies(normalizedHeaders["cookie"] ?? "")

        // Parse form/multipart body lazily/eagerly if provided and not pre-populated
        let ct = (normalizedHeaders["content-type"] ?? "").lowercased()
        if files.isEmpty && formFields.isEmpty && !body.isEmpty {
            if ct.contains("multipart/form-data"), let boundary = Self.extractBoundary(from: normalizedHeaders["content-type"] ?? "") {
                let parsed = Self.parseMultipart(body: body, boundary: boundary)
                self.files = parsed.files
                self.formFields = parsed.fields
            } else if ct.hasPrefix("application/x-www-form-urlencoded") {
                self.files = [:]
                self.formFields = Self.parseQueryString(String(decoding: body, as: UTF8.self))
            } else {
                self.files = [:]
                self.formFields = [:]
            }
        } else {
            self.files = files
            self.formFields = formFields
        }
    }

    /// Safe URI path extraction (H-09): only strips explicit `scheme://host` absolute-form targets;
    /// NEVER treats `//host/path` as a host via URL parsing.
    public static func pathOf(_ uri: String) -> String {
        splitTarget(uri).path
    }

    public static func splitTarget(_ uri: String) -> (path: String, query: String) {
        var target = uri
        // Strip explicit scheme://host only (RFC 9112 absolute-form)
        if let schemeRange = target.range(of: "://") {
            let schemePart = target[..<schemeRange.lowerBound]
            if !schemePart.isEmpty && schemePart.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) {
                let afterScheme = target[schemeRange.upperBound...]
                if let slashIdx = afterScheme.firstIndex(of: "/") {
                    target = String(afterScheme[slashIdx...])
                } else if let qIdx = afterScheme.firstIndex(of: "?") {
                    target = "/" + String(afterScheme[qIdx...])
                } else {
                    target = "/"
                }
            }
        }
        // Strip fragment
        if let hashIdx = target.firstIndex(of: "#") {
            target = String(target[..<hashIdx])
        }
        if let qIdx = target.firstIndex(of: "?") {
            let p = String(target[..<qIdx])
            let q = String(target[target.index(after: qIdx)...])
            return (p.isEmpty ? "/" : p, q)
        }
        return (target.isEmpty ? "/" : target, "")
    }

    public static func parseQueryString(_ qs: String) -> [String: String] {
        guard !qs.isEmpty else { return [:] }
        var out: [String: String] = [:]
        for pair in qs.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(parts[0]).replacingOccurrences(of: "+", with: " ", options: .literal)
            let rawVal = parts.count > 1 ? String(parts[1]).replacingOccurrences(of: "+", with: " ", options: .literal) : ""
            let k = rawKey.removingPercentEncoding ?? rawKey
            let v = rawVal.removingPercentEncoding ?? rawVal
            out[k] = v
        }
        return out
    }

    public static func parseCookies(_ header: String) -> [String: String] {
        guard !header.isEmpty else { return [:] }
        var out: [String: String] = [:]
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                out[name] = val.removingPercentEncoding ?? val
            }
        }
        return out
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public func cookie(_ name: String) -> String? {
        cookies[name]
    }

    public var host: String {
        header("host") ?? "localhost"
    }

    /// Whether it comes from a browser on this machine, at a name of this machine: what the tools of development trust.
    /// (Lyn Studio and the Admin Console also answer the developer at a name they allow: `LocalVisitor.isLocal`.)
    public var isLocal: Bool { LocalVisitor.isLocal(self) && LocalVisitor.asksForThisComputer(self) }

    public var contentType: String {
        header("content-type") ?? ""
    }

    public var baseContentType: String {
        contentType.split(separator: ";").first.map { String($0).trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }

    public var isJsonContentType: Bool {
        let base = baseContentType
        return base == "application/json" || base.hasSuffix("+json")
    }

    public var expectsJson: Bool {
        if isJsonContentType || header("x-lyn-rpc") == "1" { return true }
        let accept = (header("accept") ?? "").lowercased()
        if accept.contains("application/json") && !accept.contains("text/html") { return true }
        return path.hasPrefix("/api/") || path.hasPrefix("/_lyn/rpc")
    }

    public var bearerToken: String? {
        guard let auth = header("authorization") else { return nil }
        let trimmed = auth.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("bearer ") {
            let tok = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            return tok.isEmpty ? nil : tok
        }
        return nil
    }

    public var bodyString: String {
        String(decoding: body, as: UTF8.self)
    }

    /// Decodes JSON request body with strict depth limit 64 (H-06).
    public func json(maxDepth: Int = LynValue.maxJsonDepth) throws -> LynValue {
        try LynValue.parseJSON(body, maxDepth: maxDepth)
    }

    /// True when the browser indicates a cross-site or cross-origin request (H-07).
    public func isCrossSite() -> Bool {
        if let sfs = header("sec-fetch-site")?.trimmingCharacters(in: .whitespaces).lowercased(), !sfs.isEmpty {
            if sfs != "same-origin" && sfs != "none" {
                return true
            }
        }
        if let origin = header("origin")?.trimmingCharacters(in: .whitespaces), !origin.isEmpty {
            if origin.lowercased() == "null" { return true }
            guard let originHostPort = Self.normalizedOriginHostPort(origin),
                  let reqHostPort = Self.normalizedHostHeader(host, defaultPort: isSecure() ? 443 : 80)
            else {
                return true
            }
            if originHostPort != reqHostPort {
                return true
            }
        }
        return false
    }

    public static func normalizedOriginHostPort(_ origin: String) -> String? {
        guard let url = URL(string: origin),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty // (Linux keeps IPv6 brackets)
        else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(host):\(port)"
    }

    public static func normalizedHostHeader(_ hostHeader: String, defaultPort: Int) -> String? {
        guard let name = LocalVisitor.hostName(hostHeader) else { return nil }
        let text = hostHeader.trimmingCharacters(in: .whitespaces)
        let port = LocalVisitor.isAddress(text) ? nil : text.split(separator: ":").last.flatMap { Int($0) }
        return "\(name):\(port ?? defaultPort)"
    }

    /// Trusted client IP resolution (H-12):
    /// 1. Verified mesh client IP from signed ServiceAuth token
    /// 2. Raw peer socket IP unless peer matches `LYN_TRUSTED_PROXIES` / `Request.trustProxies(...)`
    /// 3. Walks `X-Forwarded-For` right-to-left stopping at first untrusted hop.
    public func clientIp() -> String {
        if let meshIp = Self.meshClientIp ?? Self.meshClientBox.current, !meshIp.isEmpty {
            return meshIp
        }
        let peer = Self.bareIp(remoteAddr) ?? remoteAddr
        let trusted = Self.currentTrustedProxies()
        guard !trusted.isEmpty, Self.ipMatchesAny(peer, rules: trusted) else {
            return peer
        }
        guard let xff = header("x-forwarded-for"), !xff.isEmpty else {
            return peer
        }
        let hops = xff.split(separator: ",").compactMap { Self.bareIp(String($0)) }
        guard !hops.isEmpty else { return peer }
        if trusted.contains("*") {
            return hops.last ?? peer
        }
        for hop in hops.reversed() {
            if !Self.ipMatchesAny(hop, rules: trusted) {
                return hop
            }
        }
        return hops.first ?? peer
    }

    /// True if direct HTTPS or behind a trusted proxy asserting `X-Forwarded-Proto: https` (H-12).
    public func isSecure() -> Bool {
        if scheme == "https" { return true }
        let peer = Self.bareIp(remoteAddr) ?? remoteAddr
        let trusted = Self.currentTrustedProxies()
        guard !trusted.isEmpty, Self.ipMatchesAny(peer, rules: trusted) else {
            return false
        }
        if let proto = header("x-forwarded-proto")?.split(separator: ",").first?.trimmingCharacters(in: .whitespaces).lowercased() {
            return proto == "https"
        }
        return false
    }

    /// Whether an address is this computer's: 127.0.0.0/8, `::1`, `::ffff:127.0.0.1` or `localhost`.
    public static func isLoopbackIp(_ ip: String) -> Bool { LocalVisitor.isLoopback(ip) }

    /// Strips whitespace, IPv6 brackets, and port suffix; validates IPv4/IPv6 syntax.
    public static func bareIp(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name = LocalVisitor.hostName(text), name == "localhost" || LocalVisitor.isAddress(name) else { return nil }
        return name
    }

    public static func ipMatchesAny(_ ip: String, rules: [String]) -> Bool {
        for rule in rules {
            if rule == "*" { return true }
            if rule.contains("/") {
                if ipInCidr(ip, cidr: rule) { return true }
            } else if bareIp(rule)?.lowercased() == bareIp(ip)?.lowercased() {
                return true
            }
        }
        return false
    }

    private static func ipInCidr(_ ip: String, cidr: String) -> Bool {
        let parts = cidr.split(separator: "/")
        guard parts.count == 2, let prefixLen = Int(parts[1]) else { return false }
        let net = String(parts[0])
        var ip4 = in_addr(), net4 = in_addr()
        if inet_pton(AF_INET, ip, &ip4) == 1 && inet_pton(AF_INET, net, &net4) == 1 {
            guard prefixLen >= 0 && prefixLen <= 32 else { return false }
            let mask: UInt32 = prefixLen == 0 ? 0 : (~UInt32(0) << UInt32(32 - prefixLen))
            return (UInt32(bigEndian: ip4.s_addr) & mask) == (UInt32(bigEndian: net4.s_addr) & mask)
        }
        var ip6 = in6_addr(), net6 = in6_addr()
        if inet_pton(AF_INET6, ip, &ip6) == 1 && inet_pton(AF_INET6, net, &net6) == 1 {
            guard prefixLen >= 0 && prefixLen <= 128 else { return false }
            let ipBytes = withUnsafeBytes(of: &ip6) { Array($0) }
            let netBytes = withUnsafeBytes(of: &net6) { Array($0) }
            let fullBytes = prefixLen / 8
            let remBits = prefixLen % 8
            for i in 0..<fullBytes where ipBytes[i] != netBytes[i] { return false }
            if remBits > 0 {
                let mask = UInt8(0xFF) << UInt8(8 - remBits)
                if (ipBytes[fullBytes] & mask) != (netBytes[fullBytes] & mask) { return false }
            }
            return true
        }
        return false
    }

    // MARK: - Bounded Multipart Parser (H-06: MAX_MULTIPART_PARTS = 1000)

    public static func extractBoundary(from contentType: String) -> String? {
        for part in contentType.split(separator: ";").dropFirst() {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var b = String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                if b.hasPrefix("\"") && b.hasSuffix("\"") && b.count >= 2 {
                    b = String(b.dropFirst().dropLast())
                }
                return b.isEmpty ? nil : b
            }
        }
        return nil
    }

    public static func parseMultipart(body: Data, boundary: String) -> (fields: [String: String], files: [String: UploadedFile], ignoredCount: Int) {
        let delim = Data("--\(boundary)".utf8)
        let crlf2 = Data("\r\n\r\n".utf8)
        let lf2 = Data("\n\n".utf8)
        var fields: [String: String] = [:]
        var files: [String: UploadedFile] = [:]
        var partCount = 0
        var ignored = 0

        var searchStart = body.startIndex
        var offsets: [Data.Index] = []
        while searchStart < body.endIndex, let range = body.range(of: delim, in: searchStart..<body.endIndex) {
            offsets.append(range.lowerBound)
            searchStart = range.upperBound
            if offsets.count > maxMultipartParts + 2 {
                ignored += 1
                if offsets.count > maxMultipartParts + 50 { break }
            }
        }

        guard offsets.count >= 2 else { return (fields, files, ignored) }

        for idx in 0..<(offsets.count - 1) {
            if partCount >= maxMultipartParts {
                ignored += 1
                continue
            }
            var partStart = offsets[idx] + delim.count
            // Closing boundary `--boundary--`
            if partStart + 2 <= body.endIndex && body[partStart] == 0x2D && body[partStart + 1] == 0x2D {
                break
            }
            if partStart + 2 <= body.endIndex && body[partStart] == 0x0D && body[partStart + 1] == 0x0A {
                partStart += 2
            } else if partStart < body.endIndex && body[partStart] == 0x0A {
                partStart += 1
            }
            var partEnd = offsets[idx + 1]
            if partEnd >= partStart + 2 && body[partEnd - 2] == 0x0D && body[partEnd - 1] == 0x0A {
                partEnd -= 2
            } else if partEnd >= partStart + 1 && body[partEnd - 1] == 0x0A {
                partEnd -= 1
            }
            guard partStart <= partEnd else { continue }
            let partData = body[partStart..<partEnd]

            let headerSep: Range<Data.Index>?
            if let r = partData.range(of: crlf2) {
                headerSep = r
            } else {
                headerSep = partData.range(of: lf2)
            }
            guard let sep = headerSep else { continue }
            partCount += 1

            let rawHeaders = String(decoding: partData[partData.startIndex..<sep.lowerBound], as: UTF8.self)
            let payload = Data(partData[sep.upperBound..<partData.endIndex])

            var disp = ""
            var partMime = "application/octet-stream"
            for line in rawHeaders.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
                if let colon = line.firstIndex(of: ":") {
                    let hk = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let hv = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if hk == "content-disposition" { disp = hv }
                    if hk == "content-type" { partMime = hv }
                }
            }

            guard let name = extractHeaderParam("name", from: disp) else { continue }
            if let filename = extractHeaderParam("filename", from: disp) {
                files[name] = UploadedFile(fieldName: name, originalName: filename, clientMime: partMime, data: payload)
            } else {
                fields[name] = String(decoding: payload, as: UTF8.self)
            }
        }
        return (fields, files, ignored)
    }

    private static func extractHeaderParam(_ param: String, from header: String) -> String? {
        let needle = "\(param)=\""
        guard let r = header.range(of: needle, options: .caseInsensitive) else { return nil }
        let rest = header[r.upperBound...]
        guard let endQuote = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<endQuote])
    }
}
