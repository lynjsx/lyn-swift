import Foundation

/// File-backed token revocation store (`0700` directory, `jti:` and `sub:` microsecond revocations, H-17/H-30).
public protocol TokenRevocationStore: Sendable {
    func revoke(key: String, value: String, until: TimeInterval)
    func lookup(key: String) -> String?
    func clear()
}

/// An entry that is there and can't be read counts: the token, or all of that user, is refused until the file can be read
/// again, is written anew or is deleted.
public final class FileTokenRevocations: TokenRevocationStore, @unchecked Sendable {
    public let directory: String
    private let lock = NSRecursiveLock()

    public init(directory: String) {
        self.directory = directory
        try? FilePermissions.ensurePrivateDirectory(directory)
    }

    public func revoke(key: String, value: String, until: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        try? FilePermissions.ensurePrivateDirectory(directory)
        let file = (directory as NSString).appendingPathComponent(LynCrypto.sha256Hex(key))
        let payload = LynValue.object([("v", .string(value)), ("until", .double(until))]).toJSONData()
        try? FilePermissions.writePrivateFile(payload, to: file)
    }

    public func lookup(key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        let file = (directory as NSString).appendingPathComponent(LynCrypto.sha256Hex(key))
        var about = stat()
        if stat(file, &about) != 0, errno == ENOENT { return nil }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let parsed = try? LynValue.parseJSON(data),
              let until = parsed["until"]?.doubleValue,
              let val = parsed["v"]?.stringValue
        else {
            Terminal.error("[error] Tokens are refused, because \(file) says which were taken back and can't be read\n")
            return String(Int64.max) // later than any token was made
        }
        if until < Date().timeIntervalSince1970 {
            try? FileManager.default.removeItem(atPath: file)
            return nil
        }
        return val
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(atPath: directory)
    }
}

public final class MemoryTokenRevocations: TokenRevocationStore, @unchecked Sendable {
    private let entries = Locked<[String: (value: String, until: TimeInterval)]>([:])

    public init() {}

    public func revoke(key: String, value: String, until: TimeInterval) {
        entries.withLock { $0[key] = (value, until) }
    }

    public func lookup(key: String) -> String? {
        let now = Date().timeIntervalSince1970
        return entries.withLock { map in
            guard let item = map[key] else { return nil }
            if item.until < now {
                map.removeValue(forKey: key)
                return nil
            }
            return item.value
        }
    }

    public func clear() {
        entries.withLock { $0.removeAll() }
    }
}

/// Authentication, password hashing (H-15), Gates (H-13), Impersonation, and Stateless Signed Tokens (H-17).
public enum Auth {
    public static let tokenAccess = "access"
    public static let tokenService = "service"
    public static let clockLeeway: TimeInterval = 30
    public static let sessionUserKey = "_lyn_auth_user"
    public static let impersonateKey = "_lyn_impersonator"

    private struct ConfigState {
        var tableName: String = "users"
        var passwordColumn: String = "password"
        var identifierColumn: String = "email"
        var loginRedirectPath: String = "/login"
        var secret: String?
        var gates: [String: @Sendable ([String: LynValue], [LynValue]) -> Bool] = [:]
        var userLoader: (@Sendable (String) -> [String: LynValue]?)?
        var accountsLoader: (@Sendable (Int) -> [[String: LynValue]])?
        var sessionUserResolver: (@Sendable () -> [String: LynValue]?)?
        var revocations: any TokenRevocationStore = MemoryTokenRevocations()
        var statelessCookieName: String?
        var dummyHash: String?
    }

    private static let state = Locked(ConfigState())
    /// Who this request's token or calling service says the user is
    private struct Mine { var consoleUser: [String: LynValue]?; var propagatedUser: [String: LynValue]?; var activeTokenJti: String?; var activeTokenExp: TimeInterval? }
    private static let mine = PerRequest(Mine())
    static func clearRequest() { mine.clear() }

    public static func reset() {
        state.withLock { $0 = ConfigState() }
        mine.clear()
    }

    public static func configure(
        table: String? = nil,
        passwordColumn: String? = nil,
        identifierColumn: String? = nil,
        loginRedirect: String? = nil,
        secret: String? = nil,
        revocations: (any TokenRevocationStore)? = nil,
        userLoader: (@Sendable (String) -> [String: LynValue]?)? = nil,
        accountsLoader: (@Sendable (Int) -> [[String: LynValue]])? = nil,
        sessionUserResolver: (@Sendable () -> [String: LynValue]?)? = nil
    ) {
        state.withLock { st in
            if let t = table { st.tableName = t }
            if let p = passwordColumn { st.passwordColumn = p }
            if let i = identifierColumn { st.identifierColumn = i }
            if let l = loginRedirect { st.loginRedirectPath = l }
            if let s = secret { st.secret = s }
            if let r = revocations { st.revocations = r }
            if let u = userLoader { st.userLoader = u }
            if let a = accountsLoader { st.accountsLoader = a }
            if let sr = sessionUserResolver { st.sessionUserResolver = sr }
        }
    }

    public static var tableName: String { state.withLock { $0.tableName } }
    public static var passwordColumn: String { state.withLock { $0.passwordColumn } }
    public static var loginRedirect: String { state.withLock { $0.loginRedirectPath } }
    public static var loginRedirectPath: String { loginRedirect }

    public static func user(from request: Request?) -> [String: LynValue]? {
        if let req = request { authenticateFromRequest(req) }
        return user()
    }

    public static func can(_ ability: String, user: [String: LynValue]?, request: Request?) -> Bool {
        if let req = request { authenticateFromRequest(req) }
        return can(ability, args: [], user: user)
    }

    public static func resolveUser(byId id: String) -> [String: LynValue]? {
        if let loader = state.withLock({ $0.userLoader }) {
            return loader(id).map(stripPassword)
        }
        if Db.isConnected() {
            if let row = try? Db.table(tableName).where("id", "=", .string(id)).first() {
                return stripPassword(row)
            }
        }
        if let active = user(), active["id"]?.coercedString.isExactly(id) == true {
            return active
        }
        return nil
    }

    public static func useStatelessToken(cookieName: String = "lyn_token") {
        state.withLock { $0.statelessCookieName = cookieName }
    }

    public static func hash(_ password: String) -> String {
        LynCrypto.hashPassword(password)
    }

    public static func verify(_ password: String, against hash: String) -> Bool {
        LynCrypto.verifyPassword(password, against: hash)
    }

    public static func needsRehash(_ hash: String) -> Bool {
        LynCrypto.passwordNeedsRehash(hash)
    }

    public static func stripPassword(_ user: [String: LynValue]) -> [String: LynValue] {
        let col = passwordColumn
        var copy = user
        copy.removeValue(forKey: col)
        copy.removeValue(forKey: "password_hash")
        return copy
    }

    private static func dummyHash() -> String {
        state.withLock { st in
            if let existing = st.dummyHash { return existing }
            let h = LynCrypto.hashPassword("lyn-dummy-\(LynCrypto.randomHex(8))")
            st.dummyHash = h
            return h
        }
    }

    /// Attempts credential login against the configured DB table with dummy-hash timing mitigation & auto-rehash (H-15).
    @discardableResult
    public static func attempt(identifier: String, password: String, request: Request? = nil) -> [String: LynValue]? {
        guard let row = verified(identifier: identifier, password: password) else { return nil }
        let clean = stripPassword(row)
        login(clean, request: request)
        return clean
    }

    /// The row of the account that a name and a password are for, or nil. Nobody is signed in.
    static func verified(identifier: String, password: String) -> [String: LynValue]? {
        let (tbl, idCol, passCol) = state.withLock { ($0.tableName, $0.identifierColumn, $0.passwordColumn) }
        var row: [String: LynValue]?
        if Db.isConnected() {
            row = try? Db.table(tbl).where(idCol, "=", .string(identifier)).first()
            if row == nil && idCol == "email" {
                row = try? Db.table(tbl).where("username", "=", .string(identifier)).first()
            }
        }
        guard let userRow = row, let storedHash = userRow[passCol]?.stringValue, !storedHash.isEmpty else {
            // H-15: constant-time dummy verification prevents user enumeration via timing
            _ = LynCrypto.verifyPassword(password, against: dummyHash())
            return nil
        }
        guard LynCrypto.verifyPassword(password, against: storedHash) else { return nil }
        // H-15: auto-rehash if parameters upgraded
        if LynCrypto.passwordNeedsRehash(storedHash), let idVal = userRow["id"] {
            let upgraded = LynCrypto.hashPassword(password)
            if (try? Db.table(tbl).where("id", "=", idVal).update([passCol: .string(upgraded)])) != nil { row?[passCol] = .string(upgraded) }
        }
        return row
    }

    /// Logs in a user and rotates the session ID & CSRF token (H-11).
    public static func login(_ user: [String: LynValue], request: Request? = nil) {
        let clean = stripPassword(user)
        Session.regenerate(request: request)
        Session.put(sessionUserKey, .object(clean))
    }

    /// Logs out the current user, revokes any active stateless token `jti`, and invalidates the session (H-11).
    public static func logout(request: Request? = nil) {
        let (jti, exp, revStore) = state.withLock { st -> (String?, TimeInterval?, any TokenRevocationStore) in
            let info = (mine.current.activeTokenJti, mine.current.activeTokenExp, st.revocations)
            mine.current.activeTokenJti = nil
            mine.current.activeTokenExp = nil
            mine.current.propagatedUser = nil
            return info
        }
        if let jti {
            let until = (exp ?? Date().timeIntervalSince1970 + 3600) + clockLeeway
            revStore.revoke(key: "jti:\(jti)", value: "1", until: until)
        }
        Session.invalidate(request: request)
    }

    public static func setPropagatedUser(_ user: [String: LynValue]?) {
        let cleaned = user.map(stripPassword)
        mine.current.propagatedUser = cleaned
    }

    /// Hydrates stateless token from `Authorization: Bearer` or cookie when stateless mode is enabled.
    public static func authenticateFromRequest(_ request: Request) {
        let cookieName = state.withLock { $0.statelessCookieName }
        let rawToken = request.bearerToken ?? cookieName.flatMap { request.cookie($0) }
        guard let rawToken, !rawToken.isEmpty else { return }
        if let claims = try? verifyToken(rawToken, expectedType: tokenAccess, checkRevoked: true) {
            let cleanedUser: [String: LynValue]?
            if let u = claims["user"]?.dictionaryValue {
                cleanedUser = stripPassword(u)
            } else {
                var u: [String: LynValue] = [:]
                if let sub = claims["sub"] { u["id"] = sub }
                if let email = claims["email"] { u["email"] = email }
                if let role = claims["role"] { u["role"] = role }
                if let name = claims["name"] { u["name"] = name }
                cleanedUser = u.isEmpty ? nil : u
            }
            mine.current.activeTokenJti = claims["jti"]?.stringValue
            mine.current.activeTokenExp = claims["exp"]?.doubleValue
            if let cu = cleanedUser { mine.current.propagatedUser = cu }
        }
    }

    public static func user() -> [String: LynValue]? {
        if let prop = mine.current.propagatedUser {
            return prop
        }
        // Who signed in at the admin console is the user there, and not in the app
        if let admin = mine.current.consoleUser { return admin }
        if let sess = Session.get(sessionUserKey)?.dictionaryValue {
            return stripPassword(sess)
        }
        if let resolver = state.withLock({ $0.sessionUserResolver }), let resolved = resolver() {
            return stripPassword(resolved)
        }
        return nil
    }

    /// This request is one to the admin console, by somebody who signed in there.
    static func enterConsole(as user: [String: LynValue]?) { mine.current.consoleUser = user.map(stripPassword) }

    public static func check() -> Bool {
        user() != nil
    }

    public static func id() -> String? {
        user()?["id"]?.coercedString
    }

    // MARK: - Gates & Authorization (H-13: Fail Closed)

    public static func defineGate(_ ability: String, _ callback: @escaping @Sendable ([String: LynValue], [LynValue]) -> Bool) {
        state.withLock { $0.gates[ability.lowercased()] = callback }
    }

    public static func can(_ ability: String, args: [LynValue] = [], user overrideUser: [String: LynValue]? = nil) -> Bool {
        guard let activeUser = overrideUser ?? user() else { return false }
        if let gate = state.withLock({ $0.gates[ability.lowercased()] }) {
            return gate(activeUser, args)
        }
        // Delegate to Granular RBAC Permissions when no custom gate is registered and no extra args
        if args.isEmpty {
            return Permissions.allowed(ability, user: activeUser)
        }
        return false
    }

    public static func authorize(_ ability: String, args: [LynValue] = []) throws {
        guard check() else {
            throw RpcError("Unauthenticated", status: 401)
        }
        guard can(ability, args: args) else {
            throw RpcError("Forbidden: missing ability '\(ability)'", status: 403)
        }
    }

    // MARK: - Impersonation (Studio Dev Only)

    /// Signs in as another account. Nothing changes when there is no such account.
    public static func impersonate(userIdOrEmail: String) -> [String: LynValue]? {
        guard !Env.isProduction(), let found = account(id: userIdOrEmail) ?? account(email: userIdOrEmail) else { return nil }
        impersonate(found)
        return stripPassword(found)
    }

    static func impersonate(_ account: [String: LynValue]) {
        // (a guest has nobody to go back to: null says so)
        if !isImpersonating() { Session.put(impersonateKey, user().map { .object($0) } ?? ["guest": true]) }
        Session.put(sessionUserKey, .object(stripPassword(account)))
    }

    /// The account with an id, compared as text: "7x" isn't 7, and "1.0" isn't 1.
    static func account(id: String) -> [String: LynValue]? {
        if let loader = state.withLock({ $0.userLoader }) {
            if let found = loader(id), found["id"].map({ $0.coercedString.isExactly(id) }) ?? true { return stripPassword(found) }
        } else if Db.isConnected(), let row = try? Db.table(tableName).where("id", "=", .string(id)).first(), row["id"]?.coercedString.isExactly(id) == true { return stripPassword(row) }
        if let listed = everyListed() { return listed.first { $0["id"]?.coercedString.isExactly(id) == true } }
        return row(id: .string(id)).map(stripPassword)
    }

    /// The row of an account as it is now, with its password's hash. Nil when there is no such row.
    static func row(id: LynValue) -> [String: LynValue]? {
        guard hasTable, let row = try? Db.table(tableName).where("id", "=", id).first(), row["id"]?.coercedString.isExactly(id.coercedString) == true else { return nil }
        return row
    }

    /// Whether who is signed in is an account of the table: not a token's user, and not one that the app finds itself.
    static var isFromTable: Bool { mine.current.propagatedUser == nil && state.withLock { $0.userLoader == nil && $0.sessionUserResolver == nil } }

    /// Whether the database has the table of accounts.
    static var hasTable: Bool { (try? checkedTable()) ?? false }
    /// The same, for who has to know that the database can't be read: that isn't an app without accounts.
    @discardableResult
    static func checkedTable() throws -> Bool { try Db.isConnected() && Db.connection().hasTable(tableName) }

    static func account(email: String) -> [String: LynValue]? {
        let (loader, column) = state.withLock { ($0.userLoader, $0.identifierColumn) }
        if loader == nil, hasTable, let row = try? Db.table(tableName).where(column, "=", .string(email)).first() { return stripPassword(row) }
        if let listed = everyListed() { return listed.first { ($0[column] ?? $0["email"])?.coercedString.lowercased() == email.lowercased() } }
        guard hasTable else { return nil }
        return (try? Db.table(tableName).whereSmall(column, in: [email.lowercased()]).first()).map(stripPassword)
    }

    /// The accounts with one of these roles, however many others there are.
    static func accounts(roles: [String], limit: Int) -> [[String: LynValue]] {
        func has(_ account: [String: LynValue]) -> Bool { roles.contains((account["role"]?.coercedString ?? "").trimmingCharacters(in: .whitespaces).lowercased()) && !(account["id"] ?? .null).isNull }
        if let listed = everyListed() { return Array(listed.lazy.filter(has).prefix(limit)) }
        guard hasTable, let columns = try? Db.connection().describe(tableName), columns.contains(where: { $0.name == "role" }) else { return [] }
        return ((try? Db.table(tableName).whereSmall("role", in: roles).limit(limit).get()) ?? []).filter(has).map(stripPassword)
    }

    /// All the accounts of an app that lists them itself: a limit of ours would hide those behind it. Nil without such a list.
    private static func everyListed() -> [[String: LynValue]]? { state.withLock { $0.accountsLoader }.map { $0(1_000_000).map(stripPassword) } }

    /// Whether the session says who is signed in: a request with a token of its own, or an app that decides it itself
    /// (`sessionUserResolver`), can't be made somebody else.
    static func canImpersonate() -> Bool { mine.current.propagatedUser == nil && state.withLock { $0.statelessCookieName } == nil }

    public static func stopImpersonating() {
        guard let original = Session.get(impersonateKey) else { return }
        if original["guest"] == .bool(true) { Session.forget(sessionUserKey) } else { Session.put(sessionUserKey, original) }
        Session.forget(impersonateKey)
    }

    public static func isImpersonating() -> Bool {
        Session.get(impersonateKey) != nil
    }

    /// The id of who really is there, while somebody is impersonated.
    static func impersonatorId() -> LynValue { Session.get(impersonateKey)?["id"] ?? .null }

    public static func impersonatableAccounts(limit: Int = 50) -> [[String: LynValue]] {
        if let loader = state.withLock({ $0.accountsLoader }) {
            return loader(limit).prefix(limit).map(stripPassword)
        }
        return (try? accounts(limit: limit)) ?? []
    }

    /// `impersonatableAccounts`, for who has to know that the database can't be read. Accounts without an id are left out:
    /// nobody could choose them.
    static func accounts(limit: Int) throws -> [[String: LynValue]] {
        func some(_ list: [[String: LynValue]]) -> [[String: LynValue]] { list.prefix(limit).map(stripPassword).filter { !($0["id"] ?? .null).isNull } }
        if let loader = state.withLock({ $0.accountsLoader }) { return some(loader(limit)) }
        guard Db.isConnected(), try Db.connection().hasTable(tableName) else { return [] }
        return some(try Db.table(tableName).limit(limit).get())
    }

    // MARK: - Signed Tokens (H-03, H-16, H-17)

    public static func resolveSecret(_ override: String? = nil) throws -> String {
        let candidate = override ?? state.withLock { $0.secret } ?? Env.get("APP_KEY")
        return try Env.checkSecret(candidate, what: "Auth signing secret (APP_KEY)")
    }

    public static func issueToken(
        payload: [String: LynValue],
        ttlSeconds: Int = 3600,
        type: String = "token",
        audience: String? = nil,
        secret: String? = nil
    ) throws -> String {
        let key = try resolveSecret(secret)
        let now = Date().timeIntervalSince1970
        let iat = Int64(now)
        let iatu = Int64(now * 1_000_000)
        var claims = OrderedMap(payload)
        claims["typ"] = .string(type)
        if let audience { claims["aud"] = .string(audience) } else { claims["aud"] = nil }
        claims["iat"] = .int(iat)
        claims["iatu"] = .int(iatu)
        claims["exp"] = .int(iat + Int64(max(1, ttlSeconds)))
        claims["jti"] = .string(LynCrypto.randomHex(16))

        let encodedPayload = LynCrypto.base64URLEncode(LynValue.object(claims).toJSONData())
        let sig = LynCrypto.hmacSHA256Base64URL(encodedPayload, key: key)
        return "\(encodedPayload).\(sig)"
    }

    public static func verifyToken(
        _ token: String,
        expectedType: String = "token",
        expectedAudience: String? = nil,
        secret: String? = nil,
        checkRevoked: Bool = true
    ) throws -> [String: LynValue] {
        let key = try resolveSecret(secret)
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw RpcError("Malformed token", status: 401)
        }
        let encodedPayload = String(parts[0])
        let sig = String(parts[1])
        let expectedSig = LynCrypto.hmacSHA256Base64URL(encodedPayload, key: key)
        guard LynCrypto.constantTimeEquals(sig, expectedSig) else {
            throw RpcError("Invalid token signature", status: 401)
        }
        guard let jsonData = LynCrypto.base64URLDecode(encodedPayload),
              let parsed = try? LynValue.parseJSON(jsonData),
              let claims = parsed.dictionaryValue
        else {
            throw RpcError("Invalid token payload", status: 401)
        }

        // H-17: strict purpose (`typ`) & audience (`aud`) binding
        guard claims["typ"]?.stringValue == expectedType else {
            throw RpcError("Token purpose mismatch", status: 401)
        }
        if let aud = expectedAudience {
            guard claims["aud"]?.stringValue == aud else {
                throw RpcError("Token audience mismatch", status: 401)
            }
        } else if claims["aud"] != nil && !claims["aud"]!.isNull {
            throw RpcError("Unexpected token audience", status: 401)
        }

        let now = Date().timeIntervalSince1970
        guard let exp = claims["exp"]?.doubleValue, exp + clockLeeway >= now else {
            throw RpcError("Token expired", status: 401)
        }
        if let nbf = claims["nbf"]?.doubleValue, nbf - clockLeeway > now {
            throw RpcError("Token not yet valid", status: 401)
        }
        if let iat = claims["iat"]?.doubleValue, iat - clockLeeway > now {
            throw RpcError("Token issued in the future", status: 401)
        }

        if checkRevoked {
            let revStore = state.withLock { $0.revocations }
            if let jti = claims["jti"]?.stringValue, revStore.lookup(key: "jti:\(jti)") != nil {
                throw RpcError("Token has been revoked", status: 401)
            }
            if let sub = claims["sub"]?.coercedString, !sub.isEmpty,
               let notBeforeStr = revStore.lookup(key: "sub:\(sub)") {
                // (what a store gives that is no time counts, too)
                guard let notBefore = Int64(notBeforeStr), let iatu = claims["iatu"]?.int64Value, iatu >= notBefore else {
                    throw RpcError("User tokens have been revoked", status: 401)
                }
            }
        }
        return claims
    }

    public static func revokeToken(jti: String, until: TimeInterval? = nil) {
        let exp = until ?? (Date().timeIntervalSince1970 + 86_400)
        state.withLock { $0.revocations }.revoke(key: "jti:\(jti)", value: "1", until: exp + clockLeeway)
    }

    public static func revokeUserTokens(userId: String, ttlSeconds: Int = 86_400) {
        let now = Date().timeIntervalSince1970
        let nowMicros = Int64(now * 1_000_000)
        state.withLock { $0.revocations }.revoke(
            key: "sub:\(userId)",
            value: String(nowMicros),
            until: now + Double(ttlSeconds) + clockLeeway
        )
    }
}
