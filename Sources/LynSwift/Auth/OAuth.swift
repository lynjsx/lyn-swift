import Foundation

/// Normalized OAuth 2.0 user profile (H-20: `email` is ONLY populated when provider vouches it is verified).
public struct OAuthUser: Sendable, Equatable {
    public let provider: String
    public let id: String
    public let name: String?
    public let email: String?             // ONLY provider-verified emails (H-20)
    public let unverifiedEmail: String?   // Stored separately so callers never accidentally link accounts
    public let avatar: String?
    public let raw: [String: LynValue]
    public let accessToken: String

    public init(
        provider: String,
        id: String,
        name: String? = nil,
        email: String? = nil,
        unverifiedEmail: String? = nil,
        avatar: String? = nil,
        raw: [String: LynValue] = [:],
        accessToken: String = ""
    ) {
        self.provider = provider
        self.id = id
        self.name = name
        self.email = email
        self.unverifiedEmail = unverifiedEmail
        self.avatar = avatar
        self.raw = raw
        self.accessToken = accessToken
    }
}

public struct OAuthProviderConfig: Sendable {
    public let name: String
    public let clientId: String
    public let clientSecret: String
    public let redirectUri: String
    public let authorizeUrl: String
    public let tokenUrl: String
    public let userUrl: String
    public let scopes: [String]
    public let extraParams: [String: String]
    public let usePkce: Bool

    public init(
        name: String,
        clientId: String,
        clientSecret: String,
        redirectUri: String,
        authorizeUrl: String,
        tokenUrl: String,
        userUrl: String,
        scopes: [String],
        extraParams: [String: String] = [:],
        usePkce: Bool = true
    ) {
        self.name = name
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.redirectUri = redirectUri
        self.authorizeUrl = authorizeUrl
        self.tokenUrl = tokenUrl
        self.userUrl = userUrl
        self.scopes = scopes
        self.extraParams = extraParams
        self.usePkce = usePkce
    }
}

/// Zero-dependency OAuth 2.0 + PKCE S256 client (GitHub, Google, Discord, Microsoft, custom OIDC).
/// Enforces H-17 (`typ: "lyn-oauth-state"`), H-20 (verified emails only, single-use session-bound state), and H-31 (no redirects).
public enum OAuth {
    public static let stateCookieName = "_lyn_oauth_state"
    public static let stateType = "lyn-oauth-state"
    public static let stateTtlSeconds = 600

    private struct Store {
        var providers: [String: OAuthProviderConfig] = [:]
        var stateSecret: String?
        var secureCookie: Bool = false
    }

    private static let store = Locked(Store())

    public static func reset() {
        store.withLock { $0 = Store() }
    }

    public static func setStateSecret(_ secret: String?) {
        store.withLock { $0.stateSecret = secret }
    }

    public static func configureGitHub(clientId: String, clientSecret: String, redirectUri: String) {
        registerProvider(OAuthProviderConfig(
            name: "github",
            clientId: clientId,
            clientSecret: clientSecret,
            redirectUri: redirectUri,
            authorizeUrl: "https://github.com/login/oauth/authorize",
            tokenUrl: "https://github.com/login/oauth/access_token",
            userUrl: "https://api.github.com/user",
            scopes: ["read:user", "user:email"]
        ))
    }

    public static func configureGoogle(clientId: String, clientSecret: String, redirectUri: String) {
        registerProvider(OAuthProviderConfig(
            name: "google",
            clientId: clientId,
            clientSecret: clientSecret,
            redirectUri: redirectUri,
            authorizeUrl: "https://accounts.google.com/o/oauth2/v2/auth",
            tokenUrl: "https://oauth2.googleapis.com/token",
            userUrl: "https://openidconnect.googleapis.com/v1/userinfo",
            scopes: ["openid", "email", "profile"],
            extraParams: ["access_type": "offline", "prompt": "select_account"]
        ))
    }

    public static func configureDiscord(clientId: String, clientSecret: String, redirectUri: String) {
        registerProvider(OAuthProviderConfig(
            name: "discord",
            clientId: clientId,
            clientSecret: clientSecret,
            redirectUri: redirectUri,
            authorizeUrl: "https://discord.com/api/oauth2/authorize",
            tokenUrl: "https://discord.com/api/oauth2/token",
            userUrl: "https://discord.com/api/users/@me",
            scopes: ["identify", "email"]
        ))
    }

    public static func configureMicrosoft(clientId: String, clientSecret: String, redirectUri: String, tenant: String = "common") {
        registerProvider(OAuthProviderConfig(
            name: "microsoft",
            clientId: clientId,
            clientSecret: clientSecret,
            redirectUri: redirectUri,
            authorizeUrl: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/authorize",
            tokenUrl: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token",
            userUrl: "https://graph.microsoft.com/v1.0/me",
            scopes: ["openid", "profile", "email", "User.Read"]
        ))
    }

    public static func registerProvider(_ config: OAuthProviderConfig) {
        store.withLock { $0.providers[config.name.lowercased()] = config }
    }

    private static func secretFor(_ cfg: OAuthProviderConfig) throws -> String {
        if let s = store.withLock({ $0.stateSecret }) {
            return try Env.checkSecret(s, what: "OAuth state secret")
        }
        if let appKey = Env.get("APP_KEY"), !appKey.isEmpty {
            return try Env.checkSecret(appKey, what: "APP_KEY for OAuth state")
        }
        if Env.isProduction() {
            throw LynFrameworkError("OAuth state secret or APP_KEY (>= 32 bytes) is required in production")
        }
        return LynCrypto.sha256Hex("lyn-oauth:\(cfg.clientSecret)")
    }

    /// Generates an authorization redirect URL with PKCE S256 and a signed `HttpOnly` state cookie (H-17/H-20).
    public static func authorize(provider name: String) throws -> (url: String, stateCookie: Cookie, state: String) {
        guard let cfg = store.withLock({ $0.providers[name.lowercased()] }) else {
            throw LynFrameworkError("Unknown OAuth provider '\(name)'")
        }
        let stateToken = LynCrypto.randomBase64URL(24)
        let verifier = LynCrypto.randomBase64URL(32)
        let challenge = LynCrypto.base64URLEncode(LynCrypto.sha256(Data(verifier.utf8)))
        let key = try secretFor(cfg)

        let exp = Int64(Date().timeIntervalSince1970) + Int64(stateTtlSeconds)
        let payload = LynValue.object([
            ("typ", .string(stateType)),
            ("p", .string(cfg.name.lowercased())),
            ("s", .string(stateToken)),
            ("v", .string(verifier)),
            ("exp", .int(exp))
        ])
        let b64 = LynCrypto.base64URLEncode(payload.toJSONData())
        let sig = LynCrypto.hmacSHA256Base64URL(b64, key: key)
        let signedCookieVal = "\(b64).\(sig)"

        var queryItems = [
            URLQueryItem(name: "client_id", value: cfg.clientId),
            URLQueryItem(name: "redirect_uri", value: cfg.redirectUri),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: cfg.scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: stateToken)
        ]
        if cfg.usePkce {
            queryItems.append(URLQueryItem(name: "code_challenge", value: challenge))
            queryItems.append(URLQueryItem(name: "code_challenge_method", value: "S256"))
        }
        for (k, v) in cfg.extraParams.sorted(by: { $0.key < $1.key }) {
            queryItems.append(URLQueryItem(name: k, value: v))
        }
        var comps = URLComponents(string: cfg.authorizeUrl)
        comps?.queryItems = queryItems
        guard let finalUrl = comps?.url?.absoluteString else {
            throw LynFrameworkError("Failed to construct OAuth authorization URL")
        }

        let isSecure = cfg.redirectUri.lowercased().hasPrefix("https://") || store.withLock { $0.secureCookie } || Env.isProduction()
        let cookie = Cookie(
            name: stateCookieName,
            value: signedCookieVal,
            path: "/",
            maxAge: stateTtlSeconds,
            httpOnly: true,
            secure: isSecure,
            sameSite: "Lax"
        )
        return (finalUrl, cookie, stateToken)
    }

    public static func clearStateCookie() -> Cookie {
        Cookie(name: stateCookieName, value: "", path: "/", maxAge: 0, httpOnly: true, secure: Env.isProduction(), sameSite: "Lax")
    }

    /// Validates the signed state cookie (`typ === "lyn-oauth-state"`, expiry, provider, constant-time state match)
    /// and exchanges the authorization code for tokens and a provider-verified `OAuthUser` (H-17, H-20, H-31).
    public static func handleCallback(provider name: String, request: Request) throws -> OAuthUser {
        guard let cfg = store.withLock({ $0.providers[name.lowercased()] }) else {
            throw RpcError("Unknown OAuth provider '\(name)'", status: 400)
        }
        guard let code = request.query["code"], !code.isEmpty,
              let incomingState = request.query["state"], !incomingState.isEmpty
        else {
            throw RpcError("Missing OAuth code or state parameter", status: 400)
        }
        guard let signedCookie = request.cookie(stateCookieName), !signedCookie.isEmpty else {
            throw RpcError("Missing OAuth state cookie", status: 403)
        }

        let verifier = try verifyStateCookie(signedCookie, provider: cfg.name.lowercased(), incomingState: incomingState, secret: try secretFor(cfg))

        // Exchange code for token (via Outbound: no redirects, TLS verified, H-31)
        var formPairs = [
            "client_id=\(percentEncode(cfg.clientId))",
            "client_secret=\(percentEncode(cfg.clientSecret))",
            "code=\(percentEncode(code))",
            "redirect_uri=\(percentEncode(cfg.redirectUri))",
            "grant_type=authorization_code"
        ]
        if cfg.usePkce {
            formPairs.append("code_verifier=\(percentEncode(verifier))")
        }
        let tokenRes = try Outbound.request(
            method: "POST",
            url: cfg.tokenUrl,
            headers: [
                "Content-Type": "application/x-www-form-urlencoded",
                "Accept": "application/json"
            ],
            body: Data(formPairs.joined(separator: "&").utf8),
            timeout: 10.0
        )
        guard (200...299).contains(tokenRes.status),
              let tokenJson = try? LynValue.parseJSON(tokenRes.body),
              let accessToken = tokenJson["access_token"]?.stringValue, !accessToken.isEmpty
        else {
            throw RpcError("OAuth token exchange failed", status: 401)
        }

        // Fetch user profile
        let profileRes = try Outbound.request(
            method: "GET",
            url: cfg.userUrl,
            headers: [
                "Authorization": "Bearer \(accessToken)",
                "Accept": "application/json",
                "User-Agent": "Lyn-Swift-OAuth"
            ],
            timeout: 10.0
        )
        guard (200...299).contains(profileRes.status),
              let profileJson = try? LynValue.parseJSON(profileRes.body),
              let raw = profileJson.dictionaryValue
        else {
            throw RpcError("Failed to fetch OAuth user profile", status: 401)
        }

        return try normalizeUser(provider: cfg.name.lowercased(), raw: raw, accessToken: accessToken)
    }

    public static func verifyStateCookie(_ cookieVal: String, provider: String, incomingState: String, secret: String) throws -> String {
        let parts = cookieVal.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw RpcError("Malformed OAuth state", status: 403) }
        let b64 = String(parts[0])
        let sig = String(parts[1])
        let expected = LynCrypto.hmacSHA256Base64URL(b64, key: secret)
        guard LynCrypto.constantTimeEquals(sig, expected) else {
            throw RpcError("Invalid OAuth state signature", status: 403)
        }
        guard let data = LynCrypto.base64URLDecode(b64),
              let parsed = try? LynValue.parseJSON(data),
              let claims = parsed.dictionaryValue
        else {
            throw RpcError("Corrupt OAuth state payload", status: 403)
        }
        // H-17: MUST carry typ === "lyn-oauth-state" (prevents Auth token substitution!)
        guard claims["typ"]?.stringValue == stateType else {
            throw RpcError("Invalid OAuth state token type", status: 403)
        }
        guard let exp = claims["exp"]?.doubleValue, exp >= Date().timeIntervalSince1970 else {
            throw RpcError("OAuth state expired", status: 403)
        }
        guard claims["p"]?.stringValue == provider else {
            throw RpcError("OAuth provider mismatch", status: 403)
        }
        guard let expectedState = claims["s"]?.stringValue,
              LynCrypto.constantTimeEquals(expectedState, incomingState)
        else {
            throw RpcError("OAuth state mismatch", status: 403)
        }
        return claims["v"]?.stringValue ?? ""
    }

    static func normalizeUser(provider: String, raw: [String: LynValue], accessToken: String) throws -> OAuthUser {
        // (without one, everybody whose profile has none would be the same user)
        let id = [raw["id"], raw["sub"]].lazy.compactMap { v -> String? in
            switch v {
            case .string(let s): return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
            case .int, .double: return v?.coercedString
            default: return nil
            }
        }.first
        guard let id else { throw RpcError("The profile from \(provider) has no id, so nobody can be signed in with it", status: 502) }
        let name = (raw["name"] ?? raw["displayName"] ?? raw["login"] ?? raw["username"])?.stringValue
        let avatar = (raw["avatar_url"] ?? raw["picture"])?.stringValue
        var verifiedEmail: String?
        var unverifiedEmail: String?

        switch provider {
        case "github":
            // H-20: Fetch /user/emails and accept ONLY verified === true
            if let emailRes = try? Outbound.request(
                method: "GET",
                url: "https://api.github.com/user/emails",
                headers: ["Authorization": "Bearer \(accessToken)", "Accept": "application/json", "User-Agent": "Lyn-Swift-OAuth"],
                timeout: 10.0
            ), (200...299).contains(emailRes.status),
               let emails = (try? LynValue.parseJSON(emailRes.body))?.arrayValue {
                let verified = emails.filter { $0["verified"]?.boolValue == true }
                let primary = verified.first { $0["primary"]?.boolValue == true } ?? verified.first
                verifiedEmail = primary?["email"]?.stringValue
            }
            if verifiedEmail == nil {
                unverifiedEmail = raw["email"]?.stringValue
            }
        case "google":
            let ev = raw["email_verified"]
            let isVer = (ev?.boolValue == true) || (ev?.stringValue?.lowercased() == "true")
            if isVer { verifiedEmail = raw["email"]?.stringValue }
            else { unverifiedEmail = raw["email"]?.stringValue }
        case "discord":
            if raw["verified"]?.boolValue == true { verifiedEmail = raw["email"]?.stringValue }
            else { unverifiedEmail = raw["email"]?.stringValue }
        case "microsoft":
            // H-20: Microsoft /common never vouches email verification
            unverifiedEmail = (raw["mail"] ?? raw["userPrincipalName"])?.stringValue
        default:
            let isVer = (raw["email_verified"]?.boolValue == true) || (raw["emailVerified"]?.boolValue == true)
            if isVer { verifiedEmail = raw["email"]?.stringValue }
            else { unverifiedEmail = raw["email"]?.stringValue }
        }

        return OAuthUser(
            provider: provider,
            id: id,
            name: name,
            email: verifiedEmail,
            unverifiedEmail: unverifiedEmail,
            avatar: avatar,
            raw: raw,
            accessToken: accessToken
        )
    }

    private static func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
