import Foundation

/// Microservice authentication (`ServiceAuth`, H-18):
/// - Supports HMAC-SHA256 (`INTERNAL_SERVICE_KEY`, >= 32 bytes in prod) AND asymmetric Ed25519 (`LYN_SERVICE_SIGNING_KEY` / `LYN_SERVICE_PUBLIC_KEYS`)
/// - Binds token to `typ: "service"`, `aud: <targetService>`, `svc: <caller>`, `bh: sha256(rawBody)`, `jti`, 60s TTL (30s leeway)
/// - Replay protection (`jti` single-use cache) is ON by default!
public enum ServiceAuth {
    public static let tokenTtlSeconds = 60

    public struct VerifiedCall: Sendable {
        public let callerService: String
        public let targetService: String
        public let user: [String: LynValue]?
        public let clientIp: String?
        public let jti: String
    }

    public typealias ReplayStore = @Sendable (String, TimeInterval) -> Bool // returns true if fresh (not yet seen)

    private struct Config {
        var secret: String?
        var signingKeyEd25519: String?
        var publicKeysEd25519: [String: [String]] = [:] // caller -> [base64 pubkeys]
        var allowedServices: Set<String>?
        var replayProtectionEnabled: Bool = true
        var customReplayStore: ReplayStore?
        var swept = 0.0
        var replayDir: String = FilePermissions.temporary("lyn-service-jti")
    }

    private static let config = Locked(Config())

    public static func reset() {
        config.withLock { $0 = Config() }
    }

    public static func configure(
        secret: String? = nil,
        ed25519SigningKey: String? = nil,
        ed25519PublicKeys: [String: [String]]? = nil,
        allowedServices: [String]? = nil
    ) {
        config.withLock { c in
            if let s = secret { c.secret = s }
            if let sk = ed25519SigningKey { c.signingKeyEd25519 = sk }
            if let pk = ed25519PublicKeys { c.publicKeysEd25519 = pk }
            if let allowed = allowedServices { c.allowedServices = Set(allowed) }
        }
    }

    public static func preventReplay(_ customStore: ReplayStore? = nil) {
        config.withLock { c in
            c.replayProtectionEnabled = true
            c.customReplayStore = customStore
        }
    }

    public static func allowReplay() {
        config.withLock { $0.replayProtectionEnabled = false }
    }

    public static func generateKeypair() -> (privateKeyBase64: String, publicKeyBase64: String) {
        LynCrypto.generateEd25519Keypair()
    }

    public static func sign(
        callerService: String,
        targetService: String,
        rawBody: Data,
        user: [String: LynValue]? = nil,
        clientIp: String? = nil,
        secret overrideSecret: String? = nil
    ) throws -> String {
        let now = Int64(Date().timeIntervalSince1970)
        var claims = OrderedMap([
            ("typ", .string(Auth.tokenService)),
            ("aud", .string(targetService)),
            ("svc", .string(callerService)),
            ("bh", .string(LynCrypto.sha256Hex(rawBody))),
            ("jti", .string(LynCrypto.randomHex(16))),
            ("iat", .int(now)),
            ("exp", .int(now + Int64(tokenTtlSeconds)))
        ])
        if let ip = clientIp, !ip.isEmpty { claims["ip"] = .string(ip) }
        if let u = user {
            let clean = Auth.stripPassword(u)
            claims["user"] = .object(clean)
            if let id = clean["id"] { claims["sub"] = id }
        }

        // Ed25519 mode if signing key configured
        let edKey = config.withLock { $0.signingKeyEd25519 } ?? Env.get("LYN_SERVICE_SIGNING_KEY")
        if let edKey, !edKey.isEmpty {
            let payloadB64 = LynCrypto.base64URLEncode(LynValue.object(claims).toJSONData())
            let signingInput = "ed25519.\(payloadB64)"
            let sig = try LynCrypto.ed25519Sign(Data(signingInput.utf8), privateKeyBase64: edKey)
            return "\(signingInput).\(LynCrypto.base64URLEncode(sig))"
        }

        // Default HMAC-SHA256 mode (INTERNAL_SERVICE_KEY, NEVER APP_KEY!)
        let secret = try resolveHmacSecret(overrideSecret)
        let payloadB64 = LynCrypto.base64URLEncode(LynValue.object(claims).toJSONData())
        let sig = LynCrypto.hmacSHA256Base64URL(payloadB64, key: secret)
        return "\(payloadB64).\(sig)"
    }

    public static func check(
        token: String,
        rawBody: Data,
        targetService: String,
        secret overrideSecret: String? = nil
    ) throws -> VerifiedCall {
        let pubKeys = resolvedPublicKeys()
        let claims: [String: LynValue]

        if token.hasPrefix("ed25519.") {
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw RpcError("Malformed Ed25519 service token", status: 401) }
            let payloadB64 = String(parts[1])
            let sigB64 = String(parts[2])
            guard let payloadData = LynCrypto.base64URLDecode(payloadB64),
                  let sigData = LynCrypto.base64URLDecode(sigB64),
                  let parsed = try? LynValue.parseJSON(payloadData),
                  let dict = parsed.dictionaryValue,
                  let caller = dict["svc"]?.stringValue
            else { throw RpcError("Invalid Ed25519 service token", status: 401) }
            let keysForCaller = pubKeys[caller] ?? []
            guard !keysForCaller.isEmpty else {
                throw RpcError("No trusted Ed25519 public key for caller '\(caller)'", status: 401)
            }
            let message = Data("ed25519.\(payloadB64)".utf8)
            guard keysForCaller.contains(where: { LynCrypto.ed25519Verify(signature: sigData, message: message, publicKeyBase64: $0) }) else {
                throw RpcError("Invalid Ed25519 service signature", status: 401)
            }
            claims = dict
        } else {
            // When Ed25519 public keys are configured, reject all HMAC tokens (H-18)
            if !pubKeys.isEmpty {
                throw RpcError("HMAC service tokens are rejected when Ed25519 public keys are configured", status: 401)
            }
            let secret: String
            do {
                secret = try resolveHmacSecret(overrideSecret)
            } catch {
                throw RpcError("Service authentication secret not configured", status: 500)
            }
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw RpcError("Malformed service token", status: 401) }
            let payloadB64 = String(parts[0])
            let sig = String(parts[1])
            let expectedSig = LynCrypto.hmacSHA256Base64URL(payloadB64, key: secret)
            guard LynCrypto.constantTimeEquals(sig, expectedSig),
                  let payloadData = LynCrypto.base64URLDecode(payloadB64),
                  let parsed = try? LynValue.parseJSON(payloadData),
                  let dict = parsed.dictionaryValue
            else {
                throw RpcError("Invalid service token signature", status: 401)
            }
            claims = dict
        }

        // Validate typ, aud, exp, body hash (bh), allowed caller
        guard claims["typ"]?.stringValue == Auth.tokenService else {
            throw RpcError("Invalid service token type", status: 401)
        }
        guard claims["aud"]?.stringValue == targetService else {
            throw RpcError("Service token audience mismatch", status: 401)
        }
        let now = Date().timeIntervalSince1970
        guard let exp = claims["exp"]?.doubleValue, exp + Auth.clockLeeway >= now else {
            throw RpcError("Service token expired", status: 401)
        }
        let expectedBh = LynCrypto.sha256Hex(rawBody)
        guard let bh = claims["bh"]?.stringValue, LynCrypto.constantTimeEquals(bh, expectedBh) else {
            throw RpcError("Service token body hash mismatch", status: 401)
        }
        guard let caller = claims["svc"]?.stringValue, !caller.isEmpty,
              let jti = claims["jti"]?.stringValue, !jti.isEmpty
        else {
            throw RpcError("Missing service token claims", status: 401)
        }
        if let allowed = config.withLock({ $0.allowedServices }), !allowed.contains(caller) {
            throw RpcError("Service '\(caller)' is not permitted to call '\(targetService)'", status: 403)
        }

        // H-18: Replay protection ON by default!
        let (replayOn, customReplay, replayDir) = config.withLock { ($0.replayProtectionEnabled, $0.customReplayStore, $0.replayDir) }
        if replayOn {
            let until = exp + Auth.clockLeeway
            let fresh: Bool
            if let customReplay {
                fresh = customReplay(jti, until)
            } else {
                fresh = recordJtiFile(jti: jti, until: until, dir: replayDir)
            }
            if !fresh {
                throw RpcError("Service token replay detected", status: 401)
            }
        }

        return VerifiedCall(
            callerService: caller,
            targetService: targetService,
            user: claims["user"]?.dictionaryValue,
            clientIp: claims["ip"]?.stringValue,
            jti: jti
        )
    }

    private static func resolveHmacSecret(_ override: String?) throws -> String {
        let candidate = override ?? config.withLock { $0.secret } ?? Env.get("INTERNAL_SERVICE_KEY")
        return try Env.checkSecret(candidate, what: "INTERNAL_SERVICE_KEY")
    }

    private static func resolvedPublicKeys() -> [String: [String]] {
        let explicit = config.withLock { $0.publicKeysEd25519 }
        if !explicit.isEmpty { return explicit }
        guard let raw = Env.get("LYN_SERVICE_PUBLIC_KEYS"), !raw.isEmpty else { return [:] }
        var map: [String: [String]] = [:]
        for item in raw.split(separator: ",") {
            let pair = item.split(separator: ":", maxSplits: 1)
            if pair.count == 2 {
                map[String(pair[0]).trimmingCharacters(in: .whitespaces), default: []].append(String(pair[1]).trimmingCharacters(in: .whitespaces))
            }
        }
        return map
    }

    private static func recordJtiFile(jti: String, until: TimeInterval, dir: String) -> Bool {
        try? FilePermissions.ensurePrivateDirectory(dir)
        guard FilePermissions.isOurs(dir) else { return false } // (others could delete what is remembered there)
        let path = (dir as NSString).appendingPathComponent(LynCrypto.sha256Hex(jti))
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        if fd < 0 {
            return false // already used!
        }
        let data = Data("\(Int64(until))".utf8)
        data.withUnsafeBytes { p in if let base = p.baseAddress { _ = write(fd, base, data.count) } }
        _ = close(fd)
        // At the first use, and then once a minute, forget the tokens whose time is over: they are refused anyway
        let now = Date().timeIntervalSince1970
        if config.withLock({ let due = now - $0.swept > 60; if due { $0.swept = now }; return due }) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
                let old = (dir as NSString).appendingPathComponent(name)
                if let text = try? String(contentsOfFile: old, encoding: .utf8), let until = Double(text), until < now { unlink(old) }
            }
        }
        return true
    }
}

/// Microservices Mesh router for `--split` mode (`X-Lyn-Hop` max 4 -> HTTP 508, round-robin multi-replica failover).
public enum Mesh {
    public static let maxHops = 4
    public static let hopHeader = "X-Lyn-Hop"
    public static let serviceHeader = "X-Lyn-Service"

    public struct ServiceEndpoint: Sendable {
        public let name: String
        public let urls: [String]
        public let prefixes: [String]
        public let timeout: TimeInterval
        public let retries: Int
    }

    private struct State {
        var selfService: String = "app"
        var services: [String: ServiceEndpoint] = [:]
        var rrCounters: [String: Int] = [:]
        var bootedFromEnv: Bool = false
    }

    private static let state = Locked(State())
    private static let currentHop = PerRequest(0)

    public static func reset() {
        state.withLock { $0 = State() }
    }

    public static func setSelfName(_ name: String) {
        state.withLock { $0.selfService = name }
    }

    public static func selfName() -> String {
        bootFromEnvIfNeeded()
        return state.withLock { $0.selfService }
    }

    public static func isIsolatedService() -> Bool {
        let name = selfName().lowercased()
        return !name.isEmpty && name != "app" && name != "gateway" && name != "primary"
    }

    public static func setCurrentHop(_ hop: Int) {
        currentHop.current = max(0, hop)
    }

    public static func register(name: String, urls: [String], prefixes: [String] = [], timeout: TimeInterval = 5.0, retries: Int = 1) {
        let clampedRetries = max(0, min(5, retries))
        state.withLock { st in
            st.services[name] = ServiceEndpoint(name: name, urls: urls, prefixes: prefixes, timeout: timeout, retries: clampedRetries)
        }
    }

    public static func services() -> [ServiceEndpoint] {
        bootFromEnvIfNeeded()
        return state.withLock { $0.services.values.sorted { $0.name < $1.name } }
    }

    public static func bootFromEnvIfNeeded() {
        state.withLock { st in
            guard !st.bootedFromEnv else { return }
            st.bootedFromEnv = true
            if let svc = Env.get("LYN_SERVICE"), !svc.isEmpty {
                st.selfService = svc
            }
            if let raw = Env.get("LYN_SPLIT_SERVICES"), !raw.isEmpty {
                if raw.trimmingCharacters(in: .whitespaces).hasPrefix("{"),
                   let parsed = try? LynValue.parseJSON(raw),
                   let obj = parsed.objectValue {
                    for (name, val) in obj {
                        let urls: [String]
                        if let arr = val.arrayValue { urls = arr.compactMap(\.stringValue) }
                        else if let s = val.stringValue { urls = [s] }
                        else { urls = [] }
                        if !urls.isEmpty {
                            st.services[name] = ServiceEndpoint(name: name, urls: urls, prefixes: [], timeout: 5.0, retries: 1)
                        }
                    }
                } else {
                    for entry in raw.split(separator: ";") {
                        let parts = entry.split(separator: "=", maxSplits: 1)
                        if parts.count == 2 {
                            let name = String(parts[0]).trimmingCharacters(in: .whitespaces)
                            let urls = parts[1].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                            if !name.isEmpty && !urls.isEmpty {
                                st.services[name] = ServiceEndpoint(name: name, urls: urls, prefixes: [], timeout: 5.0, retries: 1)
                            }
                        }
                    }
                }
            }
        }
    }

    public static func serviceFor(function fn: String, explicitService: String?) -> String? {
        bootFromEnvIfNeeded()
        if let exp = explicitService, !exp.isEmpty { return exp }
        let lowerFn = fn.lowercased()
        return state.withLock { st in
            for svc in st.services.values {
                if svc.prefixes.contains(where: { lowerFn.hasPrefix($0.lowercased()) }) {
                    return svc.name
                }
            }
            return nil
        }
    }

    /// Whether this app knows of any service that runs elsewhere. If not, its @Service functions run here.
    public static func isSplit() -> Bool {
        bootFromEnvIfNeeded()
        return state.withLock { !$0.services.isEmpty }
    }

    /// Calls a remote microservice replica with loop detection (508), round-robin failover, and fresh single-use ServiceAuth tokens (H-18).
    public static func call(service: String, fn: String, args: LynValue, request: Request) throws -> LynValue {
        bootFromEnvIfNeeded()
        let hop = currentHop.current
        let (caller, endpoint) = state.withLock { ($0.selfService, $0.services[service]) }
        if hop >= maxHops {
            throw RpcError("Microservice call loop detected (hop limit \(maxHops) reached)", status: 508)
        }
        guard let ep = endpoint, !ep.urls.isEmpty else {
            throw RpcError("Service '\(service)' has no configured replica URLs", status: 502)
        }

        let bodyData = LynValue.object([("fn", .string(fn)), ("args", args)]).toJSONData()
        let attempts = max(ep.retries + 1, ep.urls.count)
        let startIdx = state.withLock { st -> Int in
            let idx = st.rrCounters[service, default: 0]
            st.rrCounters[service] = (idx + 1) % ep.urls.count
            return idx
        }

        var lastError: Error?
        for attempt in 0..<attempts {
            let targetUrl = ep.urls[(startIdx + attempt) % ep.urls.count]
            // Fresh single-use token minted per attempt!
            let token = try ServiceAuth.sign(
                callerService: caller,
                targetService: service,
                rawBody: bodyData,
                user: Auth.user(),
                clientIp: request.clientIp()
            )
            do {
                let res = try Outbound.request(
                    method: "POST",
                    url: targetUrl,
                    headers: [
                        "Content-Type": "application/json",
                        "Accept": "application/json",
                        ServerRegistry.headerName: "1",
                        serviceHeader: caller,
                        hopHeader: String(hop + 1),
                        "Authorization": "Bearer \(token)"
                    ],
                    body: bodyData,
                    timeout: ep.timeout
                )
                if res.status >= 500 && attempt + 1 < attempts {
                    Thread.sleep(forTimeInterval: 0.02 * Double(attempt + 1))
                    continue
                }
                let parsed = try? LynValue.parseJSON(res.body) // (a proxy's page isn't JSON: the service's mistake, not the visitor's)
                if let parsed, parsed["ok"]?.boolValue == true {
                    return parsed["result"] ?? .null
                }
                let errMsg = parsed?["error"]?.stringValue ?? "Service '\(service)' call to \(fn)() failed (HTTP \(res.status))"
                throw RpcError(errMsg, status: (400...599).contains(res.status) ? res.status : 502, data: parsed?["data"]?.dictionaryValue)
            } catch let err as RpcError {
                throw err
            } catch {
                lastError = error
                if attempt + 1 < attempts {
                    Thread.sleep(forTimeInterval: 0.02 * Double(attempt + 1))
                }
            }
        }
        if let lastError { ErrorLog.report(lastError, at: "calling \(fn)() of the service '\(service)'") }
        let msg = lastError.flatMap { ErrorDetails.message($0) } ?? "Remote service '\(service)' unavailable"
        throw RpcError(msg, status: 502)
    }
}
