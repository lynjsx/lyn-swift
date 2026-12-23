import Foundation

/// Pluggable storage disk interface matching `phpeir` `DiskInterface`.
public protocol DiskProtocol: Sendable {
    func put(_ path: String, data: Data) throws
    func get(_ path: String) throws -> Data?
    func exists(_ path: String) -> Bool
    func size(_ path: String) -> Int?
    func delete(_ path: String) throws
    func list(_ prefix: String) throws -> [String]
    func url(_ path: String) -> String
    func temporaryUrl(_ path: String, ttlSeconds: Int, method: String) throws -> String
}

/// Path- and symlink-hardened local filesystem disk (H-30):
/// - Rejects `..`, backslashes, NUL bytes, empty paths, and symlinks escaping `root` (verified via `realpath`)
/// - Creates directories `0700` and writes files atomically `0600`
/// - HMAC-SHA256 signed temporary URLs requiring >= 32-byte secret in production (H-03, H-17)
public final class LocalDisk: DiskProtocol, @unchecked Sendable {
    public let root: String
    public let baseUrl: String
    private let signingKeyOverride: String?
    private let lock = NSRecursiveLock()

    public init(root: String, baseUrl: String = "/storage", signingKey: String? = nil) throws {
        try FilePermissions.ensurePrivateDirectory(root)
        self.root = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
        self.baseUrl = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        self.signingKeyOverride = signingKey
    }

    /// Sanitizes and resolves a key strictly inside `root`, rejecting any symlink escape (H-30).
    public func resolve(_ rawKey: String) throws -> (cleanKey: String, fullPath: String) {
        let plain = Html.signs(rawKey)
        if plain.contains("\0") || plain.contains("\\") {
            throw LynFrameworkError("Invalid storage path '\(rawKey)'")
        }
        let segments = rawKey.parts(at: "/")
        guard !segments.isEmpty else {
            throw LynFrameworkError("Storage path cannot be empty")
        }
        for seg in plain.split(separator: "/") where seg == "." || seg == ".." {
            throw LynFrameworkError("Path traversal refused in storage key '\(rawKey)'")
        }
        let cleanKey = segments.joined(separator: "/")
        let target = root + "/" + cleanKey

        // Walk up to nearest existing ancestor and verify realpath containment (H-30 symlink check)
        var probe = target
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe) {
            let parent = FilePermissions.folder(of: probe)
            if parent == probe || parent.isEmpty { break }
            probe = parent
        }
        guard let there = Self.real(probe), let top = Self.real(root), (there + "/").startsExactly(with: top + "/") else {
            throw LynFrameworkError("Storage path '\(rawKey)' escapes root via symlink")
        }
        return (cleanKey, target)
    }

    private static func real(_ path: String) -> String? {
        guard let found = realpath(path, nil) else { return nil }
        defer { free(found) }
        return String(cString: found)
    }

    public func put(_ path: String, data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        let (_, full) = try resolve(path)
        try FilePermissions.writePrivateFile(data, to: full)
    }

    public func get(_ path: String) throws -> Data? {
        let (_, full) = try resolve(path)
        guard FileManager.default.fileExists(atPath: full) else { return nil }
        return try Data(contentsOf: URL(fileURLWithPath: full))
    }

    public func exists(_ path: String) -> Bool {
        guard let (_, full) = try? resolve(path) else { return false }
        return FileManager.default.fileExists(atPath: full)
    }

    public func size(_ path: String) -> Int? {
        guard let (_, full) = try? resolve(path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: full),
              let sz = attrs[.size] as? NSNumber
        else { return nil }
        return sz.intValue
    }

    public func delete(_ path: String) throws {
        lock.lock(); defer { lock.unlock() }
        let (_, full) = try resolve(path)
        if FileManager.default.fileExists(atPath: full) {
            try FileManager.default.removeItem(atPath: full)
        }
    }

    public func list(_ prefix: String = "") throws -> [String] {
        let searchRoot: String
        if prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty {
            searchRoot = root
        } else {
            searchRoot = try resolve(prefix).fullPath
        }
        guard let top = Self.real(root).map({ $0 + "/" }) else { return [] }
        var out: [String] = [], folders = [searchRoot], info = stat()
        // (not with an enumerator: on Linux it loses a combining mark at the beginning of a name)
        while let folder = folders.popLast() {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let full = folder + "/" + name
                if lstat(full, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { folders.append(full); continue }
                // (a link to a folder isn't followed, and one that leads out of the storage folder isn't there)
                guard stat(full, &info) == 0, info.st_mode & S_IFMT != S_IFDIR, let real = Self.real(full), real.startsExactly(with: top) else { continue }
                out.append(String(decoding: real.utf8.dropFirst(top.utf8.count), as: UTF8.self))
            }
        }
        return out.sorted()
    }

    public func url(_ path: String) -> String {
        guard let (clean, _) = try? resolve(path) else { return "" }
        let encoded = clean.parts(at: "/").map(percentEncode).joined(separator: "/")
        return "\(baseUrl)/\(encoded)"
    }

    private func signingKey() throws -> String {
        let raw = signingKeyOverride ?? Env.get("APP_KEY")
        return try Env.checkSecret(raw, what: "LocalDisk temporary URL signing key (APP_KEY)")
    }

    /// Generates an expiring HMAC-SHA256 signed URL (`METHOD:cleanPath:expires`, H-17/H-30).
    public func temporaryUrl(_ path: String, ttlSeconds: Int = 900, method: String = "GET") throws -> String {
        let (clean, _) = try resolve(path)
        let key = try signingKey()
        let verb = method.uppercased()
        let exp = Int64(Date().timeIntervalSince1970) + Int64(max(1, ttlSeconds))
        let sig = LynCrypto.hmacSHA256Hex("\(verb):\(clean):\(exp)", key: key)
        let encoded = clean.parts(at: "/").map(percentEncode).joined(separator: "/")
        return "\(baseUrl)/\(encoded)?expires=\(exp)&method=\(verb)&signature=\(sig)"
    }

    public func verifyTemporaryUrl(path: String, expires: Int64, signature: String, method: String = "GET") -> Bool {
        guard expires >= Int64(Date().timeIntervalSince1970),
              let (clean, _) = try? resolve(path),
              let key = try? signingKey()
        else { return false }
        let expected = LynCrypto.hmacSHA256Hex("\(method.uppercased()):\(clean):\(expires)", key: key)
        return LynCrypto.constantTimeEquals(signature, expected)
    }

    private func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

/// Pure-Swift AWS SigV4 S3-compatible disk (Amazon S3, Cloudflare R2, MinIO).
/// Uses `Outbound` (H-31: no redirect following, TLS verified, explicit timeouts).
public final class S3Disk: DiskProtocol, @unchecked Sendable {
    public let bucket: String
    public let region: String
    public let accessKey: String
    public let secretKey: String
    public let endpoint: String
    public let pathStyle: Bool

    public init(
        bucket: String,
        region: String = "us-east-1",
        accessKey: String,
        secretKey: String,
        endpoint: String? = nil,
        pathStyle: Bool = true
    ) {
        self.bucket = bucket
        self.region = region
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.endpoint = (endpoint ?? "https://s3.\(region).amazonaws.com").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.pathStyle = pathStyle
    }

    public func normalizeKey(_ raw: String) throws -> String {
        let plain = Html.signs(raw)
        if plain.contains("\0") || plain.contains("\\") {
            throw LynFrameworkError("Invalid S3 key '\(raw)'")
        }
        let segs = raw.parts(at: "/")
        guard !segs.isEmpty else { throw LynFrameworkError("S3 key cannot be empty") }
        for seg in plain.split(separator: "/") where seg == "." || seg == ".." {
            throw LynFrameworkError("S3 key traversal refused '\(raw)'")
        }
        return segs.joined(separator: "/")
    }

    private func encodedKey(_ cleanKey: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return cleanKey.parts(at: "/").map {
            $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0
        }.joined(separator: "/")
    }

    private func requestTarget(for cleanKey: String) -> (host: String, canonicalUri: String, fullUrl: String) {
        let enc = cleanKey.isEmpty ? "" : encodedKey(cleanKey)
        if let u = URL(string: endpoint), let baseHost = u.host {
            let portStr = u.port.map { ":\($0)" } ?? ""
            let scheme = u.scheme ?? "https"
            if pathStyle {
                let uri = enc.isEmpty ? "/\(bucket)" : "/\(bucket)/\(enc)"
                return ("\(baseHost)\(portStr)", uri, "\(scheme)://\(baseHost)\(portStr)\(uri)")
            } else {
                let vHost = "\(bucket).\(baseHost)\(portStr)"
                let uri = enc.isEmpty ? "/" : "/\(enc)"
                return (vHost, uri, "\(scheme)://\(vHost)\(uri)")
            }
        }
        return ("s3.\(region).amazonaws.com", "/\(bucket)/\(enc)", "\(endpoint)/\(bucket)/\(enc)")
    }

    /// Computes AWS Signature Version 4 headers (`AWS4-HMAC-SHA256`).
    public func signHeaders(method: String, canonicalUri: String, query: String, host: String, payload: Data, date: Date = Date()) -> [String: String] {
        let amzDate = Self.formatAmzDate(date)
        let dateStamp = String(amzDate.prefix(8))
        let payloadHash = LynCrypto.sha256Hex(payload)
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date"
        let canonicalHeaders = "host:\(host)\nx-amz-content-sha256:\(payloadHash)\nx-amz-date:\(amzDate)\n"
        let canonicalRequest = [method.uppercased(), canonicalUri, query, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(dateStamp)/\(region)/s3/aws4_request"
        let stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, LynCrypto.sha256Hex(canonicalRequest)].joined(separator: "\n")
        let signingKey = deriveSigningKey(dateStamp: dateStamp)
        let signature = LynCrypto.hexEncode(LynCrypto.hmacSHA256(Data(stringToSign.utf8), key: signingKey))
        let authHeader = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        return [
            "Host": host,
            "x-amz-date": amzDate,
            "x-amz-content-sha256": payloadHash,
            "Authorization": authHeader
        ]
    }

    private func deriveSigningKey(dateStamp: String) -> Data {
        let kDate = LynCrypto.hmacSHA256(Data(dateStamp.utf8), key: Data("AWS4\(secretKey)".utf8))
        let kRegion = LynCrypto.hmacSHA256(Data(region.utf8), key: kDate)
        let kService = LynCrypto.hmacSHA256(Data("s3".utf8), key: kRegion)
        return LynCrypto.hmacSHA256(Data("aws4_request".utf8), key: kService)
    }

    public func put(_ path: String, data: Data) throws {
        let clean = try normalizeKey(path)
        let target = requestTarget(for: clean)
        let headers = signHeaders(method: "PUT", canonicalUri: target.canonicalUri, query: "", host: target.host, payload: data)
        let res = try Outbound.request(method: "PUT", url: target.fullUrl, headers: headers, body: data)
        guard (200...299).contains(res.status) else {
            throw LynFrameworkError("S3 PUT '\(clean)' failed with HTTP \(res.status)")
        }
    }

    public func get(_ path: String) throws -> Data? {
        let clean = try normalizeKey(path)
        let target = requestTarget(for: clean)
        let headers = signHeaders(method: "GET", canonicalUri: target.canonicalUri, query: "", host: target.host, payload: Data())
        let res = try Outbound.request(method: "GET", url: target.fullUrl, headers: headers)
        if res.status == 404 { return nil }
        guard (200...299).contains(res.status) else {
            throw LynFrameworkError("S3 GET '\(clean)' failed with HTTP \(res.status)")
        }
        return res.body
    }

    public func exists(_ path: String) -> Bool {
        guard let clean = try? normalizeKey(path) else { return false }
        let target = requestTarget(for: clean)
        let headers = signHeaders(method: "HEAD", canonicalUri: target.canonicalUri, query: "", host: target.host, payload: Data())
        guard let res = try? Outbound.request(method: "HEAD", url: target.fullUrl, headers: headers) else { return false }
        return (200...299).contains(res.status)
    }

    public func size(_ path: String) -> Int? {
        guard let clean = try? normalizeKey(path) else { return nil }
        let target = requestTarget(for: clean)
        let headers = signHeaders(method: "HEAD", canonicalUri: target.canonicalUri, query: "", host: target.host, payload: Data())
        guard let res = try? Outbound.request(method: "HEAD", url: target.fullUrl, headers: headers),
              (200...299).contains(res.status),
              let cl = res.headers["content-length"]
        else { return nil }
        return Int(cl)
    }

    public func delete(_ path: String) throws {
        let clean = try normalizeKey(path)
        let target = requestTarget(for: clean)
        let headers = signHeaders(method: "DELETE", canonicalUri: target.canonicalUri, query: "", host: target.host, payload: Data())
        let res = try Outbound.request(method: "DELETE", url: target.fullUrl, headers: headers)
        guard (200...299).contains(res.status) || res.status == 404 else {
            throw LynFrameworkError("S3 DELETE '\(clean)' failed with HTTP \(res.status)")
        }
    }

    public func list(_ prefix: String = "") throws -> [String] {
        var keys: [String] = []
        var token: String?
        var seenTokens = Set<String>()
        let target = requestTarget(for: "")
        while true {
            var qParts: [(String, String)] = [("list-type", "2")]
            if !prefix.isEmpty { qParts.append(("prefix", prefix)) }
            if let t = token { qParts.append(("continuation-token", t)) }
            qParts.sort { $0.0 < $1.0 }
            let query = qParts.map { "\(awsEncode($0.0))=\(awsEncode($0.1))" }.joined(separator: "&")
            let headers = signHeaders(method: "GET", canonicalUri: target.canonicalUri, query: query, host: target.host, payload: Data())
            let res = try Outbound.request(method: "GET", url: "\(target.fullUrl)?\(query)", headers: headers)
            guard (200...299).contains(res.status) else {
                throw LynFrameworkError("S3 ListObjectsV2 failed with HTTP \(res.status)")
            }
            let xml = res.bodyString
            keys.append(contentsOf: extractXmlTags("Key", in: xml))
            if let next = extractXmlTags("NextContinuationToken", in: xml).first, !next.isEmpty {
                if seenTokens.contains(next) { break } // pagination loop guard
                seenTokens.insert(next)
                token = next
            } else {
                break
            }
        }
        return keys
    }

    public func url(_ path: String) -> String {
        guard let clean = try? normalizeKey(path) else { return "" }
        return requestTarget(for: clean).fullUrl
    }

    /// Generates an AWS SigV4 presigned URL (`X-Amz-Expires` clamped 1..604800, `UNSIGNED-PAYLOAD`).
    public func temporaryUrl(_ path: String, ttlSeconds: Int = 900, method: String = "GET") throws -> String {
        let clean = try normalizeKey(path)
        let clampedTtl = max(1, min(604_800, ttlSeconds))
        let target = requestTarget(for: clean)
        let amzDate = Self.formatAmzDate(Date())
        let dateStamp = String(amzDate.prefix(8))
        let scope = "\(dateStamp)/\(region)/s3/aws4_request"
        let params: [(String, String)] = [
            ("X-Amz-Algorithm", "AWS4-HMAC-SHA256"),
            ("X-Amz-Credential", "\(accessKey)/\(scope)"),
            ("X-Amz-Date", amzDate),
            ("X-Amz-Expires", String(clampedTtl)),
            ("X-Amz-SignedHeaders", "host")
        ]
        let canonicalQuery = params.map { "\(awsEncode($0.0))=\(awsEncode($0.1))" }.joined(separator: "&")
        let canonicalRequest = [method.uppercased(), target.canonicalUri, canonicalQuery, "host:\(target.host)\n", "host", "UNSIGNED-PAYLOAD"].joined(separator: "\n")
        let stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, LynCrypto.sha256Hex(canonicalRequest)].joined(separator: "\n")
        let sig = LynCrypto.hexEncode(LynCrypto.hmacSHA256(Data(stringToSign.utf8), key: deriveSigningKey(dateStamp: dateStamp)))
        return "\(target.fullUrl)?\(canonicalQuery)&X-Amz-Signature=\(sig)"
    }

    private func awsEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func formatAmzDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return df.string(from: date)
    }

    private func extractXmlTags(_ tag: String, in xml: String) -> [String] {
        guard let rx = try? NSRegularExpression(pattern: "<\(tag)>([^<]*)</\(tag)>") else { return [] }
        let ns = xml as NSString
        return rx.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }
}

/// Global Storage registry (`Storage.register`, `Storage.disk("local")`).
public enum Storage {
    private static let disks = Locked<[String: any DiskProtocol]>([:])

    public static func reset() {
        disks.withLock { $0.removeAll() }
    }

    public static func register(_ name: String, disk: any DiskProtocol) {
        disks.withLock { $0[name] = disk }
    }

    public static func disk(_ name: String = "local") throws -> any DiskProtocol {
        if let existing = disks.withLock({ $0[name] }) {
            return existing
        }
        if name == "local" {
            let root = (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent("storage")
            let d = try LocalDisk(root: root)
            disks.withLock { $0["local"] = d }
            return d
        }
        throw LynFrameworkError("Storage disk '\(name)' is not registered")
    }
}
